import AppKit
import MilkweedCore

/// Editing table cells in place: a field over the cell writes each change into the document while the rest of
/// the table stays a grid.
extension MarkdownEditor {
    /// A grid table row: where its line starts, and its fragment.
    struct GridRow {
        var location: Int
        var fragment: LiveLayoutFragment
        var cells: TableCells { fragment.decoration.tableCells! }
    }

    /// The grid row whose line holds `location`, if any.
    /// `forcingLayout` false: only a fragment that is laid out already (safe while TextKit is laying out).
    func gridRow(at location: Int, forcingLayout: Bool = true) -> GridRow? {
        guard isLive, let textLayout = textView.textLayoutManager, location <= storage.length else { return nil }
        let line = lineRange(NSRange(location: location, length: 0))
        guard let target = contentStorage.location(contentStorage.documentRange.location, offsetBy: line.location) else { return nil }
        var row: GridRow?
        textLayout.enumerateTextLayoutFragments(from: target, options: forcingLayout ? [.ensuresLayout] : []) { fragment in
            if let live = fragment as? LiveLayoutFragment, live.decoration.tableCells != nil, live.state == .layoutAvailable,
               contentStorage.offset(from: contentStorage.documentRange.location, to: live.rangeInElement.location) == line.location {
                row = GridRow(location: line.location, fragment: live)
            }
            return false
        }
        return row
    }

    /// Every grid row of the table holding `location`, in order.
    func gridRows(ofTableAt location: Int) -> [GridRow] {
        guard let table = tableRange(containing: location) else { return [] }
        var rows: [GridRow] = []
        var line = table.location
        while line < NSMaxRange(table) {
            if let row = gridRow(at: line) { rows.append(row) }
            let next = NSMaxRange(lineRange(NSRange(location: line, length: 0)))
            guard next > line else { break }
            line = next
        }
        return rows
    }

    /// Opens a field over a cell of the grid row at `row`. `caret` is an offset in the cell's text (nil: the end).
    @discardableResult
    func beginCellEdit(row location: Int, column: Int, caret: Int? = nil) -> Bool {
        if let cellSession { endCellEdit(cellSession, caretAfterTable: false) }
        guard let row = gridRow(at: location), column >= 0, column < row.cells.starts.count else { return false }
        var range = NSRange(location: location + row.cells.starts[column], length: row.cells.ends[column] - row.cells.starts[column])
        // An empty cell's text goes before the space that precedes its pipe.
        if range.length == 0, range.location > location + 1, range.location < storage.length,
           (range.location - 2..<range.location).allSatisfy({ storage.mutableString.character(at: $0) == 32 }) { range.location -= 1 }
        guard range.length >= 0, NSMaxRange(range) <= storage.length else { return false }
        textView.breakUndoCoalescing()
        let session = TableCellSession(editor: self, row: location, column: column, header: row.fragment.decoration.tableHeader, range: range)
        cellSession = session
        cellBlock = nil
        textView.editingCell = (location, column)
        // Over the cell from the first frame: in place before it is added, and again once the row is sized for it.
        position(session, in: row)
        textView.addSubview(session.field)
        placeCellField(session)
        textView.window?.makeFirstResponder(session.field)
        let length = (session.field.string as NSString).length
        session.field.setSelectedRange(NSRange(location: min(length, caret ?? length), length: 0))
        return true
    }

    /// Writes the field's text over the cell's text in the document . The session registers the undo.
    func writeCell(_ session: TableCellSession, text: String) {
        guard !session.stale, NSMaxRange(session.range) <= storage.length else { return }
        isWritingCell = true
        defer { isWritingCell = false }
        storage.beginEditing()
        storage.replaceCharacters(in: session.range, with: NSAttributedString(string: text, attributes: theme.base))
        storage.endEditing()
    }

