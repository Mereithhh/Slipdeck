import Foundation

func check(_ condition: @autoclosure () throws -> Bool, _ line: Int = #line) throws {
    if try !condition() {
        print("FAIL line \(line)")
        throw Fault.format
    }
}
func testItem(_ text: String) throws -> Clip {
    try Clip.make([[textType: Data(text.utf8)]], app: "test.editor", device: "Sim-A")
}
func measure(_ f: () throws -> Void) rethrows -> Double {
    let start = DispatchTime.now().uptimeNanoseconds
    try f()
    return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
}
func stats(_ v: [Double]) -> String {
    let a = v.sorted()
    return [0.5, 0.95, 0.99].map { String(format: "%.3f", a[max(0, Int(ceil(Double(v.count) * $0)) - 1)]) }.joined(
        separator: "/")
}
func benchmark(_ dir: URL) throws {
    let url = dir.appendingPathComponent("perf.sqlite")
    let s = try Store(url)
    var index = 0
    for n in [10000, 100000] {
        let t = try measure {
            while index < n {
                try s.sql.transaction {
                    for _ in 0..<250 {
                        let str = [
                            "聊天记录 约在明天下午见面", "https://example.org/development/docs/",
                            "func calculateScore(input: Int) -> Int { input * 23 }",
                            "git status --porcelain\nswift build -c release", "测试搜索 终端浏览器 收件箱",
                            "应用开发 SwiftUI native collection view", "SELECT id FROM test_table WHERE rev > 0",
                            "coffee appointment with team tomorrow morning",
                        ][index % 8]
                        try s.insert(testItem("\(str) · \(index) · \(index*7919 % 10001)"))
                        index += 1
                    }
                }
            }
        }
        try s.sql.run("pragma wal_checkpoint(TRUNCATE)")
        let bytes = try s.sql.scalar("pragma page_count") * s.sql.scalar("pragma page_size")
        print("items \(n) load(ms) \(Int(t)) bytes \(bytes)")
        for group in [
            ["搜索", "终端", "测试", "应用", "聊天", "明天"],
            [
                "浏览器", "collection", "calculate", "swift", "status", "example", "porcelain", "开发者", "tomorrow",
                "应用开发", "012",
            ], ["swtbld", "cffe", "不存在", "xyzzzz"], [""],
        ] {
            var ms = [Double]()
            for i in 0..<120 {
                let f = Filter(query: group[i % group.count])
                ms.append(try measure { _ = try s.search(f) })
            }
            print("query[\(group.first!)] p50/95/99(ms)", stats(ms))
        }
    }
}
func core(_ dir: URL) throws {
    let a = try Store(dir.appendingPathComponent("a.sqlite"))
    let b = try Store(dir.appendingPathComponent("b.sqlite"))
    let c = try testItem("Swift 开发工具 42")
    try a.add(c)
    try a.add(c)
    try check(a.search().count == 1)
    try check(a.search(Filter(query: "开发")).count == 1)
    try check(a.search(Filter(query: "swt")).count == 1)
    try check(a.search(Filter(query: "开发工")).count == 1)
    try check(a.search(Filter(query: "\" or % _")).isEmpty)
    let group = Clip.group("Test")
    try a.add(group)
    try a.edit([c.id]) {
        $0.board = group.id
        $0.pin = true
    }
    let first = try a.batch(after: 0)
    try check(b.merge(first) == 2)
    try check(b.merge(first) == 0)
    try check(b.search(Filter(board: group.id)).first?.pin == true)
    try b.edit([c.id]) { $0.title = "remote" }
    try a.edit([c.id]) { $0.removed = true }
    try a.merge(b.batch(after: 0))
    try b.merge(a.batch(after: b.cursor(a.id)))
    try check(b.search().isEmpty && a.search().isEmpty)
    try a.add(c)
    try b.merge(a.batch(after: b.cursor(a.id)))
    try check(b.search().count == 1)
    try a.deleteBoard(group.id)
    try check(a.boards().isEmpty)
    do {
        try a.sql.transaction {
            try a.insert(testItem("rollback"))
            throw Fault.changed
        }
    } catch Fault.changed {}
    try check(a.search().count == 1)
    let copy = dir.appendingPathComponent("snap.sqlite")
    try a.sql.snapshot(copy)
    try check(Store(copy).get(c.id)?.parts == c.parts)
    try check(Privacy.blocked("com.1password.1Password"))
    try check(Privacy.sensitive(["org.nspasteboard.ConcealedType"]))
    print("core OK")
}
@main enum TestRunner {
    static func main() {
        umask(0o077)
        do {
            let args = CommandLine.arguments
            let dir = URL(fileURLWithPath: args[1], isDirectory: true)
            if args.contains("interrupted-import") {
                let snapshot = try ImportCopy(source: dir, under: dir)
                withExtendedLifetime(snapshot) { _exit(74) }
            }
            if args.contains("interrupted") {
                try crashFixture(dir.appendingPathComponent("interrupted.sqlite"))
                exit(1)
            }
            if args.contains("local-preview") {
                let fm = FileManager.default
                try autoreleasepool {
                    let copy = try ImportCopy(source: ImportCopy.setapp, under: dir)
                    var count = 0
                    let report = try copy.scan(missing: { _ in count += 1 })
                    print(report.summary)
                    print("repair slots", count)
                }
                try check(fm.contentsOfDirectory(atPath: dir.path).isEmpty)
                print("private preview cleaned")
                return
            }
            if args.contains("audit") {
                var count = 0
                var titles = 0
                var links = 0
                let report = try Migration.scan(
                    dir,
                    missing: { slot in
                        count += 1
                        if !slot.original.title.isEmpty { titles += 1 }
                        if slot.original.kind == .link { links += 1 }
                    })
                print(report.summary)
                print("repair candidates", count, "with titles", titles, "links", links)
                return
            }
            if args.contains("soak") {
                try soak(dir, seconds: Int(ProcessInfo.processInfo.environment["SOAK_SECONDS"] ?? "300") ?? 300)
                return
            }
            if args.contains("slow") {
                try transferTest(dir, slow: true)
                return
            }
            if args.contains("stress") {
                try stress(dir)
                return
            }
            if args.contains("mixed") {
                try mixed(dir)
                return
            }
            if args.contains("bench") {
                try benchmark(dir)
                return
            }
            try core(dir)
            try searchRegression(dir)
            try regression(dir)
            try failureTest(dir)
            try crashRecovery(dir)
            try migrationTest(dir)
            try importRecovery(dir)
            try pasteboardTest(dir)
            try facetTest(dir)
            try networkTest(dir)
            try transferTest(dir)
        } catch {
            if case Fault.database(let code) = error { print("SQLite code", code) }
            print("failed", type(of: error))
            exit(1)
        }
    }
}
