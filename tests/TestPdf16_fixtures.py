#!/usr/bin/env python3
"""FMXPaint pdf16: the PDF fixtures of TestPdf16 for the overprint preview
(transparency groups with their own colourants, many spot colours, CMYK and
DeviceN images) written with TestPdf15_fixtures' small PDF writer, and the
JBIG2 files of TestPdf16_jbig2.py.

usage: TestPdf16_fixtures.py <outdir>   writes *.pdf, the jbig2/ files and manifest.txt
lines of manifest.txt:  <name> <kind> [<expected>]
  kind 'inks': <name>.pdf (100 x 100 pt) at 72 dpi; <expected> lists
  x,y=channel:value,... colourant amounts (0..255) at device pixels,
  channels C M Y K or a spot name
MIT licence, part of FMXPaint.
"""
import sys, os, struct, zlib
sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from TestPdf15_fixtures import pdf, stream
import TestPdf16_jbig2 as J16

def page(path, content, res=b'', extra=()):
    objs = [b'<< /Type /Catalog /Pages 2 0 R >>',
            b'<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
            b'<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] /Contents 4 0 R /Resources << %s >> >>' % res,
            stream(b'', content)] + list(extra)
    pdf(objs, path)

def sep(name, c, m, y, k):
    """a Separation space with a linear CMYK alternate"""
    fn = b'<< /FunctionType 2 /Domain [0 1] /C0 [0 0 0 0] /C1 [%g %g %g %g] /N 1 >>' % (c, m, y, k)
    return b'[/Separation /%s /DeviceCMYK %s]' % (name.encode(), fn)

IPA = '/usr/share/fonts/opentype/ipafont-gothic/ipag.ttf'

def vert_fixture(out):
    """vt_ipag_h.pdf: CIDs of the horizontal glyphs, vt_ipag_v.pdf: of their
    'vert' forms, both through Identity-V and CIDToGIDMap /Identity"""
    try:
        import io
        from fontTools.ttLib import TTFont
        from fontTools import subset
    except ImportError:
        return False
    if not os.path.exists(IPA):
        return False
    text = '\u300c\u3001\u3002\u30fc\u300d\uff08'
    opts = subset.Options()
    opts.layout_features = ['vert', 'vrt2']
    opts.notdef_outline = True
    f = TTFont(IPA)
    sub = subset.Subsetter(opts)
    sub.populate(text=text)
    sub.subset(f)
    b = io.BytesIO()
    f.save(b)
    data = b.getvalue()
    cmap = f.getBestCmap()
    order = f.getGlyphOrder()
    vmap = {}
    for lk in f['GSUB'].table.LookupList.Lookup:
        for st in lk.SubTable:
            if hasattr(st, 'mapping'):
                vmap.update(st.mapping)
    hg = [order.index(cmap[ord(c)]) for c in text]
    vg = [order.index(vmap.get(order[g], order[g])) for g in hg]
    for tag, gids in (('h', hg), ('v', vg)):
        hexs = b''.join(b'%04X' % g for g in gids)
        objs = [b'<< /Type /Catalog /Pages 2 0 R >>',
                b'<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
                b'<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 300] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>',
                stream(b'', b'BT /F1 40 Tf 30 280 Td <%s> Tj ET' % hexs),
                b'<< /Type /Font /Subtype /Type0 /BaseFont /AAAAAA+IPAGothic /Encoding /Identity-V /DescendantFonts [6 0 R] >>',
                b'<< /Type /Font /Subtype /CIDFontType2 /BaseFont /AAAAAA+IPAGothic /CIDSystemInfo << /Registry (Adobe) '
                b'/Ordering (Identity) /Supplement 0 >> /FontDescriptor 7 0 R /DW 1000 /CIDToGIDMap /Identity >>',
                b'<< /Type /FontDescriptor /FontName /AAAAAA+IPAGothic /Flags 4 /FontBBox [0 -141 1000 859] /ItalicAngle 0 '
                b'/Ascent 859 /Descent -141 /CapHeight 700 /StemV 80 /FontFile2 8 0 R >>',
                stream(b'/Length1 %d' % len(data), data)]
        pdf(objs, os.path.join(out, 'vt_ipag_%s.pdf' % tag))
    return True

