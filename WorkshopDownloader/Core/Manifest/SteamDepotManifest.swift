import Foundation
import CommonCrypto
import libzstd
import CLZMA

struct SteamDepotManifest: Equatable {
    let depotID: UInt32
    let manifestID: UInt64
    let createdAt: Date
    let encryptedCRC: UInt32
    let filenamesEncrypted: Bool
    let files: [SteamDepotManifestFile]

    func decryptingFilenames(using depotKey: Data) throws -> SteamDepotManifest {
        guard filenamesEncrypted else { return self }
        guard depotKey.count == kCCKeySizeAES256 else {
            throw SteamDepotManifestError.invalidFile("depot key must contain 32 bytes for filename decryption")
        }

        let decryptedFiles = try files.map { file -> SteamDepotManifestFile in
            let path = try SteamDepotFilenameCryptor.decrypt(file.path, depotKey: depotKey)
                .replacingOccurrences(of: "\\", with: "/")
            let linkTarget: String?
            if let encryptedTarget = file.linkTarget, !encryptedTarget.isEmpty {
                linkTarget = try SteamDepotFilenameCryptor.decrypt(encryptedTarget, depotKey: depotKey)
                    .replacingOccurrences(of: "\\", with: "/")
            } else {
                linkTarget = nil
            }

            let decryptedFile = SteamDepotManifestFile(
                path: path,
                size: file.size,
                flags: file.flags,
                contentSHA1: file.contentSHA1,
                linkTarget: linkTarget,
                chunks: file.chunks
            )
            _ = try decryptedFile.safeRelativePath()
            return decryptedFile
        }

        return SteamDepotManifest(
            depotID: depotID,
            manifestID: manifestID,
            createdAt: createdAt,
            encryptedCRC: encryptedCRC,
            filenamesEncrypted: false,
            files: decryptedFiles
        )
    }

    /// Prepares a manifest without weakening the encryption boundary.
    func preparingForDownload(depotKey: Data?) throws -> SteamDepotManifest {
        guard filenamesEncrypted else { return self }
        guard let depotKey else {
            throw SteamDepotManifestError.invalidFile("manifest filenames are encrypted but the depot key is unavailable")
        }
        return try decryptingFilenames(using: depotKey)
    }

    var uniqueChunks: [SteamDepotChunk] {
        var seen = Set<Data>()
        var result: [SteamDepotChunk] = []
        for file in files where file.isRegularFile {
            for chunk in file.chunks where seen.insert(chunk.id).inserted {
                result.append(chunk)
            }
        }
        return result
    }
}

struct SteamDepotManifestFile: Equatable {
    let path: String
    let size: UInt64
    let flags: UInt32
    let contentSHA1: Data
    let linkTarget: String?
    let chunks: [SteamDepotChunk]

    /// Steam's EDepotFileFlag.Directory value is 64.
    var isDirectory: Bool { (flags & 64) != 0 }