    /// Sizes the row for the field and puts the field over its cell.
    func placeCellField(_ session: TableCellSession) {
        guard let liveTheme, let row = gridRow(at: session.row) else { return }
        let d = row.fragment.decoration
        guard session.column < d.tableColumnWidths.count, session.column < d.tableStarts.count else { return }
        let width = d.tableColumnWidths[session.column]
        let height = session.height(for: width)
        let needed = liveTheme.editingRow?.location != session.row || liveTheme.editingRow?.height != height
        liveTheme.editingRow = (session.row, height)
        flushRestyle()
        if needed { redrawTable(at: session.row, restyle: true) }
        // Lay the viewport out now, so the rows and the field change in the same frame.
        textView.layoutSubtreeIfNeeded()
        if let fresh = gridRow(at: session.row) { position(session, in: fresh) }
    }

    /// Puts the field over its cell in `row`.
    private func position(_ session: TableCellSession, in row: GridRow) {
        guard let frame = cellFrame(column: session.column, in: row) else { return }
        let sized = CGRect(origin: frame.origin, size: CGSize(width: frame.width, height: session.height(for: frame.width)))
        if session.field.frame != sized { session.field.frame = sized }
        placeTableHandles()
        updateTableSelection()
    }

    /// A cell's place in the text view's coordinates: its column's text edge and width, from the row's top.
    func cellFrame(column: Int, in row: GridRow) -> CGRect? {
        let d = row.fragment.decoration
        guard column < d.tableColumnWidths.count, column < d.tableStarts.count else { return nil }
        let padding = textView.textLayoutManager?.textContainer?.lineFragmentPadding ?? 0
        let origin = textView.textContainerOrigin
        let frame = row.fragment.layoutFragmentFrame
        let top = frame.minY + (row.fragment.textLineFragments.first?.typographicBounds.minY ?? 0)
        return CGRect(x: origin.x + padding + d.textStart + d.tableStarts[column], y: (origin.y + top).rounded(),
                      width: d.tableColumnWidths[column], height: frame.height)
    }

    /// Keeps the field over its cell when the layout moves (text above restyled, the window resized).
    func repositionCellField() {
        guard let session = cellSession, !isPlacingField else { return }
        isPlacingField = true
        defer { isPlacingField = false }
        if let fresh = gridRow(at: session.row, forcingLayout: false) { position(session, in: fresh) }
    }

    /// Ends the edit: removes the field and redraws the cell. What was typed is already in the document.
    func endCellEdit(_ session: TableCellSession, caretAfterTable: Bool, caret: Int? = nil) {
        guard !session.finished else { return }
        session.finished = true
        let hadFocus = textView.window?.firstResponder === session.field
        session.field.removeFromSuperview()
        hideTableHandles()
        if cellSession === session { cellSession = nil }
        updateTableSelection()
        textView.editingCell = nil
        liveTheme?.editingRow = nil
        redrawTable(at: session.row, restyle: true)

        if caretAfterTable, let table = tableRange(containing: session.row) {
            placeCaretBeside(table, after: true)
        } else if let caret {
            keepCaretOutOfCells = true
            textView.setSelectedRange(NSRange(location: caret, length: 0))
            keepCaretOutOfCells = false
        }
        if caretAfterTable || hadFocus && caret != nil { textView.window?.makeFirstResponder(textView) }
    }

    /// Closes the cell being edited and drops the selected cells, for text about to be replaced whole.
    func discardCellEdit() {
        cellBlock = nil
        guard let session = cellSession else { return }
        session.finished = true
        cellSession = nil
        let hadFocus = textView.window?.firstResponder === session.field
        session.field.removeFromSuperview()
        hideTableHandles()
        textView.editingCell = nil
        liveTheme?.editingRow = nil
        if hadFocus { textView.window?.makeFirstResponder(textView) }
    }

    /// Puts an edit made in a cell on the document's undo.
    func registerUndo(_ step: CellUndoStep) {
        textView.undoManager?.registerUndo(withTarget: self) { $0.undo(step) }
        textView.undoManager?.setActionName("Typing")
    }

