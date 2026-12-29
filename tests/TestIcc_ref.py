#!/usr/bin/env python3
"""Reference data for tests/TestIcc.dpr, computed with LittleCMS.

Usage:
  TestIcc --dump DIR          (writes the engine's built-in profiles to DIR)
  python3 TestIcc_ref.py DIR  (writes LUT test profiles + lcms results to DIR)
  TestIcc DIR                 (compares the engine against them)

LittleCMS is called directly through ctypes (liblcms2.so.2) so that 8-bit,
16-bit, gray and CMYK buffers can all be checked. The LUT test profiles
(mAB/mBA v4 with Lab and XYZ PCS, mft2, mft1) are written here by hand from
the ICC specification; both engines then read the same bytes.
"""
import ctypes, math, os, random, struct, sys

lc = ctypes.CDLL('liblcms2.so.2')
lc.cmsOpenProfileFromMem.restype = ctypes.c_void_p
lc.cmsOpenProfileFromMem.argtypes = [ctypes.c_char_p, ctypes.c_uint32]
lc.cmsCreateTransform.restype = ctypes.c_void_p
lc.cmsCreateTransform.argtypes = [ctypes.c_void_p, ctypes.c_uint32, ctypes.c_void_p, ctypes.c_uint32,
                                  ctypes.c_uint32, ctypes.c_uint32]
lc.cmsDoTransform.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_uint32]
lc.cmsDeleteTransform.argtypes = [ctypes.c_void_p]
lc.cmsCloseProfile.argtypes = [ctypes.c_void_p]

TYPE_RGB_8 = (4 << 16) | (3 << 3) | 1
TYPE_RGB_16 = (4 << 16) | (3 << 3) | 2
TYPE_GRAY_8 = (3 << 16) | (1 << 3) | 1
TYPE_GRAY_16 = (3 << 16) | (1 << 3) | 2
TYPE_CMYK_8 = (6 << 16) | (4 << 3) | 1
BPC_FLAG = 0x2000
NOOPT_FLAG = 0x0100   # cmsFLAGS_NOOPTIMIZE: lcms evaluates its float pipeline per pixel

OUT = sys.argv[1]
SYS = '/usr/share/color/icc'

# ---------------------------------------------------------------- writers

def s15(v):
    return struct.pack('>i', int(round(v * 65536)))

def pad4(b):
    return b + b'\0' * ((-len(b)) % 4)

def para(ftype, params):
    return pad4(b'para' + b'\0' * 4 + struct.pack('>HH', ftype, 0) + b''.join(s15(p) for p in params))

def curv_table(fn, n):
    return pad4(b'curv' + b'\0' * 4 + struct.pack('>I', n) +
                b''.join(struct.pack('>H', max(0, min(65535, round(fn(i / (n - 1)) * 65535)))) for i in range(n)))

def curv_ident():
    return b'curv' + b'\0' * 4 + struct.pack('>I', 0)

def clut(grid, outch, fn, prec):
    g = bytes(grid) + b'\0' * (16 - len(grid))
    data = bytearray()
    def rec(idx):
        if len(idx) == len(grid):
            v = fn([idx[i] / (grid[i] - 1) for i in range(len(grid))])
            for c in range(outch):
                x = max(0.0, min(1.0, v[c]))
                data.extend(struct.pack('>H', round(x * 65535)) if prec == 2 else bytes([round(x * 255)]))
            return
        for i in range(grid[len(idx)]):
            rec(idx + [i])
    rec([])
    return pad4(g + bytes([prec, 0, 0, 0]) + bytes(data))

def mat12(m, off):
    return b''.join(s15(m[r][c]) for r in range(3) for c in range(3)) + b''.join(s15(o) for o in off)

