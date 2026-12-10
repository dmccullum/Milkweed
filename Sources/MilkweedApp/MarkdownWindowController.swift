import AppKit
import DMKit
import MilkweedEditor
import SwiftUI

/// One document window: the outline sidebar and the editor in a split view, under a system toolbar holding the
/// sidebar toggle, the Aa styles button, the Live/Source control and Share (DESIGN › Window).
final class MarkdownWindowController: NSWindowController, NSToolbarDelegate, NSSharingServicePickerToolbarItemDelegate {
    let editor: MarkdownEditor
    let outline = OutlineModel()
    var onModeChange: ((EditorMode) -> Void)?

    private let split = DocumentSplitViewController()
    private let sidebarItem: NSSplitViewItem
    let sidebar: OutlineSidebarController
    private var modeGroup: NSToolbarItemGroup?
    private var mode: EditorMode
    /// The sidebar is shown on its own once, when the first parse finds two or more headings (DESIGN › Window).
    private var decidedSidebar = false

    init(editor: MarkdownEditor, mode: EditorMode) {
        self.editor = editor
        self.mode = mode
        sidebar = OutlineSidebarController(model: outline, reveal: { [weak editor] in editor?.reveal($0) },
                                           focusText: { [weak editor] in editor?.textView.window?.makeFirstResponder(editor?.textView) })
        sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = 180
        sidebarItem.maximumThickness = 340
        sidebarItem.canCollapse = true
        sidebarItem.isCollapsed = true

        let content = NSViewController()
        let status = StatusModel()
        let statusHost = NSHostingView(rootView: StatusOverlay(model: status))
        self.status = status
        self.statusHost = statusHost
        let container = NSView()
        editor.scrollView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(editor.scrollView)
        statusHost.translatesAutoresizingMaskIntoConstraints = false
        statusHost.sizingOptions = [.intrinsicContentSize]
        statusHost.isHidden = true
        container.addSubview(statusHost)
        NSLayoutConstraint.activate([
            editor.scrollView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            editor.scrollView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            editor.scrollView.topAnchor.constraint(equalTo: container.topAnchor),
            editor.scrollView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            statusHost.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            statusHost.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        content.view = container
        let contentItem = NSSplitViewItem(viewController: content)
        contentItem.minimumThickness = 320
        split.addSplitViewItem(sidebarItem)
        split.addSplitViewItem(contentItem)

        let window = NSWindow(contentViewController: split)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.toolbarStyle = .unified
        window.tabbingIdentifier = milkweedTabbingIdentifier
        window.tabbingMode = .automatic
        window.setContentSize(NSSize(width: 980, height: 860))
        window.contentMinSize = NSSize(width: 420, height: 240)
        window.initialFirstResponder = editor.textView
        super.init(window: window)
        shouldCascadeWindows = true

        let toolbar = NSToolbar(identifier: "MilkweedDocument")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar

        split.onSidebarChange = { MilkweedAppState.shared.refresh() }
        editor.onOutlineChange = { [weak self] items in
            guard let self else { return }
            outline.update(items)
            if !decidedSidebar {
                decidedSidebar = true
                if outline.rows.count >= 2 { split.expandSidebar() }
                MilkweedAppState.shared.refresh()
            }
        }
        editor.onCellEditChange = { MilkweedAppState.shared.cellEditChanged() }
        editor.onSelectionChange = { [weak self] location in self?.outline.caretMoved(to: location) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: Status

    private let status: StatusModel
    private let statusHost: NSHostingView<StatusOverlay>
    private var statusDismissal: Task<Void, Never>?

    /// A status capsule over the bottom of the editor (F12), read out by VoiceOver. One with an action stays
    /// a little longer so there's time to use it.
    func showStatus(_ message: StatusMessage) {
        status.message = message
        statusHost.isHidden = false
        AccessibilityNotification.Announcement(message.text).post()
        statusDismissal?.cancel()
        let duration = message.displayDuration + (message.action == nil ? 0 : 4)
        statusDismissal = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled, let self, self.status.message?.id == message.id else { return }
            self.status.message = nil
            try? await Task.sleep(for: .seconds(0.4))
            if self.status.message == nil { self.statusHost.isHidden = true }
        }
    }

    // MARK: Sidebar

    var isSidebarShown: Bool { !sidebarItem.isCollapsed }

    func toggleSidebar() {
        split.toggleSidebar(nil)
    }

    // MARK: Mode

    func showMode(_ mode: EditorMode) {
        self.mode = mode
        modeGroup?.selectedIndex = mode == .live ? 0 : 1
    }

    @objc private func modeSegmentChanged(_ sender: NSToolbarItemGroup) {
        onModeChange?(sender.selectedIndex == 0 ? .live : .source)
    }

    /// Aa: the preset styles and B / I / S / Code / Link in a popover (Live variant A). The same commands are in
    /// the Format menu.
    @objc func showStyles(_ sender: NSToolbarItem) {
        if let stylesPopover, stylesPopover.isShown { stylesPopover.close(); return }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: StylePopover(textView: editor.textView))
        popover.show(relativeTo: sender)
        stylesPopover = popover
    }

    @objc func insertTable(_ sender: Any?) { editor.insertTable() }

    /// The tab bar's + button: a new untitled document in a tab of this window.
    override func newWindowForTab(_ sender: Any?) {
        guard let window,
              let document = try? NSDocumentController.shared.openUntitledDocumentAndDisplay(false) else { return }
        document.makeWindowControllers()
        guard let newWindow = document.windowControllers.first?.window else { return }
        window.addTabbedWindow(newWindow, ordered: .above)
        newWindow.makeKeyAndOrderFront(nil)
    }

    // MARK: NSToolbarDelegate

    private static let modeItem = NSToolbarItem.Identifier("mode")
    static let stylesItem = NSToolbarItem.Identifier("styles")
    private static let tableItem = NSToolbarItem.Identifier("table")
    private var stylesPopover: NSPopover?
    private static let shareItem = NSToolbarItem.Identifier("share")

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        // The sidebar toggle sits at the sidebar's trailing edge, as in Notes, Mail and Reminders on macOS 26.
        [.flexibleSpace, .toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace, Self.stylesItem, Self.tableItem, Self.modeItem, Self.shareItem]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch identifier {
        case Self.modeItem:
            let group = NSToolbarItemGroup(itemIdentifier: identifier, titles: ["Formatted", "Source"], selectionMode: .selectOne,
                                           labels: ["Formatted", "Source"], target: self, action: #selector(modeSegmentChanged(_:)))
            group.label = "Mode"
            group.toolTip = "Formatted ⌘1 · Source ⌘2"
            group.controlRepresentation = .expanded
            group.selectedIndex = mode == .live ? 0 : 1
            modeGroup = group
            return group
        case Self.stylesItem:
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.label = "Styles"
            item.toolTip = "Styles"
            item.image = NSImage(systemSymbolName: "textformat", accessibilityDescription: "Styles")
            item.target = self
            item.action = #selector(showStyles(_:))
            item.isBordered = true
            return item
        case Self.tableItem:
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.label = "Table"
            item.toolTip = "Insert Table ⌥⌘T"
            item.image = NSImage(systemSymbolName: "tablecells", accessibilityDescription: "Insert Table")
            item.target = self
            item.action = #selector(insertTable(_:))
            item.isBordered = true
            return item
        case Self.shareItem:
            let item = NSSharingServicePickerToolbarItem(itemIdentifier: identifier)
            item.label = "Share"
            item.delegate = self
            return item
        default:
            return nil
        }
    }

    // MARK: NSSharingServicePickerToolbarItemDelegate

    /// The saved file when there is one, otherwise the text.
    func items(for pickerToolbarItem: NSSharingServicePickerToolbarItem) -> [Any] {
        if let url = (document as? NSDocument)?.fileURL { return [url] }
        return [editor.string]
    }
}

/// Tells the window when the sidebar opens or closes, however that happened (toolbar, menu, drag).
final class DocumentSplitViewController: NSSplitViewController {
    var onSidebarChange: (() -> Void)?
    /// The sidebar's width the first time it opens; after that it keeps whatever width it was dragged to.
    static let defaultSidebarWidth: CGFloat = 230
    private var hasOpenedSidebar = false

    override func toggleSidebar(_ sender: Any?) {
        guard let sidebar = splitViewItems.first, sidebar.isCollapsed, !hasOpenedSidebar else { return super.toggleSidebar(sender) }
        expandSidebar()
    }

    func expandSidebar() {
        guard let sidebar = splitViewItems.first, sidebar.isCollapsed else { return }
        sidebar.isCollapsed = false
        if !hasOpenedSidebar {
            hasOpenedSidebar = true
            splitView.setPosition(Self.defaultSidebarWidth, ofDividerAt: 0)
        }
    }

    override func splitViewDidResizeSubviews(_ notification: Notification) {
        super.splitViewDidResizeSubviews(notification)
        onSidebarChange?()
    }
}

@Observable
final class StatusModel {
    var message: StatusMessage?
}

/// The window's status capsule (DMKit's), bottom centre over the editor.
struct StatusOverlay: View {
    let model: StatusModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let message = model.message {
                StatusCapsuleView(status: message) {
                    message.action?.perform()
                    model.message = nil
                }
                // Its action is accent-coloured text, which needs the bright Moss in dark mode.
                .accentColor(Color(nsColor: NSColor(named: "Moss") ?? .controlAccentColor))
                .id(message.id)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(DMLayout.overlayMargin)
        .animation(reduceMotion ? nil : .smooth, value: model.message?.id)
    }
}
