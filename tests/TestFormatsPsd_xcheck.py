"""Cross-check helper for TestFormatsPsd.dpr (run by the test, not by hand).

  python3 TestFormatsPsd_xcheck.py gen DIR    writes fixtures made by
      PIL / ImageMagick / psd-tools plus references into DIR and lists them
      in DIR/fixtures.txt ("file|kind|tolerance").
  python3 TestFormatsPsd_xcheck.py check DIR  verifies the files our code
      wrote (listed in DIR/ours.txt as "file|kind") with PIL / psd-tools /
      zlib; prints PASS/FAIL lines, exit code 1 on any failure.

Raw reference format (*.rgba): int32 LE width, height, left, top, then
width*height RGBA bytes. Meta files (*.meta): one line per object,
"name|left|top|opacity|visible|blendkey", or for icons "WxH" per image.
Optional modules are skipped (reported as SKIP) when missing.
"""
import os
import struct
import subprocess
import sys
import zlib

try:
    from PIL import Image
except Exception:  # pragma: no cover
    Image = None
try:
    import psd_tools
    from psd_tools import PSDImage
except Exception:
    PSDImage = None

FAILS = []


def log(ok, msg):
    print(("PASS " if ok else "FAIL ") + msg)
    if not ok:
        FAILS.append(msg)


def write_raw(path, w, h, data, left=0, top=0):
    with open(path, "wb") as f:
        f.write(struct.pack("<iiii", w, h, left, top))
        f.write(bytes(data))


def read_raw(path):
    with open(path, "rb") as f:
        b = f.read()
    w, h, l, t = struct.unpack("<iiii", b[:16])
    return w, h, l, t, b[16:]


def pil_rgba(im):
    if im.mode in ("I;16", "I;16B", "I;16L", "I"):
        im = im.convert("I;16")  # little-endian 16-bit samples
        raw = im.tobytes()
        out = bytearray()
        for i in range(0, len(raw), 2):
            # a 16-bit file opens as a 16-bit document whose 8-bit view is
            # rounded (ImgHiBit): round(v * 255 / 65535)
            v = raw[i] | (raw[i + 1] << 8)
            g = (2 * v + 257) // 514
            out += bytes((g, g, g, 255))
        return im.size[0], im.size[1], bytes(out)
    im = im.convert("RGBA")
    return im.size[0], im.size[1], im.tobytes()


def raw_equal(a, b, tol=0, ignore_clear_rgb=True, matted=False):
    """count of differing pixels; matted: colour tolerance grows as alpha
    shrinks (values recovered from a white matte lose precision)"""
    bad = 0
    for i in range(0, min(len(a), len(b)), 4):
        if ignore_clear_rgb and a[i + 3] == 0 and b[i + 3] == 0:
            continue
        t = tol
        if matted and 0 < b[i + 3] < 255:
            t = tol + 255 // b[i + 3] + 1
        for k in range(4):
            if abs(a[i + k] - b[i + k]) > (t if k < 3 else tol):
                bad += 1
                break
    if len(a) != len(b):
        bad += 1
    return bad


