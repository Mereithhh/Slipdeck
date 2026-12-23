import LinkPresentation
import SwiftUI

struct PagePreview: View {
    let url: URL
    @LocalState private var loader: LPMetadataProvider?
    @LocalState private var title = ""
    @LocalState private var icon: NSImage?
    @LocalState private var cover: NSImage?
    @LocalState private var failed = false
    var body: some View {
        HStack(spacing: 12) {
            if let icon { Image(nsImage: icon).resizable().scaledToFit().frame(width: 32, height: 32) }
            VStack(alignment: .leading, spacing: 6) {
                Text(url.host ?? "").bold()
                if !title.isEmpty { Text(title).lineLimit(3) }
                if loader == nil || failed {
                    Button(failed ? "无法载入，重试" : "从网站加载标题、图标和预览图") { fetch() }
                    Text("仅点击后访问此网址，可能包含私人路径或参数。").font(.caption).foregroundStyle(.secondary)
                } else if title.isEmpty {
                    ProgressView().controlSize(.small)
                }
            }
            Spacer()
            if let cover { Image(nsImage: cover).resizable().scaledToFit().frame(maxWidth: 220, maxHeight: 140) }
        }.onDisappear {
            loader?.cancel()
            loader = nil
        }
    }
    func fetch() {
        let request = LPMetadataProvider()
        request.timeout = 8
        loader = request
        failed = false
        request.startFetchingMetadata(for: url) { data, _ in
            DispatchQueue.main.async {
                guard loader === request else { return }
                guard let data else {
                    failed = true
                    return
                }
                title = data.title ?? "未提供标题"
                data.iconProvider?.loadObject(ofClass: NSImage.self) { obj, _ in
                    DispatchQueue.main.async { icon = obj as? NSImage }
                }
                data.imageProvider?.loadObject(ofClass: NSImage.self) { obj, _ in
                    DispatchQueue.main.async { cover = obj as? NSImage }
                }
            }
        }
    }
}

struct LargePreview: View {
    @ObservedObject var model: Engine
    let clip: Clip
    @LocalState var scale: CGFloat = 1
    @LocalState var base: CGFloat = 1
    @LocalState var expandedText = false
    @FocusState private var typing: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(
                    model.editText != nil ? "临时编辑 · 原记录不变" : (clip.title.isEmpty ? clip.kind.label : clip.title),
                    systemImage: clip.kind.symbol
                ).font(.headline).lineLimit(1)
                Spacer()
                if model.editText != nil {
                    Button("仅复制") { model.sendEdit(copy: true) }
                    Button(model.autoPaste ? "⌘↩ 粘贴" : "⌘↩ 复制") { model.sendEdit() }.buttonStyle(.borderedProminent)
                    Button("取消编辑") { model.editText = nil }
                } else if model.previewImage != nil {
                    Text(Appearance.size(clip)).foregroundStyle(.secondary)
                    Button("−") { zoom(scale / 1.3) }
                    Button("\(Int(scale*100))%") { zoom(1) }
                    Button("+") { zoom(scale * 1.3) }
                } else if !clip.text.isEmpty && clip.kind != .file {
                    if let json = Appearance.pretty(clip.text) {
                        Button("格式化 JSON") { model.editText = json }
                    }
                    Button("编辑副本") { model.editText = clip.text }
                }
                Button {
                    model.endPreview()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }.buttonStyle(.plain).help("关闭预览 Esc")
            }
            Divider()
            if model.editText != nil {
                TextEditor(text: Binding(get: { model.editText ?? "" }, set: { model.editText = $0 })).font(
                    .body.monospaced()
                )
                .focused($typing).onAppear { typing = true }
            } else if let image = model.previewImage {
                GeometryReader { g in
                    ScrollView([.vertical, .horizontal]) {
                        Image(nsImage: image).resizable().scaledToFit()
                            .frame(width: g.size.width * scale, height: g.size.height * scale)
                    }.gesture(
                        MagnifyGesture().onChanged { scale = min(8, max(1, base * $0.magnification)) }.onEnded { _ in
                            base = scale
                        })
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if clip.kind == .link, let url = URL(string: clip.text), url.scheme?.lowercased() == "https",
                            url.host != nil, url.user == nil, url.password == nil
                        {
                            PagePreview(url: url)
                        }
                        if let color = Appearance.color(clip.text) {
                            RoundedRectangle(cornerRadius: 10).fill(color).frame(height: 100)
                        }
                        let code = clip.kind == .code || Appearance.language(clip.text) != nil
                        let limited = !expandedText && clip.text.utf8.count > 131072
                        let visible =
                            limited ? String(decoding: clip.text.utf8.prefix(131072), as: UTF8.self) : clip.text
                        Text(Appearance.styled(visible, query: model.highlight, code: code))
                            .font(.system(size: 16, design: code ? .monospaced : .default))
                            .lineSpacing(5).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        if limited { Button("长文本已折叠，展开全文") { expandedText = true } }
                    }.padding(6)
                }
            }
        }.padding(20).frame(maxWidth: 860, maxHeight: .infinity)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
            .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(.primary.opacity(0.15)))
            .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
    }
    func zoom(_ value: CGFloat) {
        scale = min(8, max(1, value))
        base = scale
    }
}
