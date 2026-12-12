#!/usr/bin/env python3
"""Generate a deterministic, copyright-free illustrated novel-sized EPUB."""
import random
import struct
import sys
import zipfile
import zlib

CHAPTERS = 32
PARAGRAPHS = 64
IMAGE_SIZE = 480
RANDOM = random.Random(61)
WORDS = """across after almost around between brought change chapter cloud coast
course dark distance early each earth evening field find follow garden glass
ground harbor house inside keep kind late light line little long morning near
night open order outside page place quiet read return river road room round
sea second shore small sound still stone street summer text their there thing
through time town under until voice walk water weather where window world""".split()


def chunk(kind, payload):
    return (struct.pack(">I", len(payload)) + kind + payload
            + struct.pack(">I", zlib.crc32(kind + payload)))


def illustration():
    pixels = b"".join(b"\0" + RANDOM.randbytes(IMAGE_SIZE) for _ in range(IMAGE_SIZE))
    return (b"\x89PNG\r\n\x1a\n"
            + chunk(b"IHDR", struct.pack(">IIBBBBB", IMAGE_SIZE, IMAGE_SIZE, 8, 0, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(pixels))
            + chunk(b"IEND", b""))


def xhtml(title, body):
    return (f'<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">'
            f'<head><title>{title}</title></head><body>{body}</body></html>')


def write(book, name, content, compression=zipfile.ZIP_DEFLATED):
    entry = zipfile.ZipInfo(name)
    book.writestr(entry, content, compress_type=compression)


def generate(path):
    with zipfile.ZipFile(path, "w") as book:
        write(book, "mimetype", "application/epub+zip", zipfile.ZIP_STORED)
        write(book, "META-INF/container.xml",
                      '<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
                      '<rootfiles><rootfile full-path="book.opf" media-type="application/oebps-package+xml"/>'
                      '</rootfiles></container>')
        manifest = ['<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>']
        spine = []
        toc = []
        for chapter in range(1, CHAPTERS + 1):
            title = f"Chapter {chapter}"
            href = f"chapter-{chapter}.xhtml"
            image = f"image-{chapter}.png"
            manifest.extend([
                f'<item id="c{chapter}" href="{href}" media-type="application/xhtml+xml"/>',
                f'<item id="i{chapter}" href="{image}" media-type="image/png"/>',
            ])
            spine.append(f'<itemref idref="c{chapter}"/>')
            toc.append(f'<li><a href="{href}">{title}</a></li>')
            text = [f'<h1>{title}</h1><img src="{image}" alt="Illustration" style="width:60%"/>']
            for _ in range(PARAGRAPHS):
                prose = " ".join(RANDOM.choices(WORDS, k=64)).capitalize()
                text.append(f"<p>{prose}.</p>")
            write(book, href, xhtml(title, "".join(text)))
            write(book, image, illustration())
        write(book, "nav.xhtml", xhtml("Contents", '<nav epub:type="toc"><ol>' + "".join(toc) + "</ol></nav>"))
        write(book, "book.opf",
                      '<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">'
                      '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
                      '<dc:identifier id="id">urn:Shpindle:perf:0061</dc:identifier>'
                      '<dc:title>Large Performance Fixture</dc:title><dc:language>en</dc:language>'
                      '<meta property="dcterms:modified">2026-01-01T00:00:00Z</meta></metadata>'
                      f'<manifest>{"".join(manifest)}</manifest><spine>{"".join(spine)}</spine></package>')


if __name__ == "__main__":
    generate(sys.argv[1])
