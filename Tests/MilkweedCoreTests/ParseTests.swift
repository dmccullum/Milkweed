import Foundation
import Testing
@testable import MilkweedCore

/// All markers of a parse, in text order, as (kind, source text).
func markers(_ text: String) -> [String] {
    let tree = DocumentTree(parsing: text)
    let utf16 = Array(text.utf16)
    var all: [Marker] = []
    for node in tree.nodes { node.walk { n, _ in all += n.markers } }
    return all.sorted { $0.range.location < $1.range.location }.map {
        "\($0.kind):" + String(decoding: utf16[$0.range.range], as: UTF16.self)
    }
}

/// The source text of every node of a kind.
func sources(_ text: String, where match: (NodeKind) -> Bool) -> [String] {
    let tree = DocumentTree(parsing: text)
    let utf16 = Array(text.utf16)
    var out: [String] = []
    for node in tree.nodes {
        node.walk { n, _ in if match(n.kind) { out.append(String(decoding: utf16[n.range.range], as: UTF16.self)) } }
    }
    return out
}

func source(_ text: String, _ range: TextSpan) -> String {
    String(decoding: Array(text.utf16)[range.range], as: UTF16.self)
}

@Suite struct BlockMarkers {
    @Test func atxHeadings() {
        #expect(markers("# Title\n") == ["headingPrefix:# "])
        #expect(markers("###   Spaced   ###  \n") == ["headingPrefix:###   ", "headingSuffix:   ###  "])
        #expect(markers("# foo#\n") == ["headingPrefix:# "])
        #expect(markers("# foo \\#\n") == ["headingPrefix:# ", "escape:\\"])
        #expect(markers("#\n") == ["headingPrefix:#"])
        #expect(markers("  ## Indented\n") == ["headingPrefix:## "])
        let tree = DocumentTree(parsing: "## Two *it* `c` ##\n")
        let heading = tree.blocks[0].node
        #expect(heading.kind == .heading(level: 2, setext: false))
        #expect(source("## Two *it* `c` ##\n", heading.content) == "Two *it* `c`")
        #expect(heading.plainText == "Two it c")
    }

    @Test func setextHeadings() {
        #expect(markers("Title\n=====\n") == ["setextUnderline:====="])
        #expect(markers("Two\nlines\n---\n") == ["setextUnderline:---"])
        let tree = DocumentTree(parsing: "Two\nlines\n  ---  \n")
        #expect(tree.blocks[0].node.kind == .heading(level: 2, setext: true))
        #expect(tree.outline.map(\.title) == ["Two lines"])
    }

    @Test func blockQuotes() {
        #expect(markers("> a\n> b\nlazy\n") == ["blockQuote:> ", "blockQuote:> "])
        #expect(markers("> > nested\n>\n> x\n") == ["blockQuote:> ", "blockQuote:> ", "blockQuote:>", "blockQuote:> "])
        #expect(markers(">\tTab\n") == ["blockQuote:>\t"])
    }

    @Test func lists() {
        #expect(markers("- a\n- b\n") == ["listBullet:- ", "listBullet:- "])
        #expect(markers("1. one\n2)  two\n") == ["listNumber:1. ", "listNumber:2)  "])
        #expect(markers("1. one\n2. two\n10. ten\n") == ["listNumber:1. ", "listNumber:2. ", "listNumber:10. "])
        #expect(markers("- a\n  - b\n    - c\n") == ["listBullet:- ", "listBullet:- ", "listBullet:- "])
        #expect(markers("-     code\n") == ["listBullet:- "])
        #expect(markers("> - quoted\n>   item\n") == ["blockQuote:> ", "listBullet:- ", "blockQuote:> "])
        let tree = DocumentTree(parsing: "* a\n\n* b\n")
        #expect(tree.blocks[0].node.kind == .list(ordered: false, start: 0, tight: false))
    }

