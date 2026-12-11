import AppKit
import MilkweedCore

/// The text field that edits one table cell in place, over the grid. It looks like the cell it covers, with the
/// Markdown's markers hidden, and writes every change straight into the document.
final class TableCellField: NSTextView {
    weak var session: TableCellSession?
    /// The key command being performed, and whether the mouse is down: how the selection is changing.
    var currentCommand: Selector?
    var isTrackingMouse = false

    override func doCommand(by selector: Selector) {
        if let session, session.handle(selector) { return }
        // A caret that moved on its own starts a new undo step.
        if !["insertText:", "deleteBackward:", "deleteForward:", "noop:"].contains(NSStringFromSelector(selector)) { session?.breakUndo() }
        let saved = currentCommand
        currentCommand = selector
        super.doCommand(by: selector)
        currentCommand = saved
    }

    // Undo in a cell is the document's. The field's own undo manager has nothing in it (`TableCellSession.noUndo`).
    @objc func undo(_ sender: Any?) { session?.editor?.textView.undoManager?.undo() }
    @objc func redo(_ sender: Any?) { session?.editor?.textView.undoManager?.redo() }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        let manager = session?.editor?.textView.undoManager
        switch item.action {
        case #selector(undo(_:)): return manager?.canUndo ?? false
        case #selector(redo(_:)): return manager?.canRedo ?? false
        default: return super.validateUserInterfaceItem(item)
        }
    }

    override func selectAll(_ sender: Any?) {
        session?.breakUndo()
        super.selectAll(sender)
    }

    override func cut(_ sender: Any?) {
        session?.breakUndo()
        super.cut(sender)
        session?.breakUndo()
    }

    override func mouseDown(with event: NSEvent) {
        session?.breakUndo()
        if let session, let editor = session.editor {
            let point = convert(event.locationInWindow, from: nil)
            let modifiers = event.modifierFlags.intersection([.shift, .command, .control, .option])
            // A press in the selection drags the text, and a double-click selects words: AppKit's own.
            if event.clickCount == 1, modifiers.isEmpty, !NSLocationInRange(session.characterIndex(at: point), selectedRange()) {
                return editor.trackCellDrag(from: event)
            }
        }
        isTrackingMouse = true
        super.mouseDown(with: event)
        isTrackingMouse = false
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        let typed = string as? String ?? (string as? NSAttributedString)?.string
        if let session, let typed, session.type(typed, replacing: replacementRange) { return }
        super.insertText(string, replacementRange: replacementRange)
    }

    override func deleteBackward(_ sender: Any?) {
        session?.skipHidden(forward: false)
        super.deleteBackward(sender)
    }

    override func deleteForward(_ sender: Any?) {
        session?.skipHidden(forward: true)
        super.deleteForward(sender)
    }

    override func shouldChangeText(inRanges affectedRanges: [NSValue], replacementStrings: [String]?) -> Bool {
        if !hasMarkedText(), affectedRanges.count == 1, let strings = replacementStrings, strings.count == 1,
           let session, session.protect(affectedRanges[0].rangeValue, replacement: strings[0]) { return false }
        return super.shouldChangeText(inRanges: affectedRanges, replacementStrings: replacementStrings)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let editor = session?.editor else { return super.menu(for: event) }
        let page = editor.textView
        // The page's context menu, with the table commands in place of the block styles.
        let menu = NSMenu(title: "Text")
        menu.autoenablesItems = false
        let selected = selectedRange().length > 0
        func add(_ title: String, _ action: Selector, to target: NSTextView, enabled: Bool = true) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = target
            item.isEnabled = enabled
        }
        add("Cut", #selector(milkweedCellCut(_:)), to: self, enabled: selected)
        add("Copy", #selector(milkweedCellCopy(_:)), to: self, enabled: selected)
        add("Paste", #selector(milkweedCellPaste(_:)), to: self)
        menu.addItem(.separator())
        add("Link…", #selector(MarkdownTextView.milkweedLink(_:)), to: page)
        add("Bold", MarkdownTextView.selector(for: InlineStyle.bold), to: page)
        add("Italic", MarkdownTextView.selector(for: InlineStyle.italic), to: page)
        menu.addItem(.separator())
        for (title, commands) in [("Row", MarkdownEditor.rowCommands), ("Column", MarkdownEditor.columnCommands)] {
            let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
            item.submenu = editor.tableMenu(commands)
        }
        let delete = menu.addItem(withTitle: TableCommand.deleteTable.name, action: #selector(MarkdownTextView.milkweedTableCommand(_:)), keyEquivalent: "")
        delete.target = page
        delete.tag = TableCommand.deleteTable.rawValue
        for item in menu.items { item.image = nil }
        return menu
    }

    @objc func milkweedCellCut(_ sender: Any?) { cut(sender) }
    @objc func milkweedCellCopy(_ sender: Any?) { copy(sender) }
    @objc func milkweedCellPaste(_ sender: Any?) { paste(sender) }

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard let session, let editor = session.editor, let tree = editor.tree, selectedRange().length > 0 else { return false }
        pboard.declareTypes([.string], owner: nil)
        return pboard.setString(MarkdownFormatting.markdown(for: session.documentSpan(selectedRange()), in: editor.storage.mutableString, tree: tree),
                                forType: .string)
    }

    override func paste(_ sender: Any?) {
        if session?.editor?.paste(from: .general) != true { super.paste(sender) }
    }

    override func draw(_ dirtyRect: NSRect) {
        // Inline code's fill, as the grid draws it.
        if let textStorage, let layoutManager, let textContainer {
            TableCellText.drawCodeFills(in: textStorage, manager: layoutManager, container: textContainer, at: textContainerOrigin)
        }
        super.draw(dirtyRect)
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
    /// The undo step that typing adds to, until something ends it (`breakUndo`).
    private var undoStep: CellUndoStep?
    private let noUndo: UndoManager = {
        let manager = UndoManager()
        manager.disableUndoRegistration()
        return manager
    }()
    private var rewriting = false
    /// Set while the session changes the field itself: no snapping, no edit protection.
    private var isPerforming = false
    /// The style to type next, as the page's (`MarkdownEditor.typingState`), in the document's positions.
    private var typingState: TypingState?
    /// Set once the edit has ended (the field may resign after that).
    var finished = false
    /// Set when the text was changed by anything but this session: `range` no longer says where the cell is.
    var stale = false

    init(editor: MarkdownEditor, row: Int, column: Int, header: Bool, range: NSRange) {
        self.editor = editor
        self.row = row
        self.column = column
        self.header = header
        self.range = range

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
        field.allowsUndo = false
        field.textContainerInset = .zero
        field.isVerticallyResizable = false
        field.isHorizontallyResizable = false
        field.focusRingType = .none
        field.clipsToBounds = true
        field.string = editor.storage.mutableString.substring(with: range)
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

    /// Gives the field the look the grid gives the cell: the styled text its row was last drawn with.
    func style() {
        guard let editor, let storage = field.textStorage, !field.hasMarkedText() else { return }
        let base: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.textColor, .paragraphStyle: paragraph]
        let all = NSRange(location: 0, length: storage.length)
        let selection = field.selectedRanges
        performing {
            storage.beginEditing()
            storage.setAttributes(base, range: all)
            if row < editor.storage.length,
               let decoration = editor.storage.attribute(.milkweedDecoration, at: row, effectiveRange: nil) as? LiveDecoration,
               let cells = decoration.value.tableCells, column < cells.strings.count {
                let styled = cells.strings[column]
                // The grid leaves off spaces typed at the cell's ends.
                let offset = row + cells.starts[column] - range.location
                if offset >= 0, offset + styled.length <= storage.length {
                    styled.enumerateAttributes(in: NSRange(location: 0, length: styled.length)) { attributes, r, _ in
                        storage.setAttributes(attributes, range: NSRange(location: r.location + offset, length: r.length))
                    }
                    // One paragraph has one style; the trailing spaces take it too.
                    if styled.length > 0, let style = styled.attribute(.paragraphStyle, at: 0, effectiveRange: nil) {
                        storage.addAttribute(.paragraphStyle, value: style, range: all)
                    }
                }
            }
            storage.endEditing()
            field.selectedRanges = selection
        }
        field.typingAttributes = base
        field.needsDisplay = true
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

    // MARK: Editing

    private var hidden: HiddenRuns { HiddenRuns(storage: field.textStorage!) }

    private func performing(_ body: () -> Void) {
        let saved = isPerforming
        isPerforming = true
        body()
        isPerforming = saved
    }

    func documentSpan(_ r: NSRange) -> TextSpan { TextSpan(location: range.location + r.location, length: r.length) }

    /// Makes a change given in the document's positions; false when it reaches outside the cell.
    @discardableResult
    func perform(_ change: TextChange) -> Bool {
        guard change.range.location >= range.location, change.range.end <= NSMaxRange(range) else { return false }
        let local = NSRange(location: change.range.location - range.location, length: change.range.length)
        performing {
            if !change.isSelectionOnly, field.shouldChangeText(in: local, replacementString: change.replacement) {
                field.textStorage?.replaceCharacters(in: local, with: change.replacement)
                field.didChangeText()
            }
            let length = (field.string as NSString).length
            let start = min(length, max(0, change.selection.location - range.location))
            field.setSelectedRange(NSRange(location: start, length: min(length - start, change.selection.length)))
        }
        return true
    }

    /// A keystroke, when it types something other than the characters themselves, as on the page.
    func type(_ string: String, replacing replaced: NSRange) -> Bool {
        let selection = field.selectedRange()
        guard let editor, let tree = editor.tree, !rewriting, !isPerforming, !field.hasMarkedText(), selection.length == 0,
              replaced.location == NSNotFound || replaced == selection else { return false }
        let state = typingState ?? editor.typingState
        guard let (change, next) = MarkdownFormatting.typing(string, at: range.location + selection.location, state: state,
                                                             in: editor.storage.mutableString, tree: tree),
              !change.replacement.contains("|"), !change.replacement.contains("\n"), perform(change) else { return false }
        editor.typingState = nil
        typingState = next
        return true
    }

    /// Puts the caret past the hidden markers beside it, so Delete takes a character that shows.
    func skipHidden(forward: Bool) {
        let selection = field.selectedRange()
        guard selection.length == 0 else { return }
        let slot = hidden.slot(selection.location)
        let target = forward ? slot.end : slot.start
        // Nothing beyond them: leave the caret, with nothing to delete.
        guard target != selection.location else { return }
        performing { field.setSelectedRange(NSRange(location: target, length: 0)) }
    }

    /// Makes another edit in place of one that would cut a construct. True when it did.
    func protect(_ r: NSRange, replacement: String) -> Bool {
        guard let editor, let tree = editor.tree, !isPerforming, !rewriting else { return false }
        let start = hidden.outside(r.location, left: true), end = max(start, hidden.outside(NSMaxRange(r), left: false))
        let edit = MarkdownFormatting.protectedEdit(range: documentSpan(NSRange(location: start, length: end - start)), replacement: replacement,
                                                    in: editor.storage.mutableString, tree: tree)
        guard edit.range.nsRange != documentSpan(r).nsRange || edit.replacement != replacement,
              !replacement.contains(where: { $0 == "|" || $0.isNewline }) else { return false }
        return perform(TextChange(range: edit.range, replacement: edit.replacement,
                                  selection: TextSpan(location: edit.range.location + replacement.utf16.count, length: 0)))
    }

    /// Puts `markdown`, one line of it, in place of the selection.
    func paste(_ markdown: String) {
        let selection = field.selectedRange()
        let text = MarkdownFormatting.cellText(markdown)
        breakUndo()
        if !protect(selection, replacement: text) {
            let span = documentSpan(selection)
            perform(TextChange(range: span, replacement: text, selection: TextSpan(location: span.location + text.utf16.count, length: 0)))
        }
        breakUndo()
    }

    // MARK: NSTextViewDelegate

    func textView(_ textView: NSTextView, willChangeSelectionFromCharacterRanges old: [NSValue], toCharacterRanges new: [NSValue]) -> [NSValue] {
        guard !isPerforming else { return new }
        return hidden.snap(from: old, to: new, command: field.currentCommand, mouse: field.isTrackingMouse)
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        let caret = range.location + field.selectedRange().location
        if typingState?.caret != caret { typingState = nil }
        if let editor, editor.typingState?.caret != caret { editor.typingState = nil }
    }

    /// Where AppKit would register the field's own undo: nowhere, as the session does it (`record`).
    func undoManager(for view: NSTextView) -> UndoManager? { noUndo }

    /// A typed `|` would end the cell and a line break the row: write them as `\|` and a space.
    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
        guard !rewriting, !isPerforming, let replacement = replacementString, replacement.contains(where: { $0 == "|" || $0.isNewline }) else { return true }
        rewriting = true
        textView.insertText(MarkdownFormatting.cellText(replacement), replacementRange: affectedCharRange)
        rewriting = false
        return false
    }

    func textDidChange(_ notification: Notification) {
        guard let editor, !finished, !stale else { return }
        record(from: editor.storage.mutableString.substring(with: range), to: field.string)
        write(field.string)
    }

    /// Writes the cell's text to the document and redraws the cell.
    private func write(_ text: String) {
        guard let editor else { return }
        editor.writeCell(self, text: text)
        range.length = (text as NSString).length
        editor.flushRestyle()
        style()
        editor.placeCellField(self)
    }

    // MARK: Undo

    /// Puts an edit on the document's undo, joined with the typing before it.
    private func record(from old: String, to new: String) {
        guard let editor, old != new else { return }
        let length = (new as NSString).length, deletes = length < (old as NSString).length
        if let undoStep, undoStep.deletes == deletes {
            undoStep.range.length = length
            return
        }
        let step = CellUndoStep(range: NSRange(location: range.location, length: length), text: old, deletes: deletes)
        editor.textView.breakUndoCoalescing()
        editor.registerUndo(step)
        undoStep = step
    }

    /// The next edit is an undo step of its own.
    func breakUndo() { undoStep = nil }

    /// Shows `text`, put back by undo or redo, and writes it to the document.
    func restore(_ text: String) {
        let old = Array(field.string.utf16), new = Array(text.utf16)
        var suffix = 0
        while suffix < min(old.count, new.count), old[old.count - 1 - suffix] == new[new.count - 1 - suffix] { suffix += 1 }
        breakUndo()
        performing {
            field.string = text
            write(text)
            field.setSelectedRange(NSRange(location: HiddenRuns(storage: field.textStorage!).restingPosition(new.count - suffix), length: 0))
        }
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
        case #selector(NSResponder.moveLeft(_:)) where selection.length == 0 && hidden.slot(selection.location).start == 0:
            editor.moveCellEdit(from: self, by: -1, caretAtEnd: true)
        case #selector(NSResponder.moveRight(_:)) where selection.length == 0 && hidden.slot(selection.location).end == length:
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
}

/// One undo step for a cell: what undoing puts in `range`, which grows as typing joins the step.
nonisolated final class CellUndoStep {
    var range: NSRange
    let text: String
    /// The step is a run of deletions, not of typing.
    let deletes: Bool

    init(range: NSRange, text: String, deletes: Bool) {
        self.range = range
        self.text = text
        self.deletes = deletes
    }
}
