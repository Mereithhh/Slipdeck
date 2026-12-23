import Foundation

// Owns only a UUID-named private snapshot created by this instance.
// Keeps the exact previewed bytes alive until the import commits or is cancelled.
final class ImportCopy {
    static var setapp: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
            "Library/Application Support/com.wiheads.paste-setapp", isDirectory: true)
    }
    let directory: URL
    private let fm = FileManager.default
    init(source: URL, under parent: URL) throws {
        let dir = parent.appendingPathComponent(".slipdeck-import-" + UUID().uuidString, isDirectory: true)
        directory = dir
        let db = try SQL(source.appendingPathComponent("db.sqlite"), readOnly: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            try Scratch.mark(dir)
            var root = dir
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try root.setResourceValues(values)
            let url = dir.appendingPathComponent("db.sqlite")
            try db.snapshot(url)
            let snapshot = try SQL(url, readOnly: true)
            let references = try snapshot.query(
                """
                SELECT DISTINCT substr(ZRAWPASTEBOARDITEMS,2,36) FROM ZITEMDATAENTITY
                WHERE substr(ZRAWPASTEBOARDITEMS,1,1)=x'02' AND length(ZRAWPASTEBOARDITEMS)>=37
                """
            ) { $0.data(0) }
            guard !references.isEmpty else { return }
            let prefix = ".db_SUPPORT/_EXTERNAL_DATA/"
            let external = dir.appendingPathComponent(prefix, isDirectory: true)
            try fm.createDirectory(
                at: external, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            for bytes in references {
                guard let name = String(data: bytes, encoding: .ascii), UUID(uuidString: name) != nil else {
                    continue
                }
                let file = source.appendingPathComponent(prefix + name)
                guard file.resolvingSymlinksInPath().path.hasPrefix(source.resolvingSymlinksInPath().path + "/"),
                    let attr = try? file.resourceValues(forKeys: [
                        .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
                    ]),
                    attr.isRegularFile == true, attr.isSymbolicLink != true, (attr.fileSize ?? Int.max) <= byteLimit
                else { continue }
                let target = external.appendingPathComponent(name)
                try fm.copyItem(at: file, to: target)
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
            }
        } catch {
            try? fm.removeItem(at: dir)
            throw error
        }
    }
    deinit { try? fm.removeItem(at: directory) }
    func scan(into store: Store? = nil, excluded: [String] = [], missing: ((RepairSlot) -> Void)? = nil) throws
        -> Report
    {
        try withExtendedLifetime(self) {
            try Migration.scan(directory, into: store, excluded: excluded, missing: missing)
        }
    }
}
