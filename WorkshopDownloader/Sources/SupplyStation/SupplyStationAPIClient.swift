import Foundation

enum SupplyStationAPIError: LocalizedError {
    case invalidRequest
    case invalidResponse
    case invalidDescriptorResponse(path: String, reason: String)
    case httpStatus(Int)
    case responseTooLarge(Int)

    var errorDescription: String? {
        switch self {
        case .invalidRequest:
            return "无法生成有效的尖塔补给站请求。"
        case .invalidResponse:
            return "尖塔补给站返回的数据格式无效。"
        case .invalidDescriptorResponse(let path, let reason):
            return "尖塔补给站下载描述符字段解析失败：\(path)（\(reason)）。"
        case .httpStatus(let status):
            return "尖塔补给站返回 HTTP 状态码：\(status)。"
        case .responseTooLarge(let size):
            return "尖塔补给站响应超过大小限制：\(size) bytes。"
        }
    }
}

/// Minimal HTTP client for the APK-verified descriptor and CDN-token routes.
/// Authorization values are decoded into in-memory models only and are never logged or persisted.
struct SupplyStationAPIClient {
    static let serviceBaseURL = URL(string: "https://workshop.apricityx.top")!
    private let session: URLSession
    private let baseURL: URL
    private let maximumJSONBytes: Int

    init(
        session: URLSession = .shared,
        baseURL: URL = serviceBaseURL,
        maximumJSONBytes: Int = 2 * 1024 * 1024
    ) {
        self.session = session
        self.baseURL = baseURL
        self.maximumJSONBytes = max(1, maximumJSONBytes)
    }