    /// Steam marks symbolic links using a flag and/or a decoded link target.
    var isSymbolicLink: Bool {
        (flags & 512) != 0
            || !(linkTarget?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    var isRegularFile: Bool { !isDirectory && !isSymbolicLink }

    /// Call only after encrypted manifest filenames have been decrypted.
    /// The returned path is relative and cannot escape the chosen output directory.
    func safeRelativePath() throws -> String {
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        guard
            !normalized.isEmpty,
            !normalized.hasPrefix("/"),
            !normalized.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else {
            throw SteamDepotManifestError.unsafePath(path)
        }

        let withoutTrailingSlash = normalized.hasSuffix("/")
            ? String(normalized.dropLast())
            : normalized
        let components = withoutTrailingSlash.split(separator: "/", omittingEmptySubsequences: false)

        guard
            !components.isEmpty,
            components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
            !(components.first?.contains(":") ?? true)
        else {
            throw SteamDepotManifestError.unsafePath(path)
        }

        return withoutTrailingSlash
    }
}

struct SteamDepotChunk: Equatable, Hashable {
    let id: Data
    let checksum: UInt32
    let offset: UInt64
    let compressedLength: UInt32
    let uncompressedLength: UInt32

    var idHex: String {
        id.map { String(format: "%02X", $0) }.joined()
    }
}


enum SteamDepotChunkEncoding: String {
    case raw
    case vzip
    case vzstd
    case zip
    case unknown
}

struct SteamDepotChunkPayload {
    let data: Data
    let encoding: SteamDepotChunkEncoding
}

enum SteamDepotFilenameCryptor {
    private static let maximumEncryptedNameBytes = 24 * 1024
    private static let maximumDecryptedNameBytes = 16 * 1024

    static func decrypt(_ encryptedName: String, depotKey: Data) throws -> String {
        guard depotKey.count == kCCKeySizeAES256,
              !encryptedName.isEmpty,
              encryptedName.utf8.count <= maximumEncryptedNameBytes else {
            throw SteamDepotManifestError.invalidFile("encrypted filename or depot key exceeds allowed bounds")
        }

        let compactBase64 = encryptedName.filter { !$0.isWhitespace }
        guard compactBase64.unicodeScalars.allSatisfy({ scalar in
            let value = scalar.value
            return (value >= 65 && value <= 90)
                || (value >= 97 && value <= 122)
                || (value >= 48 && value <= 57)
                || value == 43 || value == 47 || value == 61
        }), let encryptedBytes = Data(base64Encoded: compactBase64) else {
            throw SteamDepotManifestError.invalidFile("encrypted filename is not standard Base64")
        }
        guard encryptedBytes.count >= 32,
              (encryptedBytes.count - kCCBlockSizeAES128).isMultiple(of: kCCBlockSizeAES128) else {
            throw SteamDepotManifestError.invalidFile("encrypted filename has invalid AES block framing")
        }

        let clear = try SteamDepotChunkProcessor.decryptAES256CBCWithEncryptedIV(
            encryptedBytes,
            depotKey: depotKey,
            maximumOutputBytes: maximumDecryptedNameBytes
        )
        var bytes = [UInt8](clear)
        while bytes.last == 0 {
            bytes.removeLast()
        }
        guard !bytes.isEmpty,
              !bytes.contains(0),
              let decoded = String(data: Data(bytes), encoding: .utf8),
              decoded.utf8.count <= maximumDecryptedNameBytes else {
            throw SteamDepotManifestError.invalidFile("decrypted filename is empty, oversized, or not valid UTF-8")
        }
        return decoded
    }
}

enum SteamDepotChunkProcessor {
    static func decrypt(
        _ encryptedChunk: Data,
        depotKey: Data,
        expectedUncompressedLength: UInt32,
        maximumOutputBytes: Int = 64 * 1024 * 1024
    ) throws -> SteamDepotChunkPayload {
        guard depotKey.count == kCCKeySizeAES256,
              maximumOutputBytes > 0,
              expectedUncompressedLength > 0,
              UInt64(expectedUncompressedLength) <= UInt64(maximumOutputBytes) else {
            throw SteamDepotManifestError.invalidChunk("invalid depot key or chunk output limit")
        }

        // Raw and containerized chunks are already in their transport encoding. Detect them
        // before enforcing AES framing so short final raw chunks remain valid even when the
        // manifest also supplies a depot key.
        let detectedBeforeDecrypt = detectEncoding(encryptedChunk, expectedLength: expectedUncompressedLength)
        if detectedBeforeDecrypt != .unknown {
            return SteamDepotChunkPayload(data: encryptedChunk, encoding: detectedBeforeDecrypt)
        }

        guard encryptedChunk.count >= 32,
              (encryptedChunk.count - kCCBlockSizeAES128).isMultiple(of: kCCBlockSizeAES128) else {
            throw SteamDepotManifestError.invalidChunk("encrypted AES chunk has invalid block framing")
        }

        let clear = try decryptAES256CBCWithEncryptedIV(
            encryptedChunk,
            depotKey: depotKey,
            maximumOutputBytes: maximumOutputBytes
        )
        return SteamDepotChunkPayload(data: clear, encoding: detectEncoding(clear, expectedLength: expectedUncompressedLength))
    }


    static func decompressVZstd(
        _ container: Data,
        expectedOutputLength: UInt32,
        maximumOutputBytes: Int = 64 * 1024 * 1024
    ) throws -> Data {
        let bytes = [UInt8](container)
        let headerLength = 8
        let footerLength = 15
        guard bytes.count >= headerLength + footerLength,
              Array(bytes[0..<4]) == Array("VSZa".utf8),
              Array(bytes.suffix(3)) == Array("zsv".utf8) else {
            throw SteamDepotManifestError.invalidChunk("invalid VZstd header/footer")
        }

        let headerCRC = readUInt32LE(bytes, at: 4)
        let footerStart = bytes.count - footerLength
        let footerCRC = readUInt32LE(bytes, at: footerStart)
        let declaredLength = readUInt32LE(bytes, at: bytes.count - 11)
        guard headerCRC == footerCRC else {
            throw SteamDepotManifestError.invalidChunk("VZstd header/footer CRC fields differ")
        }
        guard declaredLength == expectedOutputLength,
              declaredLength > 0,
              UInt64(declaredLength) <= UInt64(maximumOutputBytes) else {
            throw SteamDepotManifestError.invalidChunk("VZstd output length does not match manifest or exceeds limit")
        }

        let frame = Data(bytes[headerLength..<footerStart])
        guard !frame.isEmpty else {
            throw SteamDepotManifestError.invalidChunk("VZstd Zstandard frame is empty")
        }
        var output = Data(count: Int(declaredLength))
        let decodedSize = output.withUnsafeMutableBytes { destination in
            frame.withUnsafeBytes { source in
                ZSTD_decompress(
                    destination.baseAddress,
                    destination.count,
                    source.baseAddress,
                    source.count
                )
            }
        }
        if ZSTD_isError(decodedSize) != 0 {
            let message = String(cString: ZSTD_getErrorName(decodedSize))
            throw SteamDepotManifestError.invalidChunk("Zstandard decompression failed: \(message)")
        }
        guard decodedSize == Int(declaredLength) else {
            throw SteamDepotManifestError.invalidChunk("Zstandard output length mismatch")
        }
        guard crc32(output) == footerCRC else {
            throw SteamDepotManifestError.invalidChunk("VZstd CRC32 verification failed")
        }
        return output
    }



    static func decompressVZip(
        _ container: Data,
        expectedOutputLength: UInt32,
        maximumOutputBytes: Int = 64 * 1024 * 1024,
        maximumDictionaryBytes: Int = 64 * 1024 * 1024
    ) throws -> Data {
        let bytes = [UInt8](container)
        let headerLength = 7
        let propertiesLength = 5
        let footerLength = 10
        guard bytes.count >= headerLength + propertiesLength + footerLength,
              Array(bytes[0..<3]) == Array("VZa".utf8),
              Array(bytes.suffix(2)) == Array("zv".utf8) else {
            throw SteamDepotManifestError.invalidChunk("invalid VZip header/footer or version")
        }

        let footerStart = bytes.count - footerLength
        let expectedCRC = readUInt32LE(bytes, at: footerStart)
        let declaredLength = readUInt32LE(bytes, at: footerStart + 4)
        guard declaredLength == expectedOutputLength,
              declaredLength > 0,
              UInt64(declaredLength) <= UInt64(maximumOutputBytes),
              maximumDictionaryBytes > 0 else {
            throw SteamDepotManifestError.invalidChunk("VZip output length does not match manifest or exceeds limit")
        }

        let propertiesStart = headerLength
        let compressedStart = propertiesStart + propertiesLength
        let properties = Data(bytes[propertiesStart..<compressedStart])
        let compressed = Data(bytes[compressedStart..<footerStart])
        guard compressed.count >= 5 else {
            throw SteamDepotManifestError.invalidChunk("VZip LZMA stream is truncated")
        }

        var output = Data(count: Int(declaredLength))
        let status = output.withUnsafeMutableBytes { destination in
            properties.withUnsafeBytes { propertyBytes in
                compressed.withUnsafeBytes { source in
                    workshop_lzma_decode(
                        source.bindMemory(to: UInt8.self).baseAddress,
                        source.count,
                        propertyBytes.bindMemory(to: UInt8.self).baseAddress,
                        propertyBytes.count,
                        destination.bindMemory(to: UInt8.self).baseAddress,
                        destination.count,
                        maximumDictionaryBytes
                    )
                }
            }
        }
        guard status == 0 else {
            throw SteamDepotManifestError.invalidChunk("VZip LZMA decompression failed (code \(status))")
        }
        guard crc32(output) == expectedCRC else {
            throw SteamDepotManifestError.invalidChunk("VZip CRC32 verification failed")
        }
        return output
    }



    static func decode(
        _ encryptedChunk: Data,
        depotKey: Data?,
        chunk: SteamDepotChunk,
        maximumOutputBytes: Int = 64 * 1024 * 1024
    ) throws -> SteamDepotChunkPayload {
        guard chunk.uncompressedLength > 0,
              maximumOutputBytes > 0,
              UInt64(chunk.uncompressedLength) <= UInt64(maximumOutputBytes) else {
            throw SteamDepotManifestError.invalidChunk("chunk output length is zero or exceeds the configured limit")
        }

        let payload: SteamDepotChunkPayload
        if let depotKey {
            payload = try decrypt(
                encryptedChunk,
                depotKey: depotKey,
                expectedUncompressedLength: chunk.uncompressedLength,
                maximumOutputBytes: maximumOutputBytes
            )
        } else {
            let encoding = detectEncoding(encryptedChunk, expectedLength: chunk.uncompressedLength)
            guard encoding != .unknown else {
                throw SteamDepotManifestError.invalidChunk("chunk is encrypted or has an unsupported format, but no depot key was provided")
            }
            payload = SteamDepotChunkPayload(data: encryptedChunk, encoding: encoding)
        }

        let decoded: Data
        switch payload.encoding {
        case .raw:
            decoded = payload.data
        case .vzip:
            decoded = try decompressVZip(
                payload.data,
                expectedOutputLength: chunk.uncompressedLength,
                maximumOutputBytes: maximumOutputBytes,
                maximumDictionaryBytes: maximumOutputBytes
            )
        case .vzstd:
            decoded = try decompressVZstd(
                payload.data,
                expectedOutputLength: chunk.uncompressedLength,
                maximumOutputBytes: maximumOutputBytes
            )
        case .zip:
            decoded = try SteamDepotManifestArchive.extractSinglePayload(
                payload.data,
                maximumUncompressedBytes: maximumOutputBytes
            )
        case .unknown:
            throw SteamDepotManifestError.invalidChunk("unsupported Steam chunk encoding")
        }

        guard decoded.count == Int(chunk.uncompressedLength) else {
            throw SteamDepotManifestError.invalidChunk("decoded chunk length does not match the manifest")
        }
        let checksum = adler32ZeroSeed(decoded)
        guard checksum == chunk.checksum else {
            throw SteamDepotManifestError.invalidChunk("decoded chunk Adler32 does not match the manifest")
        }
        return SteamDepotChunkPayload(data: decoded, encoding: payload.encoding)
    }

enum SteamDepotFilenameCryptor {
    private static let maximumEncryptedNameBytes = 24 * 1024
    private static let maximumDecryptedNameBytes = 16 * 1024

    /// Steam stores encrypted manifest paths as Base64(AES-256-CBC payload).
    /// The first block is an AES-ECB-encrypted IV; the remaining blocks use
    /// CBC with PKCS#7 padding. The depot key must come from an authorized CM response.
    static func decrypt(_ encryptedName: String, depotKey: Data) throws -> String {
        guard depotKey.count == kCCKeySizeAES256,
              !encryptedName.isEmpty,
              encryptedName.utf8.count <= maximumEncryptedNameBytes,
              let encryptedBytes = Data(base64Encoded: encryptedName),
              encryptedBytes.count >= 32,
              (encryptedBytes.count - kCCBlockSizeAES128).isMultiple(of: kCCBlockSizeAES128) else {
            throw SteamDepotManifestError.invalidFile("encrypted filename has invalid Base64 or AES framing")
        }

        let clear = try SteamDepotChunkProcessor.decryptAES256CBCWithEncryptedIV(
            encryptedBytes,
            depotKey: depotKey,
            maximumOutputBytes: maximumDecryptedNameBytes
        )
        var bytes = [UInt8](clear)
        if bytes.last == 0 {
            bytes.removeLast()
        }
        guard !bytes.isEmpty,
              !bytes.contains(0),
              let decoded = String(data: Data(bytes), encoding: .utf8),
              decoded.utf8.count <= maximumDecryptedNameBytes else {
            throw SteamDepotManifestError.invalidFile("decrypted filename is empty, oversized, or not valid UTF-8")
        }
        return decoded
    }
}


    static func decryptAES256CBCWithEncryptedIV(
        _ encrypted: Data,
        depotKey: Data,
        maximumOutputBytes: Int
    ) throws -> Data {
        guard depotKey.count == kCCKeySizeAES256,
              encrypted.count >= 32,
              (encrypted.count - kCCBlockSizeAES128).isMultiple(of: kCCBlockSizeAES128),
              maximumOutputBytes > 0 else {
            throw SteamDepotManifestError.invalidFile("invalid encrypted AES payload, key, or output limit")
        }

        let encryptedIV = encrypted.prefix(kCCBlockSizeAES128)
        let encryptedPayload = encrypted.dropFirst(kCCBlockSizeAES128)
        let iv = try aesCrypt(
            Data(encryptedIV),
            key: depotKey,
            iv: nil,
            options: CCOptions(kCCOptionECBMode)
        )
        guard iv.count == kCCBlockSizeAES128 else {
            throw SteamDepotManifestError.invalidFile("AES IV derivation returned an invalid size")
        }

        let clear = try aesCrypt(
            Data(encryptedPayload),
            key: depotKey,
            iv: iv,
            options: CCOptions(kCCOptionPKCS7Padding)
        )
        guard clear.count <= maximumOutputBytes else {
            throw SteamDepotManifestError.sectionTooLarge(clear.count)
        }
        return clear
    }

    static func adler32ZeroSeed(_ data: Data) -> UInt32 {
        let modulus: UInt32 = 65_521
        var a: UInt32 = 0
        var b: UInt32 = 0
        for byte in data {
            a = (a + UInt32(byte)) % modulus
            b = (b + a) % modulus
        }
        return (b << 16) | a
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc & 1) == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1
            }
        }
        return crc ^ 0xFFFF_FFFF
    }

    private static func readUInt32LE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    static func decryptAES256ECBBlock(_ block: Data, key: Data) throws -> Data {
        guard block.count == kCCBlockSizeAES128, key.count == kCCKeySizeAES256 else {
            throw SteamDepotManifestError.invalidChunk("AES-256 test block/key size is invalid")
        }
        return try aesCrypt(block, key: key, iv: nil, options: CCOptions(kCCOptionECBMode))
    }

    private static func aesCrypt(_ input: Data, key: Data, iv: Data?, options: CCOptions) throws -> Data {
        var output = [UInt8](repeating: 0, count: input.count + kCCBlockSizeAES128)
        var moved: size_t = 0
        let status: CCCryptorStatus = key.withUnsafeBytes { keyBytes in
            input.withUnsafeBytes { inputBytes in
                output.withUnsafeMutableBytes { outputBytes in
                    if let iv {
                        return iv.withUnsafeBytes { ivBytes in
                            CCCrypt(
                                CCOperation(kCCDecrypt),
                                CCAlgorithm(kCCAlgorithmAES),
                                options,
                                keyBytes.baseAddress,
                                key.count,
                                ivBytes.baseAddress,
                                inputBytes.baseAddress,
                                input.count,
                                outputBytes.baseAddress,
                                outputBytes.count,
                                &moved
                            )
                        }
                    }
                    return CCCrypt(
                        CCOperation(kCCDecrypt),
                        CCAlgorithm(kCCAlgorithmAES),
                        options,
                        keyBytes.baseAddress,
                        key.count,
                        nil,
                        inputBytes.baseAddress,
                        input.count,
                        outputBytes.baseAddress,
                        outputBytes.count,
                        &moved
                    )
                }
            }
        }
        guard status == kCCSuccess else {
            throw SteamDepotManifestError.invalidChunk("AES-256 decryption failed (status \(status))")
        }
        return Data(output.prefix(moved))
    }

    private static func detectEncoding(_ data: Data, expectedLength: UInt32) -> SteamDepotChunkEncoding {
        if data.starts(with: Data("VSZa".utf8)) { return .vzstd }
        if data.starts(with: Data("VZa".utf8)) { return .vzip }
        if data.starts(with: Data([0x50, 0x4B, 0x03, 0x04])) { return .zip }
        if data.count == Int(expectedLength) { return .raw }
        return .unknown
    }
}

