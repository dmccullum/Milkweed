import AppKit
import MilkweedCore

// HOW LIVE HIDES MARKERS (docs/DESIGN.md › Modes, engineering note)
//
// The text storage always holds the file's exact text; saving writes `string`. Live hides a marker by giving its
// characters attributes that draw nothing at (almost) no width: a 0.01 pt font and a clear colour, plus
// `.milkweedHidden` naming the run's edge (`LivePresentation.Edge`). Nothing about the characters changes.
//
// Alternatives rejected:
// - NSTextContentStorageDelegate `textParagraphWith` returning a shorter display paragraph: TextKit 2 maps
//   locations inside an element by offset into its attributed string, so a paragraph of a different length puts
//   the caret, selection and hit-testing at the wrong characters (and asserts in places).
// - A custom NSTextLayoutFragment that skips glyph runs: the fragment's line fragments are laid out by CoreText
//   from the attributed string, so it can't remove width without the same problem; fragments here only draw
//   decorations (bullets, checkboxes, quote bars, code backgrounds, rules).
//
// What keeps editing right (MarkdownEditor+Live): the caret never rests strictly inside a hidden run; arrow keys
// cross a run of hidden characters and the next visible character as one step; Delete and Forward Delete remove
// the visible character and, when that empties a construct, its markers (`MarkdownFormatting.protectedEdit`);
// an edit that cuts through a construct keeps its markers; copy writes Markdown (plain) and the rendered text (RTF).
//
// Limits: each hidden run still has a few thousandths of a point of width; a line break is never hidden from
// layout, so hidden fence and setext underline lines stay as collapsed lines (drawn as code padding); VoiceOver
// and Find see the Markdown characters; a line break typed in the source shows as a line break (Live can't join
// hard-wrapped lines).

extension NSAttributedString.Key {
    /// On hidden marker characters: the run's `LivePresentation.Edge` raw value.
    nonisolated public static let milkweedHidden = NSAttributedString.Key("MilkweedHidden")
    /// On a link's text in Live: its destination, opened with ⌘-click.
    nonisolated static let milkweedLink = NSAttributedString.Key("MilkweedLink")
    /// On every character of a Live paragraph that draws something besides its text (`LiveDecoration`).
    nonisolated static let milkweedDecoration = NSAttributedString.Key("MilkweedDecoration")
    /// On inline code in Live: drawn on a rounded fill by `LiveLayoutFragment`.
    nonisolated static let milkweedInlineCode = NSAttributedString.Key("MilkweedInlineCode")
}

/// What a Live paragraph draws besides its text. Equal decorations are equal objects, so attribute runs merge.
nonisolated final class LiveDecoration: NSObject, Sendable {
    struct Value: Hashable {
        var quoteDepth = 0
        var quoteStep: CGFloat = 0
        /// Where the text starts (head indent).
        var textStart: CGFloat = 0
        var marker: LivePresentation.ListMarker?
        var markerSize: CGFloat = 0
        /// Code background from `codeStart`; rounded top / bottom.
        var code = false
        var codeStart: CGFloat = 0
        var roundTop = false
        var roundBottom = false
        var rule = false
        /// The first line of a code block's text: draws the block's Copy button at its right.
        var copyButton = false
        /// A table row: a rule under it as wide as the table; heavier under the header.
        var tableRow = false
        var tableHeader = false
        var tableWidth: CGFloat = 0
        /// The table's header text, which names it for widths set by hand (`LiveTheme.tableWidths`).
        var tableKey = ""
        /// Where each column starts, from the text start, and the width the table may use.
        var tableStarts: [CGFloat] = []
        var tableAvailable: CGFloat = 0
        var tableGap: CGFloat = 0
        /// A table row drawn as a grid (the selection is elsewhere): each cell's text, wrapped to its column's
        /// width, and where each cell ends from the row's start (a click there puts the caret at the end).
        var tableCells: TableCells?
        var tableColumnWidths: [CGFloat] = []

        /// The edge before column `j` (1…), from the text start: halfway across the gap.
        func tableEdge(_ j: Int) -> CGFloat { (tableStarts[j] - tableGap / 2).rounded() }
    }

    let value: Value
    init(_ value: Value) { self.value = value }
    override func isEqual(_ object: Any?) -> Bool { (object as? LiveDecoration)?.value == value }
    override var hash: Int { value.hashValue }
}

/// A grid table row's cell text, copied from the styled row before it was hidden.
nonisolated struct TableCells: Hashable, @unchecked Sendable {
    var strings: [NSAttributedString]
    var starts: [Int]
    var ends: [Int]
}