def lut_ab(sig, inch, outch, elems):
    # elems: dict B, matrix, M, CLUT, A -> bytes ; order of storage below
    hdr_len = 32
    body = b''
    offs = {}
    order = ['A', 'CLUT', 'M', 'matrix', 'B'] if sig == b'mAB ' else ['B', 'matrix', 'M', 'CLUT', 'A']
    for k in order:
        if k in elems:
            offs[k] = hdr_len + len(body)
            body += pad4(elems[k])
    h = sig + b'\0' * 4 + bytes([inch, outch, 0, 0]) + struct.pack('>IIIII', offs.get('B', 0), offs.get('matrix', 0),
                                                                    offs.get('M', 0), offs.get('CLUT', 0), offs.get('A', 0))
    return h + body

def lut16(inch, outch, grid, intabs, fn, outtabs, nin=256, nout=256):
    b = b'mft2' + b'\0' * 4 + bytes([inch, outch, grid, 0])
    b += b''.join(s15(1.0 if r == c else 0.0) for r in range(3) for c in range(3))
    b += struct.pack('>HH', nin, nout)
    for c in range(inch):
        b += b''.join(struct.pack('>H', round(max(0, min(1, intabs(c, i / (nin - 1)))) * 65535)) for i in range(nin))
    data = bytearray()
    def rec(idx):
        if len(idx) == inch:
            v = fn([i / (grid - 1) for i in idx])
            for c in range(outch):
                data.extend(struct.pack('>H', round(max(0.0, min(1.0, v[c])) * 65535)))
            return
        for i in range(grid):
            rec(idx + [i])
    rec([])
    b += bytes(data)
    for c in range(outch):
        b += b''.join(struct.pack('>H', round(max(0, min(1, outtabs(c, i / (nout - 1)))) * 65535)) for i in range(nout))
    return pad4(b)

def lut8(inch, outch, grid, intabs, fn, outtabs):
    b = b'mft1' + b'\0' * 4 + bytes([inch, outch, grid, 0])
    b += b''.join(s15(1.0 if r == c else 0.0) for r in range(3) for c in range(3))
    for c in range(inch):
        b += bytes(round(max(0, min(1, intabs(c, i / 255))) * 255) for i in range(256))
    data = bytearray()
    def rec(idx):
        if len(idx) == inch:
            v = fn([i / (grid - 1) for i in idx])
            for c in range(outch):
                data.append(round(max(0.0, min(1.0, v[c])) * 255))
            return
        for i in range(grid):
            rec(idx + [i])
    rec([])
    b += bytes(data)
    for c in range(outch):
        b += bytes(round(max(0, min(1, outtabs(c, i / 255))) * 255) for i in range(256))
    return pad4(b)

def xyz_tag(x, y, z):
    return b'XYZ ' + b'\0' * 4 + s15(x) + s15(y) + s15(z)

def desc_v2(t):
    a = t.encode('ascii') + b'\0'
    return pad4(b'desc' + b'\0' * 4 + struct.pack('>I', len(a)) + a + b'\0' * 8 + b'\0' * 3 + b'\0' * 67)

def mluc(t):
    u = t.encode('utf-16-be')
    return pad4(b'mluc' + b'\0' * 4 + struct.pack('>II', 1, 12) + b'enUS' + struct.pack('>II', len(u), 28) + u)

def profile(version, cls, space, pcs, tags):
    n = len(tags)
    off = 128 + 4 + 12 * n
    table = b''
    data = b''
    for sig, body in tags:
        table += sig + struct.pack('>II', off + len(data), len(body))
        data += pad4(body)
    total = off + len(data)
    hdr = struct.pack('>I', total) + b'\0' * 4 + struct.pack('>I', version) + cls + space + pcs
    hdr += struct.pack('>6H', 2026, 1, 1, 0, 0, 0) + b'acsp' + b'\0' * 24
    hdr += struct.pack('>I', 0) + s15(0.9642) + s15(1.0) + s15(0.8249) + b'\0' * 48
    assert len(hdr) == 128
    return hdr + struct.pack('>I', n) + table + data

