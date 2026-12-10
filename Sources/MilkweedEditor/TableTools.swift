import AppKit
import MilkweedCore

// The table tool: Insert Table, the row and column commands (`TableCommand`), and the two handles beside the cell
// being edited whose menus hold them.

extension MarkdownEditor {
    /// The table cell being edited, if any.
    public var tablePosition: TablePosition? {
        guard let cellSession, let tree else { return nil }
        return MarkdownFormatting.tablePosition(at: cellSession.range.location, in: storage.mutableString, tree: tree)
    }

    /// Puts an empty table of three columns and three rows after the caret's block, and opens its first cell.
    public func insertTable() {
        guard let tree else { return }
        let location = cellSession?.range.location ?? textView.selectedRange().location
        if let cellSession { endCellEdit(cellSession, caretAfterTable: false) }
        perform(MarkdownFormatting.insertTable(at: location, in: storage.mutableString, tree: tree, newline: textView.newline),
                actionName: "Insert Table")
    }

    /// Adds, moves or deletes the row or column of the cell being edited, then edits the cell it leaves there.
    public func editTable(_ command: TableCommand) {
        guard let position = tablePosition else { return NSSound.beep() }
        editTable(command, at: position)
    }

    func editTable(_ command: TableCommand, at position: TablePosition) {
        guard let tree, let edit = MarkdownFormatting.editTable(command, at: position, in: storage.mutableString, tree: tree,
                                                                newline: textView.newline) else { return NSSound.beep() }
        if let cellSession { endCellEdit(cellSession, caretAfterTable: false) }
        perform(edit, actionName: command.name)
    }

    private func perform(_ edit: TableEdit, actionName: String) {
        keepCaretOutOfCells = true
        perform(edit.change, actionName: actionName)
        keepCaretOutOfCells = false
        textView.window?.makeFirstResponder(textView)
        guard isLive, let row = edit.row, let column = edit.column else { return }
        textView.scrollRangeToVisible(NSRange(location: edit.tableStart, length: 0))
        let rows = gridRows(ofTableAt: edit.tableStart)
        guard row < rows.count else { return }
        beginCellEdit(row: rows[row].location, column: column)
    }

    // MARK: Moving

    /// Moves the row or column of the cell being edited to `index`.
    public func moveTable(_ axis: TableHandle.Axis, to index: Int) {
        guard let position = tablePosition, let tree,
              let edit = MarkdownFormatting.moveInTable(row: axis == .row ? index : nil, column: axis == .column ? index : nil, from: position,
                                                        in: storage.mutableString, tree: tree, newline: textView.newline) else { return }
        if let cellSession { endCellEdit(cellSession, caretAfterTable: false) }
        perform(edit, actionName: axis == .row ? "Move Row" : "Move Column")
    }

    /// Where a row or column dragged to `point` would go: its new index, and the line to draw there.
    func dropTarget(_ axis: TableHandle.Axis, at point: NSPoint, from session: TableCellSession) -> (index: Int, line: CGRect)? {
        guard let table = tableRange(containing: session.row) else { return nil }
        let rows = laidOutRows(table)
        guard let columns = rows.first?.fragment.decoration.tableStarts.count, columns > 0,
              let first = rows.first.flatMap({ cellBox(0...(columns - 1), in: $0) }),
              let last = rows.last.flatMap({ cellBox(0...(columns - 1), in: $0) }) else { return nil }
        let whole = first.union(last)
        let boxes: [CGRect]
        let current: Int
        // The index of the first row that is laid out (a long table's top can be off the screen).
        var skipped = 0
        if axis == .column {
            boxes = (0..<columns).compactMap { cellBox($0...$0, in: rows[0]) }
            current = session.column
        } else {
            boxes = rows.compactMap { cellBox(0...(columns - 1), in: $0) }
            let all = gridRows(ofTableAt: table.location).map(\.location)
            skipped = all.firstIndex(of: rows[0].location) ?? 0
            current = all.firstIndex(of: session.row) ?? 0
        }
        let slot = boxes.filter { axis == .column ? $0.midX < point.x : $0.midY < point.y }.count
        let edge: CGFloat
        if axis == .column { edge = slot < boxes.count ? boxes[slot].minX : whole.maxX - 1 } else { edge = slot < boxes.count ? boxes[slot].minY : whole.maxY - 1 }
        let line = axis == .column ? CGRect(x: edge - 1, y: whole.minY, width: 3, height: whole.height)
            : CGRect(x: whole.minX, y: edge - 1, width: whole.width, height: 3)
        let index = skipped + slot
        return (index > current ? index - 1 : index, line)
    }

