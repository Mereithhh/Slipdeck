import CryptoKit
import Foundation
import Network
import Security

struct Peer: Codable {
    var id = UUID().uuidString
    var name: String
    var host: String  // empty means listen
    var port: UInt16
}
enum Keys {
    static func generate() -> Data { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }
    static func query(_ id: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "cv.wang.slipdeck.link",
            kSecAttrAccount as String: id,
        ]
    }
    static func save(_ id: String, _ data: Data) throws {
        var q = query(id)
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard data.count == 32, SecItemAdd(q as CFDictionary, nil) == errSecSuccess else { throw Fault.pairing }
    }
    static func load(_ id: String) throws -> Data {
        var q = query(id)
        q[kSecReturnData as String] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data, d.count == 32
        else { throw Fault.pairing }
        return d
    }
    static func remove(_ id: String) throws {
        let status = SecItemDelete(query(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Fault.pairing }
    }
}
// Both directions request the next page only after committing the previous page.
private struct Wire: Codable {
    var version = 2
    var from: String
    var cursor: Int64?
    var page: Batch?
    var offer: Offer?
    var pull: Pull?
    var chunk: Segment?
    var ping: Bool?
    var acceptsCards: Bool?
    var card: String?
    var received: String?
}
final class Link {
    let store: Store, peer: Peer, q: DispatchQueue
    private let key: Data
    private var listener: NWListener?
    private var connection: NWConnection?
    private var stopped = false
    private var remote: String?
    private var requested: Int64?
    private var ticket = 0
    private var heartbeat: DispatchSourceTimer?
    private var lastTraffic = DispatchTime.now()
    private var lastProgress = DispatchTime.now()
    private var percent = -1
    private var inFlight: Int64?
    private var download: Inbox?
    private var upload: Outbound?
    private(set) var pagesSent = 0
    private(set) var segmentsSent = 0
    private(set) var resumedFrom = 0
    var frameDelay: TimeInterval = 0
    var heartbeatPeriod: TimeInterval = 20
    var progress: ((Int) -> Void)?
    private var supportsCards = false
    var onCard: ((String) -> Void)?
    var onReceipt: ((String) -> Void)?
    private var pendingCard: (id: String, rev: Int64, expires: DispatchTime)?

