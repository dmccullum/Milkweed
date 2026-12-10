import AppKit
import MilkweedCore

/// The text field that edits one table cell in place, over the grid. It shows the cell's Markdown with its
/// formatting applied and the syntax dimmed, and writes every change straight into the document.
final class TableCellField: NSTextView {
    weak var session: TableCellSession?

    override func doCommand(by selector: Selector) {
        if let session, session.handle(selector) { return }
        super.doCommand(by: selector)
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned, let session, !session.finished { session.editor?.endCellEdit(session, caretAfterTable: false) }
        return resigned
    }
}

/// One cell being edited: which cell, the text it started with, and the field over it.
final class TableCellSession: NSObject, NSTextViewDelegate {
    weak var editor: MarkdownEditor?
    let field: TableCellField
    /// The start of the cell's row line, and its column.
    let row: Int
    let column: Int
    let header: Bool
    /// The cell's text in the document, kept current as the field changes.
    private(set) var range: NSRange
    private let original: String
    private let fieldUndo = UndoManager()
    private var rewriting = false
    /// Set once the edit has ended (the field may resign after that).
    var finished = false

    init(editor: MarkdownEditor, row: Int, column: Int, header: Bool, range: NSRange) {
        self.editor = editor
        self.row = row
        self.column = column
        self.header = header
        self.range = range
        original = (editor.storage.string as NSString).substring(with: range)

        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        field = TableCellField(frame: .zero, textContainer: container)
        super.init()
        field.session = self
        field.delegate = self
        field.drawsBackground = false
        field.isRichText = false
        field.allowsUndo = true
        field.textContainerInset = .zero
        field.isVerticallyResizable = false
        field.isHorizontallyResizable = false
        field.focusRingType = .none
        field.clipsToBounds = true
        field.string = original
        style()
    }

    // MARK: Styling

    private var font: NSFont {
        guard let theme = editor?.liveTheme else { return .systemFont(ofSize: 15) }
        return header ? theme.theme.bold : theme.theme.regular
    }

