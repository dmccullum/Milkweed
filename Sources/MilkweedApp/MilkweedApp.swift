import AppKit
import DMKit
import Observation
import MilkweedEditor
import SwiftUI

/// Milkweed is a document app: each Markdown file opens in its own window, tabbed natively.
final class MilkweedAppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        Self.migrateDefaultsFromPilcrow()
    }

    /// The app was called Pilcrow (`com.danielmccullum.Pilcrow`) before 2026-12-08. Copy its settings once (F2).
    static func migrateDefaultsFromPilcrow() {
        let defaults = UserDefaults.standard
        let doneKey = "MigratedFromPilcrow"
        guard !defaults.bool(forKey: doneKey) else { return }
        defaults.set(true, forKey: doneKey)
        guard let old = UserDefaults(suiteName: "com.danielmccullum.Pilcrow") else { return }
        for key in ["EditorFontSize", "DefaultMode", "BodyFont", "FileModes", "ExportFormat"]
        where defaults.object(forKey: key) == nil {
            if let value = old.object(forKey: key) { defaults.set(value, forKey: key) }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = true
        _ = MilkweedAppState.shared
        let arguments = ProcessInfo.processInfo.arguments
        // `--appearance dark|light`: for screenshots, without changing the system appearance.
        if let index = arguments.firstIndex(of: "--appearance"), index + 1 < arguments.count {
            NSApp.appearance = NSAppearance(named: arguments[index + 1] == "dark" ? .darkAqua : .aqua)
        }
        // `--background`: never become the active app, so test runs don't take the keyboard from whoever is typing.
        if arguments.contains("--background") { NSApp.setActivationPolicy(.prohibited) }
        if arguments.contains("--self-test") {
            Task { await SelfTest.run() }
            return
        }
        // MILKWEED_SNAPSHOT="file.md|out.png[|caret offset, or a range as 10-40]": opens the file, draws its window into a PNG and quits
        // (for checking layout without capturing the screen). An environment variable, because AppKit would try
        // to open path arguments as documents.
        if let spec = ProcessInfo.processInfo.environment["MILKWEED_SNAPSHOT"]?.split(separator: "|").map(String.init), spec.count >= 2 {
            let source = URL(fileURLWithPath: spec[0]), out = URL(fileURLWithPath: spec[1])
            let ends = spec.count > 2 ? spec[2].split(separator: "-").compactMap { Int($0) } : []
            let selection = ends.first.map { NSRange(location: $0, length: max(0, (ends.last ?? $0) - $0)) }
            Task {
                do { try await Self.snapshot(source, to: out, selection: selection) } catch { print("SNAPSHOT_FAILED \(error)") }
                exit(0)
            }
            return
        }
        // Launched on its own (not by opening a file): show the Open panel, like TextEdit.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            if NSDocumentController.shared.documents.isEmpty && !arguments.contains("--no-open-panel") {
                NSDocumentController.shared.openDocument(nil)
            }
        }
    }

    private static func snapshot(_ source: URL, to out: URL, selection: NSRange?) async throws {
        let (opened, _) = try await NSDocumentController.shared.openDocument(withContentsOf: source, display: true)
        if let selection, let editor = (opened as? MarkdownDocument)?.editor { editor.textView.setSelectedRange(selection) }
        try await Task.sleep(for: .seconds(1.5))
        if ProcessInfo.processInfo.environment["MILKWEED_SNAPSHOT_SCREEN"] != nil, let window = (opened as? MarkdownDocument)?.editor?.textView.window {
            // What the screen shows (TextKit's own drawing of the viewport), not a fresh draw of the view.
            let capture = Process()
            capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            capture.arguments = ["-x", "-o", "-l", String(window.windowNumber), out.path]
            try capture.run()
            capture.waitUntilExit()
            print("SNAPSHOT_WRITTEN \(out.path)")
            return
        }
        guard let view = (opened as? MarkdownDocument)?.editor?.textView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.visibleRect) else { print("SNAPSHOT_FAILED no editor"); return }
        view.cacheDisplay(in: view.visibleRect, to: rep)
        try rep.representation(using: .png, properties: [:])?.write(to: out)
        print("SNAPSHOT_WRITTEN \(out.path)")
    }

    /// Back from another app (a `git pull`, a shell edit): reload unedited documents whose files changed.
    func applicationDidBecomeActive(_ notification: Notification) {
        for case let document as MarkdownDocument in NSDocumentController.shared.documents { document.reloadIfChangedOnDisk() }
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Clicking the Dock icon with no windows open shows the Open panel.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { NSDocumentController.shared.openDocument(nil) }
        return false
    }
}

