import Foundation
import SQLite3

enum Fault: Error {
    case database(Int32)
    case format, version, privateItem, oversize, pairing, noTarget, changed, invalidArchive
}
typealias Args = [Any]
struct Statement {
    let raw: OpaquePointer
    func int(_ i: Int32 = 0) -> Int64 { sqlite3_column_int64(raw, i) }
    func number(_ i: Int32) -> Double { sqlite3_column_double(raw, i) }
    func str(_ i: Int32 = 0, maxBytes: Int = .max) -> String {
        guard let p = sqlite3_column_text(raw, i) else { return "" }
        return String(
            decoding: UnsafeBufferPointer(start: p, count: min(maxBytes, Int(sqlite3_column_bytes(raw, i)))),
            as: UTF8.self)
    }
    func data(_ i: Int32) -> Data {
        guard let p = sqlite3_column_blob(raw, i) else { return Data() }
        return Data(bytes: p, count: Int(sqlite3_column_bytes(raw, i)))
    }
}
final class SQL {
    let db: OpaquePointer
    init(_ url: URL, readOnly: Bool = false) throws {
        var p: OpaquePointer?
        let flags = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        let rc = sqlite3_open_v2(url.path, &p, flags | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_NOFOLLOW, nil)
        guard rc == SQLITE_OK, let p else {
            sqlite3_close(p)
            throw Fault.database(rc)
        }
        db = p
        sqlite3_busy_timeout(db, 4000)
        try run("PRAGMA trusted_schema=OFF")
        try run("PRAGMA temp_store=MEMORY")
    }
    deinit { sqlite3_close(db) }
    func query<T>(_ sql: String, _ args: Args = [], _ map: (Statement) throws -> T) throws -> [T] {
        var p: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &p, nil)
        guard rc == SQLITE_OK, let p else { throw Fault.database(rc) }
        defer { sqlite3_finalize(p) }
        guard sqlite3_bind_parameter_count(p) == Int32(args.count) else { throw Fault.format }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (idx, v) in args.enumerated() {
            let i = Int32(idx + 1)
            let code: Int32
            switch v {
            case let s as String: code = s.withCString { sqlite3_bind_text(p, i, $0, Int32(s.utf8.count), copy) }
            case let n as Int64: code = sqlite3_bind_int64(p, i, n)
            case let n as Int: code = sqlite3_bind_int64(p, i, Int64(n))
            case let d as Double: code = sqlite3_bind_double(p, i, d)
            case let b as Data:
                code = b.withUnsafeBytes { sqlite3_bind_blob(p, i, $0.baseAddress, Int32(b.count), copy) }
            case is NSNull: code = sqlite3_bind_null(p, i)
            default: throw Fault.format
            }
            guard code == SQLITE_OK else { throw Fault.database(code) }
        }
        var result = [T]()
        while true {
            switch sqlite3_step(p) {
            case SQLITE_ROW: result.append(try map(Statement(raw: p)))
            case SQLITE_DONE: return result
            default: throw Fault.database(sqlite3_errcode(db))
            }
        }
    }
    func run(_ q: String, _ args: Args = []) throws { _ = try query(q, args) { _ in 0 } }
    func scalar(_ q: String, _ args: Args = []) throws -> Int64 { try query(q, args) { $0.int() }.first ?? 0 }
    func transaction<T>(_ block: () throws -> T) throws -> T {
        try run("BEGIN IMMEDIATE")
        do {
            let result = try block()
            try run("COMMIT")
            return result
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }
    func snapshot(_ url: URL) throws {
        guard !FileManager.default.fileExists(atPath: url.path) else { throw Fault.invalidArchive }
        let parent = url.deletingLastPathComponent()
        let tmp = parent.appendingPathComponent(".slipdeck-export-" + UUID().uuidString)
        try FileManager.default.createDirectory(
            at: tmp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: tmp) }
        try Scratch.mark(tmp)
        let staged = tmp.appendingPathComponent("snapshot.sqlite")
        try writeSnapshot(staged)
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staged.path)
        guard (try fm.attributesOfItem(atPath: staged.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600 else {
            throw Fault.invalidArchive
        }
        try fm.moveItem(at: staged, to: url)
    }
    private func writeSnapshot(_ url: URL) throws {
        let target = try SQL(url)
        guard let b = sqlite3_backup_init(target.db, "main", db, "main") else { throw Fault.invalidArchive }
        let rc = sqlite3_backup_step(b, -1)
        let end = sqlite3_backup_finish(b)
        guard rc == SQLITE_DONE, end == SQLITE_OK,
            try target.query("PRAGMA journal_mode=DELETE", [], { $0.str().lowercased() }) == ["delete"],
            try target.query("PRAGMA integrity_check", [], { $0.str() }) == ["ok"]
        else { throw Fault.invalidArchive }
    }
}

