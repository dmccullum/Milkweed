# Milkweed design

Name: Milkweed (owner, 2026-12-08; was Pilcrow). Repo `~/Documents/GitHub/Milkweed`, bundle id `com.danielmccullum.Milkweed`. The mockups' sample document is about the pilcrow mark; that is content, not the app name.

Status (2026-12-08): every pick made. **Build: Formatted A, Source B, Print C, Typography A (New York; San Francisco in Settings), Moss, About B.** Other variants stay in the mockups for reference only. Settled decisions move to `../brief.md` with a date. Mockups: `docs/mockups/` (Proof campaign "Milkweed UI"; open `Milkweed UI.proofcampaign` in Proof, or run `python3 docs/mockups/build.py` to regenerate and `swift docs/mockups/render.swift <html> <outdir>` to render PNGs).

## Window

- One document per window. Native window tabs (`NSWindow.tabbingMode` automatic; File ▸ New Tab via the system).
- Title: file name. Subtitle: facts joined by “ · ”: word count, then “Edited” while unsaved (“1,284 words · Edited”). Proxy icon via `representedURL`.
- Toolbar, left to right: sidebar toggle, title, flexible space, Aa (styles), mode control, Share. Nothing else in v1.
- Sidebar: system glass sidebar, titled “Outline”, one row per heading (H1 flush, H2 indented one step, H3 two steps; deeper levels not listed). The row for the heading above the caret is selected. Clicking a row scrolls its heading to the top third of the view. Footer shows the heading count. Hidden for files with fewer than two headings; Settings ▸ Show Outline turns it off for all files.
- No inspector in v1.

## Modes

Two modes (owner, 2026-12-08: Reader dropped; Live renamed Formatted the same day): **Formatted** and **Source**, a two-segment control in the toolbar and View ▸ Formatted ⌘1, View ▸ Source ⌘2. The mode is remembered per file, with a default in Settings.

| Mode | Text shown | Face | How structure is applied |
|---|---|---|---|
| Formatted | Formatted text; no Markdown markers, ever, including at the caret | Body face (New York or SF Pro) | Preset styles: Format menu, shortcuts, Aa popover; typing `# `, `- `, `1. `, `> `, `- [ ] ` at the start of a line, or `**…**`, `*…*`, `` `…` `` around text, converts on the spot |
| Source | Every character of the file; markers dimmed; headings and emphasis styled | SF Mono | Typing Markdown |