/// Lays out, measures and draws one table cell's text with TextKit 1, apart from the text view.
@MainActor enum TableCellText {
    private static func layout(_ string: NSAttributedString, width: CGFloat) -> (NSTextStorage, NSLayoutManager, NSTextContainer) {
        let storage = NSTextStorage(attributedString: string)
        let manager = NSLayoutManager()
        manager.usesFontLeading = true
        let container = NSTextContainer(size: CGSize(width: max(1, width), height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        return (storage, manager, container)
    }

    static func height(_ string: NSAttributedString, width: CGFloat) -> CGFloat {
        let (storage, manager, container) = layout(string, width: width)
        return withExtendedLifetime(storage) { manager.usedRect(for: container).height.rounded(.up) }
    }

    /// Draws `string` from `origin` (flipped coordinates), with inline code on its rounded fill.
    static func draw(_ string: NSAttributedString, at origin: CGPoint, width: CGFloat) {
        let (storage, manager, container) = layout(string, width: width)
        withExtendedLifetime(storage) {
            string.enumerateAttribute(.milkweedInlineCode, in: NSRange(location: 0, length: string.length)) { value, r, _ in
                guard value != nil, r.length > 0 else { return }
                let font = string.attribute(.font, at: r.location, effectiveRange: nil) as? NSFont
                    ?? NSFont.monospacedSystemFont(ofSize: 15, weight: .regular)
                let kern = (string.attribute(.kern, at: NSMaxRange(r) - 1, effectiveRange: nil) as? CGFloat) ?? 0
                let pad = max(0, kern - 1)
                let glyphs = manager.glyphRange(forCharacterRange: r, actualCharacterRange: nil)
                manager.enumerateLineFragments(forGlyphRange: glyphs) { line, _, _, lineGlyphs, _ in
                    let part = NSIntersectionRange(glyphs, lineGlyphs)
                    guard part.length > 0 else { return }
                    let bounds = manager.boundingRect(forGlyphRange: part, in: container)
                    let baseline = line.minY + manager.location(forGlyphAt: part.location).y
                    let trailing = NSMaxRange(part) == NSMaxRange(glyphs) ? kern : 0
                    let rect = CGRect(x: origin.x + bounds.minX - pad, y: origin.y + baseline - font.ascender - 1.5,
                                      width: bounds.width - trailing + 2 * pad, height: font.ascender - font.descender + 3)
                    EditorTheme.codeFill.setFill()
                    NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()
                }
            }
            manager.drawGlyphs(forGlyphRange: manager.glyphRange(for: container), at: origin)
        }
    }
}

/// Fonts and paragraph styles for Live at one size and face.
final class LiveTheme {
    let theme: EditorTheme
    let em: CGFloat
    let mono: NSFont
    /// Inline code: SF Mono a little smaller than in code blocks, so a run sits evenly in body text.
    let inlineMono: NSFont
    /// Space inside an inline code fill at each end.
    let inlinePad: CGFloat
    let hiddenFont = NSFont.systemFont(ofSize: 0.01)
    /// Column widths the user set by dragging, by table (its header text): each column but the last, as a
    /// fraction of the width the table may use. The last column takes what's left. View-only, never in the file.
    var tableWidths: [String: [CGFloat]] = [:]
    /// The table row whose cell is being edited in place, and the height its field needs.
    var editingRow: (location: Int, height: CGFloat)?
    let listStep: CGFloat
    let quoteStep: CGFloat
    let codePad: CGFloat
    private var paragraphs: [ParagraphKey: NSParagraphStyle] = [:]
    private var decorations: [LiveDecoration.Value: LiveDecoration] = [:]
    private var traitFonts: [FontKey: NSFont] = [:]
    private var headingFonts: [Int: NSFont] = [:]

    init(_ theme: EditorTheme) {
        self.theme = theme
        em = theme.size
        mono = NSFont.monospacedSystemFont(ofSize: (theme.size * 0.86).rounded(), weight: .regular)
        inlineMono = NSFont.monospacedSystemFont(ofSize: (theme.size * 0.8).rounded(), weight: .regular)
        inlinePad = (theme.size * 0.22).rounded()
        listStep = (theme.size * 1.5).rounded()
        quoteStep = (theme.size * 1.1).rounded()
        codePad = (theme.size * 0.7).rounded()
    }

    /// Title, Heading, Subheading at the design's sizes (New York 34 / 23 / 20, SF Pro 30 / 21 / 18 at 18 and 16);
    /// deeper levels are bold body.
    func heading(_ level: Int) -> NSFont {
        if let font = headingFonts[level] { return font }
        let newYork: [CGFloat] = [34.0 / 18.0, 23.0 / 18.0, 20.0 / 18.0]
        let sanFrancisco: [CGFloat] = [30.0 / 16.0, 21.0 / 16.0, 18.0 / 16.0]
        let ratios = theme.face == .newYork ? newYork : sanFrancisco
        let size = level <= 3 ? (em * ratios[level - 1]).rounded() : em
        let font = NSFont(descriptor: theme.bold.fontDescriptor, size: size) ?? theme.bold
        headingFonts[level] = font
        return font
    }

    struct FontKey: Hashable {
        var font: NSFont
        var bold: Bool
        var italic: Bool
    }

    func font(_ font: NSFont, bold: Bool, italic: Bool) -> NSFont {
        let key = FontKey(font: font, bold: bold, italic: italic)
        if let cached = traitFonts[key] { return cached }
        var traits = font.fontDescriptor.symbolicTraits
        if bold { traits.insert(.bold) } else { traits.remove(.bold) }
        if italic { traits.insert(.italic) } else { traits.remove(.italic) }
        let converted = NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(traits), size: font.pointSize) ?? font
        traitFonts[key] = converted
        return converted
    }

    struct ParagraphKey: Hashable {
        var kind: LivePresentation.LineKind
        var indent: CGFloat
        var fontSize: CGFloat
    }

    static func naturalHeight(_ font: NSFont) -> CGFloat { (font.ascender - font.descender + font.leading).rounded(.up) }

    func paragraph(for line: LivePresentation.Line, font: NSFont) -> NSParagraphStyle {
        let indent = CGFloat(line.quoteDepth) * quoteStep + CGFloat(line.listDepth) * listStep
        let key = ParagraphKey(kind: line.kind, indent: indent, fontSize: font.pointSize)
        if let style = paragraphs[key] { return style }
        let style = NSMutableParagraphStyle()
        style.firstLineHeadIndent = indent
        style.headIndent = indent
        let natural = Self.naturalHeight(font)
        switch line.kind {
        case .collapsed:
            style.minimumLineHeight = 0.01
            style.maximumLineHeight = 0.01
        case .fence(let opening):
            // A code line's extra line spacing lands above its text, and the ascender gap above the capitals is
            // taller than the descender below the baseline. Shift padding from the top fence to the bottom one
            // so the capitals sit in the middle of a one-line block.
            let base = (em * 0.45).rounded()
            let spacing = max(0, (font.pointSize * 1.55).rounded() - natural)
            let shift = ((spacing + font.ascender - font.capHeight - (-font.descender) - font.leading) / 2).rounded()
            let pad = opening ? max(2, base - shift) : base + shift
            style.minimumLineHeight = pad
            style.maximumLineHeight = pad
        case .code:
            style.firstLineHeadIndent = indent + codePad
            style.headIndent = indent + codePad
            style.tailIndent = -codePad
            style.minimumLineHeight = natural
            style.lineSpacing = max(0, (font.pointSize * 1.55).rounded() - natural)
        case .heading(let level):
            style.minimumLineHeight = natural
            style.lineSpacing = max(0, (font.pointSize * (level <= 2 ? 1.22 : 1.35)).rounded() - natural)
        case .rule:
            style.minimumLineHeight = theme.lineHeight
            style.maximumLineHeight = theme.lineHeight
        case .body, .source:
            style.minimumLineHeight = natural
            style.lineSpacing = max(0, theme.lineHeight - natural)
        case .tableRow:
            style.minimumLineHeight = natural
            style.lineSpacing = max(0, theme.lineHeight - natural)
            style.paragraphSpacingBefore = (em * 0.45).rounded()
        }
        paragraphs[key] = style
        return style
    }

    func decoration(for line: LivePresentation.Line) -> LiveDecoration? {
        var value = LiveDecoration.Value()
        value.quoteDepth = line.quoteDepth
        value.quoteStep = quoteStep
        value.textStart = CGFloat(line.quoteDepth) * quoteStep + CGFloat(line.listDepth) * listStep
        value.marker = line.marker
        value.markerSize = em
        switch line.kind {
        case .fence(let opening):
            value.code = true
            value.roundTop = opening
            value.roundBottom = !opening
        case .code(let top, let bottom):
            value.code = true
            value.roundTop = top
            value.roundBottom = bottom
        case .rule:
            value.rule = true
        default: break
        }
        value.codeStart = value.textStart
        value.copyButton = value.code && line.copySpan != nil
        guard value.quoteDepth > 0 || value.marker != nil || value.code || value.rule else { return nil }
        return cached(value)
    }

    /// A table row's decoration: the rule under it, `width` long.
    func tableDecoration(for line: LivePresentation.Line, header: Bool, width: CGFloat, key: String, starts: [CGFloat], available: CGFloat,
                         cells: TableCells? = nil, columnWidths: [CGFloat] = []) -> LiveDecoration {
        var value = LiveDecoration.Value()
        value.tableCells = cells
        value.tableColumnWidths = cells == nil ? [] : columnWidths
        value.tableKey = key
        value.tableStarts = starts.map { $0.rounded() }
        value.tableAvailable = available.rounded()
        value.tableGap = (em * 1.2).rounded()
        value.quoteDepth = line.quoteDepth
        value.quoteStep = quoteStep
        value.textStart = CGFloat(line.quoteDepth) * quoteStep + CGFloat(line.listDepth) * listStep
        value.tableRow = true
        value.tableHeader = header
        value.tableWidth = width.rounded()
        return cached(value)
    }

    private func cached(_ value: LiveDecoration.Value) -> LiveDecoration {
        if let cached = decorations[value] { return cached }
        // Grid table rows carry their text, so the cache can grow with every edit: start over now and then.
        if decorations.count > 4000 { decorations.removeAll() }
        let decoration = LiveDecoration(value)
        decorations[value] = decoration
        return decoration
    }
}

/// Turns a `LivePresentation` into text storage attributes.
enum LiveStyler {
    /// Styles `range` (whole lines). `pending` are typed syntax characters to dim while they are still plain text.
    /// Call inside `beginEditing()` / `endEditing()`.
    static func apply(_ presentation: LivePresentation, to storage: NSTextStorage, range: NSRange, theme: LiveTheme, pending: [Int]) {
        let base = theme.theme
        storage.setAttributes(base.base, range: range)
        guard range.length > 0 else { return }
        let upper = NSMaxRange(range)

        func clip(_ span: TextSpan) -> NSRange? {
            let a = max(span.location, range.location), b = min(span.end, upper)
            return a < b ? NSRange(location: a, length: b - a) : nil
        }

        for line in presentation.lines {
            guard let r = clip(line.range) else { continue }
            var font = base.regular
            var colour: NSColor?
            switch line.kind {
            case .heading(let level): font = theme.heading(level)
            case .code, .fence: font = theme.mono
            case .tableRow(let header): font = header ? base.bold : base.regular
            case .source(let monospaced):
                font = monospaced ? theme.mono : base.regular
                colour = .secondaryLabelColor
            default: break
            }
            // Print C: quotes in italic secondary text, done tasks in secondary text.
            if line.quoteDepth > 0, case .body = line.kind {
                font = theme.font(font, bold: false, italic: true)
                colour = .secondaryLabelColor
            }
            if case .task(true) = line.marker { colour = .secondaryLabelColor }
            storage.addAttribute(.font, value: font, range: r)
            storage.addAttribute(.paragraphStyle, value: theme.paragraph(for: line, font: font), range: r)
            if let colour { storage.addAttribute(.foregroundColor, value: colour, range: r) }
            if let decoration = theme.decoration(for: line) { storage.addAttribute(.milkweedDecoration, value: decoration, range: r) }
        }

        var hidden: [(NSRange, LivePresentation.Edge)] = []
        for run in presentation.runs {
            guard let r = clip(run.range) else { continue }
            switch run.style {
            case .hidden(let edge): hidden.append((r, edge))
            case .dimmed: storage.addAttribute(.foregroundColor, value: EditorTheme.marker, range: r)
            case .source(let monospaced):
                storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: r)
                if monospaced { storage.addAttribute(.font, value: theme.mono, range: r) }
            case .strong, .emphasis:
                let bold = run.style == .strong
                storage.enumerateAttribute(.font, in: r) { value, sub, _ in
                    guard let font = value as? NSFont else { return }
                    // Emphasis in italic text (a quote) turns upright, as in Print C.
                    let traits = font.fontDescriptor.symbolicTraits
                    let italic = bold ? traits.contains(.italic) : !traits.contains(.italic)
                    storage.addAttribute(.font, value: theme.font(font, bold: bold || traits.contains(.bold), italic: italic), range: sub)
                }
            case .strikethrough:
                storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: r)
            case .code:
                storage.addAttribute(.font, value: theme.inlineMono, range: r)
                storage.addAttribute(.milkweedInlineCode, value: true, range: r)
                // Room for the fill's padding: after the hidden opening backtick and after the last character.
                let space = theme.inlinePad + 1
                if r.location > 0 { storage.addAttribute(.kern, value: space, range: NSRange(location: r.location - 1, length: 1)) }
                storage.addAttribute(.kern, value: space, range: NSRange(location: NSMaxRange(r) - 1, length: 1))
            case .codeBlock:
                storage.addAttribute(.font, value: theme.mono, range: r)
            case .link(let url):
                storage.addAttribute(.foregroundColor, value: EditorTheme.accent, range: r)
                storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: r)
                storage.addAttribute(.milkweedLink, value: url, range: r)
            }
        }
        for (r, edge) in hidden {
            storage.addAttributes([.font: theme.hiddenFont, .foregroundColor: NSColor.clear, .milkweedHidden: edge.rawValue], range: r)
            storage.removeAttribute(.underlineStyle, range: r)
            storage.removeAttribute(.strikethroughStyle, range: r)
            storage.removeAttribute(.backgroundColor, range: r)
            storage.removeAttribute(.milkweedLink, range: r)
        }
        layOutTables(presentation, in: storage, range: range, theme: theme)
        for location in pending where location >= range.location && location < upper {
            if storage.attribute(.milkweedHidden, at: location, effectiveRange: nil) == nil {
                storage.addAttribute(.foregroundColor, value: EditorTheme.marker, range: NSRange(location: location, length: 1))
            }
        }
    }
}

