import Foundation
import CZlibZip

enum SteamCMProtocolError: LocalizedError {
    case malformedPacket
    case malformedProtobuf
    case unsupportedProtobufWireType(Int)
    case packetTooLarge
    case notProtobufPacket
    case invalidWebSocketMessage
    case noCMServers
    case directoryResponseTooLarge(Int)
    case anonymousLogonRejected(Int32, String?)
    case authenticatedLogonRejected(Int32, String?)
    case serviceMethodRejected(String, Int32, String?)
    case requestTimedOut
    case webSocketOpenTimedOut
    case logonResponseTimedOut
    case serviceResponseTimedOut
    case cmAttemptsFailed([String])
    case manifestRequestCodeUnavailable
    case invalidAuthToken
    case depotKeyRejected(Int32)
    case picsAccessDenied(UInt32)
    case picsAppInfoUnavailable(UInt32)

    var errorDescription: String? {
        switch self {
        case .malformedPacket:
            return "Steam CM packet framing is invalid."
        case .malformedProtobuf:
            return "Steam CM protobuf payload is malformed."
        case .unsupportedProtobufWireType(let wireType):
            return "Steam CM protobuf wire type is unsupported: \(wireType)."
        case .packetTooLarge:
            return "Steam CM packet exceeds the configured size limit."
        case .notProtobufPacket:
            return "Steam CM sent a non-protobuf packet that this client does not support."
        case .invalidWebSocketMessage:
            return "Steam CM returned a non-binary WebSocket message."
        case .noCMServers:
            return "Steam did not return any usable CM WebSocket servers."
        case .directoryResponseTooLarge(let size):
            return "Steam CM directory response exceeded the 512 KiB safety limit (observed at least \(size) bytes)."
        case .anonymousLogonRejected(let result, let message):
            return Self.failureMessage("Steam anonymous CM logon was rejected", result, message)
        case .authenticatedLogonRejected(let result, let message):
            return Self.failureMessage("Steam account CM logon was rejected; sign in again with the Steam QR flow", result, message)
        case .serviceMethodRejected(let method, let result, let message):
            if method == "ContentServerDirectory.GetManifestRequestCode#1", result == 15 {
                return "Steam 拒绝了当前会话对该工坊 Manifest 的授权（AccessDenied）。这属于 Steam 访问权限判断，不是网络或解析错误；下载器不会尝试未授权的 CDN 回退。匿名会话被拒绝时，可用拥有相应游戏权限的 Steam 账号重新尝试；已登录账号仍被拒绝时，应以 Steam 的授权结果为准。"
            }
            return Self.failureMessage("Steam service method \(method) was rejected", result, message)
        case .requestTimedOut:
            return "Steam CM did not return a response before the request timed out."
        case .webSocketOpenTimedOut:
            return "Steam CM WebSocket did not finish opening before the connection timeout."
        case .logonResponseTimedOut:
            return "Steam CM opened, but no LogonResponse arrived before the timeout."
        case .serviceResponseTimedOut:
            return "Steam CM logon completed, but the service-method response did not arrive before the timeout."
        case .cmAttemptsFailed(let failures):
            return "All Steam CM attempts failed: " + failures.joined(separator: "; ")
        case .manifestRequestCodeUnavailable:
            return "Steam did not grant a manifest request code for this public item."
        case .invalidAuthToken:
            return "Steam returned an invalid CDN authorization token."
        case .depotKeyRejected(let result):
            return "Steam refused the depot decryption key request (EResult=\(result))."
        case .picsAccessDenied(let appID):
            return "Steam did not issue a public AppInfo access token for AppID \(appID)."
        case .picsAppInfoUnavailable(let appID):
            return "Steam did not return usable public AppInfo metadata for AppID \(appID)."
        }
    }

    /// True only for Steam's explicit AccessDenied response to manifest authorization.
    var isManifestAccessDenied: Bool {
        guard case .serviceMethodRejected(
            "ContentServerDirectory.GetManifestRequestCode#1",
            15,
            _
        ) = self else {
            return false
        }
        return true
    }

    /// Explicit CM authorization responses must not fall through to an unauthenticated CDN URL.
    var blocksUnauthenticatedManifestFallback: Bool {
        switch self {
        case .anonymousLogonRejected, .authenticatedLogonRejected,
             .serviceMethodRejected(_, _, _), .manifestRequestCodeUnavailable:
            return true
        default:
            return false
        }
    }

    private static func failureMessage(_ prefix: String, _ result: Int32, _ message: String?) -> String {
        let suffix = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return suffix.isEmpty ? "\(prefix) (EResult=\(result))." : "\(prefix) (EResult=\(result)): \(suffix)"
    }
}

enum SteamProtobufValue {
    case varint(UInt64)
    case fixed64(UInt64)
    case bytes(Data)
    case fixed32(UInt32)
}

struct SteamProtobufField {
    let number: Int
    let value: SteamProtobufValue
}

struct SteamCMPublishedFileDetails: Equatable {
    let publishedFileID: UInt64
    let result: UInt64
    let title: String?
    let consumerAppID: UInt32?
    let fileName: String?
    let fileSize: UInt64?
    let fileURL: URL?
    let hcontentFile: UInt64?
    let fileDescription: String?
    let shortDescription: String?
    let timeUpdated: Int64?
    let visibility: UInt64?
    let banned: Bool?
    let previewURLs: [URL]
    let declaredChildCount: UInt64?
    let childPublishedFileIDs: [UInt64]
}

enum SteamCMPublishedFileDetailsParser {
    static func parse(_ data: Data) throws -> [SteamCMPublishedFileDetails] {
        let responseFields = try SteamProtobufMessage.decode(data)
        var result: [SteamCMPublishedFileDetails] = []

        for field in responseFields where field.number == 1 {
            guard case .bytes(let detailData) = field.value else {
                throw SteamCMProtocolError.malformedProtobuf
            }
            let detailFields = try SteamProtobufMessage.decode(detailData)
            guard let publishedFileID = SteamProtobufMessage.firstVarint(2, in: detailFields) else {
                throw SteamCMProtocolError.malformedProtobuf
            }

            var previewURLs: [URL] = []
            for fieldNumber in [11, 45] {
                if let rawURL = SteamProtobufMessage.firstString(fieldNumber, in: detailFields),
                   let url = validatedPreviewURL(rawURL) {
                    previewURLs.append(url)
                }
            }
            for previewField in detailFields where previewField.number == 51 {
                guard case .bytes(let previewData) = previewField.value else {
                    throw SteamCMProtocolError.malformedProtobuf
                }
                let previewFields = try SteamProtobufMessage.decode(previewData)
                if let rawURL = SteamProtobufMessage.firstString(3, in: previewFields),
                   let url = validatedPreviewURL(rawURL) {
                    previewURLs.append(url)
                }
            }
            var seenPreviewURLs = Set<URL>()
            previewURLs = previewURLs.filter { seenPreviewURLs.insert($0).inserted }

            var childIDs: [UInt64] = []
            for childField in detailFields where childField.number == 53 {
                guard case .bytes(let childData) = childField.value else {
                    throw SteamCMProtocolError.malformedProtobuf
                }
                let childFields = try SteamProtobufMessage.decode(childData)
                guard let childID = SteamProtobufMessage.firstVarint(1, in: childFields) else {
                    throw SteamCMProtocolError.malformedProtobuf
                }
                childIDs.append(childID)
            }

            let rawFileURL = SteamProtobufMessage.firstString(10, in: detailFields)
            let hcontentFile = SteamProtobufMessage.firstFixed64(14, in: detailFields)
                ?? SteamProtobufMessage.firstVarint(14, in: detailFields)
            result.append(
                SteamCMPublishedFileDetails(
                    publishedFileID: publishedFileID,
                    result: SteamProtobufMessage.firstVarint(1, in: detailFields) ?? 0,
                    title: SteamProtobufMessage.firstString(16, in: detailFields),
                    consumerAppID: SteamProtobufMessage.firstVarint(5, in: detailFields).map { UInt32(truncatingIfNeeded: $0) },
                    fileName: SteamProtobufMessage.firstString(7, in: detailFields),
                    fileSize: SteamProtobufMessage.firstVarint(8, in: detailFields),
                    fileURL: rawFileURL.flatMap(validatedDownloadURL),
                    hcontentFile: hcontentFile,
                    fileDescription: SteamProtobufMessage.firstString(17, in: detailFields),
                    shortDescription: SteamProtobufMessage.firstString(18, in: detailFields),
                    timeUpdated: SteamProtobufMessage.firstVarint(20, in: detailFields).map { Int64(clamping: $0) },
                    visibility: SteamProtobufMessage.firstVarint(21, in: detailFields),
                    banned: SteamProtobufMessage.firstVarint(28, in: detailFields).map { $0 != 0 },
                    previewURLs: previewURLs,
                    declaredChildCount: SteamProtobufMessage.firstVarint(49, in: detailFields),
                    childPublishedFileIDs: childIDs
                )
            )
        }
        return result
    }

