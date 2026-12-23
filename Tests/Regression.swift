import AppKit
import Foundation

func regression(_ root: URL) throws {
    let a = try Store(root.appendingPathComponent("regression.sqlite"))
    let b = try Store(root.appendingPathComponent("regression2.sqlite"))
    let board = Clip.group("generated")
    try a.add(board)
    let c = try testItem("generated note")
    try a.add(c)
    let initial = try a.batch(after: 0)
    try b.merge(initial)
    try b.edit([c.id]) { $0.board = board.id }
    try a.deleteBoard(board.id)
    try a.merge(b.batch(after: 0))
    try b.merge(a.batch(after: b.cursor(a.id)))
    try check(a.get(c.id)?.board == "" && b.get(c.id)?.board == "")
    let snap = try a.backup()
    let id = a.id
    try a.add(testItem("after snapshot"))
    try a.restore(snap)
    try check(a.id != id && a.search().count == 1)
    try check(a.cursor(b.id) == 0)
    let old = try testItem("old")
    try a.add(old)
    try a.edit([old.id]) { $0.time = 1 }
    try a.edit([c.id]) {
        $0.pin = true
        $0.time = 1
    }
    try a.expire(days: 1)
    try check(a.get(old.id)?.removed == true && a.get(c.id)?.pin == true)
    let group = Clip.group("new")
    try a.add(group)
    for i in 0..<125 {
        var item = try testItem("piano tea \(i)")
        item.rank = Double(i)
        item.board = group.id
        try a.add(item)
    }
    let page = try a.search(Filter(query: "pnte", board: group.id), offset: 80)
    try check(page.count == 45)
    let key = page.last!.id
    let start = try a.search(Filter(board: group.id))[0].id
    try a.reorder(key, before: start, group: false)
    try check(a.search(Filter(board: group.id)).first?.id == key)
    let d = try Store(root.appendingPathComponent("boot.sqlite"))
    while true {
        let frame = try a.batch(after: d.cursor(a.id))
        if frame.clips.isEmpty { break }
        try d.merge(frame)
    }
    try check(d.search(Filter(board: group.id), limit: 200).count == 125)
    try check(d.merge(initial) == 0 || d.get(c.id)?.pin == true)
    print("restore, orphans, retention, reorder, paging, bootstrap OK")
}
func migrationTest(_ root: URL) throws {
    let db = try SQL(root.appendingPathComponent("db.sqlite"))
    try db.run("CREATE TABLE ZLISTENTITY(Z_PK,ZNAME,ZMETADATA,ZIDENTIFIER,ZRAWTYPE)")
    try db.run("CREATE TABLE ZLISTMETADATAENTITY(Z_PK,ZINDEX)")
    try db.run(
        "CREATE TABLE ZITEMENTITY(Z_PK,ZIDENTIFIER,ZTITLE,ZTIMESTAMP,ZLIST,ZDISPLAYORDERINPINBOARD,ZSOURCEAPPLICATION,ZDATA,ZDEVICE,ZRAWTYPE)"
    )
    try db.run("CREATE TABLE ZITEMDATAENTITY(Z_PK,ZITEM,ZRAWPASTEBOARDITEMS)")
    try db.run("CREATE TABLE ZAPPLICATIONENTITY(Z_PK,ZBUNDLEIDENTIFIER)")
    try db.run("INSERT INTO ZLISTENTITY VALUES(1,'Generated',1,'b',2)")
    try db.run("INSERT INTO ZLISTMETADATAENTITY VALUES(1,0)")
    try db.run("INSERT INTO ZAPPLICATIONENTITY VALUES(1,'test')")
    let parts = [["values": [textType: Data("Synthetic".utf8)], "types": [textType]] as [String: Any]]
    let raw = try PropertyListSerialization.data(fromPropertyList: parts, format: .binary, options: 0)
    let file = UUID().uuidString
    let dir = root.appendingPathComponent(".db_SUPPORT/_EXTERNAL_DATA")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try raw.write(to: dir.appendingPathComponent(file))
    let values = [Data([1]) + raw, Data([2]) + Data(file.utf8) + Data([0]), Data([1, 3, 4])]
    for (n, value) in values.enumerated() {
        try db.run("INSERT INTO ZITEMENTITY VALUES(?,?,'Test',123,1,?,1,?,1,5)", [n, "id\(n)", n, n])
        try db.run("INSERT INTO ZITEMDATAENTITY VALUES(?,?,?)", [n, n, value])
    }
    let target = try Store(root.appendingPathComponent("new.sqlite"))
    try db.run("pragma journal_mode=WAL")
    let originalCount = try db.scalar("select count(*) from ZITEMENTITY")
    let path: URL = try autoreleasepool {
        let copy = try ImportCopy(source: root, under: root)
        let captured = copy.directory
        try check(copy.scan().items == 2)
        try db.run("UPDATE ZITEMENTITY SET ZTITLE='Later' WHERE Z_PK=0")
        let snapshot = try SQL(captured.appendingPathComponent("db.sqlite"), readOnly: true)
        try check(snapshot.query("select ZTITLE from ZITEMENTITY where Z_PK=0", [], { $0.str() }) == ["Test"])
        try check(snapshot.query("PRAGMA journal_mode", [], { $0.str() }) == ["delete"])
        return captured
    }
    try check(!FileManager.default.fileExists(atPath: path.path))
    try check(db.scalar("select count(*) from ZITEMENTITY") == originalCount)
    print("read-only live WAL copy, stable preview, external references, cleanup OK")
    let empty = try target.backup()
    var slots = [RepairSlot]()
    let preview = try Migration.scan(root, missing: { slots.append($0) })
    let first = try Migration.scan(root, into: target)
    let second = try Migration.scan(root, into: target)
    try check(
        preview.items == 2 && first.added == 2 && first.missingFavorites == 1 && second.existing == 2
            && second.added == 0)
    try check(target.boards().count == 1 && target.search().count == 2)
    try check(slots.count == 1 && target.availableRepairs(slots).count == 1)
    let slot = slots[0]
    do {
        _ = try slot.applying(testItem("generated"), excluded: ["test"])
        throw Fault.changed
    } catch Fault.privateItem {}
    let repaired = try slot.applying(testItem("replacement"), excluded: [])
    try target.acceptRepair(repaired)
    try check(target.availableRepairs(slots).isEmpty)
    try check(target.get(slot.id)?.text == "replacement" && repaired.rank == -2 && repaired.title == "Test")
    try check(repaired.time == 978_307_323 && repaired.board == target.boards()[0].id)
    do {
        try target.acceptRepair(repaired)
        throw Fault.format
    } catch Fault.changed {}
    try target.edit([slot.id]) { $0.removed = true }
    try check(target.availableRepairs(slots).isEmpty)
    do {
        try target.acceptRepair(repaired)
        throw Fault.format
    } catch Fault.changed {}
    print("repair privacy, original title, timestamp, order, board and no resurrection OK")
    try db.run("UPDATE ZITEMENTITY SET ZTITLE=? WHERE Z_PK=0", [String(repeating: "z", count: 65537)])
    try check(Migration.scan(root).large == 1)
    try target.deleteBoard(target.boards()[0].id)
    try db.run("UPDATE ZITEMENTITY SET ZIDENTIFIER='new-on-deleted-board' WHERE Z_PK=1")
    let retry = try Migration.scan(root, into: target)
    try check(retry.missingFavorites == 3 && retry.added == 0 && target.boards().isEmpty)
    try target.restore(empty)
    try check(target.search().isEmpty)
    print("migration preview, import, repeat, rollback OK")
}
func pasteboardTest(_ root: URL) throws {
    let p = NSPasteboard.withUniqueName()
    defer { p.releaseGlobally() }
    p.clearContents()
    let hidden = NSPasteboardItem()
    hidden.setString("synthetic", forType: .string)
    hidden.setString("", forType: .init("org.nspasteboard.ConcealedType"))
    p.writeObjects([hidden])
    do {
        _ = try Clipboard.capture(p, app: "test", device: "test", excluded: [])
        throw Fault.format
    } catch Fault.privateItem {}
    p.clearContents()
    p.setString("generated", forType: .string)
    let count = p.changeCount
    do {
        _ = try Clipboard.capture(p, app: "test", device: "test", excluded: ["test"])
        throw Fault.format
    } catch Fault.privateItem {}
    p.clearContents()
    p.setString("intervening", forType: .string)
    do {
        try Clipboard.write([testItem("stale")], to: p, plain: false, expected: count)
        throw Fault.format
    } catch Fault.changed {}
    try check(p.string(forType: .string) == "intervening")
    let sample = try Clip.make(
        [[textType: Data("Rich".utf8), "public.rtf": Data("{\\rtf1 Rich}".utf8)]], app: "test", device: "unit")
    try Clipboard.write([sample], to: p, plain: true, expected: p.changeCount)
    try check(p.string(forType: .string) == "Rich" && p.data(forType: .rtf) == nil)
    do {
        _ = try Clipboard.capture(p, app: "test", device: "test", excluded: [])
        throw Fault.format
    } catch Fault.privateItem {}
    let files = try Clip.make(
        [
            ["public.file-url": root.absoluteURL.dataRepresentation],
            ["public.file-url": root.absoluteURL.dataRepresentation],
        ], app: "test", device: "test")
    try check(Clipboard.output([files], plain: false).count == 2)
    let missing = try Clip.make(
        [[fileType: root.appendingPathComponent("not-there").dataRepresentation]], app: "test", device: "test")
    do {
        _ = try Clipboard.output([missing], plain: false)
        throw Fault.format
    } catch Fault.noTarget {}
    print("named pasteboard privacy, race, files, rich text OK")
}

