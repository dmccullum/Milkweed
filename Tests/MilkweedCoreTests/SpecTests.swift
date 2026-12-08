import Foundation
import Markdown
import Testing
@testable import MilkweedCore

/// The cmark-gfm 0.9.0 spec (GFM 0.29, 672 examples) and extension examples, vendored from swift-cmark's
/// `test/spec.txt` and `test/extensions.txt` into `Tests/Fixtures/*.json`.
@Suite struct CommonMarkSpec {
    @Test func fixturesLoaded() {
        #expect(SpecExample.spec.count == 672)
        #expect(SpecExample.extensions.count == 30)
    }

    /// Every example parses; every range lies in the text and nests; markers never overlap each other or text;
    /// every inline node cmark reported lines up with the source.
    @Test(arguments: SpecExample.spec + SpecExample.extensions)
    func rangesAreSound(_ example: SpecExample) {
        let tree = DocumentTree(parsing: example.markdown)
        let problems = tree.rangeProblems(in: example.markdown)
        #expect(problems.isEmpty, "\(problems.joined(separator: "\n"))\n\(tree.dump(example.markdown))")
        #expect(tree.alignmentFailures == 0, "\(tree.dump(example.markdown))")
    }
}

/// swift-markdown's `HTMLFormatter` (smart punctuation off, as in the spec) against the spec's expected HTML.
/// Not all pass: the formatter wraps tight list items in `<p>`, drops link titles and image alt text, renders
/// heading content as plain text, and doesn't percent-encode or escape some characters. The known failures are
/// listed in
/// `Tests/Fixtures/swift-markdown-html-allowlist.json`, and any other failure fails the test.
@Suite struct SpecHTML {
    static let allowlist: Set<Int> = {
        let url = fixturesURL.appendingPathComponent("swift-markdown-html-allowlist.json")
        guard let data = try? Data(contentsOf: url), let list = try? JSONDecoder().decode([Int].self, from: data) else { return [] }
        return Set(list)
    }()

    static func normalize(_ html: String) -> String {
        var s = html.replacingOccurrences(of: "\r\n", with: "\n")
        s = s.replacingOccurrences(of: #">\s+<"#, with: "><", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\s*/>"#, with: ">", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\n+"#, with: "\n", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @Test func passRate() {
        var failures: [Int] = []
        for example in SpecExample.spec {
            let html = HTMLFormatter.format(Document(parsing: example.markdown, options: [.disableSmartOpts]))
            if Self.normalize(html) != Self.normalize(example.html) { failures.append(example.example) }
        }
        let total = SpecExample.spec.count
        let passed = total - failures.count
        print("swift-markdown HTMLFormatter: \(passed)/\(total) spec examples pass (\(String(format: "%.1f", Double(passed) * 100 / Double(total)))%), allowlist \(Self.allowlist.count)")
        if ProcessInfo.processInfo.environment["MILKWEED_PRINT_HTML_FAILURES"] != nil {
            print("HTML failures: \(failures)")
        }
        let unexpected = failures.filter { !Self.allowlist.contains($0) }
        #expect(unexpected.isEmpty, "Failing outside the allowlist: \(unexpected)")
        let fixed = Self.allowlist.subtracting(failures).sorted()
        if !fixed.isEmpty { print("Allowlisted examples now passing (remove them): \(fixed)") }
    }
}

/// Where it's easy to say what the text should be: the source with every marker removed reads the same as the
/// spec's HTML with its tags removed. Covers examples whose HTML uses only paragraphs, headings, lists, quotes,
/// emphasis, strikethrough, links, line breaks and rules, and whose Markdown has no entities, code or HTML.
@Suite struct VisibleText {
    static let simpleTags = try! NSRegularExpression(pattern: #"</?(p|em|strong|del|h[1-6]|ul|ol|li|blockquote|a|br|hr)( [^>]*)?/?>"#)

    static func eligible(_ example: SpecExample) -> Bool {
        let md = example.markdown
        // A file that opens with `---` … `---` has front matter in Milkweed, not a rule and a heading.
        guard !md.hasPrefix("---"), !md.contains("&"), !md.contains("`"), !md.contains("<"), !md.contains("~~~"), !md.contains("    "), !md.contains("\t") else { return false }
        let html = example.html as NSString
        let stripped = simpleTags.stringByReplacingMatches(in: example.html, range: NSRange(location: 0, length: html.length), withTemplate: "")
        return !stripped.contains("<")
    }

    static func collapse(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    static let inlineTags = try! NSRegularExpression(pattern: #"</?(em|strong|del|a)( [^>]*)?>"#)

    static func expected(_ html: String) -> String {
        let inline = inlineTags.stringByReplacingMatches(in: html, range: NSRange(location: 0, length: (html as NSString).length), withTemplate: "")
        let stripped = simpleTags.stringByReplacingMatches(in: inline, range: NSRange(location: 0, length: (inline as NSString).length), withTemplate: " ")
        return collapse(stripped.replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&amp;", with: "&"))
    }

    static func visible(_ tree: DocumentTree, _ text: String) -> String {
        let utf16 = Array(text.utf16)
        var out = ""
        func visit(_ node: MarkdownNode) {
            switch node.kind {
            case .text:
                var start = node.range.location
                for escape in node.markers {
                    out += String(decoding: utf16[start..<escape.range.location], as: UTF16.self)
                    start = escape.range.end
                }
                out += String(decoding: utf16[start..<node.range.end], as: UTF16.self)
            case .softBreak, .hardBreak: out += " "
            case .linkDefinition: return
            default:
                if node.kind.isBlock { out += " " }
                node.children.forEach(visit)
                if node.kind.isBlock { out += " " }
            }
        }
        tree.blocks.map(\.node).forEach(visit)
        return collapse(out)
    }

    @Test func matchesSpecHTML() {
        let examples = (SpecExample.spec + SpecExample.extensions).filter(Self.eligible)
        var failures: [String] = []
        for example in examples {
            let tree = DocumentTree(parsing: example.markdown)
            let got = Self.visible(tree, example.markdown)
            let want = Self.expected(example.html)
            if got != want { failures.append("\(example.example) \(example.section): \(got.debugDescription) ≠ \(want.debugDescription)") }
        }
        print("Visible text matches spec HTML in \(examples.count - failures.count)/\(examples.count) eligible examples")
        #expect(examples.count > 150)
        #expect(failures.isEmpty, "\(failures.joined(separator: "\n"))")
    }
}