enum SteamDepotManifestError: Error, LocalizedError, Equatable {
    case truncatedData
    case invalidSection(String)
    case sectionTooLarge(Int)
    case missingPayload
    case missingMetadata
    case invalidProtobuf(String)
    case invalidChunk(String)
    case invalidFile(String)
    case unsafePath(String)

    var errorDescription: String? {
        switch self {
        case .truncatedData:
            return "Steam manifest 数据不完整。"
        case .invalidSection(let detail):
            return "Steam manifest 分段无效：\(detail)"
        case .sectionTooLarge(let size):
            return "Steam manifest 分段过大：\(size) bytes。"
        case .missingPayload:
            return "Steam manifest 缺少文件列表。"
        case .missingMetadata:
            return "Steam manifest 缺少元数据。"
        case .invalidProtobuf(let detail):
            return "Steam manifest Protobuf 数据无效：\(detail)"
        case .invalidChunk(let detail):
            return "Steam manifest chunk 描述无效：\(detail)"
        case .invalidFile(let detail):
            return "Steam manifest 文件描述无效：\(detail)"
        case .unsafePath(let path):
            return "Steam manifest 包含不安全的文件路径：\(path)"
        }
    }
}

/// Parses the Valve SteamPipe depot manifest container and the subset of its
/// Protobuf schema needed to enumerate files and content chunks.
///
/// This parser does not download manifests, obtain Steam authorization, decrypt
/// encrypted filenames, decompress chunks, or assemble files.
enum SteamDepotManifestParser {
    private static let payloadMagic: UInt32 = 0x71F617D0
    private static let metadataMagic: UInt32 = 0x1F4812BE
    private static let signatureMagic: UInt32 = 0x1B81B817
    private static let endMagic: UInt32 = 0x32C415AB