    private static func validatedPreviewURL(_ value: String) -> URL? {
        guard let components = URLComponents(string: value),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              let url = components.url else {
            return nil
        }
        return url
    }

    private static func validatedDownloadURL(_ value: String) -> URL? {
        guard let components = URLComponents(string: value),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              let url = components.url else {
            return nil
        }
        return url
    }
}


enum SteamCMWorkshopQueryParser {
    static func parse(
        _ data: Data,
        appID: String,
        page: Int,
        pageSize: Int = 30
    ) throws -> SteamWorkshopBrowsePage {
        let responseFields = try SteamProtobufMessage.decode(data)
        let total = Int(SteamProtobufMessage.firstVarint(1, in: responseFields) ?? 0)
        let nextCursor = SteamProtobufMessage.firstString(3, in: responseFields) ?? ""
        var items: [SteamWorkshopBrowseItem] = []

        for field in responseFields where field.number == 2 {
            guard case .bytes(let detailData) = field.value else {
                throw SteamCMProtocolError.malformedProtobuf
            }
            let detailFields = try SteamProtobufMessage.decode(detailData)
            guard let publishedFileID = SteamProtobufMessage.firstVarint(2, in: detailFields),
                  publishedFileID > 0 else {
                throw SteamCMProtocolError.malformedProtobuf
            }
            let result = SteamProtobufMessage.firstVarint(1, in: detailFields) ?? 1
            guard result == 1 else { continue }

            var previewURLs: [URL] = []
            for fieldNumber in [45, 11] {
                if let value = SteamProtobufMessage.firstString(fieldNumber, in: detailFields),
                   let url = validatedPreviewURL(value) {
                    previewURLs.append(url)
                }
            }
            for previewField in detailFields where previewField.number == 51 {
                guard case .bytes(let previewData) = previewField.value else {
                    throw SteamCMProtocolError.malformedProtobuf
                }
                let previewFields = try SteamProtobufMessage.decode(previewData)
                if let value = SteamProtobufMessage.firstString(3, in: previewFields),
                   let url = validatedPreviewURL(value) {
                    previewURLs.append(url)
                }
            }
            var seenPreviews = Set<URL>()
            let uniquePreviewURLs = previewURLs.filter { seenPreviews.insert($0).inserted }
            let previewURL = uniquePreviewURLs.first

            var tags: [String] = []
            for tagField in detailFields where tagField.number == 52 {
                guard case .bytes(let tagData) = tagField.value else {
                    throw SteamCMProtocolError.malformedProtobuf
                }
                let tagFields = try SteamProtobufMessage.decode(tagData)
                let value = SteamProtobufMessage.firstString(3, in: tagFields)
                    ?? SteamProtobufMessage.firstString(1, in: tagFields)
                if let value {
                    let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !normalized.isEmpty && !tags.contains(normalized) {
                        tags.append(normalized)
                    }
                }
            }

            let lifetimeSubscriptions = SteamProtobufMessage.firstVarint(39, in: detailFields)
                ?? SteamProtobufMessage.firstVarint(36, in: detailFields)
            let lifetimeFavorited = SteamProtobufMessage.firstVarint(40, in: detailFields)
                ?? SteamProtobufMessage.firstVarint(37, in: detailFields)
            let views = SteamProtobufMessage.firstVarint(42, in: detailFields)
            let metrics: SteamWorkshopBrowseMetrics?
            if lifetimeSubscriptions != nil || lifetimeFavorited != nil || views != nil {
                metrics = SteamWorkshopBrowseMetrics(
                    lifetimeSubscriptions: lifetimeSubscriptions.map { Int64(clamping: $0) },
                    lifetimeFavorited: lifetimeFavorited.map { Int64(clamping: $0) },
                    views: views.map { Int64(clamping: $0) }
                )
            } else {
                metrics = nil
            }

            let title = SteamProtobufMessage.firstString(16, in: detailFields)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let shortDescription = SteamProtobufMessage.firstString(18, in: detailFields)
            let fullDescription = SteamProtobufMessage.firstString(17, in: detailFields)
            let description = (shortDescription?.isEmpty == false ? shortDescription : fullDescription) ?? ""

            // QueryFiles returns the creator's SteamID, not a guaranteed display name.
            // Keep the author label empty rather than inventing or guessing a nickname.
            items.append(
                SteamWorkshopBrowseItem(
                    appID: appID,
                    publishedFileID: String(publishedFileID),
                    title: (title?.isEmpty == false ? title : nil) ?? "Workshop \(publishedFileID)",
                    authorName: "",
                    previewURL: previewURL,
                    description: description,
                    tags: tags,
                    metrics: metrics,
                    additionalPreviewURLs: Array(uniquePreviewURLs.dropFirst().prefix(4))
                )
            )
        }

        let boundedPageSize = max(1, pageSize)
        let hasNextPage = !nextCursor.isEmpty || total > page * boundedPageSize
        return SteamWorkshopBrowsePage(
            items: items,
            page: page,
            hasNextPage: hasNextPage,
            nextCursor: nextCursor.isEmpty ? nil : nextCursor
        )
    }

    private static func validatedPreviewURL(_ value: String) -> URL? {
        guard let components = URLComponents(string: value),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              let url = components.url else {
            return nil
        }
        return url
    }
}

struct SteamCMPublishedFileAuthorSnapshot: Equatable, Sendable {
    let timestampEpochSeconds: UInt64
    let gameBranchMinimum: String
    let gameBranchMaximum: String
    let manifestID: UInt64
}

struct SteamCMPublishedFileItemInfo: Equatable, Sendable {
    let publishedFileID: UInt64
    let timeUpdatedEpochSeconds: UInt64
    let manifestID: UInt64
    let revision: UInt64
    let authorSnapshots: [SteamCMPublishedFileAuthorSnapshot]
}

struct SteamCMPublishedFileChangeSnapshot: Equatable, Sendable {
    let timestampEpochSeconds: UInt64
    let savedSnapshot: Bool
    let gameBranchMinimum: String
    let gameBranchMaximum: String
    let manifestID: UInt64
}

