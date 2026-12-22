#!/usr/bin/env python3
"""Builds the Milkweed UI mockups as Proof v2 designs.

Writes Designs/<Name>/<source>.html and the .proofdesign markers. Run from anywhere:
    python3 docs/mockups/build.py
Markers keep their ids across runs (read back if present).
"""
import json, os, random, time, html

ROOT = os.path.dirname(os.path.abspath(__file__))
W, H = 1440, 960  # frame size
WIN_W, WIN_H = 1320, 860

ACCENTS = {
    "Moss":  ("#4C7D0E", "#8FCC2C"),
    "Plum":  ("#8E3A80", "#D884C8"),
}
MODE_NAMES = {"live": "Formatted", "source": "Source", "print": "Print and PDF"}  # owner renamed Live to Formatted (2026-12-08)
DEFAULT_ACCENT = "Moss"  # owner picked the richer Moss (2026-12-08); Plum kept for the accent comparison frame

FACES = {
    "ny":   ("New York", "ui-serif, 'New York', Georgia, serif", 18, 1.6),
    "sf":   ("SF Pro", "-apple-system, system-ui, 'SF Pro Text', sans-serif", 16, 1.6),
    "mono": ("SF Mono", "ui-monospace, 'SF Mono', Menlo, monospace", 15, 1.7),
}

# ---------------------------------------------------------------- ids

ULID_ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"

def ulid():
    t = int(time.time() * 1000)
    s = ""
    for _ in range(10):
        s = ULID_ALPHABET[t % 32] + s
        t //= 32
    return s + "".join(random.choice(ULID_ALPHABET) for _ in range(16))

def now():
    return time.strftime("%Y-%m-%dT%H:%M:%S%z")

BY = {"name": "Claude (Milkweed UI thread)", "kind": "agent"}

def write_marker(path, data):
    if os.path.exists(path):
        old = json.load(open(path))
        data["id"] = old["id"]
        data["created"] = old["created"]
        data["parent"] = old.get("revision")
    else:
        data["id"] = ulid()
        data["created"] = now()
        data["parent"] = None
    data["revision"] = ulid()
    data["createdBy"] = BY
    with open(path, "w") as f:
        json.dump(data, f, indent=2, ensure_ascii=False)
        f.write("\n")
    return data["id"]

# ---------------------------------------------------------------- shared CSS

BASE_CSS = """
*{box-sizing:border-box;margin:0;padding:0}
html,body{background:#d9d9de}
body{font-family:-apple-system,system-ui,sans-serif;-webkit-font-smoothing:antialiased}
.frame{position:relative;width:%(W)dpx;height:%(H)dpx;overflow:hidden;margin:0 0 40px 0}
.frame.light{--bg:#ffffff;--fg:#1d1d1f;--fg2:rgba(0,0,0,.55);--fg3:rgba(0,0,0,.32);--rule:rgba(0,0,0,.1);
  --side:rgba(246,246,248,.78);--glass:rgba(255,255,255,.62);--glassedge:rgba(255,255,255,.9);--code:#f5f5f7;
  --desk:linear-gradient(135deg,#e9e4ee 0%%,#d8dde6 55%%,#e6e1da 100%%);--paper:#fff;--deskflat:#e8e8ec}
.frame.dark{--bg:#1e1e1e;--fg:rgba(255,255,255,.88);--fg2:rgba(255,255,255,.55);--fg3:rgba(255,255,255,.3);--rule:rgba(255,255,255,.12);
  --side:rgba(40,40,42,.78);--glass:rgba(60,60,64,.55);--glassedge:rgba(255,255,255,.14);--code:#2a2a2c;
  --desk:linear-gradient(135deg,#2a2233 0%%,#1b2230 55%%,#2b2620 100%%);--paper:#262628;--deskflat:#151516}
.frame{background:var(--desk);color:var(--fg)}
.label{position:absolute;z-index:9;left:28px;top:22px;font:600 15px/1 -apple-system,system-ui;color:var(--fg);letter-spacing:.01em}
.label small{font-weight:400;color:var(--fg2);margin-left:10px}
/* window */
.win{position:absolute;left:%(WL)dpx;top:%(WT)dpx;width:%(WIN_W)dpx;height:%(WIN_H)dpx;border-radius:26px;background:var(--bg);
  box-shadow:0 0 0 .5px rgba(0,0,0,.25),0 30px 80px rgba(0,0,0,.28);overflow:hidden}
.dark .win{box-shadow:0 0 0 .5px rgba(255,255,255,.18),0 30px 80px rgba(0,0,0,.6)}
.side{position:absolute;left:8px;top:8px;bottom:8px;width:236px;border-radius:18px;background:var(--side);
  -webkit-backdrop-filter:blur(30px);backdrop-filter:blur(30px);box-shadow:inset 0 0 0 .5px var(--glassedge)}
.lights{position:absolute;left:22px;top:22px;display:flex;gap:9px}
.lights i{width:13px;height:13px;border-radius:50%%;display:block}
.lights i:nth-child(1){background:#ff5f57}.lights i:nth-child(2){background:#febc2e}.lights i:nth-child(3){background:#28c840}
.side h6{position:absolute;top:64px;left:18px;font:600 11px/1 -apple-system;color:var(--fg3);letter-spacing:.02em}
.outline{position:absolute;top:84px;left:8px;right:8px;list-style:none;font:13px/1.25 -apple-system}
.outline li{padding:6px 10px;border-radius:8px;color:var(--fg);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.outline li.l2{padding-left:24px;color:var(--fg2)}
.outline li.on{background:color-mix(in srgb,var(--accent) 16%%,transparent);color:var(--accent);font-weight:600}
.side .count{position:absolute;bottom:16px;left:18px;font:11px/1 -apple-system;color:var(--fg3)}
/* toolbar */
.tb{position:absolute;left:252px;right:0;top:0;height:60px;display:flex;align-items:center;padding:0 14px 0 16px;gap:12px}
.glass{background:var(--glass);-webkit-backdrop-filter:blur(20px) saturate(1.6);backdrop-filter:blur(20px) saturate(1.6);
  box-shadow:inset 0 0 0 .5px var(--glassedge),0 1px 6px rgba(0,0,0,.08);border-radius:999px}
.tbtn{height:36px;min-width:36px;display:flex;align-items:center;justify-content:center;color:var(--fg2);font:15px/1 -apple-system}
.title{display:flex;flex-direction:column;justify-content:center;margin-left:4px}
.title b{font:600 14px/1.15 -apple-system;color:var(--fg)}
.title span{font:12px/1.2 -apple-system;color:var(--fg2)}
.spacer{flex:1}
.seg{display:flex;height:36px;padding:3px;gap:2px}
.seg span{padding:0 15px;display:flex;align-items:center;border-radius:999px;font:500 13px/1 -apple-system;color:var(--fg)}
.seg span.on{background:var(--accent);color:#fff}
.dark .seg span.on{color:#1e1e1e}
svg.ic{width:17px;height:17px;stroke:currentColor;fill:none;stroke-width:1.6;stroke-linecap:round;stroke-linejoin:round}
/* content area */
.content{position:absolute;left:252px;right:0;top:60px;bottom:0;overflow:hidden}
.col{position:relative;width:68ch;margin:28px auto 0}
"""

