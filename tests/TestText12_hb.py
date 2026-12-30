"""text12: writes TestText12_hb.inc for TestText12.dpr: HarfBuzz's
positioning (uharfbuzz) with all of its horizontal GPOS features on
(kern, mark, mkmk, curs, dist, abvm, blwm) against all of them off, the
substitution features off in both, of strings with combining marks
(Latin, Greek, Hebrew points, Devanagari, Thai, Arabic harakat on the
presentation forms and on the lam-alef ligature U+FEFB) in installed
fonts and of Arabic and Latin strings in the synthetic font of
TestText12_mkfont.py (cursive attachment both ways, mark to base, to
ligature and to mark); as the change of each glyph's drawn position (x
and y, font units) in logical order and of the run's total advance.

  python3 -I TestText12_hb.py SYNTHETIC_FONT > TestText12_hb.inc

Only strings HarfBuzz maps to the characters' own glyphs in their own
order (one glyph per character, no reordering or composition) are kept.
Run by hand when the fonts change; TestText12 skips fonts not installed.
"""
import sys, random
import uharfbuzz as hb

GPOS = ['kern', 'mark', 'mkmk', 'curs', 'dist', 'abvm', 'blwm']
GSUB = ['liga', 'clig', 'calt', 'ccmp', 'locl', 'rlig', 'init', 'medi', 'fina', 'isol', 'rclt', 'dlig', 'med2',
        'fin2', 'fin3', 'mset', 'nukt', 'akhn', 'rphf', 'rkrf', 'pref', 'blwf', 'abvf', 'half', 'pstf', 'vatu',
        'cjct', 'pres', 'abvs', 'blws', 'psts', 'haln', 'stch']
FONTS = [
    '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf',
    '/usr/share/fonts/truetype/freefont/FreeSerif.ttf',
    '/usr/share/fonts/truetype/freefont/FreeSans.ttf',
    '/usr/share/fonts/opentype/inter/Inter-Regular.otf',
    '/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf',
    '/usr/share/fonts/opentype/tlwg/Loma.otf',
]


def shape(font, txt, on):
    b = hb.Buffer()
    b.add_str(txt)
    b.guess_segment_properties()
    f = {t: False for t in GSUB}
    for t in GPOS:
        f[t] = on
    hb.shape(font, b, f)
    pen = 0
    out = []
    for i, p in zip(b.glyph_infos, b.glyph_positions):
        out.append((i.codepoint, pen + p.x_offset, p.y_offset))
        pen += p.x_advance
    if b.direction == 'rtl':
        out = out[::-1]
    return out, pen, b.direction == 'rtl'


def cases(path, strs, limit):
    font = hb.Font(hb.Face(hb.Blob.from_file_path(path)))
    res = []
    seen = set()
    for s in strs:
        if s in seen:
            continue
        seen.add(s)
        nominal = [font.get_nominal_glyph(ord(c)) for c in s]
        if None in nominal or 0 in nominal:
            continue
        on, pon, rtl = shape(font, s, True)
        off, poff, _ = shape(font, s, False)
        if [g[0] for g in on] != nominal or [g[0] for g in off] != nominal:
            continue
        d = [(a[1] - b[1], a[2] - b[2]) for a, b in zip(on, off)]
        if all(x == (0, 0) for x in d) and pon == poff:
            continue
        res.append((s, rtl, d, pon - poff))
        if len(res) >= limit:
            break
    return res


def rnd(bases, marks, n, pm=0.5, lo=1, hi=4):
    out = []
    for _ in range(n):
        s = ''
        for _ in range(random.randint(lo, hi)):
            s += random.choice(bases)
            while random.random() < pm:
                s += random.choice(marks)
        out.append(s)
    return out


