#!/usr/bin/env python3
"""Cross-check of FMXPaint's blend modes against psd-tools' blend functions.

Usage: TestBlend_xcheck.py blend_dump.bin   (written by TestBlend)

Each record holds the mode, backdrop, source, coverage and FMXPaint's 8-bit
and 16-bit results. The reference composites the pair the way psd-tools'
compositor does for a single layer (W3C: Cs' = (1-ab) Cs + ab B(Cb, Cs),
then source-over), with psd-tools' own blend function for the mode.
Prints the maximum error per mode (opaque pairs: straight colour; other
pairs: premultiplied colour), in 8-bit levels.
"""
import sys
import numpy as np
from psd_tools.composite import blend as B

NAMES = ['Normal', 'Multiply', 'Screen', 'Overlay', 'Darken', 'Lighten', 'Difference',
         'Add', 'Subtract', 'Color Dodge', 'Color Burn', 'Soft Light', 'Hard Light',
         'Vivid Light', 'Linear Light', 'Pin Light', 'Hard Mix', 'Exclusion', 'Divide',
         'Linear Burn', 'Darker Color', 'Lighter Color', 'Hue', 'Saturation', 'Color',
         'Luminosity', 'Dissolve', 'Pass Through']
FUNC = [B.normal, B.multiply, B.screen, B.overlay, B.darken, B.lighten, B.difference,
        B.linear_dodge, B.subtract, B.color_dodge, B.color_burn, B.soft_light,
        B.hard_light, B.vivid_light, B.linear_light, B.pin_light, B.hard_mix,
        B.exclusion, B.divide, B.linear_burn, B.darker_color, B.lighter_color,
        B.hue, B.saturation, B.color, B.luminosity, B.normal, B.normal]

d = np.fromfile(sys.argv[1], dtype=np.uint8).reshape(-1, 20)
worst = 0.0
fails = 0
for m in range(len(NAMES)):
    r = d[d[:, 0] == m]
    if len(r) == 0:
        continue
    cb = (r[:, 1:4] / 255.0).astype(np.float32).reshape(-1, 1, 3)
    ab = (r[:, 4] / 255.0).reshape(-1, 1, 1)
    cs = (r[:, 5:8] / 255.0).astype(np.float32).reshape(-1, 1, 3)
    a_s = (r[:, 8] / 255.0 * r[:, 9] / 255.0).reshape(-1, 1, 1)
    f = FUNC[m]
    try:
        bl = f(cb.copy(), cs.copy())
    except TypeError:
        bl = f(cb.copy(), cs.copy(), None)
    bl = (1 - ab) * cs + ab * bl
    ao = a_s + ab * (1 - a_s)
    with np.errstate(invalid='ignore', divide='ignore'):
        col = np.where(ao > 0, (bl * a_s + cb * ab * (1 - a_s)) / ao, 0)
    col = col.reshape(-1, 3) * 255
    ao = ao.reshape(-1) * 255
    res8 = r[:, 10:13].astype(float)
    a8 = r[:, 13].astype(float)
    res16 = np.stack([(r[:, 14].astype(int) << 8 | r[:, 15]),
                      (r[:, 16].astype(int) << 8 | r[:, 17]),
                      (r[:, 18].astype(int) << 8 | r[:, 19])], 1) / 257.0
    opaque = (r[:, 4] == 255) & (r[:, 8] == 255) & (r[:, 9] == 255)
    e_op = np.abs(res8[opaque] - col[opaque]).max() if opaque.any() else 0
    e_pm = (np.abs(res8 * a8[:, None] - col * ao[:, None]) / 255).max()
    e16 = np.abs(res16[opaque] - col[opaque]).max() if opaque.any() else 0
    # hard mix sits on a step: a float32 reference can fall either side of it
    tol = 2.6 if m <= 10 else 1.6
    ok = e_op <= tol and (e16 <= 1.0 or m == 16)
    print('%-14s opaque %.3f  translucent(premul) %.3f  16-bit opaque %.3f  %s'
          % (NAMES[m], e_op, e_pm, e16, 'ok' if ok else 'FAIL'))
    if not ok:
        fails += 1
    worst = max(worst, e_op)
print('modes failing: %d' % fails)
sys.exit(1 if fails else 0)
