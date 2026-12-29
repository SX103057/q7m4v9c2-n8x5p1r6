import Foundation

enum DownloadTaskFailureKind: String, Codable, Equatable {
    case steamAuthorizationDenied
}

enum DownloadTaskStatus: String, Codable, CaseIterable {
    case queued
    case running
    case completed
    case failed
    case cancelled
    case interrupted

    var title: String {
        switch self {
        case .queued: return "等待开始"
        case .running: return "下载中"
        case .completed: return "已完成"
        case .failed: return "失败"
        case .cancelled: return "已取消"
        case .interrupted: return "已中断（需重新下载）"
        }
    }

    var isTerminal: Bool {
        self == .completed || self == .failed || self == .cancelled || self == .interrupted
    }
}

struct DownloadTaskRecord: Identifiable, Codable, Equatable {
    let id: UUID
    var queueOrder: Int64
    let source: WorkshopSourceKind
    let sourceItemID: String
    let title: String
    let appID: String?
    let publishedFileID: String?
    let method: DownloadHistoryMethod
    let createdAt: Date
    var updatedAt: Date
    var status: DownloadTaskStatus
    var attempt: Int
    var errorMessage: String?
    var failureKind: DownloadTaskFailureKind? = nil
    /// Optional, source-qualified Steam version selection. Older task records decode as nil.
    var steamBranch: String? = nil
    var steamManifestID: UInt64? = nil

    private enum CodingKeys: String, CodingKey {
        case id, queueOrder, source, sourceItemID, title
        case appID, publishedFileID, method, createdAt, updatedAt
        case status, attempt, errorMessage, failureKind, steamBranch, steamManifestID
    }
}

extension DownloadTaskRecord {
    /// Older task ledgers predate queueOrder; use zero to trigger a one-time migration in the store.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        queueOrder = try container.decodeIfPresent(Int64.self, forKey: .queueOrder) ?? 0
        source = try container.decode(WorkshopSourceKind.self, forKey: .source)
        sourceItemID = try container.decode(String.self, forKey: .sourceItemID)
        title = try container.decode(String.self, forKey: .title)
        appID = try container.decodeIfPresent(String.self, forKey: .appID)
        publishedFileID = try container.decodeIfPresent(String.self, forKey: .publishedFileID)
        method = try container.decode(DownloadHistoryMethod.self, forKey: .method)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        status = try container.decode(DownloadTaskStatus.self, forKey: .status)
        attempt = try container.decode(Int.self, forKey: .attempt)
        errorMessage = try container.decodeIfPresent(String.self, forKey: .errorMessage)
        failureKind = try container.decodeIfPresent(DownloadTaskFailureKind.self, forKey: .failureKind)
        steamBranch = try container.decodeIfPresent(String.self, forKey: .steamBranch)
        steamManifestID = try container.decodeIfPresent(UInt64.self, forKey: .steamManifestID)
    }
}

enum DownloadTaskStoreError: LocalizedError {
    case storageUnavailable
    case invalidRecord
    case taskNotFound
    case invalidTransition
    case capacityReached
    case storeTooLarge

    var errorDescription: String? {
        switch self {
        case .storageUnavailable:
            return "无法访问下载任务目录。"
        case .invalidRecord:
            return "下载任务记录格式无效。"
        case .taskNotFound:
            return "下载任务不存在。"
        case .invalidTransition:
            return "下载任务状态转换无效。"
        case .capacityReached:
            return "任务记录已满，且没有可清理的历史任务。"
        case .storeTooLarge:
            return "下载任务文件超过允许大小，未覆盖原记录。"
        }
    }
}

/// Persists item identifiers and task state only, never download URLs or Steam credentials.
struct DownloadTaskStore {
    private let fileManager: FileManager
    private let directoryURL: URL?
    private let maximumEntries: Int
    private let maximumStoreBytes: Int

    init(
        fileManager: FileManager = .default,
        directoryURL: URL? = nil,
        maximumEntries: Int = 100,
        maximumStoreBytes: Int = 1_048_576
    ) {
        self.fileManager = fileManager
        self.directoryURL = directoryURL
        self.maximumEntries = min(500, max(1, maximumEntries))
        self.maximumStoreBytes = min(4_194_304, max(1_024, maximumStoreBytes))
    }

