"""text12: builds a small synthetic OpenType font for TestText12 whose
GPOS uses cursive attachment (right to left and left to right lookups,
anchors of formats 1, 2 and 3, IgnoreMarks), mark to base, mark to
ligature (a lam-alef ligature glyph with two components) and mark to mark
(a mark filtering set) on Arabic and Latin letters, with GDEF classes,
marks with an advance in hmtx (zeroed by the shaper) and a glyph with no
GDEF class; writes FILE."""
import sys
from fontTools.fontBuilder import FontBuilder
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.feaLib.builder import addOpenTypeFeaturesFromString

names = ['.notdef', 'space', 'a', 'b', 'c', 'd', 'n', 'acutecomb', 'gravecomb', 'dotbelowcomb', 'tildecomb',
         'beh', 'teh', 'meem', 'lam', 'lamalef', 'fatha', 'kasra', 'shadda', 'sukun', 'x']
cmap = {0x20: 'space', 0x61: 'a', 0x62: 'b', 0x63: 'c', 0x64: 'd', 0x6E: 'n', 0x301: 'acutecomb', 0x300: 'gravecomb',
        0x323: 'dotbelowcomb', 0x303: 'tildecomb', 0x628: 'beh', 0x62A: 'teh', 0x645: 'meem', 0x644: 'lam',
        0xFEFB: 'lamalef', 0x64E: 'fatha', 0x650: 'kasra', 0x651: 'shadda', 0x652: 'sukun', 0x78: 'x'}
adv = {'.notdef': 500, 'space': 250, 'a': 520, 'b': 560, 'c': 480, 'd': 600, 'n': 540, 'acutecomb': 0, 'gravecomb': 0,
       'dotbelowcomb': 120, 'tildecomb': 0, 'beh': 610, 'teh': 590, 'meem': 470, 'lam': 330, 'lamalef': 700,
       'fatha': 90, 'kasra': 0, 'shadda': 0, 'sukun': 0, 'x': 500}
fb = FontBuilder(1000, isTTF=True)
fb.setupGlyphOrder(names)
fb.setupCharacterMap(cmap)
glyphs = {}
for n in names:
    p = TTGlyphPen(None)
    if n != 'space':
        p.moveTo((50, 0)); p.lineTo((50, 600)); p.lineTo((300, 600)); p.lineTo((300, 0)); p.closePath()
    glyphs[n] = p.glyph()
fb.setupGlyf(glyphs)
fb.setupHorizontalMetrics({n: (adv[n], 50) for n in names})
fb.setupHorizontalHeader(ascent=800, descent=-200)
fb.setupNameTable({'familyName': 'FxMarkTest', 'styleName': 'Regular'})
fb.setupOS2(); fb.setupPost(); fb.setupHead(unitsPerEm=1000)
fea = """
languagesystem DFLT dflt;
languagesystem latn dflt;
languagesystem arab dflt;
markClass acutecomb <anchor 150 600> @TOP;
markClass gravecomb <anchor 130 610> @TOP;
markClass tildecomb <anchor 140 590> @TOP;
markClass dotbelowcomb <anchor 160 -20> @BOT;
markClass fatha <anchor 100 500> @ATOP;
markClass shadda <anchor 110 520> @ATOP;
markClass sukun <anchor 105 515> @ATOP;
markClass kasra <anchor 90 -40> @ABOT;
table GDEF { GlyphClassDef [a b c d n beh teh meem lam space], [lamalef],
  [acutecomb gravecomb dotbelowcomb tildecomb fatha kasra shadda sukun], ; } GDEF;
feature curs {
  lookup CURSR { lookupflag RightToLeft IgnoreMarks;
    pos cursive beh <anchor 40 120> <anchor 580 60>;
    pos cursive teh <anchor 30 -20 contourpoint 2> <anchor 560 -30>;
    pos cursive meem <anchor 20 0 <device 12 -1> <device NULL>> <anchor 450 200 <device NULL> <device 12 1>>;
    pos cursive lam <anchor 10 80> <anchor NULL>;
  } CURSR;
  lookup CURSL { lookupflag IgnoreMarks;
    pos cursive c <anchor 30 40> <anchor 450 -60>;
    pos cursive d <anchor 20 -10> <anchor 570 90>;
    pos cursive n <anchor NULL> <anchor 500 30>;
  } CURSL;
} curs;
feature mark {
  lookup MB {
    pos base [a b c d n x] <anchor 260 650> mark @TOP <anchor 250 -10> mark @BOT;
    pos base [beh teh meem lam] <anchor 300 560> mark @ATOP <anchor 280 -60> mark @ABOT;
  } MB;
  lookup ML {
    pos ligature lamalef <anchor 520 640> mark @ATOP <anchor 500 -70> mark @ABOT
      ligComponent <anchor 180 700> mark @ATOP <anchor 170 -80> mark @ABOT;
  } ML;
} mark;
feature mkmk {
  lookup MM {
    pos mark [acutecomb gravecomb tildecomb] <anchor 150 800> mark @TOP;
    pos mark shadda <anchor 110 760> mark @ATOP;
  } MM;
  lookup MMF { lookupflag UseMarkFilteringSet [fatha sukun];
    pos mark fatha <anchor 95 700> mark @ATOP;
  } MMF;
} mkmk;
"""
addOpenTypeFeaturesFromString(fb.font, fea)
fb.font.save(sys.argv[1])
types = sorted(set((l.LookupType, st.Format) for l in fb.font['GPOS'].table.LookupList.Lookup for st in l.SubTable))
print('lookups', types)