# ---------------------------------------------------------------- test LUT profiles

ADOBE = [[0.6097, 0.2053, 0.1492], [0.3111, 0.6257, 0.0632], [0.0195, 0.0609, 0.7446]]
D50 = (0.9642, 1.0, 0.8249)

def inv3(m):
    a, b, c = m[0]; d, e, f = m[1]; g, h, i = m[2]
    det = a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g)
    return [[(e * i - f * h) / det, (c * h - b * i) / det, (b * f - c * e) / det],
            [(f * g - d * i) / det, (a * i - c * g) / det, (c * d - a * f) / det],
            [(d * h - e * g) / det, (b * g - a * h) / det, (a * e - b * d) / det]]

def mv(m, v):
    return [sum(m[r][c] * v[c] for c in range(3)) for r in range(3)]

def f_lab(t):
    return t ** (1 / 3) if t > (24 / 116) ** 3 else (841 / 108) * t + 16 / 116

def xyz2lab(x):
    fx, fy, fz = (f_lab(x[i] / D50[i]) for i in range(3))
    return [116 * fy - 16, 500 * (fx - fy), 200 * (fy - fz)]

def lab2xyz(l):
    fy = (l[0] + 16) / 116; fx = fy + l[1] / 500; fz = fy - l[2] / 200
    g = lambda t: t ** 3 if t > 24 / 116 else (108 / 841) * (t - 16 / 116)
    return [g(fx) * D50[0], g(fy) * D50[1], g(fz) * D50[2]]

def dev2xyz(v):
    lin = [max(0, c) ** 2.0 for c in v]
    x = mv(ADOBE, lin)
    x[0] += 0.02 * math.sin(3 * v[0]) * v[1]
    return x

def xyz2dev(x):
    lin = mv(inv3(ADOBE), x)
    return [max(0.0, min(1.0, c)) ** 0.5 for c in lin]

def enc_lab4(l):
    return [l[0] / 100, (l[1] + 128) / 255, (l[2] + 128) / 255]

def dec_lab4(e):
    return [e[0] * 100, e[1] * 255 - 128, e[2] * 255 - 128]

def enc_lab2(l):
    return [l[0] * 652.80 / 65535, (l[1] + 128) * 256 / 65535, (l[2] + 128) * 256 / 65535]

def dec_lab2(e):
    return [e[0] * 65535 / 652.80, e[1] * 65535 / 256 - 128, e[2] * 65535 / 256 - 128]

def enc_xyz(x):
    return [c * 32768 / 65535 for c in x]

def dec_xyz(e):
    return [c * 65535 / 32768 for c in e]

