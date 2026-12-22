# Milkweed brief

Read first in every session. Update as decisions land (date + numbers).

## Goal and audience
Milkweed: native macOS Markdown viewer/editor for Daniel's own Mac; becomes the default app for `.md`. Member of the Mac app family (DMKit, `DMKit/FAMILY.md`).

## Deliverables and destination
- App: `~/Documents/GitHub/Milkweed/` (SwiftPM, macOS 26.0 min, 27 SDK, Swift 6, `com.danielmccullum.Milkweed`), signed Developer ID build in /Applications. `~/Documents/GitHub/Pilcrow` is a symlink to it.
- Design: this file, `docs/DESIGN.md`, HTML mockups in `docs/mockups/` (Proof format).
- Icon: `~/Documents/GitHub/milkweed-icon/` (`Milkweed.icon`, PNGs in `exports/`) plus the `.md` document icon. Final: a single seed with its silk in Moss glass.

## Facts
- One document per window; native window tabs; heading outline in the sidebar. No folder/library sidebar in v1.
- Two modes (owner, 2026-12-08): Formatted (prestructured WYSIWYG: preset styles, no Markdown markers shown, file stays Markdown) and Source (every character, SF Mono). Reader mode dropped; its styling moves to print/PDF/HTML export.
- Syntax: CommonMark + GFM tables, task lists, strikethrough, footnotes, YAML front matter, fenced-code highlighting, LaTeX math, Mermaid.
- Export PDF and HTML, print, copy as rich text/HTML, all through one HTML renderer.
- Taken family hues (icon/accent must differ): violet 7C5CFF, blues 2F6FE0/007AFF, amber A86A00, petrol 0E7490, orange D14A1A, green 23855A, graphite 5E5E63, raspberry, red.

## What to match
- `DMKit/FAMILY.md` F1–F16, shortcut map, menu skeleton, no menu-item symbols.
- macOS 26/27 system toolbar, sidebar, inspector only.
- Icon taste: `app-icon-direction` memory (16/32 px first, frame is part of the design, rich colour, 154..870 r100 inset).

## Good means
Product:
1. Opens instantly, long files included (10,000-line file scrolls and types without visible lag).
2. Reads like a typeset page.
3. Chrome is macOS 26/27 system components only; menus and shortcuts per FAMILY.md.
4. Files stay plain: bytes outside an edit are never rewritten; safe with iCloud, git and external changes.

Design (sent to owner 2026-12-08; no corrections received):
5. Print and PDF match Formatted's typography: real italics, no UI inside the text.
6. Formatted never shows Markdown markers; structure comes from preset styles (Notes model), and every style writes one Markdown construct.
7. Source shows every marker, dimmed, and keeps heading and emphasis styling.
8. The toolbar holds only the outline toggle, the Aa styles button, the mode switch and Share.
9. The icon reads at 16 px and shares no hue or silhouette with another family app.

## Decisions
- 2026-12-08 (owner): modes renamed **Formatted** (was Live) and **Source**. "Rich Text" was rejected because on the Mac it means RTF. View ▸ Formatted ⌘1, View ▸ Source ⌘2. Variant ids (Formatted A, etc.) follow the new name; frame ids in the mockups still read `live-*`.
- 2026-12-08 (owner): richer Moss adopted: #4C7D0E light / #8FCC2C dark (icon tile gradient #6CA215 → #386606), replacing #5B7A1E / #9CC24A. All mockups switched.
- 2026-12-08 (owner, round 2): Source = variant B (one size, markers dimmed in the accent colour, SF Mono). Body face New York by default, with a Settings choice of New York or San Francisco. Accent Moss (since replaced by the richer Moss above). All round 2 picks made.
- 2026-12-08 (owner): Print, PDF and HTML export = variant C, same typography as Formatted (New York or the user's body font, ragged right).
- 2026-12-08 (owner): Formatted = variant A (Aa popover + Format menu; no selection bar). Link… is also in the text context menu. Markdown typed in Formatted stays visible as typed until the construct is closed, then converts to its style.
- 2026-12-08 (owner): demo both New York and SF Pro as the body face; SF Mono for Source (the raw view).
- 2026-12-08 (owner): 68-character centred column, margins absorb window width ("ok for now").
- 2026-12-08 (owner): mode switch is a toolbar segmented control plus View menu Formatted ⌘1, Source ⌘2.
- 2026-12-08 (owner): Formatted follows Gruber's “Prestructured WYSIWYG” (Daring Fireball, 27 Oct 2026): no visible markup. Reader mode dropped; two modes only.
- 2026-12-08 (owner): accent candidates Moss #5B7A1E / #9CC24A (leaning) and Plum #8E3A80 / #D884C8; show both.
- 2026-12-08 (owner): icon concept = a pilcrow cut into a page tile with one glass element breaking out. Superseded by the rename: final icon is a milkweed seed with silk in Moss glass (`~/Documents/GitHub/milkweed-icon/`).
- 2026-12-08: Name Pilcrow (¶). Superseded the same day by Milkweed.
- 2026-12-08 (owner): app renamed **Milkweed**. Search found no US trademark for software and no writing app with the name; Milkweed Editions (publisher) dominates search; milkweed.app is taken (receipt tool), milkweed.md looked open. Folder moved to `~/Documents/GitHub/Milkweed`, bundle id `com.danielmccullum.Milkweed`, targets `Milkweed*` (core thread, 2026-12-08).
- 2026-12-08: Three tracks run from one thread: core+shell (M1–M5), UI design, icon.

## Status
- 2026-12-08: Quick Look extension built (Contents/PlugIns/MilkweedQuickLook.appex, data-based HTML preview with the export stylesheet, sandboxed). About B (seed drift) built in `SeedDrift.swift`. Repo made public on GitHub.
- 2026-12-08: All UI picks made: Formatted A, Source B, Print C, New York (San Francisco in Settings), Moss #4C7D0E / #8FCC2C, About B with the GPL-3.0 line. Spec in `docs/DESIGN.md`; mockups in `docs/mockups/` (Proof campaign "Milkweed UI"), review PNGs in `docs/mockups/review/`.
- 2026-12-08 (owner): round 3 Settings and Export approved as drawn. New document hint shortened to "Type, or choose a style from Aa." Changed on disk: always reload silently with no unsaved edits; ask only when there are unsaved edits. Settings row "Reload Files Changed on Disk" removed.
- Open: Format-menu shortcuts are drafts (⌘' Block Quote, Code key, list keys), settled in M3. ⌘I = Italic is a FAMILY.md exception to record.
- Core thread: GPL-3.0 `LICENSE` is in the repo (2026-12-08). About B is specced for it to build. M3 carries the hidden-marker TextKit 2 risk.
