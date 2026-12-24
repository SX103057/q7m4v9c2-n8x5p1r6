import SwiftUI
import UIKit
import CoreImage.CIFilterBuiltins

private enum WorkshopDiscoverySource: String, CaseIterable, Identifiable {
    case steam
    case supplyStation

    var id: String { rawValue }
    var title: String {
        switch self {
        case .steam: return "Steam"
        case .supplyStation: return "尖塔补给站"
        }
    }
}

private extension SupplyStationCatalogSort {
    var title: String {
        switch self {
        case .recent: return "最新发布"
        case .updated: return "最近更新"
        case .subscriptions: return "订阅最多"
        case .popular: return "热门"
        }
    }
}

private struct WorkshopScrollAnchorPositionPreferenceKey: PreferenceKey {
    static var defaultValue: [String: CGFloat] = [:]

    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}

/// UITextField-backed search input that preserves the IME's marked-text composition.
/// SwiftUI can otherwise overwrite a provisional first pinyin character during view updates.
private struct IMETextField: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let isEnabled: Bool
    let returnKeyType: UIReturnKeyType
    let onSubmit: () -> Void

    init(
        text: Binding<String>,
        placeholder: String,
        isEnabled: Bool,
        returnKeyType: UIReturnKeyType = .default,
        onSubmit: @escaping () -> Void = {}
    ) {
        self._text = text
        self.placeholder = placeholder
        self.isEnabled = isEnabled
        self.returnKeyType = returnKeyType
        self.onSubmit = onSubmit
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UITextField {
        let textField = UITextField(frame: .zero)
        textField.borderStyle = .roundedRect
        textField.font = UIFont.preferredFont(forTextStyle: .body)
        textField.placeholder = placeholder
        textField.accessibilityLabel = placeholder
        textField.autocapitalizationType = .none
        textField.returnKeyType = returnKeyType
        textField.isEnabled = isEnabled
        textField.delegate = context.coordinator
        textField.addTarget(
            context.coordinator,
            action: #selector(Coordinator.textDidChange(_:)),
            for: .editingChanged
        )
        textField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return textField
    }

    func updateUIView(_ uiView: UITextField, context: Context) {
        context.coordinator.parent = self
        if uiView.placeholder != placeholder {
            uiView.placeholder = placeholder
        }
        if uiView.accessibilityLabel != placeholder {
            uiView.accessibilityLabel = placeholder
        }
        if uiView.isEnabled != isEnabled {
            uiView.isEnabled = isEnabled
        }
        if uiView.returnKeyType != returnKeyType {
            uiView.returnKeyType = returnKeyType
        }

        // Never replace provisional Pinyin/Japanese/Korean composition text.
        // The binding can update continuously, but UIKit owns the marked range
        // until the input method commits its candidate.
        if uiView.text != text && uiView.markedTextRange == nil {
            uiView.text = text
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: IMETextField

        init(_ parent: IMETextField) {
            self.parent = parent
        }

        @objc func textDidChange(_ textField: UITextField) {
            let updatedText = textField.text ?? ""
            if parent.text != updatedText {
                parent.text = updatedText
            }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            parent.onSubmit()
            return true
        }
    }
}

struct ContentView: View {
    @State private var appID = "2868840"
    @State private var publishedFileID = ""
    @State private var browseQuery = ""
    @State private var browseSort: SteamWorkshopBrowseSort = .searchRelevance
    @State private var browseItems: [SteamWorkshopBrowseItem] = []
    @State private var browsePage = 1
    @State private var browseHasNextPage = false
    @State private var browseCursorsByPage: [Int: String] = [1: "*"]
    @State private var isBrowsing = false
    @State private var browseResultsAreStale = false
    @State private var steamBrowsePreviewLookupsInFlight: Set<String> = []
    @State private var browseError: String?
    @State private var didAutoLoadInitialSteamBrowse = false
    @State private var steamResultsAnchorMinY: CGFloat?
    @State private var supplyStationResultsAnchorMinY: CGFloat?

    @State private var discoverySource: WorkshopDiscoverySource = .steam
    @State private var supplyStationQuery = ""
    @State private var supplyStationSort: SupplyStationCatalogSort = .popular
    @State private var supplyStationItems: [SupplyStationCatalogItem] = []
    @State private var supplyStationPreviewLookupsInFlight: Set<String> = []
    @State private var supplyStationPage = 1
    @State private var supplyStationHasNextPage = false
    @State private var isBrowsingSupplyStation = false
    @State private var supplyStationError: String?
    @State private var supplyStationResultsAreStale = false
    @State private var supplyStationDetails: SupplyStationCatalogItem?
    @State private var isLookingUpSupplyStation = false
    @State private var supplyStationDetailError: String?

    @State private var itemDetails: SteamWorkshopItemDetails?
    @State private var itemDetailLookupError: String?
    @State private var steamWorkshopVersionSelection: SteamWorkshopVersionSelection?
    @State private var isResolvingSteamWorkshopVersions = false
    @State private var prerequisitePrompt: WorkshopPrerequisitePrompt?
    @State private var prerequisiteDownloadPlans: [WorkshopPrerequisiteDownloadPlan] = []
    @State private var prerequisitePlanStoreError: String?
    @State private var prerequisiteCheckingKey: String?
    @State private var prerequisitePreparationKey: String?
    @State private var statusMessage: String?
    @State private var downloadedURL: URL?
    @State private var downloadedDepotURLs: [URL] = []
    @State private var isLookingUp = false
    @State private var isDownloading = false
    @State private var downloadProgress: WorkshopDownloadProgress?
    @State private var activeDownloadTask: Task<Void, Never>?
    @State private var activeTransferTask: Task<Void, Never>?
    @State private var downloadHistory: [DownloadHistoryEntry] = []
    @State private var historyLoadError: String?
    @State private var archiveExportingEntryID: UUID?
    @State private var exportedArchives = DownloadArchiveExportRegistry()
    @State private var archiveExportErrorEntryID: UUID?
    @State private var archiveExportError: String?
    @State private var historyRevisionCheckingEntryID: UUID?
    @State private var historyRevisionMessages: [UUID: String] = [:]
    @State private var downloadTasks: [DownloadTaskRecord] = []
    @State private var taskStoreError: String?
    @State private var didRestoreTaskState = false
    @State private var isTaskResultAlertPresented = false
    @State private var taskResultAlertTitle = ""
    @State private var taskResultAlertMessage = ""
    @State private var latestTaskResultTitle: String?
    @State private var latestTaskResultMessage: String?
    @State private var signedInSteamAccount: SteamCMAccountSession? = SteamAccountSessionVault.shared.current()
    @State private var isSteamQRLoginPresented = false

    private let steamClient = SteamWorkshopClient()
    private let steamCMClient = SteamCMAnonymousClient()
    private let supplyStationClient = SupplyStationAPIClient()
    private let taskExecutor: DownloadTaskExecutor
    private let historyStore = DownloadHistoryStore()
    private let taskStore = DownloadTaskStore()
    private let prerequisitePlanStore = PrerequisiteDownloadPlanStore()

    @MainActor
    init(taskExecutor: DownloadTaskExecutor? = nil) {
        self.taskExecutor = taskExecutor ?? DownloadTaskExecutor()
    }

    var body: some View {
        TabView {
            NavigationStack {
                discoveryContent
                    .navigationTitle("工坊下载")
                    .sheet(item: $itemDetails) { item in
                        NavigationStack {
                            prerequisiteReviewSheet(
                                for: ScrollView { itemCard(item).padding() }
                                    .id("steam-workshop-detail-\(item.appID)-\(item.publishedFileID)")
                            )
                                .navigationTitle("Steam 工坊条目")
                                .navigationBarTitleDisplayMode(.inline)
                                .toolbar {
                                    ToolbarItem(placement: .topBarTrailing) {
                                        Button("完成") {
                                            itemDetails = nil
                                            itemDetailLookupError = nil
                                        }
                                    }
                                }
                                .alert(Text(taskResultAlertTitle), isPresented: $isTaskResultAlertPresented) {
                                    Button("知道了", role: .cancel) {}
                                } message: {
                                    Text(taskResultAlertMessage)
                                }
                        }
                    }
                    .sheet(item: $steamWorkshopVersionSelection) { selection in
                        NavigationStack {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 14) {
                                    Text("根据 Steam 作者快照声明的游戏分支兼容范围列出候选版本；Mod Manifest ID 与游戏 Depot Manifest 分开处理。")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)

                                    if selection.resolution.usedChangeHistoryFallback {
                                        Label("作者快照不可用，已改查保存的更新历史。", systemImage: "clock.arrow.circlepath")
                                            .font(.footnote)
                                            .foregroundStyle(.secondary)
                                    }
                                    if selection.resolution.unmatchedSnapshotCount > 0 {
                                        Label(
                                            "\(selection.resolution.unmatchedSnapshotCount) 个历史快照的明确分支范围未能匹配当前可用分支，已排除。",
                                            systemImage: "info.circle"
                                        )
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                    }
                                    if selection.resolution.unverifiedRangeCount > 0 {
                                        Label(
                                            "\(selection.resolution.unverifiedRangeCount) 个历史快照声明了跨分支兼容范围；当前没有已验证的完整分支顺序，因此只列出明确的范围边界。",
                                            systemImage: "info.circle"
                                        )
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                    }
                                    if let warning = selection.warning {
                                        Label(warning, systemImage: "exclamationmark.triangle")
                                            .font(.footnote)
                                            .foregroundStyle(.orange)
                                    }

                                    ForEach(selection.resolution.candidates) { candidate in
                                        Button {
                                            startWorkshopDepotDownload(selection.item, candidate: candidate)
                                        } label: {
                                            VStack(alignment: .leading, spacing: 7) {
                                                HStack {
                                                    Text(candidate.branch)
                                                        .font(.headline)
                                                    Spacer()
                                                    Text(candidate.source.displayTitle)
                                                        .font(.caption)
                                                        .foregroundStyle(.secondary)
                                                }
                                                Text("Manifest ID：\(candidate.manifestID)")
                                                    .font(.caption.monospaced())
                                                    .foregroundStyle(.secondary)
                                                    .textSelection(.enabled)
                                                HStack {
                                                    Text("游戏兼容范围：\(candidate.compatibilityRangeLabel)")
                                                    Spacer()
                                                    if candidate.timestampEpochSeconds > 0 {
                                                        Text(Date(timeIntervalSince1970: TimeInterval(candidate.timestampEpochSeconds)), style: .date)
                                                    }
                                                }
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                            }
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(12)
                                            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10))
                                        }
                                        .buttonStyle(.plain)
                                    }

                                    Text("注意：游戏兼容范围来自 Mod 作者声明；候选分支根据 Steam 返回的应用分支信息匹配。候选分支不代表已获下载授权，实际授权由 Steam 服务端在下载时决定。未验证的跨分支范围不会自动展开。")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                .padding()
                            }
                            .navigationTitle("选择 Mod 版本")
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar {
                                ToolbarItem(placement: .topBarTrailing) {
                                    Button("取消") { steamWorkshopVersionSelection = nil }
                                }
                            }
                        }
                        .presentationDetents([.medium, .large])
                    }
                    .sheet(item: $supplyStationDetails) { item in
                        NavigationStack {
                            prerequisiteReviewSheet(
                                for: ScrollView { supplyStationItemCard(item).padding() }
                                    .id("supply-station-detail-\(item.appID.map(String.init) ?? "unknown")-\(item.publishedFileID)")
                            )
                                .navigationTitle("补给站条目")
                                .navigationBarTitleDisplayMode(.inline)
                                .toolbar {
                                    ToolbarItem(placement: .topBarTrailing) {
                                        Button("完成") { supplyStationDetails = nil }
                                    }
                                }
                                .alert(Text(taskResultAlertTitle), isPresented: $isTaskResultAlertPresented) {
                                    Button("知道了", role: .cancel) {}
                                } message: {
                                    Text(taskResultAlertMessage)
                                }
                        }
                    }
            }
            .tabItem {
                Label("发现", systemImage: "safari")
            }

            NavigationStack {
                downloadsContent
                    .navigationTitle("下载")
            }
            .tabItem {
                Label("下载", systemImage: "arrow.down.circle")
            }

            NavigationStack {
                settingsContent
                    .navigationTitle("设置")
            }
            .tabItem {
                Label("设置", systemImage: "gearshape")
            }
        }
        .onAppear {
            loadApplicationState()
            autoLoadInitialSteamBrowseIfNeeded()
        }
        .alert(Text(taskResultAlertTitle), isPresented: $isTaskResultAlertPresented) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(taskResultAlertMessage)
        }
    }

    private func prerequisiteReviewSheet<Content: View>(for content: Content) -> some View {
        content.sheet(item: $prerequisitePrompt) { prompt in
            NavigationStack {
                WorkshopPrerequisiteReviewSheet(
                    prompt: prompt,
                    onQueueMissing: {
                        queueMissingPrerequisitesAndCurrent(prompt)
                    },
                    onCurrentOnly: {
                        continueWithCurrentDownload(prompt)
                    },
                    onCancel: {
                        prerequisitePrompt = nil
                    }
                )
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
    }

    private var discoveryContent: some View {
        ScrollViewReader { scrollProxy in
            ScrollView {
                // Keep section-level scroll anchors mounted. Lazy result rows remain lazy below.
                VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("STS2 工坊下载")
                        .font(.headline)

                    Text("默认使用 Slay the Spire 2 的 AppID 2868840。输入 Steam 工坊条目的 PublishedFileID 查询并下载；也可以修改 AppID 下载其他游戏的公开条目。现在可直接搜索公开工坊条目，也可继续粘贴工坊链接或输入 ID。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                VStack(spacing: 12) {
                    Picker("内容来源", selection: $discoverySource) {
                        ForEach(WorkshopDiscoverySource.allCases) { source in
                            Text(source.title).tag(source)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: discoverySource) { source in
                        if source == .supplyStation && supplyStationItems.isEmpty {
                            Task { await searchSupplyStation(reset: true) }
                        }
                    }

                    TextField("游戏 AppID（STS2：2868840）", text: $appID)
                        .keyboardType(.numberPad)
                        .textFieldStyle(.roundedBorder)
                        .disabled(isBrowsing || isLookingUp || isBrowsingSupplyStation || isLookingUpSupplyStation)
                        .onChange(of: appID) { _ in
                            // Never leave results from a previous game's AppID visible under the new ID.
                            browseItems = []
                            browsePage = 1
                            browseHasNextPage = false
                            browseCursorsByPage = [1: "*"]
                            browseResultsAreStale = false
                            browseError = nil
                            supplyStationItems = []
                            supplyStationPage = 1
                            supplyStationHasNextPage = false
                            supplyStationError = nil
                            supplyStationResultsAreStale = false
                            itemDetails = nil
                            supplyStationDetails = nil
                        }

                    if discoverySource == .steam {
                        Picker("Steam 排序", selection: $browseSort) {
                            ForEach(SteamWorkshopBrowseSort.allCases) { option in
                                Text(option.title).tag(option)
                            }
                        }
                        .pickerStyle(.menu)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .disabled(isBrowsing)
                        .onChange(of: browseSort) { _ in
                            if !browseItems.isEmpty {
                                withAnimation { scrollProxy.scrollTo("steam-workshop-results-top", anchor: .top) }
                                Task { await searchWorkshop(page: 1) }
                            }
                        }
                        Text("输入关键词时使用 Steam 搜索相关度；空搜索默认回退到近 7 天热门。游戏时间排序属于 Steamworks 客户端查询类型，公开网页浏览接口不提供相同的六种排序。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)

                        HStack(spacing: 8) {
                            IMETextField(
                                text: $browseQuery,
                                placeholder: "搜索 Steam 公开工坊条目",
                                isEnabled: !isBrowsing,
                                returnKeyType: .search
                            ) {
                                Task { await searchWorkshop(page: 1) }
                            }
                            Button {
                                Task { await searchWorkshop(page: 1) }
                            } label: {
                                if isBrowsing { ProgressView() } else { Image(systemName: "magnifyingglass") }
                            }
                            .buttonStyle(.bordered)
                            .disabled(isBrowsing || UInt32(appID) == nil)
                        }
                    } else {
                        Picker("补给站排序", selection: $supplyStationSort) {
                            ForEach(SupplyStationCatalogSort.allCases, id: \.rawValue) { option in
                                Text(option.title).tag(option)
                            }
                        }
                        .pickerStyle(.menu)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .disabled(isBrowsingSupplyStation)
                        .onChange(of: supplyStationSort) { _ in
                            if discoverySource == .supplyStation {
                                Task { await searchSupplyStation(reset: true) }
                            }
                        }

                        HStack(spacing: 8) {
                            IMETextField(
                                text: $supplyStationQuery,
                                placeholder: "搜索补给站目录",
                                isEnabled: !isBrowsingSupplyStation,
                                returnKeyType: .search
                            ) {
                                Task { await searchSupplyStation(reset: true) }
                            }
                            Button {
                                Task { await searchSupplyStation(reset: true) }
                            } label: {
                                if isBrowsingSupplyStation { ProgressView() } else { Image(systemName: "magnifyingglass") }
                            }
                            .buttonStyle(.bordered)
                            .disabled(isBrowsingSupplyStation || UInt32(appID) == nil)
                        }
                    }

                    TextField("Steam 工坊链接或 PublishedFileID（手动查询）", text: $publishedFileID)
                        .keyboardType(.URL)
                        .textFieldStyle(.roundedBorder)
                        .disabled(isLookingUp)

                    Button {
                        Task { await lookupItem() }
                    } label: {
                        HStack {
                            if isLookingUp {
                                ProgressView()
                                    .tint(.white)
                            }
                            Text(isLookingUp ? "正在查询 Steam 条目" : "按 Steam ID 查询")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isLookingUp || UInt32(appID.trimmingCharacters(in: .whitespacesAndNewlines)) == nil || normalizedPublishedFileID == nil)
                }


                if discoverySource == .steam, let browseError {
                    Text(browseError)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
                if discoverySource == .steam && !browseItems.isEmpty {
                    // Keep the heading/scroll target in a regular stack so LazyVStack
                    // cannot recycle it while the user is near the pagination controls.
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(browseResultsAreStale
                                ? (isBrowsing
                                    ? "上次成功结果 · 第 \(browsePage) 页（正在搜索）"
                                    : "上次成功结果 · 第 \(browsePage) 页（本次搜索失败）")
                                : "公开工坊结果 · 第 \(browsePage) 页")
                                .font(.headline)
                            Spacer()
                            if isBrowsing { ProgressView() }
                        }

                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(browseItems) { item in
                            HStack(spacing: 10) {
                                WorkshopPreviewImage(
                                    publishedFileID: item.publishedFileID,
                                    urls: item.previewURLs,
                                    contentMode: .fill,
                                    sourceName: "Steam"
                                )
                                .frame(width: 76, height: 58)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                                    Text(item.authorName.isEmpty ? "作者信息未提供" : item.authorName)
                                        .font(.caption).foregroundStyle(.secondary)
                                    if !item.description.isEmpty {
                                        WorkshopPlainTextView(
                                            source: item.description,
                                            font: .caption2,
                                            lineLimit: 2,
                                            isSelectable: false
                                        )
                                        .foregroundStyle(.secondary)
                                    }
                                    if let metrics = item.metrics {
                                        let metricLabels = [
                                            metrics.lifetimeSubscriptions.map { "累计订阅 \(NumberFormatter.localizedString(from: NSNumber(value: $0), number: .decimal))" },
                                            metrics.lifetimeFavorited.map { "累计收藏 \(NumberFormatter.localizedString(from: NSNumber(value: $0), number: .decimal))" },
                                            metrics.views.map { "浏览 \(NumberFormatter.localizedString(from: NSNumber(value: $0), number: .decimal))" }
                                        ].compactMap { $0 }
                                        if !metricLabels.isEmpty {
                                            Text(metricLabels.joined(separator: " · "))
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(2)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                    }
                                }
                                Spacer(minLength: 4)
                                Button("查看") {
                                    Task {
                                        await lookupItem(
                                            appID: item.appID,
                                            publishedFileID: item.publishedFileID,
                                            preferredSummary: item.description
                                        )
                                    }
                                }
                                .buttonStyle(.bordered)
                                .disabled(isBrowsing || isLookingUp)
                            }
                            .padding(.vertical, 4)
                            }
                        }
                        HStack(spacing: 12) {
                            Button {
                                browseSteamToPage(browsePage - 1, scrollProxy: scrollProxy)
                            } label: {
                                Label("上一页", systemImage: "chevron.left")
                            }
                            .buttonStyle(.bordered)
                            .disabled(isBrowsing || browsePage <= 1)

                            Spacer(minLength: 8)

                            Text("第 \(browsePage) 页")
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(.secondary)

                            Spacer(minLength: 8)

                            Button {
                                browseSteamToPage(browsePage + 1, scrollProxy: scrollProxy)
                            } label: {
                                HStack(spacing: 4) {
                                    Text(isBrowsing ? "加载中" : "下一页")
                                    Image(systemName: "chevron.right")
                                }
                            }
                            .buttonStyle(.bordered)
                            .disabled(isBrowsing || !browseHasNextPage)
                        }
                        .padding(.top, 8)
                        .overlay(alignment: .top) {
                            Divider()
                        }
                    }
                    .padding(.top, 4)
                    .background {
                        GeometryReader { geometry in
                            Color.clear.preference(
                                key: WorkshopScrollAnchorPositionPreferenceKey.self,
                                value: [
                                    "steam-workshop-results-top":
                                        geometry.frame(in: .named("workshop-discovery-scroll")).minY
                                ]
                            )
                        }
                    }
                    .id("steam-workshop-results-top")
                }

                if discoverySource == .supplyStation, let supplyStationError {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(supplyStationError)
                            .font(.footnote)
                            .foregroundStyle(.red)
                        Button("重试") {
                            Task { await searchSupplyStation(reset: true) }
                        }
                        .buttonStyle(.bordered)
                        .disabled(isBrowsingSupplyStation)
                    }
                }

                if discoverySource == .supplyStation && !supplyStationItems.isEmpty {
                    supplyStationResultsSection(scrollProxy: scrollProxy)
                }

                if discoverySource == .supplyStation && supplyStationItems.isEmpty && !isBrowsingSupplyStation && supplyStationError == nil {
                    Text("选择补给站来源后，可搜索公开目录。列表字段由补给站提供；详情和下载也保持补给站来源。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                if let downloadProgress {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(downloadProgress.phase.title)
                            .font(.subheadline.weight(.semibold))
                        Text(downloadProgress.detail)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        if let fraction = downloadProgress.fractionCompleted {
                            ProgressView(value: fraction)
                        } else {
                            ProgressView()
                        }
                        if isDownloading {
                            Button("取消下载") {
                                activeTransferTask?.cancel()
                            }
                            .buttonStyle(.bordered)
                            .tint(.red)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                        }
                    }
                    .padding(12)
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10))
                }

                if let statusMessage {
                    Text(statusMessage)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10))
                }

                }
                .padding()
            }
            .coordinateSpace(name: "workshop-discovery-scroll")
            .onPreferenceChange(WorkshopScrollAnchorPositionPreferenceKey.self) { positions in
                steamResultsAnchorMinY = positions["steam-workshop-results-top"]
                supplyStationResultsAnchorMinY = positions["supply-station-results-top"]
            }
        }
    }

    private func supplyStationResultsSection(scrollProxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(supplyStationResultsAreStale
                    ? "上次成功结果 · 第 \(supplyStationPage) 页（本次请求失败）"
                    : "补给站结果 · 第 \(supplyStationPage) 页")
                    .font(.headline)
                Spacer()
                if isBrowsingSupplyStation { ProgressView() }
            }

            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(supplyStationItems) { item in
                    HStack(alignment: .top, spacing: 10) {
                        WorkshopPreviewImage(publishedFileID: item.publishedFileID, urls: item.previewURLs, contentMode: .fill, sourceName: "补给站")
                            .frame(width: 76, height: 58)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
    
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(2)
                            Text("补给站提供 · AppID " + (item.appID.map { String($0) } ?? "未知") + " · ID " + item.publishedFileID)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            if item.steamPreviewURL != nil {
                                Text("预览图来自 Steam；条目介绍与下载仍来自补给站")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            if !item.description.isEmpty {
                                WorkshopPlainTextView(
                                    source: item.description,
                                    font: .caption2,
                                    lineLimit: 2,
                                    isSelectable: false
                                )
                                .foregroundStyle(.secondary)
                            }
                            if !item.tags.isEmpty {
                                Text(item.tags.joined(separator: " · "))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            let metrics = [
                                item.lifetimeSubscriptions.map { "累计订阅 \(NumberFormatter.localizedString(from: NSNumber(value: $0), number: .decimal))" },
                                item.subscriptions.map { "订阅 \(NumberFormatter.localizedString(from: NSNumber(value: $0), number: .decimal))" },
                                item.views.map { "浏览 \(NumberFormatter.localizedString(from: NSNumber(value: $0), number: .decimal))" }
                            ].compactMap { $0 }
                            if !metrics.isEmpty {
                                Text(metrics.joined(separator: " · "))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
    
                        Spacer(minLength: 4)
                        Button("查看") {
                            Task { await lookupSupplyStationItem(item) }
                        }
                        .buttonStyle(.bordered)
                        .disabled(isBrowsingSupplyStation || isLookingUpSupplyStation)
                    }
                    .padding(.vertical, 4)
                }
            }

            HStack(spacing: 12) {
                Button {
                    browseSupplyStationToPage(supplyStationPage - 1, scrollProxy: scrollProxy)
                } label: {
                    Label("上一页", systemImage: "chevron.left")
                }
                .buttonStyle(.bordered)
                .disabled(isBrowsingSupplyStation || supplyStationPage <= 1)

                Spacer(minLength: 8)
                Text("第 \(supplyStationPage) 页")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)

                Button {
                    browseSupplyStationToPage(supplyStationPage + 1, scrollProxy: scrollProxy)
                } label: {
                    HStack(spacing: 4) {
                        Text(isBrowsingSupplyStation ? "加载中" : "下一页")
                        Image(systemName: "chevron.right")
                    }
                }
                .buttonStyle(.bordered)
                .disabled(isBrowsingSupplyStation || !supplyStationHasNextPage)
            }
            .padding(.top, 8)
            .overlay(alignment: .top) { Divider() }
        }
        .padding(.top, 4)
        .background {
            GeometryReader { geometry in
                Color.clear.preference(
                    key: WorkshopScrollAnchorPositionPreferenceKey.self,
                    value: [
                        "supply-station-results-top":
                            geometry.frame(in: .named("workshop-discovery-scroll")).minY
                    ]
                )
            }
        }
        .id("supply-station-results-top")
    }

    private func supplyStationItemCard(_ item: SupplyStationCatalogItem) -> some View {
        let appIDString = item.appID.map { String($0) }
        let matchingTask = downloadTasks.first {
            $0.source == .supplyStation
                && $0.appID == appIDString
                && $0.publishedFileID == item.publishedFileID
        }
        let hasActiveTask = matchingTask?.status == .queued || matchingTask?.status == .running
        let itemPrerequisiteKey = item.appID.map { prerequisiteKey(appID: String($0), publishedFileID: item.publishedFileID) } ?? ""
        let isCheckingPrerequisites = !itemPrerequisiteKey.isEmpty && prerequisiteCheckingKey == itemPrerequisiteKey
        let isPreparingPrerequisites = !itemPrerequisiteKey.isEmpty && prerequisitePreparationKey == itemPrerequisiteKey
        return VStack(alignment: .leading, spacing: 12) {
            Text(item.title)
                .font(.title3.weight(.semibold))

            Label("补给站提供 · 尚未通过 Steam 详情核对", systemImage: "info.circle")
                .font(.footnote)
                .foregroundStyle(.secondary)

            if isLookingUpSupplyStation {
                Text("正在补全详情；当前先显示搜索结果已返回的信息。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let supplyStationDetailError {
                Text(supplyStationDetailError)
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }

            Text("AppID \(appIDString ?? "未知") · ID \(item.publishedFileID)")
                .font(.caption)
                .foregroundStyle(.secondary)

            if let stationAppID = item.appID, stationAppID > 0,
               let originalURL = steamWorkshopURL(item.publishedFileID) {
                Link(destination: originalURL) {
                    Label("查看 Steam 原始页面", systemImage: "safari")
                        .font(.footnote)
                }
            }

            if let creatorSteamID = item.creatorSteamID, !creatorSteamID.isEmpty {
                Text("作者 SteamID：\(creatorSteamID)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            if let createdAt = item.createdAt {
                LabeledContent("补给站发布时间", value: createdAt)
            }

            if !item.previewURLs.isEmpty {
                WorkshopPreviewImage(publishedFileID: item.publishedFileID, urls: item.previewURLs, contentMode: .fit, sourceName: "补给站")
                    .frame(maxHeight: 220)
            }

            if let fileSize = item.fileSizeBytes, fileSize > 0 {
                LabeledContent("补给站文件大小", value: ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file))
            }
            if let updatedAt = item.updatedAt {
                LabeledContent("补给站更新时间", value: updatedAt)
            }
            if let contentVersion = item.contentVersion, !contentVersion.isEmpty {
                LabeledContent("内容版本", value: contentVersion)
            }
            if let availability = item.availability, !availability.isEmpty {
                LabeledContent("可用状态", value: availability)
            }
            if let message = item.availabilityMessage, !message.isEmpty {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if !item.tags.isEmpty {
                Text("标签：\(item.tags.joined(separator: " · "))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("完整简介（补给站）")
                    .font(.headline)
                if item.description.isEmpty {
                    Text("补给站未提供简介。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    WorkshopPlainTextView(
                        source: item.description,
                        font: .subheadline,
                        lineLimit: nil,
                        isSelectable: true
                    )
                    .fixedSize(horizontal: false, vertical: true)
                }
            }

            if isCheckingPrerequisites {
                ProgressView("正在检查 Steam 前置 Mod…")
                    .font(.footnote)
            } else if isPreparingPrerequisites {
                ProgressView("正在准备前置下载任务…")
                    .font(.footnote)
            }

            Button {
                startSupplyStationDownload(item)
            } label: {
                Label(
                    isCheckingPrerequisites ? "正在检查前置 Mod…" :
                        (isPreparingPrerequisites ? "正在准备前置任务…" :
                            (hasActiveTask
                                ? (matchingTask?.status == .running ? "补给站正在下载" : "补给站已加入队列")
                                : (matchingTask?.status == .failed || matchingTask?.status == .cancelled || matchingTask?.status == .interrupted
                                    ? "再次使用补给站下载"
                                    : "使用补给站下载"))),
                    systemImage: hasActiveTask ? "arrow.down.circle.fill" : "arrow.down.circle"
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(hasActiveTask || item.appID == nil || isCheckingPrerequisites || isPreparingPrerequisites)

            if let matchingTask {
                taskFeedback(for: matchingTask)
            }
            if matchingTask?.status == .running, isDownloading {
                VStack(alignment: .leading, spacing: 8) {
                    Text(downloadProgress?.phase.title ?? "正在准备下载")
                        .font(.subheadline.weight(.semibold))
                    if let fraction = downloadProgress?.fractionCompleted {
                        HStack(spacing: 10) {
                            ProgressView(value: fraction)
                            Text("\(Int((fraction * 100).rounded()))%")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        ProgressView()
                    }
                    Text(downloadProgress?.detail ?? "正在连接补给站并准备文件…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button("取消当前下载", role: .destructive) {
                        activeTransferTask?.cancel()
                    }
                    .font(.footnote)
                    .buttonStyle(.borderless)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10))
            }

            ForEach(prerequisiteDownloadPlans.filter {
                $0.parent.source == .supplyStation
                    && $0.parent.appID == appIDString
                    && $0.parent.publishedFileID == item.publishedFileID
            }) { plan in
                WorkshopPrerequisiteDownloadPlanView(
                    plan: plan,
                    tasks: downloadTasks,
                    downloadProgress: downloadProgress,
                    isDownloading: isDownloading,
                    onCancelCurrent: { activeTransferTask?.cancel() },
                    onDismiss: { dismissPrerequisiteDownloadPlan(plan.id) }
                )
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    private func itemCard(_ item: SteamWorkshopItemDetails) -> some View {
        let matchingTask = downloadTasks.first {
            $0.source == .steamAnonymous
                && $0.appID == item.appID
                && $0.publishedFileID == item.publishedFileID
        }
        let matchingSupplyStationTask = downloadTasks.first {
            $0.source == .supplyStation
                && $0.appID == item.appID
                && $0.publishedFileID == item.publishedFileID
        }
        let taskStatus = matchingTask?.status
        let hasActiveTask = taskStatus == .queued || taskStatus == .running
        let supplyStationTaskStatus = matchingSupplyStationTask?.status
        let hasActiveSupplyStationTask = supplyStationTaskStatus == .queued || supplyStationTaskStatus == .running
        let itemPrerequisiteKey = prerequisiteKey(appID: item.appID, publishedFileID: item.publishedFileID)
        let isCheckingPrerequisites = prerequisiteCheckingKey == itemPrerequisiteKey
        let isPreparingPrerequisites = prerequisitePreparationKey == itemPrerequisiteKey
        return VStack(alignment: .leading, spacing: 12) {
            Text(item.title)
                .font(.title3.weight(.semibold))

            if let originalURL = steamWorkshopURL(item.publishedFileID) {
                Link("前往 Steam 原始页面", destination: originalURL)
                    .font(.footnote)
            }

            Text("AppID \(item.appID) · ID \(item.publishedFileID)")
                .font(.caption)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 8) {
                Text(isLookingUp ? "搜索结果简介（详情补充中）" : "完整简介")
                    .font(.headline)
                if item.summary.isEmpty {
                    Text(isLookingUp ? "正在读取 Steam 条目简介…" : "Steam 没有提供简介内容。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    Text(item.summary)
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }

            if isLookingUp {
                Label("详情已先打开，正在核验下载元数据；完成前不会开放下载按钮。", systemImage: "arrow.triangle.2.circlepath")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let itemDetailLookupError {
                Label("详情补充失败：\(itemDetailLookupError)", systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Steam 声明的前置 Mod")
                    .font(.headline)
                if let requiredItems = item.requiredItems {
                    if requiredItems.isEmpty {
                        Text("Steam 当前未列出明确的必需 Workshop 项目。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(requiredItems) { requiredItem in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(requiredItem.title)
                                        .font(.subheadline)
                                    Text("PublishedFileID \(requiredItem.publishedFileID)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                }
                                Spacer(minLength: 8)
                                if let url = URL(string: "https://steamcommunity.com/sharedfiles/filedetails/?id=\(requiredItem.publishedFileID)") {
                                    Link("查看", destination: url)
                                        .font(.caption)
                                }
                            }
                        }
                        Text("以上是 Steam 页面明确列出的前置 Mod。只有你在下载提示中确认后，才会把缺失前置加入队列。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("尚未读取。开始下载前会优先通过 Steam CM 检查；无法验证时不会当作没有前置。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            if isCheckingPrerequisites {
                ProgressView("正在检查前置 Mod…")
                    .font(.footnote)
            } else if isPreparingPrerequisites {
                ProgressView("正在准备前置下载任务…")
                    .font(.footnote)
            }

            if let fileSize = item.fileSize, fileSize > 0 {
                LabeledContent("文件大小", value: ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file))
            }

            if item.fileURL != nil {
                Button {
                    startDirectDownload(item)
                } label: {
                    Label(
                        isCheckingPrerequisites ? "正在检查前置 Mod…" :
                            (isPreparingPrerequisites ? "正在准备前置任务…" :
                                (hasActiveTask ? (taskStatus == .running ? "正在下载" : "已加入队列")
                                    : (taskStatus == .failed || taskStatus == .cancelled || taskStatus == .interrupted ? "再次下载" : "开始下载"))),
                        systemImage: taskStatus == .running ? "arrow.down.circle.fill" : "arrow.down.circle"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isLookingUp || hasActiveTask || isCheckingPrerequisites || isPreparingPrerequisites)
            } else if item.manifestID != nil, item.consumerAppID != nil {
                Button {
                    startWorkshopDepotDownload(item)
                } label: {
                    HStack {
                        if isResolvingSteamWorkshopVersions {
                            ProgressView()
                            Text("正在解析 Mod 版本…")
                        } else {
                            Label(
                                isCheckingPrerequisites ? "正在检查前置 Mod…" :
                                    (isPreparingPrerequisites ? "正在准备前置任务…" :
                                        (hasActiveTask ? (taskStatus == .running ? "正在下载" : "已加入队列")
                                            : (taskStatus == .failed || taskStatus == .cancelled || taskStatus == .interrupted ? "再次下载工坊内容" : "选择版本并下载"))),
                                systemImage: taskStatus == .running ? "arrow.down.circle.fill" : "arrow.down.circle"
                            )
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isLookingUp || isResolvingSteamWorkshopVersions || hasActiveTask || isCheckingPrerequisites || isPreparingPrerequisites)
                Text("下载前会解析 Steam 作者快照与 Depot 分支；若无法匹配，会明确标出当前默认内容作为回退。Steam 不授予访问权限时，下载会停止。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if isLookingUp {
                ProgressView("正在补充可下载元数据…")
                    .font(.footnote)
            } else if itemDetailLookupError != nil {
                Label("下载方式尚未核实，请重新查询详情。", systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            } else if item.hcontentFile != nil {
                Label("Steam 返回了 UGC 标识，但 consumer_app_id 或 manifest ID 无效，暂不能下载。", systemImage: "info.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                Label("Steam 未提供可用的直接下载地址。", systemImage: "exclamationmark.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if let matchingTask {
                taskFeedback(for: matchingTask)
            }
            if let matchingSupplyStationTask {
                taskFeedback(for: matchingSupplyStationTask)
            }
            if [matchingTask, matchingSupplyStationTask]
                .compactMap({ $0 })
                .contains(where: { $0.status == .running }),
               isDownloading, let downloadProgress {
                VStack(alignment: .leading, spacing: 8) {
                    Text(downloadProgress.phase.title)
                        .font(.subheadline.weight(.semibold))
                    Text(downloadProgress.detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if let fraction = downloadProgress.fractionCompleted {
                        ProgressView(value: fraction)
                    } else {
                        ProgressView()
                    }
                    Button("取消当前下载") {
                        activeTransferTask?.cancel()
                    }
                    .font(.footnote)
                    .tint(.red)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10))
            }
            ForEach(prerequisiteDownloadPlans.filter {
                $0.parent.appID == item.appID
                    && $0.parent.publishedFileID == item.publishedFileID
            }) { plan in
                WorkshopPrerequisiteDownloadPlanView(
                    plan: plan,
                    tasks: downloadTasks,
                    downloadProgress: downloadProgress,
                    isDownloading: isDownloading,
                    onCancelCurrent: { activeTransferTask?.cancel() },
                    onDismiss: { dismissPrerequisiteDownloadPlan(plan.id) }
                )
            }

            if UInt32(item.appID) == 2868840 {
                Divider()
                Button {
                    startSupplyStationDownload(item)
                } label: {
                    Label(
                        isCheckingPrerequisites ? "正在检查前置 Mod…" :
                            (isPreparingPrerequisites ? "正在准备前置任务…" :
                                (hasActiveSupplyStationTask
                                    ? (supplyStationTaskStatus == .running ? "补给站正在下载" : "补给站已加入队列")
                                    : (supplyStationTaskStatus == .failed || supplyStationTaskStatus == .cancelled || supplyStationTaskStatus == .interrupted
                                        ? "再次使用补给站下载"
                                        : "使用尖塔补给站下载"))),
                        systemImage: supplyStationTaskStatus == .running
                            ? "arrow.down.circle.fill"
                            : "arrow.down.circle"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(isLookingUp || hasActiveSupplyStationTask || isCheckingPrerequisites || isPreparingPrerequisites)

                Text("由补给站描述符选择 UGC 或直链模式；Steam 匿名下载仍保持独立。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if let taskStoreError {
                Label("任务状态保存失败：\(taskStoreError)", systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    @ViewBuilder
    private func taskFeedback(for task: DownloadTaskRecord) -> some View {
        switch task.status {
        case .queued:
            Label("任务已加入下载队列", systemImage: "clock")
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .running:
            Label("任务已开始执行", systemImage: "arrow.down.circle.fill")
                .font(.footnote)
                .foregroundStyle(.green)
        case .completed:
            if let warning = task.errorMessage {
                VStack(alignment: .leading, spacing: 4) {
                    Label("下载已完成，但历史记录未保存", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.orange)
                    Text(warning)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            } else {
                Label("下载任务已完成", systemImage: "checkmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(.green)
            }
        case .failed:
            VStack(alignment: .leading, spacing: 4) {
                if task.failureKind == .steamAuthorizationDenied {
                    Label("Steam 拒绝了匿名下载授权（AccessDenied）", systemImage: "lock.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.red)
                    Text("这不是网络或解析错误。当前匿名访问权限未获 Steam 授权；重复重试通常不会改变结果。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Label("上次下载失败", systemImage: "exclamationmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
                if let errorMessage = task.errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
        case .cancelled:
            Label("上次下载已取消，可再次尝试", systemImage: "xmark.circle")
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .interrupted:
            Label("上次任务已中断，可重新下载", systemImage: "pause.circle")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var downloadsContent: some View {
        List {
            if !prerequisiteDownloadPlans.isEmpty {
                Section("前置下载流程") {
                    ForEach(prerequisiteDownloadPlans.reversed()) { plan in
                        WorkshopPrerequisiteDownloadPlanView(
                            plan: plan,
                            tasks: downloadTasks,
                            downloadProgress: downloadProgress,
                            isDownloading: isDownloading,
                            onCancelCurrent: { activeTransferTask?.cancel() },
                            onDismiss: { dismissPrerequisiteDownloadPlan(plan.id) }
                        )
                    }
                }
            }

            if isDownloading {
                Section("当前下载") {
                    VStack(alignment: .leading, spacing: 9) {
                        Text(downloadTasks.first(where: { $0.status == .running })?.title ?? "正在执行下载任务")
                            .font(.headline)
                            .lineLimit(2)
                        Text(downloadProgress?.phase.title ?? "正在准备下载")
                            .font(.subheadline.weight(.semibold))
                        if let fraction = downloadProgress?.fractionCompleted {
                            HStack(spacing: 10) {
                                ProgressView(value: fraction)
                                Text("\(Int((fraction * 100).rounded()))%")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            ProgressView()
                        }
                        Text(downloadProgress?.detail ?? "正在连接下载来源并准备文件…")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Button("取消当前下载", role: .destructive) {
                            activeTransferTask?.cancel()
                        }
                        .font(.footnote)
                        .buttonStyle(.borderless)
                    }
                    .padding(.vertical, 4)
                }
            }

            if let latestTaskResultTitle, let latestTaskResultMessage {
                Section("最近一次任务结果") {
                    VStack(alignment: .leading, spacing: 5) {
                        Label(
                            latestTaskResultTitle,
                            systemImage: latestTaskResultTitle == "下载完成"
                                ? "checkmark.circle.fill"
                                : (latestTaskResultTitle == "下载失败" ? "exclamationmark.circle.fill" : "xmark.circle")
                        )
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(latestTaskResultTitle == "下载完成" ? .green : (latestTaskResultTitle == "下载失败" ? .red : .secondary))
                        Text(latestTaskResultMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    .padding(.vertical, 3)
                }
            }
            if let historyLoadError {
                Section {
                    Label("下载历史读取失败：\(historyLoadError)", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                }
            }

            Section("任务状态") {
                if let taskStoreError {
                    Label("任务状态读取失败：\(taskStoreError)", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                }
                let visibleTasks = downloadTasks.filter {
                    $0.status != .completed || $0.errorMessage != nil
                }
                if visibleTasks.isEmpty {
                    Text("暂无未完成任务。应用退出后未结束的任务会显示为已中断。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(visibleTasks) { task in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(task.title)
                                    .font(.headline)
                                    .lineLimit(2)
                                Spacer(minLength: 8)
                                Text(
                                    task.failureKind == .steamAuthorizationDenied
                                        ? "Steam 拒绝匿名授权"
                                        : (task.status == .completed && task.errorMessage != nil
                                            ? "已下载，历史未保存"
                                            : task.status.title)
                                )
                                .font(.caption)
                                .foregroundColor(
                                    task.status == .failed
                                        ? .red
                                        : (task.status == .completed && task.errorMessage != nil ? .orange : .secondary)
                                )
                            }
                            Text("\(task.source.displayName) · 第 \(task.attempt) 次")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(task.updatedAt.formatted(date: .numeric, time: .shortened))
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                            if task.failureKind == .steamAuthorizationDenied {
                                Label("Steam 已明确返回 AccessDenied（EResult=15）", systemImage: "lock.fill")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.red)
                                Text("这是 Steam 的匿名内容访问授权拒绝，不是网络故障。重复重试通常不会改变结果；只有 Steam 授权状态发生变化后，重新检查才可能成功。")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            if let errorMessage = task.errorMessage {
                                Text(errorMessage)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            if task.status == .completed && task.errorMessage != nil {
                                Button("仅移除提示（保留文件）", role: .destructive) {
                                    dismissCompletedTaskWarning(task)
                                }
                                .font(.caption)
                                .buttonStyle(.borderless)
                            } else if task.status == .failed || task.status == .cancelled || task.status == .interrupted {
                                HStack(spacing: 16) {
                                    if taskExecutor.supports(source: task.source) {
                                        Button(task.failureKind == .steamAuthorizationDenied ? "重新检查授权" : "从头重试") {
                                            retryDownloadTask(task)
                                        }
                                        .font(.caption)
                                        .buttonStyle(.borderless)
                                        .disabled(isLookingUp)
                                    }
                                    Button("删除任务", role: .destructive) {
                                        deleteDownloadTask(task)
                                    }
                                    .font(.caption)
                                    .buttonStyle(.borderless)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if task.status == .completed && task.errorMessage != nil {
                                Button(role: .destructive) {
                                    dismissCompletedTaskWarning(task)
                                } label: {
                                    Label("仅移除提示", systemImage: "xmark.circle")
                                }
                            } else if task.status == .failed || task.status == .cancelled || task.status == .interrupted {
                                Button(role: .destructive) {
                                    deleteDownloadTask(task)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }

            Section("已完成") {
                if downloadHistory.isEmpty {
                    ContentPlaceholder(
                        symbol: "arrow.down.circle",
                        title: "暂无下载记录",
                        message: "Steam 和其他数据源完成下载后，记录会保存在这里。"
                    )
                } else {
                    ForEach(downloadHistory) { entry in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(entry.title)
                                    .font(.headline)
                                    .lineLimit(2)
                                Spacer(minLength: 8)
                                Text(entry.source.displayName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            if let gameName = entry.gameName, !gameName.isEmpty {
                                Text(gameName)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }

                            Text("\(entry.fileCount) 个文件 · \(ByteCountFormatter.string(fromByteCount: entry.totalBytes, countStyle: .file))")
                                .font(.footnote)
                                .foregroundStyle(.secondary)

                            Text(entry.completedAt.formatted(date: .numeric, time: .shortened))
                                .font(.caption2)
                                .foregroundStyle(.tertiary)

                            ForEach(Array(entry.relativePaths.prefix(3)), id: \.self) { path in
                                HStack {
                                    Text(URL(fileURLWithPath: path).lastPathComponent)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                    Spacer(minLength: 8)
                                    if let fileURL = resolvedHistoryFileURL(for: path) {
                                        ShareLink(item: fileURL) {
                                            Label("分享", systemImage: "square.and.arrow.up")
                                                .font(.caption)
                                        }
                                    } else {
                                        Label("文件不可用", systemImage: "exclamationmark.triangle")
                                            .font(.caption)
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                            }
                            if entry.relativePaths.count > 3 {
                                Text("另有 \(entry.relativePaths.count - 3) 个文件")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            HStack(spacing: 12) {
                                if entry.source == .steamAnonymous || entry.source == .supplyStation {
                                    Button {
                                        checkDownloadHistoryVersion(entry)
                                    } label: {
                                        if historyRevisionCheckingEntryID == entry.id {
                                            ProgressView()
                                        } else {
                                            Label("检查更新", systemImage: "arrow.clockwise")
                                                .font(.caption)
                                        }
                                    }
                                    .buttonStyle(.borderless)
                                    .disabled(historyRevisionCheckingEntryID != nil)
                                }

                                if archiveExportingEntryID == entry.id {
                                    ProgressView("正在打包完整 Mod…")
                                        .font(.caption)
                                } else if let exportedArchiveURL = exportedArchives.archiveURL(for: entry.id) {
                                    ShareLink(item: exportedArchiveURL) {
                                        Label("分享完整 ZIP", systemImage: "archivebox")
                                            .font(.caption)
                                    }
                                } else {
                                    Button {
                                        exportDownloadHistoryEntry(entry)
                                    } label: {
                                        Label("导出完整 Mod ZIP", systemImage: "archivebox")
                                            .font(.caption)
                                    }
                                    .buttonStyle(.borderless)
                                    .disabled(archiveExportingEntryID != nil)
                                }
                            }

                            if let revisionMessage = historyRevisionMessages[entry.id] {
                                Text(revisionMessage)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }

                            if archiveExportErrorEntryID == entry.id,
                               let archiveExportError {
                                Text(archiveExportError)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                                    .textSelection(.enabled)
                            }
                        }
                        .padding(.vertical, 5)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                deleteDownloadHistory(entry)
                            } label: {
                                Label("删除文件和记录", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable {
            loadDownloadHistory()
        }
    }

    private var settingsContent: some View {
        List {
            Section("数据源") {
                LabeledContent("Steam 公开条目详情", value: "已接入（搜索/链接/ID）")
                LabeledContent("Steam 公开工坊浏览", value: "已接入（7 / 30 / 365 天排序与分页已在 iPad 验证）")
                LabeledContent("Steam file_url 直链", value: "已接入")
                LabeledContent("Steam UGC 清单/CDN", value: "已接入（公开样本端到端验证；具体内容仍受 Steam 授权约束）")
                LabeledContent("补给站", value: "已接入（目录/详情/UGC 已有实机验证；DIRECT 真实文件验收待补）")
            }

            Section("Steam 账号") {
                if let currentAccount = signedInSteamAccount {
                    Label("Steam CM 会话已验证", systemImage: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                    LabeledContent("账号", value: currentAccount.accountName)
                    if let steamID64 = currentAccount.steamID64 {
                        LabeledContent("SteamID64", value: String(steamID64))
                    }
                    Text("下载时会使用此账号向 Steam 请求 Manifest 和 CDN 授权；Steam 仍会单独判断该账号是否有权访问具体内容。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button("清除本应用的 Steam 登录信息", role: .destructive) {
                        do {
                            try SteamAccountSessionVault.shared.clear()
                            self.signedInSteamAccount = nil
                            statusMessage = "已清除本应用保存的 Steam 登录信息。"
                        } catch {
                            statusMessage = error.localizedDescription
                        }
                    }
                } else {
                    Button {
                        isSteamQRLoginPresented = true
                    } label: {
                        Label("使用 Steam 官方二维码登录", systemImage: "qrcode")
                    }
                    Text("不会要求输入 Steam 密码或 Guard 验证码。默认只在应用运行期间保留令牌；可在扫码页选择是否保存到本机 Keychain。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Section("诊断") {
                Text("自动记录 Steam 连接、PICS、WebSocket 和错误阶段。日志保存在本机，最多约 1 MB；导出前会过滤常见令牌和密钥字段。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if let logURL = SteamDiagnosticLog.shared.exportURL() {
                    ShareLink(item: logURL) {
                        Label("导出诊断日志", systemImage: "square.and.arrow.up")
                    }
                } else {
                    Label("暂无诊断日志", systemImage: "info.circle")
                        .foregroundStyle(.secondary)
                }
                Button("清除诊断日志", role: .destructive) {
                    SteamDiagnosticLog.shared.clear()
                }
            }

            Section("应用") {
                LabeledContent("普通直链下载上限", value: "256 MiB")
                LabeledContent("版本", value: "0.1.0")
                LabeledContent("最低系统", value: "iOS 16.0")
                LabeledContent("访问方式", value: "未登录可浏览；下载权限由 Steam 判断")
            }
        }
        .sheet(isPresented: $isSteamQRLoginPresented, onDismiss: {
            signedInSteamAccount = SteamAccountSessionVault.shared.current()
        }) {
            SteamQRLoginSheet { session in
                signedInSteamAccount = session
                statusMessage = "Steam 账号会话已验证；实际下载仍以 Steam 对目标 Mod 的授权结果为准。"
            }
        }
    }

    private func resolvedHistoryFileURL(for relativePath: String) -> URL? {
        guard let documentsDirectory = try? FileManager.default.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        ) else {
            return nil
        }
        return DownloadHistoryStore.existingFileURL(
            for: relativePath,
            documentsDirectory: documentsDirectory
        )
    }

    private func loadApplicationState() {
        loadDownloadHistory()
        guard !didRestoreTaskState else { return }
        didRestoreTaskState = true
        do {
            let recoveryHistory = historyLoadError == nil ? downloadHistory : []
            downloadTasks = try taskStore.recoverAfterRelaunch(historyEntries: recoveryHistory)
            taskStoreError = nil
            reconcileCompletedTasksWithHistory()
        } catch {
            taskStoreError = error.localizedDescription
        }
        // Workflow snapshots are independent of the task ledger: a damaged task
        // file must not prevent otherwise valid prerequisite plans from restoring.
        loadPrerequisiteDownloadPlans()
    }

    /// Completed history is the source of truth for completed-download status.
    /// This also cleans orphaned records left by older app versions after history deletion.
    private func reconcileCompletedTasksWithHistory() {
        guard historyLoadError == nil else { return }
        let orphaned = downloadTasks.filter { record in
            DownloadTaskStore.shouldRemoveCompletedTaskWithoutHistory(
                record,
                in: downloadHistory
            )
        }
        do {
            for record in orphaned {
                downloadTasks = try taskStore.removeCompleted(id: record.id)
            }
            taskStoreError = nil
        } catch {
            taskStoreError = error.localizedDescription
        }
    }

    private func deleteDownloadTask(_ record: DownloadTaskRecord) {
        do {
            downloadTasks = try taskStore.remove(id: record.id)
            taskStoreError = nil
            statusMessage = "已删除失败任务：\(record.title)"
        } catch {
            taskStoreError = error.localizedDescription
        }
    }

    private func dismissCompletedTaskWarning(_ record: DownloadTaskRecord) {
        guard record.status == .completed, record.errorMessage != nil else { return }
        do {
            downloadTasks = try taskStore.removeCompleted(id: record.id)
            taskStoreError = nil
            statusMessage = "已移除任务提示；下载文件仍保留在 Documents/Downloads，未删除。"
        } catch {
            taskStoreError = error.localizedDescription
        }
    }

    private func retryDownloadTask(_ record: DownloadTaskRecord) {
        do {
            _ = try taskStore.transition(id: record.id, to: .queued)
            downloadTasks = try taskStore.load()
            taskStoreError = nil
            statusMessage = "已重新加入队列；执行时会重新查询条目并从头下载。"
            startQueueWorker()
        } catch {
            taskStoreError = error.localizedDescription
        }
    }

    @MainActor
    private func startQueueWorker() {
        guard activeDownloadTask == nil else { return }
        activeDownloadTask = Task {
            await drainDownloadQueue()
        }
    }

    @MainActor
    private func drainDownloadQueue() async {
        defer {
            activeTransferTask = nil
            isDownloading = false
            downloadProgress = nil
            activeDownloadTask = nil
            if let records = try? taskStore.load() {
                downloadTasks = records
            }
        }

        while !Task.isCancelled {
            let next: DownloadTaskRecord
            do {
                guard let queued = try taskStore.nextQueuedTask() else { break }
                next = queued
            } catch {
                taskStoreError = error.localizedDescription
                break
            }

            isDownloading = true
            downloadProgress = WorkshopDownloadProgress(phase: .resolvingItemDetails)
            statusMessage = "正在准备：\(next.title)"
            let transfer = Task {
                await executeQueuedTask(next)
            }
            activeTransferTask = transfer
            await transfer.value
            activeTransferTask = nil
            isDownloading = false
            downloadProgress = nil
            if taskStoreError != nil {
                statusMessage = "任务状态无法保存，队列已停止；检查存储后可重新尝试。"
                break
            }
        }
    }

    @MainActor
    private func executeQueuedTask(_ record: DownloadTaskRecord) async {
        do {
            _ = try taskStore.transition(id: record.id, to: .running)
            downloadTasks = try taskStore.load()
            taskStoreError = nil
            downloadedURL = nil
            downloadedDepotURLs = []

            let result = try await taskExecutor.execute(record) { value in
                downloadProgress = value
            }
            if result.method == .directFile {
                downloadedURL = result.fileURLs.first
                downloadedDepotURLs = []
            } else {
                downloadedURL = nil
                downloadedDepotURLs = result.fileURLs
            }
            updateDownloadTask(
                record.id,
                status: .completed,
                errorMessage: result.historyPersistenceWarning
            )
            loadDownloadHistory()
            statusMessage = result.statusMessage

            if let plan = prerequisitePlanParent(for: record) {
                let summary = prerequisitePlanResultMessage(
                    plan,
                    parentOutcome: "已下载完成"
                )
                statusMessage = summary
                presentTaskResult(title: "下载流程结束", message: summary)
            } else if isTrackedPrerequisiteTask(record) {
                statusMessage = "前置 Mod“\(record.title)”已下载完成；队列将继续处理其余前置和当前 Mod。"
            } else {
                presentTaskResult(
                    title: "下载完成",
                    message: "\(record.title)\n\(result.statusMessage)"
                )
            }
        } catch {
            let wasCancelled = Task.isCancelled
                || error is CancellationError
                || (error as? URLError)?.code == .cancelled

            if wasCancelled {
                updateDownloadTask(record.id, status: .cancelled)
                statusMessage = "当前任务已取消；后续排队任务将继续。"

                if let plan = prerequisitePlanParent(for: record) {
                    let summary = prerequisitePlanResultMessage(
                        plan,
                        parentOutcome: "已取消"
                    )
                    statusMessage = summary
                    presentTaskResult(title: "下载流程结束", message: summary)
                } else if isTrackedPrerequisiteTask(record) {
                    statusMessage = "前置 Mod“\(record.title)”已取消；队列仍会继续尝试其余前置和当前 Mod。"
                } else {
                    presentTaskResult(
                        title: "下载已取消",
                        message: "\(record.title)\n后续排队任务将继续。"
                    )
                }
            } else {
                SteamDiagnosticLog.shared.append(
                    "Download task failed: source=\(record.source.rawValue), method=\(record.method.rawValue), error=\(SteamDiagnosticLog.describe(error))."
                )
                let failureKind: DownloadTaskFailureKind? =
                    (error as? SteamCMProtocolError)?.isManifestAccessDenied == true
                    ? .steamAuthorizationDenied
                    : nil
                updateDownloadTask(
                    record.id,
                    status: .failed,
                    errorMessage: error.localizedDescription,
                    failureKind: failureKind
                )
                statusMessage = record.source == .steamAnonymous && record.method == .steamPipe
                    ? "SteamPipe 下载失败：\(error.localizedDescription)"
                    : "任务失败：\(error.localizedDescription)"

                if let plan = prerequisitePlanParent(for: record) {
                    let summary = prerequisitePlanResultMessage(
                        plan,
                        parentOutcome: "下载失败：\(error.localizedDescription)"
                    )
                    statusMessage = summary
                    presentTaskResult(title: "下载流程结束", message: summary)
                } else if isTrackedPrerequisiteTask(record) {
                    statusMessage = "前置 Mod“\(record.title)”下载失败；队列仍会继续尝试其余前置和当前 Mod。错误：\(error.localizedDescription)"
                } else {
                    presentTaskResult(
                        title: "下载失败",
                        message: "\(record.title)\n\(error.localizedDescription)"
                    )
                }
            }
        }
        downloadProgress = nil
    }

    private func presentTaskResult(title: String, message: String) {
        latestTaskResultTitle = title
        latestTaskResultMessage = message
        taskResultAlertTitle = title
        taskResultAlertMessage = message
        isTaskResultAlertPresented = true
    }

    private func enqueueDownloadTask(
        for item: SteamWorkshopItemDetails,
        method: DownloadHistoryMethod
    ) {
        enqueueDownloadTask(
            source: .steamAnonymous,
            sourceItemID: item.publishedFileID,
            title: item.title,
            appID: item.appID,
            publishedFileID: item.publishedFileID,
            method: method
        )
    }

    /// Shared queue entry point for Steam, third-party sources, and imported files.
    /// Source-specific identifiers stay opaque and no temporary download URLs are persisted.
    @discardableResult
    private func enqueueDownloadTask(
        source: WorkshopSourceKind,
        sourceItemID: String,
        title: String,
        appID: String? = nil,
        publishedFileID: String? = nil,
        method: DownloadHistoryMethod,
        steamBranch: String? = nil,
        steamManifestID: UInt64? = nil
    ) -> Bool {
        do {
            _ = try taskStore.enqueue(
                source: source,
                sourceItemID: sourceItemID,
                title: title,
                appID: appID,
                publishedFileID: publishedFileID,
                method: method,
                steamBranch: steamBranch,
                steamManifestID: steamManifestID
            )
            downloadTasks = try taskStore.load()
            taskStoreError = nil
            statusMessage = isDownloading
                ? "已加入下载队列，当前任务完成后开始。"
                : "已加入下载队列，准备开始。"
            startQueueWorker()
            return true
        } catch {
            taskStoreError = error.localizedDescription
            return false
        }
    }

    private func updateDownloadTask(
        _ id: UUID,
        status: DownloadTaskStatus,
        errorMessage: String? = nil,
        failureKind: DownloadTaskFailureKind? = nil
    ) {
        do {
            _ = try taskStore.transition(
                id: id,
                to: status,
                errorMessage: errorMessage,
                failureKind: failureKind
            )
            downloadTasks = try taskStore.load()
            taskStoreError = nil
        } catch {
            taskStoreError = error.localizedDescription
        }
    }

    private func loadDownloadHistory() {
        do {
            downloadHistory = try historyStore.load()
            historyLoadError = nil
        } catch {
            historyLoadError = error.localizedDescription
        }
    }

    @MainActor
    private func checkDownloadHistoryVersion(_ entry: DownloadHistoryEntry) {
        guard historyRevisionCheckingEntryID == nil else { return }
        guard let installedVersion = entry.version else {
            historyRevisionMessages[entry.id] = "此下载记录没有保存版本基线，无法判断是否有更新；重新下载后才能检测。"
            return
        }
        guard let appIDString = entry.appID,
              let appID = UInt32(appIDString),
              appID > 0,
              let publishedFileID = entry.publishedFileID,
              UInt64(publishedFileID) != nil else {
            historyRevisionMessages[entry.id] = "下载记录缺少有效的来源标识，无法检测。"
            return
        }

        historyRevisionCheckingEntryID = entry.id
        historyRevisionMessages[entry.id] = "正在检查远端版本…"

        Task {
            defer { historyRevisionCheckingEntryID = nil }
            do {
                let remoteVersion: String?
                switch entry.source {
                case .steamAnonymous:
                    let details = try await steamClient.fetchDetails(
                        appID: appIDString,
                        publishedFileID: publishedFileID
                    )
                    remoteVersion = DownloadHistoryRevisionToken.steam(
                        manifestID: details.manifestID,
                        updatedAtEpochSeconds: details.timeUpdated
                    )

                case .supplyStation:
                    let descriptor = try await supplyStationClient.fetchDescriptor(
                        appID: appID,
                        publishedFileID: publishedFileID
                    )
                    remoteVersion = DownloadHistoryRevisionToken.supplyStation(
                        contentVersion: descriptor.source.contentVersion,
                        manifestID: descriptor.manifestID,
                        versionID: descriptor.source.versionID
                    )

                case .importedFile:
                    historyRevisionMessages[entry.id] = "本地导入文件没有远端版本信息，无法检测。"
                    return
                }

                switch DownloadHistoryRevisionToken.compare(
                    saved: installedVersion,
                    remote: remoteVersion,
                    source: entry.source
                ) {
                case .updateAvailable:
                    historyRevisionMessages[entry.id] = "发现远端版本标识或更新时间变化；本地文件未修改，可重新下载后核对内容。"
                case .current:
                    historyRevisionMessages[entry.id] = "远端内容版本标识未变化。"
                case .unknown:
                    historyRevisionMessages[entry.id] = "版本标识不完整或无法比较，不能确认是否有更新。"
                }
            } catch {
                historyRevisionMessages[entry.id] = "检查失败：\(error.localizedDescription)"
            }
        }
    }

        private func exportDownloadHistoryEntry(_ entry: DownloadHistoryEntry) {
        guard archiveExportingEntryID == nil else { return }
        guard let documentsDirectory = try? FileManager.default.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        ) else {
            archiveExportErrorEntryID = entry.id
            archiveExportError = "无法访问应用下载目录。"
            return
        }

        archiveExportingEntryID = entry.id
        archiveExportErrorEntryID = nil
        archiveExportError = nil

        let relativePaths = entry.relativePaths
        let identifier = entry.publishedFileID.flatMap { UInt64($0) == nil ? nil : $0 }
            ?? entry.id.uuidString
        let archiveName = "Workshop-\(identifier)-\(UUID().uuidString).zip"
        let temporaryDirectory = FileManager.default.temporaryDirectory

        Task {
            do {
                let exportTask = Task.detached(priority: .utility) {
                    try DownloadArchiveExporter.createArchive(
                        relativePaths: relativePaths,
                        fileName: archiveName,
                        documentsDirectory: documentsDirectory,
                        temporaryDirectory: temporaryDirectory
                    )
                }
                let archiveURL = try await exportTask.value
                // The history row can be deleted while the ZIP is being built.
                // Register the share target only while its owning history entry still exists.
                guard downloadHistory.contains(where: { $0.id == entry.id }) else {
                    try? FileManager.default.removeItem(at: archiveURL)
                    archiveExportingEntryID = nil
                    return
                }
                exportedArchives.setArchiveURL(archiveURL, for: entry.id)
            } catch {
                archiveExportErrorEntryID = entry.id
                archiveExportError = error.localizedDescription
            }
            archiveExportingEntryID = nil
        }
    }

    private func deleteDownloadHistory(_ entry: DownloadHistoryEntry) {
        guard let documentsDirectory = try? FileManager.default.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        ) else {
            historyLoadError = "无法访问应用下载目录，未删除历史记录。"
            return
        }

        do {
            downloadHistory = try historyStore.remove(
                id: entry.id,
                documentsDirectory: documentsDirectory
            )
            if let archiveURL = exportedArchives.removeArchive(for: entry.id) {
                try? FileManager.default.removeItem(at: archiveURL)
            }
            historyLoadError = nil
            historyRevisionMessages.removeValue(forKey: entry.id)
            reconcileCompletedTasksWithHistory()
            statusMessage = "已删除本地文件和下载记录：\(entry.title)"
        } catch {
            historyLoadError = error.localizedDescription
        }
    }

    private var normalizedPublishedFileID: String? {
        SteamWorkshopItemInput.publishedFileID(from: publishedFileID)
    }


    @MainActor
    private func autoLoadInitialSteamBrowseIfNeeded() {
        guard !didAutoLoadInitialSteamBrowse else { return }
        didAutoLoadInitialSteamBrowse = true

        // The app opens on the Discovery tab with Steam selected. Fetch its first
        // page once per app session so users do not need to press Search manually.
        guard discoverySource == .steam, browseItems.isEmpty else { return }
        SteamDiagnosticLog.shared.append(
            "Workshop browse initial auto-load scheduled: appID=\(appID), page=1, sort=\(browseSort.rawValue)."
        )
        Task {
            await searchWorkshop(page: 1, trigger: "initial-entry-auto")
        }
    }

    @MainActor
    private func scrollToWorkshopResultsTop(
        anchorID: String,
        source: String,
        page: Int,
        scrollProxy: ScrollViewProxy,
        measuredAnchorMinY: () -> CGFloat?
    ) async {
        // Give SwiftUI time to commit the new page and its content geometry before scrolling.
        await Task.yield()
        try? await Task.sleep(nanoseconds: 120_000_000)

        withAnimation(.easeInOut(duration: 0.25)) {
            scrollProxy.scrollTo(anchorID, anchor: .top)
        }
        SteamDiagnosticLog.shared.append(
            "Workshop pagination scroll request issued: source=\(source), page=\(page), target=\(anchorID), verification=enabled."
        )

        // LazyVStack can revise its estimated content geometry after the first scroll.
        // Measure the anchor against the ScrollView viewport, then correct once if needed.
        try? await Task.sleep(nanoseconds: 350_000_000)
        var finalMinY = measuredAnchorMinY()
        var result = "aligned"

        if let firstMinY = finalMinY, abs(firstMinY) > 32 {
            SteamDiagnosticLog.shared.append(
                "Workshop pagination scroll correction: source=\(source), page=\(page), firstAnchorMinY=\(Int(firstMinY.rounded()))pt."
            )
            withAnimation(nil) {
                scrollProxy.scrollTo(anchorID, anchor: .top)
            }
            try? await Task.sleep(nanoseconds: 180_000_000)
            finalMinY = measuredAnchorMinY()
            result = finalMinY.map { abs($0) <= 32 ? "aligned_after_correction" : "still_offset" } ?? "unmeasured_after_correction"
        } else if finalMinY == nil {
            result = "unmeasured"
        }

        let offsetLabel = finalMinY.map { String(Int($0.rounded())) } ?? "unavailable"
        SteamDiagnosticLog.shared.append(
            "Workshop pagination scroll verification: source=\(source), page=\(page), anchorMinY=\(offsetLabel)pt, result=\(result)."
        )
    }

    @MainActor
    private func browseSteamToPage(_ targetPage: Int, scrollProxy: ScrollViewProxy) {
        let previousPage = browsePage
        Task { @MainActor in
            await searchWorkshop(page: targetPage)
            guard discoverySource == .steam,
                  browsePage == targetPage,
                  browsePage != previousPage,
                  !browseItems.isEmpty else {
                return
            }

            await scrollToWorkshopResultsTop(
                anchorID: "steam-workshop-results-top",
                source: "Steam",
                page: browsePage,
                scrollProxy: scrollProxy,
                measuredAnchorMinY: { steamResultsAnchorMinY }
            )
        }
    }

    @MainActor
    private func browseSupplyStationToPage(_ targetPage: Int, scrollProxy: ScrollViewProxy) {
        let previousPage = supplyStationPage
        Task { @MainActor in
            await searchSupplyStation(page: targetPage)
            guard discoverySource == .supplyStation,
                  supplyStationPage == targetPage,
                  supplyStationPage != previousPage,
                  !supplyStationItems.isEmpty else {
                return
            }

            await scrollToWorkshopResultsTop(
                anchorID: "supply-station-results-top",
                source: "补给站",
                page: supplyStationPage,
                scrollProxy: scrollProxy,
                measuredAnchorMinY: { supplyStationResultsAnchorMinY }
            )
        }
    }

    @MainActor
    private func searchWorkshop(reset: Bool) async {
        await searchWorkshop(page: reset ? 1 : browsePage + 1)
    }

    @MainActor
    private func searchWorkshop(page targetPage: Int, trigger: String = "manual") async {
        // The search field can still submit from the keyboard while a request is active.
        // Ignore overlapping requests so an older response cannot overwrite a newer query.
        guard !isBrowsing else {
            SteamDiagnosticLog.shared.append(
                "Workshop browse request skipped: trigger=\(trigger), reason=request_in_flight."
            )
            return
        }

        let normalizedAppID = appID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard UInt32(normalizedAppID) != nil, targetPage > 0 else {
            browseError = "AppID 或页码无效。"
            return
        }
        let normalizedQuery = browseQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedSort = browseSort
        let requestCursor = targetPage == 1 ? "*" : browseCursorsByPage[targetPage]
        let requestStartedAt = ProcessInfo.processInfo.systemUptime
        if targetPage == 1 && browseItems.isEmpty {
            browsePage = 1
            browseHasNextPage = false
        }
        // Keep the last successful page until the replacement request succeeds.
        // This avoids collapsing the ScrollView content height during a search.
        browseResultsAreStale = !browseItems.isEmpty
        isBrowsing = true
        browseError = nil
        SteamDiagnosticLog.shared.append(
            "Workshop browse request started: trigger=\(trigger), appID=\(normalizedAppID), page=\(targetPage), requestedSort=\(normalizedSort.rawValue), queryLength=\(normalizedQuery.count), preservingPreviousResults=\(browseResultsAreStale)."
        )
        defer { isBrowsing = false }
        do {
            let result = try await steamClient.searchWorkshop(
                appID: normalizedAppID,
                query: normalizedQuery,
                page: targetPage,
                sort: normalizedSort,
                cursor: requestCursor
            )
            browseItems = result.items
            browsePage = result.page
            browseHasNextPage = result.hasNextPage
            browseResultsAreStale = false
            if targetPage == 1 {
                browseCursorsByPage = [1: "*"]
            }
            if let nextCursor = result.nextCursor, !nextCursor.isEmpty {
                browseCursorsByPage[targetPage + 1] = nextCursor
            } else {
                browseCursorsByPage.removeValue(forKey: targetPage + 1)
            }
            let elapsedMs = Int(max(0, ProcessInfo.processInfo.systemUptime - requestStartedAt) * 1_000)
            SteamDiagnosticLog.shared.append(
                "Workshop browse request completed: trigger=\(trigger), appID=\(normalizedAppID), page=\(result.page), items=\(result.items.count), hasNextPage=\(result.hasNextPage), elapsedMs=\(elapsedMs)."
            )
            if result.items.isEmpty {
                browseError = "这一页没有解析到公开条目。Steam 页面结构或网络响应可能已变化；可改用工坊链接或 ID 查询。"
            } else {
                scheduleMissingSteamBrowsePreviews(
                    for: result.items,
                    appID: normalizedAppID,
                    page: result.page,
                    query: normalizedQuery,
                    sort: normalizedSort
                )
            }
        } catch {
            let elapsedMs = Int(max(0, ProcessInfo.processInfo.systemUptime - requestStartedAt) * 1_000)
            browseResultsAreStale = !browseItems.isEmpty
            browseError = "工坊搜索失败：\(error.localizedDescription)"
            SteamDiagnosticLog.shared.append(
                "Workshop browse request failed: trigger=\(trigger), appID=\(normalizedAppID), page=\(targetPage), elapsedMs=\(elapsedMs), retainingPreviousResults=\(browseResultsAreStale), error=\(SteamDiagnosticLog.describe(error))."
            )
        }
    }

    @MainActor
    private func scheduleMissingSteamBrowsePreviews(
        for items: [SteamWorkshopBrowseItem],
        appID expectedAppID: String,
        page expectedPage: Int,
        query expectedQuery: String,
        sort expectedSort: SteamWorkshopBrowseSort
    ) {
        guard let numericAppID = UInt32(expectedAppID) else { return }
        let missingIDs = items.filter { $0.previewURLs.isEmpty }.map(\.publishedFileID)
        guard !missingIDs.isEmpty else { return }

        let requestKey = [
            expectedAppID,
            String(expectedPage),
            expectedSort.rawValue,
            expectedQuery,
            missingIDs.joined(separator: ",")
        ].joined(separator: "|")
        guard steamBrowsePreviewLookupsInFlight.insert(requestKey).inserted else {
            SteamDiagnosticLog.shared.append(
                "Steam browse preview fallback skipped: reason=duplicate_in_flight, requested=\(missingIDs.count), page=\(expectedPage)."
            )
            return
        }
        SteamDiagnosticLog.shared.append(
            "Steam browse preview fallback scheduled: requested=\(missingIDs.count), page=\(expectedPage), queryLength=\(expectedQuery.count)."
        )

        Task { @MainActor in
            defer { steamBrowsePreviewLookupsInFlight.remove(requestKey) }
            var previews: [String: URL] = [:]
            do {
                previews = try await steamClient.fetchPreviewURLsFromSteamCM(
                    publishedFileIDs: missingIDs,
                    timeoutInterval: 12
                )
                SteamDiagnosticLog.shared.append(
                    "Steam browse preview primary via Steam CM: requested=\(missingIDs.count), resolved=\(previews.count)."
                )
                applySteamBrowsePreviews(
                    previews,
                    requestedIDs: missingIDs,
                    appID: expectedAppID,
                    page: expectedPage,
                    query: expectedQuery,
                    sort: expectedSort
                )
            } catch {
                SteamDiagnosticLog.shared.append(
                    "Steam browse preview Steam CM unavailable: requested=\(missingIDs.count), error=\(SteamDiagnosticLog.describe(error)); trying Steam Web API for missing IDs."
                )
            }

            guard discoverySource == .steam,
                  appID.trimmingCharacters(in: .whitespacesAndNewlines) == expectedAppID,
                  browsePage == expectedPage,
                  browseQuery.trimmingCharacters(in: .whitespacesAndNewlines) == expectedQuery,
                  browseSort == expectedSort else {
                SteamDiagnosticLog.shared.append(
                    "Steam browse preview fallback stopped: reason=result_set_changed, page=\(expectedPage)."
                )
                return
            }

            let stillMissingIDs = missingIDs.filter { previews[$0] == nil }
            if !stillMissingIDs.isEmpty {
                do {
                    let apiPreviews = try await steamClient.fetchPreviewURLs(
                        appID: numericAppID,
                        publishedFileIDs: stillMissingIDs
                    )
                    previews = SteamWorkshopClient.mergePreviewURLs(
                        primary: previews,
                        fallback: apiPreviews,
                        requestedIDs: missingIDs
                    )
                    applySteamBrowsePreviews(
                        previews,
                        requestedIDs: missingIDs,
                        appID: expectedAppID,
                        page: expectedPage,
                        query: expectedQuery,
                        sort: expectedSort
                    )
                    SteamDiagnosticLog.shared.append(
                        "Steam browse preview fallback via Steam Web API: requestedMissing=\(stillMissingIDs.count), resolved=\(apiPreviews.count), totalResolved=\(previews.count)."
                    )
                } catch {
                    SteamDiagnosticLog.shared.append(
                        "Steam browse preview Steam Web API fallback unavailable: missing=\(stillMissingIDs.count), error=\(SteamDiagnosticLog.describe(error))."
                    )
                }
            }
            SteamDiagnosticLog.shared.append(
                "Steam browse preview fallback completed: requested=\(missingIDs.count), resolved=\(previews.count), primary=steamCM."
            )
        }
    }

    @MainActor
    private func applySteamBrowsePreviews(
        _ previews: [String: URL],
        requestedIDs: [String],
        appID expectedAppID: String,
        page expectedPage: Int,
        query expectedQuery: String,
        sort expectedSort: SteamWorkshopBrowseSort
    ) {
        guard !previews.isEmpty,
              discoverySource == .steam,
              appID.trimmingCharacters(in: .whitespacesAndNewlines) == expectedAppID,
              browsePage == expectedPage,
              browseQuery.trimmingCharacters(in: .whitespacesAndNewlines) == expectedQuery,
              browseSort == expectedSort else {
            return
        }
        let requested = Set(requestedIDs)
        browseItems = browseItems.map { item in
            guard requested.contains(item.publishedFileID),
                  item.previewURLs.isEmpty,
                  let preview = previews[item.publishedFileID] else {
                return item
            }
            var updated = item
            updated.previewURL = preview
            return updated
        }
        SteamDiagnosticLog.shared.append(
            "Steam browse preview state applied: requested=\(requested.count), resolved=\(previews.count), page=\(expectedPage)."
        )
    }

    @MainActor
    private func searchSupplyStation(reset: Bool) async {
        await searchSupplyStation(page: reset ? 1 : supplyStationPage + 1)
    }

    @MainActor
    private func searchSupplyStation(page targetPage: Int) async {
        guard !isBrowsingSupplyStation else { return }
        let normalizedAppID = appID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let numericAppID = UInt32(normalizedAppID), numericAppID > 0, targetPage > 0 else {
            supplyStationError = "AppID 或页码无效。"
            return
        }
        // Keep the last successful page visible until the replacement request succeeds.
        // A transient 502 must not erase already loaded catalog data.
        if targetPage == 1 && supplyStationItems.isEmpty {
            supplyStationPage = 1
            supplyStationHasNextPage = false
        }
        isBrowsingSupplyStation = true
        supplyStationError = nil
        defer { isBrowsingSupplyStation = false }

        do {
            let result = try await supplyStationClient.fetchCatalog(
                appID: numericAppID,
                page: targetPage,
                pageSize: 30,
                sort: supplyStationSort,
                query: supplyStationQuery
            )
            let previousItems = supplyStationItems
            let refreshedItems = SupplyStationCatalogItem.preservingSteamPreviewURLs(
                in: result.items,
                from: previousItems
            )
            supplyStationItems = refreshedItems
            supplyStationPage = result.page ?? targetPage
            supplyStationHasNextPage = result.hasNextPage
            supplyStationResultsAreStale = false
            if result.items.isEmpty {
                supplyStationError = "补给站这一页没有返回可显示的条目。"
            } else {
                // Steam CM is preferred because this device has repeatedly resolved
                // all 30 previews there in under a second, while the Web API times out.
                // The Web API remains a fallback for IDs CM could not resolve.
                let previewFallbackIDs = SupplyStationCatalogItem.steamPreviewFallbackIDs(
                    for: refreshedItems
                )
                if previewFallbackIDs.isEmpty {
                    SteamDiagnosticLog.shared.append(
                        "Supply Station preview fallback skipped: all current items already have cached Steam previews."
                    )
                } else {
                    let querySnapshot = supplyStationQuery
                    let sortSnapshot = supplyStationSort
                    let pageSnapshot = result.page ?? targetPage
                    let previewRequestKey = [
                        String(numericAppID),
                        String(pageSnapshot),
                        sortSnapshot.rawValue,
                        querySnapshot,
                        previewFallbackIDs.joined(separator: ",")
                    ].joined(separator: "|")

                    if supplyStationPreviewLookupsInFlight.insert(previewRequestKey).inserted {
                        Task { @MainActor in
                            defer {
                                self.supplyStationPreviewLookupsInFlight.remove(previewRequestKey)
                            }

                            var previews: [String: URL] = [:]
                            do {
                                previews = try await steamClient.fetchPreviewURLsFromSteamCM(
                                    publishedFileIDs: previewFallbackIDs,
                                    timeoutInterval: 12
                                )
                                SteamDiagnosticLog.shared.append(
                                    "Supply Station preview primary via Steam CM: requested=\(previewFallbackIDs.count), resolved=\(previews.count)."
                                )
                            } catch {
                                SteamDiagnosticLog.shared.append(
                                    "Supply Station Steam CM preview primary unavailable: requested=\(previewFallbackIDs.count), error=\(SteamDiagnosticLog.describe(error)); trying Steam Web API for missing IDs."
                                )
                            }

                            self.applySupplyStationSteamPreviews(
                                previews,
                                requestedIDs: previewFallbackIDs,
                                appID: normalizedAppID,
                                page: pageSnapshot,
                                query: querySnapshot,
                                sort: sortSnapshot
                            )

                            let missingPreviewIDs = previewFallbackIDs.filter { previews[$0] == nil }
                            if !missingPreviewIDs.isEmpty {
                                do {
                                    let apiPreviews = try await steamClient.fetchPreviewURLs(
                                        appID: numericAppID,
                                        publishedFileIDs: missingPreviewIDs
                                    )
                                    previews = SteamWorkshopClient.mergePreviewURLs(
                                        primary: previews,
                                        fallback: apiPreviews,
                                        requestedIDs: previewFallbackIDs
                                    )
                                    self.applySupplyStationSteamPreviews(
                                        previews,
                                        requestedIDs: previewFallbackIDs,
                                        appID: normalizedAppID,
                                        page: pageSnapshot,
                                        query: querySnapshot,
                                        sort: sortSnapshot
                                    )
                                    SteamDiagnosticLog.shared.append(
                                        "Supply Station preview fallback via Steam Web API: requestedMissing=\(missingPreviewIDs.count), resolved=\(apiPreviews.count), totalResolved=\(previews.count)."
                                    )
                                } catch {
                                    SteamDiagnosticLog.shared.append(
                                        "Supply Station Steam Web API preview fallback unavailable: missing=\(missingPreviewIDs.count), error=\(SteamDiagnosticLog.describe(error))."
                                    )
                                }
                            }

                            SteamDiagnosticLog.shared.append(
                                "Supply Station preview fallback completed: requested=\(previewFallbackIDs.count), resolved=\(previews.count), primary=steamCM."
                            )
                        }
                    } else {
                        SteamDiagnosticLog.shared.append(
                            "Supply Station preview fallback skipped: reason=duplicate_in_flight, requested=\(previewFallbackIDs.count), page=\(pageSnapshot)."
                        )
                    }
                }
            }
        } catch {
            supplyStationResultsAreStale = !supplyStationItems.isEmpty
            supplyStationError = "补给站目录请求失败：\(error.localizedDescription)"
            SteamDiagnosticLog.shared.append("Supply Station catalog failed: \(SteamDiagnosticLog.describe(error)).")
        }
    }

    @MainActor
    private func applySupplyStationSteamPreviews(
        _ previews: [String: URL],
        requestedIDs: [String],
        appID expectedAppID: String,
        page expectedPage: Int,
        query expectedQuery: String,
        sort expectedSort: SupplyStationCatalogSort
    ) {
        guard !previews.isEmpty,
              appID.trimmingCharacters(in: .whitespacesAndNewlines) == expectedAppID,
              supplyStationPage == expectedPage,
              supplyStationQuery == expectedQuery,
              supplyStationSort == expectedSort else {
            return
        }
        let requested = Set(requestedIDs)
        supplyStationItems = supplyStationItems.map { item in
            guard requested.contains(item.publishedFileID),
                  item.steamPreviewURL == nil,
                  let preview = previews[item.publishedFileID] else {
                return item
            }
            var updated = item
            updated.steamPreviewURL = preview
            return updated
        }
        SteamDiagnosticLog.shared.append(
            "Supply Station preview state applied: requested=\(requested.count), resolved=\(previews.count), page=\(expectedPage)."
        )
    }

    @MainActor
    private func lookupSupplyStationItem(_ summary: SupplyStationCatalogItem) async {
        guard !isLookingUpSupplyStation else { return }
        guard let expectedAppID = UInt32(appID.trimmingCharacters(in: .whitespacesAndNewlines)),
              expectedAppID > 0,
              summary.appID == expectedAppID,
              SupplyStationDescriptor.isPositiveDecimal(summary.publishedFileID) else {
            supplyStationError = "补给站条目标识与当前 AppID 不匹配，已停止打开详情。"
            return
        }

        // Open immediately with the metadata already returned by the catalog.
        // The full item endpoint enriches the sheet asynchronously instead of blocking it.
        supplyStationDetailError = nil
        supplyStationDetails = summary
        isLookingUpSupplyStation = true
        defer { isLookingUpSupplyStation = false }

        do {
            let detail = try await supplyStationClient.fetchCatalogItem(
                appID: expectedAppID,
                publishedFileID: summary.publishedFileID
            )
            guard detail.appID == expectedAppID,
                  detail.publishedFileID == summary.publishedFileID else {
                throw SupplyStationAPIError.invalidResponse
            }
            guard supplyStationDetails?.appID == expectedAppID,
                  supplyStationDetails?.publishedFileID == summary.publishedFileID else {
                return
            }

            // Preserve the Steam preview already resolved for the catalog row.
            // The detail endpoint refreshes Supply Station metadata but may omit this
            // display-only field, so opening the sheet must not discard a valid cache.
            let detailWithCachedPreview = SupplyStationCatalogItem.preservingSteamPreviewURLs(
                in: [detail],
                from: [summary]
            ).first ?? detail
            supplyStationDetails = detailWithCachedPreview
            supplyStationDetailError = nil

            if let cachedPreview = detailWithCachedPreview.steamPreviewURL {
                SteamDiagnosticLog.shared.append(
                    "Supply Station detail preview reused from catalog cache: PublishedFileID=\(detailWithCachedPreview.publishedFileID), host=\(cachedPreview.host ?? "unknown")."
                )
            } else {
                // Only query Steam when neither the catalog nor the detail response
                // already supplied a usable Steam preview URL. Match the catalog path:
                // anonymous Steam CM first, public Web API only for missing CM data.
                let publishedFileID = detailWithCachedPreview.publishedFileID
                Task { @MainActor in
                    var preview: URL?
                    do {
                        let cmPreviews = try await steamClient.fetchPreviewURLsFromSteamCM(
                            publishedFileIDs: [publishedFileID],
                            timeoutInterval: 20
                        )
                        preview = cmPreviews[publishedFileID]
                        SteamDiagnosticLog.shared.append(
                            "Supply Station detail Steam CM primary preview: PublishedFileID=\(publishedFileID), resolved=\(preview == nil ? 0 : 1)."
                        )
                    } catch {
                        SteamDiagnosticLog.shared.append(
                            "Supply Station detail Steam CM preview primary unavailable: PublishedFileID=\(publishedFileID), error=\(SteamDiagnosticLog.describe(error)); trying Steam Web API fallback."
                        )
                    }

                    if preview == nil {
                        do {
                            let apiPreviews = try await steamClient.fetchPreviewURLs(
                                appID: expectedAppID,
                                publishedFileIDs: [publishedFileID]
                            )
                            preview = apiPreviews[publishedFileID]
                            SteamDiagnosticLog.shared.append(
                                "Supply Station detail Steam Web API fallback preview: PublishedFileID=\(publishedFileID), resolved=\(preview == nil ? 0 : 1)."
                            )
                        } catch {
                            SteamDiagnosticLog.shared.append(
                                "Supply Station detail Steam Web API preview fallback unavailable: PublishedFileID=\(publishedFileID), error=\(SteamDiagnosticLog.describe(error))."
                            )
                        }
                    }

                    guard let preview,
                          var activeDetail = supplyStationDetails,
                          activeDetail.appID == expectedAppID,
                          activeDetail.publishedFileID == publishedFileID else {
                        return
                    }
                    activeDetail.steamPreviewURL = preview
                    supplyStationDetails = activeDetail
                }
            }
        } catch {
            guard supplyStationDetails?.appID == expectedAppID,
                  supplyStationDetails?.publishedFileID == summary.publishedFileID else {
                return
            }
            supplyStationDetailError = "详情补充失败，当前仍显示搜索结果中的信息：\(error.localizedDescription)"
            SteamDiagnosticLog.shared.append(
                "Supply Station detail refresh failed: appID=\(expectedAppID), publishedFileID=\(summary.publishedFileID), error=\(SteamDiagnosticLog.describe(error))."
            )
        }
    }

    @MainActor
    private func lookupItem(preferredSummary: String? = nil) async {
        guard let normalizedID = normalizedPublishedFileID else {
            statusMessage = "请输入有效的 Steam 工坊条目 ID 或 steamcommunity.com 工坊链接。"
            return
        }
        let requestedAppID = appID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let numericAppID = UInt32(requestedAppID), numericAppID > 0 else {
            statusMessage = "请输入有效的游戏 AppID。"
            return
        }

        // Normalize only the manual input field. Opening a result row uses the
        // explicit-identity overload below and never rewrites either search field.
        publishedFileID = normalizedID
        await lookupItem(
            appID: String(numericAppID),
            publishedFileID: normalizedID,
            preferredSummary: preferredSummary
        )
    }

    @MainActor
    private func lookupItem(
        appID requestedAppID: String,
        publishedFileID requestedPublishedFileID: String,
        preferredSummary: String? = nil
    ) async {
        guard !isLookingUp else { return }
        let trimmedAppID = requestedAppID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let numericAppID = UInt32(trimmedAppID), numericAppID > 0,
              let normalizedID = SteamWorkshopItemInput.publishedFileID(from: requestedPublishedFileID) else {
            statusMessage = "Steam 工坊条目标识无效，未打开详情。"
            return
        }

        let lookupAppID = String(numericAppID)
        let lookupStartedAt = ProcessInfo.processInfo.systemUptime
        let browseSummary = browseItems.first {
            $0.appID == lookupAppID && $0.publishedFileID == normalizedID
        }
        let presentsBrowseSummaryImmediately = browseSummary != nil
        isLookingUp = true
        itemDetailLookupError = nil
        if let browseSummary {
            itemDetails = SteamWorkshopItemDetails(
                appID: lookupAppID,
                publishedFileID: normalizedID,
                title: browseSummary.title,
                fileName: "Workshop-\(normalizedID).bin",
                summary: preferredSummary ?? browseSummary.description,
                fileURL: nil,
                previewURL: browseSummary.previewURL,
                fileSize: nil,
                hcontentFile: nil,
                consumerAppID: nil,
                timeUpdated: nil,
                requiredItems: nil
            )
            SteamDiagnosticLog.shared.append(
                "Workshop detail sheet opened from browse summary immediately: appID=\(lookupAppID), PublishedFileID=\(normalizedID), summaryCharacters=\((preferredSummary ?? browseSummary.description).count)."
            )
        } else {
            itemDetails = nil
        }
        downloadedURL = nil
        downloadedDepotURLs = []
        statusMessage = nil
        defer { isLookingUp = false }

        SteamDiagnosticLog.shared.append("Lookup: started for AppID=\(lookupAppID), PublishedFileID=\(normalizedID).")
        do {
            let resolvedDetails = try await steamClient.fetchDetails(
                appID: lookupAppID,
                publishedFileID: normalizedID,
                preferredSummary: preferredSummary
            )
            if presentsBrowseSummaryImmediately {
                guard itemDetails?.appID == lookupAppID,
                      itemDetails?.publishedFileID == normalizedID else {
                    SteamDiagnosticLog.shared.append(
                        "Steam detail lookup result discarded because its detail sheet was dismissed: appID=\(lookupAppID), PublishedFileID=\(normalizedID)."
                    )
                    return
                }
            }
            itemDetails = resolvedDetails
            itemDetailLookupError = nil
            let elapsedMs = Int((ProcessInfo.processInfo.systemUptime - lookupStartedAt) * 1_000)
            SteamDiagnosticLog.shared.append("Steam detail lookup succeeded: elapsedMs=\(elapsedMs).")
            if let details = itemDetails {
                let requestedAppIDValue = UInt32(details.appID)
                let consumerAppID = details.consumerAppID
                let manifestID = details.manifestID
                SteamDiagnosticLog.shared.append(
                    "Workshop UGC mapping: requestedAppID=\(details.appID), consumerAppID=\(consumerAppID.map(String.init) ?? "missing"), appIDMatchesConsumer=\(requestedAppIDValue != nil && requestedAppIDValue == consumerAppID), hcontentFilePresent=\(details.hcontentFile != nil), manifestIDValid=\(manifestID != nil), directFileURLAvailable=\(details.fileURL != nil)."
                )
            }
            if !isDownloading {
                statusMessage = "查询成功。可直接下载，或加入等待队列。"
            }
        } catch {
            let elapsedMs = Int((ProcessInfo.processInfo.systemUptime - lookupStartedAt) * 1_000)
            itemDetailLookupError = error.localizedDescription
            SteamDiagnosticLog.shared.append("Lookup: failed after \(elapsedMs)ms: \(SteamDiagnosticLog.describe(error)).")
            statusMessage = error.localizedDescription
        }
    }

    private func steamWorkshopURL(_ publishedFileID: String) -> URL? {
        guard let numericID = UInt64(publishedFileID), numericID > 0 else { return nil }
        var components = URLComponents(string: "https://steamcommunity.com/sharedfiles/filedetails/")!
        components.queryItems = [
            URLQueryItem(name: "id", value: String(numericID)),
            URLQueryItem(name: "l", value: "schinese")
        ]
        return components.url
    }

    private func prerequisiteKey(appID: String, publishedFileID: String) -> String {
        "\(appID):\(publishedFileID)"
    }

    @MainActor
    private func requestWorkshopDownload(
        _ parent: PreparedWorkshopDownload,
        requiredItems: [SteamWorkshopRequiredItem]?
    ) {
        guard prerequisiteCheckingKey == nil, prerequisitePreparationKey == nil else {
            statusMessage = "正在检查或准备另一项 Mod 的前置下载任务。"
            return
        }
        prerequisiteCheckingKey = parent.key
        Task { @MainActor in
            await evaluatePrerequisites(requiredItems, for: parent)
        }
    }

    @MainActor
    private func evaluatePrerequisites(
        _ requiredItems: [SteamWorkshopRequiredItem]?,
        for parent: PreparedWorkshopDownload
    ) async {
        defer {
            if prerequisiteCheckingKey == parent.key { prerequisiteCheckingKey = nil }
        }
        let prerequisiteGraphStartedAt = ProcessInfo.processInfo.systemUptime
        let prerequisiteGraphTotalTimeout: TimeInterval = 60
        let resolvedRequiredItems: [SteamWorkshopRequiredItem]?
        if let requiredItems {
            resolvedRequiredItems = requiredItems
        } else {
            let htmlTimeout: TimeInterval = parent.source == .supplyStation ? 15 : 25
            let totalTimeout: TimeInterval = 35
            let remainingGraphBudget = max(
                0,
                prerequisiteGraphTotalTimeout
                    - (ProcessInfo.processInfo.systemUptime - prerequisiteGraphStartedAt)
            )
            resolvedRequiredItems = await steamClient.fetchRequiredItems(
                publishedFileID: parent.publishedFileID,
                timeoutInterval: min(htmlTimeout, max(1, remainingGraphBudget)),
                retryDelays: [2],
                totalTimeoutInterval: min(totalTimeout, remainingGraphBudget)
            )
        }
        guard let requiredItems = resolvedRequiredItems else {
            prerequisitePrompt = WorkshopPrerequisitePrompt(
                parent: parent,
                requiredItems: [],
                missingItems: [],
                queuedItems: [],
                unresolvedItems: [],
                localAvailabilityVerified: false,
                unavailableReason: "Steam CM 与 Steam Community 页面均未能提供可验证的前置清单。无法据此断定该 Mod 没有前置项目。"
            )
            SteamDiagnosticLog.shared.append(
                "Workshop prerequisite check: unavailable from all sources, appID=\(parent.appID), PublishedFileID=\(parent.publishedFileID), source=\(parent.source.rawValue)."
            )
            return
        }
        guard !requiredItems.isEmpty else {
            prerequisitePrompt = WorkshopPrerequisitePrompt(
                parent: parent,
                requiredItems: [],
                missingItems: [],
                queuedItems: [],
                unresolvedItems: [],
                localAvailabilityVerified: true,
                unavailableReason: nil
            )
            SteamDiagnosticLog.shared.append(
                "Workshop prerequisite check: verified empty RequiredItems list, appID=\(parent.appID), PublishedFileID=\(parent.publishedFileID), source=\(parent.source.rawValue)."
            )
            return
        }
        guard let documentsDirectory = try? FileManager.default.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        ) else {
            prerequisitePrompt = WorkshopPrerequisitePrompt(
                parent: parent,
                requiredItems: requiredItems,
                missingItems: [],
                queuedItems: [],
                unresolvedItems: [],
                localAvailabilityVerified: false,
                unavailableReason: "无法访问本地下载目录，因此不能核实哪些前置 Mod 已经下载。"
            )
            return
        }

        do {
            let prerequisiteClient = steamClient
            let useFastPrerequisiteTimeout = parent.source == .supplyStation
            let prerequisiteHTMLTimeout: TimeInterval = useFastPrerequisiteTimeout ? 15 : 25
            let prerequisiteTotalTimeout: TimeInterval = useFastPrerequisiteTimeout ? 25 : 35
            let prerequisiteRetryDelays: [UInt64] = [2]
            let graphRemainingBudget = max(
                0,
                prerequisiteGraphTotalTimeout
                    - (ProcessInfo.processInfo.systemUptime - prerequisiteGraphStartedAt)
            )
            let graph = try await WorkshopPrerequisiteGraphExpander.expand(
                rootPublishedFileID: parent.publishedFileID,
                initialItems: requiredItems,
                maximumDepth: 8,
                maximumItems: 100,
                maximumConcurrentRequests: 4,
                totalTimeoutInterval: graphRemainingBudget
            ) { dependencyID, remainingBudget in
                let boundedRequestBudget = min(prerequisiteTotalTimeout, remainingBudget)
                guard boundedRequestBudget >= 1 else { return nil }
                return await prerequisiteClient.fetchRequiredItems(
                    publishedFileID: dependencyID,
                    timeoutInterval: min(prerequisiteHTMLTimeout, boundedRequestBudget),
                    retryDelays: prerequisiteRetryDelays,
                    totalTimeoutInterval: boundedRequestBudget
                )
            }
            let graphElapsedMilliseconds = max(
                0,
                Int((ProcessInfo.processInfo.systemUptime - prerequisiteGraphStartedAt) * 1_000)
            )
            let resolution = DownloadPrerequisiteResolver.resolve(
                requiredItems: graph.orderedItems,
                appID: parent.appID,
                source: parent.source,
                historyEntries: downloadHistory,
                taskRecords: downloadTasks,
                documentsDirectory: documentsDirectory
            )
            SteamDiagnosticLog.shared.append(
                "Workshop prerequisite graph: appID=\(parent.appID), PublishedFileID=\(parent.publishedFileID), discovered=\(graph.orderedItems.count), unresolved=\(graph.unresolvedItems.count), missing=\(resolution.missingItems.count), queued=\(resolution.queuedItems.count), deadlineReached=\(graph.deadlineReached), elapsedMs=\(graphElapsedMilliseconds), source=\(parent.source.rawValue)."
            )

            let graphUnavailableReason: String?
            if graph.unresolvedItems.isEmpty {
                graphUnavailableReason = nil
            } else if graph.deadlineReached {
                graphUnavailableReason = "前置依赖检查达到 60 秒总时限。已保留已经确认的前置项目；尚未查询的下一层依赖已标为未核实，不能视为没有前置。"
            } else {
                graphUnavailableReason = "部分前置项目的下一层依赖清单不可验证。选择继续只会下载已知前置，不能保证与 Steam 的完整“全部订阅”完全一致。"
            }

            prerequisitePrompt = WorkshopPrerequisitePrompt(
                parent: parent,
                requiredItems: graph.orderedItems,
                missingItems: resolution.missingItems,
                queuedItems: resolution.queuedItems,
                unresolvedItems: graph.unresolvedItems,
                localAvailabilityVerified: true,
                unavailableReason: graphUnavailableReason
            )
        } catch {
            prerequisitePrompt = WorkshopPrerequisitePrompt(
                parent: parent,
                requiredItems: requiredItems,
                missingItems: [],
                queuedItems: [],
                unresolvedItems: [],
                localAvailabilityVerified: false,
                unavailableReason: "前置依赖展开未完成：\(error.localizedDescription)"
            )
        }
    }
    @MainActor
    private func continueWithCurrentDownload(_ prompt: WorkshopPrerequisitePrompt) {
        prerequisitePrompt = nil

        let missingIDs = Set(prompt.missingItems.map(\.publishedFileID))
        let queuedIDs = Set(prompt.queuedItems.map(\.publishedFileID))
        let locallyAvailableIDs = prompt.localAvailabilityVerified
            ? Set(prompt.requiredItems.map(\.publishedFileID).filter {
                !missingIDs.contains($0) && !queuedIDs.contains($0)
            })
            : Set<String>()

        let plan = WorkshopPrerequisiteDownloadPlan(
            id: UUID(),
            parent: prompt.parent,
            requiredItems: prompt.requiredItems,
            locallyAvailableIDs: locallyAvailableIDs,
            skippedIDs: missingIDs,
            unresolvedIDs: Set(prompt.unresolvedItems.map(\.publishedFileID)),
            localAvailabilityVerified: prompt.localAvailabilityVerified,
            unavailableReason: prompt.unavailableReason
        )
        recordPrerequisiteDownloadPlan(plan)

        guard enqueuePreparedDownload(prompt.parent) else {
            dismissPrerequisiteDownloadPlan(plan.id)
            statusMessage = "当前 Mod 未能加入下载队列，请检查任务状态保存错误。"
            return
        }

        if !missingIDs.isEmpty {
            statusMessage = "你选择只下载当前 Mod；\(missingIDs.count) 个缺失前置本次会跳过。"
        } else if prompt.requiredItems.isEmpty && prompt.localAvailabilityVerified {
            statusMessage = "前置检查已完成：Steam 页面未声明必需前置。当前 Mod 已加入下载队列。"
        } else {
            statusMessage = "前置检查结果已确认；当前 Mod 已加入下载队列。"
        }
    }

    private func recordPrerequisiteDownloadPlan(_ plan: WorkshopPrerequisiteDownloadPlan) {
        prerequisiteDownloadPlans.removeAll {
            $0.parent.source == plan.parent.source
                && $0.parent.appID == plan.parent.appID
                && $0.parent.publishedFileID == plan.parent.publishedFileID
        }
        prerequisiteDownloadPlans.append(plan)
        if prerequisiteDownloadPlans.count > 10 {
            prerequisiteDownloadPlans.removeFirst(prerequisiteDownloadPlans.count - 10)
        }
        persistPrerequisiteDownloadPlans()
    }

    private func dismissPrerequisiteDownloadPlan(_ id: UUID) {
        prerequisiteDownloadPlans.removeAll { $0.id == id }
        persistPrerequisiteDownloadPlans()
    }

    private func loadPrerequisiteDownloadPlans() {
        do {
            prerequisiteDownloadPlans = try prerequisitePlanStore.load().map { record in
                WorkshopPrerequisiteDownloadPlan(
                    id: record.id,
                    parent: PreparedWorkshopDownload(
                        source: record.parentSource,
                        sourceItemID: record.parentSourceItemID,
                        title: record.parentTitle,
                        appID: record.parentAppID,
                        publishedFileID: record.parentPublishedFileID,
                        method: record.parentMethod
                    ),
                    requiredItems: record.requiredItems.map {
                        SteamWorkshopRequiredItem(publishedFileID: $0.publishedFileID, title: $0.title)
                    },
                    locallyAvailableIDs: record.locallyAvailableIDs,
                    skippedIDs: record.skippedIDs,
                    unresolvedIDs: record.unresolvedIDs,
                    localAvailabilityVerified: record.localAvailabilityVerified,
                    unavailableReason: record.unavailableReason
                )
            }
            prerequisitePlanStoreError = nil
        } catch {
            prerequisitePlanStoreError = error.localizedDescription
            prerequisiteDownloadPlans = []
        }
    }

    private func persistPrerequisiteDownloadPlans() {
        let records = prerequisiteDownloadPlans.map { plan in
            PersistedPrerequisiteDownloadPlan(
                id: plan.id,
                parentSource: plan.parent.source,
                parentSourceItemID: plan.parent.sourceItemID,
                parentTitle: plan.parent.title,
                parentAppID: plan.parent.appID,
                parentPublishedFileID: plan.parent.publishedFileID,
                parentMethod: plan.parent.method,
                requiredItems: plan.requiredItems.map {
                    PersistedPrerequisiteDownloadItem(publishedFileID: $0.publishedFileID, title: $0.title)
                },
                locallyAvailableIDs: plan.locallyAvailableIDs,
                skippedIDs: plan.skippedIDs,
                unresolvedIDs: plan.unresolvedIDs,
                localAvailabilityVerified: plan.localAvailabilityVerified,
                unavailableReason: plan.unavailableReason
            )
        }
        do {
            try prerequisitePlanStore.save(records)
            prerequisitePlanStoreError = nil
        } catch {
            prerequisitePlanStoreError = error.localizedDescription
        }
    }

    private func latestTaskRecord(
        source: WorkshopSourceKind,
        appID: String,
        publishedFileID: String
    ) -> DownloadTaskRecord? {
        downloadTasks
            .filter {
                $0.source == source
                    && $0.appID == appID
                    && $0.publishedFileID == publishedFileID
            }
            .max { $0.updatedAt < $1.updatedAt }
    }

    private func prerequisitePlanParent(
        for record: DownloadTaskRecord
    ) -> WorkshopPrerequisiteDownloadPlan? {
        prerequisiteDownloadPlans.last {
            $0.parent.source == record.source
                && $0.parent.appID == record.appID
                && $0.parent.publishedFileID == record.publishedFileID
        }
    }

    private func isTrackedPrerequisiteTask(_ record: DownloadTaskRecord) -> Bool {
        guard let publishedFileID = record.publishedFileID else { return false }
        return prerequisiteDownloadPlans.contains { plan in
            plan.parent.source == record.source
                && plan.parent.appID == record.appID
                && publishedFileID != plan.parent.publishedFileID
                && plan.requiredItems.contains { $0.publishedFileID == publishedFileID }
        }
    }

    private func prerequisitePlanResultMessage(
        _ plan: WorkshopPrerequisiteDownloadPlan,
        parentOutcome: String
    ) -> String {
        var lines = [
            plan.parent.title,
            "当前 Mod：\(parentOutcome)"
        ]

        if plan.requiredItems.isEmpty {
            lines.append(
                plan.localAvailabilityVerified
                    ? "前置检查：Steam 页面未声明必需前置。"
                    : "前置检查：未能核实。"
            )
        } else {
            lines.append("前置结果：")
            for item in plan.requiredItems {
                let status: String
                if plan.locallyAvailableIDs.contains(item.publishedFileID) {
                    status = "此前已在本地，文件存在"
                } else if plan.skippedIDs.contains(item.publishedFileID) {
                    status = "本次选择跳过"
                } else if let task = latestTaskRecord(
                    source: plan.parent.source,
                    appID: plan.parent.appID,
                    publishedFileID: item.publishedFileID
                ) {
                    switch task.status {
                    case .queued: status = "等待下载"
                    case .running: status = "正在下载"
                    case .completed: status = "本次下载完成"
                    case .failed: status = "下载失败"
                    case .cancelled: status = "已取消"
                    case .interrupted: status = "已中断"
                    }
                } else {
                    status = plan.localAvailabilityVerified ? "未加入队列" : "状态未核实"
                }
                lines.append("• \(item.title)：\(status)")
            }
        }

        if let warning = plan.unavailableReason, !warning.isEmpty {
            lines.append("提示：\(warning)")
        }
        lines.append("完整流程状态可在“下载”页的“前置下载流程”中查看。")
        return lines.joined(separator: "\n")
    }

    private func enqueuePreparedDownload(_ request: PreparedWorkshopDownload) -> Bool {
        let alreadyQueued = downloadTasks.contains { task in
            task.source == request.source
                && task.appID == request.appID
                && task.publishedFileID == request.publishedFileID
                && (request.method != .steamPipe
                    || (task.steamBranch == request.steamBranch
                        && task.steamManifestID == request.steamManifestID))
                && (task.status == .queued || task.status == .running)
        }
        if alreadyQueued {
            return true
        }
        return enqueueDownloadTask(
            source: request.source,
            sourceItemID: request.sourceItemID,
            title: request.title,
            appID: request.appID,
            publishedFileID: request.publishedFileID,
            method: request.method,
            steamBranch: request.steamBranch,
            steamManifestID: request.steamManifestID
        )
    }

    @MainActor
    private func queueMissingPrerequisitesAndCurrent(_ prompt: WorkshopPrerequisitePrompt) {
        prerequisitePrompt = nil
        guard prerequisitePreparationKey == nil else { return }
        prerequisitePreparationKey = prompt.parent.key
        taskStoreError = nil

        Task { @MainActor in
            do {
                var preparedByID: [String: PreparedWorkshopDownload] = [:]

                // Prepare every dependency that is currently neither downloaded nor queued.
                guard let documentsDirectory = try? FileManager.default.url(
                    for: .documentDirectory,
                    in: .userDomainMask,
                    appropriateFor: nil,
                    create: false
                ) else {
                    throw WorkshopPrerequisitePreparationError.localStorageUnavailable
                }
                let initialResolution = DownloadPrerequisiteResolver.resolve(
                    requiredItems: prompt.requiredItems,
                    appID: prompt.parent.appID,
                    source: prompt.parent.source,
                    historyEntries: downloadHistory,
                    taskRecords: downloadTasks,
                    documentsDirectory: documentsDirectory
                )
                for required in initialResolution.missingItems {
                    preparedByID[required.publishedFileID] = try await preparePrerequisiteDownload(
                        required,
                        for: prompt.parent
                    )
                }

                // Re-check after network lookups: an item may have completed while details were fetched.
                let latestResolution = DownloadPrerequisiteResolver.resolve(
                    requiredItems: prompt.requiredItems,
                    appID: prompt.parent.appID,
                    source: prompt.parent.source,
                    historyEntries: downloadHistory,
                    taskRecords: downloadTasks,
                    documentsDirectory: documentsDirectory
                )
                let missingIDs = Set(latestResolution.missingItems.map(\.publishedFileID))
                let queuedIDs = Set(latestResolution.queuedItems.map(\.publishedFileID))
                let locallyAvailableIDs = Set(prompt.requiredItems.map(\.publishedFileID).filter {
                    !missingIDs.contains($0) && !queuedIDs.contains($0)
                })
                let plan = WorkshopPrerequisiteDownloadPlan(
                    id: UUID(),
                    parent: prompt.parent,
                    requiredItems: prompt.requiredItems,
                    locallyAvailableIDs: locallyAvailableIDs,
                    skippedIDs: [],
                    unresolvedIDs: Set(prompt.unresolvedItems.map(\.publishedFileID)),
                    localAvailabilityVerified: prompt.localAvailabilityVerified,
                    unavailableReason: prompt.unavailableReason
                )
                recordPrerequisiteDownloadPlan(plan)

                for required in latestResolution.missingItems {
                    let prepared: PreparedWorkshopDownload
                    if let cached = preparedByID[required.publishedFileID] {
                        prepared = cached
                    } else {
                        // A previously queued prerequisite may have failed during preflight.
                        prepared = try await preparePrerequisiteDownload(required, for: prompt.parent)
                    }
                    guard enqueuePreparedDownload(prepared) else {
                        throw WorkshopPrerequisitePreparationError.queueWriteFailed
                    }
                }

                guard enqueuePreparedDownload(prompt.parent) else {
                    throw WorkshopPrerequisitePreparationError.queueWriteFailed
                }
                statusMessage = latestResolution.missingItems.isEmpty
                    ? "前置检查结果已确认；当前 Mod 已加入下载队列。"
                    : "下载流程已加入队列：先处理 \(latestResolution.missingItems.count) 个缺失前置，再下载当前 Mod。"
            } catch {
                let reason = "「\(prompt.parent.source.displayName)」来源无法准备其中一个前置 Mod。当前 Mod 尚未加入队列。\n\(error.localizedDescription)"
                prerequisitePrompt = WorkshopPrerequisitePrompt(
                    parent: prompt.parent,
                    requiredItems: prompt.requiredItems,
                    missingItems: prompt.missingItems,
                    queuedItems: prompt.queuedItems,
                    unresolvedItems: prompt.unresolvedItems,
                    localAvailabilityVerified: prompt.localAvailabilityVerified,
                    unavailableReason: reason
                )
                statusMessage = "前置 Mod 下载任务准备失败；当前 Mod 尚未加入队列。"
                SteamDiagnosticLog.shared.append(
                    "Workshop prerequisite queue preparation failed: appID=\(prompt.parent.appID), PublishedFileID=\(prompt.parent.publishedFileID), error=\(SteamDiagnosticLog.describe(error))."
                )
            }
            prerequisitePreparationKey = nil
        }
    }

    private func preparePrerequisiteDownload(
        _ required: SteamWorkshopRequiredItem,
        for parent: PreparedWorkshopDownload
    ) async throws -> PreparedWorkshopDownload {
        switch parent.source {
        case .supplyStation:
            guard let appID = UInt32(parent.appID), appID > 0 else {
                throw WorkshopPrerequisitePreparationError.unsupportedSource
            }
            // Validate the prerequisite against the selected provider before queueing it.
            // A Steam RequiredItems ID alone does not prove Supply Station hosts this item.
            let descriptor = try await supplyStationClient.fetchDescriptor(
                appID: appID,
                publishedFileID: required.publishedFileID
            )
            return PreparedWorkshopDownload(
                source: .supplyStation,
                sourceItemID: required.publishedFileID,
                title: descriptor.source.title.isEmpty ? required.title : descriptor.source.title,
                appID: parent.appID,
                publishedFileID: required.publishedFileID,
                method: .other
            )

        case .steamAnonymous:
            let details = try await steamClient.fetchDetails(
                appID: parent.appID,
                publishedFileID: required.publishedFileID
            )
            let method: DownloadHistoryMethod
            if details.fileURL != nil {
                method = .directFile
            } else if details.manifestID != nil, details.consumerAppID != nil {
                method = .steamPipe
            } else {
                throw WorkshopPrerequisitePreparationError.downloadMethodUnavailable(required.title)
            }
            return PreparedWorkshopDownload(
                source: .steamAnonymous,
                sourceItemID: details.publishedFileID,
                title: details.title,
                appID: details.appID,
                publishedFileID: details.publishedFileID,
                method: method
            )

        case .importedFile:
            throw WorkshopPrerequisitePreparationError.unsupportedSource
        }
    }

    @MainActor
    private func startSupplyStationDownload(_ item: SupplyStationCatalogItem) {
        guard let appID = item.appID, appID > 0,
              SupplyStationDescriptor.isPositiveDecimal(item.publishedFileID) else {
            statusMessage = "补给站条目标识无效，未创建下载任务。"
            return
        }
        let parent = PreparedWorkshopDownload(
            source: .supplyStation,
            sourceItemID: item.publishedFileID,
            title: item.title,
            appID: String(appID),
            publishedFileID: item.publishedFileID,
            method: .other
        )
        guard prerequisiteCheckingKey == nil, prerequisitePreparationKey == nil else {
            statusMessage = "正在检查或准备另一项 Mod 的前置下载任务。"
            return
        }
        requestWorkshopDownload(parent, requiredItems: nil)
    }

    @MainActor
    private func startSupplyStationDownload(_ item: SteamWorkshopItemDetails) {
        requestWorkshopDownload(
            PreparedWorkshopDownload(
                source: .supplyStation,
                sourceItemID: item.publishedFileID,
                title: item.title,
                appID: item.appID,
                publishedFileID: item.publishedFileID,
                method: .other
            ),
            requiredItems: item.requiredItems
        )
    }

    @MainActor
    private func startWorkshopDepotDownload(_ item: SteamWorkshopItemDetails) {
        guard !isResolvingSteamWorkshopVersions else { return }
        Task { @MainActor in
            await resolveSteamWorkshopVersions(for: item)
        }
    }

    @MainActor
    private func resolveSteamWorkshopVersions(for item: SteamWorkshopItemDetails) async {
        guard let appID = UInt32(item.appID),
              let consumerAppID = item.consumerAppID,
              let publishedFileID = UInt64(item.publishedFileID),
              publishedFileID > 0 else {
            statusMessage = "Steam 条目信息不完整，无法解析可下载版本。"
            return
        }

        isResolvingSteamWorkshopVersions = true
        defer { isResolvingSteamWorkshopVersions = false }

        var itemInfo: SteamCMPublishedFileItemInfo?
        var changeHistory: [SteamCMPublishedFileChangeSnapshot] = []
        var warnings: [String] = []

        do {
            itemInfo = try await steamCMClient.requestWorkshopAuthorSnapshots(
                appID: appID,
                publishedFileID: publishedFileID
            )
        } catch {
            warnings.append("作者快照查询失败：\(error.localizedDescription)")
        }

        if itemInfo?.authorSnapshots.isEmpty != false {
            do {
                changeHistory = try await steamCMClient.requestWorkshopChangeHistory(
                    publishedFileID: publishedFileID
                )
            } catch {
                warnings.append("保存的更新历史查询失败：\(error.localizedDescription)")
            }
        }

        var appBranches: [SteamAppBetaBranch] = []
        do {
            let metadata = try await steamCMClient.requestWorkshopDepotMetadata(appID: consumerAppID)
            appBranches = metadata.appBranches
        } catch {
            warnings.append("Steam 游戏分支列表查询失败：\(error.localizedDescription)")
        }

        let resolution = SteamWorkshopManifestResolver.resolve(
            itemInfo: itemInfo,
            changeHistory: changeHistory,
            appBranches: appBranches,
            currentManifestID: item.manifestID
        )
        guard !resolution.candidates.isEmpty else {
            statusMessage = warnings.isEmpty
                ? "Steam 没有提供可匹配的作者快照或当前 Manifest，暂不能下载。"
                : "版本解析未完成，且 Steam 未提供可用的默认 Manifest。\(warnings.joined(separator: "；"))"
            return
        }

        steamWorkshopVersionSelection = SteamWorkshopVersionSelection(
            item: item,
            resolution: resolution,
            warning: warnings.isEmpty ? nil : warnings.joined(separator: "；")
        )
        SteamDiagnosticLog.shared.append(
            "Workshop version resolution: appID=\(item.appID), PublishedFileID=\(publishedFileID), candidates=\(resolution.candidates.count), unmatchedSnapshots=\(resolution.unmatchedSnapshotCount), unverifiedRanges=\(resolution.unverifiedRangeCount), source=\(resolution.usedChangeHistoryFallback ? "change_history" : "author_snapshot"), appBranchCount=\(appBranches.count)."
        )
    }

    @MainActor
    private func startWorkshopDepotDownload(
        _ item: SteamWorkshopItemDetails,
        candidate: SteamWorkshopManifestCandidate
    ) {
        steamWorkshopVersionSelection = nil
        requestWorkshopDownload(
            PreparedWorkshopDownload(
                source: .steamAnonymous,
                sourceItemID: item.publishedFileID,
                title: item.title,
                appID: item.appID,
                publishedFileID: item.publishedFileID,
                method: .steamPipe,
                steamBranch: candidate.branch,
                steamManifestID: candidate.manifestID
            ),
            requiredItems: item.requiredItems
        )
    }

    @MainActor
    private func startDirectDownload(_ item: SteamWorkshopItemDetails) {
        requestWorkshopDownload(
            PreparedWorkshopDownload(
                source: .steamAnonymous,
                sourceItemID: item.publishedFileID,
                title: item.title,
                appID: item.appID,
                publishedFileID: item.publishedFileID,
                method: .directFile
            ),
            requiredItems: item.requiredItems
        )
    }

}

private struct PreparedWorkshopDownload {
    let source: WorkshopSourceKind
    let sourceItemID: String
    let title: String
    let appID: String
    let publishedFileID: String
    let method: DownloadHistoryMethod
    var steamBranch: String? = nil
    var steamManifestID: UInt64? = nil

    var key: String {
        "\(appID):\(publishedFileID)"
    }
}

private struct SteamQRLoginSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var challenge: SteamCMQRCodeAuthChallenge?
    @State private var qrImage: UIImage?
    @State private var isStarting = true
    @State private var statusText = "正在连接 Steam 认证服务…"
    @State private var errorMessage: String?
    @State private var rememberOnThisDevice = false

    let onAuthenticated: (SteamCMAccountSession) -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                if let qrImage {
                    Image(uiImage: qrImage)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 250, maxHeight: 250)
                        .padding(12)
                        .background(.white, in: RoundedRectangle(cornerRadius: 16))
                        .accessibilityLabel("Steam 登录二维码")
                } else if isStarting {
                    ProgressView()
                        .controlSize(.large)
                        .frame(height: 250)
                }

                Text(statusText)
                    .font(.headline)
                    .multilineTextAlignment(.center)

                Text("请打开 Steam 手机 App，进入 Steam Guard，使用扫码功能确认登录。只扫描本页实时显示的二维码，不要将二维码截图发送给他人。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                Toggle("在此设备记住 Steam 登录", isOn: $rememberOnThisDevice)
                Text(rememberOnThisDevice
                     ? "登录令牌将保存在系统 Keychain，并限制为本设备且设备解锁时可访问。"
                     : "默认设置：令牌只保存在当前应用进程内，关闭应用后需要重新扫码。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                    Button("重新获取二维码") {
                        Task { await beginAndPoll() }
                    }
                    .buttonStyle(.bordered)
                }

                Spacer(minLength: 0)
            }
            .padding()
            .navigationTitle("Steam 二维码登录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("取消") { dismiss() }
                }
            }
            .task {
                await beginAndPoll()
            }
        }
        .presentationDetents([.medium, .large])
    }

    @MainActor
    private func beginAndPoll() async {
        isStarting = true
        errorMessage = nil
        qrImage = nil
        challenge = nil
        statusText = "正在连接 Steam 认证服务…"

        let client = SteamCMAnonymousClient()
        do {
            var current = try await client.beginQRCodeAuthentication()
            challenge = current
            qrImage = makeQRCode(for: current.challengeURL)
            guard qrImage != nil else {
                throw SteamCMProtocolError.malformedProtobuf
            }
            isStarting = false
            statusText = "请使用 Steam 手机 App 扫描二维码并确认。"

            while !Task.isCancelled {
                let delay = UInt64(current.pollingInterval * 1_000_000_000)
                try await Task.sleep(nanoseconds: delay)
                let update = try await client.pollQRCodeAuthentication(challenge: current)
                current = update.challenge
                if challenge?.challengeURL != current.challengeURL {
                    challenge = current
                    qrImage = makeQRCode(for: current.challengeURL)
                    statusText = "Steam 已更新二维码，请扫描最新显示的二维码。"
                } else {
                    challenge = current
                }

                guard let tokens = update.tokens else { continue }
                statusText = "Steam 已确认登录，正在验证账号会话…"
                let unverified = SteamCMAccountSession(
                    accountName: tokens.accountName,
                    refreshToken: tokens.refreshToken
                )
                let verified = try await SteamCMAnonymousClient(accountSession: unverified)
                    .verifyAccountSession()
                try SteamAccountSessionVault.shared.store(
                    verified,
                    rememberOnThisDevice: rememberOnThisDevice
                )
                statusText = "登录成功。"
                onAuthenticated(verified)
                dismiss()
                return
            }
        } catch is CancellationError {
            return
        } catch {
            isStarting = false
            errorMessage = error.localizedDescription
            statusText = "无法完成 Steam 登录。"
        }
    }

    private func makeQRCode(for url: URL) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(
            by: CGAffineTransform(scaleX: 9, y: 9)
        ) else {
            return nil
        }
        let context = CIContext()
        guard let cgImage = context.createCGImage(output, from: output.extent) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}

private struct SteamWorkshopVersionSelection: Identifiable {
    let id = UUID()
    let item: SteamWorkshopItemDetails
    let resolution: SteamWorkshopManifestResolution
    let warning: String?
}

private extension SteamWorkshopManifestCandidateSource {
    var displayTitle: String {
        switch self {
        case .authorSnapshot: return "作者快照"
        case .savedChangeHistory: return "保存的历史快照"
        case .currentDefault: return "当前默认内容"
        }
    }
}

private struct WorkshopPrerequisitePrompt: Identifiable {
    let id = UUID()
    let parent: PreparedWorkshopDownload
    let requiredItems: [SteamWorkshopRequiredItem]
    let missingItems: [SteamWorkshopRequiredItem]
    let queuedItems: [SteamWorkshopRequiredItem]
    let unresolvedItems: [SteamWorkshopRequiredItem]
    let localAvailabilityVerified: Bool
    let unavailableReason: String?

    var title: String {
        if unavailableReason != nil { return "前置信息未完全核实" }
        return missingItems.isEmpty ? "前置检查结果" : "发现尚未下载的前置 Mod"
    }

    var message: String {
        let missing = missingItems.map {
            "• \($0.title)（PublishedFileID \($0.publishedFileID)）"
        }.joined(separator: "\n")
        let queued = queuedItems.map {
            "• \($0.title)（PublishedFileID \($0.publishedFileID)）"
        }.joined(separator: "\n")
        let unresolved = unresolvedItems.map {
            "• \($0.title)（PublishedFileID \($0.publishedFileID)）"
        }.joined(separator: "\n")

        var result = parent.title
        if let unavailableReason {
            result += "\n\n\(unavailableReason)"
        }
        if !missingItems.isEmpty {
            result += "\n\n以下前置 Mod 尚无完整的本地下载文件：\n\(missing)"
        }
        if !queuedItems.isEmpty {
            result += "\n\n以下前置已经在当前来源的下载队列中：\n\(queued)"
        }
        if !unresolvedItems.isEmpty {
            result += "\n\n以下前置项目的下一层依赖清单无法核实：\n\(unresolved)"
        }
        result += "\n\n可选择下载已知缺失前置并排队当前 Mod、只下载当前 Mod，或取消。"
        return result
    }
}

private enum WorkshopPrerequisitePreparationError: LocalizedError {
    case localStorageUnavailable
    case downloadMethodUnavailable(String)
    case unsupportedSource
    case queueWriteFailed

    var errorDescription: String? {
        switch self {
        case .localStorageUnavailable:
            return "无法访问应用下载目录，不能重新核实前置状态。"
        case .downloadMethodUnavailable(let title):
            return "无法确定前置 Mod“\(title)”可用的 Steam 下载方式。"
        case .unsupportedSource:
            return "当前下载来源不支持为前置 Mod 创建任务。"
        case .queueWriteFailed:
            return "下载队列保存失败，未继续加入当前 Mod。"
        }
    }
}

private struct WorkshopPrerequisiteReviewSheet: View {
    let prompt: WorkshopPrerequisitePrompt
    let onQueueMissing: () -> Void
    let onCurrentOnly: () -> Void
    let onCancel: () -> Void

    private var locallyAvailableItems: [SteamWorkshopRequiredItem] {
        guard prompt.localAvailabilityVerified else { return [] }
        let unavailableIDs = Set(
            prompt.missingItems.map(\.publishedFileID)
                + prompt.queuedItems.map(\.publishedFileID)
        )
        return prompt.requiredItems.filter { !unavailableIDs.contains($0.publishedFileID) }
    }

    private var primaryActionTitle: String {
        prompt.unresolvedItems.isEmpty
            ? "下载缺失前置并继续下载当前 Mod"
            : "下载已确认缺失前置并继续下载当前 Mod"
    }

    private var currentOnlyActionTitle: String {
        prompt.missingItems.isEmpty
            ? "下载当前 Mod"
            : "只下载当前 Mod（跳过缺失前置）"
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(
                            prompt.title,
                            systemImage: prompt.unavailableReason == nil
                                ? "checkmark.shield"
                                : "exclamationmark.triangle"
                        )
                        .font(.headline)
                        .foregroundStyle(prompt.unavailableReason == nil ? Color.primary : Color.orange)

                        Text(prompt.parent.title)
                            .font(.title3.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)

                        Text("AppID \(prompt.parent.appID) · ID \(prompt.parent.publishedFileID)")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        HStack {
                            Text("下载来源")
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(prompt.parent.source.displayName)
                                .fontWeight(.medium)
                        }
                        .font(.footnote)
                    }

                    if prompt.requiredItems.isEmpty {
                        Label(
                            prompt.localAvailabilityVerified
                                ? "Steam 页面未声明必需的 Workshop 前置 Mod。"
                                : "前置清单不可用，无法确认是否存在依赖。",
                            systemImage: prompt.localAvailabilityVerified
                                ? "checkmark.circle"
                                : "questionmark.circle"
                        )
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    }

                    if !prompt.missingItems.isEmpty {
                        prerequisiteItemsSection(
                            title: "需要下载",
                            subtitle: "这些前置目前没有完整的本地文件，也不在当前来源的等待队列中",
                            symbol: "arrow.down.circle",
                            tint: .orange,
                            items: prompt.missingItems
                        )
                    }

                    if !locallyAvailableItems.isEmpty {
                        prerequisiteItemsSection(
                            title: "本地已有完整文件",
                            subtitle: "已核对当前下载来源的完成记录及文件是否仍存在",
                            symbol: "checkmark.circle",
                            tint: .green,
                            items: locallyAvailableItems
                        )
                    }

                    if !prompt.queuedItems.isEmpty {
                        prerequisiteItemsSection(
                            title: "已在下载队列",
                            subtitle: "这些前置已有当前来源的等待或运行任务，不会重复添加",
                            symbol: "clock",
                            tint: .blue,
                            items: prompt.queuedItems
                        )
                    }

                    if let unavailableReason = prompt.unavailableReason {
                        Label {
                            Text(unavailableReason)
                                .fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "info.circle.fill")
                        }
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
                    }

                    Text("每次下载都会重新显示这份检查结果。选择“下载缺失前置并继续下载当前 Mod”时，缺失前置会按依赖顺序排在当前 Mod 之前；本地已有或已在队列中的前置不会重复加入。若某个前置下载失败，队列仍会继续尝试后续项目，失败项会单独显示。选择“只下载当前 Mod”则跳过缺失前置。此检查不会替你在 Steam 订阅 Mod。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(16)
            }

            Divider()

            VStack(spacing: 10) {
                if !prompt.missingItems.isEmpty {
                    Button(action: onQueueMissing) {
                        Text(primaryActionTitle)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }

                if prompt.missingItems.isEmpty {
                    Button("下载当前 Mod", action: onCurrentOnly)
                        .frame(maxWidth: .infinity)
                        .buttonStyle(.borderedProminent)
                } else {
                    Button(currentOnlyActionTitle, action: onCurrentOnly)
                        .frame(maxWidth: .infinity)
                        .buttonStyle(.bordered)
                }
            }
            .padding(16)
            .background(.bar)
        }
        .navigationTitle("前置检查")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("取消", action: onCancel)
            }
        }
    }

    @ViewBuilder
    private func prerequisiteItemsSection(
        title: String,
        subtitle: String,
        symbol: String,
        tint: Color,
        items: [SteamWorkshopRequiredItem]
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label(title, systemImage: symbol)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(tint)
                Spacer()
                Text("\(items.count)")
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 10) {
                ForEach(items) { item in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title)
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("PublishedFileID \(item.publishedFileID)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        if prompt.unresolvedItems.contains(where: { $0.publishedFileID == item.publishedFileID }) {
                            Label("下一层依赖未核实", systemImage: "questionmark.circle")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))

            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct WorkshopPrerequisiteDownloadPlan: Identifiable {
    let id: UUID
    let parent: PreparedWorkshopDownload
    let requiredItems: [SteamWorkshopRequiredItem]
    let locallyAvailableIDs: Set<String>
    let skippedIDs: Set<String>
    let unresolvedIDs: Set<String>
    let localAvailabilityVerified: Bool
    let unavailableReason: String?
}

private struct WorkshopPrerequisiteDownloadPlanView: View {
    let plan: WorkshopPrerequisiteDownloadPlan
    let tasks: [DownloadTaskRecord]
    let downloadProgress: WorkshopDownloadProgress?
    let isDownloading: Bool
    let onCancelCurrent: () -> Void
    let onDismiss: () -> Void

    private func latestTask(for publishedFileID: String) -> DownloadTaskRecord? {
        tasks
            .filter {
                $0.source == plan.parent.source
                    && $0.appID == plan.parent.appID
                    && $0.publishedFileID == publishedFileID
            }
            .max { $0.updatedAt < $1.updatedAt }
    }

    private var parentTask: DownloadTaskRecord? {
        latestTask(for: plan.parent.publishedFileID)
    }

    private func belongsToPlan(_ task: DownloadTaskRecord) -> Bool {
        guard task.source == plan.parent.source,
              task.appID == plan.parent.appID,
              let id = task.publishedFileID else {
            return false
        }
        return id == plan.parent.publishedFileID
            || plan.requiredItems.contains { $0.publishedFileID == id }
    }

    private var activePlanTask: DownloadTaskRecord? {
        tasks.first { $0.status == .running && belongsToPlan($0) }
    }

    private var hasFailedPrerequisite: Bool {
        plan.requiredItems.contains { item in
            guard !plan.locallyAvailableIDs.contains(item.publishedFileID),
                  !plan.skippedIDs.contains(item.publishedFileID),
                  let task = latestTask(for: item.publishedFileID) else {
                return false
            }
            return task.status == .failed || task.status == .cancelled || task.status == .interrupted
        }
    }

    private var overallStatus: String {
        guard let parentTask else {
            return activePlanTask == nil ? "等待加入当前 Mod 任务" : "正在处理前置 Mod"
        }
        switch parentTask.status {
        case .queued: return "已排队"
        case .running: return "正在下载当前 Mod"
        case .completed:
            return hasFailedPrerequisite ? "当前 Mod 已完成，但有前置未完成" : "当前 Mod 已完成"
        case .failed: return "当前 Mod 下载失败"
        case .cancelled: return "当前 Mod 已取消"
        case .interrupted: return "当前 Mod 已中断"
        }
    }

    private var isFinished: Bool {
        parentTask?.status.isTerminal == true
    }

    private func rowStatus(
        for publishedFileID: String,
        isParent: Bool
    ) -> (title: String, symbol: String, color: Color, task: DownloadTaskRecord?) {
        let task = latestTask(for: publishedFileID)
        if !isParent && plan.locallyAvailableIDs.contains(publishedFileID) {
            return ("此前已下载，文件存在", "checkmark.circle.fill", .green, task)
        }
        if !isParent && plan.skippedIDs.contains(publishedFileID) {
            return ("本次选择跳过", "minus.circle", .secondary, nil)
        }
        if !isParent && plan.unresolvedIDs.contains(publishedFileID) && task == nil {
            return ("状态未核实", "questionmark.circle", .orange, nil)
        }
        guard let task else {
            return (
                isParent ? "尚未加入队列" : (plan.localAvailabilityVerified ? "尚未加入队列" : "状态未核实"),
                "clock",
                .secondary,
                nil
            )
        }

        switch task.status {
        case .queued: return ("等待下载", "clock", .secondary, task)
        case .running: return ("正在下载", "arrow.down.circle.fill", .green, task)
        case .completed: return ("本次下载完成", "checkmark.circle.fill", .green, task)
        case .failed: return ("下载失败", "exclamationmark.circle.fill", .red, task)
        case .cancelled: return ("已取消", "xmark.circle", .secondary, task)
        case .interrupted: return ("已中断", "pause.circle", .secondary, task)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Label("本次下载流程", systemImage: "arrow.down.to.line")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(overallStatus)
                    .font(.caption.weight(.medium))
                    .foregroundColor(
                        parentTask?.status == .failed || (hasFailedPrerequisite && parentTask?.status == .completed)
                            ? .red
                            : .secondary
                    )
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("执行顺序：先处理缺失前置，再尝试下载当前 Mod。已在本地的前置不会重复下载。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if plan.requiredItems.isEmpty {
                Label(
                    plan.localAvailabilityVerified
                        ? "本次检查未发现明确声明的必需前置。"
                        : "前置信息未能核实；本次只依据你的选择处理当前 Mod。",
                    systemImage: plan.localAvailabilityVerified ? "checkmark.circle" : "questionmark.circle"
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 9) {
                    Text("前置 Mod（\(plan.requiredItems.count) 项）")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    ForEach(plan.requiredItems) { item in
                        let state = rowStatus(for: item.publishedFileID, isParent: false)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(alignment: .top, spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title)
                                        .font(.footnote.weight(.medium))
                                        .fixedSize(horizontal: false, vertical: true)
                                    Text("ID \(item.publishedFileID)")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                                Spacer(minLength: 6)
                                Label(state.title, systemImage: state.symbol)
                                    .font(.caption)
                                    .foregroundStyle(state.color)
                                    .fixedSize(horizontal: false, vertical: true)
                            }

                            if let task = state.task,
                               task.status == .failed,
                               let errorMessage = task.errorMessage {
                                Text(errorMessage)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                                    .fixedSize(horizontal: false, vertical: true)
                            }

                            if plan.unresolvedIDs.contains(item.publishedFileID) {
                                Label("该项下一层依赖未核实", systemImage: "questionmark.circle")
                                    .font(.caption2)
                                    .foregroundStyle(.orange)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }

            Divider()

            let parentState = rowStatus(for: plan.parent.publishedFileID, isParent: true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("当前 Mod（最后执行）")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(plan.parent.title)
                            .font(.footnote.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        Text("ID \(plan.parent.publishedFileID)")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 6)
                    Label(parentState.title, systemImage: parentState.symbol)
                        .font(.caption)
                        .foregroundStyle(parentState.color)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let task = parentState.task,
                   task.status == .failed,
                   let errorMessage = task.errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let activePlanTask, isDownloading {
                VStack(alignment: .leading, spacing: 7) {
                    Label(
                        activePlanTask.publishedFileID == plan.parent.publishedFileID
                            ? "正在下载当前 Mod"
                            : "正在下载前置：\(activePlanTask.title)",
                        systemImage: "arrow.down.circle.fill"
                    )
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.green)

                    Text(downloadProgress?.phase.title ?? "正在准备下载")
                        .font(.footnote.weight(.medium))

                    if let fraction = downloadProgress?.fractionCompleted {
                        HStack(spacing: 8) {
                            ProgressView(value: fraction)
                            Text("\(Int((fraction * 100).rounded()))%")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        ProgressView()
                    }

                    Text(downloadProgress?.detail ?? "正在连接下载来源并准备文件…")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Button("取消当前任务", role: .destructive, action: onCancelCurrent)
                        .font(.caption)
                        .buttonStyle(.borderless)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
            } else if parentTask?.status == .queued {
                Label(
                    "已进入全局下载队列。队列会先处理尚缺失的前置，再执行当前 Mod。",
                    systemImage: "clock"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            if let warning = plan.unavailableReason, !warning.isEmpty {
                Text(warning)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("单个前置失败或取消时，队列仍会继续尝试后续项目；失败项会单独标红，不会计为成功。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if isFinished {
                HStack {
                    Spacer()
                    Button("收起本次流程", action: onDismiss)
                        .font(.caption)
                        .buttonStyle(.borderless)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct ContentPlaceholder: View {
    let symbol: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: symbol)
                .font(.system(size: 42))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
            Spacer()
        }
        .padding()
    }
}

private struct WorkshopPlainTextView: View {
    let source: String
    let font: Font
    let lineLimit: Int?
    let isSelectable: Bool

    @State private var renderedText: String?

    var body: some View {
        Group {
            if let renderedText {
                if isSelectable {
                    Text(renderedText)
                        .textSelection(.enabled)
                } else {
                    Text(renderedText)
                }
            } else {
                Text("正在整理简介…")
            }
        }
        .font(font)
        .lineLimit(lineLimit)
        .task(id: source) {
            let sourceSnapshot = source
            let result = await Task.detached(priority: .userInitiated) {
                SteamWorkshopBrowseParser.plainTextDescription(sourceSnapshot)
            }.value
            guard !Task.isCancelled else { return }
            renderedText = result
        }
    }
}

private struct WorkshopPreviewImage: View {
    let publishedFileID: String
    let urls: [URL]
    let contentMode: ContentMode
    let sourceName: String

    @State private var image: UIImage?
    @State private var isLoading = false

    // Keep decoded previews across LazyVStack row eviction/reappearance.
    // URLCache avoids repeated transfers, while this cache avoids decoding and
    // prevents an already displayed image from flashing back to a placeholder.
    private static let decodedImageCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 120
        cache.totalCostLimit = 48 * 1024 * 1024
        return cache
    }()

    private static let imageSession: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 12
        configuration.httpMaximumConnectionsPerHost = 6
        configuration.urlCache = URLCache(
            memoryCapacity: 16 * 1024 * 1024,
            diskCapacity: 64 * 1024 * 1024,
            diskPath: "WorkshopDownloaderPreviews"
        )
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        return URLSession(configuration: configuration)
    }()

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else if isLoading {
                ProgressView()
            } else {
                placeholder
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: urls.map { $0.absoluteString }.joined(separator: "|")) {
            await loadCandidates()
        }
        .onAppear {
            SteamDiagnosticLog.shared.append(
                "Workshop preview view appeared: source=\(sourceName), PublishedFileID=\(publishedFileID), imagePresent=\(image != nil), candidateCount=\(urls.count)."
            )
        }
        .onChange(of: image != nil) { isPresent in
            SteamDiagnosticLog.shared.append(
                "Workshop preview view state changed: source=\(sourceName), PublishedFileID=\(publishedFileID), imagePresent=\(isPresent)."
            )
        }
        .onDisappear {
            SteamDiagnosticLog.shared.append(
                "Workshop preview view disappeared: source=\(sourceName), PublishedFileID=\(publishedFileID), imagePresent=\(image != nil), isLoading=\(isLoading), candidateCount=\(urls.count)."
            )
        }
    }

    @MainActor
    private func loadCandidates() async {
        SteamDiagnosticLog.shared.append(
            "Workshop preview load started: source=\(sourceName), PublishedFileID=\(publishedFileID), candidateCount=\(urls.count)."
        )
        // LazyVStack can run this task again when an existing row reappears.
        // Keep the image already on screen instead of clearing it and reloading.
        if image != nil {
            isLoading = false
            SteamDiagnosticLog.shared.append(
                "Workshop preview reused existing view image: source=\(sourceName), PublishedFileID=\(publishedFileID)."
            )
            return
        }
        guard !urls.isEmpty else {
            isLoading = false
            SteamDiagnosticLog.shared.append(
                "Workshop preview unavailable: source=\(sourceName), PublishedFileID=\(publishedFileID), reason=no_image_candidates."
            )
            return
        }

        isLoading = true
        for (index, url) in urls.enumerated() {
            guard !Task.isCancelled else { return }
            guard let scheme = url.scheme?.lowercased(),
                  scheme == "https" || scheme == "http",
                  let host = url.host, !host.isEmpty else {
                continue
            }

            let cacheKey = url.absoluteString as NSString
            if let cachedImage = Self.decodedImageCache.object(forKey: cacheKey) {
                image = cachedImage
                isLoading = false
                SteamDiagnosticLog.shared.append(
                    "Workshop preview reused decoded memory cache: source=\(sourceName), PublishedFileID=\(publishedFileID), host=\(host), candidate=\(index + 1)/\(urls.count)."
                )
                return
            }

            var request = URLRequest(
                url: url,
                cachePolicy: .returnCacheDataElseLoad,
                timeoutInterval: 8
            )
            request.setValue("image/avif,image/webp,image/*,*/*", forHTTPHeaderField: "Accept")

            var attempt = 0
            while attempt < 2 {
                attempt += 1
                do {
                    let (data, response) = try await Self.imageSession.data(for: request)
                    try Task.checkCancellation()
                    guard let http = response as? HTTPURLResponse else {
                        SteamDiagnosticLog.shared.append(
                            "Workshop preview failed: source=\(sourceName), PublishedFileID=\(publishedFileID), host=\(host), candidate=\(index + 1)/\(urls.count), reason=non_http_response."
                        )
                        break
                    }
                    if (500..<600).contains(http.statusCode) || http.statusCode == 429 {
                        if attempt < 2 {
                            try? await Task.sleep(nanoseconds: 250_000_000)
                            continue
                        }
                    }
                    guard (200..<300).contains(http.statusCode),
                          !data.isEmpty,
                          data.count <= 12 * 1024 * 1024,
                          let decodedImage = UIImage(data: data) else {
                        SteamDiagnosticLog.shared.append(
                            "Workshop preview failed: source=\(sourceName), PublishedFileID=\(publishedFileID), host=\(host), candidate=\(index + 1)/\(urls.count), attempt=\(attempt), httpStatus=\(http.statusCode), reason=invalid_image_response."
                        )
                        break
                    }

                    let decodedCost = decodedImage.cgImage.map { $0.bytesPerRow * $0.height } ?? data.count
                    Self.decodedImageCache.setObject(decodedImage, forKey: cacheKey, cost: decodedCost)
                    image = decodedImage
                    let imageStateAssigned = image != nil
                    isLoading = false
                    SteamDiagnosticLog.shared.append(
                        "Workshop preview loaded: source=\(sourceName), PublishedFileID=\(publishedFileID), host=\(host), candidate=\(index + 1)/\(urls.count), attempt=\(attempt), bytes=\(data.count), imageStateAssigned=\(imageStateAssigned), isLoading=\(isLoading)."
                    )
                    return
                } catch is CancellationError {
                    return
                } catch let error as URLError {
                    guard !Task.isCancelled else { return }
                    let retryable: Set<URLError.Code> = [
                        .timedOut, .cannotFindHost, .cannotConnectToHost,
                        .networkConnectionLost, .notConnectedToInternet, .dnsLookupFailed
                    ]
                    if attempt < 2 && retryable.contains(error.code) {
                        try? await Task.sleep(nanoseconds: 250_000_000)
                        continue
                    }
                    SteamDiagnosticLog.shared.append(
                        "Workshop preview failed: source=\(sourceName), PublishedFileID=\(publishedFileID), host=\(host), candidate=\(index + 1)/\(urls.count), attempt=\(attempt), urlErrorCode=\(error.code.rawValue)."
                    )
                    break
                } catch {
                    guard !Task.isCancelled else { return }
                    SteamDiagnosticLog.shared.append(
                        "Workshop preview failed: source=\(sourceName), PublishedFileID=\(publishedFileID), host=\(host), candidate=\(index + 1)/\(urls.count), attempt=\(attempt), errorType=\(String(describing: type(of: error)))."
                    )
                    break
                }
            }
        }

        guard !Task.isCancelled else { return }
        isLoading = false
        SteamDiagnosticLog.shared.append(
            "Workshop preview exhausted: source=\(sourceName), PublishedFileID=\(publishedFileID), candidateCount=\(urls.count), result=no_candidate_loaded."
        )
    }

    private var placeholder: some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(.quaternary)
            .overlay(
                Image(systemName: "photo")
                    .foregroundStyle(.secondary)
            )
    }
}
