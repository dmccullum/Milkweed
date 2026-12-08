import cmark_gfm
// Turns a cmark-gfm tree into `MarkdownNode`s with exact byte ranges for every node and marker.
//
// cmark reports block positions well enough (start line and column, end line) but inline positions are wrong
// on continuation lines and leave out delimiters. So blocks take their lines from cmark and find their own
// markers in the source, and each leaf's inline content (a paragraph's lines with container prefixes and
// indentation removed, joined with `\n`) is lined up with cmark's inline nodes in order, which places every
// delimiter, escape and line break exactly.

/// A leaf block's inline content: the bytes cmark parses inlines from, and where each byte sits in the source.
struct InlineContent {
    var bytes: [UInt8] = []
    /// Source offset of each byte; one extra entry for the end.
    var map: [Int] = []

    init(segments: [Range<Int>], source: UnsafeBufferPointer<UInt8>, trailingNewline: Bool = true) {
        let total = segments.reduce(0) { $0 + $1.count + 1 }
        bytes.reserveCapacity(total + 1)
        map.reserveCapacity(total + 2)
        for (i, segment) in segments.enumerated() {
            for o in segment {
                bytes.append(source[o])
                map.append(o)
            }
            if i < segments.count - 1 || trailingNewline {
                bytes.append(0x0A)
                map.append(segment.upperBound)
            }
        }
        map.append(segments.last?.upperBound ?? 0)
    }

    /// The source range of content bytes `a..<b`.
    func sourceRange(_ a: Int, _ b: Int) -> Range<Int> {
        if b <= a { return map[a]..<map[a] }
        return map[a]..<(map[b - 1] + 1)
    }
}

/// A `$…$` or `$$…$$` span found in the first pass, by source offsets.
struct MathSpan: Hashable {
    var range: Range<Int>
    var delimiter: Int
    var display: Bool { delimiter == 2 }
}

struct Builder {
    /// The bytes cmark parsed: the source, with math interiors masked in the second pass.
    let src: UnsafeBufferPointer<UInt8>
    /// The source as written, for heading titles.
    let original: UnsafeBufferPointer<UInt8>
    /// Bytes before `regionStart` are a synthetic preamble (definitions from outside the region); nodes there
    /// are dropped.
    let regionStart: Int
    let regionEnd: Int
    var lines: LineTable
    /// Per line, where container prefixes (`> `, list indentation) end so far.
    var cursor: [Int]
    let lastRegionLine: Int

    /// First pass: find math and say which bytes to mask. Second pass: use `knownMath`.
    var findMath = true
    var foundMath: [MathSpan] = []
    var mathMask: [Int] = []
    var knownMath: [MathSpan] = []
    var alignmentFailures = 0

    // Per-leaf state while aligning inlines.
    private var ineligible: [Range<Int>] = []
    private var keepLiterals = false

    init(src: UnsafeBufferPointer<UInt8>, original: UnsafeBufferPointer<UInt8>, regionStart: Int, regionEnd: Int) {
        self.src = src
        self.original = original
        self.regionStart = regionStart
        self.regionEnd = regionEnd
        lines = LineTable(src)
        cursor = lines.starts
        lastRegionLine = regionEnd > regionStart ? lines.line(ofByte: regionEnd - 1) : lines.line(ofByte: regionStart)
    }

    // MARK: Lines

    @inline(__always) func lineEnd(_ line: Int) -> Int { lines.ends[line] }

    func skipSpaces(_ p: Int, to end: Int) -> Int {
        var i = p
        while i < end, isSpaceOrTab(src[i]) { i += 1 }
        return i
    }

    func trimmedEnd(_ start: Int, _ end: Int) -> Int {
        var e = end
        while e > start, isSpaceOrTab(src[e - 1]) { e -= 1 }
        return e
    }

    func isBlank(_ line: Int) -> Bool { skipSpaces(cursor[line], to: lineEnd(line)) == lineEnd(line) }

    /// Virtual column (tabs to multiples of 4) of byte `p` on `line`.
    func column(_ p: Int, line: Int) -> Int {
        var c = 0
        var i = lines.starts[line]
        while i < p {
            c = src[i] == 0x09 ? (c + 4) & ~3 : c + 1
            i += 1
        }
        return c
    }

    /// Consumes up to `columns` columns of indentation from `p`; nil if the line has less.
    func consumeIndent(_ p: Int, line: Int, columns: Int) -> Int? {
        let base = column(p, line: line)
        var c = base
        var i = p
        let end = lineEnd(line)
        while c - base < columns {
            guard i < end, isSpaceOrTab(src[i]) else { return nil }
            c = src[i] == 0x09 ? (c + 4) & ~3 : c + 1
            i += 1
        }
        return i
    }

    /// Up to 3 columns of indentation from `p`, then the first non-space byte (or nil when more).
    func afterSmallIndent(_ p: Int, line: Int) -> Int? {
        let base = column(p, line: line)
        var i = p
        let end = lineEnd(line)
        while i < end, isSpaceOrTab(src[i]) { i += 1 }
        return column(i, line: line) - base <= 3 ? i : nil
    }

    // MARK: Document

    mutating func buildDocument(_ root: CNode) -> [MarkdownNode] {
        var nodes: [MarkdownNode] = []
        nodes = buildChildren(root, maxLine: lastRegionLine)
        nodes = nodes.filter { $0.range.lowerBoundInt >= regionStart && $0.range.lowerBoundInt < regionEnd }
        nodes = Self.nest(nodes)
        if regionEnd > regionStart {
            let firstLine = lines.line(ofByte: regionStart)
            fillGaps(&nodes, lines: firstLine...lastRegionLine)
        }
        if findMath { findDisplayMathBlocks(nodes) }
        return nodes
    }

