import Foundation
import cmark_gfm
import cmark_gfm_extensions

/// Page margins in points.
public struct PageMargins: Sendable, Hashable {
    public var top, right, bottom, left: Double
    public init(top: Double, right: Double, bottom: Double, left: Double) {
        self.top = top; self.right = right; self.bottom = bottom; self.left = left
    }
}

/// How `HTMLRenderer` writes a document.
public struct HTMLOptions: Sendable, Hashable {
    /// The body face (Settings › Body Font), for Live, print and export.
    public enum Face: String, Sendable, Hashable {
        case newYork, sanFrancisco
    }

    /// Raw HTML in the Markdown is written as is. Off, it shows as escaped text (Quick Look, the pasteboard).
    public var rawHTML: Bool
    /// With `rawHTML`, GFM's tag filter still escapes `<script>`, `<iframe>`, `<style>` and the rest of its list.
    public var tagFilter: Bool
    /// The front matter as a `<pre class="front-matter">` block before the body. Off, it's left out.
    public var frontMatter: Bool
    /// A whole page (`<!DOCTYPE html>`, `<head>` with the title and the stylesheet). Off, only the body's HTML.
    public var standalone: Bool
    public var face: Face
    /// The page follows the viewer's dark appearance on screen (exported HTML). Print is always light.
    public var darkOnScreen: Bool
    /// `id`s on headings, GitHub-style slugs, so `#anchor` links work.
    public var headingIDs: Bool
    /// The `<title>` when the front matter has no `title:` and there's no level 1 heading.
    public var fallbackTitle: String?
    /// Page margins in points (top, right, bottom, left) for `@page`, from Page Setup. Nil keeps the stylesheet's.
    public var pageMargins: PageMargins?

    public init(rawHTML: Bool = false, tagFilter: Bool = true, frontMatter: Bool = false, standalone: Bool = true,
                face: Face = .newYork, darkOnScreen: Bool = true, headingIDs: Bool = true, fallbackTitle: String? = nil) {
        self.rawHTML = rawHTML
        self.tagFilter = tagFilter
        self.frontMatter = frontMatter
        self.standalone = standalone
        self.face = face
        self.darkOnScreen = darkOnScreen
        self.headingIDs = headingIDs
        self.fallbackTitle = fallbackTitle
    }

    /// Export ▸ HTML: raw HTML passed through (tag filter on), light and dark.
    public static func export(face: Face, title: String?) -> HTMLOptions {
        HTMLOptions(rawHTML: true, face: face, darkOnScreen: true, fallbackTitle: title)
    }

    /// Print and PDF: as export, light only.
    public static func print(face: Face, title: String?, margins: PageMargins? = nil) -> HTMLOptions {
        var options = HTMLOptions(rawHTML: true, face: face, darkOnScreen: false, fallbackTitle: title)
        options.pageMargins = margins
        return options
    }

    /// Quick Look and the pasteboard: raw HTML escaped.
    public static func preview(face: Face = .newYork, title: String? = nil) -> HTMLOptions {
        HTMLOptions(rawHTML: false, face: face, darkOnScreen: true, fallbackTitle: title)
    }
}

