#!/usr/bin/env python3
"""Reference data for tests/TestJpegCmyk.dpr (CMYK / YCCK JPEG decoding).

Usage:
  TestJpegCmyk --dump DIR          (writes the built-in generic CMYK and sRGB profiles)
  python3 -I TestJpegCmyk_ref.py DIR
  TestJpegCmyk DIR                 (compares against the files written here)

Makes test JPEGs with ImageMagick (YCCK, any sampling factors, with and
without an embedded FOGRA39 profile), Pillow (Adobe CMYK, transform 0) and,
when installed, jpegtran (progressive and restart-marker variants of
them), plus RGB and gray JPEGs. For each NAME.jpg it writes
  NAME.raw  libjpeg's (Pillow's libjpeg-turbo) decoded samples, as libjpeg
            gives them (CMYK not inverted back, YCCK converted to CMYK)
  NAME.ex   (CMYK only) sRGB 8-bit RGB from LittleCMS without optimisation
  NAME.out  (CMYK only) the same with LittleCMS's default optimisation
The CMYK -> sRGB conversion uses the embedded profile, or the engine's
built-in generic CMYK profile when there is none, perceptual intent with
black point compensation (what FMXPaint does), to the engine's sRGB.
Also writes model.txt: LittleCMS Lab of the generic profile against FOGRA39.
"""
import ctypes, os, random, shutil, subprocess, sys
import numpy as np
from PIL import Image, ImageCms, features

OUT = sys.argv[1]
SYS = '/usr/share/color/icc'
F39 = SYS + '/colord/FOGRA39L_coated.icc'
SRGB_SYS = SYS + '/colord/sRGB.icc'
GENERIC = os.path.join(OUT, 'generic_cmyk.icc')
SRGB = os.path.join(OUT, 'builtin_srgb.icc')
for p in (F39, SRGB_SYS, GENERIC, SRGB):
    if not os.path.exists(p):
        sys.exit('missing ' + p + ' (run TestJpegCmyk --dump DIR first; needs colord profiles)')
HAVE_IM = shutil.which('convert') is not None
HAVE_TRAN = shutil.which('jpegtran') is not None

lc = ctypes.CDLL('liblcms2.so.2')
lc.cmsOpenProfileFromMem.restype = ctypes.c_void_p
lc.cmsOpenProfileFromMem.argtypes = [ctypes.c_char_p, ctypes.c_uint32]
lc.cmsCreateTransform.restype = ctypes.c_void_p
lc.cmsCreateTransform.argtypes = [ctypes.c_void_p, ctypes.c_uint32, ctypes.c_void_p, ctypes.c_uint32,
                                  ctypes.c_uint32, ctypes.c_uint32]
lc.cmsDoTransform.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_uint32]
lc.cmsDeleteTransform.argtypes = [ctypes.c_void_p]
lc.cmsCloseProfile.argtypes = [ctypes.c_void_p]
lc.cmsCreateLab4Profile.restype = ctypes.c_void_p
lc.cmsCreateLab4Profile.argtypes = [ctypes.c_void_p]
TYPE_RGB_8 = (4 << 16) | (3 << 3) | 1
TYPE_CMYK_8 = (6 << 16) | (4 << 3) | 1
TYPE_CMYK_DBL = (1 << 22) | (6 << 16) | (4 << 3) | 0
TYPE_Lab_DBL = (1 << 22) | (10 << 16) | (3 << 3) | 0
BPC_FLAG = 0x2000
NOOPT_FLAG = 0x0100


def lcms(src_icc, inp, n, flags, intent=0, it=TYPE_CMYK_8, ot=TYPE_RGB_8, dst=None, outsize=None):
    s = lc.cmsOpenProfileFromMem(src_icc, len(src_icc))
    if dst is None:
        db = open(SRGB, 'rb').read()
        d = lc.cmsOpenProfileFromMem(db, len(db))
    else:
        d = dst
    x = lc.cmsCreateTransform(s, it, d, ot, intent, flags)
    assert x, 'lcms transform failed'
    out = ctypes.create_string_buffer(outsize if outsize else n * 3)
    lc.cmsDoTransform(x, inp, out, n)
    lc.cmsDeleteTransform(x)
    lc.cmsCloseProfile(s)
    if dst is None:
        lc.cmsCloseProfile(d)
    return out.raw


def run(cmd):
    subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def J(name):
    return os.path.join(OUT, name)


