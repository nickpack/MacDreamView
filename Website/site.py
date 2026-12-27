#!/usr/bin/env python3
"""Builds the static pages of the documentation site from the repository's Markdown.

Uses only the standard library. It supports the Markdown these guides use: headings,
paragraphs, flat lists, tables, fenced code, links, images, bold and inline code.
The build stops on a link to a missing page, file or heading.
"""
import argparse
import html
import json
import os
import re
import shutil
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SITE = ROOT / "Website" / "site"

# Source, output, navigation label, description. The order is the reading order.
PAGES = [
    ("README.md", "setup.html", "Setup and use", "Install MacDreamView, allow screen access and fix common problems."),
    ("docs/devices.md", "devices.html", "Supported lights", "Which Govee lights work, how well tested they are, and how to add another."),
    ("docs/diagnostics.md", "diagnostics.html", "Command-line tools", "Test screen capture, colours and lights by hand."),
    ("docs/protocol.md", "protocol.html", "Govee LAN protocol", "How the app finds lights and streams colours to them."),
    ("CONTRIBUTING.md", "contributing.html", "Contributing", "Build, test, report a problem or send a change."),
    ("LICENSE", "licence.html", "Licence", "The MIT licence."),
]
MODULES = [
    ("GoveeKit", "Find and control Govee lights over the local network."),
    ("CaptureKit", "Choose a display and receive its frames."),
    ("ColourEngine", "Average the colours at the edges of a frame with Metal."),
    ("SyncEngine", "Keep one or more lights in step with a display."),
]
OUTPUTS = {source: output for source, output, _, _ in PAGES}
# Pages from the first version of the site, so existing links keep working.
OLD_GUIDES = {"readme": "setup.html", "devices": "devices.html", "diagnostics": "diagnostics.html",
              "protocol": "protocol.html", "contributing": "contributing.html", "licence": "licence.html"}

LINK = re.compile(r"(!?)\[([^\]]*)\]\(((?:[^()\s]|\([^()]*\))+)\)")
ITEM = re.compile(r"(?:[-*]|\d+\.) +")


def api_path(module):
    return f"api/{module}/documentation/{module.lower()}/"


def plain(text):
    text = LINK.sub(lambda match: match[2], text)
    return re.sub(r"[`*]", "", text)


def slug(text):
    """Matches the heading anchors GitHub generates."""
    return re.sub(r"[^\w\- ]", "", plain(text).lower()).replace(" ", "-")


