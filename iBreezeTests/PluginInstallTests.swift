import Foundation
import Testing
@testable import iBreeze

/// 可安装的测试插件：`getInfo` 是唯一的权威信息来源
private let installableBundle = #"""
module.exports = {
    getInfo() {
        return {
            name: "测试源",
            uuid: "test-source",
            version: "1.0.0",
            npmName: "test-source",
            describe: "单元测试用",
            function: []
        };
    }
};
"""#

/// 换个 uuid 的版本，用来验证更新时的 uuid 校验
private let otherSourceBundle = #"""
module.exports = {
    getInfo() {
        return { name: "另一个源", uuid: "other-source", version: "2.0.0", npmName: "other-source" };
    }
};
"""#

/// 按 URL 返回预置内容的下载桩
private struct StubDownloader: PluginDownloading {
    var responses: [String: Data]

    func data(from url: URL) async throws -> Data {
        guard let data = responses[url.absoluteString] else {
            throw PluginInstallError.downloadFailed(url.absoluteString, 404)
        }
        return data
    }
}

private func makeStore() -> PluginStore {
    let directory = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("ibreeze-tests-\(UUID().uuidString)")
    return PluginStore(directory: directory)
}

private func remotePlugin(json: String) throws -> RemotePlugin {
    try JSONDecoder().decode(RemotePlugin.self, from: Data(json.utf8))
}

@Suite("插件版本比较")
struct PluginVersionTests {
    @Test("按段比较版本号")
    func compare() {
        #expect(PluginVersion.isNewer("1.0.1", than: "1.0.0"))
        #expect(PluginVersion.isNewer("v2.0", than: "1.9.9"))
        #expect(PluginVersion.isNewer("1.10.0", than: "1.9.0"))
        #expect(!PluginVersion.isNewer("1.0.0", than: "1.0.0"))
        #expect(!PluginVersion.isNewer("0.9.9", than: "1.0.0"))
    }
}

@Suite("插件存储")
struct PluginStoreTests {
    @Test("保存、读取与删除")
    func saveLoadRemove() throws {
        let store = makeStore()
        let manifest = try #require(
            try JSONDecoder().decode(
                PluginManifest.self,
                from: Data(#"{"name":"测试源","uuid":"test-source","version":"1.0.0"}"#.utf8)
            )
        )

        try store.save(InstalledPlugin(manifest: manifest), bundle: "module.exports = {};")
        #expect(store.installed().count == 1)
        #expect(try store.bundle(for: "test-source") == "module.exports = {};")

        // 重新打开应能读回索引
        let reopened = PluginStore(directory: store.directory)
        #expect(reopened.plugin(uuid: "test-source")?.name == "测试源")

        try store.remove(uuid: "test-source")
        #expect(store.installed().isEmpty)
        #expect(throws: (any Error).self) { try store.bundle(for: "test-source") }
    }
}

@Suite("插件安装器")
struct PluginInstallerTests {
    private static let npmURL = "https://cdn.jsdelivr.net/npm/test-source@latest/dist/test-source.bundle.cjs"

    @Test("从 npm 首镜像安装并落盘")
    func installFromNPM() async throws {
        let store = makeStore()
        let installer = PluginInstaller(
            downloader: StubDownloader(responses: [Self.npmURL: Data(installableBundle.utf8)]),
            store: store
        )
        let remote = try remotePlugin(
            json: #"{"repo":"deretame/Breeze-plugin-test","manifest":{"name":"测试源","uuid":"test-source","npmName":"test-source"}}"#
        )

        let installed = try await installer.install(remote)

        #expect(installed.uuid == "test-source")
        #expect(installed.version == "1.0.0")
        #expect(store.installed().count == 1)
        #expect(try store.bundle(for: "test-source").contains("test-source"))
    }

    @Test("npm 失败时回退到 GitHub Release")
    func fallbackToRelease() async throws {
        let store = makeStore()
        let releaseURL = "https://api.github.com/repos/x/y/releases/latest"
        let assetURL = "https://example.com/demo.bundle.cjs"
        let release = """
        {"tag_name":"1.0.0","assets":[{"name":"demo.bundle.cjs","browser_download_url":"\(assetURL)"}]}
        """
        let installer = PluginInstaller(
            downloader: StubDownloader(responses: [
                releaseURL: Data(release.utf8),
                assetURL: Data(installableBundle.utf8)
            ]),
            store: store
        )
        let remote = try remotePlugin(
            json: #"{"repo":"x/y","manifest":{"name":"测试源","uuid":"test-source","updateUrl":"https://api.github.com/repos/x/y/releases/latest"}}"#
        )

        let installed = try await installer.install(remote)

        #expect(installed.uuid == "test-source")
    }

    @Test("缺少下载通道时报错")
    func missingChannel() async throws {
        let store = makeStore()
        let installer = PluginInstaller(downloader: StubDownloader(responses: [:]), store: store)
        let remote = try remotePlugin(json: #"{"repo":"x/y","manifest":{"name":"测试源","uuid":"test-source"}}"#)

        await #expect(throws: PluginInstallError.self) {
            try await installer.install(remote)
        }
    }

    @Test("更新时 UUID 不一致会被拒绝")
    func uuidMismatch() async throws {
        let store = makeStore()
        let installer = PluginInstaller(
            downloader: StubDownloader(responses: [
                "https://cdn.jsdelivr.net/npm/other-source@latest/dist/other-source.bundle.cjs": Data(otherSourceBundle.utf8)
            ]),
            store: store
        )
        let existing = InstalledPlugin(
            manifest: try JSONDecoder().decode(
                PluginManifest.self,
                from: Data(#"{"name":"测试源","uuid":"test-source","version":"1.0.0","npmName":"other-source"}"#.utf8)
            )
        )

        await #expect(throws: PluginInstallError.self) {
            try await installer.update(existing)
        }
    }

    @Test("版本不更新时跳过安装")
    func skipWhenUpToDate() async throws {
        let store = makeStore()
        let installer = PluginInstaller(
            downloader: StubDownloader(responses: [Self.npmURL: Data(installableBundle.utf8)]),
            store: store
        )
        let existing = InstalledPlugin(
            manifest: try JSONDecoder().decode(
                PluginManifest.self,
                from: Data(#"{"name":"测试源","uuid":"test-source","version":"1.0.0","npmName":"test-source"}"#.utf8)
            )
        )

        let updated = try await installer.update(existing)

        #expect(updated == false)
        #expect(store.installed().isEmpty)
    }
}

@MainActor
@Suite("首页插件状态")
struct HomePluginTests {
    @Test("加载失败后可重试，同一 UUID 更新也会重新加载")
    func retryAndUpdate() async throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let manifest = try JSONDecoder().decode(
            PluginManifest.self,
            from: Data(#"{"name":"首页测试","uuid":"home-test","version":"1"}"#.utf8)
        )
        var plugin = InstalledPlugin(manifest: manifest)
        try store.save(plugin, bundle: "throw new Error('bad bundle');")
        let registry = PluginRegistry(store: store)
        let home = HomeViewModel(registry: registry)
        await home.reload()
        guard case .failed = home.content else {
            Issue.record("加载失败时应提供重试")
            return
        }

        try store.save(plugin, bundle: "module.exports = {};")
        await home.retry()
        guard case .searchOnly = home.content else {
            Issue.record("加载成功且没有浏览入口时才显示只能搜索")
            return
        }

        await registry.close(uuid: plugin.uuid)
        plugin.version = "2"
        try store.save(plugin, bundle: "throw new Error('bad update');")
        registry.reload()
        await home.reload()
        #expect(home.selectedSource?.version == "2")
        guard case .failed = home.content else {
            Issue.record("更新后不应保留旧插件的只能搜索状态")
            return
        }
    }
}

@MainActor
@Suite("Breeze 新版插件契约")
struct BreezeBundleTests {
    private func registry(_ store: PluginStore) throws -> PluginRegistry {
        let manifest = try JSONDecoder().decode(
            PluginManifest.self, from: Data(#"{"name":"多标签","uuid":"bundle-test"}"#.utf8)
        )
        try store.save(InstalledPlugin(manifest: manifest), bundle: #"""
        const page = { scheme: { body: { type: 'list', children: [] } }, data: {} };
        module.exports = {
          getPluginHomePagesBundle({extern}) {
            return {data: {pages: [
              {title: extern.source, page, header: {actions: [{title:'搜索', action:{type:'openSearch'}}]}},
              {title:'排行', scene:{body:{request:{fn_path:'ranking'}}, filter:{request:{fn:'filter'}}}}
            ]}};
          },
          getPluginCloudFavoritePagesBundle() {
            return {data:{pages:[], tabs:[{title:'收藏夹', page}, {title:'待读', page}]}};
          },
          getLoginBundle() {
            return {scheme:{submitFnPath:'login', fields:[
              {key:'account'}, {key:'code',kind:'captcha-image',captcha:{fetchFnPath:'image'}},
              {key:'pass',kind:'slider-captcha',slider:{createFnPath:'create',verifyFnPath:'verify'}}
            ]}, data:{values:{account:'reader'}}};
          },
          image() { return {image:'abc'}; },
          create({values}) { return {data:{token:values.account}}; },
          verify({token}) { return {pass:token + '-pass'}; },
          login({account, values}) {
            if (account !== values.account || values.pass !== 'reader-pass' || values.code !== '123')
              throw new Error('wrong fields');
            return {ok:true};
          }
        };
        """#)
        return PluginRegistry(store: store)
    }

    @Test("上游无正文标签仍保留菜单，列表动作补齐来源")
    func headerOnly() throws {
        let data = Data(#"""
        {"data":{"tabs":[{"page":{"scheme":{"type":"page"},"data":{"items":[]}},
          "header":{"actions":[{"type":"openSearch"},{"title":"最新","action":{
            "type":"openComicList","payload":{"scene":{"list":{"fnPath":"latest"}}}
          }}]}}]}}
        """#.utf8)
        let json = try JSONDecoder().decode(JSONValue.self, from: data)
        let tabs = PluginHomeTab.parse(json, sourceID: "test", group: "home")
        #expect(tabs.first?.headers.first?.title == "搜索")
        #expect(tabs.first?.headers.last?.action.payload?.scene?.source == "test")
    }

    @Test("首页支持内嵌页面、列表和操作，云收藏延迟展开多个标签")
    func tabs() async throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let registry = try registry(store)
        let home = HomeViewModel(registry: registry)
        await home.reload()
        #expect(home.entries.map(\.title) == ["bundle-test", "排行", "云收藏"])
        #expect(home.headers.first?.action.type == "openSearch")
        guard case .page(let model) = home.content else { Issue.record("没有内嵌页面"); return }
        #expect(model.page != nil)
        let scene = try #require(home.entries.dropFirst().first?.action.payload?.scene)
        #expect(scene.request?.fnPath == "ranking")
        #expect(scene.source == "bundle-test")
        #expect(scene.filter?.fnPath == "filter")
        let cloud = try #require(home.entries.last)
        await home.select(entryID: cloud.id)
        #expect(home.entries.map(\.title) == ["bundle-test", "排行", "收藏夹", "待读"])
        #expect(home.headers.isEmpty)
        await registry.close(uuid: "bundle-test")
    }

    @Test("验证码路径、预填值、新旧登录参数及一次性凭证失效")
    func login() async throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let registry = try registry(store)
        let model = PluginLoginViewModel(pluginID: "bundle-test", registry: registry)
        await model.load()
        #expect(model.fields.first?.value == "reader")
        #expect(!model.canSubmit)
        let image = try await model.challenge(model.fields.dropFirst().first?.fetch, payload: [:])
        #expect(image["image"]?.stringValue == "abc")
        let puzzle = try await model.challenge(model.fields.last?.fetch, payload: model.payload)
        let token = try #require(puzzle["token"]?.stringValue)
        let result = try await model.challenge(model.fields.last?.verify, payload: ["token": token])
        let pass = try #require(result["pass"]?.stringValue)
        model.update(key: "pass", value: pass)
        model.update(key: "code", value: "123")
        #expect(!model.canSubmit)
        model.update(key: "pass", value: pass)
        #expect(model.canSubmit)
        let success = await model.submit()
        #expect(success)
        await registry.close(uuid: "bundle-test")
    }
}
