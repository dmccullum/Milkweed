import Foundation

/// One replacement in the text, and the selection after it. Every formatting command is one of these, so it is
/// one undo step and touches only the characters it must.
public struct TextChange: Sendable, Equatable, CustomStringConvertible {
    /// The range of the old text to replace.
    public var range: TextSpan
    public var replacement: String
    /// The selection afterwards, in the new text.
    public var selection: TextSpan

    public init(range: TextSpan, replacement: String, selection: TextSpan) {
        self.range = range
        self.replacement = replacement
        self.selection = selection
    }

    /// True when only the selection moves.
    public var isSelectionOnly: Bool { range.length == 0 && replacement.isEmpty }

    /// The text after the change.
    public func applied(to text: String) -> String {
        let ns = NSMutableString(string: text)
        ns.replaceCharacters(in: range.nsRange, with: replacement)
        return ns as String
    }

    public var description: String { "replace \(range) with \(replacement.debugDescription), select \(selection)" }
}

/// The Live preset styles (docs/DESIGN.md › Modes): each writes one Markdown line construct.
public enum BlockStyle: String, Sendable, CaseIterable {
    case title, heading, subheading, body, monospaced, bulletedList, numberedList, checklist, blockQuote

    /// The menu title, also the undo action name.
    public var name: String {
        switch self {
        case .title: "Title"
        case .heading: "Heading"
        case .subheading: "Subheading"
        case .body: "Body"
        case .monospaced: "Monospaced"
        case .bulletedList: "Bulleted List"
        case .numberedList: "Numbered List"
        case .checklist: "Checklist"
        case .blockQuote: "Block Quote"
        }
    }

    var headingLevel: Int? {
        switch self {
        case .title: 1
        case .heading: 2
        case .subheading: 3
        default: nil
        }
    }
}

/// The inline styles: each wraps text in one delimiter.
public enum InlineStyle: String, Sendable, CaseIterable {
    case bold, italic, strikethrough, code

    public var name: String {
        switch self {
        case .bold: "Bold"
        case .italic: "Italic"
        case .strikethrough: "Strikethrough"
        case .code: "Code"
        }
    }

    public var delimiter: String {
        switch self {
        case .bold: "**"
        case .italic: "*"
        case .strikethrough: "~~"
        case .code: "`"
        }
    }

    func matches(_ kind: NodeKind) -> Bool {
        switch (self, kind) {
        case (.bold, .strong), (.italic, .emphasis), (.strikethrough, .strikethrough), (.code, .code): true
        default: false
        }
    }
}

/// A link around or at the selection.
public struct LinkInfo: Sendable, Equatable {
    /// The whole link, markers included.
    public var range: TextSpan
    public var text: String
    public var url: String
}

/// A construct that typing just completed, for “⌘Z shows the characters again”.
public struct Conversion: Sendable, Equatable {
    /// The node ranges (inline constructs) or marker ranges (line prefixes) that converted.
    public var spans: [TextSpan]
    /// The style's name, for the undo menu (“Undo Bold”).
    public var name: String
}

/// Formatting commands as pure text transforms on Markdown: presets, inline toggles, links, checkboxes, and the
/// edits Live makes so that deleting or retyping never leaves half a construct behind.
public enum MarkdownFormatting {
    // MARK: Line prefixes

    /// A line's Markdown prefixes, found in the text.
    struct LineParts {
        var start: Int
        var contentsEnd: Int
        var end: Int
        /// After leading indentation.
        var indentEnd: Int
        /// After the `>` markers (and the space after each).
        var quoteEnd: Int
        /// Start of the `>` that `quoteEnd` closes, for removing one level.
        var lastQuoteStart: Int?
        var quoteLevels: Int
        /// After indentation inside the quote; where a list or heading prefix starts.
        var innerStart: Int
        /// Where the line's text starts, after every prefix.
        var contentStart: Int
        /// Where the line's text ends: before an ATX heading's closing `#`s, otherwise `contentsEnd`.
        var textEnd: Int
        var heading: Int?
        var bullet: Bool
        var number: Int?
        var task: Bool?

        var hasBlockPrefix: Bool { heading != nil || bullet || number != nil }
        var isBlank: Bool { contentStart >= contentsEnd && !hasBlockPrefix && quoteLevels == 0 }
        var hasContent: Bool { contentStart < contentsEnd }
    }

