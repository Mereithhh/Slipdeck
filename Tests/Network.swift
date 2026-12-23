import Foundation
import Network

func networkTest(_ dir: URL) throws {
    let q = DispatchQueue(label: "test.network")
    let a = try Store(dir.appendingPathComponent("networkA.sqlite"))
    let bURL = dir.appendingPathComponent("networkB.sqlite")
    var b = try Store(bURL)
    let key = Keys.generate()
    let port = UInt16.random(in: 49152...60999)
    let accept = Peer(name: "test", host: "", port: port)
    let dial = Peer(name: "test", host: "127.0.0.1", port: port)
    let listener = Link(a, accept, key, q)
    var client = Link(b, dial, key, q)
    let ready = DispatchSemaphore(value: 0)
    let left = DispatchSemaphore(value: 0)
    let right = DispatchSemaphore(value: 0)
    listener.status = { if $0 == "等待另一台 Mac" { ready.signal() } }
    listener.onChange = { left.signal() }
    client.onChange = { right.signal() }
    func wait(_ sem: DispatchSemaphore, _ step: String) throws {
        if sem.wait(timeout: .now() + 15) != .success {
            print("timeout", step)
            throw Fault.pairing
        }
    }
    q.sync { listener.start() }
    defer {
        q.sync {
            client.stop()
            listener.stop()
        }
    }
    try wait(ready, "listen")
    let sample = try testItem("generated hello")
    try q.sync {
        try a.add(sample)
        client.start()
    }
    try wait(right, "bootstrap")
    let times = try (0..<40).map { n in
        try measure {
            try q.sync {
                try b.add(testItem("B sample \(n)"))
                client.notify()
            }
            try wait(left, "return")
        }
    }
    print("loopback sync 40 p50/95/99 ms", stats(times))
    try q.sync {
        client.stop()
        try a.edit([sample.id]) { $0.removed = true }
        try b.edit([sample.id]) { $0.title = "edit offline" }
        let img = try Clip.make([["public.png": Data(repeating: 7, count: 2_000_000)]], app: "test", device: "Sim")
        try a.add(img)
        b = try Store(bURL)
        client = Link(b, dial, key, q)
        client.onChange = { right.signal() }
        client.start()
    }
    try wait(right, "restart")
    try q.sync {
        try check(b.get(sample.id)?.removed == true)
        try check(b.search(Filter(kind: "image")).count == 1)
    }
    print("network OK")
}
