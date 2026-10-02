import Foundation

enum ClipboardContentType: String, Codable, Sendable {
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
    let sourceBundleID: String?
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
