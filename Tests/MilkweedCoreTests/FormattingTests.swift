import Foundation
import Testing
@testable import MilkweedCore

/// Applies a change to `text` with the caret/selection marked by `|` (caret) or `[` … `]` (selection).
private func run(_ marked: String, _ make: (TextSpan, NSString, DocumentTree) -> TextChange?) -> String? {
    var text = marked
    var selection: TextSpan
    let caret = (text as NSString).range(of: "|")
    if caret.location != NSNotFound {
        text = (text as NSString).replacingCharacters(in: caret, with: "")
        selection = TextSpan(location: caret.location, length: 0)
    } else {
        let a = (text as NSString).range(of: "«"), b = (text as NSString).range(of: "»")
        text = text.replacingOccurrences(of: "«", with: "").replacingOccurrences(of: "»", with: "")
        selection = TextSpan(location: a.location, length: b.location - a.location - 1)
    }
    let ns = text as NSString
    guard let change = make(selection, ns, DocumentTree(parsing: text)) else { return nil }
    let out = NSMutableString(string: change.applied(to: text))
    let s = change.selection
    if s.length == 0 { out.insert("|", at: s.location) } else { out.insert("»", at: s.end); out.insert("«", at: s.location) }
    return out as String
}

private func block(_ style: BlockStyle, _ marked: String) -> String? {
    run(marked) { MarkdownFormatting.apply(style, selection: $0, in: $1, tree: $2) }
}

private func inline(_ style: InlineStyle, _ marked: String) -> String? {
    run(marked) { MarkdownFormatting.toggle(style, selection: $0, in: $1, tree: $2) }
}

@Suite struct BlockStyleTests {
    @Test func headings() {
        #expect(block(.title, "Hel|lo\n") == "# Hel|lo\n")
        #expect(block(.title, "# Hel|lo\n") == "Hel|lo\n")
        #expect(block(.heading, "# Hel|lo\n") == "## Hel|lo\n")
        #expect(block(.subheading, "- Hel|lo") == "### Hel|lo")
        #expect(block(.title, "|") == "# |")
        #expect(block(.body, "Hel|lo\n===\n") == "Hel|lo\n")
        #expect(block(.heading, "Hel|lo\n---\n") == "Hel|lo\n")
    }

    @Test func lists() {
        #expect(block(.bulletedList, "«one\ntwo»\n") == "- «one\n- two»\n")
        #expect(block(.bulletedList, "«- one\n- two»\n") == "«one\ntwo»\n")
        #expect(block(.numberedList, "«one\n\ntwo»") == "1. «one\n\n2. two»")
        #expect(block(.checklist, "- on|e") == "- [ ] on|e")
        #expect(block(.checklist, "- [x] on|e") == "on|e")
        #expect(block(.bulletedList, "1. on|e") == "- on|e")
        #expect(block(.body, "> - [ ] on|e") == "on|e")
    }

    @Test func closingHashesGo() {
        #expect(block(.body, "# Tit|le #\n") == "Tit|le\n")
        #expect(block(.bulletedList, "## Tit|le ##  \n") == "- Tit|le\n")
        #expect(block(.body, "# C#|\n") == "C#|\n")
        #expect(block(.body, "# Tit|le#\n") == "Tit|le#\n")
    }

    @Test func codeInQuotesKeepsTheQuote() {
        #expect(block(.title, "> ```\n> h|i\n> ```\n") == "> # h|i\n")
        #expect(block(.body, "> ```\n> h|i\n> ```\n") == "h|i\n")
    }

    @Test func indentedCode() {
        #expect(block(.monospaced, "    co|de\n") == "co|de\n")
        #expect(block(.body, "    - it|em\n") == "- it|em\n")
    }

    @Test func quotes() {
        #expect(block(.blockQuote, "«one\n\ntwo»") == "> «one\n>\n> two»")
        #expect(block(.blockQuote, "> on|e") == "on|e")
        #expect(block(.title, "> on|e") == "> # on|e")
    }

