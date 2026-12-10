import AppKit
import MilkweedCore

/// The headings shown in one window's sidebar, and which one holds the caret.
final class OutlineModel {
    struct Row: Hashable {
        let level: Int
        let title: String
    }

    private(set) var rows: [Row] = []
    private(set) var selection: Int?
    /// Where each row's heading starts in the text. Moves with every keystroke above it, so no callback for it.
    private(set) var starts: [Int] = []
    /// Where the caret was last; the selection follows it.
    private var caret = 0
    var onRowsChange: (() -> Void)?
    var onSelectionChange: (() -> Void)?

    /// H1 to H3 are listed (DESIGN › Window); deeper headings are not.
    func update(_ outline: [OutlineItem]) {
        let listed = outline.filter { $0.level <= 3 }
        starts = listed.map(\.range.location)
        let newRows = listed.map { Row(level: $0.level, title: $0.title) }
        if newRows != rows {
            rows = newRows
            // An index from the old rows may be past the end of the new ones.
            selection = row(at: caret)
            onRowsChange?()
            onSelectionChange?()
        } else {
            caretMoved(to: caret)
        }
    }

    /// Selects the last heading that starts at or before `location`.
    func caretMoved(to location: Int) {
        caret = location
        let index = row(at: location)
        if index != selection {
            selection = index
            onSelectionChange?()
        }
    }

    private func row(at location: Int) -> Int? {
        var lo = 0, hi = starts.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if starts[mid] <= location { lo = mid + 1 } else { hi = mid }
        }
        return lo > 0 ? lo - 1 : nil
    }

    /// For each row, the row whose section it's in: the nearest earlier heading of a higher level.
    static func parents(of rows: [Row]) -> [Int?] {
        var open: [Int] = []
        return rows.indices.map { index in
            while let last = open.last, rows[last].level >= rows[index].level { open.removeLast() }
            defer { open.append(index) }
            return open.last
        }
    }
}

/// A source list titled “Outline”: one row per heading, nested by level under disclosure triangles, with the count
/// below. A click puts the caret at the heading; the row for the caret's section is selected, or, when that row is
/// inside a collapsed section, the section's row.
final class OutlineSidebarController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate {
    private let model: OutlineModel
    private let reveal: (Int) -> Void
    /// Gives the text the keyboard.
    private let focusText: () -> Void
    let outlineView = OutlineListView()
    private let count = NSTextField(labelWithString: "")
    private let header = OutlineNode()
    /// One per row of the model, in order.
    private(set) var nodes: [OutlineNode] = []
    /// The list is being changed to match the text, so its notifications aren't the user's doing.
    private var isSyncing = false

