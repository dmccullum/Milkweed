import Foundation

/// What the next character typed at `caret` belongs to, when the text alone doesn't say. It holds for that caret
/// position only: moving the caret drops it.
public struct TypingState: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// A style turned on with nothing selected: the delimiters to wrap the next text in, outermost first.
        case start([String])
        /// Spaces typed at the end of a styled run. Markdown can't close a run after a space, so they sit outside
        /// its closing markers until more text takes them in.
        case resume(spaces: Int, closers: Int)
        /// The rest of a closing delimiter being typed at the end of a run that already has one: not inserted.
        case swallow(unichar, Int)
    }

    public var caret: Int
    public var kind: Kind

    public init(caret: Int, kind: Kind) {
        self.caret = caret
        self.kind = kind
    }
}

/// Typing in Formatted mode, where Markdown syntax never shows: a typed `**` takes effect with the first letter
/// after it (its closing `**` goes in by itself), and typing the closing `**` steps out of the run.
extension MarkdownFormatting {
    /// The edit Formatted mode makes for `string` typed at `caret`, and the state after it. Nil for an ordinary
    /// insertion.
    public static func typing(_ string: String, at caret: Int, state: TypingState?, in text: NSString, tree: DocumentTree,
                              newline: String = "\n") -> (change: TextChange, state: TypingState?)? {
        guard !string.isEmpty, string.rangeOfCharacter(from: .newlines) == nil, caret <= text.length else { return nil }
        let length = string.utf16.count
        let blank = string.allSatisfy { $0 == " " || $0 == "\t" }
        func insert(_ s: String, at p: Int, selecting: Int) -> TextChange {
            TextChange(range: TextSpan(location: p, length: 0), replacement: s, selection: TextSpan(location: selecting, length: 0))
        }
        func move(to p: Int) -> TextChange { insert("", at: caret, selecting: p) }

        if let state, state.caret == caret {
            switch state.kind {
            case .start(let delimiters):
                if blank { return (insert(string, at: caret, selecting: caret + length), TypingState(caret: caret + length, kind: state.kind)) }
                let open = delimiters.joined(), close = delimiters.reversed().joined()
                return (insert(open + string + close, at: caret, selecting: caret + open.utf16.count + length), nil)
            case .resume(let spaces, let closers):
                let close = TextSpan(location: caret - spaces - closers, length: closers)
                if blank {
                    return (insert(string, at: caret, selecting: caret + length),
                            TypingState(caret: caret + length, kind: .resume(spaces: spaces + length, closers: closers)))
                }
                let mark = text.character(at: close.location)
                if string.utf16.elementsEqual([mark]) {
                    var run = 0
                    while run < closers, text.character(at: close.location + run) == mark { run += 1 }
                    return (move(to: caret), run > 1 ? TypingState(caret: caret, kind: .swallow(mark, run - 1)) : nil)
                }
                let moved = text.substring(with: NSRange(location: close.end, length: spaces)) + string
                return (TextChange(range: TextSpan(close.location..<caret), replacement: moved + text.substring(with: close.nsRange),
                                   selection: TextSpan(location: close.location + moved.utf16.count, length: 0)), nil)
            case .swallow(let mark, let left):
                if string.utf16.elementsEqual([mark]) {
                    return (move(to: caret), left > 1 ? TypingState(caret: caret, kind: .swallow(mark, left - 1)) : nil)
                }
            }
        }

        guard string.count == 1 else { return nil }
        let path = tree.path(containing: TextSpan(location: caret, length: 0))

        // At the end of a styled run, inside its closing markers.
        var end = caret
        var inner: MarkdownNode?
        for node in path.reversed() where node.kind.isStyledRun && node.content.end == end && node.range.end > end {
            inner = inner ?? node
            end = node.range.end
        }
        if let inner {
            let mark = text.character(at: caret)
            if string.utf16.elementsEqual([mark]) {
                let left = inner.range.end - caret - 1
                return (move(to: inner.range.end), left > 0 ? TypingState(caret: inner.range.end, kind: .swallow(mark, left)) : nil)
            }
            if blank, inner.kind != .code {
                return (insert(string, at: end, selecting: end + length),
                        TypingState(caret: end + length, kind: .resume(spaces: length, closers: end - caret)))
            }
            return nil
        }

        let line = parts(ofLineAt: caret, in: text)
        func sub(_ a: Int, _ b: Int) -> String { b > a ? text.substring(with: NSRange(location: a, length: b - a)) : "" }
        let block = path.first { if case .codeBlock = $0.kind { true } else { false } }

        if string == "`", caret == line.contentsEnd {
            if let block {
                // The third backtick of a closing fence typed on the block's last line: leave the block.
                let fences = block.markers.filter { $0.kind == .codeFence }
                if fences.count > 1, let close = fences.last, sub(line.start, caret).trimmingCharacters(in: .whitespaces) == "``",
                   parts(ofLineAt: close.range.location, in: text).start == line.end, line.start > 0 {
                    let from = line.start - (line.start > 1 && text.character(at: line.start - 2) == 13 ? 2 : 1)
                    let rest = sub(caret, close.range.end)
                    let after = parts(ofLineAt: close.range.location, in: text)
                    let last = after.end == after.contentsEnd
                    let replacement = rest + (last ? newline : "")
                    let target = from + rest.utf16.count + (last ? newline.utf16.count : after.end - close.range.end)
                    return (TextChange(range: TextSpan(from..<close.range.end), replacement: replacement,
                                       selection: TextSpan(location: target, length: 0)), nil)
                }
            } else if sub(line.contentStart, caret) == "``" {
                // The third backtick of an opening fence: the whole block, with the caret in it.
                let prefix = line.hasBlockPrefix
                    ? sub(line.start, line.quoteEnd) + String(repeating: " ", count: line.contentStart - line.quoteEnd)
                    : sub(line.start, line.contentStart)
                let head = "```" + newline + prefix
                return (TextChange(range: TextSpan(line.contentStart..<caret), replacement: head + newline + prefix + "```",
                                   selection: TextSpan(location: line.contentStart + head.utf16.count, length: 0)), nil)
            }
        }
        if path.contains(where: { $0.kind.isLiteral }) { return nil }

        // `---` under a paragraph would make it a heading; a rule is what it looks like.
        if string == "-", caret == line.contentsEnd, line.start > 0, sub(line.start, caret) == "--",
           parts(ofLineAt: line.start - 1, in: text).hasContent {
            let replacement = newline + "---"
            return (TextChange(range: TextSpan(line.start..<caret), replacement: replacement,
                               selection: TextSpan(location: line.start + replacement.utf16.count, length: 0)), nil)
        }

        // The first letter after an opening delimiter: close it, so the style shows at once.
        guard !blank, let first = string.unicodeScalars.first, !CharacterSet(charactersIn: "*_~`.,;:!?)]}|/\\=<>-+").contains(first),
              caret > line.start else { return nil }
        let mark = text.character(at: caret - 1)
        var from = caret - 1
        while from > line.start, text.character(at: from - 1) == mark { from -= 1 }
        let allowed: ClosedRange<Int>
        switch mark {
        case 42, 95: allowed = 1...3
        case 126: allowed = 2...2
        case 96: allowed = 1...1
        default: return nil
        }
        guard allowed.contains(caret - from) else { return nil }
        func opens(_ i: Int) -> Bool {
            guard i >= line.start, let c = Unicode.Scalar(text.character(at: i)) else { return i < line.start }
            return CharacterSet.whitespaces.contains(c) || CharacterSet(charactersIn: "([{\"'“‘—–|").contains(c)
        }
        func closes(_ i: Int) -> Bool {
            guard i < line.contentsEnd else { return true }
            guard let c = Unicode.Scalar(text.character(at: i)) else { return false }
            return CharacterSet.whitespaces.contains(c) || CharacterSet(charactersIn: ".,;:!?)]}\"'”’—–|").contains(c)
        }
        guard opens(from - 1), closes(caret) else { return nil }
        return (insert(string + sub(from, caret), at: caret, selecting: caret + length), nil)
    }

