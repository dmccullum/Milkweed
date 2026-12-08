import AppKit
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
    private var modeGroup: NSToolbarItemGroup?
    private var mode: EditorMode
    /// The sidebar is shown on its own once, when the first parse finds two or more headings (DESIGN › Window).
    private var decidedSidebar = false

    init(editor: MarkdownEditor, mode: EditorMode) {
        self.editor = editor
        self.mode = mode
        let sidebar = NSHostingController(rootView: OutlineSidebar(model: outline, reveal: { [weak editor] location in
            guard let editor else { return }
            editor.reveal(location)
            editor.textView.window?.makeFirstResponder(editor.textView)
        }))
        sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = 180
        sidebarItem.maximumThickness = 340
        sidebarItem.canCollapse = true
        sidebarItem.isCollapsed = true

        let content = NSViewController()
        content.view = editor.scrollView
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
                if outline.rows.count >= 2 { sidebarItem.isCollapsed = false }
                MilkweedAppState.shared.refresh()
            }
        }
        editor.onSelectionChange = { [weak self] location in self?.outline.caretMoved(to: location) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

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
    private var stylesPopover: NSPopover?
    private static let shareItem = NSToolbarItem.Identifier("share")

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace, Self.stylesItem, Self.modeItem, Self.shareItem]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch identifier {
        case Self.modeItem:
            let group = NSToolbarItemGroup(itemIdentifier: identifier, titles: ["Live", "Source"], selectionMode: .selectOne,
                                           labels: ["Live", "Source"], target: self, action: #selector(modeSegmentChanged(_:)))
            group.label = "Mode"
            group.toolTip = "Live ⌘1 · Source ⌘2"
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

    override func splitViewDidResizeSubviews(_ notification: Notification) {
        super.splitViewDidResizeSubviews(notification)
        onSidebarChange?()
    }
}
