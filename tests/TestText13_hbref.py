# TestText13: HarfBuzz references for combining marks (run with python3 -I).
# usage: TestText13_hbref.py <font> <size> <outdir> <string as hex code points, '.'-separated> ...
# writes <outdir>/atlas.txt: every code point's glyph (and the composed
# forms') drawn alone at 4x
# (Pillow's basic layout: no shaping, no mark positioning), and per string
# <outdir>/ref<k>.txt: the string shaped by HarfBuzz (Pillow's raqm layout)
# at 4x, reduced to 1x by area, origin (16, 48) on the baseline; and
# <outdir>/clu<k> entries in the atlas for each base + marks cluster drawn
# without positioning (the platform-cluster drawing of before).
import sys, unicodedata
from PIL import Image, ImageDraw, ImageFont, features
if not features.check('raqm'):
    sys.exit(3)
font, size, out = sys.argv[1], float(sys.argv[2]), sys.argv[3]
strings = [''.join(chr(int(c, 16)) for c in a.split('.')) for a in sys.argv[4:]]
S = 4
basic = ImageFont.truetype(font, size=size * S, layout_engine=ImageFont.Layout.BASIC)
raqm = ImageFont.truetype(font, size=size * S, layout_engine=ImageFont.Layout.RAQM)

def glyph(text):
    pad = int(size * S * 2)
    w = int(size * S * (2 + 1.6 * len(text))) + 2 * pad
    h = int(size * S * 3) + 2 * pad
    im = Image.new('L', (w, h), 0)
    ox, oy = pad + int(size * S), pad + int(size * S * 1.5)
    ImageDraw.Draw(im).text((ox, oy), text, font=basic, fill=255, anchor='ls')
    bb = im.getbbox() or (ox, oy, ox + 1, oy + 1)
    c = im.crop(bb)
    return c, bb[0] - ox, bb[1] - oy

def isMark(ch):
    return unicodedata.combining(ch) > 0

with open(out + '/atlas.txt', 'w') as f:
    keys = set()
    for s in strings:
        for ch in s + unicodedata.normalize('NFC', s):
            keys.add(ch)
        i = 0
        while i < len(s):
            j = i + 1
            while j < len(s) and isMark(s[j]):
                j += 1
            if j - i > 1:
                keys.add(s[i:j])
            i = j
    for k in sorted(keys):
        c, dx, dy = glyph(k)
        f.write('%s %d %d %d %d\n' % ('.'.join('%X' % ord(x) for x in k), c.width, c.height, dx, dy))
        f.write(c.tobytes().hex() + '\n')
for n, s in enumerate(strings):
    W, H = 400, 96
    im = Image.new('L', (W * S, H * S), 0)
    ImageDraw.Draw(im).text((16 * S, 48 * S), s, font=raqm, fill=255, anchor='ls')
    im = im.resize((W, H), Image.Resampling.BOX)
    with open(out + '/ref%d.txt' % n, 'w') as f:
        f.write('%d %d\n%s\n' % (W, H, im.tobytes().hex()))
