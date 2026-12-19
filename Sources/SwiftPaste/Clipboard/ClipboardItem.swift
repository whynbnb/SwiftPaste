import Foundation

enum ClipboardContentType: String, Codable, Hashable, Sendable {
    case text
    case image
    case file
}

/// Metadata only — never holds full body/image bytes in memory after save.
struct ClipboardItem: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let type: ClipboardContentType
    /// When the clip was (re)copied; updated when a duplicate is bumped to the top.
    var createdAt: Date
    /// Short preview for list UI (truncated).
    let preview: String
    /// Disk payload path relative to storage root (text/image data).
    let payloadRelativePath: String?
    /// Original file paths for file-type clips.
    let filePaths: [String]
    /// Fingerprint to avoid duplicate consecutive captures.
    let contentHash: String
    /// Character count for text (not stored in RAM as body).
    let textLength: Int
    /// Number of lines for a text clip, used to pick a distinct icon. Optional
    /// so history written before this field still decodes.
    let lineCount: Int?
    /// Bundle identifier of the app the clip was copied from, when recorded.
    var sourceBundleID: String?
    /// Pixel size hint for images (no bitmap in RAM).
    let imagePixelWidth: Int?
    let imagePixelHeight: Int?

    var isEmpty: Bool {
        switch type {
        case .text: return textLength == 0 && (payloadRelativePath == nil)
        case .image: return payloadRelativePath == nil
        case .file: return filePaths.isEmpty
        }
    }
}

/// Replaces invisible, zero-width formatting characters with a visible mark so
/// clipboard previews don't render blank or oddly spaced (e.g. a clip that is
/// only a zero-width space, or text padded with word joiners).
enum ZeroWidth {
    /// Visible stand-in drawn for each invisible character.
    static let placeholder = "◌"

    /// Returns `text` with every invisible character replaced by `placeholder`.
    /// Returns the original string untouched when there is nothing to replace.
    static func visible(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: isInvisible) else { return text }
        let mark = Array(placeholder.unicodeScalars)
        var out = String.UnicodeScalarView()
        out.reserveCapacity(text.unicodeScalars.count + mark.count)
        for scalar in text.unicodeScalars {
            if isInvisible(scalar) {
                out.append(contentsOf: mark)
            } else {
                out.append(scalar)
            }
        }
        return String(out)
    }

    /// Zero-width / invisible formatting characters with no glyph of their own.
    private static func isInvisible(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x00AD,            // soft hyphen
             0x034F,            // combining grapheme joiner
             0x061C,            // arabic letter mark
             0x115F, 0x1160,    // hangul choseong/jungseong fillers
             0x17B4, 0x17B5,    // khmer inherent vowels
             0x3164,            // hangul filler
             0xFFA0,            // halfwidth hangul filler
             0xFEFF,            // zero-width no-break space / BOM
             0x180B...0x180E,   // mongolian variation selectors + vowel separator
             0x200B...0x200F,   // zero-width space/non-joiner/joiner, LRM/RLM
             0x202A...0x202E,   // bidi embeddings and overrides
             0x2060...0x2064,   // word joiner + invisible operators
             0x2066...0x2069,   // bidi isolates
             0xFE00...0xFE0F:   // variation selectors
            return true
        default:
            return false
        }
    }
}