extension LiveStyler {
    /// Lines up the cells of every table in `range` in columns: measures each cell as styled, sets one width per
    /// column for the whole table (the last keeps at least 42 % of the width), then spaces each
    /// cell with kerning on the last hidden character before it. A row too long for the column wraps under its
    /// last cell.
    /// A table's name for widths set by hand: its header cells' text.
    static func tableKey(_ table: LivePresentation.Table, in storage: NSTextStorage) -> String {
        guard let header = table.rows.first else { return "" }
        let text = storage.string as NSString
        return header.cells.map { $0.content.end <= text.length ? text.substring(with: $0.content.nsRange) : "" }.joined(separator: "|")
    }

    static func layOutTables(_ presentation: LivePresentation, in storage: NSTextStorage, range: NSRange, theme: LiveTheme) {
        var done = Set<TextSpan>()
        let upper = NSMaxRange(range)
        let length = storage.length
        let gap = (theme.em * 1.2).rounded()
        for line in presentation.lines {
            guard let ref = line.table, !done.contains(ref.table.range) else { continue }
            done.insert(ref.table.range)
            let table = ref.table
            let columns = table.columns
            guard columns > 0 else { continue }

            func width(_ span: TextSpan) -> CGFloat {
                guard span.length > 0, span.end <= length else { return 0 }
                return storage.attributedSubstring(from: span.nsRange).size().width
            }
            var widths = [CGFloat](repeating: 0, count: columns)
            for row in table.rows {
                for (j, cell) in row.cells.enumerated() where j < columns { widths[j] = max(widths[j], width(cell.content)) }
            }
            let indent = CGFloat(line.quoteDepth) * theme.quoteStep + CGFloat(line.listDepth) * theme.listStep
            let available = max(200, theme.theme.measure - indent)
            let key = tableKey(table, in: storage)
            if columns > 1, let set = theme.tableWidths[key], set.count == columns - 1 {
                // Set by hand: the last column takes what's left, at least an eighth of the width.
                for j in 0..<(columns - 1) { widths[j] = (set[j] * available).rounded() }
                let used = widths[0..<(columns - 1)].reduce(0, +) + gap * CGFloat(columns - 1)
                widths[columns - 1] = max((available / 8).rounded(), available - used)
            } else if columns > 1 {
                // Every column wraps. A column that fits in an even share of the room keeps its natural width;
                // the others share what's left in proportion to their widest cells.
                var room = available - gap * CGFloat(columns - 1)
                if widths.reduce(0, +) > room {
                    var open = Set(0..<columns)
                    var changed = true
                    while changed, !open.isEmpty {
                        changed = false
                        let share = room / CGFloat(open.count)
                        for j in open where widths[j] <= share { room -= widths[j]; open.remove(j); changed = true }
                    }
                    let natural = open.reduce(0) { $0 + widths[$1] }
                    for j in open where natural > 0 { widths[j] = max(40, (widths[j] * room / natural).rounded(.down)) }
                }
            }
            var starts = [CGFloat](repeating: 0, count: columns)
            for j in 1..<max(1, columns) where columns > 1 { starts[j] = starts[j - 1] + widths[j - 1] + gap }
            let tableWidth = theme.tableWidths[key] != nil ? available : min(available, starts[columns - 1] + widths[columns - 1])

            for row in table.rows {
                let lineRange = row.line.nsRange
                guard lineRange.location >= range.location, lineRange.location < upper, row.line.end <= length else { continue }
                let full = NSRange(location: lineRange.location, length: min(length, NSMaxRange(storage.mutableString.lineRange(for: lineRange))) - lineRange.location)
                do {
                    // A grid row: copy each cell's styled text for the fragment to draw, wrapped to its column, then
                    // hide the row's own text on one line as tall as the tallest cell.
                    let rowFont = row.header ? theme.theme.bold : theme.theme.regular
                    let natural = LiveTheme.naturalHeight(rowFont)
                    var strings: [NSAttributedString] = []
                    var cellStarts: [Int] = []
                    var ends: [Int] = []
                    var height = natural + max(0, theme.theme.lineHeight - natural)
                    for j in 0..<columns {
                        let cell = j < row.cells.count ? row.cells[j] : nil
                        let string = NSMutableAttributedString(attributedString: cell.map { storage.attributedSubstring(from: $0.content.nsRange) }
                                                               ?? NSAttributedString())
                        let style = NSMutableParagraphStyle()
                        switch j < table.alignments.count ? table.alignments[j] : .none {
                        case .right: style.alignment = .right
                        case .center: style.alignment = .center
                        default: style.alignment = .left
                        }
                        style.minimumLineHeight = natural
                        style.lineSpacing = max(0, theme.theme.lineHeight - natural)
                        let all = NSRange(location: 0, length: string.length)
                        // A cell that opens with inline code: its wrapped lines start where the code does, after the
                        // fill's padding.
                        var first = 0
                        while first < string.length, string.attribute(.milkweedHidden, at: first, effectiveRange: nil) != nil { first += 1 }
                        if first < string.length, string.attribute(.milkweedInlineCode, at: first, effectiveRange: nil) != nil {
                            style.headIndent = theme.inlinePad + 1
                        }
                        string.addAttribute(.paragraphStyle, value: style, range: all)
                        string.removeAttribute(.milkweedDecoration, range: all)
                        // TextKit 1 leaves the line spacing off the last line: add it back, as under one-line rows.
                        if string.length > 0 { height = max(height, TableCellText.height(string, width: widths[j]) + style.lineSpacing) }
                        strings.append(string)
                        cellStarts.append((cell?.content.location ?? row.line.end) - row.line.location)
                        ends.append((cell?.content.end ?? row.line.end) - row.line.location)
                    }
                    // The cell being edited in place: room for its field, which shows the cell's Markdown.
                    if let editing = theme.editingRow, editing.location == lineRange.location { height = max(height, editing.height) }
                    storage.addAttributes([.font: theme.hiddenFont, .foregroundColor: NSColor.clear], range: lineRange)
                    storage.removeAttribute(.milkweedInlineCode, range: lineRange)
                    let paragraph = NSMutableParagraphStyle()
                    if let current = storage.attribute(.paragraphStyle, at: lineRange.location, effectiveRange: nil) as? NSParagraphStyle {
                        paragraph.setParagraphStyle(current)
                    }
                    paragraph.minimumLineHeight = height
                    paragraph.maximumLineHeight = height
                    paragraph.lineSpacing = 0
                    storage.addAttribute(.paragraphStyle, value: paragraph, range: full)
                    storage.addAttribute(.milkweedDecoration, value: theme.tableDecoration(for: line, header: row.header, width: tableWidth, key: key, starts: starts, available: available,
                                                                                            cells: TableCells(strings: strings, starts: cellStarts, ends: ends), columnWidths: widths), range: full)
                }
            }
        }
    }
}