    /// cmark moves footnote definitions to the end of the document; put them back where they are written.
    static func nest(_ nodes: [MarkdownNode]) -> [MarkdownNode] {
        let sorted = nodes.enumerated().sorted {
            ($0.element.range.location, $0.offset) < ($1.element.range.location, $1.offset)
        }.map(\.element)
        var out: [MarkdownNode] = []
        for node in sorted {
            if var last = out.last, last.range.location < node.range.location, last.range.end >= node.range.end {
                insert(node, into: &last)
                out[out.count - 1] = last
            } else {
                out.append(node)
            }
        }
        return out
    }

    private static func insert(_ node: MarkdownNode, into parent: inout MarkdownNode) {
        if let i = parent.children.firstIndex(where: { $0.range.location < node.range.location && $0.range.end >= node.range.end }),
           parent.children[i].kind.isContainer {
            insert(node, into: &parent.children[i])
            return
        }
        let at = parent.children.firstIndex { $0.range.location > node.range.location } ?? parent.children.endIndex
        parent.children.insert(node, at: at)
    }

    // MARK: Blocks

    /// A block's children. cmark gives a paragraph that a table splits off no position; it takes the lines
    /// above the table's header.
    mutating func buildChildren(_ n: CNode, maxLine: Int) -> [MarkdownNode] {
        let kids = CMarkTree.children(n)
        var out: [MarkdownNode] = []
        for (i, kid) in kids.enumerated() {
            if CMarkTree.kind(kid) == .paragraph, cmark_node_get_start_line(kid) <= 0, i + 1 < kids.count,
               CMarkTree.kind(kids[i + 1]) == .table {
                let tableLine = Int(cmark_node_get_start_line(kids[i + 1])) - 1
                guard tableLine >= 0, let header = tableHeaderLine(from: tableLine, maxLine: maxLine), header > tableLine else { continue }
                let start = skipSpaces(cursor[tableLine], to: lineEnd(tableLine))
                out += buildParagraph(kid, firstLine: tableLine, start: start, lastLine: header - 1)
                continue
            }
            out += buildBlock(kid, maxLine: maxLine)
        }
        return out
    }

    /// The header line of a table whose lines start at `from`: the line before the first delimiter row.
    func tableHeaderLine(from: Int, maxLine: Int) -> Int? {
        var line = from + 1
        while line <= maxLine {
            if isDelimiterRow(line) { return line - 1 }
            line += 1
        }
        return nil
    }

    func isDelimiterRow(_ line: Int) -> Bool {
        let end = lineEnd(line)
        var i = skipSpaces(cursor[line], to: end)
        var dash = false
        guard i < end else { return false }
        while i < end {
            switch src[i] {
            case UInt8(ascii: "-"): dash = true
            case UInt8(ascii: "|"), UInt8(ascii: ":"), 0x20, 0x09: break
            default: return false
            }
            i += 1
        }
        return dash
    }

    mutating func buildBlock(_ n: CNode, maxLine: Int) -> [MarkdownNode] {
        let kind = CMarkTree.kind(n)
        let sl = Int(cmark_node_get_start_line(n)) - 1
        let sc = Int(cmark_node_get_start_column(n)) - 1
        var el = Int(cmark_node_get_end_line(n)) - 1
        if cmark_node_get_end_column(n) == 0, el > sl { el -= 1 }
        guard sl >= 0, sl < lines.count, sc >= 0 else { return [] }
        let start = min(lines.starts[sl] + sc, lineEnd(sl))
        guard start < regionEnd else { return [] }
        el = min(max(el, sl), maxLine)

        switch kind {
        case .paragraph:
            return buildParagraph(n, firstLine: sl, start: start, lastLine: el)
        case .heading:
            if src[start] == UInt8(ascii: "#") { return [buildATX(n, line: sl, start: start)] }
            var underline = sl + 1
            while underline < maxLine, !isSetextUnderline(underline) { underline += 1 }
            return buildSetext(n, firstLine: sl, start: start, lastLine: min(underline, maxLine))
        case .thematicBreak:
            let e = trimmedEnd(start, lineEnd(sl))
            return [MarkdownNode(kind: .thematicBreak, range: TextSpan(start..<e), markers: [Marker(.thematicBreak, TextSpan(start..<e))])]
        case .codeBlock:
            return [buildCodeBlock(n, firstLine: sl, start: start, lastLine: el)]
        case .htmlBlock:
            return [MarkdownNode(kind: .htmlBlock, range: TextSpan(start..<lineEnd(el)))]
        case .blockQuote:
            el = trimBlankTail(sl, el)
            var markers: [Marker] = []
            for line in sl...el {
                guard let q = afterSmallIndent(cursor[line], line: line), q < lineEnd(line), src[q] == UInt8(ascii: ">") else { continue }
                var m = q + 1
                if m < lineEnd(line), isSpaceOrTab(src[m]) { m += 1 }
                markers.append(Marker(.blockQuote, TextSpan(q..<m)))
                cursor[line] = m
            }
            let children = buildChildren(n, maxLine: el)
            return [MarkdownNode(kind: .blockQuote, range: TextSpan(start..<lineEnd(el)), markers: markers, children: children)]
        case .list:
            el = trimBlankTail(sl, el)
            let ordered = cmark_node_get_list_type(n) == CMARK_ORDERED_LIST
            let children = buildChildren(n, maxLine: el)
            let kind = NodeKind.list(ordered: ordered, start: Int(cmark_node_get_list_start(n)),
                                     tight: cmark_node_get_list_tight(n) != 0)
            return [MarkdownNode(kind: kind, range: TextSpan(start..<lineEnd(el)), children: children)]
        case .item, .taskItem:
            let parent = cmark_node_parent(n)
            let ordered = parent.map { cmark_node_get_list_type($0) == CMARK_ORDERED_LIST } ?? false
            return [buildItem(n, task: kind == .taskItem, ordered: ordered, firstLine: sl, start: start, lastLine: trimBlankTail(sl, el))]
        case .footnoteDefinition:
            let bracket = skipSpaces(cursor[sl], to: lineEnd(sl))
            return [buildFootnoteDefinition(n, firstLine: sl, start: min(bracket, start), lastLine: trimBlankTail(sl, el))]
        case .table:
            return [buildTable(n, firstLine: sl, start: start, lastLine: el)]
        default:
            return []
        }
    }

