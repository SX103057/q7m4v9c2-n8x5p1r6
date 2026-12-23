import Foundation

struct SteamCDNServer: Decodable, Hashable, Sendable {
    let type: String
    let sourceID: Int
    let cellID: Int
    let host: String
    let vHost: String
    let weightedLoad: Double
    let httpsSupport: String
    let allowedAppIDs: [UInt32]
    let useAsProxy: Bool

    enum CodingKeys: String, CodingKey {
        case type
        case sourceID = "source_id"
        case cellID = "cell_id"
        case host
        case vHost = "vhost"
        case weightedLoad = "weighted_load"
        case httpsSupport = "https_support"
        case allowedAppIDs = "allowed_app_ids"
        case useAsProxy = "use_as_proxy"
    }

    init(
        type: String,
        sourceID: Int = 0,
        cellID: Int = 0,
        host: String,
        vHost: String,
        weightedLoad: Double = 0,
        httpsSupport: String = "",
        allowedAppIDs: [UInt32] = [],
        useAsProxy: Bool = false
    ) {
        self.type = type
        self.sourceID = sourceID
        self.cellID = cellID
        self.host = host
        self.vHost = vHost
        self.weightedLoad = weightedLoad
        self.httpsSupport = httpsSupport
        self.allowedAppIDs = allowedAppIDs
        self.useAsProxy = useAsProxy
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        type = try values.decodeIfPresent(String.self, forKey: .type) ?? ""
        sourceID = try values.decodeIfPresent(Int.self, forKey: .sourceID) ?? 0
        cellID = try values.decodeIfPresent(Int.self, forKey: .cellID) ?? 0
        host = try values.decodeIfPresent(String.self, forKey: .host) ?? ""
        vHost = try values.decodeIfPresent(String.self, forKey: .vHost) ?? host
        weightedLoad = try values.decodeIfPresent(Double.self, forKey: .weightedLoad) ?? 0
        httpsSupport = try values.decodeIfPresent(String.self, forKey: .httpsSupport) ?? ""
        allowedAppIDs = try values.decodeIfPresent([UInt32].self, forKey: .allowedAppIDs) ?? []
        useAsProxy = try values.decodeIfPresent(Bool.self, forKey: .useAsProxy) ?? false
    }

    func supports(appID: UInt32) -> Bool {
        allowedAppIDs.isEmpty || allowedAppIDs.contains(appID)
    }

    /// Steam's CDN auth token is bound to the virtual host used for the content URL.
    /// This is intentionally distinct from the physical server host when the directory
    /// returns different values for `host` and `vhost`.
    var cdnAuthHostName: String { vHost }

    var directRequestEndpoints: [(scheme: String, port: Int)] {
        switch httpsSupport.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "mandatory":
            return [("https", 443)]
        case "optional":
            return [("https", 443), ("http", 80)]
        default:
            return [("http", 80)]
        }
    }
}

private struct SteamContentServerDirectoryEnvelope: Decodable {
    let response: SteamContentServerDirectoryResponse
}

private struct SteamContentServerDirectoryResponse: Decodable {
    let servers: [SteamCDNServer]
}

enum SteamContentDirectoryError: LocalizedError {
    case invalidRequest
    case invalidResponse
    case httpStatus(Int)
    case noContentServers
    case manifestAuthorizationRequired
    case chunkAuthorizationRequired
    case directoryResponseTooLarge(Int)
    case responseTooLarge(Int)
    case chunkResponseTooLarge(Int)
    case requestFailed(String)
    case storageCapacityUnavailable
    case insufficientStorage(requiredBytes: UInt64, availableBytes: UInt64)
    case storageBudgetOverflow

    var errorDescription: String? {
        switch self {
        case .invalidRequest:
            return "无法生成 Steam 内容服务器目录请求。"
        case .invalidResponse:
            return "Steam 内容服务器目录响应格式无效。"
        case .httpStatus(let status):
            return "Steam 内容服务器返回 HTTP 状态码：\(status)。"
        case .noContentServers:
            return "Steam 没有返回适用于该 AppID 的直连 CDN 服务器。"
        case .manifestAuthorizationRequired:
            return "Steam CDN 拒绝了公开 manifest 请求（HTTP 401/403）；需要有效的 Steam 授权信息，当前版本不会绕过此限制。"
        case .chunkAuthorizationRequired:
            return "Steam CDN 拒绝了 chunk 请求（HTTP 401/403）；当前没有可用的官方 CDN 授权信息。"
        case .directoryResponseTooLarge(let size):
            return "Steam 内容服务器目录响应超过大小限制：\(size) bytes。"
        case .responseTooLarge(let size):
            return "Steam manifest 响应超过大小限制：\(size) bytes。"
        case .chunkResponseTooLarge(let size):
            return "Steam chunk 响应超过大小限制：\(size) bytes。"
        case .requestFailed(let detail):
            return "Steam 内容请求失败：\(detail)"
        case .storageCapacityUnavailable:
            return "无法读取下载目录所在磁盘的可用空间，已在下载 chunk 前停止。"
        case .insufficientStorage(let requiredBytes, let availableBytes):
            return "可用存储空间不足：下载临时数据、最终文件及安全余量至少需要 \(requiredBytes) bytes，当前可用 \(availableBytes) bytes。"
        case .storageBudgetOverflow:
            return "下载所需存储空间计算溢出，已停止下载。"
        }
    }
}

/// Performs overflow-safe disk-space preflight for disk-backed depot downloads.
/// The decoded chunk cache and final output coexist until file verification completes.
enum SteamDepotStorageBudget {
    static let safetyReserveBytes: UInt64 = 512 * 1024 * 1024

