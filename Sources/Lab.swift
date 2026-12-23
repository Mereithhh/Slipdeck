import AppKit
import Carbon

// Offscreen integration harness. No access to NSPasteboard.general, hotkeys or AX.
enum Lab {
    static func run(_ engine: Engine, _ root: URL) throws {
        guard engine.lab, let view = engine.panel?.contentView else { throw Fault.format }
        print("named clipboard")
        let pb = engine.board
        let samples = [
            "在新窗口查看本周的设计评审记录，整理好以后一起讨论。", "https://example.org/design/motion",
            "func shift(_ n: Int) -> Int {\n    return n + 1\n}", "A quiet afternoon\nSaturday, 3 PM\nRoom 204",
            "一份小小的灵感清单",
        ]
        let apps = [
            "com.apple.Notes", "com.apple.Safari", "com.apple.Terminal", "com.apple.TextEdit", "com.apple.Notes",
        ]
        let groups = [Clip.group("工作"), Clip.group("常用链接"), Clip.group("灵感")]
        for g in groups { try engine.store.add(g) }
        for i in samples.indices.reversed() {
            pb.clearContents()
            pb.setString(samples[i], forType: .string)
            let c = try Clipboard.capture(pb, app: apps[i], device: "Lab", excluded: [])
            try engine.store.add(c)
        }
        engine.applyPage(try engine.store.search(limit: 81), count: 80, append: false)
        engine.selection = [engine.rows[0].id]
        engine.groups = groups
        engine.active = true
        func paint(_ width: CGFloat, _ dark: Bool) throws {
            view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            engine.panel.setContentSize(NSSize(width: width, height: 324))
            view.layoutSubtreeIfNeeded()
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw Fault.format }
            view.cacheDisplay(in: view.bounds, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]) else { throw Fault.format }
            try png.write(to: root.appendingPathComponent(dark ? "dark.png" : "light.png"))
        }
        let screens = NSScreen.screens.map(\.visibleFrame)
        for area in screens + [
            NSRect(x: -3440, y: 53, width: 3440, height: 1280), NSRect(x: 72, y: 0, width: 1848, height: 1048),
        ] {
            engine.panel.fit(to: area)
            view.layoutSubtreeIfNeeded()
            let frame = engine.panel.frame
            guard frame.minX == area.minX, frame.maxX == area.maxX, view.bounds.width == area.width,
                frame.height == 324, frame.minY == area.minY + 12
            else { throw Fault.format }
            print("screen/panel/content widths", Int(area.width), Int(frame.width), Int(view.bounds.width))
        }
        print("offscreen images")
        try paint(1280, false)
        try paint(800, true)
        print("arrows")
        let key = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: engine.panel.windowNumber,
            context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 124)!
        guard engine.handle(key), engine.selection.first == engine.rows[1].id else { throw Fault.format }
        print("measurements")
        var capture = [Double]()
        var paste = [Double]()
        var draw = [Double]()
        for i in 0..<100 {
            try autoreleasepool {
                pb.clearContents()
                pb.setString("Generated \(i) sample", forType: .string)
                var t = DispatchTime.now().uptimeNanoseconds
                let item = try Clipboard.capture(pb, app: "test", device: "Lab", excluded: [])
                try engine.store.add(item)
                capture.append(Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6)
                t = DispatchTime.now().uptimeNanoseconds
                _ = try Clipboard.write([item], to: pb, plain: false, expected: pb.changeCount)
                paste.append(Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6)
                t = DispatchTime.now().uptimeNanoseconds
                engine.applyPage(try engine.store.search(limit: 81), count: 80, append: false)
                view.layoutSubtreeIfNeeded()
                view.displayIfNeeded()
                draw.append(Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6)
            }
        }
        for (name, list) in [("capture", capture), ("write", paste), ("offscreen layout", draw)] {
            print(name, "p95 ms", String(format: "%.3f", list.sorted()[94]))
        }
        try pages(engine)
    }
    private static func pages(_ engine: Engine) throws {
        let items = try engine.store.search(limit: 500)
        guard items.count > 80 else { throw Fault.format }
        engine.selectOnLoad = true
        engine.fromEnd = true
        engine.applyPage(try engine.store.search(limit: 81, reverse: true), count: 80, append: false)
        guard engine.selection == [items.last!.id], engine.canPage,
            engine.rows.map(\.id) == items.suffix(80).map(\.id)
        else { throw Fault.format }
        engine.applyPage(try engine.store.search(limit: 81, offset: 80, reverse: true), count: 80, append: true)
        guard engine.rows.map(\.id) == items.map(\.id), !engine.canPage else { throw Fault.format }
        engine.fromEnd = false
        engine.choose(86)
        engine.choose(90, extend: true)
        let picked = engine.selection
        guard picked == items[86...90].map(\.id), engine.selectionIndex[picked.last!] == 4 else { throw Fault.format }
        let incoming = try Clip.make([[textType: Data("fresh".utf8)]], app: "test", device: "test")
        engine.applyPage([incoming] + items, count: items.count, append: false)
        guard engine.selection == picked else { throw Fault.format }
        engine.preview = items[90]
        func command(_ code: Int, _ flags: NSEvent.ModifierFlags = .command) -> Bool {
            let key = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: engine.panel.windowNumber, context: nil, characters: "",
                charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(code))!
            return engine.handle(key)
        }
        guard !command(kVK_ANSI_A), !command(kVK_ANSI_1, [.command, .option]), !engine.loading else {
            throw Fault.format
        }
        let afterRemoval = items.filter { $0.id != picked.last }
        for _ in 0..<2 {
            engine.applyPage(afterRemoval, count: items.count, append: false)
            guard engine.selection.isEmpty, engine.preview == nil else { throw Fault.format }
        }
        print("reverse paging, range selection, preview select-all, modifier isolation, removed selection safety OK")
    }
}
