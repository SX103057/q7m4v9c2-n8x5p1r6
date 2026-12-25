import Foundation

/// Accepts either a numeric PublishedFileID or a canonical Steam Workshop item URL.
enum SteamWorkshopItemInput {
    static func publishedFileID(from input: String) -> String? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }

        if value.range(of: #"^[0-9]+$"#, options: .regularExpression) != nil {
            guard let id = UInt64(value), id > 0 else { return nil }
            return String(id)
        }

        guard let components = URLComponents(string: value),
              let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = components.host?.lowercased(),
              host == "steamcommunity.com" || host == "www.steamcommunity.com" else {
            return nil
        }

        let path = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard path == "sharedfiles/filedetails",
              let rawID = components.queryItems?.first(where: { $0.name == "id" })?.value,
              rawID.range(of: #"^[0-9]+$"#, options: .regularExpression) != nil,
              let id = UInt64(rawID),
              id > 0 else {
            return nil
        }
        return String(id)
    }
}

struct SteamWorkshopItemDetails: Identifiable {
    var id: String { publishedFileID }

    let appID: String
    let publishedFileID: String
    let title: String
    let fileName: String
    let summary: String
    let fileURL: URL?
    let previewURL: URL?
    let fileSize: Int64?
    let hcontentFile: String?
    let consumerAppID: UInt32?
    let timeUpdated: Int64?
    let requiredItems: [SteamWorkshopRequiredItem]?

    /// Steam's hcontent_file is the manifest identifier, not the depot identifier.
    var manifestID: UInt64? {
        guard let hcontentFile, let value = UInt64(hcontentFile), value > 0 else { return nil }
        return value
    }
}

struct SteamWorkshopRequiredItem: Identifiable, Equatable, Sendable {
    let publishedFileID: String
    let title: String

    var id: String { publishedFileID }
}

private struct SteamWorkshopPageMetadata {
    let localizedDescription: String?
    let requiredItems: [SteamWorkshopRequiredItem]?
}

struct SteamWorkshopBrowseMetrics: Equatable {
    let lifetimeSubscriptions: Int64?
    let lifetimeFavorited: Int64?
    let views: Int64?
}

struct SteamWorkshopBrowseItem: Identifiable, Equatable {
    var id: String { publishedFileID }
    let appID: String
    let publishedFileID: String
    let title: String
    let authorName: String
    var previewURL: URL?
    let description: String
    let tags: [String]
    var metrics: SteamWorkshopBrowseMetrics? = nil
    var additionalPreviewURLs: [URL] = []

    var previewURLs: [URL] {
        var seen = Set<URL>()
        return ([previewURL].compactMap { $0 } + additionalPreviewURLs)
            .filter { seen.insert($0).inserted }
            .prefix(5)
            .map { $0 }
    }
}

struct SteamWorkshopBrowsePage {
    let items: [SteamWorkshopBrowseItem]
    let page: Int
    let hasNextPage: Bool
    let nextCursor: String?

    init(
        items: [SteamWorkshopBrowseItem],
        page: Int,
        hasNextPage: Bool,
        nextCursor: String? = nil
    ) {
        self.items = items
        self.page = page
        self.hasNextPage = hasNextPage
        self.nextCursor = nextCursor
    }
}

enum WorkshopOutputDirectoryName {
    static func make(title: String, publishedFileID: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|")
            .union(.controlCharacters)
        let cleanedScalars = title.unicodeScalars.map { scalar -> String in
            forbidden.contains(scalar) ? "-" : String(scalar)
        }
        let collapsed = cleanedScalars.joined()
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".-")))
        let safeTitle = String(collapsed.prefix(72))
        return "\(safeTitle.isEmpty ? "Workshop" : safeTitle)-\(publishedFileID)"
    }
}

enum SteamWorkshopBrowseSort: String, CaseIterable, Identifiable {
    case searchRelevance
    case topRated
    case mostPopularToday
    case trending7Days
    case trending30Days
    case mostPopularYear
    case mostSubscribed
    case mostRecent
    case recentlyUpdated

    var id: String { rawValue }

    var title: String {
        switch self {
        case .searchRelevance: return "搜索相关度"
        case .topRated: return "最受好评（发布至今）"
        case .mostPopularToday: return "最热门（今天）"
        case .trending7Days: return "最热门（近 7 天）"
        case .trending30Days: return "最热门（近 30 天）"
        case .mostPopularYear: return "最热门（近一年）"
        case .mostSubscribed: return "订阅者总计"
        case .mostRecent: return "最近发布"
        case .recentlyUpdated: return "最近更新"
        }
    }

    /// Steam Unified PublishedFile.QueryFiles query types.
    /// These mappings mirror the public Steamworks EPublishedFileQueryType enum.
    var unifiedQueryType: UInt32 {
        switch self {
        case .searchRelevance: return 12 // RankedByTextSearch
        case .topRated: return 0 // RankedByVote
        case .mostPopularToday, .trending7Days, .trending30Days, .mostPopularYear:
            return 3 // RankedByTrend
        case .mostSubscribed: return 9 // RankedByTotalUniqueSubscriptions
        case .mostRecent: return 1 // RankedByPublicationDate
        case .recentlyUpdated: return 21 // RankedByLastUpdatedDate
        }
    }

    /// All public Workshop sorts in this app have a corresponding Unified query.
    /// Extended RankedByTrend windows are supported by the Steam Client service path.
    var supportsUnifiedQuery: Bool { true }

    /// Steam Client PublishedFile.QueryFiles uses RankedByTrend windows up to 365 days.
    /// This is distinct from the IPublishedFileService Web API documentation's 1–7 day
    /// limit; keep the extended values on the CM/Steam Client path, not the Web API path.
    var unifiedTrendDays: UInt32? {
        switch self {
        case .mostPopularToday: return 1
        case .trending7Days, .searchRelevance: return 7
        case .trending30Days: return 30
        case .mostPopularYear: return 365
        case .topRated, .mostSubscribed, .mostRecent, .recentlyUpdated:
            return nil
        }
    }

    /// Public Steam Workshop browse sorts. Steamworks playtime query types are
    /// client-side API values and are not public web browse sorts.
    var browseSort: String {
        switch self {
        case .searchRelevance: return "textsearch"
        case .topRated: return "toprated"
        case .mostPopularToday, .trending7Days, .trending30Days, .mostPopularYear:
            return "trend"
        case .mostSubscribed: return "totaluniquesubscribers"
        case .mostRecent: return "mostrecent"
        case .recentlyUpdated: return "lastupdated"
        }
    }

    var days: String? {
        switch self {
        case .mostPopularToday: return "1"
        case .trending7Days: return "7"
        case .trending30Days: return "30"
        case .mostPopularYear: return "365"
        case .searchRelevance: return "7"
        case .topRated, .mostSubscribed, .mostRecent, .recentlyUpdated:
            return nil
        }
    }

    var queryKeySort: String { browseSort }
}

struct SteamWorkshopClient: Sendable {
    private let session: URLSession
    private let maximumResponseBytes: Int
    private let endpoint = URL(string: "https://api.steampowered.com/ISteamRemoteStorage/GetPublishedFileDetails/v1/")!

    init(session: URLSession = .shared, maximumResponseBytes: Int = 2 * 1024 * 1024) {
        self.session = session
        self.maximumResponseBytes = max(1, maximumResponseBytes)
    }