class Page:
    def __init__(self, source):
        self.source = source
        self.title = ""
        self.headings = []  # (level, text, anchor)
        self.sections = []  # [heading, anchor, text], for search
        self.links = []     # (output, anchor)
        self.files = set()
        text = (ROOT / source).read_text(encoding="utf-8")
        if source == "LICENSE":
            text = "# MIT licence\n\n" + text
        self.body = self.blocks(text.splitlines())

    def fail(self, message):
        sys.exit(f"{self.source}: {message}")

    def inline(self, text):
        # Set code aside first so nothing inside it is treated as markup.
        kept = []

        def keep(value):
            kept.append(value)
            return f"\0{len(kept) - 1}\0"

        text = re.sub(r"`([^`]+)`", lambda m: keep(f"<code>{html.escape(m[1])}</code>"), text)
        text = LINK.sub(lambda m: keep(self.link(*m.groups())), text)
        text = re.sub(r"\*\*(.+?)\*\*", r"<strong>\1</strong>", html.escape(text, quote=False))
        while "\0" in text:
            text = re.sub("\0(\\d+)\0", lambda m: kept[int(m[1])], text)
        return text

    def link(self, image, label, target):
        # The label can hold a placeholder for inline code, which survives escaping.
        label = html.escape(label, quote=False)
        if re.match(r"https?://", target):
            return f'<a href="{html.escape(target)}">{label}</a>'
        path, _, anchor = target.partition("#")
        relative = os.path.relpath((ROOT / self.source).parent / path, ROOT) if path else self.source
        if relative in OUTPUTS:
            self.links.append((OUTPUTS[relative], anchor))
            page = OUTPUTS[relative] if path else ""
            return f'<a href="{page}{"#" + anchor if anchor else ""}">{label}</a>'
        if not (ROOT / relative).is_file():
            self.fail(f"broken link to {target}")
        self.files.add(relative)
        name = Path(relative).name
        if image:
            return f'<img src="{name}" alt="{label}" loading="lazy">'
        return f'<a href="{name}">{label}</a>'

    def note(self, text):
        if self.sections:
            self.sections[-1][2] += plain(text) + " "

    def blocks(self, lines):
        out = []
        index = 0
        while index < len(lines):
            line = lines[index]
            if not line.strip():
                index += 1
            elif line.startswith("```"):
                end = next((i for i in range(index + 1, len(lines)) if lines[i].startswith("```")), None)
                if end is None:
                    self.fail(f"code block on line {index + 1} is never closed")
                code = "\n".join(lines[index + 1:end])
                self.note(code)
                out.append(f'<div class="code"><pre tabindex="0"><code>{html.escape(code)}</code></pre></div>')
                index = end + 1
            elif match := re.match(r"(#{1,6}) +(.+)", line):
                level, text = len(match[1]), match[2].strip()
                anchor = slug(text)
                if any(anchor == heading[2] for heading in self.headings):
                    self.fail(f"heading '{text}' appears twice")
                if level == 1:
                    self.title = plain(text)
                    out.append(f"<h1>{self.inline(text)}</h1>")
                else:
                    out.append(f'<h{level} id="{anchor}">{self.inline(text)}'
                               f'<a class="anchor" href="#{anchor}" aria-label="Link to this section">#</a></h{level}>')
                self.headings.append((level, plain(text), anchor))
                self.sections.append([plain(text), "" if level == 1 else anchor, ""])
                index += 1
            elif line.startswith("|"):
                end = index
                while end < len(lines) and lines[end].startswith("|"):
                    end += 1
                out.append(self.table(lines[index:end]))
                index = end
            elif ITEM.match(line):
                ordered = line[0].isdigit()
                items = []
                while index < len(lines) and ITEM.match(lines[index]):
                    items.append(ITEM.sub("", lines[index], count=1))
                    index += 1
                if index < len(lines) and re.match(r"\s+\S", lines[index]):
                    self.fail(f"nested list on line {index + 1} is not supported")
                for item in items:
                    self.note(item)
                tag = "ol" if ordered else "ul"
                out.append(f"<{tag}>" + "".join(f"<li>{self.inline(item)}</li>" for item in items) + f"</{tag}>")
            else:
                paragraph = []
                while index < len(lines) and lines[index].strip() and not re.match(r"#{1,6} |```|\|", lines[index]) \
                        and not (paragraph and ITEM.match(lines[index])):
                    paragraph.append(lines[index].strip())
                    index += 1
                text = " ".join(paragraph)
                self.note(text)
                # A paragraph that is entirely bold is used as a small heading.
                if re.fullmatch(r"\*\*[^*]+\*\*", text):
                    out.append(f'<p class="question">{self.inline(text)}</p>')
                else:
                    out.append(f"<p>{self.inline(text)}</p>")
        return "\n".join(out)

    def table(self, lines):
        # Links in table cells never contain a pipe here, so a plain split is enough.
        rows = [[cell.strip() for cell in line.strip().strip("|").split("|")] for line in lines]
        head, body = rows[0], rows[2:]
        if any(len(row) != len(head) for row in rows):
            self.fail(f"uneven table under '{self.sections[-1][0]}'")
        for row in body:
            self.note(" ".join(row))
        header = "".join(f'<th scope="col">{self.inline(cell)}</th>' for cell in head)
        cells = "".join(
            "<tr>" + "".join(f'<td data-label="{html.escape(plain(name))}">{self.inline(cell)}</td>'
                             for name, cell in zip(head, row)) + "</tr>"
            for row in body)
        return f'<div class="table"><table><thead><tr>{header}</tr></thead><tbody>{cells}</tbody></table></div>'


def fill(template, values):
    text = (SITE / template).read_text(encoding="utf-8")
    text = re.sub(r"\{\{(\w+)\}\}", lambda match: values[match[1]], text)
    return text


