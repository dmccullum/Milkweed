import Foundation

/// The parse of a Markdown file: YAML front matter, then the top-level blocks, each a tree of `MarkdownNode`s
/// with exact UTF-16 ranges for every node and every piece of syntax.
///
/// Parsing never changes the text. Ranges are offsets into the whole text (front matter included), in UTF-16
/// code units, so they can be used as `NSRange`s on the text view's string.
///
/// Top-level blocks store their nodes relative to the start of their first line, so an edit shifts the blocks
/// after it by changing one offset each; `node(at:)` and `nodes` give absolute ranges.
public struct DocumentTree: Sendable, Equatable {
    public struct Block: Sendable, Hashable {
        /// UTF-16 offset of the start of the block's first line.
        public var offset: Int
        /// The block with ranges relative to `offset`.
        public var relativeNode: MarkdownNode
        /// Whether a blank line (or the start of the body) comes before the block.
        var blankBefore: Bool
        /// Link and footnote definitions inside the block.
        var definitions: [Definition]

        /// The block with absolute ranges.
        public var node: MarkdownNode { relativeNode.shifted(by: offset) }
        public var range: TextSpan { relativeNode.range.shifted(by: offset) }
    }

    enum Definition: Hashable, Sendable {
        /// A link reference definition: normalized label and the definition as written.
        case link(label: String, source: String)
        case footnote(label: String)

        var label: String {
            switch self {
            case .link(let label, _): label
            case .footnote(let label): "^" + label.lowercased()
            }
        }
    }

    /// Length of the parsed text in UTF-16 code units.
    public internal(set) var length: Int
    /// The YAML front matter block, if the file opens with one.
    public internal(set) var frontMatter: MarkdownNode?
    /// Where the Markdown body starts (after front matter and any U+FEFF).
    public internal(set) var bodyStart: Int
    public internal(set) var blocks: [Block]
    /// The first line is `---` but no front matter closes it: any edit could close it.
    var openFrontMatterFence: Bool
    /// Why the last `reparse` parsed the whole text (diagnostics).
    var fallbackReason: String?
    /// Inline nodes cmark reported that could not be placed in the source (0 when everything lined up).
    public internal(set) var alignmentFailures: Int

    // MARK: Parsing

    public init(parsing text: String) {
        var bytes = Array(text.utf8)
        self.init(parsing: &bytes)
    }

    init(parsing bytes: inout [UInt8]) {
        let (frontMatter, bodyStartByte, openFence) = bytes.withUnsafeBufferPointer { Self.frontMatter($0) }
        var lines = bytes.withUnsafeBufferPointer { LineTable($0) }
        let bodyStartUTF16 = bytes.withUnsafeBufferPointer { lines.utf16Offset(ofByte: bodyStartByte, in: $0) }
        self.frontMatter = frontMatter.map { node in
            var node = node
            bytes.withUnsafeBufferPointer { buffer in node.mapRanges { Self.utf16($0, &lines, buffer) } }
            return node
        }
        length = lines.utf16Count
        bodyStart = bodyStartUTF16
        openFrontMatterFence = openFence
        fallbackReason = nil
        let region = Self.parseRegion(bytes[bodyStartByte...], outside: [])
        blocks = region.blocks.map { var b = $0; b.offset += bodyStartUTF16; return b }
        alignmentFailures = region.failures
    }

    /// Top-level nodes with absolute ranges, front matter first.
    public var nodes: [MarkdownNode] { (frontMatter.map { [$0] } ?? []) + blocks.map(\.node) }

    // MARK: Front matter

    /// `---` on the first line (after a byte-order mark) through the next `---` or `...` line.
    static func frontMatter(_ b: UnsafeBufferPointer<UInt8>) -> (node: MarkdownNode?, bodyStart: Int, openFence: Bool) {
        var p = 0
        if b.count >= 3, b[0] == 0xEF, b[1] == 0xBB, b[2] == 0xBF { p = 3 }
        func line(at start: Int) -> (end: Int, next: Int) {
            var e = start
            while e < b.count, !isLineEnd(b[e]) { e += 1 }
            var n = e
            if n < b.count { n += (b[n] == 0x0D && n + 1 < b.count && b[n + 1] == 0x0A) ? 2 : 1 }
            return (e, n)
        }
        func isFence(_ s: Int, _ e: Int, closing: Bool) -> Bool {
            guard e - s >= 3 else { return false }
            let c = b[s]
            guard c == UInt8(ascii: "-") || (closing && c == UInt8(ascii: ".")), b[s + 1] == c, b[s + 2] == c else { return false }
            var i = s + 3
            while i < e, isSpaceOrTab(b[i]) { i += 1 }
            return i == e
        }
        let first = line(at: p)
        guard isFence(p, first.end, closing: false), first.next > first.end else { return (nil, p, false) }
        var s = first.next
        while s < b.count {
            let l = line(at: s)
            if isFence(s, l.end, closing: true) {
                var fenceEnd = s + 3
                while fenceEnd < l.end, !isSpaceOrTab(b[fenceEnd]) { fenceEnd += 1 }
                let contentEnd = s > first.next ? s - (b[s - 1] == 0x0A && s >= 2 && b[s - 2] == 0x0D ? 2 : 1) : first.next
                let node = MarkdownNode(kind: .frontMatter, range: TextSpan(p..<l.end),
                                        content: TextSpan(first.next..<max(first.next, contentEnd)),
                                        markers: [Marker(.frontMatterFence, TextSpan(p..<(p + 3))),
                                                  Marker(.frontMatterFence, TextSpan(s..<fenceEnd))])
                return (node, l.next, false)
            }
            if l.next == s { break }
            s = l.next
        }
        return (nil, p, true)
    }

