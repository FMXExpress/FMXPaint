# TestText17: synthetic fonts for the GPOS mark attachment rules and
# their HarfBuzz references; run with python3 -I (fontTools, uharfbuzz).
# usage:
#   TestText17_ref.py fonts <outdir>
#     writes <outdir>/marks1.ttf and marks2.ttf: bases a b c d, marks
#     U+0301 (m1), U+0302 (m2), U+0303 (m3), U+0304 (m4), with
#       SP1    single adjustment: b up 120 (before the mark attachment)
#       MKMK1  mark to mark, UseMarkFilteringSet [m1 m2]: m2 on m1
#       MKMK2  mark to mark, MarkAttachmentType [m1 m4]: m4 on m1
#       CURS   cursive (marks1.ttf: before BASE1, marks2.ttf: after it)
#       BASE1  mark to base: m1 m3 on a b c d
#       SP2    single adjustment: c up 90 (after the mark attachment)
#     The mark to mark lookups come before the mark to base, so a mark
#     attaches to a mark that only moves later (the Tibetan case).
#   TestText17_ref.py shape <font> <out> <hex> ...
#     per string ('.'-separated code points) one line of glyphs in
#     logical order, 'gid adv xoff yoff' separated by '|'.
import sys


def build(path, curs_first):
    from fontTools.fontBuilder import FontBuilder
    from fontTools.pens.ttGlyphPen import TTGlyphPen
    from fontTools.feaLib.builder import addOpenTypeFeaturesFromString
    names = ['.notdef', 'space', 'a', 'b', 'c', 'd', 'm1', 'm2', 'm3', 'm4']
    fb = FontBuilder(1000, isTTF=True)
    fb.setupGlyphOrder(names)
    fb.setupCharacterMap({0x20: 'space', 0x61: 'a', 0x62: 'b', 0x63: 'c', 0x64: 'd',
                          0x301: 'm1', 0x302: 'm2', 0x303: 'm3', 0x304: 'm4'})
    glyphs = {}
    for n in names:
        p = TTGlyphPen(None)
        if n in ('a', 'b', 'c', 'd', '.notdef'):
            p.moveTo((50, 0)); p.lineTo((50, 500)); p.lineTo((450, 500)); p.lineTo((450, 0)); p.closePath()
        elif n.startswith('m'):
            p.moveTo((-60, 0)); p.lineTo((-60, 80)); p.lineTo((60, 80)); p.lineTo((60, 0)); p.closePath()
        glyphs[n] = p.glyph()
    fb.setupGlyf(glyphs)
    adv = {n: (0 if n.startswith('m') else 500) for n in names}
    fb.setupHorizontalMetrics({n: (adv[n], 0) for n in names})
    fb.setupHorizontalHeader(ascent=800, descent=-200)
    fb.setupNameTable({'familyName': 'FxMarks17', 'styleName': 'Regular'})
    fb.setupOS2()
    fb.setupPost()
    curs = """
lookup CURS {
  pos cursive d <anchor 0 0> <anchor 500 150>;
} CURS;
"""
    fea = """
languagesystem DFLT dflt;
languagesystem latn dflt;
@BASES = [a b c d];
@MARKS = [m1 m2 m3 m4];
table GDEF {
  GlyphClassDef @BASES, , @MARKS, ;
} GDEF;
markClass m1 <anchor 10 0> @TOP;
markClass m3 <anchor -20 0> @TOP;
markClass m2 <anchor 5 -10> @ONM1;
markClass m4 <anchor -15 -5> @ONM1B;
lookup SP1 {
  pos b <0 120 0 0>;
} SP1;
lookup MKMK1 {
  lookupflag UseMarkFilteringSet [m1 m2];
  pos mark m1 <anchor 40 300> mark @ONM1;
} MKMK1;
lookup MKMK2 {
  lookupflag MarkAttachmentType [m1 m4];
  pos mark m1 <anchor -30 250> mark @ONM1B;
} MKMK2;
""" + (curs if curs_first else "") + """
lookup BASE1 {
  pos base [a b c d] <anchor 250 520> mark @TOP;
} BASE1;
lookup SP2 {
  pos c <0 90 0 0>;
} SP2;
""" + ("" if curs_first else curs) + """
feature curs { lookup CURS; } curs;
feature kern { lookup SP1; lookup SP2; } kern;
feature mark { lookup BASE1; } mark;
feature mkmk { lookup MKMK1; lookup MKMK2; } mkmk;
"""
    addOpenTypeFeaturesFromString(fb.font, fea)
    fb.font.save(path)


def shape(font, out, strs):
    import uharfbuzz as hb
    hfont = hb.Font(hb.Face(hb.Blob.from_file_path(font)))
    lines = []
    for hx in strs:
        b = hb.Buffer()
        b.add_str(''.join(chr(int(c, 16)) for c in hx.split('.')))
        b.guess_segment_properties()
        hb.shape(hfont, b, {})
        lines.append('|'.join('%d %d %d %d' % (i.codepoint, p.x_advance, p.x_offset, p.y_offset)
                              for i, p in zip(b.glyph_infos, b.glyph_positions)))
    with open(out, 'w') as f:
        f.write('\n'.join(lines) + '\n')


if __name__ == '__main__':
    if sys.argv[1] == 'fonts':
        d = sys.argv[2].rstrip('/') + '/'
        build(d + 'marks1.ttf', True)
        build(d + 'marks2.ttf', False)
    elif sys.argv[1] == 'shape':
        shape(sys.argv[2], sys.argv[3], sys.argv[4:])
    else:
        sys.exit(2)
