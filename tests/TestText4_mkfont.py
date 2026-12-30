"""Builds a small synthetic OpenType font whose 'kern' feature uses
single adjustment, pair adjustment with both value records, class pairs,
contextual (type 7, formats 1-3) and chained contextual (type 8)
positioning, lookup flags with GDEF marks and a mark filtering set, and a
Turkish language system; writes FILE."""
import sys
from fontTools.fontBuilder import FontBuilder
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.feaLib.builder import addOpenTypeFeaturesFromString
from fontTools.ttLib.tables import otTables as ot

names = ['.notdef','space','A','V','W','T','o','a','c','e','x','y','z','period','comma','acutecomb','gravecomb','B']
cmap = {0x20:'space',0x41:'A',0x56:'V',0x57:'W',0x54:'T',0x6f:'o',0x61:'a',0x63:'c',0x65:'e',0x78:'x',0x79:'y',0x7a:'z',0x2e:'period',0x2c:'comma',0x301:'acutecomb',0x300:'gravecomb',0x42:'B'}
fb = FontBuilder(1000, isTTF=True)
fb.setupGlyphOrder(names)
fb.setupCharacterMap(cmap)
glyphs = {}
for n in names:
    p = TTGlyphPen(None)
    if n not in ('space','acutecomb','gravecomb'):
        p.moveTo((50,0)); p.lineTo((50,700)); p.lineTo((450,700)); p.lineTo((450,0)); p.closePath()
    glyphs[n] = p.glyph()
fb.setupGlyf(glyphs)
fb.setupHorizontalMetrics({n:(0 if 'comb' in n else 500, 50) for n in names})
fb.setupHorizontalHeader(ascent=800, descent=-200)
fb.setupNameTable({'familyName':'FxKernTest','styleName':'Regular'})
fb.setupOS2(); fb.setupPost(); fb.setupHead(unitsPerEm=1000)
fea = """
languagesystem DFLT dflt;
languagesystem latn dflt;
languagesystem latn TRK;
@ROUND = [o c e];
@DIAG = [V W];
@MARKS = [acutecomb gravecomb];
markClass acutecomb <anchor 0 0> @TOP;
markClass gravecomb <anchor 0 0> @TOP;
table GDEF { GlyphClassDef [A V W T o a c e x y z period comma B], , @MARKS, ; } GDEF;
lookup PAIR2 { pos T <5 10 -60 0> o <0 -20 15 0>; } PAIR2;
lookup SINGLE1 { pos period <0 30 20 0>; } SINGLE1;
lookup PAIRZ { pos z [x y] -33; } PAIRZ;
feature kern {
  script latn;
  language dflt;
  lookup K1 { lookupflag IgnoreMarks; pos A [V W] -50; pos A T -25; pos @DIAG @ROUND -40; pos B <0 0 -12 0> @ROUND <3 0 7 0>; } K1;
  lookup K2 { pos T o' 30 a; pos x period' lookup SINGLE1; pos y T' lookup PAIR2 o'; } K2;
  lookup K3 { pos period comma -15; pos o <0 0 -9 0> period <4 4 0 0>; } K3;
  lookup K5 { lookupflag UseMarkFilteringSet [acutecomb]; pos e e -21; } K5;
  language TRK;
  lookup K4 { pos A V 100; } K4;
} kern;
"""
addOpenTypeFeaturesFromString(fb.font, fea)
gpos = fb.font['GPOS'].table
order = fb.font.getGlyphOrder()
# extra contextual lookups of type 7, formats 1, 2 and 3, referencing PAIRZ and SINGLE1
def lkidx(name_first_glyph):
    pass
L = gpos.LookupList.Lookup
def find(pred):
    for i,l in enumerate(L):
        if pred(l): return i
pairz = find(lambda l: l.LookupType==2 and 'z' in l.SubTable[0].Coverage.glyphs and len(l.SubTable[0].Coverage.glyphs)==1)
single = find(lambda l: l.LookupType==1)
def rec(seq, li):
    r = ot.PosLookupRecord(); r.SequenceIndex=seq; r.LookupListIndex=li; return r
def cov(gs):
    c = ot.Coverage(); c.glyphs = sorted(gs, key=order.index); return c