    func isSetextUnderline(_ line: Int) -> Bool {
        guard let p = afterSmallIndent(cursor[line], line: line), p < lineEnd(line) else { return false }
        let c = src[p]
        guard c == UInt8(ascii: "=") || c == UInt8(ascii: "-") else { return false }
        var i = p
        while i < lineEnd(line), src[i] == c { i += 1 }
        return skipSpaces(i, to: lineEnd(line)) == lineEnd(line)
    }

    func trimBlankTail(_ sl: Int, _ el: Int) -> Int {
        var e = el
        while e > sl, isBlank(e) { e -= 1 }
        return e
    }

    /// Segments of a paragraph-like block: the first from `start`, later ones from the container cursor with
    /// leading whitespace skipped.
    func segments(firstLine: Int, start: Int, lastLine: Int) -> [Range<Int>] {
        guard lastLine >= firstLine else { return [] }
        return (firstLine...lastLine).map { line in
            let s = line == firstLine ? start : skipSpaces(cursor[line], to: lineEnd(line))
            return s..<lineEnd(line)
        }
    }

    mutating func buildParagraph(_ n: CNode, firstLine: Int, start: Int, lastLine: Int) -> [MarkdownNode] {
        let content = InlineContent(segments: segments(firstLine: firstLine, start: start, lastLine: lastLine), source: src)
        var pos = 0
        var out = linkDefinitions(content, pos: &pos)
        guard pos < content.bytes.count, !CMarkTree.children(n).isEmpty else { return out }
        let begin = content.map[pos]
        let inlines = alignLeaf(n, content, from: pos)
        var paragraph = MarkdownNode(kind: .paragraph, range: TextSpan(begin..<lineEnd(lastLine)), children: inlines)
        if inlines.count == 1, case .math(display: true) = inlines[0].kind {
            paragraph = MarkdownNode(kind: .mathBlock, range: paragraph.range, content: inlines[0].content, markers: inlines[0].markers)
        }
        out.append(paragraph)
        return out
    }

    mutating func buildATX(_ n: CNode, line: Int, start: Int) -> MarkdownNode {
        let end = lineEnd(line)
        var p = start
        while p < end, src[p] == UInt8(ascii: "#") { p += 1 }
        let contentStart = skipSpaces(p, to: end)
        var markers = [Marker(.headingPrefix, TextSpan(start..<contentStart))]
        let e = trimmedEnd(contentStart, end)
        var hashes = e
        while hashes > contentStart, src[hashes - 1] == UInt8(ascii: "#") { hashes -= 1 }
        var contentEnd = e
        if hashes < e, hashes == contentStart || isSpaceOrTab(src[hashes - 1]) {
            contentEnd = trimmedEnd(contentStart, hashes)
            markers.append(Marker(.headingSuffix, TextSpan(contentEnd..<end)))
        }
        let content = InlineContent(segments: [contentStart..<contentEnd], source: src)
        keepLiterals = true
        let inlines = alignLeaf(n, content, from: 0)
        keepLiterals = false
        return MarkdownNode(kind: .heading(level: Int(cmark_node_get_heading_level(n)), setext: false),
                            range: TextSpan(start..<end), content: TextSpan(contentStart..<contentEnd),
                            markers: markers, children: Self.withoutLiterals(inlines), plainText: Self.plainText(inlines, original))
    }

    mutating func buildSetext(_ n: CNode, firstLine: Int, start: Int, lastLine: Int) -> [MarkdownNode] {
        let content = InlineContent(segments: segments(firstLine: firstLine, start: start, lastLine: lastLine - 1), source: src)
        var pos = 0
        var out = linkDefinitions(content, pos: &pos)
        let underlineStart = skipSpaces(cursor[lastLine], to: lineEnd(lastLine))
        let underlineEnd = trimmedEnd(underlineStart, lineEnd(lastLine))
        let begin = pos < content.bytes.count ? content.map[pos] : underlineStart
        keepLiterals = true
        let inlines = alignLeaf(n, content, from: pos)
        keepLiterals = false
        let textEnd = trimmedEnd(begin, lineEnd(lastLine - 1))
        out.append(MarkdownNode(kind: .heading(level: Int(cmark_node_get_heading_level(n)), setext: true),
                                range: TextSpan(begin..<lineEnd(lastLine)), content: TextSpan(begin..<max(begin, textEnd)),
                                markers: [Marker(.setextUnderline, TextSpan(underlineStart..<underlineEnd))],
                                children: Self.withoutLiterals(inlines), plainText: Self.plainText(inlines, original)))
        return out
    }

