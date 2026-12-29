#!/usr/bin/env python3
"""Writes the SVG test corpus for TestSvg and renders reference images.

usage: TestSvg_corpus.py <outdir>

For every case <name>.svg is written with <name>.resvg.png (resvg) and,
when rsvg-convert is installed, <name>.rsvg.png. manifest.txt lists
"name width height min_psnr". Everything is generated here, nothing is
copied from other projects.
"""
import base64, gzip, io, os, shutil, subprocess, sys

out = sys.argv[1]
os.makedirs(out, exist_ok=True)

def png_b64(w, h, fn):
    from PIL import Image
    im = Image.new('RGBA', (w, h))
    for y in range(h):
        for x in range(w):
            im.putpixel((x, y), fn(x, y))
    b = io.BytesIO()
    im.save(b, 'PNG')
    return base64.b64encode(b.getvalue()).decode()

def jpg_b64(w, h):
    from PIL import Image
    im = Image.new('RGB', (w, h))
    for y in range(h):
        for x in range(w):
            im.putpixel((x, y), (x * 255 // w, y * 255 // h, 128))
    b = io.BytesIO()
    im.save(b, 'JPEG', quality=95)
    return base64.b64encode(b.getvalue()).decode()

HEAD = '<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" '

cases = []
def case(name, body, w=200, h=200, attrs=None, psnr=30.0, raw=None):
    if raw is None:
        a = attrs if attrs is not None else f'width="{w}" height="{h}"'
        raw = HEAD + a + '>\n' + body + '\n</svg>\n'
    cases.append((name, raw, w, h, psnr))

case('rect_basic', '<rect x="20" y="30" width="120" height="80" fill="#3366cc"/>')
case('rect_round', '<rect x="20" y="20" width="160" height="120" rx="30" ry="15" fill="orange" stroke="navy" stroke-width="6"/>')
case('circle_ellipse', '<circle cx="70" cy="70" r="50" fill="red"/><ellipse cx="130" cy="140" rx="60" ry="30" fill="green" fill-opacity="0.6"/>')
case('lines', '<line x1="10" y1="10" x2="190" y2="60" stroke="black" stroke-width="3"/>'
     '<line x1="10" y1="100" x2="190" y2="100" stroke="blue" stroke-width="12" stroke-linecap="round"/>'
     '<line x1="20" y1="150" x2="180" y2="150" stroke="purple" stroke-width="12" stroke-linecap="square"/>')
case('polyline_joins', '<polyline points="20,180 60,40 100,160 140,30 180,170" fill="none" stroke="#222" stroke-width="14" stroke-linejoin="miter"/>'
     '<polyline points="20,100 60,20 100,90" fill="none" stroke="red" stroke-width="8" stroke-linejoin="round" transform="translate(0,90)"/>')
case('joins_bevel', '<polyline points="30,170 100,30 170,170" fill="none" stroke="teal" stroke-width="24" stroke-linejoin="bevel"/>')
case('miterlimit', '<polyline points="20,180 100,150 180,180" fill="none" stroke="black" stroke-width="10" stroke-miterlimit="1"/>'
     '<polyline points="20,100 100,70 180,100" fill="none" stroke="black" stroke-width="10" stroke-miterlimit="20"/>')
case('polygon_star_nonzero', '<polygon points="100,10 40,190 190,70 10,70 160,190" fill="gold" stroke="black" stroke-width="2"/>')
case('polygon_star_evenodd', '<polygon points="100,10 40,190 190,70 10,70 160,190" fill="gold" fill-rule="evenodd"/>')
case('path_cubic', '<path d="M20,180 C20,20 180,20 180,180 S100,100 60,150 Z" fill="#8a2be2" stroke="black" stroke-width="2"/>')
case('path_quad', '<path d="M10,100 Q55,10 100,100 T190,100" fill="none" stroke="crimson" stroke-width="5"/>'
     '<path d="m20 150 q30-40 60 0 t60 0 t40 0" fill="none" stroke="blue" stroke-width="3"/>')
case('path_relative_hv', '<path d="m20 20 h100 v60 h-50 v60 h-50 z" fill="lime" stroke="darkgreen" stroke-width="4"/>'
     '<path d="M150 20 l30 0 0 30 -30 0z M150 80 L180 80 180 110z" fill="black"/>')
case('path_arcs', '<path d="M30,100 A70,50 0 0,1 170,100" fill="none" stroke="black" stroke-width="4"/>'
     '<path d="M30,120 A70,50 0 1,0 170,120" fill="none" stroke="red" stroke-width="4"/>'
     '<path d="M60,40 a20,30 30 1,1 40,0 z" fill="steelblue"/>')
case('path_arc_scaled', '<path d="M20,100 A10,10 0 0,1 180,100" fill="tomato" stroke="black"/>')  # radii too small: scaled up
case('path_compact', '<path d="M10-10l20.5.5.5-20zM40,40h-.5e1v10.0e+0z" transform="translate(50,80) scale(3)" fill="#f0f"/>')
case('transforms', '<g transform="translate(100,100) rotate(30)"><rect x="-40" y="-20" width="80" height="40" fill="blue"/></g>'
     '<rect x="10" y="10" width="40" height="40" fill="red" transform="skewX(20)"/>'
     '<rect x="130" y="140" width="40" height="40" fill="green" transform="rotate(45 150 160)"/>'
     '<circle cx="0" cy="0" r="10" transform="matrix(2 0 0 1 40 170)" fill="black"/>')
case('viewbox_meet', '<rect x="0" y="0" width="100" height="50" fill="navy"/><circle cx="50" cy="25" r="20" fill="yellow"/>',
     attrs='width="200" height="200" viewBox="0 0 100 50"')
case('viewbox_slice', '<rect x="0" y="0" width="100" height="50" fill="navy"/><circle cx="50" cy="25" r="20" fill="yellow"/>',
     attrs='width="200" height="200" viewBox="0 0 100 50" preserveAspectRatio="xMinYMin slice"')
case('viewbox_none', '<circle cx="50" cy="50" r="45" fill="purple"/>', w=240, h=120,
     attrs='width="240" height="120" viewBox="0 0 100 100" preserveAspectRatio="none"')
case('viewbox_only', '<rect x="10" y="10" width="80" height="60" fill="brown"/>', w=100, h=80,
     attrs='viewBox="0 0 100 80"')
case('units', '<rect x="0.5in" y="1cm" width="20mm" height="30pt" fill="olive"/><rect x="10" y="120" width="5pc" height="2em" font-size="10" fill="maroon"/>',
     attrs='width="200" height="200"')
case('opacity_group', '<g opacity="0.5"><rect x="20" y="20" width="100" height="100" fill="red"/><rect x="70" y="70" width="100" height="100" fill="blue"/></g>')
case('opacity_shape', '<rect x="20" y="20" width="120" height="120" fill="red" stroke="black" stroke-width="20" opacity="0.5"/>'
     '<circle cx="140" cy="140" r="50" fill="green" stroke-opacity="0.3" stroke="blue" stroke-width="10" fill-opacity="0.7"/>')
case('dasharray', '<line x1="10" y1="30" x2="190" y2="30" stroke="black" stroke-width="6" stroke-dasharray="20 10"/>'
     '<line x1="10" y1="70" x2="190" y2="70" stroke="red" stroke-width="6" stroke-dasharray="15" stroke-dashoffset="7"/>'
     '<circle cx="100" cy="140" r="45" fill="none" stroke="blue" stroke-width="5" stroke-dasharray="5 10 20"/>'
     '<line x1="10" y1="190" x2="190" y2="190" stroke="green" stroke-width="8" stroke-dasharray="0 16" stroke-linecap="round"/>',
     psnr=27.0)  # dash ends on the circle depend on each renderer's arc length estimate
case('linear_gradient', '<defs><linearGradient id="g" x1="0" y1="0" x2="1" y2="0"><stop offset="0" stop-color="red"/>'
     '<stop offset="0.5" stop-color="yellow"/><stop offset="1" stop-color="blue"/></linearGradient></defs>'
     '<rect x="10" y="10" width="180" height="80" fill="url(#g)"/>'
     '<linearGradient id="v" x1="0%" y1="0%" x2="0%" y2="100%"><stop offset="0%" stop-color="#000"/><stop offset="100%" stop-color="#fff" stop-opacity="0.2"/></linearGradient>'
     '<circle cx="100" cy="150" r="45" fill="url(#v)"/>')
case('linear_userspace_spread', '<defs><linearGradient id="a" gradientUnits="userSpaceOnUse" x1="50" y1="0" x2="80" y2="0" spreadMethod="reflect">'
     '<stop offset="0" stop-color="navy"/><stop offset="1" stop-color="cyan"/></linearGradient>'
     '<linearGradient id="b" href="#a" spreadMethod="repeat" gradientTransform="rotate(45 100 150)"/></defs>'
     '<rect x="0" y="0" width="200" height="95" fill="url(#a)"/><rect x="0" y="105" width="200" height="95" fill="url(#b)"/>')
case('radial_gradient', '<defs><radialGradient id="r"><stop offset="0" stop-color="white"/><stop offset="1" stop-color="darkred"/></radialGradient>'
     '<radialGradient id="f" cx="0.5" cy="0.5" r="0.5" fx="0.3" fy="0.3"><stop offset="0" stop-color="yellow"/><stop offset="0.7" stop-color="orange"/><stop offset="1" stop-color="black"/></radialGradient></defs>'
     '<circle cx="55" cy="55" r="45" fill="url(#r)"/><rect x="100" y="100" width="90" height="90" fill="url(#f)"/>'
     '<ellipse cx="50" cy="150" rx="40" ry="25" fill="url(#r)"/>')
case('radial_userspace', '<radialGradient id="r" gradientUnits="userSpaceOnUse" cx="100" cy="100" r="40" spreadMethod="reflect">'
     '<stop offset="0" stop-color="#0a0"/><stop offset="1" stop-color="#ff0"/></radialGradient>'
     '<rect width="200" height="200" fill="url(#r)"/>')
case('gradient_stroke', '<linearGradient id="g"><stop offset="0" stop-color="red"/><stop offset="1" stop-color="blue"/></linearGradient>'
     '<rect x="30" y="30" width="140" height="140" fill="none" stroke="url(#g)" stroke-width="20"/>')
case('use_symbol', '<defs><symbol id="s" viewBox="0 0 10 10"><circle cx="5" cy="5" r="4" fill="currentColor"/></symbol>'
     '<g id="pair"><rect width="30" height="30" fill="teal"/><rect x="35" width="30" height="30" fill="coral"/></g></defs>'
     '<use xlink:href="#s" x="10" y="10" width="80" height="80" color="purple"/>'
     '<use href="#s" x="110" y="10" width="40" height="80" style="color:green"/>'
     '<use xlink:href="#pair" x="20" y="120"/><use xlink:href="#pair" transform="translate(100 150) scale(1.2 0.8)"/>')
case('css_styles', '<style type="text/css"><![CDATA[ rect { fill: #ccc } .red { fill: red; stroke: black; stroke-width: 3 }'
     ' #special { fill: blue } g.box > circle { fill: orange } g circle.x { fill-opacity: 0.4 } /* comment */ ]]></style>'
     '<rect x="10" y="10" width="50" height="50"/><rect class="red" x="70" y="10" width="50" height="50"/>'
     '<rect id="special" class="red" x="130" y="10" width="50" height="50"/>'
     '<g class="box"><circle cx="40" cy="120" r="25"/><circle class="x" cx="100" cy="120" r="25"/></g>'
     '<rect x="130" y="100" width="50" height="50" style="fill:rgb(10%,80%,30%);stroke:#00f8;stroke-width:4" fill="red"/>')
case('colors', '<rect x="0" y="0" width="50" height="50" fill="#abc"/><rect x="50" y="0" width="50" height="50" fill="#a0b0c0"/>'
     '<rect x="100" y="0" width="50" height="50" fill="rgb(200, 100, 50)"/><rect x="150" y="0" width="50" height="50" fill="rgba(0,0,255,0.5)"/>'
     '<rect x="0" y="50" width="50" height="50" fill="hsl(120, 100%, 25%)"/><rect x="50" y="50" width="50" height="50" fill="cornflowerblue"/>'
     '<rect x="100" y="50" width="50" height="50" fill="rebeccapurple"/><rect x="150" y="50" width="50" height="50" fill="#ff000080"/>'
     '<g color="sienna"><rect x="0" y="100" width="50" height="50" fill="currentColor"/></g>'
     '<rect x="50" y="100" width="50" height="50" fill="transparent" stroke="hsla(240,100%,50%,0.5)" stroke-width="10"/>'
     '<rect x="100" y="100" width="50" height="50" fill="url(#missing) goldenrod"/>'
     '<rect x="150" y="100" width="50" height="50" fill="none" stroke="darkslategray" stroke-width="4"/>')
case('inherit', '<g fill="red" stroke="black" stroke-width="5"><rect x="20" y="20" width="60" height="60"/>'
     '<g fill="blue" stroke="none"><circle cx="140" cy="50" r="30"/><rect x="20" y="110" width="60" height="60" fill="inherit" stroke="green"/></g></g>')
case('clip_path', '<clipPath id="c"><circle cx="100" cy="100" r="70"/></clipPath>'
     '<g clip-path="url(#c)"><rect width="100" height="200" fill="red"/><rect x="100" width="100" height="200" fill="blue"/></g>')
case('clip_bbox_units', '<clipPath id="c" clipPathUnits="objectBoundingBox"><rect x="0.25" y="0.25" width="0.5" height="0.5" transform="rotate(10 .5 .5)"/></clipPath>'
     '<rect x="20" y="20" width="160" height="160" fill="green" clip-path="url(#c)"/>')
case('clip_evenodd', '<clipPath id="c"><path d="M20,20 h160 v160 h-160z M60,60 v80 h80 v-80z" clip-rule="evenodd"/></clipPath>'
     '<rect width="200" height="200" fill="purple" clip-path="url(#c)"/>')
case('mask_luminance', '<mask id="m"><rect width="200" height="200" fill="white"/><circle cx="100" cy="100" r="50" fill="black"/>'
     '<rect x="0" y="150" width="200" height="50" fill="#808080"/></mask>'
     '<rect width="200" height="200" fill="darkorange" mask="url(#m)"/>')
case('nested_svg', '<svg x="20" y="20" width="80" height="80" viewBox="0 0 10 10"><circle cx="5" cy="5" r="7" fill="red"/></svg>'
     '<svg x="110" y="110" width="80" height="80" overflow="visible"><circle cx="40" cy="40" r="50" fill="blue" fill-opacity="0.5"/></svg>')
case('image_png', '<image x="20" y="20" width="160" height="160" preserveAspectRatio="none" xlink:href="data:image/png;base64,'
     + png_b64(8, 8, lambda x, y: (x * 32, y * 32, 200, 255 if (x + y) % 3 else 128)) + '"/>', psnr=22.0)
case('image_jpeg', '<image x="10" y="10" width="180" height="120" xlink:href="data:image/jpeg;base64,' + jpg_b64(60, 40) + '"/>', psnr=28.0)
case('entities', '<!DOCTYPE svg [ <!ENTITY col "#4682b4"> ]>', raw='<?xml version="1.0"?>\n<!DOCTYPE svg [ <!ENTITY col "#4682b4"> ]>\n'
     + HEAD + 'width="200" height="200"><!-- comment --><rect x="10" y="10" width="180" height="180" fill="&col;"/>'
     '<rect x="50" y="50" width="100" height="100" fill="&#x23;fff"/></svg>')
case('svg_prefix', '', raw='<svg:svg xmlns:svg="http://www.w3.org/2000/svg" width="200" height="200">'
     '<svg:circle cx="100" cy="100" r="80" fill="indigo"/></svg:svg>')
case('display_visibility', '<rect x="10" y="10" width="80" height="80" fill="red" display="none"/>'
     '<g visibility="hidden"><rect x="110" y="10" width="80" height="80" fill="red"/>'
     '<rect x="110" y="110" width="80" height="80" fill="green" visibility="visible"/></g>'
     '<rect x="10" y="110" width="80" height="80" fill="blue"/>')
case('thin_lines', ''.join(f'<line x1="{5+i*10}" y1="10" x2="{5+i*10+50}" y2="190" stroke="black" stroke-width="{0.3+i*0.15:.2f}"/>' for i in range(14)))
case('many_shapes', ''.join(f'<circle cx="{(i*37)%200}" cy="{(i*53)%200}" r="{5+(i*7)%25}" fill="hsl({(i*29)%360},70%,50%)" fill-opacity="0.7"/>' for i in range(60)))
case('large_scale', '<g transform="scale(10)"><path d="M2,2 L18,2 L10,18 Z" fill="none" stroke="black" stroke-width="0.8" stroke-linejoin="round"/></g>')
case('stroke_nonuniform', '<g transform="scale(3,1)"><circle cx="33" cy="100" r="25" fill="none" stroke="black" stroke-width="4"/></g>')
case('zero_and_degenerate', '<rect width="0" height="10" fill="red"/><circle r="0" fill="red"/><path d="" fill="red"/>'
     '<path d="M50,50" stroke="red"/><path d="M10,10 L190,190 Z" stroke="black" stroke-width="4"/><polyline points="1" stroke="red"/>')
case('path_error_partial', '<path d="M20,20 L180,20 L180,180 L20,180 Z M50,50 L 150 X 30" fill="cadetblue"/>')
case('gradient_bbox_transform', '<linearGradient id="g" gradientTransform="rotate(90 .5 .5)"><stop offset="0" stop-color="#f00"/><stop offset="1" stop-color="#00f"/></linearGradient>'
     '<rect x="20" y="40" width="160" height="120" fill="url(#g)" stroke="black"/>')
case('stop_style', '<linearGradient id="g"><stop offset="0%" style="stop-color:lime;stop-opacity:1"/><stop offset="40%" stop-color="black"/>'
     '<stop offset="30%" stop-color="white"/><stop offset="100%" style="stop-color:#00f;stop-opacity:0.3"/></linearGradient>'
     '<rect width="200" height="200" fill="url(#g)"/>')

manifest = []
have_rsvg = shutil.which('rsvg-convert') is not None
import resvg_py
for name, raw, w, h, psnr in cases:
    p = os.path.join(out, name + '.svg')
    with open(p, 'w') as f:
        f.write(raw)
    png = resvg_py.svg_to_bytes(svg_path=p, width=w, height=h)
    with open(os.path.join(out, name + '.resvg.png'), 'wb') as f:
        f.write(bytes(png))
    if have_rsvg:
        subprocess.run(['rsvg-convert', '-w', str(w), '-h', str(h), '-o',
                        os.path.join(out, name + '.rsvg.png'), p], check=False,
                       stderr=subprocess.DEVNULL)
    manifest.append(f'{name} {w} {h} {psnr}')

# svgz
with open(os.path.join(out, 'circle_ellipse.svg'), 'rb') as f:
    data = f.read()
with open(os.path.join(out, 'compressed.svgz'), 'wb') as f:
    f.write(gzip.compress(data))
with open(os.path.join(out, 'manifest.txt'), 'w') as f:
    f.write('\n'.join(manifest) + '\n')
print(f'{len(cases)} cases written to {out}')
