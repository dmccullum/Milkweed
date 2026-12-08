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
    }

    let value: Value
    init(_ value: Value) { self.value = value }
    override func isEqual(_ object: Any?) -> Bool { (object as? LiveDecoration)?.value == value }
    override var hash: Int { value.hashValue }
}

/// Fonts and paragraph styles for Live at one size and face.
final class LiveTheme {
    let theme: EditorTheme
    let em: CGFloat
    let mono: NSFont
    let hiddenFont = NSFont.systemFont(ofSize: 0.01)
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
        if bold { traits.insert(.bold) }
        if italic { traits.insert(.italic) }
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
        case .fence, .collapsed:
            let pad = line.kind == .collapsed ? 0.01 : (em * 0.45).rounded()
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
        guard value.quoteDepth > 0 || value.marker != nil || value.code || value.rule else { return nil }
        if let cached = decorations[value] { return cached }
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
            case .source(let monospaced):
                font = monospaced ? theme.mono : base.regular
                colour = .secondaryLabelColor
            default: break
            }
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
                    storage.addAttribute(.font, value: theme.font(font, bold: bold, italic: !bold), range: sub)
                }
            case .strikethrough:
                storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: r)
            case .code:
                storage.addAttribute(.font, value: theme.mono, range: r)
                storage.addAttribute(.backgroundColor, value: EditorTheme.codeFill, range: r)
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
        for location in pending where location >= range.location && location < upper {
            if storage.attribute(.milkweedHidden, at: location, effectiveRange: nil) == nil {
                storage.addAttribute(.foregroundColor, value: EditorTheme.marker, range: NSRange(location: location, length: 1))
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

    override func draw(at point: CGPoint, in context: CGContext) {
        let d = decoration
        let height = layoutFragmentFrame.height
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        if d.code {
            let rect = CGRect(x: point.x + columnX + d.codeStart, y: point.y, width: width - d.codeStart, height: height)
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
            CGRect(x: point.x + columnX + d.textStart, y: (point.y + height / 2).rounded(), width: width - d.textStart, height: 1).fill()
        }
        NSGraphicsContext.restoreGraphicsState()

        super.draw(at: point, in: context)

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
                    NSColor.tertiaryLabelColor.setStroke()
                    shape.stroke()
                }
            }
        case .bullet, .number:
            let label: String
            if case .number(let n) = marker { label = "\(n)." } else { label = "•" }
            let font = (line.attributedString.attribute(.font, at: 0, effectiveRange: nil) as? NSFont).flatMap {
                $0.pointSize < 1 ? nil : $0
            } ?? NSFont.systemFont(ofSize: d.markerSize)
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