    static func parse(_ data: Data, maximumSectionSize: Int = 64 * 1024 * 1024) throws -> SteamDepotManifest {
        guard maximumSectionSize > 0 else {
            throw SteamDepotManifestError.invalidSection("maximumSectionSize must be positive")
        }

        var binary = LittleEndianReader(bytes: Array(data))
        var payload: [UInt8]?
        var metadata: [UInt8]?
        var foundEnd = false

        while !binary.isAtEnd {
            let magic = try binary.readUInt32()
            switch magic {
            case payloadMagic:
                guard payload == nil else {
                    throw SteamDepotManifestError.invalidSection("duplicate payload section")
                }
                payload = try binary.readSection(maximumSize: maximumSectionSize)

            case metadataMagic:
                guard metadata == nil else {
                    throw SteamDepotManifestError.invalidSection("duplicate metadata section")
                }
                metadata = try binary.readSection(maximumSize: maximumSectionSize)

            case signatureMagic:
                _ = try binary.readSection(maximumSize: maximumSectionSize)

            case endMagic:
                foundEnd = true
                guard binary.isAtEnd else {
                    throw SteamDepotManifestError.invalidSection("unexpected bytes after end marker")
                }

            default:
                throw SteamDepotManifestError.invalidSection(
                    "unknown section magic 0x\(String(magic, radix: 16))"
                )
            }

            if foundEnd { break }
        }

        guard foundEnd else {
            throw SteamDepotManifestError.invalidSection("missing end marker")
        }
        guard let payload else {
            throw SteamDepotManifestError.missingPayload
        }
        guard let metadata else {
            throw SteamDepotManifestError.missingMetadata
        }

        let parsedMetadata = try parseMetadata(metadata)
        let parsedFiles = try parsePayload(payload)

        return SteamDepotManifest(
            depotID: parsedMetadata.depotID,
            manifestID: parsedMetadata.manifestID,
            createdAt: Date(timeIntervalSince1970: TimeInterval(parsedMetadata.creationTime)),
            encryptedCRC: parsedMetadata.encryptedCRC,
            filenamesEncrypted: parsedMetadata.filenamesEncrypted,
            files: parsedFiles
        )
    }

    private static func parsePayload(_ bytes: [UInt8]) throws -> [SteamDepotManifestFile] {
        var reader = ProtobufReader(bytes: bytes)
        var files: [SteamDepotManifestFile] = []

        while let field = try reader.nextField() {
            if field.number == 1 && field.wireType == 2 {
                let fileBytes = try reader.readLengthDelimited()
                files.append(try parseFile(fileBytes))
            } else {
                try reader.skip(wireType: field.wireType)
            }
        }
        return files
    }

    private static func parseFile(_ bytes: [UInt8]) throws -> SteamDepotManifestFile {
        var reader = ProtobufReader(bytes: bytes)
        var path: String?
        var size: UInt64?
        var flags: UInt32 = 0
        var contentSHA1 = Data()
        var linkTarget: String?
        var chunks: [SteamDepotChunk] = []

        while let field = try reader.nextField() {
            switch (field.number, field.wireType) {
            case (1, 2):
                path = try reader.readUTF8String()
            case (2, 0):
                size = try reader.readVarint()
            case (3, 0):
                flags = try checkedUInt32(reader.readVarint(), field: "file flags")
            case (5, 2):
                contentSHA1 = Data(try reader.readLengthDelimited())
            case (6, 2):
                chunks.append(try parseChunk(reader.readLengthDelimited()))
            case (7, 2):
                linkTarget = try reader.readUTF8String()
            default:
                try reader.skip(wireType: field.wireType)
            }
        }

        guard let path, !path.isEmpty else {
            throw SteamDepotManifestError.invalidFile("filename is missing")
        }
        guard let size else {
            throw SteamDepotManifestError.invalidFile("file size is missing for \(path)")
        }
        guard contentSHA1.isEmpty || contentSHA1.count == 20 else {
            throw SteamDepotManifestError.invalidFile("SHA-1 must be 20 bytes for \(path)")
        }

        for chunk in chunks {
            let end = chunk.offset.addingReportingOverflow(UInt64(chunk.uncompressedLength))
            guard !end.overflow && end.partialValue <= size else {
                throw SteamDepotManifestError.invalidFile("chunk exceeds file bounds for \(path)")
            }
        }

        return SteamDepotManifestFile(
            path: path,
            size: size,
            flags: flags,
            contentSHA1: contentSHA1,
            linkTarget: linkTarget,
            chunks: chunks
        )
    }