    /// Drags a handle: a line shows where the row or column would go, and the release moves it there. False when the
    /// mouse came up without moving.
    func dragTableHandle(_ axis: TableHandle.Axis, with event: NSEvent) -> Bool {
        guard let session = cellSession, let window = textView.window else { return false }
        let start = event.locationInWindow
        var moving = false
        let line = NSView()
        line.wantsLayer = true
        line.layer?.backgroundColor = EditorTheme.accent.cgColor
        line.layer?.cornerRadius = 1.5
        defer {
            line.removeFromSuperview()
            updateTableSelection()
        }
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let p = next.locationInWindow
            if !moving, hypot(p.x - start.x, p.y - start.y) < 4 {
                if next.type == .leftMouseUp { return false }
                continue
            }
            if !moving {
                moving = true
                showTableLine(axis, of: session)
                textView.addSubview(line)
            }
            textView.autoscroll(with: next)
            let target = dropTarget(axis, at: textView.convert(p, from: nil), from: session)
            if let target { line.frame = target.line }
            NSCursor.closedHand.set()
            if next.type == .leftMouseUp {
                NSCursor.arrow.set()
                if let target { moveTable(axis, to: target.index) }
                return true
            }
        }
        return false
    }

    // MARK: Menus

    static let rowCommands: [[TableCommand]] = [[.addRowAbove, .addRowBelow], [.moveRowUp, .moveRowDown], [.deleteRow]]
    static let columnCommands: [[TableCommand]] = [[.addColumnBefore, .addColumnAfter],
                                                   [.moveColumnLeft, .moveColumnRight], [.deleteColumn]]

    /// A menu of `groups`, for the cell being edited.
    func tableMenu(_ groups: [[TableCommand]]) -> NSMenu {
        let menu = NSMenu(title: "Table")
        menu.autoenablesItems = false
        let position = tablePosition
        for (index, group) in groups.enumerated() {
            if index > 0 { menu.addItem(.separator()) }
            for command in group {
                let item = menu.addItem(withTitle: command.name, action: #selector(MarkdownTextView.milkweedTableCommand(_:)), keyEquivalent: "")
                item.target = textView
                item.tag = command.rawValue
                item.isEnabled = position?.allows(command) ?? false
            }
        }
        return menu
    }

    // MARK: Handles

    /// Puts the handles by the cell being edited: one above its column, one left of its row.
    func placeTableHandles() {
        guard let session = cellSession, let row = gridRow(at: session.row, forcingLayout: false),
              let cell = cellFrame(column: session.column, in: row) else { return hideTableHandles() }
        if tableHandles.isEmpty {
            tableHandles = [TableHandle(axis: .column, editor: self), TableHandle(axis: .row, editor: self)]
            for handle in tableHandles { textView.addSubview(handle) }
        }
        let size = TableHandle.size
        let box = cellBox(session.column...session.column, in: row) ?? cell
        let left = cellBox(0...0, in: row)?.minX ?? cell.minX
        let rowHandle = CGRect(x: left - size.height - 1, y: (box.midY - size.width / 2).rounded(), width: size.height, height: size.width)
        tableHandles[1].place(at: rowHandle)
        if let table = tableRange(containing: session.row), let header = gridRow(at: table.location, forcingLayout: false),
           let top = cellBox(session.column...session.column, in: header) {
            tableHandles[0].place(at: CGRect(x: (top.midX - size.width / 2).rounded(), y: top.minY - size.height - 1, width: size.width, height: size.height))
        } else {
            tableHandles[0].isHidden = true
        }
    }

    func hideTableHandles() {
        for handle in tableHandles { handle.isHidden = true }
    }

    /// The handles' frames, column then row, when they show (self-test).
    public var tableHandleFrames: [NSRect] { tableHandles.filter { !$0.isHidden }.map(\.frame) }
}

