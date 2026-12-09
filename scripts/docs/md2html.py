#!/usr/bin/env python3
"""Minimal Markdown -> styled HTML for the MeetScribe docs (headings, paragraphs,
lists, tables, images, blockquotes, code, bold/italic, links, rules).

    md2html.py <in.md> <out.html> [--embed-images] [--videos <folder>] [--dark-images]

The page follows the system's light or dark appearance (printing stays light).
--dark-images shows images/dark/<name> instead of images/<name> in Dark Mode, where it exists.

Headings get ids (e.g. "## 4. Minutes with Claude" -> id="minutes-with-claude") so the
app's Help window can open a section. --videos adds a "Training videos" section after
the introduction, from the video specs (*.json) and files (*.mp4) in that folder.
"""
import base64, html, json, mimetypes, os, re, sys

DARK_IMAGES = False

CSS = """
:root {
  color-scheme: light dark;
  --bg: #ffffff; --text: #1d1d1f; --muted: #6b7280; --heading: #12355b; --heading2: #23476e;
  --rule: #dfe6ef; --border: #d5dbe3; --th: #eef2f7; --code: #f2f4f7;
  --quote-bg: #f3f8ff; --quote-bar: #4a8ae8; --link: #1f5fbf; --shadow: rgba(0, 0, 0, 0.12);
}
@media (prefers-color-scheme: dark) {
  :root {
    --bg: #1e1f22; --text: #e6e6e9; --muted: #a2a6ad; --heading: #8ec5ff; --heading2: #b0d5ff;
    --rule: #3a3e44; --border: #464a51; --th: #2a2d32; --code: #2c2f35;
    --quote-bg: #1d2a3a; --quote-bar: #4a8ae8; --link: #74b4ff; --shadow: rgba(0, 0, 0, 0.5);
  }
}
@media print {
  :root {
    color-scheme: light;
    --bg: #ffffff; --text: #1d1d1f; --muted: #6b7280; --heading: #12355b; --heading2: #23476e;
    --rule: #dfe6ef; --border: #d5dbe3; --th: #eef2f7; --code: #f2f4f7; --quote-bg: #f3f8ff; --link: #1f5fbf;
  }
}
@page { size: A4; margin: 16mm 15mm; }
html { background: var(--bg); }
body { font: 11pt/1.5 -apple-system, "Helvetica Neue", Arial, sans-serif; color: var(--text); background: var(--bg); max-width: 820px; margin: 24px auto; padding: 0 18px; }
h1 { font-size: 26pt; margin: 0 0 6px; color: var(--heading); }
h2 { font-size: 17pt; margin: 28px 0 8px; color: var(--heading); border-bottom: 2px solid var(--rule); padding-bottom: 4px; page-break-after: avoid; }
h3 { font-size: 13pt; margin: 18px 0 6px; color: var(--heading2); page-break-after: avoid; }
p, li { margin: 6px 0; }
img { max-width: 100%; display: block; margin: 10px auto 4px; page-break-inside: avoid; }
p > img + em, .caption { display: block; text-align: center; color: var(--muted); font-size: 9.5pt; margin-bottom: 12px; }
figure { margin: 12px 0 16px; page-break-inside: avoid; text-align: center; }
figure img { height: auto; border-radius: 6px; box-shadow: 0 2px 10px var(--shadow); }
@media print { figure img { max-height: 430px; width: auto; } }
figcaption { color: var(--muted); font-size: 9.5pt; margin-top: 4px; }
table { border-collapse: collapse; width: 100%; margin: 10px 0 16px; font-size: 10pt; page-break-inside: auto; }
th, td { border: 1px solid var(--border); padding: 6px 8px; vertical-align: top; text-align: left; }
th { background: var(--th); }
td img { max-width: 300px; margin: 0; }
tr { page-break-inside: avoid; }
code { font: 9.5pt Menlo, monospace; background: var(--code); padding: 1px 4px; border-radius: 4px; }
pre { background: var(--code); padding: 10px; border-radius: 6px; overflow-x: auto; }
blockquote { margin: 10px 0; padding: 8px 12px; background: var(--quote-bg); border-left: 4px solid var(--quote-bar); border-radius: 4px; }
hr { border: 0; border-top: 1px solid var(--rule); margin: 18px 0; }
.videos { display: grid; grid-template-columns: repeat(auto-fill, minmax(330px, 1fr)); gap: 14px; margin: 10px 0 18px; }
.videos figure { margin: 0; }
.videos video { width: 100%; border-radius: 8px; background: #000; display: block; box-shadow: 0 2px 10px var(--shadow); }
a { color: var(--link); text-decoration: none; }
"""

def point_width(path):
    """Width in points of a 2x PNG screenshot (pixels / 2), or None."""
    try:
        with open(path, "rb") as f:
            head = f.read(24)
        if head[:8] != b"\x89PNG\r\n\x1a\n":
            return None
        return int.from_bytes(head[16:20], "big") // 2
    except OSError:
        return None