    private static func parseChunk(_ bytes: [UInt8]) throws -> SteamDepotChunk {
        var reader = ProtobufReader(bytes: bytes)
        var identifier: Data?
        var checksum: UInt32?
        var offset: UInt64?
        var originalLength: UInt32?
        var compressedLength: UInt32?

        while let field = try reader.nextField() {
            switch (field.number, field.wireType) {
            case (1, 2):
                identifier = Data(try reader.readLengthDelimited())
            case (2, 5):
                checksum = try reader.readFixed32()
            case (3, 0):
                offset = try reader.readVarint()
            case (4, 0):
                originalLength = try checkedUInt32(reader.readVarint(), field: "chunk original length")
            case (5, 0):
                compressedLength = try checkedUInt32(reader.readVarint(), field: "chunk compressed length")
            default:
                try reader.skip(wireType: field.wireType)
            }
        }

        guard let identifier, identifier.count == 20 else {
            throw SteamDepotManifestError.invalidChunk("chunk SHA identifier must be 20 bytes")
        }
        guard let checksum else {
            throw SteamDepotManifestError.invalidChunk("chunk checksum is missing")
        }
        guard let offset else {
            throw SteamDepotManifestError.invalidChunk("chunk offset is missing")
        }
        guard let originalLength, originalLength > 0 else {
            throw SteamDepotManifestError.invalidChunk("chunk original length is missing or zero")
        }
        guard let compressedLength, compressedLength > 0 else {
            throw SteamDepotManifestError.invalidChunk("chunk compressed length is missing or zero")
        }

        return SteamDepotChunk(
            id: identifier,
            checksum: checksum,
            offset: offset,
            compressedLength: compressedLength,
            uncompressedLength: originalLength
        )
    }

    private static func parseMetadata(_ bytes: [UInt8]) throws -> (
        depotID: UInt32,
        manifestID: UInt64,
        creationTime: UInt32,
        filenamesEncrypted: Bool,
        encryptedCRC: UInt32
    ) {
        var reader = ProtobufReader(bytes: bytes)
        var depotID: UInt32?
        var manifestID: UInt64?
        var creationTime: UInt32 = 0
        var filenamesEncrypted = false
        var encryptedCRC: UInt32 = 0

        while let field = try reader.nextField() {
            switch (field.number, field.wireType) {
            case (1, 0):
                depotID = try checkedUInt32(reader.readVarint(), field: "depot ID")
            case (2, 0):
                manifestID = try reader.readVarint()
            case (3, 0):
                creationTime = try checkedUInt32(reader.readVarint(), field: "creation time")
            case (4, 0):
                filenamesEncrypted = try reader.readVarint() != 0
            case (8, 0):
                encryptedCRC = try checkedUInt32(reader.readVarint(), field: "encrypted CRC")
            default:
                try reader.skip(wireType: field.wireType)
            }
        }

        guard let depotID, depotID > 0 else {
            throw SteamDepotManifestError.missingMetadata
        }
        guard let manifestID, manifestID > 0 else {
            throw SteamDepotManifestError.missingMetadata
        }

        return (depotID, manifestID, creationTime, filenamesEncrypted, encryptedCRC)
    }

    private static func checkedUInt32(_ value: UInt64, field: String) throws -> UInt32 {
        guard value <= UInt64(UInt32.max) else {
            throw SteamDepotManifestError.invalidProtobuf("\(field) exceeds uint32")
        }
        return UInt32(value)
    }
}

private struct LittleEndianReader {
    let bytes: [UInt8]
    private(set) var offset = 0

    var isAtEnd: Bool { offset == bytes.count }

    mutating func readUInt32() throws -> UInt32 {
        guard bytes.count - offset >= 4 else {
            throw SteamDepotManifestError.truncatedData
        }
        let value =
            UInt32(bytes[offset]) |
            (UInt32(bytes[offset + 1]) << 8) |
            (UInt32(bytes[offset + 2]) << 16) |
            (UInt32(bytes[offset + 3]) << 24)
        offset += 4
        return value
    }

    mutating func readSection(maximumSize: Int) throws -> [UInt8] {
        let rawLength = try readUInt32()
        guard UInt64(rawLength) <= UInt64(Int.max) else {
            throw SteamDepotManifestError.sectionTooLarge(Int.max)
        }
        let length = Int(rawLength)
        guard length <= maximumSize else {
            throw SteamDepotManifestError.sectionTooLarge(length)
        }
        guard length <= bytes.count - offset else {
            throw SteamDepotManifestError.truncatedData
        }
        let result = Array(bytes[offset..<(offset + length)])
        offset += length
        return result
    }
}

private struct ProtobufReader {
    struct Field {
        let number: Int
        let wireType: Int
    }

    let bytes: [UInt8]
    private(set) var offset = 0

    mutating func nextField() throws -> Field? {
        guard offset < bytes.count else { return nil }
        let key = try readVarint()
        let number = Int(key >> 3)
        let wireType = Int(key & 0x07)
        guard number > 0 else {
            throw SteamDepotManifestError.invalidProtobuf("field number zero")
        }
        guard [0, 1, 2, 5].contains(wireType) else {
            throw SteamDepotManifestError.invalidProtobuf("unsupported wire type \(wireType)")
        }
        return Field(number: number, wireType: wireType)
    }

    mutating func readVarint() throws -> UInt64 {
        var value: UInt64 = 0
        for index in 0..<10 {
            guard offset < bytes.count else {
                throw SteamDepotManifestError.truncatedData
            }
            let byte = bytes[offset]
            offset += 1
            if index == 9 && byte > 1 {
                throw SteamDepotManifestError.invalidProtobuf("varint overflow")
            }
            value |= UInt64(byte & 0x7F) << (index * 7)
            if byte & 0x80 == 0 {
                return value
            }
        }
        throw SteamDepotManifestError.invalidProtobuf("unterminated varint")
    }

    mutating func readFixed32() throws -> UInt32 {
        guard bytes.count - offset >= 4 else {
            throw SteamDepotManifestError.truncatedData
        }
        let value =
            UInt32(bytes[offset]) |
            (UInt32(bytes[offset + 1]) << 8) |
            (UInt32(bytes[offset + 2]) << 16) |
            (UInt32(bytes[offset + 3]) << 24)
        offset += 4
        return value
    }

    mutating func readLengthDelimited() throws -> [UInt8] {
        let rawLength = try readVarint()
        guard rawLength <= UInt64(Int.max) else {
            throw SteamDepotManifestError.invalidProtobuf("length exceeds platform limit")
        }
        let length = Int(rawLength)
        guard length <= bytes.count - offset else {
            throw SteamDepotManifestError.truncatedData
        }
        let result = Array(bytes[offset..<(offset + length)])
        offset += length
        return result
    }

    mutating func readUTF8String() throws -> String {
        let raw = try readLengthDelimited()
        guard let value = String(bytes: raw, encoding: .utf8) else {
            throw SteamDepotManifestError.invalidProtobuf("invalid UTF-8 string")
        }
        return value
    }

    mutating func skip(wireType: Int) throws {
        switch wireType {
        case 0:
            _ = try readVarint()
        case 1:
            try skipBytes(8)
        case 2:
            _ = try readLengthDelimited()
        case 5:
            try skipBytes(4)
        default:
            throw SteamDepotManifestError.invalidProtobuf("unsupported wire type \(wireType)")
        }
    }

