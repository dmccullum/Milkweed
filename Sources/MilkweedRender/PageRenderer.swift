import AppKit
import PDFKit
import WebKit

public enum RenderError: LocalizedError {
    case load(String)
    case pdf(String)
    case snapshot(String)

    public var errorDescription: String? {
        switch self {
        case .load(let reason): "The page couldn’t be laid out: \(reason)."
        case .pdf(let reason): "The PDF couldn’t be made: \(reason)."
        case .snapshot(let reason): "The page couldn’t be drawn: \(reason)."
        }
    }
}

/// One rendered HTML page in an offscreen, locked-down `WKWebView`, for print, PDF and screenshots.
///
/// The lockdown (adapted from Proof's `PageLockdown`):
/// - No network: a content rule list blocks http(s), ws(s), ftp and `file:`, and pings.
/// - No page scripts (`allowsContentJavaScript` off); Milkweed's own checks run in a separate content world.
/// - The page and its pictures come only through `milkweed-doc://` (`DocumentSchemeHandler`): the HTML from memory
///   and pictures under the document's folder.
/// - Website data lives in memory and goes with the web view. The main frame loads the page once; any other
///   navigation and every pop-up is refused.
public final class PageRenderer: NSObject, WKNavigationDelegate, WKUIDelegate {
    /// CSS pixels wide when laid out for the screen (snapshots).
    public static let screenWidth: CGFloat = 860
    /// How long the page and its pictures may take.
    static let loadTimeout: Duration = .seconds(30)

    let web: WKWebView
    let window: NSWindow
    let handler: DocumentSchemeHandler
    private var loaded = false
    private var loading: CheckedContinuation<Void, Error>?

