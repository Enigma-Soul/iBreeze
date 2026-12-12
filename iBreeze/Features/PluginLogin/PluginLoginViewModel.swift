import Foundation
import Observation

/// 登录表单：字段完全由插件声明的 scheme 决定，宿主不写死账号/密码
@MainActor
@Observable
final class PluginLoginViewModel {
    struct Field: Identifiable {
        let key: String
        let kind: String
        let label: String
        let fetch: String?
        let verify: String?
        let refreshText: String?
        let required: Bool
        var value: String

        var id: String { key }
        var isSecure: Bool { kind == "password" }
    }

    let pluginID: String
    /// 被动弹出时（接口报未授权）显示的原因
    let notice: String?

    private(set) var title = "登录"
    private(set) var fields: [Field] = []
    private(set) var submitText = "登录"
    private(set) var isLoading = true
    private(set) var isSubmitting = false
    private(set) var errorMessage: String?

    /// 登录动作的 fnPath，由 scheme 的 action 给出
    private var actionPath: String?
    /// 退出登录的 fnPath
    private(set) var signOutPath: String?

    private let registry: PluginRegistry

    init(pluginID: String, notice: String? = nil, registry: PluginRegistry = .shared) {
        self.registry = registry
        self.pluginID = pluginID
        self.notice = notice
    }

    private(set) var attempt = 0
    private(set) var inputRevision = 0

    var payload: [String: Any] {
        var values: [String: String] = [:]
        for field in fields where field.kind != "slider-captcha" || !field.value.isEmpty {
            values[field.key] = field.value
        }
        var result: [String: Any] = values
        result["values"] = values
        result["extern"] = [String: String]()
        return result
    }

    func challenge(_ path: String?, payload: [String: Any]) async throws -> JSONValue {
        guard let path, !path.isEmpty else { throw PluginError.pluginThrew("插件缺少验证接口") }
        let source = try await registry.source(for: pluginID)
        var args = payload
        args["extern"] = [String: String]()
        let response = try await source.perform(fnPath: path, payload: args)
        return response["data"] ?? response
    }

    var canSubmit: Bool {
        !isSubmitting && fields.allSatisfy { !$0.required || !$0.value.isEmpty }
            && fields.contains { !$0.value.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    func load() async {
        isLoading = true
        defer { isLoading = false }

        do {
            let source = try await registry.source(for: pluginID)
            let bundle = try await source.perform(fnPath: "getLoginBundle", payload: ["extern": [String: String]()])
            let scheme = bundle["scheme"] ?? bundle

            title = scheme["title"]?.stringValue ?? "登录"
            submitText = scheme["action"]?["submitText"]?.stringValue ?? "登录"
            actionPath = scheme["action"]?["fnPath"]?.stringValue
                ?? scheme["submitFnPath"]?.stringValue ?? scheme["fnPath"]?.stringValue

            let prefilled = bundle["data"]
            fields = (scheme["fields"]?.arrayValue ?? []).compactMap { item in
                guard let key = item["key"]?.stringValue else { return nil }
                let kind = item["kind"]?.stringValue ?? "text"
                let captcha = item["captcha"] ?? item["slider"]
                let verification = kind == "captcha-image" || kind == "slider-captcha"
                let initial = prefilled?["values"]?[key] ?? prefilled?[key]
                return Field(
                    key: key,
                    kind: kind,
                    label: item["label"]?.stringValue ?? key,
                    fetch: captcha?["fetchFnPath"]?.stringValue ?? captcha?["createFnPath"]?.stringValue,
                    verify: captcha?["verifyFnPath"]?.stringValue,
                    refreshText: captcha?["refreshText"]?.stringValue,
                    required: verification || item["required"] == .bool(true),
                    value: verification ? "" : (initial?.stringValue ?? "")
                )
            }
            signOutPath = await source.signOutPath()
            errorMessage = fields.isEmpty ? "插件没有声明任何登录字段" : nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func update(key: String, value: String) {
        guard let index = fields.firstIndex(where: { $0.key == key }) else { return }
        guard fields[index].value != value else { return }
        fields[index].value = value
        if fields[index].kind != "slider-captcha" {
            inputRevision += 1
            for i in fields.indices where fields[i].kind == "slider-captcha" { fields[i].value = "" }
        }
    }

    /// 返回是否登录成功
    func submit() async -> Bool {
        guard let actionPath else {
            errorMessage = "插件没有声明登录动作"
            return false
        }

        isSubmitting = true
        defer { isSubmitting = false }
        errorMessage = nil


        do {
            let source = try await registry.source(for: pluginID)
            let response = try await source.perform(fnPath: actionPath, payload: payload)
            let data = response["data"] ?? response
            if let message = data["message"]?.stringValue, !message.isEmpty { ToastCenter.shared.show(message) }
            PluginLoginCenter.shared.signedInPlugin = pluginID
            return true
        } catch {
            attempt += 1
            for i in fields.indices where ["slider-captcha", "captcha-image"].contains(fields[i].kind) {
                fields[i].value = ""
            }
            errorMessage = error.localizedDescription
            return false
        }
    }

    /// 退出登录：清掉插件侧保存的会话
    func signOut() async {
        guard let signOutPath else { return }
        do {
            let source = try await registry.source(for: pluginID)
            _ = try await source.perform(fnPath: signOutPath)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