    @Test func taskLists() {
        #expect(markers("- [ ] open\n- [x] done\n- [X] Done\n") == [
            "listBullet:- ", "taskBox:[ ] ", "listBullet:- ", "taskBox:[x] ", "listBullet:- ", "taskBox:[X] "
        ])
        let items = DocumentTree(parsing: "- [ ] open\n- [x] done\n- plain\n").blocks[0].node.children.map(\.kind)
        #expect(items == [.listItem(task: .unchecked), .listItem(task: .checked), .listItem(task: nil)])
    }

    @Test func fencedCode() {
        #expect(markers("```swift title=x\nlet a = 1\n```\n") == ["codeFence:```", "codeInfo:swift title=x", "codeFence:```"])
        #expect(markers("~~~~\n~~~\n~~~~\n") == ["codeFence:~~~~", "codeFence:~~~~"])
        #expect(markers("```\nunclosed\n") == ["codeFence:```"])
        #expect(markers("> ```\n> code\n> ```\n") == ["blockQuote:> ", "codeFence:```", "blockQuote:> ", "blockQuote:> ", "codeFence:```"])
        let text = "```swift\nlet a = 1\n```\n"
        let block = DocumentTree(parsing: text).blocks[0].node
        #expect(block.kind == .codeBlock(language: "swift", fenced: true))
        #expect(source(text, block.content) == "let a = 1")
        #expect(markers("    indented\n") == [])
    }

    @Test func thematicBreaksAndHTML() {
        #expect(markers("***\n- - -\n___\n") == ["thematicBreak:***", "thematicBreak:- - -", "thematicBreak:___"])
        #expect(sources("<div>\n*not emphasis*\n</div>\n") { $0 == .htmlBlock } == ["<div>\n*not emphasis*\n</div>"])
        #expect(markers("<!-- c -->\n") == [])
    }

    @Test func tables() {
        let text = "| a | b |\n|---|:-:|\n| *c* | d \\| e |\nf | g\n"
        #expect(markers(text) == [
            "tablePipe:|", "tablePipe:|", "tablePipe:|", "tableDelimiterRow:|---|:-:|",
            "tablePipe:|", "emphasis:*", "emphasis:*", "tablePipe:|", "escape:\\", "tablePipe:|", "tablePipe:|"
        ])
        let table = DocumentTree(parsing: text).blocks[0].node
        #expect(table.kind == .table(alignments: [.none, .center]))
        #expect(table.children.count == 3)
        #expect(table.children[0].kind == .tableRow(header: true))
        #expect(table.children[1].children.map { source(text, $0.content) } == ["*c*", "d \\| e"])
        #expect(table.children[2].children.map { source(text, $0.content) } == ["f", "g"])
    }

    @Test func tableAfterParagraph() {
        let text = "intro\n| a | b |\n| - | - |\n"
        let tree = DocumentTree(parsing: text)
        #expect(tree.blocks.map(\.node.kind) == [.paragraph, .table(alignments: [.none, .none])])
        #expect(source(text, tree.blocks[1].range) == "| a | b |\n| - | - |")
    }

    @Test func footnotes() {
        let text = "Text[^1] and [^note].\n\n[^1]: One.\n[^note]: Two\n    more.\n"
        #expect(markers(text) == ["footnoteReference:[^1]", "footnoteReference:[^note]", "footnoteDefinition:[^1]: ", "footnoteDefinition:[^note]: "])
        let tree = DocumentTree(parsing: text)
        #expect(tree.blocks.map(\.node.kind) == [.paragraph, .footnoteDefinition(label: "1"), .footnoteDefinition(label: "note")])
        // An unreferenced definition is still a definition, and a reference without one is text.
        #expect(markers("[^x]: unused\n") == ["footnoteDefinition:[^x]: "])
        #expect(markers("no[^def]\n") == [])
    }

    @Test func linkReferenceDefinitions() {
        let text = "[foo]: /url \"title\"\n[bar]:\n  <other>\n\nSee [foo] and [Bar][].\n"
        #expect(markers(text) == [
            "linkDefinition:[foo]: ", "linkDefinition:[bar]:", "linkOpen:[", "linkClose:]", "linkOpen:[", "linkClose:][]"
        ])
        let kinds = DocumentTree(parsing: text).blocks.map(\.node.kind)
        #expect(kinds == [.linkDefinition(label: "foo", destination: "/url"), .linkDefinition(label: "bar", destination: "other"), .paragraph])
        // A definition at the start of a paragraph, and inside a quote.
        #expect(markers("[a]: /a\ntext [a]\n") == ["linkDefinition:[a]: ", "linkOpen:[", "linkClose:]"])
        #expect(markers("> [q]: /q\n> [q]\n") == ["blockQuote:> ", "linkDefinition:[q]: ", "blockQuote:> ", "linkOpen:[", "linkClose:]"])
    }
}

