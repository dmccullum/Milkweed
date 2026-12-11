import SwiftUI
import DMKit
import AppKit
import PDFKit
import MilkweedCore
import MilkweedEditor
import MilkweedRender

/// `Milkweed --self-test`: opens the bundled samples as real documents in the running app, checks that the editor is
/// on TextKit 2, that saving writes the same bytes back, that an edit changes only its own bytes, that Return types
/// the file's line ending, and that a change made on disk reloads an unedited document in place; then Source
/// styling, the mode switch, the outline and the View menu; then Live mode (bytes kept across mode switches, every
/// Format menu item applied and removed, caret stepping over hidden markers, typed conversions and their undo,
/// edit protection, copy, checkboxes, the Format and context menus); then the performance gate, in Source and Live, on generated 10,000-line and
/// 5 MB files (open to first paint, styling, scrolling, typing). Prints PASS/FAIL and INFO lines and quits with 0
/// when everything passed.
enum SelfTest {
    private static var checks = 0
    private static var failures = 0
    private static var gates = 0
    private static var gatesMissed = 0

    static func run() async {
        EditorDefaults.modeOverride = .source
        let folder = FileManager.default.temporaryDirectory.appending(path: "Milkweed-SelfTest-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // `--self-test --export-only`: just the M4 checks, for quicker runs.
            if ProcessInfo.processInfo.arguments.contains("--export-only") {
                checkExportMenus()
                try await export(in: folder)
                throw CancellationError()
            }
            for name in ["sample.md", "sample-crlf-bom.md"] {
                guard let source = sample(name) else { check("found bundled \(name)", false); continue }
                let url = folder.appending(path: name)
                try FileManager.default.copyItem(at: source, to: url)
                try await exercise(url)
            }
            try await styling(in: folder)
            checkViewMenu()
            try await live(in: folder)
            checkFormatMenu()
            checkExportMenus()
            try await export(in: folder)
            for mode in [EditorMode.source, .live] {
                EditorDefaults.modeOverride = mode
                let suffix = mode == .live ? " (Live)" : ""
                try await performance(SampleMarkdown.lines(10_000), name: "10,000 lines" + suffix, in: folder, checkTree: true)
                try await performance(SampleMarkdown.bytes(5 * 1_024 * 1_024), name: "5 MB" + suffix, in: folder, checkTree: false)
            }
            EditorDefaults.modeOverride = .source
        } catch is CancellationError {
        } catch {
            check("no errors", false, "\(error)")
        }
        try? FileManager.default.removeItem(at: folder)
        print("MILKWEED_PERF_GATE: \(gates - gatesMissed) of \(gates) targets met")
        print(failures == 0 ? "MILKWEED_SELF_TEST_PASSED (\(checks) checks)" : "MILKWEED_SELF_TEST_FAILED (\(failures) of \(checks) checks)")
        exit(failures == 0 ? 0 : 1)
    }

    private static func exercise(_ url: URL) async throws {
        let name = url.lastPathComponent
        let original = try Data(contentsOf: url)
        let model = try MarkdownText(data: original)
        check("\(name): core round trip", model.data() == original)

        let (opened, _) = try await NSDocumentController.shared.openDocument(withContentsOf: url, display: true)
        guard let document = opened as? MarkdownDocument, let editor = document.editor else {
            check("\(name): opens as a MarkdownDocument with an editor", false)
            return
        }
        let textView = editor.textView
        check("\(name): window is on screen", document.windowControllers.first?.window?.isVisible == true)
        check("\(name): textLayoutManager != nil (TextKit 2)", textView.textLayoutManager != nil)
        check("\(name): editor shows the file's text", editor.string == model.text)

        // Unchanged save: same bytes.
        try await save(document)
        check("\(name): unchanged save is byte-identical", try Data(contentsOf: url) == original)

        // One character in the middle: only that spot changes.
        let ns = textView.string as NSString
        let middle = ns.rangeOfComposedCharacterSequence(at: ns.length / 2).location
        textView.setSelectedRange(NSRange(location: middle, length: 0))
        textView.insertText("x", replacementRange: textView.selectedRange())
        endEvent()
        await waitUntil(.seconds(2)) { document.isDocumentEdited }
        check("\(name): typing marks the document edited", document.isDocumentEdited)
        try await save(document)
        let edited = try Data(contentsOf: url)
        let offset = ns.substring(to: middle).utf8.count + (model.encoding == .utf8WithBOM ? 3 : 0)
        check("\(name): insert changes only its own byte",
              edited.count == original.count + 1 && edited.prefix(offset) == original.prefix(offset)
                && edited[offset] == UInt8(ascii: "x") && edited.suffix(original.count - offset) == original.suffix(original.count - offset),
              "offset \(offset)")

        // Return types the file's line ending.
        let before = try Data(contentsOf: url)
        textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
        textView.insertNewline(nil)
        try await save(document)
        let newline = Data(model.lineEnding.newline.utf8)
        check("\(name): Return inserts \(model.lineEnding.newline == "\r\n" ? "CRLF" : "LF")", try Data(contentsOf: url) == before + newline)
        check("\(name): saved, not edited", !document.isDocumentEdited)

        // Another app appends a line while the document is unedited: it reloads in place, selection kept.
        textView.setSelectedRange(NSRange(location: 5, length: 2))
        let reloads = document.reloadCount
        let line = "Appended by the self-test" + model.lineEnding.newline
        try appendLine(line, to: url)
        let waited = await waitUntil(.seconds(10)) { document.reloadCount > reloads }
        check("\(name): external change reloads", document.reloadCount > reloads, "after \(waited.formatted(.units(allowed: [.milliseconds])))")
        check("\(name): reloaded text matches disk", editor.string == (try MarkdownText(data: Data(contentsOf: url))).text)
        check("\(name): selection kept across reload", textView.selectedRange() == NSRange(location: 5, length: 2), "\(textView.selectedRange())")
        check("\(name): still unedited after reload", !document.isDocumentEdited)
        check("\(name): still TextKit 2 after reload", textView.textLayoutManager != nil)

        // Replaced by rename (how git and most editors write), then appended to: both reload.
        var reloadsBefore = document.reloadCount
        let replacement = (try MarkdownText(data: Data(contentsOf: url))).data() + Data(("Replaced atomically" + model.lineEnding.newline).utf8)
        try replacement.write(to: url, options: .atomic)
        await waitUntil(.seconds(10)) { document.reloadCount > reloadsBefore }
        check("\(name): atomic replace reloads", editor.string == (try MarkdownText(data: replacement)).text)
        reloadsBefore = document.reloadCount
        try appendLine("After the replace" + model.lineEnding.newline, to: url)
        await waitUntil(.seconds(10)) { document.reloadCount > reloadsBefore }
        check("\(name): watcher follows the replaced file", editor.string.hasSuffix("After the replace" + model.lineEnding.newline))

        // With unsaved edits, a change on disk asks Keep My Version or Reload; nothing is replaced meanwhile.
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.insertText("y", replacementRange: textView.selectedRange())
        endEvent()
        await waitUntil(.seconds(2)) { document.isDocumentEdited }
        check("\(name): typing after a reload marks the document edited", document.isDocumentEdited)
        reloadsBefore = document.reloadCount
        let conflicts = document.diskConflictCount
        try appendLine("Conflicting change" + model.lineEnding.newline, to: url)
        await waitUntil(.seconds(5)) { document.diskConflictCount > conflicts }
        check("\(name): a change on disk with unsaved edits asks", document.diskConflictCount == conflicts + 1)
        check("\(name): unsaved edits are not replaced by a change on disk",
              document.reloadCount == reloadsBefore && editor.string.hasPrefix("y") && !editor.string.contains("Conflicting change"),
              "reloads +\(document.reloadCount - reloadsBefore), edited \(document.isDocumentEdited), starts with y \(editor.string.hasPrefix("y"))")

        document.close()
    }

    // MARK: Styling, mode, outline

