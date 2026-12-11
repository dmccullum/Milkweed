import AppKit
import MilkweedCore

// HARD RULE: nothing in Milkweed asks a text view or text container for its TextKit 1 layout manager. Asking makes
// AppKit replace the TextKit 2 stack with TextKit 1 for that view, silently. Use `textLayoutManager` and
// `textContentStorage` only. AppKit asks too (a click, sharing), so the page's view and container answer nil: the
// getters are the only way into the switch. (A table cell's field has its own TextKit 1 stack, which is fine.)

/// The page's text container: says it has no TextKit 1 layout manager, rather than switching the page to one.
nonisolated final class TextKit2Container: NSTextContainer {
    override var layoutManager: NSLayoutManager? {
        get { nil }
        set { super.layoutManager = newValue }
    }
}

/// The plain text view: TextKit 2, plain text, the find bar, no substitutions that would rewrite what is typed.
public final class MarkdownTextView: NSTextView {
    /// What Return inserts, matching the file (`\r\n` in a CRLF file).
    public var newline = "\n"
    /// Called when the view's width changes, to recentre the text column.
    var onWidthChange: ((CGFloat) -> Void)?
    /// The editor, for Live's editing rules (MarkdownEditor+Live).
    weak var editor: MarkdownEditor?
    /// The key-bound command being performed (`moveLeft:` …), so selection snapping knows the direction.
    var currentCommand: Selector?
    var isTrackingMouse = false
    /// The code block line whose Copy button shows a tick, for 1.2 s after a copy.
    var copiedCodeLine: Int?
    /// The table cell being edited in place: its row's start and its column.
    var editingCell: (row: Int, column: Int)?

    override public func textViewportLayoutControllerDidLayout(_ controller: NSTextViewportLayoutController) {
        super.textViewportLayoutControllerDidLayout(controller)
        // After this layout pass, not inside it.
        if editingCell != nil || hoveredTableEdge != nil || tableSelection?.isHidden == false || tableOutline?.isHidden == false || selectedRange().length > 0 {
            DispatchQueue.main.async { [weak self] in
                if self?.editingCell != nil { self?.editor?.repositionCellField() }
                if self?.hoveredTableEdge != nil { self?.editor?.updateEdgeHandle() }
                self?.editor?.updateTableSelection()
            }
        }
    }
    /// The table column edge under the pointer (Live): its table's key and the column after it.
    var hoveredTableEdge: (key: String, column: Int)?
    var hoveredTableLocation: Int?
    /// The grab handle shown down a hovered table column edge.
    var edgeHandle: NSView?
    /// The tint behind selected table cells.
    var tableSelection: TableSelectionView?
    /// The outline around the cell being edited, or around selected cells.
    var tableOutline: TableSelectionView?
    /// No TextKit 1 layout manager, ever (see the rule at the top): asking `super` would switch the page to one.
    override public var layoutManager: NSLayoutManager? { nil }
    private var pointerArea: NSTrackingArea?

    /// Pointer moves, for the table column handles.
    override public func updateTrackingAreas() {
        super.updateTrackingAreas()
        if pointerArea == nil {
            let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
            addTrackingArea(area)
            pointerArea = area
        }
    }

    func flashCopied(line: Int, range: NSTextRange) {
        copiedCodeLine = line
        textLayoutManager?.invalidateRenderingAttributes(for: range)
        textLayoutManager?.invalidateLayout(for: range)
        needsDisplay = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, self.copiedCodeLine == line else { return }
            self.copiedCodeLine = nil
            self.textLayoutManager?.invalidateLayout(for: range)
            self.needsDisplay = true
        }
    }
    /// Set while the editor changes the text or selection itself: no snapping, no edit protection.
    var isPerformingEdit = false

    override public func insertNewline(_ sender: Any?) {
        if let editor, editor.liveNewline() { return }
        insertText(newline, replacementRange: selectedRange())
    }

    override public func insertNewlineIgnoringFieldEditor(_ sender: Any?) {
        insertNewline(sender)
    }

    override public func setFrameSize(_ newSize: NSSize) {
        // The column is set for the new width before the frame changes, so each resize step lays out once.
        if newSize.width != frame.width { onWidthChange?(newSize.width) }
        super.setFrameSize(newSize)
    }
}

