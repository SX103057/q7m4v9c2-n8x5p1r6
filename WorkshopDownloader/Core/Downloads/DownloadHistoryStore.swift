import Darwin
import Foundation

enum DownloadHistoryMethod: String, Codable {
    case directFile
    case steamPipe
    case other
}

extension WorkshopSourceKind {
    var displayName: String {
        switch self {
        case .supplyStation: return "尖塔补给站"
        case .steamAnonymous: return "Steam 工坊"
        case .importedFile: return "本地文件"
        }
    }
}

// Source-qualified revision helpers are kept beside the history schema so the
// persisted `version` field remains backward-compatible and optional.
enum DownloadHistoryRevisionComparison: Equatable {
    case updateAvailable
    case current
    case unknown
}

/// Compact, source-qualified version baselines for completed downloads.
/// Tokens are persisted in DownloadHistoryEntry.version; no URL or credential is stored.
enum DownloadHistoryRevisionToken {
    private enum Payload {
        case steam(manifestID: UInt64?, updatedAtEpochSeconds: Int64?)
        case supplyStation(manifestID: UInt64?, contentVersion: String?, versionID: String?)
    }

    static func steam(
        manifestID: UInt64?,
        updatedAtEpochSeconds: Int64?
    ) -> String? {
        let validManifestID = manifestID.flatMap { $0 > 0 ? $0 : nil }
        let validUpdatedAt = updatedAtEpochSeconds.flatMap { $0 > 0 ? $0 : nil }
        guard validManifestID != nil || validUpdatedAt != nil else { return nil }

        let manifestField = validManifestID.map(String.init) ?? "-"
        let updatedField = validUpdatedAt.map(String.init) ?? "-"
        return "wrev1|steam|\(manifestField)|\(updatedField)"
    }

    static func supplyStation(
        contentVersion: String?,
        manifestID: UInt64?,
        versionID: String? = nil
    ) -> String? {
        let validManifestID = manifestID.flatMap { $0 > 0 ? $0 : nil }
        let contentVersionField = encodeOpaqueVersionField(contentVersion) ?? "-"
        let versionIDField = encodeOpaqueVersionField(versionID) ?? "-"
        guard validManifestID != nil
                || contentVersionField != "-"
                || versionIDField != "-" else {
            return nil
        }

        let manifestField = validManifestID.map(String.init) ?? "-"
        let token = "wrev2|supplyStation|\(manifestField)|\(contentVersionField)|\(versionIDField)"
        return token.utf8.count <= 192 ? token : nil
    }

    private static func encodeOpaqueVersionField(_ value: String?) -> String? {
        guard let value else { return nil }
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty,
              normalized.utf8.count <= 48,
              !normalized.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            return nil
        }
        return Data(normalized.utf8).base64EncodedString()
    }

    /// Returns nil for malformed input and .some(nil) for the explicit empty marker.
    private static func decodeOpaqueVersionField(_ field: String) -> String?? {
        if field == "-" { return .some(nil) }
        guard let data = Data(base64Encoded: field),
              let value = String(data: data, encoding: .utf8),
              !value.isEmpty,
              value.utf8.count <= 48,
              !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            return nil
        }
        return .some(value)
    }

    static func compare(
        saved: String?,
        remote: String?,
        source: WorkshopSourceKind
    ) -> DownloadHistoryRevisionComparison {
        guard let savedPayload = parse(saved),
              let remotePayload = parse(remote) else {
            return .unknown
        }

        switch (savedPayload, remotePayload, source) {
        case let (.steam(savedManifest, savedTime), .steam(remoteManifest, remoteTime), .steamAnonymous):
            // hcontent_file is the primary content identity when it was captured at download time.
            if let savedManifest {
                if let remoteManifest {
                    return savedManifest == remoteManifest ? .current : .updateAvailable
                }
                // A newer update watermark is useful evidence of change, but an unchanged or
                // older watermark cannot replace the missing content identity.
                if let savedTime, let remoteTime, remoteTime > savedTime {
                    return .updateAvailable
                }
                return .unknown
            }
            // Older/partial records without hcontent_file can use the remote update watermark.
            if let savedTime, let remoteTime {
                return remoteTime > savedTime ? .updateAvailable : .current
            }
            return .unknown

        case let (
            .supplyStation(savedManifest, savedContentVersion, savedVersionID),
            .supplyStation(remoteManifest, remoteContentVersion, remoteVersionID),
            .supplyStation
        ):
            var comparableFieldFound = false
            var savedIdentityFieldMissingRemotely = false

            if let savedManifest {
                if let remoteManifest {
                    comparableFieldFound = true
                    if savedManifest != remoteManifest { return .updateAvailable }
                } else {
                    savedIdentityFieldMissingRemotely = true
                }
            }
            if let savedContentVersion {
                if let remoteContentVersion {
                    comparableFieldFound = true
                    if savedContentVersion != remoteContentVersion { return .updateAvailable }
                } else {
                    savedIdentityFieldMissingRemotely = true
                }
            }
            if let savedVersionID {
                if let remoteVersionID {
                    comparableFieldFound = true
                    if savedVersionID != remoteVersionID { return .updateAvailable }
                } else {
                    savedIdentityFieldMissingRemotely = true
                }
            }

            if savedIdentityFieldMissingRemotely { return .unknown }
            return comparableFieldFound ? .current : .unknown

        default:
            return .unknown
        }
    }

    private static func parse(_ token: String?) -> Payload? {
        guard let token, token.utf8.count <= 192 else { return nil }
        let fields = token.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard fields.count >= 4 else { return nil }

        let manifestID: UInt64?
        if fields[2] == "-" {
            manifestID = nil
        } else if let value = UInt64(fields[2]), value > 0 {
            manifestID = value
        } else {
            return nil
        }

        switch (fields[0], fields[1], fields.count) {
        case ("wrev1", "steam", 4):
            let updatedAt: Int64?
            if fields[3] == "-" {
                updatedAt = nil
            } else if let value = Int64(fields[3]), value > 0 {
                updatedAt = value
            } else {
                return nil
            }
            guard manifestID != nil || updatedAt != nil else { return nil }
            return .steam(manifestID: manifestID, updatedAtEpochSeconds: updatedAt)

        case ("wrev1", "supplyStation", 4):
            guard let contentVersion = decodeOpaqueVersionField(fields[3]) else { return nil }
            guard manifestID != nil || contentVersion != nil else { return nil }
            return .supplyStation(
                manifestID: manifestID,
                contentVersion: contentVersion,
                versionID: nil
            )

        case ("wrev2", "supplyStation", 5):
            guard let contentVersion = decodeOpaqueVersionField(fields[3]),
                  let versionID = decodeOpaqueVersionField(fields[4]) else {
                return nil
            }
            guard manifestID != nil || contentVersion != nil || versionID != nil else { return nil }
            return .supplyStation(
                manifestID: manifestID,
                contentVersion: contentVersion,
                versionID: versionID
            )

        default:
            return nil
        }
    }
}

