import Foundation
import ImageIO
import Network

// Synthetic-only tool. Runs at either end of a two-machine integration test.
// The Python driver passes a fresh link key on stdin. Never opens an app library.
@main enum PeerTool {
    static func main() {
        umask(0o077)
        let args = CommandLine.arguments
        guard args.count == 4, let port = UInt16(args[3]), let raw = readLine(), let key = Data(base64Encoded: raw),
            key.count == 32
        else { exit(2) }
        let root = URL(fileURLWithPath: args[1], isDirectory: true)
        guard root.lastPathComponent.hasPrefix("peer-"), FileManager.default.fileExists(atPath: root.path) else {
            exit(3)
        }
        let queue = DispatchQueue(label: "peer.verify")
        let isServer = args[2] == "listen"
        let peerID = root.appendingPathComponent("test-device-id")
        let fixedID = (try? String(contentsOf: peerID, encoding: .utf8)) ?? UUID().uuidString
        guard UUID(uuidString: fixedID) != nil else { exit(3) }
        do { try fixedID.write(to: peerID, atomically: true, encoding: .utf8) } catch { exit(3) }
        let interrupted = DispatchSemaphore(value: 0)
        let peer = Peer(id: fixedID, name: "test", host: isServer ? "" : args[2], port: port)
        var link: Link?
        var db: Store!
        func open() throws { db = try Store(root.appendingPathComponent("fixture.sqlite")) }
        func record(_ t: String) throws -> Clip {
            try Clip.make([[textType: Data("synthetic/\(t)".utf8)]], app: "test", device: isServer ? "A" : "B")
        }
        let change = DispatchSemaphore(value: 0)
        var receivedCard = ""
        let ready = DispatchSemaphore(value: 0)
        func start() {
            let l = Link(db, peer, key, queue)
            link = l
            l.onCard = {
                receivedCard = $0
                change.signal()
            }
            l.onChange = { change.signal() }
            l.status = { s in if s == "等待另一台 Mac" || s == "已连接" { ready.signal() } }
            l.start()
        }
        func expect(_ condition: () throws -> Bool) throws {
            let end = DispatchTime.now() + 20
            while try !queue.sync(execute: condition) {
                if change.wait(timeout: end) != .success { throw Fault.changed }
            }
        }
        func respond() {
            print("OK")
            fflush(stdout)
        }
        do {
            try open()
            respond()
            while let cmd = readLine() {
                let pair = cmd.split(separator: " ").map(String.init)
                guard let action = pair.first else { throw Fault.format }
                let label = pair.last!
                switch action {
                case "connect":
                    queue.sync { start() }
                    if ready.wait(timeout: .now() + 20) != .success { throw Fault.pairing }
                case "disconnect":
                    queue.sync {
                        link?.stop()
                        link = nil
                    }
                case "restart":
                    try queue.sync {
                        link?.stop()
                        link = nil
                        db = nil
                        try open()
                    }
                case "sendCard":
                    let id = try record(label).id
                    try queue.sync { guard link?.offerCard(id) == true else { throw Fault.format } }
                case "receiveCard":
                    let id = try record(label).id
                    try expect { receivedCard == id }
                case "write":
                    try queue.sync {
                        try db.add(record(label))
                        link?.notify()
                    }
                case "read":
                    try expect { try db.get(record(label).id)?.parts == record(label).parts }
                case "delete":
                    try queue.sync {
                        try db.edit([record(label).id]) { $0.removed = true }
                        link?.notify()
                    }
                case "edit":
                    try queue.sync {
                        try db.edit([record(label).id]) { $0.title = "offline" }
                        link?.notify()
                    }
                case "removed":
                    try expect { try db.get(record(label).id)?.removed == true }
                case "interrupt":
                    queue.sync {
                        link?.progress = { [weak current = link] offset in
                            if offset == 2 * 1024 * 1024 {
                                current?.stop()
                                interrupted.signal()
                            }
                        }
                    }
                case "interrupted":
                    guard interrupted.wait(timeout: .now() + 20) == .success else { throw Fault.changed }
                case "large":
                    try queue.sync {
                        let image = try Clip.make(
                            [["public.png": Data(repeating: 0x12, count: 8 * 1024 * 1024)]], app: "test",
                            device: "test")
                        try db.add(image)
                        link?.notify()
                    }
                case "resumed":
                    let data = Data(repeating: 0x12, count: 8 * 1024 * 1024)
                    let id = fingerprint([["public.png": data]])
                    try expect { try db.get(id)?.parts.first?["public.png"] == data }
                    guard queue.sync(execute: { link?.resumedFrom == 2 * 1024 * 1024 }) else { throw Fault.changed }
                case "board":
                    try queue.sync {
                        let group = Clip.group("synthetic")
                        try db.add(group)
                        var image = try Clip.make(
                            [
                                [
                                    "public.png": Data(
                                        base64Encoded:
                                            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
                                    )!
                                ]
                            ], app: "test", device: "test")
                        image.board = group.id
                        image.pin = true
                        image.title = "generated"
                        try db.add(image)
                        link?.notify()
                    }
                case "reorder":
                    try queue.sync {
                        guard let group = try db.boards().first else { throw Fault.format }
                        var first = try record("board-first")
                        var second = try record("board-second")
                        first.board = group.id
                        second.board = group.id
                        first.rank = 2
                        second.rank = 1
                        try db.add(first)
                        try db.add(second)
                        try db.reorder(second.id, before: first.id, group: false)
                        try db.edit([group.id]) { $0.title = "renamed" }
                        link?.notify()
                    }
                case "ordered":
                    try expect {
                        guard let group = try db.boards().first, group.title == "renamed" else { return false }
                        let cards = try db.search(Filter(board: group.id)).filter { !$0.pin }
                        return try cards.map(\.id) == [record("board-second").id, record("board-first").id]
                    }
                case "verify":
                    try expect {
                        guard let group = try db.boards().first,
                            let c = try db.search(Filter(kind: "image", board: group.id)).first
                        else { return false }
                        guard c.pin && c.title == "generated",
                            let bytes = try db.get(c.id)?.parts.first?["public.png"],
                            let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                            let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil)
                        else { return false }
                        return decoded.width == 1 && decoded.height == 1
                    }
                default: throw Fault.format
                }
                respond()
            }
            queue.sync { link?.stop() }
        } catch {
            print("FAIL")
            fflush(stdout)
            exit(1)
        }
    }
}