/// A scroll view holding a `MarkdownTextView` on its own TextKit 2 stack, and the parse that styles it.
///
/// Styling: attributes on the text storage, set from `DocumentTree.styleRuns`. They never reach the file, because
/// saving writes the storage's `string`. Source B needs bold and italic SF Mono, and TextKit 2 rendering attributes
/// can't carry a font, so the storage is the one place that can hold the whole style.
///
/// Editing: the storage delegate reparses the blocks around each edit (`didProcessEditing`) and notes the range
/// that changed; `textDidChange`, which the text view sends at the end of the same edit, restyles just that range
/// in its own editing transaction, so TextKit 2 relays out exactly what changed, before the next display.
///
/// Opening: the text shows at once with the base attributes. Up to `syncParseLimit` the parse and the styling run
/// before the window appears; past it the parse runs off the main thread, then the visible part is styled first and
/// the rest in chunks between events.
public final class MarkdownEditor: NSObject, NSTextViewDelegate, NSTextStorageDelegate, NSTextLayoutManagerDelegate {
    public let scrollView: NSScrollView
    public let textView: MarkdownTextView
    let contentStorage: NSTextContentStorage

    /// The parse of the text, nil while the first parse of a large file runs.
    public private(set) var tree: DocumentTree?
    public private(set) var mode: EditorMode
    public private(set) var textSize: CGFloat
    public private(set) var face: BodyFace
    var theme: EditorTheme
    /// Live's fonts and paragraph styles; nil in Source.
    var liveTheme: LiveTheme? {
        didSet { liveTheme?.tableWidths = tableWidths }
    }
    /// Live table column widths set by dragging, by table header (fractions; see `LiveTheme.tableWidths`).
    /// View-only: the document keeps them in the app's defaults, never in the file.
    public var tableWidths: [String: [CGFloat]] = [:] {
        didSet { liveTheme?.tableWidths = tableWidths }
    }
    /// Called after a drag or reset changes `tableWidths`.
    public var onTableWidthsChange: (([String: [CGFloat]]) -> Void)?
    /// The table cell being edited in place, if any.
    var cellSession: TableCellSession? { didSet { if (cellSession == nil) != (oldValue == nil) { onCellEditChange?() } } }
    /// The handles beside the cell being edited: its column's, then its row's.
    var tableHandles: [TableHandle] = []
    /// The table cells selected together, if any.
    var cellBlock: CellBlock?
    var isSelectingCells = false
    /// Set while the caret is put beside a table on purpose, so it doesn't open a cell.
    var keepCaretOutOfCells = false
    var isPlacingField = false
    /// Set while the open cell writes to the text: any other change closes it.
    var isWritingCell = false
    /// What the next character typed belongs to, when the text alone doesn't say (a style turned on with ⌘B).
    var typingState: TypingState?

    /// The document's undo manager, for the text view.
    public var undoManagerProvider: (() -> UndoManager?)?
    /// The headings, after a parse or an edit (coalesced to once per turn of the run loop).
    public var onOutlineChange: (([OutlineItem]) -> Void)?
    /// The caret's location after the selection changes.
    public var onSelectionChange: ((Int) -> Void)?
    /// A table cell was opened for editing, or closed.
    public var onCellEditChange: (() -> Void)?
    public var isEditingCell: Bool { cellSession != nil }

    /// Files up to this many UTF-16 units are parsed and styled before the window shows (10,000 lines: ~40 ms).
    public static let syncParseLimit = 600_000
    /// Restyles larger than this go visible part first, then in chunks of this size.
    static let chunkLength = 96_000

    /// When the whole text was last fully styled; nil while styling is under way.
    public private(set) var stylingCompletedAt: ContinuousClock.Instant?
    public var isStylingComplete: Bool { stylingCompletedAt != nil }

    var storage: NSTextStorage { contentStorage.textStorage! }
    private var pendingRestyle: NSRange?
    private var editGeneration = 0
    private var parseTask: Task<Void, Never>?
    /// The chunked restyle under way: its id and where the next chunk starts.
    private var styleJob = 0
    private var styleCursor: Int?
    private var outlineScheduled = false

