#!/usr/bin/env python3
"""Cross-checks for TestHiBit (16 bits per channel) with independent tools.

  gen DIR          writes 16-bit PNG / TIFF fixtures made by imagecodecs and
                   tifffile, each with a raw reference (see write_raw), and
                   DIR/fixtures.txt listing "file raw tolerance" lines
  cmp FILE RAW     decodes FILE (PNG with imagecodecs, TIFF with tifffile,
                   PSD with psd-tools) and compares it with RAW; exit 0 when
                   every sample matches, 1 otherwise (details on stdout)
  pam FILE RAW     the same for a 16-bit RGBA PAM (avifdec / libavif output)

Raw format: b'R16 ', then width, height (int32 little endian), then
width * height RGBA samples as uint16 little endian.
Needs numpy, imagecodecs, tifffile; psd-tools for PSD.
"""
import os
import struct
import sys

import numpy as np


def write_raw(path, rgba):
    h, w, _ = rgba.shape
    with open(path, "wb") as f:
        f.write(b"R16 " + struct.pack("<ii", w, h))
        f.write(rgba.astype("<u2").tobytes())


def read_raw(path):
    with open(path, "rb") as f:
        b = f.read()
    if b[:4] != b"R16 ":
        raise ValueError("not a raw file")
    w, h = struct.unpack("<ii", b[4:12])
    return np.frombuffer(b[12:], dtype="<u2").reshape(h, w, 4).astype(np.int64)


def to_rgba(a):
    """any HxW, HxWx1..4 uint16 array -> HxWx4 int64"""
    a = np.asarray(a)
    if a.ndim == 2:
        a = a[:, :, None]
    h, w, c = a.shape
    out = np.zeros((h, w, 4), dtype=np.int64)
    if c in (1, 2):
        for i in range(3):
            out[:, :, i] = a[:, :, 0]
    else:
        out[:, :, :3] = a[:, :, :3]
    if c in (2, 4):
        out[:, :, 3] = a[:, :, c - 1]
    else:
        out[:, :, 3] = 65535
    return out


