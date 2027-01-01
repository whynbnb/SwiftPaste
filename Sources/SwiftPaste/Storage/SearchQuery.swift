import Foundation

/// Parsed history search query. Supports quoted phrases, `-excluded` terms,
/// field filters (`type:`, `app:`, `after:`, `before:`, `is:favorite`), and
/// regular expressions via `/pattern/flags` or `re:pattern`.
struct SearchQuery: @unchecked Sendable {
    let terms: [String]
    let excludedTerms: [String]
    let regexPattern: String?
    let regexFlags: String
    let regex: NSRegularExpression?
    let type: ClipboardContentType?
    let sourceApp: String?
    let after: Date?
    let before: Date?
    let favoriteOnly: Bool
    /// True when the query contained a regex that failed to compile. Such a
    /// query must match nothing rather than silently falling back to no filter.
    let invalidRegex: Bool

    var hasContentQuery: Bool {
        invalidRegex || regex != nil || !terms.isEmpty || !excludedTerms.isEmpty
    }

    var hasFilters: Bool {
        type != nil || sourceApp != nil || after != nil || before != nil || favoriteOnly
    }

    /// Whether every positive term and regex matches `text`, and no excluded
    /// term does.
    func matches(_ text: String) -> Bool {
        if invalidRegex { return false }
        if let regex {
            let range = NSRange(text.startIndex..., in: text)
            guard regex.firstMatch(in: text, options: [], range: range) != nil else {
                return false
            }
        }
        for term in terms where !text.localizedCaseInsensitiveContains(term) {
            return false
        }
        for term in excludedTerms where text.localizedCaseInsensitiveContains(term) {
            return false
        }
        return true
    }

    /// Range of the first positive match, used to build a result snippet.
    func firstMatchRange(in text: String) -> Range<String.Index>? {
        if invalidRegex { return nil }
        if let regex {
            let ns = text as NSString
            if let match = regex.firstMatch(
                in: text,
                options: [],
                range: NSRange(location: 0, length: ns.length)
            ),
               let range = Range(match.range, in: text) {
                return range
            }
        }
        for term in terms {
            if let range = text.range(
                of: term,
                options: [.caseInsensitive, .diacriticInsensitive]
            ) {
                return range
            }
        }
        if regex == nil, terms.isEmpty {
            return text.startIndex..<text.startIndex
        }
        return nil
    }
}

enum SearchQueryParser {
    static func parse(_ raw: String) -> SearchQuery {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let regexQuery = parseStandaloneRegex(trimmed) {
            return regexQuery
        }

        var terms: [String] = []
        var excluded: [String] = []
        var type: ClipboardContentType?
        var sourceApp: String?
        var after: Date?
        var before: Date?
        var favoriteOnly = false
        var regexPattern: String?
        var regexFlags = ""
        var regexInvalid = false

        for token in tokenize(trimmed) {
            let (text, _, startedQuoted) = token
            guard !text.isEmpty else { continue }
            if !startedQuoted {
                let lower = text.lowercased()
                if lower.hasPrefix("type:") {
                    let value = String(lower.dropFirst(5))
                    if let parsed = parseType(value) {
                        type = parsed
                        continue
                    }
                } else if lower.hasPrefix("app:") || lower.hasPrefix("source:") {
                    let value = String(text.dropFirst(lower.hasPrefix("app:") ? 4 : 7))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !value.isEmpty {
                        sourceApp = value
                        continue
                    }
                } else if lower.hasPrefix("after:") {
                    if let date = parseDate(String(text.dropFirst(6))) {
                        after = date
                        continue
                    }
                } else if lower.hasPrefix("before:") {
                    if let date = parseDate(String(text.dropFirst(7))) {
                        before = date
                        continue
                    }
                } else if lower.hasPrefix("is:") {
                    let value = String(lower.dropFirst(3))
                    if ["favorite", "favourite", "fav", "star", "starred"].contains(value) {
                        favoriteOnly = true
                        continue
                    }
                } else if lower.hasPrefix("re:") {
                    let pattern = String(text.dropFirst(3))
                    if !pattern.isEmpty {
                        regexPattern = pattern
                        regexFlags = ""
                        continue
                    }
                }
            }
            if !startedQuoted, text.hasPrefix("-"), text.count > 1 {
                excluded.append(String(text.dropFirst()))
            } else {
                terms.append(text)
            }
        }

        // A leading `/pattern/flags` token may also arrive through tokenization
        // when combined with field filters.
        if regexPattern == nil, !terms.isEmpty,
           let parsed = parseRegexToken(terms[0]) {
            regexPattern = parsed.pattern
            regexFlags = parsed.flags
            terms.removeFirst()
        }

        let compiled = regexPattern.flatMap {
            try? NSRegularExpression(
                pattern: $0,
                options: regexOptions(from: regexFlags)
            )
        }
        if regexPattern != nil, compiled == nil {
            regexInvalid = true
            regexPattern = nil
        }
        return SearchQuery(
            terms: terms,
            excludedTerms: excluded,
            regexPattern: regexPattern,
            regexFlags: regexFlags,
            regex: compiled,
            type: type,
            sourceApp: sourceApp,
            after: after,
            before: before,
            favoriteOnly: favoriteOnly,
            invalidRegex: regexInvalid
        )
    }

