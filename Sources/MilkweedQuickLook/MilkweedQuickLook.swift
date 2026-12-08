import Foundation
import MilkweedCore

// The Quick Look extension (Sources/MilkweedQuickLookExtension, wrapped by Scripts/build-app.sh) returns this HTML.

/// The HTML a Quick Look preview shows for a Markdown file: Print C styling, light and dark, raw HTML escaped.
public enum QuickLookPreview {
    public static func html(for data: Data, fileName: String) -> String {
        let text = (try? MarkdownText(data: data))?.text ?? String(decoding: data, as: UTF8.self)
        let title = (fileName as NSString).deletingPathExtension
        return HTMLRenderer.render(text, options: .preview(title: title))
    }
}
