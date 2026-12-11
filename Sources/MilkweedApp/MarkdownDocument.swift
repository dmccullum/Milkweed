import AppKit
import DMKit
import OSLog
import MilkweedCore
import MilkweedEditor

/// Every Milkweed window shares one tabbing identifier, so Window › Merge All Windows joins them.
let milkweedTabbingIdentifier = "com.danielmccullum.Milkweed.document"

let documentLog = Logger(subsystem: "com.danielmccullum.Milkweed", category: "document")

/// One Markdown (or plain text) file in one window. Autosaves in place. When another app changes the file, an
/// unedited document reloads in place and says so with Undo; one with unsaved edits asks which version to keep.
@objc(MarkdownDocument)
final class MarkdownDocument: NSDocument {
    private(set) var markdown = MarkdownText()
    private(set) var editor: MarkdownEditor?
    /// A PDF or export is being made (Export…, Print…): a second one waits until it's done.
    var isRendering = false
    /// Counts silent reloads from disk, for the self-test.
    private(set) var reloadCount = 0

    nonisolated override class var autosavesInPlace: Bool { true }

    // MARK: Reading and writing

    nonisolated override func read(from data: Data, ofType typeName: String) throws {
        let model = try MarkdownText(data: data)
        MainActor.assumeIsolated {
            markdown = model
            if let editor {
                // Revert to Saved, or a change on disk while unedited: keep the view's place.
                editor.replaceText(with: model.text, newline: model.lineEnding.newline)
            }
        }
    }

    nonisolated override func data(ofType typeName: String) throws -> Data {
        MainActor.assumeIsolated {
            if let editor {
                editor.breakUndoCoalescing()
                markdown.text = editor.string
            }
            return markdown.data()
        }
    }

    nonisolated override func revert(toContentsOf url: URL, ofType typeName: String) throws {
        try MainActor.assumeIsolated {
            try super.revert(toContentsOf: url, ofType: typeName)
            reloadCount += 1
            documentLog.notice("Reloaded “\(url.lastPathComponent, privacy: .public)” from disk (\(self.markdown.text.utf8.count, privacy: .public) bytes)")
        }
    }

    // MARK: Changes on disk

    /// Writes that don't use file coordination (git, shells, most editors) never reach the file presenter, so a
    /// vnode watcher looks for them too.
    private lazy var watcher = FileWatcher { [weak self] in self?.reloadIfChangedOnDisk() }