    func buildCodeBlock(_ n: CNode, firstLine sl: Int, start: Int, lastLine el: Int) -> MarkdownNode {
        let info = CMarkTree.fenceInfo(n)
        let language = info?.split(whereSeparator: { $0 == " " || $0 == "\t" }).first.map(String.init)
        guard let fence = CMarkTree.fence(n) else {
            return MarkdownNode(kind: .codeBlock(language: nil, fenced: false), range: TextSpan(start..<lineEnd(el)))
        }
        var p = start
        while p < lineEnd(sl), src[p] != fence.char { p += 1 }
        let fenceEnd = min(p + fence.length, lineEnd(sl))
        var markers = [Marker(.codeFence, TextSpan(p..<fenceEnd))]
        let infoStart = skipSpaces(fenceEnd, to: lineEnd(sl))
        let infoEnd = trimmedEnd(infoStart, lineEnd(sl))
        if infoEnd > infoStart { markers.append(Marker(.codeInfo, TextSpan(infoStart..<infoEnd))) }
        var contentEndLine = el
        if el > sl, let q = afterSmallIndent(cursor[el], line: el) {
            var r = q
            while r < lineEnd(el), src[r] == fence.char { r += 1 }
            if r - q >= fence.length, skipSpaces(r, to: lineEnd(el)) == lineEnd(el) {
                markers.append(Marker(.codeFence, TextSpan(q..<r)))
                contentEndLine = el - 1
            }
        }
        let contentStart = sl + 1 <= contentEndLine ? lines.starts[sl + 1] : lineEnd(sl)
        let contentEnd = max(contentStart, lineEnd(contentEndLine))
        return MarkdownNode(kind: .codeBlock(language: language, fenced: true), range: TextSpan(start..<lineEnd(el)),
                            content: TextSpan(contentStart..<contentEnd), markers: markers)
    }

    mutating func buildItem(_ n: CNode, task: Bool, ordered: Bool, firstLine sl: Int, start: Int, lastLine el: Int) -> MarkdownNode {
        let end = lineEnd(sl)
        let parentColumn = column(cursor[sl], line: sl)
        var markerEnd = start
        if ordered {
            while markerEnd < end, isDigit(src[markerEnd]) { markerEnd += 1 }
            markerEnd += 1
        } else {
            markerEnd += 1
        }
        markerEnd = min(markerEnd, end)
        let spaceEnd = skipSpaces(markerEnd, to: end)
        let spaceColumns = column(spaceEnd, line: sl) - column(markerEnd, line: sl)
        var padEnd = spaceEnd
        var padColumns = spaceColumns
        if spaceEnd == end {
            padColumns = 1
        } else if spaceColumns >= 5 {
            padEnd = markerEnd + 1
            padColumns = 1
        }
        let indent = column(markerEnd, line: sl) + padColumns - parentColumn
        var markers = [Marker(ordered ? .listNumber : .listBullet, TextSpan(start..<padEnd))]
        cursor[sl] = padEnd
        if task, padEnd + 2 < end, src[padEnd] == UInt8(ascii: "["), src[padEnd + 2] == UInt8(ascii: "]") {
            var r = padEnd + 3
            if r < end, isSpaceOrTab(src[r]) { r += 1 }
            markers.append(Marker(.taskBox, TextSpan(padEnd..<r)))
            cursor[sl] = r
        }
        indentContinuationLines(sl, el, columns: indent)
        let children = buildChildren(n, maxLine: el)
        let state: TaskState? = task ? (CMarkTree.taskChecked(n) ? .checked : .unchecked) : nil
        return MarkdownNode(kind: .listItem(task: state), range: TextSpan(start..<lineEnd(el)), markers: markers, children: children)
    }

    mutating func indentContinuationLines(_ sl: Int, _ el: Int, columns: Int) {
        guard el > sl else { return }
        for line in (sl + 1)...el where !isBlank(line) {
            if let p = consumeIndent(cursor[line], line: line, columns: columns) { cursor[line] = p }
        }
    }

    mutating func buildFootnoteDefinition(_ n: CNode, firstLine sl: Int, start: Int, lastLine el: Int) -> MarkdownNode {
        let end = lineEnd(sl)
        var close = start + 2
        while close < end, src[close] != UInt8(ascii: "]") { close += 1 }
        let label = String(decoding: UnsafeBufferPointer(rebasing: src[min(start + 2, close)..<close]), as: UTF8.self)
        let markerEnd = skipSpaces(min(close + 2, end), to: end)
        cursor[sl] = markerEnd
        indentContinuationLines(sl, el, columns: 4)
        let children = buildChildren(n, maxLine: el)
        return MarkdownNode(kind: .footnoteDefinition(label: label), range: TextSpan(start..<lineEnd(el)),
                            markers: [Marker(.footnoteDefinition, TextSpan(start..<markerEnd))], children: children)
    }

    mutating func buildTable(_ n: CNode, firstLine sl: Int, start: Int, lastLine el: Int) -> MarkdownNode {
        let headerLine = sl + 1 <= el && isDelimiterRow(sl + 1) ? sl : (tableHeaderLine(from: sl, maxLine: el) ?? sl)
        let tableStart = skipSpaces(cursor[headerLine], to: lineEnd(headerLine))
        var rows: [MarkdownNode] = []
        var lastLine = min(headerLine + 1, el)
        var delimiter: [Marker] = []
        if headerLine + 1 <= el {
            let ds = skipSpaces(cursor[headerLine + 1], to: lineEnd(headerLine + 1))
            delimiter = [Marker(.tableDelimiterRow, TextSpan(ds..<trimmedEnd(ds, lineEnd(headerLine + 1))))]
        }
        for (index, rowNode) in CMarkTree.children(n).enumerated() {
            let header = CMarkTree.kind(rowNode) == .tableHeader
            let line = index == 0 ? headerLine : headerLine + 1 + index
            guard line <= el else { break }
            lastLine = max(lastLine, line)
            let rowStart = skipSpaces(cursor[line], to: lineEnd(line))
            let (cells, pipes) = tableCells(line: line, from: rowStart)
            var cellNodes: [MarkdownNode] = []
            for (column, cellNode) in CMarkTree.children(rowNode).enumerated() where column < cells.count {
                let span = cells[column]
                let cs = skipSpaces(span.lowerBound, to: span.upperBound)
                let ce = trimmedEnd(cs, span.upperBound)
                let content = InlineContent(segments: [cs..<ce], source: src)
                let inlines = alignLeaf(cellNode, content, from: 0)
                cellNodes.append(MarkdownNode(kind: .tableCell(column: column), range: TextSpan(span),
                                              content: TextSpan(cs..<ce), children: inlines))
            }
            rows.append(MarkdownNode(kind: .tableRow(header: header), range: TextSpan(rowStart..<lineEnd(line)),
                                     markers: pipes.map { Marker(.tablePipe, TextSpan($0..<($0 + 1))) }, children: cellNodes))
        }
        return MarkdownNode(kind: .table(alignments: CMarkTree.tableAlignments(n)), range: TextSpan(tableStart..<lineEnd(lastLine)),
                            markers: delimiter, children: rows)
    }