    @Test func monospaced() {
        #expect(block(.monospaced, "«one\ntwo»\n") == "```\n«one\ntwo»\n```\n")
        #expect(block(.monospaced, "```\non|e\n```\n") == "on|e\n")
        #expect(block(.body, "```swift\nlet| x\n```") == "let| x")
        #expect(block(.title, "```\n# no|t\n```") == "# # no|t")
        #expect(block(.monospaced, "«a ``` b»") == "````\n«a ``` b»\n````")
    }

    @Test func blockStyleAtCaret() {
        let text = "# A\n\n- [ ] b\n\n> c\n\n```\nd\n```\n" as NSString
        let tree = DocumentTree(parsing: text as String)
        func at(_ s: String) -> BlockStyle { MarkdownFormatting.blockStyle(at: text.range(of: s).location, in: text, tree: tree) }
        #expect(at("A") == .title)
        #expect(at("b") == .checklist)
        #expect(at("c") == .blockQuote)
        #expect(at("d") == .monospaced)
    }
}

@Suite struct InlineStyleTests {
    @Test func wrapAndUnwrap() {
        #expect(inline(.bold, "a «word» b") == "a **«word»** b")
        #expect(inline(.bold, "a **«word»** b") == "a «word» b")
        #expect(inline(.bold, "a **wo|rd** b") == "a wo|rd b")
        #expect(inline(.italic, "a wo|rd b") == "a *wo|rd* b")
        #expect(inline(.strikethrough, "a « word » b") == "a  ~~«word»~~  b")
        #expect(inline(.code, "«a`b»") == "``«a`b»``")
        #expect(inline(.bold, "«a **b** c»") == "**«a b c»**")
    }

    @Test func caretBetweenWords() {
        #expect(inline(.bold, "a | b") == "a **|** b")
        // At the inner end of a bold run, ⌘B steps outside it so typing continues plain.
        #expect(inline(.bold, "a **word|** b") == "a **word**| b")
    }
}

@Suite struct LinkAndTaskTests {
    @Test func links() {
        #expect(run("see «docs» now") { MarkdownFormatting.setLink("https://a.b", selection: $0, in: $1, tree: $2) }
                == "see [docs](https://a.b)| now")
        #expect(run("[do|cs](https://old)") { MarkdownFormatting.setLink("https://new", selection: $0, in: $1, tree: $2) }
                == "[do|cs](https://new)")
        #expect(run("[do|cs](https://old)") { MarkdownFormatting.removeLink(selection: $0, in: $1, tree: $2) } == "do|cs")
        #expect(run("a |") { MarkdownFormatting.setLink("x y", selection: $0, in: $1, tree: $2) } == "a [x y](<x y>)|")
        let text = "go [here](https://h.example) now" as NSString
        let info = MarkdownFormatting.link(at: TextSpan(location: 6, length: 0), in: text, tree: DocumentTree(parsing: text as String))
        #expect(info?.url == "https://h.example")
        #expect(info?.text == "here")
    }

    @Test func tasks() {
        #expect(run("- [ ] a|") { MarkdownFormatting.toggleTask(at: 0, selection: $0, in: $1, tree: $2) } == "- [x] a|")
        #expect(run("- [x] a|") { MarkdownFormatting.toggleTask(at: 0, selection: $0, in: $1, tree: $2) } == "- [ ] a|")
        #expect(run("- a|") { MarkdownFormatting.toggleTask(at: 0, selection: $0, in: $1, tree: $2) } == nil)
    }
}

@Suite struct LiveEditTests {
    private func protect(_ text: String, _ range: Range<Int>, _ replacement: String) -> String {
        let ns = text as NSString
        let edit = MarkdownFormatting.protectedEdit(range: TextSpan(range), replacement: replacement, in: ns, tree: DocumentTree(parsing: text))
        return TextChange(range: edit.range, replacement: edit.replacement, selection: TextSpan(location: 0, length: 0)).applied(to: text)
    }