def main():
    random.seed(12)
    lat = 'aeiouAEOnyqgxbdhlI'
    latm = '\u0300\u0301\u0302\u0303\u0304\u0306\u0307\u0308\u030a\u030c\u0323\u0327\u0328\u0331'
    gr = '\u03b1\u03b5\u03b7\u03b9\u03bf\u03c5\u03c9\u0391\u0395'
    grm = '\u0301\u0308\u0313\u0314\u0342\u0345'
    he = '\u05d0\u05d1\u05d2\u05d3\u05d4\u05d5\u05d9\u05db\u05dc\u05de\u05e0\u05e9\u05ea'
    hem = '\u05b0\u05b1\u05b2\u05b4\u05b5\u05b6\u05b7\u05b8\u05b9\u05bb\u05bc\u05c1\u05c2'
    dv = '\u0915\u0916\u0917\u0924\u0926\u0928\u092a\u092c\u092e\u0930\u0932\u0935\u0938\u0939'
    dvm = '\u0941\u0942\u0943\u0947\u0948\u0902\u0901\u093c'
    th = '\u0e01\u0e02\u0e04\u0e07\u0e08\u0e14\u0e15\u0e19\u0e1a\u0e1b\u0e21\u0e22\u0e2d'
    thm = '\u0e31\u0e34\u0e35\u0e36\u0e37\u0e38\u0e39\u0e47\u0e48\u0e49\u0e4a\u0e4b\u0e4c'
    # Arabic presentation forms (beh, teh, noon, seen, meem: isolated, final,
    # initial, medial), lam-alef ligatures, harakat
    ar = [chr(c) for c in list(range(0xFE8F, 0xFE99)) + list(range(0xFEB1, 0xFEB5)) + list(range(0xFEE1, 0xFEE9)) +
          [0xFEFB, 0xFEFC, 0xFEF5, 0xFEF7]]
    arm = '\u064b\u064c\u064d\u064e\u064f\u0650\u0651\u0652\u0670'
    allc = []
    for fi, f in enumerate(FONTS):
        strs = ['a\u0301', 'e\u0323\u0302', 'A\u030a\u0301', 'q\u0303\u0304', '\u05e9\u05c1\u05b8',
                '\ufefb\u064e', '\ufefb\u0650', '\ufefc\u0651\u064e', '\u0915\u0941\u0902', '\u0e01\u0e34\u0e48']
        allc += [(fi, x) for x in cases(f, strs, 10)]
        for grp in (rnd(lat, latm, 300), rnd(gr, grm, 120), rnd(he, hem, 200), rnd(ar, arm, 300, hi=3),
                    rnd(dv, dvm, 200, pm=0.6), rnd(th, thm, 150, pm=0.6)):
            allc += [(fi, x) for x in cases(f, grp, 16)]
    sa = ['\u0628\u062a\u0645', '\u0628\u064e\u062a\u0650\u0645', '\u0644\u0628', '\ufefb\u064e', '\ufefb\u0650\u0652',
          '\u0628\u0651\u064e', '\u0628\u064e\u0652', 'cd', 'dcn', 'ncd', 'c\u0301d', 'a\u0301\u0300', 'a\u0323\u0301',
          'x\u0303\u0301', 'b\u0323', 'cdcd', 'nc\u0323d']
    sa += rnd('\u0628\u062a\u0645\u0644\ufefb', '\u064e\u0650\u0651\u0652', 120, pm=0.4, hi=5)
    sa += rnd('abcdnx', '\u0300\u0301\u0303\u0323', 120, pm=0.4, hi=5)
    for x in cases(sys.argv[1], sa, 120):
        allc.append((-1, x))
    w = sys.stdout.write
    w('(* text12: HarfBuzz %s (uharfbuzz %s) positioning with its GPOS features on\n'
      '   against off, generated by TestText12_hb.py: font (index into Hb12Fonts,\n'
      '   -1 = the synthetic font), right to left, the characters (hex), then per\n'
      '   glyph in logical order the change of its drawn x and y and last the\n'
      '   change of the total advance, font units. *)\n' % (hb.version_string(), hb.__version__))
    w('const\n  Hb12Fonts: array[0..%d] of string = (\n' % (len(FONTS) - 1))
    w(',\n'.join("    '%s'" % f for f in FONTS) + ');\n')
    w('  Hb12Cases: array[0..%d] of string = (\n' % (len(allc) - 1))
    lines = []
    for fi, (s, rtl, d, tot) in allc:
        lines.append("    '%d|%d|%s|%s|%d'" % (fi, int(rtl), ' '.join('%X' % ord(c) for c in s),
                                            ' '.join('%d,%d' % p for p in d), tot))
    w(',\n'.join(lines) + ');\n')


main()
