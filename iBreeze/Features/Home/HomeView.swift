import SwiftUI

/// 首页：顶部切换插件源与入口，下面是该入口的内容。
///
/// 与 EhViewer 一样，首页/搜索/收藏共用同一套列表容器，首页只负责选数据源：
/// 源 = 已安装插件，入口 = 插件声明的「最新 / 热门 / 排行 / 导航」等。
struct HomeView: View {
    @Environment(PluginRegistry.self) private var registry
    @State private var viewModel = HomeViewModel()
    /// 设置不再是标签页，改成首页右上角齿轮拉出来的抽屉
    @State private var showsSettings = false

    var body: some View {
        NavigationStack {
            content
                // 先撑满首页，避免加载时插件栏跟着进度指示器一起居中。
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .safeAreaInset(edge: .top, spacing: 0) { sourceBar }
                .navigationTitle(AppTab.home.title)
                .navigationBarTitleDisplayMode(.inline)
                .appNavigationDestinations()
                .toolbar { toolbarContent }
        }
        .sheet(isPresented: $showsSettings) { settingsDrawer }
        .task { await viewModel.reload() }
        .onChange(of: PluginLoginCenter.shared.signedInPlugin) { _, id in
            guard let id else { return }
            PluginLoginCenter.shared.signedInPlugin = nil
            if id == viewModel.selectedSourceID { Task { await viewModel.retry() } }
        }
        .onChange(of: registry.installed) { _, _ in
            Task { await viewModel.reload() }
        }
    }