    // Only reference an existing synced card. Never transfer a second copy of its payload.
    func offerCard(_ id: String) -> Bool {
        guard supportsCards, remote != nil, connection != nil,
            let rev = try? store.sql.scalar("SELECT rev FROM clips WHERE id=? AND removed=0 AND kind!='board'", [id]),
            rev > 0
        else { return false }
        pendingCard = (id, rev, .now() + 30)
        notify()
        return true
    }
    private func resetTransfers() {
        pendingCard = nil
        supportsCards = false
        download = nil
        upload = nil
        inFlight = nil
        requested = nil
        remote = nil
    }
    var onChange: () -> Void = {}
    var status: (String) -> Void = { _ in }
    init(_ store: Store, _ peer: Peer, _ key: Data, _ q: DispatchQueue) {
        self.store = store
        self.peer = peer
        self.key = key
        self.q = q
    }
    private func parameters() -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        let psk = key.withUnsafeBytes { DispatchData(bytes: $0) }
        let label = Data("Slipdeck-1".utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(options, psk as __DispatchData, label as __DispatchData)
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_append_tls_ciphersuite(options, tls_ciphersuite_t(rawValue: 0x00A8)!)
        let p = NWParameters(tls: tls, tcp: tcp)
        p.allowLocalEndpointReuse = true
        return p
    }
    func start() {
        guard !stopped, connection == nil, listener == nil, key.count == 32,
            let port = NWEndpoint.Port(rawValue: peer.port)
        else { return }
        if !peer.host.isEmpty {
            status("正在连接")
            attach(NWConnection(host: NWEndpoint.Host(peer.host), port: port, using: parameters()))
            return
        }
        do {
            let l = try NWListener(using: parameters(), on: port)
            listener = l
            l.stateUpdateHandler = { [weak self, weak l] state in
                guard let self, let l, self.listener === l else { return }
                switch state {
                case .ready: self.status("等待另一台 Mac")
                case .failed:
                    self.listener = nil
                    l.cancel()
                    self.retry()
                default: break
                }
            }
            l.newConnectionHandler = { [weak self] c in
                guard let self, !self.stopped, self.connection == nil else {
                    c.cancel()
                    return
                }
                self.attach(c)
            }
            l.start(queue: q)
        } catch { retry() }
    }
    func stop(discard: Bool = false) {
        resetTransfers()
        if discard { try? Inbox.clear(store.url, peer.id) }
        stopped = true
        ticket += 1
        listener?.cancel()
        listener = nil
        connection?.cancel()
        connection = nil
        heartbeat?.cancel()
        heartbeat = nil
        status("已暂停")
    }
    private func retry() {
        guard !stopped else { return }
        status("离线 · 自动重试")
        ticket += 1
        let n = ticket
        q.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.ticket == n else { return }
            self.start()
        }
    }
    private func drop(_ c: NWConnection) {
        guard c === connection else { return }
        connection = nil
        c.cancel()
        heartbeat?.cancel()
        heartbeat = nil
        resetTransfers()
        if listener == nil { retry() } else { status("等待重新连接") }
    }
    private func attach(_ c: NWConnection) {
        connection = c
        c.stateUpdateHandler = { [weak self, weak c] state in
            guard let self, let c, self.connection === c else { return }
            switch state {
            case .ready:
                guard let tls = c.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata,
                    sec_protocol_metadata_get_negotiated_tls_ciphersuite(tls.securityProtocolMetadata).rawValue
                        == 0x00A8
                else {
                    self.drop(c)
                    return
                }
                self.lastTraffic = .now()
                self.send(Wire(from: self.store.id, acceptsCards: self.onCard != nil))
                self.receive(c)
                let timer = DispatchSource.makeTimerSource(queue: self.q)
                self.heartbeat = timer
                timer.schedule(deadline: .now() + self.heartbeatPeriod, repeating: self.heartbeatPeriod)
                timer.setEventHandler { [weak self, weak c] in
                    guard let self, let c, c === self.connection else { return }
                    let now = DispatchTime.now().uptimeNanoseconds
                    let waiting = self.download != nil || self.inFlight != nil
                    if now - self.lastTraffic.uptimeNanoseconds > 90_000_000_000
                        || (waiting && now - self.lastProgress.uptimeNanoseconds > 120_000_000_000)
                    {
                        self.drop(c)
                    } else {
                        self.send(Wire(from: self.store.id, ping: true))
                    }
                }
                timer.resume()
            case .failed, .cancelled: self.drop(c)
            default: break
            }
        }
        c.start(queue: q)
        q.asyncAfter(deadline: .now() + 12) { [weak self, weak c] in
            guard let self, let c, self.remote == nil else { return }
            self.drop(c)
        }
    }
    private static let bound = 2 * 1024 * 1024
    private func send(_ msg: Wire) {
        guard let c = connection else { return }
        do {
            let payload = try PropertyListEncoder().encode(msg)
            guard payload.count <= Self.bound else { throw Fault.oversize }
            var length = UInt32(payload.count).bigEndian
            var packet = withUnsafeBytes(of: &length) { Data($0) }
            packet.append(payload)
            c.send(
                content: packet,
                completion: .contentProcessed { [weak self, weak c] error in
                    if error != nil, let c { self?.drop(c) }
                })
        } catch { drop(c) }
    }
    private func receive(_ c: NWConnection, _ size: Int? = nil) {
        let n = size ?? 4
        c.receive(minimumIncompleteLength: n, maximumLength: n) { [weak self, weak c] data, _, done, error in
            guard let self, let c, c === self.connection else { return }
            guard error == nil, let data, data.count == n else {
                self.drop(c)
                return
            }
            if size == nil {
                let count = data.reduce(0) { $0 * 256 + Int($1) }
                guard count > 0, count <= Self.bound else {
                    self.drop(c)
                    return
                }
                self.receive(c, count)
                return
            }
            do {
                try autoreleasepool { try self.handle(PropertyListDecoder().decode(Wire.self, from: data)) }
                if done { self.drop(c) } else { self.receive(c) }
            } catch { self.drop(c) }
        }
    }
    private func acknowledge(_ sender: String) throws {
        send(Wire(from: store.id, cursor: try store.cursor(sender)))
    }
    private func apply(_ page: Batch, from sender: String) throws {
        guard page.sender == sender, !page.clips.isEmpty, page.clips.count <= 80 else { throw Fault.pairing }
        if try store.merge(page) > 0 { onChange() }
        try acknowledge(sender)
    }
    private func handle(_ msg: Wire) throws {
        guard msg.version == 2, msg.from != store.id, UUID(uuidString: msg.from) != nil,
            remote == nil || remote == msg.from
        else { throw Fault.pairing }
        lastTraffic = .now()
        if remote == nil {
            remote = msg.from
            supportsCards = msg.acceptsCards == true
            status("已连接")
            try acknowledge(msg.from)
            return
        }
        if msg.ping == true { return }
        if let id = msg.card {
            guard id.utf8.count <= 256, let onCard,
                let clip = try store.get(id, full: false), !clip.isBoard, !clip.removed
            else { return }
            onCard(id)
            send(Wire(from: store.id, received: id))
            return
        }
        if let id = msg.received {
            guard id.utf8.count <= 256 else { return }
            onReceipt?(id)
            return
        }
        lastProgress = .now()
        if let after = msg.cursor {
            guard after >= 0 else { throw Fault.format }
            if let sent = inFlight {
                guard after >= sent else { return }
                inFlight = nil
                upload = nil
            }
            requested = after
            notify()
        } else if let page = msg.page {
            guard download == nil else { throw Fault.format }
            try Inbox.clear(store.url, peer.id)
            try apply(page, from: msg.from)
        } else if let offer = msg.offer {
            guard download == nil, offer.through > (try store.cursor(msg.from)) else { throw Fault.changed }
            let inbox = try Inbox(offer, db: store.url, peer: peer.id)
            download = inbox
            resumedFrom = inbox.offset
            percent = -1
            status(inbox.offset > 0 ? "正在续传" : "接收中")
            send(Wire(from: store.id, pull: inbox.request))
        } else if let request = msg.pull {
            guard let chunk = try upload?.take(request), let c = connection else { throw Fault.changed }
            let dispatch = { [weak self, weak c] in
                guard let self, let c, self.connection === c, self.upload?.offer.token == request.token else {
                    return
                }
                self.segmentsSent += 1
                self.send(Wire(from: self.store.id, chunk: chunk))
            }
            if frameDelay > 0 {
                q.asyncAfter(deadline: .now() + frameDelay, execute: DispatchWorkItem(block: dispatch))
            } else {
                dispatch()
            }
        } else if let chunk = msg.chunk {
            guard let inbox = download else { throw Fault.changed }
            try inbox.append(chunk)
            let newPercent = 100 * inbox.offset / inbox.offer.size
            if newPercent != percent {
                percent = newPercent
                status("接收中 \(percent)%")
            }
            progress?(inbox.offset)
            guard download === inbox else { return }
            if inbox.offset < inbox.offer.size {
                send(Wire(from: store.id, pull: inbox.request))
            } else {
                let page = try inbox.finish()
                download = nil
                try apply(page, from: msg.from)
                status(inFlight == nil ? "已同步" : "同步中")
            }
        } else {
            throw Fault.format
        }
    }
    func notify() {
        guard let after = requested, let c = connection, inFlight == nil else { return }
        do {
            if let card = pendingCard, after >= card.rev {
                pendingCard = nil
                if card.expires > .now() { send(Wire(from: store.id, card: card.id)) }
            }
            let batch = try store.batch(after: after)
            guard !batch.clips.isEmpty else {
                if download == nil { status("已同步") }
                return
            }
            requested = nil
            inFlight = batch.through
            lastProgress = .now()
            pagesSent += 1
            status("同步中")
            let encoded = try PropertyListEncoder().encode(batch)
            if encoded.count <= Inbox.block {
                send(Wire(from: store.id, page: batch))
            } else {
                let source = try Outbound(encoded, through: batch.through)
                upload = source
                send(Wire(from: store.id, offer: source.offer))
            }
        } catch { drop(c) }
    }
}