    private static func parseType(_ value: String) -> ClipboardContentType? {
        switch value {
        case "text": return .text
        case "image", "img": return .image
        case "file", "files": return .file
        default: return nil
        }
    }

    private static func parseDate(_ raw: String) -> Date? {
        let parts = raw.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]),
              (1...12).contains(month),
              (1...31).contains(day) else { return nil }
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = 0
        components.minute = 0
        components.second = 0
        guard let date = Calendar.current.date(from: components) else { return nil }
        let check = Calendar.current.dateComponents([.year, .month, .day], from: date)
        guard check.year == year, check.month == month, check.day == day else { return nil }
        return date
    }

    private static func parseStandaloneRegex(
        _ raw: String
    ) -> SearchQuery? {
        guard !raw.isEmpty else { return nil }
        var pattern: String?
        var flags = ""
        if raw.lowercased().hasPrefix("re:") {
            pattern = String(raw.dropFirst(3))
        } else if let parsed = parseRegexToken(raw) {
            pattern = parsed.pattern
            flags = parsed.flags
        }
        guard let pattern, !pattern.isEmpty,
              let compiled = try? NSRegularExpression(
                  pattern: pattern,
                  options: regexOptions(from: flags)
              ) else { return nil }
        return SearchQuery(
            terms: [],
            excludedTerms: [],
            regexPattern: pattern,
            regexFlags: flags,
            regex: compiled,
            type: nil,
            sourceApp: nil,
            after: nil,
            before: nil,
            favoriteOnly: false,
            invalidRegex: false
        )
    }

    /// Parses a whole token like `/foo.*bar/i` or `/line/m`.
    private static func parseRegexToken(_ token: String) -> (pattern: String, flags: String)? {
        guard token.hasPrefix("/"), token.count >= 2 else { return nil }
        guard let closing = token.lastIndex(of: "/"), closing > token.startIndex else {
            return nil
        }
        let pattern = String(token[token.index(after: token.startIndex)..<closing])
        guard !pattern.isEmpty else { return nil }
        let flags = String(token[token.index(after: closing)...])
        guard flags.allSatisfy({ "imsc".contains($0) }) else { return nil }
        return (pattern, flags)
    }

    private static func regexOptions(from flags: String) -> NSRegularExpression.Options {
        var options: NSRegularExpression.Options = [.caseInsensitive]
        if flags.contains("m") { options.insert(.anchorsMatchLines) }
        if flags.contains("s") { options.insert(.dotMatchesLineSeparators) }
        if flags.contains("c") { options.remove(.caseInsensitive) }
        return options
    }

    /// Splits on whitespace while preserving quoted phrases and `-"phrase"`
    /// exclusions. Escaped quotes inside quotes are supported. The final flag
    /// records whether the token began with a quote, so `"-foo"` stays literal
    /// while `-"foo"` excludes `foo`.
    private static func tokenize(_ input: String) -> [(String, Bool, Bool)] {
        var tokens: [(String, Bool, Bool)] = []
        var current = ""
        var inQuote = false
        var quotedToken = false
        var startedQuoted = false
        var escaped = false
        var tokenStarted = false

        for character in input {
            if escaped {
                current.append(character)
                escaped = false
                tokenStarted = true
                continue
            }
            if inQuote, character == "\\" {
                escaped = true
                continue
            }
            if character == "\"" {
                if inQuote {
                    inQuote = false
                    quotedToken = true
                    tokenStarted = true
                } else {
                    if !tokenStarted, current.isEmpty {
                        startedQuoted = true
                    }
                    inQuote = true
                    tokenStarted = true
                }
                continue
            }
            if character.isWhitespace, !inQuote {
                if tokenStarted || !current.isEmpty {
                    tokens.append((current, quotedToken, startedQuoted))
                    current = ""
                    quotedToken = false
                    startedQuoted = false
                    tokenStarted = false
                }
                continue
            }
            current.append(character)
            tokenStarted = true
        }
        if tokenStarted || !current.isEmpty {
            tokens.append((current, quotedToken, startedQuoted))
        }
        return tokens
    }
}
