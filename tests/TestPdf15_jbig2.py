#!/usr/bin/env python3
"""FMXPaint pdf15: writes small JBIG2 test files with a JBIG2 encoder written
from ITU-T T.88 (MQ coder of Annex E, integer coding of Annex A, generic,
refinement, text, symbol dictionary, pattern dictionary and halftone
segments) for TestPdf15, together with the bitmap each file should decode
to (PBM). MMR data comes from Pillow's Group 4 TIFF writer.

usage: TestPdf15_jbig2.py <outdir>      (writes <name>.jb2, <name>.pbm, manifest.txt)
MIT licence, part of FMXPaint.
"""
import sys, os, io, random, struct

QE = [(0x5601,1,1,1),(0x3401,2,6,0),(0x1801,3,9,0),(0x0AC1,4,12,0),(0x0521,5,29,0),(0x0221,38,33,0),
(0x5601,7,6,1),(0x5401,8,14,0),(0x4801,9,14,0),(0x3801,10,14,0),(0x3001,11,17,0),(0x2401,12,18,0),
(0x1C01,13,20,0),(0x1601,29,21,0),(0x5601,15,14,1),(0x5401,16,14,0),(0x5101,17,15,0),(0x4801,18,16,0),
(0x3801,19,17,0),(0x3401,20,18,0),(0x3001,21,19,0),(0x2801,22,19,0),(0x2401,23,20,0),(0x2201,24,21,0),
(0x1C01,25,22,0),(0x1801,26,23,0),(0x1601,27,24,0),(0x1401,28,25,0),(0x1201,29,26,0),(0x1101,30,27,0),
(0x0AC1,31,28,0),(0x09C1,32,29,0),(0x08A1,33,30,0),(0x0521,34,31,0),(0x0441,35,32,0),(0x02A1,36,33,0),
(0x0221,37,34,0),(0x0141,38,35,0),(0x0111,39,36,0),(0x0085,40,37,0),(0x0049,41,38,0),(0x0025,42,39,0),
(0x0015,43,40,0),(0x0009,44,41,0),(0x0005,45,42,0),(0x0001,45,43,0),(0x5601,46,46,0)]

class MQ:
    """T.88 E.2 encoder"""
    def __init__(self):
        self.A = 0x8000; self.C = 0; self.CT = 12
        self.buf = bytearray([0])     # buf[0] is the byte before the start
        self.cx = {}
    def ctx(self, name):
        return self.cx.setdefault(name, {})
    def encode(self, tab, cx, d):
        st = tab.get(cx, 0); i = st >> 1; mps = st & 1
        qe, nmps, nlps, sw = QE[i]
        if d == mps:
            self.A -= qe
            if (self.A & 0x8000) == 0:
                if self.A < qe: self.A = qe
                else: self.C += qe
                i = nmps; self.renorm()
            else:
                self.C += qe
        else:
            self.A -= qe
            if self.A < qe: self.C += qe
            else: self.A = qe
            if sw: mps = 1 - mps
            i = nlps; self.renorm()
        tab[cx] = (i << 1) | mps
    def renorm(self):
        while True:
            self.A = (self.A << 1) & 0xFFFF; self.C <<= 1; self.CT -= 1
            if self.CT == 0: self.byteout()
            if self.A & 0x8000: break
    def byteout(self):
        if self.buf[-1] == 0xFF:
            self.rblock(); return
        if self.C < 0x8000000:
            self.lblock(); return
        self.buf[-1] += 1
        if self.buf[-1] == 0xFF:
            self.C &= 0x7FFFFFF; self.rblock(); return
        self.lblock()
    def lblock(self):
        self.buf.append((self.C >> 19) & 0xFF); self.C &= 0x7FFFF; self.CT = 8
    def rblock(self):
        self.buf.append((self.C >> 20) & 0xFF); self.C &= 0xFFFFF; self.CT = 7
    def flush(self):
        t = self.C + self.A; self.C |= 0xFFFF
        if self.C >= t: self.C -= 0x8000
        self.C <<= self.CT; self.byteout(); self.C <<= self.CT; self.byteout()
        b = bytes(self.buf[1:])
        if b and b[-1] == 0xFF: b = b[:-1]
        return b + b'\xff\xac'
    # Annex A
    def integer(self, name, v):
        tab = self.ctx(name); prev = [1]
        def bit(b):
            self.encode(tab, prev[0], b)
            p = prev[0]
            prev[0] = (p << 1) | b if p < 256 else (((p << 1) | b) & 511) | 256
        def bits(v, n):
            for k in range(n - 1, -1, -1): bit((v >> k) & 1)
        if v is None:
            bit(1); bit(0); bits(0, 2); return
        bit(1 if v < 0 else 0); a = abs(v)
        if a < 4: bit(0); bits(a, 2)
        elif a < 20: bit(1); bit(0); bits(a - 4, 4)
        elif a < 84: bit(1); bit(1); bit(0); bits(a - 20, 6)
        elif a < 340: bit(1); bit(1); bit(1); bit(0); bits(a - 84, 8)
        elif a < 4436: bit(1); bit(1); bit(1); bit(1); bit(0); bits(a - 340, 12)
        else: bit(1); bit(1); bit(1); bit(1); bit(1); bits(a - 4436, 32)
    def iaid(self, v, n):
        tab = self.ctx('IAID'); prev = 1
        for k in range(n - 1, -1, -1):
            b = (v >> k) & 1; self.encode(tab, prev, b); prev = (prev << 1) | b

