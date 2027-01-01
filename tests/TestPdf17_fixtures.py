#!/usr/bin/env python3
"""FMXPaint pdf17: the PDF fixtures of TestPdf17 for the overprint preview:
blend modes in colourant space (ISO 32000 11.3.5 with subtractive
colourants, non-separable modes on the process colourants, Normal for spot
colourants), shadings that paint their own colourants, and JPEG 2000
images. Written with TestPdf15_fixtures' small PDF writer.

usage: TestPdf17_fixtures.py <outdir>   writes *.pdf and manifest.txt
lines of manifest.txt:  <name> <kind> [<expected>]
  kind 'inks': <name>.pdf at 72 dpi (1 pt = 1 device pixel); <expected>
  lists x,y=channel:value,... colourant amounts (0..255) at device pixels
  (y down), channels C M Y K or a spot name. The expected amounts come from
  the formulas of ISO 32000-2 11.3.5 / 11.7.4 below (Ghostscript's tiffsep
  device agrees with them; see the pdf17 report).
MIT licence, part of FMXPaint.
"""
import sys, os, math, zlib, struct
sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from TestPdf15_fixtures import pdf, stream

# ---- the blend model (additive values 0..1) ----

def sep_blend(mode, b, s):
    if mode == 'Normal': return s
    if mode == 'Multiply': return b * s
    if mode == 'Screen': return b + s - b * s
    if mode == 'Overlay': return sep_blend('HardLight', s, b)
    if mode == 'Darken': return min(b, s)
    if mode == 'Lighten': return max(b, s)
    if mode == 'ColorDodge':
        if b == 0: return 0.0
        if b >= 1 - s: return 1.0
        return b / (1 - s)
    if mode == 'ColorBurn':
        if b == 1: return 1.0
        if 1 - b >= s: return 0.0
        return 1 - (1 - b) / s
    if mode == 'HardLight':
        return b * 2 * s if s <= 0.5 else sep_blend('Screen', b, 2 * s - 1)
    if mode == 'SoftLight':
        if s <= 0.5: return b - (1 - 2 * s) * b * (1 - b)
        d = ((16 * b - 12) * b + 4) * b if b <= 0.25 else math.sqrt(b)
        return b + (2 * s - 1) * (d - b)
    if mode == 'Difference': return abs(b - s)
    if mode == 'Exclusion': return b + s - 2 * b * s
    raise ValueError(mode)

NONSEP = ('Hue', 'Saturation', 'Color', 'Luminosity')

def lum(c): return 0.3 * c[0] + 0.59 * c[1] + 0.11 * c[2]

def clip_color(c):
    l = lum(c); n = min(c); x = max(c)
    c = list(c)
    if n < 0: c = [l + (v - l) * l / (l - n) for v in c]
    if x > 1: c = [l + (v - l) * (1 - l) / (x - l) for v in c]
    return c

def set_lum(c, l):
    d = l - lum(c)
    return clip_color([v + d for v in c])

def sat(c): return max(c) - min(c)

def set_sat(c, s):
    c = list(c); o = sorted(range(3), key=lambda i: c[i])
    mn, md, mx = o
    if c[mx] > c[mn]:
        c[md] = (c[md] - c[mn]) * s / (c[mx] - c[mn]); c[mx] = s
    else:
        c[md] = c[mx] = 0.0
    c[mn] = 0.0
    return c

def nonsep_rgb(mode, b, s):
    if mode == 'Hue': return set_lum(set_sat(s, sat(b)), lum(b))
    if mode == 'Saturation': return set_lum(set_sat(b, sat(s)), lum(b))
    if mode == 'Color': return set_lum(s, lum(b))
    return set_lum(b, lum(s))

def blend_inks(mode, cb, cs, painted=None):
    """B(cb, cs) of subtractive colourant amounts (lists, C M Y K then spots):
    complemented for separable modes; non-separable modes on C M Y as RGB
    with K from the backdrop (Luminosity: from the source); spot colourants
    take the separable modes except Difference and Exclusion (which would
    make ink from none), those and the non-separable modes paint them as
    Normal (as Ghostscript)"""
    n = len(cb)
    if painted is None: painted = [True] * n
    cs = [cs[i] if painted[i] else cb[i] for i in range(n)]
    if mode in NONSEP:
        r = nonsep_rgb(mode, [1 - v for v in cb[:3]], [1 - v for v in cs[:3]])
        out = [1 - v for v in r] + [cs[3] if mode == 'Luminosity' else cb[3]] + cs[4:]
    else:
        out = [1 - sep_blend(mode, 1 - cb[i], 1 - cs[i]) for i in range(n)]
        if mode in ('Difference', 'Exclusion'): out[4:] = cs[4:]
    return [out[i] if painted[i] else cb[i] for i in range(n)]