def make(out):
    man = []
    os.makedirs(out, exist_ok=True)
    gs_op = b'/GS1 << /Type /ExtGState /OP true /op true /OPM 1 >> /GS0 << /Type /ExtGState /OP false /op false >>'

    # 1. a non-isolated group at 50 % over cyan: magenta inside; then an
    #    overprinting yellow (OPM 1) over all: the group's own colourants
    #    (C 0.6 -> 0.3, M 0.4) stay, yellow is added
    grp = stream(b'/Type /XObject /Subtype /Form /BBox [0 0 100 100] /Group << /S /Transparency >>',
                 b'0 0.8 0 0 k 30 30 50 50 re f')
    page(os.path.join(out, 'op16_grp.pdf'),
         b'0.6 0 0 0 k 10 10 60 60 re f q /Half gs /Fm Do Q /GS1 gs 0 0 1 0 k 20 20 70 20 re f',
         b'/ExtGState << /Half << /ca 0.5 /CA 0.5 >> ' + gs_op + b' >> /XObject << /Fm 5 0 R >>', [grp])
    man.append('op16_grp inks 50,50=C:77,M:102,Y:0,K:0 50,65=C:77,M:102,Y:255,K:0 20,75=C:153,M:0,Y:255,K:0 '
               '75,40=C:0,M:102,Y:0,K:0')

    # 2. an overprinting paint inside a non-isolated group: the backdrop's
    #    colourants are kept inside the group too
    grp2 = stream(b'/Type /XObject /Subtype /Form /BBox [0 0 100 100] /Group << /S /Transparency >>',
                  b'/GS1 gs 0 1 0 0 k 30 30 50 50 re f')
    page(os.path.join(out, 'op16_grpop.pdf'),
         b'0.5 0 0 0 k 10 10 60 60 re f /Fm Do',
         b'/ExtGState << ' + gs_op + b' >> /XObject << /Fm 5 0 R >>', [grp2])
    man.append('op16_grpop inks 50,50=C:128,M:255 75,40=C:0,M:255 20,80=C:128,M:0')

    # 3. twelve spot colours, each a vertical stripe, all overprinting a
    #    horizontal band of a thirteenth
    cs = b''
    body = b'/GS1 gs /CS12 cs 1 scn 0 40 100 20 re f '
    for i in range(12):
        cs += b'/CS%d %s ' % (i, sep('Spot%d' % i, (i % 4 == 0) * 0.8, (i % 4 == 1) * 0.8, (i % 4 == 2) * 0.8, 0.1 * (i % 3)))
        body += b'/CS%d cs %g scn %d 0 8 100 re f ' % (i, 0.5 + i * 0.04, 2 + i * 8)
    cs += b'/CS12 %s ' % sep('Band', 0.2, 0.2, 0, 0.5)
    page(os.path.join(out, 'op16_spots.pdf'), body, b'/ColorSpace << ' + cs + b' >> /ExtGState << ' + gs_op + b' >>')
    exp = []
    for i in range(12):
        x = 6 + i * 8
        exp.append('%d,50=Spot%d:%d,Band:255' % (x, i, round((0.5 + i * 0.04) * 255)))
        exp.append('%d,20=Spot%d:%d,Band:0' % (x, i, round((0.5 + i * 0.04) * 255)))
    man.append('op16_spots inks ' + ' '.join(exp))

    # 4. an 8-bit DeviceCMYK image overprinting (OPM 1) a spot background:
    #    the spot shows through (the image does not paint it); OPM 1 does
    #    not apply to images, so its zero cyan replaces the backdrop's
    w = h = 4
    data = bytearray()
    for y in range(h):
        for x in range(w):
            data += bytes([0, 200 if x < 2 else 0, 0, 100 if y < 2 else 0])
    img = stream(b'/Type /XObject /Subtype /Image /Width 4 /Height 4 /ColorSpace /DeviceCMYK /BitsPerComponent 8',
                 bytes(data))
    page(os.path.join(out, 'op16_img.pdf'),
         b'/CSa cs 1 scn 0 0 100 100 re f 0.4 0 0 0 k 0 0 100 50 re f /GS1 gs q 80 0 0 80 10 10 cm /Im Do Q',
         b'/ColorSpace << /CSa ' + sep('Gold', 0, 0.3, 0.9, 0.1) + b' >> /ExtGState << ' + gs_op +
         b' >> /XObject << /Im 5 0 R >>', [img])
    # device rows: image row 0 is at the top (device y 10..30)
    man.append('op16_img inks 20,20=M:200,K:100,Gold:255,C:0 80,20=M:0,K:100,Gold:255 '
               '20,80=M:200,K:0,C:0,Gold:0 80,80=M:0,K:0,C:0,Gold:0 5,95=C:102,Gold:0')

    # 5. a DeviceN [Cyan Spot] image (4 bits a sample) without overprint
    w, h = 2, 2
    vals = [(15, 0), (8, 15), (0, 8), (15, 15)]
    bits = bytes([(vals[0][0] << 4) | vals[0][1], (vals[1][0] << 4) | vals[1][1],
                  (vals[2][0] << 4) | vals[2][1], (vals[3][0] << 4) | vals[3][1]])
    fn = stream(b'/FunctionType 4 /Domain [0 1 0 1] /Range [0 1 0 1 0 1 0 1]', b'{ 0 exch 0.8 mul 0 }')
    devn = b'[/DeviceN [/Cyan /Teal] /DeviceCMYK 6 0 R]'
    img = stream(b'/Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace ' + devn + b' /BitsPerComponent 4', bits)
    page(os.path.join(out, 'op16_devn.pdf'),
         b'0 0 0 0.5 k 0 0 100 100 re f q 80 0 0 80 10 10 cm /Im Do Q',
         b'/XObject << /Im 5 0 R >>', [img, fn])
    man.append('op16_devn inks 30,30=C:255,Teal:0,K:0 70,30=C:136,Teal:255,K:0 30,70=C:0,Teal:136 '
               '70,70=C:255,Teal:255 5,5=K:128,C:0')

    # 6. an isolated group: inside it an overprinting paint has no backdrop
    #    colourants; composited at full opacity it replaces the cyan
    grp3 = stream(b'/Type /XObject /Subtype /Form /BBox [0 0 100 100] /Group << /S /Transparency /I true >>',
                  b'0 0 0.6 0 k 20 20 40 40 re f /GS1 gs 0 1 0 0 k 30 30 50 50 re f')
    page(os.path.join(out, 'op16_iso.pdf'),
         b'0.5 0 0 0 k 10 10 80 80 re f /Fm Do',
         b'/ExtGState << ' + gs_op + b' >> /XObject << /Fm 5 0 R >>', [grp3])
    man.append('op16_iso inks 25,75=C:0,M:0,Y:153 50,50=C:0,M:255,Y:153 70,40=C:0,M:255,Y:0 15,15=C:128,M:0')

    # vertical text with an embedded TrueType font and Identity-V: needs
    # fontTools and the IPA Gothic font (skipped without them)
    if vert_fixture(out):
        man.append('vt_ipag vert')

    # JBIG2: refinement in Huffman-coded regions and dictionaries
    jd = os.path.join(out, 'jbig2'); os.makedirs(jd, exist_ok=True)
    J16.make(jd)
    for n in open(os.path.join(jd, 'manifest.txt')).read().split():
        man.append('%s jbig2' % n)

    open(os.path.join(out, 'manifest.txt'), 'w').write('\n'.join(man) + '\n')

if __name__ == '__main__':
    make(sys.argv[1])
