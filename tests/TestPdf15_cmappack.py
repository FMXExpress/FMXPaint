#!/usr/bin/env python3
"""
FMXPaint - pdf15: packs the predefined CJK CMaps of Adobe cmap-resources
(https://github.com/adobe-type-tools/cmap-resources, BSD-3-Clause) into
src/ImgPdfCMapData.inc for ImgPdfCMaps.

usage: python3 -I TestPdf15_cmappack.py <cmap-resources checkout> <out.bin> <ImgPdfCMapData.inc>

This script: MIT licence, part of FMXPaint.
"""
import sys, os, re, zlib
SRC = sys.argv[1]
NAMES = """GB-EUC-H GB-EUC-V GBpc-EUC-H GBpc-EUC-V GBK-EUC-H GBK-EUC-V GBKp-EUC-H GBKp-EUC-V GBK2K-H GBK2K-V
UniGB-UCS2-H UniGB-UCS2-V UniGB-UTF16-H UniGB-UTF16-V
B5pc-H B5pc-V HKscs-B5-H HKscs-B5-V ETen-B5-H ETen-B5-V ETenms-B5-H ETenms-B5-V CNS-EUC-H CNS-EUC-V
UniCNS-UCS2-H UniCNS-UCS2-V UniCNS-UTF16-H UniCNS-UTF16-V
83pv-RKSJ-H 90ms-RKSJ-H 90ms-RKSJ-V 90msp-RKSJ-H 90msp-RKSJ-V 90pv-RKSJ-H Add-RKSJ-H Add-RKSJ-V
EUC-H EUC-V Ext-RKSJ-H Ext-RKSJ-V H V UniJIS-UCS2-H UniJIS-UCS2-V UniJIS-UCS2-HW-H UniJIS-UCS2-HW-V
UniJIS-UTF16-H UniJIS-UTF16-V
KSC-EUC-H KSC-EUC-V KSCms-UHC-H KSCms-UHC-V KSCms-UHC-HW-H KSCms-UHC-HW-V KSCpc-EUC-H
UniKS-UCS2-H UniKS-UCS2-V UniKS-UTF16-H UniKS-UTF16-V""".split()
files = {}
for root, ds, fs in os.walk(SRC):
    if 'deprecated' in root: continue
    if root.endswith('/CMap'):
        for f in fs: files.setdefault(f, os.path.join(root, f))