    /// Undo and redo for an edit made in a cell: swaps the cell's text back, in the open cell when it's that one, and
    /// registers the reverse.
    private func undo(_ step: CellUndoStep) {
        guard NSMaxRange(step.range) <= storage.length else { return }
        let length = (step.text as NSString).length
        registerUndo(CellUndoStep(range: NSRange(location: step.range.location, length: length),
                                  text: storage.mutableString.substring(with: step.range), deletes: false))
        if let cellSession, !cellSession.stale, cellSession.range == step.range { return cellSession.restore(step.text) }
        if let cellSession { endCellEdit(cellSession, caretAfterTable: false) }
        storage.beginEditing()
        storage.replaceCharacters(in: step.range, with: NSAttributedString(string: step.text, attributes: theme.base))
        storage.endEditing()
        flushRestyle()
        // In Formatted this opens the cell.
        textView.window?.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: step.range.location + length, length: 0))
    }

    /// Puts the caret on the line after the table (or before it), not in a cell.
    func placeCaretBeside(_ table: NSRange, after: Bool) {
        var location: Int
        if after {
            location = NSMaxRange(table)
            if location > 0, location == storage.length, (storage.string as NSString).character(at: location - 1) != 10 {
                location = storage.length
            }
        } else {
            location = max(0, table.location - 1)
        }
        keepCaretOutOfCells = true
        textView.setSelectedRange(NSRange(location: min(location, storage.length), length: 0))
        keepCaretOutOfCells = false
    }

    /// Tab, Shift-Tab and the arrows at a cell's ends: the next or previous cell, across rows; past the table's
    /// ends, the line after or before it.
    func moveCellEdit(from session: TableCellSession, by step: Int, caretAtEnd: Bool? = nil) {
        let rows = gridRows(ofTableAt: session.row)
        var cells: [(row: Int, column: Int)] = []
        for row in rows { for j in 0..<row.cells.starts.count { cells.append((row.location, j)) } }
        let index = cells.firstIndex { $0.row == session.row && $0.column == session.column } ?? 0
        let target = index + step
        // Tab in the last cell starts a new row.
        if target == cells.count, step == 1, caretAtEnd == nil, var position = tablePosition {
            position.column = 0
            return editTable(.addRowBelow, at: position)
        }
        endCellEdit(session, caretAfterTable: false)
        guard target >= 0, target < cells.count else {
            if let table = tableRange(containing: session.row) { placeCaretBeside(table, after: step > 0) }
            textView.window?.makeFirstResponder(textView)
            return
        }
        let caret: Int? = caretAtEnd == false ? 0 : nil
        beginCellEdit(row: cells[target].row, column: cells[target].column, caret: caret)
        if caretAtEnd == nil { cellSession?.field.selectAll(nil) }
    }

    /// Up and down from a cell's first or last line: the same column in the row above or below.
    func moveCellEditVertically(from session: TableCellSession, down: Bool) {
        let rows = gridRows(ofTableAt: session.row)
        let index = rows.firstIndex { $0.location == session.row } ?? 0
        let target = index + (down ? 1 : -1)
        endCellEdit(session, caretAfterTable: false)
        guard target >= 0, target < rows.count else {
            if let table = tableRange(containing: session.row) { placeCaretBeside(table, after: down) }
            textView.window?.makeFirstResponder(textView)
            return
        }
        beginCellEdit(row: rows[target].location, column: min(session.column, rows[target].cells.starts.count - 1))
    }

    /// The caret arrived in a grid row (arrow keys, a find): open the cell it's in, or the nearest one.
    func openCellAtCaret() {
        guard isLive, cellSession == nil, !keepCaretOutOfCells else { return }
        let selection = textView.selectedRange()
        // The tree says whether the caret is in a table at all; asking the layout happens after this selection
        // change has finished (it can arrive mid-layout, and forcing layout then leaves parts of the page undrawn).
        guard selection.length == 0, tableRange(containing: selection.location) != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.cellSession == nil, !self.keepCaretOutOfCells,
                  self.textView.selectedRange() == selection, let row = self.gridRow(at: selection.location) else { return }
            let offset = selection.location - row.location
            let cells = row.cells
            var column = cells.starts.count - 1
            for j in 0..<cells.starts.count where offset <= cells.ends[j] { column = j; break }
            guard column >= 0 else { return }
            let caret = min(max(0, offset - cells.starts[column]), cells.ends[column] - cells.starts[column])
            self.beginCellEdit(row: row.location, column: column, caret: caret)
        }
    }

    /// A click on a grid table cell: opens the cell with the caret where the click was.
    func editTableCell(at point: NSPoint) -> Bool {
        // Where in the cell the click was, before opening it moves any rows.
        guard let cell = tableCell(at: point) else { return false }
        let inCell = CGPoint(x: point.x - cell.frame.minX, y: point.y - cell.frame.minY)
        guard beginCellEdit(row: cell.row, column: cell.column), let session = cellSession else { return false }
        // From the field's own layout. Not `characterIndexForInsertion(at:)`: AppKit answers that through the text
        // view under the point, the page's own, and asking it switches the page to TextKit 1.
        let caret = HiddenRuns(storage: session.field.textStorage!).restingPosition(session.characterIndex(at: inCell))
        session.field.setSelectedRange(NSRange(location: caret, length: 0))
        return true
    }
}