class Bm:
    def __init__(s, w, h, fill=0):
        s.w = w; s.h = h; s.d = [[fill] * w for _ in range(h)]
    def get(s, x, y):
        return s.d[y][x] if 0 <= x < s.w and 0 <= y < s.h else 0
    def copy(s):
        b = Bm(s.w, s.h); b.d = [r[:] for r in s.d]; return b

def compose(dst, src, x, y, op):
    for j in range(src.h):
        yy = y + j
        if not 0 <= yy < dst.h: continue
        for i in range(src.w):
            xx = x + i
            if not 0 <= xx < dst.w: continue
            a = dst.d[yy][xx]; b = src.d[j][i]
            dst.d[yy][xx] = [a | b, a & b, a ^ b, 1 - (a ^ b), b][op]

def ceil_log2(n):
    r = 0
    while (1 << r) < n: r += 1
    return r

# generic region templates, MSB first; 'A<k>' = adaptive pixel k
TPL = {0: ['A3', (-1, -2), (0, -2), (1, -2), 'A2', 'A1', (-2, -1), (-1, -1), (0, -1), (1, -1), (2, -1), 'A0',
           (-4, 0), (-3, 0), (-2, 0), (-1, 0)],
       1: [(-1, -2), (0, -2), (1, -2), (2, -2), (-2, -1), (-1, -1), (0, -1), (1, -1), (2, -1), 'A0', (-3, 0), (-2, 0), (-1, 0)],
       2: [(-1, -2), (0, -2), (1, -2), (-2, -1), (-1, -1), (0, -1), (1, -1), 'A0', (-2, 0), (-1, 0)],
       3: [(-3, -1), (-2, -1), (-1, -1), (0, -1), (1, -1), 'A0', (-4, 0), (-3, 0), (-2, 0), (-1, 0)]}
SLTP = [0x9B25, 0x0795, 0x00E5, 0x0195]
DEFAT = {0: [(3, -1), (-3, -1), (2, -2), (-2, -2)], 1: [(3, -1)], 2: [(2, -1)], 3: [(2, -1)]}

def enc_generic(mq, b, tpl, at, tpgdon=False, skip=None):
    tab = mq.ctx('GB')
    pts = [at[int(p[1])] if isinstance(p, str) else p for p in TPL[tpl]]
    ltp = 0
    for y in range(b.h):
        if tpgdon:
            prevrow = b.d[y - 1] if y > 0 else [0] * b.w
            l = 1 if b.d[y] == prevrow else 0
            mq.encode(tab, SLTP[tpl], l ^ ltp); ltp = l
            if l: continue
        for x in range(b.w):
            if skip is not None and skip.d[y][x]: continue
            c = 0
            for (dx, dy) in pts: c = (c << 1) | b.get(x + dx, y + dy)
            mq.encode(tab, c, b.d[y][x])

def enc_refine(mq, b, ref, tpl, at, dx, dy, tpgron=False):
    """contexts in the bit order of T.88 figures 12 / 13"""
    tab = mq.ctx('GR')
    if tpl == 0:
        cod = [(-1, 0), (1, -1), (0, -1), at[0]]
        rf = [(1, 1), (0, 1), (-1, 1), (1, 0), (0, 0), (-1, 0), (1, -1), (0, -1), at[1]]
        # LSB first lists: build value with bit k = list[k]
        sltp = 0x100
    else:
        cod = [(-1, 0), (1, -1), (0, -1), (-1, -1)]
        rf = [(1, 1), (0, 1), (1, 0), (0, 0), (-1, 0), (0, -1)]
        sltp = 0x080
    ltp = 0
    for y in range(b.h):
        def uniform(x):
            v = ref.get(x - dx, y - dy)
            for a in (-1, 0, 1):
                for c in (-1, 0, 1):
                    if ref.get(x - dx + c, y - dy + a) != v: return None
            return v
        if tpgron:
            l = 1
            for x in range(b.w):
                u = uniform(x)
                if u is not None and u != b.d[y][x]: l = 0; break
            mq.encode(tab, sltp, l ^ ltp); ltp = l
        for x in range(b.w):
            if ltp and uniform(x) is not None: continue
            c = 0; k = 0
            for (px, py) in cod: c |= b.get(x + px, y + py) << k; k += 1
            for (px, py) in rf: c |= ref.get(x + px - dx, y + py - dy) << k; k += 1
            mq.encode(tab, c, b.d[y][x])