    @Test func deletingTheLastCharacterRemovesTheMarkers() {
        #expect(protect("a **b** c", 4..<5, "") == "a  c")
        #expect(protect("a ***b*** c", 5..<6, "") == "a  c")
        #expect(protect("a `b` c", 3..<4, "") == "a  c")
    }

    @Test func editsThatCutAConstructKeepItsMarkers() {
        #expect(protect("**bold** plain", 4..<11, "") == "**bo**ain")
        #expect(protect("plain **bold**", 2..<9, "x") == "plx**old**")
        #expect(protect("**bold**", 3..<4, "") == "**bld**")
    }

    @Test func prefixesAndNewlines() {
        func nl(_ marked: String) -> String? {
            run(marked) { s, t, tree in MarkdownFormatting.newline(at: s.location, in: t, tree: tree, newline: "\n") }
        }
        #expect(nl("- one|") == "- one\n- |")
        #expect(nl("3. one|") == "3. one\n4. |")
        #expect(nl("- [x] one|") == "- [x] one\n- [ ] |")
        #expect(nl("- |") == "|")
        #expect(nl("> one|") == "> one\n> |")
        #expect(nl("plain|") == nil)
        #expect(nl("```\nco|de\n```") == nil)
        #expect(run("- [ ] |one") { s, t, _ in MarkdownFormatting.removeInnermostPrefix(atLineOf: s.location, in: t) } == "|one")
        #expect(run("> # |one") { s, t, _ in MarkdownFormatting.removeInnermostPrefix(atLineOf: s.location, in: t) } == "> |one")
    }

    @Test func copiedMarkdown() {
        func copy(_ text: String, _ range: Range<Int>) -> String {
            MarkdownFormatting.markdown(for: TextSpan(range), in: text as NSString, tree: DocumentTree(parsing: text))
        }
        // "bold" selected inside its hidden markers copies with them.
        #expect(copy("a **bold** b", 4..<8) == "**bold**")
        #expect(copy("a **bold** b", 4..<6) == "bo")
        #expect(copy("# Title\n", 2..<7) == "# Title")
        #expect(copy("# Title\n", 2..<4) == "Ti")
        #expect(copy("x [a](u) y", 3..<4) == "[a](u)")
    }

    @Test func conversions() {
        func conv(_ text: String) -> Conversion? {
            MarkdownFormatting.conversion(endingAt: (text as NSString).length, in: text as NSString, tree: DocumentTree(parsing: text))
        }
        #expect(conv("a **bold**")?.name == "Bold")
        #expect(conv("a **bold**")?.spans == [TextSpan(2..<10)])
        #expect(conv("a *it*")?.name == "Italic")
        #expect(conv("# ")?.name == "Title")
        #expect(conv("- ")?.name == "Bulleted List")
        #expect(conv("- [ ] ")?.name == "Checklist")
        #expect(conv("a **bold")?.name == nil)
    }
}

@Suite struct LivePresentationTests {
    private func present(_ text: String, caret: Int? = nil) -> LivePresentation {
        LivePresentation(tree: DocumentTree(parsing: text), text: text as NSString, range: TextSpan(location: 0, length: (text as NSString).length), caret: caret)
    }

    private func hidden(_ p: LivePresentation) -> [TextSpan] {
        p.runs.compactMap { if case .hidden = $0.style { $0.range } else { nil } }
    }

