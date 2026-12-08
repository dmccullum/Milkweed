import Foundation

/// A heading for the outline sidebar.
public struct OutlineItem: Sendable, Hashable {
    public var level: Int
    /// The title with inline markup removed.
    public var title: String
    /// The whole heading, markers included.
    public var range: TextSpan
    /// The title as written (between the markers).
    public var titleRange: TextSpan
}

/// What a reparse changed.
public struct ReparseResult: Sendable, Hashable {
    /// The part of the new text whose nodes were rebuilt; restyle it. Nodes outside it only moved.
    public var changedRange: TextSpan
    /// The reparse fell back to parsing the whole text.
    public var wasFullParse: Bool
}

extension DocumentTree {
    /// Headings in document order (ATX and setext). Headings inside block quotes, lists and footnotes are left
    /// out, as are `#` lines in code blocks and front matter, which aren't headings.
    public var outline: [OutlineItem] {
        blocks.compactMap { block in
            guard case .heading(let level, _) = block.relativeNode.kind else { return nil }
            let node = block.relativeNode
            return OutlineItem(level: level, title: node.plainText ?? "", range: node.range.shifted(by: block.offset),
                               titleRange: node.content.shifted(by: block.offset))
        }
    }

    /// Updates the parse after an edit, reparsing only the top-level blocks around it.
    ///
    /// `text` is the whole new text. `editedRange` and `changeInLength` follow `NSTextStorage`: `editedRange` is
    /// the range of the new text that replaced the old, and `changeInLength` is new length minus old length.
    /// The result is the same as `DocumentTree(parsing: text)`.
    ///
    /// The reparsed region runs from the block before the edit to the block after it, widened to blank-line
    /// boundaries. If the block after the region doesn't come out the same (an unclosed fence, HTML block or a
    /// list now swallows it), the region grows; if the edit adds, removes or changes a link or footnote
    /// definition, or touches front matter, the whole text is parsed.
    ///
    /// Cost: the region's parse plus a pass over the block list. A Swift `String` builds its UTF-16 index the
    /// first time it's indexed, O(n) for each new string (about 5 ms for 5 MB); the `NSString` overload reads
    /// only the region's characters.
    @discardableResult
    public mutating func reparse(_ text: String, editedRange: TextSpan, changeInLength delta: Int) -> ReparseResult {
        reparse(editedRange: editedRange, changeInLength: delta, fullText: { text }, firstLineBreak: { Self.firstLineBreak(text) }) { range in
            let utf16 = text.utf16
            let a = utf16.index(utf16.startIndex, offsetBy: range.lowerBound)
            let b = utf16.index(a, offsetBy: range.count)
            return Array(text.utf8[a..<b])
        }
    }

    /// Updates the parse after an edit; for an `NSTextStorage`, pass its `string` bridged back (`storage.string
    /// as NSString`) or `mutableString`. Reads only the reparsed region's characters.
    @discardableResult
    public mutating func reparse(_ text: NSString, editedRange: TextSpan, changeInLength delta: Int) -> ReparseResult {
        reparse(editedRange: editedRange, changeInLength: delta, fullText: { text as String }, firstLineBreak: {
            var i = 0
            while i < text.length, text.character(at: i) != 0x0A, text.character(at: i) != 0x0D { i += 1 }
            return i
        }) { range in
            var units = [unichar](repeating: 0, count: range.count)
            text.getCharacters(&units, range: NSRange(location: range.lowerBound, length: range.count))
            return Array(String(decoding: units, as: UTF16.self).utf8)
        }
    }

    private mutating func reparse(editedRange: TextSpan, changeInLength delta: Int, fullText: () -> String,
                                  firstLineBreak: () -> Int, bytes: (Range<Int>) -> [UInt8]) -> ReparseResult {
        let newLength = length + delta
        let oldStart = editedRange.location
        let oldEnd = editedRange.end - delta
        guard newLength >= 0, oldStart >= 0, oldEnd >= oldStart, oldEnd <= length else {
            return fullParse(fullText(), because: "edit doesn't match the text")
        }
        guard !openFrontMatterFence, frontMatter == nil ? oldStart > firstLineBreak() : oldStart >= bodyStart else {
            return fullParse(fullText(), because: "front matter")
        }

        // Blocks the edit touches (old coordinates).
        let first = firstBlock(endingAtOrAfter: oldStart)
        var last = first - 1
        while last + 1 < blocks.count, blocks[last + 1].offset <= oldEnd { last += 1 }
        var s = first - 1
        while s > 0, !blocks[s].blankBefore { s -= 1 }
        var e = last + 1

        for _ in 0..<4 {
            while e + 1 < blocks.count, !blocks[e + 1].blankBefore { e += 1 }
            let regionStart = s >= 0 ? blocks[s].offset : bodyStart
            let regionEndOld = e + 1 < blocks.count ? blocks[e + 1].offset : length
            let regionEnd = regionEndOld + delta
            let replaced = max(s, 0)..<min(e + 1, blocks.count)

            var outside: [Definition] = []
            for i in blocks.indices where !replaced.contains(i) { outside += blocks[i].definitions }
            let regionBytes = bytes(regionStart..<regionEnd)
            let region = Self.parseRegion(regionBytes[...], outside: outside)
            var newBlocks = region.blocks
            for i in newBlocks.indices { newBlocks[i].offset += regionStart }

            // The block after the edit must come out as before (moved by delta), unless the region reaches the end.
            if e < blocks.count {
                let sentinel = blocks[e]
                guard let lastNew = newBlocks.last, lastNew.offset == sentinel.offset + delta,
                      lastNew.relativeNode == sentinel.relativeNode else {
                    e += 1
                    continue
                }
            }
            // Definitions decide links everywhere: any change means a full parse.
            let oldDefinitions = blocks[replaced].flatMap(\.definitions)
            let newDefinitions = newBlocks.flatMap(\.definitions)
            if oldDefinitions != newDefinitions {
                return fullParse(fullText(), because: "definitions changed")
            }
            let outsideLabels = Set(outside.map(\.label))
            if newDefinitions.contains(where: { outsideLabels.contains($0.label) }) {
                return fullParse(fullText(), because: "definition label also defined outside the region")
            }
            for i in replaced.upperBound..<blocks.count { blocks[i].offset += delta }
            blocks.replaceSubrange(replaced, with: newBlocks)
            length = newLength
            alignmentFailures += region.failures
            return ReparseResult(changedRange: TextSpan(location: regionStart, length: regionEnd - regionStart), wasFullParse: false)
        }
        return fullParse(fullText(), because: "region kept growing")
    }

    private mutating func fullParse(_ text: String, because reason: String) -> ReparseResult {
        self = DocumentTree(parsing: text)
        fallbackReason = reason
        return ReparseResult(changedRange: TextSpan(location: 0, length: length), wasFullParse: true)
    }

    /// Offset of the first line break: edits up to here can start (or end) front matter.
    private static func firstLineBreak(_ text: String) -> Int {
        var i = 0
        for unit in text.utf16 {
            if unit == 0x0A || unit == 0x0D { return i }
            i += 1
        }
        return i
    }
}

extension DocumentTree {
    /// Two parses are equal when their text length, front matter and blocks are (diagnostics aside).
    public static func == (a: DocumentTree, b: DocumentTree) -> Bool {
        a.length == b.length && a.bodyStart == b.bodyStart && a.frontMatter == b.frontMatter && a.blocks == b.blocks
    }
}