def composite(mode, cb, ab, cs, as_, painted=None):
    """11.3.6: straight result colourants and alpha of cs (alpha as_) over cb
    (alpha ab)"""
    ar = ab + as_ - ab * as_
    if ar == 0: return [0.0] * len(cb), 0.0
    bl = blend_inks(mode, cb, cs, painted)
    if painted is None: painted = [True] * len(cb)
    res = []
    for i in range(len(cb)):
        if not painted[i]: res.append(cb[i]); continue
        res.append((1 - as_ / ar) * cb[i] + as_ / ar * ((1 - ab) * cs[i] + ab * bl[i]))
    return res, ar

def b8(v): return max(0, min(255, int(math.floor(v * 255 + 0.5))))

def page(path, w, h, content, res=b'', extra=()):
    objs = [b'<< /Type /Catalog /Pages 2 0 R >>',
            b'<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
            b'<< /Type /Page /Parent 2 0 R /MediaBox [0 0 %d %d] /Contents 4 0 R /Resources << %s >> >>' % (w, h, res),
            stream(b'', content)] + list(extra)
    pdf(objs, path)

def sep(name, c, m, y, k):
    fn = b'<< /FunctionType 2 /Domain [0 1] /C0 [0 0 0 0] /C1 [%g %g %g %g] /N 1 >>' % (c, m, y, k)
    return b'[/Separation /%s /DeviceCMYK %s]' % (name.encode(), fn)

def exp_str(x, y, names, vals):
    return '%d,%d=' % (x, y) + ','.join('%s:%d' % (n, b8(v)) for n, v in zip(names, vals))

MODES = ['Normal', 'Multiply', 'Screen', 'Overlay', 'Darken', 'Lighten', 'ColorDodge', 'ColorBurn',
         'HardLight', 'SoftLight', 'Difference', 'Exclusion', 'Hue', 'Saturation', 'Color', 'Luminosity']
PROC = ['C', 'M', 'Y', 'K']

def pxpt(x, y):
    """the PDF point at the centre of device pixel (x, y) of a 100 pt page"""
    return x + 0.5, 100 - (y + 0.5)

def mesh_stream(kind, dict_extra, data, ncomp):
    dec = b'[0 100 0 100' + b' 0 1' * ncomp + b']'
    return stream(b'/ShadingType %d /BitsPerCoordinate 16 /BitsPerComponent 8 /BitsPerFlag 8 /Decode %s %s'
                  % (kind, dec, dict_extra), data)

def coord(v): return struct.pack('>H', round(v / 100 * 65535))