def mmr(b):
    """T.6 data for bitmap b (1 = black) through Pillow's Group 4 writer"""
    from PIL import Image
    im = Image.new('1', (b.w, b.h), 0)
    px = im.load()
    for y in range(b.h):
        for x in range(b.w):
            if b.d[y][x]: px[x, y] = 255
    f = io.BytesIO()
    im.save(f, 'TIFF', compression='group4', tiffinfo={278: b.h})
    t = Image.open(io.BytesIO(f.getvalue()))
    offs = t.tag_v2[273]; cnts = t.tag_v2[279]
    assert len(offs) == 1
    return f.getvalue()[offs[0]:offs[0] + cnts[0]]

def seg(num, typ, data, refs=(), page=1):
    h = struct.pack('>I', num) + bytes([typ & 0x3F, (len(refs) << 5)])
    h += bytes(refs) + bytes([page]) + struct.pack('>I', len(data))
    return h + data

def region_info(w, h, x, y, op=0):
    return struct.pack('>IIiiB', w, h, x, y, op)

def page_info(w, h, default=0, op=0, override=False, striped=0):
    fl = (default << 2) | (op << 3) | (0x40 if override else 0)
    st = (0x8000 | striped) if striped else 0
    return struct.pack('>IIIIBH', w, h, 0, 0, fl, st)

def at_bytes(at):
    return b''.join(struct.pack('bb', x, y) for x, y in at)

def file_bytes(segs):
    return b'\x97JB2\r\n\x1a\n' + bytes([1]) + struct.pack('>I', 1) + b''.join(segs)

def write_pbm(path, b):
    rb = (b.w + 7) // 8
    out = bytearray(b'P4\n%d %d\n' % (b.w, b.h))
    for y in range(b.h):
        row = bytearray(rb)
        for x in range(b.w):
            if b.d[y][x]: row[x >> 3] |= 0x80 >> (x & 7)
        out += row
    open(path, 'wb').write(out)


# ---------------------------------------------------------------- Huffman (Annex B)

class BitW:
    def __init__(s): s.b = bytearray(); s.n = 0
    def bit(s, v):
        if s.n % 8 == 0: s.b.append(0)
        if v: s.b[-1] |= 0x80 >> (s.n % 8)
        s.n += 1
    def bits(s, v, k):
        for i in range(k - 1, -1, -1): s.bit((v >> i) & 1)
    def align(s): s.n = (s.n + 7) // 8 * 8
    def raw(s, data): s.align(); s.b += data; s.n += 8 * len(data)

# (low, prefix length, range length, kind) kind: '', 'lower', 'oob'
STD = {
 1: [(0, 1, 4, ''), (16, 2, 8, ''), (272, 3, 16, ''), (65808, 3, 32, '')],
 2: [(0, 1, 0, ''), (1, 2, 0, ''), (2, 3, 0, ''), (3, 4, 3, ''), (11, 5, 6, ''), (75, 6, 32, ''), (0, 6, 0, 'oob')],
 4: [(1, 1, 0, ''), (2, 2, 0, ''), (3, 3, 0, ''), (4, 4, 3, ''), (12, 5, 6, ''), (76, 5, 32, '')],
 6: [(-2048, 5, 10, ''), (-1024, 4, 9, ''), (-512, 4, 8, ''), (-256, 4, 7, ''), (-128, 5, 6, ''), (-64, 5, 5, ''),
     (-32, 4, 5, ''), (0, 2, 7, ''), (128, 3, 7, ''), (256, 3, 8, ''), (512, 4, 9, ''), (1024, 4, 10, ''),
     (-2049, 6, 32, 'lower'), (2048, 6, 32, '')],
 8: [(-15, 8, 3, ''), (-7, 9, 1, ''), (-5, 8, 1, ''), (-3, 9, 0, ''), (-2, 7, 0, ''), (-1, 4, 0, ''), (0, 2, 1, ''),
     (2, 5, 0, ''), (3, 6, 0, ''), (4, 3, 4, ''), (20, 6, 1, ''), (22, 4, 4, ''), (38, 4, 5, ''), (70, 5, 6, ''),
     (134, 5, 7, ''), (262, 6, 7, ''), (390, 7, 8, ''), (646, 6, 10, ''), (-16, 9, 32, 'lower'), (1670, 9, 32, ''), (0, 2, 0, 'oob')],
 11: [(1, 1, 0, ''), (2, 2, 1, ''), (4, 4, 0, ''), (5, 4, 1, ''), (7, 5, 1, ''), (9, 5, 2, ''), (13, 6, 2, ''),
      (17, 7, 2, ''), (21, 7, 3, ''), (29, 7, 4, ''), (45, 7, 5, ''), (77, 7, 6, ''), (141, 7, 32, '')],
}

