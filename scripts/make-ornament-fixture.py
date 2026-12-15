#!/usr/bin/env python3
"""Task 0224: builds Shpindle/Resources/DebugFixtures/reader-render-ornament.epub.

One chapter whose first page holds:
- #rr-ornament: an <img> section break like The Broken Earth's (a 290x24 light-grey
  bar with three dark asterisks),
- #rr-break: an <hr> that draws the same bar as a CSS background image,
- #rr-plate: a large, light picture (a plate / photo) at 80% of the column.
Text follows so the chapter has more pages.

Usage: scripts/make-ornament-fixture.py  (deterministic: fixed zip dates, no deps)
"""
import os
import struct
import zipfile
import zlib

OUT = os.path.join(os.path.dirname(__file__), "..", "Shpindle", "Resources", "DebugFixtures")
DATE = (1980, 1, 1, 0, 0, 0)


def png(width, height, pixel):
    """RGB PNG; `pixel(x, y)` returns an (r, g, b) tuple."""
    rows = b"".join(
        b"\x00" + bytes(c for x in range(width) for c in pixel(x, y)) for y in range(height))

    def chunk(kind, data):
        body = kind + data
        return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body) & 0xFFFFFFFF)

    header = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header)
            + chunk(b"IDAT", zlib.compress(rows, 9)) + chunk(b"IEND", b""))


def ornament(x, y):
    # Three 12x12 "asterisks" (a plus and an x) centred at 1/4, 1/2, 3/4 of the bar.
    for cx in (72, 145, 217):
        dx, dy = x - cx, y - 12
        if abs(dx) <= 6 and abs(dy) <= 6 and (dx == 0 or dy == 0 or abs(dx) == abs(dy)):
            return (0x33, 0x33, 0x33)
    return (0xD9, 0xD9, 0xD9)


def plate(x, y):
    # A light, warm gradient with a darker horizon band: a stand-in photo.
    if 150 <= y < 170:
        return (0x6B, 0x5A, 0x44)
    return (0xF0 - y // 8, 0xE0 - y // 6, 0xB8 - x // 6)


CONTAINER = """<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
<rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>
"""

OPF = """<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="bookid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="bookid">urn:shpindle:reader-render-ornament</dc:identifier>
    <dc:title>Reader Render Ornament</dc:title>
    <dc:creator>Shpindle Tests</dc:creator>
    <dc:language>en</dc:language>
    <meta property="dcterms:modified">2026-12-14T00:00:00Z</meta>
  </metadata>
  <manifest>
    <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
    <item id="ch1" href="chapter1.xhtml" media-type="application/xhtml+xml"/>
    <item id="css" href="style.css" media-type="text/css"/>
    <item id="orn" href="ornament.png" media-type="image/png"/>
    <item id="plate" href="plate.png" media-type="image/png"/>
  </manifest>
  <spine><itemref idref="ch1"/></spine>
</package>
"""

NAV = """<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" lang="en"><head><title>The Quiet Shore</title></head>
<body><nav epub:type="toc"><ol><li><a href="chapter1.xhtml">The Quiet Shore</a></li></ol></nav></body></html>
"""

CSS = """img.orn { display: block; width: 290px; height: 24px; margin: 1em auto; }
hr.sb { border: 0; width: 290px; height: 24px; margin: 1em auto;
  background: url(ornament.png) no-repeat center; }
img.plate { display: block; width: 80%; margin: 1em auto; }
"""


def chapter():
    def para(i):
        return f"<p>Line {i:03d}. The tide comes in quietly over the stones and goes out again.</p>"

    parts = ["<h1>The Quiet Shore</h1>", para(1), para(2),
             '<img id="rr-ornament" class="orn" src="ornament.png" alt="* * *"/>',
             para(3), para(4),
             '<hr id="rr-break" class="sb"/>',
             para(5),
             '<img id="rr-plate" class="plate" src="plate.png" alt="The shore at dusk"/>']
    parts += [para(i) for i in range(6, 120)]
    return """<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" lang="en"><head><title>The Quiet Shore</title>
<link rel="stylesheet" type="text/css" href="style.css"/></head>
<body>
""" + "\n".join(parts) + "\n</body></html>\n"


def write(name, files):
    path = os.path.join(OUT, name)
    with zipfile.ZipFile(path, "w") as z:
        info = zipfile.ZipInfo("mimetype", DATE)
        info.compress_type = zipfile.ZIP_STORED
        z.writestr(info, "application/epub+zip")
        for entry, data in files:
            info = zipfile.ZipInfo(entry, DATE)
            info.compress_type = zipfile.ZIP_DEFLATED
            z.writestr(info, data)
    print(path)


if __name__ == "__main__":
    write("reader-render-ornament.epub", [
        ("META-INF/container.xml", CONTAINER),
        ("OEBPS/content.opf", OPF),
        ("OEBPS/nav.xhtml", NAV),
        ("OEBPS/style.css", CSS),
        ("OEBPS/chapter1.xhtml", chapter()),
        ("OEBPS/ornament.png", png(290, 24, ornament)),
        ("OEBPS/plate.png", png(400, 260, plate)),
    ])
