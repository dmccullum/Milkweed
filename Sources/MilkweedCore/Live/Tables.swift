import Foundation

/// The commands on a table's rows and columns. Each acts on one cell's row or column.
public enum TableCommand: Int, Sendable, CaseIterable {
    case addRowAbove, addRowBelow, moveRowUp, moveRowDown, deleteRow
    case addColumnBefore, addColumnAfter, moveColumnLeft, moveColumnRight, deleteColumn
    case deleteTable

    /// The menu title, also the undo action name.
    public var name: String {
        switch self {
        case .addRowAbove: "Add Row Above"
        case .addRowBelow: "Add Row Below"
        case .moveRowUp: "Move Row Up"
        case .moveRowDown: "Move Row Down"
        case .deleteRow: "Delete Row"
        case .addColumnBefore: "Add Column Before"
        case .addColumnAfter: "Add Column After"
        case .moveColumnLeft: "Move Column Left"
        case .moveColumnRight: "Move Column Right"
        case .deleteColumn: "Delete Column"
        case .deleteTable: "Delete Table"
        }
    }
}

/// A cell of a table in the text. Row 0 is the header.
public struct TablePosition: Sendable, Equatable {
    /// Where the table's header row starts.
    public var tableStart: Int
    public var row: Int
    public var column: Int
    public var rows: Int
    public var columns: Int

    /// Whether `command` would change anything here.
    public func allows(_ command: TableCommand) -> Bool {
        switch command {
        case .moveRowUp: row > 0
        case .moveRowDown: row < rows - 1
        case .moveColumnLeft: column > 0
        case .moveColumnRight: column < columns - 1
        default: true
        }
    }
}

/// A table command's edit, and the cell to edit next (nil when the table is gone).
public struct TableEdit: Sendable, Equatable {
    public var change: TextChange
    public var tableStart: Int
    public var row: Int?
    public var column: Int?
}

/// A GFM table as lines of cells, with each line's own spacing kept.
private struct TableGrid {
    struct Row {
        /// The text between the pipes, spaces included.
        var cells: [String]
        /// The line as it was written, until a column changes.
        var source: String?

        var line: String { source ?? "|" + cells.joined(separator: "|") + "|" }
    }

    var node: MarkdownNode
    var range: TextSpan
    /// What comes before each line's table text: a quote's `>`, a list item's indent.
    var prefixes: [String]
    var rows: [Row]
    var delimiter: Row
    var columns: Int
    /// Each row's start in the text, and its pipes.
    var starts: [Int]
    var pipes: [[Int]]
    static let blank = "  "

    init?(at location: Int, in text: NSString, tree: DocumentTree) {
        var found: MarkdownNode?
        tree.forEachNode(touching: TextSpan(location: location, length: 0)) { node in
            if case .table = node.kind, found == nil { found = node }
        }
        guard let node = found, case .table(let alignments) = node.kind, !node.children.isEmpty,
              let mark = node.markers.first(where: { $0.kind == .tableDelimiterRow })?.range else { return nil }
        self.node = node
        columns = alignments.count
        func prefix(_ start: Int) -> String {
            let line = text.lineRange(for: NSRange(location: start, length: 0)).location
            return text.substring(with: NSRange(location: line, length: start - line))
        }
        rows = []; prefixes = []; starts = []; pipes = []
        for row in node.children {
            let at = row.markers.filter { $0.kind == .tablePipe }.map(\.range.location)
            rows.append(Self.row(row.range, pipes: at, in: text))
            prefixes.append(prefix(row.range.location))
            starts.append(row.range.location)
            pipes.append(at)
        }
        var at: [Int] = []
        for i in mark.range where text.character(at: i) == 124 { at.append(i) }
        delimiter = Self.row(mark, pipes: at, in: text)
        prefixes.insert(prefix(mark.location), at: 1)
        let first = starts[0] - (prefixes[0] as NSString).length
        range = TextSpan(first..<max(mark.end, node.children.last!.range.end))
    }

    private static func row(_ span: TextSpan, pipes: [Int], in text: NSString) -> Row {
        let source = text.substring(with: span.nsRange)
        var cells: [String] = []
        var from = span.location
        for pipe in pipes {
            if pipe > span.location { cells.append(text.substring(with: NSRange(location: from, length: pipe - from))) }
            from = pipe + 1
        }
        let rest = text.substring(with: NSRange(location: from, length: max(0, span.end - from)))
        if !rest.allSatisfy(\.isWhitespace) { cells.append(rest) }
        return Row(cells: cells, source: source)
    }

    /// The column that holds `location` in row `row`.
    func column(of location: Int, row: Int) -> Int {
        let before = pipes[row].filter { $0 < location && $0 > starts[row] }.count
        return min(max(0, before), columns - 1)
    }

