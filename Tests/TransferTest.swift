import Foundation

func transferTest(_ dir: URL, slow: Bool = false) throws {
    let q = DispatchQueue(label: "test.resume")
    let source = dir.appendingPathComponent("source.sqlite")
    let target = dir.appendingPathComponent("peer.sqlite")
    let key = Keys.generate()
    let port = UInt16.random(in: 49152...60999)
    let accept = Peer(name: "generated-A", host: "", port: port)
    let dial = Peer(name: "generated-B", host: "127.0.0.1", port: port)
    let total = (slow ? 64 : 6) * 1024 * 1024
    let stopAt = (slow ? 20 : 2) * 1024 * 1024
    let fixture = try Clip.make([["public.png": Data(repeating: 17, count: total)]], app: "test", device: "A")
    let marker = try testItem("end-of-offline-history")
    let ready = DispatchSemaphore(value: 0)
    let stopped = DispatchSemaphore(value: 0)
    let done = DispatchSemaphore(value: 0)
    func wait(_ semaphore: DispatchSemaphore, _ label: String) throws {
        guard semaphore.wait(timeout: .now() + (slow ? 210 : 20)) == .success else {
            print("timeout", label)
            throw Fault.changed
        }
    }
    var sent = 0
    var offset = 0
    for attempt in 0...1 {
        let a = try Store(source)
        let b = try Store(target)
        let server = Link(a, accept, key, q)
        let client = Link(b, dial, key, q)
        defer {
            q.sync {
                client.stop()
                server.stop()
            }
        }
        server.heartbeatPeriod = slow ? 2 : 0.04
        client.heartbeatPeriod = server.heartbeatPeriod
        server.frameDelay = slow ? 1 : 0.015
        server.status = { if $0 == "等待另一台 Mac" { ready.signal() } }
        if attempt == 0 {
            try a.add(fixture)
            try a.sql.transaction {
                for i in 0..<1000 { try a.insert(testItem("offline backlog \(i)")) }
                try a.insert(marker)
            }
            client.progress = { [weak client] n in
                if n == stopAt {
                    client?.stop()
                    stopped.signal()
                }
            }
        }
        client.onChange = { if (try? b.get(marker.id, full: false)) != nil { done.signal() } }
        q.sync { server.start() }
        try wait(ready, "listen")
        q.sync { client.start() }
        if attempt == 0 {
            try wait(stopped, "interruption")
            try q.sync {
                sent += server.segmentsSent
                try check(b.cursor(a.id) == 0 && b.search().isEmpty)
                try check(server.pagesSent == 1)
            }
        } else {
            try wait(done, "resumed transfer")
            try q.sync {
                sent += server.segmentsSent
                offset = client.resumedFrom
                try check(offset == stopAt)
                try check(b.search(limit: 1100).count == 1002)
                try check(b.get(fixture.id)?.parts == fixture.parts)
                try check(b.cursor(a.id) == a.sql.scalar("select max(rev) from clips"))
                try check(server.pagesSent == 14)
                try check(sent == total / Inbox.block + 1)
            }
        }
    }
    print(
        "resumed", offset, "of", total, "bytes, segments", sent, "backlog 1001, no duplicate segments, integrity OK")
    let staging = dir.appendingPathComponent("stage.sqlite")
    let payload = try PropertyListEncoder().encode(Batch(sender: UUID().uuidString, through: 1, clips: [marker]))
    var tx = try Outbound(payload, through: 1)
    let rx = try Inbox(tx.offer, db: staging, peer: dial.id)
    var piece = try tx.take(rx.request)
    do {
        try rx.append(Segment(token: piece.token, offset: 1, bytes: piece.bytes))
        throw Fault.format
    } catch Fault.changed {}
    let bad = Data(repeating: 0, count: piece.bytes.count)
    piece = Segment(token: piece.token, offset: 0, bytes: bad)
    try rx.append(piece)
    do {
        _ = try rx.finish()
        throw Fault.format
    } catch Fault.invalidArchive {}
    try check(!FileManager.default.fileExists(atPath: rx.file.path))
    print("out of order and incomplete page checks OK")
}
