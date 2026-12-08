// Byte-level helpers and the parts of CommonMark syntax cmark doesn't report positions for: link destinations
// and titles, link labels, link reference definitions, entities.

@inline(__always) func isSpaceOrTab(_ b: UInt8) -> Bool { b == 0x20 || b == 0x09 }
@inline(__always) func isLineEnd(_ b: UInt8) -> Bool { b == 0x0A || b == 0x0D }
@inline(__always) func isWhitespace(_ b: UInt8) -> Bool { b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D || b == 0x0C || b == 0x0B }
@inline(__always) func isASCIIPunctuation(_ b: UInt8) -> Bool {
    (b >= 0x21 && b <= 0x2F) || (b >= 0x3A && b <= 0x40) || (b >= 0x5B && b <= 0x60) || (b >= 0x7B && b <= 0x7E)
}
@inline(__always) func isDigit(_ b: UInt8) -> Bool { b >= 0x30 && b <= 0x39 }
@inline(__always) func isASCIIAlnum(_ b: UInt8) -> Bool {
    isDigit(b) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
}

enum Syntax {
    /// `[label]` starting at `p` (which must be `[`): returns the index after `]`. CommonMark rules: no unescaped
    /// brackets, at most 999 characters. `allowEmpty` accepts `[]` (a collapsed reference).
    static func linkLabel(_ c: [UInt8], at p: Int, allowEmpty: Bool) -> Int? {
        guard p < c.count, c[p] == UInt8(ascii: "[") else { return nil }
        var i = p + 1
        var nonBlank = false
        while i < c.count {
            let b = c[i]
            if b == UInt8(ascii: "\\"), i + 1 < c.count, isASCIIPunctuation(c[i + 1]) {
                nonBlank = true
                i += 2
                continue
            }
            if b == UInt8(ascii: "[") { return nil }
            if b == UInt8(ascii: "]") {
                if i - p - 1 > 999 { return nil }
                return nonBlank || (allowEmpty && i == p + 1) ? i + 1 : nil
            }
            if !isWhitespace(b) { nonBlank = true }
            i += 1
        }
        return nil
    }

    /// Spaces and tabs, then at most one line end, then spaces and tabs (cmark's `spnl`).
    static func skipSpaceNewline(_ c: [UInt8], _ p: Int) -> Int {
        var i = p
        while i < c.count, isSpaceOrTab(c[i]) { i += 1 }
        if i < c.count, c[i] == 0x0A {
            i += 1
            while i < c.count, isSpaceOrTab(c[i]) { i += 1 }
        }
        return i
    }

    /// A link destination at `p`, as cmark scans it (`manual_scan_link_url`): `<…>`, or a run without whitespace
    /// and with balanced parentheses (empty only when `)` follows). Returns its end.
    static func linkDestination(_ c: [UInt8], at p: Int) -> Int? {
        var i = p
        if i < c.count, c[i] == UInt8(ascii: "<") {
            i += 1
            while i < c.count {
                let b = c[i]
                if b == UInt8(ascii: ">") { i += 1; return i < c.count ? i : nil }
                if b == UInt8(ascii: "\\") { i += 2; continue }
                if b == 0x0A || b == UInt8(ascii: "<") { return nil }
                i += 1
            }
            return nil
        }
        var depth = 0
        while i < c.count {
            let b = c[i]
            if b == UInt8(ascii: "\\"), i + 1 < c.count, isASCIIPunctuation(c[i + 1]) {
                i += 2
            } else if b == UInt8(ascii: "(") {
                depth += 1
                i += 1
                if depth > 32 { return nil }
            } else if b == UInt8(ascii: ")") {
                if depth == 0 { break }
                depth -= 1
                i += 1
            } else if isWhitespace(b) {
                if i == p { return nil }
                break
            } else {
                i += 1
            }
        }
        return i < c.count ? i : nil
    }

    /// A link title at `p`: `"…"`, `'…'` or `(…)`, as cmark's `scan_link_title` matches it.
    static func linkTitle(_ c: [UInt8], at p: Int) -> Int? {
        guard p < c.count else { return nil }
        let open = c[p]
        let close: UInt8
        switch open {
        case UInt8(ascii: "\""), UInt8(ascii: "'"): close = open
        case UInt8(ascii: "("): close = UInt8(ascii: ")")
        default: return nil
        }
        var i = p + 1
        while i < c.count {
            let b = c[i]
            if b == UInt8(ascii: "\\"), i + 1 < c.count, isASCIIPunctuation(c[i + 1]) { i += 2; continue }
            if b == close { return i + 1 }
            if b == 0 || (open == UInt8(ascii: "(") && b == UInt8(ascii: "(")) { return nil }
            i += 1
        }
        return nil
    }

    /// The part of an inline link after `]`: `(destination "title")`, `p` at `(`. Returns the index after `)`.
    static func inlineLinkTail(_ c: [UInt8], at p: Int) -> Int? {
        guard p < c.count, c[p] == UInt8(ascii: "(") else { return nil }
        let destStart = skipWhitespace(c, p + 1)
        guard let destEnd = linkDestination(c, at: destStart) else { return nil }
        let titleStart = skipWhitespace(c, destEnd)
        var titleEnd = titleStart
        if titleStart > destEnd, let end = linkTitle(c, at: titleStart) { titleEnd = end }
        let close = skipWhitespace(c, titleEnd)
        guard close < c.count, c[close] == UInt8(ascii: ")") else { return nil }
        return close + 1
    }

