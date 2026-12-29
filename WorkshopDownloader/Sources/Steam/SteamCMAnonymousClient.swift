import Foundation
import Security


/// Keeps the most recently successful public Workshop CM endpoint for this app run.
/// The cache contains only a public server hostname; it never stores account data.
private actor SteamCMWorkshopEndpointAffinity {
    static let shared = SteamCMWorkshopEndpointAffinity()

    private var preferredEndpoint: String?
    private var lastMeasuredAt: TimeInterval?

    /// Reuse the last measured winner briefly; periodically remeasure so a
    /// network change or a stale regional route can select a better CM node.
    func endpointIfFresh(maxAge: TimeInterval) -> String? {
        guard let preferredEndpoint,
              let lastMeasuredAt,
              ProcessInfo.processInfo.systemUptime - lastMeasuredAt <= maxAge else {
            return nil
        }
        return preferredEndpoint
    }

    func recordSuccess(_ endpoint: String, measuredAt: TimeInterval? = nil) {
        preferredEndpoint = endpoint
        if let measuredAt {
            lastMeasuredAt = measuredAt
        }
    }

    func clearIfMatches(_ endpoint: String) {
        guard preferredEndpoint?.caseInsensitiveCompare(endpoint) == .orderedSame else {
            return
        }
        preferredEndpoint = nil
        lastMeasuredAt = nil
    }
}

enum SteamCMDeadline {
    /// Returns the time left against one monotonic deadline.
    /// Non-finite or expired deadlines are treated as exhausted.
    static func remainingTime(until deadline: TimeInterval, now: TimeInterval) -> TimeInterval? {
        guard deadline.isFinite, now.isFinite else { return nil }
        let remaining = deadline - now
        return remaining > 0 ? remaining : nil
    }
    /// Returns the portion of a total budget left for the core request after reserving
    /// time for a best-effort diagnostic that must not extend the overall deadline.
    static func coreBudget(totalBudget: TimeInterval, reservedBudget: TimeInterval) -> TimeInterval? {
        guard totalBudget.isFinite, totalBudget > 0,
              reservedBudget.isFinite, reservedBudget >= 0,
              reservedBudget < totalBudget else { return nil }
        return totalBudget - reservedBudget
    }

    static func attemptDeadline(globalDeadline: TimeInterval, now: TimeInterval, maximumDuration: TimeInterval) -> TimeInterval? {
        guard let remaining = remainingTime(until: globalDeadline, now: now),
              maximumDuration.isFinite, maximumDuration > 0 else { return nil }
        return now + min(remaining, maximumDuration)
    }
}

private struct SteamCMServiceAttemptOutcome: Sendable {
    let endpoint: String
    let response: Data?
    let elapsedMilliseconds: Int
    let failureDescription: String?
}

private struct SteamCMDirectoryEnvelope: Decodable {
    let response: SteamCMDirectoryResponse
}

private struct SteamCMDirectoryResponse: Decodable {
    let serverlist: [SteamCMServerDTO]
}

private struct SteamCMServerDTO: Decodable {
    let endpoint: String
    let type: String
    let dc: String

    enum CodingKeys: String, CodingKey {
        case endpoint
        case type
        case dc
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        endpoint = try values.decode(String.self, forKey: .endpoint)
        type = try values.decode(String.self, forKey: .type)
        dc = try values.decodeIfPresent(String.self, forKey: .dc) ?? ""
    }
}

struct SteamCMCDNAuthToken {
    let query: String
    let expirationEpochSeconds: UInt64
}

struct SteamCMAnonymousClient: Sendable {
    private let maximumCMServers = 5
    private let serviceRequestTimeout = 15.0
    private static let picsTotalRequestBudget: TimeInterval = 40
    private static let picsPackageInfoDiagnosticBudget: TimeInterval = 5
    private static let lastResortCMServers = [
        "cmp2-hkg1.steamserver.net:443",
        "cmp2-tyo3.steamserver.net:443"
    ]
    private let diagnosticLog: @Sendable (String) -> Void
    private let accountSession: SteamCMAccountSession?

    init(
        accountSession: SteamCMAccountSession? = nil,
        diagnosticLog: @escaping @Sendable (String) -> Void = { SteamDiagnosticLog.shared.append($0) }
    ) {
        self.accountSession = accountSession
        self.diagnosticLog = diagnosticLog
    }

