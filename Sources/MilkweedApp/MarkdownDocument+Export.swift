import AppKit
import PDFKit
import MilkweedCore
import MilkweedEditor
import MilkweedRender
import UniformTypeIdentifiers

/// What File ▸ Export… writes.
enum ExportFormat: String, CaseIterable {
    case pdf, html

    var title: String { self == .pdf ? "PDF" : "HTML" }
    var type: UTType { self == .pdf ? .pdf : .html }
    var pathExtension: String { self == .pdf ? "pdf" : "html" }

    static let defaultsKey = "ExportFormat"
    static var last: ExportFormat {
        get { UserDefaults.standard.string(forKey: defaultsKey).flatMap(ExportFormat.init(rawValue:)) ?? .pdf }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey) }
    }
}

/// Export, print and Copy as HTML: one renderer (MilkweedCore's `HTMLRenderer`) and one stylesheet, Print C
/// (Live's typography in the user's body face). PDF and print go through `PageRenderer` on the document's own
/// Page Setup (`printInfo`), with the page number centred at the foot of each page.
extension MarkdownDocument {
    /// The file name without its extension, for titles and exported file names.
    var exportName: String {
        let name = displayName ?? "Untitled"
        let ext = (name as NSString).pathExtension.lowercased()
        return ["md", "markdown", "mdown", "mkd", "txt"].contains(ext) ? (name as NSString).deletingPathExtension : name
    }

    var currentText: String { editor?.string ?? markdown.text }

    static var face: HTMLOptions.Face { EditorDefaults.bodyFace == .newYork ? .newYork : .sanFrancisco }

    /// The whole document as one page: the stylesheet inlined, pictures left as written (relative to the Markdown
    /// file, so they show when the HTML is saved beside it).
    func exportHTML() -> String {
        HTMLRenderer.render(currentText, options: .export(face: Self.face, title: exportName))
    }

    /// The document printed to PDF on its Page Setup paper.
    func exportPDF() async throws -> Data {
        let text = currentText
        let tree = DocumentTree(parsing: text)
        let info = printInfo
        let margins = PageMargins(top: info.topMargin, right: info.rightMargin, bottom: info.bottomMargin, left: info.leftMargin)
        let html = HTMLRenderer.render(tree: tree, text: text, options: .print(face: Self.face, title: exportName, margins: margins))
        let renderer = PageRenderer(html: html, folder: fileURL?.deletingLastPathComponent())
        defer { renderer.close() }
        return try await renderer.pdf(printInfo: printInfo, title: HTMLRenderer.title(tree: tree, text: text) ?? exportName)
    }

    func write(_ format: ExportFormat, to url: URL) async throws {
        switch format {
        case .html: try Data(exportHTML().utf8).write(to: url, options: .atomic)
        case .pdf: try await exportPDF().write(to: url, options: .atomic)
        }
    }

    // MARK: Export… (⌘E)