@Suite struct InlineMarkers {
    @Test func emphasis() {
        #expect(markers("*a* _b_ **c** __d__\n") == [
            "emphasis:*", "emphasis:*", "emphasis:_", "emphasis:_", "strong:**", "strong:**", "strong:__", "strong:__"
        ])
        #expect(markers("***both***\n") == ["emphasis:*", "strong:**", "strong:**", "emphasis:*"])
        #expect(markers("**a *b* c**\n") == ["strong:**", "emphasis:*", "emphasis:*", "strong:**"])
        #expect(markers("*multi\nline*\n") == ["emphasis:*", "emphasis:*"])
        #expect(markers("not * emphasis *\n") == [])
    }

    @Test func strikethroughAndCode() {
        #expect(markers("~~gone~~ ~one~\n") == ["strikethrough:~~", "strikethrough:~~", "strikethrough:~", "strikethrough:~"])
        #expect(markers("`code` ``a ` b``\n") == ["codeSpan:`", "codeSpan:`", "codeSpan:``", "codeSpan:``"])
        let text = "a `x *y*` b\n"
        let code = DocumentTree(parsing: text).blocks[0].node.children[1]
        #expect(code.kind == .code)
        #expect(source(text, code.content) == "x *y*")
    }

    @Test func links() {
        #expect(markers("[text](/url \"title\")\n") == ["linkOpen:[", "linkClose:](/url \"title\")"])
        #expect(markers("[a](<b c> 'd')\n") == ["linkOpen:[", "linkClose:](<b c> 'd')"])
        #expect(markers("[a](\n/b\n)\n") == ["linkOpen:[", "linkClose:](\n/b\n)"])
        #expect(markers("![alt *x*](i.png)\n") == ["imageBang:!", "linkOpen:[", "emphasis:*", "emphasis:*", "linkClose:](i.png)"])
        #expect(markers("[ref]: /r\n\n[a][ref] [ref][] [ref]\n") == [
            "linkDefinition:[ref]: ", "linkOpen:[", "linkClose:][ref]", "linkOpen:[", "linkClose:][]", "linkOpen:[", "linkClose:]"
        ])
        let text = "[**b**](https://x.y)\n"
        let link = DocumentTree(parsing: text).blocks[0].node.children[0]
        #expect(link.kind == .link(destination: "https://x.y", title: nil))
        #expect(source(text, link.content) == "**b**")
    }

    @Test func autolinks() {
        #expect(markers("<https://a.b> <me@x.org>\n") == ["autolinkBracket:<", "autolinkBracket:>", "autolinkBracket:<", "autolinkBracket:>"])
        let text = "Visit www.example.com or https://x.org/p, mail a@b.co.\n"
        #expect(markers(text) == [])
        #expect(sources(text) { if case .link = $0 { true } else { false } } == ["www.example.com", "https://x.org/p", "a@b.co"])
        let kinds = DocumentTree(parsing: text).blocks[0].node.children.compactMap { if case .link(let d, _) = $0.kind { d } else { nil } }
        #expect(kinds == ["http://www.example.com", "https://x.org/p", "mailto:a@b.co"])
    }

    @Test func breaksAndEscapes() {
        #expect(markers("a  \nb\\\nc\n") == ["hardBreak:  ", "hardBreak:\\"])
        #expect(markers("\\*not\\* \\\\ \\a\n") == ["escape:\\", "escape:\\", "escape:\\"])
        #expect(markers("&amp; &#42; &copy;\n") == [])
        // Entities decode in cmark's text; the source ranges still cover what is written.
        let text = "x &ouml; &NotEqualTilde; &#x1F600; y *z*\n"
        #expect(DocumentTree(parsing: text).alignmentFailures == 0)
        #expect(markers(text) == ["emphasis:*", "emphasis:*"])
    }

    @Test func inlineHTML() {
        #expect(sources("a <span class=\"x\">b</span>\n") { $0 == .inlineHTML } == ["<span class=\"x\">", "</span>"])
    }
}

@Suite struct Unicode {
    /// Ranges are UTF-16: emoji (surrogate pairs), combining marks and CJK land on the right characters.
    @Test func utf16Offsets() {
        let text = "# 🎉 Party\n\n👨‍👩‍👧‍👦 **家族** e\u{301} *ü*\n"
        #expect(markers(text) == ["headingPrefix:# ", "strong:**", "strong:**", "emphasis:*", "emphasis:*"])
        #expect(sources(text) { $0 == .strong } == ["**家族**"])
        #expect(sources(text) { $0 == .emphasis } == ["*ü*"])
        #expect(DocumentTree(parsing: text).outline.first?.title == "🎉 Party")
    }

