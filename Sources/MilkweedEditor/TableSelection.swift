import AppKit
import MilkweedCore

// Selecting in tables by dragging: text inside one cell, a block of cells, or from a table out into the text
// around it. The page's hidden row text has no width to highlight, so a view over the rows shows what's selected.

/// A block of cells: the two corners, as row and column indexes in the table that starts at `table`.
struct CellBlock: Equatable {
    var table: Int
    var anchor: (row: Int, column: Int)
    var head: (row: Int, column: Int)

    var rows: ClosedRange<Int> { min(anchor.row, head.row)...max(anchor.row, head.row) }
    var columns: ClosedRange<Int> { min(anchor.column, head.column)...max(anchor.column, head.column) }

    static func == (a: CellBlock, b: CellBlock) -> Bool { a.table == b.table && a.anchor == b.anchor && a.head == b.head }
}

extension MarkdownEditor {
    // MARK: Dragging

    /// The grid cell at `point` (the text view's coordinates), the nearest column in its row.
    func tableCell(at point: NSPoint) -> (row: Int, column: Int, frame: CGRect)? {
        guard isLive, let textLayout = textView.textLayoutManager else { return nil }
        let origin = textView.textContainerOrigin
        guard let fragment = textLayout.textLayoutFragment(for: CGPoint(x: point.x - origin.x, y: point.y - origin.y)) as? LiveLayoutFragment,
              fragment.layoutFragmentFrame.minY <= point.y - origin.y, fragment.layoutFragmentFrame.maxY >= point.y - origin.y,
              let cells = fragment.decoration.tableCells, !cells.starts.isEmpty else { return nil }
        let d = fragment.decoration
        let x = point.x - (origin.x + (textLayout.textContainer?.lineFragmentPadding ?? 0) + d.textStart)
        var column = 0
        for j in stride(from: 1, to: min(d.tableStarts.count, cells.starts.count), by: 1) where x >= d.tableEdge(j) { column = j }
        let row = contentStorage.offset(from: contentStorage.documentRange.location, to: fragment.rangeInElement.location)
        guard let gridRow = gridRow(at: row), let frame = cellFrame(column: column, in: gridRow) else { return nil }
        return (row, column, frame)
    }