    private mutating func skipBytes(_ count: Int) throws {
        guard count >= 0 && count <= bytes.count - offset else {
            throw SteamDepotManifestError.truncatedData
        }
        offset += count
    }
}


/// Reassembles a regular file from already-decompressed SteamPipe chunks.
/// Chunk bytes are keyed by their 20-byte SHA identifier. This layer performs
/// no network access and never creates filesystem paths.
enum SteamDepotFileAssembler {
    static func assemble(
        file: SteamDepotManifestFile,
        decodedChunks: [Data: Data],
        maximumFileBytes: Int = 256 * 1024 * 1024,
        cancellationCheck: (() throws -> Void)? = nil
    ) throws -> Data {
        guard maximumFileBytes >= 0,
              file.size <= UInt64(maximumFileBytes),
              file.size <= UInt64(Int.max) else {
            throw SteamDepotManifestError.invalidFile("file exceeds single-file output limit: path=\(file.path), fileBytes=\(file.size), limitBytes=\(maximumFileBytes)")
        }
        guard file.linkTarget == nil else {
            throw SteamDepotManifestError.invalidFile("symbolic links are not assembled as regular files: \\(file.path)")
        }

        let outputSize = Int(file.size)
        if outputSize == 0 {
            guard file.chunks.isEmpty else {
                throw SteamDepotManifestError.invalidFile("empty file unexpectedly contains chunks: \\(file.path)")
            }
            let empty = Data()
            try verifySHA1(empty, expected: file.contentSHA1, path: file.path)
            return empty
        }

        let orderedChunks = file.chunks.sorted { left, right in
            if left.offset == right.offset {
                return left.id.lexicographicallyPrecedes(right.id)
            }
            return left.offset < right.offset
        }
        guard !orderedChunks.isEmpty else {
            throw SteamDepotManifestError.invalidFile("non-empty file has no chunks: \\(file.path)")
        }

        var output = Data(count: outputSize)
        var expectedOffset: UInt64 = 0

        for chunk in orderedChunks {
            try cancellationCheck?()
            guard let bytes = decodedChunks[chunk.id] else {
                throw SteamDepotManifestError.invalidFile("missing decoded chunk \\(chunk.idHex) for \\(file.path)")
            }
            guard bytes.count == Int(chunk.uncompressedLength) else {
                throw SteamDepotManifestError.invalidFile("decoded chunk length mismatch for \\(file.path)")
            }
            guard SteamDepotChunkProcessor.adler32ZeroSeed(bytes) == chunk.checksum else {
                throw SteamDepotManifestError.invalidFile("chunk Adler32 mismatch for \\(file.path)")
            }
            guard chunk.offset == expectedOffset else {
                throw SteamDepotManifestError.invalidFile("chunk ranges contain a gap or overlap for \\(file.path)")
            }

            let end = chunk.offset.addingReportingOverflow(UInt64(chunk.uncompressedLength))
            guard !end.overflow, end.partialValue <= file.size,
                  chunk.offset <= UInt64(Int.max), end.partialValue <= UInt64(Int.max) else {
                throw SteamDepotManifestError.invalidFile("chunk range exceeds file bounds for \\(file.path)")
            }

            let lower = Int(chunk.offset)
            let upper = Int(end.partialValue)
            output.replaceSubrange(lower..<upper, with: bytes)
            expectedOffset = end.partialValue
        }

        guard expectedOffset == file.size else {
            throw SteamDepotManifestError.invalidFile("chunks do not cover the complete file: \\(file.path)")
        }
        try cancellationCheck?()
        try verifySHA1(output, expected: file.contentSHA1, path: file.path)
        return output
    }

    /// Reassembles directly to a file, loading at most one decoded chunk at a time.
    /// Chunk files are created by the current depot operation in a private temporary directory.
    static func write(
        file: SteamDepotManifestFile,
        chunkDirectoryURL: URL,
        to outputURL: URL,
        maximumFileBytes: Int = 256 * 1024 * 1024,
        fileManager: FileManager = .default,
        cancellationCheck: (() throws -> Void)? = nil
    ) throws {
        guard maximumFileBytes >= 0,
              file.size <= UInt64(maximumFileBytes),
              file.size <= UInt64(Int.max) else {
            throw SteamDepotManifestError.invalidFile("file exceeds single-file output limit: path=\(file.path), fileBytes=\(file.size), limitBytes=\(maximumFileBytes)")
        }
        guard file.isRegularFile else {
            throw SteamDepotManifestError.invalidFile("manifest entry is not a regular file: \(file.path)")
        }

        let orderedChunks = file.chunks.sorted { left, right in
            if left.offset == right.offset {
                return left.id.lexicographicallyPrecedes(right.id)
            }
            return left.offset < right.offset
        }
        if file.size == 0 {
            guard orderedChunks.isEmpty else {
                throw SteamDepotManifestError.invalidFile("empty file unexpectedly contains chunks: \(file.path)")
            }
        } else if orderedChunks.isEmpty {
            throw SteamDepotManifestError.invalidFile("non-empty file has no chunks: \(file.path)")
        }

        guard file.contentSHA1.isEmpty || file.contentSHA1.count == CC_SHA1_DIGEST_LENGTH else {
            throw SteamDepotManifestError.invalidFile("invalid SHA-1 length for \(file.path)")
        }

        try cancellationCheck?()
        guard fileManager.createFile(atPath: outputURL.path, contents: nil) else {
            throw SteamDepotManifestError.invalidFile("could not create staged output file")
        }

        let handle: FileHandle
        do {
            handle = try FileHandle(forWritingTo: outputURL)
        } catch {
            try? fileManager.removeItem(at: outputURL)
            throw error
        }

        var shaContext = CC_SHA1_CTX()
        guard CC_SHA1_Init(&shaContext) == 1 else {
            try? handle.close()
            try? fileManager.removeItem(at: outputURL)
            throw SteamDepotManifestError.invalidFile("could not initialize SHA-1")
        }

        var expectedOffset: UInt64 = 0
        do {
            for chunk in orderedChunks {
                try cancellationCheck?()
                guard chunk.id.count == 20 else {
                    throw SteamDepotManifestError.invalidFile("invalid chunk identifier for \(file.path)")
                }
                let chunkURL = chunkDirectoryURL.appendingPathComponent(chunk.idHex, isDirectory: false)
                let attributes = try fileManager.attributesOfItem(atPath: chunkURL.path)
                guard attributes[.type] as? FileAttributeType == .typeRegular else {
                    throw SteamDepotManifestError.invalidFile("missing or non-regular decoded chunk \(chunk.idHex)")
                }
                let bytes = try Data(contentsOf: chunkURL, options: .mappedIfSafe)
                guard bytes.count == Int(chunk.uncompressedLength) else {
                    throw SteamDepotManifestError.invalidFile("decoded chunk length mismatch for \(file.path)")
                }
                guard SteamDepotChunkProcessor.adler32ZeroSeed(bytes) == chunk.checksum else {
                    throw SteamDepotManifestError.invalidFile("chunk Adler32 mismatch for \(file.path)")
                }
                guard chunk.offset == expectedOffset else {
                    throw SteamDepotManifestError.invalidFile("chunk ranges contain a gap or overlap for \(file.path)")
                }

                let end = chunk.offset.addingReportingOverflow(UInt64(chunk.uncompressedLength))
                guard !end.overflow, end.partialValue <= file.size else {
                    throw SteamDepotManifestError.invalidFile("chunk range exceeds file bounds for \(file.path)")
                }

                try handle.write(contentsOf: bytes)
                var hashUpdateSucceeded = true
                bytes.withUnsafeBytes { rawBuffer in
                    if let baseAddress = rawBuffer.baseAddress, rawBuffer.count > 0 {
                        hashUpdateSucceeded = CC_SHA1_Update(
                            &shaContext,
                            baseAddress,
                            CC_LONG(rawBuffer.count)
                        ) == 1
                    }
                }
                guard hashUpdateSucceeded else {
                    throw SteamDepotManifestError.invalidFile("SHA-1 update failed for \(file.path)")
                }
                expectedOffset = end.partialValue
            }

            guard expectedOffset == file.size else {
                throw SteamDepotManifestError.invalidFile("chunks do not cover the complete file: \(file.path)")
            }
            try cancellationCheck?()
            try handle.close()

            if !file.contentSHA1.isEmpty {
                var digest = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
                guard CC_SHA1_Final(&digest, &shaContext) == 1,
                      Data(digest) == file.contentSHA1 else {
                    throw SteamDepotManifestError.invalidFile("file SHA-1 verification failed: \(file.path)")
                }
            }
        } catch {
            try? handle.close()
            try? fileManager.removeItem(at: outputURL)
            throw error
        }
    }