A_G = 1.2   # A curves (device side of the A2B)
def make_lab_v4():
    # A2B: A(gamma 1.2) -> CLUT(9x11x7, 16-bit) -> M (sRGB-like para) -> matrix -> B (curv table)
    # the CLUT is filled so that the whole chain approximates dev2xyz -> Lab
    msh = (2.4, 1 / 1.055, 0.055 / 1.055, 1 / 12.92, 0.04045)
    def m_curve(x):
        return ((x + 0.055) / 1.055) ** 2.4 if x >= 0.04045 else x / 12.92
    def m_inv(y):
        return 1.055 * y ** (1 / 2.4) - 0.055 if y > 0.0031308 else 12.92 * y
    mat = [[0.95, 0.02, 0.0], [0.0, 0.97, 0.01], [0.01, 0.0, 0.96]]
    off = [0.01, 0.005, 0.0]
    mi = inv3(mat)
    bfun = lambda x: x ** 1.1
    binv = lambda y: y ** (1 / 1.1)
    def clutfn(u):
        dev = [c ** (1 / A_G) for c in u]       # undo the A curve
        e = enc_lab4(xyz2lab(dev2xyz(dev)))
        e = [binv(max(0, min(1, c))) for c in e]  # undo B
        e = mv(mi, [e[i] - off[i] for i in range(3)])  # undo matrix
        return [m_inv(max(0, min(1, c))) for c in e]  # undo M
    a2b = lut_ab(b'mAB ', 3, 3, {
        'A': b''.join(para(0, [A_G]) for _ in range(3)),
        'CLUT': clut([9, 11, 7], 3, clutfn, 2),
        'M': b''.join(para(3, msh) for _ in range(3)),
        'matrix': mat12(mat, off),
        'B': b''.join(curv_table(bfun, 256) for _ in range(3))})
    # B2A: B (identity) -> matrix -> M (gamma 0.8) -> CLUT (17^3, 8-bit) -> A (gamma 1/1.1)
    bm = [[1.0, 0.0, 0.0], [0.0, 0.98, 0.0], [0.0, 0.0, 0.98]]
    boff = [0.0, 0.01, 0.01]
    def clutfn2(u):
        e = [c ** (1 / 0.8) for c in u]   # undo M
        dev = xyz2dev(lab2xyz(dec_lab4(mv(inv3(bm), [e[i] - boff[i] for i in range(3)]))))
        return [c ** 1.1 for c in dev]      # undo A
    b2a = lut_ab(b'mBA ', 3, 3, {
        'B': curv_ident() * 1 + curv_ident() + curv_ident(),
        'matrix': mat12(bm, boff),
        'M': b''.join(para(0, [0.8]) for _ in range(3)),
        'CLUT': clut([17, 17, 17], 3, clutfn2, 1),
        'A': b''.join(para(0, [1 / 1.1]) for _ in range(3))})
    tags = [(b'desc', mluc('Test LUT v4 Lab')), (b'cprt', mluc('none')), (b'wtpt', xyz_tag(*D50)),
            (b'A2B0', a2b), (b'A2B1', a2b), (b'B2A0', b2a), (b'B2A1', b2a)]
    return profile(0x04300000, b'mntr', b'RGB ', b'Lab ', tags)

def make_xyz_v4():
    def clutfn(u):
        return enc_xyz(dev2xyz(u))
    a2b = lut_ab(b'mAB ', 3, 3, {
        'CLUT': clut([13, 13, 13], 3, clutfn, 2),
        'M': curv_ident() * 3,
        'matrix': mat12([[1, 0, 0], [0, 1, 0], [0, 0, 1]], [0, 0, 0]),
        'B': b''.join(para(0, [1.0]) for _ in range(3))})
    # B2A without a CLUT: B curves -> matrix -> M -> A (3 in = 3 out)
    mi = inv3(ADOBE)
    m2 = [[mi[r][c] * 65535 / 32768 for c in range(3)] for r in range(3)]
    b2a = lut_ab(b'mBA ', 3, 3, {
        'B': b''.join(para(0, [1.0]) for _ in range(3)),
        'matrix': mat12(m2, [0, 0, 0]),
        'M': b''.join(para(0, [0.5]) for _ in range(3)),
        'A': curv_ident() * 3})
    tags = [(b'desc', mluc('Test LUT v4 XYZ')), (b'cprt', mluc('none')), (b'wtpt', xyz_tag(*D50)),
            (b'A2B0', a2b), (b'B2A0', b2a)]
    return profile(0x04300000, b'mntr', b'RGB ', b'XYZ ', tags)

def make_mft2():
    a2b = lut16(3, 3, 17, lambda c, x: x ** (1 / A_G) if c == 0 else x,
                lambda u: enc_lab2(xyz2lab(dev2xyz([u[0] ** A_G, u[1], u[2]]))),
                lambda c, x: x, 256, 4096)
    b2a = lut16(3, 3, 33, lambda c, x: x, lambda u: xyz2dev(lab2xyz(dec_lab2(u))), lambda c, x: x, 2, 1024)
    tags = [(b'desc', desc_v2('Test lut16 Lab')), (b'wtpt', xyz_tag(0.9505, 1.0, 1.089)),
            (b'A2B0', a2b), (b'B2A0', b2a)]
    return profile(0x02100000, b'mntr', b'RGB ', b'Lab ', tags)

