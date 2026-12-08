/// What a run of text is, for styling. Editors decide what each role looks like in each mode: Live hides
/// `.marker` runs, Source shows them dimmed.
public enum StyleRole: Sendable, Hashable {
    case marker(MarkerKind)
    case frontMatter
    case heading(level: Int)
    case emphasis
    case strong
    case strikethrough
    /// Inline code, backticks included.
    case code
    /// A code block, fences included. `language` is the info string's first word.
    case codeBlock(language: String?)
    case link(url: String)
    case image(source: String)
    /// A block quote; `depth` counts nested quotes from 1.
    case quote(depth: Int)
    /// A list item; `depth` counts nested lists from 1.
    case listItem(depth: Int)
    /// A task list item (the whole item).
    case task(checked: Bool)
    case table
    case tableHeader
    /// Footnote references and definitions.
    case footnote
    /// A link reference definition line.
    case linkDefinition
    case math(display: Bool)
    case html
    case thematicBreak
}

/// One run: a range of the text and its role.
public struct StyleRun: Sendable, Hashable {
    public var range: TextSpan
    public var role: StyleRole
    /// The run belongs to a node whose range intersects or touches the selection (or holds the caret).
    public var atSelection: Bool

    public init(range: TextSpan, role: StyleRole, atSelection: Bool = false) {
        self.range = range
        self.role = role
        self.atSelection = atSelection
    }
}

extension DocumentTree {
    /// Style runs for the blocks that intersect `range` (all blocks when nil).
    ///
    /// Runs nest: a node's run comes before its children's runs, and a node's markers come after its children,
    /// so applying the runs in order layers inner styles over outer ones and marker styling over everything.
    /// `selection` marks runs of nodes at the caret or selection (`atSelection`).
    public func styleRuns(in range: TextSpan? = nil, selection: TextSpan? = nil) -> [StyleRun] {
        var runs: [StyleRun] = []
        var context = StyleContext(selection: selection)
        if let frontMatter, range.map({ $0.touches(frontMatter.range) }) ?? true {
            context.emit(frontMatter, offset: 0, into: &runs)
        }
        let lower = range.map { r in firstBlock(endingAtOrAfter: r.location) } ?? 0
        var i = lower
        while i < blocks.count {
            let block = blocks[i]
            if let range, block.offset > range.end { break }
            context.emit(block.relativeNode, offset: block.offset, into: &runs)
            i += 1
        }
        return runs
    }

    /// Index of the first block whose range ends at or after `location`.
    func firstBlock(endingAtOrAfter location: Int) -> Int {
        var lo = 0, hi = blocks.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if blocks[mid].offset + blocks[mid].relativeNode.range.end < location { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }
}

private struct StyleContext {
    let selection: TextSpan?
    var quoteDepth = 0
    var listDepth = 0

    init(selection: TextSpan?) { self.selection = selection }

    mutating func emit(_ node: MarkdownNode, offset: Int, into runs: inout [StyleRun]) {
        let range = node.range.shifted(by: offset)
        let active = selection.map { range.touches($0) } ?? false
        func add(_ r: TextSpan, _ role: StyleRole) { runs.append(StyleRun(range: r, role: role, atSelection: active)) }

        let saved = (quoteDepth, listDepth)
        switch node.kind {
        case .frontMatter: add(range, .frontMatter)
        case .heading(let level, _): add(range, .heading(level: level))
        case .blockQuote:
            quoteDepth += 1
            add(range, .quote(depth: quoteDepth))
        case .list: listDepth += 1
        case .listItem(let task):
            add(range, .listItem(depth: listDepth))
            if let task { add(range, .task(checked: task == .checked)) }
        case .codeBlock(let language, _):
            add(range, .codeBlock(language: language))
            if language?.lowercased() == "math" { add(node.content.shifted(by: offset), .math(display: true)) }
        case .htmlBlock, .inlineHTML: add(range, .html)
        case .thematicBreak: add(range, .thematicBreak)
        case .table: add(range, .table)
        case .tableRow(let header): if header { add(range, .tableHeader) }
        case .footnoteDefinition, .footnoteReference: add(range, .footnote)
        case .linkDefinition: add(range, .linkDefinition)
        case .mathBlock: add(range, .math(display: true))
        case .math(let display): add(range, .math(display: display))
        case .emphasis: add(range, .emphasis)
        case .strong: add(range, .strong)
        case .strikethrough: add(range, .strikethrough)
        case .code: add(range, .code)
        case .link(let destination, _): add(range, .link(url: destination))
        case .autolink(let destination): add(range, .link(url: destination))
        case .image(let source, _): add(range, .image(source: source))
        case .paragraph, .tableCell, .text, .softBreak, .hardBreak: break
        }
        for child in node.children { emit(child, offset: offset, into: &runs) }
        for marker in node.markers { add(marker.range.shifted(by: offset), .marker(marker.kind)) }
        (quoteDepth, listDepth) = saved
    }
}