# format 1: c z x -> PAIRZ at 1
s1 = ot.ContextPos(); s1.Format=1; s1.Coverage=cov(['c'])
rs = ot.PosRuleSet(); r = ot.PosRule(); r.Input=['z','x']; r.GlyphCount=3; r.PosLookupRecord=[rec(1,pairz)]; r.PosCount=1
rs.PosRule=[r]; rs.PosRuleCount=1; s1.PosRuleSet=[rs]; s1.PosRuleSetCount=1
# format 2: [a e] (class 1) then [period comma] (class 2) -> SINGLE1 at 1 (period only covered)
s2 = ot.ContextPos(); s2.Format=2; s2.Coverage=cov(['a','e'])
cd = ot.ClassDef(); cd.classDefs={'a':1,'e':1,'period':2,'comma':2}; s2.ClassDef=cd
s2.PosClassSet=[None, None]; s2.PosClassSetCount=2
cs = ot.PosClassSet(); cr = ot.PosClassRule(); cr.Class=[2]; cr.GlyphCount=2; cr.PosLookupRecord=[rec(1,single)]; cr.PosCount=1
cs.PosClassRule=[cr]; cs.PosClassRuleCount=1; s2.PosClassSet[1]=cs
# format 3: [W] [z] [y] -> PAIRZ at 1
s3 = ot.ContextPos(); s3.Format=3; s3.Coverage=[cov(['W']),cov(['z']),cov(['y'])]; s3.GlyphCount=3
s3.PosLookupRecord=[rec(1,pairz)]; s3.PosCount=1
# chained, format 2: backtrack class [A]=1, input [x]=1 lookahead [period]=1 -> PAIRZ? use SINGLE1 on... input x then z: apply PAIRZ at 1
c2 = ot.ChainContextPos(); c2.Format=2; c2.Coverage=cov(['x'])
bd=ot.ClassDef(); bd.classDefs={'A':1}; idf=ot.ClassDef(); idf.classDefs={'x':1,'z':2}; ld=ot.ClassDef(); ld.classDefs={'y':1}
c2.BacktrackClassDef=bd; c2.InputClassDef=idf; c2.LookAheadClassDef=ld
cr2=ot.ChainPosClassRule(); cr2.Backtrack=[1]; cr2.BacktrackGlyphCount=1; cr2.Input=[2]; cr2.InputGlyphCount=2; cr2.LookAhead=[1]; cr2.LookAheadGlyphCount=1
cr2.PosLookupRecord=[rec(1,pairz)]; cr2.PosCount=1
ccs=ot.ChainPosClassSet(); ccs.ChainPosClassRule=[cr2]; ccs.ChainPosClassRuleCount=1
c2.ChainPosClassSet=[None, ccs, None]; c2.ChainPosClassSetCount=3
# chained, format 3: backtrack [T], input [a] [period], lookahead [comma] -> SINGLE1 at 1
c3 = ot.ChainContextPos(); c3.Format=3; c3.BacktrackCoverage=[cov(['T'])]; c3.BacktrackGlyphCount=1
c3.InputCoverage=[cov(['a']),cov(['period'])]; c3.InputGlyphCount=2; c3.LookAheadCoverage=[cov(['comma'])]; c3.LookAheadGlyphCount=1
c3.PosLookupRecord=[rec(1,single)]; c3.PosCount=1
lk8 = ot.Lookup(); lk8.LookupType=8; lk8.LookupFlag=0; lk8.SubTable=[c2,c3]; lk8.SubTableCount=2
L.append(lk8)
lk = ot.Lookup(); lk.LookupType=7; lk.LookupFlag=0; lk.SubTable=[s1,s2,s3]; lk.SubTableCount=3
L.append(lk); gpos.LookupList.LookupCount=len(L)
for fr in gpos.FeatureList.FeatureRecord:
    if fr.FeatureTag=='kern':
        fr.Feature.LookupListIndex += [len(L)-2, len(L)-1]; fr.Feature.LookupCount=len(fr.Feature.LookupListIndex)
fb.font.save(sys.argv[1])
types = sorted(set((l.LookupType, l.SubTable[0].Format) for l in fb.font['GPOS'].table.LookupList.Lookup))
print('lookups', sorted(set((l.LookupType, st.Format) for l in fb.font['GPOS'].table.LookupList.Lookup for st in l.SubTable)))