enum SteamCMPublishedFileVersionParser {
    static func parseItemInfo(_ data: Data) throws -> [SteamCMPublishedFileItemInfo] {
        let responseFields = try SteamProtobufMessage.decode(data)
        var items: [SteamCMPublishedFileItemInfo] = []

        for field in responseFields where field.number == 2 {
            guard case .bytes(let itemData) = field.value else {
                throw SteamCMProtocolError.malformedProtobuf
            }
            let itemFields = try SteamProtobufMessage.decode(itemData)
            guard let publishedFileID = SteamProtobufMessage.firstFixed64(1, in: itemFields),
                  publishedFileID > 0 else {
                throw SteamCMProtocolError.malformedProtobuf
            }

            var snapshots: [SteamCMPublishedFileAuthorSnapshot] = []
            for snapshotField in itemFields where snapshotField.number == 6 {
                guard case .bytes(let snapshotData) = snapshotField.value else {
                    throw SteamCMProtocolError.malformedProtobuf
                }
                let snapshotFields = try SteamProtobufMessage.decode(snapshotData)
                guard let manifestID = SteamProtobufMessage.firstFixed64(4, in: snapshotFields),
                      manifestID > 0 else {
                    continue
                }
                snapshots.append(
                    SteamCMPublishedFileAuthorSnapshot(
                        timestampEpochSeconds: SteamProtobufMessage.firstVarint(1, in: snapshotFields) ?? 0,
                        gameBranchMinimum: SteamProtobufMessage.firstString(2, in: snapshotFields) ?? "",
                        gameBranchMaximum: SteamProtobufMessage.firstString(3, in: snapshotFields) ?? "",
                        manifestID: manifestID
                    )
                )
            }

            items.append(
                SteamCMPublishedFileItemInfo(
                    publishedFileID: publishedFileID,
                    timeUpdatedEpochSeconds: SteamProtobufMessage.firstVarint(2, in: itemFields) ?? 0,
                    manifestID: SteamProtobufMessage.firstFixed64(3, in: itemFields) ?? 0,
                    revision: SteamProtobufMessage.firstVarint(5, in: itemFields) ?? 0,
                    authorSnapshots: snapshots
                )
            )
        }
        return items
    }

    static func parseChangeHistory(_ data: Data) throws -> [SteamCMPublishedFileChangeSnapshot] {
        let responseFields = try SteamProtobufMessage.decode(data)
        var snapshots: [SteamCMPublishedFileChangeSnapshot] = []

        for field in responseFields where field.number == 1 {
            guard case .bytes(let changeData) = field.value else {
                throw SteamCMProtocolError.malformedProtobuf
            }
            let changeFields = try SteamProtobufMessage.decode(changeData)
            guard let manifestID = SteamProtobufMessage.firstFixed64(7, in: changeFields),
                  manifestID > 0 else {
                continue
            }
            snapshots.append(
                SteamCMPublishedFileChangeSnapshot(
                    timestampEpochSeconds: SteamProtobufMessage.firstVarint(1, in: changeFields) ?? 0,
                    savedSnapshot: SteamProtobufMessage.firstVarint(4, in: changeFields) == 1,
                    gameBranchMinimum: SteamProtobufMessage.firstString(5, in: changeFields) ?? "",
                    gameBranchMaximum: SteamProtobufMessage.firstString(6, in: changeFields) ?? "",
                    manifestID: manifestID
                )
            )
        }
        return snapshots
    }
}

enum SteamWorkshopManifestCandidateSource: String, Equatable, Sendable {
    case authorSnapshot
    case savedChangeHistory
    case currentDefault
}

struct SteamWorkshopManifestCandidate: Identifiable, Equatable, Sendable {
    let branch: String
    /// Raw Steam PICS KeyValues branch index, used only to preserve source order in the UI.
    let branchOrderIndex: Int
    let manifestID: UInt64
    let source: SteamWorkshopManifestCandidateSource
    let timestampEpochSeconds: UInt64
    /// The game's compatibility range declared with the author snapshot.
    let compatibilityMinimum: String
    let compatibilityMaximum: String

    var id: String {
        "\(branch)|\(manifestID)|\(source.rawValue)"
    }

    var compatibilityRangeLabel: String {
        switch (compatibilityMinimum.isEmpty, compatibilityMaximum.isEmpty) {
        case (true, true): return "未声明"
        case (false, true): return "≥ \(compatibilityMinimum)"
        case (true, false): return "≤ \(compatibilityMaximum)"
        case (false, false): return "\(compatibilityMinimum) – \(compatibilityMaximum)"
        }
    }
}

struct SteamWorkshopManifestResolution: Equatable, Sendable {
    let candidates: [SteamWorkshopManifestCandidate]
    let unmatchedSnapshotCount: Int
    let unverifiedRangeCount: Int
    let usedChangeHistoryFallback: Bool
}

enum SteamWorkshopManifestResolver {
    /// A Workshop author's manifest ID identifies the Mod payload. game_branch_min/max
    /// constrain which game branches may use that payload; they are not Depot Manifest IDs.
    ///
    /// Without a verified total branch order, only unbounded ranges, exact ranges and
    /// explicitly named inclusive endpoints are emitted. For a non-exact range we show
    /// its endpoints but report that intermediate branch compatibility is unverified.
    static func resolve(
        itemInfo: SteamCMPublishedFileItemInfo?,
        changeHistory: [SteamCMPublishedFileChangeSnapshot],
        appBranches: [SteamAppBetaBranch],
        currentManifestID: UInt64? = nil
    ) -> SteamWorkshopManifestResolution {
        let authorSnapshots = itemInfo?.authorSnapshots ?? []
        let usesHistory = authorSnapshots.isEmpty
        let sourceSnapshots: [(manifestID: UInt64, timestamp: UInt64, minimum: String, maximum: String)]
        if usesHistory {
            sourceSnapshots = changeHistory
                .filter(\.savedSnapshot)
                .map {
                    (
                        manifestID: $0.manifestID,
                        timestamp: $0.timestampEpochSeconds,
                        minimum: $0.gameBranchMinimum,
                        maximum: $0.gameBranchMaximum
                    )
                }
        } else {
            sourceSnapshots = authorSnapshots.map {
                (
                    manifestID: $0.manifestID,
                    timestamp: $0.timestampEpochSeconds,
                    minimum: $0.gameBranchMinimum,
                    maximum: $0.gameBranchMaximum
                )
            }
        }

        let source: SteamWorkshopManifestCandidateSource = usesHistory ? .savedChangeHistory : .authorSnapshot
        let branchRecords: [SteamAppBetaBranch] = appBranches.isEmpty
            ? [
                SteamAppBetaBranch(
                    name: "public",
                    buildID: nil,
                    description: nil,
                    timeUpdated: nil,
                    passwordRequired: false,
                    orderIndex: 0
                )
            ]
            : appBranches
        let availableBranches = branchRecords
            .filter { $0.passwordRequired == false }
            .sorted { $0.orderIndex < $1.orderIndex }

        var candidatesByID: [String: SteamWorkshopManifestCandidate] = [:]
        var unmatchedSnapshotCount = 0
        var unverifiedRangeCount = 0

        for snapshot in sourceSnapshots where snapshot.manifestID > 0 {
            let minimum = snapshot.minimum.trimmingCharacters(in: .whitespacesAndNewlines)
            let maximum = snapshot.maximum.trimmingCharacters(in: .whitespacesAndNewlines)
            let matchingBranches: [SteamAppBetaBranch]

            if minimum.isEmpty && maximum.isEmpty {
                // No declared bounds: all explicitly non-password-protected branches apply.
                matchingBranches = availableBranches
            } else if !minimum.isEmpty && minimum.caseInsensitiveCompare(maximum) == .orderedSame {
                // Equal inclusive bounds are an exact branch match and need no ordering.
                matchingBranches = availableBranches.filter {
                    $0.name.caseInsensitiveCompare(minimum) == .orderedSame
                }
            } else {
                // Inclusive endpoints can be identified without sorting. Do not guess which
                // other branches are inside the range until the branch order is independently verified.
                let bounds = [minimum, maximum].filter { !$0.isEmpty }
                matchingBranches = availableBranches.filter { branch in
                    bounds.contains {
                        branch.name.caseInsensitiveCompare($0) == .orderedSame
                    }
                }
                unverifiedRangeCount += 1
            }

            if matchingBranches.isEmpty {
                unmatchedSnapshotCount += 1
            }

            for branch in matchingBranches {
                let candidate = SteamWorkshopManifestCandidate(
                    branch: branch.name,
                    branchOrderIndex: branch.orderIndex,
                    manifestID: snapshot.manifestID,
                    source: source,
                    timestampEpochSeconds: snapshot.timestamp,
                    compatibilityMinimum: minimum,
                    compatibilityMaximum: maximum
                )
                candidatesByID[candidate.id] = candidate
            }
        }

        // Preserve the current hcontent_file route as an explicitly labelled public fallback.
        if let currentManifestID, currentManifestID > 0 {
            let alreadyResolvedPublic = candidatesByID.values.contains {
                $0.branch.caseInsensitiveCompare("public") == .orderedSame
                    && $0.manifestID == currentManifestID
            }
            if !alreadyResolvedPublic {
                let publicOrder = branchRecords.first {
                    $0.name.caseInsensitiveCompare("public") == .orderedSame
                }?.orderIndex ?? 0
                let fallback = SteamWorkshopManifestCandidate(
                    branch: "public",
                    branchOrderIndex: publicOrder,
                    manifestID: currentManifestID,
                    source: .currentDefault,
                    timestampEpochSeconds: 0,
                    compatibilityMinimum: "",
                    compatibilityMaximum: ""
                )
                candidatesByID[fallback.id] = fallback
            }
        }

        let candidates = candidatesByID.values.sorted { left, right in
            if left.source == .currentDefault && right.source != .currentDefault {
                return false
            }
            if right.source == .currentDefault && left.source != .currentDefault {
                return true
            }
            if left.timestampEpochSeconds != right.timestampEpochSeconds {
                return left.timestampEpochSeconds > right.timestampEpochSeconds
            }
            if left.branchOrderIndex != right.branchOrderIndex {
                return left.branchOrderIndex < right.branchOrderIndex
            }
            if left.branch != right.branch {
                return left.branch < right.branch
            }
            return left.manifestID > right.manifestID
        }
        return SteamWorkshopManifestResolution(
            candidates: candidates,
            unmatchedSnapshotCount: unmatchedSnapshotCount,
            unverifiedRangeCount: unverifiedRangeCount,
            usedChangeHistoryFallback: usesHistory
        )
    }
}

