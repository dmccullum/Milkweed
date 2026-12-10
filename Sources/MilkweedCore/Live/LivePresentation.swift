import Foundation

/// What Live mode shows for a stretch of the text: which marker characters to hide, which runs get which style,
/// and how each line is laid out (heading, code, quote and list depth, the bullet or checkbox to draw).
///
/// It never changes the text. The editor turns it into text-storage attributes; hidden markers stay in the
/// storage (and the file) and are only drawn at zero width.
///
/// It depends on the text alone, never on the caret or the selection, so nothing changes as the caret moves and no
/// Markdown syntax shows at any point. Rules (docs/DESIGN.md › Modes):
/// - Inline constructs (`**b**`, `*i*`, `~~s~~`, `` `c` ``, `[t](u)`, `![alt](src)`, `[^1]`, `$x$`, `<b>`) hide their
///   markers. Unclosed ones are plain text, which is what the parse says they are.
/// - Line prefixes (`# `, `- `, `1. `, `> `, `- [ ] `) hide. One with nothing after it yet (`#`, `-`) is plain text
///   until its space is typed.
/// - A setext underline hides once it is three characters long (typing `-` under a paragraph is usually a list).
/// - Code, Mermaid, math and front matter draw as code blocks with their fence lines hidden; HTML shows its text.
/// - A GFM table hides its pipes, the spaces beside them and its delimiter row; each row is a line whose cells the
///   editor lines up in columns (`LiveTable`).
public struct LivePresentation: Sendable, Equatable {
    /// Which side of a hidden run the caret prefers, and how the run is stepped over.
    public enum Edge: Int, Sendable {
        /// An opening inline marker (`**` before the text): the caret rests before it.
        case leading = 1
        /// A closing inline marker or a hidden line end (`**` after the text, `\n```` before a closing fence).
        case trailing = 2
        /// A line prefix (`# `, `- [ ] `, `> `, an opening fence line): the caret rests after it.
        case prefix = 3
    }

    public enum Style: Sendable, Hashable {
        case hidden(Edge)
        case strong
        case emphasis
        case strikethrough
        case code
        /// The text of a code block.
        case codeBlock
        case link(url: String)
        /// An image's alt text (or file name), a link definition: text that stands for something else.
        case quiet
        /// A footnote's number, raised.
        case footnote
        /// Inline math, as code without its fill.
        case math
    }

    public struct Run: Sendable, Hashable {
        public var range: TextSpan
        public var style: Style
    }

    public enum ListMarker: Sendable, Hashable {
        case bullet
        case number(Int)
        case task(checked: Bool)
    }

    public enum LineKind: Sendable, Hashable {
        case body
        case heading(level: Int)
        /// A hidden fence line (opening or closing), drawn as the code block's top or bottom padding.
        case fence(opening: Bool)
        /// A line of a code block; `top` / `bottom` when no hidden fence line rounds that end.
        case code(top: Bool, bottom: Bool)
        /// A thematic break, drawn as a rule.
        case rule
        /// A hidden setext underline or table delimiter row.
        case collapsed
        /// A row of a table; `Line.table` says which.
        case tableRow(header: Bool)
    }

    /// A table as Live lays it out: every row's cells and the hidden runs (pipes and the spaces beside them)
    /// between them. The editor measures the cells, sets column widths for the whole table and spaces the cells
    /// with kerning on the last character of the hidden run before each one.
    public struct Table: Sendable, Hashable {
        public struct Cell: Sendable, Hashable {
            /// The cell's text, without the spaces around it.
            public var content: TextSpan
            /// The hidden run after the cell (`|` and spaces), if any.
            public var after: TextSpan?
        }

        public struct Row: Sendable, Hashable {
            public var line: TextSpan
            public var header: Bool
            /// The hidden run before the first cell (indent, leading `|` and spaces), if any.
            public var leading: TextSpan?
            public var cells: [Cell]
        }

        public var range: TextSpan
        public var alignments: [TableAlignment]
        public var rows: [Row]
        public var columns: Int { max(alignments.count, rows.map(\.cells.count).max() ?? 0) }
    }

