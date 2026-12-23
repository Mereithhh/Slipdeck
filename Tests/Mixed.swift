import Foundation

// Reference query from 0.2.0. Keep the original ordering, fields, fallback and result limit.
private func referencePage(_ s: Store, _ term: String) throws -> [Clip] {
    func fetch(_ predicate: String, _ arg: String) throws -> [Clip] {
        try s.sql.query(
            """
            SELECT c.id,c.kind,c.title,c.summary,c.app,c.device,c.time,c.board,c.rank,c.pin,c.epoch,c.stamp,c.author,c.removed
            FROM clips c WHERE c.removed=0 AND c.kind!='board' AND c.rev IN
            (SELECT rowid FROM words WHERE \(predicate))
            ORDER BY c.pin DESC,c.time DESC,c.id LIMIT ? OFFSET ?
            """, [arg, 80, 0], s.row)
    }
    let rows = try fetch("instr(value,?)>0", term)
    if !rows.isEmpty || term.count < 2 || term.count > 48 { return rows }
    let pattern = "%" + term.map { ("%_\\".contains($0) ? "\\" : "") + String($0) }.joined(separator: "%") + "%"
    return try fetch("value LIKE ? ESCAPE '\\'", pattern)
}

func mixed(_ root: URL) throws {
    let s = try Store(root.appendingPathComponent("mixed.sqlite"))
    let png = try imageFixture(32)
    let samples = [
        "swift build -c release && git status\n", "测试搜索 终端浏览器 收件箱 明天见\n",
        "SELECT timestamp, message FROM event_log ORDER BY timestamp DESC\n",
        "func calculateScore(input: Int) -> Int { input * 23 }\n", "coffee appointment with team tomorrow morning\n",
        "应用开发 SwiftUI native collection view\n",
    ]
    for start in stride(from: 0, to: 100000, by: 250) {
        try s.sql.transaction {
            for i in start..<(start + 250) {
                var c: Clip
                let bucket = (i * 397) % 10000
                if bucket < 1113 {
                    c = try Clip.make(
                        [["public.png": png, "public.url-name": Data("image-\(i)".utf8)]], app: "test.image",
                        device: "Lab")
                } else if bucket < 1666 {
                    c = try testItem("https://example.org/development/docs/\(i)")
                } else if bucket < 1758 {
                    c = try Clip.make(
                        [[fileType: Data("file:///tmp/mock-\(i).txt".utf8)]], app: "test.file", device: "Lab")
                } else {
                    let count = bucket < 1788 ? 180 : bucket < 2600 ? 24 : 3
                    c = try testItem(String(repeating: samples[i % 6], count: count) + " · \(i) · \(i*7919 % 10001)")
                }
                c.pin = i % 7111 == 0
                c.time = Double(i)
                try s.insert(c)
            }
        }
    }
    try s.sql.run("pragma wal_checkpoint(TRUNCATE)")
    print(
        "mixed rows, searchable bytes, database bytes", try s.sql.scalar("select count(*) from words"),
        try s.sql.scalar("select sum(length(cast(value as blob))) from words"),
        try s.sql.scalar("pragma page_count") * s.sql.scalar("pragma page_size"))
    for (name, terms) in [
        ("frequent", ["搜索", "swift", "status", "calculate", "应用", "example", "tomorrow", "浏览器"]),
        ("infrequent", ["012", "7111", "开发者", "不存在", "xyzzzz", "99989"]),
        ("subsequence", ["swtbld", "cffe", "测浏", "开集", "clctn", "终箱"]),
    ] {
        var previous = [Double]()
        var current = [Double]()
        for i in 0..<120 {
            let term = terms[i % terms.count]
            let filter = Filter(query: term)
            var a = [Clip]()
            var b = [Clip]()
            func old() throws { previous.append(try measure { a = try referencePage(s, term) }) }
            func new() throws { current.append(try measure { b = try s.search(filter) }) }
            if (i / terms.count).isMultiple(of: 2) {
                try old()
                try new()
            } else {
                try new()
                try old()
            }
            try check(a.map(\.id) == b.map(\.id))
        }
        print(name, "p50/95/99(ms) 0.2.0", stats(previous), "current", stats(current))
    }
}

func searchRegression(_ root: URL) throws {
    let s = try Store(root.appendingPathComponent("search.sqlite"))
    let group = Clip.group("Board")
    try s.add(group)
    try s.sql.transaction {
        for i in 0..<2200 {
            var c = try testItem("prefix- \(i) 简体中文 alpha beta \(i == 1 ? "far hit" : "")")
            c.time = Double(i / 8)
            c.rank = Double(i % 17)
            c.pin = i == 0
            c.board = group.id
            try s.insert(c)
        }
    }
    for f in [
        Filter(query: "简体"), Filter(query: "简中", board: group.id), Filter(query: "ALPHA", kind: "text"),
        Filter(query: "alpha", device: "Sim-A"), Filter(query: "", app: "test.editor", board: group.id),
    ] {
        let ids = try s.selectionIDs(f)
        try check(ids.count == 2200)
        for offset in [0, 80, 2170] {
            try check(s.search(f, offset: offset).map(\.id) == Array(ids.dropFirst(offset).prefix(80)))
            try check(
                s.search(f, offset: offset, reverse: true).map(\.id)
                    == Array(ids.reversed().dropFirst(offset).prefix(80)))
        }
    }
    try check(s.search(Filter(query: "far hit")).count == 1)
    try check(s.search(Filter(query: "far hit"), offset: 1).isEmpty)
    let weird = try testItem("a\0b%Z_X\\ 👩‍💻 随手记 e\u{301}🌿")
    try s.add(weird)
    for q in ["a\0b", "ab%_", "%_\\", "👩‍💻记", "记é🌿"] {
        try check(s.search(Filter(query: q)).map(\.id) == [weird.id])
    }
    let huge = try testItem("q" + String(repeating: "\u{301}", count: 10000) + "endmarker")
    try s.add(huge)
    try check(s.search(Filter(query: "endmarker")).first!.text.utf8.count <= 4098)
    try check(s.get(huge.id)?.text == huge.text)
    print("search prefix fallback, reverse pages, exact preference, Unicode, literals, NUL, bounded summaries OK")
}