    /// Changes every line's cells, after filling each line out to the table's columns.
    mutating func editColumns(_ edit: (inout [String], _ blank: String) -> Void) {
        func apply(_ row: inout Row, blank: String) {
            row.cells = row.cells.map { cell in
                let content = cell.drop(while: { $0 == " " || $0 == "\t" })
                if content.isEmpty { return cell.count < 2 ? Self.blank : cell }
                return (cell.first!.isWhitespace ? "" : " ") + cell + (cell.last!.isWhitespace ? "" : " ")
            }
            while row.cells.count < columns { row.cells.append(blank) }
            edit(&row.cells, blank)
            row.source = nil
        }
        for i in rows.indices { apply(&rows[i], blank: Self.blank) }
        apply(&delimiter, blank: " --- ")
    }

    func text(newline: String) -> String {
        var lines = rows.map(\.line)
        lines.insert(delimiter.line, at: 1)
        return lines.enumerated().map { prefixes[min($0.offset, prefixes.count - 1)] + $0.element }.joined(separator: newline)
    }
}

extension MarkdownFormatting {
    /// The table cell at `location`, if it is in a table.
    public static func tablePosition(at location: Int, in text: NSString, tree: DocumentTree) -> TablePosition? {
        guard let grid = TableGrid(at: location, in: text, tree: tree) else { return nil }
        // The last row that starts at or before the caret (its line's prefix counts as the row).
        let line = text.lineRange(for: NSRange(location: min(location, text.length), length: 0)).location
        let row = grid.starts.lastIndex { text.lineRange(for: NSRange(location: $0, length: 0)).location <= line } ?? 0
        let column = grid.column(of: location, row: row)
        return TablePosition(tableStart: grid.starts[0], row: row, column: column, rows: grid.rows.count, columns: grid.columns)
    }

    /// `command` on the cell at `position`. Nil when it would change nothing.
    public static func editTable(_ command: TableCommand, at position: TablePosition, in text: NSString, tree: DocumentTree,
                                 newline: String = "\n") -> TableEdit? {
        guard position.allows(command), var grid = TableGrid(at: position.tableStart, in: text, tree: tree),
              position.row < grid.rows.count, position.column < grid.columns else { return nil }
        var row = position.row, column = position.column
        func moved<T>(_ items: inout [T], _ from: Int, _ to: Int) { if max(from, to) < items.count { items.swapAt(from, to) } }
        let deletesTable = command == .deleteTable || command == .deleteRow && grid.rows.count == 1
            || command == .deleteColumn && grid.columns == 1
        if deletesTable {
            let range = TextSpan(grid.starts[0]..<grid.range.end)
            return TableEdit(change: TextChange(range: range, replacement: "", selection: TextSpan(location: range.location, length: 0)),
                             tableStart: range.location)
        }
        switch command {
        case .addRowAbove, .addRowBelow:
            if command == .addRowBelow { row += 1 }
            grid.rows.insert(TableGrid.Row(cells: Array(repeating: TableGrid.blank, count: grid.columns)), at: row)
        case .moveRowUp, .moveRowDown:
            let to = row + (command == .moveRowUp ? -1 : 1)
            moved(&grid.rows, row, to)
            row = to
        case .deleteRow:
            grid.rows.remove(at: row)
            row = min(row, grid.rows.count - 1)
        case .addColumnBefore, .addColumnAfter:
            if command == .addColumnAfter { column += 1 }
            grid.editColumns { $0.insert($1, at: column) }
        case .moveColumnLeft, .moveColumnRight:
            let from = column
            column += command == .moveColumnLeft ? -1 : 1
            grid.editColumns { cells, _ in cells.swapAt(from, column) }
        case .deleteColumn:
            grid.editColumns { cells, _ in cells.remove(at: column) }
            column = min(column, grid.columns - 2)
        case .deleteTable: return nil
        }
        let change = difference(from: grid.range, to: grid.text(newline: newline), in: text, caret: position.tableStart)
        return change.isSelectionOnly ? nil : TableEdit(change: change, tableStart: position.tableStart, row: row, column: column)
    }

    /// Moves the row or column at `position` to the index `row` or `column`.
    public static func moveInTable(row: Int? = nil, column: Int? = nil, from position: TablePosition, in text: NSString, tree: DocumentTree,
                                   newline: String = "\n") -> TableEdit? {
        guard var grid = TableGrid(at: position.tableStart, in: text, tree: tree),
              position.row < grid.rows.count, position.column < grid.columns else { return nil }
        if let row {
            guard grid.rows.indices.contains(row) else { return nil }
            grid.rows.insert(grid.rows.remove(at: position.row), at: row)
        }
        if let column {
            guard column >= 0, column < grid.columns else { return nil }
            grid.editColumns { cells, _ in cells.insert(cells.remove(at: position.column), at: column) }
        }
        let change = difference(from: grid.range, to: grid.text(newline: newline), in: text, caret: position.tableStart)
        if row ?? position.row == position.row, column ?? position.column == position.column { return nil }
        return TableEdit(change: change, tableStart: position.tableStart, row: row ?? position.row, column: column ?? position.column)
    }