def navigation(current):
    def item(href, label):
        here = ' aria-current="page"' if href == current else ""
        return f'<li><a href="{href}"{here}>{label}</a></li>'
    guides = "".join(item(output, label) for source, output, label, _ in PAGES if source != "LICENSE")
    modules = "".join(item(api_path(module), module) for module, _ in MODULES)
    return f"<p>Guides</p><ul>{guides}</ul><p>Swift API</p><ul>{modules}</ul>"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("output", type=Path)
    parser.add_argument("--base-path", default="")
    options = parser.parse_args()
    output = options.output
    output.mkdir(parents=True, exist_ok=True)

    # GitHub Actions supplies the repository. Local builds leave these links out.
    repository = os.environ.get("GITHUB_REPOSITORY", "")
    server = os.environ.get("GITHUB_SERVER_URL", "https://github.com")
    source_url = html.escape(f"{server}/{repository}") if repository else ""
    source_link = f'<a href="{source_url}">GitHub</a>' if source_url else ""
    download = (f'<a class="button" href="{source_url}/releases/latest">Download the latest release</a>'
                '<a class="button quiet" href="setup.html">Read the setup guide</a>') if source_url \
        else '<a class="button" href="setup.html">Read the setup guide</a>'

    pages = [(Page(source), target, label, description) for source, target, label, description in PAGES]
    anchors = {target: {anchor for _, _, anchor in page.headings} for page, target, _, _ in pages}
    files = set()
    search = []
    for number, (page, target, label, description) in enumerate(pages):
        for linked, anchor in page.links:
            if anchor and anchor not in anchors[linked]:
                page.fail(f"broken link to {linked}#{anchor}")
        files |= page.files
        search += [{"page": label, "url": target + (f"#{anchor}" if anchor else ""), "title": title, "text": text.strip()}
                   for title, anchor, text in page.sections]
        contents = "".join(f'<li class="level{level}"><a href="#{anchor}">{html.escape(text)}</a></li>'
                           for level, text, anchor in page.headings if level in (2, 3))
        steps = ""
        if number > 0:
            steps += f'<a href="{pages[number - 1][1]}"><span>Previous</span>{pages[number - 1][2]}</a>'
        if number + 1 < len(pages):
            steps += f'<a class="next" href="{pages[number + 1][1]}"><span>Next</span>{pages[number + 1][2]}</a>'
        (output / target).write_text(fill("page.html", {
            "title": html.escape(f"{label} | MacDreamView"), "description": html.escape(description),
            "navigation": navigation(target), "body": page.body, "steps": steps, "source": source_link,
            "contents": f'<p>On this page</p><ul>{contents}</ul>' if contents else "",
        }), encoding="utf-8")

    cards = "".join(f'<li><a href="{target}"><strong>{label}</strong><span>{description}</span></a></li>'
                    for source, target, label, description in PAGES if source not in ("README.md", "LICENSE"))
    modules = "".join(f'<li><a href="{api_path(module)}"><strong>{module}</strong><span>{description}</span></a></li>'
                      for module, description in MODULES)
    (output / "index.html").write_text(
        fill("home.html", {"download": download, "source": source_link, "guides": cards, "modules": modules}),
        encoding="utf-8")
    base = html.escape(options.base_path.rstrip("/") + "/")
    (output / "404.html").write_text(fill("404.html", {"base": base}), encoding="utf-8")
    (output / "search.js").write_text(
        "window.searchIndex = " + json.dumps(search, ensure_ascii=False).replace("</", "<\\/") + ";\n", encoding="utf-8")
    for name in ("style.css", "site.js", "demo.js"):
        shutil.copy(SITE / name, output / name)
    for file in files:
        shutil.copy(ROOT / file, output / Path(file).name)
    for old, target in OLD_GUIDES.items():
        folder = output / "guides" / "documentation" / "guides" / old
        folder.mkdir(parents=True)
        (folder / "index.html").write_text(
            f'<!doctype html><meta charset="utf-8"><title>Page moved</title>'
            f'<meta http-equiv="refresh" content="0; url=../../../../{target}">'
            f'<p>This page has <a href="../../../../{target}">moved</a>.</p>\n', encoding="utf-8")


if __name__ == "__main__":
    main()
