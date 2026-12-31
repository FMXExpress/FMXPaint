# TestText16: HarfBuzz references for the text16 shaping (the other Indic
# scripts, the Universal Shaping Engine scripts, Mongolian, language
# systems); run with python3 -I. The fonts and these tools are references
# only.
# usage:
#   TestText16_hbref.py draw <font> <size> <width> <outdir> <string> ...
#     a string is code points in hex, '.'-separated, after optional
#     prefixes 'dl:' ('dlig' on) and a language 'xx:' (BCP 47, 'sr:').
#     Writes per string <outdir>/ref<k>.txt: the string shaped and drawn by
#     HarfBuzz and FreeType (Pillow's raqm layout) at 4x, reduced to 1x by
#     area, origin (16, 48) on the baseline; and <outdir>/pos<k>.txt: the
#     units per em, then HarfBuzz's glyphs in visual order: glyph id,
#     x advance, x offset, y offset (font units).
#   TestText16_hbref.py words <font> <words file> <section> <out>
#     the words of a section of TestText16_words.txt shaped by HarfBuzz:
#     per word one line of glyphs in logical order, 'gid adv xoff yoff'
#     separated by '|'. A word's language: BCP 47, or an OpenType tag in
#     upper case.
import sys
import uharfbuzz as hb


def shape(hfont, s, lang, feats):
    b = hb.Buffer()
    b.add_str(s)
    b.guess_segment_properties()
    if lang:
        b.language = ('x-hbot' + lang) if lang.isupper() else lang
    hb.shape(hfont, b, feats)
    return b


def words(font, wf, section, out):
    hfont = hb.Font(hb.Face(hb.Blob.from_file_path(font)))
    cur, lines = None, []
    for line in open(wf, encoding='utf-8'):
        p = line.split()
        if not p:
            continue
        if p[0] == '#':
            cur = p[1] if len(p) > 3 and p[2].isdigit() else None
            continue
        if cur != section:
            continue
        lang, hx = p[0], p[1]
        feats = {}
        if hx.startswith('dl:'):
            hx = hx[3:]
            feats['dlig'] = True
        s = ''.join(chr(int(c, 16)) for c in hx.split('.'))
        b = shape(hfont, s, None if lang == '-' else lang, feats)
        g = [(i.codepoint, p.x_advance, p.x_offset, p.y_offset) for i, p in zip(b.glyph_infos, b.glyph_positions)]
        if b.direction == 'rtl':
            g = g[::-1]
        lines.append('|'.join('%d %d %d %d' % t for t in g))
    with open(out, 'w') as f:
        f.write('\n'.join(lines) + '\n')


def draw(font, size, width, out, strs):
    from PIL import Image, ImageDraw, ImageFont, features
    if not features.check('raqm'):
        sys.exit(3)
    S = 4
    face = hb.Face(hb.Blob.from_file_path(font))
    hfont = hb.Font(face)
    for n, a in enumerate(strs):
        hbf, pf, lang = {}, [], None
        while len(a) > 3 and a[2] == ':':
            p, a = a[:2], a[3:]
            if p == 'dl':
                hbf['dlig'] = True
                pf += ['+dlig']
            else:
                lang = p
        s = ''.join(chr(int(c, 16)) for c in a.split('.'))
        raqm = ImageFont.truetype(font, size=size * S, layout_engine=ImageFont.Layout.RAQM)
        W, H = width, 96
        im = Image.new('L', (W * S, H * S), 0)
        ImageDraw.Draw(im).text((16 * S, 48 * S), s, font=raqm, fill=255, anchor='ls', features=pf or None,
                                language=lang)
        im = im.resize((W, H), Image.Resampling.BOX)
        with open(out + '/ref%d.txt' % n, 'w') as f:
            f.write('%d %d\n%s\n' % (W, H, im.tobytes().hex()))
        b = shape(hfont, s, lang, hbf)
        with open(out + '/pos%d.txt' % n, 'w') as f:
            f.write('%d\n' % face.upem)
            for i, p in zip(b.glyph_infos, b.glyph_positions):
                f.write('%d %d %d %d\n' % (i.codepoint, p.x_advance, p.x_offset, p.y_offset))


if sys.argv[1] == 'words':
    words(sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5])
else:
    draw(sys.argv[2], float(sys.argv[3]), int(sys.argv[4]), sys.argv[5], sys.argv[6:])
