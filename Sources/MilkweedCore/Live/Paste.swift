import Foundation

/// Markdown going into a Formatted document, and table cells coming out.
extension MarkdownFormatting {
    /// What to do with pasted Markdown.
    public enum Paste: Sendable, Equatable {
        /// Text for the caret's own line.
        case inline(String)
        /// Headings, lists, tables and other blocks, on lines of their own.
        case blocks(TextChange)
    }

    /// `markdown` put in place of `selection`. Nil when there is nothing but line breaks in it.
    public static func paste(_ markdown: String, over selection: TextSpan, in text: NSString, tree: DocumentTree, newline: String = "\n") -> Paste? {
        let normal = markdown.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{2028}", with: "\n").replacingOccurrences(of: "\u{2029}", with: "\n")
        var lines = normal.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        func blank(_ s: String) -> Bool { s.allSatisfy(\.isWhitespace) }
        while let first = lines.first, blank(first), lines.count > 1 { lines.removeFirst() }
        while let last = lines.last, blank(last), lines.count > 1 { lines.removeLast() }
        guard normal.contains(where: { $0 != "\n" }) else { return nil }
        func join(_ lines: [String], prefix: String) -> String {
            var bare = prefix
            while bare.last?.isWhitespace == true { bare.removeLast() }
            return lines.enumerated().map { i, line in i == 0 ? line : blank(line) ? bare : prefix + line }.joined(separator: newline)
        }

        // Code, math and front matter take the characters as they are.
        let path = tree.path(containing: selection)
        for node in path where node.content.location <= selection.location && selection.end <= node.content.end {
            switch node.kind {
            case .codeBlock, .htmlBlock, .mathBlock, .frontMatter:
                return .inline(join(lines, prefix: continuation(of: parts(ofLineAt: node.range.location, in: text), in: text)))
            case .code where node.content.location < selection.location, .math where node.content.location < selection.location:
                return .inline(lines.joined(separator: " "))
            default: break
            }
        }

        let pasted = DocumentTree(parsing: lines.joined(separator: "\n"))
        let line = parts(ofLineAt: selection.location, in: text)
        var isParagraph = pasted.frontMatter == nil && pasted.blocks.count <= 1
        if isParagraph, let block = pasted.blocks.first {
            if case .paragraph = block.node.kind {} else { isParagraph = false }
        }
        if isParagraph {
            if line.heading != nil { return .inline(lines.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")) }
            return .inline(join(lines, prefix: continuation(of: line, in: text)))
        }
        return .blocks(pasteBlocks(lines, pasted, over: selection, path: path, in: text, tree: tree, newline: newline, join: join))
    }

    private static func pasteBlocks(_ lines: [String], _ pasted: DocumentTree, over selection: TextSpan, path: [MarkdownNode], in text: NSString,
                                    tree: DocumentTree, newline: String, join: ([String], String) -> String) -> TextChange {
        func sub(_ a: Int, _ b: Int) -> String { b > a ? text.substring(with: NSRange(location: a, length: b - a)) : "" }
        func blank(_ l: LineParts) -> Bool { !l.hasContent && !l.hasBlockPrefix }

        var range = selection, kept = ""
        if selection.length > 0 {
            (range, kept) = protectedEdit(range: selection, replacement: "", in: text, tree: tree)
        } else if let run = path.first(where: { $0.kind.isInlineMarkup && $0.range.location < selection.location && selection.location < $0.range.end }) {
            // Not in the middle of a bold word: after it.
            range = TextSpan(location: run.range.end, length: 0)
        }
        let line = parts(ofLineAt: range.location, in: text), last = parts(ofLineAt: range.end, in: text)
        // A selection from before the line's prefix takes the prefix too.
        let takesPrefix = range.length > 0 && range.location < line.contentStart
        let head = range.location > line.contentStart ? sub(line.contentStart, range.location) : ""
        let tail = kept + sub(max(range.end, last.start == line.start ? min(line.contentStart, last.contentsEnd) : range.end), last.contentsEnd)
        let hasHead = !head.allSatisfy(\.isWhitespace), hasTail = !tail.allSatisfy(\.isWhitespace)
        let trimmedTail = String(tail.drop(while: \.isWhitespace))
        let isList = pasted.blocks.allSatisfy { if case .list = $0.node.kind { true } else { false } }

        var start = range.location
        var before = "", after = "", caretSkip = 0
        let prefix: String
        if line.bullet || line.number != nil, isList, !takesPrefix {
            // Items go beside the one the caret is in.
            prefix = sub(line.start, line.innerStart)
            if hasHead {
                before = newline + prefix
            } else {
                start = line.innerStart
            }
            if hasTail { after = newline + prefix + sub(line.innerStart, line.contentStart) + trimmedTail }
        } else {
            prefix = takesPrefix ? "" : continuation(of: line, in: text)
            let bare = String(prefix.reversed().drop(while: \.isWhitespace).reversed())
            let gap = newline + bare + newline + prefix
            if hasHead {
                before = gap
            } else if takesPrefix {
                before = ""
            } else if line.heading != nil {
                start = line.innerStart
            } else {
                start = max(line.contentStart, min(range.location, line.contentStart))
            }
            if !hasHead, !line.bullet, line.number == nil, line.start > 0, !blank(parts(ofLineAt: line.start - 1, in: text)) {
                before = newline + prefix
                // The blank line keeps the prefix that is there already.
                if line.heading != nil || takesPrefix { before = bare + newline + prefix }
            }
            if hasTail {
                after = gap + trimmedTail
                caretSkip = gap.utf16.count
            } else {
                // A blank line before what follows.
                let next = last.end > last.contentsEnd ? parts(ofLineAt: last.end, in: text) : nil
                let follows = next.map { $0.start < text.length && !blank($0) } ?? false
                // After a table or code, the caret goes to a line of its own, where typing doesn't add to it.
                let closed: Bool
                switch pasted.blocks.last?.node.kind {
                case .table, .codeBlock, .thematicBreak, .htmlBlock: closed = true
                default: closed = false
                }
                if closed {
                    if let next, !follows, next.end > next.start, next.end > next.contentsEnd {
                        caretSkip = next.end - last.contentsEnd
                    } else {
                        after = gap + (follows ? newline + bare : "")
                        caretSkip = gap.utf16.count
                    }
                } else if follows {
                    after = newline + bare
                }
            }
        }
        let body = before + join(lines, prefix)
        let replaced = TextSpan(min(start, range.end)..<last.contentsEnd)
        return TextChange(range: replaced, replacement: body + after,
                          selection: TextSpan(location: replaced.location + body.utf16.count + caretSkip, length: 0))
    }

    /// What starts the next line of the block `line` is in: its `>` markers, and an indent the width of a list marker.
    private static func continuation(of line: LineParts, in text: NSString) -> String {
        var prefix = text.substring(with: NSRange(location: line.start, length: line.innerStart - line.start))
        if line.bullet { prefix += "  " } else if let number = line.number { prefix += String(repeating: " ", count: String(number).count + 2) }
        return prefix
    }

    // MARK: Table cells

    /// The cells in `markdown` when it is one table, or lines of text with tabs between. Nil otherwise.
    public static func cells(in markdown: String) -> [[String]]? {
        let source = markdown.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: CharacterSet(charactersIn: "\n"))
        let tree = DocumentTree(parsing: source)
        if tree.frontMatter == nil, tree.blocks.count == 1, case .table = tree.blocks[0].node.kind {
            let text = source as NSString
            var rows: [[String]] = []
            for row in tree.nodes(touching: TextSpan(location: 0, length: text.length))[0].children {
                rows.append(row.children.map { text.substring(with: $0.content.nsRange).trimmingCharacters(in: .whitespaces) })
            }
            return rows
        }
        let lines = source.components(separatedBy: "\n")
        guard lines.allSatisfy({ $0.contains("\t") }), !source.hasPrefix("\t") else { return nil }
        return lines.map { $0.components(separatedBy: "\t").map { cellText($0.trimmingCharacters(in: .whitespaces)) } }
    }

    /// Text for a table cell: a `|` would end the cell and a line break the row, so they become `\|` and a space.
    public static func cellText(_ text: String) -> String {
        var safe = ""
        var previous: Character?
        for c in text {
            if c == "|", previous != "\\" { safe += "\\|" } else if c.isNewline { safe += " " } else { safe.append(c) }
            previous = c
        }
        return safe
    }

    /// A table of `cells`, the first row its header.
    public static func table(of cells: [[String]], newline: String = "\n") -> String {
        let columns = cells.map(\.count).max() ?? 0
        var lines = cells.map { "| " + ($0 + Array(repeating: "", count: columns - $0.count)).joined(separator: " | ") + " |" }
        lines.insert("|" + String(repeating: " --- |", count: columns), at: min(1, lines.count))
        return lines.joined(separator: newline)
    }

    /// `cells` put into a table from `position`, with rows and columns added where they don't fit.
    public static func pasteCells(_ cells: [[String]], at position: TablePosition, in text: NSString, tree: DocumentTree, newline: String = "\n") -> TableEdit? {
        pasteIntoTable(cells, at: position, in: text, tree: tree, newline: newline)
    }

    /// `markdown` as one line for a table cell: its text and inline styles, without headings, lists and other blocks.
    public static func singleLine(_ markdown: String) -> String {
        let tree = DocumentTree(parsing: markdown)
        let text = markdown as NSString
        var parts: [String] = []
        for block in tree.nodes(touching: TextSpan(location: 0, length: text.length)) {
            block.walk { node, _ in
                switch node.kind {
                case .paragraph, .heading, .codeBlock, .tableCell, .mathBlock, .htmlBlock, .linkDefinition:
                    parts.append(text.substring(with: node.content.nsRange))
                default: break
                }
            }
        }
        return parts.joined(separator: " ").replacing(/\\?[ \t]*\r?\n[ \t>]*/, with: " ").trimmingCharacters(in: .whitespaces)
    }

    /// Whether plain text has Markdown in it that text copied from a formatted page would not.
    public static func looksLikeMarkdown(_ string: String) -> Bool {
        let tree = DocumentTree(parsing: string)
        let text = string as NSString
        var found = tree.frontMatter != nil
        for block in tree.nodes(touching: TextSpan(location: 0, length: text.length)) where !found {
            block.walk { node, _ in
                switch node.kind {
                case .heading(_, let setext): if !setext { found = true }
                case .table, .blockQuote, .codeBlock(_, true), .listItem(.some), .strikethrough, .image, .code: found = true
                case .strong: if text.character(at: node.range.location) == 42 { found = true }
                case .link: if text.character(at: node.range.location) == 91 { found = true }
                default: break
                }
            }
        }
        return found
    }

    /// Whether `markdown` is more than plain paragraphs.
    public static func hasFormatting(_ markdown: String) -> Bool {
        var found = false
        for block in DocumentTree(parsing: markdown).nodes(touching: TextSpan(location: 0, length: markdown.utf16.count)) where !found {
            block.walk { node, _ in
                switch node.kind {
                case .paragraph, .text, .softBreak, .hardBreak: break
                default: found = true
                }
            }
        }
        return found
    }
}