def shadings(out, man):
    dn_fn = b'{ dup 0.3 mul exch dup 0.9 mul exch 0.1 mul }'     # c g -> c .3g .9g .1g
    gold = sep('Gold', 0, 0.3, 0.9, 0.1)
    opgs = b'/ExtGState << /OP << /OP true /op true >> >>'

    # 1. axial, DeviceCMYK, no overprint, over a grey backdrop
    c0 = [0.1, 0.9, 0.0, 0.2]; c1 = [0.8, 0.1, 0.5, 0.0]
    sh = (b'<< /ShadingType 2 /ColorSpace /DeviceCMYK /Coords [0 0 100 0] /Function << /FunctionType 2 '
          b'/Domain [0 1] /C0 [%g %g %g %g] /C1 [%g %g %g %g] /N 1 >> >>' % tuple(c0 + c1))
    page(os.path.join(out, 'sh17_ax.pdf'), 100, 100, b'0 0 0 0.3 k 0 0 100 100 re f /Sh0 sh',
         b'/Shading << /Sh0 5 0 R >>', [sh])
    exp = []
    for x in (10, 50, 90):
        t = (x + 0.5) / 100
        exp.append(exp_str(x, 50, PROC, [c0[i] + (c1[i] - c0[i]) * t for i in range(4)]))
    man.append('sh17_ax inks ' + ' '.join(exp))

    # 2. radial, Separation Gold, overprinting a CMYK backdrop (only Gold
    #    changes); the shading pattern of a fill, outside the circle nothing
    sh = (b'<< /ShadingType 3 /ColorSpace %s /Coords [50 50 0 50 50 40] /Function << /FunctionType 2 '
          b'/Domain [0 1] /C0 [0] /C1 [1] /N 1 >> >>' % gold)
    pat = b'<< /PatternType 2 /Shading 6 0 R >>'
    page(os.path.join(out, 'sh17_rad.pdf'), 100, 100,
         b'0.2 0 0 0.1 k 0 0 100 100 re f /OP gs /Pattern cs /P0 scn 0 0 100 100 re f',
         b'/Pattern << /P0 5 0 R >> ' + opgs, [pat, sh])
    exp = []
    for x, y in ((70, 49), (50, 30), (35, 60)):
        px, py = pxpt(x, y); r = math.hypot(px - 50, py - 50) / 40
        exp.append(exp_str(x, y, ['C', 'M', 'Y', 'K', 'Gold'], [0.2, 0, 0, 0.1, r]))
    exp.append(exp_str(97, 3, ['C', 'K', 'Gold'], [0.2, 0.1, 0]))
    man.append('sh17_rad inks ' + ' '.join(exp))

    # 3. function-based, DeviceN [Cyan Gold] (u, v) -> (u, v), no overprint
    sh = (b'<< /ShadingType 1 /ColorSpace [/DeviceN [/Cyan /Gold] /DeviceCMYK 6 0 R] /Domain [0 1 0 1] '
          b'/Matrix [100 0 0 100 0 0] /Function 7 0 R >>')
    page(os.path.join(out, 'sh17_fn.pdf'), 100, 100, b'0 0.5 0 0 k 0 0 100 100 re f /Sh0 sh',
         b'/Shading << /Sh0 5 0 R >>',
         [sh, stream(b'/FunctionType 4 /Domain [0 1 0 1] /Range [0 1 0 1 0 1 0 1]', dn_fn),
          stream(b'/FunctionType 4 /Domain [0 1 0 1] /Range [0 1 0 1]', b'{ }')])
    exp = []
    for x, y in ((10, 80), (50, 50), (85, 20)):
        px, py = pxpt(x, y)
        exp.append(exp_str(x, y, ['C', 'M', 'Gold'], [px / 100, 0, py / 100]))
    man.append('sh17_fn inks ' + ' '.join(exp))

    # 4. free-form Gouraud triangle (type 4), ICCBased CMYK (N 4), linear
    #    colours so that the expected amounts are exact
    vs = [((0, 0), [51, 102, 0, 51]), ((100, 0), [204, 102, 51, 51]), ((0, 100), [51, 255, 153, 51])]
    data = b''.join(b'\x00' + coord(x) + coord(y) + bytes(c) for (x, y), c in vs)
    icc = stream(b'/N 4 /Alternate /DeviceCMYK', b'not a profile')
    sh = mesh_stream(4, b'/ColorSpace [/ICCBased 6 0 R]', data, 4)
    page(os.path.join(out, 'sh17_gour.pdf'), 100, 100, b'0 0 0 0.6 k 0 0 100 100 re f /Sh0 sh',
         b'/Shading << /Sh0 5 0 R >>', [sh, icc])
    exp = []
    for x, y in ((20, 70), (50, 80), (10, 30)):
        px, py = pxpt(x, y); u, v = px / 100, py / 100
        exp.append(exp_str(x, y, PROC, [(vs[0][1][i] + (vs[1][1][i] - vs[0][1][i]) * u +
                                         (vs[2][1][i] - vs[0][1][i]) * v) / 255 for i in range(4)]))
    exp.append(exp_str(90, 10, PROC, [0, 0, 0, 0.6]))
    man.append('sh17_gour inks ' + ' '.join(exp))

    # 5. lattice (type 5), Indexed over DeviceCMYK, 2 x 2 vertices of one
    #    index (the colour of a mesh in an Indexed space is not interpolated
    #    between indices here), overprinting: all four process colourants
    lut = bytes([0, 0, 0, 0, 30, 200, 90, 10])
    data = b''.join(coord(x) + coord(y) + b'\x01' for y in (10, 90) for x in (10, 90))
    sh = mesh_stream(5, b'/VerticesPerRow 2 /ColorSpace [/Indexed /DeviceCMYK 1 <%s>]' % lut.hex().encode(), data, 1)
    sh = sh.replace(b' 0 1]', b' 0 255]', 1)   # the index as it is
    page(os.path.join(out, 'sh17_lat.pdf'), 100, 100, b'/CSg cs 0.7 scn 0 0 100 100 re f /OP gs /Sh0 sh',
         b'/Shading << /Sh0 5 0 R >> /ColorSpace << /CSg ' + gold + b' >> ' + opgs, [sh])
    man.append('sh17_lat inks ' + ' '.join([exp_str(50, 50, ['C', 'M', 'Y', 'K', 'Gold'], [30 / 255, 200 / 255, 90 / 255, 10 / 255, 0.7]),
                                           exp_str(5, 5, ['C', 'M', 'Gold'], [0, 0, 0.7])]))

    # 6. Coons patch (type 6) as the rectangle 10..90, DeviceN [Magenta Teal]
    #    without a function, overprinting cyan: colours linear in u, v
    def rect_pts(x0, y0, x1, y1, tensor):
        def P(u, v): return (x0 + (x1 - x0) * u, y0 + (y1 - y0) * v)
        order = [(0, 0), (0, 1), (0, 2), (0, 3), (1, 3), (2, 3), (3, 3), (3, 2), (3, 1), (3, 0), (2, 0), (1, 0)]
        if tensor: order += [(1, 1), (1, 2), (2, 2), (2, 1)]
        return [P(i / 3, j / 3) for i, j in order]
    cc = {(0, 0): [0, 0], (0, 1): [0, 255], (1, 1): [204, 255], (1, 0): [204, 0]}   # (u, v): M, Teal
    data = b'\x00' + b''.join(coord(x) + coord(y) for x, y in rect_pts(10, 10, 90, 90, False))
    data += b''.join(bytes(cc[k]) for k in ((0, 0), (0, 1), (1, 1), (1, 0)))
    dnt = stream(b'/FunctionType 4 /Domain [0 1 0 1] /Range [0 1 0 1 0 1 0 1]', b'{ 0.8 mul 0 3 1 roll 0 }')
    sh = mesh_stream(6, b'/ColorSpace [/DeviceN [/Magenta /Teal] /DeviceCMYK 6 0 R]', data, 2)
    page(os.path.join(out, 'sh17_coons.pdf'), 100, 100, b'0.5 0 0 0 k 0 0 100 100 re f /OP gs /Sh0 sh',
         b'/Shading << /Sh0 5 0 R >> ' + opgs, [sh, dnt])
    exp = []
    for x, y in ((30, 30), (50, 50), (70, 80)):
        px, py = pxpt(x, y); u, v = (px - 10) / 80, (py - 10) / 80
        exp.append(exp_str(x, y, ['C', 'M', 'Teal'], [0.5, 0.8 * u, v]))
    man.append('sh17_coons inks ' + ' '.join(exp))

    # 7. tensor patch (type 7) with a function, Separation Gold, no
    #    overprint over cyan: the process colourants go
    data = b'\x00' + b''.join(coord(x) + coord(y) for x, y in rect_pts(0, 0, 100, 100, True))
    tt = {(0, 0): 0, (0, 1): 0, (1, 1): 255, (1, 0): 255}                       # t = u
    data += bytes(tt[k] for k in ((0, 0), (0, 1), (1, 1), (1, 0)))
    sh = mesh_stream(7, b'/ColorSpace %s /Function << /FunctionType 2 /Domain [0 1] /C0 [0.2] /C1 [0.9] /N 1 >>' % gold,
                     data, 1)
    page(os.path.join(out, 'sh17_tens.pdf'), 100, 100, b'0.5 0 0 0 k 0 0 100 100 re f /Sh0 sh',
         b'/Shading << /Sh0 5 0 R >>', [sh])
    exp = []
    for x, y in ((20, 50), (60, 20), (90, 90)):
        px, py = pxpt(x, y)
        exp.append(exp_str(x, y, ['C', 'Gold'], [0, 0.2 + 0.7 * px / 100]))
    man.append('sh17_tens inks ' + ' '.join(exp))