    static func skipWhitespace(_ c: [UInt8], _ p: Int) -> Int {
        var i = p
        while i < c.count, isWhitespace(c[i]) { i += 1 }
        return i
    }

    struct LinkDefinition {
        var end: Int
        var label: Range<Int>
        var markerEnd: Int
        var destination: Range<Int>
        var title: Range<Int>?
    }

    /// A link reference definition starting at `p` (content already stripped of indentation), as cmark's
    /// `cmark_parse_reference_inline` reads it. `end` is after its line end.
    static func linkDefinition(_ c: [UInt8], at p: Int) -> LinkDefinition? {
        guard let labelEnd = linkLabel(c, at: p, allowEmpty: false),
              labelEnd < c.count, c[labelEnd] == UInt8(ascii: ":") else { return nil }
        var markerEnd = labelEnd + 1
        while markerEnd < c.count, isSpaceOrTab(c[markerEnd]) { markerEnd += 1 }
        let destStart = skipSpaceNewline(c, labelEnd + 1)
        guard let destEnd = linkDestination(c, at: destStart) else { return nil }
        let titleStart = skipSpaceNewline(c, destEnd)
        if titleStart > destEnd, let titleEnd = linkTitle(c, at: titleStart), let end = lineEnd(c, titleEnd) {
            return LinkDefinition(end: end, label: p..<labelEnd, markerEnd: markerEnd,
                                  destination: destStart..<destEnd, title: titleStart..<titleEnd)
        }
        guard let end = lineEnd(c, destEnd) else { return nil }
        return LinkDefinition(end: end, label: p..<labelEnd, markerEnd: markerEnd, destination: destStart..<destEnd, title: nil)
    }

    /// Spaces and tabs, then a line end or the end of input: the index after it.
    private static func lineEnd(_ c: [UInt8], _ p: Int) -> Int? {
        var i = p
        while i < c.count, isSpaceOrTab(c[i]) { i += 1 }
        if i == c.count { return i }
        if c[i] == 0x0D { i += 1 }
        if i < c.count, c[i] == 0x0A { return i + 1 }
        return i > p && c[i - 1] == 0x0D ? i : nil
    }

    /// An entity or numeric character reference at `p` (which must be `&`): its length, and the bytes it decodes
    /// to when that is computable (numeric), or the number of code points (named).
    static func entity(_ c: [UInt8], at p: Int) -> (length: Int, decoded: [UInt8]?, codePoints: Int)? {
        guard p + 2 < c.count, c[p] == UInt8(ascii: "&") else { return nil }
        if c[p + 1] == UInt8(ascii: "#") {
            var i = p + 2
            var value: UInt32 = 0
            var digits = 0
            if i < c.count, c[i] | 0x20 == UInt8(ascii: "x") {
                i += 1
                while i < c.count, digits < 6, let d = hexValue(c[i]) { value = value * 16 + d; digits += 1; i += 1 }
            } else {
                while i < c.count, digits < 7, isDigit(c[i]) { value = value * 10 + UInt32(c[i] - 0x30); digits += 1; i += 1 }
            }
            guard digits > 0, i < c.count, c[i] == UInt8(ascii: ";") else { return nil }
            let scalar = (value == 0 ? nil : Unicode.Scalar(value)) ?? "\u{FFFD}"
            return (i + 1 - p, Array(String(Character(scalar)).utf8), 1)
        }
        var i = p + 1
        while i < c.count, i - p <= 32, isASCIIAlnum(c[i]) { i += 1 }
        guard i - p - 1 >= 2, i < c.count, c[i] == UInt8(ascii: ";") else { return nil }
        let name = String(decoding: c[(p + 1)..<i], as: UTF8.self)
        return (i + 1 - p, nil, HTMLEntities.twoCodePoints.contains(name) ? 2 : 1)
    }

    private static func hexValue(_ b: UInt8) -> UInt32? {
        switch b {
        case 0x30...0x39: UInt32(b - 0x30)
        case 0x41...0x46: UInt32(b - 0x41 + 10)
        case 0x61...0x66: UInt32(b - 0x61 + 10)
        default: nil
        }
    }

    /// A link label as cmark compares them: case-folded, inner whitespace collapsed. (Lowercasing stands in for
    /// Unicode case folding; it only decides when an incremental parse falls back to a full one.)
    static func normalizedLabel(_ bytes: ArraySlice<UInt8>) -> String {
        String(decoding: bytes, as: UTF8.self).lowercased()
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// Removes backslash escapes and `<…>` from a destination as written.
    static func unescapedDestination(_ bytes: ArraySlice<UInt8>) -> String {
        var b = Array(bytes)
        if b.first == UInt8(ascii: "<"), b.last == UInt8(ascii: ">") { b = Array(b.dropFirst().dropLast()) }
        var out: [UInt8] = []
        out.reserveCapacity(b.count)
        var i = 0
        while i < b.count {
            if b[i] == UInt8(ascii: "\\"), i + 1 < b.count, isASCIIPunctuation(b[i + 1]) { i += 1 }
            out.append(b[i])
            i += 1
        }
        return String(decoding: out, as: UTF8.self)
    }
}
