"""TestGreyAdj: the greyscale PSD / PSB files FMXPaint wrote, read by psd-tools.

Usage: python3 -P TestGreyAdj_psdtools.py FILE...
Exit 0: every file is greyscale (colour mode 1), its layers read, and its
composite (files without adjustment layers) equals the merged image; 1: a check failed; 2: psd-tools missing.
"""
import sys

try:
    import numpy as np
    from psd_tools import PSDImage
except Exception:
    sys.exit(2)

bad = 0
for fn in sys.argv[1:]:
    try:
        p = PSDImage.open(fn)
    except Exception as e:
        print('psd-tools: cannot open', fn, e)
        bad += 1
        continue
    if int(p.color_mode) != 1:
        print('psd-tools:', fn, 'colour mode', p.color_mode)
        bad += 1
    if p.channels != 2:
        print('psd-tools:', fn, 'channels', p.channels)
        bad += 1
    n = 0
    for layer in p.descendants():
        if layer.kind == 'pixel' and layer.has_pixels():
            a = np.asarray(layer.numpy())
            if a.ndim != 3 or a.shape[2] not in (1, 2):
                print('psd-tools:', fn, layer.name, 'shape', a.shape)
                bad += 1
            n += 1
    if n == 0:
        print('psd-tools:', fn, 'no pixel layers')
        bad += 1
    adj = [l for l in p.descendants() if l.kind not in ('pixel', 'group')]
    if adj:
        # psd-tools does not composite adjustment layers: structure only
        print('psd-tools:', fn.split('/')[-1], 'mode', int(p.color_mode), 'depth', p.depth,
              'layers', len(list(p.descendants())), '(adjustment layers: composite not compared)')
        continue
    merged = np.asarray(p.numpy())
    comp = np.asarray(p.composite(force=True).convert('LA'), dtype=float) / 255
    d = np.abs(comp[..., 0] * comp[..., 1] - merged[..., 0] * merged[..., -1]).max() * 255
    if d > 3:
        print('psd-tools:', fn, 'composite differs from the merged image by', round(d, 2))
        bad += 1
    print('psd-tools:', fn.split('/')[-1], 'mode', int(p.color_mode), 'depth', p.depth,
          'layers', len(list(p.descendants())), 'composite vs merged', round(d, 2))
sys.exit(1 if bad else 0)
