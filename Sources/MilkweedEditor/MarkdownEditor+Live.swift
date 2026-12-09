import AppKit
import MilkweedCore

// Live editing: the caret and selection never rest inside a hidden marker, arrow keys step over hidden markers as
// one unit, deleting never leaves half a construct, the presets and inline styles edit the Markdown as one named
// undo step each, and ⌘Z right after typing completes a construct shows its characters again. See LiveStyle.swift
// for how markers are hidden.

private let syntaxCharacters: Set<String> = ["*", "_", "`", "~", "[", "]", "(", ")"]

extension MarkdownEditor {
    var isLive: Bool { mode == .live && tree != nil }

    // MARK: Hidden runs

    private var text: NSString { storage.mutableString }

    /// The `LivePresentation.Edge` of the hidden character at `i`, or nil when it shows.
    func hiddenEdge(_ i: Int) -> Int? {
        guard i >= 0, i < storage.length else { return nil }
        return storage.attribute(.milkweedHidden, at: i, effectiveRange: nil) as? Int
    }

    /// The positions that look the same as `p`: every character between them is hidden.
    func slot(_ p: Int) -> (start: Int, end: Int) {
        var a = p, b = p
        while a > 0, hiddenEdge(a - 1) != nil { a -= 1 }
        while b < storage.length, hiddenEdge(b) != nil { b += 1 }
        return (a, b)
    }

    public func isStrictlyInsideHidden(_ p: Int) -> Bool {
        guard let before = hiddenEdge(p - 1) else { return false }
        return hiddenEdge(p) == before
    }

    private func isBreak(_ i: Int) -> Bool {
        guard i >= 0, i < storage.length else { return false }
        let c = text.character(at: i)
        return c == 10 || c == 13
    }

    /// Where the caret rests among positions that look the same: after line prefixes, before opening markers,
    /// after closing markers (so typing next to a styled word is plain), but before a hidden line end.
    func restingPosition(_ p: Int) -> Int {
        let (a, b) = slot(p)
        guard a < b else { return p }
        var q = a
        for i in a..<b where hiddenEdge(i) == LivePresentation.Edge.prefix.rawValue { q = i + 1 }
        var j = q, crossesBreak = false
        while j < b, hiddenEdge(j) == LivePresentation.Edge.trailing.rawValue {
            if isBreak(j) { crossesBreak = true }
            j += 1
        }
        return crossesBreak ? q : j
    }

    /// One visible character right or left of `p`, hidden runs crossed as part of the step.
    func step(from p: Int, left: Bool) -> Int {
        let (a, b) = slot(p)
        if left {
            guard a > 0 else { return restingPosition(p) }
            return restingPosition(text.rangeOfComposedCharacterSequence(at: a - 1).location)
        }
        guard b < storage.length else { return restingPosition(p) }
        return restingPosition(NSMaxRange(text.rangeOfComposedCharacterSequence(at: b)))
    }

    /// `p` moved out of a hidden run, if it is inside one.
    func outsideHidden(_ p: Int, left: Bool) -> Int {
        guard isStrictlyInsideHidden(p) else { return p }
        var q = p
        while isStrictlyInsideHidden(q) { q += left ? -1 : 1 }
        return q
    }

    // MARK: Selection

    func snapSelection(from old: [NSValue], to new: [NSValue]) -> [NSValue] {
        guard isLive, !textView.isPerformingEdit, new.count == 1, let o = old.first?.rangeValue else { return new }
        let n = new[0].rangeValue
        func caret(_ p: Int) -> [NSValue] { [NSValue(range: NSRange(location: p, length: 0))] }
        func range(_ a: Int, _ b: Int) -> [NSValue] { [NSValue(range: NSRange(location: min(a, b), length: abs(b - a)))] }

        if let command = textView.currentCommand {
            let name = NSStringFromSelector(command)
            let left = ["Left", "Backward", "Up", "Beginning"].contains { name.contains($0) }
            let extending = name.hasSuffix("AndModifySelection:")
            let base = name.replacingOccurrences(of: "AndModifySelection", with: "")
            let characterMove = ["moveLeft:", "moveRight:", "moveBackward:", "moveForward:"].contains(base)
            if !extending {
                if characterMove, o.length == 0, n.length == 0 { return caret(step(from: o.location, left: left)) }
                if n.length == 0 { return caret(restingPosition(outsideHidden(n.location, left: left))) }
                return range(outsideHidden(n.location, left: true), outsideHidden(NSMaxRange(n), left: false))
            }
            let anchor: Int, movingFrom: Int, movingTo: Int
            if o.length == 0 {
                anchor = o.location
                movingFrom = o.location
                movingTo = n.location == o.location ? NSMaxRange(n) : n.location
            } else if n.location != o.location, NSMaxRange(n) == NSMaxRange(o) {
                anchor = NSMaxRange(o); movingFrom = o.location; movingTo = n.location
            } else if n.location == o.location, NSMaxRange(n) != NSMaxRange(o) {
                anchor = o.location; movingFrom = NSMaxRange(o); movingTo = NSMaxRange(n)
            } else {
                return range(outsideHidden(n.location, left: true), outsideHidden(NSMaxRange(n), left: false))
            }
            let moved = characterMove ? step(from: movingFrom, left: left) : restingPosition(outsideHidden(movingTo, left: left))
            return range(anchor, moved)
        }
        if textView.isTrackingMouse {
            if n.length == 0 { return caret(restingPosition(n.location)) }
            return range(restingPosition(outsideHidden(n.location, left: true)), restingPosition(outsideHidden(NSMaxRange(n), left: false)))
        }
        // Programmatic (typing, undo, the outline): only out of a hidden run.
        if n.length == 0 { return caret(settledCaret(n.location)) }
        return range(outsideHidden(n.location, left: true), outsideHidden(NSMaxRange(n), left: false))
    }