/// The document in front, for the menu bar.
@Observable
final class MilkweedAppState {
    static let shared = MilkweedAppState()
    private(set) var document: MarkdownDocument?
    private(set) var isEdited = false
    private(set) var mode: EditorMode?
    private(set) var isSidebarShown = false
    private(set) var isEditingCell = false
    /// Bumped whenever Open Recent may have changed.
    private(set) var recentsToken = 0

    private init() {
        for name in [NSWindow.didBecomeMainNotification, NSWindow.willCloseNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                // A closing window is still main until it has gone, so look again afterwards.
                DispatchQueue.main.async { MainActor.assumeIsolated { MilkweedAppState.shared.refresh() } }
            }
        }
    }

    func refresh() {
        let front = NSApp.mainWindow.flatMap { NSDocumentController.shared.document(for: $0) } as? MarkdownDocument
        if front !== document { document = front }
        if (front?.isDocumentEdited ?? false) != isEdited { isEdited.toggle() }
        if front?.mode != mode { mode = front?.mode }
        if (front?.isSidebarShown ?? false) != isSidebarShown { isSidebarShown.toggle() }
        cellEditChanged()
        // Open Recent changes when a document opens, closes or is saved somewhere new, not on every edit or
        // sidebar drag, so the menu isn't rebuilt for those.
        let urls = NSDocumentController.shared.recentDocumentURLs
        if urls != recentURLs { recentURLs = urls; recentsToken += 1 }
    }

    /// A table cell was opened or closed (turns Format ▸ Table on and off).
    func cellEditChanged() {
        let editing = document?.editor?.isEditingCell ?? false
        if editing != isEditingCell { isEditingCell = editing }
    }

    private var recentURLs: [URL] = []
}

@main
struct MilkweedApp: App {
    @NSApplicationDelegateAdaptor(MilkweedAppDelegate.self) private var appDelegate

    var body: some Scene {
        // First scene: it carries the standard menus (App, Edit's pasteboard group, Window). AboutScene removes its own.
        Settings {
            SettingsView()
        }
        // Milkweed opens documents, never a settings or About window, at launch.
        .defaultLaunchBehavior(.suppressed)
        .commands {
            AboutCommands(appName: "Milkweed")
            FamilyHelpCommands(
                appName: "Milkweed",
                help: URL(string: "https://github.com/dmccullum/Milkweed")!,
                reportIssue: URL(string: "https://github.com/dmccullum/Milkweed/issues/new")
            )
            UndoCommands()
            FileCommands(app: MilkweedAppState.shared)
            ViewCommands(app: MilkweedAppState.shared)
            FormatCommands(app: MilkweedAppState.shared)
            FindCommands()
        }

        AboutScene(
            appName: "Milkweed",
            links: AboutLinks(sourceCode: URL(string: "https://github.com/dmccullum/Milkweed"))
        ) {
            SeedDrift()
        }
        .defaultLaunchBehavior(.suppressed)
    }
}

// MARK: - Menu bar (FAMILY.md › Menus)

