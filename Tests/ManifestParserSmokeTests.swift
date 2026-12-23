import Foundation
import Darwin

private final class SupplyStationCapturedRequests {
    private let lock = NSLock()
    private var storage: [URLRequest] = []

    func append(_ request: URLRequest) {
        lock.lock()
        storage.append(request)
        lock.unlock()
    }

    func snapshot() -> [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

private final class SupplyStationMockURLProtocol: URLProtocol {
    static let lock = NSLock()
    static var responder: ((URLRequest) -> (Int, Data))?
    static var delayedPaths: Set<String> = []
    static var stopObservedPaths: [String] = []

    private let stateLock = NSLock()
    private var isStopped = false

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let responder = Self.responder
        let shouldDelay = request.url.map { Self.delayedPaths.contains($0.path) } ?? false
        Self.lock.unlock()
        guard let responder else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let (status, data) = responder(request)
        guard let url = request.url,
              let response = HTTPURLResponse(
                url: url,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": String(data.count), "Content-Type": "application/json"]
              ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        if shouldDelay {
            DispatchQueue.global().asyncAfter(deadline: .now() + 10) { [weak self] in
                self?.complete(response: response, data: data)
            }
        } else {
            complete(response: response, data: data)
        }
    }

    private func complete(response: HTTPURLResponse, data: Data) {
        stateLock.lock()
        let stopped = isStopped
        stateLock.unlock()
        guard !stopped else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        stateLock.lock()
        isStopped = true
        stateLock.unlock()
        Self.lock.lock()
        Self.stopObservedPaths.append(request.url?.path ?? "")
        Self.lock.unlock()
    }
}

private struct SteamCDNRedirectMockResponse {
    let statusCode: Int
    let headers: [String: String]
    let body: Data
}

private final class SteamCDNRedirectMockURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var responder: ((URLRequest) -> SteamCDNRedirectMockResponse)?
    private static var requestedURLs: [String] = []

    static func configure(_ nextResponder: @escaping (URLRequest) -> SteamCDNRedirectMockResponse) {
        lock.lock()
        responder = nextResponder
        requestedURLs = []
        lock.unlock()
    }

    static func recordedURLs() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return requestedURLs
    }

    static func reset() {
        lock.lock()
        responder = nil
        requestedURLs = []
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let responder = Self.responder
        if let url = request.url {
            Self.requestedURLs.append(url.absoluteString)
        }
        Self.lock.unlock()

        guard let responder,
              let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }

        let stub = responder(request)
        var headers = stub.headers
        headers["Content-Length"] = String(stub.body.count)
        guard let response = HTTPURLResponse(
            url: url,
            statusCode: stub.statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }

        if (300..<400).contains(stub.statusCode),
           let location = headers.first(where: {
               $0.key.caseInsensitiveCompare("Location") == .orderedSame
           })?.value,
           let destination = URL(string: location, relativeTo: url)?.absoluteURL {
            client?.urlProtocol(
                self,
                wasRedirectedTo: URLRequest(url: destination),
                cacheStoragePolicy: .notAllowed
            )
            return
        }

        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: stub.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class SupplyStationTestFileManager: FileManager {
    let testDocumentsURL: URL

    init(documentsURL: URL) {
        self.testDocumentsURL = documentsURL
        super.init()
    }

    override func url(
        for directory: SearchPathDirectory,
        in domain: SearchPathDomainMask,
        appropriateFor url: URL?,
        create shouldCreate: Bool
    ) throws -> URL {
        guard directory == .documentDirectory else {
            return try super.url(for: directory, in: domain, appropriateFor: url, create: shouldCreate)
        }
        if shouldCreate {
            try createDirectory(at: testDocumentsURL, withIntermediateDirectories: true)
        }
        return testDocumentsURL
    }
}

@main
enum ManifestParserSmokeTests {
    private static let liveSupplyStationMaximumOutputBytes: UInt64 = 32 * 1024 * 1024
    private static let liveSupplyStationMaximumChunkBytes = 8 * 1024 * 1024

    static func main() async throws {
        try runSmokeTest("testValidManifestAndUnknownFields") { try testValidManifestAndUnknownFields() }
        try runSmokeTest("testSteamAES256ECBVector") { try testSteamAES256ECBVector() }
        try runSmokeTest("testVZstdDecompressionAndAdler32") { try testVZstdDecompressionAndAdler32() }
        try runSmokeTest("testVZstdRejectsCorruptionAndWrongLength") { try testVZstdRejectsCorruptionAndWrongLength() }
        try runSmokeTest("testVZipDecompressionAndAdler32") { try testVZipDecompressionAndAdler32() }
        try runSmokeTest("testVZipRejectsCorruptionAndWrongLength") { try testVZipRejectsCorruptionAndWrongLength() }
        try runSmokeTest("testRawChunkDecodeAndChecksum") { try testRawChunkDecodeAndChecksum() }
        try runSmokeTest("testEncryptedManifestFilenameDecryption") { try testEncryptedManifestFilenameDecryption() }
        try runSmokeTest("testFileAssemblyAndSHA1") { try testFileAssemblyAndSHA1() }
        try runSmokeTest("testFileAssemblyRejectsInvalidChunks") { try testFileAssemblyRejectsInvalidChunks() }
        try runSmokeTest("testVerifiedFileWriterAndCollisionProtection") { try testVerifiedFileWriterAndCollisionProtection() }
        try runSmokeTest("testTransactionalDepotWriter") { try testTransactionalDepotWriter() }
        try runSmokeTest("testDiskBackedDepotWriter") { try testDiskBackedDepotWriter() }
        try runSmokeTest("testManifestDirectoryEntries") { try testManifestDirectoryEntries() }
        try runSmokeTest("testDepotDownloadProgressValues") { try testDepotDownloadProgressValues() }
        try runSmokeTest("testDownloadHistoryStore") { try testDownloadHistoryStore() }
        try runSmokeTest("testDownloadHistoryDeletionRecovery") { try testDownloadHistoryDeletionRecovery() }
        try runSmokeTest("testDownloadPrerequisiteResolver") { try testDownloadPrerequisiteResolver() }
        try await runAsyncSmokeTest("testWorkshopPrerequisiteGraphExpansion") { try await testWorkshopPrerequisiteGraphExpansion() }
        try await runAsyncSmokeTest("testWorkshopPrerequisiteGraphGlobalDeadline") { try await testWorkshopPrerequisiteGraphGlobalDeadline() }
        try runSmokeTest("testDownloadHistoryLegacyVersionCompatibility") { try testDownloadHistoryLegacyVersionCompatibility() }
        try runSmokeTest("testDownloadHistoryRevisionTokens") { try testDownloadHistoryRevisionTokens() }
        try runSmokeTest("testDownloadArchiveExportRegistry") { try testDownloadArchiveExportRegistry() }
        try runSmokeTest("testLiveSupplyStationProbeBounds") { try testLiveSupplyStationProbeBounds() }
        try runSmokeTest("testLiveProbeOutputCleanup") { try testLiveProbeOutputCleanup() }
        try runSmokeTest("testDownloadArchiveExporter") { try testDownloadArchiveExporter() }
        try runSmokeTest("testDownloadTaskStore") { try testDownloadTaskStore() }
        try runSmokeTest("testDownloadTaskCompletionRecovery") { try testDownloadTaskCompletionRecovery() }
        try runSmokeTest("testCompletedTaskHistoryMatchesSource") { try testCompletedTaskHistoryMatchesSource() }
        try runSmokeTest("testDownloadOutputDirectoryCleanup") { try testDownloadOutputDirectoryCleanup() }
        try runSmokeTest("testPrerequisiteDownloadPlanStore") { try testPrerequisiteDownloadPlanStore() }
        try await runAsyncSmokeTest("testDownloadTaskExecutorRegistry") { try await testDownloadTaskExecutorRegistry() }
        try await runAsyncSmokeTest("testSteamHandlerRejectsInvalidTasksBeforeNetwork") { try await testSteamHandlerRejectsInvalidTasksBeforeNetwork() }
        try runSmokeTest("testDownloadTaskExecutionErrors") { try testDownloadTaskExecutionErrors() }
        try runSmokeTest("testWorkshopLocalizedDescriptionFallback") { try testWorkshopLocalizedDescriptionFallback() }
        try runSmokeTest("testWorkshopRequiredItemsParser") { try testWorkshopRequiredItemsParser() }
        try runSmokeTest("testSteamWorkshopItemInputParsing") { try testSteamWorkshopItemInputParsing() }
        try runSmokeTest("testSteamAppInfoWorkshopDepotParser") { try testSteamAppInfoWorkshopDepotParser() }
        try runSmokeTest("testSteamPICSRequestAndResponseParsing") { try testSteamPICSRequestAndResponseParsing() }
        try runSmokeTest("testSteamCMPublishedFileVersionProtocol") { try testSteamCMPublishedFileVersionProtocol() }
        try runSmokeTest("testSteamQRCodeAuthenticationProtocol") { try testSteamQRCodeAuthenticationProtocol() }
        try runSmokeTest("testSteamCMDeadlineRemainingTime") { try testSteamCMDeadlineRemainingTime() }
        try runSmokeTest("testUnsafePathsAreRejected") { try testUnsafePathsAreRejected() }
        try runSmokeTest("testTruncatedManifestIsRejected") { try testTruncatedManifestIsRejected() }
        try runSmokeTest("testCDNManifestCandidateURLs") { try testCDNManifestCandidateURLs() }
        try await runAsyncSmokeTest("testSteamCDNRedirectHandling") { try await testSteamCDNRedirectHandling() }
        try runSmokeTest("testCDNDirectoryResponseDecoding") { try testCDNDirectoryResponseDecoding() }
        try runSmokeTest("testCDNAuthQueryPreserved") { try testCDNAuthQueryPreserved() }
        try runSmokeTest("testSteamCMPacketRoundTripAndAnonymousFields") { try testSteamCMPacketRoundTripAndAnonymousFields() }
        try runSmokeTest("testSteamCMServiceConnectionCandidates") { try testSteamCMServiceConnectionCandidates() }
        try runSmokeTest("testSteamDepotKeyRequestPacket") { try testSteamDepotKeyRequestPacket() }
        try runSmokeTest("testManifestAccessDeniedMessage") { try testManifestAccessDeniedMessage() }
        try runSmokeTest("testWorkshopBrowseParserLegacyHTML") { try testWorkshopBrowseParserLegacyHTML() }
        try runSmokeTest("testWorkshopBrowseParserValveSSR") { try testWorkshopBrowseParserValveSSR() }
        try runSmokeTest("testWorkshopBrowseParserPaginationBoundaries") { try testWorkshopBrowseParserPaginationBoundaries() }
        try runSmokeTest("testWorkshopDescriptionBBCodeFormatting") { try testWorkshopDescriptionBBCodeFormatting() }
        try runSmokeTest("testWorkshopBrowseParserTags") { try testWorkshopBrowseParserTags() }
        try runSmokeTest("testWorkshopBrowseSortParameters") { try testWorkshopBrowseSortParameters() }
        try runSmokeTest("testWorkshopDescriptionHTMLFormatting") { try testWorkshopDescriptionHTMLFormatting() }
        try runSmokeTest("testWorkshopOutputDirectoryName") { try testWorkshopOutputDirectoryName() }
        try runSmokeTest("testDiagnosticLogRedaction") { try testDiagnosticLogRedaction() }
        try runSmokeTest("testSteamWorkshopTransportErrorMessages") { try testSteamWorkshopTransportErrorMessages() }
        try runSmokeTest("testSupplyStationDescriptorFixtures") { try testSupplyStationDescriptorFixtures() }
        try runSmokeTest("testDirectDownloadRedirectPolicy") { try testDirectDownloadRedirectPolicy() }
        try runSmokeTest("testSupplyStationAPIRequestURLs") { try testSupplyStationAPIRequestURLs() }
        try runSmokeTest("testSupplyStationCatalogRequestURLs") { try testSupplyStationCatalogRequestURLs() }
        try runSmokeTest("testSupplyStationCatalogPageParsing") { try testSupplyStationCatalogPageParsing() }
        try runSmokeTest("testSteamWorkshopPreviewURLBatchParser") { try testSteamWorkshopPreviewURLBatchParser() }
        try runSmokeTest("testSteamWorkshopPreviewFallbackMerge") { try testSteamWorkshopPreviewFallbackMerge() }
        try runSmokeTest("testSupplyStationTokenIntegerExpiry") { try testSupplyStationTokenIntegerExpiry() }
        try runSmokeTest("testSupplyStationDownloadSessionPaths") { try testSupplyStationDownloadSessionPaths() }
        try runSmokeTest("testSupplyStationDescriptorRefreshIdentity") { try testSupplyStationDescriptorRefreshIdentity() }
        try runSmokeTest("testSupplyStationTokenCacheExpiry") { try testSupplyStationTokenCacheExpiry() }
        try await runAsyncSmokeTest("testSupplyStationUGCSessionRefreshesCDNToken") { try await testSupplyStationUGCSessionRefreshesCDNToken() }
        try await runAsyncSmokeTest("testSupplyStationUGCHandlerEndToEndWithMockHTTP") { try await testSupplyStationUGCHandlerEndToEndWithMockHTTP() }
        try await runAsyncSmokeTest("testSupplyStationUGCRejectsContentChangeDuringRefresh") { try await testSupplyStationUGCRejectsContentChangeDuringRefresh() }
        try await runAsyncSmokeTest("testSupplyStationUGCHandlerCancelsInFlightChunkRequest") { try await testSupplyStationUGCHandlerCancelsInFlightChunkRequest() }
        try await runAsyncSmokeTest("testSupplyStationUGCHandlerCleansUpFailedChunkTransfer") { try await testSupplyStationUGCHandlerCleansUpFailedChunkTransfer() }
        try runSmokeTest("testSupplyStationAutomaticTaskMode") { try testSupplyStationAutomaticTaskMode() }
        try await runAsyncSmokeTest("testSupplyStationHandlerRejectsInvalidTasksBeforeNetwork") { try await testSupplyStationHandlerRejectsInvalidTasksBeforeNetwork() }
        try await runAsyncSmokeTest("testSupplyStationDirectHandlerEndToEndWithMockHTTP") { try await testSupplyStationDirectHandlerEndToEndWithMockHTTP() }
        try await runAsyncSmokeTest("testSupplyStationDirectHandlerCleansUpFailedHTTPTransfer") { try await testSupplyStationDirectHandlerCleansUpFailedHTTPTransfer() }

        try runSmokeTest("testSteamCMPublishedFileDetailsParser") { try testSteamCMPublishedFileDetailsParser() }
        try runSmokeTest("testSteamCMWorkshopQueryRequestAndResponse") { try testSteamCMWorkshopQueryRequestAndResponse() }
        try runSmokeTest("testSteamCMRejectsMalformedInput") { try testSteamCMRejectsMalformedInput() }
        try runSmokeTest("testSteamCMMultiExpansion") { try testSteamCMMultiExpansion() }
        try runSmokeTest("testManifestZIPStoredAndDeflated") { try testManifestZIPStoredAndDeflated() }
        try runSmokeTest("testManifestZIPRejectsCorruptCRC") { try testManifestZIPRejectsCorruptCRC() }
        try runSmokeTest("testManifestZIPRejectsMultipleEntries") { try testManifestZIPRejectsMultipleEntries() }

        print("Steam depot parsing, AppInfo/PICS fixtures, chunk decoding, disk-backed cancellable writers, download progress, persistent multi-source history, persistent FIFO task selection and removal, localized Workshop descriptions, CDN/CM protocol, Steam browse relevance/sort, recursive Workshop prerequisites with total-deadline bounds, Supply Station catalog, UGC CDN token refresh, end-to-end file assembly and content-version refresh protection, in-flight cancellation, diagnostic redaction, contextual Steam transport errors and ZIP: 89 smoke tests passed")

        if CommandLine.arguments.contains("--live-directory-probe") {
            try await runLiveDirectoryProbe()
        }
        if CommandLine.arguments.contains("--live-anonymous-cm-manifest-probe") {
            try await runLiveAnonymousCMManifestProbe()
        }
        if CommandLine.arguments.contains("--live-sts2-manifest-authorization-probe") {
            try await runLiveSTS2ManifestAuthorizationProbe()
        }
        if CommandLine.arguments.contains("--live-sts2-workshop-browse-probe") {
            try await runLiveSTS2WorkshopBrowseProbe()
        }
        if CommandLine.arguments.contains("--live-sts2-cm-workshop-query-probe") {
            try await runLiveSTS2CMWorkshopQueryProbe()
        }
        if CommandLine.arguments.contains("--live-sts2-cm-prerequisite-probe") {
            try await runLiveSTS2CMPrerequisiteProbe()
        }
        if CommandLine.arguments.contains("--live-sts2-minty-prerequisite-probe") {
            try await runLiveSTS2MintyPrerequisiteProbe()
        }
        if CommandLine.arguments.contains("--live-pics-appinfo-probe") {
            try await runLivePICSAppInfoProbe()
        }
        if CommandLine.arguments.contains("--live-supply-station-catalog-probe") {
            await runLiveSupplyStationCatalogProbe()
        }
        if CommandLine.arguments.contains("--live-supply-station-descriptor-probe") {
            await runLiveSupplyStationDescriptorProbe()
        }
        if let publishedFileID = argumentValue(after: "--live-supply-station-ugc-download-probe") {
            await runLiveSupplyStationUGCDownloadProbe(publishedFileID: publishedFileID)
        }
        if let value = argumentValue(after: "--bounded-response-probe"),
           let url = URL(string: value) {
            try await runBoundedResponseProbe(url)
        }
        if let value = argumentValue(after: "--direct-download-probe"),
           let url = URL(string: value) {
            try await runDirectDownloadProbe(url)
        }
        if let value = argumentValue(after: "--direct-download-cancel-probe"),
           let url = URL(string: value) {
            try await runDirectDownloadCancellationProbe(url)
        }
        if let value = argumentValue(after: "--direct-download-status-probe"),
           let url = URL(string: value) {
            try await runDirectDownloadHTTPErrorProbe(url)
        }
        if let value = argumentValue(after: "--direct-download-partial-probe"),
           let url = URL(string: value) {
            try await runDirectDownloadPartialResponseProbe(url)
        }
        if let value = argumentValue(after: "--direct-download-limit-probe"),
           let url = URL(string: value) {
            try await runDirectDownloadLimitProbe(url)
        }
    }






    private static func runSmokeTest(_ name: String, _ body: () throws -> Void) throws {
        FileHandle.standardError.write(Data(("SMOKE START: " + name + "\n").utf8))
        try body()
        FileHandle.standardError.write(Data(("SMOKE PASS: " + name + "\n").utf8))
    }

    private static func runAsyncSmokeTest(_ name: String, _ body: () async throws -> Void) async throws {
        FileHandle.standardError.write(Data(("SMOKE START: " + name + "\n").utf8))
        try await body()
        FileHandle.standardError.write(Data(("SMOKE PASS: " + name + "\n").utf8))
    }

    @MainActor
    private static func testDownloadTaskExecutorRegistry() async throws {
        func makeRecord(source: WorkshopSourceKind) -> DownloadTaskRecord {
            DownloadTaskRecord(
                id: UUID(),
                queueOrder: 1,
                source: source,
                sourceItemID: source == .supplyStation ? "station-item" : "local-item",
                title: "Registry test",
                appID: nil,
                publishedFileID: nil,
                method: .other,
                createdAt: Date(),
                updatedAt: Date(),
                status: .queued,
                attempt: 1,
                errorMessage: nil
            )
        }

        let defaultRegistry = DownloadTaskExecutor()
        precondition(defaultRegistry.supports(source: .steamAnonymous))
        precondition(defaultRegistry.supports(source: .supplyStation))
        precondition(!defaultRegistry.supports(source: .importedFile))

        do {
            _ = try await defaultRegistry.execute(makeRecord(source: .supplyStation)) { _ in }
            preconditionFailure("invalid Supply Station task was accepted")
        } catch let error as DownloadTaskExecutionError {
            guard case .invalidTask = error else {
                preconditionFailure("invalid Supply Station task reached the network path")
            }
        }

        do {
            _ = try await defaultRegistry.execute(makeRecord(source: .importedFile)) { _ in }
            preconditionFailure("unregistered imported-file source was accepted")
        } catch let error as DownloadTaskExecutionError {
            guard case .sourceUnavailable(let unavailableSource) = error,
                  unavailableSource == .importedFile else {
                preconditionFailure("unregistered source produced the wrong error")
            }
        }

        let supplyResult = DownloadTaskExecutionResult(
            fileURLs: [],
            method: .other,
            statusMessage: "first supply handler"
        )
        let duplicateSupplyResult = DownloadTaskExecutionResult(
            fileURLs: [],
            method: .other,
            statusMessage: "duplicate supply handler"
        )
        let importedResult = DownloadTaskExecutionResult(
            fileURLs: [],
            method: .other,
            statusMessage: "imported handler"
        )
        let registry = DownloadTaskExecutor(
            handlers: [
                StubDownloadTaskSourceHandler(sourceKind: .supplyStation, result: supplyResult),
                StubDownloadTaskSourceHandler(sourceKind: .supplyStation, result: duplicateSupplyResult),
                StubDownloadTaskSourceHandler(sourceKind: .importedFile, result: importedResult)
            ]
        )
        precondition(registry.supports(source: .supplyStation))
        precondition(registry.supports(source: .importedFile))

        let supplyDispatch = try await registry.execute(makeRecord(source: .supplyStation)) { _ in }
        precondition(supplyDispatch.statusMessage == "first supply handler")

        let importedDispatch = try await registry.execute(makeRecord(source: .importedFile)) { _ in }
        precondition(importedDispatch.statusMessage == "imported handler")
    }

    @MainActor
    private struct StubDownloadTaskSourceHandler: DownloadTaskSourceHandler {
        let sourceKind: WorkshopSourceKind
        let result: DownloadTaskExecutionResult

        func execute(
            _ record: DownloadTaskRecord,
            progress: @escaping @MainActor @Sendable (WorkshopDownloadProgress) -> Void
        ) async throws -> DownloadTaskExecutionResult {
            guard record.source == sourceKind else {
                throw DownloadTaskExecutionError.invalidTask
            }
            return result
        }
    }

    @MainActor
    private static func testSteamHandlerRejectsInvalidTasksBeforeNetwork() async throws {
        let handler = SteamAnonymousDownloadTaskHandler()

        func makeRecord(
            source: WorkshopSourceKind = .steamAnonymous,
            sourceItemID: String = "3677098410",
            appID: String? = "646570",
            publishedFileID: String? = "3677098410",
            method: DownloadHistoryMethod = .directFile
        ) -> DownloadTaskRecord {
            DownloadTaskRecord(
                id: UUID(),
                queueOrder: 1,
                source: source,
                sourceItemID: sourceItemID,
                title: "Handler validation test",
                appID: appID,
                publishedFileID: publishedFileID,
                method: method,
                createdAt: Date(),
                updatedAt: Date(),
                status: .queued,
                attempt: 1,
                errorMessage: nil
            )
        }

        func expectInvalid(_ record: DownloadTaskRecord) async throws {
            do {
                _ = try await handler.execute(record) { _ in }
                preconditionFailure("invalid Steam task was accepted")
            } catch DownloadTaskExecutionError.invalidTask {
                // Expected; invalid records must be rejected before any network request.
            }
        }

        try await expectInvalid(makeRecord(source: .supplyStation, appID: nil, publishedFileID: nil))
        try await expectInvalid(makeRecord(appID: nil))
        try await expectInvalid(makeRecord(publishedFileID: nil))
        try await expectInvalid(makeRecord(sourceItemID: "another-item"))
        try await expectInvalid(makeRecord(appID: "not-an-app-id"))
        try await expectInvalid(makeRecord(publishedFileID: "not-a-published-file-id"))
        try await expectInvalid(makeRecord(appID: "0"))
        try await expectInvalid(makeRecord(publishedFileID: "0"))

        var reportedProgress = false
        do {
            _ = try await handler.execute(makeRecord(method: .other)) { _ in
                reportedProgress = true
            }
            preconditionFailure("unsupported method was accepted")
        } catch DownloadTaskExecutionError.unsupportedMethod {
            // Expected; unsupported methods must not trigger a Steam details lookup.
        }
        precondition(!reportedProgress, "unsupported method triggered item resolution before rejection")
    }

    private static func testDownloadTaskExecutionErrors() throws {
        precondition(DownloadTaskExecutionError.invalidTask.errorDescription != nil)
        precondition(DownloadTaskExecutionError.directFileUnavailable.errorDescription != nil)
        precondition(DownloadTaskExecutionError.steamPipeUnavailable.errorDescription != nil)
        precondition(DownloadTaskExecutionError.unsupportedMethod.errorDescription != nil)
        precondition(DownloadTaskExecutionError.sourceUnavailable(.supplyStation).errorDescription?.contains("尖塔补给站") == true)
        precondition(DownloadTaskExecutionError.sourceUnavailable(.importedFile).errorDescription?.contains("本地文件") == true)
    }

    private static func testSteamWorkshopTransportErrorMessages() throws {
        let timeout = SteamWorkshopClientError.networkTimeout.errorDescription ?? ""
        precondition(timeout.contains("Steam 服务请求超时"))
        precondition(!timeout.contains("Steam Community"))
        precondition(timeout.contains("不能视为没有前置"))

        let unavailable = SteamWorkshopClientError.networkUnavailable.errorDescription ?? ""
        precondition(unavailable.contains("Steam 服务"))
        precondition(!unavailable.contains("系统 VPN"))
    }

    private static func testDiagnosticLogRedaction() throws {
        let cases: [(input: String, secrets: [String])] = [
            ("Authorization: Bearer bearer-secret-value", ["bearer-secret-value"]),
            ("Proxy-Authorization: Basic basic-secret-value", ["basic-secret-value"]),
            ("Cookie: sessionid=session-secret; steamLoginSecure=login-secret", ["session-secret", "login-secret"]),
            ("refresh_token=refresh-secret request_code=request-secret depot_key=depot-secret", ["refresh-secret", "request-secret", "depot-secret"]),
            ("https://example.invalid/path?token=query-secret&other=value", ["query-secret"])
        ]
        for testCase in cases {
            let sanitized = SteamDiagnosticLog.redact(testCase.input)
            precondition(sanitized.contains("[REDACTED]"), "diagnostic value was not marked redacted: \(testCase.input)")
            for secret in testCase.secrets {
                precondition(!sanitized.contains(secret), "diagnostic redaction leaked: \(secret)")
            }
        }

        let harmless = SteamDiagnosticLog.redact("Workshop browse completed: items=30")
        precondition(harmless.contains("items=30"), "diagnostic redaction removed harmless context")

        let placeholder = Data("No diagnostic events recorded yet.\n".utf8)
        precondition(
            SteamDiagnosticLog.removingEmptyPlaceholder(from: placeholder).isEmpty,
            "legacy empty diagnostic placeholder was not removed"
        )
        let realLog = Data("2026-12-07T12:00:00Z  real event\n".utf8)
        let legacyFile = placeholder + realLog
        precondition(
            SteamDiagnosticLog.removingEmptyPlaceholder(from: legacyFile) == realLog,
            "legacy placeholder was not removed when real events were appended later"
        )
        precondition(
            SteamDiagnosticLog.removingEmptyPlaceholder(from: realLog) == realLog,
            "valid diagnostic entries were modified"
        )
    }

    private static func testSteamWorkshopItemInputParsing() throws {
        precondition(SteamWorkshopItemInput.publishedFileID(from: "3810696310") == "3810696310")
        precondition(SteamWorkshopItemInput.publishedFileID(from: "0") == nil)
        precondition(SteamWorkshopItemInput.publishedFileID(from: "18446744073709551616") == nil)
        precondition(SteamWorkshopItemInput.publishedFileID(from: "  3810696310  ") == "3810696310")
        precondition(SteamWorkshopItemInput.publishedFileID(from: "https://steamcommunity.com/sharedfiles/filedetails/?id=3810696310") == "3810696310")
        precondition(SteamWorkshopItemInput.publishedFileID(from: "http://www.steamcommunity.com/sharedfiles/filedetails/?id=3810696310&searchtext=test") == "3810696310")
        precondition(SteamWorkshopItemInput.publishedFileID(from: "https://steamcommunity.com/sharedfiles/filedetails/?id=0") == nil)
        precondition(SteamWorkshopItemInput.publishedFileID(from: "https://example.com/sharedfiles/filedetails/?id=3810696310") == nil)
        precondition(SteamWorkshopItemInput.publishedFileID(from: "https://steamcommunity.com/workshop/?id=3810696310") == nil)
        precondition(SteamWorkshopItemInput.publishedFileID(from: "3810696310abc") == nil)
        precondition(SteamWorkshopItemInput.publishedFileID(from: "") == nil)
    }

    private static func argumentValue(after flag: String) -> String? {
        guard let index = CommandLine.arguments.firstIndex(of: flag),
              CommandLine.arguments.indices.contains(index + 1) else {
            return nil
        }
        return CommandLine.arguments[index + 1]
    }

    private static func runBoundedResponseProbe(_ baseURL: URL) async throws {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }

        for path in ["oversized-known.bin", "oversized-chunked.bin"] {
            let url = baseURL.appendingPathComponent(path)
            var request = URLRequest(url: url, timeoutInterval: 10)
            request.httpMethod = "GET"
            do {
                _ = try await SteamContentDirectoryClient.boundedResponse(
                    for: request,
                    using: session,
                    maximumBytes: 1024,
                    tooLarge: SteamContentDirectoryError.responseTooLarge
                )
                preconditionFailure("oversized response was accepted: \(path)")
            } catch SteamContentDirectoryError.responseTooLarge(let observedBytes) {
                precondition(observedBytes > 1024, "oversized response did not cross the configured limit")
            }

            do {
                _ = try await SteamContentDirectoryClient.boundedResponse(
                    for: request,
                    using: session,
                    maximumBytes: 1024,
                    tooLarge: SteamCMProtocolError.directoryResponseTooLarge
                )
                preconditionFailure("oversized CM directory response was accepted: \(path)")
            } catch SteamCMProtocolError.directoryResponseTooLarge(let observedBytes) {
                precondition(observedBytes > 1024, "CM directory response limit was not enforced")
            }

            do {
                _ = try await SteamContentDirectoryClient.boundedResponse(
                    for: request,
                    using: session,
                    maximumBytes: 1024,
                    tooLarge: SteamWorkshopClientError.responseTooLarge
                )
                preconditionFailure("oversized Workshop details response was accepted: \(path)")
            } catch SteamWorkshopClientError.responseTooLarge(let observedBytes) {
                precondition(observedBytes > 1024, "Workshop details response limit was not enforced")
            }
        }
        print("BOUNDED HTTP response checks succeeded for CDN, CM directory and Workshop details: Content-Length and chunked bodies stopped above 1024 bytes")
    }

    @MainActor
    private static func runDirectDownloadProbe(_ remoteURL: URL) async throws {
        let payloadSize = 2 * 1024 * 1024
        let fileName = "../WorkshopDownloader-progress-\(UUID().uuidString).bin"
        var updates: [WorkshopDownloadProgress] = []

        let savedURL = try await DownloadManager().download(
            from: remoteURL,
            suggestedFileName: fileName,
            expectedFileSizeBytes: Int64(payloadSize),
            progress: { value in
                updates.append(value)
            }
        )
        defer { try? FileManager.default.removeItem(at: savedURL) }

        let received = try Data(contentsOf: savedURL)
        let expected = Data((0..<payloadSize).map { UInt8(($0 * 31) & 0xFF) })
        precondition(received == expected, "direct download did not preserve the complete response body")
        precondition(savedURL.deletingLastPathComponent().lastPathComponent == "Downloads")
        precondition(savedURL.lastPathComponent.hasPrefix("WorkshopDownloader-progress-"))

        try await Task.sleep(nanoseconds: 250_000_000)
        let byteUpdates = updates.filter {
            $0.phase == .downloadingDirectFile && $0.bytesReceived > 0
        }
        precondition(!byteUpdates.isEmpty, "URLSession download delegate emitted no byte progress")
        precondition(
            byteUpdates.contains { $0.expectedBytes == Int64(payloadSize) },
            "download progress did not report the HTTP Content-Length"
        )
        precondition(
            byteUpdates.map(\.bytesReceived).max() == Int64(payloadSize),
            "download progress did not reach the complete response size"
        )
        precondition(updates.last?.phase == .completed, "a late progress event regressed the completed state")

        let stagingFilesBeforeMismatch = try directDownloadStagingFiles()
        do {
            _ = try await DownloadManager().download(
                from: remoteURL,
                suggestedFileName: "WorkshopDownloader-size-mismatch-\(UUID().uuidString).bin",
                expectedFileSizeBytes: Int64(payloadSize - 1)
            )
            preconditionFailure("DIRECT download accepted a response whose Content-Length disagreed with the descriptor")
        } catch DirectDownloadError.fileSizeMismatch(let expected, let actual) {
            precondition(expected == Int64(payloadSize - 1))
            precondition(actual == Int64(payloadSize))
        }
        let stagingFilesAfterMismatch = try directDownloadStagingFiles()
        precondition(
            stagingFilesAfterMismatch == stagingFilesBeforeMismatch,
            "DIRECT size mismatch left a staging file behind"
        )
        print("DIRECT DOWNLOAD progress, payload and declared-size verification succeeded: bytes=\(received.count)")
    }

    @MainActor
    private static func runDirectDownloadCancellationProbe(_ remoteURL: URL) async throws {
        let stagingFilesBefore = try directDownloadStagingFiles()
        let fileName = "WorkshopDownloader-cancelled-\(UUID().uuidString).bin"
        let manager = DownloadManager()
        var receivedBytes: Int64 = 0
        let downloadTask = Task {
            try await manager.download(
                from: remoteURL,
                suggestedFileName: fileName,
                progress: { value in
                    receivedBytes = max(receivedBytes, value.bytesReceived)
                }
            )
        }

        try await Task.sleep(nanoseconds: 750_000_000)
        precondition(receivedBytes > 0, "cancellation probe received no data before cancellation")
        downloadTask.cancel()

        do {
            let unexpectedURL = try await downloadTask.value
            try? FileManager.default.removeItem(at: unexpectedURL)
            preconditionFailure("cancelled direct download unexpectedly completed")
        } catch is CancellationError {
            // Expected cancellation.
        } catch let error as URLError where error.code == .cancelled {
            // URLSession reports task cancellation as URLError.cancelled.
        }

        let documentsDirectory = try FileManager.default.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let partialURL = documentsDirectory
            .appendingPathComponent("Downloads", isDirectory: true)
            .appendingPathComponent(fileName)
        precondition(
            !FileManager.default.fileExists(atPath: partialURL.path),
            "cancelled direct download left a published partial file"
        )
        let stagingFilesAfter = try directDownloadStagingFiles()
        precondition(stagingFilesAfter == stagingFilesBefore, "cancelled download left a staging file")
        print("DIRECT DOWNLOAD cancellation + no-partial-file verification succeeded")
    }

    private static func directDownloadStagingFiles() throws -> Set<String> {
        let documentsDirectory = try FileManager.default.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let downloadsDirectory = documentsDirectory.appendingPathComponent("Downloads", isDirectory: true)
        guard FileManager.default.fileExists(atPath: downloadsDirectory.path) else { return [] }
        let urls = try FileManager.default.contentsOfDirectory(
            at: downloadsDirectory,
            includingPropertiesForKeys: nil
        )
        return Set(urls.filter { $0.lastPathComponent.hasPrefix(".workshop-download-") }.map(\.path))
    }

    @MainActor
    private static func runDirectDownloadLimitProbe(_ baseURL: URL) async throws {
        let stagingFilesBefore = try directDownloadStagingFiles()
        let manager = DownloadManager(maximumDirectDownloadBytes: 1024)
        let localizedLimitMessage = DirectDownloadError.sizeLimitExceeded(maximumBytes: 1024).errorDescription
        precondition(
            localizedLimitMessage == "普通直链下载超过大小限制（上限：1024 字节）。",
            "direct-download size-limit error should be localized and include the configured cap"
        )

        // A response exactly at the configured limit must be accepted, with or without Content-Length.
        for path in ["exact-limit-known.bin", "exact-limit-chunked.bin"] {
            let remoteURL = baseURL.appendingPathComponent(path)
            let fileName = "WorkshopDownloader-exact-limit-\(UUID().uuidString).bin"
            let savedURL = try await manager.download(from: remoteURL, suggestedFileName: fileName)
            let bytes = try Data(contentsOf: savedURL)
            precondition(bytes.count == 1024, "exact-limit response had the wrong byte count: \(path)")
            precondition(bytes.allSatisfy { $0 == 0x45 }, "exact-limit response content changed: \(path)")
            try FileManager.default.removeItem(at: savedURL)
        }

        // One byte above the limit must be rejected in both response framing modes.
        for path in ["limit-plus-one-known.bin", "limit-plus-one-chunked.bin"] {
            let remoteURL = baseURL.appendingPathComponent(path)
            do {
                let unexpectedURL = try await manager.download(from: remoteURL)
                try? FileManager.default.removeItem(at: unexpectedURL)
                preconditionFailure("over-limit direct download unexpectedly succeeded: \(path)")
            } catch DirectDownloadError.sizeLimitExceeded(let maximumBytes) {
                precondition(maximumBytes == 1024)
            } catch let error as URLError where error.code == .cancelled {
                preconditionFailure("size-limit rejection surfaced only as generic cancellation: \(path)")
            }
        }

        let stagingFilesAfter = try directDownloadStagingFiles()
        precondition(stagingFilesAfter == stagingFilesBefore, "size-limited direct download left a staging file")
        print("DIRECT DOWNLOAD size-limit boundaries succeeded: exactly 1024 accepted; 1025 rejected for Content-Length and chunked")
    }


    private static func testDownloadHistoryStore() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("WorkshopDownloader-History-\(UUID().uuidString)", isDirectory: true)
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        let support = root.appendingPathComponent("ApplicationSupport", isDirectory: true)
        let outside = root.appendingPathComponent("outside.bin")
        defer { try? fileManager.removeItem(at: root) }

        try fileManager.createDirectory(
            at: documents.appendingPathComponent("Downloads/Steam", isDirectory: true),
            withIntermediateDirectories: true
        )
        let supplyStationDirectory = documents.appendingPathComponent("Downloads/SupplyStation", isDirectory: true)
        let supplyStationPayloadDirectory = supplyStationDirectory.appendingPathComponent("Assets/Icons", isDirectory: true)
        try fileManager.createDirectory(at: supplyStationPayloadDirectory, withIntermediateDirectories: true)
        let steamManifestFile = documents.appendingPathComponent("Downloads/Steam/mod.bin")
        let steamConfigFile = documents.appendingPathComponent("Downloads/Steam/config.json")
        let supplyStationArchiveFile = supplyStationPayloadDirectory.appendingPathComponent("spire-supply-station-mod.zip")
        try Data("steam-payload".utf8).write(to: steamManifestFile)
        try Data(#"{"enabled":true}"#.utf8).write(to: steamConfigFile)
        try Data("spire-supply-station-payload".utf8).write(to: supplyStationArchiveFile)
        try Data("outside".utf8).write(to: outside)

        let store = DownloadHistoryStore(
            fileManager: fileManager,
            directoryURL: support,
            maximumEntries: 10
        )
        let steamVersion = DownloadHistoryRevisionToken.steam(
            manifestID: 123,
            updatedAtEpochSeconds: 1_700_000_000
        )
        let supplyStationVersion = DownloadHistoryRevisionToken.supplyStation(
            contentVersion: "v1.2",
            manifestID: 42,
            versionID: "manifest:42"
        )
        let steamEntry = try store.record(
            source: .steamAnonymous,
            sourceItemID: "3677098410",
            title: "Steam public sample",
            gameName: "Test game",
            authorName: "Test author",
            version: steamVersion,
            appID: "646570",
            publishedFileID: "3677098410",
            method: .steamPipe,
            fileURLs: [steamManifestFile, steamConfigFile],
            documentsDirectory: documents,
            completedAt: Date(timeIntervalSince1970: 100)
        )
        precondition(steamEntry.count == 1, "Steam history entry was not stored")
        precondition(steamEntry[0].source == .steamAnonymous, "Steam source kind was not preserved")
        precondition(steamEntry[0].version == steamVersion, "Steam revision token was not stored in history")
        precondition(steamEntry[0].fileCount == 2, "Steam multi-file history count is incorrect")
        precondition(steamEntry[0].totalBytes == Int64("steam-payload".utf8.count + #"{"enabled":true}"#.utf8.count), "Steam history byte total is incorrect")
        precondition(steamEntry[0].relativePaths.allSatisfy(DownloadHistoryStore.isSafeRelativePath), "Steam history contains an unsafe relative path")

        let supplyStationEntries = try store.record(
            source: .supplyStation,
            sourceItemID: "spire-supply-station-mod-42",
            title: "Spire Supply Station sample",
            gameName: "Slay the Spire 2",
            authorName: "Supply Station author",
            version: supplyStationVersion,
            method: .other,
            fileURLs: [supplyStationArchiveFile],
            documentsDirectory: documents,
            completedAt: Date(timeIntervalSince1970: 200)
        )
        precondition(supplyStationEntries.count == 2, "Supply Station history entry was not stored beside Steam history")
        precondition(supplyStationEntries[0].source == .supplyStation, "Supply Station source kind was not preserved")
        precondition(supplyStationEntries[0].source.displayName == "尖塔补给站", "Supply Station history source label is incorrect")
        precondition(supplyStationEntries[0].relativePaths == ["Downloads/SupplyStation/Assets/Icons/spire-supply-station-mod.zip"], "Spire Supply Station relative path is incorrect")

        let persistedURL = support.appendingPathComponent("download-history.json")
        let persistedText = try String(contentsOf: persistedURL, encoding: .utf8)
        precondition(!persistedText.contains(documents.path), "history persisted an absolute sandbox path")
        precondition(!persistedText.contains("http://") && !persistedText.contains("https://"), "history unexpectedly persisted a URL or possible short-lived token")

        let reloaded = try DownloadHistoryStore(
            fileManager: fileManager,
            directoryURL: support,
            maximumEntries: 10
        ).load()
        precondition(reloaded.count == 2, "history did not survive store recreation")
        precondition(reloaded[0].source == .supplyStation && reloaded[1].source == .steamAnonymous, "history chronological order is incorrect")
        precondition(reloaded[1].relativePaths.count == 2, "Steam file list did not survive reload")
        precondition(reloaded[0].version == supplyStationVersion, "Supply Station wrev2 token did not survive history reload")
        precondition(reloaded[1].version == steamVersion, "Steam revision token did not survive history reload")

        // A lower configured limit must not hide existing records from the user.
        let restrictiveReload = DownloadHistoryStore(
            fileManager: fileManager,
            directoryURL: support,
            maximumEntries: 1
        )
        let allPreservedEntries = try restrictiveReload.load()
        precondition(allPreservedEntries.count == 2, "loading with a lower limit silently hid old history entries")
        do {
            try restrictiveReload.ensureCanRecord()
            preconditionFailure("restrictive history store allowed an extra download")
        } catch DownloadHistoryStoreError.capacityReached(let maximum) {
            precondition(maximum == 1, "restrictive history store reported an incorrect limit")
        }

        precondition(
            DownloadHistoryRevisionToken.compare(
                saved: reloaded[0].version,
                remote: supplyStationVersion,
                source: .supplyStation
            ) == .current,
            "reloaded Supply Station wrev2 token did not compare correctly"
        )

        do {
            _ = try store.record(
                source: .supplyStation,
                sourceItemID: "outside-test",
                title: "Outside path",
                method: .other,
                fileURLs: [outside],
                documentsDirectory: documents
            )
            preconditionFailure("history accepted a file outside Documents")
        } catch DownloadHistoryStoreError.fileOutsideDocuments {
            // Expected: history paths must stay inside the app Documents directory.
        }

        let limitedStore = DownloadHistoryStore(
            fileManager: fileManager,
            directoryURL: root.appendingPathComponent("LimitedSupport", isDirectory: true),
            maximumEntries: 1
        )
        _ = try limitedStore.record(
            source: .supplyStation,
            sourceItemID: "first",
            title: "First",
            method: .other,
            fileURLs: [supplyStationArchiveFile],
            documentsDirectory: documents,
            completedAt: Date(timeIntervalSince1970: 100)
        )
        do {
            try limitedStore.ensureCanRecord()
            preconditionFailure("history capacity preflight allowed a download after reaching its limit")
        } catch DownloadHistoryStoreError.capacityReached(let maximum) {
            precondition(maximum == 1, "history capacity error reported the wrong configured limit")
        }
        do {
            _ = try limitedStore.record(
                source: .steamAnonymous,
                sourceItemID: "3677098410",
                title: "Second",
                appID: "646570",
                publishedFileID: "3677098410",
                method: .directFile,
                fileURLs: [steamManifestFile],
                documentsDirectory: documents,
                completedAt: Date(timeIntervalSince1970: 200)
            )
            preconditionFailure("history record silently replaced an older entry at capacity")
        } catch DownloadHistoryStoreError.capacityReached(let maximum) {
            precondition(maximum == 1, "history record reported the wrong configured limit")
        }
        let limited = try limitedStore.load()
        precondition(limited.count == 1 && limited[0].title == "First", "history capacity discarded the previously stored entry")
        precondition(
            fileManager.fileExists(atPath: supplyStationArchiveFile.path)
                && fileManager.fileExists(atPath: steamManifestFile.path),
            "history capacity handling deleted a previously downloaded file"
        )

        let removed = try store.remove(
            id: supplyStationEntries[0].id,
            documentsDirectory: documents
        )
        precondition(removed.count == 1 && removed[0].source == .steamAnonymous, "history entry removal failed")
        precondition(!fileManager.fileExists(atPath: supplyStationArchiveFile.path), "history removal left the completed local download on disk")
        precondition(!fileManager.fileExists(atPath: supplyStationDirectory.path), "history removal left empty nested download folders behind")
        let downloadsDirectory = documents.appendingPathComponent("Downloads", isDirectory: true)
        precondition(fileManager.fileExists(atPath: downloadsDirectory.path), "history removal deleted the shared Downloads root")
        precondition(fileManager.fileExists(atPath: steamManifestFile.path), "history removal deleted another entry's file")

        let preservedDirectory = downloadsDirectory.appendingPathComponent("Preserved", isDirectory: true)
        let trackedDirectory = preservedDirectory.appendingPathComponent("Mod", isDirectory: true)
        try fileManager.createDirectory(at: trackedDirectory, withIntermediateDirectories: true)
        let trackedFile = trackedDirectory.appendingPathComponent("tracked.zip")
        let untrackedFile = preservedDirectory.appendingPathComponent("keep.txt")
        try Data("tracked".utf8).write(to: trackedFile)
        try Data("keep".utf8).write(to: untrackedFile)
        let preservedEntry = try store.record(
            source: .supplyStation,
            sourceItemID: "preserve-folder-case",
            title: "Preserve unrelated files",
            method: .other,
            fileURLs: [trackedFile],
            documentsDirectory: documents
        )[0]
        _ = try store.remove(id: preservedEntry.id, documentsDirectory: documents)
        precondition(!fileManager.fileExists(atPath: trackedFile.path), "tracked file was not deleted")
        precondition(!fileManager.fileExists(atPath: trackedDirectory.path), "empty tracked folder was not removed")
        precondition(fileManager.fileExists(atPath: preservedDirectory.path), "cleanup removed a folder containing an untracked file")
        precondition(fileManager.fileExists(atPath: untrackedFile.path), "cleanup deleted an untracked file")

        precondition(!DownloadHistoryStore.isSafeRelativePath("../outside"), "parent traversal path was accepted")
        precondition(!DownloadHistoryStore.isSafeRelativePath("/absolute/path"), "absolute path was accepted")
        precondition(!DownloadHistoryStore.isSafeRelativePath("Downloads//empty"), "empty path component was accepted")
        precondition(!DownloadHistoryStore.isSafeRelativePath("Downloads/./file"), "dot path component was accepted")
        precondition(!DownloadHistoryStore.isSafeRelativePath(#"Downloads\file"#), "backslash path was accepted")
        precondition(DownloadHistoryStore.isSafeRelativePath("Downloads/Steam/mod.bin"), "valid nested relative path was rejected")

        let resolvedSteamFile = DownloadHistoryStore.existingFileURL(
            for: "Downloads/Steam/mod.bin",
            documentsDirectory: documents
        )
        precondition(
            resolvedSteamFile?.standardizedFileURL == steamManifestFile.standardizedFileURL,
            "existing in-container history path did not resolve"
        )

        let externalLink = documents.appendingPathComponent("Downloads/external-link.bin")
        try fileManager.createSymbolicLink(at: externalLink, withDestinationURL: outside)
        precondition(
            DownloadHistoryStore.existingFileURL(
                for: "Downloads/external-link.bin",
                documentsDirectory: documents,
                fileManager: fileManager
            ) == nil,
            "history resolver followed a symlink outside Documents"
        )

        let internalLink = downloadsDirectory.appendingPathComponent("Steam/internal-link.bin")
        try fileManager.createSymbolicLink(at: internalLink, withDestinationURL: steamManifestFile)
        precondition(
            DownloadHistoryStore.existingFileURL(
                for: "Downloads/Steam/internal-link.bin",
                documentsDirectory: documents,
                fileManager: fileManager
            ) == nil,
            "history resolver followed an in-container symlink to another download"
        )

        do {
            _ = try store.record(
                source: .supplyStation,
                sourceItemID: "symlink-record-case",
                title: "Reject symlink when recording",
                method: .other,
                fileURLs: [internalLink],
                documentsDirectory: documents
            )
            preconditionFailure("history recorded an in-container symlink target as a new download")
        } catch DownloadHistoryStoreError.fileMissing {
            // Expected: history must not follow symlinks while recording file ownership.
        }
        let historyAfterRejectedSymlink = try store.load()
        precondition(
            !historyAfterRejectedSymlink.contains(where: { $0.sourceItemID == "symlink-record-case" }),
            "rejected symlink unexpectedly created a download history entry"
        )

        let symlinkCaseDirectory = downloadsDirectory.appendingPathComponent("SymlinkCase", isDirectory: true)
        try fileManager.createDirectory(at: symlinkCaseDirectory, withIntermediateDirectories: true)
        let replaceableFile = symlinkCaseDirectory.appendingPathComponent("owned.bin")
        try Data("owned".utf8).write(to: replaceableFile)
        let symlinkCaseEntry = try store.record(
            source: .supplyStation,
            sourceItemID: "symlink-delete-case",
            title: "Symlink deletion protection",
            method: .other,
            fileURLs: [replaceableFile],
            documentsDirectory: documents
        )[0]
        try fileManager.removeItem(at: replaceableFile)
        try fileManager.createSymbolicLink(at: replaceableFile, withDestinationURL: untrackedFile)
        _ = try store.remove(id: symlinkCaseEntry.id, documentsDirectory: documents)
        precondition(
            fileManager.fileExists(atPath: untrackedFile.path),
            "history deletion followed an in-container symlink and deleted another download's file"
        )
        try fileManager.removeItem(at: replaceableFile)
        try? fileManager.removeItem(at: symlinkCaseDirectory)

        try fileManager.removeItem(at: steamManifestFile)
        precondition(
            DownloadHistoryStore.existingFileURL(
                for: "Downloads/Steam/mod.bin",
                documentsDirectory: documents,
                fileManager: fileManager
            ) == nil,
            "history resolver returned a missing file"
        )

        let corruptSupport = root.appendingPathComponent("CorruptSupport", isDirectory: true)
        try fileManager.createDirectory(at: corruptSupport, withIntermediateDirectories: true)
        try Data("{not-json".utf8).write(to: corruptSupport.appendingPathComponent("download-history.json"))
        do {
            _ = try DownloadHistoryStore(fileManager: fileManager, directoryURL: corruptSupport).load()
            preconditionFailure("corrupt history JSON was accepted")
        } catch DownloadHistoryStoreError.invalidRecord {
            // Expected: malformed persisted history is rejected without being overwritten.
        }
    }


    private static func testDownloadHistoryDeletionRecovery() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("WorkshopDownloader-History-DeletionRecovery-\(UUID().uuidString)", isDirectory: true)
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        let support = root.appendingPathComponent("ApplicationSupport", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }

        let itemDirectory = documents
            .appendingPathComponent("Downloads/DeletionRecovery/Mod", isDirectory: true)
        try fileManager.createDirectory(at: itemDirectory, withIntermediateDirectories: true)
        let payload = itemDirectory.appendingPathComponent("mod.zip")
        try Data("transactional-payload".utf8).write(to: payload)

        let store = DownloadHistoryStore(fileManager: fileManager, directoryURL: support)
        let entry = try store.record(
            source: .supplyStation,
            sourceItemID: "deletion-recovery-case",
            title: "Deletion recovery fixture",
            method: .other,
            fileURLs: [payload],
            documentsDirectory: documents
        )[0]

        let journalURL = support.appendingPathComponent(
            "download-history-pending-deletion.json"
        )
        let historyURL = support.appendingPathComponent("download-history.json")

        // Failure to persist the write-ahead journal must leave both files and history untouched.
        let journalWriteFailureStore = DownloadHistoryStore(
            fileManager: fileManager,
            directoryURL: support,
            atomicWrite: { data, url in
                if url.lastPathComponent == "download-history-pending-deletion.json" {
                    throw NSError(domain: "HistoryWriteFault", code: 1)
                }
                try data.write(to: url, options: .atomic)
            }
        )
        do {
            _ = try journalWriteFailureStore.remove(
                id: entry.id,
                documentsDirectory: documents
            )
            preconditionFailure("history deletion continued without a durable journal")
        } catch DownloadHistoryStoreError.storageUnavailable {
            // Expected: no file deletion may begin before the journal is durable.
        }
        precondition(fileManager.fileExists(atPath: payload.path),
                     "journal-write failure deleted a tracked download")
        precondition(!fileManager.fileExists(atPath: journalURL.path),
                     "failed journal write left a partial journal")
        let historyBeforeRetry = try String(contentsOf: historyURL, encoding: .utf8)
        precondition(historyBeforeRetry.contains(entry.id.uuidString),
                     "journal-write failure removed the history entry")

        // If the history index write fails after file deletion, the durable journal must
        // survive and let the next store instance finish the operation idempotently.
        let historyWriteFailureStore = DownloadHistoryStore(
            fileManager: fileManager,
            directoryURL: support,
            atomicWrite: { data, url in
                if url.lastPathComponent == "download-history.json" {
                    throw NSError(domain: "HistoryWriteFault", code: 2)
                }
                try data.write(to: url, options: .atomic)
            }
        )
        do {
            _ = try historyWriteFailureStore.remove(
                id: entry.id,
                documentsDirectory: documents
            )
            preconditionFailure("history deletion ignored a failed index write")
        } catch DownloadHistoryStoreError.storageUnavailable {
            // Expected: the file has been removed, but history and journal remain recoverable.
        }
        precondition(!fileManager.fileExists(atPath: payload.path),
                     "history-index fault did not reach the file-deletion phase")
        precondition(fileManager.fileExists(atPath: journalURL.path),
                     "history-index failure discarded the pending-deletion journal")
        let historyAfterIndexFailure = try String(contentsOf: historyURL, encoding: .utf8)
        precondition(historyAfterIndexFailure.contains(entry.id.uuidString),
                     "history-index failure unexpectedly removed the old history record")

        let recovered = try DownloadHistoryStore(
            fileManager: fileManager,
            directoryURL: support
        ).load(documentsDirectory: documents)
        precondition(recovered.isEmpty,
                     "next load did not finish the journaled history deletion")
        precondition(!fileManager.fileExists(atPath: journalURL.path),
                     "successful recovery did not clear the deletion journal")
        precondition(!fileManager.fileExists(atPath: payload.path),
                     "recovery recreated or retained a deleted payload")
        let secondLoad = try DownloadHistoryStore(
            fileManager: fileManager,
            directoryURL: support
        ).load(documentsDirectory: documents)
        precondition(secondLoad.isEmpty,
                     "recovered deletion was not stable on subsequent loads")

        // A journal with a known entry ID but different paths must never be replayed.
        let unownedDirectory = documents.appendingPathComponent(
            "Downloads/Unowned",
            isDirectory: true
        )
        try fileManager.createDirectory(at: unownedDirectory, withIntermediateDirectories: true)
        let unownedFile = unownedDirectory.appendingPathComponent("keep.bin")
        try Data("user-owned-file".utf8).write(to: unownedFile)

        let trackedDirectory = documents.appendingPathComponent(
            "Downloads/DeletionRecovery/Next",
            isDirectory: true
        )
        try fileManager.createDirectory(at: trackedDirectory, withIntermediateDirectories: true)
        let trackedFile = trackedDirectory.appendingPathComponent("tracked.zip")
        try Data("tracked-payload".utf8).write(to: trackedFile)
        let trackedEntry = try DownloadHistoryStore(
            fileManager: fileManager,
            directoryURL: support
        ).record(
            source: .supplyStation,
            sourceItemID: "deletion-recovery-mismatch",
            title: "Mismatch fixture",
            method: .other,
            fileURLs: [trackedFile],
            documentsDirectory: documents
        )[0]

        let mismatchedJournal = try JSONSerialization.data(
            withJSONObject: [
                "entryID": trackedEntry.id.uuidString,
                "relativePaths": ["Downloads/Unowned/keep.bin"]
            ],
            options: [.sortedKeys]
        )
        try mismatchedJournal.write(to: journalURL, options: .atomic)
        do {
            _ = try DownloadHistoryStore(
                fileManager: fileManager,
                directoryURL: support
            ).load(documentsDirectory: documents)
            preconditionFailure("history recovery accepted paths that did not match the entry ID")
        } catch DownloadHistoryStoreError.invalidRecord {
            // Expected: no file can be removed unless its path list exactly matches the history row.
        }
        precondition(fileManager.fileExists(atPath: unownedFile.path),
                     "mismatched journal deleted an unrelated file")
        precondition(fileManager.fileExists(atPath: trackedFile.path),
                     "mismatched journal deleted the actual tracked file")
        precondition(fileManager.fileExists(atPath: journalURL.path),
                     "invalid mismatched journal was silently discarded")

        // If an index write already removed the entry, a stale journal may only be cleared.
        let unknownEntryJournal = try JSONSerialization.data(
            withJSONObject: [
                "entryID": UUID().uuidString,
                "relativePaths": ["Downloads/Unowned/keep.bin"]
            ],
            options: [.sortedKeys]
        )
        try unknownEntryJournal.write(to: journalURL, options: .atomic)
        let afterUnknownJournal = try DownloadHistoryStore(
            fileManager: fileManager,
            directoryURL: support
        ).load(documentsDirectory: documents)
        precondition(afterUnknownJournal.contains(where: { $0.id == trackedEntry.id }),
                     "unknown journal ID removed an unrelated history entry")
        precondition(fileManager.fileExists(atPath: unownedFile.path),
                     "unknown journal ID deleted an unrelated Documents file")
        precondition(!fileManager.fileExists(atPath: journalURL.path),
                     "stale unknown-ID journal was not cleared")
    }

    private static func testDownloadPrerequisiteResolver() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("WorkshopDownloader-Prerequisites-\(UUID().uuidString)", isDirectory: true)
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        let installedDirectory = documents.appendingPathComponent("Downloads/InstalledPrerequisite", isDirectory: true)
        let otherAppDirectory = documents.appendingPathComponent("Downloads/OtherAppPrerequisite", isDirectory: true)
        let otherSourceDirectory = documents.appendingPathComponent("Downloads/OtherSourcePrerequisite", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }

        try fileManager.createDirectory(at: installedDirectory, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: otherAppDirectory, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: otherSourceDirectory, withIntermediateDirectories: true)
        let installedFile = installedDirectory.appendingPathComponent("mod.json")
        let otherAppFile = otherAppDirectory.appendingPathComponent("mod.json")
        let otherSourceFile = otherSourceDirectory.appendingPathComponent("mod.json")
        try Data("installed".utf8).write(to: installedFile)
        try Data("other app".utf8).write(to: otherAppFile)
        try Data("other source".utf8).write(to: otherSourceFile)

        let installedHistory = DownloadHistoryEntry(
            id: UUID(),
            downloadTaskID: nil,
            source: .steamAnonymous,
            sourceItemID: "100",
            title: "Installed prerequisite",
            gameName: nil,
            authorName: nil,
            version: nil,
            appID: "2868840",
            publishedFileID: "100",
            method: .other,
            relativePaths: ["Downloads/InstalledPrerequisite/mod.json"],
            totalBytes: Int64("installed".utf8.count),
            completedAt: Date()
        )
        let otherAppHistory = DownloadHistoryEntry(
            id: UUID(),
            downloadTaskID: nil,
            source: .steamAnonymous,
            sourceItemID: "400",
            title: "Same Workshop ID, different AppID",
            gameName: nil,
            authorName: nil,
            version: nil,
            appID: "570",
            publishedFileID: "400",
            method: .directFile,
            relativePaths: ["Downloads/OtherAppPrerequisite/mod.json"],
            totalBytes: Int64("other app".utf8.count),
            completedAt: Date()
        )
        let otherSourceHistory = DownloadHistoryEntry(
            id: UUID(),
            downloadTaskID: nil,
            source: .supplyStation,
            sourceItemID: "500",
            title: "Same Workshop identity, different source",
            gameName: nil,
            authorName: nil,
            version: nil,
            appID: "2868840",
            publishedFileID: "500",
            method: .other,
            relativePaths: ["Downloads/OtherSourcePrerequisite/mod.json"],
            totalBytes: Int64("other source".utf8.count),
            completedAt: Date()
        )
        let otherSourceQueuedTask = DownloadTaskRecord(
            id: UUID(),
            queueOrder: 2,
            source: .supplyStation,
            sourceItemID: "600",
            title: "Same queued identity, different source",
            appID: "2868840",
            publishedFileID: "600",
            method: .other,
            createdAt: Date(),
            updatedAt: Date(),
            status: .queued,
            attempt: 1,
            errorMessage: nil
        )
        let queuedTask = DownloadTaskRecord(
            id: UUID(),
            queueOrder: 1,
            source: .steamAnonymous,
            sourceItemID: "200",
            title: "Queued prerequisite",
            appID: "2868840",
            publishedFileID: "200",
            method: .steamPipe,
            createdAt: Date(),
            updatedAt: Date(),
            status: .queued,
            attempt: 1,
            errorMessage: nil
        )
        let required = [
            SteamWorkshopRequiredItem(publishedFileID: "100", title: "Installed"),
            SteamWorkshopRequiredItem(publishedFileID: "200", title: "Queued"),
            SteamWorkshopRequiredItem(publishedFileID: "300", title: "Missing"),
            SteamWorkshopRequiredItem(publishedFileID: "300", title: "Duplicate"),
            SteamWorkshopRequiredItem(publishedFileID: "400", title: "Other app"),
            SteamWorkshopRequiredItem(publishedFileID: "500", title: "Other source"),
            SteamWorkshopRequiredItem(publishedFileID: "600", title: "Queued from other source"),
        ]

        let resolved = DownloadPrerequisiteResolver.resolve(
            requiredItems: required,
            appID: "2868840",
            source: .steamAnonymous,
            historyEntries: [installedHistory, otherAppHistory, otherSourceHistory],
            taskRecords: [queuedTask, otherSourceQueuedTask],
            documentsDirectory: documents
        )
        precondition(
            resolved.missingItems.map(\.publishedFileID) == ["300", "400", "500", "600"],
            "missing files, other AppIDs, and other sources must remain missing"
        )
        precondition(
            resolved.queuedItems.map(\.publishedFileID) == ["200"],
            "an already queued prerequisite must not be queued twice"
        )

        let supplyStationResolution = DownloadPrerequisiteResolver.resolve(
            requiredItems: [required[5], required[6]],
            appID: "2868840",
            source: .supplyStation,
            historyEntries: [otherSourceHistory],
            taskRecords: [otherSourceQueuedTask],
            documentsDirectory: documents
        )
        precondition(
            supplyStationResolution.missingItems.isEmpty,
            "a prerequisite downloaded from the selected source should be satisfied"
        )
        precondition(
            supplyStationResolution.queuedItems.map(\.publishedFileID) == ["600"],
            "a prerequisite queued from the selected source should be recognized as queued"
        )

        let missingFile = DownloadPrerequisiteResolver.resolve(
            requiredItems: [required[0]],
            appID: "2868840",
            source: .steamAnonymous,
            historyEntries: [installedHistory],
            taskRecords: [],
            documentsDirectory: documents
        )
        precondition(missingFile.missingItems.isEmpty, "a history entry with all files present should satisfy a prerequisite")

        try fileManager.removeItem(at: installedFile)
        let staleHistory = DownloadPrerequisiteResolver.resolve(
            requiredItems: [required[0]],
            appID: "2868840",
            source: .steamAnonymous,
            historyEntries: [installedHistory],
            taskRecords: [],
            documentsDirectory: documents
        )
        precondition(
            staleHistory.missingItems.map(\.publishedFileID) == ["100"],
            "a stale history entry with missing files must not satisfy a prerequisite"
        )
    }

    private static func testDownloadHistoryLegacyVersionCompatibility() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("WorkshopDownloader-LegacyHistory-\(UUID().uuidString)", isDirectory: true)
        let support = root.appendingPathComponent("ApplicationSupport", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }
        try fileManager.createDirectory(at: support, withIntermediateDirectories: true)

        // This fixture mirrors a pre-revision history row: it has no version property.
        let legacyRecord: [String: Any] = [
            "id": UUID().uuidString,
            "source": "supplyStation",
            "sourceItemID": "legacy-supply-station-1",
            "title": "Legacy Supply Station Mod",
            "method": "steamPipe",
            "relativePaths": ["Downloads/LegacySupplyStation/mod.bin"],
            "totalBytes": 1234,
            "completedAt": "2026-01-01T00:00:00Z"
        ]
        let data = try JSONSerialization.data(withJSONObject: [legacyRecord], options: [.sortedKeys])
        try data.write(to: support.appendingPathComponent("download-history.json"))

        let entries = try DownloadHistoryStore(
            fileManager: fileManager,
            directoryURL: support
        ).load()
        precondition(entries.count == 1, "legacy history row without a version key was not decoded")
        precondition(entries[0].version == nil, "legacy history row unexpectedly acquired a version baseline")
        precondition(entries[0].downloadTaskID == nil, "legacy history row without task ID was not decoded as nil")

        let remoteVersion = DownloadHistoryRevisionToken.supplyStation(
            contentVersion: "revision-current",
            manifestID: 123
        )
        precondition(
            DownloadHistoryRevisionToken.compare(
                saved: entries[0].version,
                remote: remoteVersion,
                source: .supplyStation
            ) == .unknown,
            "legacy history without an installed version baseline must remain unknown"
        )
    }

    private static func testDownloadHistoryRevisionTokens() throws {
        let savedSteam = DownloadHistoryRevisionToken.steam(
            manifestID: 100,
            updatedAtEpochSeconds: 1_700_000_000
        )
        let sameSteamManifest = DownloadHistoryRevisionToken.steam(
            manifestID: 100,
            updatedAtEpochSeconds: 1_700_000_100
        )
        let changedSteamManifest = DownloadHistoryRevisionToken.steam(
            manifestID: 101,
            updatedAtEpochSeconds: 1_700_000_000
        )
        precondition(savedSteam != nil && sameSteamManifest != nil && changedSteamManifest != nil)
        precondition(
            DownloadHistoryRevisionToken.compare(
                saved: savedSteam,
                remote: sameSteamManifest,
                source: .steamAnonymous
            ) == .current,
            "same Steam hcontent_file must not be reported as a content update"
        )
        precondition(
            DownloadHistoryRevisionToken.compare(
                saved: savedSteam,
                remote: changedSteamManifest,
                source: .steamAnonymous
            ) == .updateAvailable,
            "changed Steam hcontent_file must be reported as a remote revision change"
        )

        let timeOnlyOld = DownloadHistoryRevisionToken.steam(
            manifestID: nil,
            updatedAtEpochSeconds: 100
        )
        let timeOnlyNew = DownloadHistoryRevisionToken.steam(
            manifestID: nil,
            updatedAtEpochSeconds: 200
        )
        let savedSteamManifest = DownloadHistoryRevisionToken.steam(
            manifestID: 300,
            updatedAtEpochSeconds: 100
        )
        let missingRemoteManifestSameTime = DownloadHistoryRevisionToken.steam(
            manifestID: nil,
            updatedAtEpochSeconds: 100
        )
        let missingRemoteManifestNewerTime = DownloadHistoryRevisionToken.steam(
            manifestID: nil,
            updatedAtEpochSeconds: 200
        )
        precondition(
            DownloadHistoryRevisionToken.compare(
                saved: timeOnlyOld,
                remote: timeOnlyNew,
                source: .steamAnonymous
            ) == .updateAvailable,
            "Steam timestamp fallback must use the remote update watermark"
        )
        precondition(
            DownloadHistoryRevisionToken.compare(
                saved: savedSteamManifest,
                remote: missingRemoteManifestSameTime,
                source: .steamAnonymous
            ) == .unknown,
            "a saved Steam hcontent_file missing remotely must not be reported as current"
        )
        precondition(
            DownloadHistoryRevisionToken.compare(
                saved: savedSteamManifest,
                remote: missingRemoteManifestNewerTime,
                source: .steamAnonymous
            ) == .updateAvailable,
            "a newer Steam update watermark can still reveal change when hcontent_file is missing"
        )
        precondition(
            DownloadHistoryRevisionToken.compare(
                saved: nil,
                remote: timeOnlyNew,
                source: .steamAnonymous
            ) == .unknown,
            "missing installed baseline must not claim that the item is current"
        )

        let savedStation = DownloadHistoryRevisionToken.supplyStation(
            contentVersion: "revision-A",
            manifestID: 200,
            versionID: "manifest:200"
        )
        let sameStation = DownloadHistoryRevisionToken.supplyStation(
            contentVersion: "revision-A",
            manifestID: 200,
            versionID: "manifest:200"
        )
        let changedStationVersion = DownloadHistoryRevisionToken.supplyStation(
            contentVersion: "revision-B",
            manifestID: 200,
            versionID: "manifest:200"
        )
        let changedStationManifest = DownloadHistoryRevisionToken.supplyStation(
            contentVersion: "revision-A",
            manifestID: 201,
            versionID: "manifest:201"
        )
        let changedStationVersionID = DownloadHistoryRevisionToken.supplyStation(
            contentVersion: "revision-A",
            manifestID: 200,
            versionID: "snapshot:201"
        )
        let missingRemoteVersionID = DownloadHistoryRevisionToken.supplyStation(
            contentVersion: "revision-A",
            manifestID: 200
        )
        precondition(savedStation != nil && sameStation != nil)
        precondition(
            DownloadHistoryRevisionToken.compare(
                saved: savedStation,
                remote: sameStation,
                source: .supplyStation
            ) == .current,
            "unchanged Supply Station contentVersion and manifest must be current"
        )
        precondition(
            DownloadHistoryRevisionToken.compare(
                saved: savedStation,
                remote: changedStationVersion,
                source: .supplyStation
            ) == .updateAvailable,
            "changed Supply Station contentVersion must be reported"
        )
        precondition(
            DownloadHistoryRevisionToken.compare(
                saved: savedStation,
                remote: changedStationManifest,
                source: .supplyStation
            ) == .updateAvailable,
            "changed Supply Station manifest must be reported"
        )
        precondition(
            DownloadHistoryRevisionToken.compare(
                saved: savedStation,
                remote: changedStationVersionID,
                source: .supplyStation
            ) == .updateAvailable,
            "changed Supply Station versionId must be reported"
        )
        precondition(
            DownloadHistoryRevisionToken.compare(
                saved: savedStation,
                remote: missingRemoteVersionID,
                source: .supplyStation
            ) == .unknown,
            "a saved Supply Station versionId missing remotely must remain unknown"
        )
        let legacySupplyStationToken = "wrev1|supplyStation|200|cmV2aXNpb24tQQ=="
        precondition(
            DownloadHistoryRevisionToken.compare(
                saved: legacySupplyStationToken,
                remote: sameStation,
                source: .supplyStation
            ) == .current,
            "legacy wrev1 Supply Station tokens must still compare by shared fields"
        )
        precondition(
            DownloadHistoryRevisionToken.compare(
                saved: savedStation,
                remote: sameSteamManifest,
                source: .supplyStation
            ) == .unknown,
            "revision tokens from different sources must never compare equal"
        )
        precondition(
            DownloadHistoryRevisionToken.steam(manifestID: nil, updatedAtEpochSeconds: nil) == nil,
            "Steam token must be absent when both revision identifiers are missing"
        )
        precondition(
            DownloadHistoryRevisionToken.supplyStation(contentVersion: nil, manifestID: nil, versionID: nil) == nil,
            "Supply Station token must be absent when both revision identifiers are missing"
        )
    }

    private static func testDownloadArchiveExportRegistry() throws {
        var registry = DownloadArchiveExportRegistry()
        let entryA = UUID()
        let entryB = UUID()
        let archiveA = URL(fileURLWithPath: "/tmp/Workshop-A.zip")
        let archiveB = URL(fileURLWithPath: "/tmp/Workshop-B.zip")
        let replacementArchiveA = URL(fileURLWithPath: "/tmp/Workshop-A-new.zip")

        registry.setArchiveURL(archiveA, for: entryA)
        precondition(
            registry.archiveURL(for: entryA) == archiveA,
            "archive registry did not retain the first entry's ZIP URL"
        )

        // Exporting a second Mod must not clear or replace the first Mod's share target.
        registry.setArchiveURL(archiveB, for: entryB)
        precondition(
            registry.archiveURL(for: entryA) == archiveA,
            "exporting a second entry cleared the first entry's ZIP URL"
        )
        precondition(
            registry.archiveURL(for: entryB) == archiveB,
            "archive registry did not retain the second entry's ZIP URL"
        )

        // Replacing one entry must leave every other entry untouched.
        registry.setArchiveURL(replacementArchiveA, for: entryA)
        precondition(
            registry.archiveURL(for: entryA) == replacementArchiveA,
            "archive registry did not replace the selected entry's ZIP URL"
        )
        precondition(
            registry.archiveURL(for: entryB) == archiveB,
            "replacing one entry changed another entry's ZIP URL"
        )

        let removedArchive = registry.removeArchive(for: entryA)
        precondition(
            removedArchive == replacementArchiveA && registry.archiveURL(for: entryA) == nil,
            "archive registry did not remove the selected entry"
        )
        precondition(
            registry.archiveURL(for: entryB) == archiveB,
            "removing one entry changed another entry's ZIP URL"
        )
    }

    private static func testDownloadArchiveExporter() throws {
        precondition(
            DownloadArchiveExporter.isClassicZIP32ValueRepresentable(UInt64(UInt32.max) - 1),
            "ZIP32 must accept the value immediately below the ZIP64 sentinel"
        )
        precondition(
            !DownloadArchiveExporter.isClassicZIP32ValueRepresentable(UInt64(UInt32.max)),
            "ZIP32 must reject the ZIP64 sentinel value when ZIP64 records are not written"
        )

        do {
            let sentinelEntryCountPaths = Array(
                repeating: "Downloads/ArchiveFixture/file.bin",
                count: Int(UInt16.max)
            )
            _ = try DownloadArchiveExporter.createArchive(
                relativePaths: sentinelEntryCountPaths,
                fileName: "too-many-entries.zip",
                documentsDirectory: FileManager.default.temporaryDirectory,
                temporaryDirectory: FileManager.default.temporaryDirectory
            )
            preconditionFailure("ZIP32 exporter accepted the 0xFFFF ZIP64 entry-count sentinel")
        } catch DownloadArchiveExporterError.tooManyFiles {
            // Expected: 0xFFFF in EOCD means ZIP64, which this exporter does not implement.
        }
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("WorkshopDownloader-Archive-\(UUID().uuidString)", isDirectory: true)
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        let modDirectory = documents.appendingPathComponent("Downloads/ArchiveFixture", isDirectory: true)
        let deepDirectory = modDirectory.appendingPathComponent("Assets/图标", isDirectory: true)
        let binaryDirectory = modDirectory.appendingPathComponent("bin", isDirectory: true)
        let exportTemporaryDirectory = root.appendingPathComponent("Temporary", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }

        try fileManager.createDirectory(at: deepDirectory, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: binaryDirectory, withIntermediateDirectories: true)

        let manifestURL = modDirectory.appendingPathComponent("mod.json")
        let textureURL = deepDirectory.appendingPathComponent("卡牌.png")
        let libraryURL = binaryDirectory.appendingPathComponent("Example.dll")
        let manifestData = Data(#"{"name":"Archive fixture","version":"1.0"}"#.utf8)
        let textureData = Data((0..<4096).map { UInt8(($0 * 17) & 0xFF) })
        let libraryData = Data("binary-library-payload".utf8)
        try manifestData.write(to: manifestURL)
        try textureData.write(to: textureURL)
        try libraryData.write(to: libraryURL)

        precondition(
            DownloadArchiveExporter.crc32(Data("123456789".utf8)) == 0xCBF43926,
            "ZIP exporter CRC32 implementation does not match the standard check vector"
        )

        // Bound the combined source payload, not the ZIP container's metadata overhead.
        let maximumPayloadBytes = UInt64(manifestData.count + textureData.count + libraryData.count)
        let archiveURL = try DownloadArchiveExporter.createArchive(
            relativePaths: [
                "Downloads/ArchiveFixture/mod.json",
                "Downloads/ArchiveFixture/Assets/图标/卡牌.png",
                "Downloads/ArchiveFixture/bin/Example.dll"
            ],
            fileName: "Workshop-ArchiveFixture.zip",
            documentsDirectory: documents,
            temporaryDirectory: exportTemporaryDirectory,
            maximumPayloadBytes: maximumPayloadBytes
        )
        defer { try? fileManager.removeItem(at: archiveURL) }

        let archiveAttributes = try fileManager.attributesOfItem(atPath: archiveURL.path)
        guard let archiveSize = (archiveAttributes[.size] as? NSNumber)?.uint64Value else {
            preconditionFailure("ZIP archive size was unavailable after export")
        }
        precondition(
            archiveSize > maximumPayloadBytes,
            "ZIP metadata overhead was incorrectly counted against the source payload limit"
        )

        let integrity = try runArchiveUtility(["-t", archiveURL.path])
        precondition(integrity.status == 0, "system unzip rejected the exported multi-file archive")

        let listingScript = """
        import sys
        import zipfile
        with zipfile.ZipFile(sys.argv[1]) as archive:
            bad_entry = archive.testzip()
            assert bad_entry is None, bad_entry
            print("\\n".join(archive.namelist()))
        """
        let listing = try runPythonArchiveUtility(["-c", listingScript, archiveURL.path])
        precondition(listing.status == 0, "Python zipfile could not list or CRC-check the exported archive")
        let names = String(decoding: listing.output, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .map(String.init)
        let expectedNames: Set<String> = ["Assets/图标/卡牌.png", "bin/Example.dll", "mod.json"]
        precondition(
            names.count == expectedNames.count && Set(names) == expectedNames,
            "ZIP export entry names differ. Expected: \(expectedNames.sorted()), actual: \(names)"
        )

        let extractionScript = """
        import sys
        import zipfile
        with zipfile.ZipFile(sys.argv[1]) as archive:
            sys.stdout.buffer.write(archive.read(sys.argv[2]))
        """
        let manifestFromArchive = try runPythonArchiveUtility(["-c", extractionScript, archiveURL.path, "mod.json"])
        let textureFromArchive = try runPythonArchiveUtility(["-c", extractionScript, archiveURL.path, "Assets/图标/卡牌.png"])
        let libraryFromArchive = try runPythonArchiveUtility(["-c", extractionScript, archiveURL.path, "bin/Example.dll"])
        precondition(manifestFromArchive.status == 0 && manifestFromArchive.output == manifestData, "ZIP manifest payload changed")
        precondition(textureFromArchive.status == 0 && textureFromArchive.output == textureData, "ZIP nested UTF-8 payload changed")
        precondition(libraryFromArchive.status == 0 && libraryFromArchive.output == libraryData, "ZIP DLL payload changed")

        do {
            _ = try DownloadArchiveExporter.createArchive(
                relativePaths: ["Downloads/ArchiveFixture/../outside.bin"],
                fileName: "unsafe.zip",
                documentsDirectory: documents,
                temporaryDirectory: exportTemporaryDirectory
            )
            preconditionFailure("ZIP exporter accepted a path traversal component")
        } catch DownloadArchiveExporterError.unsafePath {
            // Expected: archive entries must remain within the selected Mod folder.
        }

        let symlinkURL = modDirectory.appendingPathComponent("linked.bin")
        try fileManager.createSymbolicLink(at: symlinkURL, withDestinationURL: manifestURL)
        do {
            _ = try DownloadArchiveExporter.createArchive(
                relativePaths: ["Downloads/ArchiveFixture/linked.bin"],
                fileName: "symlink.zip",
                documentsDirectory: documents,
                temporaryDirectory: exportTemporaryDirectory
            )
            preconditionFailure("ZIP exporter followed a symbolic link in the download tree")
        } catch DownloadArchiveExporterError.fileUnavailable {
            // Expected: only regular files tracked by download history may be exported.
        }

        do {
            _ = try DownloadArchiveExporter.createArchive(
                relativePaths: [
                    "Downloads/ArchiveFixture/mod.json",
                    "Downloads/ArchiveFixture/Assets/图标/卡牌.png"
                ],
                fileName: "too-large.zip",
                documentsDirectory: documents,
                temporaryDirectory: exportTemporaryDirectory,
                maximumPayloadBytes: 8
            )
            preconditionFailure("ZIP exporter ignored the configured source payload limit")
        } catch DownloadArchiveExporterError.archiveTooLarge {
            // Expected: bounded export protects available device storage.
        }
    }

    private static func runArchiveUtility(_ arguments: [String]) throws -> (status: Int32, output: Data) {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, output)
    }

    private static func runPythonArchiveUtility(_ arguments: [String]) throws -> (status: Int32, output: Data) {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3"] + arguments
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, output)
    }

    private static func testDownloadTaskStore() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("WorkshopDownloader-Tasks-\(UUID().uuidString)", isDirectory: true)
        let support = root.appendingPathComponent("ApplicationSupport", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }

        let store = DownloadTaskStore(fileManager: fileManager, directoryURL: support, maximumEntries: 10)
        let queued = try store.enqueue(
            source: .steamAnonymous,
            sourceItemID: "3677098410",
            title: "Public Steam sample",
            appID: "646570",
            publishedFileID: "3677098410",
            method: .steamPipe,
            steamBranch: "public-beta",
            steamManifestID: 1_765_001_000,
            at: Date(timeIntervalSince1970: 100)
        )
        precondition(queued.status == .queued && queued.attempt == 1, "new task was not queued as first attempt")
        let persistedVersion = try store.load().first { $0.id == queued.id }
        precondition(persistedVersion?.steamBranch == "public-beta", "selected Steam branch was not persisted")
        precondition(persistedVersion?.steamManifestID == 1_765_001_000, "selected Steam manifest was not persisted")

        let secondQueued = try store.enqueue(
            source: .steamAnonymous,
            sourceItemID: "3677098412",
            title: "Second queued sample",
            appID: "646570",
            publishedFileID: "3677098412",
            method: .directFile,
            at: Date(timeIntervalSince1970: 105)
        )
        let firstPendingTask = try store.nextQueuedTask()
        precondition(firstPendingTask?.id == queued.id, "FIFO selector did not choose the oldest queued task")

        let running = try store.transition(id: queued.id, to: .running, at: Date(timeIntervalSince1970: 110))
        precondition(running.status == .running, "queued task did not transition to running")
        let nextPendingTask = try store.nextQueuedTask()
        precondition(nextPendingTask?.id == secondQueued.id, "FIFO selector did not advance to the next queued task")

        let persistedURL = support.appendingPathComponent("download-tasks.json")
        let persistedText = try String(contentsOf: persistedURL, encoding: .utf8)
        precondition(!persistedText.contains("https://") && !persistedText.contains("http://"), "task ledger persisted a URL")
        precondition(!persistedText.contains("token") && !persistedText.contains("depotKey"), "task ledger persisted credential-like content")

        let recovered = try store.recoverAfterRelaunch(at: Date(timeIntervalSince1970: 120))
        precondition(recovered.first?.status == .interrupted, "running task was not marked interrupted on relaunch")
        precondition(recovered.first?.errorMessage?.contains("从头下载") == true, "interrupted task did not explain restart behavior")

        let interrupted = try store.load().first!
        let retry = try store.transition(id: interrupted.id, to: .queued, at: Date(timeIntervalSince1970: 130))
        precondition(retry.status == .queued && retry.attempt == 2, "retry did not create a new full-download attempt")
        _ = try store.transition(id: retry.id, to: .running, at: Date(timeIntervalSince1970: 140))
        let cancelled = try store.transition(id: retry.id, to: .cancelled, at: Date(timeIntervalSince1970: 150))
        precondition(cancelled.status == .cancelled, "running task did not transition to cancelled")

        let completed = try store.enqueue(
            source: .steamAnonymous,
            sourceItemID: "3677098411",
            title: "Second sample",
            appID: "646570",
            publishedFileID: "3677098411",
            method: .directFile,
            at: Date(timeIntervalSince1970: 160)
        )
        _ = try store.transition(id: completed.id, to: .running, at: Date(timeIntervalSince1970: 170))
        _ = try store.transition(id: completed.id, to: .completed, at: Date(timeIntervalSince1970: 180))
        do {
            _ = try store.transition(id: completed.id, to: .running, at: Date(timeIntervalSince1970: 190))
            preconditionFailure("completed task was allowed to restart without retry")
        } catch DownloadTaskStoreError.invalidTransition {
            // Expected.
        }

        _ = try store.transition(id: interrupted.id, to: .queued, at: Date(timeIntervalSince1970: 200))
        _ = try store.transition(id: interrupted.id, to: .running, at: Date(timeIntervalSince1970: 210))
        let errorRecord = try store.transition(
            id: interrupted.id,
            to: .failed,
            errorMessage: "Request failed: https://cdn.example/path?token=secret",
            failureKind: .steamAuthorizationDenied,
            at: Date(timeIntervalSince1970: 220)
        )
        precondition(errorRecord.errorMessage == "任务未完成；请重新查询条目后从头重试。", "task error message did not redact URL data")
        precondition(errorRecord.failureKind == .steamAuthorizationDenied, "typed failure reason was not stored")
        let persistedFailureKind = try store.load().first(where: { $0.id == errorRecord.id })?.failureKind
        precondition(
            persistedFailureKind == .steamAuthorizationDenied,
            "typed failure reason did not survive task-store reload"
        )
        let afterFailedRemoval = try store.remove(id: errorRecord.id)
        precondition(!afterFailedRemoval.contains(where: { $0.id == errorRecord.id }), "failed task removal did not persist")
        do {
            _ = try store.remove(id: completed.id)
            preconditionFailure("completed task was allowed to be deleted through the failed-task removal path")
        } catch DownloadTaskStoreError.invalidTransition {
            // Expected: completed history uses its dedicated deletion path.
        }
        let afterCompletedRemoval = try store.removeCompleted(id: completed.id)
        precondition(!afterCompletedRemoval.contains(where: { $0.id == completed.id }), "completed task record remained after its history was deleted")
        let persistedTasksAfterCompletedRemoval = try store.load()
        precondition(persistedTasksAfterCompletedRemoval.allSatisfy({ $0.id != completed.id }), "completed task deletion was not persisted")
        let refreshedText = try String(contentsOf: persistedURL, encoding: .utf8)
        precondition(!refreshedText.contains("cdn.example") && !refreshedText.contains("secret"), "task error text leaked a URL or token")

        let warningLimitedStore = DownloadTaskStore(
            fileManager: fileManager,
            directoryURL: root.appendingPathComponent("WarningLimited", isDirectory: true),
            maximumEntries: 1
        )
        let warningTask = try warningLimitedStore.enqueue(
            source: .steamAnonymous,
            sourceItemID: "81",
            title: "Completed without history",
            appID: "646570",
            publishedFileID: "81",
            method: .directFile
        )
        _ = try warningLimitedStore.transition(id: warningTask.id, to: .running)
        let completedWarning = try warningLimitedStore.transition(
            id: warningTask.id,
            to: .completed,
            errorMessage: "下载已完成，但历史记录保存失败；文件位于 Documents/Downloads/Mod-81/"
        )
        precondition(completedWarning.status == .completed && completedWarning.errorMessage != nil)
        let reloadedWarningTask = try warningLimitedStore.load().first
        precondition(
            reloadedWarningTask?.id == warningTask.id && reloadedWarningTask?.errorMessage != nil,
            "completed history-write warning did not survive task-store reload"
        )
        do {
            _ = try warningLimitedStore.enqueue(
                source: .steamAnonymous,
                sourceItemID: "82",
                title: "Must not evict warning",
                appID: "646570",
                publishedFileID: "82",
                method: .directFile
            )
            preconditionFailure("task store silently evicted a completed task with an unsaved-history warning")
        } catch DownloadTaskStoreError.capacityReached {
            // Expected until the user explicitly dismisses the warning.
        }
        _ = try warningLimitedStore.removeCompleted(id: warningTask.id)
        let afterWarningDismissal = try warningLimitedStore.enqueue(
            source: .steamAnonymous,
            sourceItemID: "82",
            title: "After warning dismissal",
            appID: "646570",
            publishedFileID: "82",
            method: .directFile
        )
        let warningTasksAfterDismissal = try warningLimitedStore.load()
        precondition(
            afterWarningDismissal.sourceItemID == "82"
                && warningTasksAfterDismissal.count == 1,
            "dismissing a completed warning did not release the task slot"
        )

        let limitedStore = DownloadTaskStore(
            fileManager: fileManager,
            directoryURL: root.appendingPathComponent("Limited", isDirectory: true),
            maximumEntries: 1
        )
        let active = try limitedStore.enqueue(
            source: .steamAnonymous,
            sourceItemID: "1",
            title: "Active",
            appID: "646570",
            publishedFileID: "1",
            method: .directFile
        )
        do {
            _ = try limitedStore.enqueue(
                source: .steamAnonymous,
                sourceItemID: "2",
                title: "Second active",
                appID: "646570",
                publishedFileID: "2",
                method: .directFile
            )
            preconditionFailure("task store evicted a live queued task")
        } catch DownloadTaskStoreError.capacityReached {
            // Expected.
        }
        _ = try limitedStore.transition(id: active.id, to: .cancelled)
        let afterEviction = try limitedStore.enqueue(
            source: .steamAnonymous,
            sourceItemID: "2",
            title: "Replacement",
            appID: "646570",
            publishedFileID: "2",
            method: .directFile
        )
        let limitedRecords = try limitedStore.load()
        precondition(limitedRecords.count == 1 && afterEviction.title == "Replacement", "terminal task was not pruned at the retention limit")

        let warningCapacityStore = DownloadTaskStore(
            fileManager: fileManager,
            directoryURL: root.appendingPathComponent("CompletedWarning", isDirectory: true),
            maximumEntries: 1
        )
        let downloadedButUnindexed = try warningCapacityStore.enqueue(
            source: .steamAnonymous,
            sourceItemID: "9001",
            title: "Downloaded but history write failed",
            appID: "646570",
            publishedFileID: "9001",
            method: .directFile
        )
        _ = try warningCapacityStore.transition(id: downloadedButUnindexed.id, to: .running)
        let completedWithWarning = try warningCapacityStore.transition(
            id: downloadedButUnindexed.id,
            to: .completed,
            errorMessage: "下载已完成，但历史记录保存失败；文件位于 Documents/Downloads/Downloaded-9001/"
        )
        precondition(
            completedWithWarning.status == .completed && completedWithWarning.errorMessage != nil,
            "completed task did not preserve its history-write warning"
        )
        do {
            _ = try warningCapacityStore.enqueue(
                source: .steamAnonymous,
                sourceItemID: "9002",
                title: "Second download",
                appID: "646570",
                publishedFileID: "9002",
                method: .directFile
            )
            preconditionFailure("task capacity pruning discarded a completed task with a history warning")
        } catch DownloadTaskStoreError.capacityReached {
            // Expected: the warning task is the remaining in-app pointer to downloaded files.
        }
        let retainedWarning = try warningCapacityStore.load()
        precondition(
            retainedWarning.count == 1
                && retainedWarning[0].id == downloadedButUnindexed.id
                && retainedWarning[0].errorMessage == completedWithWarning.errorMessage,
            "completed warning task was not preserved at the task-store capacity limit"
        )
        let dismissedWarning = try warningCapacityStore.removeCompleted(id: downloadedButUnindexed.id)
        precondition(
            dismissedWarning.isEmpty,
            "explicitly dismissing the warning did not remove only the task record"
        )
        let enqueueAfterDismissal = try warningCapacityStore.enqueue(
            source: .steamAnonymous,
            sourceItemID: "9002",
            title: "Second download",
            appID: "646570",
            publishedFileID: "9002",
            method: .directFile
        )
        precondition(
            enqueueAfterDismissal.title == "Second download",
            "task capacity did not become available after explicit warning dismissal"
        )

        let fifoStore = DownloadTaskStore(
            fileManager: fileManager,
            directoryURL: root.appendingPathComponent("FIFO", isDirectory: true),
            maximumEntries: 10
        )
        let firstAttempt = try fifoStore.enqueue(
            source: .steamAnonymous,
            sourceItemID: "101",
            title: "First attempt",
            appID: "646570",
            publishedFileID: "101",
            method: .directFile,
            at: Date(timeIntervalSince1970: 300)
        )
        let secondAttempt = try fifoStore.enqueue(
            source: .steamAnonymous,
            sourceItemID: "102",
            title: "Second attempt",
            appID: "646570",
            publishedFileID: "102",
            method: .directFile,
            at: Date(timeIntervalSince1970: 310)
        )
        _ = try fifoStore.transition(id: firstAttempt.id, to: .running, at: Date(timeIntervalSince1970: 320))
        _ = try fifoStore.transition(id: firstAttempt.id, to: .failed, errorMessage: "network error", at: Date(timeIntervalSince1970: 330))
        let requeuedFirst = try fifoStore.transition(id: firstAttempt.id, to: .queued, at: Date(timeIntervalSince1970: 340))
        precondition(requeuedFirst.queueOrder > secondAttempt.queueOrder, "retry did not receive a new queue sequence")
        let secondStillFirst = try fifoStore.nextQueuedTask()
        precondition(secondStillFirst?.id == secondAttempt.id, "retried old task did not move behind items already queued")
        _ = try fifoStore.transition(id: secondAttempt.id, to: .running, at: Date(timeIntervalSince1970: 350))
        _ = try fifoStore.transition(id: secondAttempt.id, to: .cancelled, at: Date(timeIntervalSince1970: 360))
        let taskAfterCancellation = try fifoStore.nextQueuedTask()
        precondition(taskAfterCancellation?.id == firstAttempt.id, "cancelling the active task discarded the next queued task")


        let multiSourceStore = DownloadTaskStore(
            fileManager: fileManager,
            directoryURL: root.appendingPathComponent("MultiSource", isDirectory: true),
            maximumEntries: 10
        )
        let stationTask = try multiSourceStore.enqueue(
            source: .supplyStation,
            sourceItemID: "station-item-42",
            title: "Supply Station task",
            method: .other
        )
        let importedTask = try multiSourceStore.enqueue(
            source: .importedFile,
            sourceItemID: "local-import-7",
            title: "Imported file task",
            method: .other
        )
        precondition(stationTask.appID == nil && stationTask.publishedFileID == nil)
        precondition(importedTask.appID == nil && importedTask.publishedFileID == nil)
        for task in [stationTask, importedTask] {
            _ = try multiSourceStore.transition(id: task.id, to: .running)
            _ = try multiSourceStore.transition(id: task.id, to: .failed, errorMessage: "source test failure")
            let retried = try multiSourceStore.transition(id: task.id, to: .queued)
            precondition(retried.source == task.source && retried.attempt == 2)
        }
        let persistedSources = try multiSourceStore.load()
        precondition(persistedSources.contains { $0.id == stationTask.id && $0.source == .supplyStation })
        precondition(persistedSources.contains { $0.id == importedTask.id && $0.source == .importedFile })

        let legacySupport = root.appendingPathComponent("LegacySupport", isDirectory: true)
        try fileManager.createDirectory(at: legacySupport, withIntermediateDirectories: true)
        let legacyJSON = """
        [
          {
            "id":"00000000-0000-4000-8000-000000000123",
            "source":"steamAnonymous",
            "sourceItemID":"123",
            "title":"Oldest legacy task",
            "appID":"646570",
            "publishedFileID":"123",
            "method":"directFile",
            "createdAt":"1970-01-01T00:00:01Z",
            "updatedAt":"1970-01-01T00:00:02Z",
            "status":"queued",
            "attempt":1,
            "errorMessage":null
          },
          {
            "id":"00000000-0000-4000-8000-000000000124",
            "source":"steamAnonymous",
            "sourceItemID":"124",
            "title":"Legacy task UUID tie-break first",
            "appID":"646570",
            "publishedFileID":"124",
            "method":"directFile",
            "createdAt":"1970-01-01T00:00:03Z",
            "updatedAt":"1970-01-01T00:00:04Z",
            "status":"queued",
            "attempt":1,
            "errorMessage":null
          },
          {
            "id":"00000000-0000-4000-8000-000000000125",
            "source":"steamAnonymous",
            "sourceItemID":"125",
            "title":"Legacy task UUID tie-break second",
            "appID":"646570",
            "publishedFileID":"125",
            "method":"directFile",
            "createdAt":"1970-01-01T00:00:03Z",
            "updatedAt":"1970-01-01T00:00:05Z",
            "status":"queued",
            "attempt":1,
            "errorMessage":null
          }
        ]
        """
        try Data(legacyJSON.utf8).write(to: legacySupport.appendingPathComponent("download-tasks.json"))
        let legacyStore = DownloadTaskStore(fileManager: fileManager, directoryURL: legacySupport)
        let migratedLegacyTasks = try legacyStore.load()
        precondition(migratedLegacyTasks.count == 3, "legacy task migration lost records")
        let migratedQueueOrders = Dictionary(uniqueKeysWithValues: migratedLegacyTasks.map {
            ($0.sourceItemID, $0.queueOrder)
        })
        precondition(
            migratedQueueOrders == ["123": 1, "124": 2, "125": 3],
            "legacy tasks were not ordered by createdAt and UUID"
        )
        let migratedJSON = try String(contentsOf: legacySupport.appendingPathComponent("download-tasks.json"), encoding: .utf8)
        precondition(migratedJSON.contains("\"queueOrder\""), "legacy task file was not rewritten with the new queue order field")

        let invalidLegacySupport = root.appendingPathComponent("InvalidLegacySupport", isDirectory: true)
        try fileManager.createDirectory(at: invalidLegacySupport, withIntermediateDirectories: true)
        let invalidLegacyJSON = legacyJSON.replacingOccurrences(
            of: "\"sourceItemID\":\"123\"",
            with: "\"sourceItemID\":\"https://example.invalid\""
        )
        let invalidLegacyData = Data(invalidLegacyJSON.utf8)
        let invalidLegacyURL = invalidLegacySupport.appendingPathComponent("download-tasks.json")
        try invalidLegacyData.write(to: invalidLegacyURL)
        do {
            _ = try DownloadTaskStore(fileManager: fileManager, directoryURL: invalidLegacySupport).load()
            preconditionFailure("migration rewrote a legacy task record with an invalid URL identifier")
        } catch DownloadTaskStoreError.invalidRecord {
            // Expected: validation must happen before the migration write.
        }
        let invalidLegacyAfter = try Data(contentsOf: invalidLegacyURL)
        precondition(invalidLegacyAfter == invalidLegacyData, "invalid legacy task file was modified during migration")

        do {
            _ = try store.enqueue(
                source: .steamAnonymous,
                sourceItemID: "not-numeric",
                title: "Invalid Steam task",
                appID: "646570",
                publishedFileID: "not-numeric",
                method: .steamPipe
            )
            preconditionFailure("task store accepted invalid Steam identifiers")
        } catch DownloadTaskStoreError.invalidRecord {
            // Expected.
        }
    }

    private static func testDownloadTaskCompletionRecovery() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("WorkshopDownloader-TaskCompletionRecovery-\(UUID().uuidString)", isDirectory: true)
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        let support = root.appendingPathComponent("ApplicationSupport", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }

        let taskStore = DownloadTaskStore(
            fileManager: fileManager,
            directoryURL: support,
            maximumEntries: 10
        )
        let historyStore = DownloadHistoryStore(
            fileManager: fileManager,
            directoryURL: support.appendingPathComponent("History", isDirectory: true)
        )

        func makeRunningTask(
            source: WorkshopSourceKind,
            publishedFileID: String,
            title: String
        ) throws -> DownloadTaskRecord {
            let queued = try taskStore.enqueue(
                source: source,
                sourceItemID: publishedFileID,
                title: title,
                appID: "2868840",
                publishedFileID: publishedFileID,
                method: source == .steamAnonymous ? .directFile : .other
            )
            return try taskStore.transition(id: queued.id, to: .running)
        }

        let successfulTask = try makeRunningTask(
            source: .supplyStation,
            publishedFileID: "7001",
            title: "Successful task"
        )
        let duplicateTask = try makeRunningTask(
            source: .supplyStation,
            publishedFileID: "7001",
            title: "Same Mod, different task"
        )
        let legacyTask = try makeRunningTask(
            source: .supplyStation,
            publishedFileID: "7002",
            title: "Legacy history task"
        )
        let crossSourceTask = try makeRunningTask(
            source: .steamAnonymous,
            publishedFileID: "7003",
            title: "Different source task"
        )

        func recordFixture(
            taskID: UUID?,
            source: WorkshopSourceKind,
            publishedFileID: String,
            folderName: String
        ) throws -> DownloadHistoryEntry {
            let directory = documents.appendingPathComponent(
                "Downloads/TaskRecovery-\(folderName)",
                isDirectory: true
            )
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            let payload = directory.appendingPathComponent("mod.bin")
            try Data("task-recovery-payload".utf8).write(to: payload)
            return try historyStore.record(
                source: source,
                sourceItemID: publishedFileID,
                title: "History \(publishedFileID)",
                appID: "2868840",
                publishedFileID: publishedFileID,
                taskID: taskID,
                method: source == .steamAnonymous ? .directFile : .other,
                fileURLs: [payload],
                documentsDirectory: documents
            )[0]
        }

        let successfulHistory = try recordFixture(
            taskID: successfulTask.id,
            source: .supplyStation,
            publishedFileID: "7001",
            folderName: "success"
        )
        let legacyHistory = try recordFixture(
            taskID: nil,
            source: .supplyStation,
            publishedFileID: "7002",
            folderName: "legacy"
        )
        // Same task ID but a different source must not prove the Steam task complete.
        let wrongSourceHistory = try recordFixture(
            taskID: crossSourceTask.id,
            source: .supplyStation,
            publishedFileID: "7003",
            folderName: "wrong-source"
        )

        precondition(successfulHistory.downloadTaskID == successfulTask.id,
                     "task ID was not persisted with the completed history entry")
        precondition(legacyHistory.downloadTaskID == nil,
                     "history records created without a task ID must remain legacy-compatible")

        let historyEntries = try historyStore.load(documentsDirectory: documents)
        let recovered = try taskStore.recoverAfterRelaunch(
            historyEntries: historyEntries,
            at: Date(timeIntervalSince1970: 500)
        )
        let statusByID = Dictionary(uniqueKeysWithValues: recovered.map { ($0.id, $0.status) })

        precondition(statusByID[successfulTask.id] == .completed,
                     "running task with its exact completed history was not restored as completed")
        precondition(statusByID[duplicateTask.id] == .interrupted,
                     "another task for the same Mod was incorrectly promoted to completed")
        precondition(statusByID[legacyTask.id] == .interrupted,
                     "legacy history without a task ID was incorrectly used as completion proof")
        precondition(statusByID[crossSourceTask.id] == .interrupted,
                     "history from another source was incorrectly used as completion proof")
        precondition(
            recovered.first(where: { $0.id == successfulTask.id })?.errorMessage == nil,
            "successfully recovered task retained an interruption warning"
        )
        precondition(
            recovered.first(where: { $0.id == duplicateTask.id })?.errorMessage?.contains("从头下载") == true,
            "unverified running task did not retain the restart explanation"
        )
        _ = wrongSourceHistory
    }

    private static func testCompletedTaskHistoryMatchesSource() throws {
        let now = Date(timeIntervalSince1970: 1_765_000_000)
        let steamTask = DownloadTaskRecord(
            id: UUID(),
            queueOrder: 1,
            source: .steamAnonymous,
            sourceItemID: "123456",
            title: "Same Workshop identity",
            appID: "2868840",
            publishedFileID: "123456",
            method: .steamPipe,
            createdAt: now,
            updatedAt: now,
            status: .completed,
            attempt: 1,
            errorMessage: nil,
            failureKind: nil,
            steamBranch: nil,
            steamManifestID: nil
        )
        let supplyStationTask = DownloadTaskRecord(
            id: UUID(),
            queueOrder: 2,
            source: .supplyStation,
            sourceItemID: "123456",
            title: "Same Workshop identity",
            appID: "2868840",
            publishedFileID: "123456",
            method: .other,
            createdAt: now,
            updatedAt: now,
            status: .completed,
            attempt: 1,
            errorMessage: nil,
            failureKind: nil,
            steamBranch: nil,
            steamManifestID: nil
        )
        let steamHistory = DownloadHistoryEntry(
            id: UUID(),
            downloadTaskID: nil,
            source: .steamAnonymous,
            sourceItemID: "123456",
            title: "Steam copy",
            gameName: nil,
            authorName: nil,
            version: nil,
            appID: "2868840",
            publishedFileID: "123456",
            method: .steamPipe,
            relativePaths: ["Downloads/Steam-123456/mod.pck"],
            totalBytes: 1,
            completedAt: now
        )

        precondition(
            DownloadTaskStore.hasMatchingHistory(for: steamTask, in: [steamHistory]),
            "Steam task did not match its own source-qualified history"
        )
        precondition(
            !DownloadTaskStore.hasMatchingHistory(for: supplyStationTask, in: [steamHistory]),
            "Supply Station task incorrectly matched Steam history with the same AppID/PublishedFileID"
        )
        precondition(
            !DownloadTaskStore.hasMatchingHistory(for: steamTask, in: []),
            "completed task without matching history was not identified as orphaned"
        )
        precondition(
            DownloadTaskStore.shouldRemoveCompletedTaskWithoutHistory(steamTask, in: []),
            "completed task without history and without a warning should be reconciled away"
        )
        var completedWithHistoryWarning = steamTask
        completedWithHistoryWarning.errorMessage = "下载已完成，但历史记录保存失败；文件位于 Documents/Downloads/Mod-123456/"
        precondition(
            !DownloadTaskStore.shouldRemoveCompletedTaskWithoutHistory(completedWithHistoryWarning, in: []),
            "completed download with a history persistence warning was incorrectly reconciled away"
        )
        precondition(
            !DownloadTaskStore.shouldRemoveCompletedTaskWithoutHistory(completedWithHistoryWarning, in: [steamHistory]),
            "completed warning task should remain available until its warning is explicitly dismissed"
        )
    }

    private static func testDownloadOutputDirectoryCleanup() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("WorkshopDownloader-DirectoryCleanup-\(UUID().uuidString)", isDirectory: true)
        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        try fileManager.createDirectory(at: downloads, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }

        let firstReservation = try DownloadOutputDirectoryCleanup.createUniqueDirectory(
            baseName: "new-mod",
            under: downloads
        )
        precondition(firstReservation.name == "new-mod", "an unused output name was not reserved")
        precondition(fileManager.fileExists(atPath: firstReservation.url.path), "reserved output directory was not created")

        let secondReservation = try DownloadOutputDirectoryCleanup.createUniqueDirectory(
            baseName: "new-mod",
            under: downloads
        )
        precondition(
            secondReservation.name != firstReservation.name
                && secondReservation.name.hasPrefix("new-mod-"),
            "a concurrent or pre-existing reservation reused the same directory"
        )
        DownloadOutputDirectoryCleanup.removeIfEmpty(firstReservation.url, under: downloads)
        DownloadOutputDirectoryCleanup.removeIfEmpty(secondReservation.url, under: downloads)

        let emptyDirectory = downloads.appendingPathComponent("empty-mod", isDirectory: true)
        try fileManager.createDirectory(at: emptyDirectory, withIntermediateDirectories: false)
        let collisionReservation = try DownloadOutputDirectoryCleanup.createUniqueDirectory(
            baseName: "empty-mod",
            under: downloads
        )
        precondition(
            collisionReservation.name != "empty-mod"
                && collisionReservation.name.hasPrefix("empty-mod-"),
            "an existing empty user folder was reused"
        )
        DownloadOutputDirectoryCleanup.removeIfEmpty(
            collisionReservation.url,
            under: downloads
        )
        precondition(
            fileManager.fileExists(atPath: emptyDirectory.path),
            "failed-download cleanup could remove a pre-existing empty user folder"
        )

        let nonEmptyDirectory = downloads.appendingPathComponent("non-empty-mod", isDirectory: true)
        try fileManager.createDirectory(at: nonEmptyDirectory, withIntermediateDirectories: false)
        let keepFile = nonEmptyDirectory.appendingPathComponent("untracked.txt")
        try Data("keep".utf8).write(to: keepFile)
        DownloadOutputDirectoryCleanup.removeIfEmpty(nonEmptyDirectory, under: downloads)
        precondition(fileManager.fileExists(atPath: keepFile.path), "cleanup deleted an untracked file")
        precondition(fileManager.fileExists(atPath: nonEmptyDirectory.path), "cleanup deleted a non-empty folder")

        let outsideDirectory = root.appendingPathComponent("outside", isDirectory: true)
        try fileManager.createDirectory(at: outsideDirectory, withIntermediateDirectories: false)
        DownloadOutputDirectoryCleanup.removeIfEmpty(outsideDirectory, under: downloads)
        precondition(fileManager.fileExists(atPath: outsideDirectory.path), "cleanup removed a folder outside Downloads")

        let linkedRootTarget = root.appendingPathComponent("linked-downloads-target", isDirectory: true)
        try fileManager.createDirectory(at: linkedRootTarget, withIntermediateDirectories: false)
        let linkedRoot = root.appendingPathComponent("linked-downloads", isDirectory: true)
        try fileManager.createSymbolicLink(at: linkedRoot, withDestinationURL: linkedRootTarget)
        do {
            _ = try DownloadOutputDirectoryCleanup.createUniqueDirectory(
                baseName: "must-not-follow",
                under: linkedRoot
            )
            preconditionFailure("output directory allocation followed a symlinked Downloads root")
        } catch DirectDownloadError.invalidOutputDirectory {
            // Expected: the Downloads root itself must be a real directory.
        }
        let linkedRootTargetContents = try fileManager.contentsOfDirectory(atPath: linkedRootTarget.path)
        precondition(
            linkedRootTargetContents.isEmpty,
            "atomic directory allocation wrote through a symlinked Downloads root"
        )
        let danglingRootTarget = root.appendingPathComponent("not-created-target", isDirectory: true)
        let danglingRoot = root.appendingPathComponent("dangling-downloads", isDirectory: true)
        try fileManager.createSymbolicLink(at: danglingRoot, withDestinationURL: danglingRootTarget)
        do {
            _ = try DownloadOutputDirectoryCleanup.createUniqueDirectory(
                baseName: "must-not-create-through-dangling-link",
                under: danglingRoot
            )
            preconditionFailure("output directory allocation followed a dangling Downloads symlink")
        } catch DirectDownloadError.invalidOutputDirectory {
            // Expected: lstat must reject the symlink before attempting mkdir through it.
        }
        precondition(
            !fileManager.fileExists(atPath: danglingRootTarget.path),
            "Downloads setup created a directory through a dangling symlink"
        )

        let freshParent = root.appendingPathComponent("fresh-parent", isDirectory: true)
        try fileManager.createDirectory(at: freshParent, withIntermediateDirectories: false)
        let freshDownloads = freshParent.appendingPathComponent("Downloads", isDirectory: true)
        let freshReservation = try DownloadOutputDirectoryCleanup.createUniqueDirectory(
            baseName: "first-download",
            under: freshDownloads
        )
        precondition(
            DownloadOutputDirectoryCleanup.isRealDirectory(at: freshDownloads)
                && fileManager.fileExists(atPath: freshReservation.url.path),
            "a missing Downloads root was not created safely"
        )
        DownloadOutputDirectoryCleanup.removeIfEmpty(freshReservation.url, under: freshDownloads)

        let symlinkTarget = downloads.appendingPathComponent("symlink-target", isDirectory: true)
        try fileManager.createDirectory(at: symlinkTarget, withIntermediateDirectories: false)
        let symlink = downloads.appendingPathComponent("symlink-mod", isDirectory: true)
        try fileManager.createSymbolicLink(at: symlink, withDestinationURL: symlinkTarget)
        DownloadOutputDirectoryCleanup.removeIfEmpty(symlink, under: downloads)
        let symlinkAttributes = try fileManager.attributesOfItem(atPath: symlink.path)
        precondition(
            symlinkAttributes[.type] as? FileAttributeType == .typeSymbolicLink,
            "cleanup followed or removed a symbolic-link output directory"
        )
        precondition(fileManager.fileExists(atPath: symlinkTarget.path), "cleanup removed a symlink target")
    }

    private static func testPrerequisiteDownloadPlanStore() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("WorkshopDownloader-PrerequisitePlans-\\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }

        let store = PrerequisiteDownloadPlanStore(fileManager: fileManager, directoryURL: root)
        let initiallyLoadedPlans = try store.load()
        precondition(initiallyLoadedPlans.isEmpty, "new prerequisite plan store was not empty")

        let planID = UUID()
        let plan = PersistedPrerequisiteDownloadPlan(
            id: planID,
            parentSource: .steamAnonymous,
            parentSourceItemID: "3737336234",
            parentTitle: "Minty Spire 2",
            parentAppID: "2868840",
            parentPublishedFileID: "3737336234",
            parentMethod: .steamPipe,
            requiredItems: [
                PersistedPrerequisiteDownloadItem(publishedFileID: "3737335127", title: "BaseLib"),
                PersistedPrerequisiteDownloadItem(publishedFileID: "3747602295", title: "RitsuLib")
            ],
            locallyAvailableIDs: ["3737335127"],
            skippedIDs: [],
            unresolvedIDs: ["3747602295"],
            localAvailabilityVerified: true,
            unavailableReason: "部分依赖信息尚未核实"
        )
        try store.save([plan])
        let restored = try store.load()
        precondition(restored == [plan], "prerequisite workflow snapshot did not survive store recreation")
        precondition(restored.first?.id == planID, "workflow identity changed after restoration")

        do {
            try store.save(Array(repeating: plan, count: 11))
            preconditionFailure("prerequisite plan store accepted more than ten records")
        } catch PrerequisiteDownloadPlanStoreError.invalidRecord {
            // Expected; the previous valid file must remain intact.
        }
        let plansAfterBoundRejection = try store.load()
        precondition(plansAfterBoundRejection == [plan], "rejected write overwrote the previous valid plans")

        let invalidPlan = PersistedPrerequisiteDownloadPlan(
            id: UUID(),
            parentSource: .importedFile,
            parentSourceItemID: "local-file",
            parentTitle: "Imported",
            parentAppID: "2868840",
            parentPublishedFileID: "3737336234",
            parentMethod: .other,
            requiredItems: [],
            locallyAvailableIDs: [],
            skippedIDs: [],
            unresolvedIDs: [],
            localAvailabilityVerified: true,
            unavailableReason: nil
        )
        do {
            try store.save([invalidPlan])
            preconditionFailure("prerequisite plan store accepted a local-file parent")
        } catch PrerequisiteDownloadPlanStoreError.invalidRecord {
            // Expected.
        }
        let plansAfterSourceRejection = try store.load()
        precondition(plansAfterSourceRejection == [plan], "invalid parent source damaged existing workflow data")

        do {
            try store.save([plan, plan])
            preconditionFailure("prerequisite plan store accepted duplicate workflow identities")
        } catch PrerequisiteDownloadPlanStoreError.invalidRecord {
            // Expected.
        }
        let plansAfterDuplicateIDRejection = try store.load()
        precondition(plansAfterDuplicateIDRejection == [plan], "duplicate workflow IDs damaged existing data")

        let overlappingStatePlan = PersistedPrerequisiteDownloadPlan(
            id: UUID(),
            parentSource: plan.parentSource,
            parentSourceItemID: plan.parentSourceItemID,
            parentTitle: plan.parentTitle,
            parentAppID: plan.parentAppID,
            parentPublishedFileID: plan.parentPublishedFileID,
            parentMethod: plan.parentMethod,
            requiredItems: plan.requiredItems,
            locallyAvailableIDs: ["3737335127"],
            skippedIDs: [],
            unresolvedIDs: ["3737335127"],
            localAvailabilityVerified: true,
            unavailableReason: nil
        )
        do {
            try store.save([overlappingStatePlan])
            preconditionFailure("prerequisite plan store accepted contradictory item states")
        } catch PrerequisiteDownloadPlanStoreError.invalidRecord {
            // Expected.
        }
        let plansAfterStateRejection = try store.load()
        precondition(plansAfterStateRejection == [plan], "contradictory workflow states damaged existing data")

        let unsafeReasonPlan = PersistedPrerequisiteDownloadPlan(
            id: UUID(),
            parentSource: plan.parentSource,
            parentSourceItemID: plan.parentSourceItemID,
            parentTitle: plan.parentTitle,
            parentAppID: plan.parentAppID,
            parentPublishedFileID: plan.parentPublishedFileID,
            parentMethod: plan.parentMethod,
            requiredItems: plan.requiredItems,
            locallyAvailableIDs: plan.locallyAvailableIDs,
            skippedIDs: plan.skippedIDs,
            unresolvedIDs: plan.unresolvedIDs,
            localAvailabilityVerified: plan.localAvailabilityVerified,
            unavailableReason: "Request failed: https://example.invalid/?token=secret"
        )
        do {
            try store.save([unsafeReasonPlan])
            preconditionFailure("prerequisite plan store accepted a URL in its persisted reason")
        } catch PrerequisiteDownloadPlanStoreError.invalidRecord {
            // Expected.
        }
        let plansAfterReasonRejection = try store.load()
        precondition(plansAfterReasonRejection == [plan], "unsafe workflow reason damaged existing data")

        let storeURL = root.appendingPathComponent("prerequisite-download-plans.json")
        try Data("{invalid-json".utf8).write(to: storeURL, options: .atomic)
        do {
            _ = try store.load()
            preconditionFailure("prerequisite plan store accepted malformed JSON")
        } catch PrerequisiteDownloadPlanStoreError.invalidRecord {
            // Expected.
        }

        try Data(repeating: 0x41, count: 262_145).write(to: storeURL, options: .atomic)
        do {
            _ = try store.load()
            preconditionFailure("prerequisite plan store accepted an oversized file")
        } catch PrerequisiteDownloadPlanStoreError.storeTooLarge {
            // Expected.
        }
    }

    private static func testSteamAppInfoWorkshopDepotParser() throws {
        let appInfo = """
        // App metadata with nested depot configuration.
        "appinfo"
        {
            "appid" "646570"
            "common" { "name" "Public Test App" }
            "depots"
            {
                "228980" { "name" "Steamworks Common Redistributables" }
                "workshopdepot" "646571"
            }
        }
        """
        let depot = try SteamAppInfoParser.workshopDepotID(from: Data(appInfo.utf8) + Data([0]))
        precondition(depot == 646571)
        let appMetadata = try SteamAppInfoParser.metadata(from: Data(appInfo.utf8) + Data([0]))
        precondition(appMetadata.workshopDepotID == 646571)
        precondition(appMetadata.freeToDownload == nil, "missing FreeToDownload must remain unknown")
        precondition(appMetadata.appBranches.isEmpty, "missing depots.branches must remain an empty list")

        let branchAppInfo = """
        "appinfo" {
            "depots" {
                "branches" {
                    "public" { "buildid" "100" "description" "Default" "timeupdated" "1700000000" }
                    "z-preview" { "buildid" "300" "description" "Preview" "timeupdated" "1700000300" "pwdrequired" "0" }
                    "a-legacy" { "buildid" "50" "description" "Legacy" "timeupdated" "1699999900" "pwdrequired" "1" }
                }
                "workshopdepot" "646571"
                "646571" {
                    "manifests" {
                        "public-beta" { "gid" "1234567890123456790" "size" "2048" }
                        "public" { "gid" "1234567890123456789" "size" "1024" }
                    }
                }
            }
        }
        """
        let branchMetadata = try SteamAppInfoParser.metadata(from: Data(branchAppInfo.utf8))
        precondition(branchMetadata.workshopDepotID == 646571)
        precondition(
            branchMetadata.workshopDepotManifests == [
                SteamAppInfoDepotManifest(branch: "public", manifestID: 1_234_567_890_123_456_789),
                SteamAppInfoDepotManifest(branch: "public-beta", manifestID: 1_234_567_890_123_456_790)
            ],
            "Existing Workshop depot metadata must remain unchanged"
        )
        precondition(branchMetadata.appBranches.map(\.name) == ["public", "z-preview", "a-legacy"])
        precondition(branchMetadata.appBranches.map(\.orderIndex) == [0, 1, 2])
        precondition(branchMetadata.appBranches[0].buildID == "100")
        precondition(branchMetadata.appBranches[0].description == "Default")
        precondition(branchMetadata.appBranches[0].timeUpdated == 1_700_000_000)
        precondition(branchMetadata.appBranches[0].passwordRequired == nil)
        precondition(branchMetadata.appBranches[1].passwordRequired == false)
        precondition(branchMetadata.appBranches[2].passwordRequired == true)

        // Steam CM PICS AppInfo/PackageInfo buffers use binary KeyValues, whose
        // null-terminated names and strings legitimately contain NUL bytes.
        func appendBinaryKey(_ key: String, to data: inout Data) {
            data.append(contentsOf: key.utf8)
            data.append(0)
        }
        func appendBinaryString(_ key: String, _ value: String, to data: inout Data) {
            data.append(1)
            appendBinaryKey(key, to: &data)
            data.append(contentsOf: value.utf8)
            data.append(0)
        }
        func appendBinaryUInt32(_ value: UInt32, to data: inout Data) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
        }
        func appendBinaryWideString(_ key: String, _ value: String, to data: inout Data) {
            data.append(5)
            appendBinaryKey(key, to: &data)
            let codeUnits = Array(value.utf16) + [0]
            appendBinaryUInt32(UInt32(codeUnits.count), to: &data)
            for codeUnit in codeUnits {
                var littleEndian = codeUnit.littleEndian
                withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
            }
        }
        func appendBinaryBlob(_ key: String, _ value: [UInt8], to data: inout Data) {
            data.append(9)
            appendBinaryKey(key, to: &data)
            appendBinaryUInt32(UInt32(value.count), to: &data)
            data.append(contentsOf: value)
        }
        func appendBinaryUInt16(_ value: UInt16, to data: inout Data) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
        }
        func appendBinaryWideStringWithoutTerminator(_ key: String, _ value: String, to data: inout Data) {
            data.append(5)
            appendBinaryKey(key, to: &data)
            let codeUnits = Array(value.utf16)
            appendBinaryUInt16(UInt16(codeUnits.count), to: &data)
            for codeUnit in codeUnits {
                var littleEndian = codeUnit.littleEndian
                withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
            }
        }
        func appendBinaryObjectStart(_ key: String, to data: inout Data) {
            data.append(0)
            appendBinaryKey(key, to: &data)
        }
        func appendBinaryObjectEnd(to data: inout Data) {
            data.append(8)
        }
        func appendBinaryInt32(_ key: String, _ value: Int32, to data: inout Data) {
            data.append(2)
            appendBinaryKey(key, to: &data)
            var bits = UInt32(bitPattern: value).littleEndian
            withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
        }

        func appendBinaryInt64(_ key: String, _ value: Int64, to data: inout Data) {
            data.append(10)
            appendBinaryKey(key, to: &data)
            var bits = UInt64(bitPattern: value).littleEndian
            withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
        }
        func appendBinaryPackageAccessFixture(to data: inout Data) {
            appendBinaryObjectStart("packageinfo", to: &data)
            appendBinaryObjectStart("appids", to: &data)
            appendBinaryInt32("0", 646570, to: &data)
            appendBinaryInt32("1", 2868840, to: &data)
            appendBinaryObjectEnd(to: &data)
            appendBinaryObjectStart("depotids", to: &data)
            appendBinaryInt32("0", 646570, to: &data)
            appendBinaryInt32("1", 2868840, to: &data)
            appendBinaryObjectEnd(to: &data)
            appendBinaryObjectEnd(to: &data)
        }

        var binaryAppInfo = Data()
        appendBinaryObjectStart("appinfo", to: &binaryAppInfo)
        appendBinaryObjectStart("common", to: &binaryAppInfo)
        appendBinaryString("FreeToDownload", "0", to: &binaryAppInfo)
        appendBinaryObjectEnd(to: &binaryAppInfo)
        appendBinaryObjectStart("depots", to: &binaryAppInfo)
        appendBinaryObjectStart("branches", to: &binaryAppInfo)
        appendBinaryObjectStart("public", to: &binaryAppInfo)
        appendBinaryString("buildid", "100", to: &binaryAppInfo)
        // Public branch deliberately omits pwdrequired; Steam defaults it to no password.
        appendBinaryObjectEnd(to: &binaryAppInfo)
        appendBinaryObjectStart("z-preview", to: &binaryAppInfo)
        appendBinaryString("buildid", "300", to: &binaryAppInfo)
        appendBinaryString("pwdrequired", "0", to: &binaryAppInfo)
        appendBinaryObjectEnd(to: &binaryAppInfo)
        appendBinaryObjectEnd(to: &binaryAppInfo)
        appendBinaryString("workshopdepot", "646571", to: &binaryAppInfo)
        appendBinaryObjectEnd(to: &binaryAppInfo)
        appendBinaryObjectEnd(to: &binaryAppInfo)
        let binaryMetadata = try SteamAppInfoParser.metadata(from: binaryAppInfo)
        precondition(binaryMetadata.freeToDownload == false)
        precondition(binaryMetadata.workshopDepotID == 646571)
        precondition(binaryMetadata.appBranches.map(\.name) == ["public", "z-preview"])
        precondition(binaryMetadata.appBranches.map(\.orderIndex) == [0, 1])
        precondition(binaryMetadata.appBranches[0].passwordRequired == nil)
        precondition(binaryMetadata.appBranches[1].buildID == "300")
        precondition(binaryMetadata.appBranches[1].passwordRequired == false)

        let freeToDownloadAppInfo = """
        "appinfo" {
            "common" { "FreeToDownload" "1" }
            "depots" { "workshopdepot" "646571" }
        }
        """
        let freeMetadata = try SteamAppInfoParser.metadata(from: Data(freeToDownloadAppInfo.utf8))
        precondition(freeMetadata.freeToDownload == true)
        precondition(freeMetadata.workshopDepotID == 646571)

        let paidAppInfo = """
        "appinfo" { "common" { "FreeToDownload" "0" } }
        """
        let paidMetadata = try SteamAppInfoParser.metadata(from: Data(paidAppInfo.utf8))
        precondition(paidMetadata.freeToDownload == false)
        precondition(paidMetadata.workshopDepotID == nil)

        let packageResponse = SteamProtobufMessage.fieldBytes(
            3,
            SteamProtobufMessage.fieldVarint(1, 17906)
                + SteamProtobufMessage.fieldVarint(2, 123)
                + SteamProtobufMessage.fieldBytes(5, Data("package-buffer".utf8))
        )
        let parsedPackage = try SteamPICSPayloadParser.packageInfo(
            responseBodies: [packageResponse],
            requestedPackageID: 17906
        )
        precondition(parsedPackage.packageInfoBuffer == Data("package-buffer".utf8))
        precondition(!parsedPackage.missingToken)
        precondition(!parsedPackage.unknownPackageID)

        let unknownPackageResponse = SteamProtobufMessage.fieldVarint(4, 17906)
        let parsedUnknownPackage = try SteamPICSPayloadParser.packageInfo(
            responseBodies: [unknownPackageResponse],
            requestedPackageID: 17906
        )
        precondition(parsedUnknownPackage.unknownPackageID)

        let anonymousPackage = """
        "packageinfo" {
            "appids" { "0" "646570" "1" "2868840" }
            "depotids" { "0" "646570" "1" "2868840" }
        }
        """
        let packageAccess = try SteamAppInfoParser.anonymousPackageAccess(
            from: Data(anonymousPackage.utf8),
            appID: 2868840,
            depotID: 2868840
        )
        precondition(packageAccess.containsAppID)
        precondition(packageAccess.containsDepotID)
        precondition(packageAccess.appIDCount == 2)
        precondition(packageAccess.depotIDCount == 2)

        // PICS PackageInfo.buffer has a four-byte prefix. Its KV1 tree
        // begins with an object named by the decimal package ID.
        var picsPackageInfoBuffer = Data([0x01, 0x00, 0x00, 0x00])
        appendBinaryObjectStart("17906", to: &picsPackageInfoBuffer)
        appendBinaryInt32("packageid", 17906, to: &picsPackageInfoBuffer)
        appendBinaryObjectStart("appids", to: &picsPackageInfoBuffer)
        appendBinaryInt32("0", 646570, to: &picsPackageInfoBuffer)
        appendBinaryInt32("1", 2868840, to: &picsPackageInfoBuffer)
        appendBinaryObjectEnd(to: &picsPackageInfoBuffer)
        appendBinaryObjectStart("depotids", to: &picsPackageInfoBuffer)
        appendBinaryInt32("0", 646570, to: &picsPackageInfoBuffer)
        appendBinaryInt32("1", 2868840, to: &picsPackageInfoBuffer)
        appendBinaryObjectEnd(to: &picsPackageInfoBuffer)
        appendBinaryObjectEnd(to: &picsPackageInfoBuffer)
        let picsPackageAccess = try SteamAppInfoParser.anonymousPackageAccess(
            fromPICSBuffer: picsPackageInfoBuffer,
            packageID: 17906,
            appID: 2868840,
            depotID: 2868840
        )
        precondition(picsPackageAccess.containsAppID && picsPackageAccess.containsDepotID)
        precondition(picsPackageAccess.appIDCount == 2 && picsPackageAccess.depotIDCount == 2)

        do {
            _ = try SteamAppInfoParser.anonymousPackageAccess(
                fromPICSBuffer: picsPackageInfoBuffer,
                packageID: 17907,
                appID: 2868840,
                depotID: 2868840
            )
            preconditionFailure("PICS PackageInfo root must match the requested package ID")
        } catch SteamAppInfoParserError.malformedKeyValues {
            // Expected: the payload root belongs to package 17906.
        }

        var binaryPackageInfo = Data()
        appendBinaryObjectStart("packageinfo", to: &binaryPackageInfo)
        appendBinaryObjectStart("appids", to: &binaryPackageInfo)
        appendBinaryInt32("0", 646570, to: &binaryPackageInfo)
        appendBinaryInt32("1", 2868840, to: &binaryPackageInfo)
        appendBinaryObjectEnd(to: &binaryPackageInfo)
        appendBinaryObjectStart("depotids", to: &binaryPackageInfo)
        appendBinaryInt32("0", 646570, to: &binaryPackageInfo)
        appendBinaryInt32("1", 2868840, to: &binaryPackageInfo)
        appendBinaryObjectEnd(to: &binaryPackageInfo)
        // Unrelated but valid KV1 node types must not invalidate package IDs.
        appendBinaryWideString("diagnostic_name", "Anonymous package", to: &binaryPackageInfo)
        appendBinaryBlob("opaque_metadata", [0x00, 0xFF, 0x10, 0x80], to: &binaryPackageInfo)
        appendBinaryObjectEnd(to: &binaryPackageInfo)
        let binaryPackageAccess = try SteamAppInfoParser.anonymousPackageAccess(
            from: binaryPackageInfo,
            appID: 2868840,
            depotID: 2868840
        )
        precondition(binaryPackageAccess.containsAppID)
        precondition(binaryPackageAccess.containsDepotID)
        precondition(binaryPackageAccess.appIDCount == 2)
        precondition(binaryPackageAccess.depotIDCount == 2)

        // Binary node types 9 (TAB) and 10 (LF) must be recognized before
        // text whitespace is stripped from the first byte.
        var binaryBlobLeadingPackage = Data()
        appendBinaryBlob("leading_blob", [0x00, 0xFF], to: &binaryBlobLeadingPackage)
        appendBinaryPackageAccessFixture(to: &binaryBlobLeadingPackage)
        appendBinaryObjectEnd(to: &binaryBlobLeadingPackage)
        let blobLeadingAccess = try SteamAppInfoParser.anonymousPackageAccess(
            from: binaryBlobLeadingPackage,
            appID: 2868840,
            depotID: 2868840
        )
        precondition(blobLeadingAccess.containsAppID && blobLeadingAccess.containsDepotID)

        var binaryInt64LeadingPackage = Data()
        appendBinaryInt64("leading_counter", 42, to: &binaryInt64LeadingPackage)
        appendBinaryPackageAccessFixture(to: &binaryInt64LeadingPackage)
        appendBinaryObjectEnd(to: &binaryInt64LeadingPackage)
        let int64LeadingAccess = try SteamAppInfoParser.anonymousPackageAccess(
            from: binaryInt64LeadingPackage,
            appID: 2868840,
            depotID: 2868840
        )
        precondition(int64LeadingAccess.containsAppID && int64LeadingAccess.containsDepotID)

        // VBKV magic-header variant: four-byte header, four-byte CRC field,
        // and Source 2's Int16-count WideString without a trailing NUL.
        var source2PackageBody = Data()
        appendBinaryObjectStart("packageinfo", to: &source2PackageBody)
        appendBinaryObjectStart("appids", to: &source2PackageBody)
        appendBinaryInt32("0", 646570, to: &source2PackageBody)
        appendBinaryInt32("1", 2868840, to: &source2PackageBody)
        appendBinaryObjectEnd(to: &source2PackageBody)
        appendBinaryObjectStart("depotids", to: &source2PackageBody)
        appendBinaryInt32("0", 646570, to: &source2PackageBody)
        appendBinaryInt32("1", 2868840, to: &source2PackageBody)
        appendBinaryObjectEnd(to: &source2PackageBody)
        appendBinaryWideStringWithoutTerminator("diagnostic_name", "Anonymous package", to: &source2PackageBody)
        appendBinaryBlob("opaque_metadata", [0x00, 0xFF, 0x10, 0x80], to: &source2PackageBody)
        appendBinaryObjectEnd(to: &source2PackageBody)
        var magicHeaderPackage = Data([0x56, 0x42, 0x4B, 0x56])
        appendBinaryUInt32(0, to: &magicHeaderPackage) // CRC field is skipped by Valve's reader.
        magicHeaderPackage.append(source2PackageBody)
        let magicHeaderAccess = try SteamAppInfoParser.anonymousPackageAccess(
            from: magicHeaderPackage,
            appID: 2868840,
            depotID: 2868840
        )
        precondition(magicHeaderAccess.containsAppID)
        precondition(magicHeaderAccess.containsDepotID)
        precondition(magicHeaderAccess.appIDCount == 2)
        precondition(magicHeaderAccess.depotIDCount == 2)

        do {
            _ = try SteamAppInfoParser.anonymousPackageAccess(
                from: Data([0x56, 0x42, 0x4B, 0x56]),
                appID: 2868840,
                depotID: 2868840
            )
            preconditionFailure("truncated VBKV headers must be rejected")
        } catch SteamAppInfoParserError.malformedKeyValuesAt(_, _) {
            // Expected: binary parser rejected the truncated header with an offset.
        } catch SteamAppInfoParserError.malformedKeyValues {
            // Expected.
        }

        var truncatedBlob = Data()
        truncatedBlob.append(9)
        appendBinaryKey("payload", to: &truncatedBlob)
        appendBinaryUInt32(4, to: &truncatedBlob)
        truncatedBlob.append(contentsOf: [0xAA, 0xBB])
        truncatedBlob.append(8)
        do {
            _ = try SteamAppInfoParser.anonymousPackageAccess(
                from: truncatedBlob,
                appID: 2868840,
                depotID: 2868840
            )
            preconditionFailure("truncated binary blobs must be rejected")
        } catch SteamAppInfoParserError.malformedKeyValuesAt(_, _) {
            // Expected: binary parser rejected the truncated blob with an offset.
        } catch SteamAppInfoParserError.malformedKeyValues {
            // Expected.
        }

        let malformedFreeToDownload = """
        "appinfo" { "common" { "FreeToDownload" "sometimes" } }
        """
        do {
            _ = try SteamAppInfoParser.metadata(from: Data(malformedFreeToDownload.utf8))
            preconditionFailure("unknown FreeToDownload values must be rejected")
        } catch SteamAppInfoParserError.malformedKeyValues {
            // Expected.
        }

        let zeroDepot = """
        "appinfo" { "depots" { "workshopdepot" "0" } }
        """
        let zeroDepotResult = try SteamAppInfoParser.workshopDepotID(from: Data(zeroDepot.utf8))
        precondition(zeroDepotResult == nil)

        let noDepot = """
        "appinfo" { "depots" { "228980" { "name" "Other Depot" } } }
        """
        let noDepotResult = try SteamAppInfoParser.workshopDepotID(from: Data(noDepot.utf8))
        precondition(noDepotResult == nil)

        // A similarly named key outside depots must never be mistaken for the Workshop depot.
        let unrelatedDepot = """
        "appinfo" {
            "common" { "workshopdepot" "999999" }
            "depots" { "228980" { "name" "Other Depot" } }
        }
        """
        let unrelatedDepotResult = try SteamAppInfoParser.workshopDepotID(from: Data(unrelatedDepot.utf8))
        precondition(unrelatedDepotResult == nil)

        // workshopdepot must be a scalar UInt32, not a nested object or arbitrary text.
        let malformedDepot = """
        "appinfo" { "depots" { "workshopdepot" { "id" "646571" } } }
        """
        do {
            _ = try SteamAppInfoParser.workshopDepotID(from: Data(malformedDepot.utf8))
            preconditionFailure("nested workshopdepot values must be rejected")
        } catch SteamAppInfoParserError.malformedKeyValues {
            // Expected.
        }

        // Braces are tokens too; object-heavy AppInfo must obey the same parser budget.
        let tokenFlood = "\"appinfo\" { \"depots\" { "
            + (0..<100_001).map { "\"depot-\($0)\" { }" }.joined(separator: " ")
            + " } }"
        do {
            _ = try SteamAppInfoParser.workshopDepotID(from: Data(tokenFlood.utf8))
            preconditionFailure("AppInfo parser must cap brace and value tokens together")
        } catch SteamAppInfoParserError.malformedKeyValues {
            // Expected.
        }

        let duplicateKey = """
        "appinfo" { "depots" { "workshopdepot" "123" "workshopdepot" "456" } }
        """
        do {
            _ = try SteamAppInfoParser.workshopDepotID(from: Data(duplicateKey.utf8))
            preconditionFailure("duplicate AppInfo keys must be rejected")
        } catch SteamAppInfoParserError.malformedKeyValues {
            // Expected.
        }

        do {
            _ = try SteamAppInfoParser.workshopDepotID(from: Data([0xFF, 0xFE]))
            preconditionFailure("invalid AppInfo UTF-8 must be rejected")
        } catch SteamAppInfoParserError.invalidUTF8 {
            // Expected.
        }

        do {
            _ = try SteamAppInfoParser.workshopDepotID(from: Data([
                0x22, 0x61, 0x22, 0x20, 0x22, 0x62, 0x00, 0x63, 0x22
            ]))
            preconditionFailure("embedded NUL bytes must be rejected")
        } catch SteamAppInfoParserError.embeddedNull {
            // Expected.
        }
    }

    private static func testSteamCMPublishedFileVersionProtocol() throws {
        let appID: UInt32 = 2868840
        let publishedFileID: UInt64 = 3_848_453_998
        let requestBody = SteamCMMessageBuilder.publishedFileItemInfoRequestBody(
            appID: appID,
            publishedFileID: publishedFileID
        )
        let requestFields = try SteamProtobufMessage.decode(requestBody)
        precondition(SteamProtobufMessage.firstVarint(1, in: requestFields) == UInt64(appID))
        precondition(SteamProtobufMessage.firstVarint(4, in: requestFields) == 6)
        guard let itemRequestData = SteamProtobufMessage.firstBytes(3, in: requestFields) else {
            preconditionFailure("GetItemInfo request omitted its Workshop item")
        }
        let itemRequestFields = try SteamProtobufMessage.decode(itemRequestData)
        precondition(SteamProtobufMessage.firstFixed64(1, in: itemRequestFields) == publishedFileID)
        precondition(SteamProtobufMessage.firstVarint(3, in: itemRequestFields) == 6)

        let historyRequestFields = try SteamProtobufMessage.decode(
            SteamCMMessageBuilder.publishedFileChangeHistoryRequestBody(
                publishedFileID: publishedFileID,
                count: 25,
                language: 6
            )
        )
        precondition(SteamProtobufMessage.firstFixed64(1, in: historyRequestFields) == publishedFileID)
        precondition(SteamProtobufMessage.firstVarint(3, in: historyRequestFields) == 0)
        precondition(SteamProtobufMessage.firstVarint(4, in: historyRequestFields) == 25)
        precondition(SteamProtobufMessage.firstVarint(5, in: historyRequestFields) == 6)

        let authorManifest: UInt64 = 1_234_567_890_123_456_789
        let authorSnapshot = SteamProtobufMessage.fieldVarint(1, 1_765_000_000)
            + SteamProtobufMessage.fieldString(2, "public")
            + SteamProtobufMessage.fieldString(3, "public-beta")
            + SteamProtobufMessage.fieldFixed64(4, authorManifest)
        let itemInfo = SteamProtobufMessage.fieldFixed64(1, publishedFileID)
            + SteamProtobufMessage.fieldVarint(2, 1_765_000_100)
            + SteamProtobufMessage.fieldFixed64(3, 1_111_111_111)
            + SteamProtobufMessage.fieldVarint(5, 6)
            + SteamProtobufMessage.fieldBytes(6, authorSnapshot)
        let itemInfoResponse = SteamProtobufMessage.fieldBytes(2, itemInfo)
        let parsedItems = try SteamCMPublishedFileVersionParser.parseItemInfo(itemInfoResponse)
        precondition(parsedItems.count == 1)
        precondition(parsedItems[0].publishedFileID == publishedFileID)
        precondition(parsedItems[0].manifestID == 1_111_111_111)
        precondition(parsedItems[0].revision == 6)
        precondition(parsedItems[0].authorSnapshots.count == 1)
        precondition(parsedItems[0].authorSnapshots[0].manifestID == authorManifest)
        precondition(parsedItems[0].authorSnapshots[0].gameBranchMinimum == "public")
        precondition(parsedItems[0].authorSnapshots[0].gameBranchMaximum == "public-beta")

        let savedHistoryManifest: UInt64 = 1_234_567_890_123_456_790
        let savedHistory = SteamProtobufMessage.fieldVarint(1, 1_764_999_000)
            + SteamProtobufMessage.fieldVarint(4, 1)
            + SteamProtobufMessage.fieldString(5, "v0.4.0")
            + SteamProtobufMessage.fieldString(6, "v0.7.0")
            + SteamProtobufMessage.fieldFixed64(7, savedHistoryManifest)
        let ordinaryHistory = SteamProtobufMessage.fieldVarint(1, 1_764_998_000)
            + SteamProtobufMessage.fieldVarint(4, 0)
            + SteamProtobufMessage.fieldFixed64(7, 9_999_999)
        let historyResponse = SteamProtobufMessage.fieldBytes(1, ordinaryHistory)
            + SteamProtobufMessage.fieldBytes(1, savedHistory)
        let parsedHistory = try SteamCMPublishedFileVersionParser.parseChangeHistory(historyResponse)
        precondition(parsedHistory.count == 2)
        precondition(parsedHistory[0].savedSnapshot == false)
        precondition(parsedHistory[1].savedSnapshot == true)
        precondition(parsedHistory[1].manifestID == savedHistoryManifest)

        let appBranches = [
            SteamAppBetaBranch(name: "public", buildID: "100", description: nil, timeUpdated: nil, passwordRequired: false, orderIndex: 0),
            SteamAppBetaBranch(name: "public-preview", buildID: "200", description: nil, timeUpdated: nil, passwordRequired: nil, orderIndex: 1),
            SteamAppBetaBranch(name: "public-beta", buildID: "300", description: nil, timeUpdated: nil, passwordRequired: false, orderIndex: 2),
            SteamAppBetaBranch(name: "private-preview", buildID: "400", description: nil, timeUpdated: nil, passwordRequired: true, orderIndex: 3)
        ]
        let resolution = SteamWorkshopManifestResolver.resolve(
            itemInfo: parsedItems[0],
            changeHistory: parsedHistory,
            appBranches: appBranches
        )
        precondition(!resolution.usedChangeHistoryFallback)
        precondition(resolution.unmatchedSnapshotCount == 0)
        precondition(resolution.unverifiedRangeCount == 1)
        precondition(resolution.candidates.map(\.branch) == ["public", "public-beta"])
        precondition(resolution.candidates.allSatisfy { $0.manifestID == authorManifest })
        precondition(resolution.candidates.map(\.branchOrderIndex) == [0, 2])
        precondition(resolution.candidates[0].compatibilityRangeLabel == "public – public-beta")

        let historyFixture = SteamCMPublishedFileChangeSnapshot(
            timestampEpochSeconds: 1_764_999_000,
            savedSnapshot: true,
            gameBranchMinimum: "experimental",
            gameBranchMaximum: "experimental",
            manifestID: savedHistoryManifest
        )
        let historyFallback = SteamWorkshopManifestResolver.resolve(
            itemInfo: nil,
            changeHistory: [historyFixture],
            appBranches: [
                SteamAppBetaBranch(name: "experimental", buildID: "500", description: nil, timeUpdated: nil, passwordRequired: false, orderIndex: 0)
            ]
        )
        precondition(historyFallback.usedChangeHistoryFallback)
        precondition(historyFallback.candidates.count == 1)
        precondition(historyFallback.candidates[0].branch == "experimental")
        precondition(historyFallback.candidates[0].manifestID == savedHistoryManifest)

        let unmatched = SteamWorkshopManifestResolver.resolve(
            itemInfo: parsedItems[0],
            changeHistory: [],
            appBranches: [
                SteamAppBetaBranch(name: "stable", buildID: "1", description: nil, timeUpdated: nil, passwordRequired: false, orderIndex: 0)
            ]
        )
        precondition(unmatched.candidates.isEmpty)
        precondition(unmatched.unmatchedSnapshotCount == 1)
        precondition(unmatched.unverifiedRangeCount == 1)

        let unrestrictedItem = SteamCMPublishedFileItemInfo(
            publishedFileID: publishedFileID,
            timeUpdatedEpochSeconds: 1_765_000_100,
            manifestID: 1_111_111_111,
            revision: 6,
            authorSnapshots: [
                SteamCMPublishedFileAuthorSnapshot(
                    timestampEpochSeconds: 1_765_000_000,
                    gameBranchMinimum: "",
                    gameBranchMaximum: "",
                    manifestID: authorManifest
                )
            ]
        )
        let unrestricted = SteamWorkshopManifestResolver.resolve(
            itemInfo: unrestrictedItem,
            changeHistory: [],
            appBranches: appBranches
        )
        precondition(unrestricted.candidates.map(\.branch) == ["public", "public-preview", "public-beta"])
        precondition(unrestricted.unverifiedRangeCount == 0)

        // Missing AppInfo must not fabricate a public branch for an author snapshot.
        let missingBranchMetadata = SteamWorkshopManifestResolver.resolve(
            itemInfo: parsedItems[0],
            changeHistory: [],
            appBranches: []
        )
        precondition(missingBranchMetadata.candidates.isEmpty)
        precondition(missingBranchMetadata.unmatchedSnapshotCount == 1)

        let currentDefaultFallback = SteamWorkshopManifestResolver.resolve(
            itemInfo: nil,
            changeHistory: [],
            appBranches: [],
            currentManifestID: 1_765_001_000
        )
        precondition(currentDefaultFallback.candidates.count == 1)
        precondition(currentDefaultFallback.candidates[0].branch == "public")
        precondition(currentDefaultFallback.candidates[0].source == .currentDefault)
    }

    private static func testSteamCMDeadlineRemainingTime() throws {
        let deadline: TimeInterval = 105
        let initial = SteamCMDeadline.remainingTime(until: deadline, now: 100)
        precondition(initial == 5, "initial PICS deadline should have five seconds remaining")

        // Heartbeats/noise must consume the same deadline instead of resetting it.
        let afterFirstHeartbeat = SteamCMDeadline.remainingTime(until: deadline, now: 102)
        let afterSecondHeartbeat = SteamCMDeadline.remainingTime(until: deadline, now: 104.8)
        precondition(afterFirstHeartbeat == 3, "first heartbeat incorrectly reset the overall deadline")
        precondition(afterSecondHeartbeat.map { abs($0 - 0.2) < 0.000_001 } == true,
                     "second heartbeat incorrectly reset the overall deadline")
        precondition(
            SteamCMDeadline.remainingTime(until: deadline, now: 105) == nil,
            "expired PICS diagnostic deadline still had time remaining"
        )
        precondition(
            SteamCMDeadline.remainingTime(until: deadline, now: 106) == nil,
            "expired PICS diagnostic deadline returned a positive budget"
        )
        precondition(
            SteamCMDeadline.remainingTime(until: .infinity, now: 100) == nil,
            "non-finite PICS diagnostic deadline must be rejected"
        )
        precondition(SteamCMDeadline.coreBudget(totalBudget: 40, reservedBudget: 5) == 35)
        precondition(SteamCMDeadline.coreBudget(totalBudget: 40, reservedBudget: 0) == 40)
        precondition(SteamCMDeadline.coreBudget(totalBudget: 40, reservedBudget: 40) == nil)
        precondition(SteamCMDeadline.coreBudget(totalBudget: 40, reservedBudget: .infinity) == nil)
        precondition(SteamCMDeadline.coreBudget(totalBudget: .infinity, reservedBudget: 5) == nil)
        precondition(SteamCMDeadline.attemptDeadline(globalDeadline: 140, now: 100, maximumDuration: 15) == 115)
        precondition(SteamCMDeadline.attemptDeadline(globalDeadline: 140, now: 100, maximumDuration: 3) == 103)
        precondition(SteamCMDeadline.attemptDeadline(globalDeadline: 102, now: 100, maximumDuration: 3) == 102)
        precondition(SteamCMDeadline.attemptDeadline(globalDeadline: 108, now: 100, maximumDuration: 15) == 108)
        precondition(SteamCMDeadline.attemptDeadline(globalDeadline: 100, now: 100, maximumDuration: 15) == nil)
        precondition(SteamCMDeadline.attemptDeadline(globalDeadline: 140, now: 100, maximumDuration: .infinity) == nil)
    }

    private static func testSteamQRCodeAuthenticationProtocol() throws {
        let beginBody = SteamCMMessageBuilder.qrBeginAuthRequestBody()
        let beginFields = try SteamProtobufMessage.decode(beginBody)
        precondition(SteamProtobufMessage.firstString(1, in: beginFields) == nil)
        precondition(SteamProtobufMessage.firstVarint(2, in: beginFields) == nil)
        precondition(SteamProtobufMessage.firstString(4, in: beginFields) == "Client")
        guard let deviceDetailsData = SteamProtobufMessage.firstBytes(3, in: beginFields) else {
            preconditionFailure("QR auth request omitted device details")
        }
        let deviceFields = try SteamProtobufMessage.decode(deviceDetailsData)
        precondition(SteamProtobufMessage.firstVarint(2, in: deviceFields) == 1)
        precondition(
            SteamProtobufMessage.firstVarint(3, in: deviceFields)
                .map { Int32(truncatingIfNeeded: $0) }
                == SteamCMMessageBuilder.iosUnknownOSType,
            "negative EOSType int32 must be decoded with its signed 32-bit value after protobuf sign extension"
        )

        let challengeURL = "https://s.team/q/test-challenge"
        let beginResponse = SteamProtobufMessage.fieldVarint(1, 1234)
            + SteamProtobufMessage.fieldString(2, challengeURL)
            + SteamProtobufMessage.fieldBytes(3, Data([1, 2, 3, 4]))
            + SteamProtobufMessage.fieldFixed32(4, Float(3.5).bitPattern)
        let challenge = try SteamCMQRCodeAuthParser.parseBeginResponse(beginResponse)
        precondition(challenge.clientID == 1234)
        precondition(challenge.challengeURL.absoluteString == challengeURL)
        precondition(challenge.requestID == Data([1, 2, 3, 4]))
        precondition(challenge.pollingInterval == 3.5)

        let pollBody = SteamCMMessageBuilder.qrPollAuthRequestBody(
            clientID: challenge.clientID,
            requestID: challenge.requestID
        )
        let pollFields = try SteamProtobufMessage.decode(pollBody)
        precondition(SteamProtobufMessage.firstVarint(1, in: pollFields) == 1234)
        precondition(SteamProtobufMessage.firstBytes(2, in: pollFields) == Data([1, 2, 3, 4]))

        let updatedURL = "https://s.team/q/refreshed-challenge"
        let pollResponse = SteamProtobufMessage.fieldVarint(1, 5678)
            + SteamProtobufMessage.fieldString(2, updatedURL)
            + SteamProtobufMessage.fieldString(3, "test-refresh-token")
            + SteamProtobufMessage.fieldString(6, "test-account")
        let update = try SteamCMQRCodeAuthParser.parsePollResponse(pollResponse, previous: challenge)
        precondition(update.challenge.clientID == 5678)
        precondition(update.challenge.challengeURL.absoluteString == updatedURL)
        precondition(update.tokens?.accountName == "test-account")
        precondition(update.tokens?.refreshToken == "test-refresh-token")

        let pendingResponse = SteamProtobufMessage.fieldVarint(1, 9012)
            + SteamProtobufMessage.fieldString(2, updatedURL)
        let pending = try SteamCMQRCodeAuthParser.parsePollResponse(pendingResponse, previous: challenge)
        precondition(pending.challenge.clientID == 9012)
        precondition(pending.tokens == nil)

        let nonSteamURL = SteamProtobufMessage.fieldVarint(1, 2)
            + SteamProtobufMessage.fieldString(2, "https://example.com/q/not-steam")
            + SteamProtobufMessage.fieldBytes(3, Data([1]))
            + SteamProtobufMessage.fieldFixed32(4, Float(3).bitPattern)
        do {
            _ = try SteamCMQRCodeAuthParser.parseBeginResponse(nonSteamURL)
            preconditionFailure("QR auth accepted a non-Steam challenge URL")
        } catch SteamCMProtocolError.malformedProtobuf {
        }

        let nonStandardPortURL = SteamProtobufMessage.fieldVarint(1, 3)
            + SteamProtobufMessage.fieldString(2, "https://s.team:8443/q/nonstandard-port")
            + SteamProtobufMessage.fieldBytes(3, Data([1]))
            + SteamProtobufMessage.fieldFixed32(4, Float(3).bitPattern)
        do {
            _ = try SteamCMQRCodeAuthParser.parseBeginResponse(nonStandardPortURL)
            preconditionFailure("QR auth accepted a non-standard challenge URL port")
        } catch SteamCMProtocolError.malformedProtobuf {
        }

        let nonAuthedPacket = try SteamCMMessageBuilder.nonAuthenticatedServiceMethodPacket(
            methodName: "Authentication.BeginAuthSessionViaQR#1",
            jobID: 7,
            body: beginBody
        )
        let decodedNonAuthed = try SteamCMPacketCodec.decode(nonAuthedPacket)
        precondition(decodedNonAuthed.messageID == SteamCMMessageBuilder.messageServiceMethodCallFromClientNonAuthed)
        precondition(decodedNonAuthed.header.steamID == nil)
        precondition(decodedNonAuthed.header.clientSessionID == nil)
        precondition(decodedNonAuthed.header.jobIDSource == 7)
        precondition(decodedNonAuthed.header.targetJobName == "Authentication.BeginAuthSessionViaQR#1")

        let expectedInitialSteamID: UInt64 = 0x0110000100000000
        let firstLoginSession = SteamCMAccountSession(
            accountName: "test-account",
            refreshToken: "test-refresh-token"
        )
        let rememberedLoginSession = SteamCMAccountSession(
            accountName: "test-account",
            refreshToken: "test-refresh-token",
            steamID64: 76561198000000000
        )
        precondition(
            rememberedLoginSession.steamID64 != nil,
            "remembered-session fixture must contain the authenticated SteamID"
        )

        for accountSession in [firstLoginSession, rememberedLoginSession] {
            let logonPacket = try SteamCMMessageBuilder.authenticatedLogonPacket(account: accountSession)
            let decodedLogon = try SteamCMPacketCodec.decode(logonPacket)
            precondition(decodedLogon.messageID == SteamCMMessageBuilder.messageClientLogon)
            let logonFields = try SteamProtobufMessage.decode(decodedLogon.body)
            precondition(SteamProtobufMessage.firstString(50, in: logonFields) == "test-account")
            precondition(SteamProtobufMessage.firstString(108, in: logonFields) == "test-refresh-token")
            precondition(
                decodedLogon.header.steamID == expectedInitialSteamID,
                "initial authenticated LogOn header must use the zero-account Desktop SteamID"
            )
        }
    }

    private static func testSteamPICSRequestAndResponseParsing() throws {
        let appID: UInt32 = 646570
        let requestBody = SteamCMMessageBuilder.picsProductInfoRequestBody(
            appID: appID,
            accessToken: 123456
        )
        let outerFields = try SteamProtobufMessage.decode(requestBody)
        guard let appRequestBytes = SteamProtobufMessage.firstBytes(2, in: outerFields) else {
            preconditionFailure("PICS product-info request omitted its app entry")
        }
        let appRequestFields = try SteamProtobufMessage.decode(appRequestBytes)
        precondition(SteamProtobufMessage.firstVarint(1, in: appRequestFields) == UInt64(appID))
        precondition(SteamProtobufMessage.firstVarint(2, in: appRequestFields) == 123456)
        precondition(SteamProtobufMessage.firstVarint(3, in: appRequestFields) == 0)

        let tokenRequest = try SteamProtobufMessage.decode(
            SteamCMMessageBuilder.picsAccessTokenRequestBody(appID: appID)
        )
        let requestedAppIDs = try SteamProtobufMessage.allVarints(2, in: tokenRequest)
        precondition(requestedAppIDs == [UInt64(appID)])

        let appInfoBuffer = Data(#""appinfo" { "depots" { "workshopdepot" "646571" } }"#.utf8)
        let firstAppEntry = SteamProtobufMessage.fieldVarint(1, UInt64(appID))
            + SteamProtobufMessage.fieldVarint(3, 0)
        let secondAppEntry = SteamProtobufMessage.fieldVarint(1, UInt64(appID))
            + SteamProtobufMessage.fieldBytes(5, appInfoBuffer)
        let firstResponse = SteamProtobufMessage.fieldBytes(1, firstAppEntry)
            + SteamProtobufMessage.fieldVarint(6, 1)
        let finalResponse = SteamProtobufMessage.fieldBytes(1, secondAppEntry)
            + SteamProtobufMessage.fieldVarint(6, 0)

        let productInfo = try SteamPICSPayloadParser.productInfo(
            responseBodies: [firstResponse, finalResponse],
            requestedAppID: appID
        )
        precondition(!productInfo.missingToken)
        precondition(!productInfo.unknownAppID)
        precondition(productInfo.appInfoBuffer == appInfoBuffer)
        let parsedWorkshopDepot = try SteamAppInfoParser.workshopDepotID(from: productInfo.appInfoBuffer!)
        precondition(parsedWorkshopDepot == 646571)

        let missingTokenEntry = SteamProtobufMessage.fieldVarint(1, UInt64(appID))
            + SteamProtobufMessage.fieldVarint(3, 1)
        let missingTokenResponse = SteamProtobufMessage.fieldBytes(1, missingTokenEntry)
            + SteamProtobufMessage.fieldVarint(6, 0)
        let missingTokenResult = try SteamPICSPayloadParser.productInfo(
            responseBodies: [missingTokenResponse],
            requestedAppID: appID
        )
        precondition(missingTokenResult.missingToken)

        let unknownResponse = SteamProtobufMessage.fieldBytes(
            2,
            Data(encodeVarint(UInt64(appID)))
        ) + SteamProtobufMessage.fieldVarint(6, 0)
        let unknownResult = try SteamPICSPayloadParser.productInfo(
            responseBodies: [unknownResponse],
            requestedAppID: appID
        )
        precondition(unknownResult.unknownAppID)

        let packageID: UInt32 = 17906
        let packageRequest = try SteamProtobufMessage.decode(
            SteamCMMessageBuilder.picsPackageInfoRequestBody(packageID: packageID)
        )
        guard let packageRequestEntry = SteamProtobufMessage.firstBytes(1, in: packageRequest) else {
            preconditionFailure("PICS package-info request omitted its package entry")
        }
        let packageRequestFields = try SteamProtobufMessage.decode(packageRequestEntry)
        precondition(SteamProtobufMessage.firstVarint(1, in: packageRequestFields) == UInt64(packageID))

        let packageBuffer = Data("package-info-fixture".utf8)
        let packageEntry = SteamProtobufMessage.fieldVarint(1, UInt64(packageID))
            + SteamProtobufMessage.fieldVarint(3, 0)
            + SteamProtobufMessage.fieldBytes(5, packageBuffer)
        let packagePendingResponse = SteamProtobufMessage.fieldVarint(6, 1)
        let packageFinalResponse = SteamProtobufMessage.fieldBytes(3, packageEntry)
            + SteamProtobufMessage.fieldVarint(6, 0)
        let packageResult = try SteamPICSPayloadParser.packageInfo(
            responseBodies: [packagePendingResponse, packageFinalResponse],
            requestedPackageID: packageID
        )
        precondition(!packageResult.missingToken)
        precondition(!packageResult.unknownPackageID)
        precondition(packageResult.packageInfoBuffer == packageBuffer,
                     "PICS package entries must be read from response field 3")

        let packageMissingTokenEntry = SteamProtobufMessage.fieldVarint(1, UInt64(packageID))
            + SteamProtobufMessage.fieldVarint(3, 1)
        let packageMissingTokenResponse = SteamProtobufMessage.fieldBytes(3, packageMissingTokenEntry)
            + SteamProtobufMessage.fieldVarint(6, 0)
        let packageMissingToken = try SteamPICSPayloadParser.packageInfo(
            responseBodies: [packageMissingTokenResponse],
            requestedPackageID: packageID
        )
        precondition(packageMissingToken.missingToken)

        let unknownPackageResponse = SteamProtobufMessage.fieldBytes(
            4,
            Data(encodeVarint(UInt64(packageID)))
        ) + SteamProtobufMessage.fieldVarint(6, 0)
        let unknownPackage = try SteamPICSPayloadParser.packageInfo(
            responseBodies: [unknownPackageResponse],
            requestedPackageID: packageID
        )
        precondition(unknownPackage.unknownPackageID)

        let tokenEntry = SteamProtobufMessage.fieldVarint(1, UInt64(appID))
            + SteamProtobufMessage.fieldVarint(2, 987654321)
        let tokenResponse = SteamProtobufMessage.fieldBytes(3, tokenEntry)
        let token = try SteamPICSPayloadParser.accessToken(
            responseBody: tokenResponse,
            requestedAppID: appID
        )
        precondition(token.token == 987654321)
        precondition(!token.denied)

        let deniedResponse = SteamProtobufMessage.fieldBytes(
            4,
            Data(encodeVarint(UInt64(appID)))
        )
        let denied = try SteamPICSPayloadParser.accessToken(
            responseBody: deniedResponse,
            requestedAppID: appID
        )
        precondition(denied.token == nil)
        precondition(denied.denied)
    }

    @MainActor
    private static func runDirectDownloadHTTPErrorProbe(_ remoteURL: URL) async throws {
        let stagingFilesBefore = try directDownloadStagingFiles()
        let fileName = "WorkshopDownloader-http-error-\(UUID().uuidString).bin"
        do {
            _ = try await DownloadManager().download(
                from: remoteURL,
                suggestedFileName: fileName
            )
            preconditionFailure("HTTP 404 response was incorrectly accepted as a successful download")
        } catch WorkshopSourceError.httpStatus(let statusCode) {
            precondition(statusCode == 404, "unexpected HTTP error status: \(statusCode)")
        }

        let documentsDirectory = try FileManager.default.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let partialURL = documentsDirectory
            .appendingPathComponent("Downloads", isDirectory: true)
            .appendingPathComponent(fileName)
        precondition(
            !FileManager.default.fileExists(atPath: partialURL.path),
            "HTTP error response left a file in Downloads"
        )
        let stagingFilesAfter = try directDownloadStagingFiles()
        precondition(stagingFilesAfter == stagingFilesBefore, "HTTP error left a staging file")
        print("DIRECT DOWNLOAD HTTP 404 rejection + cleanup succeeded")
    }

    @MainActor
    private static func runDirectDownloadPartialResponseProbe(_ remoteURL: URL) async throws {
        let stagingFilesBefore = try directDownloadStagingFiles()
        let fileName = "WorkshopDownloader-partial-response-\(UUID().uuidString).bin"
        let expectedMessage = DirectDownloadError.partialContentNotSupported.errorDescription ?? ""
        precondition(expectedMessage.contains("HTTP 206"), "partial-response error must explain the rejected status")

        do {
            let unexpectedURL = try await DownloadManager().download(
                from: remoteURL,
                suggestedFileName: fileName
            )
            try? FileManager.default.removeItem(at: unexpectedURL)
            preconditionFailure("HTTP 206 partial content was incorrectly accepted as a complete download")
        } catch DirectDownloadError.partialContentNotSupported {
            // Expected: this downloader does not request or reassemble HTTP byte ranges.
        }

        let documentsDirectory = try FileManager.default.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let publishedURL = documentsDirectory
            .appendingPathComponent("Downloads", isDirectory: true)
            .appendingPathComponent(fileName)
        precondition(
            !FileManager.default.fileExists(atPath: publishedURL.path),
            "HTTP 206 response was published as a completed file"
        )
        let stagingFilesAfter = try directDownloadStagingFiles()
        precondition(stagingFilesAfter == stagingFilesBefore, "HTTP 206 rejection left a staging file")
        print("DIRECT DOWNLOAD HTTP 206 partial response rejected + no-file/staging cleanup succeeded")
    }

    private static func testVerifiedFileWriterAndCollisionProtection() throws {
        let payload = Data("hello".utf8)
        let chunk = SteamDepotChunk(
            id: Data(repeating: 0xD4, count: 20),
            checksum: SteamDepotChunkProcessor.adler32ZeroSeed(payload),
            offset: 0,
            compressedLength: UInt32(payload.count),
            uncompressedLength: UInt32(payload.count)
        )
        let file = SteamDepotManifestFile(
            path: "nested/hello.txt",
            size: UInt64(payload.count),
            flags: 0,
            contentSHA1: Data(),
            linkTarget: nil,
            chunks: [chunk]
        )
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkshopWriterTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let written = try SteamDepotFileWriter.write(
            file: file,
            decodedChunks: [chunk.id: payload],
            to: root
        )
        precondition(written.lastPathComponent == "hello.txt")
        let writtenBytes = try Data(contentsOf: written)
        precondition(writtenBytes == payload)

        do {
            _ = try SteamDepotFileWriter.write(
                file: file,
                decodedChunks: [chunk.id: payload],
                to: root
            )
            preconditionFailure("writer overwrote an existing destination")
        } catch SteamDepotManifestError.invalidFile {
            // Expected: existing files are never overwritten.
        }
    }

    private static func testTransactionalDepotWriter() throws {
        let firstPayload = Data("first".utf8)
        let secondPayload = Data("second".utf8)
        let firstChunk = SteamDepotChunk(
            id: Data(repeating: 0xA1, count: 20),
            checksum: SteamDepotChunkProcessor.adler32ZeroSeed(firstPayload),
            offset: 0,
            compressedLength: UInt32(firstPayload.count),
            uncompressedLength: UInt32(firstPayload.count)
        )
        let secondChunk = SteamDepotChunk(
            id: Data(repeating: 0xB2, count: 20),
            checksum: SteamDepotChunkProcessor.adler32ZeroSeed(secondPayload),
            offset: 0,
            compressedLength: UInt32(secondPayload.count),
            uncompressedLength: UInt32(secondPayload.count)
        )
        let firstFile = SteamDepotManifestFile(
            path: "one/first.txt", size: UInt64(firstPayload.count), flags: 0,
            contentSHA1: Data(), linkTarget: nil, chunks: [firstChunk]
        )
        let secondFile = SteamDepotManifestFile(
            path: "two/second.txt", size: UInt64(secondPayload.count), flags: 0,
            contentSHA1: Data(), linkTarget: nil, chunks: [secondChunk]
        )
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkshopTransactionTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        do {
            _ = try SteamDepotFileWriter.writeAll(
                files: [firstFile, secondFile],
                decodedChunks: [firstChunk.id: firstPayload],
                to: root
            )
            preconditionFailure("transaction published files despite a missing chunk")
        } catch SteamDepotManifestError.invalidFile {
            let remaining = try FileManager.default.contentsOfDirectory(atPath: root.path)
            precondition(remaining.isEmpty, "failed staging left published files behind")
        }

        let written = try SteamDepotFileWriter.writeAll(
            files: [firstFile, secondFile],
            decodedChunks: [firstChunk.id: firstPayload, secondChunk.id: secondPayload],
            to: root
        )
        precondition(written.count == 2)
        let firstWrittenBytes = try Data(contentsOf: root.appendingPathComponent("one/first.txt"))
        let secondWrittenBytes = try Data(contentsOf: root.appendingPathComponent("two/second.txt"))
        precondition(firstWrittenBytes == firstPayload)
        precondition(secondWrittenBytes == secondPayload)

        let cancelledRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkshopCancelledWriteTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: cancelledRoot) }
        var cancellationChecks = 0
        do {
            _ = try SteamDepotFileWriter.writeAll(
                files: [firstFile, secondFile],
                decodedChunks: [firstChunk.id: firstPayload, secondChunk.id: secondPayload],
                to: cancelledRoot,
                cancellationCheck: {
                    cancellationChecks += 1
                    if cancellationChecks == 4 {
                        throw CancellationError()
                    }
                }
            )
            preconditionFailure("cancelled depot write unexpectedly succeeded")
        } catch is CancellationError {
            let remaining = try FileManager.default.contentsOfDirectory(atPath: cancelledRoot.path)
            precondition(remaining.isEmpty, "cancelled staging left files behind")
        }
    }

    private static func testManifestDirectoryEntries() throws {
        let payload = Data("BaseLib-content".utf8)
        let chunk = SteamDepotChunk(
            id: Data(repeating: 0x6D, count: 20),
            checksum: SteamDepotChunkProcessor.adler32ZeroSeed(payload),
            offset: 0,
            compressedLength: UInt32(payload.count),
            uncompressedLength: UInt32(payload.count)
        )
        let directory = SteamDepotManifestFile(
            path: "BaseLib",
            size: 0,
            flags: 64,
            contentSHA1: Data(repeating: 0xFF, count: 20),
            linkTarget: nil,
            chunks: []
        )
        let file = SteamDepotManifestFile(
            path: "BaseLib/manifest.json",
            size: UInt64(payload.count),
            flags: 0,
            contentSHA1: Data(),
            linkTarget: nil,
            chunks: [chunk]
        )
        precondition(directory.isDirectory)
        precondition(!directory.isRegularFile)
        precondition(file.isRegularFile)

        let parsedManifest = SteamDepotManifest(
            depotID: 1,
            manifestID: 1,
            createdAt: Date(),
            encryptedCRC: 0,
            filenamesEncrypted: false,
            files: [directory, file]
        )
        precondition(parsedManifest.uniqueChunks == [chunk])

        let budget = try SteamDepotFileWriter.validateOutputBudget(
            files: [directory, file],
            maximumTotalOutputBytes: UInt64(payload.count),
            maximumFileBytes: payload.count
        )
        precondition(budget == UInt64(payload.count))

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkshopDirectoryEntry-\(UUID().uuidString)", isDirectory: true)
        let chunkDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkshopDirectoryChunks-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: chunkDirectory)
        }
        try FileManager.default.createDirectory(at: chunkDirectory, withIntermediateDirectories: false)
        try payload.write(to: chunkDirectory.appendingPathComponent(chunk.idHex))

        let written = try SteamDepotFileWriter.writeAll(
            files: [directory, file],
            chunkDirectoryURL: chunkDirectory,
            to: root
        )
        precondition(written.count == 1, "directory entries must not be returned as regular files")
        let directoryURL = root.appendingPathComponent("BaseLib", isDirectory: true)
        let attributes = try FileManager.default.attributesOfItem(atPath: directoryURL.path)
        precondition(attributes[.type] as? FileAttributeType == .typeDirectory)
        let writtenBytes = try Data(contentsOf: written[0])
        precondition(writtenBytes == payload)

        let conflictRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkshopDirectoryConflict-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: conflictRoot) }
        let conflictingFile = SteamDepotManifestFile(
            path: "BaseLib",
            size: 0,
            flags: 0,
            contentSHA1: Data(),
            linkTarget: nil,
            chunks: []
        )
        do {
            _ = try SteamDepotFileWriter.writeAll(
                files: [directory, conflictingFile],
                chunkDirectoryURL: chunkDirectory,
                to: conflictRoot
            )
            preconditionFailure("a regular file was allowed to shadow a directory entry")
        } catch SteamDepotManifestError.invalidFile {
            // Expected: directory/file path conflicts are rejected before publishing.
        }
    }

    private static func testDiskBackedDepotWriter() throws {
        let first = Data("he".utf8)
        let second = Data("llo".utf8)
        let firstChunk = SteamDepotChunk(
            id: Data(repeating: 0x11, count: 20),
            checksum: SteamDepotChunkProcessor.adler32ZeroSeed(first),
            offset: 0, compressedLength: 2, uncompressedLength: 2
        )
        let secondChunk = SteamDepotChunk(
            id: Data(repeating: 0x22, count: 20),
            checksum: SteamDepotChunkProcessor.adler32ZeroSeed(second),
            offset: 2, compressedLength: 3, uncompressedLength: 3
        )
        let expectedSHA1 = Data([
            0xAA, 0xF4, 0xC6, 0x1D, 0xDC, 0xC5, 0xE8, 0xA2, 0xDA, 0xBE,
            0xDE, 0x0F, 0x3B, 0x48, 0x2C, 0xD9, 0xAE, 0xA9, 0x43, 0x4D
        ])
        let file = SteamDepotManifestFile(
            path: "nested/disk-backed.txt",
            size: 5,
            flags: 0,
            contentSHA1: expectedSHA1,
            linkTarget: nil,
            chunks: [secondChunk, firstChunk]
        )
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkshopDiskWriter-\(UUID().uuidString)", isDirectory: true)
        let chunkDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkshopChunkStore-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: chunkDirectory)
        }
        try FileManager.default.createDirectory(at: chunkDirectory, withIntermediateDirectories: false)
        try first.write(to: chunkDirectory.appendingPathComponent(firstChunk.idHex))
        try second.write(to: chunkDirectory.appendingPathComponent(secondChunk.idHex))

        let written = try SteamDepotFileWriter.writeAll(
            files: [file],
            chunkDirectoryURL: chunkDirectory,
            to: root
        )
        precondition(written.count == 1)
        let writtenBytes = try Data(contentsOf: written[0])
        precondition(writtenBytes == Data("hello".utf8))

        let badRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkshopDiskWriterRollback-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: badRoot) }
        let badFile = SteamDepotManifestFile(
            path: "bad.txt",
            size: 5,
            flags: 0,
            contentSHA1: Data(repeating: 0xFF, count: 20),
            linkTarget: nil,
            chunks: [firstChunk, secondChunk]
        )
        do {
            _ = try SteamDepotFileWriter.writeAll(
                files: [badFile],
                chunkDirectoryURL: chunkDirectory,
                to: badRoot
            )
            preconditionFailure("disk-backed writer accepted an invalid file SHA-1")
        } catch SteamDepotManifestError.invalidFile {
            let remaining = try FileManager.default.contentsOfDirectory(atPath: badRoot.path)
            precondition(remaining.isEmpty, "failed disk-backed assembly left staged output behind")
        }

        // Aggregate output limits are checked with overflow-safe arithmetic.
        let budgetFileA = SteamDepotManifestFile(
            path: "a.bin", size: 7, flags: 0, contentSHA1: Data(), linkTarget: nil, chunks: []
        )
        let budgetFileB = SteamDepotManifestFile(
            path: "b.bin", size: 6, flags: 0, contentSHA1: Data(), linkTarget: nil, chunks: []
        )
        let acceptedBudget = try SteamDepotFileWriter.validateOutputBudget(
            files: [budgetFileA, budgetFileB], maximumTotalOutputBytes: 13, maximumFileBytes: 7
        )
        precondition(acceptedBudget == 13, "aggregate output budget total is incorrect")
        do {
            _ = try SteamDepotFileWriter.validateOutputBudget(
                files: [budgetFileA, budgetFileB], maximumTotalOutputBytes: 12, maximumFileBytes: 7
            )
            preconditionFailure("aggregate output budget accepted an oversized depot")
        } catch SteamDepotManifestError.sectionTooLarge {
            // Expected: total output is larger than the configured disk budget.
        }

        // A single file larger than the former 256 MiB ceiling is valid when it
        // remains within the configured aggregate output budget.
        let largeFileBytes: UInt64 = 300 * 1024 * 1024
        let largeFile = SteamDepotManifestFile(
            path: "YukiMakoto.pck",
            size: largeFileBytes,
            flags: 0,
            contentSHA1: Data(),
            linkTarget: nil,
            chunks: []
        )
        let largeDepotLimit: UInt64 = 2 * 1024 * 1024 * 1024
        let acceptedLargeFileBytes = try SteamDepotFileWriter.validateOutputBudget(
            files: [largeFile],
            maximumTotalOutputBytes: largeDepotLimit,
            maximumFileBytes: Int(largeDepotLimit)
        )
        precondition(
            acceptedLargeFileBytes == largeFileBytes,
            "large regular file should not be rejected by the former 256 MiB per-file cap"
        )
        do {
            _ = try SteamDepotFileWriter.validateOutputBudget(
                files: [largeFile],
                maximumTotalOutputBytes: largeDepotLimit,
                maximumFileBytes: 256 * 1024 * 1024
            )
            preconditionFailure("large file unexpectedly passed the legacy 256 MiB limit")
        } catch SteamDepotManifestError.invalidFile {
            // Expected: the legacy per-file bound rejects this file.
        }

        // The download temporarily stores decoded chunks and final output together.
        // The preflight also retains 512 MiB for the OS and other app activity.
        let oneGiB: UInt64 = 1024 * 1024 * 1024
        let requiredStorage = try SteamDepotStorageBudget.requiredBytes(
            decodedChunkBytes: oneGiB,
            totalOutputBytes: oneGiB
        )
        precondition(
            requiredStorage == oneGiB * 2 + SteamDepotStorageBudget.safetyReserveBytes,
            "storage preflight did not include both chunk cache, final output and reserve"
        )
        let exactStorage = try SteamDepotStorageBudget.validate(
            decodedChunkBytes: oneGiB,
            totalOutputBytes: oneGiB,
            availableBytes: requiredStorage
        )
        precondition(exactStorage == requiredStorage, "exact storage budget should be accepted")
        do {
            _ = try SteamDepotStorageBudget.validate(
                decodedChunkBytes: oneGiB,
                totalOutputBytes: oneGiB,
                availableBytes: requiredStorage - 1
            )
            preconditionFailure("storage preflight accepted one byte less than required")
        } catch SteamContentDirectoryError.insufficientStorage(let required, let available) {
            precondition(required == requiredStorage && available == requiredStorage - 1)
        }
        do {
            _ = try SteamDepotStorageBudget.requiredBytes(
                decodedChunkBytes: UInt64.max,
                totalOutputBytes: 1
            )
            preconditionFailure("storage budget arithmetic overflow was accepted")
        } catch SteamContentDirectoryError.storageBudgetOverflow {
            // Expected: overflowing arithmetic must fail closed.
        }

        // A chunk-store entry must be a regular file, not a symlink to an
        // arbitrary file outside the private temporary chunk directory.
        let symlinkStore = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkshopChunkSymlink-\(UUID().uuidString)", isDirectory: true)
        let outsideChunk = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkshopOutsideChunk-\(UUID().uuidString).bin")
        let symlinkRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkshopSymlinkWriter-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: symlinkStore)
            try? FileManager.default.removeItem(at: outsideChunk)
            try? FileManager.default.removeItem(at: symlinkRoot)
        }
        try FileManager.default.createDirectory(at: symlinkStore, withIntermediateDirectories: false)
        try first.write(to: outsideChunk)
        try FileManager.default.createSymbolicLink(
            at: symlinkStore.appendingPathComponent(firstChunk.idHex),
            withDestinationURL: outsideChunk
        )
        let symlinkFile = SteamDepotManifestFile(
            path: "symlink.txt",
            size: 2,
            flags: 0,
            contentSHA1: Data(),
            linkTarget: nil,
            chunks: [firstChunk]
        )
        do {
            _ = try SteamDepotFileWriter.writeAll(
                files: [symlinkFile],
                chunkDirectoryURL: symlinkStore,
                to: symlinkRoot
            )
            preconditionFailure("disk-backed writer followed a symlinked chunk")
        } catch SteamDepotManifestError.invalidFile {
            let remaining = try FileManager.default.contentsOfDirectory(atPath: symlinkRoot.path)
            precondition(remaining.isEmpty, "symlink rejection left staged output behind")
            let outsideBytes = try Data(contentsOf: outsideChunk)
            precondition(outsideBytes == first, "symlink rejection modified the external target")
        }

        // Cancellation during disk-backed assembly must remove staging output.
        let cancelledRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkshopDiskCancelled-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: cancelledRoot) }
        var diskCancellationChecks = 0
        do {
            _ = try SteamDepotFileWriter.writeAll(
                files: [file],
                chunkDirectoryURL: chunkDirectory,
                to: cancelledRoot,
                cancellationCheck: {
                    diskCancellationChecks += 1
                    if diskCancellationChecks == 4 {
                        throw CancellationError()
                    }
                }
            )
            preconditionFailure("cancelled disk-backed write unexpectedly succeeded")
        } catch is CancellationError {
            let remaining = try FileManager.default.contentsOfDirectory(atPath: cancelledRoot.path)
            precondition(remaining.isEmpty, "cancelled disk-backed write left staging output behind")
        }
    }

    private static func testDepotDownloadProgressValues() throws {
        let half = WorkshopDownloadProgress(
            phase: .downloadingChunks,
            completedUnits: 2,
            totalUnits: 4
        )
        precondition(half.fractionCompleted == 0.5)

        let assembling = WorkshopDownloadProgress(
            phase: .assemblingFiles,
            completedUnits: 0,
            totalUnits: 3
        )
        precondition(assembling.fractionCompleted == nil)

        let completed = WorkshopDownloadProgress(
            phase: .completed,
            completedUnits: 3,
            totalUnits: 3
        )
        precondition(completed.fractionCompleted == 1)

        let directHalf = WorkshopDownloadProgress(
            phase: .downloadingDirectFile,
            bytesReceived: 512,
            expectedBytes: 1_024
        )
        precondition(directHalf.fractionCompleted == 0.5)

        let directUnknownSize = WorkshopDownloadProgress(
            phase: .downloadingDirectFile,
            bytesReceived: 512
        )
        precondition(directUnknownSize.fractionCompleted == nil)
        precondition(directUnknownSize.detail.contains("未提供总大小"))
    }

    private static func testFileAssemblyAndSHA1() throws {
        let first = Data("he".utf8)
        let second = Data("llo".utf8)
        let firstChunk = SteamDepotChunk(
            id: Data([0x01]), checksum: SteamDepotChunkProcessor.adler32ZeroSeed(first),
            offset: 0, compressedLength: 2, uncompressedLength: 2
        )
        let secondChunk = SteamDepotChunk(
            id: Data([0x02]), checksum: SteamDepotChunkProcessor.adler32ZeroSeed(second),
            offset: 2, compressedLength: 3, uncompressedLength: 3
        )
        let expectedSHA1 = Data([
            0xAA, 0xF4, 0xC6, 0x1D, 0xDC, 0xC5, 0xE8, 0xA2, 0xDA, 0xBE,
            0xDE, 0x0F, 0x3B, 0x48, 0x2C, 0xD9, 0xAE, 0xA9, 0x43, 0x4D
        ])
        let file = SteamDepotManifestFile(
            path: "hello.txt", size: 5, flags: 0, contentSHA1: expectedSHA1,
            linkTarget: nil, chunks: [secondChunk, firstChunk]
        )
        let assembled = try SteamDepotFileAssembler.assemble(
            file: file,
            decodedChunks: [firstChunk.id: first, secondChunk.id: second]
        )
        precondition(assembled == Data("hello".utf8))
    }

    private static func testFileAssemblyRejectsInvalidChunks() throws {
        let bytes = Data("hello".utf8)
        let chunk = SteamDepotChunk(
            id: Data([0x03]), checksum: 0,
            offset: 0, compressedLength: 5, uncompressedLength: 5
        )
        let file = SteamDepotManifestFile(
            path: "bad.txt", size: 5, flags: 0, contentSHA1: Data(),
            linkTarget: nil, chunks: [chunk]
        )
        do {
            _ = try SteamDepotFileAssembler.assemble(file: file, decodedChunks: [chunk.id: bytes])
            preconditionFailure("chunk with invalid Adler32 was accepted")
        } catch SteamDepotManifestError.invalidFile {
            // Expected.
        }

        let gapChunk = SteamDepotChunk(
            id: Data([0x04]), checksum: SteamDepotChunkProcessor.adler32ZeroSeed(bytes),
            offset: 1, compressedLength: 5, uncompressedLength: 5
        )
        let gapFile = SteamDepotManifestFile(
            path: "gap.txt", size: 6, flags: 0, contentSHA1: Data(),
            linkTarget: nil, chunks: [gapChunk]
        )
        do {
            _ = try SteamDepotFileAssembler.assemble(file: gapFile, decodedChunks: [gapChunk.id: bytes])
            preconditionFailure("chunk range with a gap was accepted")
        } catch SteamDepotManifestError.invalidFile {
            // Expected.
        }
    }



    private static func testRawChunkDecodeAndChecksum() throws {
        let raw = Data("raw chunk bytes".utf8)
        let chunk = SteamDepotChunk(
            id: Data(repeating: 0xC3, count: 20),
            checksum: SteamDepotChunkProcessor.adler32ZeroSeed(raw),
            offset: 0,
            compressedLength: UInt32(raw.count),
            uncompressedLength: UInt32(raw.count)
        )
        let decoded = try SteamDepotChunkProcessor.decode(raw, depotKey: nil, chunk: chunk)
        precondition(decoded.encoding == .raw)
        precondition(decoded.data == raw)

        let decodedWithDepotKey = try SteamDepotChunkProcessor.decode(
            raw,
            depotKey: Data(repeating: 0, count: 32),
            chunk: chunk
        )
        precondition(
            decodedWithDepotKey.encoding == .raw && decodedWithDepotKey.data == raw,
            "short raw chunks must be recognized before AES block framing when a depot key exists"
        )

        let encryptedLikeBytes = Data(repeating: 0xA5, count: 32)
        do {
            _ = try SteamDepotChunkProcessor.decode(encryptedLikeBytes, depotKey: nil, chunk: chunk)
            preconditionFailure("unknown/encrypted chunk bytes were accepted without a depot key")
        } catch SteamDepotManifestError.invalidChunk {
            // Expected: only recognized unencrypted encodings are accepted without a key.
        }

        let invalidChunk = SteamDepotChunk(
            id: chunk.id,
            checksum: chunk.checksum ^ 1,
            offset: chunk.offset,
            compressedLength: chunk.compressedLength,
            uncompressedLength: chunk.uncompressedLength
        )
        do {
            _ = try SteamDepotChunkProcessor.decode(raw, depotKey: nil, chunk: invalidChunk)
            preconditionFailure("raw chunk with an invalid manifest Adler32 was accepted")
        } catch SteamDepotManifestError.invalidChunk {
            // Expected.
        }
    }

    private static func testEncryptedManifestFilenameDecryption() throws {
        let key = Data((0...31).map(UInt8.init))
        let encryptedPath = "YaaTbk6PEBwcwfmTtUKg1EfNtDJznsXlrBjdvqGAGN/YcNMW3SP1uPi1qhCDgoD4"
        let decodedPath = try SteamDepotFilenameCryptor.decrypt(encryptedPath, depotKey: key)
        precondition(decodedPath == "mods/example.txt")

        let encryptedFile = SteamDepotManifestFile(
            path: encryptedPath,
            size: 0,
            flags: 0,
            contentSHA1: Data(),
            linkTarget: nil,
            chunks: []
        )
        let encryptedManifest = SteamDepotManifest(
            depotID: 123,
            manifestID: 456,
            createdAt: Date(timeIntervalSince1970: 0),
            encryptedCRC: 0,
            filenamesEncrypted: true,
            files: [encryptedFile]
        )
        let decryptedManifest = try encryptedManifest.decryptingFilenames(using: key)
        precondition(!decryptedManifest.filenamesEncrypted)
        precondition(decryptedManifest.files.first?.path == "mods/example.txt")
        let preparedEncryptedManifest = try encryptedManifest.preparingForDownload(depotKey: key)
        precondition(preparedEncryptedManifest == decryptedManifest)

        do {
            _ = try encryptedManifest.preparingForDownload(depotKey: nil)
            preconditionFailure("encrypted manifest filenames were accepted without a depot key")
        } catch SteamDepotManifestError.invalidFile {
            // Expected: encrypted filenames cannot be treated as clear paths.
        }

        let clearManifest = SteamDepotManifest(
            depotID: 123,
            manifestID: 457,
            createdAt: Date(timeIntervalSince1970: 0),
            encryptedCRC: 0,
            filenamesEncrypted: false,
            files: [encryptedFile]
        )
        let preparedClearManifest = try clearManifest.preparingForDownload(depotKey: nil)
        precondition(preparedClearManifest == clearManifest)

        do {
            _ = try SteamDepotFilenameCryptor.decrypt("not-base64!", depotKey: key)
            preconditionFailure("malformed encrypted filename was accepted")
        } catch SteamDepotManifestError.invalidFile {
            // Expected.
        }
    }

    private static func testVZipDecompressionAndAdler32() throws {
        let fixture = "VlphAAAAAF0AABAAACmdCKYkudxWcXZaCOMBzpIqWtfZhqpvIq3N9H7ypt87yPuTXVr9Cfcj7oDREzInFowEuRrq+t+N/+S+MAAWcTC1NAAAAHp2"
        guard let container = Data(base64Encoded: fixture) else {
            preconditionFailure("VZip fixture is invalid base64")
        }
        let expected = Data("Steam VZip raw LZMA1 fixture for Workshop Downloader".utf8)
        let chunk = SteamDepotChunk(
            id: Data(repeating: 0xA1, count: 20),
            checksum: 0xE0D012CC,
            offset: 0,
            compressedLength: UInt32(container.count),
            uncompressedLength: UInt32(expected.count)
        )
        let decoded = try SteamDepotChunkProcessor.decode(container, depotKey: nil, chunk: chunk)
        precondition(decoded.encoding == .vzip)
        precondition(decoded.data == expected)
    }

    private static func testVZipRejectsCorruptionAndWrongLength() throws {
        let fixture = "VlphAAAAAF0AABAAACmdCKYkudxWcXZaCOMBzpIqWtfZhqpvIq3N9H7ypt87yPuTXVr9Cfcj7oDREzInFowEuRrq+t+N/+S+MAAWcTC1NAAAAHp2"
        guard var container = Data(base64Encoded: fixture) else {
            preconditionFailure("VZip fixture is invalid base64")
        }
        do {
            _ = try SteamDepotChunkProcessor.decompressVZip(container, expectedOutputLength: 53)
            preconditionFailure("wrong VZip output length was accepted")
        } catch SteamDepotManifestError.invalidChunk {
            // Expected.
        }

        container[container.count - 10] ^= 0x01
        do {
            _ = try SteamDepotChunkProcessor.decompressVZip(container, expectedOutputLength: 52)
            preconditionFailure("corrupt VZip CRC32 was accepted")
        } catch SteamDepotManifestError.invalidChunk {
            // Expected.
        }

        guard var invalidProperties = Data(base64Encoded: fixture) else {
            preconditionFailure("VZip fixture is invalid base64")
        }
        invalidProperties[7] = 0xFF
        do {
            _ = try SteamDepotChunkProcessor.decompressVZip(invalidProperties, expectedOutputLength: 52)
            preconditionFailure("invalid LZMA properties were accepted")
        } catch SteamDepotManifestError.invalidChunk {
            // Expected.
        }
    }

    private static func testVZstdDecompressionAndAdler32() throws {
        let payload = Data("hello".utf8)
        let crc: UInt32 = 0x3610A686
        var container = Array("VSZa".utf8)
        appendUInt32LE(crc, to: &container)
        // Minimal Zstandard frame: single-segment frame with one final raw block.
        container.append(contentsOf: [
            0x28, 0xB5, 0x2F, 0xFD, 0x20, 0x05,
            0x29, 0x00, 0x00,
            0x68, 0x65, 0x6C, 0x6C, 0x6F
        ])
        appendUInt32LE(crc, to: &container)
        appendUInt32LE(UInt32(payload.count), to: &container)
        appendUInt32LE(0, to: &container)
        container.append(contentsOf: Array("zsv".utf8))

        let chunk = SteamDepotChunk(
            id: Data(repeating: 0xB2, count: 20),
            checksum: 0x06270214,
            offset: 0,
            compressedLength: UInt32(container.count),
            uncompressedLength: UInt32(payload.count)
        )
        let decoded = try SteamDepotChunkProcessor.decode(Data(container), depotKey: nil, chunk: chunk)
        precondition(decoded.encoding == .vzstd)
        precondition(decoded.data == payload)
    }

    private static func testVZstdRejectsCorruptionAndWrongLength() throws {
        let crc: UInt32 = 0x3610A686
        var container = Array("VSZa".utf8)
        appendUInt32LE(crc, to: &container)
        container.append(contentsOf: [
            0x28, 0xB5, 0x2F, 0xFD, 0x20, 0x05,
            0x29, 0x00, 0x00,
            0x68, 0x65, 0x6C, 0x6C, 0x6F
        ])
        appendUInt32LE(crc, to: &container)
        appendUInt32LE(5, to: &container)
        appendUInt32LE(0, to: &container)
        container.append(contentsOf: Array("zsv".utf8))

        do {
            _ = try SteamDepotChunkProcessor.decompressVZstd(Data(container), expectedOutputLength: 6)
            preconditionFailure("wrong manifest output length was accepted")
        } catch SteamDepotManifestError.invalidChunk {
            // Expected.
        }

        var corrupt = container
        corrupt[4] ^= 0x01
        do {
            _ = try SteamDepotChunkProcessor.decompressVZstd(Data(corrupt), expectedOutputLength: 5)
            preconditionFailure("mismatched VZstd CRC fields were accepted")
        } catch SteamDepotManifestError.invalidChunk {
            // Expected.
        }
    }

    private static func testSteamAES256ECBVector() throws {
        let key = Data((0x00...0x1F).map(UInt8.init))
        let cipher = Data([
            0x8E, 0xA2, 0xB7, 0xCA, 0x51, 0x67, 0x45, 0xBF,
            0xEA, 0xFC, 0x49, 0x90, 0x4B, 0x49, 0x60, 0x89
        ])
        let expected = Data([
            0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77,
            0x88, 0x99, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF
        ])
        let decrypted = try SteamDepotChunkProcessor.decryptAES256ECBBlock(cipher, key: key)
        precondition(decrypted == expected)
    }

    private static func testValidManifestAndUnknownFields() throws {
        let chunkID = (0..<20).map { UInt8($0) }
        let chunk = fieldBytes(1, chunkID)
            + fieldFixed32(2, 0x12345678)
            + fieldVarint(3, 0)
            + fieldVarint(4, 4)
            + fieldVarint(5, 4)

        let fileSHA = [UInt8](repeating: 0xAB, count: 20)
        let firstFile = fieldBytes(1, Array("folder/mod.bin".utf8))
            + fieldVarint(2, 4)
            + fieldVarint(3, 0)
            + fieldBytes(5, fileSHA)
            + fieldBytes(6, chunk)

        let secondFile = fieldBytes(1, Array("copy/mod.bin".utf8))
            + fieldVarint(2, 4)
            + fieldVarint(3, 0)
            + fieldBytes(5, fileSHA)
            + fieldBytes(6, chunk)

        let payload = fieldBytes(1, firstFile)
            + fieldBytes(1, secondFile)
            // Unknown field 99, varint wire type. A forward-compatible parser must skip it.
            + fieldVarint(99, 7)

        let metadata = fieldVarint(1, 123)
            + fieldVarint(2, 987654321)
            + fieldVarint(3, 1700000000)
            + fieldVarint(4, 0)
            + fieldVarint(8, 0)

        var container: [UInt8] = []
        appendSection(magic: 0x71F617D0, bytes: payload, to: &container)
        appendSection(magic: 0x1F4812BE, bytes: metadata, to: &container)
        appendSection(magic: 0x1B81B817, bytes: [0x01, 0x02], to: &container)
        appendUInt32LE(0x32C415AB, to: &container)

        let manifest = try SteamDepotManifestParser.parse(Data(container))
        precondition(manifest.depotID == 123)
        precondition(manifest.manifestID == 987654321)
        precondition(manifest.files.count == 2)
        precondition(manifest.uniqueChunks.count == 1)
        precondition(manifest.files[0].chunks[0].idHex == "000102030405060708090A0B0C0D0E0F10111213")
        let safePath = try manifest.files[0].safeRelativePath()
        precondition(safePath == "folder/mod.bin")
    }

    private static func testUnsafePathsAreRejected() throws {
        let chunkID = Data(repeating: 0x01, count: 20)
        let file = SteamDepotManifestFile(
            path: "../outside.txt",
            size: 0,
            flags: 0,
            contentSHA1: Data(),
            linkTarget: nil,
            chunks: []
        )
        do {
            _ = try file.safeRelativePath()
            preconditionFailure("path traversal was not rejected")
        } catch SteamDepotManifestError.unsafePath(_) {
            // Expected.
        }

        let absolute = SteamDepotManifestFile(
            path: "/absolute/file.txt",
            size: 0,
            flags: 0,
            contentSHA1: Data(),
            linkTarget: nil,
            chunks: []
        )
        do {
            _ = try absolute.safeRelativePath()
            preconditionFailure("absolute path was not rejected")
        } catch SteamDepotManifestError.unsafePath {
            // Expected.
        }

        precondition(chunkID.count == 20)
    }



    private static func testSteamCMMultiExpansion() throws {
        var nestedPacket = Data()
        var nestedHeader: [UInt8] = []
        appendUInt32LE(
            SteamCMPacketCodec.protobufMask | UInt32(SteamCMMessageBuilder.messageClientLogOnResponse),
            to: &nestedHeader
        )
        appendUInt32LE(0, to: &nestedHeader) // empty protobuf header
        nestedPacket.append(contentsOf: nestedHeader)
        nestedPacket.append(contentsOf: [0x08, 0x01, 0x38, 0x2A]) // EResult.OK, cell_id=42

        var uncompressedMultiBody = Data()
        var lengthPrefix: [UInt8] = []
        appendUInt32LE(UInt32(nestedPacket.count), to: &lengthPrefix)
        uncompressedMultiBody.append(contentsOf: lengthPrefix)
        uncompressedMultiBody.append(nestedPacket)

        let rawMultiBody = fieldVarint(1, 0) + fieldBytes(2, Array(uncompressedMultiBody))
        let rawMultiPacket = try SteamCMPacketCodec.decode(
            SteamCMPacketCodec.encode(
                messageID: SteamCMMessageBuilder.messageMulti,
                header: SteamCMMessageHeader(),
                body: Data(rawMultiBody)
            )
        )
        let rawExpanded = try SteamCMPacketCodec.expandMulti(rawMultiPacket)
        precondition(rawExpanded.count == 1)
        precondition(rawExpanded[0].messageID == SteamCMMessageBuilder.messageClientLogOnResponse)
        let rawResponse = try SteamProtobufMessage.decode(rawExpanded[0].body)
        precondition(SteamProtobufMessage.firstVarint(1, in: rawResponse) == 1)
        precondition(SteamProtobufMessage.firstVarint(7, in: rawResponse) == 42)

        // GZIP-compressed fixture of the same length-prefixed nested response.
        let gzipBase64 = "H4sIAAAAAAAC/+NhYGB4z8TQAKQYOBgttAB/ivNHEAAAAA=="
        guard let gzipBytes = Data(base64Encoded: gzipBase64) else {
            preconditionFailure("GZIP Multi fixture is invalid base64")
        }
        let gzipMultiBody = fieldVarint(1, UInt64(uncompressedMultiBody.count))
            + fieldBytes(2, Array(gzipBytes))
        let gzipMultiPacket = try SteamCMPacketCodec.decode(
            SteamCMPacketCodec.encode(
                messageID: SteamCMMessageBuilder.messageMulti,
                header: SteamCMMessageHeader(),
                body: Data(gzipMultiBody)
            )
        )
        let gzipExpanded = try SteamCMPacketCodec.expandMulti(gzipMultiPacket)
        precondition(gzipExpanded.count == 1)
        precondition(gzipExpanded[0].messageID == SteamCMMessageBuilder.messageClientLogOnResponse)
        let gzipResponse = try SteamProtobufMessage.decode(gzipExpanded[0].body)
        precondition(SteamProtobufMessage.firstVarint(1, in: gzipResponse) == 1)
        precondition(SteamProtobufMessage.firstVarint(7, in: gzipResponse) == 42)
    }

    private static func testManifestZIPStoredAndDeflated() throws {
        let storedBase64 = "UEsDBBQAAAAAAEIpgV3Dk2G3HAAAABwAAAAMAAAAbWFuaWZlc3QuYmluc3RlYW0tZGVwb3QtbWFuaWZlc3QtcGF5bG9hZFBLAQIUAxQAAAAAAEIpgV3Dk2G3HAAAABwAAAAMAAAAAAAAAAAAAACAAQAAAABtYW5pZmVzdC5iaW5QSwUGAAAAAAEAAQA6AAAARgAAAAAA"
        let deflatedBase64 = "UEsDBBQAAAAIAEIpgV3Dk2G3HgAAABwAAAAMAAAAbWFuaWZlc3QuYmluKy5JTczVTUktyC/RzU3My0xLLS7RLUiszMlPTAEAUEsBAhQDFAAAAAgAQimBXcOTYbceAAAAHAAAAAwAAAAAAAAAAAAAAIABAAAAAG1hbmlmZXN0LmJpblBLBQYAAAAAAQABADoAAABIAAAAAAA="
        guard
            let stored = Data(base64Encoded: storedBase64),
            let deflated = Data(base64Encoded: deflatedBase64)
        else {
            preconditionFailure("ZIP test fixtures are invalid base64")
        }

        let expected = Data("steam-depot-manifest-payload".utf8)
        let storedOutput = try SteamDepotManifestArchive.extractSinglePayload(stored)
        let deflatedOutput = try SteamDepotManifestArchive.extractSinglePayload(deflated)
        precondition(storedOutput == expected)
        precondition(deflatedOutput == expected)
    }

    private static func testManifestZIPRejectsCorruptCRC() throws {
        let deflatedBase64 = "UEsDBBQAAAAIAEIpgV3Dk2G3HgAAABwAAAAMAAAAbWFuaWZlc3QuYmluKy5JTczVTUktyC/RzU3My0xLLS7RLUiszMlPTAEAUEsBAhQDFAAAAAgAQimBXcOTYbceAAAAHAAAAAwAAAAAAAAAAAAAAIABAAAAAG1hbmlmZXN0LmJpblBLBQYAAAAAAQABADoAAABIAAAAAAA="
        guard var archive = Data(base64Encoded: deflatedBase64) else {
            preconditionFailure("ZIP test fixture is invalid base64")
        }
        let bytes = [UInt8](archive)
        guard let centralOffset = bytes.indices.dropLast(4).first(where: { index in
            bytes[index] == 0x50
                && bytes[index + 1] == 0x4B
                && bytes[index + 2] == 0x01
                && bytes[index + 3] == 0x02
        }) else {
            preconditionFailure("ZIP central directory not found")
        }
        archive[centralOffset + 16] ^= 0x01

        do {
            _ = try SteamDepotManifestArchive.extractSinglePayload(archive)
            preconditionFailure("corrupt ZIP CRC was not rejected")
        } catch is SteamDepotManifestArchiveError {
            // Expected.
        }
    }

    private static func testManifestZIPRejectsMultipleEntries() throws {
        let storedBase64 = "UEsDBBQAAAAAAEIpgV3Dk2G3HAAAABwAAAAMAAAAbWFuaWZlc3QuYmluc3RlYW0tZGVwb3QtbWFuaWZlc3QtcGF5bG9hZFBLAQIUAxQAAAAAAEIpgV3Dk2G3HAAAABwAAAAMAAAAAAAAAAAAAACAAQAAAABtYW5pZmVzdC5iaW5QSwUGAAAAAAEAAQA6AAAARgAAAAAA"
        guard var archive = Data(base64Encoded: storedBase64) else {
            preconditionFailure("ZIP test fixture is invalid base64")
        }
        let bytes = [UInt8](archive)
        guard let endOffset = bytes.indices.dropLast(4).first(where: { index in
            bytes[index] == 0x50
                && bytes[index + 1] == 0x4B
                && bytes[index + 2] == 0x05
                && bytes[index + 3] == 0x06
        }) else {
            preconditionFailure("ZIP end record not found")
        }
        archive[endOffset + 8] = 2
        archive[endOffset + 9] = 0
        archive[endOffset + 10] = 2
        archive[endOffset + 11] = 0

        do {
            _ = try SteamDepotManifestArchive.extractSinglePayload(archive)
            preconditionFailure("multi-entry ZIP was not rejected")
        } catch SteamDepotManifestArchiveError.entryCount(2) {
            // Expected.
        }
    }

    private static func testCDNDirectoryResponseDecoding() throws {
        let json = #"""
        {
          "response": {
            "servers": [
              {
                "type": "CDN",
                "source_id": 1,
                "cell_id": 10,
                "host": "cache-a.example.test",
                "vhost": "cache-a.example.test",
                "weighted_load": 0.20,
                "https_support": "mandatory",
                "allowed_app_ids": [570],
                "use_as_proxy": false
              },
              {
                "type": "SteamCache",
                "source_id": 2,
                "cell_id": 10,
                "host": "cache-b-edge.example.test",
                "vhost": "cache-b.example.test",
                "weighted_load": 0.10,
                "https_support": "optional",
                "allowed_app_ids": [],
                "use_as_proxy": false
              },
              {
                "type": "CDN",
                "source_id": 3,
                "cell_id": 10,
                "host": "proxy.example.test",
                "vhost": "proxy.example.test",
                "weighted_load": 0.01,
                "https_support": "mandatory",
                "allowed_app_ids": [570],
                "use_as_proxy": true
              },
              {
                "type": "CDN",
                "source_id": 4,
                "cell_id": 10,
                "host": "restricted.example.test",
                "vhost": "restricted.example.test",
                "weighted_load": 0.02,
                "https_support": "mandatory",
                "allowed_app_ids": [730],
                "use_as_proxy": false
              },
              {
                "type": "Media",
                "source_id": 5,
                "cell_id": 10,
                "host": "media.example.test",
                "vhost": "media.example.test",
                "weighted_load": 0.03,
                "https_support": "mandatory",
                "allowed_app_ids": [570],
                "use_as_proxy": false
              },
              {
                "type": "CDN",
                "source_id": 6,
                "cell_id": 10,
                "host": "invalid.example.test",
                "vhost": "   ",
                "weighted_load": 0.04,
                "https_support": "mandatory",
                "allowed_app_ids": [570],
                "use_as_proxy": false
              }
            ]
          }
        }
        """#
        let selected = try SteamContentDirectoryClient.decodeServers(
            from: Data(json.utf8),
            appID: 570,
            maximumServers: 20
        )
        precondition(selected.count == 2)
        precondition(selected.map(\.vHost) == ["cache-b.example.test", "cache-a.example.test"])
        precondition(selected[0].host == "cache-b-edge.example.test")
        precondition(selected[0].cdnAuthHostName == "cache-b.example.test")
        precondition(selected[0].directRequestEndpoints.map(\.scheme) == ["https", "http"])
        precondition(selected[1].directRequestEndpoints.map(\.scheme) == ["https"])

        let limited = try SteamContentDirectoryClient.decodeServers(
            from: Data(json.utf8),
            appID: 570,
            maximumServers: 1
        )
        precondition(limited.count == 1)
        precondition(limited[0].vHost == "cache-b.example.test")
    }


    private static func runLiveSTS2CMWorkshopQueryProbe() async throws {
        let client = SteamCMAnonymousClient()
        let popular = try await client.requestWorkshopBrowse(
            appID: 2868840,
            query: "",
            page: 1,
            sort: .mostSubscribed
        )
        let popularIDs = popular.items.prefix(10).map(\.publishedFileID).joined(separator: ",")
        FileHandle.standardError.write(
            Data("LIVE STS2 Steam CM QueryFiles: sort=mostSubscribed, items=\(popular.items.count), totalPageMore=\(popular.hasNextPage), firstIDs=\(popularIDs).\n".utf8)
        )

        let search = try await client.requestWorkshopBrowse(
            appID: 2868840,
            query: "Minty Spire 2",
            page: 1,
            sort: .searchRelevance
        )
        let searchIDs = search.items.prefix(10).map(\.publishedFileID).joined(separator: ",")
        FileHandle.standardError.write(
            Data("LIVE STS2 Steam CM QueryFiles: sort=searchRelevance, items=\(search.items.count), hasNextPage=\(search.hasNextPage), firstIDs=\(searchIDs).\n".utf8)
        )

        // Verify the Steam Client service's extended trend windows directly, independently
        // of Steam Community HTML. Report each result separately so one failure does not
        // prevent checking the other window.
        for sort in [SteamWorkshopBrowseSort.trending30Days, .mostPopularYear] {
            do {
                let page = try await client.requestWorkshopBrowse(
                    appID: 2868840,
                    query: "",
                    page: 1,
                    sort: sort
                )
                let ids = page.items.prefix(10).map(\.publishedFileID).joined(separator: ",")
                FileHandle.standardError.write(
                    Data("LIVE STS2 Steam CM extended trend: sort=\(sort.rawValue), days=\(sort.unifiedTrendDays ?? 0), state=success, items=\(page.items.count), hasNextPage=\(page.hasNextPage), firstIDs=\(ids).\n".utf8)
                )
            } catch {
                FileHandle.standardError.write(
                    Data("LIVE STS2 Steam CM extended trend: sort=\(sort.rawValue), days=\(sort.unifiedTrendDays ?? 0), state=unavailable, error=\(error.localizedDescription).\n".utf8)
                )
            }
        }
    }

    private static func runLiveSTS2CMPrerequisiteProbe() async throws {
        let client = SteamCMAnonymousClient()
        let mintyID = "3737336234"
        let expectedBaseLibID = "3737335127"
        let targetID = "3847749746"

        let minty = try await client.requestWorkshopRequiredItems(publishedFileID: mintyID)
        let mintyIDs = minty.map(\.publishedFileID)
        let mintyIDsDescription = mintyIDs.joined(separator: ",")
        FileHandle.standardError.write(
            Data("LIVE STS2 Steam CM dependencies: parent=\(mintyID), count=\(minty.count), ids=\(mintyIDsDescription).\n".utf8)
        )
        guard minty.contains(where: { $0.publishedFileID == expectedBaseLibID }) else {
            throw NSError(
                domain: "SteamCMWorkshopDependencyProbe",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Steam CM Minty response did not include expected BaseLib dependency"]
            )
        }

        let baseLib = try await client.requestWorkshopRequiredItems(publishedFileID: expectedBaseLibID)
        guard baseLib.isEmpty else {
            throw NSError(
                domain: "SteamCMWorkshopDependencyProbe",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Steam CM BaseLib returned unexpected child dependencies"]
            )
        }
        FileHandle.standardError.write(Data("LIVE STS2 Steam CM verified Minty -> BaseLib and BaseLib empty.\n".utf8))

        do {
            let target = try await client.requestWorkshopRequiredItems(publishedFileID: targetID)
            let targetIDsDescription = target.map(\.publishedFileID).joined(separator: ",")
            FileHandle.standardError.write(
                Data("LIVE STS2 Steam CM target: PublishedFileID=\(targetID), state=verified, count=\(target.count), ids=\(targetIDsDescription).\n".utf8)
            )
        } catch {
            FileHandle.standardError.write(
                Data("LIVE STS2 Steam CM target unavailable: PublishedFileID=\(targetID), error=\(SteamDiagnosticLog.describe(error)).\n".utf8)
            )
        }
    }

    private static func runLiveSTS2MintyPrerequisiteProbe() async throws {
        let client = SteamWorkshopClient()
        let parentID = "3737336234"
        let expectedBaseLibID = "3737335127"

        let required = await client.fetchRequiredItems(publishedFileID: parentID)
        let ids = required?.map(\.publishedFileID) ?? []
        let parentDiagnostic = "LIVE STS2 Minty RequiredItems: parent=\(parentID), state=\(required == nil ? "unavailable" : "parsed"), count=\(ids.count), ids=\(ids.joined(separator: "," )).\n"
        FileHandle.standardError.write(Data(parentDiagnostic.utf8))
        guard let required else {
            throw NSError(
                domain: "MintyRequiredItemsProbe",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Minty Spire 2 RequiredItems page unavailable or unrecognized"]
            )
        }
        guard required.contains(where: { $0.publishedFileID == expectedBaseLibID }) else {
            throw NSError(
                domain: "MintyRequiredItemsProbe",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Minty RequiredItems did not include expected BaseLib PublishedFileID \(expectedBaseLibID)"]
            )
        }
        FileHandle.standardError.write(Data("LIVE STS2 Minty prerequisite verified: BaseLib PublishedFileID=\(expectedBaseLibID).\n".utf8))

        let baseLibRequired = await client.fetchRequiredItems(publishedFileID: expectedBaseLibID)
        let baseLibDiagnostic = "LIVE STS2 BaseLib RequiredItems: state=\(baseLibRequired == nil ? "unavailable" : "parsed"), count=\(baseLibRequired?.count ?? 0).\n"
        FileHandle.standardError.write(Data(baseLibDiagnostic.utf8))
        guard baseLibRequired != nil, baseLibRequired?.isEmpty == true else {
            throw NSError(
                domain: "MintyRequiredItemsProbe",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "BaseLib page did not return a verifiable empty RequiredItems list"]
            )
        }
        FileHandle.standardError.write(Data("LIVE STS2 BaseLib has no declared RequiredItems.\n".utf8))
    }

    private static func runLivePICSAppInfoProbe() async throws {
        // Probe several public Steam apps to check whether Workshop depot IDs
        // are always identical to the consumer app ID. Results are diagnostic:
        // access denial or unavailable AppInfo is reported, never bypassed.
        let appIDs: [UInt32] = [570, 730, 440, 4000, 646570, 252490, 221100, 255710, 294100, 105600]
        var successes = 0

        for appID in appIDs {
            do {
                let depotID = try await SteamCMAnonymousClient { message in
                    print("LIVE PICS appID=\(appID): \(message)")
                }.requestWorkshopDepotID(appID: appID)

                if let depotID {
                    let relation = depotID == appID ? "same-as-appID" : "DIFFERENT-from-appID"
                    print("LIVE PICS AppInfo probe succeeded: appID=\(appID), workshopDepotID=\(depotID), relation=\(relation)")
                } else {
                    print("LIVE PICS AppInfo probe succeeded: appID=\(appID), workshopdepot absent/zero; consumer_app_id fallback applies")
                }
                successes += 1
            } catch {
                print("LIVE PICS AppInfo probe unavailable: appID=\(appID), error=\(error.localizedDescription)")
            }
        }

        print("LIVE PICS multi-app probe finished: successfulAppInfoResponses=\(successes), requestedAppIDs=\(appIDs.count)")
    }

    private static func runLiveAnonymousCMManifestProbe() async throws {
        // Public test sample referenced by the upstream project's own ADB smoke-test instructions.
        let appID: UInt32 = 646570
        let publishedFileID = "3677098410"
        let endpoint = URL(string: "https://api.steampowered.com/ISteamRemoteStorage/GetPublishedFileDetails/v1/")!

        var form = URLComponents()
        form.queryItems = [
            URLQueryItem(name: "itemcount", value: "1"),
            URLQueryItem(name: "publishedfileids[0]", value: publishedFileID),
            URLQueryItem(name: "appid", value: String(appID)),
            URLQueryItem(name: "includechildren", value: "true")
        ]
        guard let body = form.percentEncodedQuery?.data(using: .utf8) else {
            print("LIVE WORKSHOP probe failed: could not encode request")
            return
        }

        var request = URLRequest(url: endpoint, timeoutInterval: 25)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("WorkshopDownloader-iOS/0.1", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                print("LIVE WORKSHOP probe failed: no HTTP response")
                return
            }
            guard (200..<300).contains(http.statusCode) else {
                print("LIVE WORKSHOP details HTTP status=\(http.statusCode)")
                return
            }
            guard
                let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                let responseObject = root["response"] as? [String: Any],
                let details = responseObject["publishedfiledetails"] as? [[String: Any]],
                let item = details.first
            else {
                print("LIVE WORKSHOP details probe failed: response JSON shape mismatch")
                return
            }

            let result = integerValue(item["result"]) ?? 0
            let hcontentRaw = stringValue(item["hcontent_file"])
            let consumerRaw = stringValue(item["consumer_app_id"])
            let fileURL = stringValue(item["file_url"])
            let titlePresent = !(stringValue(item["title"]) ?? "").isEmpty
            let visibility = integerValue(item["visibility"])
            let banned = integerValue(item["banned"]) ?? 0
            print("LIVE WORKSHOP details: appID=\(appID), publishedFileID=\(publishedFileID), result=\(result), visibility=\(visibility.map(String.init) ?? "missing"), banned=\(banned), titlePresent=\(titlePresent), fileURLPresent=\(!(fileURL ?? "").isEmpty), hcontentFilePresent=\(!(hcontentRaw ?? "").isEmpty), consumerAppIDPresent=\(!(consumerRaw ?? "").isEmpty)")

            guard result == 1 else {
                print("LIVE WORKSHOP probe stopped: Steam item result was not OK")
                return
            }
            guard visibility == 0 && banned == 0 else {
                print("LIVE WORKSHOP probe stopped: item is not confirmed public and unbanned")
                return
            }
            guard (fileURL ?? "").isEmpty,
                  let hcontentRaw,
                  let manifestID = UInt64(hcontentRaw),
                  manifestID > 0 else {
                print("LIVE WORKSHOP probe stopped: sample is not a usable hcontent_file item")
                return
            }

            let consumerAppID = UInt32(consumerRaw ?? "") ?? appID
            print("LIVE WORKSHOP mapping: consumerAppID=\(consumerAppID), manifestIDPresent=true")

            let cmClient = SteamCMAnonymousClient { message in
                print("LIVE CM: \(message)")
            }
            // Cross-check Web API hcontent_file against Steam CM GetItemInfo before
            // interpreting any manifest authorization result.
            do {
                if let itemInfo = try await cmClient.requestWorkshopAuthorSnapshots(
                    appID: consumerAppID,
                    publishedFileID: UInt64(publishedFileID) ?? 0
                ) {
                    let detailUpdated = UInt64(max(0, integerValue(item["time_updated"]) ?? 0))
                    let manifestRelation: String
                    if itemInfo.manifestID == 0 {
                        manifestRelation = "cm-missing"
                    } else {
                        manifestRelation = itemInfo.manifestID == manifestID ? "match" : "mismatch"
                    }
                    let timestampRelation: String
                    if detailUpdated == 0 {
                        timestampRelation = "details-missing"
                    } else {
                        timestampRelation = itemInfo.timeUpdatedEpochSeconds == detailUpdated ? "match" : "mismatch"
                    }
                    print(
                        "LIVE WORKSHOP current revision cross-check: PublishedFileID=\(publishedFileID), " +
                            "hcontentVsCMManifest=\(manifestRelation), " +
                            "detailsVsCMUpdatedAt=\(timestampRelation), " +
                            "authorSnapshots=\(itemInfo.authorSnapshots.count)."
                    )
                } else {
                    print("LIVE WORKSHOP current revision cross-check: PublishedFileID=\(publishedFileID), CMItemInfo=missing.")
                }
            } catch {
                print("LIVE WORKSHOP current revision cross-check unavailable: PublishedFileID=\(publishedFileID), error=\(error.localizedDescription)")
            }
            do {
                let requestCode = try await cmClient.requestManifestRequestCode(
                    appID: consumerAppID,
                    depotID: consumerAppID,
                    manifestID: manifestID
                )
                print("LIVE CM anonymous logon and manifest request-code call succeeded: granted=true")

                do {
                    let cdnClient = SteamContentDirectoryClient()
                    let authProvider: (String) async throws -> String = { hostName in
                        let token = try await cmClient.requestCDNAuthToken(
                            appID: consumerAppID,
                            depotID: consumerAppID,
                            hostName: hostName
                        )
                        return token.query
                    }
                    let archive = try await cdnClient.downloadManifestPayload(
                        appID: consumerAppID,
                        depotID: consumerAppID,
                        manifestID: manifestID,
                        requestCode: requestCode,
                        cdnAuthTokenProvider: authProvider
                    )
                    let prefix = archive.prefix(12).map { String(format: "%02X", $0) }.joined()
                    print("LIVE MANIFEST authenticated HTTP fetch succeeded: bytes=\(archive.count), prefixHex=\(prefix)")

                    var parsedManifest: SteamDepotManifest?
                    var zipWrapped = false
                    do {
                        let unwrapped = try SteamDepotManifestArchive.extractSinglePayload(archive)
                        parsedManifest = try SteamDepotManifestParser.parse(unwrapped)
                        zipWrapped = true
                    } catch {
                        do {
                            parsedManifest = try SteamDepotManifestParser.parse(archive)
                        } catch {
                            parsedManifest = nil
                            print("LIVE MANIFEST downloaded but current ZIP/raw parser rejected the payload: \(error.localizedDescription)")
                        }
                    }

                    guard let parsedManifest else { return }
                    guard parsedManifest.depotID == consumerAppID && parsedManifest.manifestID == manifestID else {
                        print("LIVE MANIFEST parsed but depot/manifest identifiers did not match")
                        return
                    }
                    print("LIVE MANIFEST parse succeeded: files=\(parsedManifest.files.count), uniqueChunks=\(parsedManifest.uniqueChunks.count), zipWrapped=\(zipWrapped), filenamesEncrypted=\(parsedManifest.filenamesEncrypted)")
                    if let firstFile = parsedManifest.files.first, parsedManifest.filenamesEncrypted {
                        let nameBytes = Data(firstFile.path.utf8)
                        let decodedName = Data(base64Encoded: firstFile.path.filter { !$0.isWhitespace })
                        let prefix = nameBytes.prefix(24).map { String(format: "%02X", $0) }.joined()
                        print("LIVE MANIFEST filename diagnostic: utf8Bytes=\(nameBytes.count), base64DecodedBytes=\(decodedName?.count ?? 0), prefixHex=\(prefix)")
                    }

                    if let firstChunk = parsedManifest.uniqueChunks.first {
                        do {
                            let rawChunk = try await cdnClient.downloadChunkPayload(
                                appID: consumerAppID,
                                depotID: consumerAppID,
                                chunkIDHex: firstChunk.idHex,
                                cdnAuthTokenProvider: authProvider,
                                maximumChunkBytes: max(64 * 1024 * 1024, Int(firstChunk.compressedLength) + 1024 * 1024)
                            )
                            let chunkPrefix = rawChunk.prefix(16).map { String(format: "%02X", $0) }.joined()
                            let chunkMagic = String(data: rawChunk.prefix(4), encoding: .ascii) ?? "non-ascii"
                            print("LIVE CHUNK HTTP fetch succeeded: bytes=\(rawChunk.count), manifestCompressedLength=\(firstChunk.compressedLength), expectedUncompressedLength=\(firstChunk.uncompressedLength), prefixHex=\(chunkPrefix), magic=\(chunkMagic)")

                            do {
                                let depotKey = try await cmClient.requestDepotDecryptionKey(
                                    appID: consumerAppID,
                                    depotID: consumerAppID
                                )
                                print("LIVE DEPOT KEY request succeeded: authorized=true, keyLength=\(depotKey.count); key value omitted")
                                do {
                                    let decoded = try SteamDepotChunkProcessor.decode(
                                        rawChunk,
                                        depotKey: depotKey,
                                        chunk: firstChunk
                                    )
                                    let clearPrefix = decoded.data.prefix(8).map { String(format: "%02X", $0) }.joined()
                                    let adler = SteamDepotChunkProcessor.adler32ZeroSeed(decoded.data)
                                    print("LIVE CHUNK unified decode + size + format CRC32 + manifest Adler32 succeeded: encoding=\(decoded.encoding.rawValue), bytes=\(decoded.data.count), checksum=\(String(format: "%08X", adler)), prefixHex=\(clearPrefix)")
                                } catch {
                                    print("LIVE CHUNK AES decrypt/format detection failed: \(error.localizedDescription)")
                                }
                            } catch SteamCMProtocolError.depotKeyRejected(let resultCode) {
                                print("LIVE DEPOT KEY request denied by Steam: EResult=\(resultCode); chunk remains encrypted")
                            } catch {
                                print("LIVE DEPOT KEY request failed: \(error.localizedDescription)")
                            }
                        } catch {
                            print("LIVE CHUNK HTTP fetch failed: \(error.localizedDescription)")
                        }
                    } else {
                        print("LIVE CHUNK skipped: parsed manifest has no chunks")
                    }

                    let liveOutputDirectory = FileManager.default.temporaryDirectory
                        .appendingPathComponent("WorkshopLiveDepot-\(UUID().uuidString)", isDirectory: true)
                    defer { try? FileManager.default.removeItem(at: liveOutputDirectory) }
                    do {
                        let savedFiles = try await cdnClient.downloadAndSaveDepot(
                            appID: consumerAppID,
                            depotID: consumerAppID,
                            manifestID: manifestID,
                            to: liveOutputDirectory,
                            cmClient: SteamCMAnonymousClient()
                        )
                        print("LIVE WORKSHOP full depot download + chunk decode + file assembly + SHA-1 + staged write succeeded: files=\(savedFiles.count)")
                    } catch {
                        print("LIVE WORKSHOP full depot download failed: \(error.localizedDescription)")
                    }
                } catch {
                    print("LIVE MANIFEST authenticated fetch failed: \(error.localizedDescription)")
                }
            } catch let error as SteamCMProtocolError {
                switch error {
                case .anonymousLogonRejected(let resultCode, _):
                    print("LIVE CM anonymous logon rejected: EResult=\(resultCode)")
                case .serviceMethodRejected(let method, let resultCode, _):
                    print("LIVE CM service method \(method) rejected: EResult=\(resultCode)")
                case .manifestRequestCodeUnavailable:
                    print("LIVE CM logon succeeded but Steam did not grant a manifest request code")
                default:
                    print("LIVE CM anonymous request failed: \(error.localizedDescription)")
                }
            } catch {
                print("LIVE CM anonymous request failed: \(error.localizedDescription)")
            }
        } catch {
            print("LIVE WORKSHOP details request failed: \(error.localizedDescription)")
        }
    }



    private static func runLiveSTS2WorkshopSSRFieldsProbe() async {
        let candidateKeys = [
            "subscriptions", "lifetime_subscriptions", "total_unique_subscriptions",
            "num_subscriptions", "time_updated", "last_updated", "time_created",
            "trend_score", "score", "views", "favorited", "lifetime_favorited",
            "votes_up"
        ]
        for sort in [SteamWorkshopBrowseSort.mostSubscribed, .recentlyUpdated] {
            do {
                var components = URLComponents(string: "https://steamcommunity.com/workshop/browse/")!
                components.queryItems = [
                    URLQueryItem(name: "appid", value: "2868840"),
                    URLQueryItem(name: "searchtext", value: ""),
                    URLQueryItem(name: "childpublishedfileid", value: "0"),
                    URLQueryItem(name: "l", value: "schinese"),
                    URLQueryItem(name: "browsesort", value: sort.browseSort),
                    URLQueryItem(name: "section", value: "readytouseitems"),
                    URLQueryItem(name: "p", value: "1"),
                    URLQueryItem(name: "numperpage", value: "30")
                ]
                guard let url = components.url else { continue }
                var request = URLRequest(url: url, timeoutInterval: 30)
                request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
                request.setValue("Mozilla/5.0 (iPad; CPU OS 18_0 like Mac OS X) AppleWebKit/605.1.15 Version/18.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse,
                      (200..<300).contains(http.statusCode),
                      let html = String(data: data, encoding: .utf8) else {
                    print("LIVE STS2 Workshop SSR fields: HTTP/encoding failure for sort=\(sort.rawValue).")
                    continue
                }
                let pattern = #"<script\b[^>]*id="valve-ssr-data"[^>]*>(.*?)</script>"#
                guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]),
                      let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
                      let range = Range(match.range(at: 1), in: html),
                      let root = try JSONSerialization.jsonObject(with: Data(html[range].utf8)) as? [String: Any],
                      let context = root["renderContext"] as? [String: Any],
                      let queryData = context["queryData"] as? String,
                      let queryRoot = try JSONSerialization.jsonObject(with: Data(queryData.utf8)) as? [String: Any],
                      let queries = queryRoot["queries"] as? [Any],
                      let browseData = queries.compactMap({ entry -> [String: Any]? in
                          guard let object = entry as? [String: Any],
                                let state = object["state"] as? [String: Any],
                                let stateData = state["data"] as? [String: Any],
                                stateData["results"] is [Any] else { return nil }
                          return stateData
                      }).first,
                      let results = browseData["results"] as? [Any] else {
                    print("LIVE STS2 Workshop SSR fields: parse failure for sort=\(sort.rawValue).")
                    continue
                }
                let first = results.first as? [String: Any] ?? [:]
                print("LIVE STS2 Workshop SSR fields: sort=\(sort.rawValue), resultCount=\(results.count), firstResultKeys=\(first.keys.sorted().joined(separator: "," )).")
                for entry in results.prefix(10) {
                    guard let item = entry as? [String: Any],
                          let id = stringValue(item["publishedfileid"]) else { continue }
                    let values = candidateKeys.compactMap { key -> String? in
                        guard let value = item[key] else { return nil }
                        return "\(key)=\(String(describing: value))"
                    }
                    print("LIVE STS2 Workshop SSR metric: sort=\(sort.rawValue), id=\(id), fields=\(values.joined(separator: ";" )).")
                }

                let orderMetricKeys = sort.rawValue == SteamWorkshopBrowseSort.mostSubscribed.rawValue
                    ? ["lifetime_subscriptions"]
                    : ["time_updated", "time_created"]
                for key in orderMetricKeys {
                    let values = results.compactMap { entry -> Int? in
                        guard let item = entry as? [String: Any] else { return nil }
                        return integerValue(item[key])
                    }
                    let descending = values.count == results.count &&
                        zip(values, values.dropFirst()).allSatisfy { $0.0 >= $0.1 }
                    let ascending = values.count == results.count &&
                        zip(values, values.dropFirst()).allSatisfy { $0.0 <= $0.1 }
                    print("LIVE STS2 Workshop SSR order check: sort=\(sort.rawValue), field=\(key), count=\(values.count)/\(results.count), descending=\(descending), ascending=\(ascending), values=\(values.map(String.init).joined(separator: "," )).")
                }
            } catch {
                print("LIVE STS2 Workshop SSR fields failed: sort=\(sort.rawValue), error=\(error.localizedDescription)")
            }
        }
    }

    private static func runLiveSTS2WorkshopBrowseProbe() async throws {
        let client = SteamWorkshopClient()
        var fingerprints: [String: [String]] = [:]
        for sort in SteamWorkshopBrowseSort.allCases {
            do {
                let page = try await client.searchWorkshop(
                    appID: "2868840",
                    query: "",
                    page: 1,
                    sort: sort
                )
                let ids = page.items.prefix(10).map(\.publishedFileID)
                fingerprints[sort.rawValue] = ids
                print("LIVE STS2 Workshop sort=\(sort.rawValue), browseSort=\(sort.browseSort), days=\(sort.days ?? "all"), page=\(page.page), items=\(page.items.count), hasNextPage=\(page.hasNextPage), firstIDs=\(ids.joined(separator: ",")).")
            } catch {
                print("LIVE STS2 Workshop sort probe failed: sort=\(sort.rawValue), error=\(error.localizedDescription)")
            }
        }
        guard let defaultIDs = fingerprints[SteamWorkshopBrowseSort.trending7Days.rawValue],
              !defaultIDs.isEmpty else {
            throw SteamWorkshopClientError.invalidResponse
        }
        let distinctOrders = Set(fingerprints.values.map { $0.joined(separator: ",") }).count
        print("LIVE STS2 Workshop sort comparison: successfulSorts=\(fingerprints.count)/\(SteamWorkshopBrowseSort.allCases.count), distinctTop10Orders=\(distinctOrders).")

        let allIDs = Array(Set(fingerprints.values.flatMap { $0 }))
        guard !allIDs.isEmpty else { return }
        let endpoint = URL(string: "https://api.steampowered.com/ISteamRemoteStorage/GetPublishedFileDetails/v1/")!
        var form = URLComponents()
        form.queryItems = [URLQueryItem(name: "itemcount", value: String(allIDs.count))]
        form.queryItems?.append(contentsOf: allIDs.enumerated().map {
            URLQueryItem(name: "publishedfileids[\($0.offset)]", value: $0.element)
        })
        form.queryItems?.append(URLQueryItem(name: "appid", value: "2868840"))
        guard let body = form.percentEncodedQuery?.data(using: .utf8) else { return }
        var request = URLRequest(url: endpoint, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("WorkshopDownloader-iOS/0.1", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let responseObject = root["response"] as? [String: Any],
                  let details = responseObject["publishedfiledetails"] as? [[String: Any]] else {
                print("LIVE STS2 Workshop sort metadata probe failed: invalid HTTP response or JSON")
                return
            }
            var metrics: [String: [String: Int]] = [:]
            for item in details {
                guard let id = stringValue(item["publishedfileid"]) else { continue }
                var values: [String: Int] = [:]
                for key in ["time_created", "time_updated"] {
                    if let value = integerValue(item[key]) { values[key] = value }
                }
                metrics[id] = values
            }
            for (sortName, metricName) in [
                (SteamWorkshopBrowseSort.recentlyUpdated.rawValue, "time_updated"),
                (SteamWorkshopBrowseSort.mostRecent.rawValue, "time_created")
            ] {
                guard let ids = fingerprints[sortName], ids.count > 1 else { continue }
                let values = ids.compactMap { metrics[$0]?[metricName] }
                let isDescending = values.count == ids.count &&
                    zip(values, values.dropFirst()).allSatisfy { pair in pair.0 >= pair.1 }
                print("LIVE STS2 Workshop sort metric: sort=\(sortName), field=\(metricName), metadataCount=\(values.count)/\(ids.count), descending=\(isDescending), values=\(values.map(String.init).joined(separator: "," )).")
            }
        } catch {
            print("LIVE STS2 Workshop sort metadata probe failed: \(error.localizedDescription)")
        }

        // Probe individual Workshop browse parameter roles. Keep the current
        // request as the baseline and change one parameter at a time.
        for sort in [SteamWorkshopBrowseSort.mostSubscribed, .recentlyUpdated] {
            let baselineIDs = fingerprints[sort.rawValue] ?? []
            let variants: [(name: String, includeBrowseSort: Bool, includeActualSort: Bool, includeBrowseFilter: Bool, includeSection: Bool)] = [
                ("browsefilter_trend", true, true, true, true),
                ("actualsort_only", false, true, false, true),
                ("browsesort_only", true, false, false, true),
                ("without_section", true, true, false, false)
            ]
            for variant in variants {
                do {
                    var variantURL = URLComponents(string: "https://steamcommunity.com/workshop/browse/")!
                    var queryItems = [
                        URLQueryItem(name: "appid", value: "2868840"),
                        URLQueryItem(name: "searchtext", value: ""),
                        URLQueryItem(name: "childpublishedfileid", value: "0"),
                        URLQueryItem(name: "l", value: "schinese"),
                        URLQueryItem(name: "p", value: "1"),
                        URLQueryItem(name: "numperpage", value: "30")
                    ]
                    if variant.includeBrowseFilter {
                        queryItems.append(URLQueryItem(name: "browsefilter", value: "trend"))
                    }
                    if variant.includeBrowseSort {
                        queryItems.append(URLQueryItem(name: "browsesort", value: sort.browseSort))
                    }
                    if variant.includeSection {
                        queryItems.append(URLQueryItem(name: "section", value: "readytouseitems"))
                    }
                    if variant.includeActualSort {
                        queryItems.append(URLQueryItem(name: "actualsort", value: sort.browseSort))
                    }
                    variantURL.queryItems = queryItems
                    guard let url = variantURL.url else {
                        print("LIVE STS2 Workshop sort parameter matrix: invalid URL for sort=\(sort.rawValue), variant=\(variant.name).")
                        continue
                    }
                    var variantRequest = URLRequest(url: url, timeoutInterval: 30)
                    variantRequest.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
                    variantRequest.setValue("Mozilla/5.0 (iPad; CPU OS 18_0 like Mac OS X) AppleWebKit/605.1.15 Version/18.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
                    let (variantData, variantResponse) = try await URLSession.shared.data(for: variantRequest)
                    guard let variantHTTP = variantResponse as? HTTPURLResponse,
                          (200..<300).contains(variantHTTP.statusCode),
                          let html = String(data: variantData, encoding: .utf8) else {
                        print("LIVE STS2 Workshop sort parameter matrix: HTTP/encoding failure for sort=\(sort.rawValue), variant=\(variant.name).")
                        continue
                    }
                    let variantPage = SteamWorkshopBrowseParser.parse(html, appID: "2868840", fallbackPage: 1)
                    let variantIDs = Array(variantPage.items.prefix(10)).map(\.publishedFileID)
                    print("LIVE STS2 Workshop sort parameter matrix: sort=\(sort.rawValue), variant=\(variant.name), items=\(variantPage.items.count), hasNextPage=\(variantPage.hasNextPage), sameTop10AsCurrent=\(variantIDs == baselineIDs), firstIDs=\(variantIDs.joined(separator: ",")).")
                } catch {
                    print("LIVE STS2 Workshop sort parameter matrix failed: sort=\(sort.rawValue), variant=\(variant.name), error=\(error.localizedDescription)")
                }
            }
        }
        await runLiveSTS2WorkshopSSRFieldsProbe()
        // Compare Steam search results against title, short description, tags,
        // and the full description returned by GetPublishedFileDetails.
        let diagnosticQuery = "Minty Spire 2"
        do {
            let queryPage = try await client.searchWorkshop(
                appID: "2868840",
                query: diagnosticQuery,
                page: 1,
                sort: .searchRelevance
            )
            let queryItems = Array(queryPage.items.prefix(30))
            let queryIDs = queryItems.map(\.publishedFileID)
            let containsMinty = queryItems.contains { $0.publishedFileID == "3737336234" }
            print("LIVE STS2 Workshop query diagnostic: query=\(diagnosticQuery), sort=textsearch, items=\(queryPage.items.count), hasNextPage=\(queryPage.hasNextPage), inspected=\(queryItems.count), containsMintySpire2=\(containsMinty).")
            guard !queryIDs.isEmpty else {
                print("LIVE STS2 Workshop query diagnostic: no items returned for targeted query.")
                return
            }

            var detailForm = URLComponents()
            detailForm.queryItems = [URLQueryItem(name: "itemcount", value: String(queryIDs.count))]
            detailForm.queryItems?.append(contentsOf: queryIDs.enumerated().map {
                URLQueryItem(name: "publishedfileids[\($0.offset)]", value: $0.element)
            })
            detailForm.queryItems?.append(URLQueryItem(name: "appid", value: "2868840"))
            guard let detailBody = detailForm.percentEncodedQuery?.data(using: .utf8) else {
                print("LIVE STS2 Workshop query diagnostic: could not encode details request.")
                return
            }
            var detailRequest = URLRequest(
                url: URL(string: "https://api.steampowered.com/ISteamRemoteStorage/GetPublishedFileDetails/v1/")!,
                timeoutInterval: 30
            )
            detailRequest.httpMethod = "POST"
            detailRequest.httpBody = detailBody
            detailRequest.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
            detailRequest.setValue("application/json", forHTTPHeaderField: "Accept")
            detailRequest.setValue("WorkshopDownloader-iOS/0.1", forHTTPHeaderField: "User-Agent")

            let (detailData, detailResponse) = try await URLSession.shared.data(for: detailRequest)
            guard let detailHTTP = detailResponse as? HTTPURLResponse,
                  (200..<300).contains(detailHTTP.statusCode),
                  let detailRoot = try JSONSerialization.jsonObject(with: detailData) as? [String: Any],
                  let detailResponseObject = detailRoot["response"] as? [String: Any],
                  let detailRecords = detailResponseObject["publishedfiledetails"] as? [[String: Any]] else {
                print("LIVE STS2 Workshop query diagnostic: details API returned an invalid response.")
                return
            }

            let detailsByID = Dictionary(
                detailRecords.compactMap { record -> (String, [String: Any])? in
                    guard let id = stringValue(record["publishedfileid"]) else { return nil }
                    return (id, record)
                },
                uniquingKeysWith: { first, _ in first }
            )
            for item in queryItems {
                let record = detailsByID[item.publishedFileID]
                let rawFullDescription = stringValue(record?["description"]) ?? ""
                let fullDescription = SteamWorkshopBrowseParser.plainTextDescription(rawFullDescription)
                let titleMatch = item.title.localizedStandardContains(diagnosticQuery)
                let shortDescriptionMatch = item.description.localizedStandardContains(diagnosticQuery)
                let tagMatch = item.tags.contains { $0.localizedStandardContains(diagnosticQuery) }
                let fullDescriptionAvailable = !fullDescription.isEmpty
                let fullDescriptionMatch = fullDescriptionAvailable
                    && fullDescription.localizedStandardContains(diagnosticQuery)
                let detailResult = integerValue(record?["result"]) ?? 0
                print(
                    "LIVE STS2 Workshop query item: id=\(item.publishedFileID), detailResult=\(detailResult), titleMatch=\(titleMatch), shortDescriptionMatch=\(shortDescriptionMatch), tagMatch=\(tagMatch), fullDescriptionAvailable=\(fullDescriptionAvailable), fullDescriptionMatch=\(fullDescriptionMatch), fullDescriptionCharacters=\(fullDescription.count)."
                )
            }
        } catch {
            print("LIVE STS2 Workshop query diagnostic failed: \(error.localizedDescription)")
        }
    }

    private static func runLiveSTS2ManifestAuthorizationProbe() async throws {
        let appID: UInt32 = 2868840
        // Sample both highly subscribed and newly published public STS2 items.
        // This helps distinguish item-specific restrictions from a broader
        // anonymous Workshop-manifest authorization boundary.
        let publishedFileIDs = [
            "3737335127", "3747602295", "3747501308",
            "3850021476", "3850018136", "3849998962"
        ]
        let endpoint = URL(string: "https://api.steampowered.com/ISteamRemoteStorage/GetPublishedFileDetails/v1/")!

        var form = URLComponents()
        form.queryItems = [URLQueryItem(name: "itemcount", value: String(publishedFileIDs.count))]
        form.queryItems?.append(contentsOf: publishedFileIDs.enumerated().map { index, id in
            URLQueryItem(name: "publishedfileids[\(index)]", value: id)
        })
        form.queryItems?.append(URLQueryItem(name: "appid", value: String(appID)))
        guard let body = form.percentEncodedQuery?.data(using: .utf8) else {
            print("LIVE STS2 authorization probe failed: could not encode request")
            return
        }

        var request = URLRequest(url: endpoint, timeoutInterval: 25)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("WorkshopDownloader-iOS/0.1", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                print("LIVE STS2 authorization probe failed: no HTTP response")
                return
            }
            guard (200..<300).contains(http.statusCode) else {
                print("LIVE STS2 details HTTP status=\(http.statusCode)")
                return
            }
            guard
                let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                let responseObject = root["response"] as? [String: Any],
                let details = responseObject["publishedfiledetails"] as? [[String: Any]]
            else {
                print("LIVE STS2 details probe failed: response JSON shape mismatch")
                return
            }

            let detailsByID = details.reduce(into: [String: [String: Any]]()) { result, item in
                guard let id = stringValue(item["publishedfileid"]) else { return }
                result[id] = item
            }
            let cmClient = SteamCMAnonymousClient { message in
                print("LIVE STS2 CM: \(message)")
            }
            var depotByAppID: [UInt32: UInt32] = [:]
            var depotMetadataByAppID: [UInt32: SteamAppInfoMetadata] = [:]
            // Compare the paid positive-control app with STS2 using the same
            // anonymous PICS/AppInfo path. This only reads public metadata.
            for diagnosticAppID in [UInt32(646570), appID] {
                do {
                    let metadata = try await cmClient.requestWorkshopDepotMetadata(appID: diagnosticAppID)
                    depotMetadataByAppID[diagnosticAppID] = metadata
                    depotByAppID[diagnosticAppID] = metadata.workshopDepotID ?? diagnosticAppID
                    print(
                        "LIVE PICS Workshop branch map: appID=\(diagnosticAppID), " +
                            "workshopDepotID=\(metadata.workshopDepotID.map(String.init) ?? "fallback"), " +
                            "branchManifestCount=\(metadata.workshopDepotManifests.count)."
                    )
                } catch {
                    print("LIVE AppInfo access-metadata comparison unavailable: appID=\(diagnosticAppID), error=\(error.localizedDescription)")
                }
            }
            var eligibleCount = 0
            var grantedCount = 0
            var deniedCount = 0
            var versionProbeCount = 0

            for publishedFileID in publishedFileIDs {
                guard let item = detailsByID[publishedFileID] else {
                    print("LIVE STS2 item=\(publishedFileID): details missing from batch response")
                    continue
                }

                let result = integerValue(item["result"]) ?? 0
                let visibility = integerValue(item["visibility"])
                let banned = integerValue(item["banned"]) ?? 0
                let fileURL = stringValue(item["file_url"]) ?? ""
                guard result == 1, visibility == 0, banned == 0, fileURL.isEmpty,
                      let manifestRaw = stringValue(item["hcontent_file"]),
                      let manifestID = UInt64(manifestRaw), manifestID > 0 else {
                    print("LIVE STS2 item=\(publishedFileID): skipped; result=\(result), visibility=\(visibility.map(String.init) ?? "missing"), banned=\(banned), fileURLPresent=\(!fileURL.isEmpty), manifestPresent=\(stringValue(item["hcontent_file"]) != nil)")
                    continue
                }

                eligibleCount += 1
                let consumerAppID = UInt32(stringValue(item["consumer_app_id"]) ?? "") ?? appID
                let depotID: UInt32
                if let cachedDepot = depotByAppID[consumerAppID] {
                    depotID = cachedDepot
                } else {
                    let metadata = try await cmClient.requestWorkshopDepotMetadata(appID: consumerAppID)
                    depotMetadataByAppID[consumerAppID] = metadata
                    depotID = metadata.workshopDepotID ?? consumerAppID
                    depotByAppID[consumerAppID] = depotID
                    print(
                        "LIVE PICS Workshop branch map: appID=\(consumerAppID), " +
                            "workshopDepotID=\(metadata.workshopDepotID.map(String.init) ?? "fallback"), " +
                            "branchManifestCount=\(metadata.workshopDepotManifests.count)."
                    )
                }

                if ["3850021476", "3849998962"].contains(publishedFileID), versionProbeCount < 2 {
                    versionProbeCount += 1
                    do {
                        let numericPublishedFileID = UInt64(publishedFileID) ?? 0
                        var itemInfo: SteamCMPublishedFileItemInfo?
                        var authorSnapshotError: String?
                        do {
                            itemInfo = try await cmClient.requestWorkshopAuthorSnapshots(
                                appID: consumerAppID,
                                publishedFileID: numericPublishedFileID
                            )
                        } catch {
                            authorSnapshotError = error.localizedDescription
                        }
                        var changeHistory: [SteamCMPublishedFileChangeSnapshot] = []
                        var changeHistoryError: String?
                        if itemInfo?.authorSnapshots.isEmpty != false {
                            do {
                                changeHistory = try await cmClient.requestWorkshopChangeHistory(
                                    publishedFileID: numericPublishedFileID
                                )
                            } catch {
                                changeHistoryError = error.localizedDescription
                            }
                        }
                        let depotMetadata = depotMetadataByAppID[consumerAppID]
                        let detailsUpdated = UInt64(max(0, integerValue(item["time_updated"]) ?? 0))
                        let hcontentVsCMManifest: String
                        if let itemInfo, itemInfo.manifestID > 0 {
                            hcontentVsCMManifest = itemInfo.manifestID == manifestID ? "match" : "mismatch"
                        } else {
                            hcontentVsCMManifest = itemInfo == nil ? "cm-iteminfo-unavailable" : "cm-manifest-missing"
                        }
                        let detailsVsCMUpdatedAt: String
                        if let itemInfo, detailsUpdated > 0 {
                            detailsVsCMUpdatedAt = itemInfo.timeUpdatedEpochSeconds == detailsUpdated ? "match" : "mismatch"
                        } else {
                            detailsVsCMUpdatedAt = "timestamp-missing"
                        }
                        let resolution = SteamWorkshopManifestResolver.resolve(
                            itemInfo: itemInfo,
                            changeHistory: changeHistory,
                            appBranches: depotMetadata?.appBranches ?? [],
                            currentManifestID: manifestID
                        )
                        let candidateSummary = resolution.candidates.map {
                            "\($0.branch):\($0.manifestID):\($0.source.rawValue)"
                        }.joined(separator: ",")
                        print(
                            "LIVE STS2 Workshop version resolution: PublishedFileID=\(publishedFileID), " +
                                "authorSnapshots=\(itemInfo?.authorSnapshots.count ?? 0), " +
                                "savedHistory=\(changeHistory.filter(\.savedSnapshot).count), " +
                                "depotBranchManifests=\(depotMetadata?.workshopDepotManifests.count ?? 0), " +
                                "appBranches=\(depotMetadata?.appBranches.count ?? 0), " +
                                "hcontentVsCMManifest=\(hcontentVsCMManifest), " +
                                "detailsVsCMUpdatedAt=\(detailsVsCMUpdatedAt), " +
                                "unmatchedSnapshots=\(resolution.unmatchedSnapshotCount), " +
                                "unverifiedRanges=\(resolution.unverifiedRangeCount), " +
                                "authorSnapshotError=\(authorSnapshotError == nil ? "none" : "present"), " +
                                "changeHistoryError=\(changeHistoryError == nil ? "none" : "present"), " +
                                "candidates=[\(candidateSummary)]."
                        )
                    } catch {
                        print(
                            "LIVE STS2 Workshop version probe unavailable: PublishedFileID=\(publishedFileID), " +
                                "error=\(error.localizedDescription)"
                        )
                    }
                }

                print("LIVE STS2 item=\(publishedFileID): appID=\(consumerAppID), depotID=\(depotID), manifestID=\(manifestID), branch=public")
                do {
                    _ = try await cmClient.requestManifestRequestCode(
                        appID: consumerAppID,
                        depotID: depotID,
                        manifestID: manifestID,
                        branch: "public"
                    )
                    grantedCount += 1
                    print("LIVE STS2 item=\(publishedFileID): anonymous Manifest Request Code granted=true")
                } catch let error as SteamCMProtocolError {
                    switch error {
                    case .serviceMethodRejected(let method, let resultCode, _):
                        if resultCode == 15 { deniedCount += 1 }
                        print("LIVE STS2 item=\(publishedFileID): Manifest Request Code rejected; method=\(method), EResult=\(resultCode)")
                    case .manifestRequestCodeUnavailable:
                        print("LIVE STS2 item=\(publishedFileID): anonymous CM session accepted but Manifest Request Code was unavailable")
                    default:
                        print("LIVE STS2 item=\(publishedFileID): authorization failed: \(error.localizedDescription)")
                    }
                }
            }

            print("LIVE STS2 authorization sample summary: requested=\(publishedFileIDs.count), eligibleManifestItems=\(eligibleCount), granted=\(grantedCount), accessDenied=\(deniedCount)")
        } catch {
            print("LIVE STS2 authorization probe failed: \(error.localizedDescription)")
        }
    }

    private static func stringValue(_ value: Any?) -> String? {
        if let string = value as? String {
            return string
        }
        if let number = value as? NSNumber {
            return number.stringValue
        }
        return nil
    }

    private static func integerValue(_ value: Any?) -> Int? {
        guard let raw = stringValue(value) else { return nil }
        return Int(raw)
    }

    private static func runLiveDirectoryProbe() async throws {
        let servers = try await SteamContentDirectoryClient().loadServers(
            for: 570,
            cellID: 0,
            maximumServers: 20
        )
        let typeSummary = Dictionary(grouping: servers, by: \.type)
            .map { "\($0.key)=\($0.value.count)" }
            .sorted()
            .joined(separator: ",")
        let httpsSummary = Dictionary(grouping: servers) { server in
            server.httpsSupport.lowercased()
        }
        .map { "\($0.key.isEmpty ? "unspecified" : $0.key)=\($0.value.count)" }
        .sorted()
        .joined(separator: ",")
        print("LIVE Steam directory probe succeeded: appID=570, cellID=0, eligibleServers=\(servers.count), types=[\(typeSummary)], httpsSupport=[\(httpsSummary)]")
    }

    private static func testCDNAuthQueryPreserved() throws {
        let server = SteamCDNServer(
            type: "SteamCache",
            host: "physical-cache.example.invalid",
            vHost: "virtual-cache.example.invalid",
            httpsSupport: "mandatory"
        )
        precondition(server.cdnAuthHostName == "virtual-cache.example.invalid")
        let urls = SteamContentDirectoryClient.manifestCandidateURLs(
            server: server,
            depotID: 456,
            manifestID: 789,
            requestCode: 999,
            authQuery: "?token=sample%2Fvalue&expires=123"
        )
        precondition(urls.count == 1)
        precondition(urls[0].path == "/depot/456/manifest/789/5/999")
        precondition(
            URLComponents(url: urls[0], resolvingAgainstBaseURL: false)?.percentEncodedQuery
                == "token=sample%2Fvalue&expires=123"
        )
    }


    private static func testSteamCMWorkshopQueryRequestAndResponse() throws {
        let request = SteamCMMessageBuilder.publishedFileQueryFilesRequestBody(
            appID: 2868840,
            creatorAppID: 2868840,
            query: "Minty Spire 2",
            page: 2,
            queryType: SteamWorkshopBrowseSort.searchRelevance.unifiedQueryType,
            days: nil,
            cursor: "*",
            pageSize: 30
        )
        let requestFields = try SteamProtobufMessage.decode(request)
        precondition(SteamProtobufMessage.firstVarint(1, in: requestFields) == 12)
        precondition(SteamProtobufMessage.firstVarint(2, in: requestFields) == 2)
        precondition(SteamProtobufMessage.firstVarint(3, in: requestFields) == 30)
        precondition(SteamProtobufMessage.firstVarint(4, in: requestFields) == 2868840)
        precondition(SteamProtobufMessage.firstVarint(5, in: requestFields) == 2868840)
        precondition(SteamProtobufMessage.firstString(11, in: requestFields) == "Minty Spire 2")
        precondition(SteamProtobufMessage.firstVarint(12, in: requestFields) == 18) // QueryFiles Items_ReadyToUse
        precondition(SteamProtobufMessage.firstVarint(18, in: requestFields) == 1) // return_tags
        precondition(SteamProtobufMessage.firstString(39, in: requestFields) == "*")
        precondition(SteamProtobufMessage.firstVarint(33, in: requestFields) == 6)
        precondition(SteamProtobufMessage.firstVarint(18, in: requestFields) == 1)
        precondition(SteamProtobufMessage.firstVarint(20, in: requestFields) == 1)
        precondition(SteamProtobufMessage.firstVarint(22, in: requestFields) == 1)
        precondition(SteamProtobufMessage.firstVarint(37, in: requestFields) == 1)
        precondition(SteamProtobufMessage.firstVarint(38, in: requestFields) == 1)

        precondition(SteamWorkshopBrowseSort.searchRelevance.unifiedQueryType == 12)
        precondition(SteamWorkshopBrowseSort.topRated.unifiedQueryType == 0)
        precondition(SteamWorkshopBrowseSort.trending30Days.unifiedQueryType == 3)
        precondition(SteamWorkshopBrowseSort.mostSubscribed.unifiedQueryType == 9)
        precondition(SteamWorkshopBrowseSort.mostRecent.unifiedQueryType == 1)
        precondition(SteamWorkshopBrowseSort.recentlyUpdated.unifiedQueryType == 21)
        precondition(SteamWorkshopBrowseSort.mostPopularToday.unifiedTrendDays == 1)
        precondition(SteamWorkshopBrowseSort.trending7Days.unifiedTrendDays == 7)
        precondition(SteamWorkshopBrowseSort.trending30Days.unifiedTrendDays == 30)
        precondition(SteamWorkshopBrowseSort.mostPopularYear.unifiedTrendDays == 365)
        precondition(SteamWorkshopBrowseSort.trending30Days.supportsUnifiedQuery)
        precondition(SteamWorkshopBrowseSort.mostPopularYear.supportsUnifiedQuery)
        precondition(SteamWorkshopBrowseSort.recentlyUpdated.unifiedQueryType == 21)

        for (sort, expectedDays) in [
            (SteamWorkshopBrowseSort.trending30Days, UInt32(30)),
            (SteamWorkshopBrowseSort.mostPopularYear, UInt32(365))
        ] {
            let trendRequest = SteamCMMessageBuilder.publishedFileQueryFilesRequestBody(
                appID: 2868840,
                creatorAppID: 2868840,
                query: "",
                page: 1,
                queryType: sort.unifiedQueryType,
                days: sort.unifiedTrendDays
            )
            let trendFields = try SteamProtobufMessage.decode(trendRequest)
            precondition(SteamProtobufMessage.firstVarint(1, in: trendFields) == 3)
            precondition(SteamProtobufMessage.firstVarint(14, in: trendFields) == UInt64(expectedDays))
        }

        let previewURL = "https://images.steamusercontent.com/ugc/preview.jpg"
        let additionalPreviewURL = "https://images.steamusercontent.com/ugc/preview-alt.jpg"
        var detail = Data()
        detail.append(SteamProtobufMessage.fieldVarint(1, 1))
        detail.append(SteamProtobufMessage.fieldVarint(2, 3847749746))
        detail.append(SteamProtobufMessage.fieldFixed64(3, 76561198000000000))
        detail.append(SteamProtobufMessage.fieldString(16, "Example STS2 Mod"))
        detail.append(SteamProtobufMessage.fieldString(18, "Short description"))
        detail.append(SteamProtobufMessage.fieldVarint(39, 1234))
        detail.append(SteamProtobufMessage.fieldVarint(40, 56))
        detail.append(SteamProtobufMessage.fieldVarint(42, 7890))
        detail.append(SteamProtobufMessage.fieldString(45, previewURL))
        let additionalPreview = SteamProtobufMessage.fieldString(3, additionalPreviewURL)
        detail.append(SteamProtobufMessage.fieldBytes(51, additionalPreview))
        var tag = Data()
        tag.append(SteamProtobufMessage.fieldString(1, "utility"))
        tag.append(SteamProtobufMessage.fieldString(3, "工具"))
        detail.append(SteamProtobufMessage.fieldBytes(52, tag))
        let response = SteamProtobufMessage.fieldVarint(1, 31)
            + SteamProtobufMessage.fieldBytes(2, detail)
            + SteamProtobufMessage.fieldString(3, "next-cursor")
        let page = try SteamCMWorkshopQueryParser.parse(
            response,
            appID: "2868840",
            page: 1,
            pageSize: 30
        )
        precondition(page.page == 1)
        precondition(page.items.count == 1)
        precondition(page.hasNextPage)
        precondition(page.items[0].publishedFileID == "3847749746")
        precondition(page.items[0].title == "Example STS2 Mod")
        precondition(page.items[0].description == "Short description")
        precondition(page.items[0].authorName.isEmpty)
        precondition(page.items[0].previewURL?.absoluteString == previewURL)
        let parsedPreviewURLs = page.items[0].previewURLs.map { $0.absoluteString }
        precondition(parsedPreviewURLs == [previewURL, additionalPreviewURL])
        precondition(page.items[0].tags == ["工具"])
        precondition(page.items[0].metrics?.lifetimeSubscriptions == 1234)
        precondition(page.items[0].metrics?.lifetimeFavorited == 56)
        precondition(page.items[0].metrics?.views == 7890)
        precondition(page.nextCursor == "next-cursor")
    }

    private static func testSteamCMServiceConnectionCandidates() throws {
        let candidates = SteamCMAnonymousClient.serviceConnectionCandidates(
            from: [
                "cmp2-tyo3.steamserver.net:27020",
                "cmp1-hkg1.steamserver.net:443",
                "cmp3-hkg1.steamserver.net:27025"
            ],
            maximumPrimary: 3
        )
        precondition(candidates == [
            "cmp2-tyo3.steamserver.net:27020",
            "cmp1-hkg1.steamserver.net:443",
            "cmp3-hkg1.steamserver.net:27025",
            "cmp2-tyo3.steamserver.net:443",
            "cmp3-hkg1.steamserver.net:443"
        ])

        let limited = SteamCMAnonymousClient.serviceConnectionCandidates(
            from: [
                "cmp2-tyo3.steamserver.net:27020",
                "cmp1-hkg1.steamserver.net:27025"
            ],
            maximumPrimary: 1
        )
        precondition(limited == [
            "cmp2-tyo3.steamserver.net:27020",
            "cmp2-tyo3.steamserver.net:443"
        ])

        let secureFirst = SteamCMAnonymousClient.serviceConnectionCandidates(
            from: [
                "cmp2-tyo3.steamserver.net:27020",
                "cmp1-hkg1.steamserver.net:443",
                "cmp3-hkg1.steamserver.net:27025"
            ],
            maximumPrimary: 3,
            preferSecurePort: true
        )
        precondition(secureFirst == [
            "cmp2-tyo3.steamserver.net:443",
            "cmp1-hkg1.steamserver.net:443",
            "cmp3-hkg1.steamserver.net:443",
            "cmp2-tyo3.steamserver.net:27020",
            "cmp3-hkg1.steamserver.net:27025"
        ], "Workshop metadata should try secure port 443 across hosts before alternate CM ports")
        let remembered = SteamCMAnonymousClient.prioritizeSuccessfulEndpoint(
            "cmp2-hkg1.steamserver.net:443",
            among: secureFirst,
            maximum: 3
        )
        precondition(remembered == [
            "cmp2-hkg1.steamserver.net:443",
            "cmp2-tyo3.steamserver.net:443",
            "cmp1-hkg1.steamserver.net:443"
        ], "The most recently successful endpoint should be tried first, followed by current candidates")
        let rememberedOutsideCurrentDirectory = SteamCMAnonymousClient.prioritizeSuccessfulEndpoint(
            "cmp3-hkg1.steamserver.net:27025",
            among: secureFirst,
            maximum: 3
        )
        precondition(rememberedOutsideCurrentDirectory == [
            "cmp3-hkg1.steamserver.net:27025",
            "cmp2-tyo3.steamserver.net:443",
            "cmp1-hkg1.steamserver.net:443"
        ], "A successful endpoint should remain usable when absent from the refreshed directory")

        let measuredCandidates = SteamCMAnonymousClient.boundedResponsiveCandidates(
            secure: [
                "cmp1-tyo3.steamserver.net:443",
                "cmp2-hkg1.steamserver.net:443",
                "cmp3-sgp1.steamserver.net:443"
            ],
            alternate: ["cmp1-tyo3.steamserver.net:27020"],
            maximum: 3
        )
        precondition(measuredCandidates == [
            "cmp1-tyo3.steamserver.net:443",
            "cmp2-hkg1.steamserver.net:443",
            "cmp3-sgp1.steamserver.net:443"
        ], "Compare secure candidates in Steam's interleaved order without a fixed regional preference")

        let depotCandidates = SteamCMAnonymousClient.workshopDepotConnectionCandidates(
            preferred: "cmp9-syd1.steamserver.net:443",
            directory: [
                "cmp1-tyo3.steamserver.net:27020",
                "cmp2-hkg1.steamserver.net:443",
                "cmp3-sgp1.steamserver.net:27020",
                "cmp4-iad1.steamserver.net:443"
            ],
            fallback: [
                "cmp2-lhr1.steamserver.net:443",
                "cmp2-tyo3.steamserver.net:443"
            ],
            maximumDirectory: 4,
            maximumTotal: 7
        )
        precondition(depotCandidates == [
            "cmp9-syd1.steamserver.net:443",
            "cmp1-tyo3.steamserver.net:27020",
            "cmp2-hkg1.steamserver.net:443",
            "cmp2-lhr1.steamserver.net:443",
            "cmp2-tyo3.steamserver.net:443",
            "cmp3-sgp1.steamserver.net:27020",
            "cmp4-iad1.steamserver.net:443"
        ])
        let fallbackOnlyCandidates = SteamCMAnonymousClient.workshopDepotConnectionCandidates(
            preferred: nil,
            directory: [],
            fallback: ["cmp2-hkg1.steamserver.net:443", "cmp2-tyo3.steamserver.net:443"],
            maximumDirectory: 5,
            maximumTotal: 7
        )
        precondition(fallbackOnlyCandidates == [
            "cmp2-hkg1.steamserver.net:443",
            "cmp2-tyo3.steamserver.net:443"
        ])

        let alternateFallback = SteamCMAnonymousClient.boundedResponsiveCandidates(
            secure: ["cmp1-tyo3.steamserver.net:443"],
            alternate: [
                "cmp1-tyo3.steamserver.net:27020",
                "cmp2-hkg1.steamserver.net:27025"
            ],
            maximum: 3
        )
        precondition(alternateFallback == [
            "cmp1-tyo3.steamserver.net:443",
            "cmp1-tyo3.steamserver.net:27020",
            "cmp2-hkg1.steamserver.net:27025"
        ], "Use alternate ports only when there are not enough secure candidates")

    }

    private static func testSteamCMPacketRoundTripAndAnonymousFields() throws {
        let hello = try SteamCMPacketCodec.decode(SteamCMMessageBuilder.clientHelloPacket())
        precondition(hello.messageID == SteamCMMessageBuilder.messageClientHello)
        let helloFields = try SteamProtobufMessage.decode(hello.body)
        precondition(SteamProtobufMessage.firstVarint(1, in: helloFields) == SteamCMMessageBuilder.protocolVersion)

        let logon = try SteamCMPacketCodec.decode(SteamCMMessageBuilder.anonymousLogonPacket())
        precondition(logon.messageID == SteamCMMessageBuilder.messageClientLogon)
        precondition(logon.header.steamID == SteamCMMessageBuilder.anonymousSteamID)
        precondition(logon.header.clientSessionID == 0)
        let logonFields = try SteamProtobufMessage.decode(logon.body)
        precondition(SteamProtobufMessage.firstVarint(1, in: logonFields) == SteamCMMessageBuilder.protocolVersion)
        precondition(SteamProtobufMessage.firstVarint(2, in: logonFields) == UInt64(SteamCMMessageBuilder.obfuscatedLoopbackIPv4))
        precondition(SteamProtobufMessage.firstVarint(3, in: logonFields) == 0)
        precondition(SteamProtobufMessage.firstVarint(7, in: logonFields).map { Int32(truncatingIfNeeded: $0) } == -600)
        guard let ipField = logonFields.first(where: { $0.number == 11 }),
              case .bytes(let ipAddressBytes) = ipField.value else {
            preconditionFailure("nested obfuscated IP address is missing")
        }
        let ipFields = try SteamProtobufMessage.decode(ipAddressBytes)
        precondition(SteamProtobufMessage.firstVarint(1, in: ipFields) == UInt64(SteamCMMessageBuilder.obfuscatedLoopbackIPv4))
        guard let machineField = logonFields.first(where: { $0.number == 30 }),
              case .bytes(let machineID) = machineField.value else {
            preconditionFailure("anonymous demo machine ID is missing")
        }
        precondition(machineID.count > 20)
        precondition(machineID.first == 0 && machineID.suffix(2) == Data([8, 8]))
        precondition(SteamProtobufMessage.firstString(6, in: logonFields) == "english")
        precondition(SteamProtobufMessage.firstString(96, in: logonFields) == "WorkshopDownloader-iOS")
        let credentialFields: Set<Int> = [50, 51, 84, 101, 108]
        precondition(!logonFields.contains(where: { credentialFields.contains($0.number) }))

        let service = try SteamCMPacketCodec.decode(
            SteamCMMessageBuilder.serviceMethodPacket(
                methodName: "ContentServerDirectory.GetManifestRequestCode#1",
                jobID: 42,
                steamID: SteamCMMessageBuilder.anonymousSteamID,
                sessionID: 7,
                body: SteamCMMessageBuilder.manifestRequestCodeBody(appID: 10, depotID: 20, manifestID: 30)
            )
        )
        precondition(service.messageID == SteamCMMessageBuilder.messageServiceMethodCallFromClient)
        precondition(service.header.jobIDSource == 42)
        precondition(service.header.jobIDTarget == nil)
        precondition(service.header.targetJobName == "ContentServerDirectory.GetManifestRequestCode#1")
        precondition(service.header.clientSessionID == 7)
        precondition(service.header.steamID == SteamCMMessageBuilder.anonymousSteamID)
        let requestFields = try SteamProtobufMessage.decode(service.body)
        precondition(SteamProtobufMessage.firstVarint(1, in: requestFields) == 10)
        precondition(SteamProtobufMessage.firstVarint(2, in: requestFields) == 20)
        precondition(SteamProtobufMessage.firstVarint(3, in: requestFields) == 30)
        precondition(SteamProtobufMessage.firstString(4, in: requestFields) == nil)

        let publicBranchBody = SteamCMMessageBuilder.manifestRequestCodeBody(
            appID: 10, depotID: 20, manifestID: 30, branch: "PUBLIC"
        )
        let publicBranchFields = try SteamProtobufMessage.decode(publicBranchBody)
        precondition(SteamProtobufMessage.firstString(4, in: publicBranchFields) == nil)

        let betaBranchBody = SteamCMMessageBuilder.manifestRequestCodeBody(
            appID: 10, depotID: 20, manifestID: 30, branch: "beta"
        )
        let betaBranchFields = try SteamProtobufMessage.decode(betaBranchBody)
        precondition(SteamProtobufMessage.firstString(4, in: betaBranchFields) == "beta")

        let heartbeat = try SteamCMPacketCodec.decode(
            SteamCMMessageBuilder.heartbeatReplyPacket(
                steamID: SteamCMMessageBuilder.anonymousSteamID,
                sessionID: 7
            )
        )
        precondition(heartbeat.messageID == SteamCMMessageBuilder.messageClientHeartBeat)
        let heartbeatFields = try SteamProtobufMessage.decode(heartbeat.body)
        precondition(SteamProtobufMessage.firstVarint(1, in: heartbeatFields) == 0)
    }

    private static func testSteamDepotKeyRequestPacket() throws {
        let body = SteamCMMessageBuilder.depotDecryptionKeyRequestBody(
            appID: 646570,
            depotID: 646571
        )
        let encoded = try SteamCMMessageBuilder.clientRequestPacket(
            messageID: SteamCMMessageBuilder.messageClientGetDepotDecryptionKey,
            jobID: 99,
            steamID: SteamCMMessageBuilder.anonymousSteamID,
            sessionID: 7,
            targetJobName: nil,
            body: body
        )
        let packet = try SteamCMPacketCodec.decode(encoded)
        precondition(packet.messageID == SteamCMMessageBuilder.messageClientGetDepotDecryptionKey)
        precondition(packet.header.jobIDSource == 99)
        precondition(packet.header.jobIDTarget == nil)
        precondition(packet.header.targetJobName == nil)
        precondition(packet.header.steamID == SteamCMMessageBuilder.anonymousSteamID)
        precondition(packet.header.clientSessionID == 7)

        let fields = try SteamProtobufMessage.decode(packet.body)
        precondition(SteamProtobufMessage.firstVarint(1, in: fields) == 646571)
        precondition(SteamProtobufMessage.firstVarint(2, in: fields) == 646570)
    }


    private static func testWorkshopBrowseParserLegacyHTML() throws {
        let html = """
        <div class="workshopItem">
          <a href="https://steamcommunity.com/sharedfiles/filedetails/?id=3677098410" class="ugc" data-appid="646570" data-publishedfileid="3677098410">
            <img class="workshopItemPreviewImage " src="https://example.com/preview.png">
          </a>
          <a class="item_link"><div class="workshopItemTitle ellipsis">Skip &amp; Spire</div></a>
          <div class="workshopItemAuthorName ellipsis">by&nbsp;<a>Apricity</a></div>
        </div>
        """
        let result = SteamWorkshopBrowseParser.parse(html, appID: "646570", fallbackPage: 1)
        precondition(result.items.count == 1)
        precondition(result.items[0].publishedFileID == "3677098410")
        precondition(result.items[0].title == "Skip & Spire")
        precondition(result.items[0].authorName == "Apricity")
        precondition(result.items[0].previewURL?.host == "example.com")
    }

    private static func testWorkshopBrowseParserValveSSR() throws {
        let queryData = """
        {"queries":[
          {"queryKey":["PlayerLinkDetails","76561198000000001"],"state":{"data":{"public_data":{"persona_name":"apricity"}}}},
          {"queryKey":["workshop_browse",2868840,"trend"],"state":{"data":{
            "current_page":1,"total_pages":2,"results":[
              {"publishedfileid":"3737335127","consumer_appid":2868840,"creator":"76561198000000001",
               "preview_url":"https://example.com/sts2.png","title":"Test Mod","short_description":"A test","tags":[{"tag":"baselib","display_name":"BaseLib"}],
               "lifetime_subscriptions":1316030,"lifetime_favorited":89134,"views":886258},
              {"publishedfileid":"3737335128","consumer_appid":2868840,"creator":"76561198000000001",
               "preview_url":"https://example.com/sts2b.png","title":"Second Mod","short_description":"Second",
               "lifetime_subscriptions":"42","lifetime_favorited":"not-a-number","views":-1},
              {"publishedfileid":"3737335129","consumer_appid":2868840,"creator":"76561198000000001",
               "preview_url":"https://example.com/sts2c.png","title":"Third Mod","short_description":"Third"},
              {"publishedfileid":"3737335127","consumer_appid":2868840,"creator":"76561198000000001",
               "preview_url":"https://example.com/sts2.png","title":"Duplicate Mod","short_description":"Duplicate"}
            ]
          }}}
        ]}
        """
        let context: [String: Any] = ["queryData": queryData]
        let root: [String: Any] = ["renderContext": context]
        let data = try JSONSerialization.data(withJSONObject: root)
        let html = "<script id=\"valve-ssr-data\" type=\"application/json\">" +
            String(data: data, encoding: .utf8)! + "</script>"
        let result = SteamWorkshopBrowseParser.parse(html, appID: "2868840", fallbackPage: 1)
        precondition(result.items.count == 3, "SSR parser must remove duplicates without sorting the Steam result order")
        precondition(result.items.map(\.publishedFileID) == ["3737335127", "3737335128", "3737335129"])
        precondition(result.items[0].authorName == "apricity")
        precondition(result.items[0].metrics?.lifetimeSubscriptions == 1_316_030)
        precondition(result.items[0].metrics?.lifetimeFavorited == 89_134)
        precondition(result.items[0].metrics?.views == 886_258)
        precondition(result.items[1].metrics?.lifetimeSubscriptions == 42, "numeric metric strings must parse")
        precondition(result.items[1].metrics?.lifetimeFavorited == nil, "malformed metric strings must be ignored")
        precondition(result.items[1].metrics?.views == nil, "negative metrics must be ignored")
        precondition(result.items[2].metrics == nil, "fully missing SSR metrics must remain optional")
        precondition(result.hasNextPage)
    }

    private static func testWorkshopBrowseParserPaginationBoundaries() throws {
        func parsePage(currentPage: Int, totalPages: Int, fallbackPage: Int) throws -> SteamWorkshopBrowsePage {
            let queryData = """
            {"queries":[{"state":{"data":{
              "current_page":\(currentPage),"total_pages":\(totalPages),"results":[]
            }}}]}
            """
            let root: [String: Any] = ["renderContext": ["queryData": queryData]]
            let data = try JSONSerialization.data(withJSONObject: root)
            let html = "<script id=\"valve-ssr-data\" type=\"application/json\">" +
                String(data: data, encoding: .utf8)! + "</script>"
            return SteamWorkshopBrowseParser.parse(html, appID: "2868840", fallbackPage: fallbackPage)
        }

        let finalPage = try parsePage(currentPage: 2, totalPages: 2, fallbackPage: 1)
        precondition(finalPage.page == 2, "SSR current_page must override the requested fallback page")
        precondition(!finalPage.hasNextPage, "the final SSR page must not advertise a next page")

        let middlePage = try parsePage(currentPage: 2, totalPages: 3, fallbackPage: 1)
        precondition(middlePage.page == 2)
        precondition(middlePage.hasNextPage, "SSR pages before total_pages must advertise a next page")
    }

    private static func testWorkshopLocalizedDescriptionFallback() throws {
        let chineseBrowse = "中文简介"
        let localized = SteamWorkshopBrowseParser.localizedDescription(
            apiDescription: "English full description",
            browseDescription: chineseBrowse
        )
        precondition(localized == chineseBrowse, "Chinese browse summary did not override English-only API description")
        let chineseAPI = "完整中文简介"
        let preferredAPI = SteamWorkshopBrowseParser.localizedDescription(
            apiDescription: chineseAPI,
            browseDescription: chineseBrowse
        )
        precondition(preferredAPI == chineseAPI, "full Chinese API description was incorrectly replaced by browse summary")

        let chinesePage = SteamWorkshopBrowseParser.localizedDescription(
            apiDescription: "English full description",
            browseDescription: "English short summary",
            localizedPageDescription: "完整的中文页面简介"
        )
        precondition(chinesePage == "完整的中文页面简介", "Chinese full page description was not preferred")

        let fullEnglishPage = SteamWorkshopBrowseParser.localizedDescription(
            apiDescription: "English API description",
            browseDescription: "Short summary",
            localizedPageDescription: "Full English page description"
        )
        precondition(fullEnglishPage == "Full English page description", "full page description was replaced by a shorter summary")

        let pageHTML = """
        <div class="workshopItemDescription">
          <div class="bb_h2">简介</div>
          <div>第一段 &amp; 第二段</div>
          <div><b>完整内容</b><br>下一行</div>
        </div>
        """
        let extractedPage = SteamWorkshopBrowseParser.localizedPageDescription(from: pageHTML)
        precondition(extractedPage?.contains("简介") == true)
        precondition(extractedPage?.contains("第一段 & 第二段") == true)
        precondition(extractedPage?.contains("完整内容") == true)
        precondition(extractedPage?.contains("下一行") == true)
    }

    private static func testWorkshopRequiredItemsParser() throws {
        let html = """
        <div id="RequiredItems">
          <a href="https://steamcommunity.com/sharedfiles/filedetails/?id=3737335127">
            <div class="requiredItem">BaseLib</div>
          </a>
          <a href="/sharedfiles/filedetails/?id=3747602295&amp;l=schinese">
            <div class="requiredItem"><span>RitsuLib</span> &amp; Tools</div>
          </a>
          <a href="https://steamcommunity.com/sharedfiles/filedetails/?id=3747602295">
            <div class="requiredItem">Duplicate entry</div>
          </a>
        </div>
        <div id="OtherWorkshopItems">
          <a href="https://steamcommunity.com/sharedfiles/filedetails/?id=8888888888">
            <div class="requiredItem">Unrelated creator item</div>
          </a>
        </div>
        """

        let items = SteamWorkshopBrowseParser.requiredWorkshopItems(
            from: html,
            excludingPublishedFileID: "1111111111"
        )
        precondition(items?.count == 2, "only unique links inside RequiredItems should be returned")
        precondition(items?[0].publishedFileID == "3737335127", "first required Workshop ID was parsed incorrectly")
        precondition(items?[0].title == "BaseLib", "first required Workshop title was parsed incorrectly")
        precondition(items?[1].publishedFileID == "3747602295", "relative required Workshop URL was not resolved")
        precondition(items?[1].title == "RitsuLib & Tools", "HTML entities in required item titles were not decoded")

        let excludingSelf = SteamWorkshopBrowseParser.requiredWorkshopItems(
            from: html,
            excludingPublishedFileID: "3737335127"
        )
        precondition(excludingSelf?.count == 1, "the current Workshop item must not be listed as its own requirement")

        let noSection = SteamWorkshopBrowseParser.requiredWorkshopItems(
            from: "<div class=\"workshopItemDescription\">No requirements block</div>"
        )
        precondition(noSection == nil, "missing RequiredItems block must remain unknown, not mean no dependencies")

        let emptySection = SteamWorkshopBrowseParser.requiredWorkshopItems(
            from: "<div id=\"RequiredItems\"></div>"
        )
        precondition(emptySection?.isEmpty == true, "an explicit empty RequiredItems block should return an empty list")

        let mintySpire = """
        <div id="RequiredItems">
          <a class="requiredItemLink" href="https://steamcommunity.com/sharedfiles/filedetails/?id=3737335127">BaseLib</a>
        </div>
        """
        let mintyRequirements = SteamWorkshopBrowseParser.requiredWorkshopItems(
            from: mintySpire,
            excludingPublishedFileID: "3737336234"
        )
        precondition(mintyRequirements?.map(\.publishedFileID) == ["3737335127"])
        precondition(mintyRequirements?.first?.title == "BaseLib")

        let classContainer = """
        <div class="RequiredItems">
          <a href="/sharedfiles/filedetails/?id=4444444444" class="requiredItemLink"><span>Nested</span> Library</a>
        </div>
        """
        let classRequirements = SteamWorkshopBrowseParser.requiredWorkshopItems(from: classContainer)
        precondition(classRequirements?.first?.publishedFileID == "4444444444")
        precondition(classRequirements?.first?.title == "Nested Library")

        // Current Steam pages can use .requiredItemsContainer rather than #RequiredItems,
        // and the anchor itself need not carry a special class.
        let requiredItemsContainer = """
        <div class="requiredItemsContainer">
          <a href="https://steamcommunity.com/sharedfiles/filedetails/?id=3737335127">BaseLib</a>
        </div>
        """
        let containerRequirements = SteamWorkshopBrowseParser.requiredWorkshopItems(
            from: requiredItemsContainer,
            excludingPublishedFileID: "3737336234"
        )
        precondition(containerRequirements?.map(\.publishedFileID) == ["3737335127"])
        precondition(containerRequirements?.first?.title == "BaseLib")

        // The live Minty Spire 2 page uses /workshop/filedetails, not
        // /sharedfiles/filedetails, for its required BaseLib link.
        let mintyLiveMarkup = """
        <div class="requiredItemsContainer" id="RequiredItems">
          <a href="https://steamcommunity.com/workshop/filedetails/?id=3737335127" target="_blank">
            <div class="requiredItem">BaseLib</div>
          </a>
        </div>
        """
        let mintyLiveRequirements = SteamWorkshopBrowseParser.requiredWorkshopItems(
            from: mintyLiveMarkup,
            excludingPublishedFileID: "3737336234"
        )
        precondition(mintyLiveRequirements?.map(\.publishedFileID) == ["3737335127"])
        precondition(mintyLiveRequirements?.first?.title == "BaseLib")

        let baseLibPage = """
        <div class="workshopItemTitle ellipsis">BaseLib</div>
        <div class="workshopItemDescription">BaseLib</div>
        """
        precondition(SteamWorkshopBrowseParser.isRecognizableWorkshopItemPage(baseLibPage))
        precondition(
            SteamWorkshopBrowseParser.resolvedRequiredWorkshopItems(from: baseLibPage)?.isEmpty == true,
            "a recognized BaseLib page without RequiredItems should be an empty dependency list"
        )
        precondition(
            SteamWorkshopBrowseParser.resolvedRequiredWorkshopItems(from: "<html><body>Rate limited</body></html>") == nil,
            "unrecognized HTML must remain unknown"
        )
        let malformedRequiredItemsPage = """
        <div class="workshopItemTitle ellipsis">BaseLib</div>
        <div id="RequiredItems"><a class="requiredItemLink" href="/sharedfiles/filedetails/?id=4444444444">Broken
        """
        precondition(
            SteamWorkshopBrowseParser.resolvedRequiredWorkshopItems(from: malformedRequiredItemsPage) == nil,
            "a recognized page with an unreadable RequiredItems block must remain unknown, not empty"
        )
    }

    private static func testWorkshopDescriptionBBCodeFormatting() throws {
        let raw = """
        [hr]l/hr]
        [h2]Credits and Disclaimer[/h2]
        Slay the Spire 2 is developed by Mega Crit.
        ［h2］Support and Development / 支持与开发进度［/h2］
        Follow the roadmap on [url=https://www.patreon.com/c/PelleasWorks]Patreon[/url].
        [url=https://www.patreon.com/c/PelleasWorks][img]https://example.com/roadmap.jpg[/img][/url]
        """
        let plain = SteamWorkshopBrowseParser.plainTextDescription(raw)
        precondition(!plain.contains("[h2]") && !plain.contains("［h2］"), "BBCode heading tags must not leak into displayed text")
        precondition(!plain.contains("[url=") && !plain.contains("[img]"), "BBCode links and images must be converted to readable text")
        precondition(plain.contains("Credits and Disclaimer"))
        precondition(plain.contains("支持与开发进度"))
        precondition(plain.contains("Patreon"))
        precondition(plain.contains("https://example.com/roadmap.jpg"), "image URLs should remain discoverable as text")
        precondition(plain.contains("────────"), "horizontal rules should become readable separators")
        precondition(!plain.localizedCaseInsensitiveContains("l/hr]"), "malformed horizontal-rule closing fragments must not leak into displayed text")
    }

    private static func testWorkshopBrowseParserTags() throws {
        let queryData = """
        {"queries":[{"queryKey":["workshop_browse",2868840,"trend"],"state":{"data":{
          "current_page":1,"total_pages":1,"results":[
            {"publishedfileid":"3737335127","consumer_appid":2868840,"title":"Test Mod",
             "short_description":"A test","tags":[{"tag":"baselib","display_name":"BaseLib"},"utility"]}
          ]
        }}}]}
        """
        let context: [String: Any] = ["queryData": queryData]
        let root: [String: Any] = ["renderContext": context]
        let data = try JSONSerialization.data(withJSONObject: root)
        let html = #"<script id="valve-ssr-data" type="application/json">"# +
            String(data: data, encoding: .utf8)! + "</script>"
        let result = SteamWorkshopBrowseParser.parse(html, appID: "2868840", fallbackPage: 1)
        precondition(result.items.count == 1)
        precondition(result.items[0].tags == ["BaseLib", "utility"])
    }

    private static func testWorkshopPrerequisiteGraphExpansion() async throws {
        let graph: [String: [SteamWorkshopRequiredItem]?] = [
            "200": [],
            "300": [SteamWorkshopRequiredItem(publishedFileID: "200", title: "Leaf")],
            "400": [
                SteamWorkshopRequiredItem(publishedFileID: "100", title: "Cycle to root"),
                SteamWorkshopRequiredItem(publishedFileID: "200", title: "Duplicate leaf"),
            ],
        ]
        let expanded = try await WorkshopPrerequisiteGraphExpander.expand(
            rootPublishedFileID: "100",
            initialItems: [
                SteamWorkshopRequiredItem(publishedFileID: "300", title: "Branch"),
                SteamWorkshopRequiredItem(publishedFileID: "400", title: "Sibling"),
            ]
        ) { id, _ in
            graph[id] ?? nil
        }
        precondition(
            expanded.orderedItems.map(\.publishedFileID) == ["200", "300", "400"],
            "nested prerequisites must be post-ordered with duplicate and cycle IDs removed"
        )
        precondition(expanded.unresolvedItems.isEmpty)

        // A later root sibling may also be a prerequisite of an earlier sibling.
        // The final result must still place that dependency before its dependent.
        let crossLinked = try await WorkshopPrerequisiteGraphExpander.expand(
            rootPublishedFileID: "900",
            initialItems: [
                SteamWorkshopRequiredItem(publishedFileID: "901", title: "Dependent"),
                SteamWorkshopRequiredItem(publishedFileID: "902", title: "Shared prerequisite"),
            ]
        ) { id, _ in
            switch id {
            case "901":
                return [SteamWorkshopRequiredItem(publishedFileID: "902", title: "Shared prerequisite")]
            case "902":
                return []
            default:
                return nil
            }
        }
        precondition(
            crossLinked.orderedItems.map(\.publishedFileID) == ["902", "901"],
            "cross-linked siblings must retain dependency-first post-order"
        )

        let concurrentExpanded = try await WorkshopPrerequisiteGraphExpander.expand(
            rootPublishedFileID: "800",
            initialItems: [
                SteamWorkshopRequiredItem(publishedFileID: "801", title: "Slow sibling"),
                SteamWorkshopRequiredItem(publishedFileID: "802", title: "Fast sibling"),
                SteamWorkshopRequiredItem(publishedFileID: "803", title: "Last sibling"),
            ],
            maximumConcurrentRequests: 2
        ) { id, _ in
            try? await Task.sleep(nanoseconds: id == "801" ? 20_000_000 : 1_000_000)
            return []
        }
        precondition(
            concurrentExpanded.orderedItems.map(\.publishedFileID) == ["801", "802", "803"],
            "bounded concurrent metadata fetches must retain deterministic prerequisite order"
        )

        let unresolved = try await WorkshopPrerequisiteGraphExpander.expand(
            rootPublishedFileID: "500",
            initialItems: [SteamWorkshopRequiredItem(publishedFileID: "600", title: "Unknown branch")]
        ) { _, _ in nil }
        precondition(unresolved.orderedItems.map(\.publishedFileID) == ["600"])
        precondition(unresolved.unresolvedItems.map(\.publishedFileID) == ["600"])

        do {
            _ = try await WorkshopPrerequisiteGraphExpander.expand(
                rootPublishedFileID: "700",
                initialItems: [SteamWorkshopRequiredItem(publishedFileID: "701", title: "A")],
                maximumDepth: 1
            ) { id, _ in
                [SteamWorkshopRequiredItem(publishedFileID: String((Int(id) ?? 0) + 1), title: "Nested")]
            }
            preconditionFailure("graph depth limit was not enforced")
        } catch WorkshopPrerequisiteGraphError.depthLimit {
            // Expected: deeper dependencies are never silently omitted.
        }
    }

    private static func testWorkshopPrerequisiteGraphGlobalDeadline() async throws {
        let startedAt = ProcessInfo.processInfo.systemUptime
        let expansion = try await WorkshopPrerequisiteGraphExpander.expand(
            rootPublishedFileID: "610",
            initialItems: [
                SteamWorkshopRequiredItem(publishedFileID: "611", title: "Known direct prerequisite")
            ],
            maximumConcurrentRequests: 1,
            totalTimeoutInterval: 1.1
        ) { id, remainingBudget in
            if id == "611" {
                return [
                    SteamWorkshopRequiredItem(publishedFileID: "612", title: "Discovered nested prerequisite")
                ]
            }
            if id == "612" {
                try? await Task.sleep(
                    nanoseconds: UInt64(max(1, remainingBudget * 1_000_000_000))
                )
                return nil
            }
            return []
        }

        let elapsed = ProcessInfo.processInfo.systemUptime - startedAt
        precondition(expansion.deadlineReached, "the overall prerequisite deadline must be reported")
        precondition(
            expansion.orderedItems.map(\.publishedFileID) == ["612", "611"],
            "already-discovered nested dependencies must be preserved in dependency-first order"
        )
        precondition(
            expansion.unresolvedItems.map(\.publishedFileID) == ["612"],
            "the nested lookup that ran out of budget must remain unverified"
        )
        precondition(elapsed < 1.6, "the graph must stop near its single global deadline")
    }

    private static func testWorkshopBrowseSortParameters() throws {
        precondition(SteamWorkshopBrowseSort.searchRelevance.browseSort == "textsearch")
        precondition(SteamWorkshopBrowseSort.searchRelevance.days == "7")
        precondition(SteamWorkshopBrowseSort.topRated.browseSort == "toprated")
        precondition(SteamWorkshopBrowseSort.mostPopularToday.browseSort == "trend")
        precondition(SteamWorkshopBrowseSort.mostPopularToday.days == "1")
        precondition(SteamWorkshopBrowseSort.trending7Days.browseSort == "trend")
        precondition(SteamWorkshopBrowseSort.trending7Days.days == "7")
        precondition(SteamWorkshopBrowseSort.trending30Days.browseSort == "trend")
        precondition(SteamWorkshopBrowseSort.trending30Days.days == "30")
        precondition(SteamWorkshopBrowseSort.mostPopularYear.days == "365")
        precondition(SteamWorkshopBrowseSort.mostSubscribed.browseSort == "totaluniquesubscribers")
        precondition(SteamWorkshopBrowseSort.mostSubscribed.days == nil)
        precondition(SteamWorkshopBrowseSort.recentlyUpdated.browseSort == "lastupdated")
        precondition(SteamWorkshopBrowseSort.mostRecent.browseSort == "mostrecent")
        precondition(SteamWorkshopBrowseSort.allCases.count == 9)
    }

    private static func testWorkshopDescriptionHTMLFormatting() throws {
        let html = "<p>First &amp; second</p><p>Second line<br>continued</p><ul><li>One</li><li>Two</li></ul>"
        let text = SteamWorkshopBrowseParser.plainTextDescription(html)
        precondition(text.contains("First & second"))
        precondition(text.contains("Second line"))
        precondition(text.contains("continued"))
        precondition(text.contains("• One"))
        precondition(text.contains("• Two"))
        precondition(!text.contains("<p>"))
    }

    private static func testWorkshopOutputDirectoryName() throws {
        let name = WorkshopOutputDirectoryName.make(
            title: "STS2: Test/Mod? <Alpha>",
            publishedFileID: "3737335127"
        )
        precondition(name.contains("STS2- Test-Mod- -Alpha-"))
        precondition(name.hasSuffix("-3737335127"))
        precondition(!name.contains("/"))
        precondition(!name.contains(":"))
        precondition(WorkshopOutputDirectoryName.make(title: "///", publishedFileID: "1") == "Workshop-1")
    }

    private static func testManifestAccessDeniedMessage() throws {
        let error = SteamCMProtocolError.serviceMethodRejected(
            "ContentServerDirectory.GetManifestRequestCode#1",
            15,
            nil
        )
        let message = error.localizedDescription
        precondition(message.contains("Steam 拒绝了当前会话对该工坊 Manifest 的授权"))
        precondition(message.contains("AccessDenied"))
        precondition(message.contains("不是网络或解析错误"))
        precondition(message.contains("不会尝试未授权的 CDN 回退"))
        precondition(message.contains("拥有相应游戏权限的 Steam 账号重新尝试"))
        precondition(message.contains("应以 Steam 的授权结果为准"))
        precondition(error.blocksUnauthenticatedManifestFallback)
        precondition(error.isManifestAccessDenied, "exact manifest AccessDenied was not classified")
        precondition(
            !SteamCMProtocolError.serviceMethodRejected("SomeOtherMethod", 15, nil).isManifestAccessDenied,
            "unrelated service-method rejection was misclassified"
        )
        precondition(
            !SteamCMProtocolError.serviceMethodRejected(
                "ContentServerDirectory.GetManifestRequestCode#1", 2, nil
            ).isManifestAccessDenied,
            "non-AccessDenied manifest response was misclassified"
        )

        precondition(
            SteamCMProtocolError.anonymousLogonRejected(15, nil)
                .blocksUnauthenticatedManifestFallback
        )
        precondition(
            SteamCMProtocolError.manifestRequestCodeUnavailable
                .blocksUnauthenticatedManifestFallback
        )
        precondition(
            !SteamCMProtocolError.noCMServers.blocksUnauthenticatedManifestFallback
        )
        precondition(
            !SteamCMProtocolError.cmAttemptsFailed(["connection timeout"])
                .blocksUnauthenticatedManifestFallback
        )

        let otherError = SteamCMProtocolError.serviceMethodRejected(
            "SomeOtherMethod",
            15,
            nil
        )
        precondition(otherError.localizedDescription.contains("SomeOtherMethod"))
    }

    private static func testSteamCMPublishedFileDetailsParser() throws {
        let childA = SteamProtobufMessage.fieldVarint(1, 111)
            + SteamProtobufMessage.fieldVarint(2, 0)
            + SteamProtobufMessage.fieldVarint(3, 0)
        let childB = SteamProtobufMessage.fieldVarint(1, 222)
            + SteamProtobufMessage.fieldVarint(2, 1)
            + SteamProtobufMessage.fieldVarint(3, 0)
        let extraPreview = SteamProtobufMessage.fieldString(3, "https://images.example.invalid/extra.jpg")
        var parent = Data()
        parent.append(SteamProtobufMessage.fieldVarint(1, 1))
        parent.append(SteamProtobufMessage.fieldVarint(2, 999))
        parent.append(SteamProtobufMessage.fieldVarint(5, 2868840))
        parent.append(SteamProtobufMessage.fieldString(7, "mod.pck"))
        parent.append(SteamProtobufMessage.fieldVarint(8, 12345))
        parent.append(SteamProtobufMessage.fieldString(10, "https://download.example.invalid/mod.pck"))
        parent.append(SteamProtobufMessage.fieldString(11, "https://images.example.invalid/main.jpg"))
        parent.append(SteamProtobufMessage.fieldFixed64(14, 987654321))
        parent.append(SteamProtobufMessage.fieldString(16, "Parent Mod"))
        parent.append(SteamProtobufMessage.fieldString(17, "Full Steam description"))
        parent.append(SteamProtobufMessage.fieldString(18, "Short Steam description"))
        parent.append(SteamProtobufMessage.fieldVarint(20, 1700000000))
        parent.append(SteamProtobufMessage.fieldVarint(21, 0))
        parent.append(SteamProtobufMessage.fieldVarint(28, 0))
        parent.append(SteamProtobufMessage.fieldString(45, "http://images.example.invalid/insecure.jpg"))
        parent.append(SteamProtobufMessage.fieldBytes(51, extraPreview))
        parent.append(SteamProtobufMessage.fieldVarint(49, 2))
        parent.append(SteamProtobufMessage.fieldBytes(53, childA))
        parent.append(SteamProtobufMessage.fieldBytes(53, childB))
        let response = SteamProtobufMessage.fieldBytes(1, parent)

        let parsed = try SteamCMPublishedFileDetailsParser.parse(response)
        precondition(parsed.count == 1)
        precondition(parsed[0].publishedFileID == 999)
        precondition(parsed[0].result == 1)
        precondition(parsed[0].title == "Parent Mod")
        precondition(parsed[0].consumerAppID == 2868840)
        precondition(parsed[0].fileName == "mod.pck")
        precondition(parsed[0].fileSize == 12345)
        precondition(parsed[0].fileURL == URL(string: "https://download.example.invalid/mod.pck"))
        precondition(parsed[0].hcontentFile == 987654321)
        precondition(parsed[0].fileDescription == "Full Steam description")
        precondition(parsed[0].shortDescription == "Short Steam description")
        precondition(parsed[0].timeUpdated == 1_700_000_000)
        precondition(parsed[0].visibility == 0)
        precondition(parsed[0].banned == false)
        precondition(parsed[0].previewURLs == [
            URL(string: "https://images.example.invalid/main.jpg")!,
            URL(string: "https://images.example.invalid/extra.jpg")!
        ], "Steam CM should return validated primary/additional preview URLs only")
        precondition(parsed[0].declaredChildCount == 2)
        precondition(parsed[0].childPublishedFileIDs == [111, 222])

        var insecureParent = Data()
        insecureParent.append(SteamProtobufMessage.fieldVarint(2, 1_000))
        insecureParent.append(SteamProtobufMessage.fieldString(10, "http://download.example.invalid/mod.pck"))
        let insecureParsed = try SteamCMPublishedFileDetailsParser.parse(
            SteamProtobufMessage.fieldBytes(1, insecureParent)
        )
        precondition(insecureParsed.count == 1 && insecureParsed[0].fileURL == nil, "Steam CM parser accepted a plaintext HTTP file URL")

        let request = SteamCMMessageBuilder.publishedFileDetailsRequestBody(
            publishedFileIDs: [999],
            includeChildren: true
        )
        let requestFields = try SteamProtobufMessage.decode(request)
        precondition(SteamProtobufMessage.firstFixed64(1, in: requestFields) == 999)
        precondition(SteamProtobufMessage.firstVarint(4, in: requestFields) == 1)
        precondition(SteamProtobufMessage.firstVarint(8, in: requestFields) == 1)

        let fullDetailsRequest = SteamCMMessageBuilder.publishedFileDetailsRequestBody(
            publishedFileIDs: [999],
            includeChildren: true,
            shortDescriptionOnly: false
        )
        let fullDetailsFields = try SteamProtobufMessage.decode(fullDetailsRequest)
        precondition(SteamProtobufMessage.firstVarint(8, in: fullDetailsFields) == 0)

        let previewRequest = SteamCMMessageBuilder.publishedFileDetailsRequestBody(
            publishedFileIDs: [999],
            includeChildren: false,
            includeAdditionalPreviews: true
        )
        let previewRequestFields = try SteamProtobufMessage.decode(previewRequest)
        precondition(SteamProtobufMessage.firstVarint(3, in: previewRequestFields) == 1)
    }

    private static func testSteamCMRejectsMalformedInput() throws {
        do {
            _ = try SteamProtobufMessage.decode(Data([0x0A, 0x05, 0x41]))
            preconditionFailure("truncated protobuf field was not rejected")
        } catch SteamCMProtocolError.malformedProtobuf {
            // Expected.
        }

        do {
            _ = try SteamCMPacketCodec.decode(Data([0x01, 0x02, 0x03]))
            preconditionFailure("truncated Steam packet was not rejected")
        } catch SteamCMProtocolError.malformedPacket {
            // Expected.
        }

        do {
            _ = try SteamProtobufMessage.decode(Data([0x0B]))
            preconditionFailure("unsupported protobuf group wire type was not rejected")
        } catch SteamCMProtocolError.unsupportedProtobufWireType(3) {
            // Expected.
        }
    }

    private static func testCDNManifestCandidateURLs() throws {
        let server = SteamCDNServer(
            type: "CDN",
            sourceID: 1,
            cellID: 0,
            host: "cache.example.invalid",
            vHost: "cache.example.invalid",
            weightedLoad: 0.2,
            httpsSupport: "optional",
            allowedAppIDs: [123]
        )
        let urls = SteamContentDirectoryClient.manifestCandidateURLs(
            server: server,
            depotID: 456,
            manifestID: 789,
            requestCode: 999
        )
        precondition(urls.count == 1, "Manifest request codes must never be sent over HTTP")
        precondition(urls[0].absoluteString == "https://cache.example.invalid/depot/456/manifest/789/5/999")

        let publicFallbackURLs = SteamContentDirectoryClient.manifestCandidateURLs(
            server: server,
            depotID: 456,
            manifestID: 789,
            requestCode: nil
        )
        precondition(publicFallbackURLs.count == 2)
        precondition(publicFallbackURLs[0].absoluteString == "https://cache.example.invalid/depot/456/manifest/789/5")
        precondition(publicFallbackURLs[1].absoluteString == "http://cache.example.invalid/depot/456/manifest/789/5")

        let authenticatedManifestURLs = SteamContentDirectoryClient.manifestCandidateURLs(
            server: server,
            depotID: 456,
            manifestID: 789,
            requestCode: 999,
            authQuery: "token=temporary"
        )
        precondition(authenticatedManifestURLs.count == 1)
        precondition(authenticatedManifestURLs[0].scheme == "https")
        precondition(authenticatedManifestURLs[0].query == "token=temporary")

        let chunkID = String(repeating: "a", count: 40)
        let publicChunkURLs = SteamContentDirectoryClient.chunkCandidateURLs(
            server: server,
            depotID: 456,
            chunkIDHex: chunkID
        )
        precondition(publicChunkURLs.map(\.scheme) == ["https", "http"])
        let authenticatedChunkURLs = SteamContentDirectoryClient.chunkCandidateURLs(
            server: server,
            depotID: 456,
            chunkIDHex: chunkID,
            authQuery: "token=temporary"
        )
        precondition(authenticatedChunkURLs.count == 1)
        precondition(authenticatedChunkURLs[0].scheme == "https")
        precondition(authenticatedChunkURLs[0].query == "token=temporary")

        let appLimitedServer = SteamCDNServer(
            type: "CDN",
            host: "other.example.invalid",
            vHost: "other.example.invalid",
            httpsSupport: "mandatory",
            allowedAppIDs: [999]
        )
        precondition(!appLimitedServer.supports(appID: 123))
    }

    private static func testSteamCDNRedirectHandling() async throws {
        func assertRedirect(
            from sourceString: String,
            to destinationString: String,
            policy: SteamCDNRedirectPolicy,
            shouldFollow: Bool
        ) async throws {
            let sourceURL = URL(string: sourceString)!
            let destinationURL = URL(string: destinationString)!
            let redirectedPayload = Data("redirected".utf8)

            SteamCDNRedirectMockURLProtocol.configure { request in
                guard let url = request.url else {
                    return SteamCDNRedirectMockResponse(statusCode: 400, headers: [:], body: Data())
                }
                if url.absoluteString == sourceURL.absoluteString {
                    return SteamCDNRedirectMockResponse(
                        statusCode: 302,
                        headers: ["Location": destinationURL.absoluteString],
                        body: Data()
                    )
                }
                if url.absoluteString == destinationURL.absoluteString {
                    return SteamCDNRedirectMockResponse(
                        statusCode: 200,
                        headers: [:],
                        body: redirectedPayload
                    )
                }
                return SteamCDNRedirectMockResponse(statusCode: 404, headers: [:], body: Data())
            }

            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [SteamCDNRedirectMockURLProtocol.self]
            let session = URLSession(configuration: configuration)
            defer {
                session.invalidateAndCancel()
                SteamCDNRedirectMockURLProtocol.reset()
            }

            let (data, response) = try await SteamContentDirectoryClient.boundedResponse(
                for: URLRequest(url: sourceURL),
                using: session,
                maximumBytes: 1_024,
                tooLarge: { size in SteamContentDirectoryError.responseTooLarge(size) },
                redirectPolicy: policy
            )
            guard let http = response as? HTTPURLResponse else {
                throw SteamContentDirectoryError.invalidResponse
            }
            let destinationWasRequested = SteamCDNRedirectMockURLProtocol.recordedURLs()
                .contains(destinationURL.absoluteString)

            if shouldFollow {
                precondition(http.statusCode == 200, "permitted HTTPS redirect did not reach the destination")
                precondition(data == redirectedPayload, "redirected response body was not returned")
                precondition(destinationWasRequested, "permitted redirect target was never requested")
            } else {
                precondition(http.statusCode == 302, "rejected redirect should leave the original 302 response visible")
                precondition(!destinationWasRequested, "rejected redirect target was requested")
            }
        }

        // Public HTTPS requests may follow a cross-host HTTPS CDN redirect.
        try await assertRedirect(
            from: "https://cdn-a.example.invalid/depot/1/chunk/public",
            to: "https://cdn-b.example.invalid/depot/1/chunk/public",
            policy: .preventHTTPSDowngrade,
            shouldFollow: true
        )

        // An HTTPS request must never follow a redirect that downgrades to HTTP.
        try await assertRedirect(
            from: "https://cdn-a.example.invalid/depot/1/chunk/public",
            to: "http://cdn-b.example.invalid/depot/1/chunk/public",
            policy: .preventHTTPSDowngrade,
            shouldFollow: false
        )

        // Manifest request codes and CDN auth queries must remain on the original HTTPS origin.
        try await assertRedirect(
            from: "https://cdn-a.example.invalid/depot/1/manifest/2/5/123?token=fixture",
            to: "https://cdn-b.example.invalid/depot/1/manifest/2/5/123?token=fixture",
            policy: .sameOriginHTTPS,
            shouldFollow: false
        )

        try await assertRedirect(
            from: "https://cdn-a.example.invalid/depot/1/manifest/2/5/123?token=fixture",
            to: "https://cdn-a.example.invalid:443/depot/1/manifest/2/5/123?token=fixture",
            policy: .sameOriginHTTPS,
            shouldFollow: true
        )

        // URL userinfo is never accepted as a redirect destination, even on the same host.
        try await assertRedirect(
            from: "https://cdn-a.example.invalid/depot/1/manifest/2/5/123?token=fixture",
            to: "https://user:pass@cdn-a.example.invalid/depot/1/manifest/2/5/123?token=fixture",
            policy: .sameOriginHTTPS,
            shouldFollow: false
        )
    }

    private static func testTruncatedManifestIsRejected() throws {
        let container = Data([0xD0, 0x17, 0xF6, 0x71, 0x10, 0x00])
        do {
            _ = try SteamDepotManifestParser.parse(container)
            preconditionFailure("truncated section was not rejected")
        } catch is SteamDepotManifestError {
            // Expected.
        }
    }


    private static func testSupplyStationDescriptorFixtures() throws {
        let now = ISO8601DateFormatter().date(from: "2026-12-04T10:00:00Z")!
        let validUGCJSON = #"""
        {
          "mode": "UGC",
          "appId": 2868840,
          "publishedFileId": "1234567890",
          "title": "Synthetic UGC fixture",
          "fileName": "fixture.pck",
          "fileSizeBytes": 100,
          "contentVersion": "fixture-v1",
          "versionId": "manifest:123",
          "directUrl": null,
          "manifestId": "123",
          "depotId": 456,
          "requestCode": "789",
          "endpoints": [
            { "origin": "https://cdn.example.invalid", "query": null }
          ],
          "depotKeyBase64": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
          "expiresAt": "2026-12-04T12:00:00Z"
        }
        """#.data(using: .utf8)!

        let validDIRECTJSON = #"""
        {
          "mode": "DIRECT",
          "appId": 2868840,
          "publishedFileId": "1234567890",
          "title": "Synthetic direct fixture",
          "fileName": "fixture.zip",
          "contentVersion": "fixture-v2",
          "versionId": "direct:fixture-v2",
          "directUrl": "https://files.example.invalid/fixture.zip",
          "expiresAt": "2026-12-04T12:00:00Z"
        }
        """#.data(using: .utf8)!

        let decoder = JSONDecoder()
        let ugc = try decoder.decode(SupplyStationDescriptor.self, from: validUGCJSON)
        let validatedUGC = try ugc.validated(
            for: 2868840,
            publishedFileID: "1234567890",
            now: now
        )
        precondition(validatedUGC.mode == .ugc)
        precondition(ugc.versionID == "manifest:123", "Supply Station versionId was not decoded")
        precondition(validatedUGC.manifestID == 123)
        precondition(validatedUGC.depotID == 456)
        precondition(validatedUGC.requestCode == 789)
        precondition(validatedUGC.depotKey?.count == 32)
        precondition(validatedUGC.endpoints.first?.origin == "https://cdn.example.invalid")
        precondition(validatedUGC.endpoints.first?.query == "", "null descriptor CDN query was not normalized to empty")

        // A malformed/insecure endpoint must be skipped when a later HTTPS endpoint is usable.
        let mixedEndpointJSON = String(data: validUGCJSON, encoding: .utf8)!
            .replacingOccurrences(
                of: "\"endpoints\": [\n            { \"origin\": \"https://cdn.example.invalid\", \"query\": null }\n          ],",
                with: "\"endpoints\": [\n            { \"origin\": \"http://insecure.example.invalid\", \"query\": null },\n            { \"origin\": \"https://cdn.example.invalid\", \"query\": null }\n          ],"
            )
        let mixedEndpointDescriptor = try decoder.decode(
            SupplyStationDescriptor.self,
            from: Data(mixedEndpointJSON.utf8)
        )
        let validatedMixedEndpointDescriptor = try mixedEndpointDescriptor.validated(
            for: 2868840,
            publishedFileID: "1234567890",
            now: now
        )
        precondition(validatedMixedEndpointDescriptor.endpoints.count == 1)
        precondition(validatedMixedEndpointDescriptor.endpoints.first?.origin == "https://cdn.example.invalid")

        let insecureEndpointJSON = String(data: validUGCJSON, encoding: .utf8)!
            .replacingOccurrences(
                of: "https://cdn.example.invalid",
                with: "http://cdn.example.invalid"
            )
        let insecureEndpointDescriptor = try decoder.decode(
            SupplyStationDescriptor.self,
            from: Data(insecureEndpointJSON.utf8)
        )
        do {
            _ = try insecureEndpointDescriptor.validated(
                for: 2868840,
                publishedFileID: "1234567890",
                now: now
            )
            preconditionFailure("insecure descriptor endpoint was accepted")
        } catch let error as SupplyStationDescriptorError {
            guard case .invalidEndpointDetails(index: 0, reason: "origin_scheme_not_https") = error else {
                preconditionFailure("descriptor endpoint failure did not report the safe HTTPS validation reason")
            }
        }


        let direct = try decoder.decode(SupplyStationDescriptor.self, from: validDIRECTJSON)
        let validatedDIRECT = try direct.validated(
            for: 2868840,
            publishedFileID: "1234567890",
            now: now
        )
        precondition(direct.versionID == "direct:fixture-v2", "DIRECT descriptor versionId was not decoded")
        precondition(validatedDIRECT.mode == .direct)
        precondition(validatedDIRECT.directURL?.scheme == "https")
        precondition(validatedDIRECT.endpoints.isEmpty)

        func expectError(
            _ expected: SupplyStationDescriptorError,
            _ operation: () throws -> Void
        ) throws {
            do {
                try operation()
                preconditionFailure("Expected Supply Station validation failure: \(expected)")
            } catch let error as SupplyStationDescriptorError {
                precondition(error == expected)
            }
        }

        try expectError(.identityMismatch) {
            _ = try ugc.validated(for: 570, publishedFileID: "1234567890", now: now)
        }
        try expectError(.descriptorExpiredOrInvalid) {
            _ = try ugc.validated(
                for: 2868840,
                publishedFileID: "1234567890",
                now: ISO8601DateFormatter().date(from: "2026-12-04T13:00:00Z")!
            )
        }
        try expectError(.invalidUGCDescriptor) {
            let invalidKeyJSON = String(data: validUGCJSON, encoding: .utf8)!
                .replacingOccurrences(
                    of: "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
                    with: "ZmFrZQ=="
                )
            let invalidKey = try decoder.decode(
                SupplyStationDescriptor.self,
                from: Data(invalidKeyJSON.utf8)
            )
            _ = try invalidKey.validated(
                for: 2868840,
                publishedFileID: "1234567890",
                now: now
            )
        }
        try expectError(.invalidEndpoint) {
            _ = try SupplyStationEndpoint(
                origin: "http://cdn.example.invalid",
                query: "ticket=fake"
            ).validated()
        }
        try expectError(.invalidEndpoint) {
            _ = try SupplyStationEndpoint(
                origin: "https://cdn.example.invalid/private/path",
                query: "ticket=fake"
            ).validated()
        }
        try expectError(.invalidDirectURL) {
            let insecureJSON = String(data: validDIRECTJSON, encoding: .utf8)!
                .replacingOccurrences(
                    of: "https://files.example.invalid",
                    with: "http://files.example.invalid"
                )
            let insecure = try decoder.decode(
                SupplyStationDescriptor.self,
                from: Data(insecureJSON.utf8)
            )
            _ = try insecure.validated(
                for: 2868840,
                publishedFileID: "1234567890",
                now: now
            )
        }

        let endpoint = try validatedUGC.endpoints[0]
        let validToken = try SupplyStationToken(
            origin: "https://CDN.example.invalid",
            query: "ticket=fake&expiration_time=1796385600"
        ).validated(for: endpoint, now: now)
        precondition(validToken.origin == endpoint.origin)

        try expectError(.tokenOriginMismatch) {
            _ = try SupplyStationToken(
                origin: "https://other.example.invalid",
                query: "ticket=fake&expiration_time=1796385600"
            ).validated(for: endpoint, now: now)
        }
        try expectError(.tokenExpired) {
            _ = try SupplyStationToken(
                origin: endpoint.origin,
                query: "ticket=fake&expiration_time=1"
            ).validated(for: endpoint, now: now)
        }
    }


    private static func testDirectDownloadRedirectPolicy() throws {
        let policy = DownloadRedirectPolicy.sameOriginHTTPS
        let source = URL(string: "https://cdn.example.invalid/depot/file?ticket=fake")!
        let sameOrigin = URL(string: "https://CDN.example.invalid:443/depot/redirected")!
        let crossOrigin = URL(string: "https://other.example.invalid/depot/file")!
        let downgrade = URL(string: "http://cdn.example.invalid/depot/file")!
        let credentialedRedirect = URL(string: "https://user:pass@other.example.invalid/depot/file")!
        let alternatePort = URL(string: "https://cdn.example.invalid:8443/depot/file")!

        precondition(policy.acceptsInitialURL(source))
        precondition(policy.allowsRedirect(from: source, to: sameOrigin))
        precondition(!policy.allowsRedirect(from: source, to: crossOrigin))
        precondition(!policy.allowsRedirect(from: source, to: downgrade))
        precondition(!policy.allowsRedirect(from: source, to: alternatePort))
        precondition(!policy.acceptsInitialURL(downgrade))

        let steamPolicy = DownloadRedirectPolicy.httpsOnly
        precondition(steamPolicy.acceptsInitialURL(source))
        precondition(steamPolicy.allowsRedirect(from: source, to: crossOrigin), "Steam HTTPS CDN redirects must remain available")
        precondition(!steamPolicy.allowsRedirect(from: source, to: downgrade), "Steam redirects must not downgrade to HTTP")
        precondition(!steamPolicy.allowsRedirect(from: source, to: credentialedRedirect), "HTTPS redirects must not carry URL userinfo")
        precondition(!steamPolicy.acceptsInitialURL(downgrade), "Steam direct URLs must start on HTTPS")
        precondition(!steamPolicy.acceptsInitialURL(credentialedRedirect), "Steam direct URLs must not contain URL userinfo")

        precondition(DownloadRedirectPolicy.allowAny.allowsRedirect(from: source, to: crossOrigin))
        precondition(SteamWorkshopClient.validatedDownloadURL("https://cdn.example.invalid/mod.pck") != nil)
        precondition(SteamWorkshopClient.validatedDownloadURL("http://cdn.example.invalid/mod.pck") == nil)
        precondition(SteamWorkshopClient.validatedDownloadURL("ftp://cdn.example.invalid/mod.pck") == nil)
        precondition(SteamWorkshopClient.validatedDownloadURL("https://user:pass@cdn.example.invalid/mod.pck") == nil)
    }


    private static func testSupplyStationAPIRequestURLs() throws {
        let descriptorURL = try SupplyStationAPIClient.descriptorURL(
            appID: 2868840,
            publishedFileID: "1234567890",
            gameBranch: "public-beta",
            selectedManifestID: 987654321
        )
        let descriptor = URLComponents(url: descriptorURL, resolvingAgainstBaseURL: false)!
        let descriptorItems = Dictionary(
            uniqueKeysWithValues: (descriptor.queryItems ?? []).map { ($0.name, $0.value ?? "") }
        )
        precondition(descriptor.scheme == "https")
        precondition(descriptor.host == "workshop.apricityx.top")
        precondition(descriptor.path == "/api/downloads/browser/descriptor")
        precondition(descriptorItems["appId"] == "2868840")
        precondition(descriptorItems["publishedFileId"] == "1234567890")
        precondition(descriptorItems["refresh"] == "true")
        precondition(descriptorItems["gameBranch"] == "public-beta")
        precondition(descriptorItems["versionId"] == "manifest:987654321")

        let defaultURL = try SupplyStationAPIClient.descriptorURL(
            appID: 2868840,
            publishedFileID: "1234567890",
            gameBranch: "supply-station-default",
            selectedManifestID: nil
        )
        let defaultComponents = URLComponents(url: defaultURL, resolvingAgainstBaseURL: false)!
        let defaultNames = Set((defaultComponents.queryItems ?? []).map(\.name))
        precondition(!defaultNames.contains("gameBranch"))
        precondition(!defaultNames.contains("versionId"))

        let tokenURL = try SupplyStationAPIClient.cdnTokenURL(
            endpointOrigin: "https://CDN.example.invalid",
            refresh: true
        )
        let tokenComponents = URLComponents(url: tokenURL, resolvingAgainstBaseURL: false)!
        let tokenItems = Dictionary(
            uniqueKeysWithValues: (tokenComponents.queryItems ?? []).map { ($0.name, $0.value ?? "") }
        )
        precondition(tokenComponents.path == "/api/downloads/browser/cdn/token")
        precondition(tokenItems["host"] == "cdn.example.invalid")
        precondition(tokenItems["refresh"] == "true")

        do {
            _ = try SupplyStationAPIClient.descriptorURL(
                appID: 2868840,
                publishedFileID: "abc",
                gameBranch: nil,
                selectedManifestID: nil
            )
            preconditionFailure("non-decimal PublishedFileID was accepted")
        } catch SupplyStationAPIError.invalidRequest {
            // Expected.
        }
    }

    private static func testSupplyStationTokenIntegerExpiry() throws {
        let endpoint = try SupplyStationEndpoint(
            origin: "https://cdn.example.invalid",
            query: "ticket=fake"
        ).validated()
        let now = Date(timeIntervalSince1970: 1_796_385_000)

        do {
            _ = try SupplyStationToken(
                origin: endpoint.origin,
                query: "ticket=fake&expiration_time=1796385600.5"
            ).validated(for: endpoint, now: now)
            preconditionFailure("fractional expiration_time was accepted")
        } catch SupplyStationDescriptorError.invalidToken {
            // Expected.
        }

        do {
            _ = try SupplyStationToken(
                origin: endpoint.origin,
                query: "ticket=fake&expiration_time=9223372036854775808"
            ).validated(for: endpoint, now: now)
            preconditionFailure("out-of-range expiration_time was accepted")
        } catch SupplyStationDescriptorError.invalidToken {
            // Expected.
        }

        let valid = try SupplyStationToken(
            origin: endpoint.origin,
            query: "ticket=fake&expiration_time=1796385600"
        ).validated(for: endpoint, now: now)
        precondition(valid.expiresAt.timeIntervalSince1970 == 1_796_385_600)
    }


    private static func testSupplyStationDownloadSessionPaths() throws {
        let manifestPath = try SupplyStationDownloadSession.manifestPath(
            depotID: 1234,
            manifestID: 987654321,
            requestCode: 123456789
        )
        precondition(manifestPath == "/depot/1234/manifest/987654321/5/123456789")

        let chunkPath = try SupplyStationDownloadSession.chunkPath(
            depotID: 1234,
            chunkIDHex: "abcdef0123456789abcdef0123456789abcdef01"
        )
        precondition(chunkPath == "/depot/1234/chunk/ABCDEF0123456789ABCDEF0123456789ABCDEF01")
        do {
            _ = try SupplyStationDownloadSession.chunkPath(
                depotID: 0,
                chunkIDHex: "abcdef0123456789abcdef0123456789abcdef01"
            )
            preconditionFailure("zero depot ID accepted")
        } catch SupplyStationDownloadError.invalidResourceIdentity {
            // Expected.
        }
        do {
            _ = try SupplyStationDownloadSession.chunkPath(
                depotID: 1234,
                chunkIDHex: "../../etc/passwd"
            )
            preconditionFailure("unsafe chunk path accepted")
        } catch SupplyStationDownloadError.invalidResourceIdentity {
            // Expected.
        }
    }

    private static func testSupplyStationDescriptorRefreshIdentity() throws {
        let json = #"""
        {
          "mode": "UGC",
          "appId": 2868840,
          "publishedFileId": "1234567890",
          "title": "Synthetic UGC fixture",
          "fileName": "fixture.pck",
          "contentVersion": "fixture-v1",
          "manifestId": "123",
          "depotId": 456,
          "requestCode": "789",
          "endpoints": [
            { "origin": "https://cdn.example.invalid", "query": "ticket=fake" }
          ],
          "depotKeyBase64": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
          "expiresAt": "2026-12-04T12:00:00Z"
        }
        """#.data(using: .utf8)!
        let decoder = JSONDecoder()
        let original = try decoder.decode(SupplyStationDescriptor.self, from: json)
        let changedVersion = try decoder.decode(
            SupplyStationDescriptor.self,
            from: Data(String(data: json, encoding: .utf8)!
                .replacingOccurrences(of: "fixture-v1", with: "fixture-v2").utf8)
        )
        let changedKey = try decoder.decode(
            SupplyStationDescriptor.self,
            from: Data(String(data: json, encoding: .utf8)!
                .replacingOccurrences(of: "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=", with: "AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=").utf8)
        )
        precondition(SupplyStationDownloadSession.hasSameContentIdentity(original, changedVersion) == false)
        precondition(SupplyStationDownloadSession.hasSameContentIdentity(original, changedKey) == false)
        precondition(SupplyStationDownloadSession.hasSameContentIdentity(original, original))
    }


    private static func testSupplyStationTokenCacheExpiry() throws {
        let endpoint = try SupplyStationEndpoint(
            origin: "https://cdn.example.invalid",
            query: "ticket=descriptor"
        ).validated()
        let now = Date(timeIntervalSince1970: 1_796_385_000)
        let reusable = try SupplyStationToken(
            origin: endpoint.origin,
            query: "ticket=cache&expiration_time=1796385600"
        ).validated(for: endpoint, now: now)
        let expired = ValidatedSupplyStationToken(
            origin: endpoint.origin,
            query: "ticket=old&expiration_time=1796384000",
            expiresAt: Date(timeIntervalSince1970: 1_796_384_000)
        )
        precondition(
            SupplyStationDownloadSession.query(
                using: reusable,
                fallback: endpoint.query,
                now: now,
                safetyWindow: 5
            ) == reusable.query
        )
        precondition(
            SupplyStationDownloadSession.query(
                using: expired,
                fallback: endpoint.query,
                now: now,
                safetyWindow: 5
            ) == endpoint.query
        )
        precondition(
            SupplyStationDownloadSession.query(
                using: nil,
                fallback: endpoint.query,
                now: now,
                safetyWindow: 5
            ) == endpoint.query
        )
    }


    private static func testSupplyStationUGCSessionRefreshesCDNToken() async throws {
        let manifestBytes = Data("synthetic-manifest-payload".utf8)
        let chunkBytes = Data("synthetic-chunk-payload".utf8)
        let requestLock = NSLock()
        var capturedRequests: [URLRequest] = []

        SupplyStationMockURLProtocol.lock.lock()
        SupplyStationMockURLProtocol.responder = { request in
            requestLock.lock()
            capturedRequests.append(request)
            requestLock.unlock()

            guard let url = request.url else {
                return (400, Data())
            }
            let queryItems = URLComponents(
                url: url,
                resolvingAgainstBaseURL: false
            )?.queryItems ?? []
            let ticket = queryItems.first(where: { $0.name == "ticket" })?.value

            if url.host == "workshop.apricityx.top",
               url.path == "/api/downloads/browser/cdn/token" {
                let host = queryItems.first(where: { $0.name == "host" })?.value
                let refresh = queryItems.first(where: { $0.name == "refresh" })?.value
                guard host == "cdn.example.invalid", refresh == "true" else {
                    return (400, Data())
                }
                return (
                    200,
                    Data(
                        #"{"origin":"https://cdn.example.invalid","query":"ticket=fresh&expiration_time=4102444800"}"#.utf8
                    )
                )
            }

            guard url.host == "cdn.example.invalid", url.scheme == "https" else {
                return (404, Data())
            }
            if url.path == "/depot/456/manifest/123/5/789" {
                return ticket == "fresh" ? (200, manifestBytes) : (403, Data("denied".utf8))
            }
            if url.path == "/depot/456/chunk/ABCDEF0123456789ABCDEF0123456789ABCDEF01" {
                return ticket == "fresh" ? (200, chunkBytes) : (403, Data("denied".utf8))
            }
            return (404, Data())
        }
        SupplyStationMockURLProtocol.lock.unlock()
        defer {
            SupplyStationMockURLProtocol.lock.lock()
            SupplyStationMockURLProtocol.responder = nil
            SupplyStationMockURLProtocol.lock.unlock()
        }

        let descriptorJSON = #"""
        {
          "mode": "UGC",
          "appId": 2868840,
          "publishedFileId": "1234567890",
          "title": "Synthetic UGC fixture",
          "fileName": "fixture.zip",
          "fileSizeBytes": 25,
          "contentVersion": "fixture-v1",
          "manifestId": "123",
          "depotId": 456,
          "requestCode": "789",
          "endpoints": [
            {
              "origin": "https://cdn.example.invalid",
              "query": "ticket=expired&expiration_time=1"
            }
          ],
          "depotKeyBase64": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
          "expiresAt": "2100-01-01T00:00:00Z"
        }
        """#
        let descriptor = try JSONDecoder().decode(
            SupplyStationDescriptor.self,
            from: Data(descriptorJSON.utf8)
        )
        let validated = try descriptor.validated(
            for: 2868840,
            publishedFileID: "1234567890"
        )

        let apiConfiguration = URLSessionConfiguration.ephemeral
        apiConfiguration.protocolClasses = [SupplyStationMockURLProtocol.self]
        let apiSession = URLSession(configuration: apiConfiguration)
        let cdnConfiguration = URLSessionConfiguration.ephemeral
        cdnConfiguration.protocolClasses = [SupplyStationMockURLProtocol.self]
        let apiClient = SupplyStationAPIClient(session: apiSession)
        let selection = SupplyStationDownloadSelection(
            appID: 2868840,
            publishedFileID: "1234567890",
            gameBranch: nil,
            selectedManifestID: 123
        )
        let session = try SupplyStationDownloadSession(
            descriptor: validated,
            selection: selection,
            apiClient: apiClient,
            cdnSessionConfiguration: cdnConfiguration
        )

        let manifest = try await session.fetchManifest()
        let chunk = try await session.fetchChunk(
            chunkIDHex: "abcdef0123456789abcdef0123456789abcdef01"
        )
        precondition(manifest == manifestBytes, "manifest response was not returned after CDN token refresh")
        precondition(chunk == chunkBytes, "chunk response did not reuse the refreshed CDN token")

        requestLock.lock()
        let requests = capturedRequests
        requestLock.unlock()
        let tokenRequests = requests.filter {
            $0.url?.host == "workshop.apricityx.top"
                && $0.url?.path == "/api/downloads/browser/cdn/token"
        }
        let cdnRequests = requests.filter { $0.url?.host == "cdn.example.invalid" }
        let manifestRequests = cdnRequests.filter {
            $0.url?.path == "/depot/456/manifest/123/5/789"
        }
        let chunkRequests = cdnRequests.filter {
            $0.url?.path == "/depot/456/chunk/ABCDEF0123456789ABCDEF0123456789ABCDEF01"
        }
        precondition(tokenRequests.count == 1, "a rejected CDN query should trigger exactly one token refresh")
        precondition(manifestRequests.count == 2, "manifest should retry once with the refreshed CDN token")
        precondition(chunkRequests.count == 1, "the refreshed token should be reused for the chunk")
        precondition(
            URLComponents(url: manifestRequests[0].url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "ticket" })?.value == "expired"
        )
        precondition(
            URLComponents(url: manifestRequests[1].url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "ticket" })?.value == "fresh"
        )
        precondition(
            URLComponents(url: chunkRequests[0].url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "ticket" })?.value == "fresh"
        )
        precondition(
            tokenRequests[0].url.flatMap {
                URLComponents(url: $0, resolvingAgainstBaseURL: false)
            }?.queryItems?.contains(where: { $0.name == "refresh" && $0.value == "true" }) == true
        )
        precondition(
            requests.allSatisfy {
                $0.value(forHTTPHeaderField: "Authorization") == nil
                    && $0.value(forHTTPHeaderField: "Cookie") == nil
            },
            "anonymous Supply Station UGC requests must not attach Steam authorization headers"
        )
        precondition(cdnRequests.allSatisfy { $0.url?.scheme == "https" })
        apiSession.invalidateAndCancel()
    }

    @MainActor
    private static func testSupplyStationUGCHandlerEndToEndWithMockHTTP() async throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("SupplyStation-UGC-E2E-\(UUID().uuidString)", isDirectory: true)
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        let support = root.appendingPathComponent("ApplicationSupport", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }

        let payload = Data("hello".utf8)
        let manifestFixture = makeSyntheticSupplyStationManifest(content: payload)
        let descriptor = makeSyntheticSupplyStationUGCDescriptor(
            endpointQuery: "ticket=expired&expiration_time=1",
            fileSize: payload.count
        )
        let capturedRequests = SupplyStationCapturedRequests()

        SupplyStationMockURLProtocol.lock.lock()
        SupplyStationMockURLProtocol.responder = { request in
            capturedRequests.append(request)
            guard let url = request.url else { return (400, Data()) }
            let queryItems = URLComponents(
                url: url,
                resolvingAgainstBaseURL: false
            )?.queryItems ?? []
            let ticket = queryItems.first(where: { $0.name == "ticket" })?.value

            if url.path == "/api/downloads/browser/descriptor" {
                return (200, descriptor)
            }
            if url.path == "/api/downloads/browser/cdn/token" {
                let host = queryItems.first(where: { $0.name == "host" })?.value
                let refresh = queryItems.first(where: { $0.name == "refresh" })?.value
                guard host == "cdn.example.invalid", refresh == "true" else {
                    return (400, Data())
                }
                return (
                    200,
                    Data(
                        #"{"origin":"https://cdn.example.invalid","query":"ticket=fresh&expiration_time=4102444800"}"#.utf8
                    )
                )
            }
            if url.host == "cdn.example.invalid",
               url.path == "/depot/456/manifest/123/5/789" {
                return ticket == "fresh" ? (200, manifestFixture.archive) : (403, Data("denied".utf8))
            }
            if url.host == "cdn.example.invalid",
               url.path == "/depot/456/chunk/\(manifestFixture.chunkIDHex)" {
                return ticket == "fresh" ? (200, payload) : (403, Data("denied".utf8))
            }
            return (404, Data())
        }
        SupplyStationMockURLProtocol.lock.unlock()
        defer {
            SupplyStationMockURLProtocol.lock.lock()
            SupplyStationMockURLProtocol.responder = nil
            SupplyStationMockURLProtocol.lock.unlock()
        }

        let apiConfiguration = URLSessionConfiguration.ephemeral
        apiConfiguration.protocolClasses = [SupplyStationMockURLProtocol.self]
        let apiSession = URLSession(configuration: apiConfiguration)
        defer { apiSession.invalidateAndCancel() }

        let cdnConfiguration = URLSessionConfiguration.ephemeral
        cdnConfiguration.protocolClasses = [SupplyStationMockURLProtocol.self]

        let testFileManager = SupplyStationTestFileManager(documentsURL: documents)
        let apiClient = SupplyStationAPIClient(session: apiSession)
        let historyStore = DownloadHistoryStore(
            fileManager: fileManager,
            directoryURL: support,
            maximumEntries: 10
        )
        let handler = SupplyStationDownloadTaskHandler(
            apiClient: apiClient,
            historyStore: historyStore,
            fileManager: testFileManager,
            cdnSessionConfiguration: cdnConfiguration
        )
        let record = DownloadTaskRecord(
            id: UUID(),
            queueOrder: 1,
            source: .supplyStation,
            sourceItemID: "1234567890",
            title: "Synthetic UGC Mod",
            appID: "2868840",
            publishedFileID: "1234567890",
            method: .other,
            createdAt: Date(),
            updatedAt: Date(),
            status: .queued,
            attempt: 1,
            errorMessage: nil
        )

        var phases: [WorkshopDownloadPhase] = []
        let result = try await handler.execute(record) { progress in
            phases.append(progress.phase)
        }
        precondition(result.method == .steamPipe, "UGC descriptor did not select SteamPipe file assembly")
        precondition(result.fileURLs.count == 1, "UGC manifest did not produce exactly one file")
        let savedURL = result.fileURLs[0]
        precondition(savedURL.lastPathComponent == "hello.txt", "manifest filename was not preserved")
        let savedPayload = try Data(contentsOf: savedURL)
        precondition(savedPayload == payload, "assembled file differs from the downloaded chunk")
        precondition(savedURL.path.contains("/Documents/Downloads/"), "UGC file escaped Documents/Downloads")
        precondition(
            phases.contains(.resolvingItemDetails)
                && phases.contains(.resolvingWorkshopDepot)
                && phases.contains(.downloadingChunks)
                && phases.contains(.assemblingFiles)
                && phases.contains(.completed),
            "UGC handler did not emit all expected progress phases"
        )

        let entries = try historyStore.load()
        precondition(entries.count == 1, "successful UGC transfer was not recorded in history")
        precondition(entries[0].source == .supplyStation, "UGC history lost source provenance")
        precondition(entries[0].sourceItemID == "1234567890", "UGC history lost item identity")
        precondition(entries[0].method == .steamPipe, "UGC history method is incorrect")
        precondition(entries[0].totalBytes == Int64(payload.count), "UGC history byte count is incorrect")
        precondition(entries[0].relativePaths.count == 1, "UGC history should contain one file")
        precondition(
            DownloadHistoryStore.existingFileURL(
                for: entries[0].relativePaths[0],
                documentsDirectory: documents,
                fileManager: fileManager
            ) == savedURL,
            "UGC history path did not resolve to the assembled file"
        )

        let requests = capturedRequests.snapshot()
        let tokenRequests = requests.filter {
            $0.url?.host == "workshop.apricityx.top"
                && $0.url?.path == "/api/downloads/browser/cdn/token"
        }
        let manifestRequests = requests.filter {
            $0.url?.host == "cdn.example.invalid"
                && $0.url?.path == "/depot/456/manifest/123/5/789"
        }
        let chunkRequests = requests.filter {
            $0.url?.host == "cdn.example.invalid"
                && $0.url?.path == "/depot/456/chunk/\(manifestFixture.chunkIDHex)"
        }
        precondition(tokenRequests.count == 1, "manifest authorization should refresh exactly one CDN token")
        precondition(manifestRequests.count == 2, "manifest should retry once after CDN token refresh")
        precondition(chunkRequests.count == 1, "the assembled file should fetch its single chunk once")
        precondition(
            requests.allSatisfy {
                $0.value(forHTTPHeaderField: "Authorization") == nil
                    && $0.value(forHTTPHeaderField: "Cookie") == nil
            },
            "Supply Station UGC requests must not attach Steam authorization headers"
        )
        precondition(
            requests.filter { $0.url?.host == "cdn.example.invalid" }.allSatisfy { $0.url?.scheme == "https" },
            "UGC CDN requests must use HTTPS"
        )
    }

    @MainActor
    private static func testSupplyStationUGCRejectsContentChangeDuringRefresh() async throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("SupplyStation-UGC-ContentChange-\(UUID().uuidString)", isDirectory: true)
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        let support = root.appendingPathComponent("ApplicationSupport", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }

        let descriptorV1 = makeSyntheticSupplyStationUGCDescriptor(
            endpointQuery: "ticket=expired&expiration_time=1",
            fileSize: 5
        )
        let descriptorV2Text = String(data: descriptorV1, encoding: .utf8)!
            .replacingOccurrences(of: "synthetic-ugc-v1", with: "synthetic-ugc-v2")
        let descriptorV2 = Data(descriptorV2Text.utf8)
        let capturedRequests = SupplyStationCapturedRequests()

        SupplyStationMockURLProtocol.lock.lock()
        SupplyStationMockURLProtocol.responder = { request in
            capturedRequests.append(request)
            guard let url = request.url else { return (400, Data()) }
            let queryItems = URLComponents(
                url: url,
                resolvingAgainstBaseURL: false
            )?.queryItems ?? []

            if url.path == "/api/downloads/browser/descriptor" {
                let pinnedVersion = queryItems.first(where: { $0.name == "versionId" })?.value
                return pinnedVersion == "manifest:123" ? (200, descriptorV2) : (200, descriptorV1)
            }
            if url.path == "/api/downloads/browser/cdn/token" {
                let host = queryItems.first(where: { $0.name == "host" })?.value
                let refresh = queryItems.first(where: { $0.name == "refresh" })?.value
                guard host == "cdn.example.invalid", refresh == "true" else {
                    return (400, Data())
                }
                return (
                    200,
                    Data(
                        #"{"origin":"https://cdn.example.invalid","query":"ticket=fresh&expiration_time=4102444800"}"#.utf8
                    )
                )
            }
            if url.host == "cdn.example.invalid",
               url.path == "/depot/456/manifest/123/5/789" {
                return (403, Data("authorization rejected".utf8))
            }
            if url.host == "cdn.example.invalid",
               url.path.hasPrefix("/depot/456/chunk/") {
                return (500, Data("changed content must not reach chunk download".utf8))
            }
            return (404, Data())
        }
        SupplyStationMockURLProtocol.lock.unlock()
        defer {
            SupplyStationMockURLProtocol.lock.lock()
            SupplyStationMockURLProtocol.responder = nil
            SupplyStationMockURLProtocol.lock.unlock()
        }

        let apiConfiguration = URLSessionConfiguration.ephemeral
        apiConfiguration.protocolClasses = [SupplyStationMockURLProtocol.self]
        let apiSession = URLSession(configuration: apiConfiguration)
        defer { apiSession.invalidateAndCancel() }
        let cdnConfiguration = URLSessionConfiguration.ephemeral
        cdnConfiguration.protocolClasses = [SupplyStationMockURLProtocol.self]

        let testFileManager = SupplyStationTestFileManager(documentsURL: documents)
        let historyStore = DownloadHistoryStore(
            fileManager: fileManager,
            directoryURL: support,
            maximumEntries: 10
        )
        let handler = SupplyStationDownloadTaskHandler(
            apiClient: SupplyStationAPIClient(session: apiSession),
            historyStore: historyStore,
            fileManager: testFileManager,
            cdnSessionConfiguration: cdnConfiguration
        )
        let record = DownloadTaskRecord(
            id: UUID(),
            queueOrder: 1,
            source: .supplyStation,
            sourceItemID: "1234567890",
            title: "Synthetic Changed UGC Mod",
            appID: "2868840",
            publishedFileID: "1234567890",
            method: .other,
            createdAt: Date(),
            updatedAt: Date(),
            status: .queued,
            attempt: 1,
            errorMessage: nil
        )

        do {
            _ = try await handler.execute(record) { _ in }
            preconditionFailure("UGC handler accepted a changed content version during refresh")
        } catch let error as SupplyStationDownloadError {
            precondition(error == .contentChanged, "content refresh returned the wrong error")
        }

        let requests = capturedRequests.snapshot()
        let descriptorRequests = requests.filter { $0.url?.path == "/api/downloads/browser/descriptor" }
        let manifestRequests = requests.filter {
            $0.url?.host == "cdn.example.invalid"
                && $0.url?.path == "/depot/456/manifest/123/5/789"
        }
        let tokenRequests = requests.filter { $0.url?.path == "/api/downloads/browser/cdn/token" }
        let chunkRequests = requests.filter {
            $0.url?.host == "cdn.example.invalid" && $0.url?.path.hasPrefix("/depot/456/chunk/") == true
        }
        precondition(descriptorRequests.count == 2, "failed manifest authorization should trigger one pinned descriptor refresh")
        precondition(
            URLComponents(url: descriptorRequests[0].url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "versionId" })?.value == nil,
            "initial descriptor request unexpectedly pinned a prior manifest"
        )
        precondition(
            URLComponents(url: descriptorRequests[1].url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "versionId" })?.value == "manifest:123",
            "descriptor refresh did not pin the originally selected manifest"
        )
        precondition(tokenRequests.count == 1, "manifest authorization should refresh exactly one CDN token")
        precondition(manifestRequests.count == 2, "manifest should retry once before descriptor refresh")
        precondition(chunkRequests.isEmpty, "chunks from a changed descriptor must never be requested")

        let downloadsDirectory = documents.appendingPathComponent("Downloads", isDirectory: true)
        let remainingEntries = (try? fileManager.contentsOfDirectory(atPath: downloadsDirectory.path)) ?? []
        precondition(remainingEntries.isEmpty, "content-version mismatch left a partial output directory")
        let historyEntries = try historyStore.load()
        precondition(historyEntries.isEmpty, "content-version mismatch must not create success history")
    }

    @MainActor
    private static func testSupplyStationUGCHandlerCancelsInFlightChunkRequest() async throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("SupplyStation-UGC-Cancel-\(UUID().uuidString)", isDirectory: true)
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        let support = root.appendingPathComponent("ApplicationSupport", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }

        let payload = Data("hello".utf8)
        let manifestFixture = makeSyntheticSupplyStationManifest(content: payload)
        let descriptor = makeSyntheticSupplyStationUGCDescriptor(
            endpointQuery: "ticket=authorized&expiration_time=4102444800",
            fileSize: payload.count
        )
        let chunkPath = "/depot/456/chunk/\(manifestFixture.chunkIDHex)"
        let capturedRequests = SupplyStationCapturedRequests()

        SupplyStationMockURLProtocol.lock.lock()
        SupplyStationMockURLProtocol.delayedPaths = [chunkPath]
        SupplyStationMockURLProtocol.stopObservedPaths = []
        SupplyStationMockURLProtocol.responder = { request in
            capturedRequests.append(request)
            guard let url = request.url else { return (400, Data()) }
            if url.path == "/api/downloads/browser/descriptor" {
                return (200, descriptor)
            }
            if url.host == "cdn.example.invalid",
               url.path == "/depot/456/manifest/123/5/789" {
                return (200, manifestFixture.archive)
            }
            if url.host == "cdn.example.invalid", url.path == chunkPath {
                return (200, payload)
            }
            return (404, Data())
        }
        SupplyStationMockURLProtocol.lock.unlock()
        defer {
            SupplyStationMockURLProtocol.lock.lock()
            SupplyStationMockURLProtocol.responder = nil
            SupplyStationMockURLProtocol.delayedPaths = []
            SupplyStationMockURLProtocol.stopObservedPaths = []
            SupplyStationMockURLProtocol.lock.unlock()
        }

        let apiConfiguration = URLSessionConfiguration.ephemeral
        apiConfiguration.protocolClasses = [SupplyStationMockURLProtocol.self]
        let apiSession = URLSession(configuration: apiConfiguration)
        defer { apiSession.invalidateAndCancel() }
        let cdnConfiguration = URLSessionConfiguration.ephemeral
        cdnConfiguration.protocolClasses = [SupplyStationMockURLProtocol.self]

        let testFileManager = SupplyStationTestFileManager(documentsURL: documents)
        let historyStore = DownloadHistoryStore(
            fileManager: fileManager,
            directoryURL: support,
            maximumEntries: 10
        )
        let handler = SupplyStationDownloadTaskHandler(
            apiClient: SupplyStationAPIClient(session: apiSession),
            historyStore: historyStore,
            fileManager: testFileManager,
            cdnSessionConfiguration: cdnConfiguration
        )
        let record = DownloadTaskRecord(
            id: UUID(),
            queueOrder: 1,
            source: .supplyStation,
            sourceItemID: "1234567890",
            title: "Synthetic Cancelled UGC Mod",
            appID: "2868840",
            publishedFileID: "1234567890",
            method: .other,
            createdAt: Date(),
            updatedAt: Date(),
            status: .queued,
            attempt: 1,
            errorMessage: nil
        )

        let task = Task {
            try await handler.execute(record) { _ in }
        }

        var chunkRequestObserved = false
        for _ in 0..<300 {
            if capturedRequests.snapshot().contains(where: {
                $0.url?.host == "cdn.example.invalid" && $0.url?.path == chunkPath
            }) {
                chunkRequestObserved = true
                break
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        precondition(chunkRequestObserved, "the chunk request never entered the delayed in-flight state")
        task.cancel()

        do {
            _ = try await task.value
            preconditionFailure("cancelled UGC handler unexpectedly completed")
        } catch {
            precondition(task.isCancelled, "UGC handler failed without task cancellation")
        }

        var stopObserved = false
        for _ in 0..<100 {
            SupplyStationMockURLProtocol.lock.lock()
            stopObserved = SupplyStationMockURLProtocol.stopObservedPaths.contains(chunkPath)
            SupplyStationMockURLProtocol.lock.unlock()
            if stopObserved { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        precondition(stopObserved, "task cancellation did not stop the in-flight CDN URLProtocol request")

        let downloadsDirectory = documents.appendingPathComponent("Downloads", isDirectory: true)
        let remainingEntries = (try? fileManager.contentsOfDirectory(atPath: downloadsDirectory.path)) ?? []
        precondition(remainingEntries.isEmpty, "cancelled UGC transfer left a partial output directory")
        let historyEntries = try historyStore.load()
        precondition(historyEntries.isEmpty, "cancelled UGC transfer must not create success history")
    }

    @MainActor
    private static func testSupplyStationUGCHandlerCleansUpFailedChunkTransfer() async throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("SupplyStation-UGC-Failure-\(UUID().uuidString)", isDirectory: true)
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        let support = root.appendingPathComponent("ApplicationSupport", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }

        let payload = Data("hello".utf8)
        let manifestFixture = makeSyntheticSupplyStationManifest(content: payload)
        let descriptor = makeSyntheticSupplyStationUGCDescriptor(
            endpointQuery: "ticket=authorized&expiration_time=4102444800",
            fileSize: payload.count
        )

        SupplyStationMockURLProtocol.lock.lock()
        SupplyStationMockURLProtocol.responder = { request in
            guard let url = request.url else { return (400, Data()) }
            if url.path == "/api/downloads/browser/descriptor" {
                return (200, descriptor)
            }
            if url.host == "cdn.example.invalid",
               url.path == "/depot/456/manifest/123/5/789" {
                return (200, manifestFixture.archive)
            }
            if url.host == "cdn.example.invalid",
               url.path == "/depot/456/chunk/\(manifestFixture.chunkIDHex)" {
                return (404, Data("chunk missing".utf8))
            }
            return (404, Data())
        }
        SupplyStationMockURLProtocol.lock.unlock()
        defer {
            SupplyStationMockURLProtocol.lock.lock()
            SupplyStationMockURLProtocol.responder = nil
            SupplyStationMockURLProtocol.lock.unlock()
        }

        let apiConfiguration = URLSessionConfiguration.ephemeral
        apiConfiguration.protocolClasses = [SupplyStationMockURLProtocol.self]
        let apiSession = URLSession(configuration: apiConfiguration)
        defer { apiSession.invalidateAndCancel() }
        let cdnConfiguration = URLSessionConfiguration.ephemeral
        cdnConfiguration.protocolClasses = [SupplyStationMockURLProtocol.self]

        let testFileManager = SupplyStationTestFileManager(documentsURL: documents)
        let historyStore = DownloadHistoryStore(
            fileManager: fileManager,
            directoryURL: support,
            maximumEntries: 10
        )
        let handler = SupplyStationDownloadTaskHandler(
            apiClient: SupplyStationAPIClient(session: apiSession),
            historyStore: historyStore,
            fileManager: testFileManager,
            cdnSessionConfiguration: cdnConfiguration
        )
        let record = DownloadTaskRecord(
            id: UUID(),
            queueOrder: 1,
            source: .supplyStation,
            sourceItemID: "1234567890",
            title: "Synthetic Failed UGC Mod",
            appID: "2868840",
            publishedFileID: "1234567890",
            method: .other,
            createdAt: Date(),
            updatedAt: Date(),
            status: .queued,
            attempt: 1,
            errorMessage: nil
        )

        do {
            _ = try await handler.execute(record) { _ in }
            preconditionFailure("UGC handler accepted a failed chunk response")
        } catch {
            precondition(
                (error as? SupplyStationDownloadError) == .httpStatus(404)
                    || error.localizedDescription.contains("404"),
                "UGC chunk failure returned an unexpected error: \(error.localizedDescription)"
            )
        }

        let downloadsDirectory = documents.appendingPathComponent("Downloads", isDirectory: true)
        let remainingEntries = (try? fileManager.contentsOfDirectory(atPath: downloadsDirectory.path)) ?? []
        precondition(remainingEntries.isEmpty, "failed UGC transfer left a partial output directory")
        let failedHistoryEntries = try historyStore.load()
        precondition(failedHistoryEntries.isEmpty, "failed UGC transfer must not create a success history entry")
    }

    @MainActor
    private static func testSupplyStationHandlerRejectsInvalidTasksBeforeNetwork() async throws {
        let handler = SupplyStationDownloadTaskHandler()

        func makeRecord(
            source: WorkshopSourceKind = .supplyStation,
            sourceItemID: String = "1234567890",
            appID: String? = "2868840",
            publishedFileID: String? = "1234567890"
        ) -> DownloadTaskRecord {
            DownloadTaskRecord(
                id: UUID(),
                queueOrder: 1,
                source: source,
                sourceItemID: sourceItemID,
                title: "Supply Station handler validation",
                appID: appID,
                publishedFileID: publishedFileID,
                method: .other,
                createdAt: Date(),
                updatedAt: Date(),
                status: .queued,
                attempt: 1,
                errorMessage: nil
            )
        }

        let invalidRecords = [
            makeRecord(source: .steamAnonymous),
            makeRecord(sourceItemID: "different-item"),
            makeRecord(appID: nil),
            makeRecord(appID: "not-an-app-id"),
            makeRecord(appID: "0"),
            makeRecord(publishedFileID: nil),
            makeRecord(publishedFileID: "not-a-published-file-id"),
            makeRecord(publishedFileID: "0")
        ]

        for record in invalidRecords {
            var reportedProgress = false
            do {
                _ = try await handler.execute(record) { _ in
                    reportedProgress = true
                }
                preconditionFailure("invalid Supply Station task was accepted")
            } catch DownloadTaskExecutionError.invalidTask {
                // Invalid identity must be rejected before descriptor lookup or progress.
            }
            precondition(!reportedProgress, "invalid Supply Station task reached the network path")
        }
    }

    @MainActor
    private static func testSupplyStationDirectHandlerEndToEndWithMockHTTP() async throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("SupplyStation-DIRECT-E2E-\(UUID().uuidString)", isDirectory: true)
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        let support = root.appendingPathComponent("ApplicationSupport", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }

        let payload = Data("mock-supply-station-zip".utf8)
        let descriptor = """
        {
          "mode": "DIRECT",
          "appId": 2868840,
          "publishedFileId": "1234567890",
          "title": "Mock Supply Station Mod",
          "fileName": "mock-mod.zip",
          "fileSizeBytes": \(payload.count),
          "contentVersion": "mock-v1",
          "directUrl": "https://workshop.apricityx.top/mock/direct-file",
          "expiresAt": "2035-12-04T12:00:00Z"
        }
        """.data(using: .utf8)!

        SupplyStationMockURLProtocol.lock.lock()
        SupplyStationMockURLProtocol.responder = { request in
            guard let url = request.url else { return (400, Data()) }
            if url.path == "/api/downloads/browser/descriptor" {
                return (200, descriptor)
            }
            if url.path == "/mock/direct-file" {
                return (200, payload)
            }
            return (404, Data())
        }
        SupplyStationMockURLProtocol.lock.unlock()
        defer {
            SupplyStationMockURLProtocol.lock.lock()
            SupplyStationMockURLProtocol.responder = nil
            SupplyStationMockURLProtocol.lock.unlock()
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SupplyStationMockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let testFileManager = SupplyStationTestFileManager(documentsURL: documents)
        let apiClient = SupplyStationAPIClient(session: session)
        let downloadManager = DownloadManager(session: session, fileManager: testFileManager)
        let historyStore = DownloadHistoryStore(
            fileManager: fileManager,
            directoryURL: support,
            maximumEntries: 10
        )
        let handler = SupplyStationDownloadTaskHandler(
            apiClient: apiClient,
            downloadManager: downloadManager,
            historyStore: historyStore,
            fileManager: testFileManager
        )
        let record = DownloadTaskRecord(
            id: UUID(),
            queueOrder: 1,
            source: .supplyStation,
            sourceItemID: "1234567890",
            title: "Queue title",
            appID: "2868840",
            publishedFileID: "1234567890",
            method: .other,
            createdAt: Date(),
            updatedAt: Date(),
            status: .queued,
            attempt: 1,
            errorMessage: nil
        )

        var phases: [WorkshopDownloadPhase] = []
        let result = try await handler.execute(record) { progress in
            phases.append(progress.phase)
        }

        precondition(result.method == .directFile, "DIRECT descriptor did not select direct-file history method")
        precondition(result.fileURLs.count == 1, "DIRECT handler did not return exactly one file")
        let savedURL = result.fileURLs[0]
        precondition(savedURL.lastPathComponent == "mock-mod.zip", "descriptor filename was not used")
        let savedData = try Data(contentsOf: savedURL)
        precondition(savedData == payload, "saved file bytes differ from the mocked transfer")
        precondition(savedURL.path.contains("/Documents/Downloads/"), "file was not saved below Documents/Downloads")
        precondition(phases.contains(.resolvingItemDetails) && phases.contains(.downloadingDirectFile) && phases.contains(.completed),
                     "expected handler progress phases were not emitted")

        let entries = try historyStore.load()
        precondition(entries.count == 1, "successful DIRECT transfer was not recorded in history")
        precondition(entries[0].source == .supplyStation, "history source provenance was not preserved")
        precondition(entries[0].sourceItemID == "1234567890", "history item identity was not preserved")
        precondition(entries[0].method == .directFile, "history method does not match DIRECT transfer")
        precondition(entries[0].totalBytes == Int64(payload.count), "history byte total does not match saved payload")
        precondition(entries[0].relativePaths.count == 1, "history should contain one relative file path")
        precondition(DownloadHistoryStore.existingFileURL(
            for: entries[0].relativePaths[0],
            documentsDirectory: documents
        ) == savedURL, "history path did not resolve to the downloaded file")
    }

    @MainActor
    private static func testSupplyStationDirectHandlerCleansUpFailedHTTPTransfer() async throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("SupplyStation-DIRECT-Failure-\(UUID().uuidString)", isDirectory: true)
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        let support = root.appendingPathComponent("ApplicationSupport", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }

        let descriptor = """
        {
          "mode": "DIRECT",
          "appId": 2868840,
          "publishedFileId": "1234567890",
          "title": "Mock Failed Mod",
          "fileName": "failed-mod.zip",
          "fileSizeBytes": 24,
          "contentVersion": "mock-failure-v1",
          "directUrl": "https://workshop.apricityx.top/mock/failing-file",
          "expiresAt": "2035-12-04T12:00:00Z"
        }
        """.data(using: .utf8)!

        SupplyStationMockURLProtocol.lock.lock()
        SupplyStationMockURLProtocol.responder = { request in
            guard let url = request.url else { return (400, Data()) }
            if url.path == "/api/downloads/browser/descriptor" {
                return (200, descriptor)
            }
            if url.path == "/mock/failing-file" {
                return (404, Data("not found".utf8))
            }
            return (404, Data())
        }
        SupplyStationMockURLProtocol.lock.unlock()
        defer {
            SupplyStationMockURLProtocol.lock.lock()
            SupplyStationMockURLProtocol.responder = nil
            SupplyStationMockURLProtocol.lock.unlock()
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SupplyStationMockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let testFileManager = SupplyStationTestFileManager(documentsURL: documents)
        let apiClient = SupplyStationAPIClient(session: session)
        let downloadManager = DownloadManager(session: session, fileManager: testFileManager)
        let historyStore = DownloadHistoryStore(
            fileManager: fileManager,
            directoryURL: support,
            maximumEntries: 10
        )
        let handler = SupplyStationDownloadTaskHandler(
            apiClient: apiClient,
            downloadManager: downloadManager,
            historyStore: historyStore,
            fileManager: testFileManager
        )
        let record = DownloadTaskRecord(
            id: UUID(),
            queueOrder: 1,
            source: .supplyStation,
            sourceItemID: "1234567890",
            title: "Queue title",
            appID: "2868840",
            publishedFileID: "1234567890",
            method: .other,
            createdAt: Date(),
            updatedAt: Date(),
            status: .queued,
            attempt: 1,
            errorMessage: nil
        )

        do {
            _ = try await handler.execute(record) { _ in }
            preconditionFailure("HTTP 404 DIRECT transfer was incorrectly accepted")
        } catch {
            // A failed transfer must not create a successful history entry or leave output files.
        }

        let entries = try historyStore.load()
        precondition(entries.isEmpty, "failed DIRECT transfer was incorrectly recorded in history")
        let downloads = documents.appendingPathComponent("Downloads", isDirectory: true)
        let remaining = (try? fileManager.contentsOfDirectory(atPath: downloads.path)) ?? []
        precondition(remaining.isEmpty, "failed DIRECT transfer left an output or staging directory")
    }

    private static func testSupplyStationAutomaticTaskMode() throws {
        let validAutomaticRecord = DownloadTaskRecord(
            id: UUID(),
            queueOrder: 1,
            source: .supplyStation,
            sourceItemID: "1234567890",
            title: "Synthetic Supply Station task",
            appID: "2868840",
            publishedFileID: "1234567890",
            method: .other,
            createdAt: Date(),
            updatedAt: Date(),
            status: .queued,
            attempt: 1,
            errorMessage: nil
        )
        let identity = try SupplyStationDownloadTaskHandler.validatedIdentity(for: validAutomaticRecord)
        precondition(identity.appID == 2868840)
        precondition(identity.publishedFileID == "1234567890")

        let wrongSource = DownloadTaskRecord(
            id: UUID(),
            queueOrder: 1,
            source: .steamAnonymous,
            sourceItemID: "1234567890",
            title: "Wrong source",
            appID: "2868840",
            publishedFileID: "1234567890",
            method: .other,
            createdAt: Date(),
            updatedAt: Date(),
            status: .queued,
            attempt: 1,
            errorMessage: nil
        )
        do {
            _ = try SupplyStationDownloadTaskHandler.validatedIdentity(for: wrongSource)
            preconditionFailure("non-Supply Station task accepted")
        } catch DownloadTaskExecutionError.invalidTask {
            // Expected.
        }
    }



    private static func testSupplyStationCatalogRequestURLs() throws {
        let url = try SupplyStationAPIClient.catalogURL(
            appID: 2868840,
            page: 2,
            pageSize: 30,
            sort: .popular,
            days: 7,
            query: "baselib"
        )
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        let values = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        precondition(components.scheme == "https")
        precondition(components.host == "workshop.apricityx.top")
        precondition(components.path == "/api/workshop/mods")
        precondition(values["appId"] == "2868840")
        precondition(values["page"] == "2")
        precondition(values["pageSize"] == "30")
        precondition(values["sort"] == "popular")
        precondition(values["days"] == "7")
        precondition(values["query"] == "baselib")

        let itemURL = try SupplyStationAPIClient.catalogItemURL(
            appID: 2868840,
            publishedFileID: "1234567890"
        )
        let itemComponents = URLComponents(url: itemURL, resolvingAgainstBaseURL: false)!
        let itemValues = Dictionary(uniqueKeysWithValues: (itemComponents.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        precondition(itemComponents.path == "/api/workshop/item")
        precondition(itemValues["appId"] == "2868840")
        precondition(itemValues["publishedFileId"] == "1234567890")

        do {
            _ = try SupplyStationAPIClient.catalogURL(
                appID: 2868840, page: 0, pageSize: 30, sort: .popular
            )
            preconditionFailure("zero catalog page was accepted")
        } catch SupplyStationAPIError.invalidRequest {
            // Expected.
        }
        do {
            _ = try SupplyStationAPIClient.catalogURL(
                appID: 2868840, page: 1, pageSize: 101, sort: .popular
            )
            preconditionFailure("oversized catalog page was accepted")
        } catch SupplyStationAPIError.invalidRequest {
            // Expected.
        }
    }

    private static func testSteamWorkshopPreviewURLBatchParser() throws {
        let fixture = #"""
        {
          "response": {
            "publishedfiledetails": [
              {
                "publishedfileid": "1234567890",
                "result": 1,
                "visibility": 0,
                "banned": 0,
                "preview_url": "https://images.example.invalid/preview-a.jpg"
              },
              {
                "publishedfileid": "1234567891",
                "result": 1,
                "visibility": 0,
                "banned": 0,
                "preview_url": "https://images.example.invalid/preview-b.jpg"
              },
              {
                "publishedfileid": "1234567892",
                "result": 1,
                "visibility": 1,
                "banned": 0,
                "preview_url": "https://images.example.invalid/private.jpg"
              },
              {
                "publishedfileid": "1234567893",
                "result": 1,
                "visibility": 0,
                "banned": 1,
                "preview_url": "https://images.example.invalid/banned.jpg"
              },
              {
                "publishedfileid": "1234567894",
                "result": 1,
                "visibility": 3,
                "banned": 0,
                "preview_url": "https://images.example.invalid/unlisted.jpg"
              },
              {
                "publishedfileid": "1234567895",
                "result": 1,
                "visibility": 0,
                "banned": 0,
                "preview_url": "http://images.example.invalid/insecure.jpg"
              }
            ]
          }
        }
        """#.data(using: .utf8)!

        let previews = try SteamWorkshopClient.parsePreviewURLs(
            fixture,
            expectedIDs: ["1234567890", "1234567891", "1234567892", "1234567893", "1234567894", "1234567895"]
        )
        precondition(previews.count == 3)
        precondition(previews["1234567890"]?.absoluteString == "https://images.example.invalid/preview-a.jpg")
        precondition(previews["1234567891"]?.absoluteString == "https://images.example.invalid/preview-b.jpg")
        precondition(previews["1234567894"]?.absoluteString == "https://images.example.invalid/unlisted.jpg")
        precondition(previews["1234567892"] == nil)
        precondition(previews["1234567893"] == nil)
        precondition(previews["1234567895"] == nil)
    }

    private static func testSteamWorkshopPreviewFallbackMerge() throws {
        let apiPreview = URL(string: "https://images.example.invalid/api.jpg")!
        let cmPreview = URL(string: "https://images.example.invalid/cm.jpg")!
        let unexpectedPreview = URL(string: "https://images.example.invalid/unrequested.jpg")!

        let merged = SteamWorkshopClient.mergePreviewURLs(
            primary: ["100": apiPreview],
            fallback: [
                "100": cmPreview,
                "101": cmPreview,
                "999": unexpectedPreview
            ],
            requestedIDs: ["100", "101"]
        )

        precondition(merged.count == 2, "fallback merging must include every requested item with an available preview")
        precondition(merged["100"] == apiPreview, "a fallback must not replace a higher-priority API preview")
        precondition(merged["101"] == cmPreview, "a partial API response must be filled from Steam CM")
        precondition(merged["999"] == nil, "unexpected fallback IDs must be ignored")
    }

    private static func testSupplyStationCatalogPageParsing() throws {
        let fixture = #"""
        {
          "page": 1,
          "pageSize": 30,
          "total": 2,
          "totalPages": 1,
          "items": [
            {
              "appId": 2868840,
              "publishedFileId": "1234567890",
              "title": "Synthetic public mod",
              "description": "[b]fixture[/b]",
              "creatorSteamId": "76561198000000000",
              "previewUrl": "https://images.example.invalid/preview.jpg",
              "imageUrls": ["https://images.example.invalid/a.jpg", "http://images.example.invalid/b.jpg"],
              "workshopUrl": "https://steamcommunity.com/sharedfiles/filedetails/?id=1234567890",
              "createdAt": "2026-12-01T09:00:00Z",
              "updatedAt": "2026-12-04T09:00:00Z",
              "lifetimeSubscriptions": 84,
              "subscriptions": 42,
              "views": 900,
              "tags": ["Mod", "Character"]
            },
            {
              "appId": 999,
              "publishedFileId": "1234567891",
              "title": "Wrong app item"
            },
            {
              "appId": 2868840,
              "publishedFileId": "../unsafe",
              "title": "Invalid item"
            }
          ]
        }
        """#.data(using: .utf8)!

        let page = try SupplyStationCatalogPage.parse(fixture, expectedAppID: 2868840)
        precondition(page.page == 1)
        precondition(page.pageSize == 30)
        precondition(page.totalCount == 2)
        precondition(page.totalPages == 1)
        precondition(!page.hasNextPage)
        precondition(page.items.count == 1)

        let item = page.items[0]
        precondition(item.appID == 2868840)
        precondition(item.publishedFileID == "1234567890")
        precondition(item.title == "Synthetic public mod")
        precondition(item.description == "[b]fixture[/b]")
        precondition(item.creatorSteamID == "76561198000000000")
        precondition(item.previewURL?.scheme == "https")
        precondition(item.imageURLs.count == 1, "insecure HTTP image candidates must be discarded")
        precondition(item.imageURLs.allSatisfy { $0.scheme == "https" })
        precondition(item.previewURLs.count == 2, "preview candidates must include the primary preview and HTTPS alternatives")
        precondition(item.displayPreviewURL == item.previewURLs[0])
        var itemWithSteamFallback = item
        itemWithSteamFallback.steamPreviewURL = URL(string: "https://steam.example.invalid/fallback.jpg")
        precondition(itemWithSteamFallback.previewURLs.count == 3, "Steam preview fallback must be tried after provider candidates")
        let refreshedAfterCatalogReload = SupplyStationCatalogItem.preservingSteamPreviewURLs(
            in: page.items,
            from: [itemWithSteamFallback]
        )
        precondition(
            refreshedAfterCatalogReload[0].steamPreviewURL == itemWithSteamFallback.steamPreviewURL,
            "a catalog refresh must preserve the previously resolved Steam fallback for the same PublishedFileID"
        )
        precondition(
            SupplyStationCatalogItem.steamPreviewFallbackIDs(for: refreshedAfterCatalogReload).isEmpty,
            "an item with a cached Steam preview must not trigger another fallback lookup"
        )
        precondition(item.workshopURL?.host == "steamcommunity.com")
        precondition(item.updatedAt == "2026-12-04T09:00:00Z")
        precondition(item.lifetimeSubscriptions == 84)
        precondition(item.subscriptions == 42)
        precondition(item.views == 900)
        precondition(item.tags == ["Mod", "Character"])

        let nextPageFixture = #"""
        {"page":1,"pageSize":30,"total":61,"totalPages":3,"items":[]}
        """#.data(using: .utf8)!
        let nextPage = try SupplyStationCatalogPage.parse(nextPageFixture, expectedAppID: 2868840)
        precondition(nextPage.hasNextPage)

        do {
            _ = try SupplyStationCatalogPage.parse(Data(#"{"results":[]}"#.utf8))
            preconditionFailure("unknown catalog envelope was accepted")
        } catch SupplyStationAPIError.invalidResponse {
            // Expected.
        }
    }

    private static func runLiveSupplyStationCatalogProbe() async {
        let client = SupplyStationAPIClient()

        // Probe the catalog endpoint independently. This result must not gate the
        // item-detail or descriptor probes below.
        do {
            let page = try await client.fetchCatalog(
                appID: 2868840,
                page: 1,
                pageSize: 30,
                sort: .popular
            )
            print(
                "LIVE SUPPLY STATION catalog: endpoint=/api/workshop/mods, appID=2868840, sort=popular, page=1, items=\(page.items.count), hasNextPage=\(page.hasNextPage), totalCount=\(page.totalCount.map(String.init) ?? "missing")."
            )
        } catch {
            print("LIVE SUPPLY STATION catalog probe failed: \(error.localizedDescription)")
        }

        // Use a previously verified public item so detail health is not dependent
        // on the catalog response being available in this run.
        do {
            let detail = try await client.fetchCatalogItem(
                appID: 2868840,
                publishedFileID: "3851660845"
            )
            print(
                "LIVE SUPPLY STATION item detail: endpoint=/api/workshop/item, publishedFileID=3851660845, identityMatched=\(detail.appID == 2868840 && detail.publishedFileID == "3851660845"), descriptionCharacters=\(detail.description.count), previewPresent=\(detail.previewURL != nil), imageCount=\(detail.imageURLs.count), fileSizePresent=\(detail.fileSizeBytes != nil)."
            )
        } catch {
            print("LIVE SUPPLY STATION item detail probe failed for 3851660845: \(error.localizedDescription)")
        }
    }

    private static func runLiveSupplyStationDescriptorProbe() async {
        let client = SupplyStationAPIClient()

        // Probe the descriptor route directly. Do not look up the ID through the
        // catalog first, otherwise a catalog outage masks descriptor availability.
        do {
            let descriptor = try await client.fetchDescriptor(
                appID: 2868840,
                publishedFileID: "3847749746"
            )
            let mode = descriptor.mode == .direct ? "DIRECT" : "UGC"
            print(
                "LIVE SUPPLY STATION descriptor: endpoint=/api/downloads/browser/descriptor, appID=2868840, publishedFileID=3847749746, identityMatched=true, mode=\(mode), fileSizePresent=\(descriptor.source.fileSizeBytes != nil), directURLPresent=\(descriptor.directURL != nil), manifestPresent=\(descriptor.manifestID != nil), depotPresent=\(descriptor.depotID != nil), endpointCount=\(descriptor.endpoints.count)."
            )
        } catch {
            print("LIVE SUPPLY STATION descriptor probe failed for 3847749746: \(error.localizedDescription)")
        }
    }


    private static func testLiveSupplyStationProbeBounds() throws {
        precondition(
            liveSupplyStationMaximumOutputBytes == 32 * 1024 * 1024,
            "live UGC probe total output limit must match its 32 MiB workflow contract"
        )
        precondition(
            liveSupplyStationMaximumChunkBytes == 8 * 1024 * 1024,
            "live UGC probe per-manifest/chunk limit must remain 8 MiB"
        )
        precondition(
            liveSupplyStationMaximumChunkBytes <= liveSupplyStationMaximumOutputBytes,
            "per-chunk limit cannot exceed the total output limit"
        )
    }

    private static func testLiveProbeOutputCleanup() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("SupplyStationProbeCleanupTest-\(UUID().uuidString)", isDirectory: true)
        let payload = root.appendingPathComponent("nested/mod.bin")
        defer { try? fileManager.removeItem(at: root) }

        try fileManager.createDirectory(
            at: payload.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("temporary probe payload".utf8).write(to: payload)

        try removeProbeOutputDirectory(at: root, fileManager: fileManager)
        precondition(
            !fileManager.fileExists(atPath: root.path),
            "live UGC probe cleanup left its temporary output directory behind"
        )

        // Cleanup should remain safe and idempotent if a previous cleanup already removed it.
        try removeProbeOutputDirectory(at: root, fileManager: fileManager)
    }

    private static func removeProbeOutputDirectory(
        at url: URL,
        fileManager: FileManager
    ) throws {
        guard fileManager.fileExists(atPath: url.path) else { return }
        try fileManager.removeItem(at: url)
        guard !fileManager.fileExists(atPath: url.path) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    /// Performs a bounded real Spire Supply Station UGC transfer.
    /// The requested item is tried first; oversized items fall back to small public catalog entries.
    /// Downloaded mod contents are never uploaded and temporary output is always removed.
    private static func runLiveSupplyStationUGCDownloadProbe(publishedFileID: String) async {
        let appID: UInt32 = 2868840
        let maximumOutputBytes = Self.liveSupplyStationMaximumOutputBytes
        let minimumSampleBytes: Int64 = 1 * 1024 * 1024
        let maximumChunkBytes = Self.liveSupplyStationMaximumChunkBytes
        let maximumCatalogDetailChecks = 24

        guard SupplyStationDescriptor.isPositiveDecimal(publishedFileID) else {
            print("LIVE SUPPLY STATION UGC transfer skipped: PublishedFileID must be a positive decimal integer.")
            return
        }

        let fileManager = FileManager.default
        let outputDirectory = fileManager.temporaryDirectory
            .appendingPathComponent("SupplyStationLiveProbe-\(UUID().uuidString)", isDirectory: true)
        var outputDirectoryCreated = false
        defer {
            if outputDirectoryCreated {
                try? Self.removeProbeOutputDirectory(at: outputDirectory, fileManager: fileManager)
            }
        }

        do {
            let apiClient = SupplyStationAPIClient()
            var selectedPublishedFileID: String?
            var selectedDescriptor: ValidatedSupplyStationDescriptor?

            print("LIVE SUPPLY STATION UGC transfer: trying requested item appID=\(appID), publishedFileID=\(publishedFileID).")
            do {
                let descriptor = try await apiClient.fetchDescriptor(
                    appID: appID,
                    publishedFileID: publishedFileID
                )
                if let advertisedSize = descriptor.source.fileSizeBytes,
                   advertisedSize > Int64(maximumOutputBytes) {
                    print("LIVE SUPPLY STATION UGC transfer: requested item exceeds 32 MiB; searching public catalog for a bounded sample (bytes=\(advertisedSize)).")
                } else if descriptor.mode == .ugc,
                          descriptor.depotID != nil,
                          descriptor.manifestID != nil,
                          descriptor.depotKey?.count == 32 {
                    selectedPublishedFileID = publishedFileID
                    selectedDescriptor = descriptor
                } else {
                    print("LIVE SUPPLY STATION UGC transfer: requested item is not a complete UGC descriptor; searching public catalog.")
                }
            } catch {
                print("LIVE SUPPLY STATION UGC transfer: requested item descriptor unavailable; searching public catalog.")
            }

            if selectedDescriptor == nil {
                var candidateIDs: [String] = []
                let sorts: [SupplyStationCatalogSort] = [.recent, .updated, .subscriptions]
                for sort in sorts {
                    do {
                        let page = try await apiClient.fetchCatalog(
                            appID: appID,
                            page: 1,
                            pageSize: 30,
                            sort: sort
                        )
                        candidateIDs.append(contentsOf: page.items.map(\.publishedFileID))
                    } catch {
                        print("LIVE SUPPLY STATION UGC catalog scan: sort=\(sort.rawValue) unavailable.")
                    }
                }

                var seen = Set<String>()
                candidateIDs = candidateIDs.filter {
                    $0 != publishedFileID && seen.insert($0).inserted
                }

                var checkedDetails = 0
                for candidateID in candidateIDs.prefix(maximumCatalogDetailChecks) {
                    checkedDetails += 1
                    do {
                        let item = try await apiClient.fetchCatalogItem(
                            appID: appID,
                            publishedFileID: candidateID
                        )
                        guard let size = item.fileSizeBytes,
                              size >= minimumSampleBytes,
                              size <= Int64(maximumOutputBytes) else {
                            continue
                        }

                        let descriptor = try await apiClient.fetchDescriptor(
                            appID: appID,
                            publishedFileID: candidateID
                        )
                        guard descriptor.mode == .ugc,
                              descriptor.depotID != nil,
                              descriptor.manifestID != nil,
                              descriptor.depotKey?.count == 32 else {
                            continue
                        }

                        selectedPublishedFileID = candidateID
                        selectedDescriptor = descriptor
                        print("LIVE SUPPLY STATION UGC sample selected: publishedFileID=\(candidateID), advertisedBytes=\(size), catalogDetailsChecked=\(checkedDetails).")
                        break
                    } catch {
                        // Public catalog entries can be unavailable or have expired descriptors.
                        // Continue scanning without exposing server or authorization details.
                    }
                }
            }

            guard let selectedPublishedFileID,
                  let descriptor = selectedDescriptor,
                  let depotID = descriptor.depotID,
                  let manifestID = descriptor.manifestID else {
                print("LIVE SUPPLY STATION UGC transfer skipped: no complete UGC catalog sample within the 32 MiB limit was found (catalogDetailsCheckedUpTo=\(maximumCatalogDetailChecks)).")
                return
            }

            if let advertisedSize = descriptor.source.fileSizeBytes,
               advertisedSize > Int64(maximumOutputBytes) {
                print("LIVE SUPPLY STATION UGC transfer skipped: selected item exceeds the 32 MiB probe limit.")
                return
            }

            print("LIVE SUPPLY STATION UGC transfer: downloading selected item publishedFileID=\(selectedPublishedFileID), depotID=\(depotID), manifestID=\(manifestID).")
            let selection = SupplyStationDownloadSelection(
                appID: appID,
                publishedFileID: selectedPublishedFileID,
                gameBranch: nil,
                selectedManifestID: manifestID
            )
            let session = try SupplyStationDownloadSession(
                descriptor: descriptor,
                selection: selection,
                apiClient: apiClient,
                maximumManifestBytes: maximumChunkBytes,
                maximumChunkBytes: maximumChunkBytes
            )
            let underlyingResourceSource = try await session.makeResourceSource()
            let resourceSource = SteamDepotResourceSource(
                depotKey: underlyingResourceSource.depotKey,
                fetchManifest: {
                    let data = try await underlyingResourceSource.fetchManifest()
                    print("LIVE SUPPLY STATION UGC diagnostic: manifest response received, bytes=\(data.count).")
                    return data
                },
                fetchChunk: { chunkIDHex in
                    let data = try await underlyingResourceSource.fetchChunk(chunkIDHex)
                    print("LIVE SUPPLY STATION UGC diagnostic: chunk response received, bytes=\(data.count).")
                    return data
                }
            )

            try fileManager.createDirectory(
                at: outputDirectory,
                withIntermediateDirectories: false
            )
            outputDirectoryCreated = true

            let savedURLs = try await SteamContentDirectoryClient().downloadAndSaveDepot(
                appID: appID,
                depotID: depotID,
                manifestID: manifestID,
                to: outputDirectory,
                resourceSource: resourceSource,
                maximumTotalDecodedBytes: maximumOutputBytes,
                maximumTotalOutputBytes: maximumOutputBytes,
                maximumChunkBytes: maximumChunkBytes
            )

            guard !savedURLs.isEmpty else {
                throw SteamContentDirectoryError.invalidResponse
            }

            let rootPrefix = outputDirectory.standardizedFileURL.path + "/"
            var totalBytes: UInt64 = 0
            for fileURL in savedURLs {
                let normalized = fileURL.standardizedFileURL
                guard normalized.path.hasPrefix(rootPrefix) else {
                    throw SteamContentDirectoryError.invalidResponse
                }
                var metadata = stat()
                let statResult = normalized.path.withCString { Darwin.lstat($0, &metadata) }
                guard statResult == 0,
                      (metadata.st_mode & S_IFMT) == S_IFREG,
                      let attributes = try? fileManager.attributesOfItem(atPath: normalized.path),
                      let size = attributes[.size] as? NSNumber,
                      size.int64Value >= 0 else {
                    throw SteamContentDirectoryError.invalidResponse
                }
                let (nextTotal, overflow) = totalBytes.addingReportingOverflow(size.uint64Value)
                guard !overflow, nextTotal <= maximumOutputBytes else {
                    throw SteamDepotManifestError.sectionTooLarge(Int(maximumOutputBytes))
                }
                totalBytes = nextTotal
            }

            try Self.removeProbeOutputDirectory(at: outputDirectory, fileManager: fileManager)
            outputDirectoryCreated = false
            print(
                "LIVE SUPPLY STATION UGC TRANSFER SUCCESS: appID=\(appID), publishedFileID=\(selectedPublishedFileID), depotID=\(depotID), manifestID=\(manifestID), files=\(savedURLs.count), totalOutputBytes=\(totalBytes), perFileSHA1Verified=true, temporaryOutputCleanupVerified=true."
            )
        } catch let error as SteamDepotManifestError {
            // Emit only the stable error case; associated details may contain paths or remote data.
            let category: String
            switch error {
            case .truncatedData: category = "truncatedData"
            case .invalidSection: category = "invalidSection"
            case .sectionTooLarge: category = "sectionTooLarge"
            case .missingPayload: category = "missingPayload"
            case .missingMetadata: category = "missingMetadata"
            case .invalidProtobuf: category = "invalidProtobuf"
            case .invalidChunk: category = "invalidChunk"
            case .invalidFile: category = "invalidFile"
            case .unsafePath: category = "unsafePath"
            }
            print("LIVE SUPPLY STATION UGC TRANSFER FAILED: appID=\(appID), errorType=SteamDepotManifestError, category=\(category), sensitiveDetailsWithheld=true.")
        } catch {
            // Do not log URLs, query strings, request codes, CDN tokens, or descriptor secrets.
            print("LIVE SUPPLY STATION UGC TRANSFER FAILED: appID=\(appID), errorType=\(String(reflecting: type(of: error))), sensitiveDetailsWithheld=true.")
        }
    }

    private static func encodeVarint(_ value: UInt64) -> [UInt8] {
        var value = value
        var bytes: [UInt8] = []
        while value >= 0x80 {
            bytes.append(UInt8(value & 0x7F) | 0x80)
            value >>= 7
        }
        bytes.append(UInt8(value))
        return bytes
    }

    private static func makeSyntheticSupplyStationUGCDescriptor(
        endpointQuery: String,
        fileSize: Int
    ) -> Data {
        let depotKey = Data(repeating: 0, count: 32).base64EncodedString()
        let json = """
        {
          "mode": "UGC",
          "appId": 2868840,
          "publishedFileId": "1234567890",
          "title": "Synthetic UGC Mod",
          "fileName": "synthetic-mod.zip",
          "fileSizeBytes": \(fileSize),
          "contentVersion": "synthetic-ugc-v1",
          "manifestId": "123",
          "depotId": 456,
          "requestCode": "789",
          "endpoints": [
            {
              "origin": "https://cdn.example.invalid",
              "query": "\(endpointQuery)"
            }
          ],
          "depotKeyBase64": "\(depotKey)",
          "expiresAt": "2100-01-01T00:00:00Z"
        }
        """
        return Data(json.utf8)
    }

    private static func makeSyntheticSupplyStationManifest(
        content: Data
    ) -> (archive: Data, chunkIDHex: String) {
        precondition(content == Data("hello".utf8), "the synthetic SHA-1 fixture is for the literal hello payload")
        let expectedSHA1 = Data([
            0xAA, 0xF4, 0xC6, 0x1D, 0xDC, 0xC5, 0xE8, 0xA2, 0xDA, 0xBE,
            0xDE, 0x0F, 0x3B, 0x48, 0x2C, 0xD9, 0xAE, 0xA9, 0x43, 0x4D
        ])
        let chunkID = expectedSHA1
        let chunk = fieldBytes(1, Array(chunkID))
            + fieldFixed32(2, SteamDepotChunkProcessor.adler32ZeroSeed(content))
            + fieldVarint(3, 0)
            + fieldVarint(4, UInt64(content.count))
            + fieldVarint(5, UInt64(content.count))
        let file = fieldBytes(1, Array("hello.txt".utf8))
            + fieldVarint(2, UInt64(content.count))
            + fieldVarint(3, 0)
            + fieldBytes(5, Array(expectedSHA1))
            + fieldBytes(6, chunk)
        let payload = fieldBytes(1, file)
        let metadata = fieldVarint(1, 456)
            + fieldVarint(2, 123)
            + fieldVarint(3, 1)
            + fieldVarint(4, 0)
            + fieldVarint(8, 0)

        var manifestBytes: [UInt8] = []
        appendSection(magic: 0x71F617D0, bytes: payload, to: &manifestBytes)
        appendSection(magic: 0x1F4812BE, bytes: metadata, to: &manifestBytes)
        appendSection(magic: 0x1B81B817, bytes: [0x01, 0x02], to: &manifestBytes)
        appendUInt32LE(0x32C415AB, to: &manifestBytes)

        return (
            makeStoredZIP(entryName: "manifest.bin", payload: Data(manifestBytes)),
            chunkID.map { String(format: "%02X", $0) }.joined()
        )
    }

    private static func makeStoredZIP(entryName: String, payload: Data) -> Data {
        let name = Array(entryName.utf8)
        let crc = zipCRC32(payload)
        let size = UInt32(payload.count)
        var bytes: [UInt8] = []

        appendUInt32LE(0x04034B50, to: &bytes)
        appendUInt16LE(20, to: &bytes)
        appendUInt16LE(0, to: &bytes)
        appendUInt16LE(0, to: &bytes)
        appendUInt16LE(0, to: &bytes)
        appendUInt16LE(0, to: &bytes)
        appendUInt32LE(crc, to: &bytes)
        appendUInt32LE(size, to: &bytes)
        appendUInt32LE(size, to: &bytes)
        appendUInt16LE(UInt16(name.count), to: &bytes)
        appendUInt16LE(0, to: &bytes)
        bytes.append(contentsOf: name)
        bytes.append(contentsOf: payload)

        let centralOffset = UInt32(bytes.count)
        appendUInt32LE(0x02014B50, to: &bytes)
        appendUInt16LE(20, to: &bytes)
        appendUInt16LE(20, to: &bytes)
        appendUInt16LE(0, to: &bytes)
        appendUInt16LE(0, to: &bytes)
        appendUInt16LE(0, to: &bytes)
        appendUInt16LE(0, to: &bytes)
        appendUInt32LE(crc, to: &bytes)
        appendUInt32LE(size, to: &bytes)
        appendUInt32LE(size, to: &bytes)
        appendUInt16LE(UInt16(name.count), to: &bytes)
        appendUInt16LE(0, to: &bytes)
        appendUInt16LE(0, to: &bytes)
        appendUInt16LE(0, to: &bytes)
        appendUInt16LE(0, to: &bytes)
        appendUInt32LE(0, to: &bytes)
        appendUInt32LE(0, to: &bytes)
        bytes.append(contentsOf: name)

        let centralSize = UInt32(bytes.count) - centralOffset
        appendUInt32LE(0x06054B50, to: &bytes)
        appendUInt16LE(0, to: &bytes)
        appendUInt16LE(0, to: &bytes)
        appendUInt16LE(1, to: &bytes)
        appendUInt16LE(1, to: &bytes)
        appendUInt32LE(centralSize, to: &bytes)
        appendUInt32LE(centralOffset, to: &bytes)
        appendUInt16LE(0, to: &bytes)
        return Data(bytes)
    }

    private static func zipCRC32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc & 1) == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1
            }
        }
        return crc ^ 0xFFFF_FFFF
    }

    private static func appendUInt16LE(_ value: UInt16, to output: inout [UInt8]) {
        output.append(UInt8(value & 0xFF))
        output.append(UInt8((value >> 8) & 0xFF))
    }

    private static func fieldVarint(_ number: Int, _ value: UInt64) -> [UInt8] {
        encodeVarint(UInt64(number << 3)) + encodeVarint(value)
    }

    private static func fieldBytes(_ number: Int, _ bytes: [UInt8]) -> [UInt8] {
        encodeVarint(UInt64((number << 3) | 2))
            + encodeVarint(UInt64(bytes.count))
            + bytes
    }

    private static func fieldFixed32(_ number: Int, _ value: UInt32) -> [UInt8] {
        encodeVarint(UInt64((number << 3) | 5))
            + [
                UInt8(value & 0xFF),
                UInt8((value >> 8) & 0xFF),
                UInt8((value >> 16) & 0xFF),
                UInt8((value >> 24) & 0xFF)
            ]
    }

    private static func appendSection(magic: UInt32, bytes: [UInt8], to output: inout [UInt8]) {
        appendUInt32LE(magic, to: &output)
        appendUInt32LE(UInt32(bytes.count), to: &output)
        output.append(contentsOf: bytes)
    }

    private static func appendUInt32LE(_ value: UInt32, to output: inout [UInt8]) {
        output.append(UInt8(value & 0xFF))
        output.append(UInt8((value >> 8) & 0xFF))
        output.append(UInt8((value >> 16) & 0xFF))
        output.append(UInt8((value >> 24) & 0xFF))
    }
}
