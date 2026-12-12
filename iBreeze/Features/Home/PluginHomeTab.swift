import Foundation

struct PluginHomeTab {
    struct Header {
        let title: String
        let action: PluginAction
    }

    let item: PluginFunctionItem
    let page: FunctionPage?
    let headers: [Header]

    static func parse(_ response: JSONValue, sourceID: String, group: String) -> [Self] {
        let data = response["data"] ?? response
        let pages = data["pages"]?.arrayValue ?? []
        let tabs = pages.isEmpty ? data["tabs"]?.arrayValue ?? [] : pages
        return tabs.enumerated().compactMap { index, tab in
            let title = tab["title"]?.stringValue ?? "页面 \(index + 1)"
            let id = "\(group):\(index):" + (tab["id"]?.stringValue ?? tab["key"]?.stringValue ?? "")
            let headers = (tab["header"]?["actions"] ?? tab["actions"])?.arrayValue ?? []
            let actions = headers.compactMap { raw -> Header? in
                guard let action = PluginActionRouter.action(from: raw["action"] ?? raw) else { return nil }
                return Header(title: raw["title"]?.stringValue ?? action.payload?.title ?? action.type, action: action)
            }
            let action: PluginAction
            var page: FunctionPage?
            if var scene = tab["scene"]?.objectValue, !scene.isEmpty {
                scene["source"] = .string(sourceID)
                scene["title"] = scene["title"] ?? .string(title)
                guard let value = try? JSONDecoder().decode(ComicListScene.self, from: JSONEncoder().encode(scene)),
                      value.request != nil else { return nil }
                action = PluginAction(type: "openComicList", payload: .init(scene: value))
            } else if let raw = tab["page"],
                      let value = try? JSONDecoder().decode(FunctionPage.self, from: JSONEncoder().encode(raw)),
                      value.scheme?.body != nil {
                page = value
                action = PluginAction(type: "inlinePage", payload: nil)
            } else { return nil }
            return Self(item: .init(id: id, title: title, action: action), page: page, headers: actions)
        }
    }
}
