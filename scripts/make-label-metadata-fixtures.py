#!/usr/bin/env python3
"""Writes the sample files for Peel Good label metadata (docs/label-print-metadata.md).

Run from the repository root:

    python3 scripts/make-label-metadata-fixtures.py

The files land in Tests/PeelGoodCoreTests/Fixtures/LabelMetadata and are checked in, so label editors can test
their output against them. Standard library only.
"""

import json
import os
import struct
import zlib

NS = "https://fermium.ltd.uk/ns/peelgood/label/1"
OUT = os.path.join(os.path.dirname(__file__), "..", "Tests", "PeelGoodCoreTests", "Fixtures", "LabelMetadata")
MM = 72 / 25.4

# "https://nextlevelat.eu" as a QR code (level M), one string per row of modules, top first, from Core Image's
# CIQRCodeGenerator. Drawn 3 dots a module at 180 dpi, so it scans on the tape as the codes field says.
QR = [
    "1111111001100000101111111",
    "1000001000000001001000001",
    "1011101011001011101011101",
    "1011101011000110001011101",
    "1011101011100010101011101",
    "1000001010010011101000001",
    "1111111010101010101111111",
    "0000000011001001100000000",
    "1011111001011101001111100",
    "1110000001100100100100010",
    "0001111110010111011011011",
    "1000000110001000111110001",
    "1101001010010111111010111",
    "1111000011101000110101010",
    "1010101111100011100111011",
    "1011010110001011101110001",
    "1010001111101111111110100",
    "0000000011100011100011000",
    "1111111001011010101010111",
    "1000001011010010100011000",
    "1011101011110001111110111",
    "1011101010001101011011111",
    "1011101010100110110001101",
    "1000001000001101111111001",
    "1111111010001010001111111",
]
QR_MODULE_MM = 3 * 25.4 / 180
QR_X_MM = 50


def qr_modules():
    """(column, row) of every dark module."""
    return [(x, y) for y, row in enumerate(QR) for x, c in enumerate(row) if c == "1"]

FULL = {
    "version": "1.0", "media": "tape", "width": 18, "length": 82.4, "band": 15.8, "ends": 3, "dpi": 180,
    "heads": ["pt-128-180", "pt-560-360"], "cut": "half", "ink": "crisp", "cutoff": 50, "fit": "direct",
    "orientation": "along", "colours": "black-on-white",
    "codes": [{"format": "QRCode", "text": "https://nextlevelat.eu"}], "source": "Millet labels; demo000u; rev 3",
}


def fmt(v):
    return ("%g" % v) if isinstance(v, (int, float)) else v


def attr_value(key, value):
    """A field as SVG and XMP write it: lists space separated, codes as format:text, the text URL-encoded."""
    from urllib.parse import quote
    if key == "codes":
        return " ".join("%s:%s" % (c["format"], quote(c["text"], safe="")) for c in value)
    if isinstance(value, list):
        return " ".join(value)
    return str(fmt(value))


def esc(s):
    return s.replace("&", "&amp;").replace("<", "&lt;").replace('"', "&quot;")


def write(name, data):
    with open(os.path.join(OUT, name), "wb") as f:
        f.write(data if isinstance(data, bytes) else data.encode("utf-8"))


# SVG

def svg(fields, extra="", length=82.4, width=18, raw_attrs=None, qr=False):
    attrs = raw_attrs if raw_attrs is not None else "" if fields is None else " ".join('lp:%s="%s"' % (k, esc(attr_value(k, v))) for k, v in fields.items())
    meta = ""
    if fields is not None or raw_attrs is not None:
        meta = '  <metadata>\n    <lp:label xmlns:lp="%s" %s/>\n  </metadata>\n' % (NS, attrs)
    if qr:
        top = (width - len(QR) * QR_MODULE_MM) / 2
        extra += '  <path d="%s" fill="black"/>\n' % " ".join(
            "M%.4f %.4fh%.4fv%.4fh-%.4fz" % (QR_X_MM + x * QR_MODULE_MM, top + y * QR_MODULE_MM, QR_MODULE_MM, QR_MODULE_MM, QR_MODULE_MM)
            for x, y in qr_modules())
    return (
        '<svg xmlns="http://www.w3.org/2000/svg" width="%smm" height="%smm" viewBox="0 0 %s %s">\n%s%s'
        '  <rect x="3" y="2" width="%s" height="%s" fill="none" stroke="black" stroke-width="0.5"/>\n'
        '  <rect x="8" y="6" width="30" height="6" fill="black"/>\n</svg>\n'
    ) % (fmt(length), fmt(width), fmt(length), fmt(width), meta, extra, fmt(length - 6), fmt(width - 4))


# PDF

