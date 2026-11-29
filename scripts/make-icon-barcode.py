#!/usr/bin/env python3
"""Writes the label's barcode into the app icon SVGs. The full drawing gets a real, scannable EAN-8
(96385074: guard bars, 1-4 module bars and gaps, quiet zones); the 32 px drawing gets a short
pixel-aligned pattern with fewer, thicker bars. Run it after editing the label, then make-icon.swift.
Usage: python3 scripts/make-icon-barcode.py docs/brand/app-icon.svg docs/brand/app-icon-32.svg"""
import re, sys
INK = "#1D1E20"
L = "0001101 0011001 0010011 0111101 0100011 0110001 0101111 0111011 0110111 0001011".split()
R = ["".join("1" if c == "0" else "0" for c in x) for x in L]
def ean8(code):
    d = [int(c) for c in code]
    assert (3 * (d[0] + d[2] + d[4] + d[6]) + d[1] + d[3] + d[5] + d[7]) % 10 == 0, "bad check digit"
    mods = "101" + "".join(L[x] for x in d[:4]) + "01010" + "".join(R[x] for x in d[4:]) + "101"
    guard = set(range(3)) | set(range(31, 36)) | set(range(64, 67))
    return mods, guard
def runs(mods, guard):
    out, i = [], 0
    while i < len(mods):
        j = i
        while j < len(mods) and mods[j] == mods[i]: j += 1
        if mods[i] == "1": out.append((i, j - i, i in guard))
        i = j
    return out
def group(bars, x0, y, h, gh, m):
    rects = "".join(f'<rect x="{x0 + s*m:g}" y="{y}" width="{w*m:g}" height="{gh if g else h}" fill="{INK}"/>' for s, w, g in bars)
    return f'<g id="barcode">{rects}</g>'
# Full drawing: EAN-8 96385074, 4-unit modules (268 wide), centred on the label (x 378..646),
# leaving 52-unit quiet zones inside the label's white; guard bars run 16 below the data bars.
mods, guard = ean8("96385074")
full = group(runs(mods, guard), 512 - len(mods) * 4 / 2, 604, 88, 104, 4)
# 32 px drawing: one 32-unit module = one pixel at 32 px. Guard, thin/thick data bars, guard:
# 1-2-1-1 px bars with 1 px gaps (x 384..640 = px 12..20), 3 px tall, guards half a pixel longer.
small_mods = "10110101"
small_guard = {0, 7}
small = group(runs(small_mods, small_guard), 384, 608, 96, 112, 32)
pat = re.compile(r'<g (?:id="barcode"|transform="translate\([^)]*\)")>.*?</g>')
for path, g in ((sys.argv[1], full), (sys.argv[2], small)):
    s = open(path).read()
    s2, n = pat.subn(g, s)
    assert n == 1, path
    open(path, "w").write(s2)
print(mods)
