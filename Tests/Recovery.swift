import Darwin
import Foundation

func crashFixture(_ path: URL) throws {
    let db = try Store(path)
    try db.add(testItem("committed before sudden exit"))
    try db.sql.run("BEGIN IMMEDIATE")
    try db.insert(testItem("uncommitted row"))
    _exit(73)
}

func crashRecovery(_ root: URL) throws {
    let path = root.appendingPathComponent("interrupted.sqlite")
    let child = Process()
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    child.arguments = [root.path, "interrupted"]
    try child.run()
    child.waitUntilExit()
    try check(child.terminationStatus == 73)
    let db = try Store(path)
    try check(db.search().count == 1 && db.search().first?.text == "committed before sudden exit")
    try check(db.sql.query("pragma quick_check", [], { $0.str() }) == ["ok"])
    print("abrupt writer exit: committed row intact, incomplete transaction absent")
}

func importRecovery(_ root: URL) throws {
    let fm = FileManager.default
    let control = root.appendingPathComponent(".slipdeck-import-" + UUID().uuidString)
    try fm.createDirectory(at: control, withIntermediateDirectories: false)
    let before = Set(try fm.contentsOfDirectory(atPath: root.path))
    let source = root.appendingPathComponent("db.sqlite")
    let original = hash(try Data(contentsOf: source))
    let external = root.appendingPathComponent(".db_SUPPORT/_EXTERNAL_DATA")
    let files = try fm.contentsOfDirectory(at: external, includingPropertiesForKeys: nil)
    let originalData = try files.map { hash(try Data(contentsOf: $0)) }
    let child = Process()
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    child.arguments = [root.path, "interrupted-import"]
    try child.run()
    child.waitUntilExit()
    try check(child.terminationStatus == 74)
    let current = Set(try fm.contentsOfDirectory(atPath: root.path))
    try check(current.subtracting(before).filter { $0.hasPrefix(".slipdeck-import-") }.count == 1)
    try Scratch.sweep(root)
    try check(fm.fileExists(atPath: control.path))
    try check(fm.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix(".slipdeck-import-") }.count == 1)
    try check(hash(Data(contentsOf: source)) == original)
    try check(files.map { hash(try Data(contentsOf: $0)) } == originalData)
    print("interrupted migration cleaned only marked staging, source and external objects unchanged")
}