struct SteamProtobufMessage {
    static let maximumMessageBytes = 16 * 1024 * 1024

    static func decode(_ data: Data) throws -> [SteamProtobufField] {
        guard data.count <= maximumMessageBytes else {
            throw SteamCMProtocolError.packetTooLarge
        }

        let bytes = [UInt8](data)
        var offset = 0
        var fields: [SteamProtobufField] = []
        fields.reserveCapacity(min(32, bytes.count / 2))

        while offset < bytes.count {
            let key = try readVarint(bytes, offset: &offset)
            let fieldNumber = key >> 3
            let wireType = Int(key & 0x07)
            guard fieldNumber > 0 && fieldNumber <= 536_870_911 else {
                throw SteamCMProtocolError.malformedProtobuf
            }
            let number = Int(fieldNumber)

            let value: SteamProtobufValue
            switch wireType {
            case 0:
                value = .varint(try readVarint(bytes, offset: &offset))
            case 1:
                value = .fixed64(try readFixed64(bytes, offset: &offset))
            case 2:
                let lengthValue = try readVarint(bytes, offset: &offset)
                guard lengthValue <= UInt64(bytes.count - offset) else {
                    throw SteamCMProtocolError.malformedProtobuf
                }
                let length = Int(lengthValue)
                value = .bytes(Data(bytes[offset..<(offset + length)]))
                offset += length
            case 5:
                value = .fixed32(try readFixed32(bytes, offset: &offset))
            default:
                throw SteamCMProtocolError.unsupportedProtobufWireType(wireType)
            }
            fields.append(SteamProtobufField(number: number, value: value))
        }

        return fields
    }

    static func firstVarint(_ number: Int, in fields: [SteamProtobufField]) -> UInt64? {
        for field in fields where field.number == number {
            if case .varint(let value) = field.value {
                return value
            }
        }
        return nil
    }

    static func allVarints(_ number: Int, in fields: [SteamProtobufField]) throws -> [UInt64] {
        var values: [UInt64] = []
        for field in fields where field.number == number {
            switch field.value {
            case .varint(let value):
                values.append(value)
            case .bytes(let packed):
                let bytes = [UInt8](packed)
                var offset = 0
                while offset < bytes.count {
                    values.append(try readVarint(bytes, offset: &offset))
                }
            default:
                throw SteamCMProtocolError.malformedProtobuf
            }
        }
        return values
    }

    static func firstFixed32(_ number: Int, in fields: [SteamProtobufField]) -> UInt32? {
        for field in fields where field.number == number {
            if case .fixed32(let value) = field.value {
                return value
            }
        }
        return nil
    }

    static func firstFixed64(_ number: Int, in fields: [SteamProtobufField]) -> UInt64? {
        for field in fields where field.number == number {
            if case .fixed64(let value) = field.value {
                return value
            }
        }
        return nil
    }

    static func firstBytes(_ number: Int, in fields: [SteamProtobufField]) -> Data? {
        for field in fields where field.number == number {
            if case .bytes(let value) = field.value {
                return value
            }
        }
        return nil
    }

    static func firstString(_ number: Int, in fields: [SteamProtobufField]) -> String? {
        for field in fields where field.number == number {
            if case .bytes(let bytes) = field.value {
                return String(data: bytes, encoding: .utf8)
            }
        }
        return nil
    }

    static func fieldVarint(_ number: Int, _ value: UInt64) -> Data {
        var data = Data()
        appendVarint(UInt64((number << 3) | 0), to: &data)
        appendVarint(value, to: &data)
        return data
    }

    static func fieldInt32(_ number: Int, _ value: Int32) -> Data {
        fieldVarint(number, UInt64(bitPattern: Int64(value)))
    }

    static func fieldFixed32(_ number: Int, _ value: UInt32) -> Data {
        var data = Data()
        appendVarint(UInt64((number << 3) | 5), to: &data)
        for index in 0..<4 {
            data.append(UInt8((value >> (index * 8)) & 0xFF))
        }
        return data
    }

    static func fieldFixed64(_ number: Int, _ value: UInt64) -> Data {
        var data = Data()
        appendVarint(UInt64((number << 3) | 1), to: &data)
        appendUInt64LE(value, to: &data)
        return data
    }

    static func fieldBytes(_ number: Int, _ value: Data) -> Data {
        var data = Data()
        appendVarint(UInt64((number << 3) | 2), to: &data)
        appendVarint(UInt64(value.count), to: &data)
        data.append(value)
        return data
    }

    static func fieldString(_ number: Int, _ value: String) -> Data {
        fieldBytes(number, Data(value.utf8))
    }

    private static func readVarint(_ bytes: [UInt8], offset: inout Int) throws -> UInt64 {
        var result: UInt64 = 0
        var shift: UInt64 = 0

        for _ in 0..<10 {
            guard offset < bytes.count else {
                throw SteamCMProtocolError.malformedProtobuf
            }
            let byte = bytes[offset]
            offset += 1

            if shift == 63 && (byte & 0xFE) != 0 {
                throw SteamCMProtocolError.malformedProtobuf
            }
            result |= UInt64(byte & 0x7F) << shift
            if (byte & 0x80) == 0 {
                return result
            }
            shift += 7
        }

        throw SteamCMProtocolError.malformedProtobuf
    }

    private static func readFixed64(_ bytes: [UInt8], offset: inout Int) throws -> UInt64 {
        guard bytes.count - offset >= 8 else {
            throw SteamCMProtocolError.malformedProtobuf
        }
        var value: UInt64 = 0
        for index in 0..<8 {
            value |= UInt64(bytes[offset + index]) << (index * 8)
        }
        offset += 8
        return value
    }

    private static func readFixed32(_ bytes: [UInt8], offset: inout Int) throws -> UInt32 {
        guard bytes.count - offset >= 4 else {
            throw SteamCMProtocolError.malformedProtobuf
        }
        var value: UInt32 = 0
        for index in 0..<4 {
            value |= UInt32(bytes[offset + index]) << (index * 8)
        }
        offset += 4
        return value
    }

    private static func appendVarint(_ value: UInt64, to data: inout Data) {
        var remaining = value
        while remaining >= 0x80 {
            data.append(UInt8(remaining & 0x7F) | 0x80)
            remaining >>= 7
        }
        data.append(UInt8(remaining))
    }

    private static func appendUInt64LE(_ value: UInt64, to data: inout Data) {
        for index in 0..<8 {
            data.append(UInt8((value >> (index * 8)) & 0xFF))
        }
    }
}