    /// Follows the mouse from a press in the open cell until it is released.
    func trackCellDrag(from event: NSEvent) {
        guard let session = cellSession, let window = textView.window, let table = tableRange(containing: session.row) else { return }
        let start = textView.convert(event.locationInWindow, from: nil)
        let anchor = (row: session.row, column: session.column)
        let character = session.characterIndex(at: CGPoint(x: start.x - session.field.frame.minX, y: start.y - session.field.frame.minY))
        selectInCell(session, from: character, to: character)

        func drag(to location: NSPoint) {
            let point = textView.convert(location, from: nil)
            if let cell = tableCell(at: point), NSLocationInRange(cell.row, table) {
                if cell.row == anchor.row, cell.column == anchor.column {
                    if cellSession == nil { beginCellEdit(row: anchor.row, column: anchor.column) }
                    guard let session = cellSession else { return }
                    let local = CGPoint(x: point.x - session.field.frame.minX, y: point.y - session.field.frame.minY)
                    selectInCell(session, from: character, to: session.characterIndex(at: local))
                } else {
                    closeCellForSelection()
                    let rows = gridRows(ofTableAt: table.location).map(\.location)
                    guard let from = rows.firstIndex(of: anchor.row), let to = rows.firstIndex(of: cell.row) else { return }
                    selectCells(CellBlock(table: table.location, anchor: (from, anchor.column), head: (to, cell.column)))
                }
            } else {
                // Out of the table: the whole table, and the text up to the pointer.
                closeCellForSelection()
                let p = textIndex(at: point)
                let low = min(p, table.location), high = max(p, NSMaxRange(table))
                textView.isTrackingMouse = true
                textView.setSelectedRange(NSRange(location: low, length: high - low))
                textView.isTrackingMouse = false
            }
        }

        // Ticks, so the page scrolls while the pointer rests past its edge.
        NSEvent.startPeriodicEvents(afterDelay: 0.1, withPeriod: 0.05)
        defer { NSEvent.stopPeriodicEvents() }
        var last: NSEvent?
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .periodic]) {
            switch next.type {
            case .leftMouseDragged:
                last = next
                drag(to: next.locationInWindow)
            case .periodic:
                if let last, textView.autoscroll(with: last) { drag(to: last.locationInWindow) }
            default:
                return
            }
        }
    }

    private func selectInCell(_ session: TableCellSession, from a: Int, to b: Int) {
        session.field.isTrackingMouse = true
        session.field.setSelectedRange(NSRange(location: min(a, b), length: abs(b - a)))
        session.field.isTrackingMouse = false
    }

    private func closeCellForSelection() {
        if let cellSession { endCellEdit(cellSession, caretAfterTable: false) }
        if textView.window?.firstResponder !== textView { textView.window?.makeFirstResponder(textView) }
    }

    /// The character at `point`, from the layout. Not `characterIndexForInsertion(at:)` (see `editTableCell`).
    private func textIndex(at point: NSPoint) -> Int {
        guard let textLayout = textView.textLayoutManager else { return 0 }
        let origin = textView.textContainerOrigin
        let local = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        if local.y < 0 { return 0 }
        guard let fragment = textLayout.textLayoutFragment(for: local), fragment.layoutFragmentFrame.maxY >= local.y else { return storage.length }
        let frame = fragment.layoutFragmentFrame
        let inside = CGPoint(x: local.x - frame.minX, y: local.y - frame.minY)
        guard let line = fragment.textLineFragments.last(where: { $0.typographicBounds.minY <= inside.y }) ?? fragment.textLineFragments.first
        else { return storage.length }
        let inLine = CGPoint(x: inside.x - line.typographicBounds.minX, y: inside.y - line.typographicBounds.minY)
        var index = line.characterIndex(for: inLine)
        if index < NSMaxRange(line.characterRange), line.fractionOfDistanceThroughGlyph(for: inLine) > 0.5 { index += 1 }
        let base = contentStorage.offset(from: contentStorage.documentRange.location, to: fragment.rangeInElement.location)
        return min(storage.length, base + max(0, index))
    }

    /// Shift-click in the table being edited: the cells from the open one to the one clicked.
    func extendCellSelection(to point: NSPoint) -> Bool {
        guard let cell = tableCell(at: point), let table = tableRange(containing: cell.row) else { return false }
        let rows = gridRows(ofTableAt: table.location).map(\.location)
        guard let to = rows.firstIndex(of: cell.row) else { return false }
        if let cellBlock, cellBlock.table == table.location {
            selectCells(CellBlock(table: table.location, anchor: cellBlock.anchor, head: (to, cell.column)))
            return true
        }
        guard let session = cellSession, let from = rows.firstIndex(of: session.row) else { return false }
        let column = session.column
        closeCellForSelection()
        selectCells(CellBlock(table: table.location, anchor: (from, column), head: (to, cell.column)))
        return true
    }

    // MARK: A block of cells

    /// Selects a block of cells: each one's text is a range of the page's selection.
    func selectCells(_ block: CellBlock) {
        let cells = cellRanges(block)
        guard let first = cells.first?.first else { return }
        let filled = cells.joined().filter { $0.length > 0 }
        isSelectingCells = true
        keepCaretOutOfCells = true
        withoutSnapping {
            if filled.isEmpty { textView.setSelectedRange(NSRange(location: first.location, length: 0)) }
            else { textView.setSelectedRanges(filled.map { NSValue(range: $0) }, affinity: .downstream, stillSelecting: false) }
        }
        keepCaretOutOfCells = false
        isSelectingCells = false
        cellBlock = block
        updateTableSelection()
    }

    /// Each selected cell's text in the document, by row.
    private func cellRanges(_ block: CellBlock) -> [[NSRange]] {
        let rows = gridRows(ofTableAt: block.table)
        return block.rows.filter { $0 < rows.count }.map { i in
            let row = rows[i]
            return block.columns.filter { $0 < row.cells.starts.count }.map {
                NSRange(location: row.location + row.cells.starts[$0], length: max(0, row.cells.ends[$0] - row.cells.starts[$0]))
            }
        }
    }

    /// The selected cells' text, tabs between columns and a line for each row.
    var cellBlockText: String? {
        guard let cellBlock else { return nil }
        return cellRanges(cellBlock).map { $0.map { storage.mutableString.substring(with: $0) }.joined(separator: "\t") }.joined(separator: "\n")
    }

    /// Empties the selected cells, as one undo step.
    @discardableResult
    func clearCells() -> Bool {
        guard let block = cellBlock else { return false }
        let ranges = cellRanges(block).joined().filter { $0.length > 0 }
        guard let first = ranges.first, let last = ranges.last else { return true }
        let whole = NSRange(location: first.location, length: NSMaxRange(last) - first.location)
        let text = NSMutableString(string: storage.mutableString.substring(with: whole))
        for r in ranges.reversed() { text.deleteCharacters(in: NSRange(location: r.location - whole.location, length: r.length)) }
        keepCaretOutOfCells = true
        perform(TextChange(range: TextSpan(whole), replacement: text as String, selection: TextSpan(location: whole.location, length: 0)), actionName: "Delete")
        selectCells(block)
        return true
    }

    /// Empties the selected cells and opens the first, for what is typed or pasted next.
    func replaceCells() -> Bool {
        guard let block = cellBlock else { return false }
        clearCells()
        let rows = gridRows(ofTableAt: block.table)
        guard block.rows.lowerBound < rows.count else { return false }
        return beginCellEdit(row: rows[block.rows.lowerBound].location, column: block.columns.lowerBound)
    }

    /// A key while cells are selected. False for a key with nothing special to do.
    func cellBlockCommand(_ selector: Selector) -> Bool {
        guard let block = cellBlock else { return false }
        switch NSStringFromSelector(selector) {
        case "deleteBackward:", "deleteForward:":
            return clearCells()
        case "insertNewline:", "insertTab:", "insertBacktab:", "cancelOperation:", "moveLeft:", "moveRight:", "moveUp:", "moveDown:":
            // Back to the cell the selection started in.
            let rows = gridRows(ofTableAt: block.table)
            guard block.anchor.row < rows.count else { return false }
            return beginCellEdit(row: rows[block.anchor.row].location, column: block.anchor.column)
        default:
            return false
        }
    }

    /// Bold, Italic, Strikethrough or Code on each selected cell's text.
    func toggleInCells(_ style: InlineStyle, block: CellBlock) {
        textView.undoManager?.beginUndoGrouping()
        for r in cellRanges(block).joined().filter({ $0.length > 0 }).reversed() {
            guard let tree, let change = MarkdownFormatting.toggle(style, selection: TextSpan(r), in: storage.mutableString, tree: tree) else { continue }
            keepCaretOutOfCells = true
            perform(change, actionName: style.name)
        }
        textView.undoManager?.endUndoGrouping()
        selectCells(block)
    }

    // MARK: The page's selection

    /// A selection with one end in a table takes the whole table: part of one, deleted, would leave its pipes.
    func expandOverTables(_ new: [NSValue], from old: [NSValue]) -> [NSValue] {
        guard new.count == 1, let n = new.first?.rangeValue, n.length > 0 else { return new }
        var a = n.location, b = NSMaxRange(n)
        // Shift and an arrow key back out of a table gives it up.
        let o = textView.currentCommand == nil ? nil : old.first?.rangeValue
        let startTable = tableRange(containing: a).flatMap { a > $0.location && a < NSMaxRange($0) ? $0 : nil }
        let endTable = tableRange(containing: b).flatMap { b > $0.location && b < NSMaxRange($0) ? $0 : nil }
        if startTable != nil, startTable == endTable { return new }
        if let t = startTable { a = o.map { NSMaxRange($0) == b && a > $0.location } == true ? NSMaxRange(t) : t.location }
        if let t = endTable { b = o.map { $0.location == a && b < NSMaxRange($0) } == true ? t.location : NSMaxRange(t) }
        return [NSValue(range: NSRange(location: min(a, b), length: max(0, b - a)))]
    }

    // MARK: Showing it

    /// The box of cells `columns` in `row`, border to border, in the page.
    func cellBox(_ columns: ClosedRange<Int>, in row: GridRow) -> CGRect? {
        let d = row.fragment.decoration
        guard columns.lowerBound >= 0, columns.upperBound < d.tableStarts.count else { return nil }
        let origin = textView.textContainerOrigin
        let x = origin.x + (textView.textLayoutManager?.textContainer?.lineFragmentPadding ?? 0) + d.textStart
        let left = columns.lowerBound == 0 ? 0 : d.tableEdge(columns.lowerBound)
        let right = columns.upperBound == d.tableStarts.count - 1 ? d.tableWidth - 1 : d.tableEdge(columns.upperBound + 1)
        let frame = row.fragment.layoutFragmentFrame
        let height = row.fragment.textLineFragments.filter { $0.characterRange.length > 0 }.map(\.typographicBounds.maxY).max() ?? frame.height
        // From the line above to the line below, both included.
        let top = origin.y + frame.minY - (d.tableHeader ? 0 : 1)
        return CGRect(x: x + left, y: top, width: right - left + 1, height: origin.y + frame.minY + height - top)
    }

    /// The table's rows that are laid out, without laying out more.
    func laidOutRows(_ table: NSRange) -> [GridRow] {
        var rows: [GridRow] = []
        var line = table.location
        while line < NSMaxRange(table) {
            if let row = gridRow(at: line, forcingLayout: false) { rows.append(row) }
            let next = NSMaxRange(lineRange(NSRange(location: line, length: 0)))
            guard next > line else { break }
            line = next
        }
        return rows
    }

    /// Shows `rects` tinted, outlined together, or both. The tint goes behind the text, the outline over the grid.
    private func showSelection(_ rects: [CGRect], tinted: Bool, outlined: Bool) {
        func show(_ path: ReferenceWritableKeyPath<MarkdownTextView, TableSelectionView?>, _ style: TableSelectionView.Style, _ visible: Bool) {
            guard visible, let first = rects.first else { textView[keyPath: path]?.isHidden = true; return }
            let box = rects.dropFirst().reduce(first) { $0.union($1) }
            let view = textView[keyPath: path] ?? TableSelectionView(style: style)
            textView[keyPath: path] = view
            if style == .tint {
                if textView.subviews.first !== view { textView.addSubview(view, positioned: .below, relativeTo: nil) }
            } else if textView.subviews.last !== view {
                textView.addSubview(view)
            }
            if view.frame != box { view.frame = box }
            view.rects = rects.map { $0.offsetBy(dx: -box.minX, dy: -box.minY) }
            view.isHidden = false
        }
        show(\.tableSelection, .tint, tinted)
        show(\.tableOutline, .outline, outlined)
    }

    /// Tints a row or column, for its handle's menu or drag.
    func showTableLine(_ axis: TableHandle.Axis, of session: TableCellSession) {
        guard let table = tableRange(containing: session.row) else { return }
        let rows = laidOutRows(table).filter { axis == .column || $0.location == session.row }
        showSelection(rows.compactMap { cellBox(axis == .column ? session.column...session.column : 0...(max(1, $0.cells.starts.count) - 1), in: $0) },
                      tinted: true, outlined: true)
    }

    /// Tints the table cells the page's selection holds.
    func updateTableSelection() {
        if let session = cellSession {
            // The cell being edited: an outline.
            let box = gridRow(at: session.row, forcingLayout: false).flatMap { cellBox(session.column...session.column, in: $0) }
            showSelection(box.map { [$0] } ?? [], tinted: false, outlined: true)
        } else {
            showSelection(selectedCellRects(), tinted: true, outlined: cellBlock != nil)
        }
    }

    private func selectedCellRects() -> [CGRect] {
        guard isLive, cellSession == nil, let tree else { return [] }
        if let block = cellBlock {
            let rows = gridRows(ofTableAt: block.table)
            return block.rows.filter { $0 < rows.count }.compactMap { cellBox(block.columns, in: rows[$0]) }
        }
        let selection = textView.selectedRange()
        guard selection.length > 0 else { return [] }
        var tables: [NSRange] = []
        tree.forEachNode(touching: TextSpan(selection)) { node in
            if case .table = node.kind { tables.append(lineRange(node.range.nsRange)) }
        }
        return tables.flatMap { table -> [CGRect] in
            guard NSIntersectionRange(table, selection).length > 0 else { return [] }
            return laidOutRows(table).compactMap { row in
                // TextKit highlights the whole line of a row whose line break is selected.
                let line = lineRange(NSRange(location: row.location, length: 0))
                if NSLocationInRange(NSMaxRange(line) - 1, selection), storage.mutableString.character(at: NSMaxRange(line) - 1) == 0x0A { return nil }
                let hit = row.cells.starts.indices.filter {
                    row.location + row.cells.starts[$0] < NSMaxRange(selection) && row.location + row.cells.ends[$0] >= selection.location
                }
                guard let first = hit.first, let last = hit.last else { return nil }
                return cellBox(first...last, in: row)
            }
        }
    }

    /// The tinted parts of tables, in the page (self-test).
    public var tableSelectionRects: [NSRect] {
        guard let view = textView.tableSelection, !view.isHidden else { return [] }
        return view.rects.map { $0.offsetBy(dx: view.frame.minX, dy: view.frame.minY) }
    }

    /// The middle of a cell in the page (self-test).
    public func cellCenter(row: Int, column: Int) -> NSPoint? {
        gridRow(at: row).flatMap { cellFrame(column: column, in: $0) }.map { NSPoint(x: $0.midX, y: $0.midY) }
    }

    /// Where a cell starts in the page (self-test).
    public func cellStart(row: Int, column: Int) -> NSPoint? {
        gridRow(at: row).flatMap { cellFrame(column: column, in: $0) }.map { NSPoint(x: $0.minX + 1, y: $0.minY + 8) }
    }

    /// The selected text in the cell being edited (self-test).
    public var cellSelectedText: String? {
        cellSession.map { ($0.field.string as NSString).substring(with: $0.field.selectedRange()) }
    }
}