def xmp(fields, seq=False):
    """An XMP packet with the fields as lp: elements; with seq, heads and codes as rdf:Seq."""
    lines = []
    for k, v in fields.items():
        if seq and k in ("heads", "codes"):
            items = v if k == "heads" else [attr_value("codes", [c]) for c in v]
            lis = "".join("<rdf:li>%s</rdf:li>" % esc(i) for i in items)
            lines.append("      <lp:%s><rdf:Seq>%s</rdf:Seq></lp:%s>" % (k, lis, k))
        else:
            lines.append("      <lp:%s>%s</lp:%s>" % (k, esc(attr_value(k, v)), k))
    return (
        '<?xpacket begin="﻿" id="W5M0MpCehiHzreSzNTczkc9d"?>\n'
        '<x:xmpmeta xmlns:x="adobe:ns:meta/">\n'
        '  <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">\n'
        '    <rdf:Description rdf:about="" xmlns:dc="http://purl.org/dc/elements/1.1/">\n'
        '      <dc:format>application/pdf</dc:format>\n'
        '    </rdf:Description>\n'
        '    <rdf:Description rdf:about="" xmlns:lp="%s">\n%s\n'
        '    </rdf:Description>\n'
        '  </rdf:RDF>\n'
        '</x:xmpmeta>\n'
        '<?xpacket end="w"?>'
    ) % (NS, "\n".join(lines))


def pdf_string(s):
    return "(" + s.replace("\\", "\\\\").replace("(", "\\(").replace(")", "\\)") + ")"


def pdf(xmp_text=None, info_json=None, length=82.4, width=18, compress_xmp=False, qr=False):
    w, h = length * MM, width * MM
    content = ("0 g %.2f %.2f %.2f %.2f re f 0.5 w %.2f %.2f %.2f %.2f re S" % (
        8 * MM, 6 * MM, 30 * MM, 6 * MM, 3 * MM, 2 * MM, w - 6 * MM, h - 4 * MM)).encode()
    if qr:
        m = QR_MODULE_MM * MM
        top = (width - len(QR) * QR_MODULE_MM) / 2 * MM
        content += b"".join(b" %.3f %.3f %.3f %.3f re" % (QR_X_MM * MM + x * m, h - top - (y + 1) * m, m, m) for x, y in qr_modules()) + b" f"
    objects = []
    catalog = "<< /Type /Catalog /Pages 2 0 R%s >>" % (" /Metadata 5 0 R" if xmp_text else "")
    objects.append(catalog.encode())
    objects.append(b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>")
    objects.append(("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 %.2f %.2f] /TrimBox [0 0 %.2f %.2f] /Contents 4 0 R >>" % (w, h, w, h)).encode())
    objects.append(b"<< /Length %d >>\nstream\n" % len(content) + content + b"\nendstream")
    if xmp_text:
        body = xmp_text.encode("utf-8")
        if compress_xmp:
            body = zlib.compress(body)
            objects.append(b"<< /Type /Metadata /Subtype /XML /Filter /FlateDecode /Length %d >>\nstream\n" % len(body) + body + b"\nendstream")
        else:
            objects.append(b"<< /Type /Metadata /Subtype /XML /Length %d >>\nstream\n" % len(body) + body + b"\nendstream")
    info_index = None
    if info_json is not None:
        objects.append(("<< /Producer (peel-good-inc fixtures) /LabelPrint %s >>" % pdf_string(info_json)).encode())
        info_index = len(objects)
    out = b"%PDF-1.7\n%\xe2\xe3\xcf\xd3\n"
    offsets = []
    for i, obj in enumerate(objects, 1):
        offsets.append(len(out))
        out += b"%d 0 obj\n" % i + obj + b"\nendobj\n"
    xref = len(out)
    out += b"xref\n0 %d\n0000000000 65535 f \n" % (len(objects) + 1)
    for o in offsets:
        out += b"%010d 00000 n \n" % o
    trailer = "<< /Size %d /Root 1 0 R%s >>" % (len(objects) + 1, (" /Info %d 0 R" % info_index) if info_index else "")
    out += b"trailer\n" + trailer.encode() + b"\nstartxref\n%d\n%%%%EOF\n" % xref
    return out


# PNG

def chunk(kind, data):
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)


