import AppKit
import SwiftUI

/// Detects short color literals in clipboard text: `#rgb[a]`, `#rrggbb[aa]`,
/// `0x...`, bare 6/8-digit hex, `rgb()/rgba()`, `hsl()/hsla()`.
enum ColorMatcher {
    static func color(from raw: String, maxChars: Int = 48) -> NSColor? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= maxChars else { return nil }
        return parseHex(text) ?? parseFunctional(text)
    }

    // MARK: - Hex

    private static func parseHex(_ text: String) -> NSColor? {
        var hex = text
        var hadPrefix = false
        if hex.hasPrefix("#") {
            hex.removeFirst()
            hadPrefix = true
        } else if hex.count > 2, hex.lowercased().hasPrefix("0x") {
            hex.removeFirst(2)
            hadPrefix = true
        }
        guard !hex.isEmpty, hex.allSatisfy(\.isHexDigit) else { return nil }
        let n = hex.count
        // Bare 3/4-digit hex is too ambiguous (e.g. "abc"); require a prefix.
        guard [3, 4, 6, 8].contains(n), hadPrefix || n == 6 || n == 8 else { return nil }

        var comps: [CGFloat] = []
        if n == 3 || n == 4 {
            for ch in hex {
                guard let v = Int(String(ch), radix: 16) else { return nil }
                comps.append(CGFloat(v) / 15)
            }
        } else {
            var index = hex.startIndex
            while index < hex.endIndex {
                let next = hex.index(index, offsetBy: 2)
                guard let v = Int(hex[index..<next], radix: 16) else { return nil }
                comps.append(CGFloat(v) / 255)
                index = next
            }
        }
        let alpha = comps.count == 4 ? comps[3] : 1
        return NSColor(srgbRed: comps[0], green: comps[1], blue: comps[2], alpha: alpha)
    }

    // MARK: - Functional

    private static func parseFunctional(_ text: String) -> NSColor? {
        let lower = text.lowercased()
        func arguments(_ name: String) -> [String]? {
            guard lower.hasPrefix(name + "("), lower.hasSuffix(")") else { return nil }
            let inner = text.dropFirst(name.count + 1).dropLast()
            let parts = inner
                .split(whereSeparator: { $0 == "," || $0 == " " || $0 == "/" || $0 == "\t" })
                .map(String.init)
                .filter { !$0.isEmpty }
            return parts
        }
        if let parts = arguments("rgba") { return rgb(parts) }
        if let parts = arguments("rgb") { return rgb(parts) }
        if let parts = arguments("hsla") { return hsl(parts) }
        if let parts = arguments("hsl") { return hsl(parts) }
        return nil
    }

    private static func rgb(_ parts: [String]) -> NSColor? {
        guard parts.count == 3 || parts.count == 4 else { return nil }
        guard let r = channel(parts[0]), let g = channel(parts[1]), let b = channel(parts[2]) else { return nil }
        guard let a = parts.count == 4 ? alpha(parts[3]) : 1 else { return nil }
        return NSColor(srgbRed: clamp(r), green: clamp(g), blue: clamp(b), alpha: a)
    }

    private static func hsl(_ parts: [String]) -> NSColor? {
        guard parts.count == 3 || parts.count == 4 else { return nil }
        guard let hue = finiteDouble(parts[0]),
              let sat = percent(parts[1]),
              let light = percent(parts[2]) else { return nil }
        guard let a = parts.count == 4 ? alpha(parts[3]) : 1 else { return nil }
        let (r, g, b) = hslToRGB(hue: hue, saturation: sat, lightness: light)
        return NSColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    /// Parses a finite number; `Double("nan")` and `Double("inf")` succeed in
    /// Swift but must never reach color construction.
    private static func finiteDouble<S: StringProtocol>(_ part: S) -> Double? {
        guard let value = Double(part), value.isFinite else { return nil }
        return value
    }

    private static func channel(_ part: String) -> CGFloat? {
        if part.hasSuffix("%") {
            return finiteDouble(part.dropLast()).map { clamp(CGFloat($0) / 100) }
        }
        return finiteDouble(part).map { clamp(CGFloat($0) / 255) }
    }

    private static func alpha(_ part: String) -> CGFloat? {
        if part.hasSuffix("%") {
            return finiteDouble(part.dropLast()).map { clamp(CGFloat($0) / 100) }
        }
        return finiteDouble(part).map { clamp(CGFloat($0)) }
    }

    private static func percent(_ part: String) -> CGFloat? {
        guard part.hasSuffix("%"), let value = finiteDouble(part.dropLast()) else { return nil }
        return clamp(CGFloat(value) / 100)
    }

    private static func hslToRGB(hue: Double, saturation: CGFloat, lightness: CGFloat) -> (CGFloat, CGFloat, CGFloat) {
        let h = ((hue.truncatingRemainder(dividingBy: 360)) + 360).truncatingRemainder(dividingBy: 360) / 60
        let c = (1 - abs(2 * lightness - 1)) * saturation
        let x = c * (1 - abs(h.truncatingRemainder(dividingBy: 2) - 1))
        let m = lightness - c / 2
        let rgb: (CGFloat, CGFloat, CGFloat)
        switch h {
        case 0..<1: rgb = (c, x, 0)
        case 1..<2: rgb = (x, c, 0)
        case 2..<3: rgb = (0, c, x)
        case 3..<4: rgb = (0, x, c)
        case 4..<5: rgb = (x, 0, c)
        default: rgb = (c, 0, x)
        }
        return (rgb.0 + m, rgb.1 + m, rgb.2 + m)
    }

    private static func clamp(_ value: CGFloat) -> CGFloat {
        min(max(value, 0), 1)
    }
}

/// Rounded color swatch with a subtle border so light/dark both read well.
struct ColorSwatch: View {
    let color: NSColor
    var size: CGFloat = 32

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(Color(nsColor: color))
            .frame(width: size, height: size)
            .overlay(
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.5)
            )
    }
}