    @Test func inlineMarkersHide() {
        let p = present("a **b** *c* `d` [e](f)")
        #expect(hidden(p) == [TextSpan(2..<4), TextSpan(5..<7), TextSpan(8..<9), TextSpan(10..<11), TextSpan(12..<13),
                              TextSpan(14..<15), TextSpan(16..<17), TextSpan(18..<22)])
        #expect(p.runs.contains { $0.style == .link(url: "f") && $0.range == TextSpan(17..<18) })
    }

    @Test func unclosedStaysPlain() {
        #expect(hidden(present("a **b")).isEmpty)
    }

    @Test func prefixesConvertOnSpace() {
        #expect(hidden(present("#", caret: 1)).isEmpty)
        #expect(present("#", caret: 1).lines.first?.kind == .body)
        #expect(hidden(present("# ", caret: 2)) == [TextSpan(0..<2)])
        #expect(present("# T").lines.first?.kind == .heading(level: 1))
        let list = present("- [x] a\n2. b")
        #expect(list.lines.map(\.marker) == [.task(checked: true), .number(2)])
    }

    @Test func codeBlockFencesHide() {
        let p = present("```swift\nlet x\n```\n")
        #expect(hidden(p) == [TextSpan(0..<9), TextSpan(14..<18)])
        #expect(p.lines.map(\.kind) == [.fence(opening: true), .code(top: false, bottom: false), .fence(opening: false)])
    }

    @Test func outOfScopeStaysSource() {
        let p = present("$x$ and [^1]\n\n[^1]: n\n")
        #expect(hidden(p).isEmpty)
        #expect(p.lines.last { $0.range.length > 1 }?.kind == .source(monospaced: false))
    }

    @Test func aPrefixBeingTypedStaysUntilTheCaretLeaves() {
        let text = "## Title" as NSString
        let typing = LivePresentation(tree: DocumentTree(parsing: text as String), text: text, range: TextSpan(0..<8), caret: 8, typingLine: 0)
        #expect(hidden(typing).isEmpty)
        #expect(typing.lines.first?.kind == .body)
        let left = LivePresentation(tree: DocumentTree(parsing: text as String), text: text, range: TextSpan(0..<8), caret: nil, typingLine: 0)
        #expect(left.lines.first?.kind == .heading(level: 2))
    }

    @Test func listIndentInCodeBlocksHides() {
        let text = "1. a\n\n   ```\n   code\n   ```\n"
        let p = present(text)
        // The item's three-space indent before `code` is hidden; the code itself isn't.
        #expect(hidden(p).contains(TextSpan(13..<16)))
        #expect(p.lines.first { $0.copySpan != nil }?.copySpan == TextSpan(13..<20))
    }

    @Test func listParagraphAfterCodeBlockHidesItsIndent() {
        let text = "4. Export:\n\n   ```\n   node\n   ```\n\n   This writes it.\n"
        let p = present(text)
        let start = (text as NSString).range(of: "   This").location
        #expect(hidden(p).contains { $0.location <= start && $0.end >= start + 3 }, "\(hidden(p))")
    }

    @Test func tablesHidePipesAndTheDelimiterRow() {
        let text = "| Path | Holds |\n|---|---:|\n| `a.md` | All of it |\n"
        let p = present(text)
        #expect(p.lines.map(\.kind) == [.tableRow(header: true), .collapsed, .tableRow(header: false)])
        // Leading "| ", " | " between cells, " |" at the end, and the line break plus delimiter row.
        #expect(hidden(p).contains(TextSpan(0..<2)))
        #expect(hidden(p).contains(TextSpan(6..<9)))
        #expect(hidden(p).contains(TextSpan(14..<16)))
        #expect(hidden(p).contains(TextSpan(16..<27)))
        let table = p.lines[0].table?.table
        #expect(table?.alignments == [.none, .right])
        #expect(table?.rows.count == 2)
        #expect(table?.rows[1].cells.map { (text as NSString).substring(with: $0.content.nsRange) } == ["`a.md`", "All of it"])
        // The cell's inline code still renders.
        #expect(p.runs.contains { $0.style == .code })
    }

    @Test func revealedShowsMarkers() {
        let text = "a **b**"
        let p = LivePresentation(tree: DocumentTree(parsing: text), text: text as NSString, range: TextSpan(0..<7), revealed: [TextSpan(2..<7)])
        #expect(hidden(p).isEmpty)
    }

    @Test func setextWaitsForTheCaret() {
        #expect(present("Title\n-", caret: 7).lines.first?.kind == .body)
        #expect(present("Title\n---\n", caret: 10).lines.first?.kind == .heading(level: 2))
    }
}