    func load() throws -> [DownloadTaskRecord] {
        let url = try storeFileURL()
        guard fileManager.fileExists(atPath: url.path) else { return [] }

        let attributes = try fileManager.attributesOfItem(atPath: url.path)
        guard let size = attributes[.size] as? NSNumber,
              size.intValue >= 0,
              size.intValue <= maximumStoreBytes else {
            throw DownloadTaskStoreError.storeTooLarge
        }

        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count <= maximumStoreBytes else {
            throw DownloadTaskStoreError.storeTooLarge
        }

        var records: [DownloadTaskRecord]
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            records = try decoder.decode([DownloadTaskRecord].self, from: data)
        } catch {
            throw DownloadTaskStoreError.invalidRecord
        }

        guard records.count <= 500, records.allSatisfy({ $0.queueOrder >= 0 }) else {
            throw DownloadTaskStoreError.invalidRecord
        }

        // Migrate task ledgers created before queueOrder existed. createdAt preserves their
        // original insertion order; the normalized sequence is written atomically once.
        if records.contains(where: { $0.queueOrder == 0 }) {
            let legacyOrder = records.indices.sorted {
                if records[$0].createdAt == records[$1].createdAt {
                    return records[$0].id.uuidString < records[$1].id.uuidString
                }
                return records[$0].createdAt < records[$1].createdAt
            }
            for (offset, index) in legacyOrder.enumerated() {
                records[index].queueOrder = Int64(offset) + 1
            }
            guard records.allSatisfy(Self.isValidRecord) else {
                throw DownloadTaskStoreError.invalidRecord
            }
            try save(records)
        }