    static func requiredBytes(
        decodedChunkBytes: UInt64,
        totalOutputBytes: UInt64,
        safetyReserveBytes: UInt64 = 512 * 1024 * 1024
    ) throws -> UInt64 {
        let (dataBytes, dataOverflow) = decodedChunkBytes.addingReportingOverflow(totalOutputBytes)
        let (required, reserveOverflow) = dataBytes.addingReportingOverflow(safetyReserveBytes)
        guard !dataOverflow, !reserveOverflow else {
            throw SteamContentDirectoryError.storageBudgetOverflow
        }
        return required
    }

    @discardableResult
    static func validate(
        decodedChunkBytes: UInt64,
        totalOutputBytes: UInt64,
        availableBytes: UInt64,
        safetyReserveBytes: UInt64 = 512 * 1024 * 1024
    ) throws -> UInt64 {
        let required = try requiredBytes(
            decodedChunkBytes: decodedChunkBytes,
            totalOutputBytes: totalOutputBytes,
            safetyReserveBytes: safetyReserveBytes
        )
        guard required <= availableBytes else {
            throw SteamContentDirectoryError.insufficientStorage(
                requiredBytes: required,
                availableBytes: availableBytes
            )
        }
        return required
    }

    static func availableCapacity(
        at directoryURL: URL,
        fileManager: FileManager = .default
    ) throws -> UInt64 {
        let attributes = try fileManager.attributesOfFileSystem(forPath: directoryURL.path)
        guard let freeBytes = attributes[.systemFreeSize] as? NSNumber,
              freeBytes.int64Value >= 0 else {
            throw SteamContentDirectoryError.storageCapacityUnavailable
        }
        return UInt64(freeBytes.int64Value)
    }
}

/// Queries Steam's public SteamPipe content-server directory and constructs
/// candidate URLs for public manifest retrieval.
///
/// This first-stage client intentionally does not:
/// - establish a Steam CM session;
/// - request a manifest request code or CDN auth token;
/// - rewrite proxy CDN paths;
/// - unzip or parse the returned manifest payload.
///
/// A 401/403 is surfaced as an authorization requirement, not bypassed.
enum SteamCDNRedirectPolicy: Sendable {
    case preventHTTPSDowngrade
    case sameOriginHTTPS
}

private final class SteamCDNRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private struct Origin: Equatable {
        let scheme: String
        let host: String
        let port: Int
    }

    private let initialURL: URL
    private let policy: SteamCDNRedirectPolicy

    init(initialURL: URL, policy: SteamCDNRedirectPolicy) {
        self.initialURL = initialURL
        self.policy = policy
        super.init()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard let destinationURL = request.url else {
            completionHandler(nil)
            return
        }
        let sourceURL = response.url ?? task.currentRequest?.url ?? initialURL
        completionHandler(allowsRedirect(from: sourceURL, to: destinationURL) ? request : nil)
    }

    private func allowsRedirect(from sourceURL: URL, to destinationURL: URL) -> Bool {
        guard let source = Self.origin(of: sourceURL),
              let destination = Self.origin(of: destinationURL) else {
            return false
        }
        switch policy {
        case .preventHTTPSDowngrade:
            return source.scheme != "https" || destination.scheme == "https"
        case .sameOriginHTTPS:
            guard let initial = Self.origin(of: initialURL) else { return false }
            return initial.scheme == "https" && source == initial && destination == initial
        }
    }

    private static func origin(of url: URL) -> Origin? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host?.lowercased(),
              !host.isEmpty,
              components.user == nil,
              components.password == nil else {
            return nil
        }
        return Origin(
            scheme: scheme,
            host: host,
            port: components.port ?? (scheme == "https" ? 443 : 80)
        )
    }
}

struct SteamContentDirectoryClient {
    private let session: URLSession
    private let directoryURL = URL(string: "https://api.steampowered.com/IContentServerDirectoryService/GetServersForSteamPipe/v1/")!
    private let maximumDirectoryBytes: Int
    private let maximumManifestBytes: Int

    init(
        session: URLSession = .shared,
        maximumDirectoryBytes: Int = 2 * 1024 * 1024,
        maximumManifestBytes: Int = 64 * 1024 * 1024
    ) {
        self.session = session
        self.maximumDirectoryBytes = max(1, maximumDirectoryBytes)
        self.maximumManifestBytes = max(1, maximumManifestBytes)
    }

    func loadServers(
        for appID: UInt32,
        cellID: UInt32 = 0,
        maximumServers: UInt32 = 20
    ) async throws -> [SteamCDNServer] {
        var components = URLComponents(url: directoryURL, resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "cell_id", value: String(cellID)),
            URLQueryItem(name: "max_servers", value: String(maximumServers)),
            URLQueryItem(name: "format", value: "json")
        ]
        guard let url = components?.url else {
            throw SteamContentDirectoryError.invalidRequest
        }

        SteamDiagnosticLog.shared.append("CDN directory: requesting server list for AppID \(appID).")
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await Self.boundedResponse(
            for: request,
            using: session,
            maximumBytes: maximumDirectoryBytes,
            tooLarge: SteamContentDirectoryError.directoryResponseTooLarge
        )
        guard let httpResponse = response as? HTTPURLResponse else {
            throw SteamContentDirectoryError.invalidResponse
        }
        SteamDiagnosticLog.shared.append("CDN directory: HTTP \(httpResponse.statusCode), responseBytes=\(data.count).")
        guard (200..<300).contains(httpResponse.statusCode) else {
            throw SteamContentDirectoryError.httpStatus(httpResponse.statusCode)
        }

