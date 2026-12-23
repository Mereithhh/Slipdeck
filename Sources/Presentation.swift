import ImageIO
import SwiftUI

enum Appearance {
    static func width(_ space: CGFloat, _ density: Int) -> CGFloat {
        let ideal: CGFloat = density == 0 ? 184 : density == 2 ? 316 : 242
        let count = max(1, ((space + 12) / (ideal + 12)).rounded())
        return max(120, ((space + 12) / count) - 12)
    }
    static func color(_ raw: String) -> Color? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("#"), [4, 5, 7, 9].contains(text.count), text.dropFirst().allSatisfy(\.isHexDigit) else {
            return nil
        }
        let hex =
            text.count < 6
            ? text.dropFirst().map { String(repeating: String($0), count: 2) }.joined() : String(text.dropFirst())
        guard let value = UInt64(hex.count == 6 ? hex + "ff" : hex, radix: 16) else { return nil }
        return Color(
            red: Double(value >> 24) / 255, green: Double((value >> 16) & 255) / 255,
            blue: Double((value >> 8) & 255) / 255, opacity: Double(value & 255) / 255)
    }
    static func pretty(_ text: String) -> String? {
        guard text.utf8.count <= 1_048_576, let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)),
            let data = try? JSONSerialization.data(
                withJSONObject: obj, options: [.prettyPrinted, .withoutEscapingSlashes])
        else { return nil }
        return String(data: data, encoding: .utf8)
    }
    static func language(_ text: String) -> String? {
        let t = String(text.prefix(500)).trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("{") || t.hasPrefix("[") && t.contains("\"") { return "JSON" }
        if t.hasPrefix("func ") || t.contains("import SwiftUI") || t.contains("import Foundation") { return "Swift" }
        if t.hasPrefix("def ") || t.contains("import os") || t.contains("print(") || t.contains("python") {
            return "Python"
        }
        if t.hasPrefix("const ") || t.contains("=>") || t.hasPrefix("function ") { return "JavaScript" }
        if t.uppercased().hasPrefix("SELECT ") { return "SQL" }
        if t.hasPrefix("<") && t.contains("</") { return "HTML" }
        if ["#!/", "git ", "sudo ", "npm ", "brew ", "kubectl ", "docker ", "curl ", "ssh ", "cd ", "$ "].contains(
            where: t.hasPrefix)
        {
            return "Shell"
        }
        return nil
    }
    static let syntax = try! NSRegularExpression(
        pattern:
            #""(?:[^"\\\n]|\\.)*"|'[^'\n]*'|//[^\n]*|#[^\n]*|\b(?:import|func|def|let|const|var|if|else|for|in|while|return|struct|class|true|false|null|nil|function|SELECT|FROM|WHERE|async|await|try|throw|git|docker|sudo|kubectl|brew|npm|curl|[0-9]+)\b"#
    )
    static func styled(_ text: String, query: String, code: Bool) -> AttributedString {
        var a = AttributedString(text)
        if code && text.utf8.count <= 16000 {
            let hits = syntax.matches(in: text, range: NSRange(text.startIndex..., in: text))
            for match in hits.prefix(300) {
                guard let r = Range(match.range, in: text), let range = Range(r, in: a) else { continue }
                let first = text[r.lowerBound]
                a[range].foregroundColor =
                    first == "\"" || first == "'"
                    ? Color(nsColor: .systemTeal)
                    : first == "/" || first == "#"
                        ? Color.secondary : first.isNumber ? Color.orange : Color(nsColor: .systemPurple)
            }
        }
        if !query.isEmpty && text.utf8.count <= 32000 {
            var start = text.startIndex
            var count = 0
            while start < text.endIndex && count < 40,
                let r = text.range(of: query, options: [.caseInsensitive], range: start..<text.endIndex), !r.isEmpty
            {
                if let range = Range(r, in: a) {
                    a[range].backgroundColor = Color.yellow.opacity(0.55)
                    a[range].foregroundColor = Color.black
                }
                start = r.upperBound
                count += 1
            }
            if count == 0 && query.count <= 48 {
                var ranges = [Range<String.Index>]()
                for letter in query {
                    guard
                        let r = text.range(
                            of: String(letter), options: .caseInsensitive, range: start..<text.endIndex)
                    else { return a }
                    ranges.append(r)
                    start = r.upperBound
                }
                for r in ranges {
                    if let range = Range(r, in: a) { a[range].backgroundColor = Color.orange.opacity(0.42) }
                }
            }
        }
        return a
    }
    static var colors = [String: Color]()
    static func accent(_ app: String, _ icon: NSImage?, _ fallback: Color) -> Color {
        if let color = colors[app] { return color }
        guard let icon, let cg = icon.cgImage(forProposedRect: nil, context: nil, hints: nil),
            let ctx = CGContext(
                data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
            let ptr = ctx.data?.assumingMemoryBound(to: UInt8.self)
        else { return fallback }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 16, height: 16))
        var best: CGFloat = 0
        var hue: CGFloat = 0
        for i in stride(from: 0, to: 1024, by: 4) where ptr[i + 3] > 200 {
            let color = NSColor(
                calibratedRed: CGFloat(ptr[i]) / 255, green: CGFloat(ptr[i + 1]) / 255,
                blue: CGFloat(ptr[i + 2]) / 255, alpha: 1)
            let score = color.saturationComponent * color.brightnessComponent
            if score > best {
                best = score
                hue = color.hueComponent
            }
        }
        let value = best > 0.25 ? Color(hue: hue, saturation: 0.76, brightness: 0.88) : fallback
        colors[app] = value
        return value
    }
    static func size(_ clip: Clip) -> String {
        guard let part = clip.parts.first else { return "" }
        for type in [
            "public.png", "public.jpeg", "public.tiff", "public.heic", "com.compuserve.gif", "com.adobe.pdf",
        ] {
            if let data = part[type], let src = CGImageSourceCreateWithData(data as CFData, nil),
                let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int
            {
                return "\(w) × \(h) · \(type.split(separator:".").last!.uppercased())"
            }
        }
        return ""
    }
}