    /// A table row's table and its index in `rows`.
    public struct TableRowRef: Sendable, Hashable {
        public var table: Table
        public var row: Int
    }

    public struct Line: Sendable, Hashable {
        /// The line, line break included.
        public var range: TextSpan
        public var kind: LineKind
        public var quoteDepth: Int
        public var listDepth: Int
        /// The bullet, number or checkbox to draw before the line (first line of a list item only).
        public var marker: ListMarker?
        /// The first line of a code block's text, which carries the block's Copy button: the block's contents.
        public var copySpan: TextSpan?
        /// For a `.tableRow` line: the table and which row this is.
        public var table: TableRowRef?
    }

    public var runs: [Run]
    public var lines: [Line]

    /// The presentation of the lines that `range` touches.
    public init(tree: DocumentTree, text: NSString, range: TextSpan) {
        var builder = LiveBuilder(text: text)
        for node in tree.nodes(touching: range) { builder.block(node, LiveBuilder.Context()) }
        runs = builder.runs
        lines = builder.lines(in: range)
    }
}

private struct LiveBuilder {
    typealias Style = LivePresentation.Style

    struct Context {
        var quote = 0
        var list = 0
    }

    struct LineInfo {
        var kind: LivePresentation.LineKind?
        var quote = 0
        var list = 0
        var marker: LivePresentation.ListMarker?
        var copySpan: TextSpan?
        var table: LivePresentation.TableRowRef?
    }

    let text: NSString
    let length: Int
    var runs: [LivePresentation.Run] = []
    var info: [Int: LineInfo] = [:]

    init(text: NSString) {
        self.text = text
        length = text.length
    }

    // MARK: Text

    func char(_ i: Int) -> unichar { i >= 0 && i < length ? text.character(at: i) : 0 }
    static func isBreak(_ c: unichar) -> Bool { c == 10 || c == 13 }

