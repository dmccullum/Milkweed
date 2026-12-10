import AppKit

/// Selection that covers the text on each line. TextKit's own runs a selected line break to the column's right edge
/// and fills the gaps between paragraphs. The text view takes the rects it highlights from `enumerateTextSegments`.
nonisolated final class HuggingLayoutManager: NSTextLayoutManager {
    /// Width of the highlight when only blank lines are selected.
    private static let sliver: CGFloat = 5

    override func enumerateTextSegments(in textRange: NSTextRange, type: SegmentType, options: SegmentOptions = [],
                                        using block: (NSTextRange?, CGRect, CGFloat, NSTextContainer) -> Bool) {
        guard type == .selection, !textRange.isEmpty else {
            return super.enumerateTextSegments(in: textRange, type: type, options: options, using: block)
        }
        let rangeNeeded = !options.contains(.rangeNotRequired)
        var blank: (NSTextRange?, CGRect, CGFloat, NSTextContainer)?
        var shown = false, stopped = false
        super.enumerateTextSegments(in: textRange, type: .selection, options: options.subtracting(.rangeNotRequired)) { range, frame, baseline, container in
            guard let range, frame.width > 0 else {
                stopped = !block(rangeNeeded ? range : nil, frame, baseline, container)
                return !stopped
            }
            // The line break of a blank line comes as an empty range at the start of the next line.
            for rect in range.isEmpty ? [] : rects(for: range, in: frame, container: container) {
                shown = true
                if !block(rangeNeeded ? range : nil, rect, baseline, container) { stopped = true; return false }
            }
            if !shown, blank == nil, frame.height > 1 {
                blank = (rangeNeeded ? range : nil, CGRect(x: frame.minX, y: frame.minY, width: Self.sliver, height: frame.height), baseline, container)
            }
            return true
        }
        if !shown, !stopped, let blank { _ = block(blank.0, blank.1, blank.2, blank.3) }
    }

    /// The part of `frame` (a selected line, edge to edge) to highlight: its text, the grid of a table row, or all
    /// of a rule. None for a blank line.
    private func rects(for range: NSTextRange, in frame: CGRect, container: NSTextContainer) -> [CGRect] {
        if let decoration = (textLayoutFragment(for: range.location) as? LiveLayoutFragment)?.decoration {
            if decoration.rule { return [frame] }
            if decoration.tableCells != nil {
                return [CGRect(x: container.lineFragmentPadding + decoration.textStart, y: frame.minY, width: decoration.tableWidth, height: frame.height)]
            }
        }
        var lines: [CGRect] = []
        super.enumerateTextSegments(in: range, type: .standard, options: .rangeNotRequired) { _, text, _, _ in
            if text.width >= 1, frame.minY - 1 <= text.midY, text.midY <= frame.maxY + 1 { lines.append(text) }
            return true
        }
        // Full line height, so the lines of a paragraph join up.
        let bottoms = Set(lines.map(\.maxY)).sorted()
        return lines.map { text in
            let top = bottoms.last { $0 < text.maxY } ?? frame.minY
            let bottom = text.maxY == bottoms.last ? frame.maxY : text.maxY
            return CGRect(x: text.minX, y: top, width: text.width, height: bottom - top)
        }
    }
}
