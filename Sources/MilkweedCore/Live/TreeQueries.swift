import Foundation

extension DocumentTree {
    /// Top-level nodes, with absolute ranges, whose ranges touch `span` (front matter first).
    public func nodes(touching span: TextSpan) -> [MarkdownNode] {
        var out: [MarkdownNode] = []
        if let frontMatter, frontMatter.range.touches(span) { out.append(frontMatter) }
        var i = firstBlock(endingAtOrAfter: span.location)
        while i < blocks.count {
            let block = blocks[i]
            if block.offset > span.end { break }
            if block.range.touches(span) { out.append(block.node) }
            i += 1
        }
        return out
    }

    /// The nodes whose ranges contain `span` (ends included), outermost first.
    public func path(containing span: TextSpan) -> [MarkdownNode] {
        guard var current = nodes(touching: span).first(where: { $0.range.contains(span) }) else { return [] }
        var path = [current]
        while let child = current.children.first(where: { $0.range.contains(span) }) {
            path.append(child)
            current = child
        }
        return path
    }

    /// Calls `body` for every node whose range touches `span`, parents before children.
    public func forEachNode(touching span: TextSpan, _ body: (MarkdownNode) -> Void) {
        func visit(_ node: MarkdownNode) {
            guard node.range.touches(span) else { return }
            body(node)
            for child in node.children { visit(child) }
        }
        for node in nodes(touching: span) { visit(node) }
    }
}

extension NodeKind {
    /// Inline constructs Live writes and hides the markers of: emphasis, strong, strikethrough, code, math, links, images.
    var isInlineMarkup: Bool {
        switch self {
        case .emphasis, .strong, .strikethrough, .code, .link, .autolink, .image, .math: true
        default: false
        }
    }
}
