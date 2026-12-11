import Foundation
import Testing
@testable import MilkweedCore

@Suite struct PasteTests {
    /// Pastes over the part of `marked` between `|`s (`¦`, to leave `|` for tables), or at the one `¦`; shows the caret as `¦`.
    private func paste(_ markdown: String, _ marked: String) -> String {
        let parts = marked.components(separatedBy: "¦")
        let text = parts.joined()
        let start = parts[0].utf16.count, end = parts.count > 2 ? start + parts[1].utf16.count : start
        switch MarkdownFormatting.paste(markdown, over: TextSpan(start..<end), in: text as NSString, tree: DocumentTree(parsing: text)) {
        case .inline(let s): return parts[0] + s + "¦" + (parts.last ?? "")
        case .blocks(let change):
            let out = NSMutableString(string: change.applied(to: text))
            out.insert("¦", at: change.selection.location)
            return out as String
        case nil: return marked
        }
    }

    @Test func inline() {
        #expect(paste("**bold**", "a ¦ b") == "a **bold**¦ b")
        #expect(paste("one\ntwo\n", "- a¦") == "- aone\n  two¦")
        #expect(paste("one\ntwo", "> ¦") == "> one\n> two¦")
        #expect(paste("one\r\ntwo", "# a ¦") == "# a one two¦")
        #expect(paste("# x", "```\na¦\n```") == "```\na# x¦\n```")
    }

    @Test func blocks() {
        #expect(paste("# Title\n\nText", "¦") == "# Title\n\nText¦")
        #expect(paste("# Title", "one ¦two") == "one \n\n# Title\n\n¦two")
        #expect(paste("# Title", "one\n¦") == "one\n\n# Title¦")
        #expect(paste("- a\n- b", "x¦\ny") == "x\n\n- a\n- b¦\n\ny")
        #expect(paste("# New", "# ¦Old¦\n\nText") == "# New¦\n\nText")
        #expect(paste("- b\n- c", "- a¦\n- d") == "- a\n- b\n- c¦\n- d")
        #expect(paste("- b\n- c", "- a\n- ¦") == "- a\n- b\n- c¦")
        #expect(paste("# T\n\nx", "> a¦") == "> a\n>\n> # T\n>\n> x¦")
        #expect(paste("# T", "a **bo¦ld** b") == "a **bold**\n\n# T\n\n¦b")
        #expect(paste("- z", "¦# a\n\ntext¦") == "- z¦")
    }

    @Test func tables() {
        let table = "| a | b |\n| --- | --- |\n| 1 | 2 |"
        #expect(paste(table, "x¦") == "x\n\n\(table)\n\n¦")
        #expect(paste(table, "¦\nnext") == "\(table)\n\n¦\n\nnext")
        #expect(paste(table, "¦\n\nnext") == "\(table)\n\n¦next")
        #expect(MarkdownFormatting.cells(in: table) == [["a", "b"], ["1", "2"]])
        #expect(MarkdownFormatting.cells(in: "a\tb\n1\t2|3\n") == [["a", "b"], ["1", "2\\|3"]])
        #expect(MarkdownFormatting.cells(in: "plain") == nil)
        #expect(MarkdownFormatting.table(of: [["a", "b"], ["1"]]) == "| a | b |\n| --- | --- |\n| 1 |  |")
        let edit = MarkdownFormatting.pasteCells([["x", "y"], ["z", ""]], at: TablePosition(tableStart: 0, row: 1, column: 1, rows: 2, columns: 2),
                                                 in: table as NSString, tree: DocumentTree(parsing: table))
        #expect(edit?.change.applied(to: table) == "| a | b |  |\n| --- | --- | --- |\n| 1 | x | y |\n|  | z |  |")
        #expect(MarkdownFormatting.singleLine("# One\n\n- **two**\n- three") == "One **two** three")
    }

    @Test func detection() {
        #expect(MarkdownFormatting.looksLikeMarkdown("# Title"))
        #expect(MarkdownFormatting.looksLikeMarkdown("see [a](b)"))
        #expect(!MarkdownFormatting.looksLikeMarkdown("Call __init__ at https://a.b, 2 * 3 * 4"))
        #expect(!MarkdownFormatting.hasFormatting("one\n\ntwo"))
        #expect(MarkdownFormatting.hasFormatting("one *two*"))
    }