def inline(text, base, embed):
    text = html.escape(text, quote=False)
    def img(m):
        alt, src = m.group(1), m.group(2)
        width = point_width(os.path.join(base, src))
        size = f' width="{width}"' if width else ""
        if embed:
            path = os.path.join(base, src)
            mime = mimetypes.guess_type(path)[0] or "image/png"
            src = f"data:{mime};base64," + base64.b64encode(open(path, "rb").read()).decode()
        elif DARK_IMAGES:
            # A dark-mode screenshot next to it (images/dark/<name>) is shown in Dark Mode.
            dark = os.path.join(os.path.dirname(src), "dark", os.path.basename(src))
            if os.path.exists(os.path.join(base, dark)):
                return (f'<picture><source srcset="{dark}" media="(prefers-color-scheme: dark)">'
                        f'<img src="{src}" alt="{alt}"{size}></picture>')
        return f'<img src="{src}" alt="{alt}"{size}>'
    text = re.sub(r"!\[([^\]]*)\]\(([^)]+)\)", img, text)
    text = re.sub(r"\[([^\]]+)\]\(([^)]+)\)", r'<a href="\2">\1</a>', text)
    text = re.sub(r"`([^`]+)`", r"<code>\1</code>", text)
    text = re.sub(r"\*\*([^*]+)\*\*", r"<strong>\1</strong>", text)
    text = re.sub(r"(?<![\w*])\*([^*\n]+)\*(?![\w*])", r"<em>\1</em>", text)
    return text

def slug(text):
    text = re.sub(r"[*`]", "", text)
    text = re.sub(r"^\d+\.\s*", "", text.strip())
    return re.sub(r"[^a-z0-9]+", "-", text.lower()).strip("-")

def videos_section(folder, rel):
    items = []
    for spec_path in sorted(f for f in os.listdir(folder) if f.endswith(".json")):
        spec = json.load(open(os.path.join(folder, spec_path)))
        title = spec["slides"][0]["heading"]
        name = spec["output"]
        poster_name = os.path.splitext(name)[0] + "-poster.jpg"
        poster = f' poster="{rel}/{html.escape(poster_name)}"' if os.path.exists(os.path.join(folder, poster_name)) else ""
        items.append(f'<figure><video controls preload="metadata"{poster} src="{rel}/{html.escape(name)}"></video>'
                     f'<figcaption>{html.escape(title)}</figcaption></figure>')
    return ('<h2 id="videos">Training videos</h2><p>Short narrated videos, each under a minute.</p>'
            '<div class="videos">' + "".join(items) + "</div>")

def convert(md, base, embed, videos_html=None):
    out, lines, i = [], md.split("\n"), 0
    while i < len(lines):
        line = lines[i]
        if not line.strip():
            i += 1; continue
        m = re.match(r"(#{1,6}) (.*)", line)
        if m:
            level = len(m.group(1))
            ident = f' id="{slug(m.group(2))}"' if level > 1 else ""
            out.append(f"<h{level}{ident}>{inline(m.group(2), base, embed)}</h{level}>"); i += 1; continue
        if line.strip() == "---":
            out.append("<hr>")
            if videos_html:
                out.append(videos_html)
                videos_html = None
            i += 1; continue
        if line.startswith("```"):
            block = []; i += 1
            while i < len(lines) and not lines[i].startswith("```"):
                block.append(html.escape(lines[i])); i += 1
            out.append("<pre><code>" + "\n".join(block) + "</code></pre>"); i += 1; continue
        if line.startswith(">"):
            block = []
            while i < len(lines) and lines[i].startswith(">"):
                block.append(lines[i].lstrip("> ")); i += 1
            out.append("<blockquote>" + inline(" ".join(block), base, embed) + "</blockquote>"); continue
        if line.startswith("|"):
            rows = []
            while i < len(lines) and lines[i].startswith("|"):
                rows.append([c.strip() for c in lines[i].strip().strip("|").split("|")]); i += 1
            head, body = rows[0], [r for r in rows[2:]]
            t = ["<table><thead><tr>" + "".join(f"<th>{inline(c, base, embed)}</th>" for c in head) + "</tr></thead><tbody>"]
            for r in body:
                t.append("<tr>" + "".join(f"<td>{inline(c, base, embed)}</td>" for c in r) + "</tr>")
            out.append("".join(t) + "</tbody></table>"); continue
        if re.match(r"\s*([-*]|\d+\.) ", line):
            ordered = bool(re.match(r"\s*\d+\. ", line))
            first_number = int(re.match(r"\s*(\d+)\.", line).group(1)) if ordered else 1
            items = []
            while i < len(lines) and re.match(r"\s*([-*]|\d+\.) ", lines[i]):
                items.append(re.sub(r"\s*([-*]|\d+\.) ", "", lines[i], count=1)); i += 1
            tag = "ol" if ordered else "ul"
            opening = f'<ol start="{first_number}">' if ordered and first_number != 1 else f"<{tag}>"
            out.append(opening + "".join(f"<li>{inline(x, base, embed)}</li>" for x in items) + f"</{tag}>"); continue
        m = re.match(r"!\[([^\]]*)\]\(([^)]+)\)\s*$", line)
        if m:
            image = inline(line, base, embed)
            caption = f"<figcaption>{html.escape(m.group(1))}</figcaption>" if m.group(1) else ""
            out.append(f"<figure>{image}{caption}</figure>"); i += 1; continue
        block = []
        while i < len(lines) and lines[i].strip() and not re.match(r"(#{1,6} |>|\||```|\s*([-*]|\d+\.) |---$)", lines[i]):
            block.append(lines[i]); i += 1
        out.append("<p>" + inline(" ".join(block), base, embed) + "</p>")
    return "\n".join(out)

src, dst = sys.argv[1], sys.argv[2]
embed = "--embed-images" in sys.argv
DARK_IMAGES = "--dark-images" in sys.argv
videos_html = None
if "--videos" in sys.argv:
    folder = sys.argv[sys.argv.index("--videos") + 1]
    videos_html = videos_section(folder, "videos")
md = open(src).read()
title = re.search(r"^# (.*)$", md, re.M).group(1)
body = convert(md, os.path.dirname(os.path.abspath(src)), embed, videos_html)
open(dst, "w").write(f'<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>{html.escape(title)}</title><style>{CSS}</style></head><body>\n{body}\n</body></html>\n')