    func searchWorkshop(
        appID: String,
        query: String,
        page: Int = 1,
        sort: SteamWorkshopBrowseSort = .trending7Days,
        cursor: String? = nil
    ) async throws -> SteamWorkshopBrowsePage {
        let normalizedAppID = appID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard UInt32(normalizedAppID) != nil, page > 0 else {
            throw SteamWorkshopClientError.invalidIdentifier
        }
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveSort = normalizedQuery.isEmpty && sort == .searchRelevance
            ? SteamWorkshopBrowseSort.trending7Days
            : sort

        // Prefer Steam's Unified PublishedFile.QueryFiles service over parsing
        // Steam Community HTML when this sort can be represented without changing
        // its meaning. Trend queries support only one or seven days.
        if effectiveSort.supportsUnifiedQuery {
            do {
                let cmPage = try await SteamCMAnonymousClient().requestWorkshopBrowse(
                    appID: UInt32(normalizedAppID)!,
                    query: normalizedQuery,
                    page: page,
                    sort: effectiveSort,
                    cursor: cursor ?? (page == 1 ? "*" : nil)
                )
                SteamDiagnosticLog.shared.append(
                    "Workshop browse: direct Steam CM QueryFiles succeeded, items=\(cmPage.items.count), page=\(cmPage.page), hasNextPage=\(cmPage.hasNextPage), cursorAvailable=\(cmPage.nextCursor != nil), sort=\(effectiveSort.rawValue)."
                )
                return cmPage
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                SteamDiagnosticLog.shared.append(
                    "Workshop browse: direct Steam CM QueryFiles unavailable; falling back to Steam Community HTML: \(SteamDiagnosticLog.describe(error))."
                )
            }
        } else {
            SteamDiagnosticLog.shared.append(
                "Workshop browse: using Steam Community HTML because the selected trend window is not supported by QueryFiles (sort=\(effectiveSort.rawValue))."
            )
        }

        var components = URLComponents(string: "https://steamcommunity.com/workshop/browse/")!
        components.queryItems = [
            URLQueryItem(name: "appid", value: normalizedAppID),
            URLQueryItem(name: "searchtext", value: normalizedQuery),
            URLQueryItem(name: "childpublishedfileid", value: "0"),
            URLQueryItem(name: "l", value: "schinese"),
            URLQueryItem(name: "browsesort", value: effectiveSort.browseSort),
            URLQueryItem(name: "section", value: "readytouseitems"),
            URLQueryItem(name: "p", value: String(page)),
            URLQueryItem(name: "numperpage", value: "30")
        ]
        if let days = effectiveSort.days {
            components.queryItems?.append(URLQueryItem(name: "days", value: days))
        }
        guard let url = components.url else {
            throw SteamWorkshopClientError.invalidRequest
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        let isExtendedTrendSort = effectiveSort == .trending30Days || effectiveSort == .mostPopularYear
        // If the CM/Steam Client request is unavailable, do not let this known-fragile
        // HTML fallback stall the discovery screen for two full 30-second attempts.
        request.timeoutInterval = isExtendedTrendSort ? 10 : 30
        request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue("Mozilla/5.0 (iPad; CPU OS 18_0 like Mac OS X) AppleWebKit/605.1.15 Version/18.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        SteamDiagnosticLog.shared.append("Workshop browse: requesting AppID=\(normalizedAppID), page=\(page), selectedSort=\(sort.rawValue), effectiveSort=\(effectiveSort.rawValue), browseSort=\(effectiveSort.browseSort), days=\(effectiveSort.days ?? "all"), htmlFallbackTimeout=\(Int(request.timeoutInterval))s, retryBudget=\(isExtendedTrendSort ? 0 : 1), queryLength=\(normalizedQuery.utf8.count).")
        let (data, response) = try await responseWithRetry(request, retryDelays: isExtendedTrendSort ? [] : [2])
        guard let http = response as? HTTPURLResponse else {
            throw SteamWorkshopClientError.invalidResponse
        }
        SteamDiagnosticLog.shared.append("Workshop browse: HTTP \(http.statusCode), responseBytes=\(data.count).")
        guard (200..<300).contains(http.statusCode), let html = String(data: data, encoding: .utf8) else {
            throw SteamWorkshopClientError.httpStatus(http.statusCode)
        }
        let result = SteamWorkshopBrowseParser.parse(html, appID: normalizedAppID, fallbackPage: page)
        SteamDiagnosticLog.shared.append("Workshop browse: parsed items=\(result.items.count), hasNextPage=\(result.hasNextPage), effectiveSort=\(effectiveSort.rawValue), queryLength=\(normalizedQuery.utf8.count).")
        for item in result.items.prefix(10) {
            let titleMatch = !normalizedQuery.isEmpty && item.title.localizedStandardContains(normalizedQuery)
            let descriptionMatch = !normalizedQuery.isEmpty && item.description.localizedStandardContains(normalizedQuery)
            let tagMatch = !normalizedQuery.isEmpty && item.tags.contains { $0.localizedStandardContains(normalizedQuery) }
            let tags = item.tags.joined(separator: " | ")
            SteamDiagnosticLog.shared.append(
                "Workshop result: id=\(item.publishedFileID), title=\(item.title), titleMatchesQuery=\(titleMatch), shortDescriptionMatchesQuery=\(descriptionMatch), tagMatchesQuery=\(tagMatch), tags=\(tags)."
            )
        }
        return result
    }

    private func responseWithRetry(
        _ request: URLRequest,
        maximumBytes: Int? = nil,
        retryDelays: [UInt64] = [2]
    ) async throws -> (Data, URLResponse) {
        var attempt = 0
        while true {
            do {
                return try await SteamContentDirectoryClient.boundedResponse(
                    for: request,
                    using: session,
                    maximumBytes: max(1, maximumBytes ?? maximumResponseBytes),
                    tooLarge: SteamWorkshopClientError.responseTooLarge
                )
            } catch let error as URLError {
                let retryable: Set<URLError.Code> = [
                    .timedOut, .cannotFindHost, .cannotConnectToHost,
                    .networkConnectionLost, .notConnectedToInternet, .dnsLookupFailed
                ]
                if error.code != .cancelled {
                    SteamDiagnosticLog.shared.append(
                        "Steam request transport: host=\(request.url?.host ?? "unknown"), urlErrorCode=\(error.code.rawValue), attempt=\(attempt + 1)/\(retryDelays.count + 1), retryBudget=\(retryDelays.count)."
                    )
                }
                guard retryable.contains(error.code), attempt < retryDelays.count else {
                    if error.code == .timedOut { throw SteamWorkshopClientError.networkTimeout }
                    if retryable.contains(error.code) { throw SteamWorkshopClientError.networkUnavailable }
                    throw error
                }
                let delay = retryDelays[attempt]
                attempt += 1
                SteamDiagnosticLog.shared.append("Steam request: transient network error=\(error.code.rawValue), retry=\(attempt)/\(retryDelays.count), delay=\(delay)s.")
                try await Task.sleep(nanoseconds: delay * 1_000_000_000)
            }
        }
    }

    func fetchDetails(appID: String, publishedFileID: String, preferredSummary: String? = nil) async throws -> SteamWorkshopItemDetails {
        let normalizedAppID = appID.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedFileID = publishedFileID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let numericAppID = UInt32(normalizedAppID),
              let numericFileID = UInt64(normalizedFileID),
              numericAppID > 0,
              numericFileID > 0 else {
            throw SteamWorkshopClientError.invalidIdentifier
        }

        let cmStartedAt = ProcessInfo.processInfo.systemUptime
        SteamDiagnosticLog.shared.append(
            "Steam details: starting with anonymous CM metadata, appID=\(normalizedAppID), PublishedFileID=\(normalizedFileID)."
        )
        do {
            let cmDetail = try await SteamCMAnonymousClient().requestWorkshopItemDetails(
                publishedFileID: normalizedFileID
            )
            guard cmDetail.publishedFileID == numericFileID,
                  cmDetail.result == 1 else {
                throw SteamWorkshopClientError.itemUnavailable(Int(clamping: cmDetail.result))
            }
            guard cmDetail.visibility == 0, cmDetail.banned != true else {
                throw SteamCMProtocolError.malformedProtobuf
            }

            let cmHcontentFile = cmDetail.hcontentFile.flatMap { $0 > 0 ? String($0) : nil }
            let cmConsumerAppID = cmDetail.consumerAppID.flatMap { $0 > 0 ? $0 : nil }
            guard cmDetail.fileURL != nil || (cmHcontentFile != nil && cmConsumerAppID != nil) else {
                throw SteamCMProtocolError.malformedProtobuf
            }

            let rawFileName = cmDetail.fileName ?? ""
            let lastPathComponent = URL(fileURLWithPath: rawFileName).lastPathComponent
            let fileName = lastPathComponent.isEmpty ? "Workshop-\(normalizedFileID).bin" : lastPathComponent
            let cmDescription = [
                cmDetail.fileDescription,
                cmDetail.shortDescription
            ]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? ""
            let cmTitle = cmDetail.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolved = SteamWorkshopItemDetails(
                appID: normalizedAppID,
                publishedFileID: normalizedFileID,
                title: (cmTitle?.isEmpty == false ? cmTitle : nil) ?? "Workshop \(normalizedFileID)",
                fileName: fileName,
                summary: SteamWorkshopBrowseParser.localizedDescription(
                    apiDescription: cmDescription,
                    browseDescription: preferredSummary,
                    localizedPageDescription: nil
                ),
                fileURL: cmDetail.fileURL,
                previewURL: cmDetail.previewURLs.first,
                fileSize: cmDetail.fileSize.map { Int64(clamping: $0) },
                hcontentFile: cmHcontentFile,
                consumerAppID: cmConsumerAppID,
                timeUpdated: cmDetail.timeUpdated,
                requiredItems: nil
            )
            let elapsedMs = Int((ProcessInfo.processInfo.systemUptime - cmStartedAt) * 1_000)
            SteamDiagnosticLog.shared.append(
                "Steam details CM: succeeded, PublishedFileID=\(normalizedFileID), elapsedMs=\(elapsedMs), fileSizePresent=\(resolved.fileSize != nil), hcontentFilePresent=\(resolved.hcontentFile != nil), directFileURLAvailable=\(resolved.fileURL != nil)."
            )
            return resolved
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if Task.isCancelled { throw CancellationError() }
            SteamDiagnosticLog.shared.append(
                "Steam details CM: unavailable or incomplete, PublishedFileID=\(normalizedFileID), error=\(SteamDiagnosticLog.describe(error)); falling back to Steam Web API."
            )
        }

        SteamDiagnosticLog.shared.append(
            "Steam details API fallback: requesting AppID=\(normalizedAppID), PublishedFileID=\(normalizedFileID)."
        )

        var form = URLComponents()
        form.queryItems = [
            URLQueryItem(name: "itemcount", value: "1"),
            URLQueryItem(name: "publishedfileids[0]", value: normalizedFileID),
            URLQueryItem(name: "includechildren", value: "true"),
            URLQueryItem(name: "appid", value: normalizedAppID)
        ]

        guard let body = form.percentEncodedQuery?.data(using: .utf8) else {
            throw SteamWorkshopClientError.invalidRequest
        }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.httpBody = body
        request.timeoutInterval = 30
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("WorkshopDownloader-iOS/0.1", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await responseWithRetry(request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw SteamWorkshopClientError.invalidResponse
        }
        SteamDiagnosticLog.shared.append("Steam details API: HTTP \(httpResponse.statusCode), responseBytes=\(data.count).")
        guard (200..<300).contains(httpResponse.statusCode) else {
            throw SteamWorkshopClientError.httpStatus(httpResponse.statusCode)
        }

        let root = try JSONSerialization.jsonObject(with: data)
        guard
            let rootObject = root as? [String: Any],
            let responseObject = rootObject["response"] as? [String: Any],
            let details = responseObject["publishedfiledetails"] as? [[String: Any]],
            let item = details.first
        else {
            throw SteamWorkshopClientError.invalidResponse
        }

        let resultCode = (item["result"] as? NSNumber)?.intValue
            ?? Int(stringValue(item["result"]) ?? "") ?? 0
        guard resultCode == 1 else {
            throw SteamWorkshopClientError.itemUnavailable(resultCode)
        }
        guard integerValue(item["visibility"]) == 0,
              integerValue(item["banned"]) == 0 else {
            throw SteamWorkshopClientError.itemNotPublic
        }

        let rawFileURL = stringValue(item["file_url"])
        let resolvedFileURL = rawFileURL.flatMap(Self.validatedDownloadURL)

        let rawPreviewURL = stringValue(item["preview_url"])
        let previewURL = rawPreviewURL.flatMap(URL.init(string:))

        let rawFileName = stringValue(item["filename"]) ?? ""
        let lastPathComponent = URL(fileURLWithPath: rawFileName).lastPathComponent
        let fileName = lastPathComponent.isEmpty ? "Workshop-\(normalizedFileID).bin" : lastPathComponent
        // Do not make opening a detail sheet wait on steamcommunity.com HTML.
        // Steam's details API supplies the item description; the download flow
        // obtains RequiredItems through Steam CM first and uses HTML only as fallback.
        return SteamWorkshopItemDetails(
            appID: normalizedAppID,
            publishedFileID: normalizedFileID,
            title: stringValue(item["title"]) ?? "Workshop \(normalizedFileID)",
            fileName: fileName,
            summary: SteamWorkshopBrowseParser.localizedDescription(
                apiDescription: stringValue(item["description"]) ?? "",
                browseDescription: preferredSummary,
                localizedPageDescription: nil
            ),
            fileURL: resolvedFileURL,
            previewURL: previewURL,
            fileSize: int64Value(item["file_size"]),
            hcontentFile: stringValue(item["hcontent_file"]),
            consumerAppID: uint32Value(item["consumer_app_id"]),
            timeUpdated: int64Value(item["time_updated"]),
            requiredItems: nil
        )
    }

    static func validatedDownloadURL(_ value: String) -> URL? {
        guard let components = URLComponents(string: value),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil,
              components.password == nil,
              let url = components.url else {
            return nil
        }
        return url
    }

    /// Fetches display-only preview images for a page of externally sourced Workshop items.
    /// This does not change item metadata or the download source.
    func fetchPreviewURLs(appID: UInt32, publishedFileIDs: [String]) async throws -> [String: URL] {
        guard appID > 0 else {
            throw SteamWorkshopClientError.invalidIdentifier
        }
        var seen = Set<String>()
        let ids = Array(publishedFileIDs.filter { id in
            !id.isEmpty
                && id.utf8.allSatisfy { $0 >= 48 && $0 <= 57 }
                && UInt64(id) != nil
                && seen.insert(id).inserted
        }.prefix(30))
        guard !ids.isEmpty else { return [:] }

        var form = URLComponents()
        // GetPublishedFileDetails documents only itemcount and publishedfileids[n].
        form.queryItems = [
            URLQueryItem(name: "itemcount", value: String(ids.count))
        ]
        for (index, id) in ids.enumerated() {
            form.queryItems?.append(
                URLQueryItem(name: "publishedfileids[" + String(index) + "]", value: id)
            )
        }
        guard let body = form.percentEncodedQuery?.data(using: .utf8) else {
            throw SteamWorkshopClientError.invalidRequest
        }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.httpBody = body
        // Preview metadata is nonessential. Fail fast so the independent Steam CM
        // fallback can run instead of leaving every row blank behind a long API retry.
        request.timeoutInterval = 8
        request.setValue(
            "application/x-www-form-urlencoded; charset=utf-8",
            forHTTPHeaderField: "Content-Type"
        )
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("WorkshopDownloader-iOS/0.1", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await responseWithRetry(request, retryDelays: [])
        guard let http = response as? HTTPURLResponse else {
            throw SteamWorkshopClientError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw SteamWorkshopClientError.httpStatus(http.statusCode)
        }

        let previews = try Self.parsePreviewURLs(data, expectedIDs: Set(ids))
        SteamDiagnosticLog.shared.append(
            "Steam preview fallback: requested=" + String(ids.count) + ", resolved=" + String(previews.count) + "."
        )
        return previews
    }

    /// Fetches preview URLs through Steam CM with a total deadline, for display-only fallback.
    func fetchPreviewURLsFromSteamCM(
        publishedFileIDs: [String],
        timeoutInterval: TimeInterval = 20
    ) async throws -> [String: URL] {
        let cmClient = SteamCMAnonymousClient()
        let boundedTimeout = min(max(timeoutInterval, 1), 30)
        return try await withLookupTimeout(seconds: boundedTimeout) {
            try await cmClient.requestWorkshopPreviewURLs(publishedFileIDs: publishedFileIDs)
        }
    }

    static func parsePreviewURLs(
        _ data: Data,
        expectedIDs: Set<String>
    ) throws -> [String: URL] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let response = root["response"] as? [String: Any],
              let details = response["publishedfiledetails"] as? [[String: Any]] else {
            throw SteamWorkshopClientError.invalidResponse
        }

        func stringValue(_ value: Any?) -> String? {
            if let value = value as? String { return value }
            if let value = value as? NSNumber { return value.stringValue }
            return nil
        }
        func integerValue(_ value: Any?) -> Int? {
            if let value = value as? NSNumber { return value.intValue }
            if let raw = value as? String { return Int(raw) }
            return nil
        }

        var result: [String: URL] = [:]
        for item in details {
            guard let rawID = stringValue(item["publishedfileid"]),
                  expectedIDs.contains(rawID),
                  integerValue(item["result"]) == 1,
                  let visibility = integerValue(item["visibility"]),
                  visibility == 0 || visibility == 3,
                  integerValue(item["banned"]) == 0,
                  let rawURL = stringValue(item["preview_url"]),
                  let components = URLComponents(string: rawURL),
                  components.scheme?.lowercased() == "https",
                  let host = components.host, !host.isEmpty,
                  components.user == nil, components.password == nil,
                  let url = components.url else {
                continue
            }
            result[rawID] = url
        }
        return result
    }

    /// Keeps API results first and fills only missing requested IDs from a fallback source.
    /// Unknown IDs and fallback values must never replace a higher-priority API result.
    static func mergePreviewURLs(
        primary: [String: URL],
        fallback: [String: URL],
        requestedIDs: [String]
    ) -> [String: URL] {
        let requested = Set(requestedIDs)
        var merged = primary.filter { requested.contains($0.key) }
        for publishedFileID in requestedIDs where merged[publishedFileID] == nil {
            if let fallbackURL = fallback[publishedFileID] {
                merged[publishedFileID] = fallbackURL
            }
        }
        return merged
    }

    /// Reads the public Steam page's explicit RequiredItems block without requiring
    /// the Steam details API to return a downloadable file descriptor.
    func fetchRequiredItems(
        publishedFileID: String,
        timeoutInterval: TimeInterval = 15,
        retryDelays: [UInt64] = [2],
        totalTimeoutInterval: TimeInterval = 30
    ) async -> [SteamWorkshopRequiredItem]? {
        guard UInt64(publishedFileID).map({ $0 > 0 }) == true else { return nil }

        let startedAt = Date()
        let totalBudget = min(max(totalTimeoutInterval, 1), 60)
        let totalBudgetMilliseconds = max(0, Int((totalBudget * 1_000).rounded()))
        // A Workshop CM service call may need up to 15 seconds for the
        // WebSocket handshake and response. Keep the outer stage deadline above it.
        let cmTimeout = min(max(totalBudget * 0.65, 3), 18)
        SteamDiagnosticLog.shared.append(
            "Workshop RequiredItems: requesting PublishedFileID=\(publishedFileID), preferredSource=steamCM, totalBudgetMs=\(totalBudgetMilliseconds), cmBudgetMs=\(Int(cmTimeout * 1_000)), htmlAttemptTimeoutMs=\(Int(timeoutInterval * 1_000)), htmlMaxRetries=\(retryDelays.count)."
        )

        do {
            let result = try await withLookupTimeout(seconds: totalBudget) {
                await self.fetchRequiredItemsWithinBudget(
                    publishedFileID: publishedFileID,
                    htmlTimeoutInterval: timeoutInterval,
                    retryDelays: retryDelays,
                    cmTimeoutInterval: cmTimeout,
                    startedAt: startedAt
                )
            }
            let elapsedMilliseconds = max(0, Int(Date().timeIntervalSince(startedAt) * 1_000))
            if result == nil {
                SteamDiagnosticLog.shared.append(
                    "Workshop RequiredItems: unavailable PublishedFileID=\(publishedFileID), elapsedMs=\(elapsedMilliseconds), totalBudgetMs=\(totalBudgetMilliseconds)."
                )
            }
            return result
        } catch is CancellationError {
            return nil
        } catch {
            let elapsedMilliseconds = max(0, Int(Date().timeIntervalSince(startedAt) * 1_000))
            SteamDiagnosticLog.shared.append(
                "Workshop RequiredItems: total lookup deadline reached PublishedFileID=\(publishedFileID), elapsedMs=\(elapsedMilliseconds), totalBudgetMs=\(totalBudgetMilliseconds), result=unavailable."
            )
            return nil
        }
    }

    private func fetchRequiredItemsWithinBudget(
        publishedFileID: String,
        htmlTimeoutInterval: TimeInterval,
        retryDelays: [UInt64],
        cmTimeoutInterval: TimeInterval,
        startedAt: Date
    ) async -> [SteamWorkshopRequiredItem]? {
        do {
            let cmClient = SteamCMAnonymousClient()
            let requiredItems = try await withLookupTimeout(seconds: cmTimeoutInterval) {
                try await cmClient.requestWorkshopRequiredItems(
                    publishedFileID: publishedFileID
                )
            }
            let elapsedMilliseconds = max(0, Int(Date().timeIntervalSince(startedAt) * 1_000))
            SteamDiagnosticLog.shared.append(
                "Workshop RequiredItems: verified source=steamCM, PublishedFileID=\(publishedFileID), count=\(requiredItems.count), elapsedMs=\(elapsedMilliseconds)."
            )
            return requiredItems
        } catch is CancellationError {
            return nil
        } catch {
            SteamDiagnosticLog.shared.append(
                "Workshop RequiredItems: Steam CM unavailable PublishedFileID=\(publishedFileID), error=\(SteamDiagnosticLog.describe(error)); falling back to Steam Community HTML."
            )
        }

        guard !Task.isCancelled else { return nil }

        // The URLRequest timeout applies to each attempt, not to the full retry
        // sequence. Bound the entire HTML fallback separately so an unreachable
        // Steam Community route cannot consume the parent prerequisite deadline.
        let htmlFallbackRequestTimeout = min(max(htmlTimeoutInterval, 1), 10)
        let htmlFallbackTotalBudget = htmlFallbackRequestTimeout + 0.5
        SteamDiagnosticLog.shared.append(
            "Workshop RequiredItems: Steam Community HTML fallback budgetMs=\(Int(htmlFallbackTotalBudget * 1_000)), requestTimeoutMs=\(Int(htmlFallbackRequestTimeout * 1_000)), retryCount=\(retryDelays.count)."
        )

        let metadata: SteamWorkshopPageMetadata?
        do {
            metadata = try await withLookupTimeout(seconds: htmlFallbackTotalBudget) {
                await self.fetchWorkshopPageMetadata(
                    publishedFileID: publishedFileID,
                    timeoutInterval: htmlFallbackRequestTimeout,
                    retryDelays: retryDelays
                )
            }
        } catch {
            let elapsedMilliseconds = max(0, Int(Date().timeIntervalSince(startedAt) * 1_000))
            SteamDiagnosticLog.shared.append(
                "Workshop RequiredItems: Steam Community HTML fallback deadline reached PublishedFileID=\(publishedFileID), elapsedMs=\(elapsedMilliseconds), fallbackBudgetMs=\(Int(htmlFallbackTotalBudget * 1_000))."
            )
            return nil
        }

        guard let metadata else {
            let elapsedMilliseconds = max(0, Int(Date().timeIntervalSince(startedAt) * 1_000))
            SteamDiagnosticLog.shared.append(
                "Workshop RequiredItems: all sources unavailable PublishedFileID=\(publishedFileID), elapsedMs=\(elapsedMilliseconds)."
            )
            return nil
        }

        let elapsedMilliseconds = max(0, Int(Date().timeIntervalSince(startedAt) * 1_000))
        guard let requiredItems = metadata.requiredItems else {
            SteamDiagnosticLog.shared.append(
                "Workshop RequiredItems: HTML loaded but RequiredItems block unavailable PublishedFileID=\(publishedFileID), elapsedMs=\(elapsedMilliseconds)."
            )
            return nil
        }
        SteamDiagnosticLog.shared.append(
            "Workshop RequiredItems: verified source=steamCommunityHTML, PublishedFileID=\(publishedFileID), count=\(requiredItems.count), elapsedMs=\(elapsedMilliseconds)."
        )
        return requiredItems
    }

    private func withLookupTimeout<T: Sendable>(
        seconds: TimeInterval,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let boundedSeconds = min(max(seconds, 0.1), 60)
        let timeoutNanoseconds = UInt64((boundedSeconds * 1_000_000_000).rounded(.up))
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                try await Task.sleep(nanoseconds: timeoutNanoseconds)
                throw SteamWorkshopClientError.networkTimeout
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else {
                throw SteamWorkshopClientError.networkTimeout
            }
            return result
        }
    }

    private func fetchWorkshopPageMetadata(
        publishedFileID: String,
        timeoutInterval: TimeInterval = 25,
        retryDelays: [UInt64] = [2]
    ) async -> SteamWorkshopPageMetadata? {
        var components = URLComponents(string: "https://steamcommunity.com/sharedfiles/filedetails/")!
        components.queryItems = [
            URLQueryItem(name: "id", value: publishedFileID),
            URLQueryItem(name: "l", value: "schinese")
        ]
        guard let url = components.url else { return nil }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = timeoutInterval
        request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue("Mozilla/5.0 (iPad; CPU OS 18_0 like Mac OS X) AppleWebKit/605.1.15 Version/18.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await responseWithRetry(request, maximumBytes: 5 * 1024 * 1024, retryDelays: retryDelays)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  let html = String(data: data, encoding: .utf8) else {
                SteamDiagnosticLog.shared.append("Workshop item page: no usable HTML for PublishedFileID=\(publishedFileID).")
                return nil
            }

            let description = SteamWorkshopBrowseParser.localizedPageDescription(from: html)
            let requiredItems = SteamWorkshopBrowseParser.resolvedRequiredWorkshopItems(
                from: html,
                excludingPublishedFileID: publishedFileID
            )
            let requirementCount = requiredItems.map { String($0.count) } ?? "unavailable"
            let descriptionCharacters = description?.count ?? 0
            let containsHan = description?.range(of: #"\p{Han}"#, options: .regularExpression) != nil
            SteamDiagnosticLog.shared.append(
                "Workshop item page: PublishedFileID=\(publishedFileID), responseBytes=\(data.count), descriptionCharacters=\(descriptionCharacters), containsHan=\(containsHan), requiredItems=\(requirementCount)."
            )
            return SteamWorkshopPageMetadata(
                localizedDescription: description,
                requiredItems: requiredItems
            )
        } catch {
            SteamDiagnosticLog.shared.append("Workshop item page: request failed for PublishedFileID=\(publishedFileID), error=\(SteamDiagnosticLog.describe(error)).")
            return nil
        }
    }

    private func stringValue(_ value: Any?) -> String? {
        if let string = value as? String {
            return string
        }
        if let number = value as? NSNumber {
            return number.stringValue
        }
        return nil
    }

    private func integerValue(_ value: Any?) -> Int? {
        guard let rawValue = stringValue(value) else { return nil }
        return Int(rawValue)
    }

    private func uint32Value(_ value: Any?) -> UInt32? {
        guard let rawValue = stringValue(value), let parsed = UInt32(rawValue), parsed > 0 else { return nil }
        return parsed
    }

    private func int64Value(_ value: Any?) -> Int64? {
        guard let rawValue = stringValue(value) else { return nil }
        return Int64(rawValue)
    }
}

enum SteamWorkshopClientError: LocalizedError {
    case invalidIdentifier
    case invalidRequest
    case invalidResponse
    case httpStatus(Int)
    case responseTooLarge(Int)
    case itemUnavailable(Int)
    case itemNotPublic
    case networkTimeout
    case networkUnavailable

    var errorDescription: String? {
        switch self {
        case .invalidIdentifier:
            return "AppID 或 PublishedFileID 不是有效的数字。"
        case .invalidRequest:
            return "无法生成 Steam API 请求。"
        case .invalidResponse:
            return "Steam 返回的数据格式不符合预期。"
        case .httpStatus(let code):
            return "Steam API 返回 HTTP 状态码：\(code)。"
        case .responseTooLarge(let size):
            return "Steam 创意工坊详情响应超过大小限制（至少 \(size) 字节）。"
        case .itemUnavailable(let code):
            return "Steam 未返回可用的创意工坊条目（result=\(code)）。条目可能不存在或暂时无法访问。"
        case .itemNotPublic:
            return "该条目不是已确认的公开且未封禁内容，已停止下载。"
        case .networkTimeout:
            return "Steam 服务请求超时。请求已按当前功能配置的超时与重试策略结束；如果正在检查前置项目，这表示暂时无法核实，不能视为没有前置。请检查当前网络后重试。"
        case .networkUnavailable:
            return "当前网络暂时无法连接 Steam 服务。请检查当前网络连接后重试；应用不会通过第三方凭证服务中转。"
        }
    }
}


enum SteamWorkshopBrowseParser {
    static func parse(_ html: String, appID: String, fallbackPage: Int) -> SteamWorkshopBrowsePage {
        if let ssr = parseSSR(html, appID: appID, fallbackPage: fallbackPage) {
            return ssr
        }
        let blockPattern = #"<div\b[^>]*class="workshopItem"[^>]*>(.*?<div class="workshopItemAuthorName ellipsis">.*?</div>.*?)</div>"#
        let headerPattern = #"<a\b[^>]*href="[^"]*?id=(\d+)[^"]*"[^>]*class="ugc"[^>]*data-appid="(\d+)"[^>]*data-publishedfileid="\d+"[^>]*>"#
        let blocks = matches(blockPattern, in: html)
        let items: [SteamWorkshopBrowseItem] = uniqueInResponseOrder(blocks.compactMap { block in
            guard let header = firstMatch(headerPattern, in: block), header.count >= 3 else { return nil }
            let id = header[1]
            let itemAppID = header[2]
            guard itemAppID == appID else { return nil }
            let title = firstCapture(#"class="workshopItemTitle ellipsis">(.*?)</div>"#, in: block).map(decodeHTML) ?? "Workshop \(id)"
            let author = firstCapture(#"class="workshopItemAuthorName ellipsis">.*?<a\b[^>]*>(.*?)</a>"#, in: block).map(decodeHTML) ?? ""
            let image = firstCapture(#"class="workshopItemPreviewImage[^"]*"\s+src="([^"]+)""#, in: block)
            return SteamWorkshopBrowseItem(
                appID: itemAppID,
                publishedFileID: id,
                title: title,
                authorName: author,
                previewURL: image.flatMap(URL.init(string:)),
                description: "",
                tags: []
            )
        })
        let next = html.contains("&p=\(fallbackPage + 1)") && html.contains("class='pagebtn'")
        return SteamWorkshopBrowsePage(items: items, page: fallbackPage, hasNextPage: next)
    }

    private static func parseSSR(_ html: String, appID: String, fallbackPage: Int) -> SteamWorkshopBrowsePage? {
        let scriptPattern = #"<script\b[^>]*id="valve-ssr-data"[^>]*>(.*?)</script>"#
        guard let raw = firstCapture(scriptPattern, in: html),
              let data = raw.data(using: .utf8),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let context = root["renderContext"] as? [String: Any],
              let queryData = context["queryData"] as? String,
              let queryBytes = queryData.data(using: .utf8),
              let queryRoot = (try? JSONSerialization.jsonObject(with: queryBytes)) as? [String: Any],
              let queries = queryRoot["queries"] as? [Any] else {
            return nil
        }
        var creatorNames: [String: String] = [:]
        for entry in queries {
            guard let object = entry as? [String: Any],
                  let key = object["queryKey"] as? [Any],
                  key.first as? String == "PlayerLinkDetails",
                  key.count > 1,
                  let steamID = key[1] as? String,
                  let state = object["state"] as? [String: Any],
                  let stateData = state["data"] as? [String: Any],
                  let publicData = stateData["public_data"] as? [String: Any],
                  let name = publicData["persona_name"] as? String,
                  !name.isEmpty else { continue }
            creatorNames[steamID] = name
        }
        guard let browseData = queries.compactMap({ entry -> [String: Any]? in
            guard let object = entry as? [String: Any],
                  let state = object["state"] as? [String: Any],
                  let data = state["data"] as? [String: Any],
                  data["current_page"] != nil,
                  data["total_pages"] != nil,
                  data["results"] is [Any] else { return nil }
            return data
        }).first,
        let results = browseData["results"] as? [Any] else { return nil }
        let currentPage = (browseData["current_page"] as? Int) ?? fallbackPage
        let totalPages = (browseData["total_pages"] as? Int) ?? currentPage
        let items = uniqueInResponseOrder(results.compactMap { entry -> SteamWorkshopBrowseItem? in
            guard let item = entry as? [String: Any],
                  let id = string(item["publishedfileid"]),
                  UInt64(id) != nil,
                  let itemAppID = string(item["consumer_appid"]),
                  UInt32(itemAppID) != nil,
                  itemAppID == appID else { return nil }
            let creator = string(item["creator"]) ?? ""
            let preview = string(item["preview_url"])
            let metrics = SteamWorkshopBrowseMetrics(
                lifetimeSubscriptions: int64Value(item["lifetime_subscriptions"]),
                lifetimeFavorited: int64Value(item["lifetime_favorited"]),
                views: int64Value(item["views"])
            )
            let hasMetrics = metrics.lifetimeSubscriptions != nil
                || metrics.lifetimeFavorited != nil
                || metrics.views != nil
            return SteamWorkshopBrowseItem(
                appID: itemAppID,
                publishedFileID: id,
                title: string(item["title"]) ?? "Workshop \(id)",
                authorName: creatorNames[creator] ?? "",
                previewURL: preview.flatMap(URL.init(string:)),
                description: string(item["short_description"]) ?? "",
                tags: tagNames(item["tags"]),
                metrics: hasMetrics ? metrics : nil
            )
        })
        return SteamWorkshopBrowsePage(items: items, page: currentPage, hasNextPage: currentPage < totalPages)
    }

    private static func tagNames(_ value: Any?) -> [String] {
        guard let values = value as? [Any] else { return [] }
        return values.compactMap { entry in
            if let name = entry as? String {
                return name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : name
            }
            guard let object = entry as? [String: Any] else { return nil }
            for key in ["display_name", "tag", "name", "tag_name"] {
                if let name = object[key] as? String,
                   !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return name
                }
            }
            return nil
        }
    }

    static func localizedDescription(
        apiDescription: String,
        browseDescription: String?,
        localizedPageDescription: String? = nil
    ) -> String {
        let pageText = plainTextDescription(localizedPageDescription ?? "")
        let apiText = plainTextDescription(apiDescription)
        let browseText = plainTextDescription(browseDescription ?? "")
        let candidates = [pageText, apiText, browseText].filter { !$0.isEmpty }

        // Prefer a real Chinese description when Steam provides one. The item
        // page can contain the full description; browse SSR usually has only
        // short_description.
        if let chineseText = candidates.first(where: {
            $0.range(of: #"\p{Han}"#, options: .regularExpression) != nil
        }) {
            return chineseText
        }

        // If Steam has no Chinese translation, keep the fullest original text.
        return pageText.isEmpty ? (apiText.isEmpty ? browseText : apiText) : pageText
    }

    /// Parses only the Steam page's explicit RequiredItems block.
    /// nil means no verifiable block was available; [] means the block was present
    /// but exposed no valid Workshop item IDs.
    static func isRecognizableWorkshopItemPage(_ html: String) -> Bool {
        guard html.utf8.count <= 5 * 1024 * 1024 else { return false }
        let titlePattern = #"(?is)<(?:div|h1|h2)\b[^>]*class\s*=\s*["'][^"']*\bworkshopItemTitle\b[^"']*["'][^>]*>"#
        return firstMatch(titlePattern, in: html) != nil
            || html.range(of: #"(?is)\bg_rgDetailsData\b"#, options: .regularExpression) != nil
    }

    /// A recognized item page without a RequiredItems block has no declared dependencies.
    /// If the block exists but is malformed/oversized, keep the result unknown.
    static func resolvedRequiredWorkshopItems(
        from html: String,
        excludingPublishedFileID: String? = nil
    ) -> [SteamWorkshopRequiredItem]? {
        guard html.utf8.count <= 2 * 1024 * 1024 else { return nil }
        if containsRequiredItemsContainer(html) {
            return requiredWorkshopItems(
                from: html,
                excludingPublishedFileID: excludingPublishedFileID
            )
        }
        return isRecognizableWorkshopItemPage(html) ? [] : nil
    }

    private static func containsRequiredItemsContainer(_ html: String) -> Bool {
        let pattern = #"(?is)<div\b(?=[^>]*(?:\bid\s*=\s*["']RequiredItems["']|\bclass\s*=\s*["'][^"']*(?:\bRequiredItems\b|\brequiredItemsContainer\b)[^"']*["']))[^>]*>"#
        return firstMatch(pattern, in: html) != nil
    }

    static func requiredWorkshopItems(
        from html: String,
        excludingPublishedFileID: String? = nil
    ) -> [SteamWorkshopRequiredItem]? {
        guard html.utf8.count <= 2 * 1024 * 1024 else { return nil }

        let openingPattern = #"(?is)<div\b(?=[^>]*(?:\bid\s*=\s*["']RequiredItems["']|\bclass\s*=\s*["'][^"']*(?:\bRequiredItems\b|\brequiredItemsContainer\b)[^"']*["']))[^>]*>"#
        guard let openingRegex = try? NSRegularExpression(pattern: openingPattern),
              let opening = openingRegex.firstMatch(
                in: html,
                range: NSRange(html.startIndex..., in: html)
              ),
              let openingRange = Range(opening.range, in: html),
              let divRegex = try? NSRegularExpression(pattern: #"(?is)</?div\b[^>]*>"#) else {
            return nil
        }

        let searchRange = NSRange(openingRange.upperBound..<html.endIndex, in: html)
        let tags = divRegex.matches(in: html, range: searchRange)
        var depth = 1
        var contentEnd: String.Index?
        for tag in tags {
            guard let tagRange = Range(tag.range, in: html) else { continue }
            let token = String(html[tagRange]).lowercased()
            if token.hasPrefix("</div") {
                depth -= 1
                if depth == 0 {
                    contentEnd = tagRange.lowerBound
                    break
                }
            } else {
                depth += 1
            }
        }
        guard let contentEnd else { return nil }

        let section = String(html[openingRange.upperBound..<contentEnd])
        guard section.utf8.count <= 64 * 1024 else { return nil }

        let anchorPattern = #"(?is)<a\b([^>]*)>(.*?)</a\s*>"#
        let requiredItemPattern = #"(?is)<div\b(?=[^>]*\bclass\s*=\s*["'][^"']*\brequiredItem\b)[^>]*>(.*?)</div\s*>"#
        guard let anchorRegex = try? NSRegularExpression(pattern: anchorPattern),
              let requiredItemRegex = try? NSRegularExpression(pattern: requiredItemPattern) else {
            return nil
        }

        let baseURL = URL(string: "https://steamcommunity.com")!
        let anchors = anchorRegex.matches(
            in: section,
            range: NSRange(section.startIndex..., in: section)
        )
        var seen = Set<String>()
        var result: [SteamWorkshopRequiredItem] = []

        for anchor in anchors.prefix(1000) {
            guard anchor.numberOfRanges >= 3,
                  let attributesRange = Range(anchor.range(at: 1), in: section),
                  let bodyRange = Range(anchor.range(at: 2), in: section) else {
                continue
            }

            let anchorAttributes = String(section[attributesRange])
            guard let href = firstCapture(
                #"(?is)\bhref\s*=\s*["']([^"']+)["']"#,
                in: anchorAttributes
            ) else {
                continue
            }
            let decodedHref = decodeHTML(href)
            guard let url = URL(string: decodedHref, relativeTo: baseURL)?.absoluteURL,
                  url.scheme?.lowercased() == "https",
                  let host = url.host?.lowercased(),
                  host == "steamcommunity.com" || host == "www.steamcommunity.com",
                  ["sharedfiles/filedetails", "workshop/filedetails"].contains(
                    url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                  ),
                  let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let rawID = components.queryItems?.first(where: { $0.name == "id" })?.value,
                  let numericID = UInt64(rawID),
                  numericID > 0 else {
                continue
            }

            let publishedFileID = String(numericID)
            if let excludingPublishedFileID,
               UInt64(excludingPublishedFileID) == numericID {
                continue
            }

            let anchorBody = String(section[bodyRange])
            let itemMatch = requiredItemRegex.firstMatch(
                in: anchorBody,
                range: NSRange(anchorBody.startIndex..., in: anchorBody)
            )
            // Steam marks the surrounding container as RequiredItems or
            // requiredItemsContainer. Every valid Workshop link within that
            // container is a declared dependency; anchor class names vary by page.
            let itemTitleHTML: String
            if let itemMatch,
               let titleRange = Range(itemMatch.range(at: 1), in: anchorBody) {
                itemTitleHTML = String(anchorBody[titleRange])
            } else {
                itemTitleHTML = anchorBody
            }

            let title = plainTextDescription(itemTitleHTML)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard seen.insert(publishedFileID).inserted else { continue }

            result.append(
                SteamWorkshopRequiredItem(
                    publishedFileID: publishedFileID,
                    title: title.isEmpty ? "Workshop \(publishedFileID)" : title
                )
            )
            if result.count >= 100 { break }
        }
        return result
    }

    static func localizedPageDescription(from html: String) -> String? {
        let openingPattern = #"(?is)<div\b(?=[^>]*\bclass\s*=\s*["'][^"']*\bworkshopItemDescription\b)[^>]*>"#
        guard let openingRegex = try? NSRegularExpression(pattern: openingPattern),
              let opening = openingRegex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let openingRange = Range(opening.range, in: html) else {
            return nil
        }

        guard let divRegex = try? NSRegularExpression(pattern: #"(?is)</?div\b[^>]*>"#) else { return nil }
        let searchRange = NSRange(openingRange.upperBound..<html.endIndex, in: html)
        let tags = divRegex.matches(in: html, range: searchRange)
        var depth = 1
        var contentEnd: String.Index?
        for tag in tags {
            guard let tagRange = Range(tag.range, in: html) else { continue }
            let token = String(html[tagRange]).lowercased()
            if token.hasPrefix("</div") {
                depth -= 1
                if depth == 0 {
                    contentEnd = tagRange.lowerBound
                    break
                }
            } else {
                depth += 1
            }
        }
        guard let contentEnd else { return nil }
        let raw = String(html[openingRange.upperBound..<contentEnd])
        let cleaned = plainTextDescription(raw)
        return cleaned.isEmpty ? nil : cleaned
    }

    static func plainTextDescription(_ source: String) -> String {
        // Steam descriptions may mix BBCode, HTML, and full-width bracket variants.
        var formatted = source
            .replacingOccurrences(of: "［", with: "[")
            .replacingOccurrences(of: "］", with: "]")

        // Preserve the useful content of common BBCode blocks before removing
        // formatting markers. This view is deliberately text-only: remote images
        // and links are not loaded or made tappable from untrusted descriptions.
        formatted = formatted.replacingOccurrences(
            of: #"(?i)\[/?hr\]"#,
            with: "\n────────────\n",
            options: .regularExpression
        )
        formatted = formatted.replacingOccurrences(
            of: #"(?i)\[/?h[1-6]\]"#,
            with: "\n",
            options: .regularExpression
        )
        formatted = formatted.replacingOccurrences(
            of: #"(?i)\[/?(?:p|div|quote|list)\]"#,
            with: "\n",
            options: .regularExpression
        )
        formatted = formatted.replacingOccurrences(
            of: #"(?i)\[\*\]"#,
            with: "\n• ",
            options: .regularExpression
        )
        formatted = formatted.replacingOccurrences(
            of: #"(?i)\[/?(?:b|i|u|s|strike|spoiler|code)\]"#,
            with: "",
            options: .regularExpression
        )
        formatted = formatted.replacingOccurrences(
            of: #"(?i)\[/?br\]"#,
            with: "\n",
            options: .regularExpression
        )

        if let urlRegex = try? NSRegularExpression(
            pattern: #"(?is)\[url(?:=([^\]]+))?\](.*?)\[/url\]"#
        ) {
            let matches = urlRegex.matches(in: formatted, range: NSRange(formatted.startIndex..., in: formatted))
            for match in matches.reversed() {
                guard let fullRange = Range(match.range, in: formatted) else { continue }
                let target = match.range(at: 1).location != NSNotFound
                    ? Range(match.range(at: 1), in: formatted).map { String(formatted[$0]).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
                    : ""
                let label = Range(match.range(at: 2), in: formatted)
                    .map { String(formatted[$0]).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
                let readable: String
                if label.isEmpty {
                    readable = target
                } else if target.isEmpty || label == target {
                    readable = label
                } else {
                    readable = "\(label)（\(target)）"
                }
                formatted.replaceSubrange(fullRange, with: readable)
            }
        }

        if let imageRegex = try? NSRegularExpression(pattern: #"(?is)\[img\](.*?)\[/img\]"#) {
            let matches = imageRegex.matches(in: formatted, range: NSRange(formatted.startIndex..., in: formatted))
            for match in matches.reversed() {
                guard let fullRange = Range(match.range, in: formatted) else { continue }
                let target = Range(match.range(at: 1), in: formatted)
                    .map { String(formatted[$0]).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
                formatted.replaceSubrange(fullRange, with: target.isEmpty ? "（图片）" : "图片：\(target)")
            }
        }

        // Drop remaining BBCode markers, including unsupported or malformed tags.
        formatted = formatted.replacingOccurrences(
            of: #"(?i)\[/?[a-z][a-z0-9]*(?:=[^\]]*)?\]"#,
            with: "",
            options: .regularExpression
        )
        // Tolerate a commonly malformed horizontal-rule closing fragment.
        formatted = formatted.replacingOccurrences(
            of: #"(?i)(?:\bl/hr\]|(?<![a-z])/?hr\])"#,
            with: "────────────",
            options: .regularExpression
        )

        formatted = formatted.replacingOccurrences(
            of: #"(?i)<\s*br\s*/?\s*>"#,
            with: "\n",
            options: .regularExpression
        )
        formatted = formatted.replacingOccurrences(
            of: #"(?i)</\s*(p|div|li|h[1-6]|blockquote|tr)\s*>"#,
            with: "\n",
            options: .regularExpression
        )
        formatted = formatted.replacingOccurrences(
            of: #"(?i)<\s*li\b[^>]*>"#,
            with: "• ",
            options: .regularExpression
        )
        let decoded = decodeHTML(formatted)
        let lines = decoded
            .components(separatedBy: .newlines)
            .map { line in
                line.replacingOccurrences(
                    of: #"\s+"#,
                    with: " ",
                    options: .regularExpression
                ).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .filter { !$0.isEmpty }
        return lines.joined(separator: "\n\n")
    }

    private static func uniqueInResponseOrder(_ items: [SteamWorkshopBrowseItem]) -> [SteamWorkshopBrowseItem] {
        var seen = Set<String>()
        return items.filter { seen.insert($0.publishedFileID).inserted }
    }

    private static func string(_ value: Any?) -> String? {
        if let value = value as? String { return value }
        if let value = value as? NSNumber { return value.stringValue }
        return nil
    }

    private static func int64Value(_ value: Any?) -> Int64? {
        guard let raw = string(value), let parsed = Int64(raw), parsed >= 0 else { return nil }
        return parsed
    }

    private static func matches(_ pattern: String, in value: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators, .caseInsensitive]) else { return [] }
        let range = NSRange(value.startIndex..., in: value)
        return regex.matches(in: value, range: range).compactMap { match in
            guard let range = Range(match.range, in: value) else { return nil }
            return String(value[range])
        }
    }

    private static func firstMatch(_ pattern: String, in value: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators, .caseInsensitive]),
              let match = regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) else { return nil }
        return (0..<match.numberOfRanges).map { index in
            guard let range = Range(match.range(at: index), in: value) else { return "" }
            return String(value[range])
        }
    }

    private static func firstCapture(_ pattern: String, in value: String) -> String? {
        guard let match = firstMatch(pattern, in: value), match.count > 1 else { return nil }
        return match[1]
    }

    private static func decodeHTML(_ value: String) -> String {
        let noTags = value.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
        var decoded = noTags
        for (entity, replacement) in [("&nbsp;", " "), ("&amp;", "&"), ("&quot;", "\""), ("&#39;", "'"), ("&lt;", "<"), ("&gt;", ">")] {
            decoded = decoded.replacingOccurrences(of: entity, with: replacement)
        }
        if let regex = try? NSRegularExpression(pattern: #"&#(x[0-9A-Fa-f]+|\d+);"#) {
            let matches = regex.matches(in: decoded, range: NSRange(decoded.startIndex..., in: decoded))
            for match in matches.reversed() {
                guard match.numberOfRanges > 1,
                      let tokenRange = Range(match.range(at: 1), in: decoded),
                      let fullRange = Range(match.range, in: decoded) else { continue }
                let token = String(decoded[tokenRange])
                let value = token.hasPrefix("x")
                    ? Int(token.dropFirst(), radix: 16)
                    : Int(token)
                if let value, let scalar = UnicodeScalar(value) {
                    decoded.replaceSubrange(fullRange, with: String(scalar))
                }
            }
        }
        return decoded.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

