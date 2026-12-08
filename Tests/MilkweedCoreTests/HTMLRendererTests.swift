import Foundation
import Testing
@testable import MilkweedCore

/// `HTMLRenderer` against the vendored cmark-gfm spec (CommonMark 0.29 + GFM, 672 examples) and extension
/// examples (30), with raw HTML on and heading ids removed before comparing. The examples Milkweed renders
/// differently on purpose are listed with the reason; any other difference fails.
@Suite struct RendererSpec {
    /// Rendered the way the spec runs them: body only, raw HTML through, the tag filter only where the example asks.
    static func html(_ example: SpecExample) -> String {
        let options = HTMLOptions(rawHTML: true, tagFilter: example.extension == "tagfilter" || example.section == "HTML tag filter", standalone: false)
        return HTMLRenderer.render(example.markdown, options: options)
    }

    static func normalize(_ html: String) -> String {
        let withoutIDs = html.replacingOccurrences(of: #"<h([1-6]) id="[^"]*">"#, with: "<h$1>", options: .regularExpression)
            .replacingOccurrences(of: #"<li class="task-list-item( checked)?">"#, with: "<li>", options: .regularExpression)
            // The spec's checker sorts attributes.
            .replacingOccurrences(of: #"<input type="checkbox" (checked="" )?disabled="" ?/?>"#, with: #"<input $1disabled="" type="checkbox">"#, options: .regularExpression)
        return SpecHTML.normalize(withoutIDs)
    }

    /// Differences by design, each for a reason Milkweed's parse gives:
    /// - A file that opens with `---` … `---` starts with front matter, not a rule and a setext heading.
    /// - The GFM extensions are always on, so a bare `www.` or URL in a core example becomes a link.
    static let expected: [Int: String] = [
        66: "front matter", 68: "front matter",
        610: "GFM autolink", 614: "GFM autolink", 616: "GFM autolink", 619: "GFM autolink", 620: "GFM autolink"
    ]

    @Test func passRate() {
        var failures: [Int] = []
        let all = SpecExample.spec + SpecExample.extensions.map { e in
            SpecExample(example: 10_000 + e.example, section: e.section, extension: e.extension, markdown: e.markdown, html: e.html)
        }
        for example in all where !example.html.hasPrefix("<IGNORE>") && Self.normalize(Self.html(example)) != Self.normalize(example.html) {
            failures.append(example.example)
        }
        let compared = all.filter { !$0.html.hasPrefix("<IGNORE>") }
        let passed = compared.count - failures.count
        print("HTMLRenderer: \(passed)/\(compared.count) spec and extension examples pass (\(String(format: "%.1f", Double(passed) * 100 / Double(compared.count)))%); failing \(failures)")
        if ProcessInfo.processInfo.environment["MILKWEED_PRINT_HTML_FAILURES"] != nil {
            for number in failures {
                guard let e = all.first(where: { $0.example == number }) else { continue }
                print("--- \(number) \(e.section)\n\(e.markdown.debugDescription)\nwant \(Self.normalize(e.html).debugDescription)\ngot  \(Self.normalize(Self.html(e)).debugDescription)")
            }
        }
        let unexpected = failures.filter { Self.expected[$0] == nil }
        #expect(unexpected.isEmpty, "Failing without a listed reason: \(unexpected)")
    }
}

@Suite struct RendererOutput {
    static let options = HTMLOptions(standalone: false)

    @Test func frontMatterIsLeftOutAndNamesTheTitle() {
        let text = "---\ntitle: \"Field Notes\"\nlang: en\n---\n\n# Heading\n\nBody.\n"
        let body = HTMLRenderer.render(text, options: Self.options)
        #expect(!body.contains("title:"))
        #expect(body.hasPrefix("<h1 id=\"heading\">Heading</h1>"))
        let page = HTMLRenderer.render(text)
        #expect(page.contains("<title>Field Notes</title>"))
        #expect(page.contains("<html lang=\"en\">"))
        let shown = HTMLRenderer.render(text, options: HTMLOptions(frontMatter: true, standalone: false))
        #expect(shown.hasPrefix("<pre class=\"front-matter\"><code>title: &quot;Field Notes&quot;\nlang: en\n</code></pre>"))
    }

    @Test func titleFallsBackToTheFirstH1ThenTheOption() {
        #expect(HTMLRenderer.render("## Two\n\n# One *it*\n").contains("<title>One it</title>"))
        #expect(HTMLRenderer.render("Text\n", options: HTMLOptions(fallbackTitle: "notes")).contains("<title>notes</title>"))
    }

    @Test func headingIDsAreGitHubSlugs() {
        let body = HTMLRenderer.render("# Hello, World!\n\n## Hello, World!\n\n### Café & `code`\n\n#### !!!\n", options: Self.options)
        #expect(body.contains("<h1 id=\"hello-world\">"))
        #expect(body.contains("<h2 id=\"hello-world-1\">"))
        #expect(body.contains("<h3 id=\"café--code\">"))
        #expect(body.contains("<h4 id=\"section\">"))
    }

    @Test func headingIDsNeverCollide() {
        let body = HTMLRenderer.render("# a\n\n# a\n\n# a-1\n", options: Self.options)
        #expect(body.contains("<h1 id=\"a\">"))
        #expect(body.contains("<h1 id=\"a-1\">"))
        #expect(body.contains("<h1 id=\"a-1-1\">"))
    }

    @Test func linkPolicy() {
        #expect(LinkPolicy.action(for: URL(string: "https://example.com")!) == .open)
        #expect(LinkPolicy.action(for: URL(string: "mailto:a@example.com")!) == .open)
        #expect(LinkPolicy.action(for: URL(fileURLWithPath: "/tmp/notes.md")) == .openDocument)
        #expect(LinkPolicy.action(for: URL(fileURLWithPath: "/Applications/Calculator.app")) == .showInFinder)
        #expect(LinkPolicy.action(for: URL(fileURLWithPath: "/tmp/run.command")) == .showInFinder)
        #expect(LinkPolicy.action(for: URL(string: "javascript:alert(1)")!) == .refuse)
        #expect(LinkPolicy.action(for: URL(string: "x-apple.systempreferences:")!) == .refuse)
    }

    @Test func math() {
        let body = HTMLRenderer.render("Euler: $e^{i\\pi} + 1 = 0$ and $a*b*c$.\n\n$$\nx < y_1\n$$\n\n| a | b |\n|---|---|\n| $x_1$ | 2 |\n", options: Self.options)
        #expect(body.contains("<span class=\"math inline\">\\(e^{i\\pi} + 1 = 0\\)</span>"))
        #expect(body.contains("<span class=\"math inline\">\\(a*b*c\\)</span>"), "no emphasis inside math")
        #expect(body.contains("<div class=\"math display\">\\[\nx &lt; y_1\n\\]</div>"))
        #expect(body.contains("<td><span class=\"math inline\">\\(x_1\\)</span></td>"))
        #expect(!body.contains("\u{E000}"))
        let alt = HTMLRenderer.render("![cost $x$](a.png)\n", options: Self.options)
        #expect(alt.contains("alt=\"cost $x$\""))
    }

    @Test func mathNextToPrivateUseText() {
        let body = HTMLRenderer.render("Icon \u{E000} here \u{E001} and $x$ and \u{E002}.\n", options: Self.options)
        #expect(body == "<p>Icon \u{E000} here \u{E001} and <span class=\"math inline\">\\(x\\)</span> and \u{E002}.</p>\n", "\(body.debugDescription)")
    }

    @Test func pageSafetyAndMargins() {
        let page = HTMLRenderer.render("x\n", options: .print(face: .newYork, title: nil, margins: PageMargins(top: 90, right: 72, bottom: 90, left: 72)))
        #expect(page.contains("script-src 'none'") && page.contains("base-uri 'none'"))
        #expect(page.contains("@page { margin: 90.00pt 72.00pt 90.00pt 72.00pt; }"))
    }

    @Test func gfm() {
        let body = HTMLRenderer.render("""
        - [ ] open
        - [x] done

        | L | C | R |
        |:--|:-:|--:|
        | 1 | 2 | 3 |

        ~~gone~~ www.example.com

        ```swift
        let x = 1
        ```

        Note.[^n]

        [^n]: The note.
        """, options: Self.options)
        #expect(body.contains("<li class=\"task-list-item\"><input type=\"checkbox\" disabled=\"\" /> open</li>"))
        #expect(body.contains("<li class=\"task-list-item checked\"><input type=\"checkbox\" checked=\"\" disabled=\"\" /> done</li>"))
        #expect(body.contains("<th align=\"left\">L</th>") && body.contains("<td align=\"right\">3</td>"))
        #expect(body.contains("<del>gone</del> <a href=\"http://www.example.com\">www.example.com</a>"))
        #expect(body.contains("<pre><code class=\"language-swift\">let x = 1\n</code></pre>"))
        #expect(body.contains("<sup class=\"footnote-ref\"><a href=\"#fn-n\" id=\"fnref-n\" data-footnote-ref>1</a></sup>"))
        #expect(body.contains("<section class=\"footnotes\" data-footnotes>"))
        #expect(body.contains("class=\"footnote-backref\""))
    }

    @Test func rawHTMLIsEscapedUnlessAllowed() {
        let text = "<div onclick=\"x()\">block</div>\n\nInline <b>bold</b> <script>alert(1)</script> [x](javascript:alert(1))\n"
        let safe = HTMLRenderer.render(text, options: Self.options)
        #expect(safe.contains("<pre><code>&lt;div onclick=&quot;x()&quot;&gt;block&lt;/div&gt;\n</code></pre>"))
        #expect(safe.contains("Inline &lt;b&gt;bold&lt;/b&gt; &lt;script&gt;"))
        #expect(safe.contains("<a href=\"\">x</a>"), "javascript: URL dropped")
        let export = HTMLRenderer.render(text, options: HTMLOptions(rawHTML: true, standalone: false))
        #expect(export.contains("<div onclick=\"x()\">block</div>"))
        #expect(export.contains("Inline <b>bold</b> &lt;script>"), "tag filter on")
    }

    @Test func pageHasTheStylesheetAndNothingToFetch() {
        let page = HTMLRenderer.render("# Title\n\n![x](images/a.png)\n", options: .export(face: .sanFrancisco, title: nil))
        #expect(page.hasPrefix("<!DOCTYPE html>"))
        #expect(page.contains("<body class=\"face-san-francisco\">"))
        #expect(page.contains("prefers-color-scheme: dark"))
        #expect(page.contains("<img src=\"images/a.png\" alt=\"x\" />"))
        for fetch in ["<link", "<script", "@import", "url(http", "src=\"http"] { #expect(!page.contains(fetch), "\(fetch)") }
        let print = HTMLRenderer.render("x\n", options: .print(face: .newYork, title: nil))
        #expect(!print.contains("prefers-color-scheme: dark") && print.contains("<body class=\"face-new-york\">"))
    }

    @Test func sampleRendersEveryConstruct() throws {
        let text = try String(contentsOf: fixturesURL.appendingPathComponent("sample.md"), encoding: .utf8)
        let page = HTMLRenderer.render(text, options: .export(face: .newYork, title: nil))
        for needle in ["<title>Milkweed sample</title>", "<h1 id=\"milkweed-sample-\">Milkweed sample ¶</h1>", "<strong>bold</strong>",
                       "<em>italic</em>", "<code>inline code</code>", "<del>strikethrough</del>", "<br />", "<table>",
                       "task-list-item checked", "language-swift", "<blockquote>", "footnote-backref", "🇳🇿"] {
            #expect(page.contains(needle), "\(needle)")
        }
        #expect(!page.contains("tags: [markdown"))
    }

    @Test func crlfAndBOM() throws {
        let data = try Data(contentsOf: fixturesURL.appendingPathComponent("sample-crlf-bom.md"))
        let model = try MarkdownText(data: data)
        let body = HTMLRenderer.render(model.text, options: Self.options)
        #expect(!body.contains("\u{FEFF}") && !body.contains("\r"))
        #expect(body.contains("<h1"))
    }

    @Test func denseTablesAreMarkedWide() {
        let narrow = "| a | b |\n|---|---|\n| 1 | two words |\n"
        let wide = "| Flag | Sets |\n|---|---|\n| `--surface-tone light --copy-area upper` | x |\n\n| a | b | c | d |\n|---|---|---|---|\n| 1 | 2 | 3 | 4 |\n"
        #expect(!HTMLRenderer.render(narrow).contains("class=\"wide\""))
        let html = HTMLRenderer.render(wide)
        #expect(html.components(separatedBy: "<table class=\"wide\">").count == 3)
        #expect(html.contains("td code { white-space: nowrap; }"))
    }
}