    private func md(_ html: String) -> String { HTMLToMarkdown.convert(html) ?? "nil" }

    @Test func html() {
        #expect(md("<h2>Título — <b>x</b></h2><p>Some <b>bold </b>and <i>it</i><br>next&nbsp;line</p>") == "## Título — x\n\nSome **bold** and *it*\\\nnext line")
        #expect(md("<p>A <a href='https://a.b/c?d=1'>link</a> and <code>code</code>, <del>gone</del></p>") == "A [link](https://a.b/c?d=1) and `code`, ~~gone~~")
        #expect(md("<ul><li>a<ul><li>b</li></ul></li><li><p>c</p></li></ul>") == "- a\n  - b\n- c")
        #expect(md("<ol><li>a</li><li>b</li></ol>") == "1. a\n2. b")
        #expect(md("<ul><li><input type=checkbox checked> done</li><li><input type=checkbox> not</li></ul>") == "- [x] done\n- [ ] not")
        #expect(md("<blockquote><p>a</p><p>b</p></blockquote><hr><p>c</p>") == "> a\n>\n> b\n\n---\n\nc")
        #expect(md("<pre><code class='language-swift'>let x = 1\n  let y\n</code></pre>") == "```swift\nlet x = 1\n  let y\n```")
        #expect(md("<table><thead><tr><th>A</th><th>B</th></tr></thead><tbody><tr><td>1</td><td align=right>x|<b>y</b></td></tr></tbody></table>")
                == "| A | B |\n| --- | --: |\n| 1 | x\\|**y** |")
    }

    @Test func htmlMergedCellsAndLongLists() {
        #expect(md("<table><tr><td colspan=2>A1</td><td>B1</td></tr><tr><td>x</td><td>y</td></tr></table>")
                == "| A1 |  | B1 |\n| --- | --- | --- |\n| x | y |  |")
        #expect(md("<table><tr><th>A</th><th>B</th></tr><tr><td rowspan=2>1</td><td>2</td></tr><tr><td>3</td></tr></table>")
                == "| A | B |\n| --- | --- |\n| 1 | 2 |\n|  | 3 |")
        #expect(md("<ol start=9223372036854775807><li>x</li></ol>") == "1. x")
        #expect(md("<ol start=-3><li>x</li></ol>") == "1. x")
        #expect(md("<ol start=7><li>x</li><li>y</li></ol>") == "7. x\n8. y")
    }

    @Test func htmlFromWordProcessors() {
        // Google Docs wraps everything in a bold tag that isn't bold.
        #expect(md("<b style='font-weight:normal'><p><span style='font-weight:400'>a </span><span style='font-weight:700'>b</span></p></b>") == "a **b**")
        // AppKit's own, from rich text: a heading is only a larger font.
        let cocoa = """
        <html><head><meta name="Generator" content="Cocoa HTML Writer"><style type="text/css">
        p.p1 {margin: 0.0px 0.0px 0.0px 0.0px; font: 24.0px 'Helvetica Neue'}
        p.p2 {margin: 0.0px 0.0px 0.0px 0.0px; font: 13.0px 'Helvetica Neue'}
        </style></head><body><p class="p1"><b>Title</b></p><p class="p2">Body <b>bold</b><b></b></p></body></html>
        """
        #expect(md(cocoa) == "# Title\n\nBody **bold**")
    }

    @Test func htmlEncoding() {
        for head in ["<meta charset='utf-8'>", "<html><head><meta http-equiv='Content-Type' content='text/html; charset=iso-8859-1'></head><body>"] {
            #expect(md(head + "<p>Tít — 日本 😀</p>") == "Tít — 日本 😀")
        }
        #expect(md("<b>x</b><br><br>y&#8212;&eacute;") == "**x**\n\ny—é")
    }

    @Test func htmlEscapes() {
        #expect(md("<p># not *this* snake_case &lt;b&gt;</p>") == "\\# not \\*this\\* snake_case \\<b>")
        #expect(md("<p>1. one</p><p>- two</p>") == "1\\. one\n\n\\- two")
        #expect(md("<p><a href='javascript:x()'>a</a><script>x</script></p>") == "a")
    }
}
