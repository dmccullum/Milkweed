import DMKit
import MilkweedEditor
import SwiftUI

/// Settings › one pane (F8, DESIGN › Screens): the mode new windows open in, the body face, the text size.
/// Changes apply to open windows at once.
struct SettingsView: View {
    @AppStorage(EditorDefaults.defaultModeKey) private var defaultMode = EditorDefaults.fallbackMode
    @AppStorage(EditorDefaults.bodyFaceKey) private var bodyFace = BodyFace.newYork
    @AppStorage(EditorDefaults.fontSizeKey) private var fontSize = EditorDefaults.defaultFontSize

    var body: some View {
        Form {
            Picker("Open Files In", selection: $defaultMode) {
                Text("Formatted").tag(EditorMode.live)
                Text("Source").tag(EditorMode.source)
            }
            Picker("Body Font", selection: $bodyFace) {
                Text("New York").tag(BodyFace.newYork)
                Text("San Francisco").tag(BodyFace.sanFrancisco)
            }
            LabeledContent("Text Size") {
                Stepper(value: $fontSize, in: EditorDefaults.fontSizes, step: 1) {
                    Text("\(Int(fontSize)) pt").monospacedDigit()
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: DMLayout.settingsWidth)
        .fixedSize(horizontal: false, vertical: true)
    }
}

enum EditorDefaults {
    static let fontSizeKey = "EditorFontSize"
    static let defaultModeKey = "DefaultMode"
    static let bodyFaceKey = "BodyFont"
    /// Per-file modes: standardized file path → `EditorMode.rawValue`. Kept in the app's defaults, never in the file.
    static let fileModesKey = "FileModes"
    static let fontSizes: ClosedRange<Double> = 9...32
    static var defaultFontSize: Double { Double(NSFont.preferredFont(forTextStyle: .body).pointSize) }
    /// New files open in Live (DESIGN › Screens).
    static let fallbackMode = EditorMode.live

    static var fontSize: CGFloat {
        let stored = UserDefaults.standard.double(forKey: fontSizeKey)
        return CGFloat(stored > 0 ? stored.clamped(to: fontSizes) : defaultFontSize)
    }

    static var bodyFace: BodyFace {
        UserDefaults.standard.string(forKey: bodyFaceKey).flatMap(BodyFace.init(rawValue:)) ?? .newYork
    }

    static var defaultMode: EditorMode {
        UserDefaults.standard.string(forKey: defaultModeKey).flatMap(EditorMode.init(rawValue:)) ?? fallbackMode
    }

    /// Set by the self-test so it neither reads nor writes the user's per-file modes.
    static var modeOverride: EditorMode?

    /// The mode `url` was last shown in, or the default.
    static func mode(for url: URL?) -> EditorMode {
        if let modeOverride { return modeOverride }
        guard let url, let stored = fileModes[url.standardizedFileURL.path] else { return defaultMode }
        return EditorMode(rawValue: stored) ?? defaultMode
    }

    static func setMode(_ mode: EditorMode, for url: URL?) {
        guard modeOverride == nil, let url else { return }
        var modes = fileModes
        modes[url.standardizedFileURL.path] = mode.rawValue
        UserDefaults.standard.set(modes, forKey: fileModesKey)
    }

    /// A file was renamed or moved: its mode goes with it.
    static func moveMode(from old: URL, to new: URL) {
        guard modeOverride == nil, old.standardizedFileURL != new.standardizedFileURL else { return }
        var modes = fileModes
        guard let mode = modes.removeValue(forKey: old.standardizedFileURL.path) else { return }
        modes[new.standardizedFileURL.path] = mode
        UserDefaults.standard.set(modes, forKey: fileModesKey)
    }

    /// Live table column widths set by dragging, per file: path → table header → fractions. Never in the file.
    static let tableWidthsKey = "TableWidths"

    static func tableWidths(for url: URL?) -> [String: [CGFloat]] {
        guard modeOverride == nil, let url,
              let stored = (UserDefaults.standard.dictionary(forKey: tableWidthsKey) as? [String: [String: [Double]]])?[url.standardizedFileURL.path]
        else { return [:] }
        return stored.mapValues { $0.map { CGFloat($0) } }
    }

    static func setTableWidths(_ widths: [String: [CGFloat]], for url: URL?) {
        guard modeOverride == nil, let url else { return }
        var all = UserDefaults.standard.dictionary(forKey: tableWidthsKey) as? [String: [String: [Double]]] ?? [:]
        all[url.standardizedFileURL.path] = widths.isEmpty ? nil : widths.mapValues { $0.map { Double($0) } }
        UserDefaults.standard.set(all, forKey: tableWidthsKey)
    }

    private static var fileModes: [String: String] {
        UserDefaults.standard.dictionary(forKey: fileModesKey) as? [String: String] ?? [:]
    }
}

private extension Double {
    func clamped(to range: ClosedRange<Double>) -> Double { Swift.min(Swift.max(self, range.lowerBound), range.upperBound) }
}
