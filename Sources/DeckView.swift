import SwiftUI
import UniformTypeIdentifiers

typealias LocalState<Value> = SwiftUI.State<Value>

extension Kind {
    var tint: Color {
        switch self {
        case .text: return .blue
        case .code: return .indigo
        case .rich: return .teal
        case .link: return .orange
        case .image: return .pink
        case .file: return .purple
        case .other: return .gray
        case .board: return .green
        }
    }
    var symbol: String {
        [
            "text.alignleft", "chevron.left.forwardslash.chevron.right", "doc.richtext", "link", "photo", "folder",
            "doc", "pin",
        ][Kind.allCases.firstIndex(of: self)!]
    }
}
private struct VisibleCards: PreferenceKey {
    static var defaultValue: [String: Int] { [:] }
    static func reduce(value: inout [String: Int], nextValue: () -> [String: Int]) {
        value.merge(nextValue(), uniquingKeysWith: min)
    }
}
struct Tile: View {
    @ObservedObject var model: Engine
    let clip: Clip
    let index: Int
    @LocalState private var image: NSImage?
    @LocalState private var icon: NSImage?
    @LocalState private var source = ""
    @LocalState private var hover = false
    var chosen: Bool { model.selectionIndex[clip.id] != nil }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                if let icon {
                    Image(nsImage: icon).resizable().frame(width: 22, height: 22)
                } else {
                    Image(systemName: clip.kind.symbol).foregroundStyle(clip.kind.tint)
                }
                Text(source.isEmpty ? clip.kind.label : source).font(.system(size: 12, weight: .semibold)).lineLimit(
                    1)
                Spacer()
                if clip.pin { Image(systemName: "pin.fill").foregroundStyle(.secondary) }
                Text(Date(timeIntervalSince1970: clip.time), style: .relative).environment(
                    \.locale, Locale(identifier: "zh-Hans")
                ).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            if !clip.title.isEmpty { Text(clip.title).font(.headline).lineLimit(1) }
            if let image {
                Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                Text(clip.text.isEmpty ? clip.kind.label : clip.text)
                    .font(
                        .system(
                            size: clip.kind == .code ? 12 : 14, design: clip.kind == .code ? .monospaced : .default)
                    )
                    .foregroundStyle(clip.kind == .link ? Color.accentColor : .primary)
                    .lineSpacing(3).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .truncationMode(.tail)
            }
            HStack {
                Label {
                    Text(clip.kind.label).foregroundStyle(.primary)
                } icon: {
                    Image(systemName: clip.kind.symbol).foregroundStyle(clip.kind.tint)
                }
                Spacer()
                if !clip.board.isEmpty { Image(systemName: "bookmark.fill") }
                if let n = model.selectionIndex[clip.id], model.selection.count > 1 {
                    Text("#\(n+1)").bold().foregroundStyle(Color.accentColor)
                } else if let index = model.quickIDs.firstIndex(of: clip.id) {
                    Text("⌘ \(index+1)").foregroundStyle(.primary).font(
                        .system(size: 12, weight: .semibold, design: .rounded)
                    ).padding(.horizontal, 5).padding(.vertical, 2).background(
                        .quaternary, in: RoundedRectangle(cornerRadius: 5))
                }
            }.font(.caption).foregroundStyle(.secondary)
        }
        .padding(14).frame(width: 235, height: 208)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .background(clip.kind.tint.opacity(hover ? 0.32 : 0.13), in: RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16).strokeBorder(
                chosen ? Color.accentColor : Color.primary.opacity(0.1), lineWidth: chosen ? 2.5 : 1)
        )
        .shadow(color: .black.opacity(chosen ? 0.15 : 0.06), radius: 5, y: 2)
        .contentShape(RoundedRectangle(cornerRadius: 16))
        .onHover { hover = $0 }
        .onTapGesture(count: 2) { model.deliver([clip.id]) }
        .onTapGesture {
            let flags = NSEvent.modifierFlags
            model.choose(index, extend: flags.contains(.shift), toggle: flags.contains(.command))
            model.focusSearch = false
        }
        .contextMenu { if !model.loading { actions } }
        .onDrag {
            model.dragging = clip.id
            return NSItemProvider(object: "Slipdeck" as NSString)
        }
        .onDrop(of: [UTType.plainText], isTargeted: nil) { _ in
            guard let id = model.dragging, !model.filter.board.isEmpty, model.rows.contains(where: { $0.id == id })
            else { return false }
            model.dragging = nil
            model.move(id, before: clip.id, boards: false)
            return true
        }
        .onAppear {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: clip.app) {
                icon = NSWorkspace.shared.icon(forFile: url.path)
                source = url.deletingPathExtension().lastPathComponent
            } else {
                source = clip.app.split(separator: ".").last.map(String.init) ?? ""
            }
            if clip.kind == .image { model.thumbnail(clip.id) { image = $0 } }
            if index == (model.fromEnd ? 0 : model.rows.count - 1) && model.canPage && !model.loading {
                model.reload(searching: true, append: true)
            }
        }
    }
    @ViewBuilder var actions: some View {
        let ids = model.selected(clip.id)
        Button("粘贴") { model.deliver(ids) }
        Button("粘贴纯文本") { model.deliver(ids, plain: true) }
        Button("仅复制") { model.deliver(ids, copyOnly: true) }
        Button("加入顺序粘贴") {
            model.selection = ids
            model.startStack()
        }
        Divider()
        Button("预览") {
            model.selection = [clip.id]
            model.showPreview(clip.id)
        }
        Button("重命名…") { model.rename(clip) }
        Button(clip.pin ? "取消置顶" : "置顶") { model.run { try $0.edit(ids) { $0.pin = !clip.pin } } }
        Menu("移到收藏板") {
            ForEach(model.groups, id: \.id) { b in
                Button(b.title) {
                    model.run {
                        try $0.edit(ids) {
                            $0.board = b.id
                            $0.rank = Date().timeIntervalSince1970
                        }
                    }
                }
            }
            Button("移出收藏板") {
                model.run {
                    try $0.edit(ids) {
                        $0.board = ""
                        $0.rank = 0
                    }
                }
            }
        }
        Divider()
        Button("删除…", role: .destructive) { model.remove(ids) }
    }
}
struct DeckView: View {
    @ObservedObject var model: Engine
    @FocusState private var focused: Bool
    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(
                        "搜索剪贴板",
                        text: Binding(
                            get: { model.filter.query },
                            set: {
                                model.filter.query = $0
                                model.changed()
                            })
                    )
                    .textFieldStyle(.plain).focused($focused)
                    .onChange(of: model.focusSearch) { _, v in focused = v }
                    .onChange(of: focused) { _, v in model.focusSearch = v }
                    if !model.filter.query.isEmpty {
                        Button {
                            model.filter.query = ""
                            model.changed()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                    }
                }.padding(.horizontal, 10).frame(minWidth: 145, idealWidth: 220, maxWidth: 280, minHeight: 30)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                filters
                Divider().frame(height: 18)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        tab("全部", "")
                        ForEach(model.groups, id: \.id) { c in
                            tab(c.title, c.id)
                                .contextMenu {
                                    Button("重命名") { model.rename(c) }
                                    Button("删除收藏板…") { model.removeGroup(c) }
                                }
                                .onDrag {
                                    model.dragging = c.id
                                    return NSItemProvider(object: "Slipdeck" as NSString)
                                }
                                .onDrop(of: [UTType.plainText], isTargeted: nil) { _ in
                                    guard let id = model.dragging else { return false }
                                    model.dragging = nil
                                    if model.groups.contains(where: { $0.id == id }) {
                                        model.move(id, before: c.id, boards: true)
                                    } else {
                                        model.run {
                                            try $0.edit([id]) {
                                                $0.board = c.id
                                                $0.rank = Date().timeIntervalSince1970
                                            }
                                        }
                                    }
                                    return true
                                }
                        }
                    }
                }
                Button(action: model.newBoard) { Image(systemName: "plus") }.help("新建收藏板")
                Button(action: model.showSettings) { Image(systemName: "gearshape") }.help("偏好设置")
                Button(action: model.closePanel) { Image(systemName: "xmark") }.help("关闭")
            }.buttonStyle(.plain).padding(.horizontal, 5)
            if let clip = model.preview {
                HStack(spacing: 20) {
                    if let image = model.previewImage { Image(nsImage: image).resizable().scaledToFit() }
                    ScrollView {
                        Text(clip.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).font(
                            .system(.body, design: clip.kind == .code ? .monospaced : .default))
                    }
                    Button("返回") {
                        model.preview = nil
                        model.previewImage = nil
                    }
                }.padding().frame(height: 226)
            } else if model.rows.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "rectangle.stack").font(.largeTitle)
                    Text(model.loading ? "正在读取…" : model.active ? "这里还没有匹配的记录" : "在偏好设置中开启记录，或导入历史").font(.headline)
                }.foregroundStyle(.secondary).frame(maxWidth: .infinity).frame(height: 226)
            } else {
                GeometryReader { viewport in
                    ScrollViewReader { reader in
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 12) {
                                ForEach(Array(model.rows.enumerated()), id: \.element.id) { idx, c in
                                    Tile(model: model, clip: c, index: idx)
                                        .background(
                                            GeometryReader { geometry in
                                                let frame = geometry.frame(in: .named("deck"))
                                                let visible =
                                                    min(frame.maxX, viewport.size.width) - max(0, frame.minX)
                                                Color.clear.preference(
                                                    key: VisibleCards.self,
                                                    value: visible >= frame.width * 0.75 ? [c.id: idx] : [:])
                                            }
                                        ).id(c.id)
                                }
                            }.padding(.horizontal, 5)
                        }.coordinateSpace(name: "deck")
                            .onPreferenceChange(VisibleCards.self) { positions in
                                let ids = positions.sorted { $0.value < $1.value }.prefix(9).map(\.key)
                                if model.quickIDs != ids { model.quickIDs = ids }
                            }
                            .onAppear {
                                if let value = model.selection.last { reader.scrollTo(value) }
                            }
                            .onChange(of: model.selection.last) { _, value in
                                if let value { withAnimation(.easeOut(duration: 0.12)) { reader.scrollTo(value) } }
                            }
                    }
                }.frame(height: 226)
            }
            HStack(spacing: 14) {
                Label(model.paused || !model.active ? "已暂停" : "Slipdeck", systemImage: "rectangle.stack").fontWeight(
                    .semibold)
                Text(model.notice).lineLimit(1).foregroundStyle(.orange)
                Spacer()
                if model.selection.count > 1 {
                    Text("已选 \(model.selection.count) 条")
                    Text("⇧⌘C 加入队列")
                    Text(model.autoPaste ? (mergeText ? "↩ 合并粘贴" : "↩ 粘贴多项") : "↩ 复制多项")
                } else if model.focusSearch && !model.filter.query.isEmpty {
                    Text("↑↓ 选择")
                    Text("⌥←→ 切换")
                    Text("⌘Y 预览")
                    Text(model.autoPaste ? "↩ 粘贴" : "↩ 复制")
                } else {
                    Text("空格 预览")
                    Text("⌘C 仅复制")
                    Text("⇧↩ 纯文本")
                    Text(model.autoPaste ? "↩ 粘贴" : "↩ 复制")
                }
            }.padding(.horizontal, 6).font(.system(size: 12)).foregroundStyle(.primary)
        }
        .padding(14).frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Color.primary.opacity(0.1)))
    }
    func tab(_ name: String, _ id: String) -> some View {
        Button {
            nameGroup(id)
        } label: {
            Text(name).lineLimit(1).padding(.horizontal, 11).padding(.vertical, 6)
                .foregroundStyle(model.filter.board == id ? Color.white : Color.primary)
                .background(model.filter.board == id ? Color.accentColor : Color.clear, in: Capsule())
        }
    }
    func nameGroup(_ id: String) {
        model.filter.board = id
        model.changed()
    }
    var filters: some View {
        Menu {
            Menu("类型") {
                ForEach(Kind.allCases.filter { $0 != .board }, id: \.self) { k in
                    Button(k.label) {
                        model.filter.kind = k.rawValue
                        model.changed()
                    }
                }
            }
            Menu("来源应用") {
                ForEach(model.apps, id: \.self) { app in
                    Button(app) {
                        model.filter.app = app
                        model.changed()
                    }
                }
            }
            Menu("设备") {
                ForEach(model.devices, id: \.self) { name in
                    Button(name) {
                        model.filter.device = name
                        model.changed()
                    }
                }
            }
            Menu("时间") {
                ForEach([1, 7, 30, 90], id: \.self) { d in
                    Button("近 \(d) 天") {
                        model.filter.since = Date().timeIntervalSince1970 - Double(d) * 86400
                        model.changed()
                    }
                }
            }
            Toggle(
                "无精确结果时模糊匹配",
                isOn: Binding(
                    get: { model.filter.fuzzy },
                    set: {
                        model.filter.fuzzy = $0
                        model.changed()
                    }))
            Button("清除筛选") {
                model.filter = Filter(query: model.filter.query, board: model.filter.board)
                model.changed()
            }
        } label: {
            Image(
                systemName: hasFilter ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle"
            )
        }.menuStyle(.borderlessButton).fixedSize().help("筛选")
    }
    var mergeText: Bool {
        guard model.selection.count <= model.rows.count else { return false }
        return model.rows.filter { model.selectionIndex[$0.id] != nil }.allSatisfy {
            [.text, .code, .link, .rich].contains($0.kind)
        }
    }
    var hasFilter: Bool {
        !model.filter.kind.isEmpty || !model.filter.app.isEmpty || !model.filter.device.isEmpty
            || model.filter.since > 0
    }
}
