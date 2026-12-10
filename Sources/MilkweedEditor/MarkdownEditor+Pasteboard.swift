import AppKit
import MilkweedCore

// Copy and paste in Formatted. Copy writes the Markdown of what is selected; paste reads Markdown, or rich text
// turned into it, and sets blocks on lines of their own.

extension MarkdownEditor {
    /// The Markdown for the page's selection, or the selected table cells.
    var copiedMarkdown: String? {
        guard isLive, let tree else { return nil }
        if let cellBlockText { return cellBlockText }
        let selection = textView.selectedRange()
        guard selection.length > 0 else { return nil }
        return MarkdownFormatting.markdown(for: TextSpan(selection), in: storage.mutableString, tree: tree)
    }

    /// Pastes `pasteboard` as Markdown, as one undo step. False when that is AppKit's to do: Source mode, or no text.
    @discardableResult
    public func paste(from pasteboard: NSPasteboard) -> Bool {
        guard isLive, tree != nil, let markdown = Self.markdown(on: pasteboard) else { return false }
        if cellBlock != nil, !replaceCells() { return false }
        if let cellSession {
            pasteIntoCell(markdown, plain: pasteboard.string(forType: .string), session: cellSession)
            return true
        }
        guard let tree else { return false }
        let selection = textView.selectedRange()
        switch MarkdownFormatting.paste(markdown, over: TextSpan(selection), in: storage.mutableString, tree: tree, newline: textView.newline) {
        case .blocks(let change):
            perform(change, actionName: "Paste")
        case .inline(let string):
            let edit = protect(selection, replacement: string) ?? (selection, string, selection.location + string.utf16.count)
            perform(TextChange(range: TextSpan(edit.range), replacement: edit.replacement, selection: TextSpan(location: edit.caret, length: 0)),
                    actionName: "Paste")
        case nil:
            return false
        }
        textView.scrollRangeToVisible(textView.selectedRange())
        return true
    }

    /// A pasted table fills the cells from the one being edited; anything else goes into that cell as one line.
    private func pasteIntoCell(_ markdown: String, plain: String?, session: TableCellSession) {
        if let cells = MarkdownFormatting.cells(in: markdown) ?? plain.flatMap(MarkdownFormatting.cells), cells.count > 1 || cells[0].count > 1,
           let position = tablePosition, let tree {
            guard let edit = MarkdownFormatting.pasteCells(cells, at: position, in: storage.mutableString, tree: tree, newline: textView.newline) else { return }
            endCellEdit(session, caretAfterTable: false)
            perform(edit, actionName: "Paste")
            return
        }
        let line = MarkdownFormatting.singleLine(markdown)
        session.paste(line.isEmpty ? markdown.trimmingCharacters(in: .whitespacesAndNewlines) : line)
    }

    /// The Markdown on a pasteboard: its plain text when that is Markdown, or else its rich text converted. Plain
    /// text otherwise, and for code copied from an editor, whose rich text is only colors.
    static func markdown(on pasteboard: NSPasteboard) -> String? {
        let plain = pasteboard.string(forType: .string)
        if let plain, MarkdownFormatting.looksLikeMarkdown(plain) { return plain }
        let fromCodeEditor = pasteboard.types?.contains { $0.rawValue.hasPrefix("vscode-") } == true
        guard !fromCodeEditor else { return plain }
        if let html = pasteboard.string(forType: .html) {
            if let markdown = richMarkdown(html) { return markdown }
        } else if let text = richText(on: pasteboard), !isCode(text),
                  let data = try? text.data(from: NSRange(location: 0, length: text.length), documentAttributes: [
                      .documentType: NSAttributedString.DocumentType.html, .characterEncoding: String.Encoding.utf8.rawValue
                  ]), let markdown = richMarkdown(String(decoding: data, as: UTF8.self)) {
            return markdown
        }
        return plain
    }

    private static func richMarkdown(_ html: String) -> String? {
        // A code editor's: lines of colored spans in one preformatted block.
        if html.contains(/<(?:div|body|span)[^>]*white-space:\s*pre[;"]/) { return nil }
        return HTMLToMarkdown.convert(html).flatMap { MarkdownFormatting.hasFormatting($0) ? $0 : nil }
    }

    private static func richText(on pasteboard: NSPasteboard) -> NSAttributedString? {
        if let data = pasteboard.data(forType: .rtf) { return NSAttributedString(rtf: data, documentAttributes: nil) }
        return pasteboard.data(forType: .rtfd).flatMap { NSAttributedString(rtfd: $0, documentAttributes: nil) }
    }

    /// Text all in a fixed-width font.
    private static func isCode(_ text: NSAttributedString) -> Bool {
        var fixed = true
        text.enumerateAttribute(.font, in: NSRange(location: 0, length: text.length)) { font, _, stop in
            if (font as? NSFont)?.isFixedPitch != true { fixed = false; stop.pointee = true }
        }
        return fixed
    }
}

extension MarkdownTextView {
    override public var writablePasteboardTypes: [NSPasteboard.PasteboardType] {
        editor?.isLive == true ? [.string] : super.writablePasteboardTypes
    }

    override public func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard let markdown = editor?.copiedMarkdown else { return super.writeSelection(to: pboard, types: types) }
        pboard.declareTypes([.string], owner: nil)
        return pboard.setString(markdown, forType: .string)
    }

    override public func copy(_ sender: Any?) {
        guard editor?.cellBlock != nil else { return super.copy(sender) }
        _ = writeSelection(to: .general, types: [.string])
    }

    override public func cut(_ sender: Any?) {
        guard let editor, editor.cellBlock != nil else { return super.cut(sender) }
        copy(sender)
        editor.clearCells()
    }

    override public func delete(_ sender: Any?) {
        if editor?.clearCells() != true { super.delete(sender) }
    }

    override public func paste(_ sender: Any?) {
        if editor?.paste(from: .general) == true { return }
        guard let editor, editor.cellBlock != nil, editor.replaceCells() else { return super.paste(sender) }
        editor.cellSession?.field.paste(sender)
    }
}
