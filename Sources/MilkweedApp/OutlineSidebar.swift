import Observation
import MilkweedCore
import SwiftUI

/// The headings shown in one window's sidebar, and which one holds the caret.
@Observable
final class OutlineModel {
    struct Row: Identifiable, Equatable {
        /// Position in the list; rows are rebuilt whenever a title or level changes.
        let id: Int
        let level: Int
        let title: String
    }

    private(set) var rows: [Row] = []
    var selection: Int?
    /// Where each row's heading starts in the text. Not observed: it moves with every keystroke above it.
    @ObservationIgnored private(set) var starts: [Int] = []
    /// Where the caret was last; the selection follows it.
    @ObservationIgnored private var caret = 0

    /// H1 to H3 are listed (DESIGN › Window); deeper headings are not.
    func update(_ outline: [OutlineItem]) {
        let listed = outline.filter { $0.level <= 3 }
        starts = listed.map(\.range.location)
        let newRows = listed.enumerated().map { Row(id: $0.offset, level: $0.element.level, title: $0.element.title) }
        if newRows != rows { rows = newRows }
        caretMoved(to: caret)
    }

    /// Selects the last heading that starts at or before `location`.
    func caretMoved(to location: Int) {
        caret = location
        var lo = 0, hi = starts.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if starts[mid] <= location { lo = mid + 1 } else { hi = mid }
        }
        let index = lo > 0 ? lo - 1 : nil
        if index != selection { selection = index }
    }
}

/// System sidebar list titled “Outline”: one row per heading, indented by level, with the count below.
struct OutlineSidebar: View {
    @Bindable var model: OutlineModel
    let reveal: (Int) -> Void

    var body: some View {
        List(selection: Binding(get: { model.selection }, set: { index in
            guard let index, index < model.starts.count else { return }
            model.selection = index
            reveal(model.starts[index])
        })) {
            Section("Outline") {
                ForEach(model.rows) { row in
                    Text(row.title.isEmpty ? "Untitled" : row.title)
                        .lineLimit(1)
                        .padding(.leading, CGFloat(row.level - 1) * 14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .tag(row.id)
                        // A truncated title reads in full on hover; VoiceOver hears the level the indent shows.
                        .help(row.title)
                        .accessibilityLabel("\(row.title.isEmpty ? "Untitled" : row.title), heading level \(row.level)")
                        // Clicking the row that is already selected changes no selection, but should still scroll.
                        .simultaneousGesture(TapGesture().onEnded {
                            if model.selection == row.id, row.id < model.starts.count { reveal(model.starts[row.id]) }
                        })
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            Text(model.rows.count == 1 ? "1 heading" : "\(model.rows.count) headings")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
        }
    }
}