/// Markdown to HTML: CommonMark and GFM (tables, task lists, strikethrough, autolinks, footnotes) through
/// cmark-gfm's own HTML renderer, plus what cmark doesn't know about, taken from the `DocumentTree`: front matter
/// (left out, or shown as a block), math (`<span class="math inline">` / `<div class="math display">` holding the
/// escaped TeX in `\(…\)` / `\[…\]`, for a renderer to typeset later), heading ids and the page's title.
///
/// Math works like the parse: each math span is swapped for a placeholder that cmark reads as a letter, so `*`,
/// `_` and `|` inside TeX never become emphasis or table cells, then the placeholder becomes the math element.
public enum HTMLRenderer {
    /// Renders `text`, whose parse is `tree`.
    public static func render(tree: DocumentTree, text: String, options: HTMLOptions = HTMLOptions()) -> String {
        let utf16 = Array(text.utf16)
        let math = mathSpans(in: tree, utf16)
        let marks = math.isEmpty ? Marks.default : Marks(avoiding: text)

        // The body with every math span replaced by its placeholder.
        var source: [UInt16] = []
        source.reserveCapacity(utf16.count - tree.bodyStart)
        var position = tree.bodyStart
        for (index, span) in math.enumerated() where span.range.location >= position {
            source += utf16[position..<span.range.location]
            source += Array(marks.placeholder(index).utf16)
            position = span.range.end
        }
        source += utf16[min(position, utf16.count)...]
        let markdown = String(decoding: source, as: UTF16.self)

        var body = cmarkHTML(markdown, options: options)
        body = markTaskItems(body)
        // Only pages carry the stylesheet that acts on it; body-only output stays plain cmark HTML.
        if options.standalone { body = markWideTables(body, tree: tree, utf16: utf16) }
        if options.headingIDs { body = addHeadingIDs(body, math: math, marks: marks) }
        if !math.isEmpty { body = insertMath(body, math: math, marks: marks) }
        if options.frontMatter, let fm = tree.frontMatter {
            let yaml = String(decoding: utf16[fm.content.range], as: UTF16.self)
            body = "<pre class=\"front-matter\"><code>" + escape(yaml) + "\n</code></pre>\n" + body
        }
        guard options.standalone else { return body }

        let title = Self.title(tree: tree, text: text) ?? options.fallbackTitle ?? "Untitled"
        let language = frontMatterValue("lang", tree: tree, utf16).map { " lang=\"\(escape($0))\"" } ?? ""
        let face = options.face == .newYork ? "face-new-york" : "face-san-francisco"
        return """
        <!DOCTYPE html>
        <html\(language)>
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="color-scheme" content="\(options.darkOnScreen ? "light dark" : "light")">
        <meta http-equiv="Content-Security-Policy" content="script-src 'none'; object-src 'none'; frame-src 'none'; connect-src 'none'; base-uri 'none'; form-action 'none'">
        <meta http-equiv="x-dns-prefetch-control" content="off">
        <meta name="generator" content="Milkweed">
        <title>\(escape(title))</title>
        <style>
        \(Stylesheet.css(darkOnScreen: options.darkOnScreen))\(options.pageMargins.map(Stylesheet.pageRule) ?? "")</style>
        </head>
        <body class="\(face)">
        <main>
        \(body)</main>
        </body>
        </html>

        """
    }

    /// Parses and renders `text`.
    public static func render(_ text: String, options: HTMLOptions = HTMLOptions()) -> String {
        render(tree: DocumentTree(parsing: text), text: text, options: options)
    }