struct SteamPICSProductInfoResult {
    let appInfoBuffer: Data?
    let missingToken: Bool
    let unknownAppID: Bool
}

struct SteamPICSPackageInfoResult {
    let packageInfoBuffer: Data?
    let missingToken: Bool
    let unknownPackageID: Bool
}

struct SteamPICSAccessTokenResult {
    let token: UInt64?
    let denied: Bool
}

enum SteamPICSPayloadParser {
    private static let maximumAccumulatedResponseBytes = 32 * 1024 * 1024

    static func productInfo(
        responseBodies: [Data],
        requestedAppID: UInt32
    ) throws -> SteamPICSProductInfoResult {
        guard !responseBodies.isEmpty else {
            throw SteamCMProtocolError.malformedProtobuf
        }

        var accumulatedBytes = 0
        var appInfoBuffer: Data?
        var missingToken = false
        var unknownAppID = false
        var responsePending = false

        for body in responseBodies {
            accumulatedBytes += body.count
            guard accumulatedBytes <= maximumAccumulatedResponseBytes else {
                throw SteamCMProtocolError.packetTooLarge
            }

            let fields = try SteamProtobufMessage.decode(body)
            responsePending = SteamProtobufMessage.firstVarint(6, in: fields) == 1

            let unknownAppIDs = try SteamProtobufMessage.allVarints(2, in: fields)
            if unknownAppIDs.contains(UInt64(requestedAppID)) {
                unknownAppID = true
            }

            for field in fields where field.number == 1 {
                guard case .bytes(let nestedBody) = field.value else {
                    continue
                }
                let appFields = try SteamProtobufMessage.decode(nestedBody)
                let returnedAppID = SteamProtobufMessage.firstVarint(1, in: appFields)
                guard returnedAppID == UInt64(requestedAppID) else {
                    continue
                }

                missingToken = missingToken
                    || SteamProtobufMessage.firstVarint(3, in: appFields) == 1

                if let buffer = SteamProtobufMessage.firstBytes(5, in: appFields),
                   !buffer.isEmpty {
                    if let existing = appInfoBuffer, existing != buffer {
                        throw SteamCMProtocolError.malformedProtobuf
                    }
                    appInfoBuffer = buffer
                }
            }
        }

        guard !responsePending else {
            throw SteamCMProtocolError.serviceResponseTimedOut
        }
        return SteamPICSProductInfoResult(
            appInfoBuffer: appInfoBuffer,
            missingToken: missingToken,
            unknownAppID: unknownAppID
        )
    }

    static func packageInfo(
        responseBodies: [Data],
        requestedPackageID: UInt32
    ) throws -> SteamPICSPackageInfoResult {
        guard !responseBodies.isEmpty else {
            throw SteamCMProtocolError.malformedProtobuf
        }
        var totalBytes = 0
        var packageInfoBuffer: Data?
        var missingToken = false
        var unknownPackageID = false
        var responsePending = false
        for body in responseBodies {
            totalBytes += body.count
            guard totalBytes <= maximumAccumulatedResponseBytes else {
                throw SteamCMProtocolError.packetTooLarge
            }
            let fields = try SteamProtobufMessage.decode(body)
            responsePending = SteamProtobufMessage.firstVarint(6, in: fields) == 1
            if try SteamProtobufMessage.allVarints(4, in: fields).contains(UInt64(requestedPackageID)) {
                unknownPackageID = true
            }
            for field in fields where field.number == 3 {
                guard case .bytes(let nestedBody) = field.value else { continue }
                let packageFields = try SteamProtobufMessage.decode(nestedBody)
                guard SteamProtobufMessage.firstVarint(1, in: packageFields) == UInt64(requestedPackageID) else {
                    continue
                }
                missingToken = missingToken || SteamProtobufMessage.firstVarint(3, in: packageFields) == 1
                if let buffer = SteamProtobufMessage.firstBytes(5, in: packageFields), !buffer.isEmpty {
                    if let existing = packageInfoBuffer, existing != buffer {
                        throw SteamCMProtocolError.malformedProtobuf
                    }
                    packageInfoBuffer = buffer
                }
            }
        }
        guard !responsePending else {
            throw SteamCMProtocolError.serviceResponseTimedOut
        }
        return SteamPICSPackageInfoResult(
            packageInfoBuffer: packageInfoBuffer,
            missingToken: missingToken,
            unknownPackageID: unknownPackageID
        )
    }

    static func accessToken(
        responseBody: Data,
        requestedAppID: UInt32
    ) throws -> SteamPICSAccessTokenResult {
        let fields = try SteamProtobufMessage.decode(responseBody)
        var token: UInt64?
        var denied = false

        denied = try SteamProtobufMessage.allVarints(4, in: fields)
            .contains(UInt64(requestedAppID))

        for field in fields where field.number == 3 {
            guard case .bytes(let nestedBody) = field.value else {
                continue
            }
            let appFields = try SteamProtobufMessage.decode(nestedBody)
            let returnedAppID = SteamProtobufMessage.firstVarint(1, in: appFields)
            let accessToken = SteamProtobufMessage.firstVarint(2, in: appFields)
            if returnedAppID == UInt64(requestedAppID),
               let accessToken,
               accessToken > 0 {
                if let existing = token, existing != accessToken {
                    throw SteamCMProtocolError.malformedProtobuf
                }
                token = accessToken
            }
        }

        return SteamPICSAccessTokenResult(token: token, denied: denied)
    }
}

struct SteamCMAccountSession: Codable, Equatable, Sendable {
    let accountName: String
    let refreshToken: String
    let steamID64: UInt64?

    init(accountName: String, refreshToken: String, steamID64: UInt64? = nil) {
        self.accountName = accountName
        self.refreshToken = refreshToken
        self.steamID64 = steamID64
    }
}

struct SteamCMQRCodeAuthChallenge: Equatable, Sendable {
    let clientID: UInt64
    let requestID: Data
    let challengeURL: URL
    let pollingInterval: TimeInterval
}

struct SteamCMQRCodeAuthTokens: Equatable, Sendable {
    let accountName: String
    let refreshToken: String
}

struct SteamCMQRCodeAuthUpdate: Equatable, Sendable {
    let challenge: SteamCMQRCodeAuthChallenge
    let tokens: SteamCMQRCodeAuthTokens?
}

enum SteamCMQRCodeAuthParser {
    static func parseBeginResponse(_ data: Data) throws -> SteamCMQRCodeAuthChallenge {
        let fields = try SteamProtobufMessage.decode(data)
        guard let clientID = SteamProtobufMessage.firstVarint(1, in: fields),
              clientID > 0,
              let rawURL = SteamProtobufMessage.firstString(2, in: fields),
              let requestID = SteamProtobufMessage.firstBytes(3, in: fields),
              !requestID.isEmpty,
              let intervalBits = SteamProtobufMessage.firstFixed32(4, in: fields) else {
            throw SteamCMProtocolError.malformedProtobuf
        }
        let interval = Double(Float(bitPattern: intervalBits))
        guard interval.isFinite, interval > 0,
              let challengeURL = validatedChallengeURL(rawURL) else {
            throw SteamCMProtocolError.malformedProtobuf
        }
        return SteamCMQRCodeAuthChallenge(
            clientID: clientID,
            requestID: requestID,
            challengeURL: challengeURL,
            pollingInterval: min(max(interval, 1), 15)
        )
    }