        let selectedServers = try Self.decodeServers(
            from: data,
            appID: appID,
            maximumServers: maximumServers
        )
        SteamDiagnosticLog.shared.append("CDN directory: selected \(selectedServers.count) eligible content servers.")
        return selectedServers
    }

    /// Reads a response incrementally and stops as soon as the configured byte cap is crossed.
    /// Content-Length is used for an early rejection when available; the streaming count remains
    /// authoritative for chunked/unknown-length responses.
    static func boundedResponse<LimitError: Error>(
        for request: URLRequest,
        using session: URLSession,
        maximumBytes: Int,
        tooLarge: (Int) -> LimitError,
        redirectPolicy: SteamCDNRedirectPolicy = .preventHTTPSDowngrade
    ) async throws -> (Data, URLResponse) {
        guard maximumBytes > 0 else {
            throw SteamContentDirectoryError.invalidRequest
        }

        guard let initialURL = request.url else {
            throw SteamContentDirectoryError.invalidRequest
        }
        let redirectDelegate = SteamCDNRedirectDelegate(initialURL: initialURL, policy: redirectPolicy)
        let (bytes, response) = try await session.bytes(for: request, delegate: redirectDelegate)
        let expectedLength = response.expectedContentLength
        if expectedLength > Int64(maximumBytes) {
            let reportedSize = expectedLength > Int64(Int.max) ? Int.max : Int(expectedLength)
            bytes.task.cancel()
            throw tooLarge(reportedSize)
        }

        var data = Data()
        if expectedLength > 0 {
            data.reserveCapacity(Int(expectedLength))
        }

        for try await byte in bytes {
            try Task.checkCancellation()
            guard data.count < maximumBytes else {
                bytes.task.cancel()
                throw tooLarge(maximumBytes == Int.max ? Int.max : maximumBytes + 1)
            }
            data.append(byte)
        }
        return (data, response)
    }

    /// Decodes and selects only direct CDN/SteamCache servers eligible for this app.
    /// Kept separate from networking so real response fixtures can exercise the exact selection logic.
    static func decodeServers(
        from data: Data,
        appID: UInt32,
        maximumServers: UInt32 = 20
    ) throws -> [SteamCDNServer] {
        let decoded: SteamContentServerDirectoryEnvelope
        do {
            decoded = try JSONDecoder().decode(SteamContentServerDirectoryEnvelope.self, from: data)
        } catch {
            throw SteamContentDirectoryError.invalidResponse
        }

        let filtered = decoded.response.servers
            .filter { server in
                let supportedType = server.type == "CDN" || server.type == "SteamCache"
                let normalizedHost = server.vHost.trimmingCharacters(in: .whitespacesAndNewlines)
                return supportedType
                    && !server.useAsProxy
                    && !normalizedHost.isEmpty
                    && normalizedHost == server.vHost
                    && server.supports(appID: appID)
            }
            .sorted { left, right in
                if left.weightedLoad == right.weightedLoad {
                    return left.vHost < right.vHost
                }
                return left.weightedLoad < right.weightedLoad
            }

        var seenHosts = Set<String>()
        let unique = filtered.filter { seenHosts.insert($0.vHost.lowercased()).inserted }
        guard !unique.isEmpty else {
            throw SteamContentDirectoryError.noContentServers
        }
        return Array(unique.prefix(Int(maximumServers)))
    }

    func downloadAndParseManifest(
        appID: UInt32,
        depotID: UInt32,
        manifestID: UInt64,
        requestCode: UInt64? = nil,
        cdnAuthTokenProvider: ((String) async throws -> String)? = nil,
        maximumUncompressedManifestBytes: Int = 64 * 1024 * 1024
    ) async throws -> SteamDepotManifest {
        try Task.checkCancellation()
        let archive = try await downloadManifestPayload(
            appID: appID,
            depotID: depotID,
            manifestID: manifestID,
            requestCode: requestCode,
            cdnAuthTokenProvider: cdnAuthTokenProvider
        )
        try Task.checkCancellation()
        let payload = try SteamDepotManifestArchive.extractSinglePayload(
            archive,
            maximumUncompressedBytes: maximumUncompressedManifestBytes
        )
        let manifest = try SteamDepotManifestParser.parse(payload)
        guard manifest.depotID == depotID && manifest.manifestID == manifestID else {
            throw SteamContentDirectoryError.invalidResponse
        }
        return manifest
    }

    func downloadManifestPayload(
        appID: UInt32,
        depotID: UInt32,
        manifestID: UInt64,
        requestCode: UInt64? = nil,
        cdnAuthTokenProvider: ((String) async throws -> String)? = nil,
        serverList: [SteamCDNServer]? = nil
    ) async throws -> Data {
        SteamDiagnosticLog.shared.append("Manifest: starting retrieval appID=\(appID), depotID=\(depotID), manifestID=\(manifestID).")
        let servers: [SteamCDNServer]
        if let serverList {
            servers = serverList
            SteamDiagnosticLog.shared.append("Manifest: reusing download-scoped CDN directory, servers=\(servers.count).")
        } else {
            servers = try await loadServers(for: appID)
        }
        SteamDiagnosticLog.shared.append("Manifest: probing \(servers.count) CDN servers.")
        var sawAuthorizationFailure = false
        var lastHTTPStatus: Int?
        var lastTransportError: Error?
        var lastAuthProviderError: Error?

        for server in servers {
            try Task.checkCancellation()
            let urls = Self.manifestCandidateURLs(
                server: server,
                depotID: depotID,
                manifestID: manifestID,
                requestCode: requestCode
            )
            var authTokenRequested = false

            for url in urls {
                try Task.checkCancellation()
                do {
                    let (data, response) = try await Self.boundedResponse(
                        for: Self.manifestRequest(url),
                        using: session,
                        maximumBytes: maximumManifestBytes,
                        tooLarge: SteamContentDirectoryError.responseTooLarge,
                        redirectPolicy: ((requestCode ?? 0) > 0 || url.query != nil)
                            ? .sameOriginHTTPS
                            : .preventHTTPSDowngrade
                    )
                    guard let httpResponse = response as? HTTPURLResponse else {
                        throw SteamContentDirectoryError.invalidResponse
                    }

                    SteamDiagnosticLog.shared.append("Manifest: CDN \(server.host) returned HTTP \(httpResponse.statusCode), bytes=\(data.count).")
                    if (200..<300).contains(httpResponse.statusCode) {
                        guard data.count <= maximumManifestBytes else {
                            throw SteamContentDirectoryError.responseTooLarge(data.count)
                        }
                        return data
                    }

                    guard httpResponse.statusCode == 401 || httpResponse.statusCode == 403 else {
                        lastHTTPStatus = httpResponse.statusCode
                        continue
                    }

                    sawAuthorizationFailure = true
                    // A CDN token is only requested after Steam has granted a
                    // positive manifest request code. Never synthesize credentials.
                    guard url.scheme?.lowercased() == "https",
                          !authTokenRequested,
                          let requestCode, requestCode > 0,
                          let cdnAuthTokenProvider else {
                        continue
                    }
                    authTokenRequested = true

                    do {
                        let query = try await cdnAuthTokenProvider(server.cdnAuthHostName)
                        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                            throw SteamContentDirectoryError.invalidRequest
                        }
                        let authenticatedURLs = Self.manifestCandidateURLs(
                            server: server,
                            depotID: depotID,
                            manifestID: manifestID,
                            requestCode: requestCode,
                            authQuery: query
                        )
                        guard authenticatedURLs.contains(where: { $0.query != nil }) else {
                            throw SteamContentDirectoryError.invalidRequest
                        }

                        for authenticatedURL in authenticatedURLs {
                            try Task.checkCancellation()
                            do {
                                let (authenticatedData, authenticatedResponse) = try await Self.boundedResponse(
                                    for: Self.manifestRequest(authenticatedURL),
                                    using: session,
                                    maximumBytes: maximumManifestBytes,
                                    tooLarge: SteamContentDirectoryError.responseTooLarge,
                                    redirectPolicy: .sameOriginHTTPS
                                )
                                guard let authenticatedHTTP = authenticatedResponse as? HTTPURLResponse else {
                                    throw SteamContentDirectoryError.invalidResponse
                                }
                                if (200..<300).contains(authenticatedHTTP.statusCode) {
                                    guard authenticatedData.count <= maximumManifestBytes else {
                                        throw SteamContentDirectoryError.responseTooLarge(authenticatedData.count)
                                    }
                                    return authenticatedData
                                }
                                if authenticatedHTTP.statusCode == 401 || authenticatedHTTP.statusCode == 403 {
                                    sawAuthorizationFailure = true
                                } else {
                                    lastHTTPStatus = authenticatedHTTP.statusCode
                                }
                            } catch let error as SteamContentDirectoryError {
                                throw error
                            } catch {
                                if Task.isCancelled { throw CancellationError() }
                                lastTransportError = error
                            }
                        }
                    } catch {
                        if Task.isCancelled { throw CancellationError() }
                        // Do not log or retain the token. Only retain the provider error.
                        lastAuthProviderError = error
                    }
                } catch let error as SteamContentDirectoryError {
                    throw error
                } catch {
                    if Task.isCancelled { throw CancellationError() }
                    lastTransportError = error
                    SteamDiagnosticLog.shared.append("Manifest: CDN \(server.host) transport failed: \(SteamDiagnosticLog.describe(error)).")
                }
            }
        }

        if let lastAuthProviderError {
            throw SteamContentDirectoryError.requestFailed(
                "CDN auth token could not be obtained: \(lastAuthProviderError.localizedDescription)"
            )
        }
        if sawAuthorizationFailure {
            throw SteamContentDirectoryError.manifestAuthorizationRequired
        }
        if let lastHTTPStatus {
            throw SteamContentDirectoryError.httpStatus(lastHTTPStatus)
        }
        throw SteamContentDirectoryError.requestFailed(
            lastTransportError?.localizedDescription ?? "所有 CDN 候选服务器均未响应。"
        )
    }

    /// Downloads one SteamPipe chunk. A CDN auth token is requested only after
    /// the server returns 401/403 and only through the supplied official CM provider.
    func downloadChunkPayload(
        appID: UInt32,
        depotID: UInt32,
        chunkIDHex: String,
        cdnAuthTokenProvider: ((String) async throws -> String)? = nil,
        maximumChunkBytes: Int = 64 * 1024 * 1024,
        serverList: [SteamCDNServer]? = nil
    ) async throws -> Data {
        guard maximumChunkBytes > 0,
              chunkIDHex.count == 40,
              chunkIDHex.allSatisfy({ $0.isHexDigit }) else {
            throw SteamContentDirectoryError.invalidRequest
        }

        try Task.checkCancellation()
        SteamDiagnosticLog.shared.append("Chunk: starting retrieval appID=\(appID), depotID=\(depotID), chunk=\(chunkIDHex).")
        let servers: [SteamCDNServer]
        if let serverList {
            servers = serverList
        } else {
            servers = try await loadServers(for: appID)
        }
        var sawAuthorizationFailure = false
        var lastHTTPStatus: Int?
        var lastTransportError: Error?
        var lastAuthProviderError: Error?

        for server in servers {
            try Task.checkCancellation()
            var authTokenRequested = false
            for url in Self.chunkCandidateURLs(
                server: server,
                depotID: depotID,
                chunkIDHex: chunkIDHex
            ) {
                try Task.checkCancellation()
                do {
                    let (data, response) = try await Self.boundedResponse(
                        for: Self.resourceRequest(url),
                        using: session,
                        maximumBytes: maximumChunkBytes,
                        tooLarge: SteamContentDirectoryError.chunkResponseTooLarge,
                        redirectPolicy: url.query == nil
                            ? .preventHTTPSDowngrade
                            : .sameOriginHTTPS
                    )
                    guard let http = response as? HTTPURLResponse else {
                        throw SteamContentDirectoryError.invalidResponse
                    }
                    SteamDiagnosticLog.shared.append("Chunk: CDN \(server.host) returned HTTP \(http.statusCode), bytes=\(data.count).")
                    if (200..<300).contains(http.statusCode) {
                        guard data.count <= maximumChunkBytes else {
                            throw SteamContentDirectoryError.chunkResponseTooLarge(data.count)
                        }
                        return data
                    }
                    guard http.statusCode == 401 || http.statusCode == 403 else {
                        lastHTTPStatus = http.statusCode
                        continue
                    }

                    sawAuthorizationFailure = true
                    guard url.scheme?.lowercased() == "https",
                          !authTokenRequested,
                          let cdnAuthTokenProvider else {
                        continue
                    }
                    authTokenRequested = true

                    do {
                        let query = try await cdnAuthTokenProvider(server.cdnAuthHostName)
                        let authenticatedURLs = Self.chunkCandidateURLs(
                            server: server,
                            depotID: depotID,
                            chunkIDHex: chunkIDHex,
                            authQuery: query
                        )
                        guard authenticatedURLs.contains(where: { $0.query != nil }) else {
                            throw SteamContentDirectoryError.invalidRequest
                        }

                        for authenticatedURL in authenticatedURLs {
                            try Task.checkCancellation()
                            do {
                                let (authenticatedData, authenticatedResponse) = try await Self.boundedResponse(
                                    for: Self.resourceRequest(authenticatedURL),
                                    using: session,
                                    maximumBytes: maximumChunkBytes,
                                    tooLarge: SteamContentDirectoryError.chunkResponseTooLarge,
                                    redirectPolicy: .sameOriginHTTPS
                                )
                                guard let authenticatedHTTP = authenticatedResponse as? HTTPURLResponse else {
                                    throw SteamContentDirectoryError.invalidResponse
                                }
                                if (200..<300).contains(authenticatedHTTP.statusCode) {
                                    guard authenticatedData.count <= maximumChunkBytes else {
                                        throw SteamContentDirectoryError.chunkResponseTooLarge(authenticatedData.count)
                                    }
                                    return authenticatedData
                                }
                                if authenticatedHTTP.statusCode == 401 || authenticatedHTTP.statusCode == 403 {
                                    sawAuthorizationFailure = true
                                } else {
                                    lastHTTPStatus = authenticatedHTTP.statusCode
                                }
                            } catch let error as SteamContentDirectoryError {
                                throw error
                            } catch {
                                if Task.isCancelled { throw CancellationError() }
                                lastTransportError = error
                            }
                        }
                    } catch {
                        if Task.isCancelled { throw CancellationError() }
                        lastAuthProviderError = error
                    }
                } catch let error as SteamContentDirectoryError {
                    throw error
                } catch {
                    if Task.isCancelled { throw CancellationError() }
                    lastTransportError = error
                    SteamDiagnosticLog.shared.append("Chunk: CDN \(server.host) transport failed: \(SteamDiagnosticLog.describe(error)).")
                }
            }
        }

        if let lastAuthProviderError {
            throw SteamContentDirectoryError.requestFailed(
                "CDN auth token could not be obtained: \(lastAuthProviderError.localizedDescription)"
            )
        }
        if sawAuthorizationFailure {
            throw SteamContentDirectoryError.chunkAuthorizationRequired
        }
        if let lastHTTPStatus {
            throw SteamContentDirectoryError.httpStatus(lastHTTPStatus)
        }
        throw SteamContentDirectoryError.requestFailed(
            lastTransportError?.localizedDescription ?? "所有 CDN 候选服务器均未响应。"
        )
    }

    private static func resourceRequest(_ url: URL) -> URLRequest {
        var request = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 30
        )
        request.httpMethod = "GET"
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        return request
    }

    private static func manifestRequest(_ url: URL) -> URLRequest {
        var request = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 25
        )
        request.httpMethod = "GET"
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        return request
    }

    static func chunkCandidateURLs(
        server: SteamCDNServer,
        depotID: UInt32,
        chunkIDHex: String,
        authQuery: String? = nil
    ) -> [URL] {
        guard chunkIDHex.count == 40, chunkIDHex.allSatisfy({ $0.isHexDigit }) else {
            return []
        }
        let path = "/depot/\(depotID)/chunk/\(chunkIDHex.uppercased())"
        let query: String?
        if let authQuery {
            let trimmed = authQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawQuery = String(trimmed.drop(while: { $0 == "?" }))
            if rawQuery.isEmpty {
                query = nil
            } else if let validated = URLComponents(string: "https://auth-query.invalid/?\(rawQuery)") {
                query = validated.percentEncodedQuery
            } else {
                query = nil
            }
        } else {
            query = nil
        }

        return server.directRequestEndpoints.compactMap { endpoint in
            guard query == nil || endpoint.scheme == "https" else {
                return nil
            }
            var components = URLComponents()
            components.scheme = endpoint.scheme
            components.host = server.vHost
            let defaultPort = endpoint.scheme == "https" ? 443 : 80
            components.port = endpoint.port == defaultPort ? nil : endpoint.port
            components.path = path
            components.percentEncodedQuery = query
            return components.url
        }
    }

    static func manifestCandidateURLs(
        server: SteamCDNServer,
        depotID: UInt32,
        manifestID: UInt64,
        requestCode: UInt64? = nil,
        authQuery: String? = nil
    ) -> [URL] {
        let suffix: String
        if let requestCode, requestCode > 0 {
            suffix = "/\(requestCode)"
        } else {
            suffix = ""
        }

        let path = "/depot/\(depotID)/manifest/\(manifestID)/5\(suffix)"
        let query: String?
        if let authQuery {
            let trimmed = authQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawQuery = String(trimmed.drop(while: { $0 == "?" }))
            if rawQuery.isEmpty {
                query = nil
            } else if let validated = URLComponents(string: "https://auth-query.invalid/?\(rawQuery)") {
                query = validated.percentEncodedQuery
            } else {
                query = nil
            }
        } else {
            query = nil
        }

        let hasAuthorizationMaterial = (requestCode ?? 0) > 0 || query != nil
        return server.directRequestEndpoints.compactMap { endpoint in
            guard !hasAuthorizationMaterial || endpoint.scheme == "https" else {
                return nil
            }
            var components = URLComponents()
            components.scheme = endpoint.scheme
            components.host = server.vHost
            let defaultPort = endpoint.scheme == "https" ? 443 : 80
            components.port = endpoint.port == defaultPort ? nil : endpoint.port
            components.path = path
            components.percentEncodedQuery = query
            return components.url
        }
    }
}


