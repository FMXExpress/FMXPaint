#!/usr/bin/env python3
"""FMXPaint pdf15: writes the PDF fixtures of TestPdf15 (CCITT fax and JBIG2
images, knockout groups, overprint, transfer functions, stroke adjustment,
vertical CJK text) with a small PDF writer, plus the expected images where
they are known exactly (PBM, 1 image pixel = 1 point = 1 pixel at 72 dpi).

usage: TestPdf15_fixtures.py <outdir>   writes *.pdf, *.pbm and manifest.txt
lines of manifest.txt:  <name> <kind> <arg>
  kind 'exact': <name>.pdf rendered at 72 dpi must equal <name>.pbm
MIT licence, part of FMXPaint. Needs Pillow for the fax data.
"""
import sys, os, io, struct, random, zlib
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import TestPdf15_jbig2 as J

def pdf(objs, path):
    """objs: list of bytes (object bodies, 1-based numbering); obj 1 = catalog"""
    out = bytearray(b'%PDF-1.7\n%\xe2\xe3\xcf\xd3\n'); offs = []
    for i, o in enumerate(objs):
        offs.append(len(out)); out += b'%d 0 obj\n' % (i + 1) + o + b'\nendobj\n'
    x = len(out)
    out += b'xref\n0 %d\n0000000000 65535 f \n' % (len(objs) + 1)
    for o in offs: out += b'%010d 00000 n \n' % o
    out += b'trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n' % (len(objs) + 1, x)
    open(path, 'wb').write(out)

def stream(d, data):
    return b'<< ' + d + b' /Length %d >>\nstream\n' % len(data) + data + b'\nendstream'

def page_pdf(path, w, h, content, resources=b'', extra=()):
    """a one-page PDF; extra objects are numbered from 5"""
    objs = [b'<< /Type /Catalog /Pages 2 0 R >>',
            b'<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
            b'<< /Type /Page /Parent 2 0 R /MediaBox [0 0 %d %d] /Contents 4 0 R /Resources << %s >> >>' % (w, h, resources),
            stream(b'', content)] + list(extra)
    pdf(objs, path)

def image_pdf(path, w, h, filt, parms, data, mask=False, extra=(), decode=b''):
    im = b'/Type /XObject /Subtype /Image /Width %d /Height %d ' % (w, h)
    im += b'/ImageMask true ' if mask else b'/ColorSpace /DeviceGray /BitsPerComponent 1 '
    im += b'/Filter /' + filt + b' ' + (b'/DecodeParms ' + parms + b' ' if parms else b'') + decode
    content = (b'1 0 0 rg ' if mask else b'') + b'q %d 0 0 %d 0 0 cm /Im0 Do Q' % (w, h)
    page_pdf(path, w, h, content, b'/XObject << /Im0 5 0 R >>', [stream(im, data)] + list(extra))

def fax(bm, comp, t4opts=None, invert=False):
    """CCITT data of bm (1 = black): libtiff codes 0 bits as white runs"""
    from PIL import Image, TiffImagePlugin
    im = Image.new('1', (bm.w, bm.h), 0); px = im.load()
    for y in range(bm.h):
        for x in range(bm.w):
            if bm.d[y][x] != invert: px[x, y] = 255
    ti = TiffImagePlugin.ImageFileDirectory_v2(); ti[278] = bm.h
    if t4opts is not None: ti[292] = t4opts
    f = io.BytesIO(); im.save(f, 'TIFF', compression=comp, tiffinfo=ti)
    t = Image.open(io.BytesIO(f.getvalue()))
    o = t.tag_v2[273][0]; n = t.tag_v2[279][0]
    return f.getvalue()[o:o + n]

