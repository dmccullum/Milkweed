import Foundation
import WebKit

/// Serves a rendered document to WebKit without a network or `file:` access:
///
/// - `milkweed-doc://document/index.html`: the page's HTML, from memory.
/// - `milkweed-doc://document/<path>`: a picture at `<path>` relative to the document's folder, so `![](img/a.png)`
///   shows. Only picture types; nothing outside the folder (`..` can't climb out of the URL's root, and a symlink
///   that resolves outside the folder is refused).
final class DocumentSchemeHandler: NSObject, WKURLSchemeHandler {
    nonisolated static let scheme = "milkweed-doc"
    nonisolated static let host = "document"
    nonisolated static let pagePath = "/index.html"
    nonisolated static var pageURL: URL { URL(string: "\(scheme)://\(host)\(pagePath)")! }

    nonisolated static let types: [String: String] = [
        "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "webp": "image/webp",
        "avif": "image/avif", "heic": "image/heic", "svg": "image/svg+xml", "bmp": "image/bmp", "ico": "image/x-icon",
        "tif": "image/tiff", "tiff": "image/tiff"
    ]

    let page: Data
    nonisolated let folder: URL?
    /// Requests that couldn't be served, for diagnostics.
    private(set) var refused: [String] = []
    private var running: Set<ObjectIdentifier> = []

    init(html: String, folder: URL?) {
        page = Data(html.utf8)
        self.folder = folder?.standardizedFileURL
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        let id = ObjectIdentifier(task)
        running.insert(id)
        if url.host == Self.host, url.path == Self.pagePath {
            respond(task, id: id, url: url, data: page, type: "text/html; charset=utf-8")
            return
        }
        let box = TaskBox(task)
        let folder = folder
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let (file, reason) = Self.resolve(url, folder: folder)
            let data = file.flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let data, let file {
                        self.respond(box.task, id: id, url: url, data: data, type: Self.types[file.pathExtension.lowercased()] ?? "application/octet-stream")
                    } else {
                        self.refused.append("\(url.path) (\(reason ?? "can't be read"))")
                        self.respond(box.task, id: id, url: url, data: Data(), type: "text/plain", status: 404)
                    }
                }
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        running.remove(ObjectIdentifier(task))
    }

    private func respond(_ task: any WKURLSchemeTask, id: ObjectIdentifier, url: URL, data: Data, type: String, status: Int = 200) {
        guard running.remove(id) != nil else { return }
        let headers = ["Content-Type": type, "Content-Length": "\(data.count)", "Cache-Control": "no-store"]
        task.didReceive(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!)
        task.didReceive(data)
        task.didFinish()
    }

    /// The picture a request names, or why it can't be served. Touches the file system: call off the main thread.
    nonisolated static func resolve(_ url: URL, folder: URL?) -> (URL?, String?) {
        guard let folder else { return (nil, "the document isn't saved") }
        guard url.scheme == scheme, url.host == host else { return (nil, "not a document URL") }
        let parts = url.path.split(separator: "/", omittingEmptySubsequences: true)  // percent-decoded
        guard !parts.isEmpty, !parts.contains(where: { $0 == ".." || $0 == "." }) else { return (nil, "outside the document's folder") }
        let file = folder.appending(path: parts.joined(separator: "/"))
        guard types[file.pathExtension.lowercased()] != nil else { return (nil, "not a picture") }
        let root = folder.resolvingSymlinksInPath().path
        let resolved = file.resolvingSymlinksInPath().path
        guard resolved.hasPrefix(root.hasSuffix("/") ? root : root + "/") else { return (nil, "outside the document's folder") }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved, isDirectory: &isDirectory), !isDirectory.boolValue else { return (nil, "not found") }
        return (file, nil)
    }

    /// The task, carried to the file queue and back; only touched on the main thread.
    private final class TaskBox: @unchecked Sendable {
        let task: any WKURLSchemeTask
        init(_ task: any WKURLSchemeTask) { self.task = task }
    }
}