    /// `folder` is the document's folder, where relative pictures are looked up; nil for an unsaved document.
    public init(html: String, folder: URL?, appearance: NSAppearance.Name = .aqua) {
        handler = DocumentSchemeHandler(html: html, folder: folder)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(handler, forURLScheme: DocumentSchemeHandler.scheme)
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.preferences.shouldPrintBackgrounds = true
        config.preferences.isElementFullscreenEnabled = false
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.suppressesIncrementalRendering = true
        let frame = NSRect(x: 0, y: 0, width: Self.screenWidth, height: 1000)
        web = WKWebView(frame: frame, configuration: config)
        web.appearance = NSAppearance(named: appearance)
        // Far off screen and never key: WebKit lays out and prints only in a window.
        window = NSWindow(contentRect: frame.offsetBy(dx: -30_000, dy: -30_000), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isExcludedFromWindowsMenu = true
        window.contentView = web
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
    }

    // MARK: Loading

    /// Loads the page and waits for its fonts and pictures.
    public func load() async throws {
        guard !loaded else { return }
        web.configuration.userContentController.add(try await Self.networkBlock())
        window.orderFrontRegardless()
        let timeout = Task { [weak self] in
            try await Task.sleep(for: Self.loadTimeout)
            self?.finishLoading(RenderError.load("it took longer than 30 seconds"))
        }
        defer { timeout.cancel() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            loading = continuation
            web.load(URLRequest(url: DocumentSchemeHandler.pageURL))
        }
        loaded = true
        _ = try await web.callAsyncJavaScript("""
            await document.fonts.ready;
            await Promise.all(Array.from(document.images).filter(i => !i.complete)
                .map(i => new Promise(r => { i.onload = r; i.onerror = r; })));
            return true;
            """, contentWorld: .defaultClient)
    }

    /// Blocks every request that would leave the Mac or reach files directly: http(s), ws(s), ftp, `file:`, pings.
    static let blockRules = """
    [{"trigger":{"url-filter":"^https?:"},"action":{"type":"block"}},
     {"trigger":{"url-filter":"^wss?:"},"action":{"type":"block"}},
     {"trigger":{"url-filter":"^ftp:"},"action":{"type":"block"}},
     {"trigger":{"url-filter":"^file:"},"action":{"type":"block"}},
     {"trigger":{"url-filter":".*","resource-type":["ping"]},"action":{"type":"block"}}]
    """
    private static var compiledBlock: WKContentRuleList?

    static func networkBlock() async throws -> WKContentRuleList {
        if let compiledBlock { return compiledBlock }
        guard let store = WKContentRuleListStore.default(),
              let list = try await store.compileContentRuleList(forIdentifier: "milkweed-no-network", encodedContentRuleList: blockRules) else {
            throw RenderError.load("the network block couldn’t be compiled")
        }
        compiledBlock = list
        return list
    }

    /// Each picture's `src` as written and whether it loaded.
    public func pictures() async throws -> [(source: String, loaded: Bool)] {
        try await load()
        let value = try await web.callAsyncJavaScript(
            "return Array.from(document.images).map(i => [i.getAttribute('src') || '', i.naturalWidth > 0 ? 1 : 0])",
            contentWorld: .defaultClient)
        return (value as? [[Any]] ?? []).map { (($0.first as? String) ?? "", (($0.last as? NSNumber)?.intValue ?? 0) == 1) }
    }

    /// Pictures that couldn't be served, as "path (reason)".
    public var refusedRequests: [String] { handler.refused }

    // MARK: PDF

    /// The page printed on `printInfo`'s paper and margins, with the page number centred in the bottom margin.
    public func pdf(printInfo: NSPrintInfo, title: String) async throws -> Data {
        try await load()
        let info = printInfo.copy() as! NSPrintInfo
        let temporary = FileManager.default.temporaryDirectory.appending(path: "Milkweed-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: temporary) }
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = temporary
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        let operation = web.printOperation(with: info)
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        operation.jobTitle = title
        operation.view?.frame = web.bounds
        let finished = PrintFinished()
        let succeeded = await withCheckedContinuation { continuation in
            finished.continuation = continuation
            operation.runModal(for: window, delegate: finished, didRun: #selector(PrintFinished.printOperationDidRun(_:success:contextInfo:)), contextInfo: nil)
        }
        guard succeeded, let printed = try? Data(contentsOf: temporary) else { throw RenderError.pdf("printing to a file failed") }
        guard let stamped = Folio.stamp(printed, bottomMargin: info.bottomMargin, title: title) else {
            throw RenderError.pdf("the page numbers couldn’t be added")
        }
        return stamped
    }

    // MARK: Snapshot

    /// The whole page as laid out on screen, `screenWidth` CSS pixels wide (at most 6,000 tall).
    public func snapshot() async throws -> NSImage {
        try await load()
        let height = try await web.callAsyncJavaScript("return Math.ceil(document.body.getBoundingClientRect().height)", contentWorld: .defaultClient) as? Double ?? 1000
        let size = NSSize(width: Self.screenWidth, height: min(6_000, max(200, height.rounded(.up))))
        window.setContentSize(size)
        web.frame = NSRect(origin: .zero, size: size)
        try await Task.sleep(for: .milliseconds(100))
        let config = WKSnapshotConfiguration()
        config.rect = NSRect(origin: .zero, size: size)
        do { return try await web.takeSnapshot(configuration: config) } catch { throw RenderError.snapshot(error.localizedDescription) }
    }

    public func close() {
        web.stopLoading()
        window.orderOut(nil)
        window.close()
    }

    // MARK: WKNavigationDelegate

    /// One load of the page; then only same-page `#fragment` moves.
    public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard action.targetFrame?.isMainFrame ?? false, let url = action.request.url else { return .cancel }
        if !loaded, url == DocumentSchemeHandler.pageURL { return .allow }
        if loaded, url.scheme == DocumentSchemeHandler.scheme, url.path == DocumentSchemeHandler.pagePath, url.fragment != nil { return .allow }
        return .cancel
    }

    private func finishLoading(_ error: RenderError?) {
        guard let loading else { return }
        self.loading = nil
        if let error { loading.resume(throwing: error) } else { loading.resume() }
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finishLoading(nil)
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        finishLoading(.load(error.localizedDescription))
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        finishLoading(.load(error.localizedDescription))
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finishLoading(.load("the web content process quit"))
    }

    // MARK: WKUIDelegate

    public func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                        for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? { nil }
}

/// Receives `runModal(for:delegate:didRun:contextInfo:)`'s callback, which AppKit sends from its print thread.
private nonisolated final class PrintFinished: NSObject, @unchecked Sendable {
    /// Set before the operation runs and read once by the callback.
    var continuation: CheckedContinuation<Bool, Never>?

    @objc func printOperationDidRun(_ operation: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
        continuation?.resume(returning: success)
        continuation = nil
    }
}
