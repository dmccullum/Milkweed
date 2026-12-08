import Foundation

/// A range of UTF-16 code units in the file's text, the unit `NSRange` and `NSTextView` use.
public struct TextSpan: Sendable, Hashable, CustomStringConvertible {
    public var location: Int
    public var length: Int

    public init(location: Int, length: Int) {
        self.location = location
        self.length = length
    }

    public init(_ range: Range<Int>) {
        location = range.lowerBound
        length = range.count
    }

    public init(_ range: NSRange) {
        location = range.location
        length = range.length
    }

    public var end: Int { location + length }
    public var nsRange: NSRange { NSRange(location: location, length: length) }
    public var range: Range<Int> { location..<end }
    public var isEmpty: Bool { length == 0 }

    public func contains(_ other: TextSpan) -> Bool { other.location >= location && other.end <= end }
    public func intersects(_ other: TextSpan) -> Bool { other.location < end && location < other.end }
    /// Intersects, or shares an end point (a caret at either end of the range counts).
    public func touches(_ other: TextSpan) -> Bool { other.location <= end && location <= other.end }
    public func shifted(by delta: Int) -> TextSpan { TextSpan(location: location + delta, length: length) }

    public var description: String { "{\(location), \(length)}" }
}

/// A piece of Markdown syntax that is not content: Live mode hides it, Source mode shows it styled.
public enum MarkerKind: Sendable, Hashable {
    /// `---` (or `...` closing) around YAML front matter.
    case frontMatterFence
    /// `## ` at the start of an ATX heading: the hashes and the whitespace after them.
    case headingPrefix
    /// ` ##` closing an ATX heading: the whitespace before the closing hashes, the hashes, and trailing whitespace.
    case headingSuffix
    /// The `===` or `---` line under a setext heading.
    case setextUnderline
    /// `> ` at the start of a block quote line: the `>` and one following space or tab.
    case blockQuote
    /// `- `, `* ` or `+ `: the bullet and the whitespace up to the item's content.
    case listBullet
    /// `1. ` or `1) `: the number, the delimiter and the whitespace up to the item's content.
    case listNumber
    /// `[ ] ` or `[x] `: a task list checkbox and one following space or tab.
    case taskBox
    /// A run of backticks or tildes opening or closing a fenced code block.
    case codeFence
    /// The info string after an opening fence, such as `swift`.
    case codeInfo
    /// `***`, `---` or `___` (spaces between allowed): the whole break.
    case thematicBreak
    /// A `|` between table cells.
    case tablePipe
    /// The `|---|:-:|` row under a table header: the whole line, pipes included.
    case tableDelimiterRow
    /// One `*` or `_` of emphasis.
    case emphasis
    /// `**` or `__` of strong emphasis.
    case strong
    /// `~` or `~~` of strikethrough.
    case strikethrough
    /// A backtick run around inline code.
    case codeSpan
    /// `!` before an image's `[`.
    case imageBang
    /// `[` opening link text or image alt text.
    case linkOpen
    /// What follows the link text: `](url "title")`, `][ref]`, `][]` or `]`.
    case linkClose
    /// `<` or `>` around an autolink.
    case autolinkBracket
    /// A whole footnote reference, `[^x]`.
    case footnoteReference
    /// `[^x]:` and the whitespace after it, starting a footnote definition.
    case footnoteDefinition
    /// `[x]:` and the whitespace after it, starting a link reference definition.
    case linkDefinition
    /// The `\` or the trailing spaces of a hard line break.
    case hardBreak
    /// The `\` of a backslash escape such as `\*`.
    case escape
    /// `$` or `$$` around math.
    case mathDelimiter
}

/// One marker: its kind and where it is.
public struct Marker: Sendable, Hashable {
    public var kind: MarkerKind
    public var range: TextSpan

    public init(_ kind: MarkerKind, _ range: TextSpan) {
        self.kind = kind
        self.range = range
    }
}