    /// A caret inside a hidden run, or in front of a hidden line prefix (a line start), moves to where typing
    /// shows: typing at a heading's start must give `# XTitle`, not `X# Title`.
    func settledCaret(_ p: Int) -> Int {
        if isStrictlyInsideHidden(p) || hiddenEdge(p) == LivePresentation.Edge.prefix.rawValue { return restingPosition(p) }
        return p
    }

    /// After a mode change or a load: the selection out of any hidden run.
    public func settleSelection() {
        guard isLive else { return }
        let r = textView.selectedRange()
        let start = r.length == 0 ? settledCaret(r.location) : outsideHidden(r.location, left: true)
        let end = r.length == 0 ? start : outsideHidden(NSMaxRange(r), left: false)
        guard start != r.location || end != NSMaxRange(r) else { return }
        withoutSnapping { textView.setSelectedRange(NSRange(location: start, length: end - start)) }
    }

    func withoutSnapping(_ body: () -> Void) {
        let saved = textView.isPerformingEdit
        textView.isPerformingEdit = true
        body()
        textView.isPerformingEdit = saved
    }

    /// The caret changed line: pending syntax on the old line settles as plain text, and the lines around both
    /// restyle (setext underlines and bare prefixes wait for the caret to leave).
    func caretMoved() {
        guard isLive else { caretLine = nil; return }
        let selection = textView.selectedRange()
        let line = lineRange(NSRange(location: selection.location, length: 0))
        guard line != caretLine else { return }
        let old = caretLine
        caretLine = line
        pending.removeAll()
        typingPrefixLine = nil
        for r in [old, line].compactMap({ $0 }) {
            let previous = r.location > 0 ? lineRange(NSRange(location: r.location - 1, length: 0)).location : r.location
            let next = NSMaxRange(r) < storage.length ? NSMaxRange(lineRange(NSRange(location: NSMaxRange(r), length: 0))) : NSMaxRange(r)
            apply(NSRange(location: previous, length: min(storage.length, next) - previous))
        }
    }

    // MARK: Edits

    /// Keeps the reveal set and pending syntax positions on their characters through an edit.
    func shiftLiveState(editedRange: NSRange, delta: Int) {
        guard !revealed.isEmpty || !pending.isEmpty else { return }
        let oldEnd = NSMaxRange(editedRange) - delta
        revealed = Set(revealed.compactMap { span in
            if span.end <= editedRange.location { return span }
            if span.location >= oldEnd { return span.shifted(by: delta) }
            return nil
        })
        pending = pending.compactMap { p in p < editedRange.location ? p : p >= oldEnd ? p + delta : nil }
    }

    /// Called by the text view before an edit it makes for the user. Returns the edit Live makes instead, when the
    /// user's edit would cut a construct (`MarkdownFormatting.protectedEdit`); nil to let it through.
    func protect(_ range: NSRange, replacement: String, typing: Bool = true) -> (range: NSRange, replacement: String, caret: Int)? {
        guard isLive, let tree else { return nil }
        let start = outsideHidden(range.location, left: true), end = outsideHidden(NSMaxRange(range), left: false)
        let widened = TextSpan(start..<max(start, end))
        let edit = MarkdownFormatting.protectedEdit(range: widened, replacement: replacement, in: text, tree: tree)
        if typing, replacement.rangeOfCharacter(from: .newlines) == nil, !replacement.isEmpty {
            typed = (edit.range.location, replacement)
        }
        guard edit.range.nsRange != range || edit.replacement != replacement else { return nil }
        return (edit.range.nsRange, edit.replacement, edit.range.location + replacement.utf16.count)
    }

    /// Dims syntax characters just typed (`*`, `` ` ``, `[` …) while they are still plain text.
    func notePendingSyntax() {
        guard isLive, let typed else { return }
        // A character typed where everything before it on the line could be a prefix keeps that line's prefix
        // visible until the caret leaves it.
        let line = lineRange(NSRange(location: typed.location, length: 0))
        let before = text.substring(with: NSRange(location: line.location, length: max(0, typed.location - line.location))) + typed.text
        if before.unicodeScalars.allSatisfy({ Self.prefixCharacters.contains($0) }), before.contains(where: { !$0.isWhitespace }) {
            if typingPrefixLine != line.location {
                typingPrefixLine = line.location
            }
            pendingRestyleLine(typed.location)
        }
        guard syntaxCharacters.contains(typed.text) else { return }
        pending.append(typed.location)
        pendingRestyleLine(typed.location)
    }

    private static let prefixCharacters = CharacterSet(charactersIn: "#-*+>0123456789.)[]xX \t")

    private func pendingRestyleLine(_ location: Int) {
        flushRestyle()
        apply(lineRange(NSRange(location: location, length: 0)))
    }

    /// After a keystroke: if it completed a construct, ⌘Z will show its characters again.
    func noteConversion() {
        defer { typed = nil }
        guard isLive, let tree, let typed else { return }
        let end = typed.location + typed.text.utf16.count
        guard let conversion = MarkdownFormatting.conversion(endingAt: end, in: text, tree: tree) else { return }
        DispatchQueue.main.async { [weak self] in self?.registerReveal(conversion) }
    }

