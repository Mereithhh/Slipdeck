import AppKit
import ApplicationServices
import Carbon
import ImageIO
import Vision

enum Clipboard {
    static func capture(_ board: NSPasteboard, app: String, device: String, excluded: [String]) throws -> Clip {
        let token = board.changeCount
        guard !Privacy.blocked(app, excluded), let items = board.pasteboardItems, !items.isEmpty, items.count <= 1000,
            !items.contains(where: { Privacy.sensitive($0.types.map(\.rawValue)) })
        else { throw Fault.privateItem }
        var parts = [Flavors]()
        var size = 0
        for item in items {
            var part = Flavors()
            for t in item.types where safeTypes.contains(t.rawValue) {
                guard let data = item.data(forType: t) else { continue }
                size += data.count
                guard size <= byteLimit else { throw Fault.oversize }
                part[t.rawValue] = data
            }
            guard part.keys.contains(where: { $0 != "org.nspasteboard.source" }) else { throw Fault.format }
            parts.append(part)
        }
        try Privacy.validate(parts, from: app, excluded: excluded)
        let lines = items.map { item -> String in
            if let plain = item.string(forType: .string) ?? item.string(forType: .URL) { return plain }
            if let data = item.data(forType: .rtf), let rich = NSAttributedString(rtf: data, documentAttributes: nil)
            {
                return rich.string
            }
            return ""
        }
        guard board.changeCount == token else { throw Fault.changed }
        return try Clip.make(parts, app: app, device: device, plain: lines.joined(separator: "\n"))
    }
    static func output(_ clips: [Clip], plain: Bool) throws -> [NSPasteboardItem] {
        guard !clips.isEmpty else { throw Fault.format }
        if plain || (clips.count > 1 && clips.allSatisfy({ [.text, .link, .rich, .code].contains($0.kind) })) {
            let lines = try clips.map { c -> String in
                guard !c.text.isEmpty else { throw Fault.format }
                return c.text
            }
            let item = NSPasteboardItem()
            item.setString(lines.joined(separator: "\n"), forType: .string)
            item.setString("1", forType: .init(privateMarker))
            return [item]
        }
        return try clips.flatMap(\.parts).map { part in
            let item = NSPasteboardItem()
            if let d = part[fileType] {
                guard let url = URL(dataRepresentation: d, relativeTo: nil), url.isFileURL,
                    (url.host ?? "").isEmpty || url.host == "localhost",
                    FileManager.default.fileExists(atPath: url.path)
                else { throw Fault.noTarget }
            }
            for (raw, data) in part where safeTypes.contains(raw) && raw != "org.nspasteboard.source" {
                item.setData(data, forType: .init(raw))
            }
            guard !item.types.isEmpty else { throw Fault.format }
            item.setString("1", forType: .init(privateMarker))
            return item
        }
    }
    @discardableResult static func write(_ clips: [Clip], to pb: NSPasteboard, plain: Bool, expected: Int) throws
        -> Int
    {
        let items = try output(clips, plain: plain)
        guard pb.changeCount == expected else { throw Fault.changed }
        pb.prepareForNewContents(with: .currentHostOnly)
        guard pb.writeObjects(items) else { throw Fault.format }
        return pb.changeCount
    }
    static func thumbnail(_ c: Clip, size: Int) -> CGImage? {
        guard let part = c.parts.first else { return nil }
        for name in [
            "public.png", "public.jpeg", "public.heic", "public.tiff", "com.compuserve.gif", "com.adobe.pdf",
        ] {
            if let data = part[name], let src = CGImageSourceCreateWithData(data as CFData, nil) {
                let options =
                    [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: size,
                    ] as CFDictionary
                if let image = CGImageSourceCreateThumbnailAtIndex(src, 0, options) { return image }
            }
        }
        return nil
    }
    static func ocr(_ c: Clip) throws -> String {
        guard let image = thumbnail(c, size: 2200) else { throw Fault.format }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
}

final class HotKeys {
    var actions = [UInt32: () -> Void]()
    var refs = [UInt32: EventHotKeyRef]()
    var handler: EventHandlerRef?
    init() {
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, ptr in
                guard let ptr else { return OSStatus(eventNotHandledErr) }
                var id = EventHotKeyID()
                guard
                    GetEventParameter(
                        event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                        MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr, id.signature == 0x534c_4950
                else { return OSStatus(eventNotHandledErr) }
                Unmanaged<HotKeys>.fromOpaque(ptr).takeUnretainedValue().actions[id.id]?()
                return noErr
            }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }
    func remove(_ id: UInt32) {
        if let ref = refs.removeValue(forKey: id) { UnregisterEventHotKey(ref) }
        actions[id] = nil
    }
    func register(_ id: UInt32, key: Int, mods: Int, _ action: @escaping () -> Void) -> Bool {
        remove(id)
        var ref: EventHotKeyRef?
        let result = RegisterEventHotKey(
            UInt32(key), UInt32(mods), EventHotKeyID(signature: 0x534c_4950, id: id), GetApplicationEventTarget(), 0,
            &ref)
        if result == noErr {
            refs[id] = ref
            actions[id] = action
        }
        return result == noErr
    }
    deinit {
        for ref in refs.values { UnregisterEventHotKey(ref) }
        if let handler { RemoveEventHandler(handler) }
    }
}

final class Gate {
    private let lock = NSLock()
    private var epoch = 0
    var token: Int { lock.withLock { epoch } }
    func advance() { lock.withLock { epoch += 1 } }
}
struct FocusSnapshot {
    let app: AXUIElement
    let field: AXUIElement
    let window: AXUIElement
    static func attribute(_ app: AXUIElement, _ name: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, name as CFString, &value) == .success,
            let value, CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        return (value as! AXUIElement)
    }
    init?(_ target: NSRunningApplication?) {
        guard AXIsProcessTrusted(), let pid = target?.processIdentifier else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.06)
        guard let field = Self.attribute(app, kAXFocusedUIElementAttribute),
            let window = Self.attribute(app, kAXFocusedWindowAttribute)
        else { return nil }
        self.app = app
        self.field = field
        self.window = window
    }
    func current() -> Bool {
        guard let f = Self.attribute(app, kAXFocusedUIElementAttribute),
            let w = Self.attribute(app, kAXFocusedWindowAttribute)
        else { return false }
        return CFEqual(field, f) && CFEqual(window, w)
    }
}