def make_mft1():
    a2b = lut8(3, 3, 9, lambda c, x: x, lambda u: enc_lab4(xyz2lab(dev2xyz(u))), lambda c, x: x)
    b2a = lut8(3, 3, 17, lambda c, x: x, lambda u: xyz2dev(lab2xyz(dec_lab4(u))), lambda c, x: x)
    tags = [(b'desc', desc_v2('Test lut8 Lab')), (b'wtpt', xyz_tag(0.9642, 1.0, 0.8249)),
            (b'A2B0', a2b), (b'B2A0', b2a)]
    return profile(0x02100000, b'mntr', b'RGB ', b'Lab ', tags)

# ---------------------------------------------------------------- cases

def wr(name, data):
    with open(os.path.join(OUT, name), 'wb') as f:
        f.write(data)

wr('lut_lab_v4.icc', make_lab_v4())
wr('lut_xyz_v4.icc', make_xyz_v4())
wr('lut_mft2.icc', make_mft2())
wr('lut_mft1.icc', make_mft1())

def prof_path(p):
    return p if os.path.isabs(p) else os.path.join(OUT, p)

def run(src, dst, intent, flags, intype, outtype, data, n):
    a = open(prof_path(src), 'rb').read()
    b = open(prof_path(dst), 'rb').read()
    hs = lc.cmsOpenProfileFromMem(a, len(a))
    hd = lc.cmsOpenProfileFromMem(b, len(b))
    assert hs and hd, (src, dst)
    xf = lc.cmsCreateTransform(hs, intype, hd, outtype, intent, flags)
    assert xf, (src, dst, intent)
    osz = {TYPE_RGB_8: 3, TYPE_RGB_16: 6, TYPE_GRAY_8: 1, TYPE_GRAY_16: 2}[outtype] * n
    out = ctypes.create_string_buffer(osz)
    lc.cmsDoTransform(xf, data, out, n)
    lc.cmsDeleteTransform(xf)
    lc.cmsCloseProfile(hs)
    lc.cmsCloseProfile(hd)
    return out.raw

random.seed(7)
grid = [min(255, i * 15) for i in range(18)]
RGB8 = bytes(v for r in grid for g in grid for b in grid for v in (r, g, b))
RGB8 += bytes(random.randrange(256) for _ in range(3 * 30000))
N8 = len(RGB8) // 3
g16 = [min(65535, i * 4369) for i in range(16)]
RGB16 = b''.join(struct.pack('<3H', r, g, b) for r in g16 for g in g16 for b in g16)
RGB16 += b''.join(struct.pack('<H', random.randrange(65536)) for _ in range(3 * 30000))
N16 = len(RGB16) // 6
GRAY8 = bytes(range(256))
GRAY16 = b''.join(struct.pack('<H', v) for v in list(range(0, 65536, 7)) + [65535])
CMYK8 = bytes(v for c in range(0, 256, 17) for m in range(0, 256, 17) for y in range(0, 256, 51)
              for k in range(0, 256, 51) for v in (c, m, y, k))
CMYK8 += bytes(random.randrange(256) for _ in range(4 * 20000))

B = lambda n: 'builtin_%s.icc' % n
cases = []
def add(src, dst, intent=1, bpc=False, kinds=('rgb8', 'rgb16')):
    for k in kinds:
        cases.append((src, dst, intent, bpc, k))

