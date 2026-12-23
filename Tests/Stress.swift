import AppKit
import Darwin
import ImageIO

func usage() -> (Int64, Int64, Int64) {
    var r = rusage_info_v2()
    let rc = withUnsafeMutablePointer(to: &r) { ptr in
        ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V2, $0) }
    }
    guard rc == 0 else { return (-1, -1, -1) }
    return (Int64(r.ri_resident_size), Int64(r.ri_diskio_bytesread), Int64(r.ri_diskio_byteswritten))
}
func imageFixture(_ size: Int) throws -> Data {
    guard
        let context = CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
        let ptr = context.data?.assumingMemoryBound(to: UInt32.self)
    else { throw Fault.format }
    var x: UInt32 = 123
    for i in 0..<(size * size) {
        x = x &* 1_664_525 &+ 1_013_904_223
        ptr[i] = (x >> 8) | 0xff00_0000
    }
    let data = NSMutableData()
    guard let image = context.makeImage(),
        let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)
    else { throw Fault.format }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { throw Fault.format }
    return data as Data
}
func stress(_ root: URL) throws {
    let s = try Store(root.appendingPathComponent("stress.sqlite"))
    let fixture = try imageFixture(3072)
    var renameTimes = [Double]()
    var imageTimes = [Double]()
    var thumbTimes = [Double]()
    for _ in 0..<8 {
        try autoreleasepool {
            let item = try Clip.make([["public.png": fixture]], app: "generated", device: "Lab")
            imageTimes.append(try measure { try s.add(item) })
            renameTimes.append(try measure { try s.edit([item.id]) { $0.title = UUID().uuidString } })
            try check(s.get(item.id)?.parts == item.parts)
            thumbTimes.append(
                try measure {
                    guard let c = try s.get(item.id), Clipboard.thumbnail(c, size: 480) != nil else {
                        throw Fault.format
                    }
                })
        }
    }
    print(
        "3072-square PNG bytes", fixture.count, "save", stats(imageTimes), "read+thumbnail", stats(thumbTimes),
        "rename", stats(renameTimes))
    try autoreleasepool {
        let item = try testItem(String(repeating: "生产测试 abc 123\n", count: 200000))
        try s.add(item)
        try check(s.get(item.id)?.text.utf8.count == item.text.utf8.count)
    }
    try s.sql.run("pragma wal_checkpoint(TRUNCATE)")
    let start = usage()
    var memory = [Int64]()
    var bytes = 0
    let t = try measure {
        for round in 0..<12 {
            try autoreleasepool {
                for i in 0..<500 {
                    let value = "Generated short text for storage test \(round) \(i)"
                    bytes += value.utf8.count
                    try s.add(testItem(value))
                    if i % 10 == 0 { _ = try s.search(limit: 30) }
                }
                memory.append(usage().0 / 1_048_576)
            }
        }
    }
    try s.sql.run("pragma wal_checkpoint(TRUNCATE)")
    let end = usage()
    print(
        "6000 commits ms", Int(t), "RSS samples MiB", memory, "payload", bytes, "process read/write", end.1 - start.1,
        end.2 - start.2)
    try check(s.sql.query("pragma integrity_check", [], { $0.str() }) == ["ok"])
    print("stress OK")
}