struct DownloadHistoryEntry: Identifiable, Codable, Equatable {
    let id: UUID
    let downloadTaskID: UUID?
    let source: WorkshopSourceKind
    let sourceItemID: String
    let title: String
    let gameName: String?
    let authorName: String?
    let version: String?
    let appID: String?
    let publishedFileID: String?
    let method: DownloadHistoryMethod
    let relativePaths: [String]
    let totalBytes: Int64
    let completedAt: Date

    var fileCount: Int { relativePaths.count }
}

struct DownloadPrerequisiteResolution {
    let missingItems: [SteamWorkshopRequiredItem]
    let queuedItems: [SteamWorkshopRequiredItem]
}

/// A prerequisite is locally available only when a completed history entry still
/// resolves every file recorded for that Workshop item. Queued/running work is
/// reported separately so the caller can append the parent after that work.
struct WorkshopPrerequisiteGraphExpansion {
    let orderedItems: [SteamWorkshopRequiredItem]
    let unresolvedItems: [SteamWorkshopRequiredItem]
    let deadlineReached: Bool
}

enum WorkshopPrerequisiteGraphError: LocalizedError {
    case depthLimit
    case itemLimit

    var errorDescription: String? {
        switch self {
        case .depthLimit: return "前置 Mod 依赖层级超过安全上限，已停止展开。"
        case .itemLimit: return "前置 Mod 数量超过安全上限，已停止展开。"
        }
    }
}