    static func parsePollResponse(
        _ data: Data,
        previous: SteamCMQRCodeAuthChallenge
    ) throws -> SteamCMQRCodeAuthUpdate {
        let fields = try SteamProtobufMessage.decode(data)
        let nextClientID = SteamProtobufMessage.firstVarint(1, in: fields)
            .flatMap { $0 > 0 ? $0 : nil } ?? previous.clientID
        let nextURL: URL
        if let rawURL = SteamProtobufMessage.firstString(2, in: fields),
           !rawURL.isEmpty {
            guard let validated = validatedChallengeURL(rawURL) else {
                throw SteamCMProtocolError.malformedProtobuf
            }
            nextURL = validated
        } else {
            nextURL = previous.challengeURL
        }

        let challenge = SteamCMQRCodeAuthChallenge(
            clientID: nextClientID,
            requestID: previous.requestID,
            challengeURL: nextURL,
            pollingInterval: previous.pollingInterval
        )

        let refreshToken = SteamProtobufMessage.firstString(3, in: fields)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !refreshToken.isEmpty else {
            return SteamCMQRCodeAuthUpdate(challenge: challenge, tokens: nil)
        }
        let accountName = SteamProtobufMessage.firstString(6, in: fields)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !accountName.isEmpty else {
            throw SteamCMProtocolError.malformedProtobuf
        }
        return SteamCMQRCodeAuthUpdate(
            challenge: challenge,
            tokens: SteamCMQRCodeAuthTokens(
                accountName: accountName,
                refreshToken: refreshToken
            )
        )
    }

    private static func validatedChallengeURL(_ value: String) -> URL? {
        guard let components = URLComponents(string: value),
              components.scheme?.lowercased() == "https",
              let host = components.host?.lowercased(),
              components.user == nil,
              components.password == nil,
              components.port == nil || components.port == 443,
              host == "s.team"
                || host == "steamcommunity.com"
                || host.hasSuffix(".steamcommunity.com")
                || host == "steampowered.com"
                || host.hasSuffix(".steampowered.com"),
              let url = components.url else {
            return nil
        }
        return url
    }
}

struct SteamCMMessageHeader {
    var steamID: UInt64?
    var clientSessionID: UInt32?
    var jobIDSource: UInt64?
    var jobIDTarget: UInt64?
    var targetJobName: String?
    var resultCode: Int32?
    var errorMessage: String?

    func encoded() -> Data {
        var data = Data()
        if let steamID {
            data.append(SteamProtobufMessage.fieldFixed64(1, steamID))
        }
        if let clientSessionID {
            data.append(SteamProtobufMessage.fieldVarint(2, UInt64(clientSessionID)))
        }
        if let jobIDSource {
            data.append(SteamProtobufMessage.fieldFixed64(10, jobIDSource))
        }
        if let jobIDTarget {
            data.append(SteamProtobufMessage.fieldFixed64(11, jobIDTarget))
        }
        if let targetJobName {
            data.append(SteamProtobufMessage.fieldString(12, targetJobName))
        }
        if let resultCode {
            data.append(SteamProtobufMessage.fieldInt32(13, resultCode))
        }
        if let errorMessage {
            data.append(SteamProtobufMessage.fieldString(14, errorMessage))
        }
        return data
    }

    static func decode(_ data: Data) throws -> SteamCMMessageHeader {
        let fields = try SteamProtobufMessage.decode(data)
        return SteamCMMessageHeader(
            steamID: SteamProtobufMessage.firstFixed64(1, in: fields),
            clientSessionID: SteamProtobufMessage.firstVarint(2, in: fields).map { UInt32(truncatingIfNeeded: $0) },
            jobIDSource: SteamProtobufMessage.firstFixed64(10, in: fields),
            jobIDTarget: SteamProtobufMessage.firstFixed64(11, in: fields),
            targetJobName: SteamProtobufMessage.firstString(12, in: fields),
            resultCode: SteamProtobufMessage.firstVarint(13, in: fields).map { Int32(truncatingIfNeeded: $0) },
            errorMessage: SteamProtobufMessage.firstString(14, in: fields)
        )
    }
}

struct SteamCMPacket {
    let messageID: Int
    let header: SteamCMMessageHeader
    let body: Data
}

enum SteamCMPacketCodec {
    static let protobufMask: UInt32 = 0x80000000
    static let messageMulti = 1
    static let maximumPacketBytes = 16 * 1024 * 1024
    static let maximumHeaderBytes = 1024 * 1024
    static let maximumMultiPackets = 256

    static func encode(messageID: Int, header: SteamCMMessageHeader, body: Data) throws -> Data {
        guard messageID > 0, UInt64(messageID) < UInt64(protobufMask) else {
            throw SteamCMProtocolError.malformedPacket
        }
        let headerBytes = header.encoded()
        guard headerBytes.count <= maximumHeaderBytes,
              body.count <= maximumPacketBytes,
              8 + headerBytes.count + body.count <= maximumPacketBytes else {
            throw SteamCMProtocolError.packetTooLarge
        }

        var packet = Data()
        appendUInt32LE(UInt32(messageID) | protobufMask, to: &packet)
        appendUInt32LE(UInt32(headerBytes.count), to: &packet)
        packet.append(headerBytes)
        packet.append(body)
        return packet
    }

    static func decode(_ packet: Data) throws -> SteamCMPacket {
        guard packet.count >= 8 else {
            throw SteamCMProtocolError.malformedPacket
        }
        guard packet.count <= maximumPacketBytes else {
            throw SteamCMProtocolError.packetTooLarge
        }

        let rawMessageID = readUInt32LE(packet, at: 0)
        guard (rawMessageID & protobufMask) != 0 else {
            throw SteamCMProtocolError.notProtobufPacket
        }
        let headerLength = Int(readUInt32LE(packet, at: 4))
        guard headerLength <= maximumHeaderBytes,
              headerLength <= packet.count - 8 else {
            throw SteamCMProtocolError.malformedPacket
        }

        let headerStart = 8
        let headerEnd = headerStart + headerLength
        let headerData = packet.subdata(in: headerStart..<headerEnd)
        let bodyData = packet.subdata(in: headerEnd..<packet.count)

        return SteamCMPacket(
            messageID: Int(rawMessageID & ~protobufMask),
            header: try SteamCMMessageHeader.decode(headerData),
            body: bodyData
        )
    }

    /// Expands Steam EMsg.Multi into nested protobuf packets.
    /// GZIP output is bounded before allocation and each length-prefixed frame is validated.
    static func expandMulti(_ packet: SteamCMPacket) throws -> [SteamCMPacket] {
        guard packet.messageID == messageMulti else {
            throw SteamCMProtocolError.malformedPacket
        }

        let fields = try SteamProtobufMessage.decode(packet.body)
        let expectedUncompressed = SteamProtobufMessage.firstVarint(1, in: fields) ?? 0
        guard let messageBody = SteamProtobufMessage.firstBytes(2, in: fields) else {
            throw SteamCMProtocolError.malformedPacket
        }

        let expandedBody: Data
        if expectedUncompressed > 0 {
            guard expectedUncompressed <= UInt64(maximumPacketBytes) else {
                throw SteamCMProtocolError.packetTooLarge
            }
            let outputSize = Int(expectedUncompressed)
            var output = [UInt8](repeating: 0, count: outputSize)
            let inflateResult = messageBody.withUnsafeBytes { inputBuffer in
                output.withUnsafeMutableBufferPointer { outputBuffer in
                    workshop_gzip_inflate(
                        inputBuffer.baseAddress,
                        inputBuffer.count,
                        outputBuffer.baseAddress,
                        outputBuffer.count
                    )
                }
            }
            guard inflateResult == 0 else {
                throw SteamCMProtocolError.malformedPacket
            }
            expandedBody = Data(output)
        } else {
            expandedBody = messageBody
        }

        guard !expandedBody.isEmpty else {
            throw SteamCMProtocolError.malformedPacket
        }

        var packets: [SteamCMPacket] = []
        var offset = 0
        while offset < expandedBody.count {
            guard expandedBody.count - offset >= 4 else {
                throw SteamCMProtocolError.malformedPacket
            }
            let length = Int(readUInt32LE(expandedBody, at: offset))
            offset += 4
            guard length > 0,
                  length <= maximumPacketBytes,
                  length <= expandedBody.count - offset else {
                throw SteamCMProtocolError.malformedPacket
            }

            let nestedData = expandedBody.subdata(in: offset..<(offset + length))
            packets.append(try decode(nestedData))
            guard packets.count <= maximumMultiPackets else {
                throw SteamCMProtocolError.packetTooLarge
            }
            offset += length
        }

        return packets
    }

