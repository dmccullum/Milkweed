import AppKit
import MilkweedCore

/// The two ways a document can be shown (docs/DESIGN.md › Modes).
public enum EditorMode: String, Sendable, CaseIterable {
    /// Prestructured WYSIWYG: formatted text, no Markdown markers shown (they stay in the file; see `LiveStyler`).
    case live
    /// Every character of the file in SF Mono, markers dimmed in the accent colour (Source variant B).
    case source
}

/// The body face for Live, print and export (Settings › Body Font).
public enum BodyFace: String, Sendable, CaseIterable {
    case newYork
    case sanFrancisco
}

/// Fonts, colours and the paragraph style for one mode at one text size. Every colour is dynamic, so a theme
/// stays right when the appearance changes; only a size, face or mode change builds a new one.
struct EditorTheme {
    let mode: EditorMode
    let regular: NSFont
    let bold: NSFont
    let italic: NSFont
    let boldItalic: NSFont
    let paragraph: NSParagraphStyle
    /// Width of the text column: 34 em of Live's body face, in both modes.
    let measure: CGFloat
    let face: BodyFace
    /// Body size and line height (Live: 18 / 29 New York, 16 / 26 SF Pro at the default text size).
    let size: CGFloat
    let lineHeight: CGFloat

    var base: [NSAttributedString.Key: Any] {
        [.font: regular, .foregroundColor: NSColor.textColor, .paragraphStyle: paragraph]
    }

    /// The system's body size, which the Text Size setting starts at; Live's sizes scale from it.
    static let referenceSize = NSFont.preferredFont(forTextStyle: .body).pointSize

    /// 34 em of the body face at the Live size for `size` (612 pt for New York at the default size).
    static func liveMeasure(size: CGFloat, face: BodyFace) -> CGFloat {
        (34 * (size * (face == .newYork ? 18 : 16) / referenceSize).rounded()).rounded()
    }

    init(mode: EditorMode, size: CGFloat, face: BodyFace) {
        self.mode = mode
        self.face = face
        let lineHeight: CGFloat
        switch mode {
        case .source:
            // Source B: SF Mono at one size, 15 / 26 in the design's type table.
            regular = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
            bold = NSFont.monospacedSystemFont(ofSize: size, weight: .bold)
            italic = Self.italic(of: regular)
            boldItalic = Self.italic(of: bold)
            lineHeight = (size * 26 / 15).rounded()
            // Live's column, so switching modes never moves the text sideways.
            measure = Self.liveMeasure(size: size, face: face)
            self.size = size
        case .live:
            // The body face at the Live size: 18 / 29 New York, 16 / 26 SF Pro at the default text size.
            let liveSize = (size * (face == .newYork ? 18 : 16) / Self.referenceSize).rounded()
            let system = NSFont.systemFont(ofSize: liveSize)
            let descriptor = face == .newYork ? (system.fontDescriptor.withDesign(.serif) ?? system.fontDescriptor) : system.fontDescriptor
            regular = NSFont(descriptor: descriptor, size: liveSize) ?? system
            bold = NSFont(descriptor: descriptor.withSymbolicTraits(.bold), size: liveSize) ?? regular
            italic = Self.italic(of: regular)
            boldItalic = Self.italic(of: bold)
            lineHeight = (liveSize * (face == .newYork ? 29 / 18 : 26 / 16)).rounded()
            measure = Self.liveMeasure(size: size, face: face)
            self.size = liveSize
        }
        self.lineHeight = lineHeight
        let style = NSMutableParagraphStyle()
        // Extra leading goes below each line, so the caret keeps the font's height.
        style.lineSpacing = max(0, lineHeight - (regular.ascender - regular.descender + regular.leading).rounded())
        paragraph = style
    }

