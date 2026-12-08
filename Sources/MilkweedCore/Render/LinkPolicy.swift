import Foundation

/// What ⌘-clicking a link in the editor does with its resolved URL.
public enum LinkPolicy {
    public enum Action: Equatable, Sendable {
        /// Open in the default app (web and mail links).
        case open
        /// Open in Milkweed (a local Markdown file).
        case openDocument
        /// Show in the Finder without opening it (any other local file or folder).
        case showInFinder
        /// Do nothing (`javascript:`, app URL schemes and anything else).
        case refuse
    }

    static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mkdn", "mdwn", "txt"]

    public static func action(for url: URL) -> Action {
        switch url.scheme?.lowercased() {
        case "http", "https", "mailto": return .open
        case "file":
            return markdownExtensions.contains(url.pathExtension.lowercased()) ? .openDocument : .showInFinder
        default: return .refuse
        }
    }
}