    /// Cell spans and pipe offsets of a table row, as the GFM table extension splits it.
    func tableCells(line: Int, from p: Int) -> (cells: [Range<Int>], pipes: [Int]) {
        let end = lineEnd(line)
        var cells: [Range<Int>] = []
        var pipes: [Int] = []
        var i = p
        if i < end, src[i] == UInt8(ascii: "|") { pipes.append(i); i += 1 }
        while i < end {
            let cellStart = i
            while i < end, src[i] != UInt8(ascii: "|") {
                if src[i] == UInt8(ascii: "\\"), i + 1 < end, isASCIIPunctuation(src[i + 1]) { i += 2 } else { i += 1 }
            }
            i = min(i, end)
            if i < end {
                cells.append(cellStart..<i)
                pipes.append(i)
                i += 1
            } else if skipSpaces(cellStart, to: end) < end {
                cells.append(cellStart..<end)
            }
        }
        return (cells, pipes)
    }

    // MARK: Link reference definitions

    /// Link reference definitions at the start of `content` (cmark takes them off the front of paragraphs).
    func linkDefinitions(_ content: InlineContent, pos: inout Int) -> [MarkdownNode] {
        var out: [MarkdownNode] = []
        while pos < content.bytes.count, content.bytes[pos] == UInt8(ascii: "["),
              let def = Syntax.linkDefinition(content.bytes, at: pos) {
            if content.bytes[pos + 1] == UInt8(ascii: "^") { break }
            let last = def.title?.upperBound ?? def.destination.upperBound
            let label = String(decoding: content.bytes[(def.label.lowerBound + 1)..<(def.label.upperBound - 1)], as: UTF8.self)
            let destination = Syntax.unescapedDestination(content.bytes[def.destination])
            let range = content.sourceRange(pos, last)
            var raw = Array(content.bytes[pos..<def.end])
            if raw.last != 0x0A { raw.append(0x0A) }
            out.append(MarkdownNode(kind: .linkDefinition(label: label, destination: destination), range: TextSpan(range),
                                    content: TextSpan(content.sourceRange(def.markerEnd, last)),
                                    markers: [Marker(.linkDefinition, TextSpan(content.sourceRange(pos, def.markerEnd)))],
                                    plainText: String(decoding: raw, as: UTF8.self)))
            pos = def.end
        }
        return out
    }

    /// Lines inside a container that no child covers hold link reference definitions (cmark drops them).
    mutating func fillGaps(_ nodes: inout [MarkdownNode], lines span: ClosedRange<Int>) {
        var covered: [ClosedRange<Int>] = nodes.map {
            lines.line(ofByte: $0.range.location)...lines.line(ofByte: max($0.range.location, $0.range.end - 1))
        }
        var inserted: [MarkdownNode] = []
        var line = span.lowerBound
        var c = 0
        while line <= span.upperBound {
            while c < covered.count, covered[c].upperBound < line { c += 1 }
            if c < covered.count, covered[c].contains(line) { line = covered[c].upperBound + 1; continue }
            if isBlank(line) || cursor[line] >= regionEnd { line += 1; continue }
            var last = line
            while last + 1 <= span.upperBound, !isBlank(last + 1), !(c < covered.count && covered[c].contains(last + 1)) { last += 1 }
            let segs = (line...last).map { skipSpaces(cursor[$0], to: lineEnd($0))..<lineEnd($0) }
            let content = InlineContent(segments: segs, source: src)
            var pos = 0
            inserted += linkDefinitions(content, pos: &pos)
            line = last + 1
        }
        covered.removeAll()
        if !inserted.isEmpty {
            nodes = (nodes + inserted).sorted { $0.range.location < $1.range.location }
        }
        for i in nodes.indices where nodes[i].kind.isContainer {
            let first = lines.line(ofByte: nodes[i].range.location)
            let last = lines.line(ofByte: max(nodes[i].range.location, nodes[i].range.end - 1))
            fillGaps(&nodes[i].children, lines: first...last)
        }
    }

    // MARK: Inlines