    private static func verifySHA1(_ data: Data, expected: Data, path: String) throws {
        guard expected.isEmpty || expected.count == CC_SHA1_DIGEST_LENGTH else {
            throw SteamDepotManifestError.invalidFile("invalid SHA-1 length for \\(path)")
        }
        guard !expected.isEmpty else { return }

        var digest = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
        data.withUnsafeBytes { bytes in
            _ = CC_SHA1(bytes.baseAddress, CC_LONG(data.count), &digest)
        }
        guard Data(digest) == expected else {
            throw SteamDepotManifestError.invalidFile("file SHA-1 verification failed: \\(path)")
        }
    }
}


/// Writes only fully assembled and verified regular files beneath an app-owned directory.
/// Each existing path component is checked so a symlink cannot redirect output elsewhere.
enum SteamDepotFileWriter {
    /// Rejects manifests whose aggregate regular-file output exceeds the caller's disk budget.
    /// Uses checked arithmetic so hostile manifest sizes cannot wrap the total.
    static func validateOutputBudget(
        files: [SteamDepotManifestFile],
        maximumTotalOutputBytes: UInt64,
        maximumFileBytes: Int
    ) throws -> UInt64 {
        guard maximumFileBytes >= 0 else {
            throw SteamDepotManifestError.invalidFile("negative per-file assembly limit")
        }
        var total: UInt64 = 0
        for file in files {
            if file.isSymbolicLink {
                throw SteamDepotManifestError.invalidFile("symbolic link entries are not supported: \(file.path)")
            }
            if file.isDirectory { continue }
            guard file.size <= UInt64(maximumFileBytes) else {
                throw SteamDepotManifestError.invalidFile("file exceeds single-file output limit: path=\(file.path), fileBytes=\(file.size), limitBytes=\(maximumFileBytes)")
            }
            let (next, overflow) = total.addingReportingOverflow(file.size)
            guard !overflow, next <= maximumTotalOutputBytes else {
                throw SteamDepotManifestError.sectionTooLarge(
                    next > UInt64(Int.max) ? Int.max : Int(next)
                )
            }
            total = next
        }
        return total
    }

    /// Stages regular files and creates explicit directory entries without treating
    /// them as zero-byte files. File-content SHA-1 remains mandatory for regular files.
    static func writeAll(
        files: [SteamDepotManifestFile],
        chunkDirectoryURL: URL,
        to directoryURL: URL,
        maximumFileBytes: Int = 256 * 1024 * 1024,
        fileManager: FileManager = .default,
        cancellationCheck: (() throws -> Void)? = nil
    ) throws -> [URL] {
        try writeAllEntries(
            files: files,
            to: directoryURL,
            fileManager: fileManager,
            cancellationCheck: cancellationCheck
        ) { file, staging in
            _ = try write(
                file: file,
                chunkDirectoryURL: chunkDirectoryURL,
                to: staging,
                maximumFileBytes: maximumFileBytes,
                fileManager: fileManager,
                cancellationCheck: cancellationCheck
            )
        }
    }

    static func writeAll(
        files: [SteamDepotManifestFile],
        decodedChunks: [Data: Data],
        to directoryURL: URL,
        maximumFileBytes: Int = 256 * 1024 * 1024,
        fileManager: FileManager = .default,
        cancellationCheck: (() throws -> Void)? = nil
    ) throws -> [URL] {
        try writeAllEntries(
            files: files,
            to: directoryURL,
            fileManager: fileManager,
            cancellationCheck: cancellationCheck
        ) { file, staging in
            _ = try write(
                file: file,
                decodedChunks: decodedChunks,
                to: staging,
                maximumFileBytes: maximumFileBytes,
                fileManager: fileManager,
                cancellationCheck: cancellationCheck
            )
        }
    }

