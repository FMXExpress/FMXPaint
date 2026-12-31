# TestText15: HarfBuzz references for text shaped by the font's tables
# (Arabic joining, Indic, Thai, Lao, Khmer, Myanmar, ligatures, CFF
# outlines); run with python3 -I.
# usage: TestText15_hbref.py <font> <size> <width> <outdir> <string> ...
# a string is code points in hex, '.'-separated, after optional prefixes
# 'nl:' (no 'liga' / 'clig'), 'dl:' ('dlig' on), 'nk:' (no 'kern').
# writes per string <outdir>/ref<k>.txt: the string shaped and drawn by
# HarfBuzz and FreeType (Pillow's raqm layout) at 4x, reduced to 1x by
# area, origin (16, 48) on the baseline; and <outdir>/pos<k>.txt: the units
# per em, then HarfBuzz's glyphs in visual order: glyph id, x advance,
# x offset, y offset (font units). The fonts and these tools are
# references only.
import sys
from PIL import Image, ImageDraw, ImageFont, features
if not features.check('raqm'):
    sys.exit(3)
import uharfbuzz as hb
font, size, width, out = sys.argv[1], float(sys.argv[2]), int(sys.argv[3]), sys.argv[4]
S = 4
blob = hb.Blob.from_file_path(font)
face = hb.Face(blob)
hfont = hb.Font(face)
for n, a in enumerate(sys.argv[5:]):
    hbf, pf = {}, []
    while a[:3] in ('nl:', 'dl:', 'nk:'):
        p, a = a[:3], a[3:]
        if p == 'nl:':
            hbf['liga'] = False
            hbf['clig'] = False
            pf += ['-liga', '-clig']
        elif p == 'dl:':
            hbf['dlig'] = True
            pf += ['+dlig']
        else:
            hbf['kern'] = False
            pf += ['-kern']
    s = ''.join(chr(int(c, 16)) for c in a.split('.'))
    raqm = ImageFont.truetype(font, size=size * S, layout_engine=ImageFont.Layout.RAQM)
    W, H = width, 96
    im = Image.new('L', (W * S, H * S), 0)
    ImageDraw.Draw(im).text((16 * S, 48 * S), s, font=raqm, fill=255, anchor='ls', features=pf or None)
    im = im.resize((W, H), Image.Resampling.BOX)
    with open(out + '/ref%d.txt' % n, 'w') as f:
        f.write('%d %d\n%s\n' % (W, H, im.tobytes().hex()))
    b = hb.Buffer()
    b.add_str(s)
    b.guess_segment_properties()
    hb.shape(hfont, b, hbf)
    with open(out + '/pos%d.txt' % n, 'w') as f:
        f.write('%d\n' % face.upem)
        for i, p in zip(b.glyph_infos, b.glyph_positions):
            f.write('%d %d %d %d\n' % (i.codepoint, p.x_advance, p.x_offset, p.y_offset))