func failureTest(_ root: URL) throws {
    let url = root.appendingPathComponent("future.sqlite")
    let db = try SQL(url)
    try db.run("pragma user_version=4321")
    do {
        _ = try Store(url)
        throw Fault.format
    } catch Fault.version {}
    try check(db.scalar("pragma user_version") == 4321)
    let store = try Store(root.appendingPathComponent("recover.sqlite"))
    let clip = try testItem(String(repeating: "搜索体积 ", count: 1800))
    try store.add(clip)
    try store.edit([clip.id]) { $0.title = "updated" }
    try check(store.get(clip.id)?.text == clip.text && store.search(Filter(query: "updated")).count == 1)
    let standalone = root.appendingPathComponent("standalone", isDirectory: true)
    try FileManager.default.createDirectory(at: standalone, withIntermediateDirectories: false)
    let snapshot = standalone.appendingPathComponent("safe.slipdeck")
    try store.sql.snapshot(snapshot)
    try check(
        (FileManager.default.attributesOfItem(atPath: snapshot.path)[.posixPermissions] as? NSNumber)?.intValue
            == 0o600)
    do {
        try store.sql.snapshot(snapshot)
        throw Fault.changed
    } catch Fault.invalidArchive {}
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: standalone.path)
    do {
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: standalone.path) }
        let original = try SQL(snapshot, readOnly: true)
        try check(original.query("pragma journal_mode", [], { $0.str() }) == ["delete"])
        try store.restore(snapshot)
        try check(store.get(clip.id)?.parts == clip.parts)
        try check(FileManager.default.contentsOfDirectory(atPath: standalone.path).count == 1)
    }
    print("standalone restore from non-writable directory, refusal to overwrite OK")
    let malformed = try store.backup()
    try SQL(malformed).run("UPDATE clips SET author='invalid', stamp=123456789")
    let savedClock = store.clock
    do {
        try store.restore(malformed)
        throw Fault.changed
    } catch Fault.format {}
    try check(store.clock == savedClock && store.search().count == 1)
    let bad = try store.backup()
    try SQL(bad).run("update bodies set payload=x'0001'")
    var failed = false
    do { try store.restore(bad) } catch { failed = true }
    try check(failed && store.get(clip.id)?.parts == clip.parts)
    try store.sql.run("begin immediate")
    try store.insert(testItem("not visible"))
    let other = try SQL(store.url, readOnly: true)
    try check(other.scalar("select count(*) from clips") == 1)
    try store.sql.run("rollback")
    try check(store.search().count == 1)
    print("future schema refusal, long-text rename, invalid archive rollback, concurrent reader OK")
}