    private var settingsDrawer: some View {
        NavigationStack {
            SettingsView()
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("完成") { showsSettings = false }
                    }
                }
        }
        .presentationDragIndicator(.visible)
    }

    // MARK: - 顶部

    /// 固定层：插件图标。入口选项卡不在这里——它跟着内容滚，
    /// 划到这一行才钉住（见 `pinnedEntryStrip`）
    @ViewBuilder
    private var sourceBar: some View {
        if !viewModel.sources.isEmpty {
            SourceTabStrip(sources: viewModel.sources, selection: Binding(
                get: { viewModel.selectedSourceID },
                set: { newValue in
                    guard let newValue else { return }
                    Task { await viewModel.select(sourceID: newValue) }
                }
            ))
            .padding(.top, 8)
            .padding(.bottom, 10)
            .background(.bar)
        }
    }

    /// 取数失败时的提示，没有错误就返回 nil（列表自己会显示到底或加载中）
    private static func loadFailure(_ message: String?) -> AnyView? {
        guard let message, !message.isEmpty else { return nil }

        return AnyView(
            ContentUnavailableView(
                "加载失败",
                systemImage: "exclamationmark.triangle",
                description: Text(message)
            )
        )
    }

    /// 钉住用的入口选项卡；只有一个入口时返回 nil，列表也就不会启用钉住。
    ///
    /// 背景用实色而不是 `.bar`：钉在这里的是一条选项卡，底下没有需要透出来的内容，
    /// 液态玻璃反而让「排行榜」这类文字压在滚过去的封面上，看着发糊
    private var pinnedEntryStrip: AnyView? {
        guard viewModel.entries.count > 1 else { return nil }

        return AnyView(
            EntryPillStrip(entries: viewModel.entries, selection: Binding(
                get: { viewModel.selectedEntryID },
                set: { newValue in
                    guard let newValue else { return }
                    Task { await viewModel.select(entryID: newValue) }
                }
            ))
            .padding(.vertical, 8)
            .background(Color(uiColor: .systemBackground))
        )
    }

    /// 当前列表带筛选器时（排行榜之类）才显示筛选入口
    private var activeFilterList: ComicListViewModel? {
        guard case .list(let list) = viewModel.content, list.hasFilter else { return nil }
        return list
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if let source = viewModel.selectedSource, !viewModel.headers.isEmpty {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("页面操作", systemImage: "ellipsis.circle") {
                    ForEach(Array(viewModel.headers.enumerated()), id: \.offset) { _, header in
                        if let route = PluginActionRouter.route(for: header.action, sourceID: source.uuid, sourceName: source.name) {
                            NavigationLink(header.title, value: route)
                        } else if header.action.type == "openWeb", let raw = header.action.payload?.url,
                                  let url = URL(string: raw), ["http", "https"].contains(url.scheme ?? "") {
                            Link(header.title, destination: url)
                        } else if header.action.type == "openCloudFavorite" {
                            Button(header.title) {
                                if let target = viewModel.entries.first(where: {
                                    ["cloudPages", "openCloudFavorite"].contains($0.action.type)
                                    || $0.id.hasPrefix("getPluginCloudFavoritePagesBundle:")
                                }) { Task { await viewModel.select(entryID: target.id) } }
                            }
                        } else {
                            Text(header.title + "（暂不支持）")
                        }
                    }
                }
            }
        }
        if let list = activeFilterList {
            ToolbarItem(placement: .topBarTrailing) {
                FilterMenu(
                    title: list.filterTitle,
                    options: list.filterOptions,
                    activeLabel: list.activeFilterLabel
                ) { option in
                    Task { await list.apply(option: option) }
                }
            }
        }

        ToolbarItem(placement: .topBarTrailing) {
            Button { showsSettings = true } label: {
                Image(systemName: "gearshape")
            }
            .accessibilityLabel("设置")
        }
    }

    // MARK: - 内容

    @ViewBuilder
    private var content: some View {
        if viewModel.sources.isEmpty {
            ContentUnavailableView(
                "还没有安装插件",
                systemImage: "puzzlepiece.extension",
                description: Text("点右上角齿轮进「插件管理」安装后即可浏览")
            )
        } else {
            entryContent
        }
    }

    @ViewBuilder
    private var entryContent: some View {
        switch viewModel.content {
        case .failed(let message):
            pinnedEntryStrip
            ContentUnavailableView {
                Label("插件加载失败", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("重试") { Task { await viewModel.retry() } }
                    .buttonStyle(.borderedProminent)
            }
        case .searchOnly(let source):
            ContentUnavailableView {
                Label("只能搜索", systemImage: "magnifyingglass")
            } description: {
                Text("\(source.name) 没有提供浏览入口")
            } actions: {
                NavigationLink("搜索该插件") {
                    PluginSearchPage(sourceID: source.uuid, sourceName: source.name, initialKeyword: "")
                }
                .buttonStyle(.borderedProminent)
            }
        case .list(let list):
            ComicResultList(
                items: list.items,
                sourceID: viewModel.selectedSourceID ?? "",
                isLoading: list.isLoading,
                hasReachedMax: list.hasReachedMax,
                loadMore: { Task { await list.loadMore() } },
                pinnedHeader: pinnedEntryStrip,
                // 取数失败时给出提示，否则点了入口像是没反应
                emptyState: Self.loadFailure(list.errorMessage)
            )

        case .page(let page):
            ScrollView {
                LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Section {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(page.title)
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, AppTheme.Spacing.page)
                                .padding(.top, 12)

                            if let loaded = page.page {
                                FunctionPageContent(sourceID: page.sourceID, page: loaded)
                            } else if let message = page.errorMessage {
                                ContentUnavailableView(
                                    "加载失败",
                                    systemImage: "exclamationmark.triangle",
                                    description: Text(message)
                                )
                                .padding(.top, 40)
                            } else {
                                ProgressView().padding(.top, 40).frame(maxWidth: .infinity)
                            }
                        }
                    } header: {
                        pinnedEntryStrip
                    }
                }
            }

        case .route(let title, let route):
            VStack(spacing: 12) {
                NavigationLink(title, value: route)
                    .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        case .unsupported(let reason):
            ContentUnavailableView("暂不支持", systemImage: "questionmark.circle", description: Text(reason))

        case nil:
            ProgressView()
        }
    }
}