    static func pasteIntoTable(_ cells: [[String]], at position: TablePosition, in text: NSString, tree: DocumentTree, newline: String) -> TableEdit? {
        guard var grid = TableGrid(at: position.tableStart, in: text, tree: tree), let width = cells.map(\.count).max(), width > 0,
              position.row < grid.rows.count, position.column < grid.columns else { return nil }
        let extra = max(0, position.column + width - grid.columns)
        grid.editColumns { row, blank in row += Array(repeating: blank, count: extra) }
        let columns = grid.columns + extra
        while grid.rows.count < position.row + cells.count {
            grid.rows.append(TableGrid.Row(cells: Array(repeating: TableGrid.blank, count: columns)))
        }
        for (i, row) in cells.enumerated() {
            for (j, cell) in row.enumerated() { grid.rows[position.row + i].cells[position.column + j] = cell.isEmpty ? TableGrid.blank : " \(cell) " }
        }
        let change = difference(from: grid.range, to: grid.text(newline: newline), in: text, caret: position.tableStart)
        return TableEdit(change: change, tableStart: position.tableStart, row: position.row + cells.count - 1,
                         column: position.column + max(1, cells.last!.count) - 1)
    }

    /// A new table of empty cells after the block at `location`, or on its line when that is blank.
    public static func insertTable(columns: Int = 3, rows: Int = 3, at location: Int, in text: NSString, tree: DocumentTree,
                                   newline: String = "\n") -> TableEdit {
        let blank = "|" + String(repeating: TableGrid.blank + "|", count: columns)
        var lines = [String](repeating: blank, count: max(1, rows))
        lines.insert("|" + String(repeating: " --- |", count: columns), at: 1)

        func line(_ p: Int) -> (start: Int, contentsEnd: Int, end: Int) {
            var start = 0, end = 0, contentsEnd = 0
            text.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: min(p, text.length), length: 0))
            return (start, contentsEnd, end)
        }
        func isBlank(_ l: (start: Int, contentsEnd: Int, end: Int)) -> Bool {
            text.substring(with: NSRange(location: l.start, length: l.contentsEnd - l.start)).allSatisfy(\.isWhitespace)
        }
        var target = line(location)
        var range = TextSpan(target.start..<target.contentsEnd)
        var before = ""
        let block = tree.nodes(touching: range).last { $0.range.location <= target.contentsEnd && target.start <= $0.range.end }
        if let block, !isBlank(target) || block.range.location < target.start && target.contentsEnd < block.range.end {
            target = line(max(block.range.location, block.range.end - 1))
        }
        if isBlank(target) {
            if target.start > 0, !isBlank(line(target.start - 1)) { before = newline }
        } else {
            range = TextSpan(location: target.contentsEnd, length: 0)
            before = newline + newline
        }
        // A line after the table for the caret, and a blank one before whatever follows.
        var after = ""
        if target.end == target.contentsEnd { after = newline } else if target.end < text.length, !isBlank(line(target.end)) { after = newline }
        let start = range.location + (before as NSString).length
        let change = TextChange(range: range, replacement: before + lines.joined(separator: newline) + after,
                                selection: TextSpan(location: start, length: 0))
        return TableEdit(change: change, tableStart: start, row: 0, column: 0)
    }

    /// The smallest replacement that turns `range` into `new`.
    private static func difference(from range: TextSpan, to new: String, in text: NSString, caret: Int) -> TextChange {
        let old = text.substring(with: range.nsRange) as NSString, new = new as NSString
        var a = 0
        while a < old.length, a < new.length, old.character(at: a) == new.character(at: a) { a += 1 }
        var b = 0
        while b < old.length - a, b < new.length - a, old.character(at: old.length - 1 - b) == new.character(at: new.length - 1 - b) { b += 1 }
        // Not between the halves of one character.
        if a > 0, UTF16.isLeadSurrogate(old.character(at: a - 1)) { a -= 1 }
        if b > 0, UTF16.isTrailSurrogate(old.character(at: old.length - b)) { b -= 1 }
        return TextChange(range: TextSpan((range.location + a)..<(range.end - b)),
                          replacement: new.substring(with: NSRange(location: a, length: new.length - a - b)),
                          selection: TextSpan(location: caret, length: 0))
    }
}
