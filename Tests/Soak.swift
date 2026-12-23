import Foundation

// Elapsed-time workload for database stability. Does not access the system pasteboard.
func soak(_ root: URL, seconds: Int) throws {
    guard seconds >= 30 && seconds <= 86400 else { throw Fault.format }
    let local = try Store(root.appendingPathComponent("soak-a.sqlite"))
    let peer = try Store(root.appendingPathComponent("soak-b.sqlite"))
    let large = Data(repeating: 0x66, count: 8 * 1024 * 1024)
    var times = [Double]()
    var rss = [Int64]()
    let began = DispatchTime.now()
    let pace = DispatchSemaphore(value: 0)
    for i in 0..<seconds {
        _ = pace.wait(timeout: began + .seconds(i))
        try autoreleasepool {
            if i % 60 == 0 {
                let image = try Clip.make([["public.png": large]], app: "test", device: "soak")
                try local.add(image)
                try local.edit([image.id]) { $0.title = "revision \(i)" }
            }
            let text = try testItem("标记 alpha generated \(i) · \(i*7919)")
            times.append(try measure { try local.add(text) })
            try check(local.search(Filter(query: "alpha")).first?.id == text.id)
            if i % 13 == 0 { try local.edit([text.id]) { $0.removed = true } }
            if i % 10 == 0 {
                while true {
                    let page = try local.batch(after: peer.cursor(local.id))
                    if page.clips.isEmpty { break }
                    try peer.merge(page)
                }
                try check(peer.search().map(\.id) == local.search().map(\.id))
            }
        }
        if i % 30 == 0 { rss.append(usage().0 / 1_048_576) }
    }
    try check(local.sql.query("pragma integrity_check", [], { $0.str() }) == ["ok"])
    try check(peer.sql.query("pragma integrity_check", [], { $0.str() }) == ["ok"])
    print("soak seconds", seconds, "RSS every 30s MiB", rss, "write p50/95/99 ms", stats(times), "integrity OK")
}
