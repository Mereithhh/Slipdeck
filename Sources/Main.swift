import AppKit
import Darwin
import os

@main enum Main {
    static func main() {
        umask(0o077)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let args = CommandLine.arguments
        let lab =
            args.count == 3
            && ["--lab", "--idle-lab", "--timing-lab", "--fast-lab", "--startup-lab"].contains(args[1])
        if !lab && args.dropFirst().contains(where: { $0.hasSuffix("-lab") || $0 == "--lab" }) { exit(2) }
        let root =
            lab
            ? URL(fileURLWithPath: args[2], isDirectory: true)
            : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
                "Library/Application Support/Slipdeck", isDirectory: true)
        do {
            if !lab {
                try FileManager.default.createDirectory(
                    at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let fd = open(root.appendingPathComponent(".instance").path, O_RDWR | O_CREAT | O_NOFOLLOW, 0o600)
                guard fd >= 0, flock(fd, LOCK_EX | LOCK_NB) == 0 else { exit(2) }
                try Scratch.sweep(root)
            } else if FileManager.default.fileExists(atPath: root.path) {
                exit(3)
            }
            let engine = try Engine(at: root, lab: lab)
            app.delegate = engine
            if lab {
                DispatchQueue.main.async {
                    if args[1] == "--startup-lab" {
                        engine.board.releaseGlobally()
                        print("ready")
                        fflush(stdout)
                        exit(0)
                    }
                    if args[1] == "--timing-lab" || args[1] == "--fast-lab" {
                        Timing(engine: engine, step: args[1] == "--fast-lab" ? 0.08 : 0.18).begin()
                        return
                    }
                    if args[1] == "--idle-lab" {
                        engine.active = true
                        engine.seen = engine.board.changeCount
                        engine.startTimer(0.18)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 70) {
                            engine.board.releaseGlobally()
                            exit(0)
                        }
                        return
                    }
                    do {
                        engine.setupPanel()
                        try Lab.run(engine, root)
                        // A deferred resign-key callback must leave an already closed delivery intact.
                        engine.closePanel()
                        let token = engine.session
                        engine.windowDidResignKey(
                            Notification(name: NSWindow.didResignKeyNotification, object: engine.panel))
                        DispatchQueue.main.async {
                            guard engine.session == token else {
                                print("resign invalidated delivery")
                                exit(1)
                            }
                            print("deferred resign check OK")
                            engine.board.releaseGlobally()
                            exit(0)
                        }
                    } catch let fault as Fault {
                        print("Lab failed", fault)
                        exit(1)
                    } catch {
                        print("Lab failed", type(of: error))
                        exit(1)
                    }
                }
            }
            withExtendedLifetime(engine) { app.run() }
        } catch {
            Logger(subsystem: "cv.wang.slipdeck", category: "storage").error(
                "Library unavailable. No reset attempted.")
            if !lab {
                let alert = NSAlert()
                alert.messageText = "无法打开 Slipdeck 数据库"
                alert.informativeText = "没有重建或清空数据。请检查磁盘和版本，按恢复说明还原备份。"
                alert.runModal()
            }
            exit(1)
        }
    }
}
