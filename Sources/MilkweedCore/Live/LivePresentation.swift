import Foundation

/// What Live mode shows for a stretch of the text: which marker characters to hide, which runs get which style,
/// and how each line is laid out (heading, code, quote and list depth, the bullet or checkbox to draw).
///
/// It never changes the text. The editor turns it into text-storage attributes; hidden markers stay in the
/// storage (and the file) and are only drawn at zero width.
///
/// Rules (docs/DESIGN.md › Modes, Live):
/// - Closed inline constructs (`**b**`, `*i*`, `~~s~~`, `` `c` ``, `[t](u)`, `<u>`) hide their markers. Unclosed ones
///   are plain text, which is what the parse says they are.
/// - Line prefixes (`# `, `- `, `1. `, `> `, `- [ ] `) hide once they end in a space or tab, have text after them,
///   or the caret is on another line: typing `#` shows `#`, typing the space converts.
/// - A setext underline converts when the caret is off its line (typing `-` under a paragraph is usually a list).
/// - Fenced code hides its fence lines; Mermaid and math blocks, front matter, tables, HTML, footnotes, math and
///   link definitions stay as dimmed source (later milestones render them).
/// - `revealed` lists constructs (node ranges, or prefix-marker ranges) the user asked to see as typed (⌘Z right
///   after a conversion); their markers show dimmed and they get no style.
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
        /// Syntax that stays visible, dimmed: an unconverted prefix, a revealed construct.
        case dimmed
        /// A construct Live doesn't render yet, shown as readable source.
        case source(monospaced: Bool)
        case strong
        case emphasis
        case strikethrough
        case code
        /// The text of a code block.
        case codeBlock
        case link(url: String)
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
        case source(monospaced: Bool)
        /// A thematic break, drawn as a rule.
        case rule
        /// A hidden setext underline.
        case collapsed
    }

    public struct Line: Sendable, Hashable {
        /// The line, line break included.
        public var range: TextSpan
        public var kind: LineKind
        public var quoteDepth: Int
        public var listDepth: Int
        /// The bullet, number or checkbox to draw before the line (first line of a list item only).
        public var marker: ListMarker?
    }

    public var runs: [Run]
    public var lines: [Line]

    /// The presentation of the lines that `range` touches. `caret` is the insertion point when the selection is
    /// empty.
    public init(tree: DocumentTree, text: NSString, range: TextSpan, caret: Int? = nil, revealed: Set<TextSpan> = []) {
        var builder = LiveBuilder(text: text, caret: caret, revealed: revealed)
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
    }

    let text: NSString
    let length: Int
    let caret: Int?
    let revealed: Set<TextSpan>
    var runs: [LivePresentation.Run] = []
    var info: [Int: LineInfo] = [:]

    init(text: NSString, caret: Int?, revealed: Set<TextSpan>) {
        self.text = text
        length = text.length
        self.caret = caret
        self.revealed = revealed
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

    func caretOnLine(of location: Int) -> Bool {
        guard let caret else { return false }
        let l = line(at: location)
        return caret >= l.start && caret <= l.contentsEnd
    }

    /// A line prefix converts once it ends in whitespace, has text after it, or the caret is elsewhere.
    func converts(_ marker: Marker) -> Bool {
        if revealed.contains(marker.range) { return false }
        let r = marker.range
        if r.length > 0 {
            let last = char(r.end - 1)
            if last == 32 || last == 9 { return true }
        }
        if r.end < length, !Self.isBreak(char(r.end)) { return true }
        return !caretOnLine(of: r.location)
    }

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
        case .frontMatter, .table, .mathBlock, .htmlBlock:
            source(node, ctx, monospaced: true)
        case .linkDefinition, .footnoteDefinition:
            source(node, ctx, monospaced: false)
        case .paragraph:
            setLines(node.range, ctx, kind: .body)
            inlines(node.children)
        case .heading(let level, let setext):
            heading(node, level: level, setext: setext, ctx)
        case .blockQuote:
            var inner = ctx
            inner.quote += 1
            setLines(node.range, inner, kind: nil)
            for marker in node.markers where marker.kind == .blockQuote {
                add(marker.range, converts(marker) ? .hidden(.prefix) : .dimmed)
            }
            for child in node.children { block(child, inner) }
        case .list(let ordered, let start, _):
            for (index, item) in node.children.enumerated() {
                listItem(item, ordered: ordered, number: start + index, ctx)
            }
        case .listItem:
            listItem(node, ordered: false, number: 1, ctx)
        case .codeBlock(let language, let fenced):
            codeBlock(node, language: language, fenced: fenced, ctx)
        case .thematicBreak:
            if let marker = node.markers.first, !revealed.contains(marker.range) {
                add(marker.range, .hidden(.prefix))
                setLines(node.range, ctx, kind: .rule)
            } else {
                for marker in node.markers { add(marker.range, .dimmed) }
                setLines(node.range, ctx, kind: .body)
            }
        default:
            setLines(node.range, ctx, kind: .body)
            inline(node)
        }
    }

    mutating func source(_ node: MarkdownNode, _ ctx: Context, monospaced: Bool) {
        setLines(node.range, ctx, kind: .source(monospaced: monospaced))
        add(node.range, .source(monospaced: monospaced))
    }

    mutating func heading(_ node: MarkdownNode, level: Int, setext: Bool, _ ctx: Context) {
        if setext {
            let underline = node.markers.first { $0.kind == .setextUnderline }
            if let underline, !caretOnLine(of: underline.range.location), !revealed.contains(underline.range) {
                let underlineLine = line(at: underline.range.location)
                let titleEnd = breakStart(before: underlineLine.start)
                setLines(TextSpan(location: node.range.location, length: max(0, titleEnd - node.range.location)), ctx, kind: .heading(level: level))
                add(TextSpan(titleEnd..<max(titleEnd, underlineLine.contentsEnd)), .hidden(.trailing))
                setLines(TextSpan(location: underlineLine.start, length: 0), ctx, kind: .collapsed)
            } else {
                setLines(node.range, ctx, kind: .body)
                for marker in node.markers { add(marker.range, .dimmed) }
            }
        } else {
            let prefix = node.markers.first { $0.kind == .headingPrefix }
            if let prefix, converts(prefix) {
                add(prefix.range, .hidden(.prefix))
                for marker in node.markers where marker.kind == .headingSuffix { add(marker.range, .hidden(.trailing)) }
                setLines(node.range, ctx, kind: .heading(level: level))
            } else {
                for marker in node.markers { add(marker.range, .dimmed) }
                setLines(node.range, ctx, kind: .body)
            }
        }
        inlines(node.children)
    }

    mutating func listItem(_ item: MarkdownNode, ordered: Bool, number: Int, _ ctx: Context) {
        guard case .listItem(let task) = item.kind else { return block(item, ctx) }
        let bullet = item.markers.first { $0.kind == .listBullet || $0.kind == .listNumber }
        let box = item.markers.first { $0.kind == .taskBox }
        var inner = ctx
        if let bullet, converts(bullet) {
            inner.list += 1
            add(bullet.range, .hidden(.prefix))
            var marker: LivePresentation.ListMarker = ordered ? .number(number) : .bullet
            if let box, let task {
                if converts(box) {
                    add(box.range, .hidden(.prefix))
                    marker = .task(checked: task == .checked)
                } else {
                    add(box.range, .dimmed)
                }
            }
            setLines(item.range, inner, kind: nil)
            let first = line(at: item.range.location).start
            info[first, default: LineInfo()].marker = marker
        } else {
            for marker in item.markers { add(marker.range, .dimmed) }
            setLines(item.range, inner, kind: nil)
        }
        for child in item.children { block(child, inner) }
    }

    mutating func codeBlock(_ node: MarkdownNode, language: String?, fenced: Bool, _ ctx: Context) {
        let lowered = language?.lowercased()
        let fences = node.markers.filter { $0.kind == .codeFence }
        guard fenced, let open = fences.first, lowered != "mermaid", lowered != "math", !revealed.contains(node.range) else {
            // Indented code, diagrams and math, or a revealed block: every line shows, markers dimmed.
            var starts: [Int] = []
            forEachLine(node.range) { starts.append($0) }
            for (i, start) in starts.enumerated() {
                setLines(TextSpan(location: start, length: 0), ctx, kind: .code(top: i == 0, bottom: i == starts.count - 1))
            }
            for marker in node.markers { add(marker.range, .dimmed) }
            add(node.range, .codeBlock)
            return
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
        if contentStart < contentEnd || (close == nil && contentStart < length) {
            var starts: [Int] = []
            forEachLine(TextSpan(contentStart..<max(contentStart, contentEnd))) { start in
                if start >= contentStart, start <= contentEnd { starts.append(start) }
            }
            for (i, start) in starts.enumerated() {
                setLines(TextSpan(location: start, length: 0), ctx, kind: .code(top: false, bottom: close == nil && i == starts.count - 1))
            }
        }
        add(node.content, .codeBlock)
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
            if revealed.contains(node.range) {
                for marker in node.markers { add(marker.range, .dimmed) }
                inlines(node.children)
                return
            }
            let style: Style
            switch node.kind {
            case .emphasis: style = .emphasis
            case .strong: style = .strong
            case .strikethrough: style = .strikethrough
            case .code: style = .code
            case .link(let destination, _), .autolink(let destination): style = .link(url: destination)
            default: style = .dimmed
            }
            add(node.content, style)
            for marker in node.markers {
                add(marker.range, .hidden(marker.range.location == node.range.location ? .leading : .trailing))
            }
            inlines(node.children)
        case .image, .footnoteReference, .math, .inlineHTML:
            add(node.range, .dimmed)
        default:
            inlines(node.children)
        }
    }

    // MARK: Lines

    func lines(in range: TextSpan) -> [LivePresentation.Line] {
        var out: [LivePresentation.Line] = []
        forEachLine(range) { start in
            let l = line(at: start)
            let entry = info[start]
            out.append(LivePresentation.Line(range: TextSpan(l.start..<l.end), kind: entry?.kind ?? .body,
                                             quoteDepth: entry?.quote ?? 0, listDepth: entry?.list ?? 0, marker: entry?.marker))
        }
        return out
    }
}
