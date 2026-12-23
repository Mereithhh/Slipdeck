import Compression
import Foundation

struct Report: Equatable {
    var existing = 0, added = 0
    var boards = 0, items = 0, favorites = 0, unsupported = 0, blocked = 0, unreadable = 0, missingFavorites = 0,
        large = 0
    var summary: String {
        "收藏板 \(boards) · 可读 \(items)（其中收藏 \(favorites)）\n跳过敏感 \(blocked) · 超限 \(large) · 无法读取 \(unreadable)\n含未支持格式的记录 \(unsupported) · 未迁移收藏 \(missingFavorites)\n新增 \(added) · 已存在或已删除 \(existing)"
    }
}
enum Migration {
    static func unpack(_ blob: Data, in dir: URL) throws -> [Flavors] {
        var b = blob
        if b.first == 2 {
            guard b.count >= 37, let name = String(data: b[1..<37], encoding: .ascii), UUID(uuidString: name) != nil
            else { throw Fault.format }
            let external = dir.appendingPathComponent(".db_SUPPORT/_EXTERNAL_DATA/" + name)
            guard external.resolvingSymlinksInPath().path.hasPrefix(dir.resolvingSymlinksInPath().path + "/"),
                try external.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max <= byteLimit
            else { throw Fault.oversize }
            b = try Data(contentsOf: external, options: .mappedIfSafe)
        }
        if b.first == 1 { b = Data(b.dropFirst()) }
        if b.starts(with: Data("bvx".utf8)) {
            var size = min(byteLimit, max(4096, b.count * 4))
            while true {
                var decoded = Data(count: size)
                let n = decoded.withUnsafeMutableBytes { dest in
                    b.withUnsafeBytes { src in
                        compression_decode_buffer(
                            dest.bindMemory(to: UInt8.self).baseAddress!, size,
                            src.bindMemory(to: UInt8.self).baseAddress!, b.count, nil, COMPRESSION_LZFSE)
                    }
                }
                if n > 0 && n < size {
                    decoded.count = n
                    b = decoded
                    break
                }
                if size >= byteLimit { throw Fault.oversize }
                size = min(byteLimit, size * 2)
            }
        }
        guard b.count <= byteLimit,
            let records = try PropertyListSerialization.propertyList(from: b, format: nil) as? [[String: Any]],
            !records.isEmpty
        else { throw Fault.format }
        return try records.map { dict in
            let types = dict.values.compactMap { $0 as? [String] }.flatMap { $0 }
            guard !Privacy.sensitive(types) else { throw Fault.privateItem }
            let all = dict.values.compactMap { $0 as? Flavors }
            guard all.count == 1, let part = all.first, !part.isEmpty else { throw Fault.format }
            return part
        }
    }
    // Never read a live Paste store. The snapshot is opened read-only.
    static func scan(
        _ dir: URL, into store: Store? = nil, excluded: [String] = [],
        missing: ((RepairSlot) -> Void)? = nil
    ) throws -> Report {
        let live = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
            "Library/Application Support/com.wiheads.paste-setapp/db.sqlite")
        let url = dir.appendingPathComponent("db.sqlite")
        guard url.resolvingSymlinksInPath() != live.resolvingSymlinksInPath() else { throw Fault.format }
        let db = try SQL(url, readOnly: true)
        let fields = Set(try db.query("pragma table_info(ZITEMENTITY)") { $0.str(1) })
        let dates = ["ZTIMESTAMP", "ZCREATEDAT", "ZUPDATEDAT"].filter(fields.contains).map { "i." + $0 }
        guard !dates.isEmpty else { throw Fault.format }
        let date = "coalesce(" + (dates + ["0"]).joined(separator: ",") + ")"
        var r = Report()
        var groups = [Int64: String]()
        func work() throws {
            _ = try db.query(
                """
                SELECT l.Z_PK,l.ZNAME,m.ZINDEX,l.ZIDENTIFIER FROM ZLISTENTITY l
                LEFT JOIN ZLISTMETADATAENTITY m ON l.ZMETADATA=m.Z_PK WHERE l.ZRAWTYPE=2
                """
            ) { s in
                var group = Clip.group(s.str(1), rank: -s.number(2))
                group.id = "pb-" + hash(Data((s.str(3).isEmpty ? "#" + String(s.int()) : s.str(3)).utf8))
                guard (try? Store.validate(group, versioned: false)) != nil else {
                    r.large += 1
                    return
                }
                if let store, try store.get(group.id, full: false)?.removed == true { return }
                groups[s.int()] = group.id
                try store?.insert(group, importing: true)
                r.boards += 1
            }
            _ = try db.query(
                """
                SELECT i.Z_PK,i.ZIDENTIFIER,i.ZTITLE,\(date),i.ZLIST,i.ZDISPLAYORDERINPINBOARD,
                a.ZBUNDLEIDENTIFIER,d.ZRAWPASTEBOARDITEMS,i.ZDEVICE,i.ZRAWTYPE FROM ZITEMENTITY i
                LEFT JOIN ZITEMDATAENTITY d ON i.ZDATA=d.Z_PK AND d.ZITEM=i.Z_PK
                LEFT JOIN ZAPPLICATIONENTITY a ON i.ZSOURCEAPPLICATION=a.Z_PK ORDER BY i.Z_PK
                """
            ) { s in
                try autoreleasepool {
                    let board = groups[s.int(4)] ?? ""
                    let id = "pi-" + hash(Data((s.str(1).isEmpty ? "#" + String(s.int()) : s.str(1)).utf8))
                    var entry: Clip
                    do {
                        guard s.int(4) == 0 || !board.isEmpty else { throw Fault.format }
                        guard !Privacy.blocked(s.str(6), excluded) else { throw Fault.privateItem }
                        let parts = try unpack(s.data(7), in: dir)
                        try Privacy.validate(parts, from: s.str(6), excluded: excluded)
                        entry = try Clip.make(parts, app: s.str(6), device: "Paste · \(s.int(8))")
                        entry.id = id
                        entry.title = s.str(2)
                        entry.board = board
                        entry.rank = -s.number(5)
                        entry.time = s.number(3) + 978_307_200
                        try Store.validate(entry, versioned: false)
                        if s.int(9) == 4 { entry.kind = .link }
                        if parts.contains(where: { $0.keys.allSatisfy { !safeTypes.contains($0) } }) {
                            r.unsupported += 1
                        }
                    } catch {
                        if s.int(4) != 0 { r.missingFavorites += 1 }
                        switch error {
                        case Fault.privateItem: r.blocked += 1
                        case Fault.oversize: r.large += 1
                        default:
                            r.unreadable += 1
                            if let missing, !board.isEmpty, [4, 5].contains(s.int(9)),
                                !Privacy.blocked(s.str(6), excluded)
                            {
                                let info = Clip(
                                    id: id, kind: s.int(9) == 4 ? .link : .text, title: s.str(2), app: s.str(6),
                                    device: "Paste · \(s.int(8))", time: s.number(3) + 978_307_200, board: board,
                                    rank: -s.number(5))
                                if (try? Store.validate(info, versioned: false)) != nil {
                                    missing(RepairSlot(original: info))
                                }
                            }
                        }
                        return
                    }
                    if let store {
                        if try store.get(entry.id, full: false) != nil {
                            r.existing += 1
                        } else {
                            try store.insert(entry, importing: true)
                            r.added += 1
                        }
                    }
                    r.items += 1
                    if !board.isEmpty { r.favorites += 1 }
                }
            }
        }
        if let store { try store.sql.transaction(work) } else { try work() }
        return r
    }
}