// Startup reclamation is limited to marked work directories inside the single-instance library.
enum Scratch {
    private static let ownership = ".cv.wang.slipdeck.work"
    static func mark(_ directory: URL) throws {
        let contents = Data(directory.lastPathComponent.utf8)
        try contents.write(to: directory.appendingPathComponent(ownership), options: .withoutOverwriting)
    }
    static func sweep(_ library: URL) throws {
        let fm = FileManager.default
        for base in [library, library.appendingPathComponent("Backups", isDirectory: true)] {
            guard fm.fileExists(atPath: base.path),
                try base.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false
            else { continue }
            for folder in try fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil) {
                let name = folder.lastPathComponent
                guard let prefix = [".slipdeck-import-", ".slipdeck-export-"].first(where: name.hasPrefix),
                    UUID(uuidString: String(name.dropFirst(prefix.count))) != nil
                else { continue }
                let checks = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard checks.isDirectory == true, checks.isSymbolicLink == false else { continue }
                let marker = folder.appendingPathComponent(ownership)
                guard
                    let attr = try? marker.resourceValues(forKeys: [
                        .fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey,
                    ]),
                    attr.isRegularFile == true, attr.isSymbolicLink == false, attr.fileSize == name.utf8.count,
                    (try? Data(contentsOf: marker)) == Data(name.utf8)
                else { continue }
                try fm.removeItem(at: folder)
            }
        }
    }
}

// UTF-8 never contains 0xff. A single segment is a literal substring.
// Several segments are literal grapheme clusters to be found in order.
// No pattern language or wildcard backtracking on long repeated input.
extension SQL {
    func registerSearch() throws {
        let code = sqlite3_create_function_v2(
            db, "deck_match", 2, SQLITE_UTF8 | SQLITE_DETERMINISTIC | SQLITE_DIRECTONLY, nil,
            { context, _, values in
                guard let values, let input = sqlite3_value_blob(values[0]), let term = sqlite3_value_blob(values[1])
                else {
                    sqlite3_result_int(context, 0)
                    return
                }
                let end = input + Int(sqlite3_value_bytes(values[0]))
                let stop = term + Int(sqlite3_value_bytes(values[1]))
                var cursor = input
                var part = term
                while part < stop {
                    let next = memchr(part, 255, stop - part).map { UnsafeRawPointer($0) } ?? stop
                    let length = next - part
                    guard length > 0, end - cursor >= length,
                        let hit = length == 1
                            ? memchr(cursor, Int32(part.load(as: UInt8.self)), end - cursor)
                            : memmem(cursor, end - cursor, part, length)
                    else {
                        sqlite3_result_int(context, 0)
                        return
                    }
                    if next == stop { break }
                    cursor = UnsafeRawPointer(hit) + length
                    part = next + 1
                }
                sqlite3_result_int(context, 1)
            }, nil, nil, nil)
        guard code == SQLITE_OK else { throw Fault.database(code) }
    }
}