    static func descriptorURL(
        appID: UInt32,
        publishedFileID: String,
        gameBranch: String?,
        selectedManifestID: UInt64?,
        baseURL: URL = serviceBaseURL
    ) throws -> URL {
        guard appID > 0,
              SupplyStationDescriptor.isPositiveDecimal(publishedFileID),
              isValidBaseURL(baseURL) else {
            throw SupplyStationAPIError.invalidRequest
        }

        var queryItems = [
            URLQueryItem(name: "appId", value: String(appID)),
            URLQueryItem(name: "publishedFileId", value: publishedFileID),
            URLQueryItem(name: "refresh", value: "true")
        ]
        if let gameBranch {
            let normalized = gameBranch.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !normalized.isEmpty,
                  normalized.utf8.count <= 128,
                  !normalized.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                throw SupplyStationAPIError.invalidRequest
            }
            if normalized != "supply-station-default" {
                queryItems.append(URLQueryItem(name: "gameBranch", value: normalized))
            }
        }
        if let selectedManifestID {
            guard selectedManifestID > 0 else {
                throw SupplyStationAPIError.invalidRequest
            }
            queryItems.append(
                URLQueryItem(name: "versionId", value: "manifest:\(selectedManifestID)")
            )
        }
        return try makeURL(
            baseURL: baseURL,
            path: "/api/downloads/browser/descriptor",
            queryItems: queryItems
        )
    }

    static func cdnTokenURL(
        endpointOrigin: String,
        refresh: Bool = false,
        baseURL: URL = serviceBaseURL
    ) throws -> URL {
        guard isValidBaseURL(baseURL),
              let endpoint = URLComponents(string: endpointOrigin),
              endpoint.scheme?.lowercased() == "https",
              let rawHost = endpoint.host,
              !rawHost.isEmpty,
              endpoint.port == nil || endpoint.port == 443,
              endpoint.user == nil,
              endpoint.password == nil,
              endpoint.percentEncodedPath.isEmpty || endpoint.percentEncodedPath == "/",
              endpoint.query == nil,
              endpoint.fragment == nil else {
            throw SupplyStationAPIError.invalidRequest
        }
        var queryItems = [URLQueryItem(name: "host", value: rawHost.lowercased())]
        if refresh {
            queryItems.append(URLQueryItem(name: "refresh", value: "true"))
        }
        return try makeURL(
            baseURL: baseURL,
            path: "/api/downloads/browser/cdn/token",
            queryItems: queryItems
        )
    }

    func fetchDescriptor(
        appID: UInt32,
        publishedFileID: String,
        gameBranch: String? = nil,
        selectedManifestID: UInt64? = nil,
        now: Date = Date()
    ) async throws -> ValidatedSupplyStationDescriptor {
        let url = try Self.descriptorURL(
            appID: appID,
            publishedFileID: publishedFileID,
            gameBranch: gameBranch,
            selectedManifestID: selectedManifestID,
            baseURL: baseURL
        )
        let data = try await fetchJSON(from: url)
        let descriptor: SupplyStationDescriptor
        do {
            descriptor = try JSONDecoder().decode(SupplyStationDescriptor.self, from: data)
        } catch {
            throw Self.descriptorDecodingError(error)
        }
        return try descriptor.validated(
            for: appID,
            publishedFileID: publishedFileID,
            now: now
        )
    }

    func fetchCDNToken(
        for endpoint: ValidatedSupplyStationEndpoint,
        refresh: Bool = false,
        now: Date = Date()
    ) async throws -> ValidatedSupplyStationToken {
        let url = try Self.cdnTokenURL(
            endpointOrigin: endpoint.origin,
            refresh: refresh,
            baseURL: baseURL
        )
        let data = try await fetchJSON(from: url)
        let token: SupplyStationToken
        do {
            token = try JSONDecoder().decode(SupplyStationToken.self, from: data)
        } catch {
            throw SupplyStationAPIError.invalidResponse
        }
        return try token.validated(for: endpoint, now: now)
    }

    private static func descriptorDecodingError(_ error: Error) -> SupplyStationAPIError {
        func path(_ codingPath: [CodingKey]) -> String {
            codingPath.map(\.stringValue).joined(separator: ".")
        }
        switch error {
        case DecodingError.keyNotFound(let key, let context):
            let location = (context.codingPath + [key]).map(\.stringValue).joined(separator: ".")
            return .invalidDescriptorResponse(path: location, reason: "missing_key")
        case DecodingError.typeMismatch(let type, let context):
            return .invalidDescriptorResponse(path: path(context.codingPath), reason: "type_mismatch_\(String(describing: type))")
        case DecodingError.valueNotFound(let type, let context):
            return .invalidDescriptorResponse(path: path(context.codingPath), reason: "value_missing_\(String(describing: type))")
        case DecodingError.dataCorrupted(let context):
            return .invalidDescriptorResponse(path: path(context.codingPath), reason: "data_corrupted")
        default:
            return .invalidDescriptorResponse(path: "unknown", reason: "decode_failed")
        }
    }

    private func fetchJSON(from url: URL) async throws -> Data {
        var request = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 20
        )
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await SteamContentDirectoryClient.boundedResponse(
            for: request,
            using: session,
            maximumBytes: maximumJSONBytes,
            tooLarge: SupplyStationAPIError.responseTooLarge
        )
        guard let http = response as? HTTPURLResponse else {
            throw SupplyStationAPIError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw SupplyStationAPIError.httpStatus(http.statusCode)
        }
        return data
    }

    private static func isValidBaseURL(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return false
        }
        return components.scheme?.lowercased() == "https"
            && components.host?.lowercased() == "workshop.apricityx.top"
            && components.user == nil
            && components.password == nil
            && (components.port == nil || components.port == 443)
            && (components.percentEncodedPath.isEmpty || components.percentEncodedPath == "/")
            && components.query == nil
            && components.fragment == nil
    }

    private static func makeURL(
        baseURL: URL,
        path: String,
        queryItems: [URLQueryItem]
    ) throws -> URL {
        guard isValidBaseURL(baseURL),
              var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw SupplyStationAPIError.invalidRequest
        }
        components.path = path
        components.queryItems = queryItems
        guard let url = components.url else {
            throw SupplyStationAPIError.invalidRequest
        }
        return url
    }
}


