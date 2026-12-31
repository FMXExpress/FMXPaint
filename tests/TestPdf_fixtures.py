#!/usr/bin/env python3
"""
FMXPaint - PDF import fixtures for TestPdf.dpr (made by other producers).

usage: python3 TestPdf_fixtures.py <outdir>

Writes <name>.pdf plus references and a manifest.txt with lines
    <name> <check> <tolerance>
check:
    page    the page rebuilt from its images at native DPI must match
            <name>.ref.png (max abs error per channel <= tolerance)
    images  every image decoded at native size must match pdfimages -png
            output (<name>-NNN.png) within tolerance
    noimg   the page has no images (vector only); must not crash
    open    must open (page count > 0) and not crash
    encrypt must fail with a clear error
Needs: Pillow, pikepdf, img2pdf, qpdf, pdfimages (poppler). Missing tools
just mean fewer fixtures.
"""
import io, os, sys, zlib, base64, shutil, subprocess, struct

from PIL import Image

out = sys.argv[1]
os.makedirs(out, exist_ok=True)
manifest = []


def have(tool):
    return shutil.which(tool) is not None


def add(name, check, tol=0):
    manifest.append(f"{name} {check} {tol}")


def gradient(w, h, mode='RGB'):
    im = Image.new('RGB', (w, h))
    px = im.load()
    for y in range(h):
        for x in range(w):
            px[x, y] = ((x * 255) // max(1, w - 1), (y * 255) // max(1, h - 1),
                        ((x ^ y) * 7) & 255)
    return im.convert(mode) if mode != 'RGB' else im


def pdfimages(name):
    if not have('pdfimages'):
        return False
    subprocess.run(['pdfimages', '-png', os.path.join(out, name + '.pdf'),
                    os.path.join(out, name)], check=True)
    return True


# ---------------------------------------------------------------- Pillow
src = gradient(160, 120)
src.save(os.path.join(out, 'pil_rgb.pdf'), resolution=96)
add('pil_rgb', 'images', 8)         # JPEG: compared with libjpeg's decoding (pdfimages)
gp = gradient(97, 61).convert('P', palette=Image.ADAPTIVE, colors=50)
gp.save(os.path.join(out, 'pil_pal.pdf'), resolution=72)
gp.convert('RGB').save(os.path.join(out, 'pil_pal.ref.png'))
add('pil_pal', 'page', 0)
# multi-page
pages = [gradient(80, 60), gradient(60, 80).convert('L'), gradient(50, 50)]
pages[0].save(os.path.join(out, 'pil_multi.pdf'), save_all=True, append_images=pages[1:])
add('pil_multi', 'open', 0)

# ---------------------------------------------------------------- img2pdf
try:
    import img2pdf
    for nm, im in [('i2p_rgb', gradient(130, 90)),
                   ('i2p_gray', gradient(91, 67, 'L')),
                   ('i2p_pal', gradient(70, 50).convert('P', palette=Image.ADAPTIVE, colors=16)),
                   ('i2p_1bit', gradient(83, 41, 'L').point(lambda v: 255 if v > 128 else 0).convert('1'))]:
        b = io.BytesIO()
        im.save(b, 'PNG')
        with open(os.path.join(out, nm + '.pdf'), 'wb') as f:
            f.write(img2pdf.convert(b.getvalue()))
        im.convert('RGB').save(os.path.join(out, nm + '.ref.png'))
        add(nm, 'page', 0)
    # 16-bit grey PNG
    im16 = Image.new('I;16', (40, 30))
    im16.putdata([(x * 1600 + y * 13) & 0xFFFF for y in range(30) for x in range(40)])
    b = io.BytesIO()
    im16.save(b, 'PNG')
    with open(os.path.join(out, 'i2p_gray16.pdf'), 'wb') as f:
        f.write(img2pdf.convert(b.getvalue()))
    Image.frombytes('L', (40, 30), bytes((((x * 1600 + y * 13) & 0xFFFF) * 255 + 32767) // 65535
                                         for y in range(30) for x in range(40))).convert('RGB').save(
        os.path.join(out, 'i2p_gray16.ref.png'))
    add('i2p_gray16', 'page', 0)
    # JPEG passthrough
    b = io.BytesIO()
    gradient(120, 80).save(b, 'JPEG', quality=92)
    with open(os.path.join(out, 'i2p_jpeg.pdf'), 'wb') as f:
        f.write(img2pdf.convert(b.getvalue()))
    Image.open(io.BytesIO(b.getvalue())).convert('RGB').save(os.path.join(out, 'i2p_jpeg.ref.png'))
    add('i2p_jpeg', 'page', 8)
    b = io.BytesIO()
    gradient(64, 48).convert('CMYK').save(b, 'JPEG', quality=95)
    with open(os.path.join(out, 'i2p_cmykjpeg.pdf'), 'wb') as f:
        f.write(img2pdf.convert(b.getvalue()))
    add('i2p_cmykjpeg', 'open', 0)