    mutating func alignLeaf(_ n: CNode, _ content: InlineContent, from start: Int) -> [MarkdownNode] {
        ineligible.removeAll(keepingCapacity: true)
        var pos = start
        var nodes = alignChildren(n, content, &pos)
        if findMath {
            findInlineMath(content, from: start, to: pos)
        } else if !knownMath.isEmpty, let first = nodes.first, let last = nodes.last {
            let span = first.range.location..<last.range.end
            // knownMath is sorted by start: find the first span starting in this leaf, then take spans until past it.
            var lo = 0, hi = knownMath.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if knownMath[mid].range.lowerBound < span.lowerBound { lo = mid + 1 } else { hi = mid }
            }
            var spans: [MathSpan] = []
            while lo < knownMath.count, knownMath[lo].range.lowerBound < span.upperBound {
                if knownMath[lo].range.upperBound <= span.upperBound { spans.append(knownMath[lo]) }
                lo += 1
            }
            if !spans.isEmpty { nodes = Self.insertMath(spans, into: nodes, src) }
        }
        return nodes
    }

    mutating func alignChildren(_ n: CNode, _ c: InlineContent, _ pos: inout Int) -> [MarkdownNode] {
        var out: [MarkdownNode] = []
        for child in CMarkTree.children(n) {
            if let node = alignInline(child, c, &pos) { out.append(node) }
        }
        return out
    }

    mutating func alignInline(_ n: CNode, _ c: InlineContent, _ pos: inout Int) -> MarkdownNode? {
        let b = c.bytes
        let s = pos
        func at(_ i: Int) -> UInt8 { i < b.count ? b[i] : 0 }
        func range(_ a: Int, _ e: Int) -> TextSpan { TextSpan(c.sourceRange(a, e)) }

        switch CMarkTree.kind(n) {
        case .text:
            var escapes: [Marker] = []
            let literal = CMarkTree.literal(n)
            if !matchText(literal, c, &pos, &escapes) { alignmentFailures += 1 }
            var node = MarkdownNode(kind: .text, range: range(s, pos), markers: escapes)
            if keepLiterals { node.plainText = String(decoding: literal, as: UTF8.self) }
            return node
        case .softBreak:
            while isSpaceOrTab(at(pos)) { pos += 1 }
            let e = pos
            if at(pos) == 0x0A { pos += 1 } else { alignmentFailures += 1 }
            return MarkdownNode(kind: .softBreak, range: range(s, e))
        case .lineBreak:
            if at(pos) == UInt8(ascii: "\\") {
                pos += 1
            } else {
                while isSpaceOrTab(at(pos)) { pos += 1 }
            }
            let e = pos
            if at(pos) == 0x0A { pos += 1 } else { alignmentFailures += 1 }
            return MarkdownNode(kind: .hardBreak, range: range(s, e), markers: [Marker(.hardBreak, range(s, e))])
        case .code:
            var open = pos
            while at(open) == UInt8(ascii: "`") { open += 1 }
            let ticks = open - s
            var j = open
            var close = -1
            while j < b.count {
                if b[j] == UInt8(ascii: "`") {
                    var k = j
                    while k < b.count, b[k] == UInt8(ascii: "`") { k += 1 }
                    if k - j == ticks { close = j; break }
                    j = k
                } else {
                    j += 1
                }
            }
            guard ticks > 0, close >= 0 else {
                alignmentFailures += 1
                return nil
            }
            pos = close + ticks
            ineligible.append(s..<pos)
            var node = MarkdownNode(kind: .code, range: range(s, pos), content: range(open, close),
                                    markers: [Marker(.codeSpan, range(s, open)), Marker(.codeSpan, range(close, pos))])
            if keepLiterals { node.plainText = String(decoding: CMarkTree.literal(n), as: UTF8.self) }
            return node
        case .htmlInline:
            let literal = CMarkTree.literal(n)
            var i = 0
            while i < literal.count {
                if literal[i] == 0x0D, i + 1 < literal.count, literal[i + 1] == 0x0A { i += 1; continue }
                guard at(pos) == literal[i] else { alignmentFailures += 1; break }
                pos += 1
                i += 1
            }
            ineligible.append(s..<pos)
            return MarkdownNode(kind: .inlineHTML, range: range(s, pos))
        case .emphasis, .strong, .strikethrough:
            let kind = CMarkTree.kind(n)
            let delimiter = at(pos)
            var count = kind == .emphasis ? 1 : 2
            if kind == .strikethrough {
                count = at(pos + 1) == UInt8(ascii: "~") ? 2 : 1
            }
            guard delimiter == UInt8(ascii: "*") || delimiter == UInt8(ascii: "_") || delimiter == UInt8(ascii: "~") else {
                alignmentFailures += 1
                return nil
            }
            pos = min(pos + count, b.count)
            let open = pos
            let children = alignChildren(n, c, &pos)
            let close = pos
            for k in 0..<count where at(pos + k) != delimiter { _ = k; alignmentFailures += 1; break }
            pos = min(pos + count, b.count)
            let markerKind: MarkerKind = kind == .emphasis ? .emphasis : kind == .strong ? .strong : .strikethrough
            let nodeKind: NodeKind = kind == .emphasis ? .emphasis : kind == .strong ? .strong : .strikethrough
            return MarkdownNode(kind: nodeKind, range: range(s, pos), content: range(open, close),
                                markers: [Marker(markerKind, range(s, open)), Marker(markerKind, range(close, pos))],
                                children: children)
        case .link, .image:
            let isImage = CMarkTree.kind(n) == .image
            let url = CMarkTree.url(n)
            let title = CMarkTree.title(n)
            var markers: [Marker] = []
            if isImage {
                guard at(pos) == UInt8(ascii: "!") else { alignmentFailures += 1; return nil }
                markers.append(Marker(.imageBang, range(pos, pos + 1)))
                pos += 1
            } else if at(pos) == UInt8(ascii: "<") {
                var j = pos + 1
                while j < b.count, b[j] != UInt8(ascii: ">") { j += 1 }
                pos = min(j + 1, b.count)
                ineligible.append(s..<pos)
                return MarkdownNode(kind: .autolink(destination: url), range: range(s, pos), content: range(s + 1, j),
                                    markers: [Marker(.autolinkBracket, range(s, s + 1)), Marker(.autolinkBracket, range(j, pos))])
            } else if at(pos) != UInt8(ascii: "[") {
                // An extended autolink (`www.…`, `https://…`, an email address): no markers.
                let children = alignChildren(n, c, &pos)
                ineligible.append(s..<pos)
                return MarkdownNode(kind: .link(destination: url, title: nil), range: range(s, pos), children: children)
            }
            guard at(pos) == UInt8(ascii: "[") else { alignmentFailures += 1; return nil }
            markers.append(Marker(.linkOpen, range(pos, pos + 1)))
            pos += 1
            let open = pos
            let children = alignChildren(n, c, &pos)
            let close = pos
            guard at(pos) == UInt8(ascii: "]") else {
                alignmentFailures += 1
                return MarkdownNode(kind: isImage ? .image(source: url, title: title) : .link(destination: url, title: title),
                                    range: range(s, pos), content: range(open, close), markers: markers, children: children)
            }
            pos += 1
            if at(pos) == UInt8(ascii: "("), let end = Syntax.inlineLinkTail(b, at: pos) {
                pos = end
            } else if at(pos) == UInt8(ascii: "["), let end = Syntax.linkLabel(b, at: pos, allowEmpty: true) {
                pos = end
            }
            ineligible.append(close..<pos)
            markers.append(Marker(.linkClose, range(close, pos)))
            return MarkdownNode(kind: isImage ? .image(source: url, title: title) : .link(destination: url, title: title),
                                range: range(s, pos), content: range(open, close), markers: markers, children: children)
        case .footnoteReference:
            guard at(pos) == UInt8(ascii: "["), at(pos + 1) == UInt8(ascii: "^") else { alignmentFailures += 1; return nil }
            var j = pos + 2
            while j < b.count, b[j] != UInt8(ascii: "]") { j += 1 }
            pos = min(j + 1, b.count)
            ineligible.append(s..<pos)
            let label = String(decoding: b[(s + 2)..<min(j, b.count)], as: UTF8.self)
            return MarkdownNode(kind: .footnoteReference(label: label), range: range(s, pos), content: range(s + 2, j),
                                markers: [Marker(.footnoteReference, range(s, pos))])
        default:
            return nil
        }
    }

    /// Advances `pos` over the source of a text node whose decoded text is `literal`: backslash escapes become
    /// markers, entity references and `\0` (cmark's U+FFFD) are matched by what they decode to.
    func matchText(_ literal: UnsafeBufferPointer<UInt8>, _ c: InlineContent, _ pos: inout Int, _ escapes: inout [Marker]) -> Bool {
        let b = c.bytes
        var i = 0
        while i < literal.count {
            guard pos < b.count else { return false }
            let x = b[pos]
            let l = literal[i]
            if x == UInt8(ascii: "\\"), pos + 1 < b.count, isASCIIPunctuation(b[pos + 1]), b[pos + 1] == l {
                escapes.append(Marker(.escape, TextSpan(c.sourceRange(pos, pos + 1))))
                pos += 2
                i += 1
                continue
            }
            if x == UInt8(ascii: "&"), let entity = Syntax.entity(b, at: pos), !literalMatches(literal, i, b, pos, entity.length) {
                if let decoded = entity.decoded {
                    guard literal.count - i >= decoded.count, decoded.indices.allSatisfy({ literal[i + $0] == decoded[$0] }) else { return false }
                    i += decoded.count
                } else {
                    for _ in 0..<entity.codePoints where i < literal.count {
                        i += 1
                        while i < literal.count, literal[i] & 0xC0 == 0x80 { i += 1 }
                    }
                }
                pos += entity.length
                continue
            }
            if x == l {
                pos += 1
                i += 1
                continue
            }
            if x == 0, l == 0xEF, i + 2 < literal.count, literal[i + 1] == 0xBF, literal[i + 2] == 0xBD {
                pos += 1
                i += 3
                continue
            }
            return false
        }
        return true
    }

    private func literalMatches(_ literal: UnsafeBufferPointer<UInt8>, _ i: Int, _ b: [UInt8], _ pos: Int, _ length: Int) -> Bool {
        guard literal.count - i >= length else { return false }
        for k in 0..<length where literal[i + k] != b[pos + k] { return false }
        return true
    }

    static func withoutLiterals(_ nodes: [MarkdownNode]) -> [MarkdownNode] {
        nodes.map {
            var node = $0
            node.plainText = nil
            node.children = withoutLiterals(node.children)
            return node
        }
    }

    /// A heading's title with markup removed: decoded text, code span text, line breaks as spaces, math as
    /// written.
    static func plainText(_ nodes: [MarkdownNode], _ src: UnsafeBufferPointer<UInt8>) -> String {
        var out = ""
        for node in nodes {
            switch node.kind {
            case .text, .code:
                if let text = node.plainText {
                    out += text
                } else {
                    var bytes = Array(UnsafeBufferPointer(rebasing: src[node.content.range]))
                    for escape in node.markers.reversed() where escape.kind == .escape {
                        bytes.remove(at: escape.range.location - node.content.location)
                    }
                    out += String(decoding: bytes, as: UTF8.self)
                }
            case .softBreak, .hardBreak: out += " "
            case .math: out += String(decoding: UnsafeBufferPointer(rebasing: src[node.range.range]), as: UTF8.self)
            case .inlineHTML, .footnoteReference: break
            default: out += plainText(node.children, src)
            }
        }
        return out
    }

    // MARK: Math

    /// `$…$` and `$$…$$` in a leaf's content, outside code, autolinks, HTML and link destinations.
    mutating func findInlineMath(_ c: InlineContent, from start: Int, to end: Int) {
        let b = c.bytes
        var blocked = [Bool](repeating: false, count: end - start + 1)
        for r in ineligible {
            for i in max(r.lowerBound, start)..<min(r.upperBound, end) { blocked[i - start] = true }
        }
        func ok(_ i: Int) -> Bool { i >= start && i < end && !blocked[i - start] }
        var i = start
        while i < end {
            guard ok(i) else { i += 1; continue }
            let x = b[i]
            if x == UInt8(ascii: "\\") { i += 2; continue }
            guard x == UInt8(ascii: "$") else { i += 1; continue }
            let display = i + 1 < end && b[i + 1] == UInt8(ascii: "$")
            let k = display ? 2 : 1
            let first = i + k
            guard first < end, ok(first), !isWhitespace(b[first]) || display, b[first] != UInt8(ascii: "$") else { i += k; continue }
            var j = first + 1
            var found = -1
            while j < end {
                guard ok(j) else { break }
                if b[j] == UInt8(ascii: "\\") { j += 2; continue }
                if b[j] == UInt8(ascii: "$") {
                    if display {
                        if j + 1 < end, b[j + 1] == UInt8(ascii: "$"), ok(j + 1) { found = j; break }
                    } else if !isWhitespace(b[j - 1]), !(j + 1 < end && isDigit(b[j + 1])), !(j + 1 < end && b[j + 1] == UInt8(ascii: "$")) {
                        found = j
                        break
                    } else if j + 1 < end, b[j + 1] == UInt8(ascii: "$") {
                        break
                    }
                }
                j += 1
            }
            guard found > first else { i += k; continue }
            let sourceRange = c.map[i]..<(c.map[found + k - 1] + 1)
            foundMath.append(MathSpan(range: sourceRange, delimiter: k))
            for m in first..<found where b[m] != 0x0A { mathMask.append(c.map[m]) }
            i = found + k
        }
    }

    /// A top-level paragraph that opens with `$$` on its own line and closes with `$$` at a later line's end,
    /// with no blank line between: display math even when its lines would start other blocks.
    mutating func findDisplayMathBlocks(_ nodes: [MarkdownNode]) {
        var display: [MathSpan] = []
        defer {
            if !display.isEmpty {
                // Drop inline math inside a display block (both lists in source order), then add the blocks.
                foundMath.sort { $0.range.lowerBound < $1.range.lowerBound }
                var k = 0
                foundMath.removeAll { m in
                    while k < display.count, display[k].range.upperBound <= m.range.lowerBound { k += 1 }
                    return k < display.count && display[k].range.overlaps(m.range)
                }
                foundMath += display
            }
        }
        for node in nodes {
            guard case .paragraph = node.kind else { continue }
            let p = node.range.location
            guard p + 1 < regionEnd, src[p] == UInt8(ascii: "$"), src[p + 1] == UInt8(ascii: "$") else { continue }
            let first = lines.line(ofByte: p)
            if trimmedEnd(p + 2, lineEnd(first)) > p + 2 { continue }
            let paragraphLast = lines.line(ofByte: node.range.end)
            var line = first + 1
            var close = -1
            while line <= lastRegionLine, !isBlank(line) {
                let e = trimmedEnd(lines.starts[line], lineEnd(line))
                if e - lines.starts[line] >= 2, src[e - 1] == UInt8(ascii: "$"), src[e - 2] == UInt8(ascii: "$") { close = line; break }
                line += 1
            }
            guard close > paragraphLast else { continue }
            let e = trimmedEnd(lines.starts[close], lineEnd(close))
            display.append(MathSpan(range: p..<e, delimiter: 2))
            for m in (p + 2)..<(e - 2) where !isLineEnd(src[m]) { mathMask.append(m) }
        }
    }

    /// Replaces the text (and line breaks) a math span covers with a `.math` node.
    static func insertMath(_ spans: [MathSpan], into nodes: [MarkdownNode], _ src: UnsafeBufferPointer<UInt8>) -> [MarkdownNode] {
        var nodes = nodes
        for span in spans {
            let r = span.range
            guard let i = nodes.firstIndex(where: { $0.range.end > r.lowerBound }),
                  let j = nodes.lastIndex(where: { $0.range.location < r.upperBound }), i <= j else { continue }
            let flat = nodes[i...j].allSatisfy {
                switch $0.kind { case .text, .softBreak, .hardBreak: true; default: false }
            }
            if flat, nodes[i].range.location <= r.lowerBound, nodes[j].range.end >= r.upperBound {
                var replacement: [MarkdownNode] = []
                if nodes[i].range.location < r.lowerBound { replacement.append(slice(nodes[i], nodes[i].range.location..<r.lowerBound)) }
                let k = span.delimiter
                replacement.append(MarkdownNode(kind: .math(display: span.display), range: TextSpan(r),
                                                content: TextSpan((r.lowerBound + k)..<(r.upperBound - k)),
                                                markers: [Marker(.mathDelimiter, TextSpan(r.lowerBound..<(r.lowerBound + k))),
                                                          Marker(.mathDelimiter, TextSpan((r.upperBound - k)..<r.upperBound))]))
                if nodes[j].range.end > r.upperBound { replacement.append(slice(nodes[j], r.upperBound..<nodes[j].range.end)) }
                nodes.replaceSubrange(i...j, with: replacement)
            } else if i == j, nodes[i].content.location <= r.lowerBound, nodes[i].content.end >= r.upperBound {
                nodes[i].children = insertMath([span], into: nodes[i].children, src)
            }
        }
        return nodes
    }

    private static func slice(_ text: MarkdownNode, _ r: Range<Int>) -> MarkdownNode {
        MarkdownNode(kind: .text, range: TextSpan(r), markers: text.markers.filter { r.contains($0.range.location) })
    }
}

extension TextSpan {
    var lowerBoundInt: Int { location }
}

extension NodeKind {
    /// Blocks that hold other blocks.
    var isContainer: Bool {
        switch self {
        case .blockQuote, .list, .listItem, .footnoteDefinition: true
        default: false
        }
    }
}