// MARK: Self-test hooks

extension MarkdownEditor {
    /// Opens the cell at `column` of the table row that starts at `row` (self-test).
    public func editCell(row: Int, column: Int) -> Bool { beginCellEdit(row: row, column: column) }

    /// The text of the cell being edited in place and its row and column, if any (self-test).
    public var editingCell: (text: String, row: Int, column: Int)? {
        cellSession.map { ($0.field.string, $0.row, $0.column) }
    }

    /// Where the cell's field is in the page and its caret (self-test).
    public var cellField: (frame: NSRect, caret: Int)? {
        cellSession.map { ($0.field.frame, $0.field.selectedRange().location) }
    }

    /// Types into the cell being edited, as the keyboard would (self-test).
    public func typeInCell(_ text: String) { cellSession?.field.insertText(text, replacementRange: cellSession?.field.selectedRange() ?? NSRange()) }

    /// The cell field's text as it shows, without its hidden markers (self-test).
    public var cellShownText: String? {
        guard let storage = cellSession?.field.textStorage else { return nil }
        let hidden = HiddenRuns(storage: storage)
        return storage.string.utf16.enumerated().reduce(into: "") { out, c in
            if hidden.edge(c.offset) == nil, let scalar = Unicode.Scalar(c.element) { out.unicodeScalars.append(scalar) }
        }
    }

    /// Sends a key command (Tab, Return, an arrow) to the cell being edited (self-test).
    public func cellCommand(_ selector: Selector) { cellSession?.field.doCommand(by: selector) }
}

extension MarkdownEditor {
    /// Moves the pointer onto the table column edge at `point` (self-test): the handle's frame, if one shows.
    public func simulateTableHover(at point: NSPoint) -> NSRect? {
        let edge = tableEdge(at: point)
        textView.hoveredTableEdge = edge.map { ($0.key, $0.column) }
        textView.hoveredTableLocation = edge?.location
        updateEdgeHandle()
        guard let handle = textView.edgeHandle, !handle.isHidden else { return nil }
        return handle.frame
    }

    /// The layout fragment object of the line at `location` as laid out now, without laying anything out
    /// (self-test: a new object means the line was laid out again).
    public func layoutFragmentID(at location: Int) -> ObjectIdentifier? {
        gridRow(at: location, forcingLayout: false).map { ObjectIdentifier($0.fragment) }
    }

    /// Where the laid-out viewport ends, as an offset (self-test).
    public var viewportEnd: Int? {
        guard let range = textView.textLayoutManager?.textViewportLayoutController.viewportRange else { return nil }
        return contentStorage.offset(from: contentStorage.documentRange.location, to: range.endLocation)
    }
}
