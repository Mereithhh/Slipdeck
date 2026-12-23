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
    let width: CGFloat
    @LocalState private var accent: Color?
    @LocalState private var imageSize = ""
    @LocalState private var linkTitle = ""
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    var color: Color { accent ?? clip.kind.tint }
    var remote: Bool { !clip.device.isEmpty && clip.device != model.localDevice }
    var typeName: String {
        if clip.kind == .image && hover && !imageSize.isEmpty { return imageSize }
        if Appearance.color(clip.text) != nil { return "颜色" }
        return Appearance.language(clip.text) ?? clip.kind.label
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                if let icon {
                    Image(nsImage: icon).resizable().frame(width: 22, height: 22)
                } else {
                    Image(systemName: clip.kind.symbol).foregroundStyle(color)
                }
                Text(source.isEmpty ? clip.kind.label : source).font(.system(size: 12, weight: .semibold)).lineLimit(
                    1)
                Spacer(minLength: 2)
                if remote { Image(systemName: "desktopcomputer").help(clip.device) }
                if clip.pin { Image(systemName: "pin.fill") }
                TimelineView(.periodic(from: .now, by: 60)) { now in
                    let seconds = now.date.timeIntervalSince1970 - clip.time
                    Text(
                        seconds < 60
                            ? "刚刚"
                            : seconds < 3600
                                ? "\(Int(seconds/60)) 分钟前"
                                : seconds < 86400
                                    ? "\(Int(seconds/3600)) 小时前"
                                    : Date(timeIntervalSince1970: clip.time).formatted(.dateTime.month().day())
                    )
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }.padding(.horizontal, 12).frame(height: 43)
                .background(
                    LinearGradient(
                        colors: [color.opacity(0.25), color.opacity(0.06)], startPoint: .leading, endPoint: .trailing)
                )
            VStack(alignment: .leading, spacing: 6) {
                if !clip.title.isEmpty || !linkTitle.isEmpty {
                    Text(
                        Appearance.styled(
                            clip.title.isEmpty ? linkTitle : clip.title, query: model.highlight, code: false)
                    ).font(.headline).lineLimit(1)
                }
                content
            }.padding(clip.kind == .image ? 0 : 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).clipped()
            HStack(spacing: 6) {
                Image(systemName: clip.kind.symbol).foregroundStyle(color)
                Text(typeName).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
                if !clip.board.isEmpty { Image(systemName: "bookmark.fill").foregroundStyle(.secondary) }
                Spacer(minLength: 2)
                if hover && !model.modifiers {
                    Button {
                        model.run { try $0.edit([clip.id]) { $0.pin.toggle() } }
                    } label: {
                        Image(systemName: clip.pin ? "pin.slash" : "pin")
                    }.help(clip.pin ? "取消置顶" : "置顶")
                    Menu {
                        collections
                    } label: {
                        Image(systemName: "bookmark")
                    }.help("收藏").menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    Button {
                        model.deliver([clip.id], copyOnly: true)
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }.help("仅复制")
                    Menu {
                        actions
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                } else if let n = model.selectionIndex[clip.id], model.selection.count > 1 {
                    Text("#\(n+1)").bold().foregroundStyle(Color.accentColor)
                } else if let number = model.quickIDs.firstIndex(of: clip.id) {
                    Text("⌘\(number+1)").font(.system(size: 12, weight: .semibold, design: .rounded))
                        .padding(.horizontal, 6).padding(.vertical, 3).background(
                            model.modifiers ? Color.accentColor.opacity(0.24) : Color.primary.opacity(0.06),
                            in: RoundedRectangle(cornerRadius: 6))
                }
            }.buttonStyle(.plain).padding(.horizontal, 12).frame(height: 34)
        }
        .frame(width: width, height: 208)
        .background(.regularMaterial)
        .background(color.opacity(hover ? 0.16 : 0.045))
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16).strokeBorder(
                chosen ? Color.accentColor : Color.primary.opacity(hover ? 0.26 : 0.09), lineWidth: chosen ? 2.5 : 1)
        )
        .shadow(color: .black.opacity(chosen ? 0.14 : 0.05), radius: 4, y: 2)
        .offset(y: hover && !reduceMotion ? -2 : 0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: hover)
        .contentShape(RoundedRectangle(cornerRadius: 16))
        .onHover { hover = $0 }
        .gesture(
            TapGesture(count: model.singleClick ? 1 : 2).exclusively(before: TapGesture()).onEnded { value in
                let flags = NSEvent.modifierFlags
                if case .first = value, flags.intersection([.shift, .command]).isEmpty, model.preview == nil {
                    model.deliver([clip.id])
                } else {
                    model.choose(index, extend: flags.contains(.shift), toggle: flags.contains(.command))
                    model.focusSearch = false
                }
            }
        )
        .contextMenu { if !model.loading { actions } }
        .onDrag { model.provider(clip) }
        .onDrop(of: [Engine.dragType], isTargeted: nil) { model.drop($0, dest: clip.id, boardTarget: false) }
        .onAppear {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: clip.app) {
                icon = NSWorkspace.shared.icon(forFile: url.path)
            }
            source = model.sourceName(clip.app)
            accent = Appearance.accent(clip.app, icon, clip.kind.tint)
            if clip.kind == .image {
                model.thumbnail(clip.id) {
                    image = $0
                    imageSize = $1
                }
            } else if clip.kind == .link && clip.title.isEmpty {
                let n = model.session
                model.q.async {
                    guard let data = (try? model.store.get(clip.id))?.parts.first?["public.url-name"],
                        data.count < 4096, let title = String(data: data, encoding: .utf8)
                    else { return }
                    DispatchQueue.main.async { if model.session == n { linkTitle = title } }
                }
            }
            if index == (model.fromEnd ? 0 : model.rows.count - 1) && model.canPage && !model.loading {
                model.reload(searching: true, append: true)
            }
        }
    }
    @ViewBuilder var content: some View {
        if let image {
            GeometryReader { area in
                Image(nsImage: image).resizable().scaledToFill().frame(
                    width: area.size.width, height: area.size.height
                ).clipped()
            }
        } else if let swatch = Appearance.color(clip.text) {
            RoundedRectangle(cornerRadius: 8).fill(swatch)
            Text(clip.text).font(.system(.body, design: .monospaced).bold())
        } else if clip.kind == .link, let url = URL(string: clip.text), let host = url.host {
            Label(host, systemImage: "globe").font(.headline).lineLimit(1)
            Text(Appearance.styled(clip.text, query: model.highlight, code: false)).foregroundStyle(.secondary)
                .lineLimit(4)
        } else {
            let code = clip.kind == .code || Appearance.language(clip.text) != nil
            Text(
                Appearance.styled(clip.text.isEmpty ? clip.kind.label : clip.text, query: model.highlight, code: code)
            )
            .font(.system(size: code ? 12.5 : 14, design: code ? .monospaced : .default))
            .lineSpacing(3).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
    @ViewBuilder var collections: some View {
        let ids = model.selected(clip.id)
        Button("新建收藏板并移入…") { model.newCollection(ids) }
        ForEach(model.groups, id: \.id) { b in Button(b.title) { model.place(ids, in: b.id) } }
        Button("移出收藏板") { model.place(ids, in: "") }
    }
    @ViewBuilder var actions: some View {
        let ids = model.selected(clip.id)
        Button(model.autoPaste ? "粘贴" : "复制内容") { model.deliver(ids) }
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
        Menu("移到收藏板") { collections }
        if !model.peers.isEmpty {
            Menu("发送到另一台 Mac") {
                ForEach(model.peers, id: \.id) { p in Button(p.name) { model.offer(clip.id, to: p) } }
            }.disabled(model.syncPaused)
        }
        Divider()
        Button("删除…", role: .destructive) { model.remove(ids) }
    }
}
struct DeckView: View {
    @ObservedObject var model: Engine
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    var body: some View {
        VStack(spacing: 12) {
            if let clip = model.preview {
                LargePreview(model: model, clip: clip).id(clip.id).padding(.horizontal, 24)
            } else if model.previewBusy {
                ProgressView().padding().background(.regularMaterial, in: Capsule()).frame(maxHeight: .infinity)
            }
            deck.frame(height: 324).disabled(model.editText != nil)
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }
    var deck: some View {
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
                        chips
                        tab("全部", "")
                        ForEach(model.groups, id: \.id) { c in
                            tab(c.title, c.id)
                                .contextMenu {
                                    Button("重命名") { model.rename(c) }
                                    Button("删除收藏板…") { model.removeGroup(c) }
                                }
                                .onDrag { model.provider(c) }
                                .onDrop(of: [Engine.dragType], isTargeted: nil) {
                                    model.drop($0, dest: c.id, boardTarget: true)
                                }
                        }
                    }
                }
                Button(action: model.newBoard) { Image(systemName: "plus") }.help("新建收藏板")
                Button(action: model.showSettings) { Image(systemName: "gearshape") }.help("偏好设置")
                Button(action: model.closePanel) { Image(systemName: "xmark") }.help("关闭")
            }.buttonStyle(.plain).padding(.horizontal, 5)
            if model.rows.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "rectangle.stack").font(.largeTitle)
                    if hasFilter { Button("清除筛选") { clearFilters() } }
                    Text(model.loading ? "正在读取…" : model.active ? "这里还没有匹配的记录" : "在偏好设置中开启记录，或导入历史").font(.headline)
                }.foregroundStyle(.secondary).frame(maxWidth: .infinity).frame(height: 226)
            } else {
                GeometryReader { viewport in
                    let tileWidth = Appearance.width(viewport.size.width - 10, model.density)
                    ScrollViewReader { reader in
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 12) {
                                ForEach(Array(model.rows.enumerated()), id: \.element.id) { idx, c in
                                    Tile(model: model, clip: c, index: idx, width: tileWidth)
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
                            }.scrollTargetLayout().padding(.horizontal, 5)
                        }.scrollTargetBehavior(.viewAligned(limitBehavior: .never)).coordinateSpace(name: "deck")
                            .onPreferenceChange(VisibleCards.self) { positions in
                                let ids = positions.sorted { $0.value < $1.value }.prefix(9).map(\.key)
                                if model.quickIDs != ids { model.quickIDs = ids }
                            }
                            .onAppear {
                                if let value = model.selection.last { reader.scrollTo(value) }
                            }
                            .onChange(of: model.selection.last) { _, value in
                                if let value {
                                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) {
                                        reader.scrollTo(value)
                                    }
                                }
                            }
                    }
                }.frame(height: 226)
            }
            statusBar
        }
        .padding(14).frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Color.primary.opacity(0.1)))
    }
    @ViewBuilder var statusBar: some View {
        HStack(spacing: 12) {
            if model.paused || !model.active {
                Label("已暂停", systemImage: "pause.circle")
            } else if let pending = model.incoming {
                Button("接收来自 \(pending.name) 的内容") { model.acceptCard() }.buttonStyle(.bordered)
                Button("忽略") { model.dismissCard() }
            } else if !model.peers.isEmpty {
                let offline = model.peers.filter { p in
                    let s = model.states[p.id] ?? ""
                    return s.contains("离线") || s.contains("不可用") || s.contains("等待")
                }
                if model.syncPaused || !offline.isEmpty {
                    Button(model.syncPaused ? "同步已暂停" : "有设备离线，查看同步") { model.showSettings() }.foregroundStyle(
                        .orange)
                } else {
                    Button {
                        model.filter.remoteOnly = model.filter.remoteOnly.isEmpty ? model.localDevice : ""
                        model.changed()
                    } label: {
                        Label("其他 Mac", systemImage: "desktopcomputer").foregroundStyle(
                            model.filter.remoteOnly.isEmpty ? Color.secondary : Color.accentColor)
                    }.help("只显示来自其他 Mac 的记录")
                }
            } else {
                Label("Slipdeck", systemImage: "rectangle.stack").foregroundStyle(.secondary)
            }
            if !model.notice.isEmpty {
                Button {
                    model.notice = ""
                    model.rebuildMenu()
                } label: {
                    Text(model.notice + " ×").lineLimit(1).foregroundStyle(.orange)
                }
            }
            Spacer(minLength: 2)
            if model.selection.count > 1 {
                Text("已选 \(model.selection.count) 条")
                Menu("移到收藏板") {
                    Button("新建并移入…") { model.newCollection(model.selection) }
                    ForEach(model.groups, id: \.id) { b in Button(b.title) { model.place(model.selection, in: b.id) }
                    }
                    Button("移出收藏板") { model.place(model.selection, in: "") }
                }.fixedSize()
                Button("删除…") { model.remove(model.selection) }
                Button("加入队列") { model.startStack() }
                Text(model.autoPaste ? (mergeText ? "↩ 合并粘贴" : "↩ 粘贴多项") : "↩ 复制多项")
            } else if model.editText != nil {
                Text("⌘↩ 使用副本　 Esc 取消编辑")
            } else {
                if model.modifiers {
                    Text("⌘1–9 快贴　 ⌘C 仅复制　 ⇧↩ 纯文本　 ⌘Y 预览")
                } else if model.preview != nil {
                    Text("← → 切换　 Esc 返回")
                } else if model.focusSearch && !model.filter.query.isEmpty {
                    Text("↑↓ 选择　 ⌘Y 预览")
                } else {
                    Text("空格 预览").foregroundStyle(.secondary)
                }
                Text(model.destination.isEmpty ? "↩ 粘贴" : model.destination).fontWeight(.medium)
            }
        }.buttonStyle(.plain).lineLimit(1).padding(.horizontal, 6).font(.system(size: 12))
    }
    func chip(_ label: String, _ clear: @escaping () -> Void) -> some View {
        Button {
            clear()
            model.changed()
        } label: {
            HStack(spacing: 4) {
                Text(label).lineLimit(1)
                Image(systemName: "xmark").font(.caption2)
            }
            .font(.caption).foregroundStyle(Color.accentColor).padding(.horizontal, 8).padding(.vertical, 5)
            .background(Color.accentColor.opacity(0.12), in: Capsule())
        }
    }
    @ViewBuilder var chips: some View {
        let f = model.filter
        if let g = f.smart { chip(g.rawValue) { model.filter.smart = nil } }
        if !f.app.isEmpty { chip(model.sourceName(f.app)) { model.filter.app = "" } }
        if !f.device.isEmpty { chip(f.device) { model.filter.device = "" } }
        if !f.remoteOnly.isEmpty { chip("其他 Mac") { model.filter.remoteOnly = "" } }
        if let k = Kind(rawValue: f.kind) { chip(k.label) { model.filter.kind = "" } }
        if f.since > 0 {
            chip("近 \(Int(((Date().timeIntervalSince1970-f.since)/86400).rounded())) 天") { model.filter.since = 0 }
        }
        ForEach(Array(Set(SearchTerms(f.query).tokens)).sorted(), id: \.self) { token in
            chip(token) {
                model.filter.query = f.query.replacingOccurrences(of: token, with: "").trimmingCharacters(
                    in: .whitespaces)
            }
        }
    }
    func clearFilters() {
        model.filter = Filter(query: SearchTerms(model.filter.query).text, board: model.filter.board)
        model.changed()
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
            Menu("智能分类") {
                ForEach(SmartGroup.allCases, id: \.self) { g in
                    Button(g.rawValue) {
                        model.filter.smart = g
                        model.changed()
                    }
                }
            }
            Menu("卡片密度") {
                Picker(
                    "密度",
                    selection: Binding(
                        get: { model.density },
                        set: {
                            model.density = $0
                            model.persist()
                        })
                ) {
                    Text("紧凑").tag(0)
                    Text("标准").tag(1)
                    Text("宽松").tag(2)
                }
            }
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
                    Button(model.sourceName(app)) {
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
                clearFilters()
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
            || model.filter.since > 0 || !model.filter.remoteOnly.isEmpty || model.filter.smart != nil
            || !SearchTerms(model.filter.query).tokens.isEmpty
    }
}
