import Foundation

enum DownloadArchiveExporterError: LocalizedError {
    case emptyFileList
    case tooManyFiles
    case unsafePath(String)
    case fileUnavailable(String)
    case invalidArchiveName
    case archiveTooLarge
    case fileChanged(String)
    case destinationUnavailable

    var errorDescription: String? {
        switch self {
        case .emptyFileList:
            return "下载记录中没有可导出的文件。"
        case .tooManyFiles:
            return "文件数量超过 ZIP 格式当前支持的上限。"
        case .unsafePath(let path):
            return "下载记录包含不安全的文件路径：\(path)"
        case .fileUnavailable(let path):
            return "文件不存在或不是普通文件，无法导出：\(path)"
        case .invalidArchiveName:
            return "导出文件名无效。"
        case .archiveTooLarge:
            return "Mod 原始文件总量超过导出内容上限（2 GiB）。"
        case .fileChanged(let path):
            return "打包期间文件发生变化，已取消导出：\(path)"
        case .destinationUnavailable:
            return "无法创建 ZIP 导出文件。"
        }
    }
}

/// Keeps each completed download's ZIP URL attached to its own history entry.
/// Exporting another Mod must not replace an earlier entry's share target.
struct DownloadArchiveExportRegistry {
    private var archiveURLs: [UUID: URL] = [:]

    func archiveURL(for entryID: UUID) -> URL? {
        archiveURLs[entryID]
    }

    mutating func setArchiveURL(_ url: URL, for entryID: UUID) {
        archiveURLs[entryID] = url
    }

    @discardableResult
    mutating func removeArchive(for entryID: UUID) -> URL? {
        archiveURLs.removeValue(forKey: entryID)
    }
}

/// Creates a standards-compliant, uncompressed ZIP archive without loading whole
/// Mod files into memory. File bytes are streamed in bounded chunks and CRC32 is
/// checked again while writing to detect changes between the preflight and copy pass.
enum DownloadArchiveExporter {
    private static let localFileHeaderSignature: UInt32 = 0x04034B50
    private static let centralDirectorySignature: UInt32 = 0x02014B50
    private static let endOfCentralDirectorySignature: UInt32 = 0x06054B50
    private static let utf8Flag: UInt16 = 0x0800
    private static let dosDate1980January1: UInt16 = 0x0021
    private static let ioBufferSize = 1_048_576
    // 0xFFFF is the ZIP64 sentinel in the classic EOCD entry-count fields.
    private static let maximumFileCount = Int(UInt16.max) - 1
    private static let maximumZIP32Value = UInt64(UInt32.max)

    private struct SourceFile {
        let relativePath: String
        let archivePathData: Data
        let fileURL: URL
        let fileSize: UInt32
        let crc32: UInt32
    }

    private struct CentralDirectoryEntry {
        let archivePathData: Data
        let fileSize: UInt32
        let crc32: UInt32
        let localHeaderOffset: UInt32
    }

    private static let crcTable: [UInt32] = (0..<256).map { value in
        var crc = UInt32(value)
        for _ in 0..<8 {
            crc = (crc & 1) == 1 ? (crc >> 1) ^ 0xEDB88320 : crc >> 1
        }
        return crc
    }