    private static func styling(in folder: URL) async throws {
        let url = folder.appending(path: "styling.md")
        try Data("# Title\n\nSome **bold** and *it* with `code` and a [link](https://example.com).\n\n## Second\n\n> quote\n".utf8).write(to: url)
        let (opened, _) = try await NSDocumentController.shared.openDocument(withContentsOf: url, display: true)
        guard let document = opened as? MarkdownDocument, let editor = document.editor,
              let controller = document.windowControllers.first as? MarkdownWindowController,
              let storage = editor.textView.textStorage else {
            check("styling: opens", false)
            return
        }
        await waitUntil(.seconds(2)) { editor.isStylingComplete && controller.outline.rows.count == 2 }
        let text = editor.string as NSString
        func font(at needle: String, offset: Int = 0) -> NSFont? {
            storage.attribute(.font, at: text.range(of: needle).location + offset, effectiveRange: nil) as? NSFont
        }
        func colour(at needle: String) -> NSColor? {
            storage.attribute(.foregroundColor, at: text.range(of: needle).location, effectiveRange: nil) as? NSColor
        }
        check("styling: heading is bold SF Mono", font(at: "Title").map { $0.fontDescriptor.symbolicTraits.contains(.bold) && $0.isFixedPitch } == true)
        check("styling: strong is bold", font(at: "bold").map { $0.fontDescriptor.symbolicTraits.contains(.bold) } == true)
        check("styling: emphasis is italic", font(at: "it*").map { $0.fontDescriptor.symbolicTraits.contains(.italic) } == true)
        check("styling: markers use the marker colour", colour(at: "**")?.colorNameComponent == "MilkweedMarker" || colour(at: "**")?.description.contains("MilkweedMarker") == true,
              colour(at: "**")?.description ?? "none")
        check("styling: code has the code fill", storage.attribute(.backgroundColor, at: text.range(of: "code").location, effectiveRange: nil) != nil)
        check("styling: one size throughout", Set((0..<text.length).compactMap { (storage.attribute(.font, at: $0, effectiveRange: nil) as? NSFont)?.pointSize }).count == 1)

        // Typing closes emphasis: the text before the caret restyles.
        let plain = text.range(of: "Some").location
        editor.textView.setSelectedRange(NSRange(location: plain, length: 0))
        editor.textView.insertText("*", replacementRange: editor.textView.selectedRange())
        let end = (editor.string as NSString).range(of: " and").location
        editor.textView.setSelectedRange(NSRange(location: end, length: 0))
        editor.textView.insertText("*", replacementRange: editor.textView.selectedRange())
        let italicSome = (storage.attribute(.font, at: plain + 1, effectiveRange: nil) as? NSFont)?.fontDescriptor.symbolicTraits.contains(.italic)
        check("styling: typing restyles the paragraph", italicSome == true)
        check("styling: incremental parse matches a full parse", editor.tree == DocumentTree(parsing: editor.string))

        // Outline: two headings, the sidebar opens, the caret selects its section, a click reveals.
        check("outline: lists both headings", controller.outline.rows.map(\.title) == ["Title", "Second"], "\(controller.outline.rows.map(\.title))")
        check("outline: sidebar shown for two headings", document.isSidebarShown)
        editor.textView.setSelectedRange(NSRange(location: (editor.string as NSString).range(of: "quote").location, length: 0))
        check("outline: caret selects its section", controller.outline.selection == 1)
        editor.reveal(0)
        check("outline: reveal puts the caret at the heading", editor.textView.selectedRange().location == 0)
        let list = controller.sidebar.outlineView
        let model = [1, 2, 3, 2, 1, 3].map { OutlineModel.Row(level: $0, title: "") }
        check("outline: sections nest by level", OutlineModel.parents(of: model) == [nil, 0, 1, 0, nil, 4])
        check("outline: both headings have rows", list.numberOfRows == 3, "\(list.numberOfRows)")
        let parent = controller.sidebar.nodes[0]
        check("outline: a section has a triangle", list.isExpandable(parent) && list.isItemExpanded(parent)
              && list.frameOfOutlineCell(atRow: 1).width > 0)
        editor.textView.setSelectedRange(NSRange(location: (editor.string as NSString).range(of: "quote").location, length: 0))
        check("outline: the caret's row is selected", list.selectedRow == 2, "\(list.selectedRow)")
        list.collapseItem(parent)
        check("outline: collapsing hides the rows inside and selects the section", list.numberOfRows == 2 && list.selectedRow == 1,
              "\(list.numberOfRows) rows, \(list.selectedRow)")
        list.expandItem(parent)
        check("outline: expanding shows them again", list.numberOfRows == 3 && list.selectedRow == 2,
              "\(list.numberOfRows) rows, \(list.selectedRow)")
        // A real click in the middle of the row, through the window.
        editor.textView.window?.makeFirstResponder(list)
        click(list, NSPoint(x: list.rect(ofRow: 1).midX, y: list.rect(ofRow: 1).midY))
        await waitUntil(.seconds(1)) { editor.textView.window?.firstResponder === editor.textView }
        check("outline: a click puts the caret at the heading and the keyboard in the text",
              editor.textView.selectedRange().location == 0 && editor.textView.window?.firstResponder === editor.textView,
              "\(editor.textView.selectedRange())")
        click(list, NSPoint(x: list.frameOfOutlineCell(atRow: 1).midX, y: list.rect(ofRow: 1).midY))
        await waitUntil(.seconds(2)) { list.numberOfRows == 2 }
        check("outline: a click on the triangle collapses", list.numberOfRows == 2, "\(list.numberOfRows)")
        document.toggleSidebar()
        await waitUntil(.seconds(2)) { !document.isSidebarShown }
        check("outline: Hide Sidebar hides it", !document.isSidebarShown)

        // Mode switch: Live (M3b placeholder) shows the text in the body face, without markers styled; the bytes stay.
        try await save(document)
        let before = try Data(contentsOf: url)
        document.setMode(.live)
        let liveFont = storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        check("mode: Live uses the body face", liveFont.map { !$0.isFixedPitch } == true, liveFont?.fontName ?? "none")
        document.setMode(.source)
        check("mode: back to Source", (storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.isFixedPitch == true)
        try await save(document)
        check("mode: switching never changes the file", try Data(contentsOf: url) == before)
        document.close()
    }

    private static func checkViewMenu() {
        let view = NSApp.mainMenu?.items.first { $0.title == "View" }?.submenu
        let titles = view?.items.map(\.title) ?? []
        let live = view?.items.first { $0.title == "Formatted" }, source = view?.items.first { $0.title == "Source" }
        let sidebar = view?.items.first { $0.title == "Show Sidebar" || $0.title == "Hide Sidebar" }
        check("menu: View has Formatted ⌘1 and Source ⌘2",
              live?.keyEquivalent == "1" && live?.keyEquivalentModifierMask == .command
                && source?.keyEquivalent == "2" && source?.keyEquivalentModifierMask == .command, "\(titles)")
        check("menu: View has Show/Hide Sidebar ⌃⌘S", sidebar?.keyEquivalent == "s" && sidebar?.keyEquivalentModifierMask == [.control, .command])
        check("menu: no images on View items", view?.items.allSatisfy { $0.image == nil } ?? false)
    }

    // MARK: Live mode

    /// Opens `text` in a new Live document and returns it once styled.
    private static func openLive(_ text: String, named name: String, in folder: URL) async throws -> (MarkdownDocument, MarkdownEditor)? {
        let url = folder.appending(path: name)
        try Data(text.utf8).write(to: url)
        EditorDefaults.modeOverride = .live
        defer { EditorDefaults.modeOverride = .source }
        let (opened, _) = try await NSDocumentController.shared.openDocument(withContentsOf: url, display: true)
        guard let document = opened as? MarkdownDocument, let editor = document.editor else {
            check("live: opens \(name)", false)
            return nil
        }
        await waitUntil(.seconds(2)) { editor.isStylingComplete }
        if let window = document.windowControllers.first?.window {
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(editor.textView)
        }
        return (document, editor)
    }

    private static func isHidden(_ editor: MarkdownEditor, at location: Int) -> Bool {
        editor.textView.textStorage?.attribute(.milkweedHidden, at: location, effectiveRange: nil) != nil
    }

    private static func type(_ characters: String, into editor: MarkdownEditor) {
        for character in characters {
            editor.textView.insertText(String(character), replacementRange: editor.textView.selectedRange())
        }
    }

    /// Edits in an open table cell are edits to the document: unsaved, saved on close, undone in place, and kept in
    /// the right cell when the file changes on disk.
    private static func cellSafety(in folder: URL) async throws {
        let source = "Intro\n\n| A | B |\n| --- | --- |\n| one | two |\n\nEnd\n"
        let url = folder.appending(path: "cell-safety.md")
        func disk() -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "missing" }
        guard let (document, editor) = try await openLive(source, named: "cell-safety.md", in: folder) else { return }
        func open() { _ = editor.editCell(row: (editor.string as NSString).range(of: "| one").location, column: 0) }
        func type(_ text: String) { for c in text { editor.typeInCell(String(c)) }; endEvent() }
        func reload(_ text: String) async throws {
            let before = document.reloadCount
            try Data(text.utf8).write(to: url)
            await waitUntil(.seconds(10)) { document.reloadCount > before }
            check("cell: a change on disk reloads", document.reloadCount > before)
        }

        // The file changes above the open cell, then loses the table.
        open()
        try await reload(source.replacingOccurrences(of: "Intro", with: "A longer introduction"))
        type("X")
        check("cell: typing after a reload stays in the cell", editor.string.contains("| oneX | two |"), editor.string.debugDescription)
        await waitUntil(.seconds(2)) { document.isDocumentEdited }
        check("cell: typing in an open cell marks the document edited", document.isDocumentEdited && editor.isEditingCell)
        try await save(document)
        check("cell: saving with the cell open saves the edit", disk().contains("| oneX |") && !document.isDocumentEdited)
        type("Y")
        await waitUntil(.seconds(2)) { document.isDocumentEdited }
        check("cell: typing on after a save marks it edited again", document.isDocumentEdited)
        document.undoManager?.undo()
        endEvent()
        check("cell: undo after a save goes back to what was saved", editor.string == disk() && editor.editingCell?.text == "oneX",
              "\(editor.string.debugDescription) cell \(editor.editingCell?.text ?? "none")")
        await waitUntil(.seconds(2)) { !document.isDocumentEdited }
        check("cell: and the document is unedited", !document.isDocumentEdited)
        // As the Undo command finds it.
        document.windowControllers.first?.window?.firstResponder?.tryToPerform(Selector(("undo:")), with: nil)
        check("cell: undo past the save", editor.editingCell?.text == "one" && editor.string.contains("| one |"), editor.string.debugDescription)
        document.undoManager?.redo()
        check("cell: redo in the open cell", editor.editingCell?.text == "oneX" && editor.string.contains("| oneX |"), editor.string.debugDescription)
        endEvent()
        try await Task.sleep(for: .milliseconds(100))
        editor.editTable(.addRowBelow)
        endEvent()
        try await Task.sleep(for: .milliseconds(100))
        type("new")
        try await Task.sleep(for: .milliseconds(100))
        document.undoManager?.undo()
        endEvent()
        try await Task.sleep(for: .milliseconds(100))
        document.undoManager?.undo()
        check("cell: undo goes on through table commands", editor.string == disk(), editor.string.debugDescription)
        endEvent()
        try await Task.sleep(for: .milliseconds(100))
        open()
        try await save(document)
        try await reload("Hi\n")
        check("cell: a reload without the table closes the cell", !editor.isEditingCell && editor.string == "Hi\n", editor.string.debugDescription)

        // Undo on “Reloaded” is an edit like any other.
        editor.restoreText(source, newline: "\n")
        endEvent()
        await waitUntil(.seconds(2)) { document.isDocumentEdited }
        check("cell: undoing a reload is an edit", editor.string == source && document.isDocumentEdited)
        document.undoManager?.undo()
        check("cell: undoing a reload can be undone", editor.string == "Hi\n", editor.string.debugDescription)
        document.undoManager?.redo()
        endEvent()

        // Closed without leaving the cell.
        try await Task.sleep(for: .milliseconds(100))
        open()
        type("Z")
        await waitUntil(.seconds(2)) { document.isDocumentEdited }
        document.windowControllers.first?.window?.performClose(nil)
        await waitUntil(.seconds(5)) { disk().contains("oneZ") }
        check("cell: closing the window saves the open cell", disk().contains("| oneZ |"), disk().debugDescription)
        if NSDocumentController.shared.documents.contains(document) { document.updateChangeCount(.changeCleared); document.close() }
    }

