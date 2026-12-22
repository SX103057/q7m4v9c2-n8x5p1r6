import Foundation

enum WorkshopDownloadPhase: Equatable, Sendable {
    case resolvingItemDetails
    case resolvingWorkshopDepot
    case requestingManifestAuthorization
    case downloadingManifest
    case requestingDepotKey
    case decryptingManifest
    case downloadingChunks
    case downloadingDirectFile
    case assemblingFiles
    case completed

    var title: String {
        switch self {
        case .resolvingItemDetails: return "正在查询队列中的 Steam 条目"
        case .resolvingWorkshopDepot: return "正在读取 Steam Workshop depot 配置"
        case .requestingManifestAuthorization: return "正在请求 Steam 下载授权"
        case .downloadingManifest: return "正在获取下载清单"
        case .requestingDepotKey: return "正在请求内容解密密钥"
        case .decryptingManifest: return "正在处理文件清单"
        case .downloadingChunks: return "正在下载并校验数据块"
        case .downloadingDirectFile: return "正在下载文件"
        case .assemblingFiles: return "正在组装文件并验证 SHA-1"
        case .completed: return "下载完成"
        }
    }
}

struct WorkshopDownloadProgress: Equatable, Sendable {
    let phase: WorkshopDownloadPhase
    var completedUnits: Int = 0
    var totalUnits: Int = 0
    var bytesReceived: Int64 = 0
    var expectedBytes: Int64?

    var fractionCompleted: Double? {
        if phase == .completed { return 1 }
        if phase == .assemblingFiles { return nil }
        if phase == .downloadingDirectFile {
            guard let expectedBytes, expectedBytes > 0 else { return nil }
            return min(1, max(0, Double(bytesReceived) / Double(expectedBytes)))
        }
        guard totalUnits > 0 else { return nil }
        return min(1, max(0, Double(completedUnits) / Double(totalUnits)))
    }

    var detail: String {
        switch phase {
        case .downloadingChunks:
            return totalUnits > 0
                ? "已完成 \(completedUnits) / \(totalUnits) 个数据块"
                : "清单中没有需要下载的数据块"
        case .downloadingDirectFile:
            let received = ByteCountFormatter.string(fromByteCount: bytesReceived, countStyle: .file)
            if let expectedBytes, expectedBytes > 0 {
                let expected = ByteCountFormatter.string(fromByteCount: expectedBytes, countStyle: .file)
                return "已接收 \(received) / \(expected)"
            }
            return "已接收 \(received)；服务器未提供总大小"
        case .assemblingFiles:
            return "正在安全组装并校验 \(totalUnits) 个文件；此阶段显示处理状态而非估算百分比"
        case .completed:
            return "所有文件已完成校验并保存"
        default:
            return phase.title
        }
    }
}

enum DirectDownloadError: Error, LocalizedError {
    case sizeLimitExceeded(maximumBytes: Int64)
    case invalidOutputDirectory
    case insecureURL
    case redirectRejected
    case partialContentNotSupported
    case fileSizeMismatch(expected: Int64, actual: Int64)

    var errorDescription: String? {
        switch self {
        case .sizeLimitExceeded(let maximumBytes):
            return "普通直链下载超过大小限制（上限：\(maximumBytes) 字节）。"
        case .invalidOutputDirectory:
            return "下载目录名称无效，已停止写入。"
        case .insecureURL:
            return "此下载来源要求 HTTPS 地址，已停止请求。"
        case .redirectRejected:
            return "下载服务器尝试跳转到其他来源，已阻止以免泄露临时授权参数。"
        case .partialContentNotSupported:
            return "下载服务器返回了部分内容（HTTP 206）；当前不支持分段直链，已停止保存。"
        case .fileSizeMismatch(let expected, let actual):
            return "下载文件大小与来源声明不一致（应为 \(expected) 字节，实际收到 \(actual) 字节），已丢弃文件。"
        }
    }
}


enum DownloadRedirectPolicy: Sendable {
    /// Preserves existing unrestricted behavior for explicitly trusted callers only.
    case allowAny
    /// Allows cross-host CDN redirects, but never permits an HTTP URL or HTTPS-to-HTTP downgrade.
    case httpsOnly
    /// Only allows HTTPS redirects that remain on the exact same host and effective port.
    case sameOriginHTTPS