def parse(name):
    t = open(files[name], 'rb').read().decode('latin-1')
    t = re.sub(r'%[^\n]*', '', t)
    use = re.search(r'/([\w.-]+)\s+usecmap', t)
    wm = re.search(r'/WMode\s+(\d)', t)
    ords = re.search(r'/Ordering\s+\((\w+)\)', t)
    spaces, ranges = [], []
    for blk in re.findall(r'begincodespacerange(.*?)endcodespacerange', t, re.S):
        for a, b in re.findall(r'<([0-9a-fA-F]+)>\s*<([0-9a-fA-F]+)>', blk):
            spaces.append((len(a) // 2, int(a, 16), int(b, 16)))
    for blk in re.findall(r'begincidrange(.*?)endcidrange', t, re.S):
        for a, b, c in re.findall(r'<([0-9a-fA-F]+)>\s*<([0-9a-fA-F]+)>\s*(\d+)', blk):
            ranges.append((len(a) // 2, int(a, 16), int(b, 16), int(c)))
    for blk in re.findall(r'begincidchar(.*?)endcidchar', t, re.S):
        for a, c in re.findall(r'<([0-9a-fA-F]+)>\s*(\d+)', blk):
            ranges.append((len(a) // 2, int(a, 16), int(a, 16), int(c)))
    if re.search(r'beginnotdefrange', t):
        for blk in re.findall(r'beginnotdefrange(.*?)endnotdefrange', t, re.S):
            pass
    return dict(use=use.group(1) if use else '', wmode=int(wm.group(1)) if wm else 0,
                ordering=ords.group(1) if ords else '', spaces=spaces, ranges=ranges)
need = list(NAMES)
done = {}
while need:
    n = need.pop()
    if n in done: continue
    done[n] = parse(n)
    if done[n]['use']: need.append(done[n]['use'])

def expand(n):
    d = {}
    for nb, a, b, c in done[n]['ranges']:
        for k in range(a, b + 1): d[(nb, k)] = c + k - a
    return d
def mapranges(d):
    r = []
    for k in sorted(d):
        if r and r[-1][0] == k[0] and r[-1][2] + 1 == k[1] and r[-1][3] + (k[1] - r[-1][1]) == d[k]: r[-1][2] = k[1]
        else: r.append([k[0], k[1], k[1], d[k]])
    return r
def toranges(keys):
    keys = sorted(keys); r = []
    for k in keys:
        if r and r[-1][1] + 1 == k: r[-1][1] = k
        else: r.append([k, k])
    return r
# UniXX-UCS2-H: the 2-byte part of UniXX-UTF16-H, less some codes, plus overrides
derive = {}
for o in ['JIS', 'GB', 'CNS', 'KS']:
    u = expand('Uni%s-UCS2-H' % o); t = expand('Uni%s-UTF16-H' % o)
    rem = toranges([k[1] for k in t if k[0] == 2 and k not in u])
    ov = {k: u[k] for k in u if t.get(k) != u[k]}
    derive['Uni%s-UCS2-H' % o] = ('Uni%s-UTF16-H' % o, rem, mapranges(ov))
def vu(x):
    o = bytearray()
    while True:
        b = x & 0x7f; x >>= 7
        if x: o.append(b | 0x80)
        else: o.append(b); return bytes(o)
def vs(x): return vu((x << 1) if x >= 0 else ((-x << 1) - 1))
blob = bytearray()
names = sorted(done)
blob += vu(len(names))
for n in names:
    c = done[n]
    blob += bytes([len(n)]) + n.encode() + bytes([len(c['use'])]) + c['use'].encode()
    blob += bytes([len(c['ordering'])]) + c['ordering'].encode() + bytes([c['wmode']])
    blob += vu(len(c['spaces']))
    for nb, a, b in c['spaces']: blob += bytes([nb]) + vu(a) + vu(b)
    if n in derive:
        base, rem, ov = derive[n]
        blob += bytes([1, len(base)]) + base.encode() + vu(len(rem))
        p = 0
        for lo, hi in rem:
            blob += vu(lo - p) + vu(hi - lo); p = hi + 1
        rs = ov
    else:
        blob += bytes([0])
        rs = mapranges(expand(n))
    blob += vu(len(rs))
    pe, pc, pn = 0, 0, 0
    for nb, a, b, cid in rs:
        if nb != pn: pe = 0; pn = nb
        blob += bytes([nb]) + vs(a - pe) + vu(b - a) + vs(cid - pc)
        pe = b + 1; pc = cid + (b - a) + 1
z = zlib.compress(bytes(blob), 9)
print(len(names), 'cmaps raw', len(blob), 'deflated', len(z), file=sys.stderr)
open(sys.argv[2], 'wb').write(z)
import base64
if len(sys.argv) > 3:
    b = base64.b64encode(z).decode()
    parts = [b[i:i + 200] for i in range(0, len(b), 200)]
    lic = open(os.path.join(SRC, 'LICENSE.md')).read().strip().replace('(*', '( *').replace('*)', '* )')
    with open(sys.argv[3], 'w', newline='\n') as f:
        f.write('(*\n  FMXPaint - pdf15: the predefined CJK CMaps of ISO 32000-1 table 118\n'
                '  (and those they use), packed by FMXPaint from Adobe\'s cmap-resources\n'
                '  (https://github.com/adobe-type-tools/cmap-resources, 2023):\n'
                '  deflated, base64. Generated; do not edit. The CMap data is\n'
                '  under this licence:\n\n')
        for line in lic.split('\n'): f.write(('  ' + line).rstrip() + '\n')
        f.write('*)\n\nconst\n  PdfCMapPackedLen = %d;\n  PdfCMapPacked: array[0..%d] of string = (\n' % (len(z), len(parts) - 1))
        f.write(',\n'.join("    '" + p + "'" for p in parts))
        f.write(');\n')
    print('inc', os.path.getsize(sys.argv[3]), file=sys.stderr)