        guard records.allSatisfy(Self.isValidRecord) else {
            throw DownloadTaskStoreError.invalidRecord
        }
        return Self.sorted(records)
    }

    @discardableResult
    func enqueue(
        source: WorkshopSourceKind,
        sourceItemID: String,
        title: String,
        appID: String? = nil,
        publishedFileID: String? = nil,
        method: DownloadHistoryMethod,
        steamBranch: String? = nil,
        steamManifestID: UInt64? = nil,
        at date: Date = Date()
    ) throws -> DownloadTaskRecord {
        var records = try load()
        while records.count >= maximumEntries {
            guard let removableIndex = records.indices
                .filter({ index in
                    let record = records[index]
                    switch record.status {
                    case .failed, .cancelled, .interrupted:
                        return true
                    case .completed:
                        // A completed task with a history-write warning is the only
                        // remaining in-app pointer to downloaded files. Keep it until
                        // the user explicitly dismisses the warning.
                        return record.errorMessage == nil
                    case .queued, .running:
                        return false
                    }
                })
                .min(by: { records[$0].updatedAt < records[$1].updatedAt }) else {
                throw DownloadTaskStoreError.capacityReached
            }
            records.remove(at: removableIndex)
        }
        let nextQueueOrder = try Self.nextQueueOrder(after: records)
        let record = DownloadTaskRecord(
            id: UUID(),
            queueOrder: nextQueueOrder,
            source: source,
            sourceItemID: sourceItemID.trimmingCharacters(in: .whitespacesAndNewlines),
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            appID: appID,
            publishedFileID: publishedFileID,
            method: method,
            createdAt: date,
            updatedAt: date,
            status: .queued,
            attempt: 1,
            errorMessage: nil,
            steamBranch: steamBranch,
            steamManifestID: steamManifestID
        )
        guard Self.isValidRecord(record) else {
            throw DownloadTaskStoreError.invalidRecord
        }

        records.append(record)
        try save(records)
        return record
    }

    /// Returns the oldest queued task. The caller must transition it to running before awaiting work.
    func nextQueuedTask() throws -> DownloadTaskRecord? {
        try load()
            .filter { $0.status == .queued }
            .min {
                if $0.queueOrder == $1.queueOrder {
                    return $0.id.uuidString < $1.id.uuidString
                }
                return $0.queueOrder < $1.queueOrder
            }
    }

    @discardableResult
    func transition(
        id: UUID,
        to nextStatus: DownloadTaskStatus,
        errorMessage: String? = nil,
        failureKind: DownloadTaskFailureKind? = nil,
        at date: Date = Date()
    ) throws -> DownloadTaskRecord {
        var records = try load()
        guard let index = records.firstIndex(where: { $0.id == id }) else {
            throw DownloadTaskStoreError.taskNotFound
        }

        let currentStatus = records[index].status
        guard Self.isAllowedTransition(from: currentStatus, to: nextStatus) else {
            throw DownloadTaskStoreError.invalidTransition
        }

        records[index].status = nextStatus
        records[index].updatedAt = date
        if nextStatus == .queued {
            let (nextAttempt, attemptOverflow) = records[index].attempt.addingReportingOverflow(1)
            guard !attemptOverflow else { throw DownloadTaskStoreError.invalidRecord }
            records[index].attempt = nextAttempt
            records[index].queueOrder = try Self.nextQueueOrder(after: records)
        }
        records[index].errorMessage = Self.cleanError(errorMessage)
        records[index].failureKind = nextStatus == .failed ? failureKind : nil
        guard Self.isValidRecord(records[index]) else {
            throw DownloadTaskStoreError.invalidRecord
        }
        try save(records)
        return records[index]
    }

    /// Remove a terminal non-completed task record. Active work cannot be deleted from the ledger.
    @discardableResult
    func remove(id: UUID) throws -> [DownloadTaskRecord] {
        var records = try load()
        guard let index = records.firstIndex(where: { $0.id == id }) else {
            throw DownloadTaskStoreError.taskNotFound
        }
        guard records[index].status == .failed
            || records[index].status == .cancelled
            || records[index].status == .interrupted else {
            throw DownloadTaskStoreError.invalidTransition
        }
        records.remove(at: index)
        try save(records)
        return Self.sorted(records)
    }

    /// Remove a completed task record after its corresponding completed-download history is deleted.
    /// Active and non-completed records cannot be removed through this path.
    @discardableResult
    func removeCompleted(id: UUID) throws -> [DownloadTaskRecord] {
        var records = try load()
        guard let index = records.firstIndex(where: { $0.id == id }) else {
            throw DownloadTaskStoreError.taskNotFound
        }
        guard records[index].status == .completed else {
            throw DownloadTaskStoreError.invalidTransition
        }
        records.remove(at: index)
        try save(records)
        return Self.sorted(records)
    }

    /// Queued tasks are interrupted on launch. A running task is restored as completed
    /// only when its exact task ID and source-qualified Workshop identity exist in history.
    func recoverAfterRelaunch(
        historyEntries: [DownloadHistoryEntry] = [],
        at date: Date = Date()
    ) throws -> [DownloadTaskRecord] {
        var records = try load()
        var changed = false

        for index in records.indices {
            switch records[index].status {
            case .queued:
                records[index].status = .interrupted
                records[index].updatedAt = date
                records[index].errorMessage = "应用关闭时任务尚未开始；重新执行时会从头下载。"
                changed = true

            case .running:
                if Self.hasMatchingTaskHistory(for: records[index], in: historyEntries) {
                    records[index].status = .completed
                    records[index].updatedAt = date
                    records[index].errorMessage = nil
                    records[index].failureKind = nil
                } else {
                    records[index].status = .interrupted
                    records[index].updatedAt = date
                    records[index].errorMessage = "应用上次未正常完成任务；重新执行时会从头下载。"
                }
                changed = true

            case .completed, .failed, .cancelled, .interrupted:
                continue
            }
        }

        if changed { try save(records) }
        return Self.sorted(records)
    }

    private func storeFileURL() throws -> URL {
        let directory: URL
        if let directoryURL {
            directory = directoryURL
        } else if let support = fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first {
            directory = support.appendingPathComponent("WorkshopDownloader", isDirectory: true)
        } else {
            throw DownloadTaskStoreError.storageUnavailable
        }

        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw DownloadTaskStoreError.storageUnavailable
        }
        return directory.appendingPathComponent("download-tasks.json")
    }

    private func save(_ records: [DownloadTaskRecord]) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(Self.sorted(records))
        guard data.count <= maximumStoreBytes else {
            throw DownloadTaskStoreError.storeTooLarge
        }
        do {
            try data.write(to: storeFileURL(), options: .atomic)
        } catch let error as DownloadTaskStoreError {
            throw error
        } catch {
            throw DownloadTaskStoreError.storageUnavailable
        }
    }

    /// Startup recovery requires an exact task ID plus source-qualified Workshop identity.
    /// Legacy history without downloadTaskID can never be used to promote a running task.
    static func hasMatchingTaskHistory(
        for record: DownloadTaskRecord,
        in entries: [DownloadHistoryEntry]
    ) -> Bool {
        guard let appID = record.appID,
              let publishedFileID = record.publishedFileID else {
            return false
        }
        return entries.contains { entry in
            entry.downloadTaskID == record.id
                && entry.source == record.source
                && entry.sourceItemID == record.sourceItemID
                && entry.appID == appID
                && entry.publishedFileID == publishedFileID
        }
    }

    /// Completed task reconciliation must include the source as well as the Workshop IDs.
    /// Steam and Supply Station can publish the same AppID/PublishedFileID pair independently.
    static func hasMatchingHistory(
        for record: DownloadTaskRecord,
        in entries: [DownloadHistoryEntry]
    ) -> Bool {
        guard let appID = record.appID,
              let publishedFileID = record.publishedFileID else {
            return false
        }
        return entries.contains { entry in
            entry.source == record.source
                && entry.appID == appID
                && entry.publishedFileID == publishedFileID
        }
    }

    /// Only completed tasks with a matching history row can be silently reconciled away.
    /// A completed task carrying an error message represents a downloaded file whose
    /// history write failed; it must remain visible until the user dismisses that warning.
    static func shouldRemoveCompletedTaskWithoutHistory(
        _ record: DownloadTaskRecord,
        in entries: [DownloadHistoryEntry]
    ) -> Bool {
        guard record.status == .completed,
              record.errorMessage == nil else {
            return false
        }
        return !hasMatchingHistory(for: record, in: entries)
    }

    private static func nextQueueOrder(after records: [DownloadTaskRecord]) throws -> Int64 {
        let currentMaximum = records.map { $0.queueOrder }.max() ?? 0
        let (next, overflow) = currentMaximum.addingReportingOverflow(1)
        guard !overflow, next > 0 else {
            throw DownloadTaskStoreError.invalidRecord
        }
        return next
    }

    private static func sorted(_ records: [DownloadTaskRecord]) -> [DownloadTaskRecord] {
        records.sorted {
            if $0.updatedAt == $1.updatedAt { return $0.createdAt > $1.createdAt }
            return $0.updatedAt > $1.updatedAt
        }
    }

    private static func isAllowedTransition(
        from current: DownloadTaskStatus,
        to next: DownloadTaskStatus
    ) -> Bool {
        switch current {
        case .queued:
            return next == .running || next == .cancelled
        case .running:
            return next == .completed || next == .failed || next == .cancelled || next == .interrupted
        case .failed, .cancelled, .interrupted:
            return next == .queued
        case .completed:
            return false
        }
    }

    private static func isValidRecord(_ record: DownloadTaskRecord) -> Bool {
        isValidText(record.sourceItemID, maximumBytes: 256)
            && isValidText(record.title, maximumBytes: 512)
            && !containsURL(record.sourceItemID)
            && !containsURL(record.title)
            && ((record.appID == nil && record.publishedFileID == nil)
                || (record.appID.flatMap { UInt32($0) } != nil
                    && record.publishedFileID.flatMap { UInt64($0) } != nil))
            && (record.source != .steamAnonymous
                || (record.appID != nil && record.publishedFileID != nil))
            && ((record.steamBranch == nil && record.steamManifestID == nil)
                || (record.source == .steamAnonymous
                    && record.method == .steamPipe
                    && record.steamBranch.map { Self.isValidText($0, maximumBytes: 128) && !Self.containsURL($0) } == true
                    && record.steamManifestID.map { $0 > 0 } == true))
            && record.attempt >= 1
            && record.queueOrder >= 1
            && (record.errorMessage.map {
                $0.utf8.count <= 1_024
                    && !containsURL($0)
                    && !$0.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
            } ?? true)
    }

    private static func isValidText(_ value: String, maximumBytes: Int) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && value.utf8.count <= maximumBytes
            && !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    private static func containsURL(_ value: String) -> Bool {
        let lowered = value.lowercased()
        return lowered.contains("http://")
            || lowered.contains("https://")
            || lowered.contains("file://")
    }

    private static func cleanError(_ value: String?) -> String? {
        guard let value else { return nil }
        let cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        guard cleaned.utf8.count <= 1_024,
              !containsURL(cleaned),
              !cleaned.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            return "任务未完成；请重新查询条目后从头重试。"
        }
        return cleaned
    }
}


