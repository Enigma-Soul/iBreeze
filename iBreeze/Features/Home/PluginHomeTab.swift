import Foundation

struct PluginHomeTab {
    struct Header {
        let title: String
        let action: PluginAction
    }

    let item: PluginFunctionItem
    let page: FunctionPage?
    let headers: [Header]

    private static func normalizeScene(_ raw: JSONValue, title: String, sourceID: String) -> JSONValue {
        var scene = raw.objectValue ?? [:]
        scene["source"] = .string(sourceID)
        scene["title"] = scene["title"] ?? .string(title)
        func request(_ raw: JSONValue?) -> JSONValue? {
            guard var fields = raw?.objectValue else { return nil }
            for candidate in [raw, raw?["request"]] {
                for key in ["fnPath", "fn_path", "fn", "function"] {
                    if let path = candidate?[key]?.nonBlank {
                        fields["fnPath"] = .string(path)
                        return .object(fields)
                    }
                }
            }
            return nil
        }
        scene["filter"] = request(scene["filter"])
        scene["list"] = request(scene["list"])
        if var body = scene["body"]?.objectValue, let config = request(body["request"]) {
            body["request"] = config
            scene["body"] = .object(body)
        } else { scene["body"] = nil }
        return .object(scene)
    }

    static func parse(_ response: JSONValue, sourceID: String, group: String) -> [Self] {
        let data = response["data"] ?? response
        let pages = data["pages"]?.arrayValue ?? []
        let tabs = pages.isEmpty ? data["tabs"]?.arrayValue ?? [] : pages
        return tabs.enumerated().compactMap { index, tab in
            let title = tab["title"]?.stringValue ?? "页面 \(index + 1)"
            let id = "\(group):\(index):" + (tab["id"]?.stringValue ?? tab["key"]?.stringValue ?? "")
            let headers = (tab["header"]?["actions"] ?? tab["actions"])?.arrayValue ?? []
            let actions = headers.compactMap { raw -> Header? in
                var value = raw["action"] ?? raw
                if var fields = value.objectValue, var payload = fields["payload"]?.objectValue {
                    if let scene = payload["scene"] {
                        payload["scene"] = normalizeScene(scene, title: title, sourceID: sourceID)
                    }
                    if payload["keyword"] == nil { payload["keyword"] = payload["extern"]?["keyword"] }
                    fields["payload"] = .object(payload)
                    value = .object(fields)
                }
                guard let action = PluginActionRouter.action(from: value) else { return nil }
                let labels = ["openSearch": "搜索", "openWeb": "打开网页", "openCloudFavorite": "云收藏",
                              "openComicList": "漫画列表", "openComicInfo": "漫画详情", "openPluginFunction": "插件功能"]
                let name = raw["title"]?.nonBlank ?? value["title"]?.nonBlank ?? action.payload?.title
                return Header(title: name ?? labels[action.type] ?? action.type, action: action)
            }
            let action: PluginAction
            var page: FunctionPage?
            if let raw = tab["scene"], raw.objectValue?.isEmpty == false {
                let scene = normalizeScene(raw, title: title, sourceID: sourceID)
                guard let value = try? JSONDecoder().decode(ComicListScene.self, from: JSONEncoder().encode(scene)),
                      value.request != nil else { return nil }
                action = PluginAction(type: "openComicList", payload: .init(scene: value))
            } else if let raw = tab["page"],
                      let value = try? JSONDecoder().decode(FunctionPage.self, from: JSONEncoder().encode(raw)),
                      value.scheme != nil {
                page = value
                action = PluginAction(type: "inlinePage", payload: nil)
            } else { return nil }
            return Self(item: .init(id: id, title: title, action: action), page: page, headers: actions)
        }
    }
}
