import AppKit
import SwiftUI

// Reads the drag's private pasteboard, never the user's General pasteboard.
final class RecoveryTarget: NSView {
    var accept: ((NSPasteboard) -> Bool)?
    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.string, .URL, .fileURL, .png, .tiff, .rtf, .html])
    }
    required init?(coder: NSCoder) { nil }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        accept?(sender.draggingPasteboard) ?? false
    }
}
struct RecoveryDrop: NSViewRepresentable {
    let process: (NSPasteboard) -> Bool
    func makeNSView(context: Context) -> RecoveryTarget { RecoveryTarget(frame: .zero) }
    func updateNSView(_ view: RecoveryTarget, context: Context) { view.accept = process }
}
struct Recovery: View {
    @ObservedObject var model: Engine
    @LocalState private var boards = [Clip]()
    @LocalState private var chosen = ""
    @LocalState private var message = "从 Paste 拖入一条记录"
    @LocalState private var slots = [RepairSlot]()
    @LocalState private var selection = ""
    @LocalState private var pending: Clip?
    @LocalState private var busy = false
    @LocalState private var task = UUID()
    private var permitted: Bool { model.syncPaused && !model.active && !model.privacy && !model.locked }
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text("补录未识别的收藏").font(.title3.bold())
                Spacer()
                Button("读取本机缺项") { inspect(ImportCopy.setapp) }.disabled(!permitted || busy || pending != nil)
                Button("读取副本缺项…") { inspect() }.disabled(!permitted || busy || pending != nil)
            }
            if !permitted {
                Text("请先关闭记录、暂停同步并退出隐私模式。").foregroundStyle(.secondary)
            } else {
                Text("导入可读记录后，从同一来源读取缺项。按原收藏板与标题核对，拖入对应记录并确认。").foregroundStyle(.secondary)
                Picker("待补录（\(slots.count)）", selection: $selection) {
                    Text("手动新增").tag("")
                    ForEach(slots) { slot in
                        Text(label(slot)).tag(slot.id)
                    }
                }.disabled(pending != nil || busy)
                if selection.isEmpty {
                    Picker("保存到", selection: $chosen) {
                        Text("历史记录").tag("")
                        ForEach(boards, id: \.id) { group in Text(group.title).tag(group.id) }
                    }.disabled(pending != nil || busy)
                } else {
                    Text("使用原收藏板、排序、标题和时间。仅保存拖入的内容。").font(.callout)
                }
                if let item = pending {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("核对内容 · " + item.kind.label).font(.headline)
                        Text(String(item.display.prefix(90))).fontWeight(.medium).lineLimit(1)
                        Text(String(item.text.prefix(280))).lineLimit(3).privacySensitive()
                        HStack {
                            Spacer()
                            Button("取消") {
                                pending = nil
                                message = "未保存，可重新拖入"
                            }
                            Button("确认保存") { save(item) }.buttonStyle(.borderedProminent)
                        }.disabled(busy)
                    }.padding().frame(maxWidth: .infinity, alignment: .leading).background(
                        .quaternary, in: RoundedRectangle(cornerRadius: 12))
                } else {
                    VStack(spacing: 10) {
                        if busy {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "square.and.arrow.down").font(.largeTitle)
                        }
                        Text(message)
                    }.frame(maxWidth: .infinity, minHeight: 128)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 16))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16).strokeBorder(
                                style: StrokeStyle(lineWidth: 1, dash: [6])
                            ).foregroundStyle(.secondary)
                        )
                        .overlay(RecoveryDrop(process: process))
                }
                Text("不会改写系统剪贴板。已存在、主动删除或排除的项目不加入待补录清单。").font(.caption)
            }
        }.padding(24).onAppear { refresh() }
            .onChange(of: permitted) { _, enabled in
                reset()
                if enabled { refresh() }
            }
            .onDisappear { reset() }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { event in
                if let win = event.object as? NSWindow, win === model.preferences { reset() }
            }
    }
    private func label(_ slot: RepairSlot) -> String {
        let c = slot.original
        let board = boards.first { $0.id == c.board }?.title ?? ""
        let when = Date(timeIntervalSince1970: c.time).formatted(date: .numeric, time: .shortened)
        return "\(board)  ·  \(c.kind.label)  ·  \(c.title.isEmpty ? when : String(c.title.prefix(24)))"
    }
    private func reset() {
        task = UUID()
        slots = []
        boards = []
        pending = nil
        selection = ""
        chosen = ""
        busy = false
        message = "从 Paste 拖入一条记录"
    }
    private func refresh() {
        guard permitted else { return }
        let id = task
        model.q.async {
            let entries = (try? model.store.boards()) ?? []
            DispatchQueue.main.async { if id == task && permitted { boards = entries } }
        }
    }
    private func inspect(_ local: URL? = nil) {
        let dir: URL
        if let local {
            dir = local
        } else {
            let p = NSOpenPanel()
            p.canChooseDirectories = true
            p.canChooseFiles = false
            guard p.runModal() == .OK, let chosen = p.url else { return }
            dir = chosen
        }
        let root = model.store.url.deletingLastPathComponent()
        reset()
        busy = true
        message = "只读检查副本…"
        let id = task
        let excluded = model.exclusions
        DispatchQueue.global(qos: .utility).async {
            do {
                var found = [RepairSlot]()
                let result = try ImportCopy(source: dir, under: root).scan(
                    excluded: excluded, missing: { found.append($0) })
                let candidates = found
                model.q.async {
                    let groups = (try? model.store.boards()) ?? []
                    let list = try? model.store.availableRepairs(candidates)
                    DispatchQueue.main.async {
                        guard id == task, permitted else { return }
                        busy = false
                        boards = groups
                        guard let list else {
                            message = "无法读取本地记录"
                            return
                        }
                        slots = list
                        selection = list.first?.id ?? ""
                        if list.isEmpty {
                            message = groups.isEmpty && result.missingFavorites > 0 ? "请先在迁移页导入收藏板" : "没有可补录的缺项"
                        } else {
                            message = "请拖入所选收藏的原始内容"
                        }
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    if id == task {
                        busy = false
                        message = "请检查副本目录和权限"
                    }
                }
            }
        }
    }
    private func process(_ pb: NSPasteboard) -> Bool {
        guard permitted, !busy, pending == nil else { return false }
        do {
            var c = try Clipboard.capture(
                pb, app: "com.wiheads.paste-setapp", device: "Paste", excluded: model.exclusions)
            if !selection.isEmpty {
                guard let slot = slots.first(where: { $0.id == selection }) else { throw Fault.changed }
                c = try slot.applying(c, excluded: model.exclusions)
            } else {
                c.board = chosen
                c.rank = c.time
                c.id = "drag-" + hash(Data((chosen + c.id).utf8))
            }
            pending = c
            return true
        } catch {
            message = "未导入，内容受保护、过大或与所选类型不符"
            return false
        }
    }
    private func save(_ c: Clip) {
        guard permitted, !busy else { return }
        busy = true
        let id = task
        let excluded = model.exclusions
        model.q.async {
            do {
                try Privacy.validate(c.parts, from: c.app, excluded: excluded)
                try model.store.acceptRepair(c)
                DispatchQueue.main.async {
                    guard id == task else { return }
                    slots.removeAll { $0.id == c.id }
                    selection = slots.first?.id ?? ""
                    pending = nil
                    busy = false
                    message = slots.isEmpty ? "已保存" : "已保存，请核对下一条"
                }
            } catch {
                DispatchQueue.main.async {
                    if id == task {
                        pending = nil
                        busy = false
                        message = "未写入，请检查是否已存在或已删除"
                    }
                }
            }
        }
    }
}