/// A single download-scoped source of manifest and chunk bytes.
/// Implementations must keep temporary authorization data out of persistent task state and logs.
struct SteamDepotResourceSource: @unchecked Sendable {
    let depotKey: Data
    let fetchManifest: @Sendable () async throws -> Data
    let fetchChunk: @Sendable (String) async throws -> Data

    init(
        depotKey: Data,
        fetchManifest: @escaping @Sendable () async throws -> Data,
        fetchChunk: @escaping @Sendable (String) async throws -> Data
    ) {
        self.depotKey = depotKey
        self.fetchManifest = fetchManifest
        self.fetchChunk = fetchChunk
    }
}

/// Executes SteamPipe downloads while preserving the existing Steam anonymous authorization path.
/// Supply Station can inject a separate authorized resource source without duplicating the parser,
/// chunk decoder, integrity checks, or transactional file writer.
extension SteamContentDirectoryClient {
    func downloadAndSaveDepot(
        appID: UInt32,
        depotID: UInt32,
        manifestID: UInt64,
        to outputDirectory: URL,
        branch: String = "public",
        cmClient: SteamCMAnonymousClient = SteamCMAnonymousClient(),
        maximumTotalDecodedBytes: UInt64 = 2 * 1024 * 1024 * 1024,
        maximumTotalOutputBytes: UInt64 = 2 * 1024 * 1024 * 1024,
        maximumChunkBytes: Int = 64 * 1024 * 1024,
        progress: (@MainActor @Sendable (WorkshopDownloadProgress) -> Void)? = nil
    ) async throws -> [URL] {
        guard maximumTotalDecodedBytes > 0, maximumChunkBytes > 0 else {
            throw SteamContentDirectoryError.invalidRequest
        }

        try Task.checkCancellation()
        SteamDiagnosticLog.shared.append("SteamPipe: starting depot download appID=\(appID), depotID=\(depotID), manifestID=\(manifestID), branch=\(branch).")
        await progress?(.init(phase: .requestingManifestAuthorization, completedUnits: 0, totalUnits: 0))

        let requestCode: UInt64?
        do {
            let grantedCode = try await cmClient.requestManifestRequestCode(
                appID: appID,
                depotID: depotID,
                manifestID: manifestID,
                branch: branch
            )
            requestCode = grantedCode > 0 ? grantedCode : nil
            if requestCode != nil {
                SteamDiagnosticLog.shared.append("SteamPipe: Steam CM granted manifest request code (value withheld).")
            } else {
                SteamDiagnosticLog.shared.append("SteamPipe: CM returned no manifest request code; trying the public CDN manifest path without a code.")
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as SteamCMProtocolError {
            try Task.checkCancellation()
            guard !error.blocksUnauthenticatedManifestFallback else {
                SteamDiagnosticLog.shared.append(
                    "SteamPipe: CM explicitly refused manifest authorization; stopping without an unauthenticated CDN fallback: \(SteamDiagnosticLog.describe(error))."
                )
                throw error
            }
            requestCode = nil
            SteamDiagnosticLog.shared.append(
                "SteamPipe: CM authorization could not be checked because of a transport/protocol availability failure; trying the public CDN path without a code."
            )
        } catch {
            try Task.checkCancellation()
            requestCode = nil
            SteamDiagnosticLog.shared.append(
                "SteamPipe: CM authorization endpoint unavailable; trying the public CDN path without a code."
            )
        }

        try Task.checkCancellation()
        let cdnServers = try await loadServers(for: appID)
        SteamDiagnosticLog.shared.append("SteamPipe: cached CDN directory for this download, servers=\(cdnServers.count); the same list will be reused for all chunks.")
        await progress?(.init(phase: .downloadingManifest, completedUnits: 0, totalUnits: 0))
        let manifestPayload = try await downloadManifestPayload(
            appID: appID,
            depotID: depotID,
            manifestID: manifestID,
            requestCode: requestCode,
            cdnAuthTokenProvider: { host in
                try Task.checkCancellation()
                let token = try await cmClient.requestCDNAuthToken(
                    appID: appID,
                    depotID: depotID,
                    hostName: host
                )
                return token.query
            },
            serverList: cdnServers
        )

        try Task.checkCancellation()
        await progress?(.init(phase: .requestingDepotKey, completedUnits: 0, totalUnits: 0))
        let depotKey: Data?
        do {
            depotKey = try await cmClient.requestDepotDecryptionKey(appID: appID, depotID: depotID)
            SteamDiagnosticLog.shared.append("SteamPipe: received depot key (value withheld).")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            depotKey = nil
            SteamDiagnosticLog.shared.append("SteamPipe: depot key unavailable; encrypted filenames will be rejected.")
        }

        let fetchChunk: @Sendable (String) async throws -> Data = { chunkIDHex in
            try Task.checkCancellation()
            return try await self.downloadChunkPayload(
                appID: appID,
                depotID: depotID,
                chunkIDHex: chunkIDHex,
                cdnAuthTokenProvider: { host in
                    try Task.checkCancellation()
                    let token = try await cmClient.requestCDNAuthToken(
                        appID: appID,
                        depotID: depotID,
                        hostName: host
                    )
                    return token.query
                },
                maximumChunkBytes: maximumChunkBytes,
                serverList: cdnServers
            )
        }

        return try await persistDepotPayload(
            appID: appID,
            depotID: depotID,
            manifestID: manifestID,
            manifestPayload: manifestPayload,
            depotKey: depotKey,
            fetchChunk: fetchChunk,
            to: outputDirectory,
            maximumTotalDecodedBytes: maximumTotalDecodedBytes,
            maximumTotalOutputBytes: maximumTotalOutputBytes,
            maximumChunkBytes: maximumChunkBytes,
            sourceName: "SteamPipe",
            progress: progress
        )
    }

    /// Downloads a manifest and chunks from a caller-supplied authorized source.
    /// This is the seam used by descriptors such as Supply Station UGC.
    func downloadAndSaveDepot(
        appID: UInt32,
        depotID: UInt32,
        manifestID: UInt64,
        to outputDirectory: URL,
        resourceSource: SteamDepotResourceSource,
        maximumTotalDecodedBytes: UInt64 = 2 * 1024 * 1024 * 1024,
        maximumTotalOutputBytes: UInt64 = 2 * 1024 * 1024 * 1024,
        maximumChunkBytes: Int = 64 * 1024 * 1024,
        progress: (@MainActor @Sendable (WorkshopDownloadProgress) -> Void)? = nil
    ) async throws -> [URL] {
        guard maximumTotalDecodedBytes > 0, maximumChunkBytes > 0,
              resourceSource.depotKey.count == 32 else {
            throw SteamContentDirectoryError.invalidRequest
        }

        try Task.checkCancellation()
        SteamDiagnosticLog.shared.append("Supply Station UGC: starting authorized depot download appID=\(appID), depotID=\(depotID), manifestID=\(manifestID).")
        await progress?(.init(phase: .downloadingManifest, completedUnits: 0, totalUnits: 0))
        let manifestPayload = try await resourceSource.fetchManifest()
        try Task.checkCancellation()

        return try await persistDepotPayload(
            appID: appID,
            depotID: depotID,
            manifestID: manifestID,
            manifestPayload: manifestPayload,
            depotKey: resourceSource.depotKey,
            fetchChunk: resourceSource.fetchChunk,
            to: outputDirectory,
            maximumTotalDecodedBytes: maximumTotalDecodedBytes,
            maximumTotalOutputBytes: maximumTotalOutputBytes,
            maximumChunkBytes: maximumChunkBytes,
            sourceName: "Supply Station",
            progress: progress
        )
    }

    private static func manifestDiagnosticCategory(_ error: SteamDepotManifestError) -> String {
        switch error {
        case .truncatedData: return "truncatedData"
        case .invalidSection: return "invalidSection"
        case .sectionTooLarge: return "sectionTooLarge"
        case .missingPayload: return "missingPayload"
        case .missingMetadata: return "missingMetadata"
        case .invalidProtobuf: return "invalidProtobuf"
        case .invalidChunk: return "invalidChunk"
        case .invalidFile: return "invalidFile"
        case .unsafePath: return "unsafePath"
        }
    }

    private func persistDepotPayload(
        appID: UInt32,
        depotID: UInt32,
        manifestID: UInt64,
        manifestPayload: Data,
        depotKey: Data?,
        fetchChunk: @Sendable (String) async throws -> Data,
        to outputDirectory: URL,
        maximumTotalDecodedBytes: UInt64,
        maximumTotalOutputBytes: UInt64,
        maximumChunkBytes: Int,
        sourceName: String,
        progress: (@MainActor @Sendable (WorkshopDownloadProgress) -> Void)?
    ) async throws -> [URL] {
        try Task.checkCancellation()
        let manifestBytes = try SteamDepotManifestArchive.extractSinglePayload(
            manifestPayload,
            maximumUncompressedBytes: 64 * 1024 * 1024
        )
        SteamDiagnosticLog.shared.append("\(sourceName): parsing manifest payload; bytes=\(manifestBytes.count).")
        if sourceName == "Supply Station" {
            print("LIVE SUPPLY STATION UGC stage: manifest_payload_extracted, bytes=\(manifestBytes.count).")
        }
        let downloadedManifest: SteamDepotManifest
        do {
            downloadedManifest = try SteamDepotManifestParser.parse(manifestBytes)
            SteamDiagnosticLog.shared.append("\(sourceName): manifest parsed; files=\(downloadedManifest.files.count), filenamesEncrypted=\(downloadedManifest.filenamesEncrypted).")
            if sourceName == "Supply Station" {
                print("LIVE SUPPLY STATION UGC stage: manifest_parse_succeeded, files=\(downloadedManifest.files.count), filenamesEncrypted=\(downloadedManifest.filenamesEncrypted).")
            }
        } catch let error as SteamDepotManifestError {
            SteamDiagnosticLog.shared.append("\(sourceName): manifest parse failed; category=\(Self.manifestDiagnosticCategory(error)).")
            if sourceName == "Supply Station" {
                print("LIVE SUPPLY STATION UGC stage_failed: stage=manifest_parse, category=\(Self.manifestDiagnosticCategory(error)).")
            }
            throw error
        }
        guard downloadedManifest.depotID == depotID,
              downloadedManifest.manifestID == manifestID else {
            throw SteamContentDirectoryError.invalidResponse
        }

        try Task.checkCancellation()
        await progress?(.init(phase: .decryptingManifest, completedUnits: 0, totalUnits: 0))
        let manifest: SteamDepotManifest
        do {
            manifest = try downloadedManifest.preparingForDownload(depotKey: depotKey)
            SteamDiagnosticLog.shared.append("\(sourceName): manifest preparation succeeded; files=\(manifest.files.count), uniqueChunks=\(manifest.uniqueChunks.count).")
            if sourceName == "Supply Station" {
                print("LIVE SUPPLY STATION UGC stage: manifest_preparation_succeeded, files=\(manifest.files.count), uniqueChunks=\(manifest.uniqueChunks.count), depotKeyPresent=\(depotKey != nil).")
            }
        } catch let error as SteamDepotManifestError {
            SteamDiagnosticLog.shared.append("\(sourceName): manifest preparation failed; category=\(Self.manifestDiagnosticCategory(error)).")
            if sourceName == "Supply Station" {
                print("LIVE SUPPLY STATION UGC stage_failed: stage=manifest_preparation, category=\(Self.manifestDiagnosticCategory(error)), depotKeyPresent=\(depotKey != nil).")
            }
            throw error
        }

        // A file may legitimately span hundreds or thousands of SteamPipe chunks.
        // Bound each file by the configured aggregate output budget instead of an
        // unrelated 256 MiB cap; the download itself uses the disk-backed writer.
        let maximumFileBytes = Int(exactly: maximumTotalOutputBytes) ?? Int.max
        let totalOutputBytes = try SteamDepotFileWriter.validateOutputBudget(
            files: manifest.files,
            maximumTotalOutputBytes: maximumTotalOutputBytes,
            maximumFileBytes: maximumFileBytes
        )

        var totalDecodedBytes: UInt64 = 0
        for chunk in manifest.uniqueChunks {
            try Task.checkCancellation()
            let (next, overflow) = totalDecodedBytes.addingReportingOverflow(UInt64(chunk.uncompressedLength))
            guard !overflow, next <= maximumTotalDecodedBytes else {
                throw SteamDepotManifestError.sectionTooLarge(
                    next > UInt64(Int.max) ? Int.max : Int(next)
                )
            }
            totalDecodedBytes = next
        }

        let availableBytes: UInt64
        do {
            availableBytes = try SteamDepotStorageBudget.availableCapacity(at: outputDirectory.deletingLastPathComponent())
        } catch {
            throw SteamContentDirectoryError.storageCapacityUnavailable
        }
        let requiredBytes = try SteamDepotStorageBudget.validate(
            decodedChunkBytes: totalDecodedBytes,
            totalOutputBytes: totalOutputBytes,
            availableBytes: availableBytes
        )
        let largestFileBytes = manifest.files
            .filter(\.isRegularFile)
            .map(\.size)
            .max() ?? 0
        SteamDiagnosticLog.shared.append(
            "\(sourceName): storage preflight passed; files=\(manifest.files.filter(\.isRegularFile).count), uniqueChunks=\(manifest.uniqueChunks.count), largestFileBytes=\(largestFileBytes), totalOutputBytes=\(totalOutputBytes), decodedChunkBytes=\(totalDecodedBytes), availableBytes=\(availableBytes), requiredWithReserveBytes=\(requiredBytes), perFileLimitBytes=\(maximumFileBytes)."
        )
        if sourceName == "Supply Station" {
            print(
                "LIVE SUPPLY STATION UGC stage: storage_preflight_succeeded, largestFileBytes=\(largestFileBytes), totalOutputBytes=\(totalOutputBytes), decodedChunkBytes=\(totalDecodedBytes), availableBytes=\(availableBytes), requiredWithReserveBytes=\(requiredBytes)."
            )
        }

        let chunkStoreDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkshopChunks-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: chunkStoreDirectory,
            withIntermediateDirectories: false
        )
        defer { try? FileManager.default.removeItem(at: chunkStoreDirectory) }

        await progress?(.init(
            phase: .downloadingChunks,
            completedUnits: 0,
            totalUnits: manifest.uniqueChunks.count
        ))

        for (index, chunk) in manifest.uniqueChunks.enumerated() {
            try Task.checkCancellation()
            SteamDiagnosticLog.shared.append("\(sourceName): downloading chunk \(index + 1)/\(manifest.uniqueChunks.count).")
            let encrypted = try await fetchChunk(chunk.idHex)
            try Task.checkCancellation()

            let decoded = try SteamDepotChunkProcessor.decode(
                encrypted,
                depotKey: depotKey,
                chunk: chunk,
                maximumOutputBytes: maximumChunkBytes
            )
            SteamDiagnosticLog.shared.append("\(sourceName): chunk \(index + 1) decoded and integrity-checked; bytes=\(decoded.data.count).")
            guard chunk.id.count == 20 else {
                throw SteamDepotManifestError.invalidFile("invalid chunk identifier")
            }
            let chunkFileURL = chunkStoreDirectory.appendingPathComponent(chunk.idHex, isDirectory: false)
            try decoded.data.write(to: chunkFileURL, options: .atomic)
            await progress?(.init(
                phase: .downloadingChunks,
                completedUnits: index + 1,
                totalUnits: manifest.uniqueChunks.count
            ))
        }

        try Task.checkCancellation()
        let regularOutputFileCount = manifest.files.filter { $0.isRegularFile }.count
        await progress?(.init(
            phase: .assemblingFiles,
            completedUnits: 0,
            totalUnits: regularOutputFileCount
        ))
        SteamDiagnosticLog.shared.append("\(sourceName): assembling \(regularOutputFileCount) regular output files.")
        let savedURLs = try SteamDepotFileWriter.writeAll(
            files: manifest.files,
            chunkDirectoryURL: chunkStoreDirectory,
            to: outputDirectory,
            maximumFileBytes: maximumFileBytes,
            cancellationCheck: { try Task.checkCancellation() }
        )
        await progress?(.init(
            phase: .completed,
            completedUnits: savedURLs.count,
            totalUnits: savedURLs.count
        ))
        SteamDiagnosticLog.shared.append("\(sourceName): completed successfully; savedFiles=\(savedURLs.count), appID=\(appID).")
        return savedURLs
    }
}