    // MARK: Regions

    struct RegionResult {
        /// Offsets relative to the region's start.
        var blocks: [Block]
        var failures: Int
    }

    /// Parses `region` (which starts at a line start after a blank line, and ends before a blank line or at the
    /// end of the text) as cmark would see it inside the whole file. `outside` are the definitions elsewhere in
    /// the file, so references in the region resolve as in a full parse.
    static func parseRegion(_ region: ArraySlice<UInt8>, outside: [Definition]) -> RegionResult {
        // Definitions from elsewhere in the file, so references resolve as in a full parse; then references
        // to every footnote the region might define (cmark drops footnote definitions nothing refers to); then
        // a paragraph, so nothing above (a footnote definition) can take in the region's first lines.
        var prefix: [UInt8] = []
        for case .footnote(let label) in outside { prefix += Array("[^\(label)]: x\n\n".utf8) }
        for case .link(_, let source) in outside { prefix += Array(source.utf8) + [0x0A] }
        let labels = footnoteLabels(region)
        if !labels.isEmpty { prefix += Array(labels.map { "[^\($0)]" }.joined(separator: " ").utf8) + [0x0A, 0x0A] }
        if !prefix.isEmpty { prefix += Array("x\n\n".utf8) }
        var source = prefix
        source.append(contentsOf: region)
        let regionStart = prefix.count

        var (nodes, failures, mask, math) = source.withUnsafeBufferPointer { buffer in
            build(buffer, original: buffer, regionStart: regionStart, knownMath: nil)
        }
        if !math.isEmpty {
            var masked = source
            for m in mask { masked[m] = UInt8(ascii: "x") }
            (nodes, failures, _, _) = masked.withUnsafeBufferPointer { maskedBuffer in
                source.withUnsafeBufferPointer { buffer in
                    build(maskedBuffer, original: buffer, regionStart: regionStart, knownMath: math)
                }
            }
        }

        // Byte offsets in `source` → UTF-16 offsets from the region start.
        let regionBytes = Array(region)
        return regionBytes.withUnsafeBufferPointer { buffer in
            var lines = LineTable(buffer)
            var blocks: [Block] = []
            blocks.reserveCapacity(nodes.count)
            var previousLastLine = -1
            for var node in nodes {
                let startByte = node.range.location - regionStart
                let firstLine = lines.line(ofByte: startByte)
                let lastLine = lines.line(ofByte: max(startByte, node.range.end - regionStart - 1))
                node.mapRanges { r in
                    let a = lines.utf16Offset(ofByte: r.location - regionStart, in: buffer)
                    let b = r.length == 0 ? a : lines.utf16Offset(ofByte: r.end - regionStart, in: buffer)
                    return TextSpan(location: a, length: b - a)
                }
                let offset = lines.utf16Starts[firstLine]
                let blankBefore = previousLastLine < 0 || firstLine > previousLastLine + 1
                previousLastLine = lastLine
                blocks.append(Block(offset: offset, relativeNode: node.shifted(by: -offset), blankBefore: blankBefore,
                                    definitions: definitions(in: node)))
            }
            return RegionResult(blocks: blocks, failures: failures)
        }
    }

    private static func build(_ buffer: UnsafeBufferPointer<UInt8>, original: UnsafeBufferPointer<UInt8>, regionStart: Int,
                              knownMath: [MathSpan]?) -> ([MarkdownNode], Int, [Int], [MathSpan]) {
        let tree = CMarkTree(buffer)
        var builder = Builder(src: buffer, original: original, regionStart: regionStart, regionEnd: buffer.count)
        if let knownMath {
            builder.findMath = false
            builder.knownMath = knownMath.sorted { $0.range.lowerBound < $1.range.lowerBound }
        }
        let nodes = builder.buildDocument(tree.root)
        return (nodes, builder.alignmentFailures, builder.mathMask, builder.foundMath)
    }

    /// Labels written as `[^label]:` anywhere in the bytes (a superset of the footnote definitions).
    static func footnoteLabels(_ bytes: ArraySlice<UInt8>) -> [String] {
        var labels: [String] = []
        var seen = Set<String>()
        var i = bytes.startIndex
        let end = bytes.endIndex
        while i + 1 < end {
            if bytes[i] == UInt8(ascii: "["), bytes[i + 1] == UInt8(ascii: "^") {
                var j = i + 2
                while j < end, bytes[j] != UInt8(ascii: "]"), !isLineEnd(bytes[j]), bytes[j] != UInt8(ascii: "[") { j += 1 }
                if j > i + 2, j + 1 < end, bytes[j] == UInt8(ascii: "]"), bytes[j + 1] == UInt8(ascii: ":") {
                    let label = String(decoding: bytes[(i + 2)..<j], as: UTF8.self)
                    if !label.contains(where: \.isWhitespace), seen.insert(label).inserted { labels.append(label) }
                }
                i = j
            } else {
                i += 1
            }
        }
        return labels
    }

    static func definitions(in node: MarkdownNode) -> [Definition] {
        var out: [Definition] = []
        node.walk { n, _ in
            switch n.kind {
            case .linkDefinition(let label, _):
                out.append(.link(label: Syntax.normalizedLabel(ArraySlice(label.utf8)), source: n.plainText ?? ""))
            case .footnoteDefinition(let label):
                out.append(.footnote(label: label))
            default: break
            }
        }
        return out
    }

    static func utf16(_ r: TextSpan, _ lines: inout LineTable, _ buffer: UnsafeBufferPointer<UInt8>) -> TextSpan {
        let a = lines.utf16Offset(ofByte: r.location, in: buffer)
        let b = lines.utf16Offset(ofByte: r.end, in: buffer)
        return TextSpan(location: a, length: b - a)
    }
}