    @Test func crlfAndCR() {
        let text = "# A\r\n\r\n> b\r\n> *c*\r\n\r\n```\r\nx\r\n```\r\n"
        #expect(markers(text) == ["headingPrefix:# ", "blockQuote:> ", "blockQuote:> ", "emphasis:*", "emphasis:*", "codeFence:```", "codeFence:```"])
        #expect(markers("a\rb *c*\r") == ["emphasis:*", "emphasis:*"])
        #expect(DocumentTree(parsing: text).rangeProblems(in: text).isEmpty)
    }

    @Test func nul() {
        let text = "a\u{0}b *c*\n"
        #expect(DocumentTree(parsing: text).alignmentFailures == 0)
        #expect(markers(text) == ["emphasis:*", "emphasis:*"])
    }
}

@Suite struct FrontMatter {
    @Test func splitsOut() throws {
        let text = "---\ntitle: X\ntags: [a]\n---\n# Heading\n"
        let tree = DocumentTree(parsing: text)
        let fm = try #require(tree.frontMatter)
        #expect(source(text, fm.range) == "---\ntitle: X\ntags: [a]\n---")
        #expect(source(text, fm.content) == "title: X\ntags: [a]")
        #expect(fm.markers.map { source(text, $0.range) } == ["---", "---"])
        #expect(tree.bodyStart == 27)
        // Offsets stay relative to the whole file.
        #expect(tree.blocks[0].range.location == 27)
        #expect(tree.outline.map(\.title) == ["Heading"])
    }

    @Test func dotsCloseAndCRLF() throws {
        let text = "---\r\na: 1\r\n...\r\nBody\r\n"
        let fm = try #require(DocumentTree(parsing: text).frontMatter)
        #expect(source(text, fm.range) == "---\r\na: 1\r\n...")
        #expect(source(text, fm.content) == "a: 1")
    }

    @Test func emptyAndBOM() throws {
        let empty = DocumentTree(parsing: "---\n---\nx\n")
        #expect(empty.frontMatter.map { $0.content.length } == 0)
        let bom = "\u{FEFF}---\nk: v\n---\n# T\n"
        let tree = DocumentTree(parsing: bom)
        #expect(tree.frontMatter?.range.location == 1)
        #expect(tree.outline.map(\.title) == ["T"])
    }

    @Test func notFrontMatter() {
        // Unclosed, not at the start, or not exactly `---`: Markdown as usual.
        #expect(DocumentTree(parsing: "---\nno close\n").frontMatter == nil)
        #expect(DocumentTree(parsing: "\n---\na\n---\n").frontMatter == nil)
        #expect(DocumentTree(parsing: "----\na\n----\n").frontMatter == nil)
        #expect(DocumentTree(parsing: "---\n# Not a heading\n---\n").outline.isEmpty)
    }
}

@Suite struct Math {
    func math(_ text: String) -> [String] {
        sources(text) {
            switch $0 {
            case .math, .mathBlock: true
            default: false
            }
        }
    }

    @Test func inline() {
        #expect(math("Euler $e^{i\\pi} + 1 = 0$ ok\n") == ["$e^{i\\pi} + 1 = 0$"])
        #expect(math("$a_1$ and $b_2$\n") == ["$a_1$", "$b_2$"])
        #expect(markers("$a*b*c$\n") == ["mathDelimiter:$", "mathDelimiter:$"])
        // Not math: prices, spaces inside the delimiters, escaped dollars, code.
        #expect(math("costs $5 and $10\n") == [])
        #expect(math("$ a $\n") == [])
        #expect(math("\\$a$ `$b$`\n") == [])
        #expect(math("**$x$**\n") == ["$x$"])
    }

    @Test func display() {
        #expect(math("$$x^2$$\n") == ["$$x^2$$"])
        let block = "$$\n\\begin{aligned}\n- a &= b \\\\\n# c &= d\n\\end{aligned}\n$$\n"
        let tree = DocumentTree(parsing: block)
        #expect(tree.blocks.count == 1)
        #expect(tree.blocks[0].node.kind == .mathBlock)
        #expect(tree.blocks[0].node.markers.map { source(block, $0.range) } == ["$$", "$$"])
        #expect(DocumentTree(parsing: "Text $$a+b$$ inline\n").blocks[0].node.kind == .paragraph)
        #expect(tree.rangeProblems(in: block).isEmpty)
    }

    @Test func mathFence() {
        let text = "```math\nx^2\n```\n"
        let runs = DocumentTree(parsing: text).styleRuns()
        #expect(runs.contains { $0.role == .math(display: true) && source(text, $0.range) == "x^2" })
    }
}