    /// A save sheet with a Format pop-up (PDF, HTML), named after the document (F10).
    @objc func exportDocument(_ sender: Any?) {
        guard let window = windowControllers.first?.window, !isRendering else { return }
        let panel = NSSavePanel()
        let chooser = ExportFormatChooser(panel: panel, name: exportName, format: .last)
        panel.prompt = "Export"
        panel.nameFieldLabel = "Export As:"
        panel.canSelectHiddenExtension = true
        panel.isExtensionHidden = false
        panel.accessoryView = chooser.view
        if let folder = fileURL?.deletingLastPathComponent() { panel.directoryURL = folder }
        panel.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard let self, response == .OK, let url = panel.url else { return }
                let format = chooser.format
                ExportFormat.last = format
                self.isRendering = true
                Task {
                    defer { self.isRendering = false }
                    do { try await self.write(format, to: url) } catch {
                        self.presentFailure("Couldn’t Export “\(self.exportName)”", error,
                                            advice: "Check that you can save to that folder, then choose File ▸ Export… again.")
                    }
                }
            }
        }
    }

    // MARK: Print… (⌘P)

    /// Prints the same PDF that Export makes, through the system print sheet on the document's window (F10).
    override func printDocument(_ sender: Any?) {
        printPages(settings: [:], showPanel: true)
    }

    /// Finder's File ▸ Print and AppleScript's `print` come here. The caller hears back through
    /// `document:didPrint:contextInfo:` on its delegate, as NSDocument promises.
    override func print(withSettings printSettings: [NSPrintInfo.AttributeKey: Any], showPrintPanel: Bool, delegate: Any?,
                        didPrint didPrintSelector: Selector?, contextInfo: UnsafeMutableRawPointer?) {
        let delegate = delegate as AnyObject?
        printPages(settings: printSettings, showPanel: showPrintPanel) { [weak self] success in
            guard let self, let delegate, let didPrintSelector, delegate.responds(to: didPrintSelector) else { return }
            typealias DidPrint = @convention(c) (AnyObject, Selector, NSDocument, Bool, UnsafeMutableRawPointer?) -> Void
            let call = unsafeBitCast(delegate.method(for: didPrintSelector), to: DidPrint.self)
            call(delegate, didPrintSelector, self, success, contextInfo)
        }
    }

    private func printPages(settings: [NSPrintInfo.AttributeKey: Any], showPanel: Bool, completion: ((Bool) -> Void)? = nil) {
        guard !isRendering else { completion?(false); return }
        isRendering = true
        Task {
            defer { isRendering = false }
            do {
                let info = printInfo.copy() as! NSPrintInfo
                info.dictionary().addEntries(from: settings)
                let operation = try await printOperation(for: try await exportPDF(), printInfo: info)
                operation.showsPrintPanel = showPanel
                if let window = windowControllers.first?.window {
                    let finished = PrintFinished(completion)
                    objc_setAssociatedObject(operation, Unmanaged.passUnretained(finished).toOpaque(), finished, .OBJC_ASSOCIATION_RETAIN)
                    operation.runModal(for: window, delegate: finished,
                                       didRun: #selector(PrintFinished.printOperationDidRun(_:success:contextInfo:)), contextInfo: nil)
                } else {
                    // No window (printed from the Finder without opening it): print without a sheet.
                    completion?(operation.run())
                }
            } catch {
                presentFailure("Couldn’t Print “\(exportName)”", error, advice: "Choose File ▸ Print… to try again.")
                completion?(false)
            }
        }
    }

    func printOperation(for pdf: Data, printInfo info: NSPrintInfo? = nil) async throws -> NSPrintOperation {
        guard let document = PDFDocument(data: pdf),
              let operation = document.printOperation(for: info ?? printInfo, scalingMode: .pageScaleDownToFit, autoRotate: false) else {
            throw RenderError.pdf("the pages couldn’t be prepared for printing")
        }
        operation.jobTitle = exportName
        return operation
    }

    // MARK: Copy as HTML

    /// Edit ▸ Copy as HTML: the selection (or the whole document) as HTML and RTF, and the Markdown as plain text.
    func copyAsHTML(to pasteboard: NSPasteboard = .general) {
        let selection = editor?.textView.selectedRange() ?? NSRange(location: 0, length: 0)
        let text = selection.length > 0 ? Self.selectedMarkdown(selection, in: currentText, tree: editor?.tree) : currentText
        let options = HTMLOptions(rawHTML: false, face: Self.face, darkOnScreen: false, fallbackTitle: exportName)
        let html = HTMLRenderer.render(text, options: options)
        let rtf = Self.rtf(fromHTML: HTMLRenderer.render(text, options: HTMLOptions(rawHTML: false, standalone: false)))
        pasteboard.clearContents()
        pasteboard.declareTypes(rtf == nil ? [.html, .string] : [.html, .rtf, .string], owner: nil)
        pasteboard.setString(html, forType: .html)
        if let rtf { pasteboard.setData(rtf, forType: .rtf) }
        pasteboard.setString(text, forType: .string)
    }

    /// The Markdown for a selection, parsed on its own: widened to whole constructs the selection holds the text of
    /// (selecting the word in `**bold**` copies it bold), with the document's link reference definitions added so
    /// `[text][ref]` links keep their address.
    static func selectedMarkdown(_ selection: NSRange, in text: String, tree: DocumentTree?) -> String {
        let ns = text as NSString
        var markdown = tree.map { MarkdownFormatting.markdown(for: TextSpan(selection), in: ns, tree: $0) } ?? ns.substring(with: selection)
        let definitions = referenceDefinition.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
        if !definitions.isEmpty, markdown.contains("]") { markdown += "\n\n" + definitions.joined(separator: "\n") }
        return markdown
    }

    private static let referenceDefinition = try! NSRegularExpression(pattern: "^ {0,3}\\[[^\\]^][^\\]]*\\]:[ \\t]*\\S.*$", options: .anchorsMatchLines)

    /// RTF through AppKit's HTML importer, with a plain stylesheet it understands (no CSS variables) and without
    /// pictures, which it would otherwise try to load.
    static func rtf(fromHTML body: String) -> Data? {
        let withoutPictures = body.replacingOccurrences(of: "<img [^>]*>", with: "", options: .regularExpression)
        let face = face == .newYork ? "'New York', ui-serif, Georgia, serif" : "'SF Pro Text', system-ui, 'Helvetica Neue', sans-serif"
        let page = """
        <!DOCTYPE html><html><head><meta charset="utf-8"><style>
        body { font-family: \(face); font-size: 13px; line-height: 1.5; color: #1d1d1f; }
        h1 { font-size: 24px; } h2 { font-size: 17px; } h3 { font-size: 15px; } h4, h5, h6 { font-size: 13px; }
        code, pre { font-family: 'SF Mono', Menlo, monospace; font-size: 11px; }
        blockquote { font-style: italic; color: #6e6e73; }
        a { color: #4c7d0e; }
        </style></head><body>\(withoutPictures)</body></html>
        """
        guard let attributed = try? NSAttributedString(data: Data(page.utf8), options: [
            .documentType: NSAttributedString.DocumentType.html,
            .characterEncoding: String.Encoding.utf8.rawValue
        ], documentAttributes: nil) else { return nil }
        return attributed.rtf(from: NSRange(location: 0, length: attributed.length), documentAttributes: [:])
    }

    // MARK: Failures

    /// An alert on the document's window, titled with what failed (FAMILY › Copy).
    func presentFailure(_ title: String, _ error: Error, advice: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = error.localizedDescription + " " + advice
        if let window = windowControllers.first?.window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }
}

