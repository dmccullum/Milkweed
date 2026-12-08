import Foundation
import Testing
@testable import MilkweedCore

/// Realistic Markdown made from a seed: front matter, headings of each kind, paragraphs with inline markup,
/// nested lists and tasks, quotes, fenced and indented code, tables, footnotes, link definitions, math, HTML.
enum DocGenerator {
    static let pieces: [String] = [
        "## Section heading\n\nA paragraph with **bold**, _italic_, `code`, a [link](https://example.com \"t\") and 📝 emoji.\nIt wraps onto a second line with ~~strike~~ and www.example.com.\n",
        "Setext heading\n--------------\n\nText with a footnote[^n] and a [reference][ref], math $e^{i\\pi}+1=0$ and a \\*literal\\*.\n",
        "- [ ] task item\n- [x] done item\n  - nested *item*\n    continued lazily\n- third\n",
        "1. first\n2. second\n\n   still second\n3. third\n",
        "> A quote with **strong** text\n> > and a nested quote\n>\n> - list in quote\n",
        "| Column | Value |\n|--------|------:|\n| *one*  |     1 |\n| two \\| | `2` |\n",
        "```swift\nlet x = 42 // # not a heading\nprint(\"*not emphasis*\")\n```\n",
        "    indented code\n    more code\n",
        "$$\n\\int_0^1 x^2\\,dx = \\frac{1}{3}\n$$\n",
        "<div class=\"note\">\n*raw* HTML block\n</div>\n",
        "Hard break  \nafter spaces and\\\nafter a backslash, <span>inline html</span>, &amp; &copy; entities.\n",
        "* * *\n",
        "### ATX closed ###\n\nCafé, naïve, 家族, 👨‍👩‍👧‍👦 and e\u{301}.\n",
        "![image *alt*](img.png) and <https://autolink.example> and <me@example.com>.\n"
    ]

    static let definitions = "[ref]: https://example.com/ref \"Ref\"\n\n[^n]: The footnote, with *emphasis*.\n    Indented continuation.\n"

    static func document(lines: Int, seed: UInt64) -> String {
        var rng = SeededGenerator(seed: seed)
        var out = "---\ntitle: Generated\ntags: [a, b]\n---\n\n# Document title\n\n"
        var count = 7
        while count < lines {
            let piece = pieces[Int(rng.next() % UInt64(pieces.count))]
            out += piece + "\n"
            count += piece.reduce(0) { $1 == "\n" ? $0 + 1 : $0 } + 1
        }
        return out + definitions
    }

    static func megabytes(_ n: Int) -> String {
        var out = "# Big\n\n"
        var i = 0
        while out.utf8.count < n * 1_024 * 1_024 {
            out += pieces[i % pieces.count] + "\n"
            i += 1
        }
        return out + definitions
    }
}

@Suite struct IncrementalReparse {
    static let snippets: [String] = [
        "\n", "\n\n", "x", " ", "  ", "#", "# ", "## ", "- ", "* ", "+ ", "1. ", "> ", "*", "**", "_", "`", "```", "```\n", "~~~",
        "|", " | ", "|---|", "---", "---\n", "===", "[", "]", "(", ")", "[^n]", "[^z]: new note\n", "[ref]: /other\n", "[new]: /x\n",
        "<div>", "</div>\n", "<!--", "-->", "$", "$$", "$$\n", "\\", "    ", "\t", "[ ] ", "[x] ", "www.example.com", "é", "🎉",
        "~~", "![", "](x)", "&amp;", "\r\n", "...", "<", ">"
    ]

    /// Character-boundary UTF-16 offsets of `text`.
    static func boundaries(_ text: String) -> [Int] {
        var out = [0]
        var offset = 0
        for character in text {
            offset += character.utf16.count
            out.append(offset)
        }
        return out
    }