    func allowsRedirect(from source: URL, to destination: URL) -> Bool {
        switch self {
        case .allowAny:
            return true
        case .httpsOnly:
            return Self.isHTTPS(source) && Self.isHTTPS(destination)
        case .sameOriginHTTPS:
            guard Self.isHTTPS(source), Self.isHTTPS(destination),
                  let sourceHost = source.host?.lowercased(),
                  let destinationHost = destination.host?.lowercased() else {
                return false
            }
            return sourceHost == destinationHost
                && Self.effectivePort(source) == Self.effectivePort(destination)
        }
    }

    func acceptsInitialURL(_ url: URL) -> Bool {
        switch self {
        case .allowAny:
            return true
        case .httpsOnly, .sameOriginHTTPS:
            return Self.isHTTPS(url) && url.host?.isEmpty == false
        }
    }

    private static func isHTTPS(_ url: URL) -> Bool {
        guard let components = URLComponents(
            url: url,
            resolvingAgainstBaseURL: false
        ) else {
            return false
        }
        return components.scheme?.lowercased() == "https"
            && components.host?.isEmpty == false
            && components.user == nil
            && components.password == nil
    }

    private static func effectivePort(_ url: URL) -> Int {
        if let port = url.port { return port }
        return url.scheme?.lowercased() == "https" ? 443 : 80
    }
}