/// Hears the end of a print sheet and passes on whether it printed.
final class PrintFinished: NSObject {
    private let completion: ((Bool) -> Void)?
    init(_ completion: ((Bool) -> Void)?) { self.completion = completion }
    @objc func printOperationDidRun(_ operation: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
        completion?(success)
    }
}

/// The Export sheet's accessory: a Format pop-up that keeps the file name's extension and the panel's type in step.
final class ExportFormatChooser: NSObject {
    let view: NSView
    private let popUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private weak var panel: NSSavePanel?
    private(set) var format: ExportFormat

    init(panel: NSSavePanel, name: String, format: ExportFormat) {
        self.panel = panel
        self.format = format
        let label = NSTextField(labelWithString: "Format:")
        popUp.addItems(withTitles: ExportFormat.allCases.map(\.title))
        popUp.selectItem(at: ExportFormat.allCases.firstIndex(of: format) ?? 0)
        let row = NSStackView(views: [label, popUp])
        row.orientation = .horizontal
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 12, left: 20, bottom: 12, right: 20)
        view = row
        super.init()
        popUp.target = self
        popUp.action = #selector(formatChanged(_:))
        panel.allowedContentTypes = [format.type]
        panel.nameFieldStringValue = name + "." + format.pathExtension
        // Keeps the chooser alive while the panel is up.
        objc_setAssociatedObject(panel, Unmanaged.passUnretained(self).toOpaque(), self, .OBJC_ASSOCIATION_RETAIN)
    }

    @objc private func formatChanged(_ sender: NSPopUpButton) {
        format = ExportFormat.allCases[max(0, sender.indexOfSelectedItem)]
        guard let panel else { return }
        panel.allowedContentTypes = [format.type]
        let base = (panel.nameFieldStringValue as NSString).deletingPathExtension
        panel.nameFieldStringValue = base + "." + format.pathExtension
    }
}