# ------------------------------------------------------------ test images
random.seed(5)
w, h = 333, 217
yy, xx = np.mgrid[0:h, 0:w]
src1 = np.stack([(xx * 255 // (w - 1)), (yy * 255 // (h - 1)), ((xx + yy) * 7) % 256], 2).astype(np.uint8)
src1[60:150, 40:120] = (250, 30, 20)
src1[100:110, :] = 0
rng = np.random.default_rng(3)
noise = rng.integers(0, 255, (217, 333, 3), dtype=np.uint8)
src1 = np.where((xx > 250)[..., None], noise, src1).astype(np.uint8)
Image.fromarray(src1).save(J('src1.png'))
srcs = ['src1']
if HAVE_IM:
    run(['convert', 'wizard:', '-resize', '271x353!', J('src2.png')])
    run(['convert', '-size', '17x9', 'xc:orange', J('src3.png')])
    run(['convert', '-size', '1x1', 'xc:#00a0e0', J('src4.png')])
    srcs += ['src2', 'src3', 'src4']

names = []
if HAVE_IM:
    for s in srcs:
        for samp in ('1x1,1x1,1x1,1x1', '2x2,1x1,1x1,2x2', '2x1,1x1,1x1,2x1', '1x2,1x1,1x1,1x2',
                     '2x2,1x1,1x1,1x1', '4x1,2x1,1x1,1x1', '1x1,2x2,1x1,1x1'):
            for prof in ('p', 'n'):
                nm = '%s_ycck_%s_%s.jpg' % (s, samp.replace(',', '_'), prof)
                if prof == 'p':
                    run(['convert', J(s + '.png'), '-profile', SRGB_SYS, '-profile', F39,
                         '-sampling-factor', samp, '-quality', '88', J(nm)])
                else:
                    run(['convert', J(s + '.png'), '-colorspace', 'CMYK', '-sampling-factor', samp,
                         '-quality', '75', J(nm)])
                names.append(nm)
f39 = ImageCms.getOpenProfile(F39)
srgbp = ImageCms.createProfile('sRGB')
for s in srcs[:2]:
    im = Image.open(J(s + '.png')).convert('RGB')
    c = ImageCms.profileToProfile(im, srgbp, f39, outputMode='CMYK')
    for ss in (0, 1, 2):
        for nm, kw in (('%s_pil_cmyk_s%d_p.jpg', dict(quality=90, icc_profile=f39.tobytes())),
                       ('%s_pil_cmyk_s%d_p_prog.jpg', dict(quality=90, progressive=True, icc_profile=f39.tobytes())),
                       ('%s_pil_cmyk_s%d_n_rst.jpg', dict(quality=70, restart_marker_blocks=7))):
            c.save(J(nm % (s, ss)), subsampling=ss, **kw)
            names.append(nm % (s, ss))
    # no Adobe marker: plain CMYK (not inverted)
    d = open(J('%s_pil_cmyk_s0_p.jpg' % s), 'rb').read()
    i = d.find(b'\xff\xee')
    L = (d[i + 2] << 8) | d[i + 3]
    open(J('%s_pil_cmyk_noadobe.jpg' % s), 'wb').write(d[:i] + d[i + 2 + L:])
    names.append('%s_pil_cmyk_noadobe.jpg' % s)
if HAVE_TRAN:
    base = [n for n in names if ('2x2_1x1_1x1_2x2_p' in n or '_s2_p.jpg' in n or '4x1' in n or
                                 '1x2_1x1_1x1_1x2_n' in n or 'src3_ycck_2x2_1x1_1x1_1x1' in n)]
    for n in base:
        b = n[:-4]
        for suf, args in (('_prog', ['-progressive']), ('_rst3', ['-restart', '3']),
                          ('_prog_rst1', ['-restart', '1', '-progressive']), ('_rst2b', ['-restart', '2B'])):
            with open(J(b + suf + '.jpg'), 'wb') as f:
                subprocess.run(['jpegtran', '-copy', 'all'] + args + [J(n)], stdout=f, check=True)
            names.append(b + suf + '.jpg')
# RGB / gray
for s in srcs[:2]:
    im = Image.open(J(s + '.png')).convert('RGB')
    for ss, nm in ((0, '444'), (1, '422'), (2, '420')):
        im.save(J('%s_rgb_%s.jpg' % (s, nm)), quality=85, subsampling=ss)
        im.save(J('%s_rgb_%s_prog.jpg' % (s, nm)), quality=85, subsampling=ss, progressive=True)
        names += ['%s_rgb_%s.jpg' % (s, nm), '%s_rgb_%s_prog.jpg' % (s, nm)]
    im.convert('L').save(J(s + '_gray.jpg'), quality=80)
    im.convert('L').save(J(s + '_gray_prog.jpg'), quality=80, progressive=True)
    im.save(J(s + '_rgb_rst.jpg'), quality=85, restart_marker_blocks=5)
    names += [s + '_gray.jpg', s + '_gray_prog.jpg', s + '_rgb_rst.jpg']
    if HAVE_IM:
        run(['convert', J(s + '.png'), '-sampling-factor', '1x2,1x1,1x1', J(s + '_rgb_440.jpg')])
        run(['convert', J(s + '.png'), '-sampling-factor', '4x2,1x1,1x1', J(s + '_rgb_42x.jpg')])
        names += [s + '_rgb_440.jpg', s + '_rgb_42x.jpg']

# ------------------------------------------------------------ references
generic = open(GENERIC, 'rb').read()
lines = []
for nm in names:
    im = Image.open(J(nm))
    im.load()
    a = np.asarray(im)
    adobe = 'adobe' in im.info
    if im.mode == 'CMYK':
        raw = (255 - a).astype(np.uint8)       # Pillow always undoes Adobe inversion
        ink = raw if not adobe else a          # ink amounts, 0 = none
        icc = im.info.get('icc_profile') or generic
        inp = np.ascontiguousarray(ink).tobytes()
        n = a.shape[0] * a.shape[1]
        open(J(nm[:-4] + '.ex'), 'wb').write(lcms(icc, inp, n, BPC_FLAG | NOOPT_FLAG))
        open(J(nm[:-4] + '.out'), 'wb').write(lcms(icc, inp, n, BPC_FLAG))
        kind = 'cmyk'
    else:
        raw = a
        kind = im.mode.lower()
    np.ascontiguousarray(raw).tofile(J(nm[:-4] + '.raw'))
    lines.append('%s|%s|%d|%d|%d' % (nm, kind, im.width, im.height, int(adobe)))
open(J('cases.txt'), 'w').write('\n'.join(lines) + '\n')

# ------------------------------------------------------------ CMYK JPEG in a PDF
# Pillow writes CMYK as an Adobe (inverted) DCT image with /Decode [1 0 1 0 1 0 1 0],
# as Adobe tools do; expected = the patches through the generic profile
patches = [(100, 0, 0, 0), (0, 100, 0, 0), (0, 0, 100, 0), (0, 0, 0, 100), (100, 100, 0, 0),
           (0, 100, 100, 0), (40, 20, 60, 10), (20, 60, 30, 40), (0, 0, 0, 0)]
PW, PH = 64, 48
pa = np.zeros((PH, PW * len(patches), 4), np.uint8)
for i, p in enumerate(patches):
    pa[:, i * PW:(i + 1) * PW] = np.round(np.array(p) * 2.55)
Image.fromarray(pa, 'CMYK').save(J('patches_cmyk.pdf'), quality=95)
inp = bytes(int(round(v * 2.55)) for p in patches for v in p)
exp = lcms(generic, inp, len(patches), BPC_FLAG | NOOPT_FLAG)
open(J('patches_cmyk.txt'), 'w').write('%d %d %d\n' % (len(patches), PW, PH) +
                                       '\n'.join('%d %d %d' % tuple(exp[i * 3:i * 3 + 3]) for i in range(len(patches))) + '\n')

# ------------------------------------------------------------ model vs FOGRA39
g = np.linspace(0, 1, 6)
grid = np.array(np.meshgrid(g, g, g, g, indexing='ij')).reshape(4, -1).T * 100
inp = np.ascontiguousarray(grid, dtype=np.float64).tobytes()
n = len(grid)
labp = lc.cmsCreateLab4Profile(None)
res = {}
for nm, icc in (('generic', generic), ('fogra39', open(F39, 'rb').read())):
    out = lcms(icc, inp, n, NOOPT_FLAG, 1, TYPE_CMYK_DBL, TYPE_Lab_DBL, labp, n * 24)
    res[nm] = np.frombuffer(out, np.float64).reshape(-1, 3)
de = np.linalg.norm(res['generic'] - res['fogra39'], axis=1)
open(J('model.txt'), 'w').write('%.3f %.3f %.3f\n' % (de.mean(), np.percentile(de, 95), de.max()))
print('wrote %d JPEG cases to %s (libjpeg-turbo %s); generic vs FOGRA39 dE76 mean %.2f p95 %.2f max %.2f'
      % (len(names), OUT, features.version('libjpeg_turbo'), de.mean(), np.percentile(de, 95), de.max()))