    static func parts(ofLineAt location: Int, in text: NSString) -> LineParts {
        var start = 0, end = 0, contentsEnd = 0
        text.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: min(location, text.length), length: 0))
        func c(_ i: Int) -> unichar { i < contentsEnd ? text.character(at: i) : 0 }
        func isSpace(_ i: Int) -> Bool { c(i) == 32 || c(i) == 9 }
        func skipSpaces(_ i: Int) -> Int { var j = i; while isSpace(j) { j += 1 }; return j }

        let indentEnd = skipSpaces(start)
        var p = indentEnd
        var quotes = 0
        var lastQuote: Int?
        while c(p) == 62 {
            lastQuote = p
            quotes += 1
            p += 1
            if isSpace(p) { p += 1 }
        }
        let quoteEnd = p
        let inner = skipSpaces(quoteEnd)
        var parts = LineParts(start: start, contentsEnd: contentsEnd, end: end, indentEnd: indentEnd, quoteEnd: quoteEnd,
                              lastQuoteStart: lastQuote, quoteLevels: quotes, innerStart: inner, contentStart: inner,
                              textEnd: contentsEnd, heading: nil, bullet: false, number: nil, task: nil)
        var h = inner
        while c(h) == 35, h - inner < 7 { h += 1 }
        if h > inner, h - inner <= 6, h == contentsEnd || isSpace(h) {
            parts.heading = h - inner
            parts.contentStart = skipSpaces(h)
            // An optional closing sequence: spaces, `#`s, spaces, at the end, after a space (or alone).
            var e = contentsEnd
            while e > parts.contentStart, isSpace(e - 1) { e -= 1 }
            var hashes = e
            while hashes > parts.contentStart, c(hashes - 1) == 35 { hashes -= 1 }
            if hashes < e, hashes == parts.contentStart || isSpace(hashes - 1) {
                e = hashes
                while e > parts.contentStart, isSpace(e - 1) { e -= 1 }
            }
            parts.textEnd = e
            return parts
        }
        if c(inner) == 45 || c(inner) == 42 || c(inner) == 43, isSpace(inner + 1) {
            parts.bullet = true
            parts.contentStart = skipSpaces(inner + 1)
        } else {
            var d = inner
            var value = 0
            while c(d) >= 48, c(d) <= 57, d - inner < 9 { value = value * 10 + Int(c(d) - 48); d += 1 }
            if d > inner, c(d) == 46 || c(d) == 41, isSpace(d + 1) {
                parts.number = value
                parts.contentStart = skipSpaces(d + 1)
            }
        }
        if parts.bullet || parts.number != nil {
            let b = parts.contentStart
            if c(b) == 91, c(b + 1) == 32 || c(b + 1) == 120 || c(b + 1) == 88, c(b + 2) == 93, b + 3 == contentsEnd || isSpace(b + 3) {
                parts.task = c(b + 1) != 32
                parts.contentStart = skipSpaces(b + 3)
            }
        }
        return parts
    }

    static func newline(near location: Int, in text: NSString) -> String {
        let l = parts(ofLineAt: location, in: text)
        if l.end > l.contentsEnd { return text.substring(with: NSRange(location: l.contentsEnd, length: l.end - l.contentsEnd)) }
        let all = text as String
        if all.contains("\r\n") { return "\r\n" }
        return "\n"
    }

    // MARK: Block styles

    /// Applies a preset to the lines the selection touches, or removes it when every line already has it (the
    /// Notes toggle). Body removes every prefix. Monospaced wraps the lines in a fenced code block, or unwraps one.
    public static func apply(_ style: BlockStyle, selection: TextSpan, in text: NSString, tree: DocumentTree?) -> TextChange? {
        let length = text.length
        let location = min(selection.location, length)
        let selection = TextSpan(location: location, length: max(0, min(selection.length, length - location)))
        var firstStart = parts(ofLineAt: selection.location, in: text).start
        var lastLocation = selection.end
        if selection.length > 0, lastLocation > firstStart, parts(ofLineAt: lastLocation, in: text).start == lastLocation { lastLocation -= 1 }
        var lastEnd = parts(ofLineAt: lastLocation, in: text).contentsEnd

        // Whole code blocks and setext headings join the span; their fence and underline lines are dropped.
        var codeLines = Set<Int>(), dropped = Set<Int>(), setextLevels: [Int: Int] = [:]
        // Where each code line's literal text starts: after the block quote markers that contain the block (and,
        // for indented code, the four columns of indent that make it code).
        var codeStarts: [Int: Int] = [:]
        func codeStart(_ l: LineParts, quotes: Int, indent: Int) -> Int {
            func c(_ i: Int) -> unichar { i < l.contentsEnd ? text.character(at: i) : 0 }
            var p = l.start
            if quotes > 0 {
                var n = 0
                while n < 3, c(p) == 32 { p += 1; n += 1 }
                for _ in 0..<quotes where c(p) == 62 { p += 1; if c(p) == 32 || c(p) == 9 { p += 1 } }
            }
            var column = 0
            while column < indent, c(p) == 32 || c(p) == 9 { column += c(p) == 9 ? 4 - column % 4 : 1; p += 1 }
            return p
        }
        if let tree {
            var changed = true
            while changed {
                changed = false
                tree.forEachNode(touching: TextSpan(firstStart..<lastEnd)) { node in
                    switch node.kind {
                    case .codeBlock(_, let fenced) where fenced:
                        let fences = node.markers.filter { $0.kind == .codeFence }
                        let open = parts(ofLineAt: node.range.location, in: text)
                        if open.start < firstStart { firstStart = open.start; changed = true }
                        let closeLine = parts(ofLineAt: node.range.end, in: text)
                        if closeLine.contentsEnd > lastEnd { lastEnd = closeLine.contentsEnd; changed = true }
                        dropped.insert(open.start)
                        if fences.count > 1 { dropped.insert(closeLine.start) }
                        var p = open.end
                        while p < closeLine.start || (fences.count < 2 && p <= node.range.end && p < length) {
                            let l = parts(ofLineAt: p, in: text)
                            codeLines.insert(l.start)
                            codeStarts[l.start] = codeStart(l, quotes: open.quoteLevels, indent: 0)
                            if l.end <= p { break }
                            p = l.end
                        }
                    case .codeBlock(_, false):
                        let first = parts(ofLineAt: node.range.location, in: text)
                        if first.start < firstStart { firstStart = first.start; changed = true }
                        let lastLine = parts(ofLineAt: max(node.range.location, node.range.end - 1), in: text)
                        if lastLine.contentsEnd > lastEnd { lastEnd = lastLine.contentsEnd; changed = true }
                        var p = first.start
                        while p <= lastLine.start, p < length {
                            let l = parts(ofLineAt: p, in: text)
                            if !codeLines.contains(l.start) {
                                codeLines.insert(l.start)
                                codeStarts[l.start] = codeStart(l, quotes: first.quoteLevels, indent: 4)
                            }
                            if l.end <= p { break }
                            p = l.end
                        }
                    case .heading(let level, true):
                        if let underline = node.markers.first(where: { $0.kind == .setextUnderline }) {
                            let u = parts(ofLineAt: underline.range.location, in: text)
                            dropped.insert(u.start)
                            if u.contentsEnd > lastEnd { lastEnd = u.contentsEnd; changed = true }
                            var p = parts(ofLineAt: node.range.location, in: text).start
                            while p < u.start {
                                let l = parts(ofLineAt: p, in: text)
                                setextLevels[l.start] = level
                                p = l.end
                            }
                        }
                    default: break
                    }
                }
            }
        }

        var lines: [LineParts] = []
        var p = firstStart
        while true {
            let l = parts(ofLineAt: p, in: text)
            lines.append(l)
            if l.end <= p || l.end > lastEnd || l.end >= length { break }
            p = l.end
        }
        let nl = newline(near: firstStart, in: text)
        let kept = lines.filter { !dropped.contains($0.start) }
        let considered = kept.filter { codeLines.contains($0.start) || !$0.isBlank }

        func has(_ l: LineParts) -> Bool {
            let isCode = codeLines.contains(l.start)
            switch style {
            case .title, .heading, .subheading:
                return !isCode && (l.heading ?? setextLevels[l.start]) == style.headingLevel
            case .bulletedList: return !isCode && l.bullet && l.task == nil
            case .numberedList: return !isCode && l.number != nil && l.task == nil
            case .checklist: return !isCode && l.task != nil
            case .blockQuote: return !isCode && l.quoteLevels > 0
            case .monospaced: return isCode
            case .body: return false
            }
        }
        let removing = !considered.isEmpty && considered.allSatisfy(has)

        func sub(_ a: Int, _ b: Int) -> String { b > a ? text.substring(with: NSRange(location: a, length: b - a)) : "" }

        // Each output line, and where its text starts, for mapping the selection.
        struct Out { var text: String; var oldLine: LineParts?; var oldContentStart: Int; var newContentOffset: Int }
        var out: [Out] = []
        var number = 1
        let wrapping = style == .monospaced && !removing
        // One backtick longer than any run inside, so a ``` line in the content can't close the block.
        var fence = "```"
        if wrapping, let first = kept.first, let last = kept.last {
            var run = 0, longest = 0
            for c in sub(first.start, last.end).utf16 { run = c == 96 ? run + 1 : 0; longest = max(longest, run) }
            if longest >= 3 { fence = String(repeating: "`", count: longest + 1) }
        }
        if wrapping, let first = kept.first {
            let quote = codeLines.contains(first.start) ? "" : sub(first.start, first.quoteEnd)
            out.append(Out(text: quote + fence, oldLine: nil, oldContentStart: 0, newContentOffset: 0))
        }
        for l in kept {
            let isCode = codeLines.contains(l.start)
            // Code lines are plain text: no prefixes inside them, only the block quote markers around the block.
            let contentStart = isCode ? codeStarts[l.start] ?? l.start : l.contentStart
            let codeLead = sub(l.start, contentStart)
            let lead = isCode ? (codeLead.contains(">") ? codeLead : "") : sub(l.start, l.innerStart)
            let content = sub(contentStart, isCode ? l.contentsEnd : l.textEnd)
            var prefix = lead
            var blankLine = !isCode && l.isBlank && !considered.isEmpty
            switch style {
            case .body:
                prefix = isCode ? "" : sub(l.start, l.indentEnd)
                blankLine = false
            case .title, .heading, .subheading:
                if !removing {
                    prefix = lead + String(repeating: "#", count: style.headingLevel!) + " "
                }
            case .bulletedList:
                if !removing { prefix = lead + "- " }
            case .numberedList:
                if !removing, !blankLine {
                    prefix = lead + "\(number). "
                    number += 1
                } else if !removing {
                    prefix = lead + "1. "
                }
            case .checklist:
                if !removing { prefix = lead + "- [" + (l.task == true ? "x" : " ") + "] " }
            case .blockQuote:
                let raw = sub(l.start, l.contentsEnd)
                if removing {
                    if l.quoteLevels > 0 {
                        // Remove the first `>` and the space after it.
                        let q = l.indentEnd
                        var cut = q + 1
                        if cut < l.contentsEnd, text.character(at: cut) == 32 || text.character(at: cut) == 9 { cut += 1 }
                        let line = sub(l.start, q) + sub(cut, l.contentsEnd)
                        out.append(Out(text: line, oldLine: l, oldContentStart: l.contentStart,
                                       newContentOffset: max(0, (l.contentStart - l.start) - (cut - q))))
                    } else {
                        out.append(Out(text: raw, oldLine: l, oldContentStart: l.contentStart, newContentOffset: l.contentStart - l.start))
                    }
                } else {
                    let indent = isCode ? "" : sub(l.start, l.indentEnd)
                    let rest = isCode ? raw : sub(l.indentEnd, l.contentsEnd)
                    let marker = rest.isEmpty ? ">" : "> "
                    let line = indent + marker + rest
                    out.append(Out(text: line, oldLine: l, oldContentStart: isCode ? l.start : l.contentStart,
                                   newContentOffset: ((isCode ? l.start : l.contentStart) - l.start) + marker.utf16.count))
                }
                continue
            case .monospaced:
                if wrapping { prefix = codeLines.contains(kept.first!.start) ? "" : sub(l.start, l.quoteEnd) }
                else { prefix = isCode ? lead : "" }
            }
            if blankLine && style != .body {
                let raw = sub(l.start, l.contentsEnd)
                out.append(Out(text: raw, oldLine: l, oldContentStart: l.contentStart, newContentOffset: l.contentStart - l.start))
                continue
            }
            out.append(Out(text: prefix + content, oldLine: l, oldContentStart: contentStart, newContentOffset: prefix.utf16.count))
        }
        if wrapping, let first = kept.first {
            let quote = codeLines.contains(first.start) ? "" : sub(first.start, first.quoteEnd)
            out.append(Out(text: quote + fence, oldLine: nil, oldContentStart: 0, newContentOffset: 0))
        }

        let span = TextSpan(firstStart..<lastEnd)
        let replacement = out.map(\.text).joined(separator: nl)
        let delta = replacement.utf16.count - span.length

        // Line starts in the new text.
        var newStarts: [Int] = []
        var offset = span.location
        for o in out {
            newStarts.append(offset)
            offset += o.text.utf16.count + nl.utf16.count
        }
        func map(_ x: Int) -> Int {
            if x < span.location { return x }
            if x > span.end { return x + delta }
            var best: Int?
            for (i, o) in out.enumerated() {
                guard let l = o.oldLine else { continue }
                if x >= l.start && x <= l.contentsEnd {
                    let newLength = o.text.utf16.count
                    if x <= o.oldContentStart { return newStarts[i] + min(o.newContentOffset, newLength) }
                    return newStarts[i] + min(newLength, o.newContentOffset + (x - o.oldContentStart))
                }
                if l.start > x, best == nil { best = newStarts[i] + min(o.newContentOffset, o.text.utf16.count) }
            }
            return best ?? (span.location + replacement.utf16.count)
        }
        let newSelection = TextSpan(location: map(selection.location), length: 0)
        let end = map(selection.end)
        let mapped = TextSpan(location: min(newSelection.location, end), length: abs(end - newSelection.location))
        if replacement == text.substring(with: span.nsRange) { return nil }
        return TextChange(range: span, replacement: replacement, selection: mapped)
    }

    /// The preset the line at `location` has, for the Aa popover and menu check marks.
    public static func blockStyle(at location: Int, in text: NSString, tree: DocumentTree?) -> BlockStyle {
        if let tree {
            for node in tree.path(containing: TextSpan(location: location, length: 0)) {
                if case .codeBlock = node.kind { return .monospaced }
                if case .heading(let level, true) = node.kind { return level == 1 ? .title : level == 2 ? .heading : level == 3 ? .subheading : .body }
            }
        }
        let l = parts(ofLineAt: location, in: text)
        if let h = l.heading { return h == 1 ? .title : h == 2 ? .heading : h == 3 ? .subheading : .body }
        if l.task != nil { return .checklist }
        if l.bullet { return .bulletedList }
        if l.number != nil { return .numberedList }
        if l.quoteLevels > 0 { return .blockQuote }
        return .body
    }

    // MARK: Inline styles

    /// Bold, italic, strikethrough or code on the selection, Notes-style: off when the selection is already in
    /// that style, on otherwise. With no selection: the word at the caret; between words, a pair of delimiters
    /// with the caret between them (typing fills it); at the inner end of the style, the caret steps outside it
    /// so typing continues plain.
    public static func toggle(_ style: InlineStyle, selection: TextSpan, in text: NSString, tree: DocumentTree) -> TextChange? {
        let path = tree.path(containing: selection)
        if let node = path.last(where: { style.matches($0.kind) }),
           selection.length > 0 || (selection.location >= node.content.location && selection.location <= node.content.end) {
            if selection.length == 0, selection.location == node.content.end, node.content.length > 0 {
                return TextChange(range: TextSpan(location: node.range.end, length: 0), replacement: "",
                                  selection: TextSpan(location: node.range.end, length: 0))
            }
            return unwrap(node, selection: selection, in: text)
        }
        var target = selection
        if target.length == 0 {
            if let word = word(at: selection.location, in: text) {
                target = word
            } else {
                let pair = style.delimiter + style.delimiter
                let caret = selection.location + style.delimiter.utf16.count
                return TextChange(range: selection, replacement: pair, selection: TextSpan(location: caret, length: 0))
            }
        }
        target = trimmed(target, in: text)
        guard target.length > 0 else { return nil }

        // Inner runs of the same style go: wrapping covers them.
        var drop: [TextSpan] = []
        tree.forEachNode(touching: target) { node in
            if style.matches(node.kind), target.contains(node.range) { drop += node.markers.map(\.range) }
        }
        let inner = string(in: target, of: text, skipping: drop)
        var delimiter = style.delimiter
        var pad = ""
        if style == .code {
            var longest = 0, run = 0
            for unit in inner.utf16 { run = unit == 96 ? run + 1 : 0; longest = max(longest, run) }
            delimiter = String(repeating: "`", count: longest + 1)
            if inner.hasPrefix("`") || inner.hasSuffix("`") { pad = " " }
        }
        let replacement = delimiter + pad + inner + pad + delimiter
        let open = (delimiter + pad).utf16.count
        let newSelection = selection.length == 0
            ? TextSpan(location: selection.location + open, length: 0)
            : TextSpan(location: target.location + open, length: inner.utf16.count)
        return TextChange(range: target, replacement: replacement, selection: newSelection)
    }

    /// Removes a construct's markers, keeping its text.
    static func unwrap(_ node: MarkdownNode, selection: TextSpan, in text: NSString) -> TextChange {
        let content = text.substring(with: node.content.nsRange)
        let lead = node.content.location - node.range.location
        func map(_ x: Int) -> Int {
            if x <= node.range.location { return x }
            if x >= node.range.end { return x - (node.range.length - node.content.length) }
            if x <= node.content.location { return node.range.location }
            if x >= node.content.end { return node.range.location + node.content.length }
            return x - lead
        }
        let start = map(selection.location), end = map(selection.end)
        return TextChange(range: node.range, replacement: content, selection: TextSpan(location: start, length: max(0, end - start)))
    }

    /// The word around `location`, if the caret touches letters or digits on either side.
    static func word(at location: Int, in text: NSString) -> TextSpan? {
        func isWord(_ i: Int) -> Bool {
            guard i >= 0, i < text.length else { return false }
            let c = text.character(at: i)
            if c == 95 || c == 39 || c == 0x2019 { return true }
            if UTF16.isLeadSurrogate(c) || UTF16.isTrailSurrogate(c) { return true }
            guard let scalar = Unicode.Scalar(c) else { return false }
            return CharacterSet.alphanumerics.contains(scalar)
        }
        guard isWord(location - 1) || isWord(location) else { return nil }
        var a = location, b = location
        while isWord(a - 1) { a -= 1 }
        while isWord(b) { b += 1 }
        return a < b ? TextSpan(a..<b) : nil
    }

    static func trimmed(_ span: TextSpan, in text: NSString) -> TextSpan {
        var a = span.location, b = span.end
        func space(_ i: Int) -> Bool { let c = text.character(at: i); return c == 32 || c == 9 || c == 10 || c == 13 }
        while a < b, space(a) { a += 1 }
        while b > a, space(b - 1) { b -= 1 }
        return TextSpan(a..<b)
    }

    /// The text of `span`, leaving out `skipping` (marker ranges).
    static func string(in span: TextSpan, of text: NSString, skipping: [TextSpan]) -> String {
        var out = ""
        var p = span.location
        for cut in skipping.sorted(by: { $0.location < $1.location }) {
            let a = max(cut.location, span.location), b = min(cut.end, span.end)
            guard a < b else { continue }
            if a > p { out += text.substring(with: NSRange(location: p, length: a - p)) }
            p = max(p, b)
        }
        if span.end > p { out += text.substring(with: NSRange(location: p, length: span.end - p)) }
        return out
    }

    // MARK: Links

    /// The link (inline, reference or autolink) the selection is in.
    public static func link(at selection: TextSpan, in text: NSString, tree: DocumentTree) -> LinkInfo? {
        for node in tree.path(containing: selection).reversed() {
            switch node.kind {
            case .link(let destination, _), .autolink(let destination):
                return LinkInfo(range: node.range, text: text.substring(with: node.content.nsRange), url: destination)
            default: continue
            }
        }
        return nil
    }

    /// Sets the URL of the link at the selection, or makes the selection (the word at the caret, or the URL itself)
    /// a link.
    public static func setLink(_ url: String, selection: TextSpan, in text: NSString, tree: DocumentTree) -> TextChange? {
        let url = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { return nil }
        let destination = formattedDestination(url)
        for node in tree.path(containing: selection).reversed() {
            switch node.kind {
            case .link:
                guard let close = node.markers.last(where: { $0.kind == .linkClose }) else { continue }
                return TextChange(range: close.range, replacement: "](" + destination + ")", selection: selection)
            case .autolink:
                let content = text.substring(with: node.content.nsRange)
                let replacement = "[" + content + "](" + destination + ")"
                return TextChange(range: node.range, replacement: replacement,
                                  selection: TextSpan(location: node.range.location + 1, length: content.utf16.count))
            default: continue
            }
        }
        var target = selection.length > 0 ? trimmed(selection, in: text) : (word(at: selection.location, in: text) ?? selection)
        if target.length == 0 { target = TextSpan(location: selection.location, length: 0) }
        let label = target.length > 0 ? text.substring(with: target.nsRange) : url
        let replacement = "[" + label + "](" + destination + ")"
        return TextChange(range: target, replacement: replacement,
                          selection: TextSpan(location: target.location + replacement.utf16.count, length: 0))
    }

    /// Removes the link at the selection, keeping its text.
    public static func removeLink(selection: TextSpan, in text: NSString, tree: DocumentTree) -> TextChange? {
        for node in tree.path(containing: selection).reversed() {
            switch node.kind {
            case .link, .autolink: return unwrap(node, selection: selection, in: text)
            default: continue
            }
        }
        return nil
    }

    static func formattedDestination(_ url: String) -> String {
        if url.contains(where: { $0 == " " || $0 == "(" || $0 == ")" || $0 == "<" || $0 == ">" }) {
            return "<" + url.replacingOccurrences(of: "<", with: "%3C").replacingOccurrences(of: ">", with: "%3E") + ">"
        }
        return url
    }

    // MARK: Checkboxes

    /// Toggles `[ ]` ↔ `[x]` of the task item whose first line holds `location`.
    public static func toggleTask(at location: Int, selection: TextSpan, in text: NSString, tree: DocumentTree) -> TextChange? {
        let lineStart = parts(ofLineAt: location, in: text).start
        var box: Marker?
        tree.forEachNode(touching: TextSpan(location: location, length: 0)) { node in
            guard case .listItem(let task) = node.kind, task != nil,
                  parts(ofLineAt: node.range.location, in: text).start == lineStart else { return }
            box = node.markers.first { $0.kind == .taskBox }
        }
        guard let box, box.range.length >= 3 else { return nil }
        let mark = text.character(at: box.range.location + 1)
        return TextChange(range: TextSpan(location: box.range.location + 1, length: 1), replacement: mark == 32 ? "x" : " ",
                          selection: selection)
    }

    // MARK: Live editing

    /// Delete at the start of a line's text: removes the innermost prefix (a checklist's `- [ ] ` as one), as
    /// Notes does, instead of joining the line to the one above.
    public static func removeInnermostPrefix(atLineOf location: Int, in text: NSString) -> TextChange? {
        let l = parts(ofLineAt: location, in: text)
        let cut: TextSpan
        if l.hasBlockPrefix {
            cut = TextSpan(l.innerStart..<l.contentStart)
        } else if let q = l.lastQuoteStart {
            cut = TextSpan(q..<l.quoteEnd)
        } else {
            return nil
        }
        return TextChange(range: cut, replacement: "", selection: TextSpan(location: cut.location, length: 0))
    }

    /// Return in Live: continues a list or quote on the next line (the next number, an empty checkbox), or ends it
    /// when the item is empty. Nil for an ordinary line break (and inside code blocks).
    public static func newline(at location: Int, in text: NSString, tree: DocumentTree?, newline: String) -> TextChange? {
        if let tree, tree.path(containing: TextSpan(location: location, length: 0)).contains(where: {
            if case .codeBlock = $0.kind { return true }
            if case .frontMatter = $0.kind { return true }
            return false
        }) { return nil }
        let l = parts(ofLineAt: location, in: text)
        guard location >= l.contentStart || (!l.hasBlockPrefix && location >= l.quoteEnd) else { return nil }
        func sub(_ a: Int, _ b: Int) -> String { b > a ? text.substring(with: NSRange(location: a, length: b - a)) : "" }
        if l.bullet || l.number != nil {
            if !l.hasContent {
                let cut = TextSpan(l.innerStart..<l.contentsEnd)
                return TextChange(range: cut, replacement: "", selection: TextSpan(location: l.innerStart, length: 0))
            }
            var prefix = sub(l.start, l.innerStart)
            if let n = l.number {
                var d = l.innerStart
                while d < l.contentsEnd, text.character(at: d) >= 48, text.character(at: d) <= 57 { d += 1 }
                prefix += "\(n + 1)" + sub(d, d + 1) + " "
            } else {
                prefix += sub(l.innerStart, l.innerStart + 1) + " "
            }
            if l.task != nil { prefix += "[ ] " }
            let insert = newline + prefix
            return TextChange(range: TextSpan(location: location, length: 0), replacement: insert,
                              selection: TextSpan(location: location + insert.utf16.count, length: 0))
        }
        if l.heading == nil, l.quoteLevels > 0 {
            if !l.hasContent {
                let cut = TextSpan(l.start..<l.contentsEnd)
                return TextChange(range: cut, replacement: "", selection: TextSpan(location: l.start, length: 0))
            }
            let insert = newline + sub(l.start, l.quoteEnd)
            return TextChange(range: TextSpan(location: location, length: 0), replacement: insert,
                              selection: TextSpan(location: location + insert.utf16.count, length: 0))
        }
        return nil
    }

    /// Adjusts an edit Live is about to make so that no construct is left half-marked: deleting all of a
    /// construct's text deletes its markers too; an edit that cuts through a construct keeps the markers it
    /// would have cut (after the new text).
    public static func protectedEdit(range: TextSpan, replacement: String, in text: NSString, tree: DocumentTree) -> (range: TextSpan, replacement: String) {
        var r = range
        if replacement.isEmpty, r.length > 0 {
            var grew = true
            while grew {
                grew = false
                tree.forEachNode(touching: r) { node in
                    guard !grew, node.kind.isInlineMarkup, !node.markers.isEmpty, !r.contains(node.range),
                          node.content.length > 0, r.contains(node.content) else { return }
                    r = TextSpan(min(r.location, node.range.location)..<max(r.end, node.range.end))
                    grew = true
                }
            }
        }
        var kept: [TextSpan] = []
        tree.forEachNode(touching: r) { node in
            guard node.kind.isInlineMarkup, !r.contains(node.range) else { return }
            for marker in node.markers where marker.range.intersects(r) {
                kept.append(marker.range)
            }
        }
        guard !kept.isEmpty else { return (r, replacement) }
        for k in kept { r = TextSpan(min(r.location, k.location)..<max(r.end, k.end)) }
        let keptText = kept.sorted { $0.location < $1.location }.map { text.substring(with: $0.nsRange) }.joined()
        return (r, replacement + keptText)
    }

    /// The Markdown for a Live selection, for the pasteboard: constructs whose text is wholly selected come with
    /// their markers, markers of constructs cut by the selection are left out, and a whole line takes its prefix.
    public static func markdown(for selection: TextSpan, in text: NSString, tree: DocumentTree) -> String {
        guard selection.length > 0 else { return "" }
        var r = selection
        let first = parts(ofLineAt: r.location, in: text)
        if r.location > first.start, r.location <= first.contentStart, r.end >= first.contentsEnd { r = TextSpan(first.start..<r.end) }
        var grew = true
        while grew {
            grew = false
            tree.forEachNode(touching: r) { node in
                guard !grew, !r.contains(node.range), node.content.length > 0, r.contains(node.content) else { return }
                let wraps: Bool
                if node.kind.isInlineMarkup { wraps = !node.markers.isEmpty }
                else if case .codeBlock(_, true) = node.kind { wraps = true }
                else { wraps = false }
                guard wraps else { return }
                r = TextSpan(min(r.location, node.range.location)..<max(r.end, node.range.end))
                grew = true
            }
        }
        var drop: [TextSpan] = []
        tree.forEachNode(touching: r) { node in
            guard node.kind.isInlineMarkup, !r.contains(node.range) else { return }
            drop += node.markers.map(\.range).filter { $0.intersects(r) }
        }
        return string(in: r, of: text, skipping: drop)
    }

    /// The construct that typing just completed at `location` (its closing marker, or a line prefix's space,
    /// ends there), if any.
    public static func conversion(endingAt location: Int, in text: NSString, tree: DocumentTree) -> Conversion? {
        var spans: [TextSpan] = []
        var name: String?
        tree.forEachNode(touching: TextSpan(location: location, length: 0)) { node in
            if node.kind.isInlineMarkup, !node.markers.isEmpty, node.range.end == location, node.content.length > 0 {
                spans.append(node.range)
                if name == nil {
                    switch node.kind {
                    case .strong: name = "Bold"
                    case .emphasis: name = "Italic"
                    case .strikethrough: name = "Strikethrough"
                    case .code: name = "Code"
                    default: name = "Link"
                    }
                }
                return
            }
            for marker in node.markers where marker.range.end == location && marker.range.length > 1 {
                let last = text.character(at: location - 1)
                guard last == 32 || last == 9 else { continue }
                switch marker.kind {
                case .headingPrefix:
                    if case .heading(let level, _) = node.kind {
                        spans.append(marker.range)
                        name = level == 1 ? "Title" : level == 2 ? "Heading" : "Subheading"
                    }
                case .listBullet: spans.append(marker.range); name = "Bulleted List"
                case .listNumber: spans.append(marker.range); name = "Numbered List"
                case .taskBox: spans.append(marker.range); name = "Checklist"
                case .blockQuote: spans.append(marker.range); name = "Block Quote"
                default: break
                }
            }
        }
        guard let name, !spans.isEmpty else { return nil }
        return Conversion(spans: spans, name: name)
    }
}
