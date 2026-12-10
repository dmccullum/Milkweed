import Foundation
import Testing
@testable import MilkweedCore

@Suite struct TableTests {
    /// Runs `command` on the cell at `•`; the result, with `•` before the cell that is edited next.
    private func run(_ command: TableCommand, _ marked: String) -> String? {
        let at = (marked as NSString).range(of: "•").location
        let text = marked.replacingOccurrences(of: "•", with: "")
        let tree = DocumentTree(parsing: text)
        guard let position = MarkdownFormatting.tablePosition(at: at, in: text as NSString, tree: tree),
              let edit = MarkdownFormatting.editTable(command, at: position, in: text as NSString, tree: tree) else { return nil }
        return edit.change.applied(to: text) + (edit.row.map { "@\($0),\(edit.column!)" } ?? "")
    }

    let table = "| A | B |\n|---|---|\n| c | •d |\n| e | f |\n"

    @Test func position() {
        let text = "x\n\n| A | B |\n|---|:-:|\n| c | d \\| e |\n"
        let tree = DocumentTree(parsing: text)
        func at(_ s: String) -> TablePosition? {
            MarkdownFormatting.tablePosition(at: (text as NSString).range(of: s).location, in: text as NSString, tree: tree)
        }
        #expect(at("e |") == TablePosition(tableStart: 3, row: 1, column: 1, rows: 2, columns: 2))
        #expect(at("A")?.row == 0)
        #expect(at("A")?.column == 0)
        #expect(at("x") == nil)
    }

    @Test func rows() {
        #expect(run(.addRowBelow, table) == "| A | B |\n|---|---|\n| c | d |\n|  |  |\n| e | f |\n@2,1")
        #expect(run(.addRowAbove, table) == "| A | B |\n|---|---|\n|  |  |\n| c | d |\n| e | f |\n@1,1")
        #expect(run(.moveRowDown, table) == "| A | B |\n|---|---|\n| e | f |\n| c | d |\n@2,1")
        #expect(run(.moveRowUp, table) == "| c | d |\n|---|---|\n| A | B |\n| e | f |\n@0,1")
        #expect(run(.deleteRow, table) == "| A | B |\n|---|---|\n| e | f |\n@1,1")
        #expect(run(.deleteRow, "| •A |\n|---|\n| b |") == "| b |\n|---|@0,0")
        #expect(run(.moveRowUp, "| •A |\n|---|\n| b |") == nil)
    }

    @Test func columns() {
        #expect(run(.addColumnBefore, table) == "| A |  | B |\n|---| --- |---|\n| c |  | d |\n| e |  | f |\n@1,1".replacingOccurrences(of: "|---| --- |---|", with: "| --- | --- | --- |"))
        #expect(run(.addColumnAfter, table)?.hasPrefix("| A | B |  |\n| --- | --- | --- |\n| c | d |  |") == true)
        #expect(run(.moveColumnLeft, table) == "| B | A |\n| --- | --- |\n| d | c |\n| f | e |\n@1,0")
        #expect(run(.deleteColumn, table) == "| A |\n| --- |\n| c |\n| e |\n@1,0")
        #expect(run(.moveColumnRight, table) == nil)
        // Rows without outer pipes, and one short of a cell.
        #expect(run(.addColumnAfter, "A | B\n--|--\n•c\n") == "| A |  | B |\n| -- | --- | -- |\n| c |  |  |\n@1,1")
    }

    @Test func movingToAnIndex() {
        let text = "| A | B | C |\n|---|:-:|---|\n| 1 | 2 | 3 |\n| 4 | 5 | 6 |\n"
        let tree = DocumentTree(parsing: text)
        let at = TablePosition(tableStart: 0, row: 2, column: 1, rows: 3, columns: 3)
        func move(row: Int? = nil, column: Int? = nil) -> String? {
            MarkdownFormatting.moveInTable(row: row, column: column, from: at, in: text as NSString, tree: tree)?.change.applied(to: text)
        }
        #expect(move(row: 0) == "| 4 | 5 | 6 |\n|---|:-:|---|\n| A | B | C |\n| 1 | 2 | 3 |\n")
        #expect(move(column: 2) == "| A | C | B |\n| --- | --- | :-: |\n| 1 | 3 | 2 |\n| 4 | 6 | 5 |\n")
        #expect(move(row: 2) == nil)
    }

    @Test func deletingTheLast() {
        #expect(run(.deleteColumn, "x\n\n| A |\n|---|\n| •b |\n\ny") == "x\n\n\n\ny")
        #expect(run(.deleteTable, "> " + table.replacingOccurrences(of: "\n|", with: "\n> |")) == "> \n")
    }

    @Test func prefixesStay() {
        #expect(run(.addRowAbove, "- | •A |\n  |---|\n  | b |\n") == "- |  |\n  |---|\n  | A |\n  | b |\n@0,0")
        #expect(run(.addRowBelow, "> | A |\n> |---|\n> | •b |\n") == "> | A |\n> |---|\n> | b |\n> |  |\n@2,0")
    }

    @Test func inserting() {
        func insert(_ marked: String) -> String {
            let at = (marked as NSString).range(of: "•").location
            let text = marked.replacingOccurrences(of: "•", with: "")
            let tree = DocumentTree(parsing: text)
            let edit = MarkdownFormatting.insertTable(columns: 2, rows: 2, at: at, in: text as NSString, tree: tree)
            let out = edit.change.applied(to: text)
            // It reads back as a table, with its first cell where the edit says.
            let position = MarkdownFormatting.tablePosition(at: edit.tableStart + 1, in: out as NSString, tree: DocumentTree(parsing: out))
            #expect(position == TablePosition(tableStart: edit.tableStart, row: 0, column: 0, rows: 2, columns: 2), "\(out)")
            return out
        }
        let t = "|  |  |\n| --- | --- |\n|  |  |"
        #expect(insert("•") == t + "\n")
        #expect(insert("a\n\n•\n\nb\n") == "a\n\n\(t)\n\nb\n")
        #expect(insert("a •b\nc\nd") == "a b\nc\nd\n\n\(t)\n")
        #expect(insert("a\n•\nb\n") == "a\n\n\(t)\n\nb\n")
        #expect(insert("```\nx•\n\ny\n```\nz\n") == "```\nx\n\ny\n```\n\n\(t)\n\nz\n")
        #expect(insert("```\nx\n•\ny\n```\n") == "```\nx\n\ny\n```\n\n\(t)\n")
        #expect(insert("- a•\n- b\n") == "- a\n- b\n\n\(t)\n")
    }
}