/// The tint behind selected cells, or the outline around them. The mouse goes through it to the page.
final class TableSelectionView: NSView {
    enum Style { case tint, outline }

    let style: Style
    var rects: [CGRect] = [] { didSet { if rects != oldValue { needsDisplay = true } } }

    init(style: Style) {
        self.style = style
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        switch style {
        case .tint:
            NSColor.selectedTextBackgroundColor.setFill()
            for rect in rects { rect.fill() }
        case .outline:
            EditorTheme.accent.setStroke()
            let path = NSBezierPath(rect: bounds.insetBy(dx: 1, dy: 1))
            path.lineWidth = 2
            path.stroke()
        }
    }
}

extension MarkdownTextView {
    /// Runs `body` as if the mouse were making the selection (self-test).
    public func isTrackingMouseForTest(_ body: () -> Void) {
        isTrackingMouse = true
        body()
        isTrackingMouse = false
    }

    override public func cut(_ sender: Any?) {
        guard let editor, editor.cellBlock != nil else { return super.cut(sender) }
        copy(sender)
        editor.clearCells()
    }

    override public func copy(_ sender: Any?) {
        guard let text = editor?.cellBlockText else { return super.copy(sender) }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    override public func delete(_ sender: Any?) {
        if editor?.clearCells() != true { super.delete(sender) }
    }

    override public func paste(_ sender: Any?) {
        guard let editor, editor.cellBlock != nil, editor.replaceCells() else { return super.paste(sender) }
        editor.cellSession?.field.paste(sender)
    }
}