/// Expands RequiredItems in post-order with duplicate and cycle protection.
/// Missing metadata is preserved as unresolved rather than silently treated as an empty list.
enum WorkshopPrerequisiteGraphExpander {
    static func expand(
        rootPublishedFileID: String,
        initialItems: [SteamWorkshopRequiredItem],
        maximumDepth: Int = 8,
        maximumItems: Int = 100,
        maximumConcurrentRequests: Int = 4,
        totalTimeoutInterval: TimeInterval = 60,
        fetchRequiredItems: @escaping @Sendable (String, TimeInterval) async -> [SteamWorkshopRequiredItem]?
    ) async throws -> WorkshopPrerequisiteGraphExpansion {
        var rootID: String?
        if let numericRootID = UInt64(rootPublishedFileID), numericRootID > 0 {
            rootID = String(numericRootID)
        }

        let boundedTotalTimeout = min(max(totalTimeoutInterval, 0), 180)
        let deadline = ProcessInfo.processInfo.systemUptime + boundedTotalTimeout
        var deadlineReached = false

        // Fetch the graph breadth-first with bounded concurrency. This only changes
        // request scheduling; the final order is reconstructed separately with DFS.
        var discoveredIDs = Set<String>()
        if let rootID { discoveredIDs.insert(rootID) }
        var itemByID: [String: SteamWorkshopRequiredItem] = [:]
        var childrenByID: [String: [SteamWorkshopRequiredItem]] = [:]
        var unresolvedIDs = Set<String>()
        var frontier = initialItems
        var depth = 1

        while !frontier.isEmpty {
            guard depth <= maximumDepth else {
                throw WorkshopPrerequisiteGraphError.depthLimit
            }

            var batch: [SteamWorkshopRequiredItem] = []
            for item in frontier {
                guard let numericID = UInt64(item.publishedFileID), numericID > 0 else { continue }
                let normalizedID = String(numericID)
                guard discoveredIDs.insert(normalizedID).inserted else { continue }
                guard discoveredIDs.count - (rootID == nil ? 0 : 1) <= maximumItems else {
                    throw WorkshopPrerequisiteGraphError.itemLimit
                }
                let normalizedItem = SteamWorkshopRequiredItem(
                    publishedFileID: normalizedID,
                    title: item.title
                )
                itemByID[normalizedID] = normalizedItem
                batch.append(normalizedItem)
            }
            guard !batch.isEmpty else { break }

            let concurrency = max(1, maximumConcurrentRequests)
            var batchStart = 0
            var leftUnqueriedInBatch = false
            while batchStart < batch.count {
                let remainingBudget = deadline - ProcessInfo.processInfo.systemUptime
                guard remainingBudget >= 1 else {
                    unresolvedIDs.formUnion(
                        batch[batchStart...].map(\.publishedFileID)
                    )
                    leftUnqueriedInBatch = true
                    break
                }

                let requestBudget = remainingBudget
                let batchEnd = min(batchStart + concurrency, batch.count)
                let requestBatch = Array(batch[batchStart..<batchEnd])
                let responses = await withTaskGroup(
                    of: (String, [SteamWorkshopRequiredItem]?).self
                ) { group in
                    for item in requestBatch {
                        group.addTask {
                            (
                                item.publishedFileID,
                                await fetchRequiredItems(item.publishedFileID, requestBudget)
                            )
                        }
                    }
                    var collected: [(String, [SteamWorkshopRequiredItem]?)] = []
                    for await response in group {
                        collected.append(response)
                    }
                    return collected
                }
                let responseByID = Dictionary(uniqueKeysWithValues: responses)

                // Iterate in the original batch order, not task completion order.
                for item in requestBatch {
                    guard let response = responseByID[item.publishedFileID] else { continue }
                    if let children = response {
                        childrenByID[item.publishedFileID] = children
                        if depth >= maximumDepth && !children.isEmpty {
                            throw WorkshopPrerequisiteGraphError.depthLimit
                        }
                    } else {
                        unresolvedIDs.insert(item.publishedFileID)
                    }
                }
                batchStart = batchEnd
                if batchStart < batch.count,
                   deadline - ProcessInfo.processInfo.systemUptime < 1 {
                    unresolvedIDs.formUnion(
                        batch[batchStart...].map(\.publishedFileID)
                    )
                    leftUnqueriedInBatch = true
                    break
                }
            }

            var nextFrontier: [SteamWorkshopRequiredItem] = []
            for item in batch {
                nextFrontier.append(contentsOf: childrenByID[item.publishedFileID] ?? [])
            }

            let remainingBudget = deadline - ProcessInfo.processInfo.systemUptime
            let batchHasUnresolvedItems = batch.contains {
                unresolvedIDs.contains($0.publishedFileID)
            }
            let hasUnqueriedNextFrontier = nextFrontier.contains { item in
                guard let numericID = UInt64(item.publishedFileID), numericID > 0 else {
                    return false
                }
                let normalizedID = String(numericID)
                return normalizedID != rootID && childrenByID[normalizedID] == nil
            }
            if leftUnqueriedInBatch
                || (remainingBudget < 1 && (batchHasUnresolvedItems || hasUnqueriedNextFrontier)) {
                deadlineReached = true
                // Preserve child IDs already discovered from successful responses.
                // Their own RequiredItems lists remain unverified because no time
                // is left to query them.
                for item in nextFrontier {
                    guard let numericID = UInt64(item.publishedFileID), numericID > 0 else {
                        continue
                    }
                    let normalizedID = String(numericID)
                    guard normalizedID != rootID else { continue }
                    if discoveredIDs.insert(normalizedID).inserted {
                        guard discoveredIDs.count - (rootID == nil ? 0 : 1) <= maximumItems else {
                            throw WorkshopPrerequisiteGraphError.itemLimit
                        }
                        itemByID[normalizedID] = SteamWorkshopRequiredItem(
                            publishedFileID: normalizedID,
                            title: item.title
                        )
                    }
                    if childrenByID[normalizedID] == nil {
                        unresolvedIDs.insert(normalizedID)
                    }
                }
                break
            }

            frontier = nextFrontier
            depth += 1
        }

        // Rebuild a stable post-order traversal. Cross-links between siblings and
        // cycles are handled here after the complete reachable graph is known.
        var visiting = Set<String>()
        var visited = Set<String>()
        var orderedItems: [SteamWorkshopRequiredItem] = []
        var unresolvedItems: [SteamWorkshopRequiredItem] = []

        func visit(_ item: SteamWorkshopRequiredItem, depth: Int) throws {
            guard depth <= maximumDepth else {
                throw WorkshopPrerequisiteGraphError.depthLimit
            }
            guard let numericID = UInt64(item.publishedFileID), numericID > 0 else { return }
            let normalizedID = String(numericID)
            if normalizedID == rootID { return }
            guard !visited.contains(normalizedID),
                  visiting.insert(normalizedID).inserted else {
                return
            }

            let normalizedItem = itemByID[normalizedID] ?? SteamWorkshopRequiredItem(
                publishedFileID: normalizedID,
                title: item.title
            )
            for child in childrenByID[normalizedID] ?? [] {
                try visit(child, depth: depth + 1)
            }
            if unresolvedIDs.contains(normalizedID) {
                unresolvedItems.append(normalizedItem)
            }
            orderedItems.append(normalizedItem)
            visiting.remove(normalizedID)
            visited.insert(normalizedID)
        }

        for item in initialItems {
            try visit(item, depth: 1)
        }

        return WorkshopPrerequisiteGraphExpansion(
            orderedItems: orderedItems,
            unresolvedItems: unresolvedItems,
            deadlineReached: deadlineReached
        )
    }
}

