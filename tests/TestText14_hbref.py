# TestText14: HarfBuzz references for marks in right-to-left and complex
# scripts, GSUB 'ccmp' and marks outside the BMP (run with python3 -I).
# usage: TestText14_hbref.py <font> <size> <outdir> <string> ...
# a string is code points in hex, '.'-separated; a leading 'nk:' shapes it
# without kerning (HarfBuzz's 'kern' feature off).
# writes per string <outdir>/ref<k>.txt: the string shaped and drawn by
# HarfBuzz and FreeType (Pillow's raqm layout) at 4x, reduced to 1x by
# area, origin (16, 48) on the baseline; and, when uharfbuzz is installed,
# <outdir>/pos<k>.txt: the units per em, then HarfBuzz's glyphs in visual
# order: glyph id, x advance, x offset, y offset (font units).
# The fonts and these tools are references only.
import sys
from PIL import Image, ImageDraw, ImageFont, features
if not features.check('raqm'):
    sys.exit(3)
try:
    import uharfbuzz as hb
except Exception:
    hb = None
font, size, out = sys.argv[1], float(sys.argv[2]), sys.argv[3]
S = 4
args = sys.argv[4:]
if hb is not None:
    blob = hb.Blob.from_file_path(font)
    face = hb.Face(blob)
    hfont = hb.Font(face)
for n, a in enumerate(args):
    nk = a.startswith('nk:')
    if nk:
        a = a[3:]
    s = ''.join(chr(int(c, 16)) for c in a.split('.'))
    feats = ['-kern'] if nk else None
    raqm = ImageFont.truetype(font, size=size * S, layout_engine=ImageFont.Layout.RAQM)
    W, H = 480, 96
    im = Image.new('L', (W * S, H * S), 0)
    ImageDraw.Draw(im).text((16 * S, 48 * S), s, font=raqm, fill=255, anchor='ls', features=feats)
    im = im.resize((W, H), Image.Resampling.BOX)
    with open(out + '/ref%d.txt' % n, 'w') as f:
        f.write('%d %d\n%s\n' % (W, H, im.tobytes().hex()))
    if hb is not None:
        b = hb.Buffer()
        b.add_str(s)
        b.guess_segment_properties()
        hb.shape(hfont, b, {'kern': False} if nk else {})
        with open(out + '/pos%d.txt' % n, 'w') as f:
            f.write('%d\n' % face.upem)
            for i, p in zip(b.glyph_infos, b.glyph_positions):
                f.write('%d %d %d %d\n' % (i.codepoint, p.x_advance, p.x_offset, p.y_offset))
