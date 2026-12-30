#!/usr/bin/env python3
"""Generate the original artwork used for the README screenshots.

Everything is procedural (numpy + Pillow): no photos, fonts or third-party
art. Writes one RGBA PNG per layer of a 1200 x 800 "mountain lake at
sunset" scene, plus a separate tileable texture for the effects-gallery
shot, into the output folder (default: ./layers).

    python3 make_layers.py [outdir]

MakeDemo.dpr then assembles these PNGs into a layered FMXPaint document
(groups, masks, layer effects, adjustment layers, a smart object) and saves
it as demo.fxp and demo.psd.
"""
import os
import sys

import numpy as np
from PIL import Image, ImageDraw, ImageFilter

W, H = 1200, 800
RNG = np.random.default_rng(7)


def fbm(w, h, octaves=6, base=4, seed=0):
    """Fractal value noise in 0..1 (sum of bilinear-upscaled random grids)."""
    rng = np.random.default_rng(seed)
    out = np.zeros((h, w), np.float32)
    amp, total = 1.0, 0.0
    for o in range(octaves):
        n = base * 2 ** o
        g = rng.random((n + 1, n + 1)).astype(np.float32)
        img = Image.fromarray((g * 255).astype(np.uint8)).resize((w, h), Image.BICUBIC)
        out += amp * np.asarray(img, np.float32) / 255.0
        total += amp
        amp *= 0.5
    out /= total
    return (out - out.min()) / (out.max() - out.min() + 1e-6)


def ridge(w, amp, base_y, seed, octaves=5):
    """A 1-D mountain ridge line: y per column."""
    rng = np.random.default_rng(seed)
    x = np.linspace(0, 1, w)
    y = np.zeros(w)
    a, f = 1.0, 2.0
    for _ in range(octaves):
        ph = rng.random() * 6.28
        y += a * np.abs(np.sin(x * f * 3.14159 + ph))
        a *= 0.5
        f *= 2.1
    y = (y - y.min()) / (y.max() - y.min())
    return base_y - y * amp


def save(arr, name, outdir):
    Image.fromarray(np.clip(arr, 0, 255).astype(np.uint8), "RGBA").save(
        os.path.join(outdir, name), optimize=True)


def lerp(a, b, t):
    return a + (b - a) * t


