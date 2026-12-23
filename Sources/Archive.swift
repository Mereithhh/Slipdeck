import Foundation

extension Store {
    func backup() throws -> URL {
        let root = url.deletingLastPathComponent().appendingPathComponent("Backups")
        try FileManager.default.createDirectory(
            at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let path = root.appendingPathComponent("\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString).slipdeck")
        try sql.snapshot(path)
        return path
    }
    func restore(_ archive: URL) throws {
        guard archive.resolvingSymlinksInPath() != url.resolvingSymlinksInPath() else { throw Fault.invalidArchive }
        let source = try SQL(archive, readOnly: true)
        guard try source.scalar("pragma user_version") == 1,
            try source.query("pragma integrity_check", [], { $0.str() }) == ["ok"]
        else { throw Fault.invalidArchive }
        let count = try source.scalar("select count(*) from clips")
        guard try source.scalar("select count(*) from sqlite_schema where type in ('trigger','view')") == 0 else {
            throw Fault.invalidArchive
        }
        _ = try backup()
        let newID = UUID().uuidString
        var restoredClock = clock
        try sql.transaction {
            try sql.run("UPDATE state SET value=? WHERE key='identity'", [newID])
            try sql.run("delete from clips")
            try sql.run("delete from bodies")
            try sql.run("delete from words")
            try sql.run("delete from state where key like 'seen:%'")
            var total: Int64 = 0
            _ = try source.query(
                """
                select c.id,c.kind,c.title,c.summary,c.app,c.device,c.time,c.board,c.rank,c.pin,c.epoch,c.stamp,c.author,c.removed,b.body,b.payload
                from clips c left join bodies b on b.id=c.id order by c.rev
                """
            ) { s in
                var c = try self.row(s)
                if !c.isBoard && !c.removed {
                    c.text = s.str(14)
                    c.parts = try PropertyListDecoder().decode([Flavors].self, from: s.data(15))
                }
                try Store.validate(c)
                restoredClock = max(restoredClock, c.stamp)
                try self.save(c)
                total += 1
            }
            guard total == count, try sql.scalar("select count(*) from clips") == count else {
                throw Fault.invalidArchive
            }
        }
        id = newID
        clock = restoredClock
    }
}