    private static func appendUInt32LE(_ value: UInt32, to data: inout Data) {
        for index in 0..<4 {
            data.append(UInt8((value >> (index * 8)) & 0xFF))
        }
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        var value: UInt32 = 0
        for index in 0..<4 {
            value |= UInt32(data[offset + index]) << (index * 8)
        }
        return value
    }
}

enum SteamCMMessageBuilder {
    static let messageMulti = 1
    static let messageClientGetDepotDecryptionKey = 5438
    static let messageClientGetDepotDecryptionKeyResponse = 5439
    static let messageClientPICSProductInfoRequest = 8903
    static let messageClientPICSProductInfoResponse = 8904
    static let messageClientPICSAccessTokenRequest = 8905
    static let messageClientPICSAccessTokenResponse = 8906
    static let messageClientHeartBeat = 703
    static let messageClientLogOnResponse = 751
    static let messageClientLoggedOff = 757
    static let messageServiceMethodResponse = 147
    static let messageServiceMethodCallFromClient = 151
    static let messageServiceMethodCallFromClientNonAuthed = 9804
    static let messageClientHello = 9805
    static let messageClientLogon = 5514
    static let protocolVersion: UInt64 = 65581
    static let clientPackageVersion: UInt64 = 1771
    // EOSType.IOSUnknown from SteamKit/Steam's current public enum definitions.
    static let iosUnknownOSType: Int32 = -600
    static let anonymousSteamID: UInt64 = (UInt64(1) << 56) | (UInt64(10) << 52)
    // SteamKit uses the public-universe Individual account with account ID 0
    // and DesktopInstance (1) for the initial authenticated LogOn header.
    static let authenticatedLogonInitialSteamID: UInt64 =
        (UInt64(1) << 56) | (UInt64(1) << 52) | (UInt64(1) << 32)

    // Use a stable demo identity, not hardware-derived identifiers.
    // Steam's protocol expects the legacy and nested obfuscated IPv4 fields.
    static let obfuscatedLoopbackIPv4: UInt32 = 0xC5ADF00C

    static func clientHelloPacket() throws -> Data {
        let body = SteamProtobufMessage.fieldVarint(1, protocolVersion)
        return try SteamCMPacketCodec.encode(
            messageID: messageClientHello,
            header: SteamCMMessageHeader(),
            body: body
        )
    }

    static func anonymousLogonPacket() throws -> Data {
        var body = Data()
        body.append(SteamProtobufMessage.fieldVarint(1, protocolVersion))
        body.append(SteamProtobufMessage.fieldVarint(2, UInt64(obfuscatedLoopbackIPv4)))
        body.append(SteamProtobufMessage.fieldVarint(3, 0))
        body.append(SteamProtobufMessage.fieldVarint(5, clientPackageVersion))
        body.append(SteamProtobufMessage.fieldString(6, "english"))
        body.append(SteamProtobufMessage.fieldVarint(7, UInt64(UInt32(bitPattern: iosUnknownOSType))))
        let ipAddress = SteamProtobufMessage.fieldVarint(1, UInt64(obfuscatedLoopbackIPv4))
        body.append(SteamProtobufMessage.fieldBytes(11, ipAddress))
        body.append(SteamProtobufMessage.fieldString(96, "WorkshopDownloader-iOS"))
        body.append(SteamProtobufMessage.fieldBytes(30, anonymousMachineID()))
        body.append(SteamProtobufMessage.fieldVarint(102, 1))

        return try SteamCMPacketCodec.encode(
            messageID: messageClientLogon,
            header: SteamCMMessageHeader(steamID: anonymousSteamID, clientSessionID: 0),
            body: body
        )
    }

    /// Valve's CMsgClientLogon includes a KeyValue machine_id. This value is
    /// deterministic and derived only from fixed project strings, not device hardware.
    static func anonymousMachineID() -> Data {
        var data = Data()
        data.append(0) // KEY_VALUE_TYPE_NONE
        appendNullTerminated("MessageObject", to: &data)
        appendKeyValueString("BB3", "37a0cdcdc9d094d422995d00871bd5f6767daf2f", to: &data)
        appendKeyValueString("FF2", "f00a74eb6cc1c52206dbfb2d591e1dc580b24986", to: &data)
        appendKeyValueString("3B3", "2b25bed915ae9a8cd2921ee4916266fe55c8050f", to: &data)
        data.append(8) // KEY_VALUE_TYPE_END for MessageObject
        data.append(8) // KEY_VALUE_TYPE_END for root
        return data
    }

    private static func appendKeyValueString(_ key: String, _ value: String, to data: inout Data) {
        data.append(1) // KEY_VALUE_TYPE_STRING
        appendNullTerminated(key, to: &data)
        appendNullTerminated(value, to: &data)
    }

    private static func appendNullTerminated(_ value: String, to data: inout Data) {
        data.append(contentsOf: value.utf8)
        data.append(0)
    }

    static func authenticatedLogonPacket(account: SteamCMAccountSession) throws -> Data {
        guard !account.accountName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !account.refreshToken.isEmpty else {
            throw SteamCMProtocolError.malformedProtobuf
        }

        var body = Data()
        body.append(SteamProtobufMessage.fieldVarint(1, protocolVersion))
        body.append(SteamProtobufMessage.fieldVarint(2, UInt64(obfuscatedLoopbackIPv4)))
        body.append(SteamProtobufMessage.fieldVarint(3, 0))
        body.append(SteamProtobufMessage.fieldVarint(5, clientPackageVersion))
        body.append(SteamProtobufMessage.fieldString(6, "english"))
        body.append(SteamProtobufMessage.fieldVarint(7, UInt64(UInt32(bitPattern: iosUnknownOSType))))
        body.append(SteamProtobufMessage.fieldBytes(11, SteamProtobufMessage.fieldVarint(1, UInt64(obfuscatedLoopbackIPv4))))
        body.append(SteamProtobufMessage.fieldBytes(30, anonymousMachineID()))
        body.append(SteamProtobufMessage.fieldString(50, account.accountName))
        body.append(SteamProtobufMessage.fieldString(96, "WorkshopDownloader-iOS"))
        body.append(SteamProtobufMessage.fieldVarint(102, 1))
        // SteamKit sends the QR flow's Refresh Token in CMsgClientLogon.access_token.
        // Never include this value in diagnostics or metadata.
        body.append(SteamProtobufMessage.fieldString(108, account.refreshToken))

        // SteamKit constructs the initial authenticated SteamID from account ID 0
        // and DesktopInstance (1). The real SteamID is assigned after LogOnResponse.
        // A previously stored SteamID must not alter this initial header.
        return try SteamCMPacketCodec.encode(
            messageID: messageClientLogon,
            header: SteamCMMessageHeader(
                steamID: authenticatedLogonInitialSteamID,
                clientSessionID: 0
            ),
            body: body
        )
    }

    static func publishedFileDetailsRequestBody(
        publishedFileIDs: [UInt64],
        includeChildren: Bool,
        includeAdditionalPreviews: Bool = false,
        shortDescriptionOnly: Bool = true
    ) -> Data {
        var body = Data()
        for publishedFileID in publishedFileIDs where publishedFileID > 0 {
            body.append(SteamProtobufMessage.fieldFixed64(1, publishedFileID))
        }
        body.append(SteamProtobufMessage.fieldVarint(2, 0)) // includetags
        body.append(SteamProtobufMessage.fieldVarint(3, includeAdditionalPreviews ? 1 : 0)) // includeadditionalpreviews
        body.append(SteamProtobufMessage.fieldVarint(4, includeChildren ? 1 : 0))
        body.append(SteamProtobufMessage.fieldVarint(5, 0)) // includekvtags
        body.append(SteamProtobufMessage.fieldVarint(6, 0)) // includevotes
        body.append(SteamProtobufMessage.fieldVarint(8, shortDescriptionOnly ? 1 : 0)) // short_description
        return body
    }