def main():
    outdir = sys.argv[1] if len(sys.argv) > 1 else "layers"
    os.makedirs(outdir, exist_ok=True)
    yy, xx = np.mgrid[0:H, 0:W].astype(np.float32)

    # --- Sky: vertical sunset gradient with soft fractal clouds ----------
    t = (yy / (H * 0.62)).clip(0, 1)[..., None]
    top = np.array([38, 52, 110], np.float32)
    mid = np.array([196, 104, 140], np.float32)
    low = np.array([255, 196, 120], np.float32)
    sky = np.where(t < 0.55, lerp(top, mid, t / 0.55), lerp(mid, low, (t - 0.55) / 0.45))
    clouds = fbm(W, H, 6, 3, seed=1)
    band = np.exp(-((yy - 230) / 140) ** 2)
    c = (np.clip((clouds - 0.52) * 3.0, 0, 1) * band)[..., None]
    sky = lerp(sky, np.array([255, 214, 200], np.float32), c * 0.55)
    a = np.full((H, W, 1), 255, np.float32)
    save(np.concatenate([sky, a], 2), "sky.png", outdir)

    # --- Sun: soft disc with a glow (used in Screen mode) ---------------
    cx, cy = 800, 340
    d = np.hypot(xx - cx, yy - cy)
    core = np.clip((70 - d) / 3, 0, 1)
    glow = np.exp(-(d / 170) ** 2) * 0.75
    al = np.clip(core + glow * (1 - core), 0, 1)
    sun = np.zeros((H, W, 4), np.float32)
    sun[..., 0], sun[..., 1], sun[..., 2] = 255, 226, 150
    sun[..., 3] = al * 255
    save(sun, "sun.png", outdir)

    # --- Mountains: three ridges, far to near ---------------------------
    def mountains(base, amp, seed, col_top, col_bot, haze, name):
        r = ridge(W, amp, base, seed)
        inside = yy >= r[None, :]
        shade = fbm(W, H, 5, 6, seed=seed + 10)
        t = ((yy - r[None, :]) / 260).clip(0, 1)
        col = lerp(np.array(col_top, np.float32), np.array(col_bot, np.float32), t[..., None])
        col = col * (0.85 + 0.3 * shade[..., None])
        col = lerp(col, np.array([235, 160, 150], np.float32), haze)
        edge = np.clip(yy - r[None, :] + 0.5, 0, 1)  # anti-aliased top edge
        arr = np.concatenate([col, (edge * inside * 255)[..., None]], 2)
        save(arr, name, outdir)

    mountains(560, 230, 3, (120, 96, 150), (70, 60, 110), 0.35, "mountains-far.png")
    mountains(605, 250, 5, (74, 62, 104), (40, 38, 70), 0.15, "mountains-near.png")

    # --- Lake: water with sun reflection and ripples ---------------------
    lake = np.zeros((H, W, 4), np.float32)
    wy = 590
    t = ((yy - wy) / (H - wy)).clip(0, 1)[..., None]
    water = lerp(np.array([200, 120, 140], np.float32), np.array([30, 40, 80], np.float32), t ** 0.6)
    rip = fbm(W, H, 4, 8, seed=9)
    streak = np.exp(-((xx - cx) / (60 + (yy - wy) * 0.6)) ** 2) * (0.5 + 0.5 * np.sin(yy * 0.45 + rip * 25))
    water = lerp(water, np.array([255, 220, 160], np.float32), (streak * 0.55)[..., None])
    water *= (0.92 + 0.12 * rip[..., None])
    lake[..., :3] = water
    lake[..., 3] = (yy >= wy) * 255
    save(lake, "lake.png", outdir)

    # --- Pines: dark tree silhouettes along the shore --------------------
    im = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    dr = ImageDraw.Draw(im)
    rng = np.random.default_rng(11)
    for i in range(46):
        x = int(rng.integers(-20, 520)) if i < 30 else int(rng.integers(980, 1220))
        h = int(rng.integers(70, 170))
        base = 600 + int(rng.integers(-4, 10))
        w = h * 0.32
        col = (18, 22, 40, 255)
        for k in range(5):
            y0 = base - h + k * h * 0.18
            ww = w * (0.35 + k * 0.17)
            dr.polygon([(x, y0), (x - ww, y0 + h * 0.3), (x + ww, y0 + h * 0.3)], fill=col)
        dr.rectangle([x - 3, base - 12, x + 3, base], fill=col)
    im.save(os.path.join(outdir, "pines.png"), optimize=True)

    # --- Badge: a rounded card for the layer-effects shot -----------------
    bw, bh = 420, 150
    card = Image.new("RGBA", (bw, bh), (0, 0, 0, 0))
    ImageDraw.Draw(card).rounded_rectangle([0, 0, bw - 1, bh - 1], 34, fill=(250, 246, 236, 255))
    card.save(os.path.join(outdir, "badge.png"), optimize=True)

    # --- Emblem: a small star shape (clipped / stroked in the demo) ------
    sw = 150
    star = Image.new("RGBA", (sw, sw), (0, 0, 0, 0))
    pts = []
    for k in range(10):
        ang = -np.pi / 2 + k * np.pi / 5
        r = 70 if k % 2 == 0 else 30
        pts.append((sw / 2 + r * np.cos(ang), sw / 2 + r * np.sin(ang)))
    ImageDraw.Draw(star).polygon(pts, fill=(255, 190, 70, 255))
    star = star.resize((sw * 4, sw * 4), Image.BICUBIC).filter(ImageFilter.SMOOTH).resize((sw, sw), Image.LANCZOS)
    star.save(os.path.join(outdir, "star.png"), optimize=True)

    # --- Texture: a stand-alone pebble mosaic (effects-gallery shot) ------
    tw, th = 900, 600
    ty, tx = np.mgrid[0:th, 0:tw].astype(np.float32)
    pts = RNG.random((160, 2)) * [tw, th]
    cols = np.array([[RNG.integers(90, 240), RNG.integers(80, 200), RNG.integers(60, 170)]
                     for _ in pts], np.float32)
    best = np.full((th, tw), 1e9, np.float32)
    second = np.full((th, tw), 1e9, np.float32)
    idx = np.zeros((th, tw), np.int32)
    for i, (px, py) in enumerate(pts):
        dd = np.hypot(tx - px, ty - py)
        m = dd < best
        second = np.where(m, best, np.minimum(second, dd))
        idx = np.where(m, i, idx)
        best = np.where(m, dd, best)
    edge = np.clip((second - best) / 6, 0, 1)
    tex = cols[idx] * (0.55 + 0.45 * edge[..., None])
    tex *= (0.85 + 0.3 * fbm(tw, th, 5, 8, seed=21))[..., None]
    Image.fromarray(np.clip(tex, 0, 255).astype(np.uint8), "RGB").save(
        os.path.join(outdir, "pebbles.png"), optimize=True)


if __name__ == "__main__":
    main()