    private static func italic(of font: NSFont) -> NSFont {
        NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.italic)), size: font.pointSize) ?? font
    }

    // MARK: Colours

    /// Moss, for content on the page: links and Source markers (DESIGN › Colour, F4). The app's AccentColor, which
    /// the system fills with behind white text, is deeper, and deep in dark mode too: the system lightens
    /// it, and white has to reach 4.5:1 on the result. Falls back to the same values when the asset catalog isn't there (`swift run`, tests).
    nonisolated static let accent: NSColor = NSColor(named: "Moss") ?? NSColor(name: "MilkweedMoss") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0x8F / 255, green: 0xCC / 255, blue: 0x2C / 255, alpha: 1)
            : NSColor(srgbRed: 0x4C / 255, green: 0x7D / 255, blue: 0x0E / 255, alpha: 1)
    }

    /// What's drawn on `accent`: white on the deep Moss (4.9:1), the page's dark on the bright one (8.6:1).
    nonisolated static let onAccent = NSColor(name: "MilkweedOnMoss") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 0x1E / 255, alpha: 1) : .white
    }

    /// Source B markers: the accent, dimmed to 78 % (at least 3:1 on the page in both appearances); full strength
    /// with Increase Contrast.
    nonisolated static let marker = NSColor(name: "MilkweedMarker") { appearance in
        var resolved = accent
        appearance.performAsCurrentDrawingAppearance { resolved = accent.usingColorSpace(.sRGB) ?? accent }
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        return highContrast ? resolved : resolved.withAlphaComponent(0.78)
    }

    /// The `--code` fill behind inline code and code blocks.
    nonisolated static let codeFill = NSColor(name: "MilkweedCodeFill") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            // Translucent, so the selection drawn beneath a code block still shows through it. Over the page these
            // come to about #2A2A2C (dark) and #F3F3F5 (light).
            ? NSColor(white: 1, alpha: 0.055)
            : NSColor(srgbRed: 0x1E / 255, green: 0x1E / 255, blue: 0x50 / 255, alpha: 0.045)
    }
}

/// Turns style runs into text storage attributes.
enum Styler {
    private static let boldTrait: UInt8 = 1
    private static let italicTrait: UInt8 = 2

    /// Sets every attribute in `range` (whole lines): the theme's base, then each run in order, so inner runs
    /// layer over outer ones and markers over everything. Call inside `beginEditing()` / `endEditing()`.
    static func apply(_ runs: [StyleRun], to storage: NSTextStorage, range: NSRange, theme: EditorTheme) {
        storage.setAttributes(theme.base, range: range)
        guard theme.mode == .source, range.length > 0 else { return }
        let lower = range.location, upper = NSMaxRange(range)
        var traits = [UInt8](repeating: 0, count: range.length)

        func addTrait(_ trait: UInt8, _ r: NSRange) {
            for i in (r.location - lower)..<(NSMaxRange(r) - lower) { traits[i] |= trait }
        }

        for run in runs {
            let start = max(run.range.location, lower), end = min(run.range.end, upper)
            guard start < end else { continue }
            let r = NSRange(location: start, length: end - start)
            switch run.role {
            case .marker:
                storage.addAttribute(.foregroundColor, value: EditorTheme.marker, range: r)
            case .heading, .strong, .tableHeader:
                addTrait(boldTrait, r)
            case .emphasis:
                addTrait(italicTrait, r)
            case .quote:
                addTrait(italicTrait, r)
                storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: r)
            case .code, .codeBlock:
                storage.addAttribute(.backgroundColor, value: EditorTheme.codeFill, range: r)
            case .link, .image, .footnote:
                storage.addAttribute(.foregroundColor, value: EditorTheme.accent, range: r)
            case .strikethrough:
                storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: r)
            case .frontMatter, .linkDefinition, .html:
                storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: r)
            case .listItem, .task, .table, .math, .thematicBreak:
                break
            }
        }

        // Fonts last, one call per run of equal traits.
        var i = 0
        while i < traits.count {
            let t = traits[i]
            var j = i + 1
            while j < traits.count, traits[j] == t { j += 1 }
            if t != 0 {
                let font = t == boldTrait ? theme.bold : t == italicTrait ? theme.italic : theme.boldItalic
                storage.addAttribute(.font, value: font, range: NSRange(location: lower + i, length: j - i))
            }
            i = j
        }
    }
}
