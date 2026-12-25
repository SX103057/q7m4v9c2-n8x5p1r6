import Foundation

enum SupplyStationDownloadError: LocalizedError, Equatable {
    case unsupportedMode
    case invalidResourceIdentity
    case contentChanged
    case authorizationExpired
    case noEligibleEndpoint
    case httpStatus(Int)
    case responseTooLarge(Int)
    case transportFailed

    var errorDescription: String? {
        switch self {
        case .unsupportedMode:
            return "当前补给站描述符不是 UGC 下载模式。"
        case .invalidResourceIdentity:
            return "补给站返回的 depot、manifest 或 chunk 标识无效。"
        case .contentChanged:
            return "补给站下载期间内容版本发生变化；已停止混用不同版本的数据。"
        case .authorizationExpired:
            return "补给站下载授权已过期且刷新失败。"
        case .noEligibleEndpoint:
            return "补给站未提供可用的 CDN 端点。"
        case .httpStatus(let status):
            return "补给站 CDN 返回 HTTP 状态码：\(status)。"
        case .responseTooLarge(let size):
            return "补给站 CDN 响应超过大小限制：\(size) bytes。"
        case .transportFailed:
            return "补给站 CDN 传输失败。"
        }
    }
}

/// A download-scoped Supply Station authorization session.
/// Descriptor keys, request codes, endpoint queries and CDN tokens remain actor-isolated in memory.
actor SupplyStationDownloadSession {
    private let apiClient: SupplyStationAPIClient
    private let selection: SupplyStationDownloadSelection
    private let session: URLSession
    private let redirectDelegate: SupplyStationCDNRedirectDelegate
    private let maximumManifestBytes: Int
    private let maximumChunkBytes: Int
    private let refreshSafetyWindow: TimeInterval

    private let originalDescriptor: SupplyStationDescriptor
    private var currentDescriptor: ValidatedSupplyStationDescriptor
    private var cachedTokens: [String: ValidatedSupplyStationToken] = [:]

    init(
        descriptor: ValidatedSupplyStationDescriptor,
        selection: SupplyStationDownloadSelection,
        apiClient: SupplyStationAPIClient = SupplyStationAPIClient(),
        maximumManifestBytes: Int = 64 * 1024 * 1024,
        maximumChunkBytes: Int = 64 * 1024 * 1024,
        refreshSafetyWindow: TimeInterval = 5,
        cdnSessionConfiguration: URLSessionConfiguration? = nil
    ) throws {
        guard descriptor.mode == .ugc,
              let depotKey = descriptor.depotKey,
              depotKey.count == 32,
              descriptor.manifestID != nil,
              descriptor.depotID != nil,
              descriptor.requestCode != nil else {
            throw SupplyStationDownloadError.unsupportedMode
        }
        self.apiClient = apiClient
        self.selection = selection
        self.maximumManifestBytes = max(1, maximumManifestBytes)
        self.maximumChunkBytes = max(1, maximumChunkBytes)
        self.refreshSafetyWindow = max(0, refreshSafetyWindow)
        self.originalDescriptor = descriptor.source
        self.currentDescriptor = descriptor

        let redirectDelegate = SupplyStationCDNRedirectDelegate()
        self.redirectDelegate = redirectDelegate
        self.session = URLSession(
            configuration: cdnSessionConfiguration ?? .ephemeral,
            delegate: redirectDelegate,
            delegateQueue: nil
        )
    }

    func makeResourceSource() throws -> SteamDepotResourceSource {
        guard let key = currentDescriptor.depotKey else {
            throw SupplyStationDownloadError.unsupportedMode
        }
        return SteamDepotResourceSource(
            depotKey: key,
            fetchManifest: { [self] in
                try await fetchManifest()
            },
            fetchChunk: { [self] chunkIDHex in
                try await fetchChunk(chunkIDHex: chunkIDHex)
            }
        )
    }

    func fetchManifest() async throws -> Data {
        guard let depotID = currentDescriptor.depotID,
              let manifestID = currentDescriptor.manifestID,
              let requestCode = currentDescriptor.requestCode else {
            throw SupplyStationDownloadError.invalidResourceIdentity
        }
        let path = try Self.manifestPath(
            depotID: depotID,
            manifestID: manifestID,
            requestCode: requestCode
        )
        return try await fetchBytes(path: path, maximumBytes: maximumManifestBytes)
    }

    func fetchChunk(chunkIDHex: String) async throws -> Data {
        guard let depotID = currentDescriptor.depotID else {
            throw SupplyStationDownloadError.invalidResourceIdentity
        }
        let path = try Self.chunkPath(depotID: depotID, chunkIDHex: chunkIDHex)
        return try await fetchBytes(path: path, maximumBytes: maximumChunkBytes)
    }

    static func manifestPath(
        depotID: UInt32,
        manifestID: UInt64,
        requestCode: UInt64
    ) throws -> String {
        guard depotID > 0, manifestID > 0, requestCode > 0 else {
            throw SupplyStationDownloadError.invalidResourceIdentity
        }
        return "/depot/\(depotID)/manifest/\(manifestID)/5/\(requestCode)"
    }

    static func chunkPath(depotID: UInt32, chunkIDHex: String) throws -> String {
        guard depotID > 0,
              chunkIDHex.utf8.count == 40,
              chunkIDHex.utf8.allSatisfy({
                  ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 70) || ($0 >= 97 && $0 <= 102)
              }) else {
            throw SupplyStationDownloadError.invalidResourceIdentity
        }
        return "/depot/\(depotID)/chunk/\(chunkIDHex.uppercased())"
    }

    static func hasSameContentIdentity(
        _ lhs: SupplyStationDescriptor,
        _ rhs: SupplyStationDescriptor
    ) -> Bool {
        lhs.mode == rhs.mode
            && lhs.manifestID == rhs.manifestID
            && lhs.depotID == rhs.depotID
            && lhs.contentVersion == rhs.contentVersion
            && lhs.depotKeyBase64 == rhs.depotKeyBase64
    }

    static func query(
        using token: ValidatedSupplyStationToken?,
        fallback: String,
        now: Date,
        safetyWindow: TimeInterval
    ) -> String {
        guard let token,
              token.expiresAt.timeIntervalSince(now) > max(0, safetyWindow) else {
            return fallback
        }
        return token.query
    }

    private func fetchBytes(path: String, maximumBytes: Int) async throws -> Data {
        try await fetchBytes(path: path, maximumBytes: maximumBytes, allowDescriptorRefresh: true)
    }

    private func fetchBytes(
        path: String,
        maximumBytes: Int,
        allowDescriptorRefresh: Bool
    ) async throws -> Data {
        // This overload prevents an authorization-failure refresh loop from recurring.
        try Task.checkCancellation()
        try await refreshDescriptorIfRequired()
        var sawAuthorizationFailure = false
        var lastStatus: Int?
        var lastError: Error?
        for endpoint in currentDescriptor.endpoints {
            let host = Self.host(for: endpoint.origin)
            let cachedToken = cachedTokens[host]
            let query = Self.query(
                using: cachedToken,
                fallback: endpoint.query,
                now: Date(),
                safetyWindow: refreshSafetyWindow
            )
            if cachedToken != nil && query == endpoint.query {
                cachedTokens.removeValue(forKey: host)
            }
            do {
                let result = try await requestBytes(endpoint: endpoint,path:path,query:query,maximumBytes:maximumBytes)
                if (200..<300).contains(result.status) { return result.data }
                if result.status == 401 || result.status == 403 {
                    sawAuthorizationFailure = true
                    let token = try await apiClient.fetchCDNToken(for:endpoint,refresh:true)
                    cachedTokens[host] = token
                    let retry = try await requestBytes(endpoint:endpoint,path:path,query:token.query,maximumBytes:maximumBytes)
                    if (200..<300).contains(retry.status) { return retry.data }
                    if retry.status == 401 || retry.status == 403 { sawAuthorizationFailure = true }
                    else { lastStatus = retry.status }
                } else {
                    lastStatus = result.status
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
            }
        }
        if sawAuthorizationFailure && allowDescriptorRefresh {
            try await refreshDescriptor()
            return try await fetchBytes(path:path,maximumBytes:maximumBytes,allowDescriptorRefresh:false)
        }
        if sawAuthorizationFailure { throw SupplyStationDownloadError.authorizationExpired }
        if let lastStatus { throw SupplyStationDownloadError.httpStatus(lastStatus) }
        if let lastError { throw lastError }
        throw SupplyStationDownloadError.transportFailed
    }

    private func refreshDescriptorIfRequired() async throws {
        if currentDescriptor.expiresAt.timeIntervalSinceNow <= refreshSafetyWindow {
            try await refreshDescriptor()
        }
    }

    private func refreshDescriptor() async throws {
        let refreshed = try await apiClient.fetchDescriptor(
            appID: selection.appID,
            publishedFileID: selection.publishedFileID,
            gameBranch: selection.gameBranch,
            selectedManifestID: selection.selectedManifestID
        )
        guard Self.hasSameContentIdentity(originalDescriptor, refreshed.source) else {
            throw SupplyStationDownloadError.contentChanged
        }
        currentDescriptor = refreshed
        cachedTokens = cachedTokens.filter { host, _ in
            refreshed.endpoints.contains(where: { Self.host(for: $0.origin) == host })
        }
        guard refreshed.expiresAt > Date() else {
            throw SupplyStationDownloadError.authorizationExpired
        }
    }

    private func requestBytes(
        endpoint: ValidatedSupplyStationEndpoint,
        path: String,
        query: String,
        maximumBytes: Int
    ) async throws -> (data: Data, status: Int) {
        guard let url = Self.resourceURL(endpoint: endpoint, path: path, query: query) else {
            throw SupplyStationDownloadError.invalidResourceIdentity
        }
        var request = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 45
        )
        request.httpMethod = "GET"
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        let (data, response) = try await SteamContentDirectoryClient.boundedResponse(
            for: request,
            using: session,
            maximumBytes: maximumBytes,
            tooLarge: SupplyStationDownloadError.responseTooLarge
        )
        guard let http = response as? HTTPURLResponse else {
            throw SupplyStationDownloadError.transportFailed
        }
        return (data, http.statusCode)
    }

    private static func resourceURL(
        endpoint: ValidatedSupplyStationEndpoint,
        path: String,
        query: String
    ) -> URL? {
        guard path.hasPrefix("/"),
              !path.split(separator: "/").contains(".."),
              let base = URL(string: endpoint.origin),
              var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            return nil
        }
        components.path = path
        let rawQuery = query.hasPrefix("?") ? String(query.dropFirst()) : query
        components.percentEncodedQuery = rawQuery.isEmpty ? nil : rawQuery
        return components.url
    }

    private static func host(for origin: String) -> String {
        URLComponents(string: origin)?.host?.lowercased() ?? ""
    }
}

struct SupplyStationDownloadSelection: Sendable {
    let appID: UInt32
    let publishedFileID: String
    let gameBranch: String?
    let selectedManifestID: UInt64?
}

private final class SupplyStationCDNRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let destination = request.url,
              let source = task.currentRequest?.url ?? task.originalRequest?.url,
              DownloadRedirectPolicy.sameOriginHTTPS.allowsRedirect(from: source, to: destination) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}