def gradient(w, h, alpha, seed):
    rng = np.random.default_rng(seed)
    y, x = np.mgrid[0:h, 0:w]
    r = (x * 65535 // max(1, w - 1)).astype(np.uint16)
    g = (y * 65535 // max(1, h - 1)).astype(np.uint16)
    b = ((x * 977 + y * 4099 + 12345) % 65536).astype(np.uint16)
    chans = [r, g, b]
    if alpha:
        chans.append(rng.integers(0, 65536, size=(h, w), dtype=np.uint16))
    return np.stack(chans, axis=2)


def gen(d):
    import imagecodecs
    import tifffile
    os.makedirs(d, exist_ok=True)
    lines = []

    def add(name, arr, tol=0):
        write_raw(os.path.join(d, name + ".r16"), to_rgba(arr))
        lines.append("%s %s %d" % (name, name + ".r16", tol))

    rgb = gradient(37, 23, False, 1)
    rgba = gradient(37, 23, True, 2)
    grey = rgb[:, :, 0].copy()
    ga = np.stack([rgb[:, :, 2], rgba[:, :, 3]], axis=2)
    # PNG (imagecodecs / libpng)
    for name, a in (("x_rgb16.png", rgb), ("x_rgba16.png", rgba),
                    ("x_grey16.png", grey), ("x_ga16.png", ga)):
        with open(os.path.join(d, name), "wb") as f:
            f.write(imagecodecs.png_encode(a))
        add(name, a)
    # TIFF (tifffile)
    tifffile.imwrite(os.path.join(d, "x_rgb16_lzw.tif"), rgb, photometric="rgb",
                     compression="lzw", predictor=True)
    add("x_rgb16_lzw.tif", rgb)
    tifffile.imwrite(os.path.join(d, "x_rgba16_zip.tif"), rgba, photometric="rgb",
                     compression="zlib", predictor=True, extrasamples=["unassalpha"])
    add("x_rgba16_zip.tif", rgba)
    tifffile.imwrite(os.path.join(d, "x_rgb16_be.tif"), rgb, photometric="rgb", byteorder=">")
    add("x_rgb16_be.tif", rgb)
    tifffile.imwrite(os.path.join(d, "x_rgb16_planar.tif"), np.moveaxis(rgb, 2, 0),
                     photometric="rgb", planarconfig="separate")
    add("x_rgb16_planar.tif", rgb)
    tifffile.imwrite(os.path.join(d, "x_grey16.tif"), grey, photometric="minisblack")
    add("x_grey16.tif", grey)
    # 32-bit float, 0..1 (values outside are clipped); with and without the
    # floating point predictor
    f = rgb.astype(np.float32) / np.float32(65535)
    f[0, 0, 0] = -0.5
    f[0, 1, 1] = 2.0
    ref = np.clip(np.floor(np.clip(f.astype(np.float64), 0, 1) * 65535 + 0.5), 0, 65535).astype(np.uint16)
    tifffile.imwrite(os.path.join(d, "x_rgbf32.tif"), f, photometric="rgb")
    add("x_rgbf32.tif", ref, 1)
    tifffile.imwrite(os.path.join(d, "x_rgbf32_pred.tif"), f, photometric="rgb",
                     compression="zlib", predictor=3)
    add("x_rgbf32_pred.tif", ref, 1)
    with open(os.path.join(d, "fixtures.txt"), "w") as fl:
        fl.write("\n".join(lines) + "\n")
    return 0


def decode(path):
    ext = os.path.splitext(path)[1].lower()
    if ext == ".png":
        import imagecodecs
        with open(path, "rb") as f:
            a = imagecodecs.png_decode(f.read())
        if a.dtype != np.uint16:
            raise ValueError("PNG is %s, not 16-bit" % a.dtype)
        return to_rgba(a)
    if ext in (".tif", ".tiff"):
        import tifffile
        with tifffile.TiffFile(path) as t:
            p = t.pages[0]
            if p.bitspersample != 16:
                raise ValueError("TIFF has %d bits per sample" % p.bitspersample)
            a = p.asarray()
        return to_rgba(a)
    if ext == ".psd":
        from psd_tools import PSDImage
        psd = PSDImage.open(path)
        if psd.depth != 16:
            raise ValueError("PSD depth %d" % psd.depth)
        # the first layer, exactly (float 0..1 -> 16 bit)
        layer = list(psd)[0]
        a = layer.numpy()
        a = np.floor(a.astype(np.float64) * 65535 + 0.5).astype(np.int64)
        if a.shape[2] == 3:
            a = np.concatenate([a, np.full(a.shape[:2] + (1,), 65535, dtype=np.int64)], axis=2)
        return a
    raise ValueError("unknown extension " + ext)


def read_pam16(path):
    with open(path, "rb") as f:
        b = f.read()
    end = b.index(b"ENDHDR\n") + 7
    hdr = dict(l.split(" ", 1) for l in b[:end].decode().splitlines()[1:-1])
    w, h, dep, mx = int(hdr["WIDTH"]), int(hdr["HEIGHT"]), int(hdr["DEPTH"]), int(hdr["MAXVAL"])
    if mx != 65535:
        raise ValueError("PAM maxval %d" % mx)
    a = np.frombuffer(b[end:end + w * h * dep * 2], dtype=">u2").reshape(h, w, dep)
    return to_rgba(a)


def compare(a, ref, tol, what):
    if a.shape != ref.shape:
        print("%s: size %s, want %s" % (what, a.shape, ref.shape))
        return 1
    d = np.abs(a - ref)
    m = int(d.max()) if d.size else 0
    if m > tol:
        i = np.unravel_index(int(np.argmax(d)), d.shape)
        print("%s: max difference %d at %s (got %d want %d)" % (what, m, i, a[i], ref[i]))
        return 1
    print("%s: matches (max difference %d)" % (what, m))
    return 0


def main():
    if len(sys.argv) >= 3 and sys.argv[1] == "gen":
        return gen(sys.argv[2])
    if len(sys.argv) >= 4 and sys.argv[1] in ("cmp", "pam"):
        tol = int(sys.argv[4]) if len(sys.argv) > 4 else 0
        try:
            a = read_pam16(sys.argv[2]) if sys.argv[1] == "pam" else decode(sys.argv[2])
        except Exception as e:  # noqa: BLE001
            print("%s: %s" % (sys.argv[2], e))
            return 1
        return compare(a, read_raw(sys.argv[3]), tol, os.path.basename(sys.argv[2]))
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main())