    /// The document's title: the front matter's `title:`, else the first level 1 heading's text.
    public static func title(tree: DocumentTree, text: String) -> String? {
        if let title = frontMatterValue("title", tree: tree, Array(text.utf16)) { return title }
        for block in tree.blocks {
            if case .heading(1, _) = block.relativeNode.kind, let title = block.relativeNode.plainText,
               !title.trimmingCharacters(in: .whitespaces).isEmpty {
                return title.trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    // MARK: Tables

    /// Whether a table needs more than the text column: four or more columns, or cells before the last column
    /// long enough (36 characters, widest cell per column) that they would squeeze the last one.
    static func isWide(_ table: MarkdownNode, utf16: [UInt16]) -> Bool {
        guard case .table(let alignments) = table.kind else { return false }
        if alignments.count >= 4 { return true }
        var widest = [Int](repeating: 0, count: alignments.count)
        for row in table.children {
            for cell in row.children {
                guard case .tableCell(let column) = cell.kind, column < widest.count else { continue }
                widest[column] = max(widest[column], cell.content.length)
            }
        }
        return widest.dropLast().reduce(0, +) > 36
    }

    /// Adds `class="wide"` to the tables `isWide` picks, matching cmark's `<table>` tags to the tree's tables in
    /// document order.
    static func markWideTables(_ html: String, tree: DocumentTree, utf16: [UInt16]) -> String {
        var tables: [MarkdownNode] = []
        func visit(_ nodes: [MarkdownNode]) {
            for node in nodes {
                if case .table = node.kind { tables.append(node) } else if node.kind.isBlock { visit(node.children) }
            }
        }
        visit(tree.blocks.map(\.node))
        guard tables.contains(where: { isWide($0, utf16: utf16) }) else { return html }
        var out = ""
        var rest = Substring(html)
        var index = 0
        while let r = rest.range(of: "<table>\n<thead>") {
            out += rest[..<r.lowerBound]
            let wide = index < tables.count && isWide(tables[index], utf16: utf16)
            out += wide ? "<table class=\"wide\">\n<thead>" : "<table>\n<thead>"
            rest = rest[r.upperBound...]
            index += 1
        }
        return out + rest
    }

    // MARK: cmark

    static func cmarkHTML(_ markdown: String, options: HTMLOptions) -> String {
        cmark_gfm_core_extensions_ensure_registered()
        let parser = cmark_parser_new(CMARK_OPT_FOOTNOTES)!
        defer { cmark_parser_free(parser) }
        var names = ["table", "strikethrough", "tasklist", "autolink"]
        if options.rawHTML && options.tagFilter { names.append("tagfilter") }
        for name in names {
            if let ext = cmark_find_syntax_extension(name) { cmark_parser_attach_syntax_extension(parser, ext) }
        }
        var bytes = Array(markdown.utf8)
        bytes.withUnsafeMutableBufferPointer { buffer in
            buffer.baseAddress?.withMemoryRebound(to: CChar.self, capacity: buffer.count) { cmark_parser_feed(parser, $0, buffer.count) }
        }
        guard let root = cmark_parser_finish(parser) else { return "" }
        defer { cmark_node_free(root) }
        if !options.rawHTML { escapeRawHTML(root) }
        // Without UNSAFE, cmark also drops `javascript:`, `vbscript:`, `file:` and non-image `data:` URLs.
        let renderOptions = CMARK_OPT_FOOTNOTES | (options.rawHTML ? CMARK_OPT_UNSAFE : 0)
        guard let html = cmark_render_html(root, renderOptions, cmark_parser_get_syntax_extensions(parser)) else { return "" }
        defer { free(html) }
        return String(cString: html)
    }

    /// Turns raw HTML into text: inline HTML into a text node, an HTML block into a code block, so it shows as
    /// written instead of being dropped.
    static func escapeRawHTML(_ root: CNode) {
        var found: [CNode] = []
        let iterator = cmark_iter_new(root)
        defer { cmark_iter_free(iterator) }
        while case let event = cmark_iter_next(iterator), event != CMARK_EVENT_DONE {
            guard event == CMARK_EVENT_ENTER, let node = cmark_iter_get_node(iterator) else { continue }
            let type = cmark_node_get_type(node)
            if type == CMARK_NODE_HTML_INLINE || type == CMARK_NODE_HTML_BLOCK { found.append(node) }
        }
        for node in found {
            let inline = cmark_node_get_type(node) == CMARK_NODE_HTML_INLINE
            guard let replacement = cmark_node_new(inline ? CMARK_NODE_TEXT : CMARK_NODE_CODE_BLOCK) else { continue }
            cmark_node_set_literal(replacement, cmark_node_get_literal(node))
            cmark_node_insert_before(node, replacement)
            cmark_node_free(node)
        }
    }

    // MARK: Math

    struct MathSpan {
        var range: TextSpan
        var tex: String
        /// `$$…$$`.
        var display: Bool
        /// The span is a paragraph of its own.
        var block: Bool
        var source: String
    }

    static func mathSpans(in tree: DocumentTree, _ utf16: [UInt16]) -> [MathSpan] {
        var spans: [MathSpan] = []
        func string(_ span: TextSpan) -> String { String(decoding: utf16[span.range], as: UTF16.self) }
        for block in tree.blocks {
            block.node.walk { node, _ in
                switch node.kind {
                case .mathBlock:
                    spans.append(MathSpan(range: node.range, tex: string(node.content), display: true, block: true, source: string(node.range)))
                case .math(let display):
                    spans.append(MathSpan(range: node.range, tex: string(node.content), display: display, block: false, source: string(node.range)))
                default: break
                }
            }
        }
        // A math block's own math node (if the walk saw both) is inside it: keep the outer one.
        spans.sort { $0.range.location < $1.range.location }
        var kept: [MathSpan] = []
        for span in spans where kept.last.map({ span.range.location >= $0.range.end }) ?? true { kept.append(span) }
        return kept
    }

    /// The two private-use characters around a placeholder's index. cmark treats them as letters (neither space nor
    /// punctuation). U+E000 and U+E001 unless the text already uses one of them (icon fonts live there): then the
    /// first pair it doesn't use, so a placeholder can never be confused with the text.
    struct Marks {
        var open: Unicode.Scalar
        var close: Unicode.Scalar
        static let `default` = Marks(open: "\u{E000}", close: "\u{E001}")

        init(open: Unicode.Scalar, close: Unicode.Scalar) {
            self.open = open
            self.close = close
        }

        init(avoiding text: String) {
            var used = Set<UInt32>()
            for scalar in text.unicodeScalars where (0xE000...0xF8FF).contains(scalar.value) { used.insert(scalar.value) }
            var value: UInt32 = 0xE000
            while value < 0xF8FE, used.contains(value) || used.contains(value + 1) { value += 2 }
            self.init(open: Unicode.Scalar(value)!, close: Unicode.Scalar(value + 1)!)
        }

        func placeholder(_ index: Int) -> String { "\(Character(open))\(index)\(Character(close))" }
    }

    static func insertMath(_ html: String, math: [MathSpan], marks: Marks) -> String {
        var html = html
        // A paragraph that is only display math becomes a display block.
        for (index, span) in math.enumerated() where span.block {
            html = html.replacingOccurrences(of: "<p>" + marks.placeholder(index) + "</p>",
                                             with: "<div class=\"math display\">\\[" + escape(span.tex) + "\\]</div>")
        }
        var out = ""
        out.reserveCapacity(html.utf8.count)
        var inTag = false
        var scalars = html.unicodeScalars.makeIterator()
        while let s = scalars.next() {
            switch s {
            case "<": inTag = true; out.unicodeScalars.append(s)
            case ">": inTag = false; out.unicodeScalars.append(s)
            case marks.open:
                var digits = ""
                while let d = scalars.next(), d != marks.close { digits.unicodeScalars.append(d) }
                guard let index = Int(digits), math.indices.contains(index) else { continue }
                let span = math[index]
                if inTag {
                    // Inside an attribute (image alt text): the TeX as written.
                    out += escape(span.source)
                } else if span.display {
                    out += "<span class=\"math display\">\\[" + escape(span.tex) + "\\]</span>"
                } else {
                    out += "<span class=\"math inline\">\\(" + escape(span.tex) + "\\)</span>"
                }
            default: out.unicodeScalars.append(s)
            }
        }
        return out
    }

    // MARK: Post-processing

    /// GitHub's classes on task list items, so the stylesheet can draw the boxes (`checked` on done items).
    static func markTaskItems(_ html: String) -> String {
        guard html.contains("<input type=\"checkbox\"") else { return html }
        return html
            .replacingOccurrences(of: "<li><input type=\"checkbox\" checked=\"\"", with: "<li class=\"task-list-item checked\"><input type=\"checkbox\" checked=\"\"")
            .replacingOccurrences(of: "<li><input type=\"checkbox\"", with: "<li class=\"task-list-item\"><input type=\"checkbox\"")
            .replacingOccurrences(of: "<li>\n<p><input type=\"checkbox\" checked=\"\"", with: "<li class=\"task-list-item checked\">\n<p><input type=\"checkbox\" checked=\"\"")
            .replacingOccurrences(of: "<li>\n<p><input type=\"checkbox\"", with: "<li class=\"task-list-item\">\n<p><input type=\"checkbox\"")
    }

    private static let headingPattern = try! NSRegularExpression(pattern: "<h([1-6])>(.*?)</h\\1>", options: [.dotMatchesLineSeparators])
    private static let tagPattern = try! NSRegularExpression(pattern: "<[^>]*>")

    /// `id`s on every heading: GitHub's slugs (lowercase, punctuation dropped, spaces to hyphens), `-1`, `-2` … on repeats.
    static func addHeadingIDs(_ html: String, math: [MathSpan], marks: Marks) -> String {
        let ns = html as NSString
        var ids = HeadingIDs()
        var out = ""
        var last = 0
        for match in headingPattern.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let level = ns.substring(with: match.range(at: 1))
            var inner = ns.substring(with: match.range(at: 2))
            for (index, span) in math.enumerated() where inner.contains(marks.placeholder(index)) {
                inner = inner.replacingOccurrences(of: marks.placeholder(index), with: span.tex)
            }
            let text = unescape(tagPattern.stringByReplacingMatches(in: inner, range: NSRange(location: 0, length: (inner as NSString).length), withTemplate: ""))
            let id = ids.next(for: text)
            out += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            out += "<h\(level) id=\"\(escape(id))\">"
            last = match.range.location + 4
        }
        out += ns.substring(from: last)
        return out
    }

    /// Assigns heading `id`s in document order: the slug, then `-1`, `-2` … past any `id` already given out, so
    /// headings `a`, `a`, `a-1` get `a`, `a-1`, `a-1-1`.
    public struct HeadingIDs {
        private var used: Set<String> = []
        private var counts: [String: Int] = [:]
        public init() {}
        public mutating func next(for title: String) -> String {
            var slug = HTMLRenderer.slugify(title)
            if slug.isEmpty { slug = "section" }
            var count = counts[slug, default: 0]
            var id = count == 0 ? slug : "\(slug)-\(count)"
            while used.contains(id) { count += 1; id = "\(slug)-\(count)" }
            counts[slug] = count + 1
            used.insert(id)
            return id
        }
    }

    public static func slugify(_ text: String) -> String {
        var slug = ""
        for scalar in text.lowercased().unicodeScalars {
            if scalar == " " { slug += "-" }
            else if scalar == "-" || scalar == "_" || CharacterSet.alphanumerics.contains(scalar) { slug.unicodeScalars.append(scalar) }
        }
        return slug
    }

    // MARK: Front matter

    /// A top-level `key: value` line of the front matter, quotes removed.
    static func frontMatterValue(_ key: String, tree: DocumentTree, _ utf16: [UInt16]) -> String? {
        guard let fm = tree.frontMatter else { return nil }
        let yaml = String(decoding: utf16[fm.content.range], as: UTF16.self)
        for line in yaml.split(whereSeparator: \.isNewline) {
            guard line.hasPrefix(key + ":") else { continue }
            var value = line.dropFirst(key.count + 1).trimmingCharacters(in: .whitespaces)
            if value.count >= 2, let first = value.first, first == "\"" || first == "'", value.last == first {
                value = String(value.dropFirst().dropLast())
            }
            return value.isEmpty ? nil : value
        }
        return nil
    }

    // MARK: Escaping

    public static func escape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.utf8.count)
        for c in s.unicodeScalars {
            switch c {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            default: out.unicodeScalars.append(c)
            }
        }
        return out
    }

    static func unescape(_ s: String) -> String {
        guard s.contains("&") else { return s }
        return s.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}