def assign(lines):
    """B.3, codes in line order"""
    mx = max(l[1] for l in lines); hist = [0] * (mx + 1)
    for l in lines: hist[l[1]] += 1
    hist[0] = 0; codes = [None] * len(lines); first = 0
    for ln in range(1, mx + 1):
        first = (first + hist[ln - 1]) << 1; c = first
        for i, l in enumerate(lines):
            if l[1] == ln: codes[i] = c; c += 1
    return codes

class HTab:
    def __init__(s, lines):
        s.lines = lines; s.codes = assign(lines)
    def put(s, w, v):
        for i, (lo, pl, rl, kind) in enumerate(s.lines):
            if pl == 0: continue
            if v is None:
                if kind == 'oob': w.bits(s.codes[i], pl); return
                continue
            if kind == 'oob': continue
            if kind == 'lower':
                if v <= lo: w.bits(s.codes[i], pl); w.bits(lo - v, rl); return
            elif rl == 32 and i == max(j for j, l in enumerate(s.lines) if l[3] == '' ) and v >= lo:
                w.bits(s.codes[i], pl); w.bits(v - lo, rl); return
            elif lo <= v < lo + (1 << rl):
                w.bits(s.codes[i], pl); w.bits(v - lo, rl); return
        raise ValueError('value %r not in table' % (v,))

# ---------------------------------------------------------------- test images