/// Sort values observed in Cat Station's APK service mapper.
/// Do not substitute UI aliases such as "most-subscribed" here.
enum SupplyStationCatalogSort: String, CaseIterable {
    case recent
    case updated
    case subscriptions
    case popular
}

struct SupplyStationCatalogItem: Equatable, Identifiable {
    var id: String { publishedFileID }

    let appID: UInt32?
    let publishedFileID: String
    let title: String
    let description: String
    let creatorSteamID: String?
    let previewURL: URL?
    let imageURLs: [URL]
    /// Display-only fallback from Steam when the Supply Station API has no image.
    var steamPreviewURL: URL? = nil
    /// All known preview candidates in provider order. If one host is unreachable,
    /// the UI can try the next image URL without changing the item's metadata source.
    var previewURLs: [URL] {
        var candidates: [URL] = []
        if let previewURL { candidates.append(previewURL) }
        candidates.append(contentsOf: imageURLs)
        if let steamPreviewURL { candidates.append(steamPreviewURL) }
        var seen = Set<URL>()
        return candidates.filter { seen.insert($0).inserted }
    }

    var displayPreviewURL: URL? {
        previewURLs.first
    }
    let workshopURL: URL?
    let fileName: String?
    let fileSizeBytes: Int64?
    let createdAt: String?
    let updatedAt: String?
    let contentVersion: String?
    let hasAuthorSnapshots: Bool?
    let availability: String?
    let availabilityMessage: String?
    let tags: [String]
    let lifetimeSubscriptions: Int64?
    let subscriptions: Int64?
    let views: Int64?
}


extension SupplyStationCatalogItem {
    /// Carry display-only Steam preview URLs across catalog refreshes for the same item.
    /// Supply Station remains the metadata and download source.
    static func preservingSteamPreviewURLs(
        in refreshedItems: [SupplyStationCatalogItem],
        from previousItems: [SupplyStationCatalogItem]
    ) -> [SupplyStationCatalogItem] {
        var previousPreviews: [String: URL] = [:]
        for item in previousItems {
            if let previewURL = item.steamPreviewURL {
                previousPreviews[item.publishedFileID] = previewURL
            }
        }

        return refreshedItems.map { item in
            guard item.steamPreviewURL == nil,
                  let previousURL = previousPreviews[item.publishedFileID] else {
                return item
            }
            var preserved = item
            preserved.steamPreviewURL = previousURL
            return preserved
        }
    }

    /// Only items without a cached display-only Steam preview need another lookup.
    static func steamPreviewFallbackIDs(for items: [SupplyStationCatalogItem]) -> [String] {
        items
            .filter { $0.steamPreviewURL == nil }
            .map(\.publishedFileID)
    }
}

struct SupplyStationCatalogPage: Equatable {
    let items: [SupplyStationCatalogItem]
    let page: Int?
    let pageSize: Int?
    let totalCount: Int64?
    let totalPages: Int?
    let hasNextPage: Bool

    static func parse(_ data: Data, expectedAppID: UInt32? = nil) throws -> SupplyStationCatalogPage {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawItems = root["items"] as? [Any] else {
            throw SupplyStationAPIError.invalidResponse
        }

        let items = rawItems.compactMap { raw -> SupplyStationCatalogItem? in
            guard let object = raw as? [String: Any] else { return nil }
            return SupplyStationCatalogItem.parse(object, expectedAppID: expectedAppID)
        }
        let page = integerValue(root["page"])
        let pageSize = integerValue(root["pageSize"])
        let totalPages = integerValue(root["totalPages"])
        let totalCount = int64Value(root["total"]) ?? int64Value(root["totalCount"])
        let explicitHasNext = boolValue(root["hasNextPage"])
        let derivedHasNext: Bool
        if let page, let totalPages {
            derivedHasNext = page < totalPages
        } else if let page, let pageSize, let totalCount {
            derivedHasNext = Int64(page) * Int64(pageSize) < totalCount
        } else {
            derivedHasNext = false
        }

        return SupplyStationCatalogPage(
            items: items,
            page: page,
            pageSize: pageSize,
            totalCount: totalCount,
            totalPages: totalPages,
            hasNextPage: explicitHasNext ?? derivedHasNext
        )
    }

