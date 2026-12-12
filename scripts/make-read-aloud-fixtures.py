#!/usr/bin/env python3
"""Task 0126: builds the read-aloud render fixtures in Shpindle/Resources/DebugFixtures.

- reader-render-uneven.epub: one chapter whose first 30 lines (15% of the text)
  each carry a page-tall plate, so most of the rendered chapter is plates and a
  text-length fraction points pages away from where that text is drawn.
- reader-render-rtl.epub: one Hebrew chapter, page-progression-direction rtl.

Usage: scripts/make-read-aloud-fixtures.py  (deterministic: fixed zip dates)
"""
import os
import zipfile

OUT = os.path.join(os.path.dirname(__file__), "..", "Shpindle", "Resources", "DebugFixtures")
DATE = (1980, 1, 1, 0, 0, 0)

CONTAINER = """<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
<rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>
"""


def opf(ident, title, lang, direction):
    ppd = f' page-progression-direction="{direction}"' if direction else ""
    return f"""<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="bookid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="bookid">{ident}</dc:identifier>
    <dc:title>{title}</dc:title>
    <dc:creator>Shpindle Tests</dc:creator>
    <dc:language>{lang}</dc:language>
    <meta property="dcterms:modified">2026-12-10T00:00:00Z</meta>
  </metadata>
  <manifest>
    <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
    <item id="ch1" href="chapter1.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine{ppd}><itemref idref="ch1"/></spine>
</package>
"""


def nav(lang, label):
    return f"""<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" lang="{lang}"><head><title>{label}</title></head>
<body><nav epub:type="toc"><ol><li><a href="chapter1.xhtml">{label}</a></li></ol></nav></body></html>
"""


def uneven_chapter():
    parts = ["<h1>The Uneven Watch</h1>"]
    for i in range(1, 201):
        parts.append(f"<p>Line {i:03d}. The keeper counts tide {i:03d} and writes it down.</p>")
        if i <= 30:
            parts.append(f'<div class="plate">Plate {i:02d}</div>')
    return """<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" lang="en"><head><title>The Uneven Watch</title>
<style>div.plate { height: 92vh; border: 1px solid #888; text-align: center; break-inside: avoid; }</style></head>
<body>
""" + "\n".join(parts) + "\n</body></html>\n"


def rtl_chapter():
    parts = ["<h1>המשמר הארוך</h1>"]
    for i in range(1, 241):
        parts.append(f"<p>שורה {i:03d}. השומר סופר את הגאות {i:03d} ורושם אותה במחברת.</p>")
    return """<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" lang="he" dir="rtl"><head><title>המשמר הארוך</title></head>
<body dir="rtl">
""" + "\n".join(parts) + "\n</body></html>\n"


def write(name, files):
    path = os.path.join(OUT, name)
    with zipfile.ZipFile(path, "w") as z:
        info = zipfile.ZipInfo("mimetype", DATE)
        info.compress_type = zipfile.ZIP_STORED
        z.writestr(info, "application/epub+zip")
        for arcname, text in files:
            info = zipfile.ZipInfo(arcname, DATE)
            info.compress_type = zipfile.ZIP_DEFLATED
            z.writestr(info, text.encode("utf-8"))
    print(path, os.path.getsize(path))


write("reader-render-uneven.epub", [
    ("META-INF/container.xml", CONTAINER),
    ("OEBPS/content.opf", opf("shpindle-debug-reader-render-uneven", "Reader Render Uneven", "en", None)),
    ("OEBPS/nav.xhtml", nav("en", "The Uneven Watch")),
    ("OEBPS/chapter1.xhtml", uneven_chapter()),
])
write("reader-render-rtl.epub", [
    ("META-INF/container.xml", CONTAINER),
    ("OEBPS/content.opf", opf("shpindle-debug-reader-render-rtl", "Reader Render RTL", "he", "rtl")),
    ("OEBPS/nav.xhtml", nav("he", "המשמר הארוך")),
    ("OEBPS/chapter1.xhtml", rtl_chapter()),
])
