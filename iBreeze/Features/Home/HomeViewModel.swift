import Foundation
import Observation

/// 首页 VM：把已安装插件当作数据源，切换源与入口并加载对应内容。
///
/// 结构参照 EhViewer：首页、搜索、收藏其实是同一个列表容器换数据源，
/// 顶部只负责切换「看哪个源、看哪个入口」。
@MainActor
@Observable
final class HomeViewModel {
    /// 当前入口对应的内容形态
    enum Content {
        case list(ComicListViewModel)
        /// 插件自定义页面：直接在首页渲染，不做跳转
        case page(FunctionPageViewModel)
        /// 仍需要跳转的入口（如跳去搜索）
        case route(title: String, route: AppRoute)
        case searchOnly(InstalledPlugin)
        case failed(String)
        case unsupported(String)
    }

    private(set) var sources: [InstalledPlugin] = []
    private(set) var entries: [PluginFunctionItem] = []
    private(set) var content: Content?

    var selectedSourceID: String?
    var selectedEntryID: String?

    private let registry: PluginRegistry
    private var tabs: [String: PluginHomeTab] = [:]
    private var legacyCloud = false
    var headers: [PluginHomeTab.Header] { tabs[selectedEntryID ?? ""]?.headers ?? [] }

    private var generation = 0

    init(registry: PluginRegistry = .shared) {
        self.registry = registry
    }

    var selectedSource: InstalledPlugin? {
        sources.first { $0.uuid == selectedSourceID }
    }

    func reload() async {
        let previous = selectedSource
        sources = registry.installed
        if let current = selectedSource {
            guard previous != current else { return }
        } else {
            selectedSourceID = sources.first?.uuid
        }
        await loadEntries()
    }

    func retry() async {
        if selectedEntryID == "ibreeze:cloud" {
            await loadSelectedEntry()
            return
        }
        await loadEntries()
    }

    func select(sourceID: String) async {
        selectedSourceID = sourceID
        await loadEntries()
    }

    func select(entryID: String) async {
        guard selectedEntryID != entryID else { return }
        selectedEntryID = entryID
        await loadSelectedEntry()
    }

    /// 取当前源的入口。除列表外，插件还可能提供自定义页面、云端收藏等
    private func loadEntries() async {
        // 同一 UUID 也可能已更新，只有最新请求可以回写首页。
        generation += 1
        let requestID = generation
        content = nil
        tabs = [:]
        entries = []
        selectedEntryID = nil

        guard let source = selectedSource else { return }

        do {
            let plugin = try await registry.source(for: source.uuid)
            let exportsLegacy = await plugin.exportsFunction("getCloudFavoriteSceneBundle")
            let legacy = source.haveCloudFavorite != false && exportsLegacy
            let exportsCloud = await plugin.exportsFunction("getPluginCloudFavoritePagesBundle")
            let cloud = source.haveCloudFavorite != false && exportsCloud
            var items = source.functions.filter { isSupported($0, supportsCloudFavorite: legacy && !cloud) }
            var home: [PluginHomeTab] = []
            if source.haveHome != false, await plugin.exportsFunction("getPluginHomePagesBundle") {
                do {
                    home = try await fetchTabs(plugin, path: "getPluginHomePagesBundle")
                } catch {
                    if items.isEmpty { throw error }
                }
            }
            guard requestID == generation else { return }
            legacyCloud = legacy
            for tab in home { tabs[tab.item.id] = tab }
            items.insert(contentsOf: home.map(\.item), at: 0)
            if cloud {
                items.append(.init(id: "ibreeze:cloud", title: "云收藏",
                                   action: .init(type: "cloudPages", payload: nil)))
            }
            entries = items
        } catch {
            guard requestID == generation else { return }
            content = .failed(error.localizedDescription)
            return
        }

        guard let first = entries.first else {
            content = .searchOnly(source)
            return
        }
        selectedEntryID = first.id
        await loadSelectedEntry()
    }

    private func fetchTabs(_ plugin: PluginSource, path: String) async throws -> [PluginHomeTab] {
        let id = plugin.plugin.uuid
        let response = try await plugin.perform(fnPath: path, payload: ["extern": ["source": id]])
        let result = PluginHomeTab.parse(response, sourceID: id, group: path)
        guard !result.isEmpty else { throw PluginError.pluginThrew("插件没有返回可用页面") }
        return result
    }

    private func isSupported(_ entry: PluginFunctionItem, supportsCloudFavorite: Bool) -> Bool {
        switch entry.action.type {
        case "openComicList": entry.action.payload?.scene?.request != nil
        case "openPluginFunction": !(entry.action.payload?.id ?? "").isEmpty
        case "openCloudFavorite": supportsCloudFavorite
        default: false
        }
    }

    private func loadSelectedEntry() async {
        generation += 1
        let requestID = generation
        content = nil

        guard let sourceID = selectedSourceID,
              let entry = entries.first(where: { $0.id == selectedEntryID })
        else { return }

        switch entry.action.type {
        case "inlinePage":
            content = .page(FunctionPageViewModel(sourceID: sourceID, pageID: entry.id,
                                                  title: entry.title, page: tabs[entry.id]?.page))

        case "cloudPages":
            do {
                let plugin = try await registry.source(for: sourceID)
                let cloud = try await fetchTabs(plugin, path: "getPluginCloudFavoritePagesBundle")
                guard requestID == generation, let first = cloud.first else { return }
                for tab in cloud { tabs[tab.item.id] = tab }
                entries.removeAll { $0.id == entry.id }
                entries.append(contentsOf: cloud.map(\.item))
                await select(entryID: first.item.id)
            } catch {
                guard requestID == generation else { return }
                if legacyCloud, let index = entries.firstIndex(where: { $0.id == entry.id }) {
                    entries[index].action.type = "openCloudFavorite"
                    await loadSelectedEntry()
                } else {
                    content = .failed(error.localizedDescription)
                }
            }

        case "openComicList":
            guard let scene = entry.action.payload?.scene, let request = scene.request else {
                content = .unsupported("该入口没有取数信息")
                return
            }
            await showList(scene: scene, request: request, sourceID: sourceID)

        case "openPluginFunction":
            guard let pageID = entry.action.payload?.id, !pageID.isEmpty else {
                content = .unsupported("「\(entry.title)」缺少页面标识")
                return
            }
            let page = FunctionPageViewModel(sourceID: sourceID, pageID: pageID, title: entry.title)
            content = .page(page)
            await page.load()

        case "openCloudFavorite":
            // 场景由宿主按契约去问插件要，结构与列表入口同源，所以能直接复用列表
            do {
                let source = try await registry.source(for: sourceID)
                let scene = try await source.cloudFavoriteScene()
                guard requestID == generation else { return }
                guard let request = scene.request else {
                    content = .unsupported("云端收藏没有提供取数信息")
                    return
                }
                await showList(scene: scene, request: request, sourceID: sourceID)
            } catch {
                guard requestID == generation else { return }
                content = .unsupported(error.localizedDescription)
            }

        default:
            content = .unsupported("暂不支持的入口：\(entry.action.type)")
        }
    }

    private func showList(scene: ComicListScene, request: ComicListScene.Request, sourceID: String) async {
        let list = ComicListViewModel(
            sourceID: sourceID,
            fnPath: request.fnPath,
            core: request.core,
            extern: request.extern,
            filterFnPath: scene.filter?.fnPath,
            filterCore: scene.filter?.core,
            filterExtern: scene.filter?.extern
        )
        content = .list(list)

        await list.loadFilterIfNeeded()
        await list.loadMore()
    }
}