enum DownloadPrerequisiteResolver {
    static func resolve(
        requiredItems: [SteamWorkshopRequiredItem],
        appID: String,
        source: WorkshopSourceKind,
        historyEntries: [DownloadHistoryEntry],
        taskRecords: [DownloadTaskRecord],
        documentsDirectory: URL,
        fileManager: FileManager = .default
    ) -> DownloadPrerequisiteResolution {
        var seen = Set<String>()
        var missing: [SteamWorkshopRequiredItem] = []
        var queued: [SteamWorkshopRequiredItem] = []

        for item in requiredItems {
            guard let numericID = UInt64(item.publishedFileID), numericID > 0,
                  seen.insert(item.publishedFileID).inserted else {
                continue
            }

            let isAvailable = historyEntries.contains { entry in
                guard entry.source == source,
                      entry.appID == appID,
                      entry.publishedFileID == item.publishedFileID,
                      !entry.relativePaths.isEmpty else {
                    return false
                }
                return entry.relativePaths.allSatisfy {
                    DownloadHistoryStore.existingFileURL(
                        for: $0,
                        documentsDirectory: documentsDirectory,
                        fileManager: fileManager
                    ) != nil
                }
            }
            if isAvailable {
                continue
            }

            let isQueued = taskRecords.contains { task in
                task.source == source
                    && task.appID == appID
                    && task.publishedFileID == item.publishedFileID
                    && (task.status == .queued || task.status == .running)
            }
            if isQueued {
                queued.append(item)
            } else {
                missing.append(item)
            }
        }

        return DownloadPrerequisiteResolution(
            missingItems: missing,
            queuedItems: queued
        )
    }
}

enum DownloadHistoryStoreError: LocalizedError {
    case storageUnavailable
    case fileOutsideDocuments
    case fileMissing
    case fileDeletionFailed
    case directoryCleanupFailed
    case invalidRecord
    case capacityReached(Int)
    case storeTooLarge

    var errorDescription: String? {
        switch self {
        case .storageUnavailable:
            return "无法访问应用下载历史目录。"
        case .fileOutsideDocuments:
            return "下载文件不在应用 Documents 目录内，未写入历史记录。"
        case .fileMissing:
            return "下载文件不存在或不是普通文件，未写入历史记录。"
        case .fileDeletionFailed:
            return "删除本地下载文件失败；历史记录已保留，请检查文件状态后重试。"
        case .directoryCleanupFailed:
            return "清理下载文件夹失败；历史记录已保留，请重试。"
        case .invalidRecord:
            return "下载历史记录格式无效。"
        case .capacityReached(let maximum):
            return "下载历史已达到上限（\(maximum) 条）。请先删除不再需要的历史记录；删除记录会同时删除对应的本地文件。"
        case .storeTooLarge:
            return "下载历史文件超过允许大小，未覆盖原记录。"
        }
    }
}

private struct PendingDownloadHistoryDeletion: Codable {
    let entryID: UUID
    let relativePaths: [String]
}

/// Persists completed downloads in Application Support.
/// Only relative paths inside Documents are stored, never absolute sandbox paths or URLs with tokens.
struct DownloadHistoryStore {
    private let fileManager: FileManager
    private let directoryURL: URL?
    private let maximumEntries: Int
    private let maximumStoreBytes: Int
    private let atomicWrite: (Data, URL) throws -> Void

