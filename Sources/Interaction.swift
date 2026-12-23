import AppKit
import Carbon

extension Engine {
    @objc func toggle() {
        if panel == nil { setupPanel() }
        if panel.isVisible {
            closePanel()
            return
        }
        guard !locked && !privacy else {
            NSSound.beep()
            return
        }
        target = NSWorkspace.shared.frontmostApplication
        focus = lab ? nil : FocusSnapshot(target)
        destination =
            !autoPaste
            ? "↩ 复制"
            : !AXIsProcessTrusted()
                ? "缺少辅助功能权限 · ⌘C 复制"
                : focus == nil || IsSecureEventInputEnabled()
                    ? "未识别输入框 · ⌘C 复制" : "↩ 粘贴到 " + (target?.localizedName ?? "原应用")
        opening = board.changeCount
        session += 1
        filter = Filter()
        fromEnd = false
        selectOnLoad = true
        selection = []
        focusSearch = true
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let screen { panel.fit(to: screen.visibleFrame) }
        reload()
        panel.animationBehavior = .utilityWindow
        panel.makeKeyAndOrderFront(nil)
    }
    func closePanel() {
        session += 1
        generation += 1
        pendingSearch?.cancel()
        panel?.orderOut(nil)
        pendingReturn = nil
        modifiers = false
        highlight = ""
        endPreview()
        focusSearch = false
        dragging = nil
        quickIDs = []
        rows = []
        selection = []
        target = nil
        focus = nil
    }
    func windowDidResignKey(_ notification: Notification) {
        // orderOut also emits a resign notification. Do not invalidate a paste
        // that has already closed the panel and is waiting to re-check the target.
        let openSession = session
        DispatchQueue.main.async {
            guard self.session == openSession, self.panel.isVisible, !self.panel.isKeyWindow, !self.presenting else {
                return
            }
            self.closePanel()
        }
    }
    func reloadIfOpen() { if panel?.isVisible == true { reload() } }
    func reload(searching: Bool = false, append: Bool = false) {
        pendingSearch?.cancel()
        generation += 1
        let g = generation
        let f = parsedFilter()
        highlight = SearchTerms(f.query).text.trimmingCharacters(in: .whitespacesAndNewlines)
        let reverse = fromEnd
        let offset = append ? rows.count : 0
        // Keep previously visible pages across incoming writes and leave space
        // for an insertion that would otherwise move the selection off the edge.
        let count =
            (append || selectOnLoad)
            ? 80
            : max(
                80, rows.count + (selection.last == (reverse ? rows.first : rows.last)?.id && !rows.isEmpty ? 1 : 0))
        loading = true
        let openSession = session
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            do {
                let found = try self.store.search(f, limit: count + 1, offset: offset, reverse: reverse)
                let groups = try self.store.boards()
                DispatchQueue.main.async {
                    guard g == self.generation else { return }
                    self.loading = false
                    self.groups = groups
                    self.applyPage(found, count: count, append: append)
                    if let wait = self.pendingReturn {
                        self.pendingReturn = nil
                        if wait.generation == g, self.session == openSession, self.panel.isKeyWindow,
                            !self.selection.isEmpty
                        {
                            self.deliver(self.selection, plain: wait.plain)
                        }
                    }
                }
                // Facets can scan the whole library. They are never required to draw the first card.
                if !searching && !append {
                    let apps = try self.store.facets(false)
                    let devices = try self.store.facets(true)
                    DispatchQueue.main.async {
                        guard self.session == openSession else { return }
                        self.apps = apps
                        self.devices = devices
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    guard g == self.generation else { return }
                    self.loading = false
                    self.pendingReturn = nil
                    self.rows = []
                    self.selection = []
                    self.canPage = false
                    self.report("搜索失败")
                }
            }
        }
        pendingSearch = work
        q.asyncAfter(deadline: .now() + (searching ? 0.008 : 0), execute: work)
    }
    func applyPage(_ found: [Clip], count: Int, append: Bool) {
        canPage = found.count > count
        let page = Array(found.prefix(count))
        if append {
            let loaded = Set(rows.map(\.id))
            let fresh = page.filter { !loaded.contains($0.id) }
            if fromEnd { rows.insert(contentsOf: fresh.reversed(), at: 0) } else { rows += fresh }
            return
        }
        rows = fromEnd ? Array(page.reversed()) : page
        if selectOnLoad {
            selectOnLoad = false
            selection = (fromEnd ? rows.last : rows.first).map { [$0.id] } ?? []
        } else if !selection.isEmpty {
            let visible = Set(rows.map(\.id))
            if !selection.allSatisfy(visible.contains) {
                // Never replace a missing selection with another entry, even on a later refresh.
                selection = []
                endPreview()
                report("列表已变化，请重新选择")
            }
        }
    }
    func changed(reverse: Bool = false) {
        fromEnd = reverse
        selectOnLoad = true
        selection = []
        endPreview()
        reload(searching: true)
    }
    func choose(_ i: Int, extend: Bool = false, toggle: Bool = false) {
        guard !loading, rows.indices.contains(i) else { return }
        let id = rows[i].id
        if toggle {
            if selection.contains(id) { selection.removeAll { $0 == id } } else { selection.append(id) }
        } else if extend, let anchor = rows.firstIndex(where: { $0.id == selection.first }) {
            selection = stride(from: anchor, through: i, by: i < anchor ? -1 : 1).map { rows[$0].id }
        } else {
            selection = [id]
        }
        if (fromEnd ? i < 5 : i >= rows.count - 5) && !loading && canPage { reload(searching: true, append: true) }
        if preview != nil || previewBusy {
            if selection.count == 1, let current = selection.first { showPreview(current) } else { endPreview() }
        }
    }
    func switchGroup(_ delta: Int) {
        let all = [""] + groups.map(\.id)
        filter.board = all[((all.firstIndex(of: filter.board) ?? 0) + delta + all.count) % all.count]
        changed()
    }
    func selected(_ id: String) -> [String] { selectionIndex[id] != nil ? selection : [id] }
    func handle(_ e: NSEvent) -> Bool {
        if e.type == .flagsChanged {
            if modifiers != e.modifierFlags.contains(.command) { modifiers = e.modifierFlags.contains(.command) }
            return false
        }
        if e.type == .scrollWheel {
            guard preview == nil, abs(e.scrollingDeltaY) > abs(e.scrollingDeltaX), !e.hasPreciseScrollingDeltas else {
                return false
            }
            let i = rows.firstIndex { $0.id == selection.last } ?? 0
            choose(max(0, min(rows.count - 1, i + (e.scrollingDeltaY < 0 ? 1 : -1))))
            return true
        }
        if (panel.firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
        let cmd = e.modifierFlags.contains(.command)
        let shift = e.modifierFlags.contains(.shift)
        let key = Int(e.keyCode)
        if editText != nil {
            if key == kVK_Escape {
                editText = nil
                return true
            }
            if cmd && (key == kVK_Return || key == kVK_ANSI_KeypadEnter) {
                sendEdit()
                return true
            }
            return false
        }
        if previewBusy && (key == kVK_Return || key == kVK_ANSI_KeypadEnter || cmd && key == kVK_ANSI_C) {
            return true
        }
        if cmd, preview != nil && key == kVK_ANSI_A { return false }
        if cmd, preview != nil, key == kVK_ANSI_C, !shift, let text = panel.firstResponder as? NSTextView,
            text.selectedRange().length > 0
        {
            let selected = (text.string as NSString).substring(with: text.selectedRange())
            deliver(selection, plain: true, copyOnly: true, replacement: selected)
            return true
        }
        if !e.isARepeat,
            loading && selectOnLoad && !filter.query.isEmpty
                && e.modifierFlags.intersection([.command, .option, .control]).isEmpty
                && (key == kVK_Return || key == kVK_ANSI_KeypadEnter)
        {
            pendingReturn = (generation, shift)
            return true
        }
        pendingReturn = nil
        if cmd, !e.modifierFlags.intersection([.control, .option]).isEmpty { return false }
        if loading
            && ((cmd && [kVK_ANSI_C, kVK_ANSI_R, kVK_Delete, kVK_ANSI_Y].contains(key))
                || key == kVK_Space && filter.query.isEmpty)
        {
            return true
        }
        let digits = [
            kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8,
            kVK_ANSI_9,
        ]
        let number =
            e.charactersIgnoringModifiers.flatMap { Int($0) } ?? digits.firstIndex(of: Int(e.keyCode)).map { $0 + 1 }
        if cmd, let n = number, n > 0, n <= 9 {
            guard preview == nil, !previewBusy, !loading, selection.count <= 1, n <= quickIDs.count,
                rows.contains(where: { $0.id == quickIDs[n - 1] })
            else { return true }
            deliver([quickIDs[n - 1]], plain: shift)
            return true
        }
        let i = rows.firstIndex { $0.id == selection.last } ?? 0
        if cmd {
            switch key {
            case kVK_ANSI_C:
                if shift {
                    startStack()
                } else if let text = panel.firstResponder as? NSTextView, text.selectedRange().length > 0 {
                    return false
                } else {
                    deliver(selection, copyOnly: true)
                }
            case kVK_ANSI_Y:
                if preview != nil || previewBusy {
                    endPreview()
                } else if let id = selection.last {
                    showPreview(id)
                }
            case kVK_ANSI_T: togglePause()
            case kVK_ANSI_R: if let c = rows.first(where: { $0.id == selection.last }) { rename(c) }
            case kVK_ANSI_N where shift: newBoard()
            case kVK_ANSI_A where filter.query.isEmpty:
                let f = parsedFilter()
                let g = generation
                guard !loading else { return true }
                let previous = selection
                loading = true
                q.async {
                    let ids = try? self.store.selectionIDs(f)
                    DispatchQueue.main.async {
                        guard self.generation == g else { return }
                        self.loading = false
                        guard previous == self.selection else { return }
                        guard let ids else {
                            self.report("无法全选")
                            return
                        }
                        self.selection = ids
                    }
                }
            case kVK_ANSI_F:
                endPreview()
                focusSearch = false
                DispatchQueue.main.async { self.focusSearch = true }
            case kVK_LeftArrow: switchGroup(-1)
            case kVK_RightArrow: switchGroup(1)
            case kVK_UpArrow: if fromEnd { changed() } else { choose(0) }
            case kVK_DownArrow: if !fromEnd && canPage { changed(reverse: true) } else { choose(rows.count - 1) }
            case kVK_Delete: remove(selection)
            case kVK_ANSI_Comma: showSettings()
            default: return false
            }
            return true
        }
        switch key {
        case kVK_Escape:
            if preview != nil || previewBusy {
                endPreview()
            } else {
                closePanel()
            }
        case kVK_Return, kVK_ANSI_KeypadEnter: deliver(selection, plain: shift)
        case kVK_Tab: switchGroup(shift ? -1 : 1)
        case kVK_LeftArrow, kVK_RightArrow:
            if preview == nil && !previewBusy && !filter.query.isEmpty && focusSearch
                && !e.modifierFlags.contains(.option)
            {
                return false
            }
            choose(i + (key == kVK_LeftArrow ? -1 : 1), extend: shift)
        case kVK_DownArrow, kVK_UpArrow: choose(i + (key == kVK_DownArrow ? 1 : -1), extend: shift)
        case kVK_Space:
            if preview == nil && !previewBusy && !filter.query.isEmpty && focusSearch { return false }
            if preview != nil || previewBusy {
                endPreview()
            } else if let id = selection.last {
                showPreview(id)
            }
        default: return false
        }
        return true
    }
    func endPreview() {
        previewSerial += 1
        editText = nil
        previewBusy = false
        preview = nil
        previewImage = nil
        if panel?.expanded == true {
            panel.expanded = false
            refitPanel()
            if panel.isVisible { focusSearch = true }
        }
    }
    func showPreview(_ key: String) {
        let n = session
        previewSerial += 1
        let request = previewSerial
        previewBusy = true
        preview = nil
        previewImage = nil
        editText = nil
        focusSearch = false
        panel?.expanded = true
        refitPanel()
        q.async {
            let result = try? self.store.get(key)
            let image = result.flatMap { Clipboard.thumbnail($0, size: 3000) }
            DispatchQueue.main.async {
                guard self.session == n, self.previewSerial == request else { return }
                guard self.selection.last == key, let clip = result, !clip.removed else {
                    self.endPreview()
                    return
                }
                self.previewBusy = false
                self.preview = clip
                self.previewImage = image.map { NSImage(cgImage: $0, size: .zero) }
            }
        }
    }
    func thumbnail(_ key: String, then: @escaping (NSImage, String) -> Void) {
        if let cached = imageCache.object(forKey: key as NSString) {
            then(cached, cached.accessibilityDescription ?? "")
            return
        }
        let n = session
        q.async {
            guard let c = try? self.store.get(key), let image = Clipboard.thumbnail(c, size: 480) else { return }
            let size = Appearance.size(c)
            DispatchQueue.main.async {
                guard n == self.session else { return }
                let result = NSImage(cgImage: image, size: .zero)
                self.imageCache.setObject(result, forKey: key as NSString, cost: image.width * image.height * 4)
                result.accessibilityDescription = size
                then(result, size)
            }
        }
    }
    func deliver(
        _ ids: [String], plain: Bool = false, copyOnly: Bool = false, next: Bool = false, replacement: String? = nil
    ) {
        if !next && editText != nil && replacement == nil { return }
        guard next || (!previewBusy && (preview == nil || replacement != nil || ids == [preview?.id ?? ""])) else {
            return
        }
        guard !sending, !ids.isEmpty, !locked, !privacy, !lab else { return }
        guard next || (!loading && panel.isKeyWindow) else {
            NSSound.beep()
            return
        }
        let previous = next ? NSWorkspace.shared.frontmostApplication : target
        let original = next ? FocusSnapshot(previous) : focus
        let expected = next ? board.changeCount : opening
        let initialPreview = previewSerial
        let n = session
        let paste = autoPaste && !copyOnly
        sending = true
        q.async {
            do {
                var payload = [Clip]()
                var size = 0
                for id in ids {
                    guard let item = try self.store.get(id), !item.removed else { throw Fault.changed }
                    for part in item.parts { for d in part.values { size += d.count } }
                    guard size <= byteLimit else { throw Fault.oversize }
                    payload.append(item)
                }
                if let replacement {
                    guard !replacement.isEmpty, ids.count == 1 else { throw Fault.format }
                    payload = [try Clip.make([[textType: Data(replacement.utf8)]], app: "Slipdeck", device: "")]
                }
                let clips = payload
                DispatchQueue.main.async {
                    var posting = false
                    defer { if !posting { self.sending = false } }
                    guard self.session == n, !self.locked, !self.privacy,
                        next || (self.panel.isKeyWindow && self.previewSerial == initialPreview)
                    else {
                        return
                    }
                    if paste {
                        guard let app = previous, app.processIdentifier != getpid(), !app.isTerminated,
                            app == NSWorkspace.shared.frontmostApplication, !IsSecureEventInputEnabled(),
                            original?.current() == true, AXIsProcessTrusted()
                        else {
                            self.report("未粘贴，请检查目标和辅助功能，⌘C 可仅复制")
                            NSSound.beep()
                            return
                        }
                    }
                    do {
                        let new = try Clipboard.write(clips, to: self.board, plain: plain, expected: expected)
                        self.seen = new
                        self.closePanel()
                        if paste, let app = previous {
                            posting = true
                            self.sendPaste(app, token: new, next: next, original: original)
                        } else if next {
                            self.advance()
                        }
                    } catch {
                        self.report("剪贴板已变化、引用失效或格式不可用")
                        NSSound.beep()
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self.sending = false
                    self.report("内容已删除或超出限制")
                }
            }
        }
    }
    private func sendPaste(_ app: NSRunningApplication, token: Int, next: Bool, original: FocusSnapshot?) {
        let n = session
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            defer { self.sending = false }
            guard self.session == n, !self.locked, !self.privacy, original?.current() == true,
                app == NSWorkspace.shared.frontmostApplication, self.board.changeCount == token,
                !IsSecureEventInputEnabled(),
                let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
                let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false)
            else {
                self.report("焦点变化，已取消自动粘贴")
                return
            }
            down.flags = .maskCommand
            up.flags = .maskCommand
            down.postToPid(app.processIdentifier)
            up.postToPid(app.processIdentifier)
            if next { self.advance() }
        }
    }
    func startStack() {
        guard !lab, !locked, !privacy else { return }
        if panel?.isVisible == true {
            guard !loading, !selection.isEmpty else { return }
            stack = selection
            waitingStack = false
            closePanel()
        } else {
            stack = []
            waitingStack = true
            seen = board.changeCount
        }
        rebuildMenu()
        if waitingStack || !stack.isEmpty {
            let ok = keys.register(3, key: kVK_ANSI_V, mods: cmdKey | optionKey) { [weak self] in self?.pasteNext() }
            report(ok ? "顺序粘贴 · ⌥⌘V" : "请从菜单栏依次粘贴")
        }
    }
    @objc func pasteNext() { if let first = stack.first { deliver([first], next: true) } }
    func advance() {
        if !stack.isEmpty { stack.removeFirst() }
        if stack.isEmpty { cancelStack() } else { rebuildMenu() }
    }
    @objc func cancelStack() {
        session += 1
        waitingStack = false
        keys.remove(3)
        stack = []
        notice = ""
        rebuildMenu()
    }
    func prompt(_ title: String, _ value: String? = nil) -> String? {
        presenting = true
        defer {
            presenting = false
            panel.makeKeyAndOrderFront(nil)
        }
        let alert = NSAlert()
        alert.messageText = title
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 290, height: 26))
        if let value {
            field.stringValue = value
            alert.accessoryView = field
            alert.window.initialFirstResponder = field
        }
        alert.addButton(withTitle: "确定")
        alert.addButton(withTitle: "取消")
        alert.window.level = .modalPanel
        panel.orderOut(nil)
        return alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
    }
    func newBoard() { if let name = prompt("新建收藏板", ""), !name.isEmpty { run { try $0.add(.group(name)) } } }
    func rename(_ c: Clip) {
        if let name = prompt("重命名", c.title), !c.isBoard || !name.isEmpty {
            run { try $0.edit([c.id]) { $0.title = name } }
        }
    }
    func remove(_ ids: [String]) {
        guard !ids.isEmpty, prompt("删除 \(ids.count) 条记录？已配对设备也会删除。") != nil else { return }
        run { try $0.edit(ids) { $0.removed = true } }
    }
    func removeGroup(_ c: Clip) {
        guard prompt("删除收藏板并将内容移回历史？") != nil else { return }
        filter.board = ""
        run { try $0.deleteBoard(c.id) }
    }
    func move(_ id: String, before dest: String, boards: Bool) {
        run { try $0.reorder(id, before: dest, group: boards) }
    }
}