def jpx_data(mode, planes, w, h):
    """JPEG 2000 (JP2) data of per-pixel component tuples, by Pillow's
    OpenJPEG encoder (reversible, so the samples come back exactly); None
    when Pillow cannot write JPEG 2000"""
    try:
        import io
        from PIL import Image
        im = Image.frombytes(mode, (w, h), bytes(planes))
        f = io.BytesIO(); im.save(f, 'JPEG2000', irreversible=False, num_resolutions=3)
        return f.getvalue()
    except Exception:
        return None

def jpx_blocks(w, h, n, fn):
    """w x h pixels of n components, 8 x 8 blocks of fn(bx, by) values"""
    d = bytearray()
    for y in range(h):
        for x in range(w):
            d += bytes(fn(x // 8, y // 8))
    return d

def jpx(out, man):
    """JPEG 2000 images painting their own colourants: 40 x 40 pixels at
    (30, 30) .. (70, 70) pt, one device pixel a sample"""
    gold = sep('Gold', 0, 0.3, 0.9, 0.1)
    cmyk = lambda bx, by: (bx * 50, by * 50, (bx + by) * 25, 200 - bx * 40)
    d = jpx_data('CMYK', jpx_blocks(40, 40, 4, cmyk), 40, 40)
    if d is None: return
    def img(cs, data, extra=b''):
        return stream(b'/Type /XObject /Subtype /Image /Width 40 /Height 40 /BitsPerComponent 8 '
                      b'/Filter /JPXDecode ' + (b'/ColorSpace ' + cs + b' ' if cs else b'') + extra, data)
    def centres(fn, names, scale=lambda v: v):
        e = []
        for bx in (0, 2, 4):
            for by in (1, 3):
                x = 30 + bx * 8 + 4; y = 30 + by * 8 + 4
                e.append('%d,%d=' % (x, y) + ','.join('%s:%d' % (nm, v) for nm, v in zip(names, scale(fn(bx, by)))))
        return e
    back = b'/G0 gs 0.1 0.1 0.1 0.1 k 0 0 100 100 re f /OP gs /Gd cs 0.5 scn 0 0 100 100 re f '
    res = (b'/ColorSpace << /Gd ' + gold + b' >> /ExtGState << /G0 << /OP false /op false >> '
           b'/OP << /OP true /op true >> >> /XObject << /Im 5 0 R >>')
    # 1. DeviceCMYK, overprinting the Gold backdrop (OPM 0: the four
    #    process colourants painted, Gold kept)
    page(os.path.join(out, 'jx17_cmyk.pdf'), 100, 100, back + b'/OP gs q 40 0 0 40 30 30 cm /Im Do Q', res,
         [img(b'/DeviceCMYK', d)])
    man.append('jx17_cmyk inks ' + ' '.join(centres(cmyk, PROC + ['Gold'], lambda v: list(v) + [b8(0.5)])))
    # 2. no /ColorSpace: the JP2 colour space (CMYK); no overprint, Gold
    #    knocked out
    page(os.path.join(out, 'jx17_nocs.pdf'), 100, 100, back + b'/G0 gs q 40 0 0 40 30 30 cm /Im Do Q', res,
         [img(None, d)])
    man.append('jx17_nocs inks ' + ' '.join(centres(cmyk, PROC + ['Gold'], lambda v: list(v) + [0])))
    # 3. DeviceN [Gold Teal] (three JPEG 2000 components, the third
    #    unused... two are not writable by Pillow, so RGB data as Gold, Teal
    #    and a /None), overprinting a CMYK backdrop
    dn = lambda bx, by: (bx * 50, 250 - by * 60, 77)
    d3 = jpx_data('RGB', jpx_blocks(40, 40, 3, dn), 40, 40)
    fn = stream(b'/FunctionType 4 /Domain [0 1 0 1 0 1] /Range [0 1 0 1 0 1 0 1]',
                b'{ pop 0.5 mul exch 0.3 mul exch 2 copy add 0.5 mul 0 }')
    res3 = (b'/ExtGState << /OP << /OP true /op true >> >> /XObject << /Im 5 0 R >> '
            b'/ColorSpace << /DN [/DeviceN [/Gold /Teal /None] /DeviceCMYK 6 0 R] >>')
    page(os.path.join(out, 'jx17_dn.pdf'), 100, 100,
         b'0.2 0.3 0.4 0.1 k 0 0 100 100 re f /OP gs q 40 0 0 40 30 30 cm /Im Do Q', res3,
         [img(b'[/DeviceN [/Gold /Teal /None] /DeviceCMYK 6 0 R]', d3), fn])
    man.append('jx17_dn inks ' + ' '.join(centres(dn, ['C', 'M', 'Y', 'K', 'Gold', 'Teal'],
                                                  lambda v: [b8(0.2), b8(0.3), b8(0.4), b8(0.1), v[0], v[1]])))
    # 4. Indexed CMYK: one 8-bit component of indices 0..3
    lut = [(255, 0, 0, 0), (0, 200, 40, 0), (10, 20, 30, 240), (90, 90, 0, 60)]
    ix = lambda bx, by: ((bx + by) % 4,)
    d1 = jpx_data('L', jpx_blocks(40, 40, 1, ix), 40, 40)
    res4 = b'/XObject << /Im 5 0 R >>'
    look = b''.join(bytes(c) for c in lut)
    page(os.path.join(out, 'jx17_idx.pdf'), 100, 100,
         b'0 0 0 0.2 k 0 0 100 100 re f q 40 0 0 40 30 30 cm /Im Do Q', res4,
         [img(b'[/Indexed /DeviceCMYK 3 <' + look.hex().encode() + b'>]', d1)])
    man.append('jx17_idx inks ' + ' '.join(centres(ix, PROC, lambda v: lut[v[0]])))

def make(out):
    man = []
    os.makedirs(out, exist_ok=True)

    # 1. bm17_proc: 16 cells of 25 x 25 pt (4 x 4, the first at the top
    #    left), one blend mode each: a CMYK backdrop over the whole cell, a
    #    source in the right 15 pt: opaque in the top half, at 60 % in the
    #    bottom half
    cb = [0.2, 0.7, 0.4, 0.3]
    s1 = [0.6, 0.3, 0.1, 0.5]
    s2 = [0.9, 0.05, 0.75, 0.1]
    body = b''; gs = b''; exp = []
    for i, mode in enumerate(MODES):
        cx = (i % 4) * 25; cy = 75 - (i // 4) * 25     # PDF y of the cell's bottom
        gs += b'/B%d << /BM /%s >> /B%da << /BM /%s /ca 0.6 >> ' % (i, mode.encode(), i, mode.encode())
        body += b'/G0 gs %g %g %g %g k %d %d 25 25 re f ' % (tuple(cb) + (cx, cy))
        body += b'/B%d gs %g %g %g %g k %d %d 15 12.5 re f ' % ((i,) + tuple(s1) + (cx + 10, cy + 12.5))
        body += b'/B%da gs %g %g %g %g k %d %d 15 12.5 re f ' % ((i,) + tuple(s2) + (cx + 10, cy))
        dx = cx + 17; dy1 = 100 - (cy + 19); dy2 = 100 - (cy + 6)
        r1, _ = composite(mode, cb, 1.0, s1, 1.0)
        r2, _ = composite(mode, cb, 1.0, s2, 0.6)
        exp.append(exp_str(dx, dy1, PROC, r1))
        exp.append(exp_str(dx, dy2, PROC, r2))
        exp.append(exp_str(cx + 4, dy1, PROC, cb))
    page(os.path.join(out, 'bm17_proc.pdf'), 100, 100, body,
         b'/ExtGState << /G0 << /BM /Normal /ca 1 >> ' + gs + b'>>')
    man.append('bm17_proc inks ' + ' '.join(exp))

    # 2. bm17_spot: a backdrop of process colour and spot Gold, then in
    #    each of 8 columns a source painting Gold (Separation) and, in its
    #    lower half, a DeviceN [Magenta Gold Teal] colour: separable modes
    #    act on the spots too, non-separable ones paint spots as Normal
    names = ['C', 'M', 'Y', 'K', 'Gold', 'Teal']
    cols = ['Multiply', 'Screen', 'Darken', 'Difference', 'Hue', 'Luminosity', 'ColorBurn', 'Color']
    fn = stream(b'/FunctionType 4 /Domain [0 1 0 1 0 1] /Range [0 1 0 1 0 1 0 1]',
                b'{ pop 0.9 mul 0 3 1 roll 0 }')
    res = (b'/ColorSpace << /Gd ' + sep('Gold', 0, 0.3, 0.9, 0.1) +
           b' /DN [/DeviceN [/Magenta /Gold /Teal] /DeviceCMYK 5 0 R] >> /ExtGState << /G0 << /BM /Normal /OP false /op false >> /OPa << /op true /OP true >> ')
    body = b'/G0 gs 0.3 0.2 0.1 0.25 k 0 0 100 100 re f /OPa gs /Gd cs 0.5 scn 0 0 100 100 re f /G0 gs '
    # the Gold fill overprints the CMYK fill
    bd = [0.3, 0.2, 0.1, 0.25, 0.5, 0]
    exp = []
    for i, mode in enumerate(cols):
        x = 2 + i * 12
        res += b'/S%d << /BM /%s >> ' % (i, mode.encode())
        body += b'/S%d gs /Gd cs 0.8 scn %d 50 10 50 re f ' % (i, x)
        body += b'/S%d gs /DN cs 0.6 0.3 0.9 scn %d 0 10 50 re f ' % (i, x)
        g = [0, 0, 0, 0, 0.8, 0]
        d = [0, 0.6, 0, 0, 0.3, 0.9]
        exp.append(exp_str(x + 5, 25, names, blend_inks(mode, bd, g)))
        exp.append(exp_str(x + 5, 75, names, blend_inks(mode, bd, d)))
    res += b'>>'
    page(os.path.join(out, 'bm17_spot.pdf'), 100, 100, body, res, [fn])
    man.append('bm17_spot inks ' + ' '.join(exp))

    # 3. bm17_iso: an isolated group: a 50 % CMYK square, an overlapping
    #    Multiply square at 80 % (partly over the first, partly over
    #    nothing); the group composited with Multiply at 70 % over a CMYK
    #    backdrop
    pb = [0.1, 0.5, 0.3, 0.2]
    a = [0.7, 0.1, 0.2, 0.0]
    b = [0.2, 0.8, 0.6, 0.4]
    grp = stream(b'/Type /XObject /Subtype /Form /BBox [0 0 100 100] /Group << /S /Transparency /I true >> '
                 b'/Resources << /ExtGState << /H << /ca 0.5 >> /M << /BM /Multiply /ca 0.8 >> >> >>',
                 b'/H gs %g %g %g %g k 10 10 50 50 re f /M gs %g %g %g %g k 40 40 50 50 re f' % (tuple(a) + tuple(b)))
    page(os.path.join(out, 'bm17_iso.pdf'), 100, 100,
         b'%g %g %g %g k 0 0 100 100 re f /GM gs /Fm Do' % tuple(pb),
         b'/ExtGState << /GM << /BM /Multiply /ca 0.7 >> >> /XObject << /Fm 5 0 R >>', [grp])
    z = [0.0] * 4
    ga1, aa1 = composite('Normal', z, 0.0, a, 0.5)            # first square alone
    gb2, ab2 = composite('Multiply', z, 0.0, b, 0.8)          # second alone
    gab, aab = composite('Multiply', ga1, aa1, b, 0.8)        # overlap
    exp = []
    for (x, y), (gc, ga) in (((20, 80), (ga1, aa1)), ((80, 20), (gb2, ab2)), ((50, 50), (gab, aab))):
        r, _ = composite('Multiply', pb, 1.0, gc, ga * 0.7)
        exp.append(exp_str(x, y, PROC, r))
    exp.append(exp_str(95, 95, PROC, pb))
    man.append('bm17_iso inks ' + ' '.join(exp))

    # 4. bm17_op: blend modes with overprint (OPM 1): the zero components
    #    leave their colourants alone; Multiply, Screen and Darken on the
    #    painted ones
    bd = [0.5, 0.4, 0.0, 0.2]
    body = b'/N gs %g %g %g %g k 0 0 100 100 re f ' % tuple(bd)
    res = b'/ExtGState << /N << /BM /Normal /OP false /op false >> '
    exp = []
    src = [0.0, 0.7, 0.6, 0.0]
    for i, mode in enumerate(['Multiply', 'Screen', 'Darken', 'Lighten']):
        res += b'/O%d << /BM /%s /OP true /op true /OPM 1 >> ' % (i, mode.encode())
        body += b'/O%d gs %g %g %g %g k %d 10 20 80 re f ' % ((i,) + tuple(src) + (5 + i * 24,))
        pm = [v != 0 for v in src]
        exp.append(exp_str(15 + i * 24, 50, PROC, blend_inks(mode, bd, src, pm)))
    res += b'>>'
    page(os.path.join(out, 'bm17_op.pdf'), 100, 100, body, res)
    man.append('bm17_op inks ' + ' '.join(exp))

    # ---- shadings painting their own colourants ----
    shadings(out, man)
    # ---- JPEG 2000 images painting their own colourants ----
    jpx(out, man)

    open(os.path.join(out, 'manifest.txt'), 'w').write('\n'.join(man) + '\n')

if __name__ == '__main__':
    make(sys.argv[1] if len(sys.argv) > 1 else '.')