except ImportError:
    pass

# ---------------------------------------------------------------- pikepdf hand-made
try:
    import pikepdf
    from pikepdf import Name, Dictionary, Array, Stream

    def lzw_encode(data):
        # PDF LZW, EarlyChange 1
        dict_ = {bytes([i]): i for i in range(256)}
        nxt = 258
        bits = 9
        outbits = []

        def emit(code):
            outbits.append((code, bits))
        emit(256)
        w = b''
        for c in data:
            wc = w + bytes([c])
            if wc in dict_:
                w = wc
            else:
                emit(dict_[w])
                dict_[wc] = nxt
                nxt += 1
                if nxt + 1 > (1 << bits) and bits < 12:
                    bits += 1
                if nxt >= 4094:
                    emit(256)
                    dict_ = {bytes([i]): i for i in range(256)}
                    nxt = 258
                    bits = 9
                w = bytes([c])
        if w:
            emit(dict_[w])
        emit(257)
        acc = 0
        n = 0
        res = bytearray()
        for code, b in outbits:
            acc = (acc << b) | code
            n += b
            while n >= 8:
                res.append((acc >> (n - 8)) & 255)
                n -= 8
        if n:
            res.append((acc << (8 - n)) & 255)
        return bytes(res)

    def rle_encode(data):
        res = bytearray()
        i = 0
        while i < len(data):
            j = i
            while j < len(data) and j - i < 128 and data[j] == data[i]:
                j += 1
            if j - i >= 2:
                res.append(257 - (j - i))
                res.append(data[i])
                i = j
            else:
                j = i
                while j < len(data) and j - i < 128 and not (j + 1 < len(data) and data[j] == data[j + 1]):
                    j += 1
                if j == i:
                    j = i + 1
                res.append(j - i - 1)
                res += data[i:j]
                i = j
        res.append(128)
        return bytes(res)

    def make_pdf(name, w, h, imgdict, data, content=None, page_w=None, page_h=None, extra=None,
                 rotate=0):
        pdf = pikepdf.new()
        img = Stream(pdf, data)
        img.Type = Name.XObject
        img.Subtype = Name.Image
        img.Width = w
        img.Height = h
        for k, v in imgdict.items():
            img[k] = v
        pw = page_w or w
        ph = page_h or h
        if content is None:
            content = f'q {pw} 0 0 {ph} 0 0 cm /Im0 Do Q'.encode()
        xobjs = Dictionary(Im0=img)
        if extra:
            for k, v in extra(pdf).items():
                xobjs[k] = v
        page = pikepdf.Page(Dictionary(Type=Name.Page, MediaBox=[0, 0, pw, ph],
                                       Resources=Dictionary(XObject=xobjs),
                                       Contents=Stream(pdf, content)))
        if rotate:
            page.obj.Rotate = rotate
        pdf.pages.append(page)
        pdf.save(os.path.join(out, name + '.pdf'), compress_streams=False,
                 object_stream_mode=pikepdf.ObjectStreamMode.disable)
        return pdf

    W, H = 48, 32
    rgb = gradient(W, H)
    raw = rgb.tobytes()
    # CMYK 8 bit Flate
    cmyk = bytearray()
    for i in range(0, len(raw), 3):
        r, g, b = raw[i], raw[i + 1], raw[i + 2]
        k = 255 - max(r, g, b)
        cmyk += bytes([255 - r - k if True else 0, 255 - g - k, 255 - b - k, k])
    make_pdf('pk_cmyk', W, H, {'/ColorSpace': Name.DeviceCMYK, '/BitsPerComponent': 8,
                                '/Filter': Name.FlateDecode}, zlib.compress(bytes(cmyk)))
    rgb.save(os.path.join(out, 'pk_cmyk.ref.png'))   # exact with the ISO 32000 formula
    add('pk_cmyk', 'page', 0)
    # RGB 16 bit
    raw16 = b''.join(bytes([v, (v * 37) & 255]) for v in raw)
    make_pdf('pk_rgb16', W, H, {'/ColorSpace': Name.DeviceRGB, '/BitsPerComponent': 16,
                                 '/Filter': Name.FlateDecode}, zlib.compress(raw16))
    Image.frombytes('RGB', (W, H), bytes((((v << 8) | ((v * 37) & 255)) * 255 + 32767) // 65535
                                         for v in raw)).save(os.path.join(out, 'pk_rgb16.ref.png'))
    add('pk_rgb16', 'page', 0)
    # gray 4 bit with inverted Decode
    gray = rgb.convert('L').tobytes()
    rows = []
    for y in range(H):
        row = bytearray()
        for x in range(0, W, 2):
            a = gray[y * W + x] >> 4
            b = gray[y * W + x + 1] >> 4 if x + 1 < W else 0
            row.append((a << 4) | b)
        rows.append(bytes(row))
    make_pdf('pk_gray4inv', W, H, {'/ColorSpace': Name.DeviceGray, '/BitsPerComponent': 4,
                                    '/Decode': [1, 0], '/Filter': Name.FlateDecode},
             zlib.compress(b''.join(rows)))
    Image.frombytes('L', (W, H), bytes(255 - (((gray[i] >> 4) * 255) // 15) for i in range(W * H))) \
        .convert('RGB').save(os.path.join(out, 'pk_gray4inv.ref.png'))
    add('pk_gray4inv', 'page', 1)
    # Indexed 2 bit
    pal = bytes([255, 0, 0, 0, 255, 0, 0, 0, 255, 250, 250, 20])
    idx = [((x // 6) + (y // 4)) % 4 for y in range(H) for x in range(W)]
    rows = bytearray()
    for y in range(H):
        acc = 0
        n = 0
        for x in range(W):
            acc = (acc << 2) | idx[y * W + x]
            n += 2
            if n == 8:
                rows.append(acc)
                acc = 0
                n = 0
        if n:
            rows.append(acc << (8 - n))
    make_pdf('pk_index2', W, H, {'/ColorSpace': Array([Name.Indexed, Name.DeviceRGB, 3,
                                                        pikepdf.String(pal)]),
                                  '/BitsPerComponent': 2, '/Filter': Name.FlateDecode},
             zlib.compress(bytes(rows)))
    Image.frombytes('RGB', (W, H), b''.join(pal[i * 3:i * 3 + 3] for i in idx)).save(
        os.path.join(out, 'pk_index2.ref.png'))
    add('pk_index2', 'page', 0)
    # LZW, ASCII85, RunLength, ASCIIHex, filter chains
    make_pdf('pk_lzw', W, H, {'/ColorSpace': Name.DeviceRGB, '/BitsPerComponent': 8,
                               '/Filter': Name.LZWDecode}, lzw_encode(raw))
    rgb.save(os.path.join(out, 'pk_lzw.ref.png'))
    add('pk_lzw', 'page', 0)
    big = gradient(300, 200)
    make_pdf('pk_lzwbig', 300, 200, {'/ColorSpace': Name.DeviceRGB, '/BitsPerComponent': 8,
                                      '/Filter': Name.LZWDecode}, lzw_encode(big.tobytes()))
    big.save(os.path.join(out, 'pk_lzwbig.ref.png'))
    add('pk_lzwbig', 'page', 0)
    make_pdf('pk_a85', W, H, {'/ColorSpace': Name.DeviceRGB, '/BitsPerComponent': 8,
                               '/Filter': Array([Name.ASCII85Decode, Name.FlateDecode])},
             base64.a85encode(zlib.compress(raw), adobe=True)[2:])
    rgb.save(os.path.join(out, 'pk_a85.ref.png'))
    add('pk_a85', 'page', 0)
    make_pdf('pk_rle', W, H, {'/ColorSpace': Name.DeviceRGB, '/BitsPerComponent': 8,
                               '/Filter': Name.RunLengthDecode}, rle_encode(raw))
    rgb.save(os.path.join(out, 'pk_rle.ref.png'))
    add('pk_rle', 'page', 0)
    make_pdf('pk_ahx', W, H, {'/ColorSpace': Name.DeviceRGB, '/BitsPerComponent': 8,
                               '/Filter': Name.ASCIIHexDecode}, raw.hex().encode() + b'>')
    rgb.save(os.path.join(out, 'pk_ahx.ref.png'))
    add('pk_ahx', 'page', 0)
    # PNG predictor (Up) with Flate
    pr = bytearray()
    prev = bytes(W * 3)
    for y in range(H):
        row = raw[y * W * 3:(y + 1) * W * 3]
        pr.append(2)
        pr += bytes((row[i] - prev[i]) & 255 for i in range(W * 3))
        prev = row
    make_pdf('pk_pred', W, H, {'/ColorSpace': Name.DeviceRGB, '/BitsPerComponent': 8,
                                '/Filter': Name.FlateDecode,
                                '/DecodeParms': Dictionary(Predictor=12, Colors=3, Columns=W,
                                                           BitsPerComponent=8)},
             zlib.compress(bytes(pr)))
    rgb.save(os.path.join(out, 'pk_pred.ref.png'))
    add('pk_pred', 'page', 0)
    # TIFF predictor
    tp = bytearray(raw)
    for y in range(H):
        for x in range(W - 1, 0, -1):
            for c in range(3):
                i = (y * W + x) * 3 + c
                tp[i] = (raw[i] - raw[i - 3]) & 255
    make_pdf('pk_tiffpred', W, H, {'/ColorSpace': Name.DeviceRGB, '/BitsPerComponent': 8,
                                    '/Filter': Name.FlateDecode,
                                    '/DecodeParms': Dictionary(Predictor=2, Colors=3, Columns=W)},
             zlib.compress(bytes(tp)))
    rgb.save(os.path.join(out, 'pk_tiffpred.ref.png'))
    add('pk_tiffpred', 'page', 0)

    # SMask over white
    def smask_extra(pdf):
        return {}
    pdf = pikepdf.new()
    alpha = bytes(((x * 255) // (W - 1)) for y in range(H) for x in range(W))
    sm = Stream(pdf, zlib.compress(alpha))
    sm.Type = Name.XObject; sm.Subtype = Name.Image; sm.Width = W; sm.Height = H
    sm.ColorSpace = Name.DeviceGray; sm.BitsPerComponent = 8; sm.Filter = Name.FlateDecode
    img = Stream(pdf, zlib.compress(raw))
    img.Type = Name.XObject; img.Subtype = Name.Image; img.Width = W; img.Height = H
    img.ColorSpace = Name.DeviceRGB; img.BitsPerComponent = 8; img.Filter = Name.FlateDecode
    img.SMask = sm
    page = pikepdf.Page(Dictionary(Type=Name.Page, MediaBox=[0, 0, W, H],
                                   Resources=Dictionary(XObject=Dictionary(Im0=img)),
                                   Contents=Stream(pdf, f'q {W} 0 0 {H} 0 0 cm /Im0 Do Q'.encode())))
    pdf.pages.append(page)
    pdf.save(os.path.join(out, 'pk_smask.pdf'))
    ref = Image.new('RGB', (W, H), (255, 255, 255))
    ref.paste(rgb, (0, 0), Image.frombytes('L', (W, H), alpha))
    ref.save(os.path.join(out, 'pk_smask.ref.png'))
    add('pk_smask', 'page', 2)
    # colour key mask: hide pixels whose red < 128
    make_pdf('pk_colorkey', W, H, {'/ColorSpace': Name.DeviceRGB, '/BitsPerComponent': 8,
                                    '/Filter': Name.FlateDecode,
                                    '/Mask': [0, 127, 0, 255, 0, 255]}, zlib.compress(raw))
    ref = rgb.copy()
    rp = ref.load()
    for y in range(H):
        for x in range(W):
            if rp[x, y][0] <= 127:
                rp[x, y] = (255, 255, 255)
    ref.save(os.path.join(out, 'pk_colorkey.ref.png'))
    add('pk_colorkey', 'page', 0)
    # stencil (ImageMask) painted in a fill colour, inline image, form XObject
    stencil_rows = bytearray()
    bits = [[1 if ((x // 4 + y // 4) % 2) else 0 for x in range(W)] for y in range(H)]
    for y in range(H):
        acc = 0
        for x in range(W):
            acc = (acc << 1) | bits[y][x]
        stencil_rows += acc.to_bytes(W // 8, 'big')
    content = (f'0 0 1 rg q {W} 0 0 {H} 0 0 cm BI /W {W} /H {H} /IM true /BPC 1 ID '.encode() +
               bytes(stencil_rows) + b'\nEI Q')
    pdf = pikepdf.new()
    page = pikepdf.Page(Dictionary(Type=Name.Page, MediaBox=[0, 0, W, H],
                                   Resources=Dictionary(), Contents=Stream(pdf, content)))
    pdf.pages.append(page)
    pdf.save(os.path.join(out, 'pk_inline_stencil.pdf'))
    ref = Image.new('RGB', (W, H), (255, 255, 255))
    rp = ref.load()
    for y in range(H):
        for x in range(W):
            if bits[y][x] == 0:
                rp[x, y] = (0, 0, 255)
    ref.save(os.path.join(out, 'pk_inline_stencil.ref.png'))
    add('pk_inline_stencil', 'page', 0)
    # inline RGB image with abbreviations, inside a form XObject placed at an offset
    pdf = pikepdf.new()
    iw, ih = 16, 8
    sub = gradient(iw, ih)
    inl = (f'q {iw} 0 0 {ih} 0 0 cm BI /W {iw} /H {ih} /CS /RGB /BPC 8 /F /AHx ID '.encode() +
           sub.tobytes().hex().encode() + b'> EI Q')
    form = Stream(pdf, inl)
    form.Type = Name.XObject; form.Subtype = Name.Form; form.BBox = [0, 0, iw, ih]
    form.Matrix = [1, 0, 0, 1, 8, 4]
    page = pikepdf.Page(Dictionary(Type=Name.Page, MediaBox=[0, 0, 32, 16],
                                   Resources=Dictionary(XObject=Dictionary(Fm0=form)),
                                   Contents=Stream(pdf, b'/Fm0 Do')))
    pdf.pages.append(page)
    pdf.save(os.path.join(out, 'pk_form_inline.pdf'))
    ref = Image.new('RGB', (32, 16), (255, 255, 255))
    ref.paste(sub, (8, 16 - 4 - ih))
    ref.save(os.path.join(out, 'pk_form_inline.ref.png'))
    add('pk_form_inline', 'page', 0)
    # rotated page
    make_pdf('pk_rot90', W, H, {'/ColorSpace': Name.DeviceRGB, '/BitsPerComponent': 8,
                                 '/Filter': Name.FlateDecode}, zlib.compress(raw), rotate=90)
    rgb.transpose(Image.ROTATE_270).save(os.path.join(out, 'pk_rot90.ref.png'))
    add('pk_rot90', 'page', 0)
    # two images side by side on a bigger page, at 2x2 user units per pixel (36 dpi)
    def two_extra(pdf):
        s2 = Stream(pdf, zlib.compress(rgb.convert('L').tobytes()))
        s2.Type = Name.XObject; s2.Subtype = Name.Image; s2.Width = W; s2.Height = H
        s2.ColorSpace = Name.DeviceGray; s2.BitsPerComponent = 8; s2.Filter = Name.FlateDecode
        return {'/Im1': s2}
    make_pdf('pk_two', W, H, {'/ColorSpace': Name.DeviceRGB, '/BitsPerComponent': 8,
                               '/Filter': Name.FlateDecode}, zlib.compress(raw),
             content=f'q {W*2} 0 0 {H*2} 0 0 cm /Im0 Do Q q {W*2} 0 0 {H*2} {W*2} 0 cm /Im1 Do Q'.encode(),
             page_w=W * 4, page_h=H * 2, extra=two_extra)
    ref = Image.new('RGB', (W * 2, H), (255, 255, 255))
    ref.paste(rgb, (0, 0))
    ref.paste(rgb.convert('L').convert('RGB'), (W, 0))
    ref.save(os.path.join(out, 'pk_two.ref.png'))
    add('pk_two', 'page', 0)
    # Separation and Lab: compared against pdfimages
    make_pdf('pk_sep', W, H, {'/ColorSpace': Array([Name.Separation, Name('/Spot'), Name.DeviceGray,
                                                     Dictionary(FunctionType=2, Domain=[0, 1],
                                                                C0=[1], C1=[0], N=1)]),
                               '/BitsPerComponent': 8, '/Filter': Name.FlateDecode},
             zlib.compress(gray))
    add('pk_sep', 'images', 1)
    # ICCBased (N 3) and CalRGB
    icc = Stream(pikepdf.new(), b'')
    make_pdf('pk_calrgb', W, H, {'/ColorSpace': Array([Name.CalRGB, Dictionary(WhitePoint=[0.9505, 1, 1.089])]),
                                  '/BitsPerComponent': 8, '/Filter': Name.FlateDecode}, zlib.compress(raw))
    rgb.save(os.path.join(out, 'pk_calrgb.ref.png'))
    add('pk_calrgb', 'page', 0)
    # damaged CCITT data: must fail gracefully
    make_pdf('pk_ccitt', W, H, {'/ColorSpace': Name.DeviceGray, '/BitsPerComponent': 1,
                                 '/Filter': Name.CCITTFaxDecode,
                                 '/DecodeParms': Dictionary(K=-1, Columns=W, Rows=H)},
             b'\x00' * 20)
    add('pk_ccitt', 'open', 0)
except ImportError:
    pass

# ---------------------------------------------------------------- qpdf transforms
if have('qpdf'):
    base = os.path.join(out, 'i2p_rgb.pdf') if os.path.exists(os.path.join(out, 'i2p_rgb.pdf')) \
        else os.path.join(out, 'pk_lzw.pdf')
    ref = base[:-4] + '.ref.png'
    for nm, args in [('qp_objstm', ['--object-streams=generate']),
                     ('qp_qdf', ['--qdf', '--object-streams=disable']),
                     ('qp_linear', ['--linearize']),
                     ('qp_rc4_40', ['--encrypt', '', 'owner', '40', '--']),
                     ('qp_rc4_128', ['--encrypt', '', 'owner', '128', '--use-aes=n', '--']),
                     ('qp_aes128', ['--encrypt', '', 'owner', '128', '--use-aes=y', '--']),
                     ('qp_aes256', ['--encrypt', '', 'owner', '256', '--']),
                     ('qp_aes256_objstm', ['--object-streams=generate', '--encrypt', '', 'owner', '256', '--'])]:
        r = subprocess.run(['qpdf', '--allow-weak-crypto'] + args + [base, os.path.join(out, nm + '.pdf')],
                           capture_output=True)
        if r.returncode in (0, 3):
            shutil.copy(ref, os.path.join(out, nm + '.ref.png'))
            add(nm, 'page', 0)
    r = subprocess.run(['qpdf', '--allow-weak-crypto', '--encrypt', 'secret', 'owner', '128', '--',
                        base, os.path.join(out, 'qp_userpw.pdf')], capture_output=True)
    if r.returncode in (0, 3):
        add('qp_userpw', 'encrypt', 0)

# ---------------------------------------------------------------- incremental update / broken xref
if os.path.exists(os.path.join(out, 'pk_lzw.pdf')):
    data = open(os.path.join(out, 'pk_lzw.pdf'), 'rb').read()
    # incremental update: the image becomes a grey Flate image
    import re
    m = re.search(rb'(\d+) 0 obj\s*<<[^>]*?/Subtype\s*/Image', data, re.S)
    num = int(m.group(1))
    sx = int(re.findall(rb'startxref\s+(\d+)', data)[-1])
    size = int(re.findall(rb'/Size (\d+)', data)[-1])
    root = re.findall(rb'/Root (\d+ \d+ R)', data)[-1]
    g = gradient(48, 32, 'L').tobytes()
    body = zlib.compress(g)
    obj = (f'{num} 0 obj\n<< /Type /XObject /Subtype /Image /Width 48 /Height 32 /ColorSpace /DeviceGray '
           f'/BitsPerComponent 8 /Filter /FlateDecode /Length {len(body)} >>\nstream\n').encode() + body + \
        b'\nendstream\nendobj\n'
    upd = bytearray(data)
    if not upd.endswith(b'\n'):
        upd += b'\n'
    ofs = len(upd)
    upd += obj
    xref = len(upd)
    upd += f'xref\n0 1\n0000000000 65535 f \n{num} 1\n{ofs:010d} 00000 n \n'.encode()
    upd += f'trailer\n<< /Size {size} /Root '.encode() + root + f' /Prev {sx} >>\nstartxref\n{xref}\n%%EOF\n'.encode()
    open(os.path.join(out, 'inc_update.pdf'), 'wb').write(upd)
    Image.frombytes('L', (48, 32), g).convert('RGB').save(os.path.join(out, 'inc_update.ref.png'))
    add('inc_update', 'page', 0)
    # broken: startxref points nowhere
    bad = bytearray(data)
    i = bad.rfind(b'startxref')
    bad[i + 10:] = b'999999\n%%EOF\n'
    open(os.path.join(out, 'broken_startxref.pdf'), 'wb').write(bad)
    shutil.copy(os.path.join(out, 'pk_lzw.ref.png'), os.path.join(out, 'broken_startxref.ref.png'))
    add('broken_startxref', 'page', 0)
    # broken: every xref offset shifted
    bad = bytearray(data)
    xi = bad.rfind(b'\nxref')
    bad = bad[:xi] + re.sub(rb'(\d{10}) 00000 n', lambda mm: b'%010d 00000 n' % (int(mm.group(1)) + 7),
                            bytes(bad[xi:]))
    open(os.path.join(out, 'broken_offsets.pdf'), 'wb').write(bad)
    shutil.copy(os.path.join(out, 'pk_lzw.ref.png'), os.path.join(out, 'broken_offsets.ref.png'))
    add('broken_offsets', 'page', 0)
    # no xref at all, junk before the header
    bad = b'JUNK' * 10 + data[:data.rfind(b'\nxref')] + b'\n%%EOF\n'
    open(os.path.join(out, 'broken_noxref.pdf'), 'wb').write(bad)
    shutil.copy(os.path.join(out, 'pk_lzw.ref.png'), os.path.join(out, 'broken_noxref.ref.png'))
    add('broken_noxref', 'page', 0)

# ---------------------------------------------------------------- vector-only page (cairo via rsvg)
if have('rsvg-convert'):
    svg = os.path.join(out, 'vec.svg')
    open(svg, 'w').write('<svg xmlns="http://www.w3.org/2000/svg" width="100" height="80">'
                         '<circle cx="50" cy="40" r="30" fill="red"/></svg>')
    subprocess.run(['rsvg-convert', '-f', 'pdf', '-o', os.path.join(out, 'cairo_vector.pdf'), svg], check=True)
    add('cairo_vector', 'noimg', 0)

# pdfimages references
for line in manifest:
    nm, check, tol = line.split()
    if check == 'images':
        pdfimages(nm)

open(os.path.join(out, 'manifest.txt'), 'w').write('\n'.join(manifest) + '\n')
print(len(manifest), 'fixtures')