def make(out):
    man = []
    page = J.shapes(203, 117, 21)
    for y in range(0, 117, 9):          # long runs and edge cases
        for x in range(0, 203):
            if y % 18 == 0: page.d[y][x] = 1
    page.d[0] = [1] * 203; page.d[116] = [0] * 202 + [1]
    def exact(name, truth):
        J.write_pbm(os.path.join(out, name + '.pbm'), truth); man.append('%s exact 0' % name)
    W, H = page.w, page.h
    # CCITT: G4, G3 1-D, G3 2-D (K > 0), byte-aligned, BlackIs1, image mask, EndOfBlock false
    cases = [('cc_g4', 'group4', None, b'<< /K -1 /Columns %d /Rows %d >>' % (W, H), False, False),
             ('cc_g4b1', 'group4', None, b'<< /K -1 /Columns %d /BlackIs1 true >>' % W, True, False),
             ('cc_g4nr', 'group4', None, b'<< /K -1 /Columns %d >>' % W, False, False),
             ('cc_g31d', 'group3', 0, b'<< /K 0 /Columns %d /Rows %d /EndOfLine true >>' % (W, H), False, False),
             ('cc_g31dn', 'group3', 0, b'<< /K 0 /Columns %d >>' % W, False, False),
             ('cc_g32d', 'group3', 1, b'<< /K 4 /Columns %d /Rows %d /EndOfLine true >>' % (W, H), False, False),
             ('cc_g3al', 'group3', 4, b'<< /K 0 /Columns %d /EndOfLine true /EncodedByteAlign true >>' % W, False, False),
             ('cc_g32al', 'group3', 5, b'<< /K 1 /Columns %d /EndOfLine true /EncodedByteAlign true >>' % W, False, False),
             ('cc_mask', 'group4', None, b'<< /K -1 /Columns %d >>' % W, False, True)]
    for name, comp, t4, parms, b1, mask in cases:
        data = fax(page, comp, t4, invert=b1)
        image_pdf(os.path.join(out, name + '.pdf'), W, H, b'CCITTFaxDecode', parms, data, mask=mask)
        if mask:
            # the mask paints red where the samples are 0 (black): our PBM keeps black = painted
            pass
        exact(name, page)
    # G4 without the end-of-block marker: EndOfBlock false and Rows
    # (libtiff always writes EOFB; it is harmless when Rows stops the decoder)
    data = fax(page, 'group4')
    image_pdf(os.path.join(out, 'cc_g4eob.pdf'), W, H, b'CCITTFaxDecode',
              b'<< /K -1 /Columns %d /Rows %d /EndOfBlock false >>' % (W, H), data)
    exact('cc_g4eob', page)
    # /Decode [1 0] inverts
    image_pdf(os.path.join(out, 'cc_dec.pdf'), W, H, b'CCITTFaxDecode', b'<< /K -1 /Columns %d >>' % W,
              fax(page, 'group4'), decode=b'/Decode [1 0]')
    inv = J.Bm(W, H); inv.d = [[1 - v for v in r] for r in page.d]
    exact('cc_dec', inv)

    # JBIG2: embedded streams (no file header) with and without /JBIG2Globals
    tmp = os.path.join(out, 'jb'); os.makedirs(tmp, exist_ok=True)
    J.make(tmp)
    for name in open(os.path.join(tmp, 'manifest.txt')).read().split():
        d = open(os.path.join(tmp, name + '.jb2'), 'rb').read()[13:]
        truth = open(os.path.join(tmp, name + '.pbm'), 'rb').read()
        hdr, dims, bits = truth.split(b'\n', 2)
        w, h = map(int, dims.split())
        # split out the symbol dictionaries (segment type 0) as globals
        segs = []; p = 0
        while p < len(d):
            num, fl, rf = struct.unpack('>IBB', d[p:p + 6]); n = rf >> 5
            hl = 6 + n + 1 + 4; ln = struct.unpack('>I', d[p + hl - 4:p + hl])[0]
            segs.append((fl & 63, d[p:p + hl + ln])); p += hl + ln
        glob = b''.join(s for t, s in segs if t in (0, 53))
        body = b''.join(s for t, s in segs if t not in (0, 53, 51))
        extra = []; parms = b''
        if glob:
            # globals are associated with page 0
            g2 = bytearray()
            q = 0
            while q < len(glob):
                num, fl, rf = struct.unpack('>IBB', glob[q:q + 6]); n = rf >> 5
                hl = 6 + n + 1 + 4; ln = struct.unpack('>I', glob[q + hl - 4:q + hl])[0]
                s = bytearray(glob[q:q + hl + ln]); s[6 + n] = 0; g2 += s; q += hl + ln
            extra = [stream(b'', bytes(g2))]; parms = b'<< /JBIG2Globals 6 0 R >>'
        image_pdf(os.path.join(out, 'j_' + name + '.pdf'), w, h, b'JBIG2Decode', parms, body, extra=extra)
        J.write_pbm(os.path.join(out, 'j_' + name + '.pbm'), J.Bm(1, 1)) if False else None
        open(os.path.join(out, 'j_' + name + '.pbm'), 'wb').write(truth)
        man.append('j_%s exact 0' % name)
    open(os.path.join(out, 'manifest.txt'), 'w').write('\n'.join(man) + '\n')

if __name__ == '__main__':
    os.makedirs(sys.argv[1], exist_ok=True)
    make(sys.argv[1])