    /// Applies random edits one after another; after each, the incremental parse must equal a full parse.
    static func run(_ start: String, edits: Int, seed: UInt64) -> (fullParses: Int, mismatches: [String]) {
        var rng = SeededGenerator(seed: seed)
        var text = start
        var tree = DocumentTree(parsing: text)
        var mismatches: [String] = []
        var fullParses = 0
        var reasons: [String: Int] = [:]
        defer { if !reasons.isEmpty { print("full parse reasons: \(reasons)") } }
        for step in 0..<edits {
            let points = boundaries(text)
            let a = points[Int(rng.next() % UInt64(points.count))]
            let kind = rng.next() % 3
            var b = a
            if kind != 0 {
                let candidates = points.filter { $0 >= a && $0 <= a + 24 }
                b = candidates[Int(rng.next() % UInt64(candidates.count))]
            }
            let insert = kind == 1 ? "" : snippets[Int(rng.next() % UInt64(snippets.count))]
            let ns = NSMutableString(string: text)
            ns.replaceCharacters(in: NSRange(location: a, length: b - a), with: insert)
            let newText = ns as String
            let inserted = (insert as NSString).length
            let edited = TextSpan(location: a, length: inserted)
            let result = step % 2 == 0 ? tree.reparse(newText, editedRange: edited, changeInLength: inserted - (b - a))
                : tree.reparse(ns, editedRange: edited, changeInLength: inserted - (b - a))
            if result.wasFullParse {
                fullParses += 1
                reasons[tree.fallbackReason ?? "?", default: 0] += 1
            }
            let full = DocumentTree(parsing: newText)
            if tree != full {
                mismatches.append("step \(step): replaced \(a)..<\(b) with \(insert.debugDescription)\n" + difference(tree, full, newText, before: text))
                tree = full
            }
            text = newText
        }
        return (fullParses, mismatches)
    }

    /// The first top-level blocks where two parses differ, with the text around them.
    static func difference(_ a: DocumentTree, _ b: DocumentTree, _ text: String, before: String) -> String {
        var i = 0
        while i < min(a.blocks.count, b.blocks.count), a.blocks[i] == b.blocks[i] { i += 1 }
        func dump(_ t: DocumentTree, _ k: Int) -> String {
            guard k < t.blocks.count else { return "(none)\n" }
            var one = t
            one.frontMatter = nil
            one.blocks = [t.blocks[k]]
            return "blankBefore=\(t.blocks[k].blankBefore) defs=\(t.blocks[k].definitions)\n" + one.dump(text)
        }
        let lo = max(0, i - 1)
        let start = min(a.blocks.indices.contains(lo) ? a.blocks[lo].offset : 0, b.blocks.indices.contains(lo) ? b.blocks[lo].offset : 0)
        let utf16 = Array(text.utf16)
        let excerpt = String(decoding: utf16[start..<min(utf16.count, start + 400)], as: UTF16.self)
        return "blocks \(a.blocks.count) vs \(b.blocks.count), first difference at \(i)\n--- text from \(start):\n\(excerpt.debugDescription)\n--- incremental:\n\(dump(a, i))--- full:\n\(dump(b, i))--- incremental next:\n\(dump(a, i + 1))--- full next:\n\(dump(b, i + 1))"
    }

    @Test(arguments: 0..<6)
    func randomEditsMatchFullParse(_ seed: Int) throws {
        let docs: [String] = [
            DocGenerator.document(lines: 120, seed: UInt64(seed)),
            try String(contentsOf: fixturesURL.appendingPathComponent("sample.md"), encoding: .utf8),
            DocGenerator.pieces.joined(separator: "\n") + "\n" + DocGenerator.definitions
        ]
        let doc = docs[seed % docs.count]
        let (fullParses, mismatches) = Self.run(doc, edits: 120, seed: UInt64(seed) * 7919 + 1)
        print("incremental seed \(seed): 120 edits, \(fullParses) fell back to a full parse")
        #expect(mismatches.isEmpty, "\(mismatches.count) mismatches; first:\n\(mismatches.first ?? "")")
    }