@Suite struct Outline {
    @Test func headings() {
        let text = """
        # One
        Para
        ## Two *em* [link](x) `code`
        Setext
        ------
        ```
        # not a heading
        ```
        > # quoted
        ### Three ###

        """
        let outline = DocumentTree(parsing: text).outline
        #expect(outline.map(\.level) == [1, 2, 2, 3])
        #expect(outline.map(\.title) == ["One", "Two em link code", "Setext", "Three"])
        #expect(source(text, outline[3].range) == "### Three ###")
        #expect(source(text, outline[3].titleRange) == "Three")
    }

    @Test func entitiesAndEscapes() {
        #expect(DocumentTree(parsing: "# A &amp; B \\* C\n").outline.first?.title == "A & B * C")
        #expect(DocumentTree(parsing: "# Sum $x+y$\n").outline.first?.title == "Sum $x+y$")
    }
}

@Suite struct StyleRunTests {
    @Test func roles() {
        let text = "# H *e*\n\n> - [x] **s** [l](u)\n"
        // cmark-gfm doesn't see task boxes in lists inside block quotes; neither does Milkweed.
        let runs = DocumentTree(parsing: text).styleRuns()
        let described = runs.map { "\($0.role)=\(source(text, $0.range))" }
        #expect(described == [
            "heading(level: 1)=# H *e*", "emphasis=*e*", "marker(MilkweedCore.MarkerKind.emphasis)=*",
            "marker(MilkweedCore.MarkerKind.emphasis)=*", "marker(MilkweedCore.MarkerKind.headingPrefix)=# ",
            "quote(depth: 1)=> - [x] **s** [l](u)", "listItem(depth: 1)=- [x] **s** [l](u)",
            "strong=**s**", "marker(MilkweedCore.MarkerKind.strong)=**", "marker(MilkweedCore.MarkerKind.strong)=**",
            "link(url: \"u\")=[l](u)", "marker(MilkweedCore.MarkerKind.linkOpen)=[", "marker(MilkweedCore.MarkerKind.linkClose)=](u)",
            "marker(MilkweedCore.MarkerKind.listBullet)=- ",
            "marker(MilkweedCore.MarkerKind.blockQuote)=> "
        ])
    }

    @Test func tasks() {
        let text = "- [x] done\n  1. [ ] nested\n"
        let runs = DocumentTree(parsing: text).styleRuns().filter {
            switch $0.role {
            case .task, .listItem, .marker(.taskBox): true
            default: false
            }
        }
        #expect(runs.map { "\($0.role)=\(source(text, $0.range))" } == [
            "listItem(depth: 1)=- [x] done\n  1. [ ] nested", "task(checked: true)=- [x] done\n  1. [ ] nested",
            "listItem(depth: 2)=1. [ ] nested", "task(checked: false)=1. [ ] nested",
            "marker(MilkweedCore.MarkerKind.taskBox)=[ ] ", "marker(MilkweedCore.MarkerKind.taskBox)=[x] "
        ])
    }

    @Test func rangeAndSelection() {
        let text = "# A\n\npara *x*\n\n# B\n"
        let tree = DocumentTree(parsing: text)
        let middle = tree.styleRuns(in: TextSpan(location: 7, length: 2))
        #expect(middle.allSatisfy { $0.range.location >= 5 && $0.range.end <= 13 })
        let selected = tree.styleRuns(selection: TextSpan(location: 11, length: 0))
        #expect(selected.filter(\.atSelection).map { source(text, $0.range) } == ["*x*", "*", "*"])
    }
}

@Suite struct ParseRoundTrip {
    /// Parsing reads the text and never changes it: saving after a parse writes the same bytes.
    @Test(arguments: Fixture.all)
    func parseLeavesBytesAlone(_ fixture: Fixture) throws {
        let model = try MarkdownText(data: Data(fixture.bytes))
        let tree = DocumentTree(parsing: model.text)
        #expect([UInt8](model.data()) == fixture.bytes)
        #expect(tree.length == model.text.utf16.count)
        #expect(tree.rangeProblems(in: model.text).isEmpty)
    }

    @Test func sampleFixture() throws {
        let url = fixturesURL.appendingPathComponent("sample.md")
        let data = try Data(contentsOf: url)
        let model = try MarkdownText(data: data)
        let tree = DocumentTree(parsing: model.text)
        #expect(tree.frontMatter != nil)
        #expect(tree.alignmentFailures == 0)
        #expect(tree.rangeProblems(in: model.text).isEmpty, "\(tree.dump(model.text))")
        #expect(tree.outline.map(\.title) == ["Milkweed sample ¶", "Lists", "Table"])
        #expect(model.data() == data)
    }
}