    /// Opened, saved as, renamed or moved: watch the new file. NSDocument may set this off the main thread.
    nonisolated override var fileURL: URL? {
        didSet {
            guard fileURL != oldValue else { return }
            let old = oldValue
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    // A change after close() finds the watcher stopped and opens nothing.
                    self.watcher.watch(self.fileURL)
                    // Renamed or moved: the remembered mode follows. Saved for the first time: remember the mode.
                    if let old, let new = self.fileURL { EditorDefaults.moveMode(from: old, to: new) }
                    else if old == nil, self.fileURL != nil, self.mode != EditorDefaults.defaultMode {
                        EditorDefaults.setMode(self.mode, for: self.fileURL)
                    }
                }
            }
        }
    }

    /// A coordinated change by another process (iCloud, apps that use NSFileCoordinator). NSDocument's own handling
    /// stays: with unsaved edits it asks before the next save overwrites the other change.
    nonisolated override func presentedItemDidChange() {
        super.presentedItemDidChange()
        DispatchQueue.main.async {
            MainActor.assumeIsolated { self.reloadIfChangedOnDisk() }
        }
    }

    /// The file on disk changed. With no unsaved edits it reloads in place and says so in a status capsule with
    /// Undo (F12). With unsaved edits it asks: Keep My Version or Reload. Called by the watcher, the file presenter
    /// and on app activation.
    func reloadIfChangedOnDisk() {
        guard let url = fileURL, let type = fileType, !isAskingAboutDisk else { return }
        let onDisk = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        guard let onDisk, onDisk != fileModificationDate else { return }
        var coordinationError: NSError?
        var data: Data?
        NSFileCoordinator(filePresenter: self).coordinate(readingItemAt: url, options: [], error: &coordinationError) { readURL in
            data = try? Data(contentsOf: readURL)
        }
        guard let data else {
            documentLog.error("Couldn’t read “\(url.lastPathComponent, privacy: .public)” after it changed: \(coordinationError?.localizedDescription ?? "unreadable", privacy: .public)")
            return
        }
        let current = editor.map { MarkdownText(text: $0.string, encoding: markdown.encoding).data() } ?? markdown.data()
        // Same bytes (a touch, or our own write seen late): adopt the date, keep undo.
        if data == current { fileModificationDate = onDisk; return }
        if isDocumentEdited || hasUnautosavedChanges {
            askAboutDiskChange(url: url, type: type, onDisk: onDisk)
        } else {
            let previous = editor?.string
            if reload(url: url, type: type), let previous { showReloaded(undoingTo: previous) }
        }
    }

    /// An alert about a change on disk is up: further changes wait for its answer.
    private var isAskingAboutDisk = false
    /// Counts “Changed on Disk” alerts, for the self-test.
    private(set) var diskConflictCount = 0

    @discardableResult
    private func reload(url: URL, type: String) -> Bool {
        do {
            try revert(toContentsOf: url, ofType: type)
            return true
        } catch {
            documentLog.error("Couldn’t reload “\(url.lastPathComponent, privacy: .public)”: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    private func askAboutDiskChange(url: URL, type: String, onDisk: Date) {
        guard let window = windowControllers.first?.window else { return }
        isAskingAboutDisk = true
        diskConflictCount += 1
        let alert = NSAlert()
        alert.messageText = "“\(displayName ?? url.lastPathComponent)” Changed on Disk"
        alert.informativeText = "Another app changed this file while you have unsaved edits. Keep your version, or reload the version on disk and lose your edits."
        alert.addButton(withTitle: "Keep My Version")
        alert.addButton(withTitle: "Reload")
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isAskingAboutDisk = false
                if response == .alertSecondButtonReturn {
                    self.reload(url: url, type: type)
                } else {
                    // Kept: the next save writes this version over the other without asking again.
                    self.fileModificationDate = onDisk
                }
            }
        }
    }

    /// “Reloaded “<name>” from disk”, with Undo putting back the text from before the reload (as an edit, so undo brings
    /// back what it replaced).
    private func showReloaded(undoingTo previous: String) {
        guard let controller = windowControllers.first as? MarkdownWindowController else { return }
        let newline = markdown.lineEnding.newline
        controller.showStatus(StatusMessage("Reloaded “\(displayName ?? "document")” from disk", action: .init("Undo") { [weak self] in
            guard let self, let editor = self.editor else { return }
            editor.restoreText(previous, newline: newline)
        }))
    }

    override func close() {
        watcher.stop()
        if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) }
        super.close()
    }

    // MARK: Window

    /// How the document is shown. Remembered per file in the app's defaults, never in the file.
    private(set) var mode: EditorMode = EditorDefaults.defaultMode

    override func makeWindowControllers() {
        mode = EditorDefaults.mode(for: fileURL)
        let editor = MarkdownEditor(mode: mode, fontSize: EditorDefaults.fontSize, face: EditorDefaults.bodyFace)
        editor.undoManagerProvider = { [weak self] in self?.undoManager }
        editor.tableWidths = EditorDefaults.tableWidths(for: fileURL)
        editor.onTableWidthsChange = { [weak self] widths in EditorDefaults.setTableWidths(widths, for: self?.fileURL) }
        self.editor = editor
        let controller = MarkdownWindowController(editor: editor, mode: mode)
        controller.onModeChange = { [weak self] mode in self?.setMode(mode) }
        addWindowController(controller)
        // The Open panel from launch would otherwise stay behind the document it lost the race to.
        for case let panel as NSOpenPanel in NSApp.windows where panel.isVisible { panel.cancel(nil) }
        editor.load(markdown.text, newline: markdown.lineEnding.newline)
        controller.window?.makeFirstResponder(editor.textView)
        defaultsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.editor?.configure(fontSize: EditorDefaults.fontSize, face: EditorDefaults.bodyFace) }
        }
    }

    private var defaultsObserver: NSObjectProtocol?

    /// View › Live / Source and the toolbar's mode control.
    func setMode(_ newMode: EditorMode) {
        guard newMode != mode else { return }
        mode = newMode
        EditorDefaults.setMode(newMode, for: fileURL)
        editor?.configure(mode: newMode)
        (windowControllers.first as? MarkdownWindowController)?.showMode(newMode)
        MilkweedAppState.shared.refresh()
    }

    var isSidebarShown: Bool { (windowControllers.first as? MarkdownWindowController)?.isSidebarShown ?? false }

    func toggleSidebar() {
        (windowControllers.first as? MarkdownWindowController)?.toggleSidebar()
    }

    override func updateChangeCount(_ change: NSDocument.ChangeType) {
        super.updateChangeCount(change)
        MilkweedAppState.shared.refresh()
    }

    override func updateChangeCount(withToken changeCountToken: Any, for saveOperation: NSDocument.SaveOperationType) {
        super.updateChangeCount(withToken: changeCountToken, for: saveOperation)
        MilkweedAppState.shared.refresh()
    }
}
