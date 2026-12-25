import Darwin
import Foundation

struct DownloadTaskExecutionResult {
    let fileURLs: [URL]
    let method: DownloadHistoryMethod
    let statusMessage: String
    /// Non-nil when files were downloaded but the history index could not be saved.
    /// The completed task retains this warning so startup reconciliation keeps it visible.
    let historyPersistenceWarning: String?

    static let historyPersistenceWarningMessage =
        "文件已下载并保留在本应用 Documents/Downloads 目录；历史记录未保存。可通过“文件”App 查看，或仅移除此提示。"

    init(
        fileURLs: [URL],
        method: DownloadHistoryMethod,
        statusMessage: String,
        historyPersistenceWarning: String? = nil
    ) {
        self.fileURLs = fileURLs
        self.method = method
        self.statusMessage = statusMessage
        self.historyPersistenceWarning = historyPersistenceWarning
    }
}

enum DownloadTaskExecutionError: LocalizedError {
    case invalidTask
    case directFileUnavailable
    case steamPipeUnavailable
    case unsupportedMethod
    case sourceUnavailable(WorkshopSourceKind)

    var errorDescription: String? {
        switch self {
        case .invalidTask:
            return "任务缺少可重新查询的 Steam 条目标识。"
        case .directFileUnavailable:
            return "Steam 当前未返回可用的直链文件。"
        case .steamPipeUnavailable:
            return "Steam 当前未返回可用的 UGC 清单信息。"
        case .unsupportedMethod:
            return "该任务类型暂不支持自动重试。"
        case .sourceUnavailable(let source):
            return "\(source.displayName) 数据源尚未接入下载执行器；任务未发送给 Steam。"
        }
    }
}

/// A source handler owns resolving, transferring, and recording a task for one source.
@MainActor
protocol DownloadTaskSourceHandler {
    var sourceKind: WorkshopSourceKind { get }

    func execute(
        _ record: DownloadTaskRecord,
        progress: @escaping @MainActor @Sendable (WorkshopDownloadProgress) -> Void
    ) async throws -> DownloadTaskExecutionResult
}

/// Removes only an empty, app-owned child folder directly under Documents/Downloads.
/// lstat rejects symbolic links and rmdir cannot recursively delete untracked user files.
enum DownloadOutputDirectoryCleanup {
    /// Returns true only when lstat identifies a real directory, not a symbolic link.
    static func isRealDirectory(at url: URL) -> Bool {
        var metadata = stat()
        let result = url.path.withCString { Darwin.lstat($0, &metadata) }
        return result == 0 && (metadata.st_mode & S_IFMT) == S_IFDIR
    }

    /// Ensures Documents/Downloads is a real directory without following a pre-existing
    /// symlink. The parent (Documents) must already exist as a real directory.
    static func ensureDownloadsDirectory(_ downloadsDirectoryURL: URL) throws {
        let parent = downloadsDirectoryURL.deletingLastPathComponent()
        guard isRealDirectory(at: parent) else {
            throw DirectDownloadError.invalidOutputDirectory
        }

        var rootMetadata = stat()
        let rootResult = downloadsDirectoryURL.path.withCString {
            Darwin.lstat($0, &rootMetadata)
        }
        if rootResult == 0 {
            guard (rootMetadata.st_mode & S_IFMT) == S_IFDIR else {
                throw DirectDownloadError.invalidOutputDirectory
            }
            return
        }

        let rootError = errno
        guard rootError == ENOENT else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(rootError))
        }

        // mkdir creates only the final component and never follows a dangling symlink.
        let createResult = downloadsDirectoryURL.path.withCString {
            Darwin.mkdir($0, mode_t(0o755))
        }
        if createResult == 0 {
            return
        }

        let createError = errno
        if createError == EEXIST, isRealDirectory(at: downloadsDirectoryURL) {
            // Another task created the real Downloads directory concurrently.
            return
        }
        if createError == EEXIST {
            throw DirectDownloadError.invalidOutputDirectory
        }
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(createError))
    }

    /// Atomically reserves a unique empty per-download folder. Existing directories,
    /// files, or symlinks are never reused; collisions receive a random suffix.
    static func createUniqueDirectory(
        baseName: String,
        under downloadsDirectoryURL: URL
    ) throws -> (name: String, url: URL) {
        guard !baseName.isEmpty,
              baseName != ".",
              baseName != "..",
              baseName.utf8.count <= 218,
              URL(fileURLWithPath: baseName).lastPathComponent == baseName,
              !baseName.contains("/"),
              !baseName.contains("\\") else {
            throw DirectDownloadError.invalidOutputDirectory
        }

        try ensureDownloadsDirectory(downloadsDirectoryURL)

        for attempt in 0..<16 {
            let name = attempt == 0
                ? baseName
                : "\(baseName)-\(UUID().uuidString)"
            let directory = downloadsDirectoryURL.appendingPathComponent(
                name,
                isDirectory: true
            )
            // POSIX mkdir is atomic: EEXIST means another entry already owns the name.
            let result = directory.path.withCString {
                Darwin.mkdir($0, mode_t(0o755))
            }
            if result == 0 {
                return (name, directory)
            }

            let errorCode = errno
            if errorCode == EEXIST {
                continue
            }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errorCode))
        }

        throw CocoaError(.fileWriteFileExists)
    }

    /// Removes only the empty directory reserved by this task, directly beneath Downloads.
    /// lstat rejects symlinks and rmdir cannot recursively delete untracked user files.
    static func removeIfEmpty(
        _ directoryURL: URL,
        under downloadsDirectoryURL: URL
    ) {
        let root = downloadsDirectoryURL.standardizedFileURL
        let directory = directoryURL.standardizedFileURL
        guard directory.deletingLastPathComponent().path == root.path,
              isRealDirectory(at: root),
              isRealDirectory(at: directory) else {
            return
        }

        // rmdir succeeds only if the directory is still empty at the instant of removal.
        _ = directory.path.withCString { Darwin.rmdir($0) }
    }
}
/// Executes Steam anonymous tasks. It never accepts records from another source.
@MainActor
struct SteamAnonymousDownloadTaskHandler: DownloadTaskSourceHandler {
    var sourceKind: WorkshopSourceKind { .steamAnonymous }
    private let steamClient: SteamWorkshopClient
    private let downloadManager: DownloadManager
    private let historyStore: DownloadHistoryStore
    private let fileManager: FileManager

