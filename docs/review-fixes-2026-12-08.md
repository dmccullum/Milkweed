# Review fixes, 2026-12-08

Sources: Codex (GPT-6 Astra), Gemini (relayed), Impeccable UI audit. Commits `1b145d4` and `f5004fe` on `main`. Unit tests 93 of 93 and self-test 170 of 170 pass.

## Fixed

| Source | Finding | Fix | Test |
|---|---|---|---|
| Gemini H1 | PDF folio traps on unspecified link coordinates | Non-finite or sentinel points fall back to the page's left edge and top | build + export self-test |
| Gemini H2 | ⌘-click opens any scheme or local file | `#anchor` scrolls to the heading; http, https and mailto open; local Markdown opens in Milkweed; other files show in the Finder; other schemes beep | `linkPolicy` |
| Gemini H3 | Live rewrites edits during undo, redo and paste | Undo and redo skip the rewrite; paste isn't counted as typing | self-test undo checks |
| Gemini H4 | Print from Finder or AppleScript drops the caller's callback | Forwards `document:didPrint:contextInfo:`; prints without a sheet when there is no window | self-test print |
| Codex | Heading ids collide (`a`, `a`, `a-1`) | Ids tracked; `a`, `a-1`, `a-1-1` | `headingIDsNeverCollide` |
| Codex | Body on `# Title #` keeps `#` | Closing sequence dropped | `closingHashesGo` |
| Codex | Quote markers leak into code text | Quote prefix kept as the line's container | `codeInQuotesKeepsTheQuote` |
| Codex | Indented code treated as text | Recognized; Monospaced and Body remove the 4-space indent | `indentedCode` |
| Codex | Bold on an empty line types `****hello` | Pair stays revealed with the caret inside | self-test empty bold |
| Codex, Gemini M9 | Copy as HTML loses bold and reference links | Selection widened to whole constructs; reference definitions added | — |
| Gemini M5 | FileWatcher loses a rename in a burst; leaks after close | Sticky rewatch flag; stopped watcher ignores late `watch` calls; deinit cancels | self-test atomic replace |
| Gemini M6 | Builder can index past the end | `sl + 1 <= el` guard; positions clamped | parse property tests |
| Gemini M7, Impeccable | List numerals in SF instead of New York | Numeral takes the line's first visible font | visual |
| Impeccable P1 | Copy icon near-invisible in dark mode | Fragment drawing uses the text view's appearance | visual |
| Impeccable P1 | Contrast of markers, checkbox borders, folios | Markers 78 % (100 % with Increase Contrast); export checkbox border 45 % / 42 %; folio 58 %; Live unchecked box uses secondary label colour | — |
| Impeccable P1 | Quotes and done tasks unstyled in Live | Quotes italic and secondary, emphasis inside turns upright; checked task lines secondary | visual |
| Impeccable P1 | Checkboxes and Copy are mouse-only | Format ▸ Mark as Checked (⇧⌘U); Edit ▸ Copy Code Block | self-test menu |
| Impeccable P2 | Negative widths on narrow panes | Clamped | — |
| Impeccable P2, Gemini low | Open Recent rebuilt on every edit and drag | Rebuilt only when the list changes | — |
| Impeccable P2 | Outline truncation, no levels for VoiceOver | Tooltip with the full title; label includes the level | — |
| Impeccable P2 (F12) | Silent reload | Reloads with “Reloaded “name” from disk” and Undo; asks Keep My Version / Reload only with unsaved edits | self-test conflict |
| Gemini low | `LSHandlerRank` Owner on imported types | Default | — |
| Gemini low | Stale `build/Pilcrow.app` | Deleted | — |
| Daniel | Sidebar toggle position and width | Toggle at the sidebar's trailing edge (as in Notes, Mail and Reminders on macOS 26.7); opens at 230 pt | visual |

## Rejected

| Finding | Reason |
|---|---|
| Gemini: `javascript:` hrefs survive in exported HTML with raw HTML on | Export reproduces the author's own Markdown, which can already hold `<script>`; Milkweed's own WebKit views run no script. ⌘-click now refuses the scheme. |
| Gemini M8: old Moss hex lingers | Already replaced with the richer Moss in `09bdf8a`. |

## Deferred

| Finding | Why |
|---|---|
| VoiceOver reads hidden syntax in Live | Filtering the accessibility text changes character offsets VoiceOver navigates by; needs its own pass with VoiceOver testing. Menu items now cover checkboxes and Copy. |
| Settings rows, slider, Show Outline, Make Default, View ▸ Zoom | Spec settled in the UI thread (Reload row removed); next build step. |
| Aa popover checkmarks and previews; word-count subtitle; new-document hint; Link sheet validation; heading spacing | UI polish pass after Settings. |
| Synchronous coordinated read on reload | Reads one file once per change; fine at Markdown sizes. Revisit if large files stall. |
| `setLink` on extended autolinks; `protectedEdit` on `**hello`; `PageRenderer.close()` during load; `pendingRestyle` merge; `newline(near:)` scan; HTMLRenderer double UTF-16 | Not yet reproduced; each needs a test first. |
| Live tables wider than the text column | TextKit 2 lays out one column; Quick Look and export widen dense tables. |
