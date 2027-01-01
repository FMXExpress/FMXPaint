#!/usr/bin/env python3
"""FMXPaint pdf18: the PDF fixtures of TestPdf18 for the overprint preview:
non-isolated transparency groups in colourant space (ISO 32000-2 11.4.8,
11.6.6): the elements blend with the group's backdrop, the backdrop is
taken out of the result (C = Cn + (Cn - C0) (a0 / agn - a0)) and the group
is composited with its own alpha and blend mode; nested groups, a knockout
group and a soft-masked group. Written with TestPdf15_fixtures' small PDF
writer and TestPdf17_fixtures' blend model.

usage: TestPdf18_fixtures.py <outdir>   writes *.pdf and manifest.txt
lines of manifest.txt as TestPdf17's:  <name> inks <x,y=channel:value,...>
(72 dpi, 1 pt = 1 device pixel, y down; the amounts 0..255 come from the
model below; Ghostscript's tiffsep device agrees, see the pdf18 report).
MIT licence, part of FMXPaint.
"""
import sys, os
sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from TestPdf15_fixtures import stream
from TestPdf17_fixtures import composite, exp_str, page, sep

NAMES = ['C', 'M', 'Y', 'K', 'Gold']

# ---- the group model at one pixel ----
# an element: ('fill', colourants, alpha, mode) or
#             ('group', elements, isolated, knockout, mode, opacity)

def run_group(c0, a0, elems, isolated, knockout):
    """the group's colour (backdrop taken out) and its own alpha"""
    n = len(c0)
    ci, ai = ([0.0] * n, 0.0) if isolated else (list(c0), a0)
    cn, an, ag = list(ci), ai, 0.0
    for e in elems:
        if e[0] == 'fill':
            cs, as_, mode = e[1], e[2], e[3]
        else:
            base_c, base_a = (ci, ai) if knockout else (cn, an)
            cs, gal = run_group(base_c, base_a, e[1], e[2], e[3])
            as_, mode = gal * e[5], e[4]
        if knockout:
            cn, an = composite(mode, ci, ai, cs, as_)
            ag = as_
        else:
            cn, an = composite(mode, cn, an, cs, as_)
            ag = ag + as_ - ag * as_
    if isolated:
        return cn, an
    if ag <= 0:
        return list(c0), 0.0
    return [min(1.0, max(0.0, cn[i] + (cn[i] - c0[i]) * (a0 / ag - a0))) for i in range(n)], ag

def on_page(bd, grp, mode, k):
    """grp = (elements, isolated, knockout) composited on the opaque page"""
    c, ag = run_group(bd, 1.0, grp[0], grp[1], grp[2])
    r, _ = composite(mode, bd, 1.0, c, ag * k)
    return r

# ---- PDF pieces ----

def cmyk(v): return list(v) + [0.0]          # a CMYK fill knocks the spot out
def gold(v): return [0.0, 0.0, 0.0, 0.0, v]

def fill_ops(e, gsname, rect):
    gsname = gsname.encode()
    x, y, w, h = rect
    if e[1][4] > 0 and not any(e[1][:4]):
        return b'/%s gs /Gd cs %g scn %g %g %g %g re f ' % (gsname, e[1][4], x, y, w, h)
    return b'/%s gs %g %g %g %g k %g %g %g %g re f ' % ((gsname,) + tuple(e[1][:4]) + (x, y, w, h))

def form(content, gsdict, isolated, knockout, extra_res=b''):
    g = b'/S /Transparency'
    if isolated: g += b' /I true'
    if knockout: g += b' /K true'
    return stream(b'/Type /XObject /Subtype /Form /BBox [0 0 100 100] /Group << %s >> '
                  b'/Resources << /ColorSpace << /Gd %s >> /ExtGState << %s >> %s >>'
                  % (g, sep('Gold', 0, 0.3, 0.9, 0.1), gsdict, extra_res), content)

BACK = [0.3, 0.2, 0.1, 0.25, 0.5]
BACK_OPS = (b'/N gs 0.3 0.2 0.1 0.25 k 0 0 100 100 re f /OPa gs /Gd cs 0.5 scn 0 0 100 100 re f /N gs ')
PAGE_GS = b'/N << /BM /Normal /OP false /op false >> /OPa << /op true /OP true >> '

