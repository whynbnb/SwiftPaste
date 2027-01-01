import Foundation

/// Conservative on-device detection for content that commonly contains
/// credentials or secrets. Used only when the user opts in; nothing is sent
/// anywhere and no matching text is stored or logged.
enum SensitiveContentDetector {
    private static let patterns: [String] = [
        "-----BEGIN [A-Z ]*PRIVATE KEY-----",
        "\\bAKIA[0-9A-Z]{16}\\b",
        "\\b(?:gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})\\b",
        "\\bsk-[A-Za-z0-9_-]{20,}\\b",
        "\\beyJ[A-Za-z0-9_-]{10,}\\.[A-Za-z0-9_-]{10,}\\.[A-Za-z0-9_-]{10,}\\b",
        "(?i)\\b(?:password|passwd|pwd|secret|api[_-]?key|access[_-]?token|auth[_-]?token)\\s*[:=]\\s*[^\\s]{6,}"
    ]

    static func containsSensitiveContent(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        let range = NSRange(text.startIndex..., in: text)
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            if regex.firstMatch(in: text, options: [], range: range) != nil {
                return true
            }
        }
        return containsLuhnCardNumber(text)
    }

    /// Detects a plausible 13–19 digit payment card number using the Luhn
    /// checksum so ordinary long numbers don't get filtered out.
    private static func containsLuhnCardNumber(_ text: String) -> Bool {
        let regex = try? NSRegularExpression(pattern: "\\b(?:\\d[ -]?){12,18}\\d\\b")
        guard let regex else { return false }
        let ns = text as NSString
        let matches = regex.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length))
        for match in matches {
            let digits = ns.substring(with: match.range).filter(\.isNumber)
            guard (13...19).contains(digits.count) else { continue }
            var sum = 0
            var double = false
            for character in digits.reversed() {
                guard let value = character.wholeNumberValue else { continue }
                if double {
                    let doubled = value * 2
                    sum += doubled > 9 ? doubled - 9 : doubled
                } else {
                    sum += value
                }
                double.toggle()
            }
            if sum % 10 == 0 { return true }
        }
        return false
    }
}

/// Applies optional user privacy filters to captured text before it is stored.
enum ContentPrivacyFilter {
    static func matches(text: String, pattern: String) -> Bool {
        guard !pattern.isEmpty,
              let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return false
        }
        let range = NSRange(text.startIndex..., in: text)
        return regex.firstMatch(in: text, options: [], range: range) != nil
    }

    static func validates(pattern: String) -> Bool {
        !pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (try? NSRegularExpression(pattern: pattern)) != nil
    }

    /// Returns true when the clip should not be recorded into history.
    static func shouldIgnore(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        for pattern in AppSettings.ignoredContentPatterns
        where matches(text: text, pattern: pattern) {
            return true
        }
        if AppSettings.ignoreSensitiveContent,
           SensitiveContentDetector.containsSensitiveContent(text) {
            return true
        }
        return false
    }
}