    /// Registers after the keystroke's own undo group has closed, so ⌘Z shows the characters before it removes
    /// the keystroke. Waits (a few ms at a time) while that group is still open.
    private func registerReveal(_ conversion: Conversion, attempts: Int = 20) {
        guard let undoManager = textView.undoManager else { return }
        if undoManager.groupingLevel > 0 {
            guard attempts > 0 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(5)) { [weak self] in
                self?.registerReveal(conversion, attempts: attempts - 1)
            }
            return
        }
        // Only the latest conversion can be shown as typed (typing `**b**` completes `*b*` first).
        if let conversionToken { undoManager.removeAllActions(withTarget: conversionToken) }
        let token = NSObject()
        conversionToken = token
        textView.breakUndoCoalescing()
        undoManager.beginUndoGrouping()
        undoManager.registerUndo(withTarget: token) { [weak self] _ in
            self?.setRevealed(conversion.spans, true, name: conversion.name, token: token)
        }
        undoManager.setActionName(conversion.name)
        undoManager.endUndoGrouping()
    }

    /// Shows (`on`) or hides again the markers of converted constructs; each is the undo of the other.
    func setRevealed(_ spans: [TextSpan], _ on: Bool, name: String, token: NSObject) {
        if on { revealed.formUnion(spans) } else { revealed.subtract(spans) }
        textView.undoManager?.registerUndo(withTarget: token) { [weak self] _ in
            self?.setRevealed(spans, !on, name: name, token: token)
        }
        textView.undoManager?.setActionName(name)
        for span in spans { apply(lineRange(span.nsRange)) }
        settleSelection()
    }

    /// Replaces text as one named undo step (“Undo Bold”), then selects `change.selection`.
    public func perform(_ change: TextChange, actionName: String) {
        guard !change.isSelectionOnly else {
            withoutSnapping { textView.setSelectedRange(change.selection.nsRange) }
            return
        }
        let undoManager = textView.undoManager
        textView.breakUndoCoalescing()
        undoManager?.beginUndoGrouping()
        textView.isPerformingEdit = true
        if textView.shouldChangeText(in: change.range.nsRange, replacementString: change.replacement) {
            storage.replaceCharacters(in: change.range.nsRange, with: change.replacement)
            textView.didChangeText()
        }
        textView.setSelectedRange(change.selection.nsRange)
        textView.isPerformingEdit = false
        undoManager?.setActionName(actionName)
        undoManager?.endUndoGrouping()
        textView.breakUndoCoalescing()
        settleSelection()
    }

    // MARK: Delete and Return

    /// Delete with an empty selection in Live. True when handled here; false lets the text view delete the
    /// character before the (possibly moved) caret, through edit protection.
    func liveDeleteBackward() -> Bool {
        guard isLive, !textView.hasMarkedText() else { return false }
        let selection = textView.selectedRange()
        guard selection.length == 0 else { return false }
        let o = selection.location
        let (a, b) = slot(o)
        if a < b {
            var prefixStart: Int?, prefixEnd: Int?
            for i in a..<b where hiddenEdge(i) == LivePresentation.Edge.prefix.rawValue {
                if prefixEnd != i { prefixStart = i }
                prefixEnd = i + 1
            }
            if let prefixStart, let prefixEnd, o >= prefixEnd {
                // At the start of a line's text: remove the line's innermost style, as Notes does.
                let first = text.character(at: prefixStart)
                if first == 96 || first == 126 {
                    if let change = MarkdownFormatting.apply(.monospaced, selection: TextSpan(location: o, length: 0), in: text, tree: tree) {
                        perform(change, actionName: BlockStyle.monospaced.name)
                    }
                } else if let change = MarkdownFormatting.removeInnermostPrefix(atLineOf: o, in: text) {
                    perform(change, actionName: "Delete")
                } else {
                    perform(TextChange(range: TextSpan(prefixStart..<prefixEnd), replacement: "", selection: TextSpan(location: prefixStart, length: 0)), actionName: "Delete")
                }
                return true
            }
            guard a > 0 else { return true }
            if a != o { withoutSnapping { textView.setSelectedRange(NSRange(location: a, length: 0)) } }
        }
        return false
    }

    /// Forward Delete with an empty selection in Live. Joining a line to a styled next line drops that line's prefix.
    func liveDeleteForward() -> Bool {
        guard isLive, !textView.hasMarkedText() else { return false }
        let selection = textView.selectedRange()
        guard selection.length == 0 else { return false }
        let (_, b) = slot(selection.location)
        guard b < storage.length else { return true }
        if isBreak(b) {
            let next = NSMaxRange(text.rangeOfComposedCharacterSequence(at: b))
            let (na, nb) = slot(next)
            var prefixEnd: Int?
            if na == next { for i in next..<nb where hiddenEdge(i) == LivePresentation.Edge.prefix.rawValue { prefixEnd = i + 1 } }
            if let prefixEnd {
                perform(TextChange(range: TextSpan(b..<prefixEnd), replacement: "", selection: TextSpan(location: b, length: 0)), actionName: "Delete")
                return true
            }
        }
        if b != selection.location { withoutSnapping { textView.setSelectedRange(NSRange(location: b, length: 0)) } }
        return false
    }

    /// Return in Live: continues or ends a list or quote. False for an ordinary line break.
    func liveNewline() -> Bool {
        guard isLive, !textView.hasMarkedText() else { return false }
        let selection = textView.selectedRange()
        guard selection.length == 0,
              let change = MarkdownFormatting.newline(at: selection.location, in: text, tree: tree, newline: textView.newline) else { return false }
        textView.breakUndoCoalescing()
        textView.isPerformingEdit = true
        if textView.shouldChangeText(in: change.range.nsRange, replacementString: change.replacement) {
            storage.replaceCharacters(in: change.range.nsRange, with: change.replacement)
            textView.didChangeText()
        }
        textView.setSelectedRange(change.selection.nsRange)
        textView.isPerformingEdit = false
        return true
    }

    // MARK: Commands

    /// Applies a preset to the selected lines, or removes it (Format menu, Aa popover, shortcuts).
    public func applyBlockStyle(_ style: BlockStyle) {
        guard let change = MarkdownFormatting.apply(style, selection: TextSpan(textView.selectedRange()), in: text, tree: tree) else { return }
        perform(change, actionName: style.name)
    }

    /// Bold, Italic, Strikethrough or Code on the selection, or off.
    public func toggleInlineStyle(_ style: InlineStyle) {
        guard let tree, let change = MarkdownFormatting.toggle(style, selection: TextSpan(textView.selectedRange()), in: text, tree: tree) else { return }
        if change.isSelectionOnly { return perform(change, actionName: style.name) }
        perform(change, actionName: style.name)
        // An empty pair (`****`) waits, dimmed, for the text typed into it.
        if change.replacement == style.delimiter + style.delimiter {
            // On a line of its own the pair parses as something else (`****` a rule, `~~~~` a code fence), which
            // Live would hide and step the caret past. Revealed, it stays as typed, with the caret inside.
            let pair = TextSpan(location: change.range.location, length: change.replacement.utf16.count)
            revealed.insert(pair)
            pending += (0..<pair.length).map { pair.location + $0 }
            apply(lineRange(NSRange(location: pair.location, length: 0)))
            withoutSnapping { textView.setSelectedRange(change.selection.nsRange) }
        }
    }

    /// The link at the selection, for the Link… sheet.
    public func linkAtSelection() -> LinkInfo? {
        guard let tree else { return nil }
        return MarkdownFormatting.link(at: TextSpan(textView.selectedRange()), in: text, tree: tree)
    }

    public func setLink(_ url: String) {
        guard let tree, let change = MarkdownFormatting.setLink(url, selection: TextSpan(textView.selectedRange()), in: text, tree: tree) else { return }
        perform(change, actionName: "Link")
    }

    public func removeLink() {
        guard let tree, let change = MarkdownFormatting.removeLink(selection: TextSpan(textView.selectedRange()), in: text, tree: tree) else { return }
        perform(change, actionName: "Remove Link")
    }

    /// Toggles the checkbox of the task item on the line holding `location`.
    @discardableResult
    public func toggleTask(at location: Int) -> Bool {
        guard let tree, let change = MarkdownFormatting.toggleTask(at: location, selection: TextSpan(textView.selectedRange()), in: text, tree: tree) else { return false }
        perform(change, actionName: change.replacement == "x" ? "Check" : "Uncheck")
        return true
    }

    /// Link… (⌘K): a sheet asking for the URL; Remove Link when the selection is in one.
    public func showLinkSheet() {
        guard let window = textView.window, tree != nil else { return }
        let existing = linkAtSelection()
        let alert = NSAlert()
        alert.messageText = existing == nil ? "Add Link" : "Edit Link"
        alert.informativeText = existing == nil ? "Enter the address the selected text links to." : "Change the address “\(existing!.text)” links to."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.placeholderString = "https://"
        field.stringValue = existing?.url ?? ""
        alert.accessoryView = field
        alert.addButton(withTitle: existing == nil ? "Add Link" : "Update Link")
        alert.addButton(withTitle: "Cancel")
        if existing != nil { alert.addButton(withTitle: "Remove Link") }
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard let self else { return }
                if response == .alertFirstButtonReturn { self.setLink(field.stringValue) }
                else if response == .alertThirdButtonReturn { self.removeLink() }
                window.makeFirstResponder(self.textView)
            }
        }
    }

    // MARK: Pointer

    /// The link destination under `point` (view coordinates), for ⌘-click, as written.
    func linkDestination(at point: NSPoint) -> String? {
        let index = textView.characterIndexForInsertion(at: point)
        for i in [index, index - 1] where i >= 0 && i < storage.length {
            if let url = storage.attribute(.milkweedLink, at: i, effectiveRange: nil) as? String { return url }
        }
        return nil
    }

    /// Follows a link the user ⌘-clicked. `#anchor` scrolls to the heading with that `id`; web and mail links open
    /// in their apps; a Markdown file opens in Milkweed; any other local file is shown in the Finder, never
    /// opened, so a link can't launch an app or script. Other schemes are refused with a beep.
    func follow(_ destination: String) {
        if destination.hasPrefix("#") {
            let fragment = String(destination.dropFirst()).removingPercentEncoding ?? String(destination.dropFirst())
            guard let tree else { return }
            var ids = HTMLRenderer.HeadingIDs()
            for item in tree.outline where ids.next(for: item.title) == fragment.lowercased() {
                reveal(item.range.location)
                return
            }
            NSSound.beep()
            return
        }
        let base = textView.window.flatMap { NSDocumentController.shared.document(for: $0)?.fileURL }
        guard let url = URL(string: destination, relativeTo: base)?.absoluteURL
                ?? URL(string: destination.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? "", relativeTo: base)?.absoluteURL
        else { NSSound.beep(); return }
        switch LinkPolicy.action(for: url) {
        case .open: NSWorkspace.shared.open(url)
        case .openDocument:
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
                if error != nil { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
        case .showInFinder: NSWorkspace.shared.activateFileViewerSelecting([url])
        case .refuse: NSSound.beep()
        }
    }

    /// Toggles a checkbox if `point` (view coordinates) is on one.
    func toggleCheckbox(at point: NSPoint) -> Bool {
        guard isLive, let textLayout = textView.textLayoutManager else { return false }
        let origin = textView.textContainerOrigin
        let local = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        guard let fragment = textLayout.textLayoutFragment(for: local) as? LiveLayoutFragment,
              var box = fragment.checkboxRect else { return false }
        box.origin.x += fragment.layoutFragmentFrame.minX
        box.origin.y += fragment.layoutFragmentFrame.minY
        guard box.insetBy(dx: -4, dy: -4).contains(local) else { return false }
        let location = contentStorage.offset(from: contentStorage.documentRange.location, to: fragment.rangeInElement.location)
        return toggleTask(at: location)
    }

    /// Copies a code block's text if `point` (view coordinates) is on its Copy button.
    func copyCodeBlock(at point: NSPoint) -> Bool {
        guard isLive, let textLayout = textView.textLayoutManager else { return false }
        let origin = textView.textContainerOrigin
        let local = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        guard let fragment = textLayout.textLayoutFragment(for: local) as? LiveLayoutFragment,
              var button = fragment.copyButtonRect else { return false }
        button.origin.x += fragment.layoutFragmentFrame.minX
        button.origin.y += fragment.layoutFragmentFrame.minY
        guard button.insetBy(dx: -4, dy: -4).contains(local) else { return false }
        let location = contentStorage.offset(from: contentStorage.documentRange.location, to: fragment.rangeInElement.location)
        return copyCodeBlock(containing: location, flash: (location, fragment.rangeInElement))
    }

    /// Copies the text of the code block holding `location` (Edit ▸ Copy Code Block, and its Copy button).
    @discardableResult
    public func copyCodeBlock(containing location: Int) -> Bool { copyCodeBlock(containing: location, flash: nil) }

    private func copyCodeBlock(containing location: Int, flash: (line: Int, range: NSTextRange)?) -> Bool {
        // The whole line counts: a list item's indent comes before the block's own range.
        let line = lineRange(NSRange(location: location, length: 0))
        guard let tree, let block = Self.codeBlock(overlapping: TextSpan(line), in: tree.nodes(touching: TextSpan(line))) else { return false }
        var code = text.substring(with: block.content.nsRange)
        // Drop the indent a list item puts before each line (the opening fence's column).
        if let fence = block.markers.first(where: { $0.kind == .codeFence }) {
            let indent = fence.range.location - text.lineRange(for: NSRange(location: fence.range.location, length: 0)).location
            if indent > 0 {
                code = code.split(separator: "\n", omittingEmptySubsequences: false).map { line in
                    var line = Substring(line)
                    var n = 0
                    while n < indent, line.first == " " || line.first == "\t" { line = line.dropFirst(); n += 1 }
                    return String(line)
                }.joined(separator: "\n")
            }
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(code.hasSuffix("\n") ? String(code.dropLast()) : code, forType: .string)
        // The tick shows on the block's first text line, where the Copy button is.
        let first = lineRange(NSRange(location: block.content.location, length: 0))
        if let flash {
            textView.flashCopied(line: flash.line, range: flash.range)
        } else if let start = contentStorage.location(contentStorage.documentRange.location, offsetBy: first.location),
           let end = contentStorage.location(start, offsetBy: first.length), let range = NSTextRange(location: start, end: end) {
            textView.flashCopied(line: first.location, range: range)
        }
        return true
    }

    /// The selection is in a code block (enables Copy Code Block).
    public var selectionIsInCodeBlock: Bool {
        guard let tree else { return false }
        let location = textView.selectedRange().location
        return Self.codeBlock(containing: location, in: tree.nodes(touching: TextSpan(location: location, length: 0))) != nil
    }

    private static func codeBlock(overlapping span: TextSpan, in nodes: [MarkdownNode]) -> MarkdownNode? {
        for node in nodes where node.range.location < span.end && span.location <= node.range.end {
            if case .codeBlock = node.kind { return node }
            if let inner = codeBlock(overlapping: span, in: node.children) { return inner }
        }
        return nil
    }

    private static func codeBlock(containing location: Int, in nodes: [MarkdownNode]) -> MarkdownNode? {
        for node in nodes where node.range.location <= location && location <= node.range.end {
            if case .codeBlock = node.kind { return node }
            if let inner = codeBlock(containing: location, in: node.children) { return inner }
        }
        return nil
    }

    // MARK: Table column handles

    struct TableEdge {
        var key: String
        /// The column after the edge (1…).
        var column: Int
        var location: Int
        var value: LiveDecoration.Value
        /// The text start's x in view coordinates.
        var originX: CGFloat
    }

    /// The table column edge within a few points of `point` (view coordinates), in Live.
    func tableEdge(at point: NSPoint) -> TableEdge? {
        guard isLive, let textLayout = textView.textLayoutManager else { return nil }
        let origin = textView.textContainerOrigin
        let local = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        guard let fragment = textLayout.textLayoutFragment(for: local) as? LiveLayoutFragment else { return nil }
        let d = fragment.decoration
        guard d.tableRow, d.tableStarts.count > 1 else { return nil }
        let padding = textLayout.textContainer?.lineFragmentPadding ?? 0
        let originX = origin.x + padding + d.textStart
        for j in 1..<d.tableStarts.count where abs(point.x - (originX + d.tableEdge(j))) <= 4 {
            let location = contentStorage.offset(from: contentStorage.documentRange.location, to: fragment.rangeInElement.location)
            return TableEdge(key: d.tableKey, column: j, location: location, value: d, originX: originX)
        }
        return nil
    }

    /// The height of the table row at `location` when it draws as a grid, or nil (self-test).
    public func tableGridRowHeight(at location: Int) -> CGFloat? {
        guard let textLayout = textView.textLayoutManager,
              let target = contentStorage.location(contentStorage.documentRange.location, offsetBy: location) else { return nil }
        var height: CGFloat?
        textLayout.enumerateTextLayoutFragments(from: target, options: [.ensuresLayout]) { fragment in
            if let live = fragment as? LiveLayoutFragment, live.decoration.tableCells != nil { height = fragment.layoutFragmentFrame.height }
            return false
        }
        return height
    }

    /// The point on a table's column edge before `column`, on the row at `location` (view coordinates; self-test).
    public func tableEdgePoint(row location: Int, column: Int) -> NSPoint? {
        guard let textLayout = textView.textLayoutManager,
              let target = contentStorage.location(contentStorage.documentRange.location, offsetBy: location) else { return nil }
        var point: NSPoint?
        textLayout.enumerateTextLayoutFragments(from: target, options: [.ensuresLayout]) { fragment in
            if let live = fragment as? LiveLayoutFragment, live.decoration.tableRow, column < live.decoration.tableStarts.count {
                let d = live.decoration
                let padding = textLayout.textContainer?.lineFragmentPadding ?? 0
                point = NSPoint(x: textView.textContainerOrigin.x + padding + d.textStart + d.tableEdge(column),
                                y: textView.textContainerOrigin.y + fragment.layoutFragmentFrame.midY)
            }
            return false
        }
        return point
    }

    /// Drags the column edge at `point` by `dx` points (self-test); a double-click when `dx` is nil. False when
    /// there's no edge there.
    public func simulateTableDrag(at point: NSPoint, by dx: CGFloat?) -> Bool {
        guard let edge = tableEdge(at: point) else { return false }
        if let dx {
            moveTableEdge(edge, by: dx, from: fractions(for: edge))
            onTableWidthsChange?(tableWidths)
        } else if let window = textView.window,
                  let down = NSEvent.mouseEvent(with: .leftMouseDown, location: textView.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                                                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 2, pressure: 1) {
            dragTableEdge(edge, with: down)
        }
        return true
    }

    /// One step of a drag: the edge `dx` points from where it started (`start`, the widths then).
    func moveTableEdge(_ edge: TableEdge, by dx: CGFloat, from start: [CGFloat]) {
        let d = edge.value
        let available = max(1, d.tableAvailable)
        let columns = d.tableStarts.count
        let minimum = max(d.tableGap * 2, 40) / available
        let lastMinimum: CGFloat = 1.0 / 8
        let gaps = d.tableGap * CGFloat(columns - 1) / available
        var widths = start
        let i = edge.column - 1
        var delta = max(dx / available, minimum - widths[i])
        if edge.column < columns - 1 {
            delta = min(delta, widths[edge.column] - minimum)
            widths[edge.column] -= delta
        } else {
            // The last column keeps at least an eighth of the width.
            let others = widths.reduce(0, +) - widths[i]
            delta = min(delta, 1 - lastMinimum - gaps - others - widths[i])
        }
        widths[i] += delta
        tableWidths[edge.key] = widths
        redrawTable(at: edge.location, restyle: true)
    }

    /// The Copy button of the code block whose first text line is at `location`, in view coordinates (self-test).
    public func copyButtonFrame(at location: Int) -> NSRect? {
        guard let textLayout = textView.textLayoutManager,
              let target = contentStorage.location(contentStorage.documentRange.location, offsetBy: location) else { return nil }
        var rect: NSRect?
        textLayout.enumerateTextLayoutFragments(from: target, options: [.ensuresLayout]) { fragment in
            if let live = fragment as? LiveLayoutFragment, var button = live.copyButtonRect {
                button.origin.x += fragment.layoutFragmentFrame.minX + textView.textContainerOrigin.x
                button.origin.y += fragment.layoutFragmentFrame.minY + textView.textContainerOrigin.y
                rect = button
            }
            return false
        }
        return rect
    }

    /// The table holding `location`, whole lines.
    func tableRange(containing location: Int) -> NSRange? {
        guard let tree else { return nil }
        var found: TextSpan?
        tree.forEachNode(touching: TextSpan(location: location, length: 0)) { node in
            if case .table = node.kind, found == nil { found = node.range }
        }
        guard let found else { return nil }
        return lineRange(found.nsRange)
    }

    /// Redraws the table's rows (hover changes, drags).
    func redrawTable(at location: Int, restyle: Bool) {
        guard let range = tableRange(containing: location) else { return }
        if restyle { apply(range) }
        guard let start = contentStorage.location(contentStorage.documentRange.location, offsetBy: range.location),
              let end = contentStorage.location(start, offsetBy: range.length),
              let textRange = NSTextRange(location: start, end: end) else { return }
        // A hover changes only what the rows draw, not their size: leave the layout alone and redraw the views
        // TextKit draws the rows' fragments into. Restyled rows are laid out again, and the viewport with them.
        textView.textLayoutManager?.invalidateRenderingAttributes(for: textRange)
        textView.textLayoutManager?.invalidateLayout(for: textRange)
        // TextKit takes the invalidated fragments off the screen: lay the viewport out again so they come back.
        textView.needsLayout = true
        textView.needsDisplay = true
    }

    /// Shows the grab handle down the hovered column edge, through every row, as a view over the text: hovering
    /// changes no layout, so it never takes the table's fragments off the screen.
    func updateEdgeHandle() {
        guard let hover = textView.hoveredTableEdge, let location = textView.hoveredTableLocation,
              let table = tableRange(containing: location), let textLayout = textView.textLayoutManager,
              let start = contentStorage.location(contentStorage.documentRange.location, offsetBy: table.location),
              let end = contentStorage.location(start, offsetBy: table.length) else {
            textView.edgeHandle?.isHidden = true
            return
        }
        var x: CGFloat?, top = CGFloat.infinity, bottom = -CGFloat.infinity
        let padding = textLayout.textContainer?.lineFragmentPadding ?? 0
        textLayout.enumerateTextLayoutFragments(from: start, options: []) { fragment in
            guard fragment.rangeInElement.location.compare(end) == .orderedAscending else { return false }
            guard let live = fragment as? LiveLayoutFragment, live.state == .layoutAvailable, live.decoration.tableRow,
                  live.decoration.tableKey == hover.key, hover.column < live.decoration.tableStarts.count else { return true }
            let d = live.decoration
            let frame = fragment.layoutFragmentFrame
            let rowHeight = fragment.textLineFragments.filter { $0.characterRange.length > 0 }.map(\.typographicBounds.maxY).max() ?? frame.height
            x = x ?? padding + d.textStart + d.tableEdge(hover.column)
            top = min(top, frame.minY)
            bottom = max(bottom, frame.minY + rowHeight)
            return true
        }
        guard let x, bottom > top else { textView.edgeHandle?.isHidden = true; return }
        let handle = textView.edgeHandle ?? {
            let view = NSView()
            view.wantsLayer = true
            textView.addSubview(view)
            textView.edgeHandle = view
            return view
        }()
        handle.layer?.backgroundColor = EditorTheme.accent.withAlphaComponent(0.7).cgColor
        let origin = textView.textContainerOrigin
        handle.frame = CGRect(x: origin.x + x - 1, y: origin.y + top, width: 2, height: bottom - top)
        handle.isHidden = false
    }

    /// The widths the table at `edge` has now, as fractions (each column but the last).
    private func fractions(for edge: TableEdge) -> [CGFloat] {
        if let set = tableWidths[edge.key], set.count == edge.value.tableStarts.count - 1 { return set }
        let d = edge.value
        return (0..<(d.tableStarts.count - 1)).map { j in
            max(0, d.tableStarts[j + 1] - d.tableStarts[j] - d.tableGap) / max(1, d.tableAvailable)
        }
    }

    /// Drags a column edge: the column before it grows or shrinks, the column after it gives or takes the
    /// difference (the last column takes whatever is left). Double-click goes back to automatic widths.
    func dragTableEdge(_ edge: TableEdge, with event: NSEvent) {
        if event.clickCount == 2 {
            tableWidths[edge.key] = nil
            onTableWidthsChange?(tableWidths)
            redrawTable(at: edge.location, restyle: true)
            return
        }
        guard let window = textView.window else { return }
        let start = fractions(for: edge)
        let startX = textView.convert(event.locationInWindow, from: nil).x
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            moveTableEdge(edge, by: textView.convert(next.locationInWindow, from: nil).x - startX, from: start)
            textView.layoutSubtreeIfNeeded()
            updateEdgeHandle()
            NSCursor.resizeLeftRight.set()
            if next.type == .leftMouseUp { break }
        }
        onTableWidthsChange?(tableWidths)
    }

    /// The checkbox frame of the task item at `location`, in view coordinates (self-test).
    public func checkboxFrame(at location: Int) -> NSRect? {
        guard let textLayout = textView.textLayoutManager,
              let target = contentStorage.location(contentStorage.documentRange.location, offsetBy: location) else { return nil }
        var rect: NSRect?
        textLayout.enumerateTextLayoutFragments(from: target, options: [.ensuresLayout]) { fragment in
            if let live = fragment as? LiveLayoutFragment, var box = live.checkboxRect {
                box.origin.x += fragment.layoutFragmentFrame.minX + textView.textContainerOrigin.x
                box.origin.y += fragment.layoutFragmentFrame.minY + textView.textContainerOrigin.y
                rect = box
            }
            return false
        }
        return rect
    }

    // MARK: Pasteboard

    /// Live's copy: the Markdown as plain text, the rendered text (markers left out) as RTF.
    func pasteboardContents(for range: NSRange) -> (markdown: String, rtf: Data?)? {
        guard isLive, let tree, range.length > 0 else { return nil }
        let markdown = MarkdownFormatting.markdown(for: TextSpan(range), in: text, tree: tree)
        let rendered = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
        var hidden: [NSRange] = []
        rendered.enumerateAttribute(.milkweedHidden, in: NSRange(location: 0, length: rendered.length)) { value, r, _ in
            if value != nil { hidden.append(r) }
        }
        for r in hidden.reversed() { rendered.deleteCharacters(in: r) }
        let all = NSRange(location: 0, length: rendered.length)
        for key in [NSAttributedString.Key.milkweedHidden, .milkweedLink, .milkweedDecoration] { rendered.removeAttribute(key, range: all) }
        let rtf = rendered.rtf(from: all, documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        return (markdown, rtf)
    }
}

// MARK: - The text view's side of Live

extension MarkdownTextView {
    override public func doCommand(by selector: Selector) {
        let saved = currentCommand
        currentCommand = selector
        super.doCommand(by: selector)
        currentCommand = saved
    }

    override public func deleteBackward(_ sender: Any?) {
        if editor?.liveDeleteBackward() == true { return }
        super.deleteBackward(sender)
    }

    override public func deleteForward(_ sender: Any?) {
        if editor?.liveDeleteForward() == true { return }
        super.deleteForward(sender)
    }

    override public func shouldChangeText(inRanges affectedRanges: [NSValue], replacementStrings: [String]?) -> Bool {
        // Undo and redo put back exactly what was there; rewriting them would break the undo stack.
        let replaying = undoManager?.isUndoing == true || undoManager?.isRedoing == true
        guard !isPerformingEdit, !replaying, let editor, affectedRanges.count == 1, let strings = replacementStrings, strings.count == 1,
              !hasMarkedText(),
              let edit = editor.protect(affectedRanges[0].rangeValue, replacement: strings[0], typing: !isPasting) else {
            return super.shouldChangeText(inRanges: affectedRanges, replacementStrings: replacementStrings)
        }
        // Live makes a different edit (one that keeps the construct whole) and tells the caller not to make its own.
        isPerformingEdit = true
        defer { isPerformingEdit = false }
        if super.shouldChangeText(inRanges: [NSValue(range: edit.range)], replacementStrings: [edit.replacement]) {
            textStorage?.replaceCharacters(in: edit.range, with: edit.replacement)
            didChangeText()
            setSelectedRange(NSRange(location: edit.caret, length: 0))
        }
        return false
    }

    override public func paste(_ sender: Any?) {
        isPasting = true
        defer { isPasting = false }
        super.paste(sender)
    }

    override public func pasteAsPlainText(_ sender: Any?) {
        isPasting = true
        defer { isPasting = false }
        super.pasteAsPlainText(sender)
    }

    override public var writablePasteboardTypes: [NSPasteboard.PasteboardType] {
        editor?.isLive == true ? [.rtf, .string] : super.writablePasteboardTypes
    }

    override public func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard let contents = editor?.pasteboardContents(for: selectedRange()) else {
            return super.writeSelection(to: pboard, types: types)
        }
        let declared = types.filter { $0 == .string || $0 == .rtf }
        pboard.declareTypes(declared.isEmpty ? [.string] : declared, owner: nil)
        pboard.setString(contents.markdown, forType: .string)
        if declared.contains(.rtf), let rtf = contents.rtf { pboard.setData(rtf, forType: .rtf) }
        return true
    }

    override public func mouseDown(with event: NSEvent) {
        if let editor, editor.isLive {
            let point = convert(event.locationInWindow, from: nil)
            if event.modifierFlags.contains(.command), let destination = editor.linkDestination(at: point) {
                editor.follow(destination)
                return
            }
            if let edge = editor.tableEdge(at: point) { editor.dragTableEdge(edge, with: event); return }
            if editor.editTableCell(at: point) { return }
            if editor.toggleCheckbox(at: point) { return }
            if editor.copyCodeBlock(at: point) { return }
        }
        isTrackingMouse = true
        super.mouseDown(with: event)
        isTrackingMouse = false
    }

    override public func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        guard let editor else { return }
        let edge = editor.tableEdge(at: convert(event.locationInWindow, from: nil))
        if edge != nil { NSCursor.resizeLeftRight.set() }
        let hover = edge.map { (key: $0.key, column: $0.column) }
        guard hover?.key != hoveredTableEdge?.key || hover?.column != hoveredTableEdge?.column else { return }
        hoveredTableEdge = hover
        hoveredTableLocation = edge?.location
        editor.updateEdgeHandle()
    }

    override public func cursorUpdate(with event: NSEvent) {
        if hoveredTableEdge != nil { NSCursor.resizeLeftRight.set(); return }
        super.cursorUpdate(with: event)
    }

    override public func menu(for event: NSEvent) -> NSMenu? {
        guard editor?.isLive == true else { return super.menu(for: event) }
        // FAMILY context-menu order: the pasteboard group, then Link…, Bold, Italic, Style ▸. No item images.
        let menu = NSMenu(title: "Text")
        menu.autoenablesItems = false
        // Own selectors: macOS 26 attaches symbols to items whose action is cut:, copy: or paste:.
        menu.addItem(withTitle: "Cut", action: #selector(milkweedCut(_:)), keyEquivalent: "").isEnabled = selectedRange().length > 0
        menu.addItem(withTitle: "Copy", action: #selector(milkweedCopy(_:)), keyEquivalent: "").isEnabled = selectedRange().length > 0
        menu.addItem(withTitle: "Paste", action: #selector(milkweedPaste(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Link…", action: #selector(milkweedLink(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Bold", action: #selector(milkweedBold(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Italic", action: #selector(milkweedItalic(_:)), keyEquivalent: "")
        let style = NSMenu(title: "Style")
        for preset in BlockStyle.allCases {
            style.addItem(withTitle: preset.name, action: Self.selector(for: preset), keyEquivalent: "")
        }
        let styleItem = NSMenuItem(title: "Style", action: nil, keyEquivalent: "")
        styleItem.submenu = style
        menu.addItem(styleItem)
        for item in menu.items { item.target = item.action == nil ? nil : self }
        for item in style.items { item.target = self }
        // macOS 26 gives Cut, Copy and Paste their symbols automatically.
        for item in menu.items + style.items { item.image = nil }
        return menu
    }

    // MARK: Format actions (Format menu, Aa popover, context menu)

    public static func selector(for style: BlockStyle) -> Selector {
        switch style {
        case .title: #selector(milkweedTitle(_:))
        case .heading: #selector(milkweedHeading(_:))
        case .subheading: #selector(milkweedSubheading(_:))
        case .body: #selector(milkweedBody(_:))
        case .monospaced: #selector(milkweedMonospaced(_:))
        case .bulletedList: #selector(milkweedBulletedList(_:))
        case .numberedList: #selector(milkweedNumberedList(_:))
        case .checklist: #selector(milkweedChecklist(_:))
        case .blockQuote: #selector(milkweedBlockQuote(_:))
        }
    }

    public static func selector(for style: InlineStyle) -> Selector {
        switch style {
        case .bold: #selector(milkweedBold(_:))
        case .italic: #selector(milkweedItalic(_:))
        case .strikethrough: #selector(milkweedStrikethrough(_:))
        case .code: #selector(milkweedCode(_:))
        }
    }

    @objc public func milkweedTitle(_ sender: Any?) { editor?.applyBlockStyle(.title) }
    @objc public func milkweedHeading(_ sender: Any?) { editor?.applyBlockStyle(.heading) }
    @objc public func milkweedSubheading(_ sender: Any?) { editor?.applyBlockStyle(.subheading) }
    @objc public func milkweedBody(_ sender: Any?) { editor?.applyBlockStyle(.body) }
    @objc public func milkweedMonospaced(_ sender: Any?) { editor?.applyBlockStyle(.monospaced) }
    @objc public func milkweedBulletedList(_ sender: Any?) { editor?.applyBlockStyle(.bulletedList) }
    @objc public func milkweedNumberedList(_ sender: Any?) { editor?.applyBlockStyle(.numberedList) }
    @objc public func milkweedChecklist(_ sender: Any?) { editor?.applyBlockStyle(.checklist) }
    @objc public func milkweedBlockQuote(_ sender: Any?) { editor?.applyBlockStyle(.blockQuote) }
    @objc public func milkweedBold(_ sender: Any?) { editor?.toggleInlineStyle(.bold) }
    @objc public func milkweedItalic(_ sender: Any?) { editor?.toggleInlineStyle(.italic) }
    @objc public func milkweedStrikethrough(_ sender: Any?) { editor?.toggleInlineStyle(.strikethrough) }
    @objc public func milkweedCode(_ sender: Any?) { editor?.toggleInlineStyle(.code) }
    @objc func milkweedCut(_ sender: Any?) { cut(sender) }
    @objc func milkweedCopy(_ sender: Any?) { copy(sender) }
    @objc func milkweedPaste(_ sender: Any?) { paste(sender) }
    @objc public func milkweedLink(_ sender: Any?) { editor?.showLinkSheet() }
    /// Format ▸ Mark as Checked: the keyboard's way to the checkbox on the caret's line.
    @objc public func milkweedToggleCheckbox(_ sender: Any?) {
        guard let editor, editor.toggleTask(at: selectedRange().location) else { NSSound.beep(); return }
    }
    /// Edit ▸ Copy Code Block: the keyboard's way to a code block's Copy button.
    @objc public func milkweedCopyCodeBlock(_ sender: Any?) {
        guard let editor, editor.copyCodeBlock(containing: selectedRange().location) else { NSSound.beep(); return }
    }
}