    var paragraph: NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        guard let theme = editor?.liveTheme else { return style }
        let natural = LiveTheme.naturalHeight(font)
        style.minimumLineHeight = natural
        style.lineSpacing = max(0, theme.theme.lineHeight - natural)
        return style
    }

    /// The cell's Markdown in the row's face, with bold, italic, code and links shown and their syntax dimmed.
    func style() {
        guard let theme = editor?.liveTheme, let storage = field.textStorage else { return }
        let base: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.textColor, .paragraphStyle: paragraph]
        field.typingAttributes = base
        let text = storage.string
        let all = NSRange(location: 0, length: storage.length)
        let selection = field.selectedRanges
        storage.beginEditing()
        storage.setAttributes(base, range: all)
        if !text.isEmpty {
            let tree = DocumentTree(parsing: text)
            var bold = Set<Int>(), italic = Set<Int>()
            for run in tree.styleRuns() {
                let r = NSIntersectionRange(run.range.nsRange, all)
                guard r.length > 0 else { continue }
                switch run.role {
                case .strong: bold.formUnion(r.location..<NSMaxRange(r))
                case .emphasis: italic.formUnion(r.location..<NSMaxRange(r))
                case .code:
                    storage.addAttribute(.font, value: theme.inlineMono, range: r)
                    storage.addAttribute(.backgroundColor, value: EditorTheme.codeFill, range: r)
                case .link, .image, .footnote: storage.addAttribute(.foregroundColor, value: EditorTheme.accent, range: r)
                case .strikethrough: storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: r)
                default: break
                }
            }
            for i in bold.union(italic) where i < storage.length {
                guard let current = storage.attribute(.font, at: i, effectiveRange: nil) as? NSFont, current.pointSize >= 1,
                      !current.isFixedPitch else { continue }
                storage.addAttribute(.font, value: theme.font(current, bold: bold.contains(i) || header, italic: italic.contains(i)),
                                     range: NSRange(location: i, length: 1))
            }
            for run in tree.styleRuns() { guard case .marker = run.role else { continue }
                let r = NSIntersectionRange(run.range.nsRange, all)
                if r.length > 0 { storage.addAttribute(.foregroundColor, value: EditorTheme.marker, range: r) }
            }
        }
        storage.endEditing()
        field.selectedRanges = selection
    }

    /// The field's height for `width`, at least one line.
    func height(for width: CGFloat) -> CGFloat {
        guard let layout = field.layoutManager, let container = field.textContainer else { return 0 }
        container.size = CGSize(width: max(1, width), height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let lines = layout.usedRect(for: container).height
        let one = LiveTheme.naturalHeight(font) + paragraph.lineSpacing
        return max(one, lines + paragraph.lineSpacing).rounded(.up)
    }

    /// The caret position nearest `point`, in the field's coordinates.
    func characterIndex(at point: CGPoint) -> Int {
        guard let layout = field.layoutManager, let container = field.textContainer else { return 0 }
        layout.ensureLayout(for: container)
        var fraction: CGFloat = 0
        let index = layout.characterIndex(for: point, in: container, fractionOfDistanceBetweenInsertionPoints: &fraction)
        let length = (field.string as NSString).length
        guard index < length else { return length }
        return fraction > 0.5 ? NSMaxRange((field.string as NSString).rangeOfComposedCharacterSequence(at: index)) : index
    }

    // MARK: NSTextViewDelegate

    func undoManager(for view: NSTextView) -> UndoManager? { fieldUndo }

    /// A typed `|` would end the cell and a line break the row: write them as `\|` and a space.
    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
        guard !rewriting, let replacement = replacementString, replacement.contains(where: { $0 == "|" || $0.isNewline }) else { return true }
        var safe = ""
        var previous: Character?
        for c in replacement {
            if c == "|", previous != "\\" { safe += "\\|" } else if c.isNewline { safe += " " } else { safe.append(c) }
            previous = c
        }
        rewriting = true
        textView.insertText(safe, replacementRange: affectedCharRange)
        rewriting = false
        return false
    }

    func textDidChange(_ notification: Notification) {
        guard let editor else { return }
        let text = field.string
        editor.writeCell(self, text: text)
        range.length = (text as NSString).length
        style()
        editor.placeCellField(self)
    }

    // MARK: Keys

    /// Tab and Shift-Tab move between cells; Return and Escape finish; arrows past the text's ends leave the cell.
    func handle(_ selector: Selector) -> Bool {
        guard let editor else { return false }
        let selection = field.selectedRange()
        let length = (field.string as NSString).length
        switch selector {
        case #selector(NSResponder.insertTab(_:)):
            editor.moveCellEdit(from: self, by: 1)
        case #selector(NSResponder.insertBacktab(_:)):
            editor.moveCellEdit(from: self, by: -1)
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.cancelOperation(_:)):
            editor.endCellEdit(self, caretAfterTable: true)
        case #selector(NSResponder.moveLeft(_:)) where selection.length == 0 && selection.location == 0:
            editor.moveCellEdit(from: self, by: -1, caretAtEnd: true)
        case #selector(NSResponder.moveRight(_:)) where selection.length == 0 && selection.location == length:
            editor.moveCellEdit(from: self, by: 1, caretAtEnd: false)
        case #selector(NSResponder.moveUp(_:)) where onEdgeLine(first: true):
            editor.moveCellEditVertically(from: self, down: false)
        case #selector(NSResponder.moveDown(_:)) where onEdgeLine(first: false):
            editor.moveCellEditVertically(from: self, down: true)
        default:
            return false
        }
        return true
    }

    /// The caret is on the field's first (or last) line.
    private func onEdgeLine(first: Bool) -> Bool {
        guard field.selectedRange().length == 0, let layout = field.layoutManager, let container = field.textContainer else { return false }
        let length = (field.string as NSString).length
        guard length > 0 else { return true }
        let location = field.selectedRange().location
        let glyph = layout.glyphIndexForCharacter(at: min(location, length - 1))
        let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let used = layout.usedRect(for: container)
        if first { return line.minY <= used.minY + 1 }
        if location == length, let last = (field.string as NSString).substring(from: length - 1).first, last.isNewline { return true }
        return line.maxY >= used.maxY - 1
    }

    var originalText: String { original }
}