def gsd(i, mode, a): return b'/E%d << /BM /%s /ca %g >> ' % (i, mode.encode(), a)

def make(out):
    man = []
    os.makedirs(out, exist_ok=True)
    pres = b'/ColorSpace << /Gd ' + sep('Gold', 0, 0.3, 0.9, 0.1) + b' >> '

    # 1. ng18_bm: four non-isolated groups (columns of 25 pt), each with two
    #    elements: A in the column's top 60 pt, B in its bottom 60 pt (they
    #    overlap in the middle 20 pt); the group composited with its blend
    #    mode at 70 %
    cols = [  # (A, B, group mode)
        (('fill', cmyk([0.6, 0.1, 0.0, 0.2]), 0.6, 'Normal'), ('fill', cmyk([0.1, 0.7, 0.5, 0.0]), 0.8, 'Multiply'), 'Multiply'),
        (('fill', cmyk([0.0, 0.6, 0.2, 0.1]), 0.7, 'Normal'), ('fill', cmyk([0.5, 0.0, 0.6, 0.3]), 0.9, 'Screen'), 'Screen'),
        (('fill', gold(0.9), 0.8, 'Darken'), ('fill', cmyk([0.2, 0.5, 0.1, 0.0]), 0.6, 'Normal'), 'Darken'),
        (('fill', cmyk([0.7, 0.2, 0.1, 0.0]), 0.75, 'Multiply'), ('fill', gold(0.3), 1.0, 'Normal'), 'Luminosity'),
    ]
    objs = []; body = BACK_OPS; res_x = b''; res_g = PAGE_GS; exp = []
    for i, (ea, eb, mode) in enumerate(cols):
        x = i * 25
        content = fill_ops(ea, 'E0', (x + 2, 40, 21, 60)) + fill_ops(eb, 'E1', (x + 2, 0, 21, 60))
        objs.append(form(content, gsd(0, ea[3], ea[2]) + gsd(1, eb[3], eb[2]), False, False))
        res_x += b'/F%d %d 0 R ' % (i, 5 + i)
        res_g += b'/G%d << /BM /%s /ca 0.7 >> ' % (i, mode.encode())
        body += b'/G%d gs /F%d Do /N gs ' % (i, i)
        for y, els in ((20, [ea]), (50, [ea, eb]), (80, [eb]), (None, [])):
            px = (x + 12, y if y is not None else 50)
            if y is None:
                exp.append(exp_str(x + 1, 50, NAMES, BACK)); continue
            exp.append(exp_str(px[0], px[1], NAMES, on_page(BACK, (els, False, False), mode, 0.7)))
    page(os.path.join(out, 'ng18_bm.pdf'), 100, 100, body,
         pres + b'/ExtGState << ' + res_g + b'>> /XObject << ' + res_x + b'>>', objs)
    man.append('ng18_bm inks ' + ' '.join(exp))

    # 2. ng18_nest: a non-isolated group (Screen, 80 %) holding a fill and a
    #    nested non-isolated group (Multiply, 60 %) whose fills Darken and
    #    Multiply; the nested group's box overlaps the outer fill
    fa = ('fill', cmyk([0.1, 0.6, 0.3, 0.0]), 0.7, 'Normal')
    fb = ('fill', cmyk([0.6, 0.2, 0.0, 0.3]), 0.9, 'Darken')
    fc = ('fill', gold(0.8), 0.5, 'Multiply')
    inner = form(fill_ops(fb, 'E0', (30, 0, 60, 60)) + fill_ops(fc, 'E1', (50, 20, 50, 60)),
                 gsd(0, fb[3], fb[2]) + gsd(1, fc[3], fc[2]), False, False)
    outer = form(fill_ops(fa, 'E0', (0, 40, 60, 60)) + b'/GI gs /In Do ',
                 gsd(0, fa[3], fa[2]) + b'/GI << /BM /Multiply /ca 0.6 >> ', False, False,
                 b'/XObject << /In 6 0 R >>')
    body = BACK_OPS + b'/GO gs /Out Do'
    page(os.path.join(out, 'ng18_nest.pdf'), 100, 100, body,
         pres + b'/ExtGState << ' + PAGE_GS + b'/GO << /BM /Screen /ca 0.8 >> >> /XObject << /Out 5 0 R >>',
         [outer, inner])
    exp = []
    for (x, y) in ((10, 20), (40, 30), (40, 50), (55, 50), (75, 50), (75, 30), (75, 90), (10, 90)):
        py = 100 - y
        ins = []
        if 30 <= x < 90 and 0 <= py < 60: ins.append(fb)
        if 50 <= x < 100 and 20 <= py < 80: ins.append(fc)
        els = []
        if 0 <= x < 60 and 40 <= py < 100: els.append(fa)
        if ins: els.append(('group', ins, False, False, 'Multiply', 0.6))
        exp.append(exp_str(x, y, NAMES, on_page(BACK, (els, False, False), 'Screen', 0.8)))
    man.append('ng18_nest inks ' + ' '.join(exp))

    # 3. ng18_ko: a non-isolated knockout group (Multiply, 80 %): two
    #    overlapping fills, the second (Multiply) knocks the first out
    fa = ('fill', cmyk([0.6, 0.3, 0.0, 0.1]), 0.7, 'Normal')
    fb = ('fill', cmyk([0.0, 0.5, 0.6, 0.2]), 0.6, 'Multiply')
    g = form(fill_ops(fa, 'E0', (0, 30, 70, 70)) + fill_ops(fb, 'E1', (30, 0, 70, 70)),
             gsd(0, fa[3], fa[2]) + gsd(1, fb[3], fb[2]), False, True)
    page(os.path.join(out, 'ng18_ko.pdf'), 100, 100, BACK_OPS + b'/GK gs /K Do',
         pres + b'/ExtGState << ' + PAGE_GS + b'/GK << /BM /Multiply /ca 0.8 >> >> /XObject << /K 5 0 R >>', [g])
    exp = []
    for (x, y) in ((15, 15), (50, 50), (85, 85), (90, 10)):
        py = 100 - y
        els = []
        if x < 70 and py >= 30: els.append(fa)
        if x >= 30 and py < 70: els.append(fb)
        exp.append(exp_str(x, y, NAMES, on_page(BACK, (els, False, True), 'Multiply', 0.8)))
    man.append('ng18_ko inks ' + ' '.join(exp))

    # 4. ng18_sm: a non-isolated group (Screen) under a luminosity soft
    #    mask: 0.6 grey on the left half, white on the right
    fa = ('fill', cmyk([0.5, 0.1, 0.0, 0.4]), 0.8, 'Multiply')
    fb = ('fill', gold(0.7), 0.6, 'Normal')
    g = form(fill_ops(fa, 'E0', (10, 10, 80, 50)) + fill_ops(fb, 'E1', (10, 40, 80, 50)),
             gsd(0, fa[3], fa[2]) + gsd(1, fb[3], fb[2]), False, False)
    msk = stream(b'/Type /XObject /Subtype /Form /BBox [0 0 100 100] /Group << /S /Transparency /CS /DeviceGray >>',
                 b'0.6 g 0 0 50 100 re f 1 g 50 0 50 100 re f')
    page(os.path.join(out, 'ng18_sm.pdf'), 100, 100, BACK_OPS + b'/GS1 gs /F Do',
         pres + b'/ExtGState << ' + PAGE_GS +
         b'/GS1 << /BM /Screen /SMask << /Type /Mask /S /Luminosity /G 6 0 R >> >> >> /XObject << /F 5 0 R >>',
         [g, msk])
    exp = []
    for (x, y) in ((25, 70), (25, 45), (25, 20), (75, 70), (75, 45), (75, 20), (5, 5)):
        py = 100 - y
        els = []
        if 10 <= x < 90 and 10 <= py < 60: els.append(fa)
        if 10 <= x < 90 and 40 <= py < 90: els.append(fb)
        exp.append(exp_str(x, y, NAMES, on_page(BACK, (els, False, False), 'Screen', 0.6 if x < 50 else 1.0)))
    man.append('ng18_sm inks ' + ' '.join(exp))

    open(os.path.join(out, 'manifest.txt'), 'w').write('\n'.join(man) + '\n')

if __name__ == '__main__':
    make(sys.argv[1] if len(sys.argv) > 1 else '.')