/// Draws a Live paragraph's decoration around its text: code background, quote bars, bullet, number or
/// checkbox, rule.
nonisolated final class LiveLayoutFragment: NSTextLayoutFragment, @unchecked Sendable {
    let decoration: LiveDecoration.Value

    init(textElement: NSTextElement, range: NSTextRange?, decoration: LiveDecoration.Value) {
        self.decoration = decoration
        super.init(textElement: textElement, range: range)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private var width: CGFloat {
        textLayoutManager?.textContainer.map { $0.size.width - 2 * $0.lineFragmentPadding } ?? layoutFragmentFrame.width
    }

    /// The column's left edge in the fragment's coordinates: a fragment's frame starts at its paragraph's indent.
    private var columnX: CGFloat { -layoutFragmentFrame.minX + padding }

    override var renderingSurfaceBounds: CGRect {
        super.renderingSurfaceBounds.union(CGRect(x: columnX - padding, y: 0, width: width + 2 * padding, height: layoutFragmentFrame.height))
    }

    /// The checkbox, in the fragment's coordinates (for drawing and for clicks).
    var checkboxRect: CGRect? {
        guard case .task = decoration.marker, let line = textLineFragments.first else { return nil }
        let side = (decoration.markerSize * 0.8).rounded()
        let baseline = line.typographicBounds.minY + line.glyphOrigin.y
        let capHeight = decoration.markerSize * 0.7
        let x = columnX + decoration.textStart - side - (decoration.markerSize * 0.45).rounded()
        return CGRect(x: x, y: (baseline - capHeight / 2 - side / 2).rounded(), width: side, height: side)
    }

    private var padding: CGFloat { textLayoutManager?.textContainer?.lineFragmentPadding ?? 0 }

    /// The code block's Copy button, in the fragment's coordinates (for drawing and for clicks).
    var copyButtonRect: CGRect? {
        guard decoration.copyButton, let line = textLineFragments.first else { return nil }
        let side = (decoration.markerSize * 0.95).rounded()
        // Centre on the capitals of the code line, not its line box (which carries the line spacing above).
        var font = NSFont.monospacedSystemFont(ofSize: decoration.markerSize, weight: .regular)
        let string = line.attributedString
        string.enumerateAttribute(.font, in: NSRange(location: 0, length: string.length)) { value, _, stop in
            if let candidate = value as? NSFont, candidate.pointSize >= 1 { font = candidate; stop.pointee = true }
        }
        let centre = line.typographicBounds.minY + line.glyphOrigin.y - font.capHeight / 2
        let x = columnX + width - side - (decoration.markerSize * 0.5).rounded()
        return CGRect(x: x, y: (centre - side / 2).rounded(), width: side, height: side)
    }

    /// The text view shows a tick in place of this block's Copy button for a moment after a copy.
    private var justCopied: Bool {
        guard let manager = textLayoutManager, let content = manager.textContentManager,
              let textView = manager.textContainer?.textView as? MarkdownTextView else { return false }
        let location = content.offset(from: content.documentRange.location, to: rangeInElement.location)
        return MainActor.assumeIsolated { textView.copiedCodeLine == location }
    }

    /// The column of this row whose cell is being edited in place (its field draws the text), if any.
    private var editingColumn: Int? {
        guard decoration.tableCells != nil, let manager = textLayoutManager, let content = manager.textContentManager,
              let textView = manager.textContainer?.textView as? MarkdownTextView else { return nil }
        let location = content.offset(from: content.documentRange.location, to: rangeInElement.location)
        nonisolated(unsafe) var column: Int?
        MainActor.assumeIsolated {
            if let cell = textView.editingCell, cell.row == location { column = cell.column }
        }
        return column
    }

    /// The column edge the pointer is over in this fragment's table, if any (the text view tracks it).
    private var hoveredEdge: Int? {
        guard decoration.tableRow, let textView = textLayoutManager?.textContainer?.textView as? MarkdownTextView else { return nil }
        let key = decoration.tableKey
        nonisolated(unsafe) var edge: Int?
        MainActor.assumeIsolated {
            if let hover = textView.hoveredTableEdge, hover.key == key { edge = hover.column }
        }
        return edge
    }

    /// Rounded fills behind inline code, padded at each end by the kerning `LiveStyler` leaves around the run.
    private func drawInlineCodeFills(at point: CGPoint) {
        for line in textLineFragments {
            let string = line.attributedString
            let lineRange = line.characterRange
            string.enumerateAttribute(.milkweedInlineCode, in: lineRange) { value, r, _ in
                guard value != nil, r.length > 0 else { return }
                let font = string.attribute(.font, at: r.location, effectiveRange: nil) as? NSFont
                    ?? NSFont.monospacedSystemFont(ofSize: 15, weight: .regular)
                let kern = (string.attribute(.kern, at: NSMaxRange(r) - 1, effectiveRange: nil) as? CGFloat) ?? 0
                let pad = max(0, kern - 1)
                let start = line.locationForCharacter(at: r.location).x
                let end = line.locationForCharacter(at: NSMaxRange(r)).x - kern + pad
                let origin = line.typographicBounds.origin
                let baseline = origin.y + line.glyphOrigin.y
                let rect = CGRect(x: point.x + origin.x + start - pad, y: point.y + baseline - font.ascender - 1.5,
                                  width: end - start + 2 * pad, height: font.ascender - font.descender + 3)
                EditorTheme.codeFill.setFill()
                NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()
            }
        }
    }

    private func drawCopyButton(at point: CGPoint) {
        guard var rect = copyButtonRect else { return }
        rect.origin.x += point.x
        rect.origin.y += point.y
        let copied = justCopied
        let colour: NSColor = copied ? EditorTheme.accent : .secondaryLabelColor
        let configuration = NSImage.SymbolConfiguration(pointSize: rect.height * 0.62, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [colour]))
        guard let image = NSImage(systemSymbolName: copied ? "checkmark" : "doc.on.doc", accessibilityDescription: "Copy")?
            .withSymbolConfiguration(configuration) else { return }
        let size = image.size
        let target = CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height)
        image.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    /// The text view's appearance: decorations draw with its colours (dark mode included), not the app's.
    private var appearance: NSAppearance? {
        guard let textView = textLayoutManager?.textContainer?.textView else { return nil }
        nonisolated(unsafe) var appearance: NSAppearance?
        MainActor.assumeIsolated { appearance = textView.effectiveAppearance }
        return appearance
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        if let appearance {
            appearance.performAsCurrentDrawingAppearance { drawDecorated(at: point, in: context) }
        } else {
            drawDecorated(at: point, in: context)
        }
    }

    private func drawDecorated(at point: CGPoint, in context: CGContext) {
        let d = decoration
        let height = layoutFragmentFrame.height
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        if d.code {
            let rect = CGRect(x: point.x + columnX + d.codeStart, y: point.y, width: max(0, width - d.codeStart), height: height)
            guard rect.width > 0 else { NSGraphicsContext.restoreGraphicsState(); super.draw(at: point, in: context); return }
            let radius: CGFloat = 10
            let path = NSBezierPath()
            let r = rect
            let top = d.roundTop ? radius : 0, bottom = d.roundBottom ? radius : 0
            path.move(to: CGPoint(x: r.minX + top, y: r.minY))
            path.line(to: CGPoint(x: r.maxX - top, y: r.minY))
            if top > 0 { path.curve(to: CGPoint(x: r.maxX, y: r.minY + top), controlPoint1: CGPoint(x: r.maxX, y: r.minY), controlPoint2: CGPoint(x: r.maxX, y: r.minY)) }
            path.line(to: CGPoint(x: r.maxX, y: r.maxY - bottom))
            if bottom > 0 { path.curve(to: CGPoint(x: r.maxX - bottom, y: r.maxY), controlPoint1: CGPoint(x: r.maxX, y: r.maxY), controlPoint2: CGPoint(x: r.maxX, y: r.maxY)) }
            path.line(to: CGPoint(x: r.minX + bottom, y: r.maxY))
            if bottom > 0 { path.curve(to: CGPoint(x: r.minX, y: r.maxY - bottom), controlPoint1: CGPoint(x: r.minX, y: r.maxY), controlPoint2: CGPoint(x: r.minX, y: r.maxY)) }
            path.line(to: CGPoint(x: r.minX, y: r.minY + top))
            if top > 0 { path.curve(to: CGPoint(x: r.minX + top, y: r.minY), controlPoint1: CGPoint(x: r.minX, y: r.minY), controlPoint2: CGPoint(x: r.minX, y: r.minY)) }
            path.close()
            EditorTheme.codeFill.setFill()
            path.fill()
        }
        for level in 0..<d.quoteDepth {
            let x = point.x + columnX + CGFloat(level) * d.quoteStep + 1
            NSColor.tertiaryLabelColor.setFill()
            // Square ends, so the bars of consecutive quote lines join into one.
            CGRect(x: x, y: point.y, width: 3, height: height).fill()
        }
        if d.rule {
            NSColor.separatorColor.setFill()
            CGRect(x: point.x + columnX + d.textStart, y: (point.y + height / 2).rounded(), width: max(0, width - d.textStart), height: 1).fill()
        }
        // The last row of a file that ends in a line break also holds the empty line after it: keep the rule
        // and the handle on the row's own lines.
        let rowHeight = d.tableRow ? (textLineFragments.filter { $0.characterRange.length > 0 }.map(\.typographicBounds.maxY).max() ?? height) : height
        if d.tableRow {
            (d.tableHeader ? NSColor.tertiaryLabelColor : NSColor.separatorColor).setFill()
            CGRect(x: point.x + columnX + d.textStart, y: point.y + rowHeight - 1, width: max(0, min(d.tableWidth, width - d.textStart)), height: 1).fill()
        }
        if d.tableRow, let edge = hoveredEdge, edge < d.tableStarts.count {
            // The grab handle: a line down the column edge, through every row.
            EditorTheme.accent.withAlphaComponent(0.7).setFill()
            CGRect(x: point.x + columnX + d.textStart + d.tableEdge(edge) - 1, y: point.y, width: 2, height: rowHeight).fill()
        }
        if d.tableCells == nil { drawInlineCodeFills(at: point) }
        if let cells = d.tableCells, let first = textLineFragments.first {
            let top = point.y + first.typographicBounds.minY
            let left = point.x + columnX + d.textStart
            nonisolated(unsafe) let strings = cells.strings
            let starts = d.tableStarts, widths = d.tableColumnWidths
            let skip = editingColumn
            MainActor.assumeIsolated {
                for (j, string) in strings.enumerated() where j < starts.count && j < widths.count && string.length > 0 && j != skip {
                    TableCellText.draw(string, at: CGPoint(x: left + starts[j], y: top), width: widths[j])
                }
            }
        }
        NSGraphicsContext.restoreGraphicsState()

        super.draw(at: point, in: context)

        if d.copyButton {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            drawCopyButton(at: point)
            NSGraphicsContext.restoreGraphicsState()
        }

        guard let marker = d.marker, let line = textLineFragments.first else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        switch marker {
        case .task(let checked):
            if var box = checkboxRect {
                box.origin.x += point.x
                box.origin.y += point.y
                let shape = NSBezierPath(roundedRect: box.insetBy(dx: 0.75, dy: 0.75), xRadius: 3.5, yRadius: 3.5)
                if checked {
                    EditorTheme.accent.setFill()
                    shape.fill()
                    let tick = NSBezierPath()
                    tick.move(to: CGPoint(x: box.minX + box.width * 0.26, y: box.minY + box.height * 0.53))
                    tick.line(to: CGPoint(x: box.minX + box.width * 0.43, y: box.minY + box.height * 0.70))
                    tick.line(to: CGPoint(x: box.minX + box.width * 0.75, y: box.minY + box.height * 0.32))
                    tick.lineWidth = 1.8
                    tick.lineCapStyle = .round
                    tick.lineJoinStyle = .round
                    NSColor.white.setStroke()
                    tick.stroke()
                } else {
                    shape.lineWidth = 1.2
                    NSColor.secondaryLabelColor.setStroke()
                    shape.stroke()
                }
            }
        case .bullet, .number:
            let label: String
            if case .number(let n) = marker { label = "\(n)." } else { label = "•" }
            // The line's text face (New York or SF Pro), skipping the hidden prefix's 0.01 pt characters.
            var font = NSFont.systemFont(ofSize: d.markerSize)
            let string = line.attributedString
            string.enumerateAttribute(.font, in: NSRange(location: 0, length: string.length)) { value, _, stop in
                if let candidate = value as? NSFont, candidate.pointSize >= 1 { font = candidate; stop.pointee = true }
            }
            let bodyFont = NSFont(descriptor: font.fontDescriptor.withSymbolicTraits([]), size: max(font.pointSize, d.markerSize)) ?? font
            let text = NSAttributedString(string: label, attributes: [.font: bodyFont, .foregroundColor: NSColor.secondaryLabelColor])
            let size = text.size()
            let baseline = line.typographicBounds.minY + line.glyphOrigin.y
            let x = point.x + columnX + d.textStart - size.width - (d.markerSize * 0.45).rounded()
            text.draw(at: CGPoint(x: x, y: point.y + baseline - bodyFont.ascender))
        }
        NSGraphicsContext.restoreGraphicsState()
    }
}