    private static func integerValue(_ value: Any?) -> Int? {
        guard let text = stringValue(value) else { return nil }
        return Int(text)
    }

    private static func int64Value(_ value: Any?) -> Int64? {
        guard let text = stringValue(value) else { return nil }
        return Int64(text)
    }

    private static func boolValue(_ value: Any?) -> Bool? {
        if let value = value as? Bool { return value }
        guard let text = stringValue(value)?.lowercased() else { return nil }
        switch text {
        case "true", "1": return true
        case "false", "0": return false
        default: return nil
        }
    }

    private static func stringValue(_ value: Any?) -> String? {
        if let value = value as? String { return value }
        if value is NSNull { return nil }
        if let value = value as? NSNumber { return value.stringValue }
        return nil
    }
}

extension SupplyStationCatalogItem {
    static func parse(
        _ object: [String: Any],
        expectedAppID: UInt32? = nil
    ) -> SupplyStationCatalogItem? {
        guard let rawID = stringValue(object["publishedFileId"]),
              SupplyStationDescriptor.isPositiveDecimal(rawID),
              let numericID = UInt64(rawID) else {
            return nil
        }
        let parsedAppID = uint32Value(object["appId"])
        if let expectedAppID {
            guard parsedAppID == expectedAppID else { return nil }
        }
        let imageURLs = (object["imageUrls"] as? [Any] ?? [])
            .compactMap { stringValue($0) }
            .compactMap(safeHTTPSURL)
        return SupplyStationCatalogItem(
            appID: parsedAppID,
            publishedFileID: String(numericID),
            title: stringValue(object["title"]) ?? "Workshop \(numericID)",
            description: stringValue(object["description"]) ?? "",
            creatorSteamID: stringValue(object["creatorSteamId"]),
            previewURL: stringValue(object["previewUrl"]).flatMap(safeHTTPSURL),
            imageURLs: imageURLs,
            workshopURL: stringValue(object["workshopUrl"]).flatMap(safeHTTPURL),
            fileName: stringValue(object["fileName"]),
            fileSizeBytes: int64Value(object["fileSizeBytes"]).flatMap { $0 >= 0 ? $0 : nil },
            createdAt: stringValue(object["createdAt"]),
            updatedAt: stringValue(object["updatedAt"]),
            contentVersion: stringValue(object["contentVersion"]),
            hasAuthorSnapshots: boolValue(object["hasAuthorSnapshots"]),
            availability: stringValue(object["availability"]),
            availabilityMessage: stringValue(object["availabilityMessage"]),
            tags: (object["tags"] as? [Any] ?? []).compactMap { stringValue($0) },
            lifetimeSubscriptions: int64Value(object["lifetimeSubscriptions"]).flatMap { $0 >= 0 ? $0 : nil },
            subscriptions: int64Value(object["subscriptions"]).flatMap { $0 >= 0 ? $0 : nil },
            views: int64Value(object["views"]).flatMap { $0 >= 0 ? $0 : nil }
        )
    }

    private static func stringValue(_ value: Any?) -> String? {
        if let value = value as? String { return value }
        if value is NSNull { return nil }
        if let value = value as? NSNumber { return value.stringValue }
        return nil
    }

    private static func int64Value(_ value: Any?) -> Int64? {
        guard let text = stringValue(value) else { return nil }
        return Int64(text)
    }

    private static func uint32Value(_ value: Any?) -> UInt32? {
        guard let text = stringValue(value) else { return nil }
        return UInt32(text)
    }