    init(model: OutlineModel, reveal: @escaping (Int) -> Void, focusText: @escaping () -> Void) {
        self.model = model
        self.reveal = reveal
        self.focusText = focusText
        super.init(nibName: nil, bundle: nil)
        model.onRowsChange = { [weak self] in self?.rowsChanged() }
        model.onSelectionChange = { [weak self] in self?.selectCaretRow() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func loadView() {
        let column = NSTableColumn(identifier: .init("heading"))
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.autoresizesOutlineColumn = false
        outlineView.headerView = nil
        outlineView.style = .sourceList
        outlineView.floatsGroupRows = false
        outlineView.rowSizeStyle = .default
        outlineView.indentationPerLevel = 14
        outlineView.allowsEmptySelection = true
        outlineView.setAccessibilityLabel("Outline")
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.target = self
        outlineView.action = #selector(clicked(_:))
        outlineView.onReturn = { [weak self] in self?.focusText() }

        let scroll = NSScrollView()
        scroll.documentView = outlineView
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        count.font = .preferredFont(forTextStyle: .footnote)
        count.textColor = .secondaryLabelColor
        let view = NSView()
        for sub in [scroll, count] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(sub)
        }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: count.topAnchor, constant: -8),
            count.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            count.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -16),
            count.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -8),
        ])
        self.view = view
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        rowsChanged()
        selectCaretRow()
    }

    // MARK: Text to list

    private func rowsChanged() {
        guard isViewLoaded else { return }
        let rows = model.rows
        count.stringValue = rows.count == 1 ? "1 heading" : "\(rows.count) headings"
        isSyncing = true
        defer { isSyncing = false }
        if rows.map(\.level) == nodes.map(\.level) {
            // Only titles changed (typing in a heading): the rows stay.
            for (node, row) in zip(nodes, rows) where node.title != row.title {
                node.title = row.title
                outlineView.reloadItem(node)
            }
            return
        }
        // Collapsed sections stay collapsed when headings are added or removed, matched by title and level.
        var collapsed: [OutlineModel.Row: Int] = [:]
        for node in nodes where node.isCollapsed { collapsed[node.row, default: 0] += 1 }
        nodes = rows.enumerated().map { OutlineNode(index: $0.offset, row: $0.element) }
        header.children = []
        for (node, parent) in zip(nodes, OutlineModel.parents(of: rows)) {
            node.parent = parent.map { nodes[$0] }
            (node.parent ?? header).children.append(node)
        }
        for node in nodes where !node.children.isEmpty && collapsed[node.row, default: 0] > 0 {
            collapsed[node.row]! -= 1
            node.isCollapsed = true
        }
        outlineView.reloadData()
        outlineView.expandItem(header)
        // Parents come first. An expanded section inside a collapsed one is expanded when the outer one opens.
        for node in nodes where !node.children.isEmpty && !node.isCollapsed { outlineView.expandItem(node) }
    }

    private func selectCaretRow() {
        guard isViewLoaded else { return }
        isSyncing = true
        defer { isSyncing = false }
        var node = model.selection.flatMap { nodes.indices.contains($0) ? nodes[$0] : nil }
        while let hidden = node, outlineView.row(forItem: hidden) < 0 { node = hidden.parent }
        guard let node else { return outlineView.deselectAll(nil) }
        let row = outlineView.row(forItem: node)
        guard row != outlineView.selectedRow else { return }
        outlineView.selectRowIndexes([row], byExtendingSelection: false)
        outlineView.scrollRowToVisible(row)
    }

    // MARK: List to text

    /// A click, also on the row that is already selected. A click on a triangle only opens or closes its section.
    @objc private func clicked(_ sender: Any?) {
        guard let node = outlineView.item(atRow: outlineView.clickedRow) as? OutlineNode, node !== header else { return }
        show(node)
        focusText()
    }

    private func show(_ node: OutlineNode) {
        guard model.starts.indices.contains(node.index) else { return }
        reveal(model.starts[node.index])
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        // The arrow keys move through the headings and keep the keyboard here; Return goes to the text.
        guard !isSyncing, NSApp.currentEvent?.type == .keyDown,
              let node = outlineView.item(atRow: outlineView.selectedRow) as? OutlineNode else { return }
        show(node)
    }

    // MARK: Disclosure

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard !isSyncing, let node = notification.userInfo?["NSObject"] as? OutlineNode else { return }
        node.isCollapsed = true
        selectCaretRow()
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard !isSyncing, let node = notification.userInfo?["NSObject"] as? OutlineNode else { return }
        node.isCollapsed = false
        isSyncing = true
        for child in node.children where !child.children.isEmpty && !child.isCollapsed { expand(child) }
        isSyncing = false
        selectCaretRow()
    }

    private func expand(_ node: OutlineNode) {
        outlineView.expandItem(node)
        for child in node.children where !child.children.isEmpty && !child.isCollapsed { expand(child) }
    }

    // MARK: NSOutlineViewDataSource, NSOutlineViewDelegate

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = item as? OutlineNode else { return 1 }
        return node.children.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? OutlineNode)?.children[index] ?? header
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? OutlineNode).map { $0 === header || !$0.children.isEmpty } ?? false
    }

    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool { item as? OutlineNode === header }
    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool { item as? OutlineNode !== header }
    func outlineView(_ outlineView: NSOutlineView, shouldCollapseItem item: Any) -> Bool { item as? OutlineNode !== header }
    func outlineView(_ outlineView: NSOutlineView, shouldShowOutlineCellForItem item: Any) -> Bool { item as? OutlineNode !== header }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? { OutlineRowView() }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? OutlineNode else { return nil }
        let id = NSUserInterfaceItemIdentifier(node === header ? "header" : "heading")
        let cell = outlineView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? Self.makeCell(id)
        let title = node === header ? "Outline" : node.title.isEmpty ? "Untitled" : node.title
        cell.textField?.stringValue = title
        // A truncated title reads in full on hover.
        cell.toolTip = node === header ? nil : title
        return cell
    }

    private static func makeCell(_ id: NSUserInterfaceItemIdentifier) -> NSTableCellView {
        let cell = id.rawValue == "header" ? NSTableCellView() : OutlineCellView()
        cell.identifier = id
        let label = NSTextField(labelWithString: "")
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(label)
        cell.textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            label.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -2),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }
}

/// One heading in the list (or the “Outline” header, which has no row in the model).
final class OutlineNode: NSObject {
    let index: Int
    let level: Int
    var title: String
    var children: [OutlineNode] = []
    weak var parent: OutlineNode?
    var isCollapsed = false
    var row: OutlineModel.Row { OutlineModel.Row(level: level, title: title) }

    init(index: Int = -1, row: OutlineModel.Row = .init(level: 0, title: "")) {
        self.index = index
        level = row.level
        title = row.title
    }
}

final class OutlineListView: NSOutlineView {
    var onReturn: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == "\r" || event.charactersIgnoringModifiers == "\u{3}" { onReturn?() }
        else { super.keyDown(with: event) }
    }

    /// The window came to the front or left it.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for name in [NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification] {
            NotificationCenter.default.removeObserver(self, name: name, object: nil)
            if let window { NotificationCenter.default.addObserver(self, selector: #selector(mainChanged), name: name, object: window) }
        }
    }

    @objc private func mainChanged() {
        enumerateAvailableRowViews { row, _ in row.isEmphasized = false }
    }
}

/// The selected row is the caret's section, so it's drawn as active whenever its window is in front, not only
/// while the list has the keyboard (which is nearly always in the text).
final class OutlineRowView: NSTableRowView {
    override var isEmphasized: Bool {
        get { super.isEmphasized }
        set { super.isEmphasized = window?.isMainWindow ?? newValue }
    }
}

/// Text in the label colour when the row isn't filled. The list would draw it (and `labelColor` itself) in the accent,
/// which is too dark to read on the sidebar.
final class OutlineCellView: NSTableCellView {
    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { textField?.textColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : Self.text }
    }

    private static let text = NSColor(name: "MilkweedOutlineText") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 1, alpha: 0.9) : NSColor(white: 0, alpha: 0.88)
    }
}