**Formatted is prestructured WYSIWYG** (owner, 2026-12-08, after John Gruber's “Prestructured WYSIWYG”, Daring Fireball, 27 Oct 2026). Gruber's term is for the Notes and Messages model: a fixed set of semantic styles (title, heading, subheading, body, monospaced, lists, bold, italic, links), no fonts or custom styles. Milkweed maps each preset to one Markdown construct and writes only that construct, so the file stays plain Markdown and Source shows exactly what Formatted wrote.

Preset styles and their Markdown (Format menu, also the Aa popover):

| Style | Writes | Shortcut |
|---|---|---|
| Title | `# ` | ⌥⌘1 |
| Heading | `## ` | ⌥⌘2 |
| Subheading | `### ` | ⌥⌘3 |
| Body | (none) | ⌥⌘0 |
| Monospaced | fenced code block | ⌥⌘4 |
| Bulleted / Numbered List, Checklist, Block Quote | `- ` / `1. ` / `- [ ] ` / `> ` | ⇧⌘7 / ⇧⌘8 / ⇧⌘L / ⌘' |
| Bold / Italic / Strikethrough / Code / Link… | `**` / `*` / `~~` / `` ` `` / `[ ](…)` | ⌘B / ⌘I / ⇧⌘X / to pick / ⌘K |

Shortcuts are drafts. ⌘I is Italic, the standard macOS text shortcut, overriding FAMILY.md’s Get Info meaning in Milkweed (Milkweed has no Get Info); to record as an exception in FAMILY.md. ⌘' for Block Quote is a placeholder. ⌥⌘1… matches FAMILY.md’s “pick a style by position”. ⌥⌘C is Copy Style in FAMILY.md, so Code needs another key. ⇧⌘L is Notes’ Checklist shortcut; the list keys are placeholders. To be settled in M3.

What Formatted renders in place of syntax it can't style: front matter as property pills (click to edit), tables as tables (Tab moves between cells), footnote references as superscript numbers (hover shows the note), math as typeset formulae (double-click edits the LaTeX in a popover), Mermaid as a diagram (double-click edits), task items as checkboxes (click toggles `[ ]` ↔ `[x]`). Constructs Formatted can't round-trip safely (raw HTML, reference-style link definitions) show as a dimmed inline chip that opens Source at that line.

Round 2 Formatted variants (`Designs/Modes/modes.html`, frames `live-*`, options `b-live-*`, `c-live-*`); all three hide every marker and differ in how you reach the styles. **Picked: A.**

- **Formatted A, Style menu.** Format menu plus an Aa toolbar button that opens a popover of presets and B / I / S / Code / Link (Notes).
- **Formatted B, Selection bar.** Selecting text shows a floating bar (opaque, so text never shows through) with the style pop-up and B / I / S / Code / Link, above the selection. Aa button stays for the caret-only case.
- **Formatted C, Gutter hints.** Aa button plus a faint label in the left margin naming each block (H1, H2, Quote, Table) and ¶ for the caret's paragraph, so structure is visible without markup.

Source variants (unchanged from round 1, SF Mono), **picked: B**: A dimmed markers with styled headings (Paper); B one size, markers dimmed in the accent colour (MarkEdit); C block markers hanging in the left margin (iA Writer).

**Print and PDF** (frames `print-light`, options `b-print-light`, `c-print-light`) take over Reader's styles: A Book (New York, justified, hyphenated, small-caps heads), B Document (SF Pro, ruled headings, boxed tables), C Same as Formatted. **Picked: C.** Export HTML uses the same renderer and style.

Engineering note for the core thread: Formatted hides marker characters without removing them from the text storage. In TextKit 2 that means layout-fragment customisation (zero-width or skipped glyph runs for marker ranges) and caret/selection that never lands inside a hidden marker; arrow keys and deletion must step over markers as one unit. This is harder than Obsidian-style reveal and belongs in the M3 gate.

## Typography

`Designs/Typography/typography.html`. Body candidates, both shown at the owner's request (2026-12-08). **Picked: A, New York, as the default; B appears in Settings as “San Francisco”; C is Source's face.**

| | Body | H1 | H2 | Measure |
|---|---|---|---|---|
| A · New York | 18 / 29 | Bold 34 | Bold 23 | 34 em, centred |
| B · SF Pro | 16 / 26 | Bold 30 | Bold 21 | 34 em, centred |
| C · SF Mono (Source) | 15 / 26 | Bold 28 | Bold 20 | 68 ch, centred |

- Column: 34 em for New York and SF Pro (about 68 average characters; CSS `68ch` measures the digit 0 and gave about 86), 68 ch for SF Mono, centred; resizing the window changes only the margins (owner OK for now, 2026-12-08).
- Paragraph spacing 0.55 em in Formatted and Source; Print A indents instead.
- Inline code and code blocks: SF Mono at 0.86 em on a `--code` fill, radius 5 (inline) and 10 (block).
- Text sizes scale with View ▸ Zoom In / Out (⌘= / ⌘-), Actual Size ⌘0.
- Quotes and apostrophes render as typed; Milkweed never rewrites them (brief good-means 4).

## Colour

- Chrome uses the system accent (F4). The app's `AccentColor` shows when the user picks Multicolor, and in content: links, footnote marks, checked boxes, the caret, Source markers (Source B), the outline selection.
- Accent: **Moss** #4C7D0E light / #8FCC2C dark (the richer green, matching the icon; adopted 2026-12-08). Plum #8E3A80 / #D884C8 was the other candidate in the `accent` frame (not used).
- Light: page #FFFFFF, text #1D1D1F. Dark: page #1E1E1E, text white at 88 %.

## Family rules that apply

- F9: every toolbar and in-text action has a menu item (View: Formatted, Source, Show/Hide Sidebar ⌃⌘S, zoom; Format: the preset styles above).
- No SF Symbols in menus; toolbar buttons are `Label(title, systemImage:)`.
- F12: “Reloaded from disk” after an external change is a `StatusCapsule`, not an alert, unless the reload conflicts with unsaved edits.
- F10: export and print panels are sheets.

## Review fixes before round 1 was shown

A reviewer pass (2026-12-08) found: Source typeset math and footnote refs (now raw `$…$` and `[^1]`, footnote definition added); column wider than 68 characters (now 34 em); Reader (now Print) A lacked hyphenation (page language set) and small caps (now `all-small-caps`); Reader checkboxes had no tick; labels that didn't match frames. All fixed.

## Screens (round 3, `Designs/Screens/screens.html`)

- **Settings:** one pane, so no tabs (F8); window titled “Milkweed Settings”, 500 wide, grouped form. Rows: Open Files In (Formatted | Source); Body Font (New York, San Francisco; Formatted, print and export); Text Size (slider, also ⌘= / ⌘-); Show Outline (for files with two or more headings); Default App for Markdown Files with a Make Default button that calls `NSWorkspace.setDefaultApplication(at:toOpen:)` (macOS 26.4+ shows its own confirmation).
- **New document (⌘N):** Formatted, caret in a placeholder “Title”, body placeholder “Type, or choose a style from Aa.” Outline hidden.
- **Export… (⌘E):** save sheet with Format pop-up (PDF, HTML). Page size from Page Setup; typography as Formatted (Print C).
- **Changed on disk:** with no unsaved edits, reload and show the status capsule “Reloaded “<name>” from disk” with Undo (F12). With unsaved edits, an alert titled ““<name>” Changed on Disk” offers Keep My Version / Reload.

## Mockup note

Window frames draw the toolbar's selected segment and buttons in Moss, as the system shows them when the user's accent is Multicolor (F4). With any other system accent the chrome takes that colour; content (links, checkboxes, caret) stays Moss.

## Decided

- 2026-12-08: Print C: print, PDF and HTML export use Formatted's typography and the user's body font, on the page size from Page Setup, with a centred folio.
- 2026-12-08: Formatted A. Context menu on text (FAMILY order): Cut/Copy/Paste group, then Link…, Bold, Italic, Style ▸ (the presets). Typing Markdown in Formatted: the characters show, as typed and dimmed, until the construct closes (`**word**`, `` `code` ``, `[text](url)`), then they hide and the style applies; line prefixes (`# `, `- `, `1. `, `> `, `- [ ] `) convert when the space is typed. Moving the caret away from an unclosed construct leaves it as literal text, which is what the file holds anyway. ⌘Z right after a conversion shows the characters again.
- 2026-12-08: Source B. Body face New York, Settings ▸ General “Body Font” pop-up: New York, San Francisco. Accent Moss #4C7D0E / #8FCC2C.

- 2026-12-08: About B, Seed drift (see About below). License GPL-3.0; the repo needs a LICENSE file (core thread).

## Open

- Round 3: Settings, Export and New document approved 2026-12-08 (hint shortened, “Markdown works too.” removed). Changed on disk (owner, 2026-12-08): always reload silently when there are no unsaved edits (status capsule with Undo); ask Keep My Version / Reload only when there are. No Settings row for it.
- Format-menu shortcut drafts (⌘' Block Quote, a key for Code, list keys) settle in M3. Record ⌘I = Italic as a FAMILY.md exception.

## About

**Picked: B, Seed drift** (owner, 2026-12-08). Icon art: `~/Documents/GitHub/milkweed-icon/exports/` (the mockup uses the same 256 px PNGs).

F7 order, 400 wide: icon 96pt (no added shadow), Milkweed, signature, Version 1.0 (1), Copyright © 2026 Daniel McCullum. on one line and Licensed under GPL-3.0. on the next, then Website, Source Code, Acknowledgements in Moss. No caption under any signature: the signature invites a touch through motion only.

- A, Source to Formatted: the line `**Milkweed** keeps *Markdown* plain.` in SF Mono with dimmed Moss markers. Hover turns it into Formatted type in New York (markers fade, words go bold and italic). The pointer becomes a hand over the line; the markers shimmer once when the window opens. Reduce Motion: crossfade, no shimmer.
- B, Seed drift: five seeds from the icon bob slowly under the name. Dragging through them sends them up on their silk; they drift down and settle. Reduce Motion: no bob, fade out and back.
- C, The seed is the signature: showsIcon false; one large seed replaces the icon and leans toward the pointer. Click lets it float up and settle. Reduce Motion: no lean, click fades.

