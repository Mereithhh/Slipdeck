import AppKit
import Carbon
import ServiceManagement
import SwiftUI

final class DeckPanel: NSPanel {
    // Use logical screen points. Respect a side-mounted Dock and displays left of the primary.
    var expanded = false
    func fit(to area: NSRect) {
        guard area.width > 0, area.height > 0 else { return }
        let height = min(expanded ? min(910, max(324, area.height - 24)) : 324, max(0, area.height))
        let gap = min(12, area.height - height)
        setFrame(NSRect(x: area.minX, y: area.minY + gap, width: area.width, height: height), display: isVisible)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
final class Engine: NSObject, ObservableObject, NSApplicationDelegate, NSWindowDelegate {
    let defaults: UserDefaults
    let q = DispatchQueue(label: "cv.wang.slipdeck.storage", qos: .userInitiated)
    let store: Store
    let lab: Bool
    let board: NSPasteboard
    let keys = HotKeys()
    var links = [Link]()
    var panel: DeckPanel!
    var preferences: NSWindow?
    var status: NSStatusItem!
    var target: NSRunningApplication?
    var monitor: Any?
    var timer: Timer?
    var labCaptured: (() -> Void)?
    @Published var fast = false
    var pendingSearch: DispatchWorkItem?
    var generation = 0, seen = 0, opening = 0, session = 0
    var suspended = Set<String>()
    let captureGate = Gate()
    var focus: FocusSnapshot?
    var waitingStack = false
    var capturing = false
    @Published var locked = false
    var sending = false, presenting = false
    var dragToken = UUID().uuidString
    var dragging: String?
    var previewSerial = 0
    var pendingReturn: (generation: Int, plain: Bool)?
    @Published var editText: String?
    @Published var previewBusy = false
    @Published var modifiers = false
    @Published var density = 1
    @Published var singleClick = false
    @Published var destination = ""
    @Published var incoming: (id: String, name: String, token: UUID)?
    @Published var localDevice = ""
    @Published var highlight = ""
    var onlineEpoch = 0
    var aliases: [String: String] = [:]
    var lastClean = Date.distantPast
    var canPage = true
    @Published var loading = false
    var fromEnd = false
    var selectOnLoad = true
    private(set) var selectionIndex = [String: Int]()
    let imageCache = NSCache<NSString, NSImage>()
    @Published var quickIDs = [String]()
    @Published var rows = [Clip]()
    @Published var groups = [Clip]()
    @Published var apps = [String]()
    @Published var devices = [String]()
    @Published var selection = [String]() {
        didSet {
            selectionIndex = Dictionary(selection.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
        }
    }
    @Published var filter = Filter()
    @Published var preview: Clip?
    @Published var previewImage: NSImage?
    @Published var stack = [String]()
    @Published var peers = [Peer]()
    @Published var states = [String: String]()
    @Published var notice = ""
    @Published var active = false
    @Published var paused = false
    @Published var privacy = false
    @Published var syncPaused = true
    @Published var shortcut = 0
    @Published var days = 30
    @Published var limit = 100000
    @Published var excluded = ""
    @Published var recognize = false
    @Published var autoPaste = true
    @Published var login = false
    @Published var focusSearch = false
    var exclusions: [String] {
        excluded.components(separatedBy: CharacterSet(charactersIn: ",，\n ")).filter { !$0.isEmpty }
    }
    var deviceName: String { Host.current().localizedName ?? "Mac" }
    init(at root: URL, lab: Bool) throws {
        self.lab = lab
        defaults = lab ? UserDefaults(suiteName: "cv.wang.slipdeck.test." + UUID().uuidString)! : .standard
        board = lab ? NSPasteboard.withUniqueName() : .general
        try FileManager.default.createDirectory(
            at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        store = try Store(root.appendingPathComponent("library.sqlite"))
        super.init()
        imageCache.totalCostLimit = 8 * 1024 * 1024
        defaults.register(defaults: ["days": 30, "limit": 100000, "autoPaste": true, "syncPaused": true])
        density = defaults.object(forKey: "density") == nil ? 1 : defaults.integer(forKey: "density")
        singleClick = defaults.bool(forKey: "singleClick")
        localDevice = lab ? "Lab" : deviceName
        fast = defaults.bool(forKey: "fast")
        active = defaults.bool(forKey: "active")
        privacy = defaults.bool(forKey: "privacy")
        paused = defaults.bool(forKey: "paused")
        syncPaused = defaults.bool(forKey: "syncPaused")
        shortcut = defaults.integer(forKey: "shortcut")
        if !lab && !defaults.bool(forKey: "onboarded")
            && !NSRunningApplication.runningApplications(withBundleIdentifier: "com.wiheads.paste-setapp").isEmpty
        {
            shortcut = 1
        }
        days = defaults.integer(forKey: "days")
        limit = defaults.integer(forKey: "limit")
        excluded = defaults.string(forKey: "excluded") ?? ""
        recognize = defaults.bool(forKey: "recognize")
        autoPaste = defaults.bool(forKey: "autoPaste")
        if let data = defaults.data(forKey: "peers") { peers = try JSONDecoder().decode([Peer].self, from: data) }
        login = !lab && SMAppService.mainApp.status == .enabled
    }
    func persist() {
        guard !lab else { return }
        for (k, v) in ["days": days, "limit": limit, "shortcut": shortcut] { defaults.set(v, forKey: k) }
        for (k, v) in [
            "privacy": privacy, "active": active, "paused": paused, "syncPaused": syncPaused, "autoPaste": autoPaste,
            "recognize": recognize,
        ] { defaults.set(v, forKey: k) }
        defaults.set(density, forKey: "density")
        defaults.set(singleClick, forKey: "singleClick")
        defaults.set(fast, forKey: "fast")
        defaults.set(excluded, forKey: "excluded")
        defaults.set(try? JSONEncoder().encode(peers), forKey: "peers")
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !lab else { return }
        // An explicit one-shot install preference, never set on a normal first launch.
        if defaults.bool(forKey: "registerAtLoginOnce") {
            defaults.removeObject(forKey: "registerAtLoginOnce")
            if !login {
                do { try SMAppService.mainApp.register() } catch { notice = "请在偏好设置中检查登录时启动" }
                login = SMAppService.mainApp.status == .enabled
            }
        }
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        rebuildMenu()
        configure()
        connect()
        let center = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.screensDidSleepNotification] {
            center.addObserver(self, selector: #selector(lock), name: n, object: nil)
        }
        for n in [NSWorkspace.sessionDidBecomeActiveNotification, NSWorkspace.screensDidWakeNotification] {
            center.addObserver(self, selector: #selector(unlock), name: n, object: nil)
        }
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(lock), name: .init("com.apple.screenIsLocked"), object: nil)
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(unlock), name: .init("com.apple.screenIsUnlocked"), object: nil)
        center.addObserver(
            self, selector: #selector(switched), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(refitPanel), name: NSApplication.didChangeScreenParametersNotification,
            object: nil)
        if CommandLine.arguments.contains("--request-accessibility") {
            _ = requestAccessibility()
        } else if !defaults.bool(forKey: "onboarded") {
            showSettings()
            defaults.set(true, forKey: "onboarded")
        }
    }
    @objc func refitPanel() {
        guard let panel, panel.isVisible, let screen = panel.screen ?? NSScreen.main else { return }
        panel.fit(to: screen.visibleFrame)
    }
    func requestAccessibility() -> Bool {
        guard !lab, !locked else { return false }
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        updateHealth()
        return trusted
    }
    func setupPanel() {
        let p = DeckPanel(
            contentRect: NSRect(x: 0, y: 0, width: 1080, height: 324),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = .popUpMenu
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.sharingType = .none
        p.delegate = self
        let host = NSHostingView(rootView: DeckView(model: self))
        host.sizingOptions = []
        p.contentView = host
        panel = p
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .scrollWheel, .flagsChanged]) {
            [weak self] event in
            guard let self, self.panel.isKeyWindow else { return event }
            return self.handle(event) ? nil : event
        }
    }
    func applicationWillTerminate(_ notification: Notification) {
        if !lab { defaults.removeObject(forKey: "health") }
        timer?.invalidate()
        q.sync { links.forEach { $0.stop() } }
        if lab { board.releaseGlobally() }
    }
    @objc func switched() {
        // Do not attribute a pending copy to an unrelated foreground app.
        seen = board.changeCount
        captureGate.advance()
        if !lab, (defaults.dictionary(forKey: "health")?["accessibility"] as? Int) != (AXIsProcessTrusted() ? 1 : 0) {
            updateHealth()
        }
    }
    @objc func lock(_ n: Notification) {
        suspended.insert(n.name.rawValue)
        locked = true
        dragToken = UUID().uuidString
        closePanel()
        preferences?.orderOut(nil)
        cancelStack()
        configure()
        connect()
        imageCache.removeAllObjects()
    }
    @objc func unlock(_ n: Notification) {
        switch n.name {
        case NSWorkspace.screensDidWakeNotification:
            suspended.remove(NSWorkspace.screensDidSleepNotification.rawValue)
        case NSWorkspace.sessionDidBecomeActiveNotification:
            suspended.remove(NSWorkspace.sessionDidResignActiveNotification.rawValue)
        default: suspended.remove("com.apple.screenIsLocked")
        }
        locked = !suspended.isEmpty
        configure()
        connect()
    }
    func rebuildMenu() {
        guard let status else { return }
        status.button?.image = NSImage(
            systemSymbolName: incoming != nil && !privacy && !locked
                ? "tray.and.arrow.down.fill" : privacy || paused || !active ? "pause.rectangle" : "rectangle.stack",
            accessibilityDescription: "Slipdeck")
        let menu = NSMenu()
        func item(_ title: String, _ action: Selector) {
            let m = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            m.target = self
        }
        item("显示历史记录", #selector(toggle))
        if let incoming, !locked, !privacy, !syncPaused {
            item("接收来自 \(incoming.name) 的剪贴板内容", #selector(acceptCard))
            item("忽略这次发送", #selector(dismissCard))
        }
        if waitingStack || !stack.isEmpty {
            item("依次粘贴下一条（余 \(stack.count)）", #selector(pasteNext))
            item("结束顺序粘贴", #selector(cancelStack))
        }
        menu.addItem(.separator())
        if active { item(paused ? "继续记录" : "暂停记录", #selector(togglePause)) }
        item(privacy ? "退出隐私模式" : "隐私模式 · 暂停记录与同步", #selector(togglePrivate))
        if !peers.isEmpty { item(syncPaused ? "继续同步" : "暂停同步", #selector(toggleSync)) }
        if !notice.isEmpty {
            let m = menu.addItem(withTitle: notice, action: nil, keyEquivalent: "")
            m.isEnabled = false
        }
        menu.addItem(.separator())
        item("偏好设置…", #selector(showSettings))
        item("退出 Slipdeck", #selector(quit))
        status.menu = menu
    }
    @objc func quit() { NSApp.terminate(nil) }
    @objc func togglePause() {
        paused.toggle()
        configure()
    }
    @objc func togglePrivate() {
        privacy.toggle()
        dragToken = UUID().uuidString
        cancelStack()
        closePanel()
        configure()
        connect()
    }
    @objc func toggleSync() {
        syncPaused.toggle()
        persist()
        connect()
        rebuildMenu()
    }
    @objc func showSettings() {
        closePanel()
        if preferences == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 620, height: 520),
                styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            window.contentView = NSHostingView(rootView: Preferences(model: self))
            window.title = "Slipdeck"
            window.isReleasedWhenClosed = false
            window.sharingType = .none
            window.center()
            preferences = window
        }
        NSApp.activate(ignoringOtherApps: true)
        preferences?.makeKeyAndOrderFront(nil)
    }
    func startTimer(_ interval: TimeInterval) {
        timer?.invalidate()
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = interval * 0.20
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    func configure() {
        captureGate.advance()
        persist()
        timer?.invalidate()
        timer = nil
        keys.remove(1)
        keys.remove(2)
        if !locked && !lab && !privacy {
            let ok = keys.register(
                1, key: kVK_ANSI_V, mods: shortcut == 0 ? cmdKey | shiftKey : cmdKey | optionKey | controlKey
            ) { [weak self] in self?.toggle() }
            if !ok { notice = "唤起快捷键已被占用，请更换" } else if notice.contains("快捷键") { notice = "" }
        }
        seen = board.changeCount
        if active && !paused && !privacy && !locked && !lab {
            startTimer(fast ? 0.08 : 0.18)
            let stackKey = keys.register(
                2, key: kVK_ANSI_C, mods: shortcut == 0 ? cmdKey | shiftKey : cmdKey | optionKey | controlKey
            ) { [weak self] in self?.startStack() }
            if !stackKey { notice = "建队快捷键已占用，请使用面板内的多选菜单" }
        }
        rebuildMenu()
        updateHealth()
    }
    // Only capability flags. No clipboard, app names, peer names or keys.
    func updateHealth() {
        guard !lab else { return }
        var flags: [String: Int] = [
            "version": 4, "pid": Int(getpid()), "historyKey": keys.refs[1] != nil ? 1 : 0,
            "stackKey": keys.refs[2] != nil ? 1 : 0, "recording": timer == nil ? 0 : 1,
            "accessibility": AXIsProcessTrusted() ? 1 : 0,
            "login": SMAppService.mainApp.status.rawValue,
            "linked": states.values.filter {
                ["已连接", "已同步", "同步中", "接收中", "正在续传"].contains($0) || $0.hasPrefix("接收中 ")
            }.count,
            "keyUnavailable": states.values.contains("钥匙串不可用") ? 1 : 0,
        ]
        if #available(macOS 15.4, *) { flags["pasteboardPolicy"] = board.accessBehavior.rawValue }
        if (defaults.dictionary(forKey: "health") as? [String: Int]) != flags {
            defaults.set(flags, forKey: "health")
        }
    }
    func report(_ text: String) {
        notice = text
        rebuildMenu()
    }
    func run(_ action: @escaping (Store) throws -> Void, then: (() -> Void)? = nil) {
        q.async {
            do {
                try action(self.store)
                self.links.forEach { $0.notify() }
                DispatchQueue.main.async {
                    then?()
                    self.reloadIfOpen()
                }
            } catch { DispatchQueue.main.async { self.report("操作未完成，请检查格式、磁盘和权限") } }
        }
    }
    func tick() {
        if Date().timeIntervalSince(lastClean) > 3600 {
            lastClean = Date()
            let d = days
            let l = limit
            run { try $0.expire(days: d, limit: l) }
        }
        let count = board.changeCount
        guard !capturing, count != seen else { return }
        seen = count
        guard let bundle = lab ? "test.synthetic" : NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
            !Privacy.blocked(bundle, exclusions), lab || !IsSecureEventInputEnabled()
        else { return }
        let exclusions = self.exclusions
        let device = lab ? "Test" : deviceName
        let ocr = recognize
        capturing = true
        let pb = board
        let epoch = captureGate.token
        q.async {
            defer { DispatchQueue.main.async { self.capturing = false } }
            do {
                guard self.captureGate.token == epoch, pb.changeCount == count else { return }
                let clip = try Clipboard.capture(pb, app: bundle, device: device, excluded: exclusions)
                guard self.captureGate.token == epoch else { return }
                try self.store.add(clip)
                self.links.forEach { $0.notify() }
                DispatchQueue.main.async {
                    self.labCaptured?()
                    if self.waitingStack || !self.stack.isEmpty {
                        self.waitingStack = false
                        self.stack.append(clip.id)
                        self.rebuildMenu()
                    }
                    self.reloadIfOpen()
                }
                if ocr && clip.kind == .image {
                    DispatchQueue.global(qos: .utility).async {
                        if let text = try? Clipboard.ocr(clip), !text.isEmpty {
                            DispatchQueue.main.async { self.run { s in try s.edit([clip.id]) { $0.text = text } } }
                        }
                    }
                }
            } catch Fault.oversize { DispatchQueue.main.async { self.report("已跳过超过 96 MiB 的内容") } } catch Fault
                .privateItem
            {} catch Fault.changed {} catch { DispatchQueue.main.async { self.report("格式不支持或记录失败") } }
        }
    }
    func connect() {
        onlineEpoch += 1
        let epoch = onlineEpoch
        incoming = nil
        rebuildMenu()
        let list = peers
        let off = syncPaused || privacy || locked || lab
        states = [:]
        updateHealth()
        q.async { [self] in
            self.links.forEach { link in link.stop(discard: off || !list.contains { $0.id == link.peer.id }) }
            self.links = []
            guard !off else {
                for p in list { try? Inbox.clear(self.store.url, p.id) }
                return
            }
            for p in list {
                do {
                    let link = Link(self.store, p, try Keys.load(p.id), self.q)
                    link.onCard = { [weak self] id in
                        DispatchQueue.main.async {
                            guard let self, self.onlineEpoch == epoch, !self.locked, !self.privacy, !self.syncPaused
                            else { return }
                            let token = UUID()
                            self.incoming = (id, p.name, token)
                            self.rebuildMenu()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in
                                if self?.incoming?.token == token { self?.dismissCard() }
                            }
                        }
                    }
                    link.onReceipt = { [weak self] _ in
                        DispatchQueue.main.async {
                            guard let self, self.onlineEpoch == epoch else { return }
                            self.report("已送达，等待对方在菜单栏接收")
                        }
                    }
                    link.status = { [weak self] s in
                        DispatchQueue.main.async {
                            guard self?.onlineEpoch == epoch else { return }
                            self?.states[p.id] = s
                            self?.updateHealth()
                        }
                    }
                    link.onChange = { [weak self] in
                        self?.links.forEach { $0.notify() }
                        DispatchQueue.main.async { self?.reloadIfOpen() }
                    }
                    link.start()
                    self.links.append(link)
                } catch {
                    DispatchQueue.main.async {
                        self.states[p.id] = "钥匙串不可用"
                        self.updateHealth()
                    }
                }
            }
        }
    }
}