    init(
        fileManager: FileManager = .default,
        directoryURL: URL? = nil,
        maximumEntries: Int = 100,
        maximumStoreBytes: Int = 1_048_576,
        atomicWrite: @escaping (Data, URL) throws -> Void = { data, url in
            try data.write(to: url, options: .atomic)
        }
    ) {
        self.fileManager = fileManager
        self.directoryURL = directoryURL
        self.maximumEntries = min(500, max(1, maximumEntries))
        self.maximumStoreBytes = min(4_194_304, max(1_024, maximumStoreBytes))
        self.atomicWrite = atomicWrite
    }

    /// Reads history and finishes an interrupted deletion before exposing the index.
    /// Callers operating with an injected Documents directory should pass it explicitly;
    /// production callers use the app's standard Documents directory.
    func load(documentsDirectory: URL? = nil) throws -> [DownloadHistoryEntry] {
        let entries = try loadEntries()
        guard let pendingDeletion = try loadPendingDeletion() else {
            return entries
        }

        let recoveryDocumentsDirectory: URL
        if let documentsDirectory {
            recoveryDocumentsDirectory = documentsDirectory
        } else {
            recoveryDocumentsDirectory = try defaultDocumentsDirectoryURL()
        }

        _ = try finishPendingDeletion(
            pendingDeletion,
            entries: entries,
            documentsDirectory: recoveryDocumentsDirectory
        )
        return try loadEntries()
    }

    private func loadEntries() throws -> [DownloadHistoryEntry] {
        let storeURL = try historyFileURL()
        guard fileManager.fileExists(atPath: storeURL.path) else { return [] }

        let attributes = try fileManager.attributesOfItem(atPath: storeURL.path)
        guard let number = attributes[.size] as? NSNumber else {
            throw DownloadHistoryStoreError.invalidRecord
        }
        let byteCount = number.intValue
        guard byteCount >= 0, byteCount <= maximumStoreBytes else {
            throw DownloadHistoryStoreError.storeTooLarge
        }

        let data = try Data(contentsOf: storeURL, options: .mappedIfSafe)
        guard data.count <= maximumStoreBytes else {
            throw DownloadHistoryStoreError.storeTooLarge
        }

        let entries: [DownloadHistoryEntry]
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            entries = try decoder.decode([DownloadHistoryEntry].self, from: data)
        } catch {
            throw DownloadHistoryStoreError.invalidRecord
        }

        guard entries.count <= 500,
              entries.allSatisfy(Self.isValidEntry) else {
            throw DownloadHistoryStoreError.invalidRecord
        }