def png(text=None, dpi=180, compressed=False, keyword="LabelPrint", width_px=112, length_px=583, qr=False):
    """The printable band, 1-bit, one pixel per dot: width_px across the tape, length_px along it, landscape."""
    w, h = length_px, width_px
    dark = set()
    if qr:
        dots = round(3 * dpi / 180)
        x0, y0 = round(QR_X_MM / 25.4 * dpi), (h - len(QR) * dots) // 2
        for x, y in qr_modules():
            for dx in range(dots):
                for dy in range(dots):
                    dark.add((x0 + x * dots + dx, y0 + y * dots + dy))
    rows = []
    for y in range(h):
        row = bytearray((w + 7) // 8)
        for x in range(w):
            border = x < 2 or x >= w - 2 or y < 2 or y >= h - 2
            block = 40 <= x < 250 and 40 <= y < 70
            if not (border or block or (x, y) in dark):
                row[x // 8] |= 0x80 >> (x % 8)   # 1 is white in a 1-bit grayscale PNG
        rows.append(b"\x00" + bytes(row))
    out = b"\x89PNG\r\n\x1a\n"
    out += chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 1, 0, 0, 0, 0))
    if dpi:
        ppm = round(dpi / 0.0254)
        out += chunk(b"pHYs", struct.pack(">IIB", ppm, ppm, 1))
    if text is not None:
        body = text.encode("utf-8")
        if compressed:
            body = zlib.compress(body)
        out += chunk(b"iTXt", keyword.encode() + b"\x00" + (b"\x01\x00" if compressed else b"\x00\x00") + b"\x00\x00" + body)
    out += chunk(b"IDAT", zlib.compress(b"".join(rows)))
    out += chunk(b"IEND", b"")
    return out


def main():
    os.makedirs(OUT, exist_ok=True)
    full_json = json.dumps(FULL, separators=(",", ":"))
    minimal = {"version": "1.0", "media": "tape", "width": 12}

    # Full records, one per file type.
    write("tape-18mm.svg", svg(FULL, qr=True))
    write("tape-18mm.pdf", pdf(xmp(FULL), full_json, qr=True))
    write("tape-18mm-180dpi.png", png(full_json, qr=True))

    # The smallest useful record.
    write("minimal-12mm.svg", svg(minimal, length=50, width=12))
    write("minimal-12mm.pdf", pdf(None, json.dumps(minimal, separators=(",", ":")), length=50, width=12))
    write("minimal-12mm.png", png(json.dumps(minimal), compressed=True, width_px=70, length_px=354))

    # No record at all.
    write("no-metadata.svg", svg(None))
    write("no-metadata.pdf", pdf())
    write("no-metadata.png", png(None))

    # Partial: some fields, no width.
    write("partial.svg", svg({"version": "1.1", "cut": "full", "ink": "photo"}))

    # Bad values among good ones, and a field a later 1.x might add.
    write("bad-values.svg", svg(None, raw_attrs='lp:version="1.0" lp:media="tape" lp:width="18mm" lp:cut="sideways" '
                                               'lp:ink="CRISP" lp:cutoff="150" lp:orientation="along" lp:sparkle="yes"'))

    # Records that can't be used at all.
    write("malformed.png", png('{"version":"1.0","media":"tape",'))
    write("not-an-object.pdf", pdf(None, "[1, 2, 3]"))
    write("broken-xml.svg", '<svg xmlns="http://www.w3.org/2000/svg" width="50mm" height="12mm">\n  <metadata>\n'
                            '    <lp:label xmlns:lp="%s" lp:version="1.0" lp:media="tape" lp:width="12"/>\n  </metadata>\n'
                            '  <rect width="10" height="5"\n</svg>\n' % NS)
    write("no-version.svg", svg({"media": "tape", "width": 18}))
    write("version-2.svg", svg({"version": "2.0", "media": "tape", "width": 18}))
    write("version-2.pdf", pdf(xmp({"version": "2.0", "media": "tape", "width": 18}), json.dumps({"version": "2.0", "media": "tape", "width": 18})))
    write("version-2.png", png(json.dumps({"version": "2.0", "media": "tape", "width": 18})))

    # PDF variants: XMP with rdf:Seq lists, compressed; info only, with the version under the draft's "lp" key;
    # XMP and info that differ.
    write("xmp-seq.pdf", pdf(xmp(FULL, seq=True), None, compress_xmp=True, qr=True))

    # Says it has a code that isn't on the label.
    write("missing-code.svg", svg(dict(FULL, codes=[{"format": "QRCode", "text": "https://example.com/not-drawn"}])))
    write("info-only-lp-key.pdf", pdf(None, json.dumps({"lp": "1.0", "media": "tape", "width": 9, "cut": "chain"}), length=40, width=9))
    write("xmp-and-info-differ.pdf", pdf(xmp({"version": "1.0", "media": "tape", "width": 18, "cut": "full"}),
                                         json.dumps({"version": "1.0", "media": "tape", "width": 18, "cut": "half"})))

    # Die-cut labels, and no cut.
    write("die-cut.svg", svg({"version": "1.0", "media": "die-cut", "width": 62, "length": 29, "orientation": "across"}, length=62, width=29))
    write("no-cut.svg", svg({"version": "1.0", "media": "tape", "width": 18, "cut": "none"}))

    # A PNG made for the 360 dpi head.
    write("tape-18mm-360dpi.png", png(json.dumps(dict(FULL, dpi=360)), dpi=360, width_px=234, length_px=1167, qr=True))


if __name__ == "__main__":
    main()