    /// Where Return breaks styled text at `location`, and the markers that close the runs it splits and open them
    /// again on the next line.
    static func lineBreak(at location: Int, in text: NSString, tree: DocumentTree) -> (location: Int, close: String, open: String) {
        let nodes = tree.path(containing: TextSpan(location: location, length: 0)).filter { $0.kind.isStyledRun }
        var p = location
        for node in nodes.reversed() where node.content.end == p { p = node.range.end }
        if p == location { for node in nodes.reversed() where node.content.location == p { p = node.range.location } }
        let split = nodes.filter { $0.range.location < p && p < $0.range.end && !$0.markers.isEmpty }
        func markers(_ list: [Marker]) -> String { list.map { text.substring(with: $0.range.nsRange) }.joined() }
        return (p, markers(split.reversed().map { $0.markers.last! }), markers(split.map { $0.markers.first! }))
    }
}

extension NodeKind {
    /// Bold, italic, strikethrough and code: one delimiter on each side.
    var isStyledRun: Bool {
        switch self {
        case .emphasis, .strong, .strikethrough, .code: true
        default: false
        }
    }

    /// Text in which Markdown means nothing.
    var isLiteral: Bool {
        switch self {
        case .codeBlock, .code, .frontMatter, .math, .mathBlock, .htmlBlock, .inlineHTML: true
        default: false
        }
    }
}
