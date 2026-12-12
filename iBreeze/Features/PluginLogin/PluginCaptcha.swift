import SwiftUI

struct PluginCaptcha: View {
    let model: PluginLoginViewModel
    let field: PluginLoginViewModel.Field
    @State private var image: UIImage?
    @State private var puzzle: Puzzle?
    @State private var busy = false
    @State private var error: String?
    @State private var x: CGFloat = 0
    @State private var start: Date?
    @State private var track: [[Double]] = []

    private struct Puzzle {
        let revision: Int
        let token: String
        let piece: UIImage
        let width: CGFloat
        let height: CGFloat
        let size: CGFloat
        let y: CGFloat
    }

    private var slider: Bool { field.kind == "slider-captcha" }

    var body: some View {
        VStack(alignment: .leading) {
            if slider && !field.value.isEmpty {
                Label("验证通过", systemImage: "checkmark.circle")
            } else {
                if let image, let puzzle {
                    GeometryReader { proxy in
                        let scale = proxy.size.width / puzzle.width
                        VStack(spacing: 8) {
                            ZStack(alignment: .topLeading) {
                                Image(uiImage: image).resizable()
                                    .frame(width: proxy.size.width, height: puzzle.height * scale)
                                Image(uiImage: puzzle.piece).resizable()
                                    .frame(width: puzzle.size * scale, height: puzzle.size * scale)
                                    .offset(x: x * scale, y: puzzle.y * scale)
                            }.clipped()
                            ZStack(alignment: .leading) {
                                Capsule().fill(.quaternary)
                                Text("拖动滑块完成拼图").font(.caption).frame(maxWidth: .infinity)
                                Image(systemName: "chevron.right.2")
                                    .frame(width: puzzle.size * scale, height: 44)
                                    .background(Color.accentColor, in: Capsule()).foregroundStyle(.white)
                                    .offset(x: x * scale)
                                    .gesture(drag(puzzle, scale: scale))
                            }.frame(height: 44)
                        }
                    }
                    .aspectRatio(puzzle.width / puzzle.height, contentMode: .fit)
                    .padding(.bottom, 52)
                } else if let image {
                    Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 88)
                }
                if busy { ProgressView() }
                if let error { Text(error).font(.caption).foregroundStyle(.red) }
                Button(field.refreshText ?? (slider && puzzle == nil ? "开始拼图验证" : "刷新验证码")) {
                    Task { await refresh() }
                }.buttonStyle(.borderless)
            }
        }
        .disabled(busy)
        .task { if !slider { await refresh() } }
    }

    private func drag(_ puzzle: Puzzle, scale: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { event in
                guard scale > 0 else { return }
                if start == nil { start = event.time }
                x = min(max(0, event.translation.width / scale), puzzle.width - puzzle.size)
                let elapsed = event.time.timeIntervalSince(start ?? event.time)
                track.append([(elapsed * 1000).rounded(), (x * 10).rounded() / 10,
                              (event.translation.height / scale).rounded()])
            }
            .onEnded { _ in
                guard x > 0 else { resetDrag(); return }
                Task { await verify(puzzle) }
            }
    }

    private func resetDrag() {
        x = 0
        track = []
        start = nil
    }

    private func verify(_ puzzle: Puzzle) async {
        busy = true
        defer { busy = false }
        do {
            let result = try await model.challenge(field.verify, payload: [
                "token": puzzle.token, "x": (x * 10).rounded() / 10, "track": track
            ])
            guard model.inputRevision == puzzle.revision else { return }
            guard let pass = result["pass"]?.nonBlank else {
                throw PluginError.pluginThrew("验证失败，请刷新后重试")
            }
            model.update(key: field.key, value: pass)
        } catch {
            self.error = error.localizedDescription
            self.puzzle = nil
            image = nil
        }
        resetDrag()
    }

    static func decode(_ value: JSONValue?) -> UIImage? {
        guard let raw = value?.stringValue,
              let encoded = raw.split(separator: ",").last,
              let bytes = Data(base64Encoded: String(encoded), options: .ignoreUnknownCharacters)
        else { return nil }
        return UIImage(data: bytes)
    }

    private func refresh() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        error = nil
        image = nil
        puzzle = nil
        resetDrag()
        model.update(key: field.key, value: "")
        do {
            let revision = model.inputRevision
            let data = try await model.challenge(field.fetch, payload: slider ? model.payload : [:])
            try Task.checkCancellation()
            let invalid = PluginError.pluginThrew("验证码数据无效，请刷新")
            if slider {
                func number(_ key: String, _ fallback: Double) -> CGFloat {
                    guard let value = Double(data[key]?.stringValue ?? ""), value.isFinite else { return CGFloat(fallback) }
                    return CGFloat(value)
                }
                let w = number("w", 320), h = number("h", 180), size = number("s", 52)
                guard let token = data["token"]?.stringValue, !token.isEmpty,
                      let background = Self.decode(data["bg"]), let piece = Self.decode(data["piece"]),
                      w > size, size > 0, h > 0, w.isFinite, h.isFinite else { throw invalid }
                guard revision == model.inputRevision else { return }
                puzzle = Puzzle(revision: revision, token: token, piece: piece, width: w, height: h, size: size, y: number("y", 0))
                image = background
            } else {
                guard let value = Self.decode(data["imageBase64"] ?? data["image"]) else { throw invalid }
                image = value
            }
        } catch { self.error = error.localizedDescription }
    }
}