struct PersistedPrerequisiteDownloadItem: Codable, Equatable {
    let publishedFileID: String
    let title: String
}

/// A compact, source-qualified snapshot used to restore the grouped prerequisite UI.
/// It stores identifiers and display metadata only; never URLs, tokens, or credentials.
struct PersistedPrerequisiteDownloadPlan: Codable, Equatable, Identifiable {
    let id: UUID
    let parentSource: WorkshopSourceKind
    let parentSourceItemID: String
    let parentTitle: String
    let parentAppID: String
    let parentPublishedFileID: String
    let parentMethod: DownloadHistoryMethod
    let requiredItems: [PersistedPrerequisiteDownloadItem]
    let locallyAvailableIDs: Set<String>
    let skippedIDs: Set<String>
    let unresolvedIDs: Set<String>
    let localAvailabilityVerified: Bool
    let unavailableReason: String?
}

enum PrerequisiteDownloadPlanStoreError: LocalizedError {
    case invalidRecord
    case storeTooLarge
    case storageUnavailable

    var errorDescription: String? {
        switch self {
        case .invalidRecord: return "前置下载流程记录格式无效。"
        case .storeTooLarge: return "前置下载流程记录超过允许大小，未覆盖原记录。"
        case .storageUnavailable: return "无法访问前置下载流程保存目录。"
        }
    }
}