    /// Start, end of contents (before the line break) and end (after it) of the line holding `location`.
    func line(at location: Int) -> (start: Int, contentsEnd: Int, end: Int) {
        var start = 0, end = 0, contentsEnd = 0
        text.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: min(max(0, location), length), length: 0))
        return (start, contentsEnd, end)
    }

    /// Where the line break ending the line before `lineStart` begins.
    func breakStart(before lineStart: Int) -> Int {
        lineStart >= 2 && char(lineStart - 2) == 13 && char(lineStart - 1) == 10 ? lineStart - 2 : max(0, lineStart - 1)
    }

    /// Calls `body` with the start of every line `span` touches.
    func forEachLine(_ span: TextSpan, _ body: (Int) -> Void) {
        var p = line(at: span.location).start
        while true {
            let l = line(at: p)
            body(l.start)
            if l.end <= p || l.end > span.end || l.end >= length { break }
            p = l.end
        }
    }

    /// A line prefix is one once it ends in whitespace or has text after it: a lone `#` or `-` is still being typed.
    func converts(_ marker: Marker) -> Bool {
        let r = marker.range
        guard r.length > 0 else { return false }
        let last = char(r.end - 1)
        if last == 32 || last == 9 { return true }
        return r.end < length && !Self.isBreak(char(r.end))
    }

    func isBlank(_ c: unichar) -> Bool { c == 32 || c == 9 || Self.isBreak(c) }

    mutating func add(_ range: TextSpan, _ style: Style) {
        if range.length > 0 { runs.append(LivePresentation.Run(range: range, style: style)) }
    }

    mutating func setLines(_ span: TextSpan, _ ctx: Context, kind: LivePresentation.LineKind?) {
        forEachLine(span) { start in
            var entry = info[start] ?? LineInfo()
            entry.quote = ctx.quote
            entry.list = ctx.list
            if let kind { entry.kind = kind }
            info[start] = entry
        }
    }

    // MARK: Blocks

    mutating func block(_ node: MarkdownNode, _ ctx: Context) {
        switch node.kind {
        case .table(let alignments):
            table(node, alignments: alignments, ctx)
        case .frontMatter, .mathBlock:
            fencedBlock(node, fences: node.markers, copies: false, ctx)
        case .htmlBlock:
            html(node, ctx)
        case .linkDefinition:
            setLines(node.range, ctx, kind: .body)
            add(node.range, .quiet)
            if let marker = node.markers.first { bracketed(marker.range, opening: 1, style: nil) }
        case .footnoteDefinition:
            setLines(node.range, ctx, kind: .body)
            if let marker = node.markers.first { bracketed(marker.range, opening: 2, style: .footnote) }
            for child in node.children { block(child, ctx) }
        case .paragraph:
            setLines(node.range, ctx, kind: .body)
            inlines(node.children)
            emptyItem(line(at: node.range.end).start, after: node.range.location, ctx)
        case .heading(let level, let setext):
            heading(node, level: level, setext: setext, ctx)
        case .blockQuote:
            var inner = ctx
            inner.quote += 1
            setLines(node.range, inner, kind: nil)
            for marker in node.markers where marker.kind == .blockQuote {
                add(marker.range, .hidden(.prefix))
            }
            for child in node.children { block(child, inner) }
        case .list(let ordered, let start, _):
            for (index, item) in node.children.enumerated() {
                listItem(item, ordered: ordered, number: start + index, alone: node.children.count == 1, ctx)
            }
        case .listItem:
            listItem(node, ordered: false, number: 1, alone: true, ctx)
        case .codeBlock(_, let fenced):
            if fenced {
                fencedBlock(node, fences: node.markers.filter { $0.kind == .codeFence }, copies: true, ctx)
            } else {
                openBlock(node, ctx)
            }
        case .thematicBreak:
            for marker in node.markers { add(marker.range, .hidden(.prefix)) }
            setLines(node.range, ctx, kind: .rule)
        default:
            setLines(node.range, ctx, kind: .body)
            inline(node)
        }
    }

    /// Hides the brackets of `[label]:` or `[^label]:` at the start of a definition, keeping the label and the
    /// space after it.
    mutating func bracketed(_ range: TextSpan, opening: Int, style: Style?) {
        var close = range.location
        while close < range.end, char(close) != 93 { close += 1 }
        add(TextSpan(location: range.location, length: opening), .hidden(.leading))
        let label = TextSpan(min(close, range.location + opening)..<close)
        if let style { add(label, style) }
        add(TextSpan(close..<min(range.end, close + (style == nil ? 1 : 2))), .hidden(.trailing))
    }

    /// `- `, `* ` or `1. ` with no text yet on the last line of a paragraph: Markdown doesn't make it a list item
    /// until it has text, but it already looks like one.
    @discardableResult
    mutating func emptyItem(_ start: Int, after paragraph: Int, _ ctx: Context) -> Bool {
        guard start > paragraph else { return false }
        let l = line(at: start)
        var p = start
        while p < l.contentsEnd, char(p) == 32 || char(p) == 9 || char(p) == 62 { p += 1 }
        let first = p
        var marker: LivePresentation.ListMarker?
        if [45, 42, 43].contains(char(p)) {
            p += 1
            marker = .bullet
        } else {
            var value = 0
            while p < l.contentsEnd, p - first < 9, char(p) >= 48, char(p) <= 57 { value = value * 10 + Int(char(p) - 48); p += 1 }
            if p > first, char(p) == 46 || char(p) == 41 { p += 1; marker = .number(value) }
        }
        guard let marker, p < l.contentsEnd else { return false }
        for i in p..<l.contentsEnd where char(i) != 32 && char(i) != 9 { return false }
        add(TextSpan(start..<l.contentsEnd), .hidden(.prefix))
        var inner = ctx
        inner.list += 1
        setLines(TextSpan(location: start, length: 0), inner, kind: .body)
        info[start, default: LineInfo()].marker = marker
        return true
    }

    mutating func heading(_ node: MarkdownNode, level: Int, setext: Bool, _ ctx: Context) {
        if setext {
            if let underline = node.markers.first(where: { $0.kind == .setextUnderline }) {
                let underlineLine = line(at: underline.range.location)
                let titleEnd = breakStart(before: underlineLine.start)
                let mark = char(underline.range.location)
                var count = 0
                for i in underline.range.location..<underline.range.end where char(i) == mark { count += 1 }
                if count >= 3 {
                    setLines(TextSpan(location: node.range.location, length: max(0, titleEnd - node.range.location)), ctx, kind: .heading(level: level))
                    add(TextSpan(titleEnd..<max(titleEnd, underlineLine.contentsEnd)), .hidden(.trailing))
                    setLines(TextSpan(location: underlineLine.start, length: 0), ctx, kind: .collapsed)
                } else {
                    setLines(node.range, ctx, kind: .body)
                    emptyItem(underlineLine.start, after: node.range.location, ctx)
                }
            }
        } else if let prefix = node.markers.first(where: { $0.kind == .headingPrefix }), converts(prefix) {
            add(prefix.range, .hidden(.prefix))
            for marker in node.markers where marker.kind == .headingSuffix { add(marker.range, .hidden(.trailing)) }
            setLines(node.range, ctx, kind: .heading(level: level))
        } else {
            setLines(node.range, ctx, kind: .body)
        }
        inlines(node.children)
    }

    mutating func listItem(_ item: MarkdownNode, ordered: Bool, number: Int, alone: Bool, _ ctx: Context) {
        guard case .listItem(let task) = item.kind else { return block(item, ctx) }
        let bullet = item.markers.first { $0.kind == .listBullet || $0.kind == .listNumber }
        let box = item.markers.first { $0.kind == .taskBox }
        var inner = ctx
        if let bullet, converts(bullet) || !alone {
            inner.list += 1
            add(bullet.range, .hidden(.prefix))
            var marker: LivePresentation.ListMarker = ordered ? .number(number) : .bullet
            if let box, let task {
                add(box.range, .hidden(.prefix))
                marker = .task(checked: task == .checked)
            }
            setLines(item.range, inner, kind: nil)
            let first = line(at: item.range.location).start
            info[first, default: LineInfo()].marker = marker
            // Later lines of the item start with its indent, which the list's own indent replaces: hide it.
            if ctx.quote == 0 {
                var column = bullet.range.end - first + 1
                if let child = item.children.first, line(at: child.range.location).start == first { column = child.range.location - first }
                forEachLine(item.range) { start in
                    guard start != first else { return }
                    var end = start
                    while end < start + column, end < length, char(end) == 32 || char(end) == 9 { end += 1 }
                    if end > start { add(TextSpan(start..<end), .hidden(.prefix)) }
                }
            }
        } else {
            setLines(item.range, inner, kind: nil)
        }
        for child in item.children { block(child, inner) }
    }

    /// A code block with no fence lines to hide: indented code, or `$$x$$` on one line. Its markers hide in place.
    mutating func openBlock(_ node: MarkdownNode, _ ctx: Context) {
        var starts: [Int] = []
        forEachLine(node.range) { starts.append($0) }
        for (i, start) in starts.enumerated() {
            setLines(TextSpan(location: start, length: 0), ctx, kind: .code(top: i == 0, bottom: i == starts.count - 1))
        }
        if let first = starts.first, node.markers.isEmpty { info[first, default: LineInfo()].copySpan = node.content }
        add(node.range, .codeBlock)
        for marker in node.markers { add(marker.range, .hidden(marker.range.end <= node.content.location ? .leading : .trailing)) }
    }

    /// A block between two fence lines (code, math, front matter): the fence lines hide.
    mutating func fencedBlock(_ node: MarkdownNode, fences: [Marker], copies: Bool, _ ctx: Context) {
        guard let open = fences.first else { return openBlock(node, ctx) }
        // `$$x$$` with text on the fences' own lines.
        if case .mathBlock = node.kind {
            func shared(_ marker: Marker) -> Bool {
                let l = line(at: marker.range.location)
                return text.substring(with: NSRange(location: l.start, length: l.contentsEnd - l.start)).contains { !" \t>$".contains($0) }
            }
            if fences.contains(where: shared) { return openBlock(node, ctx) }
        }
        let openLine = line(at: open.range.location)
        add(TextSpan(open.range.location..<openLine.end), .hidden(.prefix))
        setLines(TextSpan(location: openLine.start, length: 0), ctx, kind: .fence(opening: true))

        let close = fences.count > 1 ? fences.last : nil
        var contentEnd = node.range.end
        if let close {
            let closeLine = line(at: close.range.location)
            let lineBreak = breakStart(before: closeLine.start)
            add(TextSpan(lineBreak..<close.range.end), .hidden(.trailing))
            setLines(TextSpan(location: closeLine.start, length: 0), ctx, kind: .fence(opening: false))
            contentEnd = lineBreak
        }
        let contentStart = openLine.end
        if contentStart < contentEnd || (close != nil && contentStart == contentEnd) || (close == nil && contentStart < length) {
            var starts: [Int] = []
            forEachLine(TextSpan(contentStart..<max(contentStart, contentEnd))) { start in
                if start >= contentStart, start <= contentEnd { starts.append(start) }
            }
            for (i, start) in starts.enumerated() {
                setLines(TextSpan(location: start, length: 0), ctx, kind: .code(top: false, bottom: close == nil && i == starts.count - 1))
            }
            if let first = starts.first { info[first, default: LineInfo()].copySpan = copies ? node.content : nil }
            // Inside a list item each line starts with the item's indent, which isn't part of the code: hide it.
            let indent = open.range.location - openLine.start
            if indent > 0, ctx.quote == 0 {
                for start in starts {
                    var end = start
                    while end < start + indent, end < length, char(end) == 32 || char(end) == 9 { end += 1 }
                    add(TextSpan(start..<end), .hidden(.prefix))
                }
            }
        }
        add(node.content, .codeBlock)
    }

    mutating func table(_ node: MarkdownNode, alignments: [TableAlignment], _ ctx: Context) {
        // A table draws as a grid, and its cells are edited in place (`TableCellSession`).
        var table = LivePresentation.Table(range: node.range, alignments: alignments, rows: [])
        for row in node.children {
            guard case .tableRow(let header) = row.kind else { continue }
            let l = line(at: row.range.location)
            var cells: [LivePresentation.Table.Cell] = []
            var cursor = l.start
            var leading: TextSpan?
            for cell in row.children {
                let content = cell.content
                if content.location > cursor {
                    let gap = TextSpan(cursor..<content.location)
                    if cells.isEmpty { leading = gap } else { cells[cells.count - 1].after = gap }
                }
                cells.append(LivePresentation.Table.Cell(content: content, after: nil))
                cursor = max(cursor, content.end)
            }
            if l.contentsEnd > cursor {
                let gap = TextSpan(cursor..<l.contentsEnd)
                if cells.isEmpty { leading = gap } else { cells[cells.count - 1].after = gap }
            }
            table.rows.append(LivePresentation.Table.Row(line: TextSpan(l.start..<l.contentsEnd), header: header,
                                                          leading: leading, cells: cells))
        }
        for (index, row) in table.rows.enumerated() {
            setLines(TextSpan(location: row.line.location, length: 0), ctx, kind: .tableRow(header: row.header))
            info[row.line.location, default: LineInfo()].table = LivePresentation.TableRowRef(table: table, row: index)
            if let leading = row.leading { add(leading, .hidden(.prefix)) }
            for cell in row.cells { if let after = cell.after { add(after, .hidden(.trailing)) } }
        }
        for row in node.children { for cell in row.children { inlines(cell.children) } }
        // The delimiter row: hidden with the line break before it, the line itself collapsed.
        if let delimiter = node.markers.first(where: { $0.kind == .tableDelimiterRow }) {
            let l = line(at: delimiter.range.location)
            add(TextSpan(breakStart(before: l.start)..<l.contentsEnd), .hidden(.trailing))
            setLines(TextSpan(location: l.start, length: 0), ctx, kind: .collapsed)
        }
    }

    // MARK: Inlines

    mutating func inlines(_ nodes: [MarkdownNode]) {
        for node in nodes { inline(node) }
    }

    mutating func inline(_ node: MarkdownNode) {
        switch node.kind {
        case .text:
            for marker in node.markers where marker.kind == .escape { add(marker.range, .hidden(.leading)) }
        case .hardBreak:
            for marker in node.markers { add(marker.range, .hidden(.trailing)) }
        case .emphasis, .strong, .strikethrough, .code, .link, .autolink:
            let style: Style
            switch node.kind {
            case .emphasis: style = .emphasis
            case .strong: style = .strong
            case .strikethrough: style = .strikethrough
            case .code: style = .code
            case .link(let destination, _), .autolink(let destination): style = .link(url: destination)
            default: style = .quiet
            }
            add(node.content, style)
            hideMarkers(of: node)
            inlines(node.children)
        case .image(let source, _):
            add(node.range, .quiet)
            // With no alt text, the file's name stands for it.
            if node.content.length == 0, let close = node.markers.last, let name = fileName(of: source, in: close.range) {
                add(TextSpan(node.range.location..<name.location), .hidden(.leading))
                add(TextSpan(name.end..<node.range.end), .hidden(.trailing))
            } else {
                hideMarkers(of: node)
                inlines(node.children)
            }
        case .footnoteReference:
            add(node.content, .footnote)
            add(TextSpan(node.range.location..<node.content.location), .hidden(.leading))
            add(TextSpan(node.content.end..<node.range.end), .hidden(.trailing))
        case .math:
            add(node.content, .math)
            hideMarkers(of: node)
        case .inlineHTML:
            add(node.range, .hidden(.trailing))
        default:
            inlines(node.children)
        }
    }

    mutating func hideMarkers(of node: MarkdownNode) {
        for marker in node.markers {
            add(marker.range, .hidden(marker.range.end <= node.content.location ? .leading : .trailing))
        }
    }

    /// Where an image's file name is written in its `](path/name.png)`.
    func fileName(of source: String, in range: TextSpan) -> TextSpan? {
        if let name = source.split(separator: "/").last {
            let found = text.range(of: String(name), options: .backwards, range: range.nsRange)
            if found.location != NSNotFound { return TextSpan(found) }
        }
        // Written encoded: all of what's between the parentheses.
        return range.length > 3 ? TextSpan((range.location + 2)..<(range.end - 1)) : nil
    }

    /// An HTML block: its tags and comments hide, and a line left with nothing on it collapses.
    mutating func html(_ node: MarkdownNode, _ ctx: Context) {
        setLines(node.range, ctx, kind: .body)
        var hidden: [NSRange] = []
        Self.htmlSyntax.enumerateMatches(in: text as String, range: node.range.nsRange) { match, _, _ in
            if let match { hidden.append(match.range) }
        }
        for range in hidden { add(TextSpan(range), .hidden(.trailing)) }
        forEachLine(node.range) { start in
            let l = line(at: start)
            let shows = (l.start..<l.contentsEnd).contains { i in
                !isBlank(char(i)) && !hidden.contains { NSLocationInRange(i, $0) }
            }
            if !shows, l.contentsEnd > l.start { info[l.start, default: LineInfo()].kind = .collapsed }
        }
    }

    private static let htmlSyntax = try! NSRegularExpression(
        pattern: #"<!--[\s\S]*?-->|<(script|style)\b[\s\S]*?</\1\s*>|</?[A-Za-z][^>]*>|<[!?][^>]*>"#, options: [.caseInsensitive])

    // MARK: Lines

    func lines(in range: TextSpan) -> [LivePresentation.Line] {
        var out: [LivePresentation.Line] = []
        forEachLine(range) { start in
            let l = line(at: start)
            let entry = info[start]
            out.append(LivePresentation.Line(range: TextSpan(l.start..<l.end), kind: entry?.kind ?? .body,
                                             quoteDepth: entry?.quote ?? 0, listDepth: entry?.list ?? 0, marker: entry?.marker,
                                             copySpan: entry?.copySpan, table: entry?.table))
        }
        return out
    }
}
