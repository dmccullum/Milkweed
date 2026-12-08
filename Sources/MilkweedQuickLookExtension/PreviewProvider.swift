import Foundation
import MilkweedQuickLook
import QuickLookUI
import UniformTypeIdentifiers

/// Finder's Space-bar preview of a Markdown file: the file rendered with Live's typography (`QuickLookPreview`),
/// as HTML that Quick Look shows in its own web view. Data-based (`QLIsDataBasedPreview`), so the system hands
/// over the file's bytes and the sandboxed extension never opens the file itself.
@objc(MilkweedPreviewProvider)
final class PreviewProvider: QLPreviewProvider, QLPreviewingController {
    func providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply {
        let url = request.fileURL
        let data = try Data(contentsOf: url)
        let html = QuickLookPreview.html(for: data, fileName: url.lastPathComponent)
        // 34 em of New York at 18 px plus the page's side padding.
        let reply = QLPreviewReply(dataOfContentType: .html, contentSize: CGSize(width: 760, height: 900)) { reply in
            reply.stringEncoding = .utf8
            reply.title = url.deletingPathExtension().lastPathComponent
            return Data(html.utf8)
        }
        return reply
    }
}
