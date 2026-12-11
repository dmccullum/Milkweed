import Foundation

/// HTML from the pasteboard (a web page, a word processor) as Markdown: headings, lists, tables, quotes, code,
/// links, pictures, bold, italic and strikethrough. Everything else becomes plain text. Nothing is loaded.
public enum HTMLToMarkdown {
    /// Nil when the HTML can't be read or holds no text.
    public static func convert(_ html: String) -> String? {
        // The byte order mark makes the parser read it as UTF-8 whatever the page says.
        let data = Data("\u{FEFF}\(html)".utf8)
        guard let document = try? XMLDocument(data: data, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever, .nodePreserveWhitespace]),
              let root = document.rootElement() else { return nil }
        let body = root.elements(forName: "body").first ?? root
        var converter = Converter(cocoaStyles(in: html), body: body)
        let text = converter.blocks(in: body, Style()).joined(separator: "\n\n")
        return text.isEmpty ? nil : text
    }

    /// The font size of each paragraph class in HTML that AppKit wrote from rich text, which has no heading tags.
    private static func cocoaStyles(in html: String) -> [String: Double] {
        guard html.contains("Cocoa HTML Writer") else { return [:] }
        var sizes: [String: Double] = [:]
        for match in html.matches(of: /(?:p|li)\.([a-z0-9]+) \{[^}]*font: (?:[a-z0-9]+ )*([0-9.]+)px/) {
            sizes[String(match.1)] = Double(match.2)
        }
        return sizes
    }

    private struct Style: Equatable {
        var bold = false, italic = false, strike = false, code = false
        var link: String?
    }

    private struct Run {
        var text: String
        var style: Style
        /// Markdown already: not escaped.
        var isMarkdown = false
        var isBreak: Bool { isMarkdown && text == "\n" }
    }

    /// Where inline text goes, for what it can hold.
    private enum Place { case paragraph, heading, cell }

    private struct Converter {
        private let sizes: [String: Double]
        private var bodySize = 0.0

        private static let blockTags: Set<String> = ["address", "article", "aside", "blockquote", "body", "center", "dd", "div", "dl", "dt",
            "fieldset", "figcaption", "figure", "footer", "form", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hr", "li", "main", "nav",
            "ol", "p", "pre", "section", "table", "tbody", "td", "tfoot", "th", "thead", "tr", "ul"]
        private static let skipped: Set<String> = ["button", "head", "input", "noscript", "script", "select", "style", "svg", "template", "textarea", "title"]

        init(_ sizes: [String: Double], body: XMLElement) {
            self.sizes = sizes
            var lengths: [Double: Int] = [:]
            for node in Self.descendants(of: body) {
                if let size = sizes[node.attribute(forName: "class")?.stringValue ?? ""] { lengths[size, default: 0] += node.stringValue?.count ?? 0 }
            }
            bodySize = lengths.max { ($0.value, -$0.key) < ($1.value, -$1.key) }?.key ?? 0
        }

        private static func descendants(of element: XMLElement) -> [XMLElement] {
            (element.children ?? []).compactMap { $0 as? XMLElement }.flatMap { [$0] + descendants(of: $0) }
        }

        private static func tag(_ element: XMLElement) -> String { element.name?.lowercased() ?? "" }

        private static func holdsBlocks(_ element: XMLElement) -> Bool { descendants(of: element).contains { blockTags.contains(tag($0)) } }

        private static func css(_ element: XMLElement) -> [String: String] {
            var out: [String: String] = [:]
            for part in (element.attribute(forName: "style")?.stringValue ?? "").lowercased().split(separator: ";") {
                let pair = part.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if pair.count == 2 { out[pair[0]] = pair[1] }
            }
            return out
        }

        private static func isHidden(_ element: XMLElement) -> Bool { skipped.contains(tag(element)) || css(element)["display"] == "none" }

        private func style(_ style: Style, of element: XMLElement) -> Style {
            var s = style
            switch Self.tag(element) {
            case "b", "strong": s.bold = true
            case "i", "em", "cite", "dfn", "var": s.italic = true
            case "s", "strike", "del": s.strike = true
            case "code", "tt", "kbd", "samp": s.code = true
            case "a":
                let href = (element.attribute(forName: "href")?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if let scheme = URL(string: href)?.scheme?.lowercased(), ["http", "https", "mailto", "tel"].contains(scheme) { s.link = href }
            default: break
            }
            let css = Self.css(element)
            if let weight = css["font-weight"] {
                if weight.hasPrefix("bold") || (Int(weight) ?? 0) >= 600 { s.bold = true } else { s.bold = false }
            }
            if let slant = css["font-style"] { s.italic = slant == "italic" || slant == "oblique" }
            if (css["text-decoration"] ?? css["text-decoration-line"] ?? "").contains("line-through") { s.strike = true }
            return s
        }

        // MARK: Blocks

        mutating func blocks(in element: XMLElement, _ style: Style) -> [String] {
            var out: [String] = []
            var runs: [Run] = []
            func flush() {
                out += paragraphs(runs)
                runs = []
            }
            for child in element.children ?? [] {
                guard let child = child as? XMLElement else {
                    if child.kind == .text { runs.append(Run(text: child.stringValue ?? "", style: style)) }
                    continue
                }
                guard !Self.isHidden(child) else { continue }
                let tag = Self.tag(child)
                if !Self.blockTags.contains(tag), !Self.holdsBlocks(child) {
                    runs += inline(child, style)
                    continue
                }
                flush()
                out += block(child, tag: tag, self.style(style, of: child))
            }
            flush()
            return out
        }

        private mutating func block(_ element: XMLElement, tag: String, _ style: Style) -> [String] {
            switch tag {
            case "h1", "h2", "h3", "h4", "h5", "h6":
                var plain = style
                plain.bold = false
                return heading(Int(tag.dropFirst())!, inlineChildren(of: element, plain))
            case "p":
                // Rich text has no headings: a short line in a larger font is one.
                let size = sizes[element.attribute(forName: "class")?.stringValue ?? ""] ?? 0
                if bodySize > 0, size >= bodySize * 1.12, (element.stringValue?.count ?? 0) < 200 {
                    return heading(size >= bodySize * 1.7 ? 1 : size >= bodySize * 1.3 ? 2 : 3, inlineChildren(of: element, style))
                }
                return blocks(in: element, style)
            case "hr": return ["---"]
            case "pre": return code(element)
            case "ul", "ol": return list(element, ordered: tag == "ol", style)
            case "blockquote":
                let inside = blocks(in: element, style).joined(separator: "\n\n")
                return inside.isEmpty ? [] : [inside.split(separator: "\n", omittingEmptySubsequences: false).map { $0.isEmpty ? ">" : "> " + $0 }.joined(separator: "\n")]
            case "table": return table(element, style)
            case "li": return item(element, marker: "- ", style).map { [$0] } ?? []
            default: return blocks(in: element, style)
            }
        }

        private func heading(_ level: Int, _ runs: [Run]) -> [String] {
            let text = text(runs.map { var run = $0; run.style.bold = false; return run }, in: .heading)
            return text.isEmpty ? [] : [String(repeating: "#", count: level) + " " + text]
        }

        private func code(_ element: XMLElement) -> [String] {
            func source(_ node: XMLNode) -> String {
                guard let element = node as? XMLElement else { return node.kind == .text ? node.stringValue ?? "" : "" }
                if Self.tag(element) == "br" { return "\n" }
                let inside = (element.children ?? []).map(source).joined()
                return Self.tag(element) == "div" && !inside.hasSuffix("\n") ? inside + "\n" : inside
            }
            let text = source(element).replacingOccurrences(of: "\u{A0}", with: " ").trimmingCharacters(in: .newlines)
            guard !text.isEmpty else { return [] }
            let classes = ([element] + Self.descendants(of: element)).compactMap { $0.attribute(forName: "class")?.stringValue }.joined(separator: " ")
            let language = classes.firstMatch(of: /(?:language|lang|highlight-source)-([A-Za-z0-9+#]+)/).map { String($0.1) } ?? ""
            let longest = text.matches(of: /`+/).map(\.0.count).max() ?? 0
            let fence = String(repeating: "`", count: max(3, longest + 1))
            return [fence + language + "\n" + text + "\n" + fence]
        }

        private mutating func list(_ element: XMLElement, ordered: Bool, _ style: Style) -> [String] {
            var items: [String] = []
            // Markdown's list numbers have nine digits at most.
            var number = Int(element.attribute(forName: "start")?.stringValue ?? "").flatMap { 0...999_999_999 ~= $0 ? $0 : nil } ?? 1
            var width = 2
            for child in element.children ?? [] {
                guard let child = child as? XMLElement, !Self.isHidden(child) else { continue }
                if Self.tag(child) == "li" {
                    let marker = ordered ? "\(number). " : "- "
                    width = marker.count
                    if let item = item(child, marker: marker, self.style(style, of: child)) {
                        items.append(item)
                        number += 1
                    }
                } else {
                    // A list right inside a list belongs to the item before it.
                    let nested = block(child, tag: Self.tag(child), style)
                    if let last = items.popLast() { items.append(([last] + nested.map { indent($0, by: width, first: true) }).joined(separator: "\n")) } else { items += nested }
                }
            }
            guard !items.isEmpty else { return [] }
            return [items.joined(separator: items.contains { $0.contains("\n\n") } ? "\n\n" : "\n")]
        }

        private mutating func item(_ element: XMLElement, marker: String, _ style: Style) -> String? {
            var parts = blocks(in: element, style)
            let box = Self.descendants(of: element).first { Self.tag($0) == "input" && $0.attribute(forName: "type")?.stringValue?.lowercased() == "checkbox" }
            if let box {
                // The box of this item, not of one in a list inside it.
                var parent = box.parent
                while let p = parent as? XMLElement, Self.tag(p) != "li" { parent = p.parent }
                if parent === element { parts = [(box.attribute(forName: "checked") == nil ? "[ ] " : "[x] ") + (parts.first ?? "")] + parts.dropFirst() }
            }
            guard var text = parts.first else { return nil }
            for part in parts.dropFirst() { text += (part.firstMatch(of: /^(?:[-+*]|\d+[.)])\s/) == nil ? "\n\n" : "\n") + part }
            return marker + indent(text, by: marker.count, first: false)
        }

        private func indent(_ text: String, by width: Int, first: Bool) -> String {
            text.split(separator: "\n", omittingEmptySubsequences: false).enumerated().map { i, line in
                line.isEmpty || (i == 0 && !first) ? String(line) : String(repeating: " ", count: width) + line
            }.joined(separator: "\n")
        }

        private mutating func table(_ element: XMLElement, _ style: Style) -> [String] {
            func rows(_ element: XMLElement) -> [XMLElement] {
                (element.children ?? []).compactMap { $0 as? XMLElement }.flatMap { child -> [XMLElement] in
                    switch Self.tag(child) {
                    case "tr": [child]
                    case "thead", "tbody", "tfoot": rows(child)
                    default: []
                    }
                }
            }
            let rows = rows(element).map { row in
                (row.children ?? []).compactMap { $0 as? XMLElement }.filter { ["td", "th"].contains(Self.tag($0)) && !Self.isHidden($0) }
            }.filter { !$0.isEmpty }
            let columns = rows.map(\.count).max() ?? 0
            // A table that only lays out a page: what's in it, in order.
            let isLayout = columns < 2 && rows.count < 2 || Self.descendants(of: element).contains { ["table", "h1", "h2", "pre"].contains(Self.tag($0)) }
            if isLayout { return rows.joined().flatMap { blocks(in: $0, style) } }

            // Each cell's text at its column. A merged cell's text is in the first of its cells; the others are empty.
            var grid: [[Int: String]] = []
            var aligned: [Int: String] = [:]
            var taken: [Int: Int] = [:]
            for (i, row) in rows.enumerated() {
                var cells: [Int: String] = [:]
                var next = 0
                var below: [Int: Int] = [:]
                for cell in row {
                    while taken[next, default: 0] > 0 { next += 1 }
                    func span(_ name: String) -> Int { min(max(Int(cell.attribute(forName: name)?.stringValue ?? "") ?? 1, 1), 100) }
                    var runs = inlineChildren(of: cell, self.style(style, of: cell))
                    if i == 0 { for k in runs.indices { runs[k].style.bold = false } }
                    cells[next] = text(runs, in: .cell)
                    switch Self.css(cell)["text-align"] ?? cell.attribute(forName: "align")?.stringValue?.lowercased() {
                    case "right": aligned[next] = "--:"
                    case "center" where i > 0: aligned[next] = ":-:"
                    default: break
                    }
                    let height = span("rowspan")
                    for column in next..<next + span("colspan") where height > 1 { below[column] = height - 1 }
                    next += span("colspan")
                }
                taken = taken.mapValues { max(0, $0 - 1) }.merging(below) { max($0, $1) }
                grid.append(cells)
            }
            let width = (grid.compactMap { $0.keys.max() }.max() ?? 0) + 1
            var lines = grid.map { cells in "| " + (0..<width).map { cells[$0] ?? "" }.joined(separator: " | ") + " |" }
            let alignments = (0..<width).map { aligned[$0] ?? "---" }
            lines.insert("| " + alignments.joined(separator: " | ") + " |", at: 1)
            return [lines.joined(separator: "\n")]
        }

        // MARK: Inline text

        private func inlineChildren(of element: XMLElement, _ style: Style) -> [Run] {
            (element.children ?? []).flatMap { child -> [Run] in
                guard let child = child as? XMLElement else { return child.kind == .text ? [Run(text: child.stringValue ?? "", style: style)] : [] }
                guard !Self.isHidden(child) else { return [] }
                let runs = inline(child, style)
                // Blocks run together, with a space between.
                return Self.blockTags.contains(Self.tag(child)) ? [Run(text: " ", style: Style())] + runs + [Run(text: " ", style: Style())] : runs
            }
        }

        private func inline(_ element: XMLElement, _ style: Style) -> [Run] {
            switch Self.tag(element) {
            case "br": return [Run(text: "\n", style: Style(), isMarkdown: true)]
            case "img":
                let alt = (element.attribute(forName: "alt")?.stringValue ?? "").replacingOccurrences(of: "\n", with: " ")
                let source = element.attribute(forName: "src")?.stringValue ?? ""
                guard source.hasPrefix("https://") || source.hasPrefix("http://") else { return [] }
                var plain = Style()
                plain.link = style.link
                return [Run(text: "![\(alt.replacingOccurrences(of: "]", with: "\\]"))](\(Self.destination(source)))", style: plain, isMarkdown: true)]
            default: return inlineChildren(of: element, self.style(style, of: element))
            }
        }

        private static func destination(_ url: String) -> String {
            url.contains(where: { " ()<>".contains($0) })
                ? url.replacingOccurrences(of: " ", with: "%20").replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
                    .replacingOccurrences(of: "<", with: "%3C").replacingOccurrences(of: ">", with: "%3E")
                : url
        }

        /// Runs as paragraphs, split where two line breaks come together.
        private func paragraphs(_ runs: [Run]) -> [String] {
            var groups: [[Run]] = [[]]
            for run in runs {
                let last = groups[groups.count - 1].last { $0.isMarkdown || !$0.text.allSatisfy(\.isWhitespace) }
                if run.isBreak, last?.isBreak == true { groups.append([]) } else { groups[groups.count - 1].append(run) }
            }
            return groups.map { text($0, in: .paragraph) }.filter { !$0.isEmpty }
        }

        /// Runs as one piece of Markdown.
        private func text(_ source: [Run], in place: Place) -> String {
            // White space collapses, across runs too, and none is left at the ends or beside a line break.
            var runs: [Run] = []
            for var run in source {
                if run.isBreak, place != .paragraph { run = Run(text: " ", style: Style()) }
                if !run.isMarkdown {
                    run.text = run.text.replacing(/[\s\u{A0}]+/, with: " ")
                    let previous = runs.last
                    if run.text.hasPrefix(" "), previous.map({ $0.isBreak || $0.text.hasSuffix(" ") }) ?? true { run.text.removeFirst() }
                    if run.text.isEmpty { continue }
                } else if run.isBreak {
                    while let last = runs.last, !last.isMarkdown, last.text.hasSuffix(" ") {
                        runs[runs.count - 1].text.removeLast()
                        if runs[runs.count - 1].text.isEmpty { runs.removeLast() }
                    }
                    if runs.isEmpty { continue }
                }
                runs.append(run)
            }
            while let last = runs.last {
                if last.isBreak { runs.removeLast(); continue }
                guard !last.isMarkdown, last.text.hasSuffix(" ") else { break }
                runs[runs.count - 1].text.removeLast()
                if runs[runs.count - 1].text.isEmpty { runs.removeLast() }
            }
            // Spaces at a run's ends go outside its markers.
            var pieces: [Run] = []
            for run in runs {
                guard !run.isMarkdown, run.style != Style(), run.text.trimmingCharacters(in: .whitespaces) != run.text else { pieces.append(run); continue }
                let core = run.text.trimmingCharacters(in: .whitespaces)
                if run.text.hasPrefix(" ") { pieces.append(Run(text: " ", style: Style())) }
                if !core.isEmpty { pieces.append(Run(text: core, style: run.style)) }
                if run.text.hasSuffix(" "), !core.isEmpty { pieces.append(Run(text: " ", style: Style())) }
            }
            // A space between two runs of a style belongs to it.
            for i in pieces.indices.dropFirst().dropLast() where pieces[i].text == " " && !pieces[i].isMarkdown {
                let a = pieces[i - 1].style, b = pieces[i + 1].style
                pieces[i].style = Style(bold: a.bold && b.bold, italic: a.italic && b.italic, strike: a.strike && b.strike,
                                        code: a.code && b.code && a == b, link: a.link == b.link ? a.link : nil)
            }
            var out = ""
            var open: [Mark] = []
            func close(to count: Int) { while open.count > count { out += open.removeLast().close } }
            var i = 0
            while i < pieces.count {
                var piece = pieces[i]
                // Code has one pair of backticks, however many elements it was in.
                while i + 1 < pieces.count, pieces[i + 1].style == piece.style, !piece.isMarkdown, !pieces[i + 1].isMarkdown {
                    piece.text += pieces[i + 1].text
                    i += 1
                }
                let marks = Self.marks(piece.style)
                var same = 0
                while same < open.count, same < marks.count, open[same] == marks[same] { same += 1 }
                close(to: same)
                for mark in marks[same...] { out += mark.open; open.append(mark) }
                if piece.isBreak { out += "\\\n" } else if piece.isMarkdown { out += piece.text } else if piece.style.code { out += Self.code(piece.text, in: place) } else { out += Self.escape(piece.text, in: place) }
                i += 1
            }
            close(to: 0)
            guard place == .paragraph else { return out }
            return out.split(separator: "\n", omittingEmptySubsequences: false).map { Self.escapeStart(String($0)) }.joined(separator: "\n")
        }

        private struct Mark: Equatable { var open: String; var close: String }

        private static func marks(_ style: Style) -> [Mark] {
            var marks: [Mark] = []
            if let link = style.link { marks.append(Mark(open: "[", close: "](\(destination(link)))")) }
            if style.bold { marks.append(Mark(open: "**", close: "**")) }
            if style.italic { marks.append(Mark(open: "*", close: "*")) }
            if style.strike { marks.append(Mark(open: "~~", close: "~~")) }
            return marks
        }

        private static func code(_ text: String, in place: Place) -> String {
            let longest = text.matches(of: /`+/).map(\.0.count).max() ?? 0
            let fence = String(repeating: "`", count: longest + 1)
            let pad = text.hasPrefix("`") || text.hasSuffix("`") ? " " : ""
            return fence + pad + (place == .cell ? text.replacingOccurrences(of: "|", with: "\\|") : text) + pad + fence
        }

        /// Puts a backslash before the characters Markdown would read as markup.
        private static func escape(_ text: String, in place: Place) -> String {
            let c = Array(text)
            let dollars = c.count { $0 == "$" } > 1
            let brackets = text.contains("](")
            var out = ""
            for (i, ch) in c.enumerated() {
                let before = i > 0 ? c[i - 1] : " ", after = i + 1 < c.count ? c[i + 1] : " "
                let escaped: Bool
                switch ch {
                case "*", "`": escaped = true
                case "_": escaped = !(before.isLetter || before.isNumber) || !(after.isLetter || after.isNumber)
                case "\\": escaped = after.isASCII && (after.isPunctuation || after.isSymbol)
                case "[": escaped = brackets
                case "<": escaped = after.isLetter || after == "/" || after == "!"
                case "~": escaped = after == "~"
                case "$": escaped = dollars
                case "|": escaped = place == .cell
                case "&": escaped = after == "#" || after.isLetter && c[(i + 1)...].prefix { $0.isLetter || $0.isNumber }.endIndex < c.count
                    && c[c[(i + 1)...].prefix { $0.isLetter || $0.isNumber }.endIndex] == ";"
                default: escaped = false
                }
                if escaped { out.append("\\") }
                out.append(ch)
            }
            return out
        }

        /// The same for what would start a block.
        private static func escapeStart(_ line: String) -> String {
            if line.firstMatch(of: /^(?:#{1,6}(?:\s|$)|[-+](?:\s|$)|>|={3,}\s*$|-{3,}\s*$|~{3})/) != nil { return "\\" + line }
            if let match = line.firstMatch(of: /^(\d{1,9})([.)])(\s|$)/) { return match.1 + "\\" + line.dropFirst(match.1.count) }
            return line
        }
    }
}