    /// Builds a public Steam Workshop QueryFiles request for the game's ready-to-use items.
    /// Field numbers follow steammessages_publishedfile.steamclient.proto.
    static func publishedFileQueryFilesRequestBody(
        appID: UInt32,
        creatorAppID: UInt32,
        query: String,
        page: UInt32,
        queryType: UInt32,
        days: UInt32?,
        cursor: String? = nil,
        pageSize: UInt32 = 30
    ) -> Data {
        var body = Data()
        body.append(SteamProtobufMessage.fieldVarint(1, UInt64(queryType)))
        body.append(SteamProtobufMessage.fieldVarint(2, UInt64(page)))
        body.append(SteamProtobufMessage.fieldVarint(3, UInt64(min(max(pageSize, 1), 30))))
        body.append(SteamProtobufMessage.fieldVarint(4, UInt64(creatorAppID)))
        body.append(SteamProtobufMessage.fieldVarint(5, UInt64(appID)))
        if let cursor, !cursor.isEmpty {
            body.append(SteamProtobufMessage.fieldString(39, cursor))
        }
        body.append(SteamProtobufMessage.fieldString(11, query))
        body.append(SteamProtobufMessage.fieldVarint(12, 18)) // EPublishedFileInfoMatchingFileType.Items_ReadyToUse
        if let days {
            body.append(SteamProtobufMessage.fieldVarint(14, UInt64(days)))
        }
        body.append(SteamProtobufMessage.fieldVarint(18, 1)) // return_tags
        body.append(SteamProtobufMessage.fieldVarint(20, 1)) // return_previews
        body.append(SteamProtobufMessage.fieldVarint(22, 1)) // return_short_description
        body.append(SteamProtobufMessage.fieldInt32(33, 6)) // schinese
        body.append(SteamProtobufMessage.fieldVarint(37, 1)) // return_details
        body.append(SteamProtobufMessage.fieldVarint(38, 1)) // strip_description_bbcode
        return body
    }

    /// Requests the current Workshop author-snapshot revision for one public item.
    /// EPublishedFileRevision_AuthorSnapshot is value 6 in Steam's published-file protocol.
    static func publishedFileItemInfoRequestBody(
        appID: UInt32,
        publishedFileID: UInt64
    ) -> Data {
        let authorSnapshot = SteamProtobufMessage.fieldFixed64(1, publishedFileID)
            + SteamProtobufMessage.fieldVarint(3, 6)
        return SteamProtobufMessage.fieldVarint(1, UInt64(appID))
            + SteamProtobufMessage.fieldBytes(3, authorSnapshot)
            + SteamProtobufMessage.fieldVarint(4, 6)
    }

    static func publishedFileChangeHistoryRequestBody(
        publishedFileID: UInt64,
        count: UInt32 = 50,
        language: Int32 = 6
    ) -> Data {
        SteamProtobufMessage.fieldFixed64(1, publishedFileID)
            + SteamProtobufMessage.fieldVarint(3, 0)
            + SteamProtobufMessage.fieldVarint(4, UInt64(min(max(count, 1), 100)))
            + SteamProtobufMessage.fieldInt32(5, language)
    }

    static func qrBeginAuthRequestBody(
        deviceFriendlyName: String = "WorkshopDownloader iOS"
    ) -> Data {
        let platformType: UInt64 = 1 // EAuthTokenPlatformType.SteamClient
        let deviceDetails = SteamProtobufMessage.fieldString(1, deviceFriendlyName)
            + SteamProtobufMessage.fieldVarint(2, platformType)
            + SteamProtobufMessage.fieldInt32(3, iosUnknownOSType)
        // Match SteamKit's BeginAuthSessionViaQR request: platform and device
        // identity are carried only inside device_details.
        return SteamProtobufMessage.fieldBytes(3, deviceDetails)
            + SteamProtobufMessage.fieldString(4, "Client")
    }

    static func qrPollAuthRequestBody(
        clientID: UInt64,
        requestID: Data
    ) -> Data {
        SteamProtobufMessage.fieldVarint(1, clientID)
            + SteamProtobufMessage.fieldBytes(2, requestID)
    }

    static func nonAuthenticatedServiceMethodPacket(
        methodName: String,
        jobID: UInt64,
        body: Data
    ) throws -> Data {
        let header = SteamCMMessageHeader(
            jobIDSource: jobID,
            targetJobName: methodName
        )
        return try SteamCMPacketCodec.encode(
            messageID: messageServiceMethodCallFromClientNonAuthed,
            header: header,
            body: body
        )
    }

    static func clientRequestPacket(
        messageID: Int,
        jobID: UInt64,
        steamID: UInt64,
        sessionID: UInt32,
        targetJobName: String? = nil,
        body: Data
    ) throws -> Data {
        let header = SteamCMMessageHeader(
            steamID: steamID,
            clientSessionID: sessionID,
            jobIDSource: jobID,
            targetJobName: targetJobName
        )
        return try SteamCMPacketCodec.encode(
            messageID: messageID,
            header: header,
            body: body
        )
    }

    static func serviceMethodPacket(
        methodName: String,
        jobID: UInt64,
        steamID: UInt64,
        sessionID: UInt32,
        body: Data
    ) throws -> Data {
        try clientRequestPacket(
            messageID: messageServiceMethodCallFromClient,
            jobID: jobID,
            steamID: steamID,
            sessionID: sessionID,
            targetJobName: methodName,
            body: body
        )
    }

    static func picsPackageInfoRequestBody(packageID: UInt32, accessToken: UInt64 = 0) -> Data {
        let packageInfo = SteamProtobufMessage.fieldVarint(1, UInt64(packageID))
            + SteamProtobufMessage.fieldVarint(2, accessToken)
        return SteamProtobufMessage.fieldBytes(1, packageInfo)
    }

    static func picsProductInfoRequestBody(appID: UInt32, accessToken: UInt64) -> Data {
        let appInfo = SteamProtobufMessage.fieldVarint(1, UInt64(appID))
            + SteamProtobufMessage.fieldVarint(2, accessToken)
            + SteamProtobufMessage.fieldVarint(3, 0)
        return SteamProtobufMessage.fieldBytes(2, appInfo)
    }

    static func picsAccessTokenRequestBody(appID: UInt32) -> Data {
        SteamProtobufMessage.fieldVarint(2, UInt64(appID))
    }

    static func depotDecryptionKeyRequestBody(appID: UInt32, depotID: UInt32) -> Data {
        SteamProtobufMessage.fieldVarint(1, UInt64(depotID))
            + SteamProtobufMessage.fieldVarint(2, UInt64(appID))
    }

    static func manifestRequestCodeBody(
        appID: UInt32,
        depotID: UInt32,
        manifestID: UInt64,
        branch: String = "public"
    ) -> Data {
        var body = Data()
        body.append(SteamProtobufMessage.fieldVarint(1, UInt64(appID)))
        body.append(SteamProtobufMessage.fieldVarint(2, UInt64(depotID)))
        body.append(SteamProtobufMessage.fieldVarint(3, manifestID))
        // Steam's protocol treats an omitted app_branch as the public branch.
        // Match SteamKit/ValvePython clients: only send app_branch for non-public branches.
        if !branch.isEmpty && branch.caseInsensitiveCompare("public") != .orderedSame {
            body.append(SteamProtobufMessage.fieldString(4, branch))
        }
        return body
    }

    static func cdnAuthTokenBody(appID: UInt32, depotID: UInt32, hostName: String) -> Data {
        var body = Data()
        body.append(SteamProtobufMessage.fieldVarint(1, UInt64(depotID)))
        body.append(SteamProtobufMessage.fieldString(2, hostName))
        body.append(SteamProtobufMessage.fieldVarint(3, UInt64(appID)))
        return body
    }

    static func heartbeatReplyPacket(steamID: UInt64, sessionID: UInt32) throws -> Data {
        let header = SteamCMMessageHeader(steamID: steamID, clientSessionID: sessionID)
        let body = SteamProtobufMessage.fieldVarint(1, 0)
        return try SteamCMPacketCodec.encode(
            messageID: messageClientHeartBeat,
            header: header,
            body: body
        )
    }
}