/// Persists only the bounded workflow snapshot; task execution remains owned by DownloadTaskStore.
struct PrerequisiteDownloadPlanStore {
    private let fileManager: FileManager
    private let directoryURL: URL?
    private let maximumEntries = 10
    private let maximumStoreBytes = 262_144

    init(fileManager: FileManager = .default, directoryURL: URL? = nil) {
        self.fileManager = fileManager
        self.directoryURL = directoryURL
    }

    func load() throws -> [PersistedPrerequisiteDownloadPlan] {
        let url = try storeFileURL()
        guard fileManager.fileExists(atPath: url.path) else { return [] }
        let attributes = try fileManager.attributesOfItem(atPath: url.path)
        guard let size = attributes[.size] as? NSNumber,
              size.intValue >= 0, size.intValue <= maximumStoreBytes else {
            throw PrerequisiteDownloadPlanStoreError.storeTooLarge
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count <= maximumStoreBytes else {
            throw PrerequisiteDownloadPlanStoreError.storeTooLarge
        }
        let records: [PersistedPrerequisiteDownloadPlan]
        do {
            records = try JSONDecoder().decode([PersistedPrerequisiteDownloadPlan].self, from: data)
        } catch {
            throw PrerequisiteDownloadPlanStoreError.invalidRecord
        }
        guard records.count <= maximumEntries,
              Set(records.map(\.id)).count == records.count,
              records.allSatisfy(Self.isValid) else {
            throw PrerequisiteDownloadPlanStoreError.invalidRecord
        }
        return records
    }

    func save(_ records: [PersistedPrerequisiteDownloadPlan]) throws {
        guard records.count <= maximumEntries,
              Set(records.map(\.id)).count == records.count,
              records.allSatisfy(Self.isValid) else {
            throw PrerequisiteDownloadPlanStoreError.invalidRecord
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(records)
        guard data.count <= maximumStoreBytes else {
            throw PrerequisiteDownloadPlanStoreError.storeTooLarge
        }
        do {
            try data.write(to: storeFileURL(), options: .atomic)
        } catch let error as PrerequisiteDownloadPlanStoreError {
            throw error
        } catch {
            throw PrerequisiteDownloadPlanStoreError.storageUnavailable
        }
    }

    private func storeFileURL() throws -> URL {
        let directory: URL
        if let directoryURL {
            directory = directoryURL
        } else if let support = fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first {
            directory = support.appendingPathComponent("WorkshopDownloader", isDirectory: true)
        } else {
            throw PrerequisiteDownloadPlanStoreError.storageUnavailable
        }
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw PrerequisiteDownloadPlanStoreError.storageUnavailable
        }
        return directory.appendingPathComponent("prerequisite-download-plans.json")
    }

    private static func isValid(_ plan: PersistedPrerequisiteDownloadPlan) -> Bool {
        guard plan.parentSource != .importedFile,
              UInt32(plan.parentAppID).map({ $0 > 0 }) == true,
              UInt64(plan.parentPublishedFileID).map({ $0 > 0 }) == true,
              isSafeText(plan.parentSourceItemID, maximumBytes: 256),
              isSafeText(plan.parentTitle, maximumBytes: 512),
              plan.requiredItems.count <= 100,
              Set(plan.requiredItems.map(\.publishedFileID)).count == plan.requiredItems.count,
              plan.requiredItems.allSatisfy({
                  UInt64($0.publishedFileID).map({ $0 > 0 }) == true
                      && isSafeText($0.title, maximumBytes: 512)
              }),
              plan.locallyAvailableIDs.isSubset(of: Set(plan.requiredItems.map(\.publishedFileID))),
              plan.skippedIDs.isSubset(of: Set(plan.requiredItems.map(\.publishedFileID))),
              plan.unresolvedIDs.isSubset(of: Set(plan.requiredItems.map(\.publishedFileID))),
              plan.locallyAvailableIDs.isDisjoint(with: plan.skippedIDs),
              plan.locallyAvailableIDs.isDisjoint(with: plan.unresolvedIDs),
              plan.skippedIDs.isDisjoint(with: plan.unresolvedIDs) else {
            return false
        }
        return plan.unavailableReason.map { isSafeText($0, maximumBytes: 2_048) } ?? true
    }

    private static func isSafeText(_ value: String, maximumBytes: Int) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && value.utf8.count <= maximumBytes
            && !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
            && !value.lowercased().contains("https://")
            && !value.lowercased().contains("http://")
    }
}
