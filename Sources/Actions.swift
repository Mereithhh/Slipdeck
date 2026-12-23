import AppKit
import UniformTypeIdentifiers

extension Engine {
    func parsedFilter() -> Filter {
        var f = filter
        let query = SearchTerms(f.query).app
        if !query.isEmpty {
            f.appAliases = apps.filter { sourceName($0).localizedCaseInsensitiveContains(query) }
        }
        return f
    }
    func sourceName(_ app: String) -> String {
        if let name = aliases[app] { return name }
        let name =
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: app)?.deletingPathExtension().lastPathComponent
            ?? app.split(separator: ".").last.map(String.init) ?? ""
        aliases[app] = name
        return name
    }
    func offer(_ id: String, to peer: Peer) {
        guard !syncPaused, !privacy, !locked else { return }
        let epoch = onlineEpoch
        let pending = "正在发送到 \(peer.name)…"
        report(pending)
        DispatchQueue.main.asyncAfter(deadline: .now() + 32) { [weak self] in
            if self?.notice == pending && self?.onlineEpoch == epoch { self?.report("对方尚未确认送达，请在同步完成后重试") }
        }
        q.async {
            let sent = self.links.first(where: { $0.peer.id == peer.id })?.offerCard(id) == true
            if !sent {
                DispatchQueue.main.async {
                    if self.onlineEpoch == epoch { self.report("请确认对端在线，且已更新到 0.4 或更高版本") }
                }
            }
        }
    }
    @objc func dismissCard() {
        incoming = nil
        rebuildMenu()
    }
    @objc func acceptCard() {
        guard let offer = incoming, !locked, !syncPaused, !privacy, !sending else { return }
        let expected = board.changeCount
        let excluded = exclusions
        q.async {
            let item = try? self.store.get(offer.id)
            DispatchQueue.main.async {
                guard self.incoming?.token == offer.token, !self.locked, !self.syncPaused, !self.privacy,
                    !self.sending
                else { return }
                defer { self.dismissCard() }
                do {
                    guard let item, !item.removed, !item.isBoard else { throw Fault.changed }
                    try Privacy.validate(item.parts, from: item.app, excluded: excluded)
                    self.seen = try Clipboard.write([item], to: self.board, plain: false, expected: expected)
                    self.report("已复制，按 ⌘V 粘贴")
                    if self.panel?.isVisible == true { self.closePanel() }
                } catch { self.report("未接收，剪贴板已变化或内容不可用") }
            }
        }
    }
    func sendEdit(copy: Bool = false) {
        guard let editText, !editText.isEmpty, let preview, selection == [preview.id] else { return }
        deliver([preview.id], plain: true, copyOnly: copy, replacement: editText)
    }
    func place(_ ids: [String], in group: String) {
        let stamp = Date().timeIntervalSince1970
        run { store in
            var pos = 0
            try store.edit(ids) {
                $0.board = group
                $0.rank = group.isEmpty ? 0 : stamp - Double(pos) * 0.00001
                pos += 1
            }
        }
    }
    func newCollection(_ ids: [String]) {
        guard !ids.isEmpty, let title = prompt("新建收藏板并移入 \(ids.count) 条", ""), !title.isEmpty else { return }
        let group = Clip.group(title)
        run({ try $0.add(group) }, then: { self.place(ids, in: group.id) })
    }
    static let dragType = UTType(exportedAs: "cv.wang.slipdeck.move", conformingTo: .data)
    func provider(_ clip: Clip) -> NSItemProvider {
        let p = NSItemProvider()
        guard !locked, !privacy else { return p }
        p.suggestedName =
            clip.kind == .image ? "Image.png" : clip.kind == .file ? String(clip.text.prefix(150)) : "Slipdeck"
        let token = UUID().uuidString
        dragToken = token
        dragging = clip.id
        p.registerDataRepresentation(forTypeIdentifier: Self.dragType.identifier, visibility: .ownProcess) { done in
            done(Data(token.utf8), nil)
            return nil
        }
        guard !clip.isBoard else { return p }
        // Resolve the full, original representation on demand. Never export the truncated card.
        let formats: [String]
        switch clip.kind {
        case .file: formats = [fileType, textType]
        case .image: formats = ["public.png", "public.tiff"]
        case .link: formats = ["public.url", textType]
        case .rich: formats = [textType, "public.rtf", "public.html"]
        default: formats = [textType]
        }
        let n = session
        let epoch = dragToken
        for type in formats {
            p.registerDataRepresentation(forTypeIdentifier: type, visibility: .all) { [weak self] done in
                guard let self else {
                    done(nil, Fault.changed)
                    return nil
                }
                self.q.async {
                    let bytes: Data?
                    if let c = try? self.store.get(clip.id), !c.removed {
                        bytes = Self.dragData(c, type)
                    } else {
                        bytes = nil
                    }
                    DispatchQueue.main.async {
                        guard !self.locked, !self.privacy, self.dragToken == epoch,
                            self.session == n || self.session == n + 1, let bytes
                        else {
                            done(nil, Fault.changed)
                            return
                        }
                        done(bytes, nil)
                    }
                }
                return nil
            }
        }
        return p
    }
    static func dragData(_ c: Clip, _ type: String) -> Data? {
        if type == textType && !c.text.isEmpty { return Data(c.text.utf8) }
        if type == "public.url", let u = URL(string: c.text),
            ["https", "http"].contains(u.scheme?.lowercased() ?? "")
        {
            return u.dataRepresentation
        }
        if type == fileType {
            guard let data = c.parts.first?[type], let url = URL(dataRepresentation: data, relativeTo: nil),
                url.isFileURL,
                ["", "localhost"].contains(url.host ?? ""), FileManager.default.fileExists(atPath: url.path)
            else { return nil }
            return data
        }
        if let data = c.parts.first?[type] { return data }
        if c.kind == .image, let image = Clipboard.thumbnail(c, size: 8192) {
            return NSBitmapImageRep(cgImage: image).representation(
                using: type == "public.png" ? .png : .tiff, properties: [:])
        }
        return nil
    }
    func drop(_ items: [NSItemProvider], dest: String, boardTarget: Bool) -> Bool {
        guard let item = items.first, let id = dragging, id != dest, !locked, !privacy else { return false }
        let token = dragToken
        let isBoard = groups.contains { $0.id == id }
        guard boardTarget || (!isBoard && !filter.board.isEmpty) else { return false }
        let ids = selected(id)
        item.loadDataRepresentation(forTypeIdentifier: Self.dragType.identifier) { data, _ in
            DispatchQueue.main.async {
                guard data == Data(token.utf8), token == self.dragToken, self.dragging == id, !self.locked,
                    !self.privacy
                else { return }
                self.dragging = nil
                if boardTarget && !isBoard {
                    self.place(ids, in: dest)
                } else {
                    self.move(id, before: dest, boards: isBoard)
                }
            }
        }
        return true
    }
}