    @Test func localEditStaysLocal() {
        let text = DocGenerator.document(lines: 2_000, seed: 3)
        var tree = DocumentTree(parsing: text)
        let ns = NSMutableString(string: text)
        let middle = ns.range(of: "A paragraph with", range: NSRange(location: ns.length / 2, length: ns.length / 2)).location
        ns.insert("x", at: middle)
        let result = tree.reparse(ns as String, editedRange: TextSpan(location: middle, length: 1), changeInLength: 1)
        #expect(!result.wasFullParse)
        #expect(result.changedRange.length < 2_000)
        #expect(tree == DocumentTree(parsing: ns as String))
    }

    @Test func definitionChangeReparsesEverything() {
        let text = "See [ref].\n\n[ref]: /a\n"
        var tree = DocumentTree(parsing: text)
        let ns = NSMutableString(string: text)
        ns.replaceCharacters(in: NSRange(location: 13, length: 3), with: "fer")
        let result = tree.reparse(ns as String, editedRange: TextSpan(location: 13, length: 3), changeInLength: 0)
        #expect(result.wasFullParse)
        #expect(tree.blocks[0].node.children.allSatisfy { $0.kind == .text })
    }

    @Test func unclosedFenceGrowsTheRegion() {
        let text = "a\n\nb\n\nc\n\nd\n\ne\n"
        var tree = DocumentTree(parsing: text)
        let ns = NSMutableString(string: text)
        ns.insert("```\n", at: 3)
        let result = tree.reparse(ns as String, editedRange: TextSpan(location: 3, length: 4), changeInLength: 4)
        #expect(tree == DocumentTree(parsing: ns as String))
        #expect(tree.blocks.count == 2)
        #expect(result.changedRange.end == ns.length)
    }
}

@Suite struct ParsePerformance {
    static func ms(_ d: Duration) -> Double { Double(d.components.seconds) * 1_000 + Double(d.components.attoseconds) / 1e15 }

    static func measure(_ text: String, label: String) -> (full: Double, runs: Double, edit: Double) {
        let clock = ContinuousClock()
        var tree: DocumentTree?
        let full = clock.measure { tree = DocumentTree(parsing: text) }
        var runs: [StyleRun] = []
        let runTime = clock.measure { runs = tree!.styleRuns() }
        // Type 20 characters, one at a time, into a paragraph in the middle; time each reparse.
        let ns = NSMutableString(string: text)
        var at = ns.range(of: "A paragraph with", range: NSRange(location: ns.length / 2, length: ns.length / 2)).location
        var worst = Duration.zero
        var total = Duration.zero
        for _ in 0..<20 {
            ns.insert("x", at: at)
            let elapsed = clock.measure {
                tree!.reparse(ns, editedRange: TextSpan(location: at, length: 1), changeInLength: 1)
            }
            worst = max(worst, elapsed)
            total += elapsed
            at += 1
        }
        print(String(format: "MILKWEED_PARSE %@ utf16=%d blocks=%d runs=%d full=%.1fms styleRuns=%.1fms reparse avg=%.3fms worst=%.3fms",
                     label, ns.length, tree!.blocks.count, runs.count, ms(full), ms(runTime), ms(total) / 20, ms(worst)))
        return (ms(full), ms(runTime), ms(worst))
    }

    @Test func tenThousandLines() {
        let text = DocGenerator.document(lines: 10_000, seed: 42)
        #expect(text.reduce(0) { $1 == "\n" ? $0 + 1 : $0 } >= 10_000)
        let numbers = Self.measure(text, label: "10k-lines")
        #if DEBUG
        #expect(numbers.edit < 50)
        #else
        #expect(numbers.edit < 5)
        #endif
    }

    @Test func fiveMegabytes() {
        let text = DocGenerator.megabytes(5)
        let numbers = Self.measure(text, label: "5MB")
        #if DEBUG
        #expect(numbers.edit < 100)
        #else
        #expect(numbers.edit < 5)
        #endif
    }
}