        // Preserve every stored entry even when a caller configures a lower
        // maximumEntries value. Capacity limits may block new downloads, but must
        // never hide or silently discard previously recorded downloads.
        return entries.sorted { $0.completedAt > $1.completedAt }
    }

    /// Fail before network transfer when the completed-download index is full.
    /// Deleting a history entry also deletes its tracked local files, so the user
    /// must make that decision explicitly in the history UI.
    func ensureCanRecord() throws {
        try ensureCapacity(try load().count)
    }

    private func ensureCapacity(_ currentCount: Int) throws {
        guard currentCount < maximumEntries else {
            throw DownloadHistoryStoreError.capacityReached(maximumEntries)
        }
    }

    @discardableResult
    func record(
        source: WorkshopSourceKind,
        sourceItemID: String,
        title: String,
        gameName: String? = nil,
        authorName: String? = nil,
        version: String? = nil,
        appID: String? = nil,
        publishedFileID: String? = nil,
        taskID: UUID? = nil,
        method: DownloadHistoryMethod,
        fileURLs: [URL],
        documentsDirectory: URL,
        completedAt: Date = Date()
    ) throws -> [DownloadHistoryEntry] {
        let cleanSourceItemID = sourceItemID.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidText(cleanSourceItemID, maximumBytes: 256),
              Self.isValidText(cleanTitle, maximumBytes: 512),
              Self.isOptionalTextValid(gameName, maximumBytes: 256),
              Self.isOptionalTextValid(authorName, maximumBytes: 256),
              Self.isOptionalTextValid(version, maximumBytes: 192),
              fileURLs.count > 0,
              fileURLs.count <= 10_000,
              (appID == nil) == (publishedFileID == nil),
              appID.map({ UInt32($0) != nil && !$0.isEmpty }) ?? true,
              publishedFileID.map({ UInt64($0) != nil && !$0.isEmpty }) ?? true else {
            throw DownloadHistoryStoreError.invalidRecord
        }

        if source == .steamAnonymous, appID == nil || publishedFileID == nil {
            throw DownloadHistoryStoreError.invalidRecord
        }

        // Check capacity before inspecting output files. Callers also preflight
        // this before starting a network request; this is the final race-safe guard.
        var entries = try load(documentsDirectory: documentsDirectory)
        try ensureCapacity(entries.count)

        var relativePaths: [String] = []
        var totalBytes: Int64 = 0
        for fileURL in fileURLs {
            let (relativePath, fileSize) = try Self.relativeFileInfo(
                for: fileURL,
                documentsDirectory: documentsDirectory,
                fileManager: fileManager
            )
            relativePaths.append(relativePath)
            let (nextTotal, overflow) = totalBytes.addingReportingOverflow(fileSize)
            guard !overflow else {
                throw DownloadHistoryStoreError.invalidRecord
            }
            totalBytes = nextTotal
        }

        guard Set(relativePaths).count == relativePaths.count else {
            throw DownloadHistoryStoreError.invalidRecord
        }

        let entry = DownloadHistoryEntry(
            id: UUID(),
            downloadTaskID: taskID,
            source: source,
            sourceItemID: cleanSourceItemID,
            title: cleanTitle,
            gameName: Self.cleanOptionalText(gameName),
            authorName: Self.cleanOptionalText(authorName),
            version: Self.cleanOptionalText(version),
            appID: appID,
            publishedFileID: publishedFileID,
            method: method,
            relativePaths: relativePaths,
            totalBytes: totalBytes,
            completedAt: completedAt
        )
        guard Self.isValidEntry(entry) else {
            throw DownloadHistoryStoreError.invalidRecord
        }

        entries.insert(entry, at: 0)
        let sortedEntries = entries.sorted { $0.completedAt > $1.completedAt }
        try save(sortedEntries)
        return sortedEntries
    }

    /// Deletion is a recoverable transaction: persist intent first, then remove files,
    /// update the index, and finally clear the journal. A failed phase is replayed by load().
    func remove(
        id: UUID,
        documentsDirectory: URL
    ) throws -> [DownloadHistoryEntry] {
        let entries = try load(documentsDirectory: documentsDirectory)
        guard let entry = entries.first(where: { $0.id == id }) else {
            return entries
        }

        let pendingDeletion = PendingDownloadHistoryDeletion(
            entryID: entry.id,
            relativePaths: entry.relativePaths
        )
        try savePendingDeletion(pendingDeletion)

        return try finishPendingDeletion(
            pendingDeletion,
            entries: entries,
            documentsDirectory: documentsDirectory
        )
    }

    static func isSafeRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty,
              path.utf8.count <= 2_048,
              !path.hasPrefix("/"),
              !path.hasSuffix("/"),
              !path.contains("\\"),
              !path.contains("\0") else {
            return false
        }

        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        return !components.isEmpty && components.allSatisfy {
            !$0.isEmpty && $0 != "." && $0 != ".."
        }
    }

    /// Resolves a stored path only when every component is a real directory/file beneath Documents.
    /// lstat is used instead of resolving symlinks: even an in-container link must not redirect
    /// history deletion or file sharing to another download's file.
    static func existingFileURL(
        for relativePath: String,
        documentsDirectory: URL,
        fileManager: FileManager = .default
    ) -> URL? {
        guard isSafeRelativePath(relativePath) else { return nil }

        let root = documentsDirectory.standardizedFileURL.resolvingSymlinksInPath()
        let rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.isEmpty else { return nil }

        var current = root
        for (index, component) in components.enumerated() {
            let isLast = index == components.count - 1
            current.appendPathComponent(String(component), isDirectory: !isLast)
            let candidate = current.standardizedFileURL
            guard candidate.path.hasPrefix(rootPrefix) else { return nil }

            var metadata = stat()
            let result = candidate.path.withCString { Darwin.lstat($0, &metadata) }
            guard result == 0 else { return nil }

            let itemType = metadata.st_mode & S_IFMT
            if isLast {
                guard itemType == S_IFREG else { return nil }
            } else {
                guard itemType == S_IFDIR else { return nil }
            }
            current = candidate
        }

        guard let attributes = try? fileManager.attributesOfItem(atPath: current.path),
              attributes[.type] as? FileAttributeType == .typeRegular else {
            return nil
        }
        return current
    }

    /// Removes only empty per-download folders under Documents/Downloads.
    /// POSIX rmdir is intentional: unlike FileManager.removeItem, it cannot recursively
    /// delete files that are not tracked by this history entry.
    private static func removeEmptyDownloadDirectories(
        for relativePaths: [String],
        documentsDirectory: URL
    ) throws {
        let documentsRoot = documentsDirectory.standardizedFileURL
            .resolvingSymlinksInPath()
            .standardizedFileURL
        let downloadsRoot = documentsRoot
            .appendingPathComponent("Downloads", isDirectory: true)
            .standardizedFileURL
        let downloadsRootPath = downloadsRoot.path
        let downloadsPrefix = downloadsRootPath.hasSuffix("/")
            ? downloadsRootPath
            : downloadsRootPath + "/"

        // Do not clean through a Downloads symlink, even if its target is still inside Documents.
        guard downloadsRoot.resolvingSymlinksInPath().standardizedFileURL.path == downloadsRootPath else {
            return
        }

        var directoriesByPath: [String: URL] = [:]
        for relativePath in relativePaths {
            guard isSafeRelativePath(relativePath) else { continue }
            let components = relativePath.split(separator: "/")
            // A file directly inside Downloads has no item-specific folder to remove.
            guard components.count >= 3, components[0] == "Downloads" else { continue }

            var directory = downloadsRoot
            for component in components.dropFirst().dropLast() {
                directory.appendPathComponent(String(component), isDirectory: true)
                let normalized = directory.standardizedFileURL
                guard normalized.path.hasPrefix(downloadsPrefix) else { break }
                directoriesByPath[normalized.path] = normalized
            }
        }

        let deepestFirst = directoriesByPath.values.sorted {
            $0.pathComponents.count > $1.pathComponents.count
        }
        for directory in deepestFirst {
            let normalized = directory.standardizedFileURL
            guard normalized.path.hasPrefix(downloadsPrefix),
                  normalized.resolvingSymlinksInPath().standardizedFileURL.path == normalized.path else {
                continue
            }

            var metadata = stat()
            let metadataResult = normalized.path.withCString {
                Darwin.lstat($0, &metadata)
            }
            if metadataResult != 0 {
                let errorCode = errno
                if errorCode == ENOENT { continue }
                throw DownloadHistoryStoreError.directoryCleanupFailed
            }

            // lstat must identify a real directory, not a symbolic link.
            guard (metadata.st_mode & S_IFMT) == S_IFDIR else { continue }

            let removalResult = normalized.path.withCString { Darwin.rmdir($0) }
            if removalResult == 0 { continue }

            let errorCode = errno
            // Non-empty folders may contain files not owned by this history entry; preserve them.
            if errorCode == ENOENT || errorCode == ENOTEMPTY || errorCode == EEXIST {
                continue
            }
            throw DownloadHistoryStoreError.directoryCleanupFailed
        }
    }

    private func historyFileURL() throws -> URL {
        let directory: URL
        if let directoryURL {
            directory = directoryURL
        } else if let applicationSupport = fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first {
            directory = applicationSupport.appendingPathComponent(
                "WorkshopDownloader",
                isDirectory: true
            )
        } else {
            throw DownloadHistoryStoreError.storageUnavailable
        }

        do {
            try fileManager.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
        } catch {
            throw DownloadHistoryStoreError.storageUnavailable
        }
        return directory.appendingPathComponent("download-history.json")
    }

    private func pendingDeletionFileURL() throws -> URL {
        let historyURL = try historyFileURL()
        return historyURL.deletingLastPathComponent()
            .appendingPathComponent("download-history-pending-deletion.json")
    }

    private func loadPendingDeletion() throws -> PendingDownloadHistoryDeletion? {
        let url = try pendingDeletionFileURL()
        guard fileManager.fileExists(atPath: url.path) else { return nil }

        var journalMetadata = stat()
        let journalStatus = url.path.withCString { Darwin.lstat($0, &journalMetadata) }
        guard journalStatus == 0,
              (journalMetadata.st_mode & S_IFMT) == S_IFREG else {
            throw DownloadHistoryStoreError.invalidRecord
        }

        let attributes = try fileManager.attributesOfItem(atPath: url.path)
        guard let number = attributes[.size] as? NSNumber else {
            throw DownloadHistoryStoreError.invalidRecord
        }
        let byteCount = number.intValue
        guard byteCount >= 0, byteCount <= maximumStoreBytes else {
            throw DownloadHistoryStoreError.storeTooLarge
        }

        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count <= maximumStoreBytes else {
            throw DownloadHistoryStoreError.storeTooLarge
        }

        let pendingDeletion: PendingDownloadHistoryDeletion
        do {
            pendingDeletion = try JSONDecoder().decode(
                PendingDownloadHistoryDeletion.self,
                from: data
            )
        } catch {
            throw DownloadHistoryStoreError.invalidRecord
        }
        guard Self.isValidPendingDeletion(pendingDeletion) else {
            throw DownloadHistoryStoreError.invalidRecord
        }
        return pendingDeletion
    }

    private func savePendingDeletion(_ pendingDeletion: PendingDownloadHistoryDeletion) throws {
        guard Self.isValidPendingDeletion(pendingDeletion) else {
            throw DownloadHistoryStoreError.invalidRecord
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(pendingDeletion)
        guard data.count <= maximumStoreBytes else {
            throw DownloadHistoryStoreError.storeTooLarge
        }
        try writeAtomically(data, to: pendingDeletionFileURL())
    }

    private func finishPendingDeletion(
        _ pendingDeletion: PendingDownloadHistoryDeletion,
        entries: [DownloadHistoryEntry],
        documentsDirectory: URL
    ) throws -> [DownloadHistoryEntry] {
        guard let entry = entries.first(where: { $0.id == pendingDeletion.entryID }) else {
            try clearPendingDeletion()
            return entries
        }
        guard entry.relativePaths == pendingDeletion.relativePaths else {
            throw DownloadHistoryStoreError.invalidRecord
        }

        do {
            for relativePath in pendingDeletion.relativePaths {
                guard let fileURL = Self.existingFileURL(
                    for: relativePath,
                    documentsDirectory: documentsDirectory,
                    fileManager: fileManager
                ) else {
                    // Missing files and symlinks are deliberately not followed.
                    continue
                }
                try fileManager.removeItem(at: fileURL)
            }
            try Self.removeEmptyDownloadDirectories(
                for: pendingDeletion.relativePaths,
                documentsDirectory: documentsDirectory
            )
        } catch let error as DownloadHistoryStoreError {
            throw error
        } catch {
            // The journal remains on disk so a later load can retry any partial deletion.
            throw DownloadHistoryStoreError.fileDeletionFailed
        }

        let remaining = entries.filter { $0.id != pendingDeletion.entryID }
        try save(remaining)
        // Clear only after the updated history index is safely persisted.
        try clearPendingDeletion()
        return remaining
    }

    private func clearPendingDeletion() throws {
        let url = try pendingDeletionFileURL()
        guard fileManager.fileExists(atPath: url.path) else { return }
        do {
            try fileManager.removeItem(at: url)
        } catch {
            throw DownloadHistoryStoreError.storageUnavailable
        }
    }

    private func defaultDocumentsDirectoryURL() throws -> URL {
        do {
            return try fileManager.url(
                for: .documentDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
        } catch {
            throw DownloadHistoryStoreError.storageUnavailable
        }
    }

    private func writeAtomically(_ data: Data, to url: URL) throws {
        do {
            try atomicWrite(data, url)
        } catch let error as DownloadHistoryStoreError {
            throw error
        } catch {
            throw DownloadHistoryStoreError.storageUnavailable
        }
    }

    private func save(_ entries: [DownloadHistoryEntry]) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(entries)
        guard data.count <= maximumStoreBytes else {
            throw DownloadHistoryStoreError.storeTooLarge
        }

        do {
            try writeAtomically(data, to: historyFileURL())
        } catch let error as DownloadHistoryStoreError {
            throw error
        } catch {
            throw DownloadHistoryStoreError.storageUnavailable
        }
    }

    private static func relativeFileInfo(
        for fileURL: URL,
        documentsDirectory: URL,
        fileManager: FileManager
    ) throws -> (String, Int64) {
        // Keep the caller's lexical path; resolving it first could record a symlink target.
        let root = documentsDirectory.standardizedFileURL
        let file = fileURL.standardizedFileURL
        let rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"

        guard file.path.hasPrefix(rootPrefix) else {
            throw DownloadHistoryStoreError.fileOutsideDocuments
        }

        let relative = String(file.path.dropFirst(rootPrefix.count))
        guard isSafeRelativePath(relative) else {
            throw DownloadHistoryStoreError.invalidRecord
        }

        // Reject symlinks in the file or any parent directory before recording it.
        guard let resolved = existingFileURL(
            for: relative,
            documentsDirectory: documentsDirectory,
            fileManager: fileManager
        ), let attributes = try? fileManager.attributesOfItem(atPath: resolved.path),
           attributes[.type] as? FileAttributeType == .typeRegular,
           let size = attributes[.size] as? NSNumber,
           size.int64Value >= 0 else {
            throw DownloadHistoryStoreError.fileMissing
        }
        return (relative, size.int64Value)
    }

    private static func isValidPendingDeletion(
        _ pendingDeletion: PendingDownloadHistoryDeletion
    ) -> Bool {
        !pendingDeletion.relativePaths.isEmpty
            && pendingDeletion.relativePaths.count <= 10_000
            && pendingDeletion.relativePaths.allSatisfy(isSafeRelativePath)
            && Set(pendingDeletion.relativePaths).count == pendingDeletion.relativePaths.count
    }

    private static func isValidEntry(_ entry: DownloadHistoryEntry) -> Bool {
        isValidText(entry.sourceItemID, maximumBytes: 256)
            && isValidText(entry.title, maximumBytes: 512)
            && isOptionalTextValid(entry.gameName, maximumBytes: 256)
            && isOptionalTextValid(entry.authorName, maximumBytes: 256)
            && isOptionalTextValid(entry.version, maximumBytes: 192)
            && ((entry.appID == nil && entry.publishedFileID == nil)
                || (entry.appID.flatMap { UInt32($0) } != nil
                    && entry.publishedFileID.flatMap { UInt64($0) } != nil))
            && (entry.source != .steamAnonymous
                || (entry.appID != nil && entry.publishedFileID != nil))
            && !entry.relativePaths.isEmpty
            && entry.relativePaths.count <= 10_000
            && entry.relativePaths.allSatisfy(isSafeRelativePath)
            && Set(entry.relativePaths).count == entry.relativePaths.count
            && entry.totalBytes >= 0
    }

    private static func isValidText(_ value: String, maximumBytes: Int) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && value.utf8.count <= maximumBytes
            && !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    private static func isOptionalTextValid(_ value: String?, maximumBytes: Int) -> Bool {
        guard let value else { return true }
        return value.utf8.count <= maximumBytes
            && !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    private static func cleanOptionalText(_ value: String?) -> String? {
        guard let value else { return nil }
        let cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }
}