// Unreadable favorites can be supplied by explicit drag. No dummy history rows and
// no metadata from a failed decode are persisted by preview alone.
struct RepairSlot: Identifiable {
    let original: Clip
    var id: String { original.id }
    func applying(_ input: Clip, excluded: [String]) throws -> Clip {
        guard !Privacy.blocked(original.app, excluded) else { throw Fault.privateItem }
        try Privacy.validate(input.parts, from: input.app, excluded: excluded)
        guard input.parts.count == 1, !input.text.isEmpty,
            [.text, .rich, .code, .link].contains(input.kind)
        else { throw Fault.format }
        if original.kind == .link {
            guard input.kind == .link || URL(string: input.text)?.scheme != nil else { throw Fault.format }
        }
        var result = original
        result.parts = input.parts
        result.text = input.text
        if original.kind != .link { result.kind = input.kind }
        try Store.validate(result, versioned: false)
        return result
    }
}
extension Store {
    func availableRepairs(_ slots: [RepairSlot]) throws -> [RepairSlot] {
        let groups = Set(try boards().map(\.id))
        return try slots.filter { slot in
            guard groups.contains(slot.original.board) else { return false }
            return try get(slot.id, full: false) == nil
        }.sorted { lhs, rhs in
            if lhs.original.board == rhs.original.board { return lhs.original.rank > rhs.original.rank }
            return lhs.original.board < rhs.original.board
        }
    }
    func acceptRepair(_ item: Clip) throws {
        try sql.transaction {
            guard try get(item.id, full: false) == nil else { throw Fault.changed }
            if !item.board.isEmpty {
                guard let board = try get(item.board, full: false), board.isBoard, !board.removed else {
                    throw Fault.changed
                }
            }
            try insert(item, importing: true)
        }
    }
}
