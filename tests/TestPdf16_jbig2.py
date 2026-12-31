#!/usr/bin/env python3
"""FMXPaint pdf16: JBIG2 test files for refinement inside Huffman-coded text
regions and symbol dictionaries (T.88 6.4.11 with SBHUFF = 1, 6.5.8.2 with
SDHUFF = 1), written with the T.88 encoder of TestPdf15_jbig2.py, together
with the bitmap each file should decode to (PBM).

Each refinement bitmap is arithmetic coded on its own (a fresh MQ coder
started at a byte boundary, BMSIZE bytes long, FF AC terminated), with the
refinement contexts kept across the region / dictionary, as T.88 and
pdfium do.

usage: TestPdf16_jbig2.py <outdir>      (writes <name>.jb2, <name>.pbm, manifest.txt)
MIT licence, part of FMXPaint.
"""
import sys, os, random, struct
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from TestPdf15_jbig2 import (MQ, Bm, BitW, HTab, STD, compose, ceil_log2, enc_refine, seg,
                             region_info, page_info, at_bytes, file_bytes, write_pbm, glyph, mmr)

# the standard tables used here that TestPdf15_jbig2 does not list
STD = dict(STD)
STD[14] = [(-2, 3, 0, ''), (-1, 3, 0, ''), (0, 1, 0, ''), (1, 3, 0, ''), (2, 3, 0, '')]
STD[15] = [(-24, 7, 4, ''), (-8, 6, 2, ''), (-4, 5, 1, ''), (-2, 4, 0, ''), (-1, 3, 0, ''), (0, 1, 0, ''),
           (1, 3, 0, ''), (2, 4, 0, ''), (3, 5, 1, ''), (5, 6, 2, ''), (9, 7, 4, ''),
           (-25, 7, 32, 'lower'), (25, 7, 32, '')]
STD[3] = [(-256, 8, 8, ''), (0, 1, 0, ''), (1, 2, 0, ''), (2, 3, 0, ''), (3, 4, 3, ''), (11, 5, 6, ''),
          (-257, 8, 32, 'lower'), (75, 7, 32, ''), (0, 6, 0, 'oob')]
STD[5] = [(-255, 7, 8, ''), (1, 1, 0, ''), (2, 2, 0, ''), (3, 3, 0, ''), (4, 4, 3, ''), (12, 5, 6, ''),
          (-256, 7, 32, 'lower'), (76, 6, 32, '')]
RAT = [(-1, -1), (-1, -1)]


def refine_chunk(gr, tgt, ref, tpl, at, dx, dy):
    """one refinement bitmap: a fresh MQ coder sharing the GR contexts"""
    mq = MQ(); mq.cx['GR'] = gr
    enc_refine(mq, tgt, ref, tpl, at, dx, dy)
    return mq.flush()


def custom_table(lines, psb=5, rsb=5, low=None, high=None):
    """a Tables segment (7.4.13) for B.2-style lines (lo, preflen, rangelen,
    kind); the last two lines are the lower and upper range lines"""
    body = lines[:-2]; lo_l = lines[-2]; up_l = lines[-1]
    w = BitW()
    for lo, pl, rl, kd in body: w.bits(pl, psb); w.bits(rl, rsb)
    w.bits(lo_l[1], psb); w.bits(up_l[1], psb)
    oob = any(l[3] == 'oob' for l in lines)
    fl = (1 if oob else 0) | ((psb - 1) << 1) | ((rsb - 1) << 4)
    return bytes([fl]) + struct.pack('>ii', body[0][0], up_l[0]) + bytes(w.b)


def huff_sd_plain(syms):
    """an uncompressed Huffman symbol dictionary of syms (no refinement)"""
    w = BitW(); tdh = HTab(STD[4]); tdw = HTab(STD[2]); tbm = HTab(STD[1])
    order = sorted(range(len(syms)), key=lambda i: (syms[i].h, syms[i].w))
    curh = 0; k = 0; out = []
    while k < len(order):
        h = syms[order[k]].h; tdh.put(w, h - curh); curh = h; curw = 0; cls = []
        while k < len(order) and syms[order[k]].h == h:
            g = syms[order[k]]; tdw.put(w, g.w - curw); curw = g.w; cls.append(g); k += 1
        tdw.put(w, None)
        tot = sum(g.w for g in cls); coll = Bm(tot, h); x = 0
        for g in cls: compose(coll, g, x, 0, 4); x += g.w
        tbm.put(w, 0); w.align()
        for y in range(h):
            for x in range(tot): w.bit(coll.d[y][x])
            w.align()
        out += cls
    t1 = HTab(STD[1]); t1.put(w, 0); t1.put(w, len(syms))
    return struct.pack('>H', 1) + struct.pack('>II', len(syms), len(syms)) + bytes(w.b), out