    private static func live(in folder: URL) async throws {
        try await cellSafety(in: folder)
        // Bytes: the CRLF + BOM sample opened in Live, switched both ways and saved, is unchanged.
        if let source = sample("sample-crlf-bom.md") {
            let url = folder.appending(path: "live-bytes.md")
            try FileManager.default.copyItem(at: source, to: url)
            let original = try Data(contentsOf: url)
            EditorDefaults.modeOverride = .live
            let (opened, _) = try await NSDocumentController.shared.openDocument(withContentsOf: url, display: true)
            EditorDefaults.modeOverride = .source
            if let document = opened as? MarkdownDocument, let editor = document.editor {
                await waitUntil(.seconds(2)) { editor.isStylingComplete }
                check("live: opens in Live", editor.mode == .live)
                try await save(document)
                check("live: unchanged save is byte-identical", try Data(contentsOf: url) == original)
                let caret = (editor.string as NSString).length / 3
                editor.textView.setSelectedRange(NSRange(location: caret, length: 0))
                let settled = editor.textView.selectedRange().location
                document.setMode(.source)
                check("live: Live → Source keeps the caret", editor.textView.selectedRange().location == settled,
                      "\(settled) → \(editor.textView.selectedRange().location)")
                document.setMode(.live)
                document.setMode(.source)
                document.setMode(.live)
                try await save(document)
                check("live: mode switches never change the file", try Data(contentsOf: url) == original)
                document.close()
            }
        }

        // Tables draw as a grid whose cells all wrap.
        let wide = "| Path | Holds |\n|---|---|\n| `\(String(repeating: "a/long/folder/", count: 12))file.md` | Short |\n| `b.md` | Short |\n\nAfter.\n"
        if let (document, editor) = try await openLive(wide, named: "live-table-grid.md", in: folder) {
            editor.textView.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
            let long = (wide as NSString).range(of: "| `a").location, short = (wide as NSString).range(of: "| `b").location
            let tall = editor.tableGridRowHeight(at: long), one = editor.tableGridRowHeight(at: short)
            check("live: a long first-column cell wraps in the table grid", (tall ?? 0) > (one ?? .infinity) * 1.5,
                  "\(tall ?? -1) vs \(one ?? -1)")
            check("live: the table grid leaves the text alone", editor.string == wide)

            // A click in a cell (the mouse's own path) opens it and keeps the page on TextKit 2: on TextKit 1 no
            // table, code fill or bullet draws.
            if let edge = editor.tableEdgePoint(row: short, column: 1), let window = editor.textView.window,
               let click = NSEvent.mouseEvent(with: .leftMouseDown, location: editor.textView.convert(NSPoint(x: edge.x + 24, y: edge.y), to: nil),
                                              modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                              context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                postMouse(.leftMouseUp, NSPoint(x: edge.x + 24, y: edge.y), in: editor)
                editor.textView.mouseDown(with: click)
                check("live: a click opens a table cell", editor.editingCell?.row == short && editor.editingCell?.column == 1)
                check("live: a click in a table cell keeps TextKit 2", editor.isTextKit2)
                // In place at once: a field placed a frame later shows in the page's corner first.
                let field = editor.cellField
                check("live: a clicked cell's field is over the cell at once",
                      field.map { abs($0.frame.minX - edge.x) < 40 && $0.frame.minY <= edge.y && $0.frame.maxY > edge.y } ?? false, "\(String(describing: field)) edge \(edge)")
                check("live: the caret goes where the cell was clicked", field.map { $0.caret < (editor.editingCell?.text.utf16.count ?? 0) } ?? false,
                      "\(String(describing: field)) in \(String(describing: editor.editingCell?.text))")
                editor.cellCommand(#selector(NSResponder.insertNewline(_:)))
                editor.textView.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
            } else {
                check("live: a table cell can be clicked", false)
            }

            // Cells are edited in place, over the grid.
            let opened = editor.editCell(row: short, column: 1)
            check("live: a table cell opens for editing in place", opened && editor.editingCell?.text == "Short")
            editor.typeInCell("er|")
            check("live: typing in a cell writes the document, with | escaped",
                  editor.string.contains("| `b.md` | Shorter\\| |"), editor.string)
            check("live: the table stays a grid while a cell is edited", editor.tableGridRowHeight(at: short) != nil)
            // Editing must not leave the page undrawn below the table: the viewport still reaches the text after it.
            editor.textView.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            let after = (editor.string as NSString).range(of: "After.").location
            check("live: the page below a table is still laid out while a cell is edited", (editor.viewportEnd ?? 0) > after,
                  "viewport ends at \(editor.viewportEnd ?? -1), text after the table at \(after)")
            editor.cellCommand(#selector(NSResponder.insertBacktab(_:)))
            check("live: Shift-Tab moves to the cell before", editor.editingCell?.text == "`b.md`" && editor.editingCell?.column == 0)
            check("live: a cell being edited shows no symbols", editor.cellShownText == "b.md", editor.cellShownText ?? "none")
            editor.cellCommand(#selector(NSResponder.moveToEndOfLine(_:)))
            for c in " **hi** x" { editor.typeInCell(String(c)) }
            check("live: typed ** in a cell is bold", editor.editingCell?.text == "`b.md` **hi** x" && editor.cellShownText == "b.md hi x",
                  "\(editor.editingCell?.text ?? "none") shows \(editor.cellShownText ?? "none")")
            editor.typeInCell(" ")
            editor.toggleInlineStyle(.bold)
            for c in "it" { editor.typeInCell(String(c)) }
            check("live: Bold in a cell makes typing bold", editor.editingCell?.text == "`b.md` **hi** x **it**" && editor.cellShownText == "b.md hi x it",
                  "\(editor.editingCell?.text ?? "none") shows \(editor.cellShownText ?? "none")")
            check("live: editing a cell keeps TextKit 2", editor.isTextKit2)
            for _ in 0..<2 { editor.cellCommand(#selector(NSResponder.deleteBackward(_:))) }
            check("live: deleting a cell's bold text removes its markers", editor.editingCell?.text.contains("****") == false
                    && editor.editingCell?.text.hasPrefix("`b.md` **hi** x") == true, editor.editingCell?.text ?? "none")
            editor.cellCommand(#selector(NSResponder.insertNewline(_:)))
            check("live: Return ends the cell edit", editor.editingCell == nil)
            var undos = 0
            while editor.string != wide, undos < 20, document.undoManager?.canUndo == true { document.undoManager?.undo(); undos += 1 }
            check("live: undo takes back the cell edits", editor.string == wide, editor.string)
            document.updateChangeCount(.changeCleared)
            document.close()
        }

        // The table tool: insert, rows, columns, Tab past the end, undo.
        if let (document, editor) = try await openLive("Intro\n", named: "live-table-tool.md", in: folder) {
            editor.textView.setSelectedRange(NSRange(location: 2, length: 0))
            editor.insertTable()
            let empty = "Intro\n\n|  |  |  |\n| --- | --- | --- |\n|  |  |  |\n|  |  |  |\n"
            check("live: Insert Table adds one after the paragraph", editor.string == empty, editor.string.debugDescription)
            check("live: Insert Table opens its first cell", editor.editingCell?.column == 0 && editor.editingCell?.row == 7)
            check("live: a new table draws as a grid", editor.tableGridRowHeight(at: 7) != nil && editor.isTextKit2)
            check("live: the cell being edited has row and column handles", editor.tableHandleFrames.count == 2, "\(editor.tableHandleFrames)")
            for c in "Name" { editor.typeInCell(String(c)) }
            check("live: typing in an empty cell keeps its spacing", editor.string.contains("\n| Name |  |  |\n"), editor.string.debugDescription)
            editor.cellCommand(#selector(NSResponder.insertTab(_:)))
            for c in "Size" { editor.typeInCell(String(c)) }
            editor.editTable(.moveColumnLeft)
            check("live: Move Column Left", editor.string.contains("| Size | Name |  |\n| --- | --- | --- |") && editor.editingCell?.text == "Size",
                  editor.string.debugDescription)
            let handles = editor.tableHandleFrames
            if handles.count == 2, let second = editor.cellCenter(row: 7, column: 1) {
                let p = NSPoint(x: handles[0].midX, y: handles[0].midY)
                drag(from: p, to: [NSPoint(x: p.x + 20, y: p.y), NSPoint(x: second.x + 30, y: p.y)], in: editor)
                check("live: dragging a column handle moves the column", editor.string.contains("| Name | Size |") && editor.tablePosition?.column == 1, editor.string.debugDescription)
                editor.editTable(.moveColumnLeft)
            }
            editor.editTable(.addColumnAfter)
            check("live: Add Column After", editor.string.contains("| Size |  | Name |  |") && editor.editingCell?.column == 1, editor.string.debugDescription)
            editor.editTable(.deleteColumn)
            editor.editTable(.addRowBelow)
            check("live: Add Row Below opens the new row", editor.tablePosition?.row == 1 && editor.tablePosition?.rows == 4, "\(String(describing: editor.tablePosition))")
            for _ in 0..<8 { editor.cellCommand(#selector(NSResponder.insertTab(_:))) }
            check("live: Tab past the last cell adds a row", editor.tablePosition?.rows == 5 && editor.tablePosition?.row == 4 && editor.tablePosition?.column == 0,
                  "\(String(describing: editor.tablePosition))")
            editor.editTable(.deleteRow)
            check("live: Delete Row", editor.tablePosition?.rows == 4 && editor.isEditingCell)
            endEvent()
            try await Task.sleep(for: .milliseconds(150))
            editor.editTable(.deleteTable)
            check("live: Delete Table", !editor.string.contains("|") && !editor.isEditingCell && editor.tableHandleFrames.isEmpty, editor.string.debugDescription)
            endEvent()
            try await Task.sleep(for: .milliseconds(150))
            document.undoManager?.undo()
            check("live: undo brings the table back", editor.string.contains("| Size | Name |"), editor.string.debugDescription)
            check("live: the table tool keeps TextKit 2", editor.isTextKit2)
            document.updateChangeCount(.changeCleared)
            document.close()
        }

        // Dragging in a table: in one cell, across cells, out of the table, and from the text into it.
        let dragged = "Above text\n\n| Alpha one | Beta two |\n| --- | --: |\n| Gamma | Delta |\n| Eps | Zeta |\n\nBelow text\n"
        if let (document, editor) = try await openLive(dragged, named: "live-table-drag.md", in: folder) {
            let text = dragged as NSString
            let header = text.range(of: "| Alpha").location, body = text.range(of: "| Gamma").location, last = text.range(of: "| Eps").location
            editor.textView.layoutSubtreeIfNeeded()
            if let a = editor.cellStart(row: header, column: 0), let b = editor.cellCenter(row: header, column: 0),
               let delta = editor.cellCenter(row: body, column: 1), let eps = editor.cellCenter(row: last, column: 0) {
                for pass in ["a closed", "an open"] {
                    drag(from: a, to: [b, NSPoint(x: b.x + 2, y: b.y)], in: editor)
                    let selected = editor.cellSelectedText ?? ""
                    check("live: dragging in \(pass) cell selects its text", selected.count > 2 && "Alpha one".hasPrefix(selected), selected)
                    editor.cellCommand(#selector(NSResponder.moveRight(_:)))
                }
                drag(from: a, to: [b, delta], in: editor)
                check("live: dragging across cells selects them", editor.textView.selectedRanges.map { text.substring(with: $0.rangeValue) } == ["Alpha one", "Beta two", "Gamma", "Delta"]
                      && !editor.isEditingCell && editor.tableSelectionRects.count == 2, "\(editor.textView.selectedRanges) \(editor.tableSelectionRects)")
                drag(from: a, to: [delta, b], in: editor)
                check("live: dragging back selects in the cell again", editor.isEditingCell && editor.tableSelectionRects.isEmpty && !(editor.cellSelectedText ?? "").isEmpty)
                editor.cellCommand(#selector(NSResponder.moveRight(_:)))
                drag(from: a, to: [eps], in: editor)
                // Not the general pasteboard, which is the user's.
                let copied = NSPasteboard(name: NSPasteboard.Name("MilkweedSelfTest"))
                copied.clearContents()
                _ = editor.textView.writeSelection(to: copied, types: [.string])
                check("live: copying cells", copied.string(forType: .string) == "| Alpha one |\n| --- |\n| Gamma |\n| Eps |", copied.string(forType: .string) ?? "nothing")
                endEvent()
                try await Task.sleep(for: .milliseconds(150))
                editor.textView.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
                check("live: Delete empties the selected cells", editor.string.contains("|  | Beta two |\n| --- | --: |\n|  | Delta |\n|  | Zeta |"), editor.string.debugDescription)
                endEvent()
                try await Task.sleep(for: .milliseconds(150))
                document.undoManager?.undo()
                check("live: undo refills them", editor.string == dragged, editor.string.debugDescription)
                let table = NSRange(location: header, length: text.range(of: "| Eps | Zeta |\n").location + 15 - header)
                if let p = editor.cellStart(row: header, column: 0) { drag(from: p, to: [delta, NSPoint(x: delta.x, y: 4000)], in: editor) }
                let out = editor.textView.selectedRange()
                check("live: dragging out of a table selects all of it and the text after", out.location == header && NSMaxRange(out) == text.length, "\(out)")
                editor.textView.setSelectedRange(NSRange(location: 3, length: 0))
                editor.textView.isTrackingMouseForTest { editor.textView.setSelectedRange(NSRange(location: 3, length: body + 4 - 3)) }
                let into = editor.textView.selectedRange()
                check("live: dragging from the text into a table takes all of it", into.location == 3 && NSMaxRange(into) == NSMaxRange(table), "\(into) \(table)")
                check("live: a whole table selected is left to TextKit's highlight", editor.tableSelectionRects.isEmpty, "\(editor.tableSelectionRects)")
                drag(from: a, to: [delta], in: editor)
                editor.textView.insertText("New", replacementRange: NSRange(location: NSNotFound, length: 0))
                check("live: typing replaces the selected cells", editor.string.contains("| New |  |\n| --- | --: |\n|  |  |"), editor.string.debugDescription)
                check("live: dragging in tables keeps TextKit 2", editor.isTextKit2)
            } else {
                check("live: the drag test's cells are found", false)
            }
            document.updateChangeCount(.changeCleared)
            document.close()
        }

        // Table column handles: an edge is found where it's drawn, a drag moves it and sets a width by hand,
        // a double-click goes back to automatic widths. The file never changes.
        let table = "| Path | Holds |\n|---|---|\n| `a/very/long/path/to/a/file.md` | Short |\n"
        if let (document, editor) = try await openLive(table, named: "live-table-handles.md", in: folder) {
            editor.textView.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
            let row = (table as NSString).range(of: "| `a").location
            if let before = editor.tableEdgePoint(row: row, column: 1) {
                let dragged = editor.simulateTableDrag(at: before, by: -60)
                let after = editor.tableEdgePoint(row: row, column: 1)
                check("live: dragging a table column edge moves it", dragged && (after.map { abs($0.x - (before.x - 60)) <= 2 } ?? false),
                      "\(before.x) → \(after?.x ?? -1)")
                check("live: a dragged width is kept by table", editor.tableWidths.count == 1)
                check("live: dragging a column edge leaves the text alone", editor.string == table)
                if let after { _ = editor.simulateTableDrag(at: after, by: nil) }
                let reset = editor.tableEdgePoint(row: row, column: 1)
                check("live: double-clicking a column edge resets it", editor.tableWidths.isEmpty && (reset.map { abs($0.x - before.x) <= 1 } ?? false))
                // Hovering an edge shows the handle without laying the table out again (which took it off the screen).
                if let reset {
                    let fragment = editor.layoutFragmentID(at: row)
                    let handle = editor.simulateTableHover(at: reset)
                    check("live: hovering a column edge shows its handle", (handle?.height ?? 0) > 0, "\(String(describing: handle))")
                    check("live: hovering a column edge leaves the table's layout alone", fragment != nil && editor.layoutFragmentID(at: row) == fragment)
                    _ = editor.simulateTableHover(at: .zero)
                }
            } else {
                check("live: table column edge found", false)
            }
            document.updateChangeCount(.changeCleared)
            document.close()
        }

        // Selection covers the text on each line, not the rest of the column or blank lines.
        if let (document, editor) = try await openLive("Short\n\n- item\n\n---\n\nEnd\n", named: "live-select.md", in: folder),
           let layout = editor.textView.textLayoutManager {
            func highlight(_ range: NSTextRange) -> [CGRect] {
                var rects: [CGRect] = []
                layout.enumerateTextSegments(in: range, type: .selection, options: .rangeNotRequired) { _, rect, _, _ in
                    if rect.width > 0 { rects.append(rect) }
                    return true
                }
                return rects.sorted { $0.minY < $1.minY }
            }
            let all = highlight(layout.documentRange)
            check("live: selection covers the text only", all.count == 4 && all.enumerated().allSatisfy { ($0 == 2) == ($1.width > 200) }, "\(all)")
            if let start = layout.location(layout.documentRange.location, offsetBy: 6), let end = layout.location(start, offsetBy: 1),
               let range = NSTextRange(location: start, end: end) {
                let blank = highlight(range)
                check("live: a selected blank line shows a sliver", blank.count == 1 && blank[0].width < 10, "\(blank)")
            }
            document.updateChangeCount(.changeCleared)
            document.close()
        }

        // A code block's Copy button, clicked, copies the code; also inside a numbered list item.
        for (sample, code) in [("Text\n\n```sh\nxattr -dr x ~/kit\n```\n", "xattr -dr x ~/kit"),
                               ("1. Export:\n\n   ```\n   node cli.mjs pptx\n   ```\n", "node cli.mjs pptx")] {
            if let (document, editor) = try await openLive(sample, named: "live-copy.md", in: folder) {
                editor.textView.setSelectedRange(NSRange(location: 0, length: 0))
                let first = (sample as NSString).range(of: String(code.prefix(4))).location
                let line = (sample as NSString).lineRange(for: NSRange(location: first, length: 0)).location
                NSPasteboard.general.clearContents()
                if let button = editor.copyButtonFrame(at: line), let window = editor.textView.window,
                   let click = NSEvent.mouseEvent(with: .leftMouseDown, location: editor.textView.convert(NSPoint(x: button.midX, y: button.midY), to: nil),
                                                  modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                  eventNumber: 0, clickCount: 1, pressure: 1) {
                    editor.textView.mouseDown(with: click)
                    check("live: Copy button copies the code\(sample.hasPrefix("1.") ? " in a list item" : "")",
                          NSPasteboard.general.string(forType: .string) == code, NSPasteboard.general.string(forType: .string)?.debugDescription ?? "nothing")
                } else {
                    check("live: Copy button found", false)
                }
                document.updateChangeCount(.changeCleared)
                document.close()
            }
        }

        // Bold in an empty document, with nothing to style yet: the text typed next is bold.
        if let (document, editor) = try await openLive("", named: "live-empty-bold.md", in: folder) {
            editor.toggleInlineStyle(.bold)
            check("live: Bold in an empty line adds no symbols", editor.string.isEmpty, editor.string.debugDescription)
            type("hello", into: editor)
            check("live: Bold in an empty line makes typing bold", editor.string == "**hello**" && isHidden(editor, at: 0) && isHidden(editor, at: 7),
                  editor.string.debugDescription)
            document.updateChangeCount(.changeCleared)
            document.close()
        }

        // Every Format menu item applied, then applied again to remove it, as one named undo step.
        let format = NSApp.mainMenu?.items.first { $0.title == "Format" }?.submenu
        let expected: [(FormatItem, String)] = [
            (.title, "# one\n"), (.heading, "## one\n"), (.subheading, "### one\n"), (.monospaced, "```\none\n```\n"),
            (.bulletedList, "- one\n"), (.numberedList, "1. one\n"), (.checklist, "- [ ] one\n"), (.blockQuote, "> one\n"),
            (.bold, "**one**\n"), (.italic, "*one*\n"), (.strikethrough, "~~one~~\n"), (.code, "`one`\n"),
        ]
        if let (document, editor) = try await openLive("one\n", named: "live-format.md", in: folder) {
            let textView = editor.textView
            var viaMenu = true
            var missed: [String] = []
            // Each menu choice is its own event in use; here nothing ends an event, so undo groups by hand.
            textView.undoManager?.groupsByEvent = false
            defer { textView.undoManager?.groupsByEvent = true }
            for (item, markdown) in expected {
                func run() async {
                    guard let index = format?.items.firstIndex(where: { $0.title == item.title }) else { viaMenu = false; return }
                    let before = editor.string
                    format?.performActionForItem(at: index)
                    await waitUntil(.milliseconds(300)) { editor.string != before }
                    if editor.string == before { viaMenu = false; missed.append(item.title); item.perform(on: textView) }
                }
                textView.setSelectedRange(NSRange(location: 1, length: 0))
                editor.settleSelection()
                await run()
                let applied = editor.string
                let name = textView.undoManager?.undoActionName ?? ""
                await run()
                let removed = editor.string
                check("live: \(item.title) applies and removes", applied == markdown && removed == "one\n" && name == item.title,
                      "\(applied.debugDescription) → \(removed.debugDescription), undo “\(name)”")
                textView.undoManager?.undo()
                check("live: undo \(item.title) restores it", editor.string == markdown, editor.string.debugDescription)
                textView.undoManager?.undo()
                if editor.string != "one\n" { editor.load("one\n", newline: "\n") }
            }
            if NSApp.isActive {
                check("live: Format items run through the menu", viaMenu, "\(missed)")
            } else {
                // Launched in the background (open -g) there is no main window, so the menu items are disabled and
                // each item ran through the same action the menu sends (FormatItem.perform).
                print("INFO live: app in the background, Format items sent \(viaMenu ? "through the menu" : "directly to the text view")")
            }
            editor.load("one\n", newline: "\n")
            textView.setSelectedRange(NSRange(location: 1, length: 0))
            FormatItem.body.perform(on: textView)
            check("live: Body on a body paragraph changes nothing", editor.string == "one\n")
            document.updateChangeCount(.changeCleared)
            document.close()
        }

        // Caret stepping: one arrow press per visible character, never inside hidden markers.
        if let (document, editor) = try await openLive("a **bold** and [link](https://e.x) c\n", named: "live-caret.md", in: folder) {
            let textView = editor.textView
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            let end = ("a **bold** and [link](https://e.x) c" as NSString).length
            var positions: [Int] = []
            for _ in 0..<40 where textView.selectedRange().location < end {
                textView.doCommand(by: #selector(NSResponder.moveRight(_:)))
                positions.append(textView.selectedRange().location)
            }
            let visible = "a bold and link c".count
            let inside = positions.filter { editor.isStrictlyInsideHidden($0) }
            check("live: → steps once per visible character", positions.count == visible && positions.last == end, "\(positions)")
            check("live: the caret never rests inside hidden markers", inside.isEmpty, "\(inside)")
            var back = 0
            while textView.selectedRange().location > 0 && back < 40 {
                textView.doCommand(by: #selector(NSResponder.moveLeft(_:)))
                back += 1
            }
            check("live: ← steps back the same way", back == visible, "\(back)")
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            textView.doCommand(by: #selector(NSResponder.moveWordRight(_:)))
            textView.doCommand(by: #selector(NSResponder.moveWordRightAndModifySelection(_:)))
            let selected = textView.selectedRange()
            check("live: ⌥→ and ⇧⌥→ stop outside hidden markers",
                  !editor.isStrictlyInsideHidden(selected.location) && !editor.isStrictlyInsideHidden(NSMaxRange(selected))
                    && (editor.string as NSString).substring(with: selected).contains("bold"),
                  (editor.string as NSString).substring(with: selected).debugDescription)

            // Copy: Markdown as plain text, RTF without the markers.
            let pasteboard = NSPasteboard(name: NSPasteboard.Name("MilkweedSelfTest"))
            pasteboard.clearContents()
            textView.setSelectedRange((editor.string as NSString).range(of: "bold"))
            _ = textView.writeSelection(to: pasteboard, types: [.string, .rtf])
            check("live: copy writes the Markdown", pasteboard.string(forType: .string) == "**bold**", pasteboard.string(forType: .string) ?? "none")
            check("live: copy writes only Markdown", pasteboard.data(forType: .rtf) == nil)

            // Paste: Markdown is read as Markdown, and rich text becomes it.
            func put(_ text: String, _ type: NSPasteboard.PasteboardType = .string, at marked: String) {
                let parts = marked.components(separatedBy: "¦")
                editor.load(parts.joined(), newline: "\n")
                textView.setSelectedRange(NSRange(location: parts[0].utf16.count, length: parts.count > 2 ? parts[1].utf16.count : 0))
                pasteboard.clearContents()
                pasteboard.setString(text, forType: type)
                editor.paste(from: pasteboard)
            }
            let pastedTable = "| A | B |\n| --- | --- |\n| 1 | **2** |"
            put(pastedTable, at: "Before¦\n")
            check("live: pasting a table", editor.string.hasPrefix("Before\n\n\(pastedTable)\n"), editor.string.debugDescription)
            check("live: a pasted table is a grid", editor.cellCenter(row: 8, column: 0) != nil && !editor.isEditingCell)
            document.undoManager?.undo()
            check("live: undo takes a paste back in one step", editor.string == "Before\n", editor.string.debugDescription)
            put("# Title\n\nSome **bold**", at: "¦")
            check("live: pasting Markdown", editor.string == "# Title\n\nSome **bold**", editor.string.debugDescription)
            put("now", at: "a ¦**bold**¦ b\n")
            check("live: pasting over bold", editor.string == "a now b\n", editor.string.debugDescription)
            put("<h2>Two</h2><p>A <b>b</b></p>", .html, at: "¦")
            check("live: pasting a web page", editor.string == "## Two\n\nA **b**", editor.string.debugDescription)
            let bold = NSMutableAttributedString(string: "plain bold", attributes: [.font: NSFont.systemFont(ofSize: 13)])
            bold.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: 13), range: NSRange(location: 6, length: 4))
            editor.load("", newline: "\n")
            pasteboard.clearContents()
            pasteboard.setData(bold.rtf(from: NSRange(location: 0, length: 10), documentAttributes: [:]), forType: .rtf)
            editor.paste(from: pasteboard)
            check("live: pasting rich text", editor.string == "plain **bold**", editor.string.debugDescription)
            for (text, result) in [("x|**y**", "| x\\|**y** | b |\n| --- | --- |\n| c | d |\n"), ("# One\n\nTwo", "| One Two | b |\n| --- | --- |\n| c | d |\n"),
                                   ("1\t2\n3\t4\n5\t6", "| 1 | 2 |\n| --- | --- |\n| 3 | 4 |\n| 5 | 6 |\n")] {
                editor.load("| a | b |\n| --- | --- |\n| c | d |\n", newline: "\n")
                try await Task.sleep(for: .milliseconds(100))
                if let p = editor.cellCenter(row: 0, column: 0) { drag(from: p, to: [], in: editor) }
                editor.cellCommand(#selector(NSText.selectAll(_:)))
                pasteboard.clearContents()
                pasteboard.setString(text, forType: .string)
                editor.paste(from: pasteboard)
                check("live: pasting \(text.debugDescription) in a cell", editor.string == result, editor.string.debugDescription)
            }
            pasteboard.releaseGlobally()

            // Deleting the last visible character of bold removes its markers.
            editor.load("x **b** y\n", newline: "\n")
            textView.setSelectedRange(NSRange(location: 5, length: 0))
            editor.settleSelection()
            textView.deleteBackward(nil)
            check("live: deleting bold's last character removes its markers", editor.string == "x  y\n", editor.string.debugDescription)
            document.updateChangeCount(.changeCleared)
            document.close()
        }

        // Typing Markdown: `**b` is bold at once with its markers hidden; `# ` is a heading on the space.
        if let (document, editor) = try await openLive("\n", named: "live-typing.md", in: folder) {
            let textView = editor.textView
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            type("a **b", into: editor)
            check("live: typed **b is bold at once", editor.string == "a **b**\n" && isHidden(editor, at: 2) && isHidden(editor, at: 5),
                  editor.string.debugDescription)
            type("old text** c", into: editor)
            check("live: typing ** steps out of bold", editor.string == "a **bold text** c\n", editor.string.debugDescription)
            endEvent()
            try await Task.sleep(for: .milliseconds(100))
            textView.undoManager?.undo()
            let undone = editor.string
            textView.undoManager?.redo()
            check("live: undo and redo typed bold", editor.string == "a **bold text** c\n" && undone != editor.string,
                  "\(undone.debugDescription) → \(editor.string.debugDescription)")

            editor.load("\n", newline: "\n")
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            type("#", into: editor)
            check("live: a bare # stays visible", !isHidden(editor, at: 0))
            type(" Hi", into: editor)
            endEvent()
            try await Task.sleep(for: .milliseconds(100))
            let body = editor.textView.font?.pointSize ?? 0
            let heading = (textView.textStorage?.attribute(.font, at: 3, effectiveRange: nil) as? NSFont)?.pointSize ?? 0
            check("live: # converts on the space", isHidden(editor, at: 0) && isHidden(editor, at: 1) && heading > body, "\(heading) vs \(body)")
            check("live: the caret sits after the hidden prefix", textView.selectedRange().location == 4)

            // A caret placed at a heading's line start (load, outline, undo) types after the hidden prefix.
            editor.load("# Title\n", newline: "\n")
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            type("X", into: editor)
            check("live: typing at a heading's start keeps it a heading", editor.string == "# XTitle\n", editor.string.debugDescription)

            // Return continues a list; Return on an empty item ends it.
            editor.load("- one\n", newline: "\n")
            textView.setSelectedRange(NSRange(location: 5, length: 0))
            textView.insertNewline(nil)
            check("live: Return continues a list", editor.string == "- one\n- \n", editor.string.debugDescription)
            textView.insertNewline(nil)
            check("live: Return on an empty item ends the list", editor.string == "- one\n\n", editor.string.debugDescription)

            // Checkbox: clicking toggles [ ] and [x].
            editor.load("- [ ] task\n", newline: "\n")
            check("live: checkbox has a frame", editor.checkboxFrame(at: 0) != nil)
            _ = editor.toggleTask(at: 0)
            check("live: checkbox toggles to [x]", editor.string == "- [x] task\n", editor.string.debugDescription)
            _ = editor.toggleTask(at: 0)
            check("live: checkbox toggles back", editor.string == "- [ ] task\n")

            // Context menu: Cut, Copy, Paste, then Link…, Bold, Italic, Style.
            if let window = textView.window,
               let event = NSEvent.mouseEvent(with: .rightMouseDown, location: textView.convert(NSPoint(x: 40, y: 10), to: nil),
                                              modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                              eventNumber: 0, clickCount: 1, pressure: 1) {
                let menu = textView.menu(for: event)
                let titles = menu?.items.filter { !$0.isSeparatorItem }.map(\.title) ?? []
                check("live: context menu items", titles == ["Cut", "Copy", "Paste", "Link…", "Bold", "Italic", "Style", "Insert Table"], "\(titles)")
                check("live: context menu has no images", menu?.items.allSatisfy { $0.image == nil } ?? false,
                      "\(menu?.items.filter { $0.image != nil }.map(\.title) ?? [])")
                let style = menu?.items.first { $0.title == "Style" }?.submenu?.items.filter { !$0.isSeparatorItem }.map(\.title) ?? []
                check("live: Style submenu lists the presets", style.first == "Title" && style.contains("Block Quote"), "\(style)")
            }
            document.updateChangeCount(.changeCleared)
            document.close()
        }
    }

    private static func checkFormatMenu() {
        let format = NSApp.mainMenu?.items.first { $0.title == "Format" }?.submenu
        let items = format?.items.filter { !$0.isSeparatorItem } ?? []
        let styles = items.map(\.title).filter { !["Mark as Checked", "Insert Table", "Table"].contains($0) }
        check("menu: Format lists every style", styles == FormatItem.allCases.map(\.title), "\(items.map(\.title))")
        check("menu: Format has Mark as Checked (⇧⌘U)", items.contains { $0.title == "Mark as Checked" && $0.keyEquivalent == "u" })
        let wrong = FormatItem.allCases.filter { item in
            guard let menuItem = items.first(where: { $0.title == item.title }) else { return true }
            let modifiers = item.shortcut.modifiers
            var mask: NSEvent.ModifierFlags = []
            if modifiers.contains(.command) { mask.insert(.command) }
            if modifiers.contains(.option) { mask.insert(.option) }
            if modifiers.contains(.shift) { mask.insert(.shift) }
            return menuItem.keyEquivalent.lowercased() != String(item.shortcut.key.character).lowercased()
                || menuItem.keyEquivalentModifierMask.intersection([.command, .option, .shift]) != mask
        }
        check("menu: Format shortcuts", wrong.isEmpty, "\(wrong.map(\.title))")
        check("menu: no images on Format items", format?.items.allSatisfy { $0.image == nil } ?? false)
    }

    // MARK: Export, print, Copy as HTML (M4)

    private static func checkExportMenus() {
        let file = NSApp.mainMenu?.items.first { $0.title == "File" }?.submenu
        let edit = NSApp.mainMenu?.items.first { $0.title == "Edit" }?.submenu
        func item(_ menu: NSMenu?, _ title: String) -> NSMenuItem? { menu?.items.first { $0.title == title } }
        let export = item(file, "Export…"), print = item(file, "Print…"), setup = item(file, "Page Setup…")
        check("menu: File has Export… ⌘E", export?.keyEquivalent == "e" && export?.keyEquivalentModifierMask == .command)
        check("menu: File has Print… ⌘P", print?.keyEquivalent == "p" && print?.keyEquivalentModifierMask == .command)
        check("menu: File has Page Setup… ⇧⌘P", setup?.keyEquivalent.lowercased() == "p" && setup?.keyEquivalentModifierMask == [.shift, .command])
        let titles = file?.items.map(\.title) ?? []
        check("menu: File order Save … Export… … Show in Finder … Print…",
              (titles.firstIndex(of: "Save") ?? 99) < (titles.firstIndex(of: "Export…") ?? -1)
                && (titles.firstIndex(of: "Export…") ?? 99) < (titles.firstIndex(of: "Show in Finder") ?? -1)
                && (titles.firstIndex(of: "Show in Finder") ?? 99) < (titles.firstIndex(of: "Print…") ?? -1), "\(titles)")
        let copy = item(edit, "Copy as HTML")
        check("menu: Edit has Copy as HTML, no shortcut", copy != nil && copy?.keyEquivalent == "")
        let shortcuts = (file?.items ?? []).filter { $0.keyEquivalent == "e" && $0.keyEquivalentModifierMask == .command }
        check("menu: ⌘E is only Export…", shortcuts.count == 1)
        // macOS adds its own images to some standard items (Print, Share); none of Milkweed's new items has one.
        let ours = [export, print, setup, copy].compactMap { $0 }
        check("menu: no images on Export, Print, Page Setup, Copy as HTML", ours.allSatisfy { $0.image == nil },
              "\((file?.items ?? []).filter { $0.image != nil }.map(\.title) + (edit?.items ?? []).filter { $0.image != nil }.map(\.title))")
    }

    /// Exports the sample to PDF and HTML, prints it to a file through the print path, copies it as HTML, and checks
    /// the file never changes. With `--screens <folder>`, saves page 1 of the PDF and the exported HTML in light
    /// and dark as PNGs there.
    private static func export(in folder: URL) async throws {
        guard let source = sample("sample.md") else { check("export: found sample.md", false); return }
        let url = folder.appending(path: "export-sample.md")
        try FileManager.default.copyItem(at: source, to: url)
        let original = try Data(contentsOf: url)
        EditorDefaults.modeOverride = .live
        let (opened, _) = try await NSDocumentController.shared.openDocument(withContentsOf: url, display: true)
        EditorDefaults.modeOverride = .source
        guard let document = opened as? MarkdownDocument else { check("export: opens", false); return }
        let out = folder.appending(path: "Exports")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

        // PDF
        let pdfURL = out.appending(path: "export-sample.pdf")
        let started = ContinuousClock.now
        try await document.write(.pdf, to: pdfURL)
        print("INFO export: PDF in \(ms(ContinuousClock.now - started))")
        let pdf = PDFDocument(url: pdfURL)
        let pages = pdf?.pageCount ?? 0
        check("export: PDF has pages", pages > 0, "\(pages)")
        let first = pdf?.page(at: 0)
        let text = first?.string ?? ""
        check("export: PDF text has the heading", text.contains("Milkweed sample ¶"))
        check("export: PDF text has a table cell and the footnote", text.contains("two") && text.contains("The footnote."))
        check("export: PDF leaves out the front matter", !text.contains("tags: [markdown"))
        let pdfData = (try? Data(contentsOf: pdfURL)) ?? Data()
        check("export: PDF embeds New York (the default body face)", pdfData.range(of: Data("NewYork-Regular".utf8)) != nil)
        check("export: PDF title is the document's title", pdf?.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String == "Milkweed sample",
              "\(String(describing: pdf?.documentAttributes?[PDFDocumentAttribute.titleAttribute]))")
        let folios = (0..<pages).map { index in
            pdf?.page(at: index)?.string?.split(whereSeparator: \.isNewline).last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        }
        check("export: every page ends with its centred number", folios == (1...max(1, pages)).map { "\($0)" }, "\(folios)")
        if let first {
            let box = first.bounds(for: .mediaBox)
            check("export: page size is Page Setup's paper", box.size == document.printInfo.paperSize, "\(box.size) vs \(document.printInfo.paperSize)")
            if let folio = first.selection(for: NSRange(location: (text as NSString).length - 1, length: 1)) {
                let bounds = folio.bounds(for: first)
                check("export: folio is centred in the bottom margin",
                      abs(bounds.midX - box.midX) < 3 && bounds.maxY < document.printInfo.bottomMargin && bounds.minY > 0, "\(bounds)")
            }
            if let heading = first.selection(for: (text as NSString).range(of: "Milkweed sample")) {
                let left = heading.bounds(for: first).minX
                check("export: text starts at Page Setup's left margin", abs(left - document.printInfo.leftMargin) < 4,
                      "\(left) vs \(document.printInfo.leftMargin)")
            }
            let links = first.annotations.filter { $0.type == "Link" }
            let urls = links.compactMap { $0.url ?? ($0.action as? PDFActionURL)?.url }.map(\.absoluteString)
            check("export: PDF keeps the web link", urls.contains { $0.hasPrefix("https://example.com") }, "\(urls)")
            let inDocument = links.filter { $0.destination != nil || $0.action is PDFActionGoTo }
            check("export: PDF keeps the footnote links", inDocument.count >= 2, "\(links.map { "\($0.url?.absoluteString ?? "-") \($0.destination.map { "page \($0.page.map { pdf?.index(for: $0) ?? -1 } ?? -1) \($0.point)" } ?? "-") \(String(describing: $0.action))" })")
            if let body = first.selection(for: (text as NSString).range(of: "A paragraph with")),
               let font = body.attributedString?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont {
                print("INFO export: PDF body text \(font.pointSize) pt (18 px at WebKit's print scale of 0.8)")
            }
            if let heading = first.selection(for: (text as NSString).range(of: "Milkweed sample")),
               let font = heading.attributedString?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont {
                print("INFO export: PDF title \(font.pointSize) pt")
            }
        }

        // A long document on A4: every page numbered, on A4.
        let a4 = document.printInfo.copy() as! NSPrintInfo
        a4.paperSize = NSSize(width: 595.28, height: 841.89)
        let long = PageRenderer(html: HTMLRenderer.render(SampleMarkdown.lines(400), options: .print(face: .sanFrancisco, title: "long")), folder: nil)
        let longPDF = PDFDocument(data: try await long.pdf(printInfo: a4, title: "long"))
        long.close()
        let longPages = longPDF?.pageCount ?? 0
        let longFolios = (0..<longPages).map { index in
            longPDF?.page(at: index)?.string?.split(whereSeparator: \.isNewline).last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        }
        check("export: a long document numbers every page", longPages > 3 && longFolios == (1...max(1, longPages)).map { "\($0)" },
              "\(longPages) pages, \(longFolios.prefix(5))…")
        let a4Box = longPDF?.page(at: 0)?.bounds(for: .mediaBox).size ?? .zero
        check("export: A4 from Page Setup gives A4 pages", abs(a4Box.width - 595.28) < 1 && abs(a4Box.height - 841.89) < 1, "\(a4Box)")

        // HTML
        let htmlURL = out.appending(path: "export-sample.html")
        try await document.write(.html, to: htmlURL)
        let html = (try? String(contentsOf: htmlURL, encoding: .utf8)) ?? ""
        for needle in ["<!DOCTYPE html>", "<title>Milkweed sample</title>", "<style>", "<h1 id=\"milkweed-sample-\">", "<table>",
                       "class=\"task-list-item checked\"", "<code class=\"language-swift\">", "<section class=\"footnotes\"",
                       "prefers-color-scheme: dark", "face-new-york"] {
            check("export: HTML has \(needle)", html.contains(needle))
        }
        let fetches = ["<link", "<script", "@import", "url(http", "src=\"http", "src='http"].filter { html.contains($0) }
        check("export: HTML fetches nothing from the network", fetches.isEmpty, "\(fetches)")

        // Print: the print path, to a file instead of a printer.
        let printed = out.appending(path: "printed.pdf")
        if let window = document.windowControllers.first?.window, let data = try? Data(contentsOf: pdfURL) {
            let info = document.printInfo.copy() as! NSPrintInfo
            info.jobDisposition = .save
            info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = printed
            let operation = try await document.printOperation(for: data, printInfo: info)
            operation.showsPrintPanel = false
            operation.showsProgressPanel = false
            operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
            await waitUntil(.seconds(10)) { PDFDocument(url: printed) != nil }
            let printedPages = PDFDocument(url: printed)?.pageCount ?? 0
            check("print: prints the export's pages", printedPages == pages, "\(printedPages) of \(pages)")
        }

        // Pictures: one beside the document loads; a remote one and one outside the folder don't.
        let pictureFolder = folder.appending(path: "pictures")
        try FileManager.default.createDirectory(at: pictureFolder.appending(path: "img"), withIntermediateDirectories: true)
        let image = NSImage(size: NSSize(width: 4, height: 4), flipped: false) { rect in NSColor.systemGreen.setFill(); rect.fill(); return true }
        if let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try png.write(to: pictureFolder.appending(path: "img/dot.png"))
            try png.write(to: folder.appending(path: "outside.png"))
        }
        let pictures = "![local](img/dot.png) ![remote](https://example.com/x.png) ![up](../outside.png) ![abs](\(folder.path)/outside.png)\n"
        let renderer = PageRenderer(html: HTMLRenderer.render(pictures, options: .export(face: .newYork, title: "pictures")), folder: pictureFolder)
        let states = try await renderer.pictures()
        renderer.close()
        check("render: a picture beside the document loads", states.first { $0.source == "img/dot.png" }?.loaded == true, "\(states)")
        check("render: remote and outside pictures are refused", states.filter { $0.source != "img/dot.png" }.allSatisfy { !$0.loaded }, "\(states)")

        // Copy as HTML, on a private pasteboard.
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.danielmccullum.Milkweed.SelfTest"))
        document.editor?.textView.setSelectedRange(NSRange(location: 0, length: 0))
        document.copyAsHTML(to: pasteboard)
        let copied = pasteboard.string(forType: .html) ?? ""
        check("copy as HTML: whole document as HTML", copied.contains("<h1 id=\"milkweed-sample-\">") && copied.contains("<table>"))
        check("copy as HTML: plain text is the Markdown", pasteboard.string(forType: .string) == document.currentText)
        if let rtf = pasteboard.data(forType: .rtf), let attributed = NSAttributedString(rtf: rtf, documentAttributes: nil) {
            var bold = false
            attributed.enumerateAttribute(.font, in: NSRange(location: 0, length: attributed.length)) { value, range, _ in
                if let font = value as? NSFont, font.fontDescriptor.symbolicTraits.contains(.bold), attributed.attributedSubstring(from: range).string.contains("bold") { bold = true }
            }
            check("copy as HTML: RTF has the text and bold", attributed.string.contains("Milkweed sample") && bold)
        } else {
            check("copy as HTML: RTF on the pasteboard", false)
        }
        if let range = document.editor.map({ ($0.string as NSString).range(of: "a done task") }), range.location != NSNotFound {
            document.editor?.textView.setSelectedRange(range)
            document.copyAsHTML(to: pasteboard)
            let part = pasteboard.string(forType: .html) ?? ""
            check("copy as HTML: a selection copies only itself", part.contains("a done task") && !part.contains("<table>"))
        }
        pasteboard.releaseGlobally()

        check("export: the file's bytes are unchanged", try Data(contentsOf: url) == original)
        check("export: the document is still unedited", !document.isDocumentEdited)

        if let index = ProcessInfo.processInfo.arguments.firstIndex(of: "--screens"), index + 1 < ProcessInfo.processInfo.arguments.count {
            let screens = URL(fileURLWithPath: ProcessInfo.processInfo.arguments[index + 1])
            try FileManager.default.createDirectory(at: screens, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: screens.appending(path: "export-sample.pdf"))
            try? FileManager.default.removeItem(at: screens.appending(path: "export-sample.html"))
            try FileManager.default.copyItem(at: pdfURL, to: screens.appending(path: "export-sample.pdf"))
            try FileManager.default.copyItem(at: htmlURL, to: screens.appending(path: "export-sample.html"))
            if let first {
                let box = first.bounds(for: .mediaBox)
                let thumbnail = first.thumbnail(of: NSSize(width: box.width * 2, height: box.height * 2), for: .mediaBox)
                try png(thumbnail)?.write(to: screens.appending(path: "print-page1.png"))
            }
            for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                let renderer = PageRenderer(html: html, folder: folder, appearance: appearance)
                let shot = try await renderer.snapshot()
                renderer.close()
                try png(shot)?.write(to: screens.appending(path: "export-html-\(name).png"))
            }
            for (name, scheme) in [("light", ColorScheme.light), ("dark", .dark)] {
                let about = AboutView(
                    info: AppInfo.main.named("Milkweed"),
                    links: AboutLinks(sourceCode: URL(string: "https://github.com/dmccullum/Milkweed"))
                ) { SeedDrift() }
                    .background(scheme == .dark ? Color(white: 0.15) : Color(white: 0.965))
                    .environment(\.colorScheme, scheme)
                let renderer = ImageRenderer(content: about)
                renderer.scale = 2
                if let image = renderer.nsImage { try png(image)?.write(to: screens.appending(path: "about-\(name).png")) }
            }
            print("INFO screens: \(screens.path)")
        }
        document.close()
    }

    private static func png(_ image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    // MARK: Performance gate (brief good-means 1)

    /// Opens `text` as a document and times first paint, full styling, a programmatic scroll through the whole
    /// document a page at a time, and 200 keystrokes typed at the middle through `insertText`.
    private static func performance(_ text: String, name: String, in folder: URL, checkTree: Bool) async throws {
        let data = Data(text.utf8)
        let url = folder.appending(path: "perf-\(data.count).md")
        try data.write(to: url)
        let lineCount = text.utf8.reduce(0) { $1 == 0x0A ? $0 + 1 : $0 }
        print("INFO \(name): \(lineCount) lines, \(data.count) bytes")
        let clock = ContinuousClock()
        // Let the windows closed before this one finish tearing down, so their cost isn't counted here.
        try await Task.sleep(for: .seconds(1))

        let start = clock.now
        let (opened, _) = try await NSDocumentController.shared.openDocument(withContentsOf: url, display: true)
        guard let document = opened as? MarkdownDocument, let editor = document.editor,
              let window = document.windowControllers.first?.window else {
            check("\(name): opens", false)
            return
        }
        window.displayIfNeeded()
        let firstPaint = clock.now - start
        let styledAtPaint = editor.isStylingComplete
        await waitUntil(.seconds(60)) { editor.isStylingComplete }
        let styled = (editor.stylingCompletedAt ?? clock.now) - start
        check("\(name): TextKit 2", editor.textView.textLayoutManager != nil)
        check("\(name): text shows in full at first paint", editor.string.utf16.count == text.utf16.count)
        if editor.string.utf16.count > MarkdownEditor.syncParseLimit {
            check("\(name): plain text shows before styling finishes", !styledAtPaint)
        }
        gate("\(name): first paint < 200 ms", firstPaint < .milliseconds(200), ms(firstPaint))
        print("INFO \(name): open → first paint \(ms(firstPaint)), open → styling done \(ms(styled))")
        let decode = try clock.measure { _ = try MarkdownText(data: data) }
        let offscreen = MarkdownEditor(mode: EditorDefaults.modeOverride ?? .source, fontSize: EditorDefaults.fontSize)
        let load = clock.measure { offscreen.load(text, newline: "\n") }
        print("INFO \(name): of which decoding the bytes \(ms(decode)), loading the text view (no window) \(ms(load))")

        // Typing straight after opening, before any scrolling.
        let fresh = typeAtMiddle(editor, window: window, count: 100)
        print("INFO \(name): keystroke after open, before scrolling \(stats(fresh))")
        gate("\(name): keystroke after open p95 < 8 ms", percentile(fresh, 0.95) < .milliseconds(8), ms(percentile(fresh, 0.95)))

        // Scroll top to bottom a page at a time, laying out and drawing each page.
        let clip = editor.scrollView.contentView
        clip.scroll(to: NSPoint(x: 0, y: -clip.contentInsets.top))
        editor.scrollView.reflectScrolledClipView(clip)
        window.displayIfNeeded()
        var pages: [Duration] = []
        while pages.count < 100_000 {
            let page = clip.bounds.height - clip.contentInsets.top
            let target = clip.bounds.minY + page
            let maxY = editor.textView.frame.height - clip.bounds.height
            if clip.bounds.minY >= maxY - 1 { break }
            pages.append(clock.measure {
                clip.scroll(to: NSPoint(x: 0, y: min(target, maxY)))
                editor.scrollView.reflectScrolledClipView(clip)
                window.layoutIfNeeded()
                window.displayIfNeeded()
            })
        }
        print("INFO \(name): scrolled \(pages.count) pages, per page \(stats(pages))")
        gate("\(name): scroll pages p95 < 16 ms", percentile(pages, 0.95) < .milliseconds(16), ms(percentile(pages, 0.95)))

        // After the whole file has been laid out once, TextKit 2 keeps a paragraph object for every line and
        // shifts each one after the edit on every keystroke (NSTextContentStorage.processEditing).
        let keys = typeAtMiddle(editor, window: window, count: 200)
        print("INFO \(name): keystroke after scrolling the whole file \(stats(keys))")
        gate("\(name): keystroke after a full scroll p95 < 8 ms", percentile(keys, 0.95) < .milliseconds(8), ms(percentile(keys, 0.95)))
        if checkTree {
            check("\(name): incremental parse matches a full parse after typing", editor.tree == DocumentTree(parsing: editor.string))
        }

        // Where a keystroke's time goes: the reparse alone, the outline alone.
        if var tree = editor.tree {
            let copy = NSMutableString(string: editor.textView.string)
            let location = editor.textView.selectedRange().location
            var reparses: [Duration] = []
            for _ in 0..<50 {
                copy.insert("a", at: location)
                reparses.append(clock.measure { tree.reparse(copy, editedRange: TextSpan(location: location, length: 1), changeInLength: 1) })
            }
            let outlineItems = (0..<10).map { _ in clock.measure { _ = tree.outline } }
            let outlineFlush = (0..<10).map { _ in clock.measure { editor.flushOutline() } }
            print("INFO \(name): reparse alone \(stats(reparses)); tree.outline \(stats(outlineItems)); outline to sidebar \(stats(outlineFlush))")
        }
        if checkTree {
            check("\(name): incremental parse matches a full parse after typing", editor.tree == DocumentTree(parsing: editor.string))
        }
        document.updateChangeCount(.changeCleared)
        document.close()
    }

    /// Types `count` characters at the middle of the text, one at a time through `insertText` (reparse, restyle),
    /// each followed by the outline update and a redraw; returns each keystroke's time.
    private static func typeAtMiddle(_ editor: MarkdownEditor, window: NSWindow, count: Int) -> [Duration] {
        let clock = ContinuousClock()
        let textView = editor.textView
        let ns = textView.string as NSString
        let middle = ns.lineRange(for: NSRange(location: ns.length / 2, length: 0)).location
        textView.setSelectedRange(NSRange(location: middle, length: 0))
        textView.scrollRangeToVisible(textView.selectedRange())
        window.displayIfNeeded()
        let typed = Array("Typing in the middle of a long file, one key at a time. ".utf16)
        return (0..<count).map { i in
            let character = String(utf16CodeUnits: [typed[i % typed.count]], count: 1)
            return clock.measure {
                textView.insertText(character, replacementRange: textView.selectedRange())
                editor.flushOutline()
                window.displayIfNeeded()
            }
        }
    }

    private static func ms(_ d: Duration) -> String {
        d.formatted(.units(allowed: [.milliseconds], fractionalPart: .show(length: 1)))
    }

    private static func percentile(_ values: [Duration], _ p: Double) -> Duration {
        guard !values.isEmpty else { return .zero }
        let sorted = values.sorted()
        return sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * p))]
    }

    private static func stats(_ values: [Duration]) -> String {
        guard !values.isEmpty else { return "n/a" }
        let mean = values.reduce(Duration.zero, +) / values.count
        return "mean \(ms(mean)), median \(ms(percentile(values, 0.5))), p95 \(ms(percentile(values, 0.95))), max \(ms(values.max()!))"
    }

    /// Typing here doesn't come from a key event, so nothing ends the event's undo group (which is when NSDocument
    /// counts the change). An application-defined event stands in for the keystroke's end.
    private static func mouse(_ type: NSEvent.EventType, _ point: NSPoint, in editor: MarkdownEditor) -> NSEvent? {
        NSEvent.mouseEvent(with: type, location: editor.textView.convert(point, to: nil), modifierFlags: [],
                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: editor.textView.window?.windowNumber ?? 0,
                           context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
    }

    private static func postMouse(_ type: NSEvent.EventType, _ point: NSPoint, in editor: MarkdownEditor) {
        if let event = mouse(type, point, in: editor) { NSApp.postEvent(event, atStart: false) }
    }

    /// A press, drags and a release, sent to whichever view is under the press.
    private static func drag(from start: NSPoint, to points: [NSPoint], in editor: MarkdownEditor) {
        // Nothing left over from an earlier press.
        NSApp.discardEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp], before: nil)
        for point in points { postMouse(.leftMouseDragged, point, in: editor) }
        postMouse(.leftMouseUp, points.last ?? start, in: editor)
        guard let press = mouse(.leftMouseDown, start, in: editor), let content = editor.textView.window?.contentView else { return }
        let view = content.hitTest(content.superview?.convert(press.locationInWindow, from: nil) ?? press.locationInWindow)
        (view ?? editor.textView).mouseDown(with: press)
    }

    /// A press and release at a point of `view`, sent through its window.
    private static func click(_ view: NSView, _ point: NSPoint) {
        guard let window = view.window else { return }
        let location = view.convert(point, to: nil)
        func event(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        }
        guard let down = event(.leftMouseDown), let up = event(.leftMouseUp) else { return }
        NSApp.discardEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp], before: nil)
        NSApp.postEvent(up, atStart: false)
        // The test app is never active, and a list ignores a click that would only bring its window forward.
        guard let key = class_getInstanceMethod(NSWindow.self, #selector(getter: NSWindow.isKeyWindow)) else { return }
        let yes: @convention(block) (AnyObject) -> Bool = { _ in true }
        let original = method_setImplementation(key, imp_implementationWithBlock(yes))
        defer { method_setImplementation(key, original) }
        window.sendEvent(down)
    }

    private static func endEvent() {
        if let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                          windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) {
            NSApp.postEvent(event, atStart: false)
        }
    }

    /// Appends without file coordination, as a shell's `>>` does.
    private static func appendLine(_ line: String, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(line.utf8))
        try handle.close()
    }

    /// Polls `condition` every 20 ms until it holds or `limit` passes; returns how long it took.
    @discardableResult
    private static func waitUntil(_ limit: Duration, _ condition: () -> Bool) async -> Duration {
        let start = ContinuousClock.now
        while !condition(), ContinuousClock.now - start < limit {
            try? await Task.sleep(for: .milliseconds(20))
        }
        return ContinuousClock.now - start
    }

    private static func save(_ document: NSDocument) async throws {
        guard let url = document.fileURL, let type = document.fileType else { return }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            document.save(to: url, ofType: type, for: .saveOperation) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }

    private static func sample(_ name: String) -> URL? {
        let base = (name as NSString).deletingPathExtension
        if let url = Bundle.main.url(forResource: base, withExtension: "md", subdirectory: "SelfTest") { return url }
        // `swift run` from the package folder.
        let local = URL(fileURLWithPath: "Tests/Fixtures").appending(path: name)
        return FileManager.default.fileExists(atPath: local.path) ? local : nil
    }

    /// A performance target (brief good-means 1). Printed as GATE MET / GATE MISSED and counted apart from the
    /// functional checks: a missed target is a finding for the owner, not a broken build.
    private static func gate(_ name: String, _ ok: Bool, _ detail: String = "") {
        gates += 1
        if !ok { gatesMissed += 1 }
        print("GATE \(ok ? "MET" : "MISSED") \(name)\(detail.isEmpty ? "" : " (\(detail))")")
    }

    private static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        checks += 1
        if !ok { failures += 1 }
        print("\(ok ? "PASS" : "FAIL") \(name)\(detail.isEmpty ? "" : " (\(detail))")")
    }
}
