#!/usr/bin/env python3
"""Reference outputs for tests/TestAiOnnx.dpr.

usage: TestAiOnnx_ref.py <photo> <models dir> <out dir>

Writes into <out dir>:
  photo.png            the photo, longest side 512, RGB
  lz_src.png           a random 37x23 RGB image
  lz_<w>x<h>.png       Pillow LANCZOS resizes of it (RGB) and of its red channel (L)
  matte_<model>.png    rembg masks (remove(only_mask=True)) for u2net, isnet-general-use,
                       birefnet-general-lite, using the .onnx files in <models dir>
"""
import os, sys
import numpy as np
from PIL import Image

photo, models, out = sys.argv[1], sys.argv[2], sys.argv[3]
os.makedirs(out, exist_ok=True)
os.environ['U2NET_HOME'] = os.path.abspath(models)
im = Image.open(photo).convert('RGB')
s = 512 / max(im.size)
im = im.resize((round(im.size[0] * s), round(im.size[1] * s)), Image.Resampling.LANCZOS)
im.save(os.path.join(out, 'photo.png'))

rng = np.random.default_rng(7)
src = Image.fromarray(rng.integers(0, 256, (23, 37, 3), dtype=np.uint8), 'RGB')
src.save(os.path.join(out, 'lz_src.png'))
for w, h in [(64, 50), (13, 9), (37, 61), (100, 23), (30, 7)]:
    src.resize((w, h), Image.Resampling.LANCZOS).save(os.path.join(out, 'lz_%dx%d.png' % (w, h)))
    src.getchannel('R').resize((w, h), Image.Resampling.LANCZOS).save(os.path.join(out, 'lzL_%dx%d.png' % (w, h)))

from rembg import remove, new_session
for name in ['u2net', 'isnet-general-use', 'birefnet-general-lite']:
    sess = new_session(name, providers=['CPUExecutionProvider'])
    m = remove(im, session=sess, only_mask=True)
    m.save(os.path.join(out, 'matte_%s.png' % name))
    print(name, m.size, m.mode)