def mutate(r, g, grow=True, dh=2):
    """a refined version of glyph g: a column and dh rows more (the glyph
    moved down dh // 2 rows), a few pixels flipped"""
    if not grow: dh = 0
    g2 = Bm(g.w + (1 if grow else 0), g.h + dh)
    compose(g2, g, 0, dh // 2, 0)
    for _ in range(3):
        g2.d[r.randrange(g2.h)][r.randrange(g2.w)] ^= 1
    return g2


def enc_text_region(wr, syms, symcode, items, strips, logstrip, corner, op, rtpl, rat, tabs, gr, res,
                    refine=True):
    """the instance loop of 6.4.5 with Huffman coding and refinement (6.4.11)"""
    tdt, tfs, tds = tabs['dt'], tabs['fs'], tabs['ds']
    # B.11 has no zero: start one strip up
    stript = -1; tdt.put(wr, 1)
    firsts = 0; i = 0
    while i < len(items):
        st = items[i][0]
        tdt.put(wr, st - stript); stript = st
        tfs.put(wr, items[i][1] - firsts); firsts = items[i][1]; curs = firsts; first = True
        while i < len(items) and items[i][0] == st:
            _, x, t, it = items[i]
            if not first: tds.put(wr, x - curs); curs = x
            first = False
            if strips > 1: wr.bits(t - st * strips, logstrip)
            symcode.put(wr, it[0])
            sym = syms[it[0]]
            rb = it[3] if len(it) > 3 else None
            if rb is not None:
                assert refine
                wr.bit(1)
                rdw = rb.w - sym.w; rdh = rb.h - sym.h
                rdx = it[4] if len(it) > 4 else 0; rdy = it[5] if len(it) > 5 else 0
                tabs['rdw'].put(wr, rdw); tabs['rdh'].put(wr, rdh)
                tabs['rdx'].put(wr, rdx); tabs['rdy'].put(wr, rdy)
                chunk = refine_chunk(gr, rb, sym, rtpl, rat, (rdw >> 1) + rdx, (rdh >> 1) + rdy)
                tabs['rsize'].put(wr, len(chunk)); wr.raw(chunk)
                sym = rb
            elif refine:
                wr.bit(0)
            y = t if corner & 1 else t - sym.h + 1
            compose(res, sym, curs, y, op)
            curs += sym.w - 1
            i += 1
        tds.put(wr, None)


def make(out):
    man = []
    def emit(name, segs, truth):
        open(os.path.join(out, name + '.jb2'), 'wb').write(file_bytes(segs))
        write_pbm(os.path.join(out, name + '.pbm'), truth)
        man.append(name)

    glyphs = [glyph(200 + i, 5 + i % 4, 6 + (i * 3) % 5) for i in range(11)]
    sdd, dsyms = huff_sd_plain(glyphs)
    sd = seg(1, 0, sdd)

    # ---- text regions: Huffman with refinement, both templates, standard and custom tables
    for name, rtpl, custom, logstrip, corner, op in [('hr_txt_t1', 1, False, 0, 1, 0),
                                                    ('hr_txt_t0', 0, False, 1, 1, 0),
                                                    ('hr_txt_cus', 1, True, 0, 0, 2)]:
        r = random.Random(31 + rtpl + (5 if custom else 0))
        inst = []
        for k in range(36):
            sid = r.randrange(len(dsyms)); x = r.randrange(0, 100); y = r.randrange(0, 60)
            if k % 3 == 0:
                # hr_txt_t1: grown (RDH 2, GRREFERENCEDY 1) and same-size
                # refinements; the others: all grown (RDW 1, RDH 1)
                if rtpl == 1 and not custom:
                    rb = mutate(r, dsyms[sid], k % 2 == 0, 2)
                else:
                    rb = mutate(r, dsyms[sid], True, 1)
                rdx = r.choice((-1, 0, 1)) if k % 4 == 0 else 0
                inst.append((sid, x, y, rb, rdx, 0))
            else:
                inst.append((sid, x, y))
        segs = [seg(0, 48, page_info(120, 80)), sd]
        refs = [1]
        tabs = {'fs': HTab(STD[6]), 'ds': HTab(STD[8]), 'dt': HTab(STD[11]),
                'rdw': HTab(STD[14]), 'rdh': HTab(STD[15]), 'rdx': HTab(STD[15]), 'rdy': HTab(STD[14]),
                'rsize': HTab(STD[1])}
        hfl = 0 | (0 << 2) | (0 << 4) | (0 << 6) | (1 << 8) | (1 << 10) | (0 << 12) | (0 << 14)
        if custom:
            # custom tables for RDX and RSIZE (the order of 7.4.3.1.6: ... RDX ... RSIZE)
            rdx_lines = [(-3, 2, 1, ''), (-1, 1, 1, ''), (1, 3, 2, ''), (-4, 4, 32, 'lower'), (5, 4, 32, '')]
            rs_lines = [(0, 3, 6, ''), (64, 1, 7, ''), (192, 2, 8, ''), (-1, 4, 32, 'lower'), (448, 4, 32, '')]
            segs.append(seg(2, 53, custom_table(rdx_lines)))
            segs.append(seg(3, 53, custom_table(rs_lines)))
            refs = [1, 2, 3]
            tabs['rdx'] = HTab(rdx_lines); tabs['rsize'] = HTab(rs_lines)
            hfl = 0 | (0 << 2) | (0 << 4) | (0 << 6) | (1 << 8) | (3 << 10) | (0 << 12) | (1 << 14)
        n = len(dsyms); cl = max(1, ceil_log2(n)); strips = 1 << logstrip
        wr = BitW()
        # symbol ID Huffman table (7.4.3.1.7), all codes cl bits long
        rl = [0] * 35; rl[cl] = 1
        for v in rl: wr.bits(v, 4)
        rt = HTab([(i, rl[i], 0, '') for i in range(35)])
        for i in range(n): rt.put(wr, cl)
        wr.align()
        symcode = HTab([(i, cl, 0, '') for i in range(n)])
        res = Bm(120, 80)
        items = []
        for it in inst:
            s = dsyms[it[0]]; rb = it[3] if len(it) > 3 else None
            shown = rb if rb is not None else s
            t = it[2] if corner & 1 else it[2] + shown.h - 1
            items.append((t // strips, it[1], t, it))
        items.sort(key=lambda v: (v[0], v[1]))
        gr = {}
        rat = RAT if rtpl == 0 else None
        enc_text_region(wr, dsyms, symcode, items, strips, logstrip, corner, op, rtpl, rat, tabs, gr, res)
        fl = 1 | 2 | (logstrip << 2) | (corner << 4) | (op << 7) | (rtpl << 15)
        d = region_info(120, 80, 0, 0) + struct.pack('>HH', fl, hfl)
        if rtpl == 0: d += at_bytes(RAT)
        d += struct.pack('>I', len(inst)) + bytes(wr.b)
        num = refs[-1] + 1
        segs.append(seg(num, 6, d, refs=tuple(refs)))
        segs += [seg(num + 1, 49, b''), seg(num + 2, 51, b'', page=0)]
        page = Bm(120, 80); compose(page, res, 0, 0, 0)
        emit(name, segs, page)

    # ---- symbol dictionaries: Huffman with refinement / aggregation (SDHUFF = 1, SDREFAGG = 1)
    for name, rtpl in (('hr_sd_t1', 1), ('hr_sd_t0', 0)):
        r = random.Random(41 + rtpl)
        nin = len(dsyms)
        # new symbols: refinements of input symbols (REFAGGNINST = 1), refinements
        # of new symbols, and aggregates of two or three symbols (REFAGGNINST > 1)
        all_syms = list(dsyms)
        specs = [('ref', 0), ('ref', 3), ('agg', 2), ('ref', 5), ('refnew', 0), ('agg', 3), ('ref', 8),
                 ('agg', 2), ('refnew', 2)]
        # build each new symbol and its coding
        built = []
        for kind, a in specs:
            if kind in ('ref', 'refnew'):
                src = a if kind == 'ref' else nin + a
                ref = all_syms[src]
                g = mutate(r, ref, False)
                rdx = r.choice((-1, 0, 1)); rdy = r.choice((0, 1))
                # the refined symbol: same size as the reference (the class height is its height)
                built.append(('ref', g, src, rdx, rdy))
                all_syms.append(g)
            else:
                # parts: (symbol, left, top, its refined bitmap or None)
                parts = []
                x = 0
                for j in range(a):
                    sid = r.randrange(len(all_syms))
                    s = all_syms[sid]
                    rb = mutate(r, s, True, 1) if j > 0 else None
                    parts.append((sid, x, 0, rb))
                    x += (rb if rb is not None else s).w + r.randrange(0, 2)
                hh = max((p[3] if p[3] is not None else all_syms[p[0]]).h for p in parts)
                ww = x
                g = Bm(ww, hh)
                for sid, px, py, rb in parts: compose(g, rb if rb is not None else all_syms[sid], px, py, 0)
                built.append(('agg', g, parts, None, None))
                all_syms.append(g)
        # a symbol dictionary codes symbols by height class: the decoder adds
        # them in coding order, so keep the classes in the order built (each
        # symbol its own class unless the next has the same height), and IDs
        # refer to coding order: here coding order = built order
        numnew = len(built)
        cl = max(1, ceil_log2(nin + numnew))
        wr = BitW()
        # heights and widths go up and down: tables B.5 and B.3
        tdh = HTab(STD[5]); tdw = HTab(STD[3]); tagg = HTab(STD[1]); t1 = HTab(STD[1])
        t15 = HTab(STD[15])
        tabs = {'fs': HTab(STD[6]), 'ds': HTab(STD[8]), 'dt': HTab(STD[11]), 'rdw': t15, 'rdh': t15,
                'rdx': t15, 'rdy': t15, 'rsize': HTab(STD[1])}
        gr = {}
        rat = RAT if rtpl == 0 else None
        curh = 0; k = 0
        while k < numnew:
            h = built[k][1].h
            dh = h - curh
            tdh.put(wr, dh); curh = h; curw = 0
            while k < numnew and built[k][1].h == h:
                kind, g, a, rdx, rdy = built[k]
                tdw.put(wr, g.w - curw); curw = g.w
                if kind == 'ref':
                    tagg.put(wr, 1)
                    wr.bits(a, cl)
                    t15.put(wr, rdx); t15.put(wr, rdy)
                    chunk = refine_chunk(gr, g, all_syms[a], rtpl, rat, rdx, rdy)
                    HTab(STD[1]).put(wr, len(chunk)); wr.raw(chunk)
                else:
                    parts = a
                    tagg.put(wr, len(parts))
                    nsyms = nin + k
                    symcode = HTab([(i, cl, 0, '') for i in range(nsyms)])
                    res = Bm(g.w, g.h)
                    # 6.5.8.2.1: SBSTRIPS = 1, top-left corner, OR, no offset;
                    # the first instance unrefined, the others refined
                    items = [(0, px, py, (sid, px, py) if rb is None else (sid, px, py, rb, 0, 0))
                             for (sid, px, py, rb) in parts]
                    enc_text_region(wr, all_syms, symcode, items, 1, 0, 1, 0, rtpl, rat, tabs, gr, res)
                    assert res.d == g.d
                k += 1
            tdw.put(wr, None)
        # export every new symbol and the input symbols 0 and 4
        flags = [i in (0, 4) for i in range(nin)] + [True] * numnew
        runs = []; cur = False; j = 0
        while j < len(flags):
            n = 0
            while j < len(flags) and flags[j] == cur: n += 1; j += 1
            runs.append(n); cur = not cur
        for v in runs: t1.put(wr, v)
        sfl = 1 | 2 | (1 << 2) | (1 << 4) | (rtpl << 12)
        d = struct.pack('>H', sfl)
        if rtpl == 0: d += at_bytes(RAT)
        nex = sum(flags)
        d += struct.pack('>II', nex, numnew) + bytes(wr.b)
        sd2 = seg(2, 0, d, refs=(1,))
        exported = [dsyms[i] for i in range(nin) if flags[i]] + [b[1] for b in built]
        # a Huffman text region placing every exported symbol
        tr_w = BitW()
        n = len(exported); cl2 = max(1, ceil_log2(n))
        rl = [0] * 35; rl[cl2] = 1
        for v in rl: tr_w.bits(v, 4)
        rt = HTab([(i, rl[i], 0, '') for i in range(35)])
        for i in range(n): rt.put(tr_w, cl2)
        tr_w.align()
        symcode = HTab([(i, cl2, 0, '') for i in range(n)])
        res = Bm(120, 60)
        inst = []
        x = 1; y = 1
        for i, s in enumerate(exported):
            if x + s.w >= 118: x = 1; y += 12
            inst.append((i, x, y)); x += s.w + 3
        items = sorted([(it[2], it[1], it[2], it) for it in inst], key=lambda v: (v[0], v[1]))
        ttabs = {'fs': HTab(STD[6]), 'ds': HTab(STD[8]), 'dt': HTab(STD[11])}
        enc_text_region(tr_w, exported, symcode, items, 1, 0, 1, 0, 1, None, ttabs, {}, res, refine=False)
        fl = 1 | (0 << 2) | (1 << 4)
        hfl = 0
        td = region_info(120, 60, 0, 0) + struct.pack('>HH', fl, hfl) + struct.pack('>I', len(inst)) + bytes(tr_w.b)
        tr = seg(3, 6, td, refs=(2,))
        page = Bm(120, 60); compose(page, res, 0, 0, 0)
        emit(name, [seg(0, 48, page_info(120, 60)), sd, sd2, tr, seg(4, 49, b''), seg(5, 51, b'', page=0)], page)

    open(os.path.join(out, 'manifest.txt'), 'w').write('\n'.join(man) + '\n')


if __name__ == '__main__':
    os.makedirs(sys.argv[1], exist_ok=True)
    make(sys.argv[1])