    init(
        steamClient: SteamWorkshopClient = SteamWorkshopClient(),
        downloadManager: DownloadManager = DownloadManager(),
        historyStore: DownloadHistoryStore = DownloadHistoryStore(),
        fileManager: FileManager = .default
    ) {
        self.steamClient = steamClient
        self.downloadManager = downloadManager
        self.historyStore = historyStore
        self.fileManager = fileManager
    }

    func execute(
        _ record: DownloadTaskRecord,
        progress: @escaping @MainActor @Sendable (WorkshopDownloadProgress) -> Void
    ) async throws -> DownloadTaskExecutionResult {
        guard record.source == sourceKind,
              let appID = record.appID,
              UInt32(appID).map({ $0 > 0 }) == true,
              let publishedFileID = record.publishedFileID,
              UInt64(publishedFileID).map({ $0 > 0 }) == true,
              record.sourceItemID == publishedFileID else {
            throw DownloadTaskExecutionError.invalidTask
        }
        guard record.method != .other else {
            throw DownloadTaskExecutionError.unsupportedMethod
        }
        try historyStore.ensureCanRecord()

        progress(.init(phase: .resolvingItemDetails))
        let item = try await steamClient.fetchDetails(
            appID: appID,
            publishedFileID: publishedFileID
        )
        try Task.checkCancellation()

        let fileURLs: [URL]
        let completionMessage: String
        switch record.method {
        case .directFile:
            guard let remoteURL = item.fileURL else {
                throw DownloadTaskExecutionError.directFileUnavailable
            }
            progress(.init(phase: .downloadingDirectFile))
            let documentsDirectory = try fileManager.url(
                for: .documentDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
            let downloadsDirectory = documentsDirectory.appendingPathComponent(
                "Downloads",
                isDirectory: true
            )
            let baseDirectoryName = WorkshopOutputDirectoryName.make(
                title: item.title,
                publishedFileID: item.publishedFileID
            )
            let (outputDirectoryName, outputDirectory) = try DownloadOutputDirectoryCleanup.createUniqueDirectory(
                baseName: baseDirectoryName,
                under: downloadsDirectory
            )
            let savedURL: URL
            do {
                savedURL = try await downloadManager.download(
                    from: remoteURL,
                    suggestedFileName: item.fileName,
                    outputDirectoryName: outputDirectoryName,
                    expectedFileSizeBytes: item.fileSize,
                    redirectPolicy: .httpsOnly,
                    progress: progress
                )
            } catch {
                removeEmptyOutputDirectory(at: outputDirectory)
                throw error
            }
            fileURLs = [savedURL]
            completionMessage = "下载完成，文件已保存到 Documents/Downloads/\(outputDirectoryName)/。"

        case .steamPipe:
            let selectedManifestID = record.steamManifestID ?? item.manifestID
            let selectedBranch = record.steamBranch ?? "public"
            guard let consumerAppID = item.consumerAppID,
                  let manifestID = selectedManifestID else {
                throw DownloadTaskExecutionError.steamPipeUnavailable
            }

            let requestedAppID = UInt32(item.appID)
            let appIDMatchesConsumer = requestedAppID != nil && requestedAppID == consumerAppID
            SteamDiagnosticLog.shared.append(
                "SteamPipe task: starting PublishedFileID=\(item.publishedFileID), requestedAppID=\(item.appID), consumerAppID=\(consumerAppID), appIDMatchesConsumer=\(appIDMatchesConsumer), manifestID=\(manifestID), branch=\(selectedBranch)."
            )
            progress(.init(phase: .resolvingWorkshopDepot))
            SteamDiagnosticLog.shared.append("SteamPipe task: resolving Workshop depot through public AppInfo.")
            let resolvedWorkshopDepotID = try await SteamCMAnonymousClient()
                .requestWorkshopDepotID(appID: consumerAppID)
            try Task.checkCancellation()
            let workshopDepotID = resolvedWorkshopDepotID ?? consumerAppID
            SteamDiagnosticLog.shared.append(
                "SteamPipe UGC request mapping: requestedAppID=\(item.appID), consumerAppID=\(consumerAppID), resolvedWorkshopDepotID=\(resolvedWorkshopDepotID.map(String.init) ?? "fallback"), effectiveDepotID=\(workshopDepotID), manifestID=\(manifestID), branch=\(selectedBranch), appIDMatchesConsumer=\(appIDMatchesConsumer), depotMatchesConsumer=\(workshopDepotID == consumerAppID)."
            )

            let documentsDirectory = try fileManager.url(
                for: .documentDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
            let downloadsDirectory = documentsDirectory.appendingPathComponent(
                "Downloads",
                isDirectory: true
            )
            let (_, itemDirectory) = try DownloadOutputDirectoryCleanup.createUniqueDirectory(
                baseName: WorkshopOutputDirectoryName.make(
                    title: item.title,
                    publishedFileID: item.publishedFileID
                ),
                under: downloadsDirectory
            )

            do {
                fileURLs = try await SteamContentDirectoryClient().downloadAndSaveDepot(
                    appID: consumerAppID,
                    depotID: workshopDepotID,
                    manifestID: manifestID,
                    to: itemDirectory,
                    branch: selectedBranch,
                    cmClient: SteamCMAnonymousClient(accountSession: SteamAccountSessionVault.shared.current()),
                    progress: progress
                )
            } catch {
                removeEmptyOutputDirectory(at: itemDirectory)
                throw error
            }
            completionMessage = "SteamPipe 下载完成，已保存 \(fileURLs.count) 个文件。目录：Downloads/\(itemDirectory.lastPathComponent)"

        case .other:
            throw DownloadTaskExecutionError.unsupportedMethod
        }

        let historyManifestID = record.method == .steamPipe
            ? (record.steamManifestID ?? item.manifestID)
            : item.manifestID
        let historyWarning = recordCompletedDownload(
            taskID: record.id,
            for: item,
            method: record.method,
            manifestID: historyManifestID,
            fileURLs: fileURLs
        )
        let statusMessage: String
        if let historyWarning {
            let prefix = record.method == .steamPipe ? "SteamPipe 下载完成" : "下载完成"
            statusMessage = "\(prefix)，但历史记录保存失败：\(historyWarning)"
        } else {
            statusMessage = completionMessage
        }

        return DownloadTaskExecutionResult(
            fileURLs: fileURLs,
            method: record.method,
            statusMessage: statusMessage,
            historyPersistenceWarning: historyWarning == nil ? nil : DownloadTaskExecutionResult.historyPersistenceWarningMessage
        )
    }

    private func removeEmptyOutputDirectory(at directory: URL) {
        guard let documents = try? fileManager.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        ) else {
            return
        }
        let downloads = documents.appendingPathComponent("Downloads", isDirectory: true)
        DownloadOutputDirectoryCleanup.removeIfEmpty(
            directory,
            under: downloads
        )
    }

    private func recordCompletedDownload(
        taskID: UUID,
        for item: SteamWorkshopItemDetails,
        method: DownloadHistoryMethod,
        manifestID: UInt64?,
        fileURLs: [URL]
    ) -> String? {
        do {
            let documentsDirectory = try fileManager.url(
                for: .documentDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
            _ = try historyStore.record(
                source: .steamAnonymous,
                sourceItemID: item.publishedFileID,
                title: item.title,
                version: DownloadHistoryRevisionToken.steam(
                    manifestID: manifestID,
                    updatedAtEpochSeconds: item.timeUpdated
                ),
                appID: item.appID,
                publishedFileID: item.publishedFileID,
                taskID: taskID,
                method: method,
                fileURLs: fileURLs,
                documentsDirectory: documentsDirectory
            )
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}

/// Dispatches persisted tasks to the first registered handler for their source kind.
/// Unregistered sources fail explicitly and are never sent to the Steam handler.
@MainActor
struct DownloadTaskExecutor {
    private let handlers: [WorkshopSourceKind: any DownloadTaskSourceHandler]

    init(handlers: [any DownloadTaskSourceHandler]? = nil) {
        let configuredHandlers = handlers ?? [SteamAnonymousDownloadTaskHandler(), SupplyStationDownloadTaskHandler()]
        var registered: [WorkshopSourceKind: any DownloadTaskSourceHandler] = [:]
        for handler in configuredHandlers where registered[handler.sourceKind] == nil {
            registered[handler.sourceKind] = handler
        }
        self.handlers = registered
    }

    func supports(source: WorkshopSourceKind) -> Bool {
        handlers[source] != nil
    }

    func execute(
        _ record: DownloadTaskRecord,
        progress: @escaping @MainActor @Sendable (WorkshopDownloadProgress) -> Void
    ) async throws -> DownloadTaskExecutionResult {
        guard let handler = handlers[record.source] else {
            throw DownloadTaskExecutionError.sourceUnavailable(record.source)
        }
        return try await handler.execute(record, progress: progress)
    }
}