private final class DownloadProgressDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let handler: @MainActor @Sendable (Int64, Int64?) -> Void
    private let fileManager: FileManager
    private let downloadsDirectory: URL
    private let stagingFileURL: URL
    private let suggestedFileName: String?
    private let fallbackFileName: String
    private let maximumBytes: Int64
    private let expectedFileSizeBytes: Int64?
    private let initialURL: URL
    private let redirectPolicy: DownloadRedirectPolicy
    private let lock = NSLock()

    private var fileHandle: FileHandle?
    private var receivedBytes: Int64 = 0
    private var expectedBytes: Int64?
    private var httpResponse: HTTPURLResponse?
    private var continuation: CheckedContinuation<URL, Error>?
    private var completedResult: Result<URL, Error>?
    private var storedError: Error?

    init(
        fileManager: FileManager,
        downloadsDirectory: URL,
        stagingFileURL: URL,
        fileHandle: FileHandle,
        suggestedFileName: String?,
        fallbackFileName: String,
        maximumBytes: Int64,
        expectedFileSizeBytes: Int64?,
        initialURL: URL,
        redirectPolicy: DownloadRedirectPolicy,
        handler: @escaping @MainActor @Sendable (Int64, Int64?) -> Void
    ) {
        self.fileManager = fileManager
        self.downloadsDirectory = downloadsDirectory
        self.stagingFileURL = stagingFileURL
        self.fileHandle = fileHandle
        self.suggestedFileName = suggestedFileName
        self.fallbackFileName = fallbackFileName
        self.maximumBytes = maximumBytes
        self.expectedFileSizeBytes = expectedFileSizeBytes
        self.initialURL = initialURL
        self.redirectPolicy = redirectPolicy
        self.handler = handler
        super.init()
    }

    func install(_ continuation: CheckedContinuation<URL, Error>) {
        lock.lock()
        let result = completedResult
        if result != nil {
            completedResult = nil
        } else {
            self.continuation = continuation
        }
        lock.unlock()

        // A very fast response can finish before the continuation is installed.
        if let result {
            continuation.resume(with: result)
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let destinationURL = request.url else {
            record(error: DirectDownloadError.redirectRejected)
            completionHandler(nil)
            return
        }
        let sourceURL = task.currentRequest?.url ?? task.originalRequest?.url ?? initialURL
        guard redirectPolicy.allowsRedirect(from: sourceURL, to: destinationURL) else {
            record(error: DirectDownloadError.redirectRejected)
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let response = response as? HTTPURLResponse else {
            record(error: WorkshopSourceError.invalidResponse)
            completionHandler(.cancel)
            return
        }
        if response.statusCode == 206 {
            record(error: DirectDownloadError.partialContentNotSupported)
            completionHandler(.cancel)
            return
        }
        guard (200..<300).contains(response.statusCode) else {
            record(error: WorkshopSourceError.httpStatus(response.statusCode))
            completionHandler(.cancel)
            return
        }

        let expected = response.expectedContentLength > 0 ? response.expectedContentLength : nil
        if let expectedFileSizeBytes, let expected, expected != expectedFileSizeBytes {
            record(error: DirectDownloadError.fileSizeMismatch(expected: expectedFileSizeBytes, actual: expected))
            completionHandler(.cancel)
            return
        }
        if let expected, expected > maximumBytes {
            record(error: DirectDownloadError.sizeLimitExceeded(maximumBytes: maximumBytes))
            completionHandler(.cancel)
            return
        }

        lock.lock()
        httpResponse = response
        expectedBytes = expected
        lock.unlock()

        Task { @MainActor [handler] in
            handler(0, expected)
        }
        completionHandler(.allow)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive data: Data
    ) {
        var progressValue: (Int64, Int64?)?
        var shouldCancel = false

        lock.lock()
        if storedError != nil {
            shouldCancel = true
        } else {
            let incomingBytes = Int64(data.count)
            let (nextTotal, overflow) = receivedBytes.addingReportingOverflow(incomingBytes)
            if overflow || nextTotal > maximumBytes {
                storedError = DirectDownloadError.sizeLimitExceeded(maximumBytes: maximumBytes)
                shouldCancel = true
            } else if let fileHandle {
                do {
                    // Reject a callback before writing any bytes that exceed the configured cap.
                    try fileHandle.write(contentsOf: data)
                    receivedBytes = nextTotal
                    progressValue = (receivedBytes, expectedBytes)
                } catch {
                    storedError = error
                    shouldCancel = true
                }
            } else {
                storedError = WorkshopSourceError.invalidResponse
                shouldCancel = true
            }
        }
        lock.unlock()

        if shouldCancel {
            dataTask.cancel()
        } else if let progressValue {
            Task { @MainActor [handler] in
                handler(progressValue.0, progressValue.1)
            }
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        lock.lock()
        let handle = fileHandle
        fileHandle = nil
        let response = httpResponse
        let actualBytes = receivedBytes
        lock.unlock()

        var closeError: Error?
        do {
            try handle?.close()
        } catch {
            closeError = error
        }

        lock.lock()
        let transferFailure = storedError ?? error ?? closeError
        lock.unlock()
        let failure: Error?
        if let transferFailure {
            failure = transferFailure
        } else if let expectedFileSizeBytes, actualBytes != expectedFileSizeBytes {
            failure = DirectDownloadError.fileSizeMismatch(
                expected: expectedFileSizeBytes,
                actual: actualBytes
            )
        } else {
            failure = nil
        }

        let result: Result<URL, Error>
        if let failure {
            try? fileManager.removeItem(at: stagingFileURL)
            result = .failure(failure)
        } else if response != nil {
            do {
                let candidateName = suggestedFileName
                    ?? response?.suggestedFilename
                    ?? fallbackFileName
                let safeName = URL(fileURLWithPath: candidateName)
                    .lastPathComponent
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let finalName = safeName.isEmpty ? UUID().uuidString : safeName
                let destinationURL = Self.uniqueDestination(
                    for: finalName,
                    in: downloadsDirectory,
                    fileManager: fileManager
                )
                try fileManager.moveItem(at: stagingFileURL, to: destinationURL)
                result = .success(destinationURL)
            } catch {
                try? fileManager.removeItem(at: stagingFileURL)
                result = .failure(error)
            }
        } else {
            try? fileManager.removeItem(at: stagingFileURL)
            result = .failure(WorkshopSourceError.invalidResponse)
        }
        complete(result)
    }

    private func record(error: Error) {
        lock.lock()
        if storedError == nil { storedError = error }
        lock.unlock()
    }

    private func complete(_ result: Result<URL, Error>) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        if continuation == nil {
            completedResult = result
        }
        lock.unlock()
        continuation?.resume(with: result)
    }

    private static func uniqueDestination(
        for fileName: String,
        in directory: URL,
        fileManager: FileManager
    ) -> URL {
        let candidate = directory.appendingPathComponent(fileName)
        guard fileManager.fileExists(atPath: candidate.path) else {
            return candidate
        }

        let baseName = candidate.deletingPathExtension().lastPathComponent
        let fileExtension = candidate.pathExtension
        let uniqueName = fileExtension.isEmpty
            ? "\(baseName)-\(UUID().uuidString)"
            : "\(baseName)-\(UUID().uuidString).\(fileExtension)"
        return directory.appendingPathComponent(uniqueName)
    }
}

struct DownloadManager {
    private let session: URLSession
    private let fileManager: FileManager
    private let maximumDirectDownloadBytes: Int64

    init(
        session: URLSession = .shared,
        fileManager: FileManager = .default,
        maximumDirectDownloadBytes: Int64 = 256 * 1024 * 1024
    ) {
        self.session = session
        self.fileManager = fileManager
        self.maximumDirectDownloadBytes = max(0, maximumDirectDownloadBytes)
    }

    /// Streams the response into a bounded staging file in Documents/Downloads.
    /// This method does not bypass source authentication, access controls, or rate limits.
    func download(
        from remoteURL: URL,
        suggestedFileName: String? = nil,
        outputDirectoryName: String? = nil,
        expectedFileSizeBytes: Int64? = nil,
        redirectPolicy: DownloadRedirectPolicy = .allowAny,
        progress: (@MainActor @Sendable (WorkshopDownloadProgress) -> Void)? = nil
    ) async throws -> URL {
        try Task.checkCancellation()
        guard redirectPolicy.acceptsInitialURL(remoteURL) else {
            throw DirectDownloadError.insecureURL
        }
        SteamDiagnosticLog.shared.append("Direct download engine: staging download started.")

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
        try DownloadOutputDirectoryCleanup.ensureDownloadsDirectory(downloadsDirectory)
        let destinationDirectory: URL
        if let outputDirectoryName {
            guard !outputDirectoryName.isEmpty,
                  outputDirectoryName != ".",
                  outputDirectoryName != "..",
                  outputDirectoryName.utf8.count <= 255,
                  URL(fileURLWithPath: outputDirectoryName).lastPathComponent == outputDirectoryName,
                  !outputDirectoryName.contains("/"),
                  !outputDirectoryName.contains("\\") else {
                throw DirectDownloadError.invalidOutputDirectory
            }
            destinationDirectory = downloadsDirectory.appendingPathComponent(
                outputDirectoryName,
                isDirectory: true
            )
            guard DownloadOutputDirectoryCleanup.isRealDirectory(at: destinationDirectory) else {
                throw DirectDownloadError.invalidOutputDirectory
            }
        } else {
            destinationDirectory = downloadsDirectory
        }

        let stagingFileURL = destinationDirectory.appendingPathComponent(
            ".workshop-download-\(UUID().uuidString).part"
        )
        guard fileManager.createFile(atPath: stagingFileURL.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }

        let fileHandle: FileHandle
        do {
            fileHandle = try FileHandle(forWritingTo: stagingFileURL)
        } catch {
            try? fileManager.removeItem(at: stagingFileURL)
            throw error
        }

        let progressDelegate = DownloadProgressDelegate(
            fileManager: fileManager,
            downloadsDirectory: destinationDirectory,
            stagingFileURL: stagingFileURL,
            fileHandle: fileHandle,
            suggestedFileName: suggestedFileName,
            fallbackFileName: remoteURL.lastPathComponent,
            maximumBytes: maximumDirectDownloadBytes,
            expectedFileSizeBytes: expectedFileSizeBytes,
            initialURL: remoteURL,
            redirectPolicy: redirectPolicy
        ) { received, expected in
            progress?(.init(
                phase: .downloadingDirectFile,
                bytesReceived: received,
                expectedBytes: expected
            ))
        }

        // Keep the task-specific delegate alive until its continuation resolves.
        defer { withExtendedLifetime(progressDelegate) {} }

        let task = session.dataTask(with: URLRequest(url: remoteURL))
        task.delegate = progressDelegate

        let destinationURL = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                progressDelegate.install(continuation)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }

        do {
            try Task.checkCancellation()
            SteamDiagnosticLog.shared.append("Direct download engine: transfer completed and file committed.")
            await progress?(.init(
                phase: .completed,
                completedUnits: 1,
                totalUnits: 1
            ))
            return destinationURL
        } catch {
            try? fileManager.removeItem(at: destinationURL)
            throw error
        }
    }
}
