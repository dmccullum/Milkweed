import AppKit
import MilkweedCore
import MilkweedEditor
import SwiftUI

/// The Live presets and inline styles, with their shortcuts (docs/DESIGN.md › Modes). Each item is sent to the
/// text view in front, which edits the Markdown as one named undo step.
enum FormatItem: CaseIterable {
    case title, heading, subheading, body, monospaced, bulletedList, numberedList, checklist, blockQuote
    case bold, italic, strikethrough, code, link

    var title: String {
        switch self {
        case .bold: InlineStyle.bold.name
        case .italic: InlineStyle.italic.name
        case .strikethrough: InlineStyle.strikethrough.name
        case .code: InlineStyle.code.name
        case .link: "Link…"
        default: blockStyle!.name
        }
    }

    var blockStyle: BlockStyle? {
        switch self {
        case .title: .title
        case .heading: .heading
        case .subheading: .subheading
        case .body: .body
        case .monospaced: .monospaced
        case .bulletedList: .bulletedList
        case .numberedList: .numberedList
        case .checklist: .checklist
        case .blockQuote: .blockQuote
        default: nil
        }
    }

    var selector: Selector {
        switch self {
        case .bold: MarkdownTextView.selector(for: InlineStyle.bold)
        case .italic: MarkdownTextView.selector(for: InlineStyle.italic)
        case .strikethrough: MarkdownTextView.selector(for: InlineStyle.strikethrough)
        case .code: MarkdownTextView.selector(for: InlineStyle.code)
        case .link: #selector(MarkdownTextView.milkweedLink(_:))
        default: MarkdownTextView.selector(for: blockStyle!)
        }
    }

    /// ⌥⌘1… picks a style by position (FAMILY shortcut map); ⇧⌘7 / ⇧⌘8 / ⇧⌘L and ⌘' follow Notes; ⌘I is Italic
    /// (Milkweed has no Get Info); Code is ⇧⌘K because ⌥⌘C is Copy Style.
    var shortcut: KeyboardShortcut {
        switch self {
        case .title: KeyboardShortcut("1", modifiers: [.option, .command])
        case .heading: KeyboardShortcut("2", modifiers: [.option, .command])
        case .subheading: KeyboardShortcut("3", modifiers: [.option, .command])
        case .body: KeyboardShortcut("0", modifiers: [.option, .command])
        case .monospaced: KeyboardShortcut("4", modifiers: [.option, .command])
        case .bulletedList: KeyboardShortcut("7", modifiers: [.shift, .command])
        case .numberedList: KeyboardShortcut("8", modifiers: [.shift, .command])
        case .checklist: KeyboardShortcut("l", modifiers: [.shift, .command])
        case .blockQuote: KeyboardShortcut("'", modifiers: .command)
        case .bold: KeyboardShortcut("b", modifiers: .command)
        case .italic: KeyboardShortcut("i", modifiers: .command)
        case .strikethrough: KeyboardShortcut("x", modifiers: [.shift, .command])
        case .code: KeyboardShortcut("k", modifiers: [.shift, .command])
        case .link: KeyboardShortcut("k", modifiers: .command)
        }
    }

    /// Sent to the front document's text view, so the item works with focus in the sidebar or the find bar.
    func perform(on textView: NSTextView? = nil) {
        let target = textView ?? MilkweedAppState.shared.document?.editor?.textView
        NSApp.sendAction(selector, to: target, from: nil)
    }
}

/// Format: the presets, then the inline styles, then Link….
struct FormatCommands: Commands {
    let app: MilkweedAppState

    var body: some Commands {
        CommandMenu("Format") {
            group([.title, .heading, .subheading, .body])
            Divider()
            group([.monospaced])
            Divider()
            group([.bulletedList, .numberedList, .checklist, .blockQuote])
            // Notes' shortcut. The keyboard's (and VoiceOver's) way to a checkbox, which is drawn, not a view.
            Button("Mark as Checked") {
                NSApp.sendAction(#selector(MarkdownTextView.milkweedToggleCheckbox(_:)), to: app.document?.editor?.textView, from: nil)
            }
            .keyboardShortcut("u", modifiers: [.shift, .command])
            .disabled(app.document == nil)
            Divider()
            group([.bold, .italic, .strikethrough, .code])
            Divider()
            group([.link])
            Divider()
            // Notes' shortcut.
            Button("Insert Table") { app.document?.editor?.insertTable() }
                .keyboardShortcut("t", modifiers: [.option, .command])
                .disabled(app.document == nil)
            Menu("Table") {
                ForEach([[TableCommand.addRowAbove, .addRowBelow, .addColumnBefore, .addColumnAfter],
                         [.moveRowUp, .moveRowDown, .moveColumnLeft, .moveColumnRight],
                         [.deleteRow, .deleteColumn, .deleteTable]], id: \.self) { commands in
                    ForEach(commands, id: \.self) { command in
                        Button(command.name) { app.document?.editor?.editTable(command) }
                    }
                    Divider()
                }
            }
            .disabled(!app.isEditingCell)
        }
    }

    @ViewBuilder
    private func group(_ items: [FormatItem]) -> some View {
        ForEach(items, id: \.title) { item in
            Button(item.title) { item.perform() }
                .keyboardShortcut(item.shortcut)
                .disabled(app.document == nil)
        }
    }
}

/// The Aa toolbar button's popover: the presets as a list, then B / I / S / Code / Link (Live variant A).
struct StylePopover: View {
    let textView: NSTextView

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach([FormatItem.title, .heading, .subheading, .body, .monospaced, .bulletedList, .numberedList, .checklist, .blockQuote],
                    id: \.title) { item in
                Button { item.perform(on: textView) } label: {
                    HStack {
                        Text(item.title)
                        Spacer()
                        Text(item.shortcut.symbols).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                .buttonStyle(StyleRowButton())
            }
            Divider().padding(.vertical, 4)
            HStack(spacing: 6) {
                inline(.bold, "bold", "Bold")
                inline(.italic, "italic", "Italic")
                inline(.strikethrough, "strikethrough", "Strikethrough")
                inline(.code, "chevron.left.forwardslash.chevron.right", "Code")
                inline(.link, "link", "Link…")
            }
            .padding(.horizontal, 4)
        }
        .padding(10)
        .frame(width: 240)
    }

    private func inline(_ item: FormatItem, _ symbol: String, _ title: String) -> some View {
        Button { item.perform(on: textView) } label: {
            Label(title, systemImage: symbol).labelStyle(.iconOnly).frame(maxWidth: .infinity)
        }
        .help("\(title) \(item.shortcut.symbols)")
    }
}

/// A row of the popover: the whole row takes the click, and it's highlighted under the pointer, as in a menu.
private struct StyleRowButton: ButtonStyle {
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(.primary.opacity(configuration.isPressed ? 0.16 : isHovered ? 0.08 : 0), in: .rect(cornerRadius: 6))
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
    }
}

extension KeyboardShortcut {
    /// “⌥⌘1”, modifiers in Apple's order.
    var symbols: String {
        var out = ""
        if modifiers.contains(.control) { out += "⌃" }
        if modifiers.contains(.option) { out += "⌥" }
        if modifiers.contains(.shift) { out += "⇧" }
        if modifiers.contains(.command) { out += "⌘" }
        return out + key.character.uppercased()
    }
}