/// File: New / Open… / Open Recent · Close / Save / Duplicate / Rename… / Move To… / Revert to Saved · Export… ·
/// Show in Finder · Page Setup… / Print…; Edit ▸ Copy as HTML.
struct FileCommands: Commands {
    let app: MilkweedAppState

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New") { NSDocumentController.shared.newDocument(nil) }
                .keyboardShortcut("n")
            Button("Open…") { NSDocumentController.shared.openDocument(nil) }
                .keyboardShortcut("o")
            // NSDocumentController keeps the list (Finder opens, saves, the Dock menu); DMKit's titles tell twins apart.
            Menu("Open Recent") {
                let _ = app.recentsToken
                let urls = NSDocumentController.shared.recentDocumentURLs
                let titles = RecentItems.menuTitles(for: urls)
                ForEach(Array(urls.enumerated()), id: \.element) { index, url in
                    Button(titles[index]) { open(url) }
                }
                if !urls.isEmpty { Divider() }
                Button("Clear Menu") {
                    NSDocumentController.shared.clearRecentDocuments(nil)
                    app.refresh()
                }
                .disabled(urls.isEmpty)
            }
        }

        CommandGroup(after: .saveItem) {
            Button("Save") { send("saveDocument:") }
                .keyboardShortcut("s")
                .disabled(app.document == nil)
            Button("Duplicate") { send("duplicateDocument:") }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(app.document == nil)
            Button("Rename…") { send("renameDocument:") }
                .disabled(app.document?.fileURL == nil)
            Button("Move To…") { send("moveDocument:") }
                .disabled(app.document?.fileURL == nil)
            Button("Revert to Saved") { send("revertDocumentToSaved:") }
                .disabled(!app.isEdited || app.document?.fileURL == nil)
            Divider()
            Button("Export…") { app.document?.exportDocument(nil) }
                .keyboardShortcut("e")
                .disabled(app.document == nil)
            Divider()
            Button("Show in Finder") {
                if let url = app.document?.fileURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(app.document?.fileURL == nil)
        }

        // Print C: the same pages as Export ▸ PDF, through the system print sheet (F10).
        CommandGroup(replacing: .printItem) {
            Button("Page Setup…") { app.document?.runPageLayout(nil) }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(app.document == nil)
            Button("Print…") { app.document?.printDocument(nil) }
                .keyboardShortcut("p")
                .disabled(app.document == nil)
        }

        // Edit ▸ Copy as HTML, after the pasteboard group. No shortcut: ⌥⌘C and ⇧⌘C mean Copy Style and Copy
        // Settings in the family's shortcut map.
        CommandGroup(after: .pasteboard) {
            Button("Copy as HTML") { app.document?.copyAsHTML() }
                .disabled(app.document == nil)
            // The keyboard's way to a code block's Copy button (and VoiceOver's: the button is drawn, not a view).
            Button("Copy Code Block") {
                NSApp.sendAction(#selector(MarkdownTextView.milkweedCopyCodeBlock(_:)), to: app.document?.editor?.textView, from: nil)
            }
            .disabled(app.document == nil)
        }
    }

    private func send(_ action: String) {
        NSApp.sendAction(NSSelectorFromString(action), to: nil, from: nil)
    }

    private func open(_ url: URL) {
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
            if let error { NSApp.presentError(error) }
            MainActor.assumeIsolated { MilkweedAppState.shared.refresh() }
        }
    }
}

/// View: Live ⌘1, Source ⌘2 (DESIGN › Modes), Show/Hide Sidebar ⌃⌘S (FAMILY shortcut map).
struct ViewCommands: Commands {
    let app: MilkweedAppState

    var body: some Commands {
        CommandGroup(replacing: .sidebar) {
            Toggle("Formatted", isOn: binding(.live))
                .keyboardShortcut("1")
                .disabled(app.document == nil)
            Toggle("Source", isOn: binding(.source))
                .keyboardShortcut("2")
                .disabled(app.document == nil)
            Divider()
            Button(app.isSidebarShown ? "Hide Sidebar" : "Show Sidebar") { app.document?.toggleSidebar() }
                .keyboardShortcut("s", modifiers: [.control, .command])
                .disabled(app.document == nil)
        }
    }

    private func binding(_ mode: EditorMode) -> Binding<Bool> {
        Binding(get: { app.mode == mode }, set: { on in if on { app.document?.setMode(mode) } })
    }
}

/// Edit › Find, driving the text view's find bar. Replaces TextEditingCommands so ⌘E stays free for Export (FAMILY
/// shortcut map); Use Selection for Find has no shortcut.
struct FindCommands: Commands {
    var body: some Commands {
        CommandGroup(replacing: .textEditing) {
            Menu("Find") {
                Button("Find…") { perform(.showFindInterface) }
                    .keyboardShortcut("f")
                Button("Find and Replace…") { perform(.showReplaceInterface) }
                    .keyboardShortcut("f", modifiers: [.option, .command])
                Button("Find Next") { perform(.nextMatch) }
                    .keyboardShortcut("g")
                Button("Find Previous") { perform(.previousMatch) }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
                Button("Use Selection for Find") { perform(.setSearchString) }
                Button("Jump to Selection") { NSApp.sendAction(#selector(NSText.centerSelectionInVisibleArea(_:)), to: nil, from: nil) }
                    .keyboardShortcut("j")
            }
        }
    }

    /// NSTextView reads the find action from the sender's tag.
    private func perform(_ action: NSTextFinder.Action) {
        let sender = NSMenuItem()
        sender.tag = action.rawValue
        NSApp.sendAction(#selector(NSResponder.performTextFinderAction(_:)), to: nil, from: sender)
    }
}
