/// The one stylesheet for print, PDF, exported HTML and the pasteboard: Print C (docs/DESIGN.md), Live's
/// typography on paper. The body face at the design's sizes (New York 18 / 29 px, headings 34 / 23 / 20; San
/// Francisco 16 / 26, headings 30 / 21 / 18), a 34 em column, ragged right with no hyphenation, 0.55 em between
/// blocks, SF Mono code at 0.86 em on the code fill (radius 5 inline, 10 blocks), Moss links and checkboxes.
///
/// Print is always light. With `darkOnScreen` the page follows the viewer's dark appearance on screen (page
/// #1E1E1E, text white at 88 %).
public enum Stylesheet {
    public static func css(darkOnScreen: Bool) -> String {
        darkOnScreen ? base + dark : base
    }

    /// `@page` margins from Page Setup, which replace the stylesheet's own (WebKit lays pages out by `@page`).
    static func pageRule(_ m: PageMargins) -> String {
        func pt(_ v: Double) -> String { String(format: "%.2fpt", v) }
        return "@page { margin: \(pt(m.top)) \(pt(m.right)) \(pt(m.bottom)) \(pt(m.left)); }\n"
    }

    /// White tick for a checked box (Live's tick, in a 16 × 16 box).
    private static let tick = "url(\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 16 16'%3E%3Cpath d='M4.2 8.5 6.9 11.2 12 5.1' fill='none' stroke='white' stroke-width='1.8' stroke-linecap='round' stroke-linejoin='round'/%3E%3C/svg%3E\")"

