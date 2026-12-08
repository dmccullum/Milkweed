import AppKit
import OSLog
import MilkweedCore
import MilkweedEditor

/// Every Milkweed window shares one tabbing identifier, so Window › Merge All Windows joins them.
let milkweedTabbingIdentifier = "com.danielmccullum.Milkweed.document"

let documentLog = Logger(subsystem: "com.danielmccullum.Milkweed", category: "document")

/// One Markdown (or plain text) file in one window. Autosaves in place. When another app changes the file, an
/// unedited document reloads silently in place (`revert(toContentsOf:ofType:)`); one with unsaved edits gets
/// NSDocument's standard conflict handling.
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
            if let editor { markdown.text = editor.string }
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
    private lazy var watcher = FileWatcher { [weak self] in self?.reloadIfUnedited() }

    /// Opened, saved as, renamed or moved: watch the new file. NSDocument may set this off the main thread.
    nonisolated override var fileURL: URL? {
        didSet {
            guard fileURL != oldValue else { return }
            let old = oldValue
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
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
            MainActor.assumeIsolated { self.reloadIfUnedited() }
        }
    }

    /// Reloads in place when the file on disk differs from what this document last read or wrote and there are no
    /// unsaved edits. Called by the watcher, the file presenter and on app activation.
    func reloadIfUnedited() {
        guard let url = fileURL, let type = fileType, !isDocumentEdited, !hasUnautosavedChanges else { return }
        let onDisk = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        guard let onDisk, onDisk != fileModificationDate else { return }
        performActivity(withSynchronousWaiting: false) { done in
            MainActor.assumeIsolated {
                defer { done() }
                var coordinationError: NSError?
                var failure: Error?
                NSFileCoordinator(filePresenter: self).coordinate(readingItemAt: url, options: [], error: &coordinationError) { readURL in
                    do {
                        // Same bytes (a touch, or our own write seen late): adopt the date, keep undo.
                        if let editor = self.editor, try Data(contentsOf: readURL) == MarkdownText(text: editor.string, encoding: self.markdown.encoding).data() {
                            self.fileModificationDate = onDisk
                            return
                        }
                        try self.revert(toContentsOf: readURL, ofType: type)
                    } catch {
                        failure = error
                    }
                }
                if let error = failure ?? coordinationError {
                    documentLog.error("Couldn’t reload “\(url.lastPathComponent, privacy: .public)”: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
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
        self.editor = editor
        let controller = MarkdownWindowController(editor: editor, mode: mode)
        controller.onModeChange = { [weak self] mode in self?.setMode(mode) }
        addWindowController(controller)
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