extension MarkdownTextView {
    @objc func milkweedTableCommand(_ sender: NSMenuItem) {
        guard let command = TableCommand(rawValue: sender.tag) else { return }
        editor?.editTable(command)
    }

    @objc func milkweedInsertTable(_ sender: Any?) { editor?.insertTable() }
}

/// The pill beside a table's row or column: a click opens its menu, a drag moves the row or column.
public final class TableHandle: NSView {
    public enum Axis { case row, column }

    /// A column handle's size; a row handle is the same on its side.
    static let size = CGSize(width: 30, height: 16)
    private let axis: Axis
    private weak var editor: MarkdownEditor?
    private var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }

    init(axis: Axis, editor: MarkdownEditor) {
        self.axis = axis
        self.editor = editor
        super.init(frame: .zero)
        toolTip = axis == .row ? "Row" : "Column"
        setAccessibilityElement(true)
        setAccessibilityRole(.menuButton)
        setAccessibilityLabel(axis == .row ? "Row options" : "Column options")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func place(at frame: CGRect) {
        if self.frame != frame { self.frame = frame }
        isHidden = false
    }

    override public var isFlipped: Bool { true }

    override public func draw(_ dirtyRect: NSRect) {
        let pill = axis == .column ? bounds.insetBy(dx: 2, dy: 3) : bounds.insetBy(dx: 3, dy: 2)
        let radius = min(pill.width, pill.height) / 2
        (hovered ? EditorTheme.accent : NSColor.quaternaryLabelColor).setFill()
        NSBezierPath(roundedRect: pill, xRadius: radius, yRadius: radius).fill()
        (hovered ? NSColor.textBackgroundColor : NSColor.secondaryLabelColor).setFill()
        for i in -1...1 {
            let step = CGFloat(i) * 5
            let centre = axis == .column ? CGPoint(x: pill.midX + step, y: pill.midY) : CGPoint(x: pill.midX, y: pill.midY + step)
            NSBezierPath(ovalIn: CGRect(x: centre.x - 1.25, y: centre.y - 1.25, width: 2.5, height: 2.5)).fill()
        }
    }

    override public func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override public func mouseEntered(with event: NSEvent) { hovered = true }
    override public func mouseExited(with event: NSEvent) { hovered = false }
    override public func cursorUpdate(with event: NSEvent) { NSCursor.arrow.set() }
    override public func mouseDown(with event: NSEvent) {
        if editor?.dragTableHandle(axis, with: event) == false { showMenu() }
    }
    override public func menu(for event: NSEvent) -> NSMenu? { tableMenu }

    override public func accessibilityPerformPress() -> Bool {
        showMenu()
        return true
    }

    private var tableMenu: NSMenu? { editor?.tableMenu(axis == .row ? MarkdownEditor.rowCommands : MarkdownEditor.columnCommands) }

    private func showMenu() {
        let below = axis == .column ? CGPoint(x: bounds.minX, y: bounds.maxY + 4) : CGPoint(x: bounds.maxX + 4, y: bounds.minY)
        if let editor, let session = editor.cellSession { editor.showTableLine(axis, of: session) }
        tableMenu?.popUp(positioning: nil, at: below, in: self)
        hovered = false
        editor?.updateTableSelection()
    }
}