    static let base = """
    :root {
      color-scheme: light;
      --page: #ffffff;
      --text: #1d1d1f;
      --secondary: rgba(0, 0, 0, 0.55);
      --tertiary: rgba(0, 0, 0, 0.32);
      --rule: rgba(0, 0, 0, 0.12);
      --accent: #4c7d0e;
      --code: #f3f3f5;
      --mono: ui-monospace, "SF Mono", SFMono-Regular, Menlo, monospace;
      -webkit-print-color-adjust: exact;
      print-color-adjust: exact;
    }
    .face-new-york {
      --body: ui-serif, "New York", Georgia, serif;
      --size: 18px; --leading: 29px; --h1: 34px; --h2: 23px; --h3: 20px;
    }
    .face-san-francisco {
      --body: system-ui, -apple-system, "Helvetica Neue", sans-serif;
      --size: 16px; --leading: 26px; --h1: 30px; --h2: 21px; --h3: 18px;
    }
    @page { margin: 2.5cm 2.2cm; }
    html { background: var(--page); -webkit-text-size-adjust: 100%; text-size-adjust: 100%; }
    body {
      margin: 0;
      color: var(--text);
      font-family: var(--body);
      font-size: var(--size);
      line-height: var(--leading);
      text-align: left;
      -webkit-hyphens: manual;
      hyphens: manual;
      overflow-wrap: break-word;
      font-kerning: normal;
      text-rendering: optimizeLegibility;
    }
    main { max-width: 34em; margin: 0 auto; padding: 56px 28px 80px; }
    main > :first-child { margin-top: 0; }
    main > :last-child { margin-bottom: 0; }

    p, ul, ol, dl, blockquote, pre, table, hr, div.math.display, pre.front-matter { margin: 0 0 0.55em; }
    p { orphans: 2; widows: 2; }

    h1, h2, h3, h4, h5, h6 { font-weight: 700; margin: 1.1em 0 0.35em; break-after: avoid; page-break-after: avoid; }
    h1 { font-size: var(--h1); line-height: 1.22; margin: 0.4em 0 0.5em; letter-spacing: -0.01em; }
    h2 { font-size: var(--h2); line-height: 1.22; }
    h3 { font-size: var(--h3); line-height: 1.35; }
    h4, h5, h6 { font-size: 1em; line-height: var(--leading); }

    strong, b { font-weight: 700; }
    em, i { font-style: italic; }
    del, s { text-decoration: line-through; }
    a { color: var(--accent); text-decoration: underline; text-decoration-thickness: from-font; text-underline-offset: 0.12em; }

    ul, ol { padding-left: 1.5em; }
    li + li { margin-top: 0.15em; }
    li > ul, li > ol { margin: 0.15em 0 0; }
    li > p { margin: 0 0 0.55em; }
    li.task-list-item { list-style: none; }
    li.task-list-item.checked { color: var(--secondary); }
    li.task-list-item.checked > ul, li.task-list-item.checked > ol { color: var(--text); }
    li.task-list-item input[type="checkbox"] {
      -webkit-appearance: none;
      appearance: none;
      box-sizing: border-box;
      font-size: inherit;
      width: 0.85em;
      height: 0.85em;
      margin: 0 0.55em 0 -1.4em;
      vertical-align: -0.08em;
      border: 1.5px solid var(--tertiary);
      border-radius: 0.22em;
      background: transparent;
    }
    li.task-list-item input[type="checkbox"]:checked {
      border-color: var(--accent);
      background: var(--accent) \(tick) center / 100% no-repeat;
    }

    blockquote { margin-left: 0; margin-right: 0; padding-left: 0.9em; border-left: 3px solid var(--rule); color: var(--secondary); font-style: italic; }
    blockquote em, blockquote i { font-style: normal; }
    blockquote > :last-child { margin-bottom: 0; }

    code, kbd, samp, pre { font-family: var(--mono); }
    code { font-size: 0.86em; background: var(--code); border-radius: 5px; padding: 0.1em 0.3em; }
    pre { font-size: 0.86em; line-height: 1.55; background: var(--code); border-radius: 10px; padding: 0.8em 1em; overflow-x: auto; tab-size: 4; }
    pre code { font-size: 1em; background: none; border-radius: 0; padding: 0; }
    pre.front-matter { color: var(--secondary); }

    table { border-collapse: collapse; font-size: 0.92em; margin: 0.2em 0 0.6em; }
    th, td { padding: 0.22em 1.1em 0.22em 0; border-bottom: 1px solid var(--rule); vertical-align: top; }
    th code, td code { white-space: nowrap; }
    /* A dense table (HTMLRenderer marks it wide) may grow past the text column, up to the window, centred on it. */
    @media screen {
      table.wide { width: max-content; min-width: 100%; max-width: min(calc(100vw - 56px), 54em); position: relative; left: 50%; transform: translateX(-50%); }
    }
    th:last-child, td:last-child { padding-right: 0; }
    th { font-weight: 700; }
    th:not([align]), td:not([align]) { text-align: left; }
    tr { break-inside: avoid; page-break-inside: avoid; }

    hr { border: 0; border-top: 1px solid var(--rule); margin: 1.2em 0; }
    img { max-width: 100%; height: auto; }

    sup.footnote-ref { font-size: 0.7em; line-height: 0; }
    sup.footnote-ref a { color: var(--accent); text-decoration: none; }
    section.footnotes { font-size: 0.85em; line-height: 1.5; color: var(--secondary); border-top: 1px solid var(--rule); padding-top: 0.5em; margin-top: 1.2em; }
    section.footnotes ol { margin-bottom: 0; }
    a.footnote-backref { text-decoration: none; }

    .math { font-family: var(--mono); font-size: 0.86em; }
    div.math.display { text-align: center; white-space: pre-wrap; }

    @media print {
      html { background: none; }
      main { padding: 0; }
      pre { white-space: pre-wrap; overflow-x: visible; }
      img, figure { break-inside: avoid; page-break-inside: avoid; }
    }

    """

    static let dark = """
    @media screen and (prefers-color-scheme: dark) {
      :root {
        color-scheme: dark;
        --page: #1e1e1e;
        --text: rgba(255, 255, 255, 0.88);
        --secondary: rgba(255, 255, 255, 0.55);
        --tertiary: rgba(255, 255, 255, 0.32);
        --rule: rgba(255, 255, 255, 0.14);
        --accent: #8fcc2c;
        --code: #2a2a2c;
      }
    }

    """
}