# matrix / TRC
add(B('srgb'), B('p3'))
add(B('p3'), B('srgb'))
add(B('adobe'), B('srgb'))
add(B('prophoto'), B('srgb'))
add(B('rec2020'), B('p3'))
add(B('linear'), B('srgb'))
add(B('srgb'), B('prophoto'), 0)
add(B('p3'), B('adobe'), 3)
add(SYS + '/colord/ProPhotoRGB.icc', B('srgb'))
add(SYS + '/colord/AdobeRGB1998.icc', B('p3'))
add(SYS + '/ghostscript/srgb.icc', B('rec2020'))
add(SYS + '/colord/Rec709.icc', B('srgb'))
add(SYS + '/LStar-RGB.icc', B('srgb'))
add(SYS + '/colord/WideGamutRGB.icc', SYS + '/sRGB.icc')
add(B('srgb'), SYS + '/colord/BestRGB.icc', 1, True)
add(SYS + '/compatibleWithAdobeRGB1998.icc', B('srgb'), 3)
# LUT based
add('lut_lab_v4.icc', B('srgb'))
add(B('srgb'), 'lut_lab_v4.icc')
add('lut_lab_v4.icc', 'lut_lab_v4.icc')
add('lut_xyz_v4.icc', B('p3'))
add(B('p3'), 'lut_xyz_v4.icc', 0)
add('lut_mft2.icc', B('srgb'))
add(B('adobe'), 'lut_mft2.icc')
add('lut_mft1.icc', B('srgb'))
add(B('srgb'), 'lut_mft1.icc')
add('lut_mft2.icc', 'lut_xyz_v4.icc')
add('lut_lab_v4.icc', B('srgb'), 3)
# gray
for g in (SYS + '/Gray.icc', SYS + '/ghostscript/sgray.icc', SYS + '/Gray-CIE_L.icc'):
    add(g, B('srgb'), 1, False, ('gray8', 'gray16'))
add(B('p3'), SYS + '/ghostscript/sgray.icc', 1, False, ('rgb2gray8',))
# CMYK
add(SYS + '/colord/FOGRA39L_coated.icc', B('srgb'), 1, False, ('cmyk8',))
add(SYS + '/colord/FOGRA39L_coated.icc', B('adobe'), 0, False, ('cmyk8',))
add(SYS + '/colord/SWOP_TR005_coated_5.icc', B('srgb'), 1, True, ('cmyk8',))
add(SYS + '/ghostscript/default_cmyk.icc', B('srgb'), 1, False, ('cmyk8',))
add(SYS + '/ghostscript/ps_cmyk.icc', B('p3'), 1, False, ('cmyk8',))

lines = []
for i, (src, dst, intent, bpc, kind) in enumerate(cases):
    flags = BPC_FLAG if bpc else 0
    if kind == 'rgb8':
        inp, n, it, ot = RGB8, N8, TYPE_RGB_8, TYPE_RGB_8
    elif kind == 'rgb16':
        inp, n, it, ot = RGB16, N16, TYPE_RGB_16, TYPE_RGB_16
    elif kind == 'gray8':
        inp, n, it, ot = GRAY8, len(GRAY8), TYPE_GRAY_8, TYPE_RGB_8
    elif kind == 'gray16':
        inp, n, it, ot = GRAY16, len(GRAY16) // 2, TYPE_GRAY_16, TYPE_RGB_16
    elif kind == 'rgb2gray8':
        inp, n, it, ot = RGB8, N8, TYPE_RGB_8, TYPE_GRAY_8
    else:
        inp, n, it, ot = CMYK8, len(CMYK8) // 4, TYPE_CMYK_8, TYPE_RGB_8
    out = run(src, dst, intent, flags, it, ot, inp, n)
    exact = run(src, dst, intent, flags | NOOPT_FLAG, it, ot, inp, n)
    wr('case%03d.in' % i, inp)
    wr('case%03d.out' % i, out)
    wr('case%03d.ex' % i, exact)
    lines.append('%d|%s|%s|%d|%d|%s|%d' % (i, prof_path(src), prof_path(dst), intent, int(bpc), kind, n))
with open(os.path.join(OUT, 'cases.txt'), 'w') as f:
    f.write('\n'.join(lines) + '\n')
print('wrote %d cases to %s' % (len(cases), OUT))
