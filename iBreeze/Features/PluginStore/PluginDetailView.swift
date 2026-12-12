import SwiftUI

struct PluginDetailView: View {
    let plugin: InstalledPlugin
    @State private var detail: JSONValue?
    @State private var error: String?
    @State private var loading = true

    var body: some View {
        List {
            Section {
                LabeledContent("插件", value: plugin.name)
                LabeledContent("版本", value: plugin.version)
                if let home = detail?["home"]?.nonBlank ?? plugin.home,
                   let url = URL(string: home), ["http", "https"].contains(url.scheme ?? "") {
                    Link("访问主页", destination: url)
                }
            }
            if let creator = detail?["creator"], let name = creator["name"]?.nonBlank {
                Section("作者") {
                    HStack {
                        if let icon = creator["iconUrl"]?.nonBlank {
                            AsyncImage(url: URL(string: icon)) { image in
                                image.resizable().scaledToFill()
                            } placeholder: { Color.secondary.opacity(0.1) }
                            .frame(width: 42, height: 42).clipShape(Circle())
                        }
                        Text(name)
                    }
                    if let bio = creator["describe"]?.nonBlank { Text(bio) }
                }
            }
            if let description = detail?["describe"]?.nonBlank ?? plugin.describe {
                Section("简介") {
                    ForEach(Array(description.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                        let heading = line.prefix { $0 == "#" }
                        let title = !heading.isEmpty && line.dropFirst(heading.count).first == " "
                        let body = title ? String(line.dropFirst(heading.count + 1)) : line
                        if !body.isEmpty {
                            Text((try? AttributedString(markdown: body)) ?? AttributedString(body))
                                .font(title ? .headline : .body)
                                .textSelection(.enabled)
                                .listRowSeparator(.hidden)
                        }
                    }
                }
            }
            if loading { ProgressView() }
            if let error {
                Text(error).foregroundStyle(.secondary)
                Button("重试") { Task { await load() } }
            }
        }
        .navigationTitle("插件详情")
        .task { await load() }
    }

    private func load() async {
        loading = true
        error = nil
        defer { loading = false }
        do {
            let source = try await PluginRegistry.shared.source(for: plugin.uuid)
            guard await source.exportsFunction("getPluginDetail") else { return }
            let result = try await source.perform(fnPath: "getPluginDetail", payload: ["extern": [String: String]()])
            detail = result["data"] ?? result
        } catch { self.error = error.localizedDescription }
    }
}

extension JSONValue {
    var nonBlank: String? {
        guard let text = stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}