public enum TaskState: Sendable, Hashable {
    case unchecked, checked
}

public enum TableAlignment: Sendable, Hashable {
    case none, left, center, right
}

/// What a node is. Block kinds first, then inline kinds.
public enum NodeKind: Sendable, Hashable {
    // Blocks
    case frontMatter
    case paragraph
    /// ATX (`# Title`) or setext (`Title` over `===`).
    case heading(level: Int, setext: Bool)
    case blockQuote
    case list(ordered: Bool, start: Int, tight: Bool)
    /// `task` is nil for an ordinary item.
    case listItem(task: TaskState?)
    /// `language` is the first word of the info string, if any.
    case codeBlock(language: String?, fenced: Bool)
    case htmlBlock
    case thematicBreak
    case table(alignments: [TableAlignment])
    case tableRow(header: Bool)
    case tableCell(column: Int)
    case footnoteDefinition(label: String)
    /// `[label]: destination "title"`. Never rendered; links elsewhere use it.
    case linkDefinition(label: String, destination: String)
    /// A paragraph that is one `$$ … $$` display math span.
    case mathBlock

    // Inlines
    case text
    case softBreak
    case hardBreak
    case emphasis
    case strong
    case strikethrough
    case code
    case inlineHTML
    /// An inline, reference or extended (`www.…`) link; `destination` is resolved.
    case link(destination: String, title: String?)
    /// `<https://…>` or `<a@b.c>`.
    case autolink(destination: String)
    case image(source: String, title: String?)
    case footnoteReference(label: String)
    /// `$…$` (inline) or `$$…$$` (display) inside a paragraph, heading or table cell.
    case math(display: Bool)

    public var isBlock: Bool {
        switch self {
        case .frontMatter, .paragraph, .heading, .blockQuote, .list, .listItem, .codeBlock, .htmlBlock, .thematicBreak,
             .table, .tableRow, .tableCell, .footnoteDefinition, .linkDefinition, .mathBlock: true
        default: false
        }
    }
}

/// A node of the parsed document. `range` covers the node with its markers; `content` is the part between its
/// leading and trailing markers (equal to `range` for nodes without markers). Block ranges run from the node's
/// first character to the end of its last line, line break excluded, so a block's range can include container
/// markers (`> `) of its later lines; those belong to the container's `markers`.
public struct MarkdownNode: Sendable, Hashable {
    public var kind: NodeKind
    public var range: TextSpan
    public var content: TextSpan
    /// This node's own syntax, in text order, never overlapping each other or any text node.
    public var markers: [Marker]
    public var children: [MarkdownNode]
    /// Headings: the title with inline markup removed. Nil for other nodes.
    public var plainText: String?

    public init(kind: NodeKind, range: TextSpan, content: TextSpan? = nil, markers: [Marker] = [],
                children: [MarkdownNode] = [], plainText: String? = nil) {
        self.kind = kind
        self.range = range
        self.content = content ?? range
        self.markers = markers
        self.children = children
        self.plainText = plainText
    }

    /// Calls `body` for this node and every descendant, parents first.
    public func walk(_ body: (MarkdownNode, _ depth: Int) -> Void) {
        walk(depth: 0, body)
    }

    private func walk(depth: Int, _ body: (MarkdownNode, Int) -> Void) {
        body(self, depth)
        for child in children { child.walk(depth: depth + 1, body) }
    }

    /// The same node with every range moved by `delta`.
    public func shifted(by delta: Int) -> MarkdownNode {
        guard delta != 0 else { return self }
        var copy = self
        copy.shift(by: delta)
        return copy
    }

    mutating func shift(by delta: Int) {
        mapRanges { $0.shifted(by: delta) }
    }

    mutating func mapRanges(_ transform: (TextSpan) -> TextSpan) {
        range = transform(range)
        content = transform(content)
        for i in markers.indices { markers[i].range = transform(markers[i].range) }
        for i in children.indices { children[i].mapRanges(transform) }
    }
}