    private static func writeAllEntries(
        files: [SteamDepotManifestFile],
        to directoryURL: URL,
        fileManager: FileManager,
        cancellationCheck: (() throws -> Void)?,
        stageFile: (SteamDepotManifestFile, URL) throws -> Void
    ) throws -> [URL] {
        let root = directoryURL.standardizedFileURL
        try ensureDirectory(root, fileManager: fileManager)

        var regularFiles: [(file: SteamDepotManifestFile, path: String)] = []
        var directoryPaths = Set<String>()
        var filePaths = Set<String>()

        for file in files {
            try cancellationCheck?()
            let path = try file.safeRelativePath()
            if file.isSymbolicLink {
                throw SteamDepotManifestError.invalidFile("symbolic link entries are not supported: \(path)")
            }
            if file.isDirectory {
                directoryPaths.insert(path)
                continue
            }
            guard file.isRegularFile else {
                throw SteamDepotManifestError.invalidFile("unknown manifest entry type: \(path)")
            }
            guard filePaths.insert(path).inserted else {
                throw SteamDepotManifestError.invalidFile("duplicate output file path: \(path)")
            }
            regularFiles.append((file, path))
        }

        // Include explicit directories and all parents of directory/file paths.
        var requiredDirectories = directoryPaths
        for path in directoryPaths.union(filePaths) {
            let components = path.split(separator: "/").map(String.init)
            if components.count > 1 {
                for count in 1..<components.count {
                    requiredDirectories.insert(components.prefix(count).joined(separator: "/"))
                }
            }
        }
        if let conflict = filePaths.first(where: { requiredDirectories.contains($0) }) {
            throw SteamDepotManifestError.invalidFile("file path conflicts with a directory: \(conflict)")
        }

        for entry in regularFiles {
            let destination = entry.path.split(separator: "/").reduce(root) {
                $0.appendingPathComponent(String($1), isDirectory: false)
            }
            guard !itemExists(at: destination, fileManager: fileManager) else {
                throw SteamDepotManifestError.invalidFile("destination already exists: \(entry.path)")
            }
        }

        let staging = root.appendingPathComponent(".workshop-staging-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: false)
        var published: [URL] = []
        var createdDirectories: [URL] = []

        do {
            for entry in regularFiles {
                try cancellationCheck?()
                try stageFile(entry.file, staging)
            }

            let orderedDirectories = requiredDirectories.sorted {
                let leftDepth = $0.split(separator: "/").count
                let rightDepth = $1.split(separator: "/").count
                return leftDepth == rightDepth ? $0 < $1 : leftDepth < rightDepth
            }
            for path in orderedDirectories {
                try cancellationCheck?()
                let destination = path.split(separator: "/").reduce(root) {
                    $0.appendingPathComponent(String($1), isDirectory: true)
                }
                let existed = itemExists(at: destination, fileManager: fileManager)
                try ensureDirectory(destination, fileManager: fileManager)
                if !existed {
                    createdDirectories.append(destination)
                }
            }

            for entry in regularFiles {
                try cancellationCheck?()
                let destination = entry.path.split(separator: "/").reduce(root) {
                    $0.appendingPathComponent(String($1), isDirectory: false)
                }
                guard !itemExists(at: destination, fileManager: fileManager) else {
                    throw SteamDepotManifestError.invalidFile("destination appeared during commit: \(entry.path)")
                }
                let staged = entry.path.split(separator: "/").reduce(staging) {
                    $0.appendingPathComponent(String($1), isDirectory: false)
                }
                try fileManager.moveItem(at: staged, to: destination)
                published.append(destination)
            }

            try? fileManager.removeItem(at: staging)
            return published
        } catch {
            for url in published.reversed() {
                try? fileManager.removeItem(at: url)
            }
            for url in createdDirectories.reversed() {
                try? fileManager.removeItem(at: url)
            }
            try? fileManager.removeItem(at: staging)
            throw error
        }
    }

    private static func write(
        file: SteamDepotManifestFile,
        chunkDirectoryURL: URL,
        to directoryURL: URL,
        maximumFileBytes: Int,
        fileManager: FileManager,
        cancellationCheck: (() throws -> Void)?
    ) throws -> URL {
        let relativePath = try file.safeRelativePath()
        guard maximumFileBytes >= 0, file.size <= UInt64(maximumFileBytes) else {
            throw SteamDepotManifestError.invalidFile("file exceeds single-file output limit: path=\(relativePath), fileBytes=\(file.size), limitBytes=\(maximumFileBytes)")
        }
        let root = directoryURL.standardizedFileURL
        try ensureDirectory(root, fileManager: fileManager)

        let components = relativePath.split(separator: "/").map(String.init)
        guard let filename = components.last else {
            throw SteamDepotManifestError.unsafePath(file.path)
        }

        var parent = root
        for component in components.dropLast() {
            parent.appendPathComponent(component, isDirectory: true)
            try ensureDirectory(parent, fileManager: fileManager)
        }

        let destination = parent.appendingPathComponent(filename, isDirectory: false)
        try cancellationCheck?()
        guard !itemExists(at: destination, fileManager: fileManager) else {
            throw SteamDepotManifestError.invalidFile("destination already exists: \(relativePath)")
        }

        let temporary = parent.appendingPathComponent(".workshop-\(UUID().uuidString).tmp")
        do {
            try cancellationCheck?()
            try SteamDepotFileAssembler.write(
                file: file,
                chunkDirectoryURL: chunkDirectoryURL,
                to: temporary,
                maximumFileBytes: maximumFileBytes,
                fileManager: fileManager,
                cancellationCheck: cancellationCheck
            )
            try cancellationCheck?()
            try fileManager.moveItem(at: temporary, to: destination)
        } catch {
            try? fileManager.removeItem(at: temporary)
            throw error
        }
        return destination
    }

    static func write(
        file: SteamDepotManifestFile,
        decodedChunks: [Data: Data],
        to directoryURL: URL,
        maximumFileBytes: Int = 256 * 1024 * 1024,
        fileManager: FileManager = .default,
        cancellationCheck: (() throws -> Void)? = nil
    ) throws -> URL {
        let contents = try SteamDepotFileAssembler.assemble(
            file: file,
            decodedChunks: decodedChunks,
            maximumFileBytes: maximumFileBytes,
            cancellationCheck: cancellationCheck
        )
        let relativePath = try file.safeRelativePath()
        let root = directoryURL.standardizedFileURL
        try ensureDirectory(root, fileManager: fileManager)

        let components = relativePath.split(separator: "/").map(String.init)
        guard let filename = components.last else {
            throw SteamDepotManifestError.unsafePath(file.path)
        }

        var parent = root
        for component in components.dropLast() {
            parent.appendPathComponent(component, isDirectory: true)
            try ensureDirectory(parent, fileManager: fileManager)
        }

        let destination = parent.appendingPathComponent(filename, isDirectory: false)
        try cancellationCheck?()
        guard !itemExists(at: destination, fileManager: fileManager) else {
            throw SteamDepotManifestError.invalidFile("destination already exists: \\(relativePath)")
        }

        let temporary = parent.appendingPathComponent(".workshop-\\(UUID().uuidString).tmp")
        do {
            try cancellationCheck?()
            try contents.write(to: temporary, options: .atomic)
            try cancellationCheck?()
            try fileManager.moveItem(at: temporary, to: destination)
        } catch {
            try? fileManager.removeItem(at: temporary)
            throw error
        }
        return destination
    }

    private static func ensureDirectory(_ url: URL, fileManager: FileManager) throws {
        if itemExists(at: url, fileManager: fileManager) {
            let attributes = try fileManager.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory else {
                throw SteamDepotManifestError.invalidFile("output path component is not a real directory")
            }
            return
        }

        do {
            try fileManager.createDirectory(at: url, withIntermediateDirectories: false)
        } catch {
            // Another operation may have created the directory between the check and mkdir.
            guard itemExists(at: url, fileManager: fileManager) else { throw error }
        }

        let attributes = try fileManager.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory else {
            throw SteamDepotManifestError.invalidFile("output path component is not a real directory")
        }
    }

    private static func itemExists(at url: URL, fileManager: FileManager) -> Bool {
        do {
            _ = try fileManager.attributesOfItem(atPath: url.path)
            return true
        } catch {
            return false
        }
    }
}