    func verifyAccountSession() async throws -> SteamCMAccountSession {
        guard let accountSession else {
            throw SteamCMProtocolError.authenticatedLogonRejected(2, "No Steam account session is available.")
        }
        let servers: [String]
        do {
            servers = try await loadCMServers()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            diagnosticLog("Authenticated CM verification: directory unavailable; using the verified fallback endpoint.")
            servers = Self.lastResortCMServers
        }
        let resolvedServers = servers.isEmpty ? Self.lastResortCMServers : servers
        let candidates = Self.serviceConnectionCandidates(from: resolvedServers, maximumPrimary: maximumCMServers)
        var failures: [String] = []

        for (index, endpoint) in candidates.enumerated() {
            try Task.checkCancellation()
            do {
                let steamID = try await performAuthenticatedLogon(
                    endpoint: endpoint,
                    candidateNumber: index + 1,
                    account: accountSession
                )
                return SteamCMAccountSession(
                    accountName: accountSession.accountName,
                    refreshToken: accountSession.refreshToken,
                    steamID64: steamID
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as SteamCMProtocolError {
                if case .authenticatedLogonRejected = error {
                    throw error
                }
                let detail = SteamDiagnosticLog.describe(error)
                failures.append("candidate \(index + 1): \(detail)")
                diagnosticLog("Authenticated CM verification candidate \(index + 1) failed: \(detail)")
            } catch {
                let detail = SteamDiagnosticLog.describe(error)
                failures.append("candidate \(index + 1): \(detail)")
                diagnosticLog("Authenticated CM verification candidate \(index + 1) failed: \(detail)")
            }
        }
        if !failures.isEmpty {
            throw SteamCMProtocolError.cmAttemptsFailed(failures)
        }
        throw SteamCMProtocolError.noCMServers
    }

    private func performAuthenticatedLogon(
        endpoint: String,
        candidateNumber: Int,
        account: SteamCMAccountSession
    ) async throws -> UInt64 {
        try Task.checkCancellation()
        guard let webSocketURL = URL(string: "wss://\(endpoint)/cmsocket/") else {
            throw SteamCMProtocolError.noCMServers
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = serviceRequestTimeout
        configuration.timeoutIntervalForResource = serviceRequestTimeout + 10
        let connectionGate = SteamCMConnectionGate()
        let delegate = SteamCMWebSocketDelegate(connectionGate: connectionGate)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        var request = URLRequest(url: webSocketURL, timeoutInterval: serviceRequestTimeout)
        request.setValue("WorkshopDownloader-iOS/0.1", forHTTPHeaderField: "User-Agent")
        let socket = session.webSocketTask(with: request)
        socket.maximumMessageSize = SteamCMPacketCodec.maximumPacketBytes
        defer {
            socket.cancel(with: .goingAway, reason: nil)
            session.invalidateAndCancel()
        }

        return try await withTaskCancellationHandler(operation: {
            socket.resume()
            try await connectionGate.wait(timeout: serviceRequestTimeout) {
                socket.cancel(with: .goingAway, reason: nil)
            }
            try Task.checkCancellation()
            try await socket.send(.data(SteamCMMessageBuilder.clientHelloPacket()))
            try await socket.send(.data(SteamCMMessageBuilder.authenticatedLogonPacket(account: account)))
            let context = try await receiveAuthenticatedLogon(socket)
            diagnosticLog("Authenticated CM verification candidate \(candidateNumber): Steam logon accepted (SteamID withheld).")
            return context.steamID
        }, onCancel: {
            socket.cancel(with: .goingAway, reason: nil)
            session.invalidateAndCancel()
        })
    }

    func beginQRCodeAuthentication() async throws -> SteamCMQRCodeAuthChallenge {
        let body = SteamCMMessageBuilder.qrBeginAuthRequestBody()
        let response = try await performServiceMethod(
            methodName: "Authentication.BeginAuthSessionViaQR#1",
            requestBody: body,
            nonAuthenticated: true
        )
        return try SteamCMQRCodeAuthParser.parseBeginResponse(response)
    }

    func pollQRCodeAuthentication(
        challenge: SteamCMQRCodeAuthChallenge
    ) async throws -> SteamCMQRCodeAuthUpdate {
        let body = SteamCMMessageBuilder.qrPollAuthRequestBody(
            clientID: challenge.clientID,
            requestID: challenge.requestID
        )
        let response = try await performServiceMethod(
            methodName: "Authentication.PollAuthSessionStatus#1",
            requestBody: body,
            nonAuthenticated: true
        )
        return try SteamCMQRCodeAuthParser.parsePollResponse(response, previous: challenge)
    }

    func requestManifestRequestCode(
        appID: UInt32,
        depotID: UInt32,
        manifestID: UInt64,
        branch: String = "public"
    ) async throws -> UInt64 {
        try Task.checkCancellation()
        diagnosticLog("Steam CM manifest request: appID=\(appID), depotID=\(depotID), manifestID=\(manifestID), branch=\(branch).")
        let body = SteamCMMessageBuilder.manifestRequestCodeBody(
            appID: appID,
            depotID: depotID,
            manifestID: manifestID,
            branch: branch
        )
        let response = try await performServiceMethod(
            methodName: "ContentServerDirectory.GetManifestRequestCode#1",
            requestBody: body
        )
        let fields = try SteamProtobufMessage.decode(response)
        let requestCode = SteamProtobufMessage.firstVarint(1, in: fields) ?? 0
        guard requestCode > 0 else {
            throw SteamCMProtocolError.manifestRequestCodeUnavailable
        }
        return requestCode
    }

    /// Reads the public AuthorSnapshot revision for a Workshop item.
    /// Snapshot compatibility bounds are retained as metadata; they are not Steam depot branch names.
    func requestWorkshopAuthorSnapshots(
        appID: UInt32,
        publishedFileID: UInt64
    ) async throws -> SteamCMPublishedFileItemInfo? {
        try Task.checkCancellation()
        guard publishedFileID > 0 else {
            throw SteamCMProtocolError.malformedProtobuf
        }
        diagnosticLog(
            "Steam CM Workshop snapshots: requesting PublishedFileID=\(publishedFileID), revision=AuthorSnapshot."
        )
        let body = SteamCMMessageBuilder.publishedFileItemInfoRequestBody(
            appID: appID,
            publishedFileID: publishedFileID
        )
        let response = try await performServiceMethod(
            methodName: "PublishedFile.GetItemInfo#1",
            requestBody: body
        )
        let items = try SteamCMPublishedFileVersionParser.parseItemInfo(response)
        let item = items.first { $0.publishedFileID == publishedFileID }
        diagnosticLog(
            "Steam CM Workshop snapshots: itemFound=\(item != nil), authorSnapshotCount=\(item?.authorSnapshots.count ?? 0), PublishedFileID=\(publishedFileID)."
        )
        return item
    }

    /// Reads only saved Workshop change-history snapshots. Ordinary edit history entries
    /// without a saved manifest are retained by Steam but cannot be used as download candidates.
    func requestWorkshopChangeHistory(
        publishedFileID: UInt64,
        count: UInt32 = 50
    ) async throws -> [SteamCMPublishedFileChangeSnapshot] {
        try Task.checkCancellation()
        guard publishedFileID > 0 else {
            throw SteamCMProtocolError.malformedProtobuf
        }
        let body = SteamCMMessageBuilder.publishedFileChangeHistoryRequestBody(
            publishedFileID: publishedFileID,
            count: count
        )
        let response = try await performServiceMethod(
            methodName: "PublishedFile.GetChangeHistory#1",
            requestBody: body
        )
        let entries = try SteamCMPublishedFileVersionParser.parseChangeHistory(response)
        let savedCount = entries.filter(\.savedSnapshot).count
        diagnosticLog(
            "Steam CM Workshop history: PublishedFileID=\(publishedFileID), entries=\(entries.count), savedSnapshots=\(savedCount)."
        )
        return entries
    }

    /// Retrieves the public Workshop item's complete metadata through Steam CM.
    /// This is the primary fast path when opening a public Workshop detail.
    func requestWorkshopItemDetails(publishedFileID: String) async throws -> SteamCMPublishedFileDetails {
        try Task.checkCancellation()
        guard let numericID = UInt64(publishedFileID), numericID > 0 else {
            throw SteamCMProtocolError.malformedProtobuf
        }

        let records = try await requestPublishedFileDetails(
            publishedFileIDs: [numericID],
            includeChildren: true,
            shortDescriptionOnly: false
        )
        guard let record = records.first(where: { $0.publishedFileID == numericID }) else {
            throw SteamCMProtocolError.malformedProtobuf
        }
        diagnosticLog(
            "Steam CM Workshop detail metadata: PublishedFileID=\(numericID), result=\(record.result), fileSizePresent=\(record.fileSize != nil), hcontentFilePresent=\(record.hcontentFile != nil), consumerAppIDPresent=\(record.consumerAppID != nil), visibilityPresent=\(record.visibility != nil), descriptionCharacters=\((record.fileDescription ?? record.shortDescription ?? "").count)."
        )
        return record
    }

    /// Retrieves the public Workshop item's declared dependency IDs through Steam CM.
    /// This avoids relying on the Steam Community HTML page for RequiredItems.
    func requestWorkshopRequiredItems(
        publishedFileID: String
    ) async throws -> [SteamWorkshopRequiredItem] {
        try Task.checkCancellation()
        guard let numericID = UInt64(publishedFileID), numericID > 0 else {
            throw SteamCMProtocolError.malformedProtobuf
        }

        diagnosticLog("Steam CM Workshop dependencies: requesting PublishedFileID=\(numericID), includechildren=true.")
        let parentDetails = try await requestPublishedFileDetails(
            publishedFileIDs: [numericID],
            includeChildren: true
        )
        guard let parent = parentDetails.first(where: { $0.publishedFileID == numericID }),
              parent.result == 1 else {
            throw SteamCMProtocolError.malformedProtobuf
        }

        let childIDs = Array(Set(parent.childPublishedFileIDs.filter { $0 > 0 && $0 != numericID })).sorted()
        if let declaredCount = parent.declaredChildCount,
           declaredCount != UInt64(childIDs.count) {
            diagnosticLog(
                "Steam CM Workshop dependencies: child count mismatch PublishedFileID=\(numericID), declared=\(declaredCount), returned=\(childIDs.count)."
            )
            throw SteamCMProtocolError.malformedProtobuf
        }
        guard parent.declaredChildCount != nil || !childIDs.isEmpty else {
            // Do not interpret a response that omitted both count and children as a
            // verified empty dependency list.
            throw SteamCMProtocolError.malformedProtobuf
        }

        guard !childIDs.isEmpty else {
            diagnosticLog("Steam CM Workshop dependencies: verified PublishedFileID=\(numericID), count=0.")
            return []
        }

        var titlesByID: [UInt64: String] = [:]
        for start in stride(from: 0, to: childIDs.count, by: 50) {
            try Task.checkCancellation()
            let end = min(start + 50, childIDs.count)
            let chunk = Array(childIDs[start..<end])
            do {
                let details = try await requestPublishedFileDetails(
                    publishedFileIDs: chunk,
                    includeChildren: false
                )
                for detail in details where detail.result == 1 {
                    if let title = detail.title?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !title.isEmpty {
                        titlesByID[detail.publishedFileID] = title
                    }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                diagnosticLog(
                    "Steam CM Workshop dependency titles unavailable: parent=\(numericID), chunk=\(start / 50 + 1), error=\(SteamDiagnosticLog.describe(error))."
                )
                break
            }
        }

        let items = childIDs.map { childID in
            SteamWorkshopRequiredItem(
                publishedFileID: String(childID),
                title: titlesByID[childID] ?? "Workshop \(childID)"
            )
        }
        diagnosticLog("Steam CM Workshop dependencies: verified PublishedFileID=\(numericID), count=\(items.count).")
        return items
    }

    /// Retrieves public preview URLs from Steam CM without using api.steampowered.com.
    func requestWorkshopPreviewURLs(
        publishedFileIDs: [String]
    ) async throws -> [String: URL] {
        try Task.checkCancellation()
        var seen = Set<UInt64>()
        let ids = publishedFileIDs.compactMap(UInt64.init).filter { $0 > 0 && seen.insert($0).inserted }
        guard !ids.isEmpty else { return [:] }

        var previews: [String: URL] = [:]
        for start in stride(from: 0, to: ids.count, by: 50) {
            try Task.checkCancellation()
            let end = min(start + 50, ids.count)
            let details = try await requestPublishedFileDetails(
                publishedFileIDs: Array(ids[start..<end]),
                includeChildren: false,
                includeAdditionalPreviews: true
            )
            for detail in details where detail.result == 1 {
                if let preview = detail.previewURLs.first {
                    previews[String(detail.publishedFileID)] = preview
                }
            }
        }
        diagnosticLog("Steam CM Workshop previews: requested=\(ids.count), resolved=\(previews.count).")
        return previews
    }

    /// Searches public Workshop items through the Steam Client Unified service.
    /// It uses the same HK-first WSS metadata route as direct dependency lookups.
    func requestWorkshopBrowse(
        appID: UInt32,
        query: String,
        page: Int,
        sort: SteamWorkshopBrowseSort,
        cursor: String? = nil
    ) async throws -> SteamWorkshopBrowsePage {
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveSort = normalizedQuery.isEmpty && sort == .searchRelevance
            ? SteamWorkshopBrowseSort.trending7Days
            : sort
        guard appID > 0, (1...1_000).contains(page) else {
            throw SteamCMProtocolError.malformedProtobuf
        }
        let effectiveCursor = cursor ?? (page == 1 ? "*" : nil)

        let requestBody = SteamCMMessageBuilder.publishedFileQueryFilesRequestBody(
            appID: appID,
            creatorAppID: appID,
            query: normalizedQuery,
            page: UInt32(page),
            queryType: effectiveSort.unifiedQueryType,
            days: effectiveSort.unifiedTrendDays,
            cursor: effectiveCursor
        )
        diagnosticLog(
            "Steam CM Workshop browse: QueryFiles request appID=\(appID), page=\(page), cursorPresent=\(effectiveCursor != nil), sort=\(effectiveSort.rawValue), queryLength=\(normalizedQuery.utf8.count)."
        )
        let response = try await performServiceMethod(
            methodName: "PublishedFile.QueryFiles#1",
            requestBody: requestBody,
            preferResponsiveEndpoints: true
        )
        let result = try SteamCMWorkshopQueryParser.parse(
            response,
            appID: String(appID),
            page: page,
            pageSize: 30
        )
        let firstIDs = result.items.prefix(10).map(\.publishedFileID).joined(separator: ",")
        diagnosticLog(
            "Steam CM Workshop browse: QueryFiles succeeded, page=\(page), items=\(result.items.count), hasNextPage=\(result.hasNextPage), firstIDs=\(firstIDs)."
        )
        return result
    }

    private func requestPublishedFileDetails(
        publishedFileIDs: [UInt64],
        includeChildren: Bool,
        includeAdditionalPreviews: Bool = false,
        shortDescriptionOnly: Bool = true
    ) async throws -> [SteamCMPublishedFileDetails] {
        let validIDs = Array(Set(publishedFileIDs.filter { $0 > 0 })).sorted()
        guard !validIDs.isEmpty else { return [] }
        let requestBody = SteamCMMessageBuilder.publishedFileDetailsRequestBody(
            publishedFileIDs: validIDs,
            includeChildren: includeChildren,
            includeAdditionalPreviews: includeAdditionalPreviews,
            shortDescriptionOnly: shortDescriptionOnly
        )
        let response = try await performServiceMethod(
            methodName: "PublishedFile.GetDetails#1",
            requestBody: requestBody,
            preferResponsiveEndpoints: true
        )
        return try SteamCMPublishedFileDetailsParser.parse(response)
    }

    func requestDepotDecryptionKey(
        appID: UInt32,
        depotID: UInt32
    ) async throws -> Data {
        try Task.checkCancellation()
        let requestBody = SteamCMMessageBuilder.depotDecryptionKeyRequestBody(
            appID: appID,
            depotID: depotID
        )
        let servers = try await loadCMServers()
        guard !servers.isEmpty else {
            throw SteamCMProtocolError.noCMServers
        }

        var failures: [String] = []
        let candidates = Self.serviceConnectionCandidates(from: servers, maximumPrimary: maximumCMServers)
        for (index, endpoint) in candidates.enumerated() {
            try Task.checkCancellation()
            do {
                let response = try await performServiceMethod(
                    methodName: "ClientGetDepotDecryptionKey",
                    requestBody: requestBody,
                    endpoint: endpoint,
                    candidateNumber: index + 1,
                    requestMessageID: SteamCMMessageBuilder.messageClientGetDepotDecryptionKey,
                    responseMessageID: SteamCMMessageBuilder.messageClientGetDepotDecryptionKeyResponse,
                    targetJobName: nil
                )
                let fields = try SteamProtobufMessage.decode(response)
                let result = Int32(truncatingIfNeeded: SteamProtobufMessage.firstVarint(1, in: fields) ?? 2)
                guard result == 1 else {
                    throw SteamCMProtocolError.depotKeyRejected(result)
                }
                let responseDepotID = UInt32(truncatingIfNeeded: SteamProtobufMessage.firstVarint(2, in: fields) ?? 0)
                guard responseDepotID == depotID,
                      let key = SteamProtobufMessage.firstBytes(3, in: fields),
                      key.count == 32 else {
                    throw SteamCMProtocolError.malformedProtobuf
                }
                diagnosticLog("Steam granted a 32-byte depot key for the requested depot.")
                return key
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as SteamCMProtocolError {
                if Task.isCancelled { throw CancellationError() }
                switch error {
                case .anonymousLogonRejected, .authenticatedLogonRejected,
                     .depotKeyRejected, .serviceMethodRejected:
                    throw error
                default:
                    let detail = SteamDiagnosticLog.describe(error)
                    failures.append("candidate \(index + 1): \(detail)")
                    diagnosticLog("Depot-key request candidate \(index + 1) failed: \(detail)")
                }
            } catch {
                if Task.isCancelled { throw CancellationError() }
                let detail = SteamDiagnosticLog.describe(error)
                failures.append("candidate \(index + 1): \(detail)")
                diagnosticLog("Depot-key request candidate \(index + 1) failed: \(detail)")
            }
        }

        if !failures.isEmpty {
            throw SteamCMProtocolError.cmAttemptsFailed(failures)
        }
        throw SteamCMProtocolError.noCMServers
    }

    /// Reads only public AppInfo metadata needed to identify the Workshop depot.
    /// A nil result means a valid AppInfo response omitted workshopdepot or set it to zero.
    func requestWorkshopDepotID(appID: UInt32) async throws -> UInt32? {
        try await requestWorkshopDepotMetadata(appID: appID).workshopDepotID
    }

    /// Returns both the Workshop depot identity and its current Steam branch-to-manifest map.
    /// These AppInfo manifest IDs are the authority for deciding which app branch can authorize
    /// a particular Workshop snapshot.
    func requestWorkshopDepotMetadata(appID: UInt32) async throws -> SteamAppInfoMetadata {
        try Task.checkCancellation()
        let requestStartedAt = ProcessInfo.processInfo.systemUptime
        let optionalPackageInfoBudget: TimeInterval =
            (appID == 646570 || appID == 2868840) ? Self.picsPackageInfoDiagnosticBudget : 0
        guard let appInfoBudget = SteamCMDeadline.coreBudget(
            totalBudget: Self.picsTotalRequestBudget,
            reservedBudget: optionalPackageInfoBudget
        ) else {
            throw SteamCMProtocolError.serviceResponseTimedOut
        }
        let overallDeadline = requestStartedAt + Self.picsTotalRequestBudget
        let appInfoDeadline = requestStartedAt + appInfoBudget
        let directoryTimeout: TimeInterval = 3
        let candidateTimeout = serviceRequestTimeout
        let preferredEndpoint = await SteamCMWorkshopEndpointAffinity.shared.endpointIfFresh(maxAge: 180)
        try Task.checkCancellation()

        let servers: [String]
        do {
            guard let remaining = SteamCMDeadline.remainingTime(until: appInfoDeadline, now: ProcessInfo.processInfo.systemUptime) else {
                throw SteamCMProtocolError.serviceResponseTimedOut
            }
            let directoryBudget = min(directoryTimeout, remaining)
            // URLRequest.timeoutInterval is an inactivity timeout and may reset as bytes arrive.
            // Keep a separate absolute deadline so a slow-drip directory response cannot
            // consume the entire PICS lookup budget before any CM endpoint is attempted.
            servers = try await withServiceAttemptTimeout(seconds: directoryBudget) {
                try await self.loadCMServers(timeoutInterval: directoryBudget)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if Task.isCancelled { throw CancellationError() }
            guard SteamCMDeadline.remainingTime(until: appInfoDeadline, now: ProcessInfo.processInfo.systemUptime) != nil else {
                throw SteamCMProtocolError.serviceResponseTimedOut
            }
            diagnosticLog("PICS AppInfo: CM directory unavailable; fallback endpoints will be tried: \(SteamDiagnosticLog.describe(error)).")
            servers = []
        }

        let candidates = Self.workshopDepotConnectionCandidates(
            preferred: preferredEndpoint,
            directory: servers,
            fallback: Self.lastResortCMServers,
            maximumDirectory: maximumCMServers,
            maximumTotal: maximumCMServers + Self.lastResortCMServers.count + (preferredEndpoint == nil ? 0 : 1)
        )
        guard !candidates.isEmpty else { throw SteamCMProtocolError.noCMServers }
        diagnosticLog("PICS AppInfo candidates: directoryEndpoints=\(servers.count), attempts=\(candidates.count), cachedMeasuredEndpoint=\(preferredEndpoint ?? "none"), totalDeadlineSeconds=\(Self.picsTotalRequestBudget), appInfoDeadlineSeconds=\(appInfoBudget), optionalPackageInfoBudgetSeconds=\(optionalPackageInfoBudget), perCandidateDeadlineSeconds=\(candidateTimeout), fallbackEndpoints=\(Self.lastResortCMServers.count).")

        var failures: [String] = []
        for (index, endpoint) in candidates.enumerated() {
            try Task.checkCancellation()
            guard let candidateDeadline = SteamCMDeadline.attemptDeadline(
                globalDeadline: appInfoDeadline,
                now: ProcessInfo.processInfo.systemUptime,
                maximumDuration: candidateTimeout
            ) else {
                diagnosticLog("PICS AppInfo deadline exhausted before candidate \(index + 1).")
                throw SteamCMProtocolError.serviceResponseTimedOut
            }
            let attemptStartedAt = ProcessInfo.processInfo.systemUptime
            do {
                let buffer = try await requestPICSAppInfoBuffer(
                    appID: appID,
                    endpoint: endpoint,
                    candidateNumber: index + 1,
                    deadline: candidateDeadline,
                    optionalDiagnosticDeadline: overallDeadline
                )
                let metadata = try SteamAppInfoParser.metadata(from: buffer)
                let depotID = metadata.workshopDepotID
                let freeToDownload = metadata.freeToDownload.map { String($0) } ?? "missing"
                let elapsedMilliseconds = Int(((ProcessInfo.processInfo.systemUptime - attemptStartedAt) * 1_000).rounded())
                await SteamCMWorkshopEndpointAffinity.shared.recordSuccess(
                    endpoint,
                    measuredAt: ProcessInfo.processInfo.systemUptime
                )
                diagnosticLog("Steam public AppInfo metadata: appID=\(appID), workshopdepot=\(depotID.map { String($0) } ?? "missing"), workshopBranchManifestCount=\(metadata.workshopDepotManifests.count), appBranchCount=\(metadata.appBranches.count), common.FreeToDownload=\(freeToDownload).")
                let eligibleBranches = metadata.appBranches.filter { $0.passwordRequired != true }
                let visibleBranchNames = eligibleBranches.prefix(10).map(\.name).joined(separator: ",")
                diagnosticLog("Steam PICS app branch raw key order: appID=\(appID), noPasswordBranchCount=\(eligibleBranches.count), firstNoPasswordBranches=[\(visibleBranchNames)], truncated=\(eligibleBranches.count > 10); omitted pwdrequired is treated as no password requirement, and this order is diagnostic only.")
                diagnosticLog("PICS AppInfo successful endpoint=\(endpoint), elapsedMs=\(elapsedMilliseconds); endpoint cached for up to 180s.")
                diagnosticLog(
                    depotID.map { "Steam public AppInfo resolved workshopdepot=\($0)." }
                        ?? "Steam public AppInfo contains no nonzero workshopdepot; use consumer_app_id fallback."
                )
                return metadata
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as SteamCMProtocolError {
                if Task.isCancelled { throw CancellationError() }
                switch error {
                case .anonymousLogonRejected, .serviceMethodRejected,
                     .picsAccessDenied, .picsAppInfoUnavailable:
                    throw error
                default:
                    if let preferredEndpoint,
                       endpoint.caseInsensitiveCompare(preferredEndpoint) == .orderedSame {
                        await SteamCMWorkshopEndpointAffinity.shared.clearIfMatches(endpoint)
                        diagnosticLog("PICS AppInfo: cleared stale measured endpoint affinity after a transport failure.")
                    }
                    let detail = SteamDiagnosticLog.describe(error)
                    failures.append("candidate \(index + 1) (\(endpoint)): \(detail)")
                    diagnosticLog("PICS AppInfo candidate \(index + 1) failed: \(detail)")
                }
            } catch let error as SteamAppInfoParserError {
                throw error
            } catch {
                if Task.isCancelled { throw CancellationError() }
                if let preferredEndpoint,
                   endpoint.caseInsensitiveCompare(preferredEndpoint) == .orderedSame {
                    await SteamCMWorkshopEndpointAffinity.shared.clearIfMatches(endpoint)
                    diagnosticLog("PICS AppInfo: cleared stale measured endpoint affinity after an unexpected transport failure.")
                }
                let detail = SteamDiagnosticLog.describe(error)
                failures.append("candidate \(index + 1) (\(endpoint)): \(detail)")
                diagnosticLog("PICS AppInfo candidate \(index + 1) failed: \(detail)")
            }
        }
        if !failures.isEmpty { throw SteamCMProtocolError.cmAttemptsFailed(failures) }
        throw SteamCMProtocolError.noCMServers
    }
    private func requestPICSAppInfoBuffer(
        appID: UInt32,
        endpoint: String,
        candidateNumber: Int,
        deadline: TimeInterval,
        optionalDiagnosticDeadline: TimeInterval
    ) async throws -> Data {
        try Task.checkCancellation()
        guard let webSocketURL = URL(string: "wss://\(endpoint)/cmsocket/") else {
            throw SteamCMProtocolError.noCMServers
        }
        guard let remaining = SteamCMDeadline.remainingTime(
            until: deadline,
            now: ProcessInfo.processInfo.systemUptime
        ) else {
            throw SteamCMProtocolError.serviceResponseTimedOut
        }

        diagnosticLog("PICS AppInfo candidate \(candidateNumber): opening WebSocket to \(endpoint).")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = serviceRequestTimeout
        configuration.timeoutIntervalForResource = serviceRequestTimeout + 10
        let connectionGate = SteamCMConnectionGate()
        let delegate = SteamCMWebSocketDelegate(connectionGate: connectionGate)
        let session = URLSession(
            configuration: configuration,
            delegate: delegate,
            delegateQueue: nil
        )
        var request = URLRequest(url: webSocketURL, timeoutInterval: serviceRequestTimeout)
        request.setValue("WorkshopDownloader-iOS/0.1", forHTTPHeaderField: "User-Agent")
        let socket = session.webSocketTask(with: request)
        socket.maximumMessageSize = SteamCMPacketCodec.maximumPacketBytes
        let timeoutFlag = SteamCMTimeoutFlag()
        let timeoutNanoseconds = UInt64((remaining * 1_000_000_000).rounded(.up))
        let deadlineTask = Task {
            do {
                try await Task.sleep(nanoseconds: timeoutNanoseconds)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            timeoutFlag.markFired()
            socket.cancel(with: .goingAway, reason: nil)
            session.invalidateAndCancel()
        }
        defer {
            deadlineTask.cancel()
            socket.cancel(with: .goingAway, reason: nil)
            session.invalidateAndCancel()
        }
        return try await withTaskCancellationHandler(operation: {
            do {
                socket.resume()
                try await connectionGate.wait(timeout: serviceRequestTimeout) {
                    socket.cancel(with: .goingAway, reason: nil)
                }
                try Task.checkCancellation()
                diagnosticLog("PICS AppInfo candidate \(candidateNumber): WebSocket handshake opened.")
                try await socket.send(.data(SteamCMMessageBuilder.clientHelloPacket()))
                diagnosticLog("PICS AppInfo candidate \(candidateNumber): ClientHello sent.")
                try await socket.send(.data(SteamCMMessageBuilder.anonymousLogonPacket()))
                diagnosticLog("PICS AppInfo candidate \(candidateNumber): anonymous ClientLogon sent.")
                let sessionContext = try await receiveAnonymousLogon(socket)
                try Task.checkCancellation()
                diagnosticLog("PICS AppInfo candidate \(candidateNumber): anonymous CM logon accepted.")

                var nextJobID: UInt64 = 100
                diagnosticLog("PICS AppInfo candidate \(candidateNumber): requesting public AppInfo for AppID \(appID).")
                var bodies = try await sendPICSProductInfoRequest(
                    appID: appID,
                    accessToken: 0,
                    jobID: nextJobID,
                    socket: socket,
                    sessionContext: sessionContext
                )
                diagnosticLog("PICS AppInfo candidate \(candidateNumber): received initial AppInfo response fragments=\(bodies.count).")
                var result = try SteamPICSPayloadParser.productInfo(
                    responseBodies: bodies,
                    requestedAppID: appID
                )

                if result.unknownAppID {
                    throw SteamCMProtocolError.picsAppInfoUnavailable(appID)
                }

                if result.missingToken {
                    diagnosticLog("PICS AppInfo candidate \(candidateNumber): AppInfo requires an access token; requesting one through CM.")
                    nextJobID += 1
                    let tokenBody = SteamCMMessageBuilder.picsAccessTokenRequestBody(appID: appID)
                    let tokenPacket = try SteamCMMessageBuilder.clientRequestPacket(
                        messageID: SteamCMMessageBuilder.messageClientPICSAccessTokenRequest,
                        jobID: nextJobID,
                        steamID: sessionContext.steamID,
                        sessionID: sessionContext.sessionID,
                        body: tokenBody
                    )
                    try await socket.send(.data(tokenPacket))
                    let tokenResponse = try await receivePICSResponse(
                        socket,
                        requestName: "ClientPICSAccessTokenRequest",
                        jobID: nextJobID,
                        expectedResponseMessageID: SteamCMMessageBuilder.messageClientPICSAccessTokenResponse,
                        sessionContext: sessionContext
                    )
                    diagnosticLog("PICS AppInfo candidate \(candidateNumber): access-token response received; credential value withheld.")
                    let tokenResult = try SteamPICSPayloadParser.accessToken(
                        responseBody: tokenResponse,
                        requestedAppID: appID
                    )
                    guard !tokenResult.denied, let accessToken = tokenResult.token else {
                        throw SteamCMProtocolError.picsAccessDenied(appID)
                    }

                    nextJobID += 1
                    diagnosticLog("PICS AppInfo candidate \(candidateNumber): retrying AppInfo with granted access token (value withheld).")
                    bodies = try await sendPICSProductInfoRequest(
                        appID: appID,
                        accessToken: accessToken,
                        jobID: nextJobID,
                        socket: socket,
                        sessionContext: sessionContext
                    )
                    diagnosticLog("PICS AppInfo candidate \(candidateNumber): received token-authorized AppInfo fragments=\(bodies.count).")
                    result = try SteamPICSPayloadParser.productInfo(
                        responseBodies: bodies,
                        requestedAppID: appID
                    )
                    guard !result.missingToken, !result.unknownAppID else {
                        throw SteamCMProtocolError.picsAccessDenied(appID)
                    }
                }

                guard let buffer = result.appInfoBuffer, !buffer.isEmpty else {
                    throw SteamCMProtocolError.picsAppInfoUnavailable(appID)
                }
                // Stop the AppInfo watchdog before optional diagnostics; PackageInfo remains bounded by the same overall deadline.
                deadlineTask.cancel()
                guard !timeoutFlag.didFire else {
                    throw SteamCMProtocolError.serviceResponseTimedOut
                }
                // This package lookup is diagnostic only; it must not block public AppInfo.
                if appID == 646570 || appID == 2868840 {
                    let anonymousPackageID: UInt32 = 17906
                    do {
                        nextJobID += 1
                        diagnosticLog("PICS candidate \(candidateNumber): requesting anonymous package metadata packageID=\(anonymousPackageID).")
                        // This is best-effort diagnostics only. It must have one
                        // bounded total budget and must never delay valid AppInfo.
                        guard let packageInfoDeadline = SteamCMDeadline.attemptDeadline(
                            globalDeadline: optionalDiagnosticDeadline,
                            now: ProcessInfo.processInfo.systemUptime,
                            maximumDuration: Self.picsPackageInfoDiagnosticBudget
                        ) else {
                            diagnosticLog("Anonymous package metadata diagnostic skipped: overall PICS deadline exhausted.")
                            try Task.checkCancellation()
                            return buffer
                        }
                        let packageBodies = try await sendPICSPackageInfoRequest(
                            packageID: anonymousPackageID,
                            jobID: nextJobID,
                            socket: socket,
                            sessionContext: sessionContext,
                            deadline: packageInfoDeadline
                        )
                        let packageResult = try SteamPICSPayloadParser.packageInfo(
                            responseBodies: packageBodies,
                            requestedPackageID: anonymousPackageID
                        )
                        let packageBufferBytes = packageResult.packageInfoBuffer?.count ?? 0
                        diagnosticLog(
                            "Anonymous package response parsed: packageID=\(anonymousPackageID), fragments=\(packageBodies.count), bufferPresent=\(packageResult.packageInfoBuffer != nil), bufferBytes=\(packageBufferBytes), missingToken=\(packageResult.missingToken), unknownPackageID=\(packageResult.unknownPackageID)."
                        )
                        if let packageBuffer = packageResult.packageInfoBuffer,
                           !packageResult.missingToken,
                           !packageResult.unknownPackageID {
                            let prefixHex = packageBuffer.prefix(32)
                                .map { String(format: "%02X", $0) }
                                .joined(separator: " ")
                            let formatHint = packageBuffer.starts(with: Data([0x56, 0x42, 0x4B, 0x56]))
                                ? "VBKV"
                                : "non-VBKV"
                            diagnosticLog(
                                "Anonymous package payload diagnostic: packageID=\(anonymousPackageID), bytes=\(packageBuffer.count), formatHint=\(formatHint), prefixHex=\(prefixHex)."
                            )
                            let membership = try SteamAppInfoParser.anonymousPackageAccess(
                                fromPICSBuffer: packageBuffer,
                                packageID: anonymousPackageID,
                                appID: appID,
                                depotID: appID
                            )
                            diagnosticLog(
                                "Anonymous package metadata: packageID=\(anonymousPackageID), appID=\(appID), containsAppID=\(membership.containsAppID), containsDepotID=\(membership.containsDepotID), appIDCount=\(membership.appIDCount), depotIDCount=\(membership.depotIDCount)."
                            )
                        } else {
                            diagnosticLog(
                                "Anonymous package metadata unavailable: packageID=\(anonymousPackageID), missingToken=\(packageResult.missingToken), unknownPackageID=\(packageResult.unknownPackageID), bufferPresent=\(packageResult.packageInfoBuffer != nil)."
                            )
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        if Task.isCancelled { throw CancellationError() }
                        diagnosticLog(
                            "Anonymous package metadata diagnostic unavailable: packageID=\(anonymousPackageID), appID=\(appID), error=\(SteamDiagnosticLog.describe(error))."
                        )
                    }
                }
                try Task.checkCancellation()
                return buffer
            } catch {
                if Task.isCancelled { throw CancellationError() }
                if timeoutFlag.didFire {
                    throw SteamCMProtocolError.serviceResponseTimedOut
                }
                throw error
            }
        }, onCancel: {
            deadlineTask.cancel()
            socket.cancel(with: .goingAway, reason: nil)
            session.invalidateAndCancel()
        })
    }

    private func sendPICSPackageInfoRequest(
        packageID: UInt32,
        jobID: UInt64,
        socket: URLSessionWebSocketTask,
        sessionContext: SteamCMSessionContext,
        deadline: TimeInterval
    ) async throws -> [Data] {
        try Task.checkCancellation()
        guard let remaining = SteamCMDeadline.remainingTime(
            until: deadline,
            now: ProcessInfo.processInfo.systemUptime
        ) else {
            throw SteamCMProtocolError.serviceResponseTimedOut
        }
        let body = SteamCMMessageBuilder.picsPackageInfoRequestBody(packageID: packageID)
        let packet = try SteamCMMessageBuilder.clientRequestPacket(
            messageID: SteamCMMessageBuilder.messageClientPICSProductInfoRequest,
            jobID: jobID,
            steamID: sessionContext.steamID,
            sessionID: sessionContext.sessionID,
            body: body
        )

        // Keep one watchdog alive across both the WebSocket send and all response
        // packets. The per-receive timeout below uses the same deadline as well.
        let timeoutFlag = SteamCMTimeoutFlag()
        let timeoutNanoseconds = UInt64((remaining * 1_000_000_000).rounded(.up))
        let deadlineTask = Task {
            do {
                try await Task.sleep(nanoseconds: timeoutNanoseconds)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            timeoutFlag.markFired()
            socket.cancel(with: .goingAway, reason: nil)
        }
        defer { deadlineTask.cancel() }

        do {
            try await socket.send(.data(packet))
            guard !timeoutFlag.didFire else {
                throw SteamCMProtocolError.serviceResponseTimedOut
            }
            let responseBodies = try await receivePICSPackageInfoResponses(
                socket,
                jobID: jobID,
                sessionContext: sessionContext,
                deadline: deadline
            )
            guard !timeoutFlag.didFire else {
                throw SteamCMProtocolError.serviceResponseTimedOut
            }
            return responseBodies
        } catch {
            if timeoutFlag.didFire {
                throw SteamCMProtocolError.serviceResponseTimedOut
            }
            throw error
        }
    }

    private func receivePICSPackageInfoResponses(
        _ socket: URLSessionWebSocketTask,
        jobID: UInt64,
        sessionContext: SteamCMSessionContext,
        deadline: TimeInterval
    ) async throws -> [Data] {
        var bodies: [Data] = []
        var totalBytes = 0
        var complete = false
        for _ in 0..<32 {
            try Task.checkCancellation()
            guard let remaining = SteamCMDeadline.remainingTime(
                until: deadline,
                now: ProcessInfo.processInfo.systemUptime
            ) else {
                throw SteamCMProtocolError.serviceResponseTimedOut
            }
            let packets: [SteamCMPacket]
            do {
                packets = try await receivePackets(socket, timeoutInterval: remaining)
            } catch SteamCMProtocolError.requestTimedOut {
                throw SteamCMProtocolError.serviceResponseTimedOut
            }
            for packet in packets {
                if packet.messageID == SteamCMMessageBuilder.messageClientHeartBeat {
                    let fields = try SteamProtobufMessage.decode(packet.body)
                    if SteamProtobufMessage.firstVarint(1, in: fields) == 1 {
                        try await socket.send(.data(SteamCMMessageBuilder.heartbeatReplyPacket(
                            steamID: sessionContext.steamID,
                            sessionID: sessionContext.sessionID
                        )))
                    }
                    continue
                }
                if packet.messageID == SteamCMMessageBuilder.messageClientPICSProductInfoResponse,
                   packet.header.jobIDTarget == jobID {
                    if let resultCode = packet.header.resultCode, resultCode != 1 {
                        throw SteamCMProtocolError.serviceMethodRejected(
                            "ClientPICSProductInfoRequest(package)", resultCode, packet.header.errorMessage
                        )
                    }
                    totalBytes += packet.body.count
                    guard totalBytes <= 32 * 1024 * 1024, bodies.count < 16 else {
                        throw SteamCMProtocolError.packetTooLarge
                    }
                    bodies.append(packet.body)
                    complete = SteamProtobufMessage.firstVarint(
                        6, in: try SteamProtobufMessage.decode(packet.body)
                    ) != 1
                } else if packet.messageID == SteamCMMessageBuilder.messageClientLoggedOff {
                    throw SteamCMProtocolError.serviceMethodRejected(
                        "ClientPICSProductInfoRequest(package)",
                        Int32(truncatingIfNeeded: SteamProtobufMessage.firstVarint(
                            1, in: try SteamProtobufMessage.decode(packet.body)
                        ) ?? 0),
                        packet.header.errorMessage
                    )
                }
            }
            if complete {
                guard !bodies.isEmpty else { throw SteamCMProtocolError.malformedProtobuf }
                return bodies
            }
        }
        throw SteamCMProtocolError.serviceResponseTimedOut
    }

    private func sendPICSProductInfoRequest(
        appID: UInt32,
        accessToken: UInt64,
        jobID: UInt64,
        socket: URLSessionWebSocketTask,
        sessionContext: SteamCMSessionContext
    ) async throws -> [Data] {
        let body = SteamCMMessageBuilder.picsProductInfoRequestBody(
            appID: appID,
            accessToken: accessToken
        )
        let packet = try SteamCMMessageBuilder.clientRequestPacket(
            messageID: SteamCMMessageBuilder.messageClientPICSProductInfoRequest,
            jobID: jobID,
            steamID: sessionContext.steamID,
            sessionID: sessionContext.sessionID,
            body: body
        )
        try await socket.send(.data(packet))
        return try await receivePICSProductInfoResponses(
            socket,
            jobID: jobID,
            sessionContext: sessionContext
        )
    }

    private func receivePICSProductInfoResponses(
        _ socket: URLSessionWebSocketTask,
        jobID: UInt64,
        sessionContext: SteamCMSessionContext
    ) async throws -> [Data] {
        var responseBodies: [Data] = []
        var totalBytes = 0
        var responseComplete = false

        for _ in 0..<32 {
            let packets: [SteamCMPacket]
            do {
                packets = try await receivePackets(socket)
            } catch SteamCMProtocolError.requestTimedOut {
                throw SteamCMProtocolError.serviceResponseTimedOut
            }

            for packet in packets {
                if packet.messageID == SteamCMMessageBuilder.messageClientHeartBeat {
                    let fields = try SteamProtobufMessage.decode(packet.body)
                    if SteamProtobufMessage.firstVarint(1, in: fields) == 1 {
                        let reply = try SteamCMMessageBuilder.heartbeatReplyPacket(
                            steamID: sessionContext.steamID,
                            sessionID: sessionContext.sessionID
                        )
                        try await socket.send(.data(reply))
                    }
                    continue
                }

                if packet.messageID == SteamCMMessageBuilder.messageClientPICSProductInfoResponse,
                   packet.header.jobIDTarget == jobID {
                    if let resultCode = packet.header.resultCode, resultCode != 1 {
                        throw SteamCMProtocolError.serviceMethodRejected(
                            "ClientPICSProductInfoRequest",
                            resultCode,
                            packet.header.errorMessage
                        )
                    }

                    totalBytes += packet.body.count
                    guard totalBytes <= 32 * 1024 * 1024,
                          responseBodies.count < 16 else {
                        throw SteamCMProtocolError.packetTooLarge
                    }
                    responseBodies.append(packet.body)
                    let fields = try SteamProtobufMessage.decode(packet.body)
                    responseComplete = SteamProtobufMessage.firstVarint(6, in: fields) != 1
                } else if packet.messageID == SteamCMMessageBuilder.messageClientLoggedOff {
                    throw SteamCMProtocolError.serviceMethodRejected(
                        "ClientPICSProductInfoRequest",
                        Int32(truncatingIfNeeded: SteamProtobufMessage.firstVarint(
                            1,
                            in: try SteamProtobufMessage.decode(packet.body)
                        ) ?? 0),
                        packet.header.errorMessage
                    )
                }
            }

            if responseComplete {
                guard !responseBodies.isEmpty else {
                    throw SteamCMProtocolError.malformedProtobuf
                }
                return responseBodies
            }
        }
        throw SteamCMProtocolError.serviceResponseTimedOut
    }

    private func receivePICSResponse(
        _ socket: URLSessionWebSocketTask,
        requestName: String,
        jobID: UInt64,
        expectedResponseMessageID: Int,
        sessionContext: SteamCMSessionContext
    ) async throws -> Data {
        for _ in 0..<32 {
            let packets: [SteamCMPacket]
            do {
                packets = try await receivePackets(socket)
            } catch SteamCMProtocolError.requestTimedOut {
                throw SteamCMProtocolError.serviceResponseTimedOut
            }

            for packet in packets {
                if packet.messageID == SteamCMMessageBuilder.messageClientHeartBeat {
                    let fields = try SteamProtobufMessage.decode(packet.body)
                    if SteamProtobufMessage.firstVarint(1, in: fields) == 1 {
                        let reply = try SteamCMMessageBuilder.heartbeatReplyPacket(
                            steamID: sessionContext.steamID,
                            sessionID: sessionContext.sessionID
                        )
                        try await socket.send(.data(reply))
                    }
                    continue
                }

                if packet.messageID == expectedResponseMessageID,
                   packet.header.jobIDTarget == jobID {
                    if let resultCode = packet.header.resultCode, resultCode != 1 {
                        throw SteamCMProtocolError.serviceMethodRejected(
                            requestName,
                            resultCode,
                            packet.header.errorMessage
                        )
                    }
                    return packet.body
                }

                if packet.messageID == SteamCMMessageBuilder.messageClientLoggedOff {
                    throw SteamCMProtocolError.serviceMethodRejected(
                        requestName,
                        Int32(truncatingIfNeeded: SteamProtobufMessage.firstVarint(
                            1,
                            in: try SteamProtobufMessage.decode(packet.body)
                        ) ?? 0),
                        packet.header.errorMessage
                    )
                }
            }
        }
        throw SteamCMProtocolError.serviceResponseTimedOut
    }

    func requestCDNAuthToken(
        appID: UInt32,
        depotID: UInt32,
        hostName: String
    ) async throws -> SteamCMCDNAuthToken {
        try Task.checkCancellation()
        let body = SteamCMMessageBuilder.cdnAuthTokenBody(
            appID: appID,
            depotID: depotID,
            hostName: hostName
        )
        let response = try await performServiceMethod(
            methodName: "ContentServerDirectory.GetCDNAuthToken#1",
            requestBody: body
        )
        let fields = try SteamProtobufMessage.decode(response)
        guard
            let rawToken = SteamProtobufMessage.firstString(1, in: fields),
            !rawToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            throw SteamCMProtocolError.invalidAuthToken
        }
        let query = rawToken.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "?", with: "", options: [.anchored])
        guard query.count <= 4096 else {
            throw SteamCMProtocolError.invalidAuthToken
        }
        let expiration = SteamProtobufMessage.firstVarint(2, in: fields) ?? 0
        return SteamCMCDNAuthToken(query: query, expirationEpochSeconds: expiration)
    }

    private func performServiceMethod(
        methodName: String,
        requestBody: Data,
        nonAuthenticated: Bool = false,
        preferResponsiveEndpoints: Bool = false
    ) async throws -> Data {
        try Task.checkCancellation()
        if preferResponsiveEndpoints {
            return try await performWorkshopMetadataServiceMethod(
                methodName: methodName,
                requestBody: requestBody
            )
        }

        let servers: [String]
        do {
            servers = try await loadCMServers()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            diagnosticLog(
                "CM directory unavailable; trying one previously verified public fallback endpoint: \(SteamDiagnosticLog.describe(error))."
            )
            servers = Self.lastResortCMServers
        }
        let resolvedServers = servers.isEmpty ? Self.lastResortCMServers : servers
        if servers.isEmpty {
            diagnosticLog("CM directory returned no usable endpoints; trying one previously verified public fallback endpoint.")
        }
        guard !resolvedServers.isEmpty else {
            throw SteamCMProtocolError.noCMServers
        }

        let candidates = Self.serviceConnectionCandidates(
            from: resolvedServers,
            maximumPrimary: maximumCMServers
        )
        diagnosticLog("CM endpoint source resolved \(resolvedServers.count) WebSocket endpoints; probing \(candidates.count) candidates.")
        var attemptFailures = [String]()
        for (index, endpoint) in candidates.enumerated() {
            try Task.checkCancellation()
            do {
                diagnosticLog("CM candidate \(index + 1): connecting.")
                return try await performServiceMethod(
                    methodName: methodName,
                    requestBody: requestBody,
                    endpoint: endpoint,
                    candidateNumber: index + 1
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as SteamCMProtocolError {
                if Task.isCancelled { throw CancellationError() }
                switch error {
                case .anonymousLogonRejected, .authenticatedLogonRejected, .serviceMethodRejected,
                     .manifestRequestCodeUnavailable, .invalidAuthToken:
                    throw error
                default:
                    let detail = SteamDiagnosticLog.describe(error)
                    attemptFailures.append("attempt \(index + 1): \(detail)")
                    diagnosticLog("CM candidate \(index + 1) failed: \(detail)")
                }
            } catch {
                if Task.isCancelled { throw CancellationError() }
                let detail = SteamDiagnosticLog.describe(error)
                attemptFailures.append("attempt \(index + 1): \(detail)")
                diagnosticLog("CM candidate \(index + 1) failed: \(detail)")
            }
        }

        if !attemptFailures.isEmpty {
            throw SteamCMProtocolError.cmAttemptsFailed(attemptFailures)
        }
        throw SteamCMProtocolError.noCMServers
    }

    /// Workshop metadata is public and non-sensitive. Use the device's current CM
    /// directory first, prefer secure port 443, and bound each endpoint attempt so
    /// one unreachable host cannot consume the entire prerequisite lookup budget.
    /// Public, read-only Workshop metadata calls use a short adaptive CM selection:
    /// on a cold/stale cache, race real service requests across diverse directory
    /// endpoints and keep the first valid response. This measures the full usable
    /// path (TLS, WebSocket, anonymous logon and Steam response), not ICMP ping.
    private func performWorkshopMetadataServiceMethod(
        methodName: String,
        requestBody: Data
    ) async throws -> Data {
        let directoryTimeout: TimeInterval = 3
        let candidateTimeout: TimeInterval = 4
        let candidateDeadline: TimeInterval = 4.5
        let maximumAttempts = 3
        let preferredEndpointMaxAge: TimeInterval = 180

        // A fresh measured winner is more useful than a directory response when
        // the directory API itself is slow or unreachable. Try it first; refresh
        // the directory only when the affinity is stale or its service request fails.
        if let preferredEndpoint = await SteamCMWorkshopEndpointAffinity.shared.endpointIfFresh(
            maxAge: preferredEndpointMaxAge
        ) {
            diagnosticLog("CM Workshop metadata: trying cached measured endpoint before directory refresh: \(preferredEndpoint).")
            let startedAt = ProcessInfo.processInfo.systemUptime
            do {
                let response = try await withServiceAttemptTimeout(seconds: candidateDeadline) {
                    try await self.performServiceMethod(
                        methodName: methodName,
                        requestBody: requestBody,
                        endpoint: preferredEndpoint,
                        candidateNumber: 1,
                        requestTimeoutInterval: candidateTimeout
                    )
                }
                let elapsed = Int(((ProcessInfo.processInfo.systemUptime - startedAt) * 1_000).rounded())
                await SteamCMWorkshopEndpointAffinity.shared.recordSuccess(preferredEndpoint)
                diagnosticLog(
                    "CM Workshop metadata: reused measured endpoint=\(preferredEndpoint), serviceLatencyMs=\(elapsed)."
                )
                return response
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as SteamCMProtocolError {
                if Task.isCancelled { throw CancellationError() }
                switch error {
                case .anonymousLogonRejected, .authenticatedLogonRejected, .serviceMethodRejected,
                     .manifestRequestCodeUnavailable, .invalidAuthToken:
                    throw error
                default:
                    await SteamCMWorkshopEndpointAffinity.shared.clearIfMatches(preferredEndpoint)
                    diagnosticLog(
                        "CM Workshop metadata: measured endpoint failed; clearing affinity and refreshing directory: \(SteamDiagnosticLog.describe(error))."
                    )
                }
            } catch {
                if Task.isCancelled { throw CancellationError() }
                await SteamCMWorkshopEndpointAffinity.shared.clearIfMatches(preferredEndpoint)
                diagnosticLog(
                    "CM Workshop metadata: measured endpoint failed; clearing affinity and refreshing directory: \(SteamDiagnosticLog.describe(error))."
                )
            }
        }

        // Cold start, expired affinity, or a failed cached endpoint: discover
        // current candidates and race real Steam service responses across them.
        let servers: [String]
        do {
            servers = try await loadCMServers(timeoutInterval: directoryTimeout)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            diagnosticLog(
                "CM Workshop metadata directory unavailable; using fallback candidates: \(SteamDiagnosticLog.describe(error))."
            )
            servers = []
        }

        let sourceServers = servers.isEmpty ? Self.lastResortCMServers : servers
        let candidates = Self.serviceConnectionCandidates(
            from: sourceServers,
            maximumPrimary: maximumCMServers,
            preferSecurePort: true
        )
        let secureCandidates = candidates.filter { endpoint in
            guard let components = URLComponents(string: "wss://\(endpoint)/cmsocket/") else {
                return false
            }
            return components.port == nil || components.port == 443
        }
        let alternateCandidates = candidates.filter { endpoint in
            guard let components = URLComponents(string: "wss://\(endpoint)/cmsocket/"),
                  let port = components.port else {
                return false
            }
            return port != 443
        }
        let boundedCandidates = Self.boundedResponsiveCandidates(
            secure: secureCandidates,
            alternate: alternateCandidates,
            maximum: maximumAttempts
        )
        guard !boundedCandidates.isEmpty else {
            throw SteamCMProtocolError.noCMServers
        }

        diagnosticLog(
            "CM Workshop metadata candidates: directoryEndpoints=\(servers.count), attempts=\(boundedCandidates.count), selection=measured-parallel-service-response, portPreference=443, fixedRegionPreference=false."
        )

        return try await raceWorkshopMetadataCandidates(
            methodName: methodName,
            requestBody: requestBody,
            candidates: boundedCandidates,
            candidateTimeout: candidateTimeout,
            candidateDeadline: candidateDeadline
        )
    }

    private func raceWorkshopMetadataCandidates(
        methodName: String,
        requestBody: Data,
        candidates: [String],
        candidateTimeout: TimeInterval,
        candidateDeadline: TimeInterval
    ) async throws -> Data {
        var failures = [String]()
        let winner: SteamCMServiceAttemptOutcome? = await withTaskGroup(
            of: SteamCMServiceAttemptOutcome.self
        ) { group -> SteamCMServiceAttemptOutcome? in
            for (index, endpoint) in candidates.enumerated() {
                group.addTask { [self] in
                    let startedAt = ProcessInfo.processInfo.systemUptime
                    do {
                        self.diagnosticLog("CM Workshop metadata candidate \(index + 1): connecting in parallel.")
                        let response = try await self.withServiceAttemptTimeout(seconds: candidateDeadline) {
                            try await self.performServiceMethod(
                                methodName: methodName,
                                requestBody: requestBody,
                                endpoint: endpoint,
                                candidateNumber: index + 1,
                                requestTimeoutInterval: candidateTimeout
                            )
                        }
                        let elapsed = Int(((ProcessInfo.processInfo.systemUptime - startedAt) * 1_000).rounded())
                        return SteamCMServiceAttemptOutcome(
                            endpoint: endpoint,
                            response: response,
                            elapsedMilliseconds: elapsed,
                            failureDescription: nil
                        )
                    } catch {
                        return SteamCMServiceAttemptOutcome(
                            endpoint: endpoint,
                            response: nil,
                            elapsedMilliseconds: Int(((ProcessInfo.processInfo.systemUptime - startedAt) * 1_000).rounded()),
                            failureDescription: SteamDiagnosticLog.describe(error)
                        )
                    }
                }
            }

            while let outcome = await group.next() {
                if Task.isCancelled {
                    group.cancelAll()
                    return nil
                }
                if outcome.response != nil {
                    group.cancelAll()
                    return outcome
                }
                let detail = outcome.failureDescription ?? "unknown connection failure"
                failures.append("\(outcome.endpoint): \(detail)")
                self.diagnosticLog(
                    "CM Workshop metadata probe failed: endpoint=\(outcome.endpoint), elapsedMs=\(outcome.elapsedMilliseconds), error=\(detail)."
                )
            }
            return nil
        }

        try Task.checkCancellation()
        guard let winner, let response = winner.response else {
            throw SteamCMProtocolError.cmAttemptsFailed(failures)
        }

        await SteamCMWorkshopEndpointAffinity.shared.recordSuccess(
            winner.endpoint,
            measuredAt: ProcessInfo.processInfo.systemUptime
        )
        diagnosticLog(
            "CM Workshop metadata probe winner: endpoint=\(winner.endpoint), measuredServiceLatencyMs=\(winner.elapsedMilliseconds), comparedCandidates=\(candidates.count); winner cached for up to 180s."
        )
        return response
    }

    private func withServiceAttemptTimeout<T: Sendable>(
        seconds: TimeInterval,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let boundedSeconds = min(max(seconds, 0.1), 30)
        let nanoseconds = UInt64((boundedSeconds * 1_000_000_000).rounded(.up))
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                try await Task.sleep(nanoseconds: nanoseconds)
                throw SteamCMProtocolError.requestTimedOut
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else {
                throw SteamCMProtocolError.requestTimedOut
            }
            return result
        }
    }

    static func boundedResponsiveCandidates(
        secure: [String],
        alternate: [String],
        maximum: Int
    ) -> [String] {
        let limit = max(0, maximum)
        guard limit > 0 else { return [] }

        var result = [String]()
        var seen = Set<String>()
        for endpoint in secure + alternate {
            let normalized = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !normalized.isEmpty,
                  seen.insert(normalized.lowercased()).inserted else {
                continue
            }
            result.append(normalized)
            if result.count >= limit { break }
        }
        return result
    }

    static func workshopDepotConnectionCandidates(
        preferred: String?,
        directory: [String],
        fallback: [String],
        maximumDirectory: Int,
        maximumTotal: Int
    ) -> [String] {
        let directoryCandidates = serviceConnectionCandidates(from: directory, maximumPrimary: maximumDirectory)
        let firstDirectory = Array(directoryCandidates.prefix(min(2, directoryCandidates.count)))
        let remainingDirectory = Array(directoryCandidates.dropFirst(firstDirectory.count))
        let fallbackCandidates = serviceConnectionCandidates(from: fallback, maximumPrimary: fallback.count)
        return prioritizeSuccessfulEndpoint(
            preferred,
            among: firstDirectory + fallbackCandidates + remainingDirectory,
            maximum: maximumTotal
        )
    }

    static func prioritizeSuccessfulEndpoint(
        _ preferred: String?,
        among candidates: [String],
        maximum: Int
    ) -> [String] {
        let limit = max(0, maximum)
        guard limit > 0 else { return [] }

        var prioritized = [String]()
        var seen = Set<String>()
        if let preferred {
            let value = preferred.trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty, seen.insert(value.lowercased()).inserted {
                prioritized.append(value)
            }
        }
        for candidate in candidates {
            let value = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, seen.insert(value.lowercased()).inserted else {
                continue
            }
            prioritized.append(value)
            if prioritized.count >= limit { break }
        }
        return Array(prioritized.prefix(limit))
    }


    /// Builds valid WebSocket candidates and optionally prefers secure port 443.
    static func serviceConnectionCandidates(
        from endpoints: [String],
        maximumPrimary: Int = 5,
        preferSecurePort: Bool = false
    ) -> [String] {
        let primary = Array(endpoints.prefix(max(0, maximumPrimary)))
        if preferSecurePort {
            var secureCandidates = [String]()
            var alternateCandidates = [String]()
            var secureSeen = Set<String>()
            var alternateSeen = Set<String>()

            for endpoint in primary {
                guard let components = URLComponents(string: "wss://\(endpoint)/cmsocket/"),
                      components.scheme == "wss",
                      let host = components.host,
                      !host.isEmpty,
                      components.user == nil,
                      components.password == nil,
                      components.query == nil,
                      components.fragment == nil,
                      components.path == "/cmsocket/" else {
                    continue
                }

                let normalizedHost = host.contains(":") ? "[\(host)]" : host
                if components.port == 443 || components.port == nil {
                    if secureSeen.insert(endpoint.lowercased()).inserted {
                        secureCandidates.append(endpoint)
                    }
                } else {
                    let secureEndpoint = "\(normalizedHost):443"
                    if secureSeen.insert(secureEndpoint.lowercased()).inserted {
                        secureCandidates.append(secureEndpoint)
                    }
                    if alternateSeen.insert(endpoint.lowercased()).inserted {
                        alternateCandidates.append(endpoint)
                    }
                }
            }
            return secureCandidates + alternateCandidates
        }

        var candidates = primary
        var seen = Set(primary.map { $0.lowercased() })
        for endpoint in primary {
            guard let components = URLComponents(string: "wss://\(endpoint)/cmsocket/"),
                  components.scheme == "wss",
                  let host = components.host,
                  !host.isEmpty,
                  components.user == nil,
                  components.password == nil,
                  components.query == nil,
                  components.fragment == nil,
                  components.path == "/cmsocket/",
                  components.port != 443 else {
                continue
            }

            let fallbackHost = host.contains(":") ? "[\(host)]" : host
            let fallback = "\(fallbackHost):443"
            if seen.insert(fallback.lowercased()).inserted {
                candidates.append(fallback)
            }
        }
        return candidates
    }

    private func loadCMServers(
        timeoutInterval: TimeInterval = 15
    ) async throws -> [String] {
        diagnosticLog("CM directory: requesting WebSocket endpoint list.")
        guard let endpoint = URL(string: "https://api.steampowered.com/ISteamDirectory/GetCMListForConnect/v1/") else {
            throw SteamCMProtocolError.noCMServers
        }
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "cellid", value: "0"),
            URLQueryItem(name: "maxcount", value: "50"),
            URLQueryItem(name: "format", value: "json")
        ]
        guard let url = components?.url else {
            throw SteamCMProtocolError.noCMServers
        }

        let boundedTimeout = min(max(timeoutInterval, 1), serviceRequestTimeout)
        var request = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: boundedTimeout
        )
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await SteamContentDirectoryClient.boundedResponse(
            for: request,
            using: .shared,
            maximumBytes: 512 * 1024,
            tooLarge: SteamCMProtocolError.directoryResponseTooLarge
        )
        guard let http = response as? HTTPURLResponse else {
            diagnosticLog("CM directory: response was not HTTP.")
            throw SteamCMProtocolError.noCMServers
        }
        diagnosticLog("CM directory: HTTP \(http.statusCode), responseBytes=\(data.count).")
        guard (200..<300).contains(http.statusCode) else {
            throw SteamCMProtocolError.noCMServers
        }

        let decoded: SteamCMDirectoryEnvelope
        do {
            decoded = try JSONDecoder().decode(SteamCMDirectoryEnvelope.self, from: data)
        } catch {
            diagnosticLog("CM directory: JSON decode failed: \(SteamDiagnosticLog.describe(error)).")
            throw SteamCMProtocolError.noCMServers
        }

        var seen = Set<String>()
        let websocketEndpoints: [(endpoint: String, region: String)] = decoded.response.serverlist
            .filter { $0.type.lowercased() == "websockets" }
            .compactMap { server -> (String, String)? in
                let value = server.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !value.isEmpty,
                      let components = URLComponents(string: "wss://\(value)/cmsocket/"),
                      components.scheme == "wss",
                      let host = components.host,
                      !host.isEmpty,
                      components.user == nil,
                      components.password == nil,
                      components.query == nil,
                      components.fragment == nil,
                      components.path == "/cmsocket/",
                      components.port.map({ (1...65_535).contains($0) }) ?? true,
                      seen.insert(value.lowercased()).inserted else {
                    return nil
                }
                let region = server.dc.isEmpty ? host : server.dc
                return (value, region)
            }

        // Interleave data-centre groups so one unreachable region does not
        // consume every attempt before a different region is tried.
        var regionOrder: [String] = []
        var regionQueues: [String: [String]] = [:]
        for server in websocketEndpoints {
            if regionQueues[server.region] == nil {
                regionOrder.append(server.region)
                regionQueues[server.region] = []
            }
            regionQueues[server.region, default: []].append(server.endpoint)
        }

        var ordered: [String] = []
        while ordered.count < websocketEndpoints.count {
            var appended = false
            for region in regionOrder {
                guard var queue = regionQueues[region], !queue.isEmpty else { continue }
                ordered.append(queue.removeFirst())
                regionQueues[region] = queue
                appended = true
            }
            if !appended { break }
        }
        diagnosticLog(
            "CM directory: accepted \(ordered.count) WebSocket endpoints across \(regionOrder.count) regions; order=interleaved Steam directory, no fixed region preference."
        )
        return ordered
    }

    private func performServiceMethod(
        methodName: String,
        requestBody: Data,
        endpoint: String,
        candidateNumber: Int,
        requestMessageID: Int = SteamCMMessageBuilder.messageServiceMethodCallFromClient,
        responseMessageID: Int = SteamCMMessageBuilder.messageServiceMethodResponse,
        targetJobName: String? = nil,
        nonAuthenticated: Bool = false,
        requestTimeoutInterval: TimeInterval = 15
    ) async throws -> Data {
        try Task.checkCancellation()
        guard let webSocketURL = URL(string: "wss://\(endpoint)/cmsocket/") else {
            throw SteamCMProtocolError.noCMServers
        }
        let boundedRequestTimeout = min(max(requestTimeoutInterval, 1), serviceRequestTimeout)

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = boundedRequestTimeout
        configuration.timeoutIntervalForResource = boundedRequestTimeout + 5
        let connectionGate = SteamCMConnectionGate()
        let delegate = SteamCMWebSocketDelegate(connectionGate: connectionGate)
        let session = URLSession(
            configuration: configuration,
            delegate: delegate,
            delegateQueue: nil
        )
        var request = URLRequest(url: webSocketURL, timeoutInterval: boundedRequestTimeout)
        request.setValue("WorkshopDownloader-iOS/0.1", forHTTPHeaderField: "User-Agent")
        let socket = session.webSocketTask(with: request)
        socket.maximumMessageSize = SteamCMPacketCodec.maximumPacketBytes
        defer {
            socket.cancel(with: .goingAway, reason: nil)
            session.invalidateAndCancel()
        }

        return try await withTaskCancellationHandler(operation: {
            socket.resume()
            try await connectionGate.wait(timeout: boundedRequestTimeout) {
                socket.cancel(with: .goingAway, reason: nil)
            }
            try Task.checkCancellation()
            diagnosticLog("CM candidate \(candidateNumber): WebSocket handshake opened.")

            try await socket.send(.data(SteamCMMessageBuilder.clientHelloPacket()))
            diagnosticLog("CM candidate \(candidateNumber): ClientHello sent.")

            let sessionContext: SteamCMSessionContext
            let jobID: UInt64 = 1
            if nonAuthenticated {
                sessionContext = SteamCMSessionContext(steamID: 0, sessionID: 0, cellID: 0)
                let requestPacket = try SteamCMMessageBuilder.nonAuthenticatedServiceMethodPacket(
                    methodName: methodName,
                    jobID: jobID,
                    body: requestBody
                )
                try await socket.send(.data(requestPacket))
                diagnosticLog("CM candidate \(candidateNumber): sent non-authenticated service method \(methodName) (request body withheld).")
            } else {
                if let accountSession {
                    try await socket.send(.data(SteamCMMessageBuilder.authenticatedLogonPacket(account: accountSession)))
                    diagnosticLog("CM candidate \(candidateNumber): token-based Steam ClientLogon sent (token withheld).")
                    sessionContext = try await receiveAuthenticatedLogon(socket)
                    diagnosticLog("CM candidate \(candidateNumber): authenticated LogonResponse accepted.")
                } else {
                    try await socket.send(.data(SteamCMMessageBuilder.anonymousLogonPacket()))
                    diagnosticLog("CM candidate \(candidateNumber): anonymous ClientLogon sent.")
                    sessionContext = try await receiveAnonymousLogon(
                        socket,
                        timeoutInterval: boundedRequestTimeout
                    )
                    diagnosticLog("CM candidate \(candidateNumber): anonymous LogonResponse accepted.")
                }
                let requestPacket = try SteamCMMessageBuilder.clientRequestPacket(
                    messageID: requestMessageID,
                    jobID: jobID,
                    steamID: sessionContext.steamID,
                    sessionID: sessionContext.sessionID,
                    targetJobName: requestMessageID == SteamCMMessageBuilder.messageServiceMethodCallFromClient
                        ? (targetJobName ?? methodName)
                        : targetJobName,
                    body: requestBody
                )
                try await socket.send(.data(requestPacket))
            }
            diagnosticLog("CM candidate \(candidateNumber): sent service method \(methodName) (request body withheld).")

            let response = try await receiveServiceResponse(
                socket,
                methodName: methodName,
                jobID: jobID,
                expectedResponseMessageID: responseMessageID,
                sessionContext: sessionContext,
                timeoutInterval: boundedRequestTimeout
            )
            try Task.checkCancellation()
            diagnosticLog("CM candidate \(candidateNumber): service method \(methodName) response accepted; bodyBytes=\(response.count).")
            return response
        }, onCancel: {
            socket.cancel(with: .goingAway, reason: nil)
            session.invalidateAndCancel()
        })
    }

    private func receiveAuthenticatedLogon(_ socket: URLSessionWebSocketTask) async throws -> SteamCMSessionContext {
        for _ in 0..<24 {
            let packets: [SteamCMPacket]
            do {
                packets = try await receivePackets(socket)
            } catch SteamCMProtocolError.requestTimedOut {
                throw SteamCMProtocolError.logonResponseTimedOut
            }

            for packet in packets {
                if packet.messageID == SteamCMMessageBuilder.messageClientLogOnResponse {
                    let fields = try SteamProtobufMessage.decode(packet.body)
                    let resultCode = Int32(truncatingIfNeeded: SteamProtobufMessage.firstVarint(1, in: fields) ?? 2)
                    guard resultCode == 1 else {
                        throw SteamCMProtocolError.authenticatedLogonRejected(
                            resultCode,
                            packet.header.errorMessage
                        )
                    }
                    let sessionID = packet.header.clientSessionID ?? 0
                    guard sessionID != 0,
                          let steamID = packet.header.steamID,
                          steamID != 0 else {
                        throw SteamCMProtocolError.malformedPacket
                    }
                    return SteamCMSessionContext(
                        steamID: steamID,
                        sessionID: sessionID,
                        cellID: UInt32(truncatingIfNeeded: SteamProtobufMessage.firstVarint(7, in: fields) ?? 0)
                    )
                }
                if packet.messageID == SteamCMMessageBuilder.messageClientHeartBeat {
                    let heartbeatFields = try SteamProtobufMessage.decode(packet.body)
                    if SteamProtobufMessage.firstVarint(1, in: heartbeatFields) == 1 {
                        let reply = try SteamCMMessageBuilder.heartbeatReplyPacket(
                            steamID: packet.header.steamID ?? 0,
                            sessionID: packet.header.clientSessionID ?? 0
                        )
                        try await socket.send(.data(reply))
                    }
                    continue
                }
                if packet.messageID == SteamCMMessageBuilder.messageClientLoggedOff {
                    throw SteamCMProtocolError.authenticatedLogonRejected(
                        Int32(truncatingIfNeeded: SteamProtobufMessage.firstVarint(
                            1,
                            in: try SteamProtobufMessage.decode(packet.body)
                        ) ?? 0),
                        packet.header.errorMessage
                    )
                }
            }
        }
        throw SteamCMProtocolError.logonResponseTimedOut
    }

    private func receiveAnonymousLogon(
        _ socket: URLSessionWebSocketTask,
        timeoutInterval: TimeInterval = 15
    ) async throws -> SteamCMSessionContext {
        for _ in 0..<24 {
            let packets: [SteamCMPacket]
            do {
                packets = try await receivePackets(socket, timeoutInterval: timeoutInterval)
            } catch SteamCMProtocolError.requestTimedOut {
                throw SteamCMProtocolError.logonResponseTimedOut
            }

            for packet in packets {
                if packet.messageID == SteamCMMessageBuilder.messageClientLogOnResponse {
                    let fields = try SteamProtobufMessage.decode(packet.body)
                    let resultCode = Int32(truncatingIfNeeded: SteamProtobufMessage.firstVarint(1, in: fields) ?? 2)
                    guard resultCode == 1 else {
                        throw SteamCMProtocolError.anonymousLogonRejected(
                            resultCode,
                            packet.header.errorMessage
                        )
                    }
                    let sessionID = packet.header.clientSessionID ?? 0
                    guard sessionID != 0 else {
                        throw SteamCMProtocolError.malformedPacket
                    }
                    return SteamCMSessionContext(
                        steamID: packet.header.steamID ?? SteamCMMessageBuilder.anonymousSteamID,
                        sessionID: sessionID,
                        cellID: UInt32(truncatingIfNeeded: SteamProtobufMessage.firstVarint(7, in: fields) ?? 0)
                    )
                }
                if packet.messageID == SteamCMMessageBuilder.messageClientHeartBeat {
                    let heartbeatFields = try SteamProtobufMessage.decode(packet.body)
                    if SteamProtobufMessage.firstVarint(1, in: heartbeatFields) == 1 {
                        let reply = try SteamCMMessageBuilder.heartbeatReplyPacket(
                            steamID: packet.header.steamID ?? SteamCMMessageBuilder.anonymousSteamID,
                            sessionID: packet.header.clientSessionID ?? 0
                        )
                        try await socket.send(.data(reply))
                    }
                    continue
                }
                if packet.messageID == SteamCMMessageBuilder.messageClientLoggedOff {
                    throw SteamCMProtocolError.anonymousLogonRejected(
                        Int32(truncatingIfNeeded: SteamProtobufMessage.firstVarint(
                            1,
                            in: try SteamProtobufMessage.decode(packet.body)
                        ) ?? 0),
                        packet.header.errorMessage
                    )
                }
            }
        }
        throw SteamCMProtocolError.logonResponseTimedOut
    }

    private func receiveServiceResponse(
        _ socket: URLSessionWebSocketTask,
        methodName: String,
        jobID: UInt64,
        expectedResponseMessageID: Int,
        sessionContext: SteamCMSessionContext,
        timeoutInterval: TimeInterval = 15
    ) async throws -> Data {
        for _ in 0..<32 {
            let packets: [SteamCMPacket]
            do {
                packets = try await receivePackets(socket, timeoutInterval: timeoutInterval)
            } catch SteamCMProtocolError.requestTimedOut {
                throw SteamCMProtocolError.serviceResponseTimedOut
            }

            for packet in packets {
                if packet.messageID == SteamCMMessageBuilder.messageClientHeartBeat {
                    let heartbeatFields = try SteamProtobufMessage.decode(packet.body)
                    let shouldReply = SteamProtobufMessage.firstVarint(1, in: heartbeatFields) == 1
                    if shouldReply {
                        let reply = try SteamCMMessageBuilder.heartbeatReplyPacket(
                            steamID: sessionContext.steamID,
                            sessionID: sessionContext.sessionID
                        )
                        try await socket.send(.data(reply))
                    }
                    continue
                }
                if packet.messageID == expectedResponseMessageID,
                   packet.header.jobIDTarget == jobID {
                    if let resultCode = packet.header.resultCode, resultCode != 1 {
                        throw SteamCMProtocolError.serviceMethodRejected(
                            methodName,
                            resultCode,
                            packet.header.errorMessage
                        )
                    }
                    return packet.body
                }
                if packet.messageID == SteamCMMessageBuilder.messageClientLoggedOff {
                    throw SteamCMProtocolError.serviceMethodRejected(
                        methodName,
                        Int32(truncatingIfNeeded: SteamProtobufMessage.firstVarint(
                            1,
                            in: try SteamProtobufMessage.decode(packet.body)
                        ) ?? 0),
                        packet.header.errorMessage
                    )
                }
            }
        }
        throw SteamCMProtocolError.serviceResponseTimedOut
    }

    private func receivePackets(
        _ socket: URLSessionWebSocketTask,
        timeoutInterval: TimeInterval = 15
    ) async throws -> [SteamCMPacket] {
        let packet = try await receivePacket(socket, timeoutInterval: timeoutInterval)
        guard packet.messageID == SteamCMMessageBuilder.messageMulti else {
            return [packet]
        }
        let expanded = try SteamCMPacketCodec.expandMulti(packet)
        diagnosticLog("CM expanded EMsg.Multi into \(expanded.count) nested packets.")
        for nested in expanded {
            diagnosticLog("CM Multi contained EMsg=\(nested.messageID), bodyBytes=\(nested.body.count).")
        }
        return expanded
    }

    private func receivePacket(
        _ socket: URLSessionWebSocketTask,
        timeoutInterval: TimeInterval = 15
    ) async throws -> SteamCMPacket {
        let message = try await receiveMessageWithTimeout(socket, timeoutInterval: timeoutInterval)
        switch message {
        case .data(let data):
            let packet = try SteamCMPacketCodec.decode(data)
            diagnosticLog("CM received EMsg=\(packet.messageID), bodyBytes=\(packet.body.count).")
            return packet
        case .string:
            throw SteamCMProtocolError.invalidWebSocketMessage
        @unknown default:
            throw SteamCMProtocolError.invalidWebSocketMessage
        }
    }

    private func receiveMessageWithTimeout(
        _ socket: URLSessionWebSocketTask,
        timeoutInterval: TimeInterval = 15
    ) async throws -> URLSessionWebSocketTask.Message {
        let timeoutFlag = SteamCMTimeoutFlag()
        // Preserve sub-second remaining budgets instead of rounding them up to one second.
        let boundedTimeout = min(max(timeoutInterval, 0.05), serviceRequestTimeout)
        let timeoutNanoseconds = UInt64(boundedTimeout * 1_000_000_000)
        let timeoutTask = Task {
            do {
                try await Task.sleep(nanoseconds: timeoutNanoseconds)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            timeoutFlag.markFired()
            socket.cancel(with: .goingAway, reason: nil)
        }
        defer { timeoutTask.cancel() }

        do {
            let message = try await socket.receive()
            timeoutTask.cancel()
            if timeoutFlag.didFire {
                throw SteamCMProtocolError.requestTimedOut
            }
            return message
        } catch {
            timeoutTask.cancel()
            if timeoutFlag.didFire {
                throw SteamCMProtocolError.requestTimedOut
            }
            throw error
        }
    }
}

private final class SteamCMTimeoutFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false

    var didFire: Bool {
        lock.lock()
        defer { lock.unlock() }
        return fired
    }

    func markFired() {
        lock.lock()
        fired = true
        lock.unlock()
    }
}

final class SteamAccountSessionVault: @unchecked Sendable {
    static let shared = SteamAccountSessionVault()

    private let lock = NSLock()
    private var cachedSession: SteamCMAccountSession?
    private let keychainService = Bundle.main.bundleIdentifier ?? "com.sx103057.workshopdownloader"
    private let keychainAccount = "steam-refresh-session"

    private init() {}

    func current() -> SteamCMAccountSession? {
        // Serialize Keychain reads with store/clear. Otherwise a read that started
        // before clear() could publish the old session into memory after clear returns.
        lock.lock()
        defer { lock.unlock() }

        if let cachedSession {
            return cachedSession
        }
        guard let session = loadFromKeychain() else {
            return nil
        }
        cachedSession = session
        return session
    }

    func store(_ session: SteamCMAccountSession, rememberOnThisDevice: Bool) throws {
        guard !session.accountName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !session.refreshToken.isEmpty else {
            throw SteamCMProtocolError.malformedProtobuf
        }

        // Keep the Keychain write/delete and memory publication in one critical
        // section so current() and clear() cannot observe or restore an older session.
        lock.lock()
        defer { lock.unlock() }

        if rememberOnThisDevice {
            try saveToKeychain(session)
        } else {
            try deleteFromKeychain()
        }
        cachedSession = session
    }

    func clear() throws {
        // Do not expose a successful clear until both persistent and in-memory
        // session state have been cleared under the same lock.
        lock.lock()
        defer { lock.unlock() }

        try deleteFromKeychain()
        cachedSession = nil
    }

    private func keychainQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount
        ]
    }

    private func loadFromKeychain() -> SteamCMAccountSession? {
        var query = keychainQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data else {
            return nil
        }
        return try? JSONDecoder().decode(SteamCMAccountSession.self, from: data)
    }

    private func saveToKeychain(_ session: SteamCMAccountSession) throws {
        let data = try JSONEncoder().encode(session)
        let query = keychainQuery()
        var attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        let status: OSStatus
        if updateStatus == errSecItemNotFound {
            attributes.merge(query) { _, new in new }
            status = SecItemAdd(attributes as CFDictionary, nil)
        } else {
            status = updateStatus
        }

        guard status == errSecSuccess else {
            throw NSError(
                domain: NSOSStatusErrorDomain,
                code: Int(status),
                userInfo: [NSLocalizedDescriptionKey: "无法将 Steam 登录令牌安全保存到本机 Keychain。"]
            )
        }
    }

    private func deleteFromKeychain() throws {
        let query = keychainQuery()
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw NSError(
                domain: NSOSStatusErrorDomain,
                code: Int(status),
                userInfo: [NSLocalizedDescriptionKey: "无法从本机 Keychain 清除 Steam 登录令牌。"]
            )
        }
    }
}

private struct SteamCMSessionContext {
    let steamID: UInt64
    let sessionID: UInt32
    let cellID: UInt32
}

private final class SteamCMConnectionGate: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<Void, Error>?
    private var continuation: CheckedContinuation<Void, Error>?

    func wait(timeout: TimeInterval, onTimeout: @escaping () -> Void) async throws {
        let nanoseconds = UInt64(max(0.1, timeout) * 1_000_000_000)
        let timeoutTask = Task {
            do {
                try await Task.sleep(nanoseconds: nanoseconds)
            } catch {
                return
            }
            if self.resolve(.failure(SteamCMProtocolError.webSocketOpenTimedOut)) {
                onTimeout()
            }
        }
        defer { timeoutTask.cancel() }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            lock.lock()
            if let result {
                lock.unlock()
                continuation.resume(with: result)
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }
    }

    @discardableResult
    func resolve(_ next: Result<Void, Error>) -> Bool {
        lock.lock()
        guard result == nil else {
            lock.unlock()
            return false
        }
        result = next
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(with: next)
        return true
    }
}

private final class SteamCMWebSocketDelegate: NSObject, URLSessionWebSocketDelegate {
    private let connectionGate: SteamCMConnectionGate

    init(connectionGate: SteamCMConnectionGate) {
        self.connectionGate = connectionGate
        super.init()
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocolName: String?
    ) {
        connectionGate.resolve(.success(()))
    }

    // TLS server-trust challenges are session-level challenges. Record them here
    // explicitly, while leaving the actual trust decision to URLSession.
    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        logAuthenticationChallenge(challenge, scope: "session")
        completionHandler(.performDefaultHandling, nil)
    }

    // Keep task-level diagnostics for non-session authentication challenges.
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        logAuthenticationChallenge(challenge, scope: "task")
        completionHandler(.performDefaultHandling, nil)
    }

    private func logAuthenticationChallenge(_ challenge: URLAuthenticationChallenge, scope: String) {
        let space = challenge.protectionSpace
        var trustDetails = "not-applicable"
        if let serverTrust = space.serverTrust {
            var trustError: CFError?
            let trusted = SecTrustEvaluateWithError(serverTrust, &trustError)
            let errorDescription = trustError.map { String(describing: $0) } ?? "none"
            trustDetails = "evaluated=\(trusted), evaluationError=\(errorDescription)"
        }
        SteamDiagnosticLog.shared.append(
            "Steam CM TLS challenge: scope=\(scope), host=\(space.host), port=\(space.port), authenticationMethod=\(space.authenticationMethod), previousFailures=\(challenge.previousFailureCount), serverTrust=\(trustDetails); system default handling retained."
        )
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didFinishCollecting metrics: URLSessionTaskMetrics
    ) {
        for (index, transaction) in metrics.transactionMetrics.enumerated() {
            SteamDiagnosticLog.shared.append(
                "Steam CM connection metrics: transaction=\(index + 1), protocol=\(transaction.networkProtocolName ?? "unknown"), tlsVersion=\(String(describing: transaction.negotiatedTLSProtocolVersion)), tlsCipher=\(String(describing: transaction.negotiatedTLSCipherSuite)), proxyConnection=\(transaction.isProxyConnection), reusedConnection=\(transaction.isReusedConnection)."
            )
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let error else { return }
        SteamDiagnosticLog.shared.append("Steam CM WebSocket transport error: \(SteamDiagnosticLog.describe(error)).")
        connectionGate.resolve(.failure(error))
    }
}


/// Bounded on-device diagnostics. Packet bodies, tokens, keys and request codes are never logged.
final class SteamDiagnosticLog: @unchecked Sendable {
    static let shared = SteamDiagnosticLog()
    private let lock = NSLock()
    private let maximumBytes = 1_000_000
    private let fileName = "steam-diagnostics.log"

    private var logURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Diagnostics", isDirectory: true)
            .appendingPathComponent(fileName)
    }

    func append(_ message: String) {
        let timestamp = ISO8601DateFormatter().string(from: Date())
        guard let data = "\(timestamp)  \(Self.redact(message))\n".data(using: .utf8) else { return }
        lock.lock()
        defer { lock.unlock() }
        do {
            let url = logURL
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let existingData = (try? Data(contentsOf: url)) ?? Data()
            let existing = Self.removingEmptyPlaceholder(from: existingData)
            var combined = existing + data
            if combined.count > maximumBytes {
                combined = Data(combined.suffix(maximumBytes))
                if let newline = combined.firstIndex(of: 0x0A) { combined = Data(combined[combined.index(after: newline)...]) }
            }
            try combined.write(to: url, options: .atomic)
        } catch { }
    }

    private static let emptyPlaceholder = "No diagnostic events recorded yet.\n"

    /// Removes the legacy empty-file marker that older builds wrote before real events arrived.
    static func removingEmptyPlaceholder(from data: Data) -> Data {
        guard let text = String(data: data, encoding: .utf8),
              text.hasPrefix(emptyPlaceholder) else {
            return data
        }
        return Data(text.dropFirst(emptyPlaceholder.count).utf8)
    }

    func exportURL() -> URL? {
        lock.lock()
        defer { lock.unlock() }
        let url = logURL
        // Do not create a fake diagnostic entry simply because the user opened Settings.
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: logURL)
    }