    public init(mode: EditorMode = .source, fontSize: CGFloat = NSFont.preferredFont(forTextStyle: .body).pointSize, face: BodyFace = .newYork) {
        self.mode = mode
        textSize = fontSize
        self.face = face
        theme = EditorTheme(mode: mode, size: fontSize, face: face)
        liveTheme = mode == .live ? LiveTheme(theme) : nil
        contentStorage = NSTextContentStorage()
        let textLayoutManager = HuggingLayoutManager()
        contentStorage.addTextLayoutManager(textLayoutManager)
        let container = TextKit2Container(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        // The column width is set by `centreColumn`, not derived from the view's width minus the insets: with an
        // odd number of spare points that would alternate between two widths while resizing and flip line wraps.
        container.widthTracksTextView = false
        textLayoutManager.textContainer = container

        textView = MarkdownTextView(frame: .zero, textContainer: container)
        scrollView = NSScrollView()
        assert(textView.textLayoutManager != nil, "The editor fell back to TextKit 1")
        super.init()

        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainerInset = NSSize(width: 24, height: 20)

        textView.isRichText = false
        textView.importsGraphics = false
        textView.usesFontPanel = false
        textView.usesRuler = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        // Markdown is source: typing must land in the file as typed.
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.backgroundColor = .textBackgroundColor
        textView.insertionPointColor = EditorTheme.accent
        textView.typingAttributes = theme.base

        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor
        scrollView.findBarPosition = .aboveContent

        storage.delegate = self
        textView.delegate = self
        textView.editor = self
        textLayoutManager.delegate = self
        textView.onWidthChange = { [weak self] width in self?.centreColumn(width: width) }
    }

    /// True while the view is on TextKit 2. Checked by the self-test.
    public var isTextKit2: Bool { textView.textLayoutManager != nil }

    public var string: String { textView.string }

    // MARK: Loading

    /// Sets the text of a fresh editor, with no undo step, and starts the parse.
    public func load(_ text: String, newline: String) {
        textView.newline = newline
        textView.breakUndoCoalescing()
        discardCellEdit()
        parseTask?.cancel()
        tree = nil
        pendingRestyle = nil
        storage.beginEditing()
        storage.setAttributedString(NSAttributedString(string: text, attributes: theme.base))
        storage.endEditing()
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        typingState = nil
        stylingCompletedAt = nil
        if storage.length <= Self.syncParseLimit {
            tree = DocumentTree(parsing: text)
            styleAll()
            // Now, not on the next turn: the window decides whether to show the sidebar before it appears.
            flushOutline()
        } else {
            parseInBackground()
        }
    }

    private func parseInBackground() {
        let generation = editGeneration
        let text = storage.string
        parseTask = Task.detached(priority: .userInitiated) { [weak self] in
            let parsed = DocumentTree(parsing: text)
            await self?.parseFinished(parsed, generation: generation)
        }
    }

    private func parseFinished(_ parsed: DocumentTree, generation: Int) {
        guard !Task.isCancelled else { return }
        // Typed into while parsing: parse again from the current text.
        guard generation == editGeneration else { return parseInBackground() }
        tree = parsed
        styleAll()
        scheduleOutlineUpdate()
    }

    /// Replaces the text with `newText` after a change on disk, touching only the part that differs, so the
    /// scroll position and the selection stay where they were wherever the change didn't reach them.
    /// No undo step: the caller clears undo, as NSDocument's revert does.
    @discardableResult
    public func replaceText(with newText: String, newline: String) -> NSRange? {
        textView.newline = newline
        let old = Array(textView.string.utf16), new = Array(newText.utf16)
        var prefix = 0
        let limit = min(old.count, new.count)
        while prefix < limit, old[prefix] == new[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < limit - prefix, old[old.count - 1 - suffix] == new[new.count - 1 - suffix] { suffix += 1 }
        guard prefix != old.count || prefix != new.count else { return nil }

        let replaced = NSRange(location: prefix, length: old.count - prefix - suffix)
        let inserted = NSRange(location: prefix, length: new.count - prefix - suffix)
        let delta = inserted.length - replaced.length
        let selections = textView.selectedRanges.map(\.rangeValue)
        let origin = scrollView.contentView.bounds.origin

        let replacement = (newText as NSString).substring(with: inserted)
        // The caller clears undo; a typing run still open in the text view would keep adding to the cleared step,
        // so the next keystroke would register no undo and no change.
        textView.breakUndoCoalescing()
        // The cell being edited closes for the change, and opens again where its row went.
        let cell = cellSession.map { (row: lineRange(NSRange(location: $0.row, length: 0)), column: $0.column, caret: $0.field.selectedRange().location) }
        discardCellEdit()
        storage.beginEditing()
        storage.replaceCharacters(in: replaced, with: NSAttributedString(string: replacement, attributes: theme.base))
        storage.endEditing()
        flushRestyle()

        // Ends before the change stay; ends after it move by the change's length; ends inside it go to its end.
        func moved(_ location: Int) -> Int {
            if location <= replaced.location { return location }
            if location >= NSMaxRange(replaced) { return location + delta }
            return NSMaxRange(inserted)
        }
        let restored = selections.map { r -> NSValue in
            let start = moved(r.location), end = moved(NSMaxRange(r))
            return NSValue(range: NSRange(location: min(start, new.count), length: max(0, min(end, new.count) - min(start, new.count))))
        }
        if let cell {
            let row = cell.row.location >= NSMaxRange(replaced) ? cell.row.location + delta
                : NSMaxRange(cell.row) <= replaced.location ? cell.row.location : nil
            keepCaretOutOfCells = true
            textView.setSelectedRange(NSRange(location: min(row ?? moved(cell.row.location), storage.length), length: 0))
            keepCaretOutOfCells = false
            if let row { beginCellEdit(row: row, column: cell.column, caret: cell.caret) }
        } else {
            textView.selectedRanges = restored
        }
        scrollView.contentView.scroll(to: origin)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        return inserted
    }

    /// Replaces the text with `newText` as an undo step.
    public func restoreText(_ newText: String, newline: String) {
        let old = string, oldNewline = textView.newline
        replaceText(with: newText, newline: newline)
        textView.undoManager?.registerUndo(withTarget: self) { $0.restoreText(old, newline: oldNewline) }
        textView.undoManager?.setActionName("Restore")
    }

    /// What is typed next is an undo step of its own: call it when the document is saved, so the undo steps and the
    /// saved text line up.
    public func breakUndoCoalescing() {
        textView.breakUndoCoalescing()
        cellSession?.breakUndo()
    }

    // MARK: Mode, size and face

    /// Changes how the text looks; restyles everything when anything changed. Never touches the characters.
    public func configure(mode: EditorMode? = nil, fontSize: CGFloat? = nil, face: BodyFace? = nil) {
        let newMode = mode ?? self.mode, newSize = fontSize ?? textSize, newFace = face ?? self.face
        guard newMode != self.mode || newSize != textSize || (newFace != self.face && newMode == .live) else {
            self.face = newFace
            return
        }
        self.mode = newMode
        textSize = newSize
        self.face = newFace
        theme = EditorTheme(mode: newMode, size: newSize, face: newFace)
        liveTheme = newMode == .live ? LiveTheme(theme) : nil
        typingState = nil
        textView.typingAttributes = theme.base
        centreColumn(width: textView.frame.width)
        if tree != nil { styleAll() }
        // The same text position in the new mode (Live moves it out of a hidden marker, if it was in one).
        settleSelection()
        textView.scrollRangeToVisible(textView.selectedRange())
    }

    /// Centres a column of `theme.measure` points; the margins take up the rest of the width (DESIGN › Typography).
    private func centreColumn(width: CGFloat) {
        guard width > 0, let container = textView.textContainer else { return }
        let column = max(40, min(theme.measure, width - 48))
        let side = ((width - column) / 2).rounded(.down)
        let containerWidth = column + 2 * container.lineFragmentPadding
        if container.size.width != containerWidth {
            container.size = NSSize(width: containerWidth, height: CGFloat.greatestFiniteMagnitude)
        }
        if textView.textContainerInset.width != side {
            textView.textContainerInset = NSSize(width: side, height: 20)
        }
    }

    // MARK: Styling

    /// Styles the whole text: at once when it is short, otherwise the visible part now and the rest in chunks.
    private func styleAll() {
        if let cellSession { endCellEdit(cellSession, caretAfterTable: false) }
        let length = storage.length
        styleJob += 1
        if length <= Self.chunkLength * 2 {
            styleCursor = nil
            apply(NSRange(location: 0, length: length))
            stylingCompletedAt = .now
            return
        }
        stylingCompletedAt = nil
        if let visible = visibleRange() { apply(visible) }
        styleCursor = 0
        let job = styleJob
        DispatchQueue.main.async { [weak self] in self?.styleNextChunk(job: job) }
    }

    private func styleNextChunk(job: Int) {
        guard job == styleJob, let cursor = styleCursor else { return }
        let length = storage.length
        guard cursor < length else {
            styleCursor = nil
            stylingCompletedAt = .now
            return
        }
        let chunk = lineRange(NSRange(location: cursor, length: min(Self.chunkLength, length - cursor)))
        apply(chunk)
        styleCursor = NSMaxRange(chunk)
        DispatchQueue.main.async { [weak self] in self?.styleNextChunk(job: job) }
    }

    /// Restyles `range`, widened to whole lines. Large ranges (a full reparse) go through the chunked path.
    func restyle(_ range: NSRange) {
        if range.length > Self.chunkLength * 2 { return styleAll() }
        apply(lineRange(range))
    }

    func apply(_ range: NSRange) {
        guard let tree else { return }
        let range = NSIntersectionRange(range, NSRange(location: 0, length: storage.length))
        if theme.mode == .live, let liveTheme {
            // A table's columns depend on every row, so styling any row styles the whole table.
            let range = Self.widenedToTables(range, tree: tree, length: storage.length, lineRange: lineRange)
            let presentation = LivePresentation(tree: tree, text: storage.mutableString, range: TextSpan(range))
            storage.beginEditing()
            LiveStyler.apply(presentation, to: storage, range: range, theme: liveTheme)
            storage.endEditing()
            return
        }
        let runs = tree.styleRuns(in: TextSpan(range))
        storage.beginEditing()
        Styler.apply(runs, to: storage, range: range, theme: theme)
        storage.endEditing()
    }

    /// Restyles what the last edits changed. The text view calls this at the end of each edit (`textDidChange`);
    /// call it after changing the storage directly.
    public func flushRestyle() {
        guard let dirty = pendingRestyle, !textView.hasMarkedText() else { return }
        pendingRestyle = nil
        restyle(dirty)
    }

    static func widenedToTables(_ range: NSRange, tree: DocumentTree, length: Int, lineRange: (NSRange) -> NSRange) -> NSRange {
        var lower = range.location, upper = NSMaxRange(range)
        func visit(_ nodes: [MarkdownNode]) {
            for node in nodes {
                if case .table = node.kind {
                    lower = min(lower, node.range.location)
                    upper = max(upper, min(length, node.range.end))
                } else if node.kind.isBlock {
                    visit(node.children)
                }
            }
        }
        visit(tree.nodes(touching: TextSpan(range)))
        guard lower != range.location || upper != NSMaxRange(range) else { return range }
        return lineRange(NSRange(location: lower, length: upper - lower))
    }

    func lineRange(_ range: NSRange) -> NSRange {
        let text = storage.mutableString
        let clamped = NSIntersectionRange(range, NSRange(location: 0, length: text.length))
        return text.lineRange(for: clamped)
    }

    /// The characters in the viewport, padded by a screen above and below.
    private func visibleRange() -> NSRange? {
        guard let textLayoutManager = textView.textLayoutManager else { return nil }
        if let viewport = textLayoutManager.textViewportLayoutController.viewportRange {
            let start = contentStorage.offset(from: contentStorage.documentRange.location, to: viewport.location)
            let end = contentStorage.offset(from: contentStorage.documentRange.location, to: viewport.endLocation)
            let pad = max(4_000, end - start)
            return lineRange(NSRange(location: max(0, start - pad), length: end - start + 2 * pad))
        }
        // Not laid out yet: the top of the file, which is where a new window opens.
        return lineRange(NSRange(location: 0, length: min(storage.length, 24_000)))
    }

    // MARK: NSTextStorageDelegate

    public func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                            range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        editGeneration += 1
        if let cellSession, !isWritingCell, !cellSession.stale {
            // Its place in the text may have moved. Out of the edit, so nothing lays out in the middle of it.
            cellSession.stale = true
            DispatchQueue.main.async { [weak self] in
                if let self, let session = self.cellSession, session.stale { self.endCellEdit(session, caretAfterTable: false) }
            }
        }
        if let cursor = styleCursor, editedRange.location < cursor {
            styleCursor = max(editedRange.location, cursor + delta)
        }
        // The first parse of a large file is still running; it starts again when it finds the text changed.
        guard tree != nil else { return }
        let result = tree!.reparse(textStorage.mutableString, editedRange: TextSpan(editedRange), changeInLength: delta)
        var dirty = result.changedRange.nsRange
        if let pending = pendingRestyle {
            // Move the earlier range to the new text's coordinates, then join the two.
            let end = NSMaxRange(pending) > editedRange.location ? NSMaxRange(pending) + delta : NSMaxRange(pending)
            let moved = NSRange(location: min(pending.location, editedRange.location), length: max(0, end - min(pending.location, editedRange.location)))
            dirty = NSUnionRange(dirty, NSIntersectionRange(moved, NSRange(location: 0, length: textStorage.length)))
        }
        pendingRestyle = dirty
        scheduleOutlineUpdate()
    }

    // MARK: NSTextViewDelegate

    public func undoManager(for view: NSTextView) -> UndoManager? { undoManagerProvider?() }

    public func textDidChange(_ notification: Notification) {
        flushRestyle()
    }

    public func textViewDidChangeSelection(_ notification: Notification) {
        let selection = textView.selectedRange()
        if selection.length > 0 || typingState?.caret != selection.location { typingState = nil }
        if !isSelectingCells { cellBlock = nil }
        openCellAtCaret()
        updateTableSelection()
        onSelectionChange?(textView.selectedRange().location)
    }

    public func textView(_ textView: NSTextView, willChangeSelectionFromCharacterRanges oldSelectedCharRanges: [NSValue],
                         toCharacterRanges newSelectedCharRanges: [NSValue]) -> [NSValue] {
        snapSelection(from: oldSelectedCharRanges, to: newSelectedCharRanges)
    }

    // MARK: NSTextLayoutManagerDelegate

    /// Live paragraphs that draw a bullet, checkbox, quote bar, code background or rule get a `LiveLayoutFragment`.
    nonisolated public func textLayoutManager(_ textLayoutManager: NSTextLayoutManager, textLayoutFragmentFor location: NSTextLocation,
                                              in textElement: NSTextElement) -> NSTextLayoutFragment {
        if let paragraph = textElement as? NSTextParagraph, paragraph.attributedString.length > 0,
           let decoration = paragraph.attributedString.attribute(.milkweedDecoration, at: 0, effectiveRange: nil) as? LiveDecoration {
            return LiveLayoutFragment(textElement: textElement, range: textElement.elementRange, decoration: decoration.value)
        }
        if let paragraph = textElement as? NSTextParagraph, paragraph.attributedString.length > 0 {
            let string = paragraph.attributedString
            var hasCode = false
            string.enumerateAttribute(.milkweedInlineCode, in: NSRange(location: 0, length: string.length)) { value, _, stop in
                if value != nil { hasCode = true; stop.pointee = true }
            }
            if hasCode {
                return LiveLayoutFragment(textElement: textElement, range: textElement.elementRange, decoration: LiveDecoration.Value())
            }
        }
        return NSTextLayoutFragment(textElement: textElement, range: textElement.elementRange)
    }

    // MARK: Outline

    private func scheduleOutlineUpdate() {
        guard !outlineScheduled else { return }
        outlineScheduled = true
        DispatchQueue.main.async { [weak self] in self?.flushOutline() }
    }

    /// Sends the current headings to `onOutlineChange` now.
    public func flushOutline() {
        outlineScheduled = false
        guard let tree else { return }
        onOutlineChange?(tree.outline)
    }

    /// Puts the caret at `location` and scrolls its line to the top of the view.
    public func reveal(_ location: Int) {
        let location = min(max(0, location), storage.length)
        textView.setSelectedRange(NSRange(location: location, length: 0))
        guard let textLayoutManager = textView.textLayoutManager,
              let target = contentStorage.location(contentStorage.documentRange.location, offsetBy: location) else { return }
        // Twice: the first pass lays out the heading where TextKit 2 estimates it; the second corrects for the
        // heights that layout replaced estimates with.
        for _ in 0..<2 {
            var top: CGFloat?
            textLayoutManager.enumerateTextLayoutFragments(from: target, options: [.ensuresLayout]) { fragment in
                top = fragment.layoutFragmentFrame.minY
                return false
            }
            guard let top else { return }
            let clip = scrollView.contentView
            let y = top + textView.textContainerOrigin.y - 8 - clip.contentInsets.top
            let bounds = clip.constrainBoundsRect(NSRect(origin: NSPoint(x: clip.bounds.minX, y: y), size: clip.bounds.size))
            clip.scroll(to: bounds.origin)
            scrollView.reflectScrolledClipView(clip)
            textLayoutManager.textViewportLayoutController.layoutViewport()
        }
    }
}