def pattern(w, h, alpha=True):
    im = Image.new("RGBA", (w, h))
    px = im.load()
    for y in range(h):
        for x in range(w):
            a = 255 if not alpha else (x * 255 // max(1, w - 1)) if y % 5 else 0 if x % 3 == 0 else 255
            px[x, y] = ((x * 7 + y * 3) % 256, (y * 11) % 256, (x * y) % 256, a)
    return im


def magick(*args):
    subprocess.run(["convert"] + list(args), check=True, stdout=subprocess.DEVNULL,
                   stderr=subprocess.DEVNULL)


def have_magick():
    try:
        subprocess.run(["convert", "-version"], check=True, stdout=subprocess.DEVNULL)
        return True
    except Exception:
        return False


# ---------------------------------------------------------------- gen

def gen(d):
    lst = []

    def add(name, kind, tol=0):
        lst.append("%s|%s|%d" % (name, kind, tol))

    def flat_ref(name, im):
        w, h, data = pil_rgba(im)
        write_raw(os.path.join(d, name + ".rgba"), w, h, data)

    # zlib fixtures
    payload = bytes((i * 31 + (i >> 7)) & 255 for i in range(70000)) + b"abc" * 5000
    with open(os.path.join(d, "z_payload.bin"), "wb") as f:
        f.write(payload)
    with open(os.path.join(d, "z_py.zlib"), "wb") as f:
        f.write(zlib.compress(payload, 9))
    co = zlib.compressobj(6, zlib.DEFLATED, -15)
    with open(os.path.join(d, "z_py.deflate"), "wb") as f:
        f.write(co.compress(payload) + co.flush())
    add("z_py.zlib", "zlib")
    add("z_py.deflate", "deflate")

    if Image is None:
        open(os.path.join(d, "fixtures.txt"), "w").write("\n".join(lst) + "\n")
        return
    src = pattern(37, 23)
    src.save(os.path.join(d, "src.png"))
    rgb = src.convert("RGB")
    rgb.save(os.path.join(d, "src_rgb.png"))

    # ---- PNG via PIL
    for nm, im in [("p_rgba8.png", src), ("p_rgb8.png", rgb), ("p_L8.png", rgb.convert("L")),
                   ("p_1.png", rgb.convert("1")), ("p_LA.png", src.convert("LA"))]:
        im.save(os.path.join(d, nm))
        flat_ref(nm, Image.open(os.path.join(d, nm)))
        add(nm, "flat")
    pal = rgb.convert("P", palette=Image.ADAPTIVE, colors=13)
    pal.info["transparency"] = bytes([0, 128, 255, 40])
    pal.save(os.path.join(d, "p_P_trns.png"), transparency=bytes([0, 128, 255, 40]))
    flat_ref("p_P_trns.png", Image.open(os.path.join(d, "p_P_trns.png")))
    add("p_P_trns.png", "flat")
    g16 = Image.new("I;16", (19, 7))
    g16.putdata([(x * 3001 + y * 777) % 65536 for y in range(7) for x in range(19)])
    g16.save(os.path.join(d, "p_I16.png"))
    flat_ref("p_I16.png", Image.open(os.path.join(d, "p_I16.png")))
    add("p_I16.png", "flat")
    gk = rgb.convert("L")
    gk.save(os.path.join(d, "p_L_key.png"), transparency=gk.getpixel((0, 0)))
    flat_ref("p_L_key.png", Image.open(os.path.join(d, "p_L_key.png")))
    add("p_L_key.png", "flat")

    # ---- PNG via ImageMagick (16 bit, low depth grey, interlace, tRNS RGB)
    if have_magick():
        s = os.path.join(d, "src.png")
        sr = os.path.join(d, "src_rgb.png")
        jobs = [
            ("im_rgb16.png", [sr, "-depth", "16", "PNG48:%s"], 1),
            ("im_rgba16.png", [s, "-depth", "16", "PNG64:%s"], 1),
            ("im_gray2.png", [sr, "-colorspace", "gray", "-depth", "2", "-define", "png:bit-depth=2",
                              "-define", "png:color-type=0", "%s"], 0),
            ("im_gray4i.png", [sr, "-colorspace", "gray", "-depth", "4", "-define", "png:bit-depth=4",
                               "-define", "png:color-type=0", "-interlace", "PNG", "%s"], 0),
            ("im_rgba_i.png", [s, "-interlace", "PNG", "PNG32:%s"], 0),
            ("im_rgb_i16.png", [sr, "-depth", "16", "-interlace", "PNG", "PNG48:%s"], 1),
            ("im_pal_i.png", [sr, "-colors", "7", "-interlace", "PNG", "PNG8:%s"], 0),
            ("im_rgb_trns.png", [sr, "-transparent", "rgb(0,0,0)", "-define", "png:color-type=2",
                                 "PNG24:%s"], 0),
        ]
        for nm, args, tol in jobs:
            out = os.path.join(d, nm)
            try:
                magick(*[a.replace("%s", out) for a in args])
                flat_ref(nm, Image.open(out))
                add(nm, "flat", tol)
            except Exception as e:
                print("SKIP magick %s: %s" % (nm, e))

    # ---- PSD via ImageMagick
    if have_magick():
        s = os.path.join(d, "src.png")
        sr = os.path.join(d, "src_rgb.png")
        magick(sr, "-colorspace", "gray", "-type", "Grayscale", os.path.join(d, "gray.png"))
        for nm, args, tol in [
            ("im_flat_rgba.psd", [s, "%s"], 0),
            ("im_flat_rgb.psd", [sr, "%s"], 0),
            ("im_flat_rgb16.psd", [sr, "-depth", "16", "%s"], 1),
            ("im_flat_gray.psd", [os.path.join(d, "gray.png"), "%s"], 0),
            ("im_flat_raw.psd", [sr, "-compress", "None", "%s"], 0),
            ("im_flat_zip.psd", [s, "-compress", "Zip", "%s"], 0),
        ]:
            out = os.path.join(d, nm)
            try:
                magick(*[a.replace("%s", out) for a in args])
                if "gray" in nm:
                    flat_ref(nm, Image.open(os.path.join(d, "gray.png")))
                elif "rgba" in nm or "zip" in nm:
                    flat_ref(nm, Image.open(s))
                else:
                    flat_ref(nm, Image.open(sr))
                add(nm, "flat", tol)
            except Exception as e:
                print("SKIP magick %s: %s" % (nm, e))
        # layered: first image is the merged composite, others become layers
        try:
            l1 = pattern(20, 10)
            l2 = pattern(9, 14, alpha=False)
            l1.save(os.path.join(d, "l1.png"))
            l2.save(os.path.join(d, "l2.png"))
            out = os.path.join(d, "im_layers.psd")
            magick(s, "(", os.path.join(d, "l1.png"), "-repage", "+5+3", ")",
                   "(", os.path.join(d, "l2.png"), "-repage", "+20+6", ")", out)
            with open(os.path.join(d, "im_layers.psd.meta"), "w") as f:
                f.write("*|5|3|255|1|norm\n*|20|6|255|1|norm\n")
            for i, (im, l, t) in enumerate([(l1, 5, 3), (l2, 20, 6)]):
                w, h, data = pil_rgba(im)
                write_raw(os.path.join(d, "im_layers.psd.L%d.rgba" % i), w, h, data, l, t)
            add("im_layers.psd", "objs")
        except Exception as e:
            print("SKIP magick layered psd: %s" % e)

    # ---- PSD via psd-tools
    if PSDImage is None:
        print("SKIP psd-tools fixtures (module not installed)")
    else:
        try:
            p = PSDImage.frompil(src)
            p.save(os.path.join(d, "pt_flat.psd"))
            flat_ref("pt_flat.psd", src)
            add("pt_flat.psd", "flatm", 1)
        except Exception as e:
            print("SKIP psd-tools flat: %s" % e)
        try:
            from psd_tools.constants import BlendMode
            p = PSDImage.new("RGB", (40, 30))
            a = pattern(12, 9)
            b = pattern(15, 6, alpha=False)
            c = pattern(7, 7)
            la = p.create_pixel_layer(a, name="Alpha \u00fc\u65e5", top=2, left=3, opacity=200,
                                      blend_mode=BlendMode.MULTIPLY)
            lb = p.create_pixel_layer(b, name="Bee", top=10, left=-4, opacity=255,
                                      blend_mode=BlendMode.SCREEN)
            lc = p.create_pixel_layer(c, name="Child", top=20, left=30, opacity=255)
            lb.visible = False
            p.create_group([lc], name="Folder", opacity=255)
            p.save(os.path.join(d, "pt_layers.psd"))
            q = PSDImage.open(os.path.join(d, "pt_layers.psd"))
            lines = []
            idx = 0
            # psd-tools stores an RGBA layer's alpha in the layer mask (-2) and
            # an opaque transparency channel; the visible result is the source
            srcs = [a, b, c]
            for lay in q.descendants():
                if lay.is_group():
                    continue
                vis = 1 if lay.is_visible() else 0
                lines.append("%s|%d|%d|%d|%d|%s" % (lay.name, lay.left, lay.top, lay.opacity, vis,
                                                   lay.blend_mode.value.decode("latin-1")))
                w, h, data = pil_rgba(srcs[idx])
                write_raw(os.path.join(d, "pt_layers.psd.L%d.rgba" % idx), w, h, data,
                          lay.left, lay.top)
                idx += 1
            with open(os.path.join(d, "pt_layers.psd.meta"), "w", encoding="utf-8") as f:
                f.write("\n".join(lines) + "\n")
            add("pt_layers.psd", "objs")
        except Exception as e:
            print("SKIP psd-tools layered: %s" % e)

    # ---- ICO via PIL (PNG entries and BMP entries)
    big = pattern(48, 48)
    for nm, kw in [("pil_png.ico", {}), ("pil_bmp.ico", {"bitmap_format": "bmp"})]:
        try:
            big.save(os.path.join(d, nm), sizes=[(16, 16), (32, 32), (48, 48)], **kw)
            ico = Image.open(os.path.join(d, nm))
            sizes = sorted(ico.ico.sizes(), key=lambda s: -s[0] * s[1])
            lines = []
            for i, sz in enumerate(sizes):
                im = ico.ico.getimage(sz)
                w, h, data = pil_rgba(im)
                write_raw(os.path.join(d, nm + ".L%d.rgba" % i), w, h, data)
                lines.append("*|0|0|255|%d|norm" % (1 if i == 0 else 0))
            with open(os.path.join(d, nm + ".meta"), "w") as f:
                f.write("\n".join(lines) + "\n")
            add(nm, "objs")
        except Exception as e:
            print("SKIP PIL ico %s: %s" % (nm, e))

    # ---- hand-built BMP-in-ICO at 1/4/8/24/32 bpp plus a cursor
    entries = []
    refs = []
    for bpp, sz in [(32, 40), (24, 30), (8, 20), (4, 18), (1, 17)]:
        dib, ref = make_dib(bpp, sz, sz)
        entries.append((sz, sz, bpp, dib, (1, bpp)))
        refs.append((sz, sz, ref, bpp))
    write_icon(os.path.join(d, "hand.ico"), 1, entries)
    lines = []
    for i, (w, h, ref, bpp) in enumerate(refs):
        write_raw(os.path.join(d, "hand.ico.L%d.rgba" % i), w, h, ref)
        lines.append("%dx%d %dbpp|0|0|255|%d|norm" % (w, h, bpp, 1 if i == 0 else 0))
    with open(os.path.join(d, "hand.ico.meta"), "w") as f:
        f.write("\n".join(lines) + "\n")
    add("hand.ico", "objs")
    dib, ref = make_dib(32, 32, 32)
    write_icon(os.path.join(d, "hand.cur"), 2, [(32, 32, 32, dib, (5, 9))])
    write_raw(os.path.join(d, "hand.cur.L0.rgba"), 32, 32, ref)
    with open(os.path.join(d, "hand.cur.meta"), "w") as f:
        f.write("32x32 32bpp hotspot 5,9|0|0|255|1|norm\n")
    add("hand.cur", "objs")

    with open(os.path.join(d, "fixtures.txt"), "w") as f:
        f.write("\n".join(lst) + "\n")


def make_dib(bpp, w, h):
    """BITMAPINFOHEADER + palette + XOR + AND; returns (bytes, rgba ref)"""
    ncol = (1 << bpp) if bpp <= 8 else 0
    pal = [((i * 37) % 256, (i * 91) % 256, (i * 53) % 256) for i in range(ncol)]
    xstride = ((w * bpp + 31) // 32) * 4
    astride = ((w + 31) // 32) * 4
    xor_rows = []
    and_rows = []
    ref = bytearray(w * h * 4)
    for y in range(h):  # top-down here, stored bottom-up
        row = bytearray(xstride)
        arow = bytearray(astride)
        for x in range(w):
            transparent = (x + y) % 7 == 0
            if bpp <= 8:
                idx = (x * 3 + y) % ncol
                r, g, b = pal[idx]
                a = 255
                bitpos = x * bpp
                row[bitpos // 8] |= idx << (8 - bpp - bitpos % 8)
            elif bpp == 24:
                r, g, b, a = (x * 9) % 256, (y * 5) % 256, (x + y) % 256, 255
                row[x * 3:x * 3 + 3] = bytes((b, g, r))
            else:
                r, g, b = (x * 9) % 256, (y * 5) % 256, (x + y) % 256
                a = (x * 17 + y) % 256
                row[x * 4:x * 4 + 4] = bytes((b, g, r, a))
            if transparent:
                arow[x // 8] |= 0x80 >> (x % 8)
            if bpp != 32 and transparent:
                a = 0
            o = (y * w + x) * 4
            ref[o:o + 4] = bytes((r, g, b, a))
        xor_rows.append(bytes(row))
        and_rows.append(bytes(arow))
    hdr = struct.pack("<IiiHHIIiiII", 40, w, h * 2, 1, bpp, 0, 0, 0, 0, ncol, 0)
    palb = b"".join(bytes((b, g, r, 0)) for (r, g, b) in pal)
    data = hdr + palb + b"".join(reversed(xor_rows)) + b"".join(reversed(and_rows))
    return data, bytes(ref)


def write_icon(path, typ, entries):
    out = struct.pack("<HHH", 0, typ, len(entries))
    ofs = 6 + 16 * len(entries)
    blobs = b""
    for (w, h, bpp, dib, (p1, p2)) in entries:
        out += struct.pack("<BBBBHHII", w & 255, h & 255, 0, 0, p1, p2, len(dib), ofs)
        ofs += len(dib)
        blobs += dib
    with open(path, "wb") as f:
        f.write(out + blobs)


# ---------------------------------------------------------------- check

def check(d):
    with open(os.path.join(d, "ours.txt")) as f:
        items = [ln.strip().split("|") for ln in f if ln.strip()]
    for name, kind in items:
        path = os.path.join(d, name)
        try:
            if kind in ("zlib", "deflate"):
                raw = open(path + ".raw", "rb").read()
                comp = open(path, "rb").read()
                got = zlib.decompress(comp) if kind == "zlib" else zlib.decompress(comp, -15)
                log(got == raw, "python zlib decodes our %s %s" % (kind, name))
            elif Image is None:
                print("SKIP %s (no PIL)" % name)
            elif kind == "png":
                im = Image.open(path)
                im.load()
                w, h, _, _, ref = read_raw(path + ".rgba")
                gw, gh, data = pil_rgba(im)
                ok = (gw, gh) == (w, h) and raw_equal(data, ref, 0, False) == 0
                log(ok, "PIL reads our %s exactly (mode %s)" % (name, im.mode))
            elif kind == "psd":
                check_psd(path)
            elif kind == "ico":
                ico = Image.open(path)
                want = [ln.strip() for ln in open(path + ".meta") if ln.strip()]
                got = sorted("%dx%d" % s for s in ico.ico.sizes())
                log(got == sorted(want), "PIL sees sizes %s in %s" % (got, name))
                for s in ico.ico.sizes():
                    im = ico.ico.getimage(s)
                    w, h, _, _, ref = read_raw(path + ".S%d.rgba" % s[0])
                    gw, gh, data = pil_rgba(im)
                    bad = raw_equal(data, ref, 0, True)
                    log((gw, gh) == (w, h) and bad == 0,
                        "PIL image %dx%d of %s matches (%d bad px)" % (s[0], s[1], name, bad))
            elif kind == "cur":
                b = open(path, "rb").read()
                _, typ, n = struct.unpack("<HHH", b[:6])
                want = [ln.strip() for ln in open(path + ".meta") if ln.strip()]
                got = []
                for i in range(n):
                    w, h, _, _, hx, hy, _, _ = struct.unpack("<BBBBHHII", b[6 + 16 * i:22 + 16 * i])
                    got.append("%dx%d@%d,%d" % (w or 256, h or 256, hx, hy))
                log(typ == 2 and sorted(got) == sorted(want),
                    "cursor hotspots %s in %s" % (got, name))
                im = Image.open(path)
                im.load()
                log(im.size[0] > 0, "PIL opens our cursor %s (%dx%d)" % (name, im.size[0], im.size[1]))
        except Exception as e:
            log(False, "%s: exception %r" % (name, e))


def check_psd(path):
    w, h, _, _, ref = read_raw(path + ".rgba")
    meta = [ln.rstrip("\n").split("|") for ln in open(path + ".meta", encoding="utf-8") if ln.strip()]
    im = Image.open(path)
    im.load()
    gw, gh, data = pil_rgba(im)
    # PIL returns the merged image as stored: composited over white
    data = bytearray(data)
    for i in range(0, len(data), 4):
        a = data[i + 3]
        if 0 < a < 255:
            for k in range(3):
                data[i + k] = max(0, min(255, round((data[i + k] - (255 - a)) * 255 / a)))
    bad = raw_equal(bytes(data), ref, 1, True, matted=True)
    log((gw, gh) == (w, h) and bad == 0,
        "PIL reads merged image of %s (%s, %d bad px)" % (os.path.basename(path), im.mode, bad))
    nl = len(getattr(im, "layers", []) or [])
    log(nl == len(meta), "PIL sees %d layers in %s (want %d)" % (nl, os.path.basename(path), len(meta)))
    if PSDImage is None:
        print("SKIP psd-tools checks")
        return
    p = PSDImage.open(path)
    lays = [l for l in p.descendants() if not l.is_group()]
    log(len(lays) == len(meta), "psd-tools sees %d layers" % len(lays))
    for i, (lay, m) in enumerate(zip(lays, meta)):
        name, left, top, op, vis, key = m
        got = (lay.name, lay.left, lay.top, lay.opacity, 1 if lay.visible else 0,
               lay.blend_mode.value.decode("latin-1"))
        want = (name, int(left), int(top), int(op), int(vis), key)
        log(got == want, "psd-tools layer %d props %r" % (i, got) + ("" if got == want else " want %r" % (want,)))
        lw, lh, _, _, lref = read_raw(path + ".L%d.rgba" % i)
        if lw == 0 or lh == 0:
            continue
        pil = lay.topil()
        if pil is None:
            log(False, "psd-tools layer %d has no pixels" % i)
            continue
        gw, gh, data = pil_rgba(pil)
        bad = raw_equal(data, lref, 0, False)
        log((gw, gh) == (lw, lh) and bad == 0, "psd-tools layer %d pixels exact (%d bad)" % (i, bad))


if __name__ == "__main__":
    cmd, d = sys.argv[1], sys.argv[2]
    if cmd == "gen":
        gen(d)
    else:
        check(d)
    sys.exit(1 if FAILS else 0)