def base_css():
    return BASE_CSS % dict(W=W, H=H, WIN_W=WIN_W, WIN_H=WIN_H, WL=(W - WIN_W) // 2, WT=H - WIN_H - 24)

def accent_vars(name=DEFAULT_ACCENT):
    l, d = ACCENTS[name]
    return f".frame.light{{--accent:{l}}}.frame.dark{{--accent:{d}}}"

ICON_SIDEBAR = '<svg class="ic" viewBox="0 0 20 20"><rect x="2.5" y="3.5" width="15" height="13" rx="3"/><path d="M7.5 3.5v13"/></svg>'
ICON_SHARE = '<svg class="ic" viewBox="0 0 20 20"><path d="M10 2.8v10M6.6 6.1 10 2.8l3.4 3.3"/><path d="M6.5 9H5.2a1.7 1.7 0 0 0-1.7 1.7v5a1.7 1.7 0 0 0 1.7 1.7h9.6a1.7 1.7 0 0 0 1.7-1.7v-5A1.7 1.7 0 0 0 14.8 9h-1.3"/></svg>'

OUTLINE = [("The Pilcrow", 1), ("How the mark changed", 2), ("In print", 2), ("Checklist", 2)]

def window(mode, body, on=0, aa=None, overlay=""):
    segs = "".join(f'<span class="{"on" if m == mode else ""}">{m}</span>' for m in ("Formatted", "Source"))
    items = "".join(
        f'<li class="{"l2" if lvl == 2 else ""}{" on" if i == on else ""}">{html.escape(t)}</li>'
        for i, (t, lvl) in enumerate(OUTLINE))
    sub = "1,284 words · Edited"
    aa_html = "" if aa is None else f'<div class="tbtn glass aa{" on" if aa else ""}">Aa</div>'
    return f"""
<div class="win">{overlay}
  <div class="content">{body}</div>
  <div class="side"><div class="lights"><i></i><i></i><i></i></div>
    <h6>Outline</h6><ul class="outline">{items}</ul><div class="count">4 headings</div></div>
  <div class="tb">
    <div class="tbtn glass">{ICON_SIDEBAR}</div>
    <div class="title"><b>Field Notes.md</b><span>{sub}</span></div>
    <div class="spacer"></div>
    {aa_html}<div class="seg glass">{segs}</div>
    <div class="tbtn glass">{ICON_SHARE}</div>
  </div>
</div>"""

def frame(fid, theme, label, sub, inner, option_of=None, option=None, fmt="mac-1440x960"):
    attrs = f'class="frame {theme}" id="{fid}" data-format="{fmt}"'
    if option_of:
        attrs += f' data-option-of="{option_of}" data-option="{html.escape(option)}"'
    return f'<section {attrs}><div class="label">{html.escape(label)}<small>{html.escape(sub)}</small></div>{inner}</section>\n'

def page(title, css, frames):
    return f"""<!DOCTYPE html>
<html lang="en-US"><head><meta charset="utf-8"><title>{html.escape(title)}</title>
<style>{base_css()}{css}</style></head>
<body>
{frames}</body></html>
"""

# ---------------------------------------------------------------- editor text (Formatted / Source)
# One structure; CSS decides what each mode shows.
#  .mk  = Markdown marker (.bm block marker, .im inline marker)
#  .rd  = rendered stand-in for a hidden marker (bullet, checkbox, footnote number)
#  .src = shown only when the block shows its source; .ren = shown only when rendered

def mk(t, cls="im"):
    return f'<span class="mk {cls}">{html.escape(t)}</span>'

def doc_editor(face_css):
    E = []
    E.append(f'''<div class="blk fm"><div class="src">{mk("---","bm")}<br><span class="fmk">title:</span> Field Notes on the Pilcrow<br><span class="fmk">tags:</span> [typography, history]<br>{mk("---","bm")}</div>
<div class="ren"><span class="pill">title · Field Notes on the Pilcrow</span><span class="pill">tags · typography, history</span></div></div>''')
    E.append(f'<div class="blk h1" data-g="H1">{mk("# ","bm hang")}The Pilcrow</div>')
    E.append('<div class="blk p caret-line" data-g="¶">Before paragraphs were broken by white space, scribes marked them with a '
             f'<span class="caret-el">{mk("**")}<b>pilc<span class="caret"></span>row</b>{mk("**")}</span>'
             f', a ¶ drawn in red ink by a <span class="selw">{{SELBAR}}{mk("*")}<i>rubricator</i>{mk("*")}</span> after the text was copied.'
             f'<span class="srci">{mk("[^1]")}</span><span class="reni">{mk("[^")}<span class="fnref">1</span>{mk("]")}</span></div>')
    E.append(f'<div class="blk h2" data-g="H2">{mk("## ","bm hang")}How the mark changed</div>')
    E.append('<div class="blk li ol"><span class="num">1.</span> Medieval scribes wrote a C for ' + mk("*") + '<i>capitulum</i>' + mk("*") + '.</div>')
    E.append('<div class="blk li ol"><span class="num">2.</span> A vertical stroke was added, then a second.</div>')
    E.append('<div class="blk li ol"><span class="num">3.</span> The bowl was filled in.</div>')
    E.append(f'<div class="blk quote" data-g="Quote">{mk("> ","bm hang")}The blank line we use today is the space the rubricator never got to.</div>')
    E.append(f'<div class="blk h2" data-g="H2">{mk("## ","bm hang")}In print</div>')
    E.append('''<div class="blk table" data-g="Table"><div class="src"><span class="mk">|</span> Era   <span class="mk">|</span> Mark       <span class="mk">|</span> Ink <span class="mk">|</span><br><span class="mk">|---|---|---|</span><br><span class="mk">|</span> 1200s <span class="mk">|</span> C          <span class="mk">|</span> red <span class="mk">|</span><br><span class="mk">|</span> 1400s <span class="mk">|</span> ¶          <span class="mk">|</span> red <span class="mk">|</span><br><span class="mk">|</span> 1900s <span class="mk">|</span> blank line <span class="mk">|</span> none <span class="mk">|</span></div>
<table class="ren"><tr><th>Era</th><th>Mark</th><th>Ink</th></tr><tr><td>1200s</td><td>C</td><td>red</td></tr><tr><td>1400s</td><td>¶</td><td>red</td></tr><tr><td>1900s</td><td>blank line</td><td>none</td></tr></table></div>''')
    E.append('<div class="blk p">Euler wrote ' + '<span class="srci"><span class="mk">$</span>e^{i\\pi} + 1 = 0<span class="mk">$</span></span><span class="reni">' + mk("$") + '<span class="math"><i>e</i><sup><i>iπ</i></sup> + 1 = 0</span>' + mk("$") + '</span>'
             + '; Swift draws it with ' + mk("`") + '<code>mark.draw()</code>' + mk("`") + '.</div>')
    E.append(f'<div class="blk h2" data-g="H2">{mk("## ","bm hang")}Checklist</div>')
    E.append(f'<div class="blk li task">{mk("- [x] ","bm hang")}<span class="rd box on"></span>Read Houston, {mk("*")}<i>Shady Characters</i>{mk("*")}</div>')
    E.append(f'<div class="blk li task">{mk("- [ ] ","bm hang")}<span class="rd box"></span>Find a 15th-century example</div>')
    E.append(f'<div class="blk fndef"><span class="srci">{mk("[^1]:")} Keith Houston, {mk("*")}<i>Shady Characters</i>{mk("*")} (2013), ch. 1.</span><span class="reni"><span class="fnref">1</span> Keith Houston, <i>Shady Characters</i> (2013), ch. 1.</span></div>')
    return '<div class="ed col">' + "\n".join(E) + '</div>'

EDITOR_CSS = """
.ed{font-family:var(--face);font-size:var(--fs);line-height:var(--lh);color:var(--fg)}
.ed .blk{position:relative;margin:0 0 .55em}
.ed .h1{font-size:1.9em;line-height:1.2;font-weight:700;margin:.4em 0 .5em;letter-spacing:-.01em}
.ed .h2{font-size:1.3em;line-height:1.3;font-weight:700;margin:1.1em 0 .35em}
.ed .li{padding-left:1.6em;margin-bottom:.15em}
.ed .li .num{position:absolute;left:0;color:var(--fg2);font-variant-numeric:tabular-nums}
.ed .quote{padding-left:1em;color:var(--fg2);font-style:italic}
.ed code{font-family:ui-monospace,'SF Mono',monospace;font-size:.86em;background:var(--code);padding:.1em .3em;border-radius:5px}
.ed .math{font-family:ui-serif,'New York',serif}
.ed .fnref{font-size:.7em;vertical-align:super;color:var(--accent)}
.ed .fm{font-family:ui-monospace,'SF Mono',monospace;font-size:.78em;line-height:1.6;color:var(--fg2)}
.ed .fmk{color:var(--fg3)}
.ed .pill{display:inline-block;font:12px/1 -apple-system;color:var(--fg2);background:var(--code);border-radius:999px;padding:6px 10px;margin:0 6px 0 0}
.ed .table .src{font-family:ui-monospace,'SF Mono',monospace;font-size:.82em;white-space:pre;line-height:1.6}
.ed table{border-collapse:collapse;font-size:.92em;margin:.2em 0 .4em}
.ed th,.ed td{text-align:left;padding:.3em 1.4em .3em 0;border-bottom:1px solid var(--rule)}
.ed th{font-weight:600}
.ed .rd.box{display:none;width:.95em;height:.95em;border-radius:.25em;border:1.5px solid var(--fg3);position:absolute;left:.1em;top:.32em}
.ed .rd.box.on{background:var(--accent);border-color:var(--accent)}
.ed .rd.box.on::after{content:"";position:absolute;left:.28em;top:.08em;width:.25em;height:.5em;border:solid #fff;border-width:0 .12em .12em 0;transform:rotate(45deg)}
.ed .task{padding-left:1.6em}
.ed .caret{display:inline-block;width:2px;height:1.15em;background:var(--accent);vertical-align:-.2em;margin:0 -1px}
.ed .mk{color:var(--fg3)}
/* default: rendered blocks hidden; modes override */
.ed .ren{display:none}
.ed .srci{display:none}.ed .reni{display:inline}
.source .ed .srci{display:inline}.source .ed .reni{display:none}
.ed .fndef{font-size:.85em;color:var(--fg2);border-top:1px solid var(--rule);padding-top:.5em;margin-top:1.2em}
.ed.col{width:34em}.source .ed.col{width:68ch}
"""

# Formatted variants -------------------------------------------------------------
LIVE_COMMON = """
.live .ed .mk{display:none}
.live .ed .src{display:none}.live .ed .ren{display:block}
.live .ed table.ren{display:table}
.live .ed .rd.box{display:inline-block}
.live .ed .quote{border-left:3px solid var(--rule);padding-left:.9em}
.live .ed .task{padding-left:1.6em}
"""
LIVE_VARIANTS = {
    # Round 2 (owner, 2026-12-08): prestructured WYSIWYG after Gruber; no Markdown markers in Formatted at all.
    "A": ("Style menu", "No markers. Preset styles from a Format menu and an Aa toolbar popover, as in Notes.",
          ""),
    "B": ("Selection bar", "No markers. Selecting text shows a floating bar: style, bold, italic, code, link.",
          """.live.vB .ed .caret{display:none}
.live.vB .ed .selw{position:relative;background:color-mix(in srgb,var(--accent) 26%,transparent);border-radius:2px}"""),
    "C": ("Gutter hints", "No markers. Block type shows in the left margin as a faint label; the caret's block is marked.",
          """.live.vC .ed .blk[data-g]::before{content:attr(data-g);position:absolute;right:100%;margin-right:1.1em;top:.35em;font:600 11px/1 -apple-system,system-ui;letter-spacing:.04em;color:var(--fg3)}
.live.vC .ed .blk.h1[data-g]::before{top:1.1em}.live.vC .ed .blk.h2[data-g]::before{top:.5em}
.live.vC .ed .blk.caret-line[data-g]::before{color:var(--accent);font-size:15px;top:.2em}"""),
}

AA_POPOVER = """<div class="pop glass2"><div class="prow sel">Body</div><div class="prow" style="font-size:20px;font-weight:700">Title</div>
<div class="prow" style="font-size:17px;font-weight:700">Heading</div><div class="prow" style="font-size:15px;font-weight:600">Subheading</div>
<div class="prow" style="font-family:ui-monospace,monospace">Monospaced</div><div class="psep"></div>
<div class="prow">Bulleted List</div><div class="prow">Numbered List</div><div class="prow">Checklist</div><div class="prow">Block Quote</div><div class="psep"></div>
<div class="pbtns"><span><b>B</b></span><span><i>I</i></span><span><s>S</s></span><span style="font-family:ui-monospace,monospace;font-size:12px">{ }</span><span>Link…</span></div></div>"""

SEL_BAR = """<span class="fbar glass2"><span class="fsty">Body ▾</span><span><b>B</b></span><span class="on"><i>I</i></span><span><s>S</s></span><span style="font-family:ui-monospace,monospace;font-size:12px">{ }</span><span>Link…</span></span>"""

PRESTRUCT_CSS = """
.glass2{background:var(--glass);-webkit-backdrop-filter:blur(24px) saturate(1.8);backdrop-filter:blur(24px) saturate(1.8);box-shadow:inset 0 0 0 .5px var(--glassedge),0 8px 30px rgba(0,0,0,.18)}
.glass2{background:#fafafc}.dark .glass2{background:#303034}
.pop{position:absolute;right:250px;top:62px;width:230px;border-radius:18px;padding:8px;font:14px/1.2 -apple-system,system-ui;color:var(--fg);z-index:5}
.pop .prow{padding:6px 10px 6px 28px;border-radius:9px;position:relative;line-height:1.3;white-space:nowrap}
.pop .prow.sel{background:var(--accent);color:#fff}
.dark .pop .prow.sel{color:#1e1e1e}
.pop .prow.sel::before{content:"✓";position:absolute;left:10px}
.pop .psep{height:1px;background:var(--rule);margin:5px 8px}
.pop .pbtns{display:flex;gap:4px;padding:2px}
.pop .pbtns span{flex:1;text-align:center;padding:7px 0;border-radius:8px;font-size:14px}
.tbtn.aa{font:600 15px/1 -apple-system;color:var(--fg);padding:0 12px}
.tbtn.aa.on{background:color-mix(in srgb,var(--accent) 18%,var(--glass));color:var(--accent)}
.fbar{position:absolute;left:50%;bottom:calc(100% + 4px);transform:translateX(-50%);display:flex;gap:2px;padding:4px;border-radius:999px;white-space:nowrap;font:500 14px/1 -apple-system,system-ui;color:var(--fg);z-index:4}
.fbar span{padding:8px 11px;border-radius:999px}
.fbar span.on{background:var(--accent);color:#fff}
.dark .fbar span.on{color:#1e1e1e}
.fbar .fsty{color:var(--fg2)}
"""

# Source variants -----------------------------------------------------------
SOURCE_COMMON = """
.source .ed .mk{display:inline}
.source .ed .quote{font-style:italic}
.source .ed .li.task{padding-left:0}
.source .ed .li.ol{padding-left:1.6em}
"""
SOURCE_VARIANTS = {
    "A": ("Dimmed markers, styled", "Every marker visible at low contrast; headings keep their size (Paper).",
          ".source.vA .ed .mk{opacity:.85}"),
    "B": ("One size, accent markers", "All lines the body size; headings bold; markers dimmed in the accent colour (MarkEdit).",
          """.source.vB .ed .h1,.source.vB .ed .h2{font-size:1em;line-height:inherit;margin:1em 0 .3em}
.source.vB .ed .h1{margin-top:.2em}
.source.vB .ed .mk{color:var(--accent);opacity:.6}"""),
    "C": ("Hanging markers", "Block markers hang in the left margin so text edges stay aligned (iA Writer).",
          """.source.vC .ed .mk{opacity:.85}
.source.vC .ed .mk.bm.hang{position:absolute;right:100%;margin-right:.35em;white-space:pre}
.source.vC .ed .li.task{padding-left:0}
.source.vC .ed .quote{padding-left:0}
.source.vC .ed .li.ol{padding-left:0}.source.vC .ed .li .num{left:auto;right:100%;margin-right:.35em}"""),
}

# Reader --------------------------------------------------------------------
def doc_print():
    return """
<h1>The Pilcrow</h1>
<p class="meta">Field Notes on the Pilcrow · typography, history</p>
<p>Before paragraphs were broken by white space, scribes marked them with a <b>pilcrow</b>, a ¶ drawn in red ink by a <i>rubricator</i> after the text was copied.<sup class="fn">1</sup></p>
<h2>How the mark changed</h2>
<ol><li>Medieval scribes wrote a C for <i>capitulum</i>.</li><li>A vertical stroke was added, then a second.</li><li>The bowl was filled in.</li></ol>
<blockquote>The blank line we use today is the space the rubricator never got to.</blockquote>
<h2>In print</h2>
<table><tr><th>Era</th><th>Mark</th><th>Ink</th></tr><tr><td>1200s</td><td>C</td><td>red</td></tr><tr><td>1400s</td><td>¶</td><td>red</td></tr><tr><td>1900s</td><td>blank line</td><td>none</td></tr></table>
<p>Euler wrote <span class="math"><i>e</i><sup><i>iπ</i></sup> + 1 = 0</span>; Swift draws it with <code>mark.draw()</code>.</p>
<h2>Checklist</h2>
<ul class="tasks"><li class="done">Read Houston, <i>Shady Characters</i></li><li>Find a 15th-century example</li></ul>
<div class="notes"><p><sup>1</sup> Keith Houston, <i>Shady Characters</i> (2013), ch. 1.</p></div>
"""

PRINT_CSS = """
.desk{position:absolute;inset:0;background:var(--deskflat)}
.sheet{position:absolute;left:50%;top:64px;width:680px;height:880px;margin-left:-340px;background:#fff;color:#1d1d1f;
  --fg:#1d1d1f;--fg2:rgba(0,0,0,.55);--fg3:rgba(0,0,0,.32);--rule:rgba(0,0,0,.12);--code:#f3f3f5;
  box-shadow:0 1px 3px rgba(0,0,0,.15),0 12px 36px rgba(0,0,0,.14);padding:58px 64px;overflow:hidden}
.sheet .rd-doc{zoom:.66;width:836px}
.sheet .folio{position:absolute;bottom:26px;left:0;right:0;text-align:center;font:10px -apple-system,system-ui;color:rgba(0,0,0,.45)}
.rd-doc{color:var(--fg)}
.rd-doc code{font-family:ui-monospace,'SF Mono',monospace;font-size:.86em;background:var(--code);padding:.1em .3em;border-radius:5px}
.rd-doc table{border-collapse:collapse}
.rd-doc .math{font-family:ui-serif,'New York',serif}
.rd-doc ul.tasks{list-style:none;padding-left:0}
.rd-doc ul.tasks li{position:relative;padding-left:1.6em}
.rd-doc ul.tasks li::before{content:"";position:absolute;left:.1em;top:.35em;width:.85em;height:.85em;border-radius:.22em;border:1.5px solid var(--fg3)}
.rd-doc ul.tasks li.done::before{background:var(--accent);border-color:var(--accent)}
.rd-doc ul.tasks li.done::after{content:"";position:absolute;left:.4em;top:.45em;width:.22em;height:.45em;border:solid #fff;border-width:0 .12em .12em 0;transform:rotate(45deg)}
.rd-doc ul.tasks li.done{color:var(--fg2)}
"""
PRINT_VARIANTS = {  # Print and PDF style (Reader mode dropped by owner 2026-12-08)
    "A": ("Book", "New York, justified and hyphenated, indented paragraphs, centred title, small-caps heads.",
          """.reader.vA .rd-doc{font-family:ui-serif,'New York',serif;font-size:17px;line-height:1.6;text-align:justify;-webkit-hyphens:auto;hyphens:auto;hanging-punctuation:first allow-end}
.reader.vA .rd-doc h1{font-size:32px;font-weight:600;text-align:center;margin:6px 0 2px;letter-spacing:.01em}
.reader.vA .rd-doc .meta{text-align:center;font-variant:small-caps;letter-spacing:.06em;color:var(--fg2);margin-bottom:18px;text-indent:0}
.reader.vA .rd-doc h2{font-size:19px;font-weight:600;font-variant:all-small-caps;letter-spacing:.08em;text-align:center;margin:20px 0 8px;color:var(--fg2)}
.reader.vA .rd-doc p{margin:0}
.reader.vA .rd-doc p+p{text-indent:1.5em}
.reader.vA .rd-doc ol{margin:8px 0 8px 1.6em}
.reader.vA .rd-doc blockquote{margin:14px 2em;font-style:italic;text-align:left}
.reader.vA .rd-doc table{margin:10px auto}
.reader.vA .rd-doc th{font-weight:600;font-variant:small-caps;letter-spacing:.05em;border-bottom:1px solid var(--fg3)}
.reader.vA .rd-doc th,.reader.vA .rd-doc td{padding:4px 22px;text-align:left}
.reader.vA .rd-doc .fn{color:var(--accent);font-size:.68em}
.reader.vA .rd-doc ul.tasks{margin:6px 0}
.reader.vA .rd-doc .notes{margin-top:22px;border-top:1px solid var(--rule);padding-top:8px;font-size:14px;text-align:left}"""),
    "B": ("Document", "SF Pro, ragged right, ruled headings, boxed tables (GitHub-like).",
          """.reader.vB .rd-doc{font-family:-apple-system,system-ui,sans-serif;font-size:16px;line-height:1.6}
.reader.vB .rd-doc h1{font-size:32px;font-weight:700;padding-bottom:10px;border-bottom:1px solid var(--rule);margin:8px 0 6px}
.reader.vB .rd-doc .meta{color:var(--fg2);font-size:13px;margin-bottom:18px}
.reader.vB .rd-doc h2{font-size:21px;font-weight:700;padding-bottom:6px;border-bottom:1px solid var(--rule);margin:26px 0 12px}
.reader.vB .rd-doc p{margin:0 0 14px}
.reader.vB .rd-doc ol{margin:0 0 14px 1.6em}
.reader.vB .rd-doc blockquote{border-left:3px solid var(--accent);padding:0 0 0 14px;color:var(--fg2);margin:0 0 14px}
.reader.vB .rd-doc table{margin:0 0 14px;font-size:14px}
.reader.vB .rd-doc th,.reader.vB .rd-doc td{border:1px solid var(--rule);padding:6px 14px;text-align:left}
.reader.vB .rd-doc tr:nth-child(even) td{background:var(--code)}
.reader.vB .rd-doc .fn{color:var(--accent)}
.reader.vB .rd-doc .notes{font-size:13px;color:var(--fg2);border-top:1px solid var(--rule);padding-top:8px}"""),
    "C": ("Same as Formatted", "Prints exactly as Formatted shows the file: New York, ragged right, same scale.",
          """.reader.vC .rd-doc{font-family:ui-serif,'New York',serif;font-size:18px;line-height:1.6}
.reader.vC .rd-doc h1{font-size:1.9em;line-height:1.2;font-weight:700;margin:0 0 .2em}
.reader.vC .rd-doc .meta{color:var(--fg2);font:13px -apple-system,system-ui;margin-bottom:1em}
.reader.vC .rd-doc h2{font-size:1.3em;font-weight:700;margin:1.1em 0 .35em}
.reader.vC .rd-doc p{margin:0 0 .55em}
.reader.vC .rd-doc ol{margin:0 0 .55em 1.6em}
.reader.vC .rd-doc blockquote{border-left:3px solid var(--rule);padding-left:.9em;color:var(--fg2);font-style:italic;margin:0 0 .55em}
.reader.vC .rd-doc table{margin:.2em 0 .6em;font-size:.92em}
.reader.vC .rd-doc th,.reader.vC .rd-doc td{text-align:left;padding:.3em 1.4em .3em 0;border-bottom:1px solid var(--rule)}
.reader.vC .rd-doc .fn{color:var(--accent);font-size:.7em}
.reader.vC .rd-doc .notes{font-size:.8em;color:var(--fg2);border-top:1px solid var(--rule);padding-top:.5em;margin-top:1em}"""),
}

# ---------------------------------------------------------------- designs

def face_vars(key):
    name, fam, fs, lh = FACES[key]
    return f"--face:{fam};--fs:{fs}px;--lh:{lh}"

def build_modes():
    css = accent_vars() + EDITOR_CSS + PRESTRUCT_CSS + LIVE_COMMON + SOURCE_COMMON + PRINT_CSS
    css += "".join(v[2] for v in LIVE_VARIANTS.values())
    css += "".join(v[2] for v in SOURCE_VARIANTS.values())
    css += "".join(v[2] for v in PRINT_VARIANTS.values())
    css += ".content{%s}.source .content{%s}" % (face_vars("ny"), face_vars("mono"))
    frames = ""
    for mode, variants in (("live", LIVE_VARIANTS), ("source", SOURCE_VARIANTS), ("print", PRINT_VARIANTS)):
        for theme in (("light",) if mode == "print" else ("light", "dark")):
            main = f"{mode}-{theme}"
            for v, (vname, desc, _) in variants.items():
                if mode == "print":
                    inner = (f'<div class="reader v{v} desk"><div class="sheet"><div class="rd-doc">{doc_print()}</div>'
                             f'<div class="folio">Field Notes.md · 1</div></div></div>')
                    label = f"Print and PDF {v} · {vname}"
                else:
                    body = doc_editor(None).replace("{SELBAR}", SEL_BAR if (mode == "live" and v == "B") else "")
                    inner = (f'<div class="{mode} v{v}" style="position:absolute;inset:0">'
                             f'{window(MODE_NAMES[mode], body, aa=(v == "A" and mode == "live"), overlay=(AA_POPOVER if (mode == "live" and v == "A") else ""))}</div>')
                    label = f"{MODE_NAMES[mode]} {v} · {vname}"
                sub = f"{theme.capitalize()}. {desc}" if mode != "print" else f"Letter page, 100 %. {desc}"
                if v == "A":
                    frames += frame(main, theme, label, sub, inner)
                else:
                    frames += frame(f"{v.lower()}-{main}", theme, label, sub, inner, option_of=main, option=f"{v} · {vname}")
    return page("Milkweed modes", css, frames)

def specimen(key):
    name, fam, fs, lh = FACES[key]
    return f"""
<div class="spec" style="font-family:{fam};font-size:{fs}px;line-height:{lh};width:{"68ch" if key=="mono" else "34em"}">
  <div class="h1">The Pilcrow</div>
  <p>Before paragraphs were broken by white space, scribes marked them with a <b>pilcrow</b>, a ¶ drawn in red ink by a <i>rubricator</i> after the text was copied. Lining 1234567890 and “curly quotes” — dashes – and a <a>link to Houston</a>.<sup class="fn">1</sup></p>
  <div class="h2">How the mark changed</div>
  <ol><li>Medieval scribes wrote a C for <i>capitulum</i>.</li><li>A vertical stroke was added, then a second.</li></ol>
  <blockquote>The blank line we use today is the space the rubricator never got to.</blockquote>
  <div class="h3">Code and tables</div>
  <pre><span class="kw">let</span> mark = <span class="st">"\\u{{00B6}}"</span>   <span class="cm">// ¶</span>
mark.draw(in: rect, color: .<span class="kw">red</span>)</pre>
  <table><tr><th>Era</th><th>Mark</th><th>Ink</th></tr><tr><td>1200s</td><td>C</td><td>red</td></tr><tr><td>1400s</td><td>¶</td><td>red</td></tr></table>
</div>"""

def type_notes(key):
    name, fam, fs, lh = FACES[key]
    rows = [("Body", f"{name} {fs} / {round(fs*lh)}"), ("H1", f"{name} Bold {round(fs*1.9)}"),
            ("H2", f"{name} Bold {round(fs*1.3)}"), ("Code", "SF Mono, 0.86 em"),
            ("Measure", "68 characters, centred"), ("Paragraphs", "0.55 em apart, no indent")]
    return '<dl class="tnotes">' + "".join(f"<dt>{a}</dt><dd>{b}</dd>" for a, b in rows) + "</dl>"

TYPE_CSS = """
.page{position:absolute;left:60px;right:60px;top:70px;bottom:40px;border-radius:22px;background:var(--bg);box-shadow:0 0 0 .5px var(--rule),0 20px 60px rgba(0,0,0,.18);overflow:hidden}
.spec{position:absolute;left:300px;top:44px;width:34em;color:var(--fg)}
.spec .h1{font-size:1.9em;line-height:1.2;font-weight:700;margin:0 0 .5em;letter-spacing:-.01em}
.spec .h2{font-size:1.3em;line-height:1.3;font-weight:700;margin:1em 0 .3em}
.spec .h3{font-size:1.05em;font-weight:700;margin:1em 0 .3em}
.spec p{margin:0 0 .6em;hanging-punctuation:first}
.spec a{color:var(--accent);text-decoration:underline;text-decoration-thickness:1px;text-underline-offset:2px}
.spec .fn{color:var(--accent);font-size:.68em}
.spec ol{margin:0 0 .6em 1.6em}
.spec blockquote{border-left:3px solid var(--rule);padding-left:.9em;color:var(--fg2);font-style:italic;margin:0 0 .6em}
.spec pre{font-family:ui-monospace,'SF Mono',monospace;font-size:.82em;line-height:1.55;background:var(--code);padding:.8em 1em;border-radius:10px;margin:0 0 .8em;white-space:pre}
.spec .kw{color:var(--accent);font-weight:600}.spec .st{color:#b4451f}.dark .spec .st{color:#f0a070}.spec .cm{color:var(--fg3)}
.spec table{border-collapse:collapse;font-size:.92em}
.spec th,.spec td{text-align:left;padding:.25em 1.6em .25em 0;border-bottom:1px solid var(--rule)}
.tnotes{position:absolute;left:36px;top:52px;width:220px;font:12px/1.35 -apple-system,system-ui;color:var(--fg2);display:grid;grid-template-columns:92px 1fr;row-gap:10px}
.tnotes dt{color:var(--fg3);font-weight:600;text-transform:uppercase;letter-spacing:.06em;font-size:10px;padding-top:2px}
.tnotes dd{color:var(--fg)}
/* accent frame */
.acc{position:absolute;left:60px;right:60px;top:80px;display:grid;grid-template-columns:repeat(2,1fr);gap:28px}
.acard{border-radius:22px;overflow:hidden;box-shadow:0 0 0 .5px rgba(0,0,0,.15),0 16px 40px rgba(0,0,0,.14)}
.acard .half{padding:26px 26px 22px;height:300px;position:relative}
.acard .half.l{background:#fff;color:#1d1d1f;--fg2:rgba(0,0,0,.55);--rule:rgba(0,0,0,.1);--code:#f5f5f7}
.acard .half.d{background:#1e1e1e;color:rgba(255,255,255,.88);--fg2:rgba(255,255,255,.55);--rule:rgba(255,255,255,.12);--code:#2a2a2c}
.acard h3{font:600 22px/1.1 -apple-system;margin-bottom:4px}
.acard .hex{font:12px/1.4 ui-monospace,'SF Mono',monospace;color:var(--fg2);margin-bottom:18px}
.acard .chip{height:44px;border-radius:12px;background:var(--a);margin-bottom:16px}
.acard .segd{display:inline-flex;padding:3px;border-radius:999px;background:var(--code);gap:2px;margin-bottom:16px}
.acard .segd span{padding:7px 14px;border-radius:999px;font:500 13px/1 -apple-system}
.acard .segd span.on{background:var(--a);color:#fff}
.acard .half.d .segd span.on{color:#1e1e1e}
.acard p{font:17px/1.55 ui-serif,'New York',serif}
.acard p a{color:var(--a);text-decoration:underline;text-underline-offset:2px}
.acard p mark{background:color-mix(in srgb,var(--a) 28%,transparent);color:inherit;border-radius:2px}
.acard .caret{display:inline-block;width:2px;height:1.1em;background:var(--a);vertical-align:-.18em}
.acard .ol{margin-top:16px;font:13px/1 -apple-system;padding:7px 10px;border-radius:8px;display:inline-block;background:color-mix(in srgb,var(--a) 16%,transparent);color:var(--a);font-weight:600}
.accnote{position:absolute;left:60px;right:60px;bottom:30px;font:13px/1.45 -apple-system;color:var(--fg2)}
"""

def build_typography():
    css = accent_vars() + TYPE_CSS
    frames = ""
    variants = (("ny", "A · New York", "Body candidate: book serif with optical sizes. Formatted and print."),
                ("sf", "B · SF Pro", "Body candidate: system sans, same as the chrome. Formatted and print."),
                ("mono", "C · SF Mono", "Source mode face, shown rendered here to compare with A and B."))
    for theme in ("light", "dark"):
        for i, (key, vname, desc) in enumerate(variants):
            inner = f'<div class="page">{type_notes(key)}{specimen(key)}</div>'
            label = f"Typography {vname}"
            sub = f"{theme.capitalize()}. {desc}"
            if i == 0:
                frames += frame(theme, theme, label, sub, inner)
            else:
                frames += frame(f"{'bc'[i-1]}-{theme}", theme, label, sub, inner, option_of=theme, option=vname)
    # accent frame
    cards = ""
    for name, (l, d) in ACCENTS.items():
        def half(cls, a, hexlabel):
            return f'''<div class="half {cls}" style="--a:{a}"><h3>{name}</h3><div class="hex">{hexlabel}</div><div class="chip"></div>
<div class="segd"><span>Formatted</span><span class="on">Source</span></div>
<p>Scribes marked them with a <mark>pilcrow</mark><span class="caret"></span>, drawn by a <a>rubricator</a>.</p><div class="ol">The Pilcrow</div></div>'''
        cards += f'<div class="acard">{half("l", l, l + " light")}{half("d", d, d + " dark")}</div>'
    note = ("Accent candidates. "
            "Moss is a yellow-green (Tally is blue-green #23855A); Plum is a red-violet, between Accent\'s violet and Last Call\'s raspberry. Chrome uses the system accent per F4, so this colour shows only when the user's accent is set to Multicolor, "
            "and in content: links, footnote marks, checked boxes, the caret.")
    frames += frame("accent", "light", "Accent colour", "Moss and Plum, light and dark.",
                    f'<div class="acc">{cards}</div><div class="accnote">{note}</div>')
    return page("Milkweed typography", css, frames)

# ---------------------------------------------------------------- write

def write_design(folder, name, source, content):
    d = os.path.join(ROOT, "Designs", folder)
    os.makedirs(d, exist_ok=True)
    with open(os.path.join(d, source), "w") as f:
        f.write(content)
    return write_marker(os.path.join(d, f"{name}.proofdesign"), {
        "proof": 2, "type": "design", "name": name, "kind": "mockup", "format": "page",
        "source": source, "generated": True, "root": ".",
    })


# ---------------------------------------------------------------- round 3: screens (picks: Formatted A, Source B, Print C, New York, Moss)

SCREENS_CSS = """
.swin{zoom:1.35;position:absolute;left:283px;top:110px;width:500px;border-radius:22px;background:var(--setbg);
  box-shadow:0 0 0 .5px rgba(0,0,0,.25),0 30px 80px rgba(0,0,0,.28);overflow:hidden;font:13px/1.3 -apple-system,system-ui;color:var(--fg)}
.light{--setbg:#f2f2f4;--grp:#ffffff;--ctl:#ffffff}.dark{--setbg:#2a2a2c;--grp:#323234;--ctl:#4a4a4e}
.swin .stb{height:52px;display:flex;align-items:center;justify-content:center;font-weight:600;position:relative}
.swin .stb .lights{left:18px;top:20px}
.swin .body{padding:6px 20px 6px}
.grp{background:var(--grp);border-radius:12px;box-shadow:inset 0 0 0 .5px var(--rule);margin-bottom:14px}
.row{display:flex;align-items:center;min-height:40px;padding:6px 14px;border-top:.5px solid var(--rule)}
.row:first-child{border-top:0}
.row .lbl{flex:1}.row .lbl small{display:block;color:var(--fg2);font-size:11px;margin-top:2px}
.pu{background:var(--ctl);border-radius:7px;padding:4px 26px 4px 10px;box-shadow:0 0 0 .5px rgba(0,0,0,.15),0 1px 1px rgba(0,0,0,.06);position:relative}
.pu::after{content:"";position:absolute;right:9px;top:50%;width:5px;height:5px;margin-top:-4px;border:solid var(--fg2);border-width:0 1.5px 1.5px 0;transform:rotate(45deg)}
.btn{background:var(--ctl);border-radius:7px;padding:4px 12px;box-shadow:0 0 0 .5px rgba(0,0,0,.15),0 1px 1px rgba(0,0,0,.06)}
.seg2{display:flex;background:var(--code);border-radius:7px;padding:2px}.seg2 span{padding:3px 12px;border-radius:6px}.seg2 span.on{background:var(--ctl);box-shadow:0 1px 2px rgba(0,0,0,.15)}
.sw{width:32px;height:19px;border-radius:999px;background:var(--accent);position:relative}.sw::after{content:"";position:absolute;right:2px;top:2px;width:15px;height:15px;border-radius:50%;background:#fff}.sw.off{background:rgba(120,120,128,.32)}.sw.off::after{right:auto;left:2px}
.slider{width:150px;height:4px;border-radius:2px;background:var(--rule);position:relative}.slider i{position:absolute;left:0;top:0;bottom:0;width:45%;background:var(--accent);border-radius:2px}
.slider b{position:absolute;left:45%;top:-8px;width:20px;height:20px;margin-left:-10px;border-radius:50%;background:#fff;box-shadow:0 0 0 .5px rgba(0,0,0,.2),0 1px 3px rgba(0,0,0,.25)}
.ok{color:var(--fg2)}.ok::before{content:"✓ ";color:var(--accent);font-weight:700}
.empty .ed .ph{color:var(--fg3)}
.nosb .side{background:none;box-shadow:none;width:80px}.nosb .side h6,.nosb .side .none,.nosb .side .count{display:none}.nosb .content{left:0}.nosb .tb{left:84px}
.side .none{position:absolute;top:88px;left:18px;right:18px;color:var(--fg3);font:13px/1.35 -apple-system}
.sheetp{position:absolute;left:50%;top:60px;width:520px;margin-left:-260px;border-radius:18px;background:var(--setbg);z-index:8;
  box-shadow:0 0 0 .5px rgba(0,0,0,.25),0 24px 60px rgba(0,0,0,.32);font:13px/1.3 -apple-system,system-ui;color:var(--fg);padding:18px 20px}
.sheetp .row{border:0;padding:5px 0;min-height:32px}.sheetp .row .lbl{flex:0 0 96px;text-align:right;padding-right:10px;color:var(--fg)}
.sheetp .fld{flex:1;background:var(--ctl);border-radius:6px;padding:5px 8px;box-shadow:inset 0 0 0 .5px var(--rule)}
.sheetp .acts{display:flex;justify-content:flex-end;gap:10px;margin-top:14px}
.sheetp .acts span{padding:5px 16px;border-radius:7px;background:var(--ctl);box-shadow:0 0 0 .5px rgba(0,0,0,.15)}
.sheetp .acts span.def{background:var(--accent);color:#fff;box-shadow:none}.dark .sheetp .acts span.def{color:#1e1e1e}
.capsule{position:absolute;left:50%;bottom:70px;margin-left:126px;transform:translateX(-50%);padding:12px 20px;border-radius:999px;font:14px/1 -apple-system,system-ui;color:var(--fg);display:flex;gap:14px;align-items:center;z-index:6}
.capsule a{color:var(--accent);font-weight:600}.light .capsule{background:rgba(255,255,255,.9)}.dark .capsule{background:rgba(50,50,54,.92)}
.dim{position:absolute;inset:0;background:rgba(0,0,0,.08);z-index:7}
"""

def settings_window():
    return f"""<div class="swin"><div class="stb"><div class="lights"><i></i><i></i><i></i></div>Milkweed Settings</div><div class="body">
<div class="grp">
 <div class="row"><div class="lbl">Open Files In</div><div class="seg2"><span class="on">Formatted</span><span>Source</span></div></div>
 <div class="row"><div class="lbl">Body Font<small>Formatted, print and export. Source always uses SF Mono.</small></div><div class="pu">New York</div></div>
 <div class="row"><div class="lbl">Text Size</div><div class="slider"><i></i><b></b></div></div>
</div>
<div class="grp">
 <div class="row"><div class="lbl">Show Outline<small>For files with two or more headings.</small></div><div class="sw"></div></div>
</div>
<div class="grp">
 <div class="row"><div class="lbl">Default App for Markdown Files<small>.md, .markdown, .mdown, .mkd</small></div><div class="btn">Make Default</div></div>
</div></div></div>"""

def build_screens():
    css = accent_vars() + EDITOR_CSS + PRESTRUCT_CSS + LIVE_COMMON + SCREENS_CSS + ".content{%s}" % face_vars("ny")
    frames = ""
    empty_doc = '<div class="ed col"><div class="blk h1"><span class="caret"></span><span class="ph">Title</span></div><div class="blk p"><span class="ph">Type, or choose a style from Aa.</span></div></div>'
    for theme in ("light", "dark"):
        frames += frame(f"settings-{theme}", theme, "Settings", f"{theme.capitalize()}. One pane, so no tabs (F8); 500 wide; changes apply at once.", settings_window())
        win = window("Formatted", empty_doc, aa=False).replace('<h6>Outline</h6><ul class="outline">', '<h6>Outline</h6><div class="none">Headings appear here as you add them.</div><ul class="outline" style="display:none">').replace("Field Notes.md", "Untitled").replace("1,284 words · Edited", "0 words").replace("4 headings", "")
        frames += frame(f"new-{theme}", theme, "New document", f"{theme.capitalize()}. File ▸ New (⌘N): Formatted mode, caret in the placeholder title; the outline stays hidden until the file has two headings.", f'<div class="live vA empty nosb" style="position:absolute;inset:0">{win}</div>')
        sheet = """<div class="sheetp"><div class="row"><div class="lbl">Export As:</div><div class="fld">Field Notes.pdf</div></div>
<div class="row"><div class="lbl">Where:</div><div class="pu" style="flex:1">Documents</div></div>
<div class="row"><div class="lbl">Format:</div><div class="pu">PDF</div></div>
<div class="acts"><span>Cancel</span><span class="def">Export</span></div></div>"""
        body = doc_editor(None).replace("{SELBAR}", "")
        win = window("Formatted", body, aa=False, overlay='<div class="dim"></div>' + sheet)
        frames += frame(f"export-{theme}", theme, "Export sheet", f"{theme.capitalize()}. File ▸ Export… (⌘E): save sheet on the window (F10). Format pop-up: PDF, HTML. Pages use Page Setup size and Formatted typography.", f'<div class="live vA" style="position:absolute;inset:0">{win}</div>')
        cap = '<div class="capsule glass">Reloaded “Field Notes.md” from disk <a>Undo</a></div>'
        win = window("Formatted", body, aa=False, overlay=cap).replace("1,284 words · Edited", "1,284 words")
        frames += frame(f"reload-{theme}", theme, "Changed on disk", f"{theme.capitalize()}. Another app saved the file while it had no unsaved edits; Milkweed reloads and says so in a status capsule (F12), with Undo.", f'<div class="live vA" style="position:absolute;inset:0">{win}</div>')
    return page("Milkweed screens", css, frames)

# ---------------------------------------------------------------- About (F7)

SEED_SVG = """<svg viewBox="0 0 200 200" class="seedsvg" style="{style}"><g fill="none" stroke="var(--silk)" stroke-width="2.2" stroke-linecap="round">
<path d="M78 128 C70 90 62 60 58 30"/><path d="M80 126 C78 88 80 58 86 26"/><path d="M82 125 C88 90 100 62 114 34"/><path d="M84 125 C98 96 118 74 140 54"/>
<path d="M86 126 C106 106 130 94 158 84"/><path d="M87 128 C110 120 136 118 164 118"/><path d="M76 130 C62 98 46 74 30 56"/></g>
<path d="M80 128 C92 134 96 150 88 168 C82 182 64 186 58 174 C52 162 62 140 80 128Z" fill="var(--seed)"/></svg>"""

ABOUT_CSS = """
.light{--abg:#f6f6f8;--silk:#6CA215;--seed:#4C7D0E}.dark{--abg:#262628;--silk:#a8d65a;--seed:#8FCC2C}
.about{zoom:1.45;position:absolute;left:%dpx;top:96px;width:400px;border-radius:22px;background:var(--abg);text-align:center;
  box-shadow:0 0 0 .5px rgba(0,0,0,.25),0 30px 80px rgba(0,0,0,.28);font:13px/1.35 -apple-system,system-ui;color:var(--fg);padding:36px 32px 24px;position:absolute}
.about .lights{position:absolute;left:16px;top:16px}.about .lights i:nth-child(2),.about .lights i:nth-child(3){background:var(--rule)}
.about .icon{width:96px;height:96px;display:block;margin:0 auto}
.about .nm{font:700 22px/1.2 -apple-system,system-ui;margin-top:8px}
.about .sig{margin-top:18px;position:relative}
.about .ver{margin-top:20px;color:var(--fg2);font-size:12.5px}
.about .cp{color:var(--fg2);font-size:12.5px;margin-top:4px}
.about .links{margin-top:14px;display:flex;justify-content:center;gap:16px;font-size:12.5px;color:var(--accent)}
.sigline{white-space:nowrap;font-size:16px;line-height:1.5;padding:10px 14px;border-radius:10px;background:var(--code);display:inline-block}
.sigline.src{font-family:ui-monospace,'SF Mono',monospace;font-size:13px}
.sigline .mk{color:var(--accent);opacity:.6}
.light .sigline.src{background:#ececef}
.note .sigline.live{color:var(--fg)}
.sigline.live{font-family:ui-serif,'New York',serif;font-size:17px}
.sighint{font-size:11px;color:var(--fg3);margin-top:6px}
.pod{position:relative;height:120px}
.pod .s{position:absolute}
.note{position:absolute;right:60px;top:150px;width:330px;font:13px/1.5 -apple-system,system-ui;color:var(--fg2)}
.note > b{color:var(--fg);display:block;margin-bottom:4px;font-size:14px}
"""

def about_window(theme, sig, show_icon=True):
    icon = f'<img class="icon" src="assets/Milkweed-{theme}-256.png">' if show_icon else ""
    return f"""<div class="about"><div class="lights"><i></i><i></i><i></i></div>{icon}{"" if show_icon else sig}<div class="nm">Milkweed</div>
{'<div class="sig">'+sig+'</div>' if show_icon else ''}<div class="ver">Version 1.0 (1)</div><div class="cp">Copyright © 2026 Daniel McCullum.<br>Licensed under GPL&#8209;3.0.</div>
<div class="links"><span>Website</span><span>Source Code</span><span>Acknowledgements</span></div></div>"""

def build_about():
    css = accent_vars() + (ABOUT_CSS % 150)
    sigA_rest = '<div class="sigline src"><span class="mk">**</span>Milkweed<span class="mk">**</span> keeps <span class="mk">*</span>Markdown<span class="mk">*</span> plain.</div>'
    sigA_on = '<b>Milkweed</b> keeps <i>Markdown</i> plain.'
    seeds = "".join(SEED_SVG.format(style=f"position:absolute;width:{w}px;left:{x}px;top:{y}px;transform:rotate({r}deg);opacity:{o}") for (w,x,y,r,o) in [(64,136,36,-8,1),(40,58,12,-24,.9),(36,244,4,22,.85),(30,92,74,-12,.8),(30,212,74,12,.8)])
    sigB = f'<div class="pod">{seeds}</div>'
    sigC = '<div style="height:120px;position:relative">' + SEED_SVG.format(style="width:120px;position:absolute;left:50%;margin-left:-50px;top:0;transform:rotate(-3deg)") + '</div>'
    variants = [
      ("A", "Source to Formatted", sigA_rest, True, "A Markdown line in Source style. Hover turns it into Formatted type: the markers fade and the words go bold and italic. No caption: the pointer becomes a hand over the line and the markers shimmer once when the window opens. Reduce Motion: crossfade, no shimmer.", sigA_on),
      ("B", "Seed drift", sigB, True, "Five seeds bob slowly under the name, which invites a touch without a caption. Dragging through them sends them up on their silk; they drift down and settle back. Reduce Motion: no bob, they fade out and back in.", None),
      ("C", "The seed is the signature", sigC, False, "showsIcon: false: the icon's seed takes the icon's place and leans toward the pointer, like Squish's clamp. Click to let it float up and settle. Reduce Motion: no lean, click fades.", None),
    ]
    frames = ""
    for theme in ("light", "dark"):
        for v, name, sig, show, desc, alt in variants:
            inner = about_window(theme, sig, show)
            if alt:
                inner += f'<div class="note"><b>On hover</b><div class="sigline live" style="zoom:1.2;white-space:nowrap">{alt}</div><p style="margin-top:12px">{desc}</p></div>'
            else:
                inner += f'<div class="note"><b>Interaction</b>{desc}</div>'
            label = f"About {v} · {name}"
            sub = f"{theme.capitalize()}. F7 order: icon, name, signature, version, copyright, links. 400 wide." 
            main = f"about-{theme}"
            if v == "A":
                frames += frame(main, theme, label, sub, inner)
            else:
                frames += frame(f"{v.lower()}-{main}", theme, label, sub, inner, option_of=main, option=f"{v} · {name}")
    return page("Milkweed About", css, frames)

def main():
    ids = []
    ids.append(write_design("Typography", "Typography", "typography.html", build_typography()))
    ids.append(write_design("Modes", "Modes", "modes.html", build_modes()))
    ids.append(write_design("Screens", "Screens", "screens.html", build_screens()))
    ids.append(write_design("About", "About", "about.html", build_about()))
    camp = os.path.join(ROOT, "Milkweed UI.proofcampaign")
    write_marker(camp, {"proof": 2, "type": "campaign", "name": "Milkweed UI",
                        "groups": [{"name": "Typography and modes", "designs": ids[:2]}, {"name": "Screens", "designs": ids[2:]}]})
    print("wrote", ids)

if __name__ == "__main__":
    main()