    private static func boolValue(_ value: Any?) -> Bool? {
        if let value = value as? Bool { return value }
        guard let text = stringValue(value)?.lowercased() else { return nil }
        switch text {
        case "true", "1": return true
        case "false", "0": return false
        default: return nil
        }
    }

    private static func safeHTTPSURL(_ value: String) -> URL? {
        guard let url = safeHTTPURL(value),
              url.scheme?.lowercased() == "https" else {
            return nil
        }
        return url
    }

    private static func safeHTTPURL(_ value: String) -> URL? {
        guard let components = URLComponents(string: value),
              let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil else {
            return nil
        }
        return components.url
    }
}

extension SupplyStationAPIClient {
    static func catalogURL(
        appID: UInt32,
        page: Int,
        pageSize: Int,
        sort: SupplyStationCatalogSort,
        days: Int? = nil,
        query: String? = nil,
        baseURL: URL = serviceBaseURL
    ) throws -> URL {
        guard appID > 0, page > 0, (1...100).contains(pageSize), isValidBaseURL(baseURL) else {
            throw SupplyStationAPIError.invalidRequest
        }
        var queryItems = [
            URLQueryItem(name: "appId", value: String(appID)),
            URLQueryItem(name: "page", value: String(page)),
            URLQueryItem(name: "pageSize", value: String(pageSize)),
            URLQueryItem(name: "sort", value: sort.rawValue)
        ]
        if let days {
            guard (1...3650).contains(days) else {
                throw SupplyStationAPIError.invalidRequest
            }
            queryItems.append(URLQueryItem(name: "days", value: String(days)))
        }
        if let query {
            let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard normalized.utf8.count <= 256,
                  !normalized.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                throw SupplyStationAPIError.invalidRequest
            }
            if !normalized.isEmpty {
                queryItems.append(URLQueryItem(name: "query", value: normalized))
            }
        }
        return try makeURL(
            baseURL: baseURL,
            path: "/api/workshop/mods",
            queryItems: queryItems
        )
    }

    static func catalogItemURL(
        appID: UInt32,
        publishedFileID: String,
        baseURL: URL = serviceBaseURL
    ) throws -> URL {
        guard appID > 0,
              SupplyStationDescriptor.isPositiveDecimal(publishedFileID),
              isValidBaseURL(baseURL) else {
            throw SupplyStationAPIError.invalidRequest
        }
        return try makeURL(
            baseURL: baseURL,
            path: "/api/workshop/item",
            queryItems: [
                URLQueryItem(name: "appId", value: String(appID)),
                URLQueryItem(name: "publishedFileId", value: publishedFileID)
            ]
        )
    }

    func fetchCatalog(
        appID: UInt32,
        page: Int = 1,
        pageSize: Int = 30,
        sort: SupplyStationCatalogSort = .popular,
        days: Int? = nil,
        query: String? = nil
    ) async throws -> SupplyStationCatalogPage {
        let url = try Self.catalogURL(
            appID: appID,
            page: page,
            pageSize: pageSize,
            sort: sort,
            days: days,
            query: query,
            baseURL: baseURL
        )
        return try SupplyStationCatalogPage.parse(await fetchJSON(from: url), expectedAppID: appID)
    }

    func fetchCatalogItem(
        appID: UInt32,
        publishedFileID: String
    ) async throws -> SupplyStationCatalogItem {
        let url = try Self.catalogItemURL(
            appID: appID,
            publishedFileID: publishedFileID,
            baseURL: baseURL
        )
        let data = try await fetchJSON(from: url)
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SupplyStationAPIError.invalidResponse
        }
        let object = (root["item"] as? [String: Any]) ?? root
        guard let item = SupplyStationCatalogItem.parse(object, expectedAppID: appID),
              item.appID == appID,
              item.publishedFileID == publishedFileID else {
            throw SupplyStationAPIError.invalidResponse
        }
        return item
    }
}