    /// The limit applies to combined source-file bytes; ZIP metadata overhead is not counted.
    static func createArchive(
        relativePaths: [String],
        fileName: String,
        documentsDirectory: URL,
        temporaryDirectory: URL,
        maximumPayloadBytes: UInt64 = 2 * 1024 * 1024 * 1024,
        fileManager: FileManager = .default
    ) throws -> URL {
        guard !relativePaths.isEmpty else {
            throw DownloadArchiveExporterError.emptyFileList
        }
        guard relativePaths.count <= maximumFileCount else {
            throw DownloadArchiveExporterError.tooManyFiles
        }
        guard maximumPayloadBytes > 0 else {
            throw DownloadArchiveExporterError.archiveTooLarge
        }
        guard !fileName.isEmpty,
              fileName.utf8.count <= 240,
              fileName == URL(fileURLWithPath: fileName).lastPathComponent,
              !fileName.contains("/"),
              !fileName.contains("\\"),
              !fileName.unicodeScalars.contains(where: { $0.value == 0 }),
              fileName.lowercased().hasSuffix(".zip") else {
            throw DownloadArchiveExporterError.invalidArchiveName
        }

        // Completed Workshop items are stored under Downloads/<item folder>/.
        // Strip that prefix so extraction recreates the Mod's own internal layout.
        let pathComponents = try relativePaths.map { path -> [String] in
            guard DownloadHistoryStore.isSafeRelativePath(path) else {
                throw DownloadArchiveExporterError.unsafePath(path)
            }
            let components = path.split(separator: "/").map(String.init)
            guard components.count >= 3, components[0] == "Downloads" else {
                throw DownloadArchiveExporterError.unsafePath(path)
            }
            return components
        }
        let itemFolders = Set(pathComponents.map { $0[1] })
        guard itemFolders.count == 1 else {
            throw DownloadArchiveExporterError.unsafePath("文件不属于同一个下载目录")
        }

        var archiveNames: [String] = []
        archiveNames.reserveCapacity(pathComponents.count)
        for components in pathComponents {
            let name = components.dropFirst(2).joined(separator: "/")
            guard !name.isEmpty,
                  DownloadHistoryStore.isSafeRelativePath(name),
                  name.utf8.count <= Int(UInt16.max) else {
                throw DownloadArchiveExporterError.unsafePath(name)
            }
            archiveNames.append(name)
        }
        guard Set(archiveNames).count == archiveNames.count else {
            throw DownloadArchiveExporterError.unsafePath("ZIP 内部文件名重复")
        }

        let sortedPairs = zip(relativePaths, archiveNames).sorted { $0.1 < $1.1 }
        var sourceFiles: [SourceFile] = []
        sourceFiles.reserveCapacity(sortedPairs.count)
        var totalBytes: UInt64 = 0

        for (relativePath, archivePath) in sortedPairs {
            guard let fileURL = DownloadHistoryStore.existingFileURL(
                for: relativePath,
                documentsDirectory: documentsDirectory,
                fileManager: fileManager
            ) else {
                throw DownloadArchiveExporterError.fileUnavailable(relativePath)
            }

            let attributes = try fileManager.attributesOfItem(atPath: fileURL.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let sizeNumber = attributes[.size] as? NSNumber else {
                throw DownloadArchiveExporterError.fileUnavailable(relativePath)
            }
            let fileSize = sizeNumber.uint64Value
            guard fileSize < maximumZIP32Value else {
                throw DownloadArchiveExporterError.archiveTooLarge
            }
            let (nextTotal, overflow) = totalBytes.addingReportingOverflow(fileSize)
            guard !overflow, nextTotal <= maximumPayloadBytes else {
                throw DownloadArchiveExporterError.archiveTooLarge
            }
            totalBytes = nextTotal

            let crc = try checksum(of: fileURL)
            sourceFiles.append(
                SourceFile(
                    relativePath: relativePath,
                    archivePathData: Data(archivePath.utf8),
                    fileURL: fileURL,
                    fileSize: UInt32(fileSize),
                    crc32: crc
                )
            )
        }

        let exportDirectory = temporaryDirectory.appendingPathComponent(
            "WorkshopDownloaderExports",
            isDirectory: true
        )
        do {
            try fileManager.createDirectory(
                at: exportDirectory,
                withIntermediateDirectories: true
            )
        } catch {
            throw DownloadArchiveExporterError.destinationUnavailable
        }

        let archiveURL = exportDirectory.appendingPathComponent(fileName)
        guard fileManager.createFile(atPath: archiveURL.path, contents: nil) else {
            throw DownloadArchiveExporterError.destinationUnavailable
        }

        do {
            let output = try FileHandle(forWritingTo: archiveURL)
            defer { try? output.close() }

            var centralEntries: [CentralDirectoryEntry] = []
            centralEntries.reserveCapacity(sourceFiles.count)

            for source in sourceFiles {
                let localOffset = try checkedOffset(output.offsetInFile)
                var header = Data()
                append(localFileHeaderSignature, to: &header)
                append(UInt16(20), to: &header)
                append(utf8Flag, to: &header)
                append(UInt16(0), to: &header) // STORE: no compression
                append(UInt16(0), to: &header)
                append(dosDate1980January1, to: &header)
                append(source.crc32, to: &header)
                append(source.fileSize, to: &header)
                append(source.fileSize, to: &header)
                append(UInt16(source.archivePathData.count), to: &header)
                append(UInt16(0), to: &header)
                try output.write(contentsOf: header)
                try output.write(contentsOf: source.archivePathData)

                try copyAndVerify(source, to: output, maximumPayloadBytes: maximumPayloadBytes)
                centralEntries.append(
                    CentralDirectoryEntry(
                        archivePathData: source.archivePathData,
                        fileSize: source.fileSize,
                        crc32: source.crc32,
                        localHeaderOffset: localOffset
                    )
                )
                _ = try checkedOffset(output.offsetInFile)
            }

            let centralDirectoryOffset = try checkedOffset(output.offsetInFile)
            for entry in centralEntries {
                var header = Data()
                append(centralDirectorySignature, to: &header)
                append(UInt16(20), to: &header) // version made by
                append(UInt16(20), to: &header) // version needed
                append(utf8Flag, to: &header)
                append(UInt16(0), to: &header)
                append(UInt16(0), to: &header)
                append(dosDate1980January1, to: &header)
                append(entry.crc32, to: &header)
                append(entry.fileSize, to: &header)
                append(entry.fileSize, to: &header)
                append(UInt16(entry.archivePathData.count), to: &header)
                append(UInt16(0), to: &header) // extra length
                append(UInt16(0), to: &header) // comment length
                append(UInt16(0), to: &header) // disk number
                append(UInt16(0), to: &header) // internal attributes
                append(UInt32(0), to: &header) // external attributes
                append(entry.localHeaderOffset, to: &header)
                try output.write(contentsOf: header)
                try output.write(contentsOf: entry.archivePathData)
            }

            let centralDirectoryEnd = output.offsetInFile
            guard centralDirectoryEnd >= UInt64(centralDirectoryOffset) else {
                throw DownloadArchiveExporterError.archiveTooLarge
            }
            let centralDirectorySize = centralDirectoryEnd - UInt64(centralDirectoryOffset)
            guard centralDirectorySize < maximumZIP32Value else {
                throw DownloadArchiveExporterError.archiveTooLarge
            }

            var endRecord = Data()
            append(endOfCentralDirectorySignature, to: &endRecord)
            append(UInt16(0), to: &endRecord)
            append(UInt16(0), to: &endRecord)
            append(UInt16(centralEntries.count), to: &endRecord)
            append(UInt16(centralEntries.count), to: &endRecord)
            append(UInt32(centralDirectorySize), to: &endRecord)
            append(centralDirectoryOffset, to: &endRecord)
            append(UInt16(0), to: &endRecord)
            try output.write(contentsOf: endRecord)

            _ = try checkedOffset(output.offsetInFile)
            return archiveURL
        } catch {
            try? fileManager.removeItem(at: archiveURL)
            throw error
        }
    }

    static func crc32(_ data: Data) -> UInt32 {
        ~updateCRC32(0xFFFFFFFF, with: data)
    }

    private static func checksum(of fileURL: URL) throws -> UInt32 {
        let input = try FileHandle(forReadingFrom: fileURL)
        defer { try? input.close() }
        var crc: UInt32 = 0xFFFFFFFF
        while let chunk = try input.read(upToCount: ioBufferSize), !chunk.isEmpty {
            crc = updateCRC32(crc, with: chunk)
        }
        return ~crc
    }

    private static func copyAndVerify(
        _ source: SourceFile,
        to output: FileHandle,
        maximumPayloadBytes: UInt64
    ) throws {
        let input = try FileHandle(forReadingFrom: source.fileURL)
        defer { try? input.close() }

        var copiedBytes: UInt64 = 0
        var runningCRC: UInt32 = 0xFFFFFFFF
        while let chunk = try input.read(upToCount: ioBufferSize), !chunk.isEmpty {
            let (nextBytes, overflow) = copiedBytes.addingReportingOverflow(UInt64(chunk.count))
            guard !overflow, nextBytes <= maximumPayloadBytes else {
                throw DownloadArchiveExporterError.archiveTooLarge
            }
            copiedBytes = nextBytes
            runningCRC = updateCRC32(runningCRC, with: chunk)
            try output.write(contentsOf: chunk)
        }

        guard copiedBytes == UInt64(source.fileSize), (~runningCRC) == source.crc32 else {
            throw DownloadArchiveExporterError.fileChanged(source.relativePath)
        }
    }

    private static func updateCRC32(_ initialCRC: UInt32, with data: Data) -> UInt32 {
        var crc = initialCRC
        for byte in data {
            let index = Int((crc ^ UInt32(byte)) & 0xFF)
            crc = crcTable[index] ^ (crc >> 8)
        }
        return crc
    }

    /// ZIP32 EOCD uses 0xFFFFFFFF as the ZIP64 sentinel, not a usable classic value.
    static func isClassicZIP32ValueRepresentable(_ value: UInt64) -> Bool {
        value < maximumZIP32Value
    }

    private static func checkedOffset(_ offset: UInt64) throws -> UInt32 {
        guard isClassicZIP32ValueRepresentable(offset) else {
            throw DownloadArchiveExporterError.archiveTooLarge
        }
        return UInt32(offset)
    }

    private static func append(_ value: UInt16, to data: inout Data) {
        data.append(UInt8(value & 0x00FF))
        data.append(UInt8((value >> 8) & 0x00FF))
    }

    private static func append(_ value: UInt32, to data: inout Data) {
        data.append(UInt8(value & 0x000000FF))
        data.append(UInt8((value >> 8) & 0x000000FF))
        data.append(UInt8((value >> 16) & 0x000000FF))
        data.append(UInt8((value >> 24) & 0x000000FF))
    }
}
