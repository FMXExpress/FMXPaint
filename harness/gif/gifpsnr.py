#!/usr/bin/env python3
"""PSNR of a GIF against raw rgb24 source frames (decoded with Pillow).
usage: gifpsnr.py raw.rgb W H N file.gif  -> prints frames, mean PSNR (dB), total MSE PSNR"""
import sys, numpy as np
from PIL import Image, ImageSequence
raw, W, H, N, gif = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4]), sys.argv[5]
src = np.fromfile(raw, dtype=np.uint8, count=W*H*3*N).reshape(-1, H, W, 3).astype(np.float64)
im = Image.open(gif)
mses = []; durs = []
for i, fr in enumerate(ImageSequence.Iterator(im)):
    a = np.asarray(fr.convert('RGB'), dtype=np.float64)
    if i < len(src):
        mses.append(((a - src[i]) ** 2).mean())
    durs.append(fr.info.get('duration', 0))
m = np.mean(mses)
print(f"frames={len(durs)} dur={sum(durs)} psnr={10*np.log10(255*255/max(m,1e-9)):.2f}")
