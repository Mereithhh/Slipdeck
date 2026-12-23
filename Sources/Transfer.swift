import Darwin
import Foundation

// Binary property lists keep large image bytes unexpanded. The digest identifies the
// exact encoded page; any changed page starts from zero after a reconnect.
struct Offer: Codable, Equatable {
    let token: String
    let size: Int
    let through: Int64
}
struct Pull: Codable {
    let token: String
    let offset: Int
}
struct Segment: Codable {
    let token: String
    let offset: Int
    let bytes: Data
}
struct Outbound {
    let offer: Offer
    let payload: Data
    var next: Int?
    init(_ data: Data, through: Int64) throws {
        guard !data.isEmpty, data.count <= Inbox.pageLimit else { throw Fault.oversize }
        payload = data
        offer = Offer(token: hash(data), size: data.count, through: through)
    }
    mutating func take(_ request: Pull) throws -> Segment {
        let start = request.offset
        guard offer.token == request.token, start >= 0, start < payload.count, next == nil || next == start else {
            throw Fault.changed
        }
        let end = min(start + Inbox.block, payload.count)
        next = end
        return Segment(token: offer.token, offset: start, bytes: payload.subdata(in: start..<end))
    }
}
final class Inbox {
    static let block = 512 * 1024
    static let pageLimit = 220 * 1024 * 1024
    let offer: Offer
    let file: URL
    private let handle: FileHandle
    private(set) var offset: Int
    var request: Pull { Pull(token: offer.token, offset: offset) }
    private static func folder(_ db: URL, _ peer: String) throws -> URL {
        guard UUID(uuidString: peer) != nil else { throw Fault.pairing }
        let parent = db.deletingLastPathComponent()
        let folder = parent.appendingPathComponent("Incoming-" + peer, isDirectory: true)
        if FileManager.default.fileExists(atPath: folder.path) {
            guard try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                throw Fault.format
            }
        }
        return folder
    }
    static func clear(_ db: URL, _ peer: String, keeping: String? = nil) throws {
        let directory = try folder(db, peer)
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path) else { return }
        for path in try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey]) {
            let stem = path.deletingPathExtension().lastPathComponent
            if path.pathExtension == "partial", stem.count == 64, stem.allSatisfy(\.isHexDigit), stem != keeping,
                try path.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
            {
                try fm.removeItem(at: path)
            }
        }
        if keeping == nil { _ = rmdir(directory.path) }
    }
    init(_ offer: Offer, db: URL, peer: String) throws {
        guard offer.token.count == 64, offer.token.allSatisfy(\.isHexDigit), offer.size > 0,
            offer.size <= Self.pageLimit, offer.through > 0
        else { throw Fault.format }
        self.offer = offer
        let dir = try Self.folder(db, peer)
        try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try Self.clear(db, peer, keeping: offer.token)
        file = dir.appendingPathComponent(offer.token + ".partial")
        let fd = open(file.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Fault.invalidArchive }
        handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        let len = try handle.seekToEnd()
        if len >= UInt64(offer.size) {
            try handle.truncate(atOffset: 0)
            offset = 0
        } else {
            offset = Int(len)
        }
    }
    func append(_ chunk: Segment) throws {
        guard chunk.token == offer.token, chunk.offset == offset,
            chunk.bytes.count == min(Self.block, offer.size - offset), !chunk.bytes.isEmpty
        else { throw Fault.changed }
        try handle.write(contentsOf: chunk.bytes)
        offset += chunk.bytes.count
    }
    func finish() throws -> Batch {
        guard offset == offer.size else { throw Fault.changed }
        try handle.close()
        defer { try? FileManager.default.removeItem(at: file) }
        let bytes = try Data(contentsOf: file, options: .mappedIfSafe)
        guard bytes.count == offer.size, hash(bytes) == offer.token else { throw Fault.invalidArchive }
        let batch = try PropertyListDecoder().decode(Batch.self, from: bytes)
        guard batch.through == offer.through else { throw Fault.format }
        return batch
    }
}