    static func describe(_ error: Error) -> String {
        var components: [String] = []
        var current: NSError? = error as NSError
        var depth = 0
        while let nsError = current, depth < 4 {
            var detail = "domain=\(nsError.domain), code=\(nsError.code), description=\(nsError.localizedDescription)"
            let info = nsError.userInfo
            if let failingURL = info[NSURLErrorFailingURLStringErrorKey] as? String,
               let url = URL(string: failingURL) {
                detail += ", failingHost=\(url.host ?? "unknown"), failingPort=\(url.port.map(String.init) ?? "default"), scheme=\(url.scheme ?? "unknown")"
            }
            for key in ["_kCFStreamErrorDomainKey", "_kCFStreamErrorCodeKey"] {
                if let value = info[key] {
                    detail += ", \(key)=\(value)"
                }
            }
            if let reason = info[NSLocalizedFailureReasonErrorKey] as? String, !reason.isEmpty {
                detail += ", failureReason=\(reason)"
            }
            components.append(detail)
            current = info[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return redact("\(type(of: error)): " + components.joined(separator: "; underlying: "))
    }

    static func redact(_ input: String) -> String {
        var value = input
        let patterns = [
            // Consume the complete scheme and credential, not just the word Bearer/Basic.
            #"(?i)\b(authorization|proxy-authorization)\s*[:=]\s*(bearer|basic)\s+[^\s,;]+"#,
            // Cookie headers can contain several semicolon-separated credentials.
            #"(?i)\b(cookie|set-cookie)\s*[:=]\s*[^\r\n]+"#,
            // Common credential names used by Steam and HTTP APIs.
            #"(?i)\b(access[_-]?token|refresh[_-]?token|auth[_-]?token|token|request[_-]?code|depot[_-]?key|password|api[_-]?key|steamLoginSecure|sessionid)\s*[:=]\s*[^\s,;&]+"#,
            // URLs may carry credentials under arbitrary query parameter names.
            #"(?i)(https?://[^\s?]+|wss?://[^\s?]+)\?[^\s]+"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(value.startIndex..<value.endIndex, in: value)
            value = regex.stringByReplacingMatches(in: value, range: range, withTemplate: "[REDACTED]")
        }
        return value.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
    }
}
