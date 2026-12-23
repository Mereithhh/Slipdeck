import Foundation
import SQLite3

// Access on one serial queue. A single row stores the latest revision of each object.
// Revisions are local delivery cursors. (epoch, delete bit, Lamport time, author) orders conflicts.
final class Store {
    let sql: SQL
    var id: String
    let url: URL
    var clock: Int64
    private let cols =
        "c.id,c.kind,c.title,c.summary,c.app,c.device,c.time,c.board,c.rank,c.pin,c.epoch,c.stamp,c.author,c.removed"
    init(_ url: URL) throws {
        self.url = url
        let s = try SQL(url)
        sql = s
        try s.registerSearch()
        let version = try s.scalar("pragma user_version")
        guard try version == 1 || (version == 0 && (try s.scalar("select count(*) from sqlite_master")) == 0) else {
            throw Fault.version
        }
        if version == 0 { try s.run("pragma auto_vacuum=INCREMENTAL") }
        try s.run("pragma journal_mode=WAL")
        try s.run("pragma secure_delete=ON")
        try s.run("pragma cache_size=-4096")
        if version == 0 {
            try s.transaction {
                try s.run("CREATE TABLE state(key TEXT PRIMARY KEY,value TEXT NOT NULL)")
                try s.run("INSERT INTO state VALUES('identity',?)", [UUID().uuidString])
                try s.run(
                    """
                    CREATE TABLE clips(rev INTEGER PRIMARY KEY AUTOINCREMENT,id TEXT UNIQUE NOT NULL,
                    kind TEXT,title TEXT,summary TEXT,app TEXT,device TEXT,time REAL,board TEXT,rank REAL,
                    pin INTEGER,epoch INTEGER,stamp INTEGER,author TEXT,removed INTEGER,bytes INTEGER)
                    """)
                try s.run("CREATE TABLE bodies(id TEXT PRIMARY KEY,body TEXT,payload BLOB)")
                try s.run("CREATE INDEX recent ON clips(removed,pin DESC,time DESC,id)")
                try s.run("CREATE INDEX grouped ON clips(removed,board,pin DESC,rank DESC,time DESC,id)")
                try s.run("CREATE INDEX clock ON clips(stamp)")
                try s.run("CREATE TABLE words(value TEXT NOT NULL)")
                try s.run("pragma user_version=1")
            }
        }
        try s.run("CREATE INDEX IF NOT EXISTS boardList ON clips(rank DESC,id) WHERE removed=0 AND kind='board'")
        guard let identity = try s.query("select value from state where key='identity'", [], { $0.str() }).first,
            UUID(uuidString: identity) != nil
        else { throw Fault.format }
        id = identity
        clock = try s.scalar("select max(stamp) from clips")
    }
    func row(_ r: Statement) throws -> Clip {
        guard let k = Kind(rawValue: r.str(1)) else { throw Fault.format }
        return Clip(
            id: r.str(), kind: k, title: r.str(2), text: r.str(3, maxBytes: 4096), app: r.str(4), device: r.str(5),
            time: r.number(6),
            board: r.str(7), rank: r.number(8), pin: r.int(9) > 0, epoch: r.int(10), stamp: r.int(11),
            author: r.str(12), removed: r.int(13) > 0)
    }
    func get(_ key: String, full: Bool = true) throws -> Clip? {
        guard var c = try sql.query("select \(cols) from clips c where id=?", [key], row).first else { return nil }
        if full && !c.removed && !c.isBoard {
            guard
                let body = try sql.query(
                    "select body,payload from bodies where id=?", [key], { ($0.str(), $0.data(1)) }
                ).first
            else { throw Fault.format }
            c.text = body.0
            c.parts = try PropertyListDecoder().decode([Flavors].self, from: body.1)
        }
        return c
    }
    static func validate(_ c: Clip, versioned: Bool = true) throws {
        guard !c.id.isEmpty, c.id.utf8.count <= 256, c.board.utf8.count <= 256, c.time.isFinite, c.rank.isFinite,
            c.epoch >= 0, c.epoch < Int64.max - 1
        else { throw Fault.format }
        if versioned {
            guard c.stamp > 0, c.stamp < Int64.max - 1, UUID(uuidString: c.author) != nil else { throw Fault.format }
        }
        guard c.text.utf8.count <= byteLimit, c.text.utf16.count <= byteLimit / 2, c.title.utf8.count <= 65536,
            c.app.utf8.count < 4096, c.device.utf8.count < 4096
        else { throw Fault.oversize }
    }
    // A single grapheme can contain many combining marks. Keep card reads bounded.
    private func summary(_ text: String) -> String {
        let bounded = String(decoding: text.utf8.prefix(4096), as: UTF8.self)
        return String(bounded.prefix(350))
    }
    func save(_ c: Clip) throws {
        try Self.validate(c)
        let old = try sql.scalar("select rev from clips where id=?", [c.id])
        if old > 0 {
            try sql.run("delete from words where rowid=?", [old])
            try sql.run("delete from clips where rev=?", [old])
            try sql.run("delete from bodies where id=?", [c.id])
        }
        var bytes = 0
        if !c.removed && !c.isBoard {
            try Privacy.validate(c.parts, from: c.app)
            let data = try PropertyListEncoder().encode(c.parts)
            bytes = data.count + c.text.utf8.count
            try sql.run("INSERT INTO bodies VALUES(?,?,?)", [c.id, c.text, data])
        }
        try sql.run(
            "insert into clips values(NULL,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
            [
                c.id, c.kind.rawValue, c.title, summary(c.text), c.app, c.device, c.time, c.board, c.rank,
                c.pin ? 1 : 0, c.epoch, c.stamp, c.author, c.removed ? 1 : 0, bytes,
            ])
        if !c.removed && !c.isBoard {
            let rev = sqlite3_last_insert_rowid(sql.db)
            try sql.run("INSERT INTO words(rowid,value) VALUES(?,?)", [rev, Self.normal(c.title + "\n" + c.text)])
        }
    }
    private func local(_ input: Clip) throws {
        var c = input
        guard clock < Int64.max - 1 else { throw Fault.format }
        clock += 1
        c.stamp = clock
        c.author = id
        try save(c)
    }
    // Explicit recopy alone can recreate a deleted item.
    func add(_ input: Clip) throws {
        try sql.transaction { try insert(input) }
    }
    func insert(_ input: Clip, importing: Bool = false) throws {
        var c = input
        if let b = try get(input.id, full: false) {
            if importing { return }
            c.epoch = b.epoch + (b.removed ? 1 : 0)
            c.title = b.title
            c.board = b.board
            c.pin = b.pin
            c.rank = b.rank
        }
        try local(c)
    }
    // The payload is immutable. A pin or rename advances the delivery revision
    // without loading, re-encoding or writing the original image.
    private func metadata(_ c: Clip, old: Clip) throws {
        guard clock < Int64.max - 1, c.title.utf8.count <= 65536, c.id == old.id, c.kind == old.kind else {
            throw Fault.format
        }
        if c.removed {
            try local(Clip(id: c.id, kind: c.kind, time: 0, epoch: c.epoch, removed: true))
            return
        }
        let rev = try sql.scalar("select rev from clips where id=?", [c.id])
        clock += 1
        try sql.run(
            """
            INSERT OR REPLACE INTO clips(id,kind,title,summary,app,device,time,board,rank,pin,epoch,stamp,author,removed,bytes)
            SELECT id,kind,?,summary,?,?,?, ?,?,?,epoch,?,?,0,bytes FROM clips WHERE rev=?
            """, [c.title, c.app, c.device, c.time, c.board, c.rank, c.pin ? 1 : 0, clock, id, rev])
        guard sqlite3_changes(sql.db) == 1 else { throw Fault.changed }
        let newRev = sqlite3_last_insert_rowid(sql.db)
        if !c.isBoard {
            if old.title == c.title && old.text == c.text {
                try sql.run("update words set rowid=? where rowid=?", [newRev, rev])
            } else {
                if old.text != c.text {
                    guard c.text.utf8.count <= byteLimit, c.text.utf16.count <= byteLimit / 2 else {
                        throw Fault.oversize
                    }
                    try sql.run("update bodies set body=? where id=?", [c.text, c.id])
                    try sql.run(
                        "update clips set summary=?,bytes=(select length(payload) from bodies where id=?)+? where id=?",
                        [summary(c.text), c.id, c.text.utf8.count, c.id])
                }
                let body = try sql.query("select body from bodies where id=?", [c.id]) { $0.str() }.first ?? ""
                try sql.run(
                    "update words set rowid=?,value=? where rowid=?",
                    [newRev, Self.normal(c.title + "\n" + body), rev])
            }
        }
    }
    func edit(_ ids: [String], _ update: (inout Clip) -> Void) throws {
        try sql.transaction {
            for key in ids {
                guard let old = try get(key, full: false), !old.removed else { continue }
                var c = old
                update(&c)
                try metadata(c, old: old)
            }
        }
    }
    func deleteBoard(_ key: String) throws {
        try sql.transaction {
            guard let group = try get(key), group.isBoard, !group.removed else { return }
            for id in try sql.query("select id from clips where board=? and removed=0", [key], { $0.str() }) {
                if let old = try get(id, full: false) {
                    var c = old
                    c.board = ""
                    c.rank = 0
                    try metadata(c, old: old)
                }
            }
            try local(Clip(id: key, kind: .board, time: 0, epoch: group.epoch, removed: true))
        }
    }
    func reorder(_ source: String, before dest: String, group: Bool) throws {
        try sql.transaction {
            guard source != dest, let c = try get(source, full: false), let d = try get(dest, full: false),
                c.isBoard == group, d.isBoard == group, c.board == d.board, c.pin == d.pin, !c.removed, !d.removed
            else { throw Fault.changed }
            let all = try sql.query(
                "select id from clips where removed=0 and board=? and (kind='board')=? and pin=? order by rank desc,time desc,id",
                [c.board, group ? 1 : 0, c.pin ? 1 : 0]
            ) { $0.str() }
            var order = all.filter { $0 != source }
            guard let position = order.firstIndex(of: dest) else { throw Fault.changed }
            order.insert(source, at: position)
            for (i, key) in order.enumerated() {
                let rank = Double(order.count - i)
                guard let old = try get(key, full: false), old.rank != rank else { continue }
                var item = old
                item.rank = rank
                try metadata(item, old: old)
            }
        }
    }
    func expire(days: Int, limit: Int = 100000) throws {
        guard days > 0 || limit > 0 else { return }
        let cutoff = days > 0 ? Date().timeIntervalSince1970 - Double(days) * 86400 : -1
        let keys = try sql.query(
            """
            select id from (select id,time,row_number() over (order by time desc,id) n from clips
            where removed=0 and kind!='board' and board='' and pin=0)
            where time<? or n>? limit 512
            """, [cutoff, limit > 0 ? limit : Int.max]
        ) { $0.str() }
        if !keys.isEmpty {
            try edit(keys) { $0.removed = true }
            try sql.run("pragma incremental_vacuum(512)")
        }
    }
    func boards() throws -> [Clip] {
        try sql.query("select \(cols) from clips c where removed=0 and kind='board' order by rank desc,id", [], row)
    }
    func facets(_ device: Bool) throws -> [String] {
        let col = device ? "device" : "app"
        return try sql.query(
            "select distinct \(col) from clips where removed=0 and kind!='board' and \(col)!='' order by 1"
        ) { $0.str() }
    }
    static func normal(_ s: String) -> String { s.precomposedStringWithCanonicalMapping.lowercased() }
    func search(_ f: Filter = Filter(), limit: Int = 80, offset: Int = 0, reverse: Bool = false) throws -> [Clip] {
        try results(f, limit: limit, offset: offset, reverse: reverse, fields: cols, map: row)
    }
    func selectionIDs(_ f: Filter) throws -> [String] {
        try results(f, limit: Int.max, offset: 0, reverse: false, fields: "c.id", map: { $0.str() })
    }
    private func results<T>(
        _ f: Filter, limit: Int, offset: Int, reverse: Bool, fields: String, map: (Statement) throws -> T
    ) throws -> [T] {
        var conditions = ["c.removed=0", "c.kind!='board'"]
        var args = Args()
        for (col, value) in [("app", f.app), ("device", f.device), ("board", f.board), ("kind", f.kind)]
        where !value.isEmpty {
            conditions.append("c.\(col)=?")
            args.append(value)
        }
        if f.since > 0 {
            conditions.append("c.time>=?")
            args.append(f.since)
        }
        let parsed = SearchTerms(f.query)
        if let smart = f.smart { conditions.append("(" + smart.predicate + ")") }
        if !f.remoteOnly.isEmpty {
            conditions.append("c.device!='' AND c.device!=?")
            args.append(f.remoteOnly)
        }
        if !parsed.app.isEmpty {
            var predicate = "instr(lower(c.app),lower(?))>0"
            args.append(parsed.app)
            for alias in f.appAliases.prefix(64) {
                predicate += " OR c.app=?"
                args.append(alias)
            }
            conditions.append("(" + predicate + ")")
        }
        if !parsed.device.isEmpty {
            conditions.append("instr(lower(c.device),lower(?))>0")
            args.append(parsed.device)
        }
        if !parsed.kind.isEmpty {
            conditions.append("c.kind=?")
            args.append(parsed.kind)
        }
        if parsed.today {
            let start = Calendar.current.startOfDay(for: Date())
            conditions.append("c.time>=? AND c.time<?")
            args.append(start.timeIntervalSince1970)
            args.append(Calendar.current.date(byAdding: .day, value: 1, to: start)!.timeIntervalSince1970)
        }
        let term = Self.normal(parsed.text.trimmingCharacters(in: .whitespacesAndNewlines))
        let order: String
        if reverse {
            order = f.board.isEmpty ? "c.pin,c.time,c.id DESC" : "c.pin,c.rank,c.time,c.id DESC"
        } else {
            order = f.board.isEmpty ? "c.pin DESC,c.time DESC,c.id" : "c.pin DESC,c.rank DESC,c.time DESC,c.id"
        }
        let whereClause = conditions.joined(separator: " AND ")
        func fetch(_ match: String = "", _ extra: Args = []) throws -> [T] {
            try sql.query(
                "SELECT \(fields) FROM clips c WHERE \(whereClause) \(match) ORDER BY \(order) LIMIT ? OFFSET ?",
                args + extra + [limit, offset], map)
        }
        if term.isEmpty { return try fetch() }
        // An ordered prefix may prove a full page, never absence. The exact query
        // below still covers every searchable byte when there are fewer hits.
        let match = "AND c.rev IN (SELECT rowid FROM words WHERE deck_match(value,?))"
        func prefixPage(_ needle: Data) throws -> [T]? {
            if limit > 0 && limit <= 128 && offset == 0 && f.app.isEmpty && f.device.isEmpty && f.kind.isEmpty
                && args.count == (f.board.isEmpty ? 0 : 1)
            {
                let index = f.board.isEmpty ? "recent" : "grouped"
                let prefix = f.board.isEmpty ? "removed=0" : "removed=0 AND board=?"
                let head = try sql.query(
                    """
                    SELECT \(fields) FROM
                    (SELECT c.rev FROM clips c INDEXED BY \(index) WHERE \(prefix) ORDER BY \(order) LIMIT 2048) h
                    CROSS JOIN words w ON w.rowid=h.rev CROSS JOIN clips c ON c.rev=h.rev
                    WHERE c.kind!='board' AND deck_match(w.value,?) ORDER BY \(order) LIMIT ?
                    """, args + [needle, limit], map)
                if head.count == limit { return head }
            }
            return nil
        }
        let literal = Data(term.utf8)
        if let full = try prefixPage(literal) { return full }
        guard f.fuzzy && (2...48).contains(term.count) else { return try fetch(match, [literal]) }
        let pattern = Data(term.map { String($0).utf8 }.joined(separator: [UInt8.max]))
        if let full = try prefixPage(pattern) {
            let exact = try fetch(match, [literal])
            return exact.isEmpty ? full : exact
        }
        // Every literal hit is also a subsequence. Scan the text once, then select
        // the best class *inside the filter*, before applying offset and limit.
        let filtered = !args.isEmpty
        let source = filtered ? "words w JOIN clips c ON c.rev=w.rowid" : "words w"
        let eligible = filtered ? " AND \(whereClause)" : ""
        let query = """
            WITH hits AS MATERIALIZED (
                SELECT w.rowid AS rev, instr(w.value,?)>0 AS exact
                FROM \(source) WHERE deck_match(w.value,?)\(eligible)
            )
            SELECT \(fields) FROM clips c
            WHERE c.removed=0 AND c.kind!='board' AND c.rev IN (
                SELECT rev FROM hits WHERE exact=(SELECT max(exact) FROM hits)
            ) ORDER BY \(order) LIMIT ? OFFSET ?
            """
        return try sql.query(query, [term, pattern] + args + [limit, offset], map)
    }
    func cursor(_ peer: String) throws -> Int64 {
        try sql.scalar("select value from state where key=?", ["seen:" + peer])
    }
    func batch(after: Int64) throws -> Batch {
        let rows = try sql.query("select rev,id,bytes from clips where rev>? order by rev limit 80", [after]) {
            ($0.int(), $0.str(1), $0.int(2))
        }
        var batch = Batch(sender: id, through: after, clips: [])
        var bytes: Int64 = 0
        for (rev, key, size) in rows {
            if bytes + size > 2_097_152 && !batch.clips.isEmpty { break }
            guard let c = try get(key) else { throw Fault.format }
            batch.clips.append(c)
            batch.through = rev
            bytes += size
        }
        return batch
    }
    @discardableResult func merge(_ batch: Batch) throws -> Int {
        guard UUID(uuidString: batch.sender) != nil, batch.sender != id, batch.through >= 0 else {
            throw Fault.format
        }
        return try sql.transaction {
            let last = try cursor(batch.sender)
            if batch.through <= last { return 0 }
            var count = 0
            for c in batch.clips {
                try Self.validate(c)
                if let old = try get(c.id, full: false), !c.beats(old) { continue }
                try save(c)
                clock = max(clock, c.stamp)
                count += 1
            }
            // A late move into an already deleted board must become ordinary history.
            let orphans = try sql.query(
                "select c.id from clips c join clips g on g.id=c.board where c.removed=0 and g.kind='board' and g.removed=1"
            ) { $0.str() }
            for key in orphans {
                if let old = try get(key, full: false) {
                    var c = old
                    c.board = ""
                    c.rank = 0
                    try metadata(c, old: old)
                }
            }
            try sql.run("INSERT OR REPLACE INTO state VALUES(?,?)", ["seen:" + batch.sender, String(batch.through)])
            return count
        }
    }
}
struct Batch: Codable {
    var sender: String
    var through: Int64
    var clips: [Clip]
}