def shapes(w, h, seed):
    r = random.Random(seed); b = Bm(w, h)
    for _ in range(12):
        x0 = r.randrange(w); y0 = r.randrange(h); rw = r.randrange(3, w // 3); rh = r.randrange(3, h // 3)
        kind = r.randrange(3)
        for y in range(max(0, y0), min(h, y0 + rh)):
            for x in range(max(0, x0), min(w, x0 + rw)):
                if kind == 0: b.d[y][x] = 1
                elif kind == 1: b.d[y][x] ^= 1
                elif ((x - x0) * (x - x0) * rh * rh + (y - y0) * (y - y0) * rw * rw) < (rw * rw * rh * rh) // 4: b.d[y][x] = 1
    for y in range(h):              # a few noisy rows and repeated rows
        if y % 17 == 5:
            b.d[y] = [r.randrange(2) for _ in range(w)]
        if y % 23 == 7 and y > 0:
            b.d[y] = b.d[y - 1][:]
    return b

def glyph(seed, w, h):
    r = random.Random(seed); g = Bm(w, h)
    for y in range(h):
        for x in range(w):
            if (x in (0, w - 1) or y in (0, h - 1) or r.random() < 0.3) and r.random() < 0.8: g.d[y][x] = 1
    return g

def make(out):
    man = []
    def emit(name, segs, truth, kind='file'):
        open(os.path.join(out, name + '.jb2'), 'wb').write(file_bytes(segs))
        write_pbm(os.path.join(out, name + '.pbm'), truth)
        man.append(name)

    # generic regions: every template, default and moved AT pixels, TPGDON
    for tpl in range(4):
        for tp in (False, True):
            for moved in (False, True):
                b = shapes(97, 61, 10 + tpl)
                at = DEFAT[tpl]
                if moved:
                    at = [(-5, -3), (4, -2), (-7, -1), (1, -4)][:len(at)] if tpl == 0 else [(-6, -2)]
                mq = MQ(); enc_generic(mq, b, tpl, at, tp)
                data = region_info(b.w, b.h, 0, 0) + bytes([(tpl << 1) | (8 if tp else 0)]) + at_bytes(at) + mq.flush()
                emit('gen_t%d%s%s' % (tpl, 'p' if tp else '', 'a' if moved else ''),
                     [seg(0, 48, page_info(b.w, b.h)), seg(1, 38, data), seg(2, 49, b''), seg(3, 51, b'', page=0)], b)

    # MMR generic region placed on a larger page, page default 1 with XOR
    b = shapes(150, 70, 3)
    data = region_info(b.w, b.h, 10, 7, 2) + bytes([1]) + mmr(b)
    page = Bm(180, 90, 1); compose(page, b, 10, 7, 2)
    emit('gen_mmr', [seg(0, 48, page_info(180, 90, 1, 0, True)), seg(1, 38, data), seg(2, 49, b''), seg(3, 51, b'', page=0)], page)

    # two regions with the page operators, unknown page height with stripes
    b1 = shapes(60, 40, 4); b2 = shapes(60, 40, 5)
    page = Bm(80, 70)
    segs = [seg(0, 48, page_info(80, 0xFFFFFFFF, 0, 0, True, 40))]
    mq = MQ(); enc_generic(mq, b1, 1, DEFAT[1])
    segs.append(seg(1, 38, region_info(60, 40, 0, 0, 0) + bytes([2]) + at_bytes(DEFAT[1]) + mq.flush()))
    compose(page, b1, 0, 0, 0)
    segs.append(seg(2, 50, struct.pack('>I', 39)))
    mq = MQ(); enc_generic(mq, b2, 2, DEFAT[2])
    segs.append(seg(3, 38, region_info(60, 40, 20, 30, 3) + bytes([4]) + at_bytes(DEFAT[2]) + mq.flush()))
    compose(page, b2, 20, 30, 3)
    segs.append(seg(4, 50, struct.pack('>I', 69)))
    segs += [seg(5, 49, b''), seg(6, 51, b'', page=0)]
    emit('gen_stripes', segs, page)

    # refinement: an intermediate generic region refined (templates 0 and 1, TPGRON)
    for rt in (0, 1):
        for tp in (False, True):
            ref = shapes(70, 50, 6)
            tgt = ref.copy()
            r = random.Random(7)
            for _ in range(60):
                tgt.d[r.randrange(50)][r.randrange(70)] ^= 1
            mq = MQ(); enc_generic(mq, ref, 0, DEFAT[0])
            s1 = seg(1, 36, region_info(70, 50, 5, 5) + bytes([0]) + at_bytes(DEFAT[0]) + mq.flush())
            rat = [(-1, -1), (-1, -1)]
            mq = MQ(); enc_refine(mq, tgt, ref, rt, rat, 0, 0, tp)
            d = region_info(70, 50, 5, 5, 4) + bytes([rt | (2 if tp else 0)]) + (at_bytes(rat) if rt == 0 else b'') + mq.flush()
            s2 = seg(2, 42, d, refs=(1,))
            page = Bm(80, 60); compose(page, tgt, 5, 5, 4)
            emit('ref_t%d%s' % (rt, 'p' if tp else ''), [seg(0, 48, page_info(80, 60)), s1, s2, seg(3, 49, b''), seg(4, 51, b'', page=0)], page)

    # refinement of the page itself (no referred segment)
    base = shapes(64, 48, 8); tgt = base.copy()
    for y in range(10, 30):
        for x in range(10, 40): tgt.d[y][x] ^= 1 if (x + y) % 5 == 0 else 0
    mq = MQ(); enc_generic(mq, base, 0, DEFAT[0])
    s1 = seg(1, 38, region_info(64, 48, 0, 0) + bytes([0]) + at_bytes(DEFAT[0]) + mq.flush())
    sub = Bm(40, 30); compose(sub, base, -8, -6, 4)
    tsub = Bm(40, 30); compose(tsub, tgt, -8, -6, 4)
    mq = MQ(); enc_refine(mq, tsub, sub, 1, None, 0, 0, False)
    s2 = seg(2, 42, region_info(40, 30, 8, 6, 4) + bytes([1]) + mq.flush())
    page = base.copy(); compose(page, tsub, 8, 6, 4)
    emit('ref_page', [seg(0, 48, page_info(64, 48, 0, 0, True)), s1, s2, seg(3, 49, b''), seg(4, 51, b'', page=0)], page)

    # symbol dictionary + text regions: corners, transposed, strips, operators, refinement
    glyphs = [glyph(100 + i, 5 + i % 4, 6 + (i * 3) % 5) for i in range(9)]
    def symdict(num, syms, tpl=0):
        mq = MQ(); at = DEFAT[tpl]
        order = sorted(range(len(syms)), key=lambda i: syms[i].h)
        curh = 0; k = 0; newsyms = []
        while k < len(order):
            h = syms[order[k]].h
            mq.integer('IADH', h - curh); curh = h; curw = 0
            while k < len(order) and syms[order[k]].h == h:
                s = syms[order[k]]; mq.integer('IADW', s.w - curw); curw = s.w
                enc_generic(mq, s, tpl, at); newsyms.append(s); k += 1
            mq.integer('IADW', None)
        mq.integer('IAEX', 0); mq.integer('IAEX', len(syms))
        d = struct.pack('>H', tpl << 10) + at_bytes(at) + struct.pack('>II', len(syms), len(syms)) + mq.flush()
        return seg(num, 0, d), newsyms
    sd, dsyms = symdict(1, glyphs)
    def textregion(num, w, h, inst, corner=1, transposed=False, logstrip=0, op=0, dsoff=0, defpix=0,
                   refine=False, rtpl=1):
        """inst: (symbol, left, top[, refined bitmap]) in the order to code"""
        mq = MQ(); strips = 1 << logstrip; n = len(dsyms); cl = ceil_log2(n)
        res = Bm(w, h, defpix)
        # group by strip of the T coordinate
        def tcoord(sym, left, top):
            if not transposed: return top if corner & 1 else top + sym.h - 1
            return left + sym.w - 1 if corner & 2 else left
        def scoord(left, top):
            return top if transposed else left
        items = []
        for it in inst:
            s = dsyms[it[0]]; bm = it[3] if len(it) > 3 else None
            shown = bm if bm is not None else s
            t = tcoord(shown, it[1], it[2]); items.append((t // strips, scoord(it[1], it[2]), t, it[0], bm))
        items.sort(key=lambda v: (v[0], v[1]))
        stript = 0; firsts = 0
        mq.integer('IADT', 0)
        i = 0
        while i < len(items):
            st = items[i][0]
            mq.integer('IADT', st - stript); stript = st
            mq.integer('IAFS', items[i][1] - firsts); firsts = items[i][1]; curs = firsts
            first = True
            while i < len(items) and items[i][0] == st:
                _, s, t, sid, rbm = items[i]
                if not first:
                    mq.integer('IADS', s - curs - dsoff); curs = s
                first = False
                if strips > 1: mq.integer('IAIT', t - st * strips)
                mq.iaid(sid, cl)
                sym = dsyms[sid]
                if refine:
                    if rbm is not None:
                        mq.integer('IARI', 1)
                        rdw = rbm.w - sym.w; rdh = rbm.h - sym.h
                        for nm, v in (('IARDW', rdw), ('IARDH', rdh), ('IARDX', 0), ('IARDY', 0)): mq.integer(nm, v)
                        enc_refine(mq, rbm, sym, rtpl, [(-1, -1), (-1, -1)], rdw // 2, rdh // 2)
                        sym = rbm
                    else:
                        mq.integer('IARI', 0)
                if not transposed:
                    x = curs; y = t if corner & 1 else t - sym.h + 1
                    curs += sym.w - 1
                else:
                    y = curs; x = t - sym.w + 1 if corner & 2 else t
                    curs += sym.h - 1
                compose(res, sym, x, y, op)
                i += 1
            mq.integer('IADS', None)
        fl = (2 if refine else 0) | (logstrip << 2) | (corner << 4) | (0x40 if transposed else 0) | (op << 7) | (defpix << 9) | ((dsoff & 31) << 10) | (rtpl << 15 if refine else 0)
        d = region_info(w, h, 0, 0) + struct.pack('>H', fl)
        if refine and rtpl == 0: d += at_bytes([(-1, -1), (-1, -1)])
        d += struct.pack('>I', len(inst)) + mq.flush()
        return seg(num, 6, d, refs=(1,)), res
    r = random.Random(9)
    for name, kw in [('txt_tl', dict(corner=1)), ('txt_bl', dict(corner=0)), ('txt_br', dict(corner=2)),
                     ('txt_tr', dict(corner=3, op=2)), ('txt_tp', dict(corner=1, transposed=True)),
                     ('txt_tpbr', dict(corner=2, transposed=True, op=1, defpix=1)),
                     ('txt_strip', dict(corner=1, logstrip=2, dsoff=-2)),
                     ('txt_xnor', dict(corner=0, op=3, logstrip=1)),
                     ('txt_ref', dict(corner=1, refine=True)), ('txt_ref0', dict(corner=1, refine=True, rtpl=0))]:
        inst = []
        for k in range(40):
            sid = r.randrange(len(dsyms)); x = r.randrange(0, 110); y = r.randrange(0, 70)
            if kw.get('refine') and k % 3 == 0:
                g = dsyms[sid].copy()
                g2 = Bm(g.w + 1, g.h + 2); compose(g2, g, 0, 1, 0)
                g2.d[0][0] ^= 1; g2.d[-1][-1] ^= 1
                inst.append((sid, x, y, g2))
            else:
                inst.append((sid, x, y))
        tr, res = textregion(2, 120, 80, inst, **kw)
        page = Bm(120, 80); compose(page, res, 0, 0, 0)
        emit(name, [seg(0, 48, page_info(120, 80)), sd, tr, seg(3, 49, b''), seg(4, 51, b'', page=0)], page)

    # pattern dictionary + halftone region (arithmetic and MMR, skipping, a rotated grid)
    pw, ph = 4, 4
    pats = []
    for v in range(17):
        p = Bm(pw, ph); order = [(0,0),(2,2),(2,0),(0,2),(1,1),(3,3),(3,1),(1,3),(1,0),(3,2),(3,0),(1,2),(0,1),(2,3),(2,1),(0,3)]
        for k in range(v):
            if k < 16: p.d[order[k][1]][order[k][0]] = 1
        pats.append(p)
    for name, mmrflag, tpl, skipflag, gx, gy, rx, ry, gw, gh, op in [
            ('ht_arith', False, 0, False, 0, 0, 1024, 0, 24, 16, 0),
            ('ht_t1', False, 1, False, 256, 512, 1024, 0, 24, 16, 2),
            ('ht_mmr', True, 0, False, 0, 0, 1024, 0, 24, 16, 0),
            ('ht_rot', False, 2, True, -3000, 2000, 900, 400, 30, 26, 0),
            ('ht_rotm', True, 0, False, 1000, -1000, 950, 300, 28, 22, 0)]:
        coll = Bm(pw * len(pats), ph)
        for i, p in enumerate(pats): compose(coll, p, i * pw, 0, 4)
        if mmrflag:
            pd = bytes([1, pw, ph]) + struct.pack('>I', len(pats) - 1) + mmr(coll)
        else:
            mq = MQ(); enc_generic(mq, coll, tpl, [(-pw, 0), (-3, -1), (2, -2), (-2, -2)])
            pd = bytes([tpl << 1, pw, ph]) + struct.pack('>I', len(pats) - 1) + mq.flush()
        rw, rh = 96, 64
        gray = [[(x * 3 + y * 2) * 17 // (gw * 3 + gh * 2) % 17 for x in range(gw)] for y in range(gh)]
        bits = ceil_log2(len(pats))
        def cell(m, n):
            return ((gx + m * ry + n * rx) >> 8, (gy + m * rx - n * ry) >> 8)
        skip = None
        if skipflag:
            skip = Bm(gw, gh)
            for m in range(gh):
                for n in range(gw):
                    x, y = cell(m, n)
                    if x + pw <= 0 or x >= rw or y + ph <= 0 or y >= rh: skip.d[m][n] = 1
        planes = []
        for j in range(bits):
            pl = Bm(gw, gh)
            for m in range(gh):
                for n in range(gw):
                    v = gray[m][n]; g = v ^ (v >> 1); pl.d[m][n] = (g >> j) & 1
                    if skip is not None and skip.d[m][n]: pl.d[m][n] = 0
            planes.append(pl)
        hat = [(3 if tpl <= 1 else 2, -1), (-3, -1), (2, -2), (-2, -2)]
        if mmrflag:
            hdata = b''.join(mmr(planes[j]) for j in range(bits - 1, -1, -1))
        else:
            mq = MQ()
            for j in range(bits - 1, -1, -1): enc_generic(mq, planes[j], tpl, hat, False, skip)
            hdata = mq.flush()
        fl = (1 if mmrflag else 0) | (tpl << 1) | (8 if skipflag else 0) | (op << 4)
        hd = region_info(rw, rh, 2, 3) + bytes([fl]) + struct.pack('>IIiiHH', gw, gh, gx, gy, rx & 0xFFFF, ry & 0xFFFF) + hdata
        reg = Bm(rw, rh)
        for m in range(gh):
            for n in range(gw):
                if skip is not None and skip.d[m][n]: continue
                x, y = cell(m, n); compose(reg, pats[gray[m][n]], x, y, op)
        page = Bm(100, 70); compose(page, reg, 2, 3, 0)
        emit(name, [seg(0, 48, page_info(100, 70)), seg(1, 16, pd), seg(2, 22, hd, refs=(1,)), seg(3, 49, b''), seg(4, 51, b'', page=0)], page)

    # Huffman: symbol dictionary (standard tables, uncompressed and MMR height
    # classes) and text region (symbol ID table, standard and custom tables)
    for name, use_mmr in (('huf_raw', False), ('huf_mmr', True)):
        w = BitW(); tdh = HTab(STD[4]); tdw = HTab(STD[2]); tbm = HTab(STD[1])
        order = sorted(range(len(glyphs)), key=lambda i: (glyphs[i].h, glyphs[i].w))
        curh = 0; k = 0; hsyms = []
        while k < len(order):
            h = glyphs[order[k]].h; tdh.put(w, h - curh); curh = h; curw = 0; cls = []
            while k < len(order) and glyphs[order[k]].h == h:
                g = glyphs[order[k]]; tdw.put(w, g.w - curw); curw = g.w; cls.append(g); k += 1
            tdw.put(w, None)
            tot = sum(g.w for g in cls); coll = Bm(tot, h); x = 0
            for g in cls: compose(coll, g, x, 0, 4); x += g.w
            if use_mmr:
                data = mmr(coll); tbm.put(w, len(data)); w.raw(data)
            else:
                tbm.put(w, 0); w.align()
                for y in range(h):
                    for x in range(tot): w.bit(coll.d[y][x])
                    w.align()
            hsyms += cls
        t1 = HTab(STD[1]); t1.put(w, 0); t1.put(w, len(glyphs))
        d = struct.pack('>H', 1) + struct.pack('>II', len(glyphs), len(glyphs)) + bytes(w.b)
        hsd = seg(1, 0, d)
        # a custom table for the first S coordinates: B.2 coding
        lines = [(0, 2, 5, ''), (32, 2, 6, ''), (96, 3, 7, ''), (-1, 3, 32, 'lower'), (224, 3, 32, '')]
        tw = BitW(); psb, rsb = 3, 3
        for lo, pl, rl, kd in lines[:3]: tw.bits(pl, psb); tw.bits(rl, rsb)
        tw.bits(lines[3][1], psb); tw.bits(lines[4][1], psb)
        tseg = seg(2, 53, bytes([((psb - 1) << 1) | ((rsb - 1) << 4)]) + struct.pack('>ii', 0, 224) + bytes(tw.b) + bytes(4))
        tfs = HTab(lines); tds = HTab(STD[8])
        n = len(hsyms); cl = max(1, ceil_log2(n))
        w = BitW()
        rl = [0] * 35; rl[cl] = 1
        for v in rl: w.bits(v, 4)
        rt = HTab([(i, rl[i], 0, '') for i in range(35)])
        for i in range(n): rt.put(w, cl)
        w.align()
        sid = HTab([(i, cl, 0, '') for i in range(n)])
        r = random.Random(11); res = Bm(120, 80); inst = []
        for k in range(30): inst.append((r.randrange(n), r.randrange(0, 100), r.randrange(0, 60)))
        strips = 2
        items = sorted([(y // strips, x, y, i) for (i, x, y) in inst])
        firsts = 0; i = 0
        # STRIPT starts at -DT * SBSTRIPS; table B.11 has no zero: start one strip up
        tdtab = HTab(STD[11]); stript = -1; tdtab.put(w, 1)
        while i < len(items):
            st = items[i][0]
            tdtab.put(w, st - stript); stript = st
            tfs.put(w, items[i][1] - firsts); firsts = items[i][1]; curs = firsts; first = True
            while i < len(items) and items[i][0] == st:
                _, x, y, si = items[i]
                if not first: tds.put(w, x - curs); curs = x
                first = False
                w.bits(y - st * strips, 1)
                sid.put(w, si)
                compose(res, hsyms[si], curs, y, 0); curs += hsyms[si].w - 1; i += 1
            tds.put(w, None)
        fl = 1 | (1 << 2) | (1 << 4)
        hfl = 3 | (0 << 2) | (0 << 4)
        d = region_info(120, 80, 0, 0) + struct.pack('>HH', fl, hfl) + struct.pack('>I', len(inst)) + bytes(w.b)
        tr = seg(3, 6, d, refs=(1, 2))
        page = Bm(120, 80); compose(page, res, 0, 0, 0)
        emit(name, [seg(0, 48, page_info(120, 80)), hsd, tseg, tr, seg(4, 49, b''), seg(5, 51, b'', page=0)], page)

    open(os.path.join(out, 'manifest.txt'), 'w').write('\n'.join(man) + '\n')

if __name__ == '__main__':
    os.makedirs(sys.argv[1], exist_ok=True)
    make(sys.argv[1])
