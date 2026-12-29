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


# ---- svgplus: patterns, markers, text on a path, filters --------------
case('pattern_user', '<pattern id="p" width="20" height="20" patternUnits="userSpaceOnUse">'
     '<rect width="10" height="10" fill="crimson"/><circle cx="15" cy="15" r="4" fill="navy"/></pattern>'
     '<rect x="10" y="10" width="180" height="180" fill="url(#p)"/>')
case('pattern_bbox_units', '<pattern id="p" x="0" y="0" width="0.25" height="0.2">'
     '<rect width="15" height="12" fill="teal"/></pattern>'
     '<rect x="20" y="20" width="160" height="100" fill="url(#p)" stroke="black"/>'
     '<ellipse cx="100" cy="160" rx="80" ry="30" fill="url(#p)"/>')
case('pattern_content_bbox', '<pattern id="p" width="0.5" height="0.5" patternContentUnits="objectBoundingBox">'
     '<circle cx="0.25" cy="0.25" r="0.2" fill="purple"/></pattern>'
     '<rect x="10" y="10" width="120" height="80" fill="url(#p)"/><rect x="40" y="110" width="150" height="80" fill="url(#p)"/>')
case('pattern_viewbox', '<pattern id="p" width="40" height="30" patternUnits="userSpaceOnUse" viewBox="0 0 10 10" preserveAspectRatio="xMidYMid meet">'
     '<path d="M0,0 L10,5 L0,10 Z" fill="darkgreen"/></pattern>'
     '<pattern id="q" width="40" height="30" patternUnits="userSpaceOnUse" viewBox="0 0 10 10" preserveAspectRatio="none">'
     '<path d="M0,0 L10,5 L0,10 Z" fill="darkred"/></pattern>'
     '<rect x="0" y="0" width="200" height="95" fill="url(#p)"/><rect x="0" y="105" width="200" height="95" fill="url(#q)"/>')
case('pattern_transform', '<pattern id="p" width="16" height="16" patternUnits="userSpaceOnUse" patternTransform="rotate(30) scale(1.5 1)">'
     '<rect width="8" height="16" fill="orange"/></pattern>'
     '<circle cx="100" cy="100" r="90" fill="url(#p)"/>')
case('pattern_href', '<pattern id="a" width="25" height="25" patternUnits="userSpaceOnUse">'
     '<rect width="12" height="12" fill="blue"/></pattern>'
     '<pattern id="b" href="#a" x="5" y="7"/><pattern id="c" xlink:href="#b" width="40" height="40">'
     '<circle cx="10" cy="10" r="8" fill="green"/></pattern>'
     '<rect x="0" y="0" width="200" height="60" fill="url(#a)"/><rect x="0" y="70" width="200" height="60" fill="url(#b)"/>'
     '<rect x="0" y="140" width="200" height="60" fill="url(#c)"/>')
case('pattern_stroke', '<pattern id="p" width="10" height="10" patternUnits="userSpaceOnUse">'
     '<rect width="5" height="10" fill="black"/><rect x="5" width="5" height="10" fill="gold"/></pattern>'
     '<circle cx="100" cy="100" r="70" fill="none" stroke="url(#p)" stroke-width="24"/>'
     '<path d="M20,20 L180,20" stroke="url(#p) red" stroke-width="12"/>')
case('pattern_nested_opacity', '<pattern id="dots" width="8" height="8" patternUnits="userSpaceOnUse"><circle cx="4" cy="4" r="2.5" fill="white"/></pattern>'
     '<pattern id="p" width="40" height="40" patternUnits="userSpaceOnUse"><rect width="30" height="30" fill="maroon"/>'
     '<rect width="30" height="30" fill="url(#dots)"/></pattern>'
     '<rect width="200" height="200" fill="#9cf"/><rect x="10" y="10" width="180" height="180" fill="url(#p)" fill-opacity="0.6"/>'
     '<pattern id="self" width="20" height="20" patternUnits="userSpaceOnUse"><rect width="10" height="10" fill="url(#self)"/></pattern>'
     '<rect x="150" y="150" width="40" height="40" fill="url(#self)"/>')

MARK = ('<marker id="arrow" viewBox="0 0 10 10" refX="5" refY="5" markerWidth="6" markerHeight="6" orient="auto-start-reverse">'
        '<path d="M0,0 L10,5 L0,10 z" fill="crimson"/></marker>'
        '<marker id="dot" viewBox="0 0 10 10" refX="5" refY="5" markerWidth="5" markerHeight="5">'
        '<circle cx="5" cy="5" r="4" fill="navy"/></marker>')
case('marker_basic', MARK + '<path d="M20,180 L60,40 L120,140 L180,30" fill="none" stroke="black" stroke-width="2"'
     ' marker-start="url(#arrow)" marker-mid="url(#dot)" marker-end="url(#arrow)"/>')
case('marker_shorthand', MARK + '<style>.m { marker: url(#dot) }</style>'
     '<polyline class="m" points="20,20 100,60 180,20 180,100 20,100" fill="none" stroke="gray" stroke-width="3"/>'
     '<line x1="20" y1="160" x2="180" y2="180" stroke="black" stroke-width="2" style="marker-end:url(#arrow);marker-start:url(#arrow)"/>')
case('marker_orient_units', '<marker id="a" markerWidth="12" markerHeight="8" refX="0" refY="4" orient="45">'
     '<path d="M0,0 L12,4 L0,8 z" fill="green"/></marker>'
     '<marker id="u" markerWidth="20" markerHeight="20" refX="10" refY="10" markerUnits="userSpaceOnUse" orient="auto">'
     '<rect x="2" y="6" width="16" height="8" fill="orange"/></marker>'
     '<polyline points="20,40 100,40 180,80" fill="none" stroke="black" stroke-width="3" marker-start="url(#a)" marker-mid="url(#a)" marker-end="url(#a)"/>'
     '<polyline points="20,120 100,160 180,120" fill="none" stroke="black" stroke-width="5" marker-start="url(#u)" marker-mid="url(#u)" marker-end="url(#u)"/>')
case('marker_overflow', '<marker id="h" markerWidth="10" markerHeight="10" refX="5" refY="5">'
     '<circle cx="5" cy="5" r="8" fill="purple" fill-opacity="0.7"/></marker>'
     '<marker id="v" markerWidth="10" markerHeight="10" refX="5" refY="5" overflow="visible">'
     '<circle cx="5" cy="5" r="8" fill="teal" fill-opacity="0.7"/></marker>'
     '<marker id="vb" viewBox="0 0 20 10" markerWidth="8" markerHeight="8" refX="10" refY="5" preserveAspectRatio="xMinYMin meet">'
     '<rect width="20" height="10" fill="brown"/></marker>'
     '<polyline points="30,40 100,40 170,40" fill="none" stroke="black" marker-start="url(#h)" marker-mid="url(#h)" marker-end="url(#h)"/>'
     '<polyline points="30,100 100,100 170,100" fill="none" stroke="black" marker-start="url(#v)" marker-mid="url(#v)" marker-end="url(#v)"/>'
     '<polyline points="30,160 100,160 170,160" fill="none" stroke="black" stroke-width="2" marker-start="url(#vb)" marker-mid="url(#vb)" marker-end="url(#vb)"/>')
case('marker_curves', MARK + '<path d="M20,60 C40,10 80,10 100,60 S160,110 180,60" fill="none" stroke="black" stroke-width="2"'
     ' marker-start="url(#arrow)" marker-mid="url(#arrow)" marker-end="url(#arrow)"/>'
     '<path d="M30,150 Q60,100 90,150 T150,150 A25,25 0 0 1 180,180" fill="none" stroke="blue" stroke-width="2"'
     ' marker-start="url(#arrow)" marker-mid="url(#arrow)" marker-end="url(#arrow)"/>')
case('marker_closed', MARK + '<polygon points="40,40 160,40 100,150" fill="#eee" stroke="black" stroke-width="2"'
     ' marker-start="url(#arrow)" marker-mid="url(#arrow)" marker-end="url(#arrow)"/>'
     '<path d="M20,170 h40 v20 h-40 z M120,170 h60 l-30,25 z" fill="none" stroke="red" marker-mid="url(#dot)" marker-start="url(#dot)"/>')

# text on a path: a block font (every glyph a 0.5 x 1 em box, baseline at 0.8)
# matches the block renderer TestSvg installs, so glyph placement can be compared
FONT_FILE = None
try:
    from fontTools.fontBuilder import FontBuilder
    from fontTools.pens.ttGlyphPen import TTGlyphPen
    def block_font(path):
        fb = FontBuilder(1000, isTTF=True)
        chars = [chr(c) for c in range(33, 127)]
        names = ['.notdef', 'space'] + ['g%d' % ord(c) for c in chars]
        fb.setupGlyphOrder(names)
        cmap = {32: 'space'}
        cmap.update({ord(c): 'g%d' % ord(c) for c in chars})
        fb.setupCharacterMap(cmap)
        glyphs = {}
        for n in names:
            pen = TTGlyphPen(None)
            if n != 'space':
                pen.moveTo((0, -200)); pen.lineTo((0, 800)); pen.lineTo((500, 800)); pen.lineTo((500, -200)); pen.closePath()
            glyphs[n] = pen.glyph()
        fb.setupGlyf(glyphs)
        fb.setupHorizontalMetrics({n: ((280 if n == 'space' else 500), 0) for n in names})
        fb.setupHorizontalHeader(ascent=800, descent=-200)
        fb.setupNameTable({'familyName': 'FxBlock', 'styleName': 'Regular', 'typographicFamily': 'FxBlock',
                          'fullName': 'FxBlock Regular', 'psName': 'FxBlock-Regular'}, mac=False)
        fb.setupOS2(sTypoAscender=800, sTypoDescender=-200, usWinAscent=800, usWinDescent=200)
        fb.setupPost()
        fb.save(path)
    FONT_FILE = os.path.join(out, 'fxblock.ttf')
    block_font(FONT_FILE)
except ImportError:
    pass

if FONT_FILE:
    T = 'font-family="FxBlock" font-size="20"'
    case('textpath_basic', '<path id="p" d="M10,150 Q100,10 190,150" fill="none" stroke="#bbb"/>'
         f'<text {T} fill="darkblue"><textPath href="#p">ABCDEFGHIJKLMN</textPath></text>', psnr=24.0)
    case('textpath_offset_anchor', '<path id="c" d="M100,30 A70,70 0 1 1 99.9,30" fill="none" stroke="#ccc"/>'
         f'<text {T} fill="green"><textPath xlink:href="#c" startOffset="25%">ABCDEF</textPath></text>'
         f'<text {T} fill="red" text-anchor="middle"><textPath xlink:href="#c" startOffset="75%">MIDDLE</textPath></text>'
         f'<text {T} fill="blue" text-anchor="end"><textPath xlink:href="#c" startOffset="40">END</textPath></text>', psnr=24.0)
    case('textpath_transform_path', '<path id="l" d="M0,0 L150,0" transform="translate(30,60) rotate(30)"/>'
         f'<g transform="translate(10,0)"><text {T} fill="purple"><textPath href="#l">SLANTED XY</textPath></text></g>'
         '<path id="w" d="M10,180 C60,120 140,240 190,170" fill="none" stroke="#ddd"/>'
         f'<text font-family="FxBlock" font-size="14" fill="url(#gr)"><textPath href="#w">WAVY TEXT ALONG</textPath></text>'
         '<linearGradient id="gr"><stop offset="0" stop-color="red"/><stop offset="1" stop-color="blue"/></linearGradient>', psnr=24.0)

def fcase(name, filt, body, **kw):
    case(name, '<defs>' + filt + '</defs>' + body, **kw)

SHAPES = ('<rect x="40" y="40" width="80" height="60" fill="tomato"/>'
          '<circle cx="130" cy="120" r="40" fill="royalblue"/>')
fcase('filter_blur', '<filter id="b"><feGaussianBlur stdDeviation="5"/></filter>'
      '<filter id="s"><feGaussianBlur stdDeviation="1.2"/></filter>'
      '<filter id="a"><feGaussianBlur stdDeviation="8 1"/></filter>',
      '<rect x="20" y="20" width="70" height="70" fill="crimson" filter="url(#b)"/>'
      '<rect x="110" y="20" width="70" height="70" fill="green" filter="url(#s)"/>'
      '<circle cx="100" cy="150" r="35" fill="navy" filter="url(#a)"/>')
fcase('filter_shadow_chain', '<filter id="f" x="-20%" y="-20%" width="160%" height="160%">'
      '<feGaussianBlur in="SourceAlpha" stdDeviation="4" result="blur"/>'
      '<feOffset in="blur" dx="6" dy="8" result="off"/>'
      '<feFlood flood-color="#204080" flood-opacity="0.6"/><feComposite in2="off" operator="in" result="sh"/>'
      '<feMerge><feMergeNode in="sh"/><feMergeNode in="SourceGraphic"/></feMerge></filter>',
      '<g filter="url(#f)">' + SHAPES + '</g>')
fcase('filter_dropshadow', '<filter id="d"><feDropShadow dx="5" dy="5" stdDeviation="3" flood-color="black" flood-opacity="0.5"/></filter>',
      '<rect x="30" y="30" width="100" height="70" rx="10" fill="gold" stroke="black" filter="url(#d)"/>'
      '<path d="M120,120 l50,60 l-90,0 z" fill="limegreen" filter="url(#d)"/>')
modes = ['normal', 'multiply', 'screen', 'darken', 'lighten', 'overlay', 'color-dodge', 'color-burn',
         'hard-light', 'soft-light', 'difference', 'exclusion', 'hue', 'saturation', 'color', 'luminosity']
fb = '<linearGradient id="g"><stop offset="0" stop-color="#ff4000"/><stop offset="0.5" stop-color="#20c0a0"/><stop offset="1" stop-color="#3020ff" stop-opacity="0.7"/></linearGradient>'
for i, m in enumerate(modes):
    fb += f'<filter id="m{i}" x="0" y="0" width="1" height="1"><feFlood flood-color="#c08040" flood-opacity="0.8" result="fl"/><feBlend in="SourceGraphic" in2="fl" mode="{m}"/></filter>'
body = ''.join(f'<rect x="{(i % 4) * 50}" y="{(i // 4) * 50}" width="48" height="48" fill="url(#g)" filter="url(#m{i})"/>' for i in range(16))
fcase('filter_blend_modes', fb, body)
ops = [('over', ''), ('in', ''), ('out', ''), ('atop', ''), ('xor', ''), ('lighter', ''),
       ('arithmetic', 'k1="0.5" k2="0.5" k3="0.5" k4="0"'), ('arithmetic', 'k1="0" k2="1" k3="-1" k4="0.2"')]
fc = ''
for i, (o, k) in enumerate(ops):
    fc += (f'<filter id="c{i}" x="0" y="0" width="1" height="1"><feFlood flood-color="blue" flood-opacity="0.7" x="0" y="0" width="30" height="30" result="b"/>'
           f'<feComposite in="SourceGraphic" in2="b" operator="{o}" {k}/></filter>')
body = ''.join(f'<g transform="translate({(i % 4) * 50},{(i // 4) * 100})"><rect width="48" height="90" fill="none"/>'
               f'<circle cx="28" cy="28" r="18" fill="red" filter="url(#c{i})"/></g>' for i in range(8))
fcase('filter_composite', fc, body)
fcase('filter_colormatrix', '<linearGradient id="g"><stop offset="0" stop-color="red"/><stop offset="0.5" stop-color="lime"/><stop offset="1" stop-color="blue"/></linearGradient>'
      '<filter id="m"><feColorMatrix type="matrix" values="0 0 1 0 0  1 0 0 0 0  0 1 0 0 0  0 0 0 0.8 0.1"/></filter>'
      '<filter id="s"><feColorMatrix type="saturate" values="0.3"/></filter>'
      '<filter id="h"><feColorMatrix type="hueRotate" values="90"/></filter>'
      '<filter id="l"><feColorMatrix type="luminanceToAlpha"/></filter>',
      '<rect x="10" y="5" width="180" height="40" fill="url(#g)" filter="url(#m)"/>'
      '<rect x="10" y="55" width="180" height="40" fill="url(#g)" filter="url(#s)"/>'
      '<rect x="10" y="105" width="180" height="40" fill="url(#g)" filter="url(#h)"/>'
      '<rect x="10" y="155" width="180" height="40" fill="url(#g)" filter="url(#l)"/>')
fcase('filter_component_transfer', '<linearGradient id="g"><stop offset="0" stop-color="black"/><stop offset="1" stop-color="#f80"/></linearGradient>'
      '<filter id="t"><feComponentTransfer><feFuncR type="table" tableValues="1 0 1"/><feFuncG type="table" tableValues="0 1"/></feComponentTransfer></filter>'
      '<filter id="d"><feComponentTransfer><feFuncR type="discrete" tableValues="0 0.5 1"/><feFuncB type="discrete" tableValues="1 0.2"/></feComponentTransfer></filter>'
      '<filter id="l"><feComponentTransfer><feFuncR type="linear" slope="0.5" intercept="0.25"/><feFuncA type="linear" slope="0.7"/></feComponentTransfer></filter>'
      '<filter id="m"><feComponentTransfer><feFuncG type="gamma" amplitude="2" exponent="3" offset="0.1"/></feComponentTransfer></filter>',
      '<rect x="10" y="5" width="180" height="40" fill="url(#g)" filter="url(#t)"/>'
      '<rect x="10" y="55" width="180" height="40" fill="url(#g)" filter="url(#d)"/>'
      '<rect x="10" y="105" width="180" height="40" fill="url(#g)" filter="url(#l)"/>'
      '<rect x="10" y="155" width="180" height="40" fill="url(#g)" filter="url(#m)"/>')
fcase('filter_morphology', '<filter id="e"><feMorphology operator="erode" radius="3"/></filter>'
      '<filter id="d"><feMorphology operator="dilate" radius="4 1"/></filter>',
      '<g filter="url(#e)"><rect x="20" y="20" width="70" height="70" fill="none" stroke="black" stroke-width="10"/>'
      '<circle cx="55" cy="55" r="12" fill="red"/></g>'
      '<g filter="url(#d)"><rect x="110" y="20" width="70" height="70" fill="none" stroke="navy" stroke-width="3"/></g>'
      '<path d="M20,150 L180,120 L180,190 z" fill="purple" filter="url(#e)"/>')
fcase('filter_tile', '<filter id="t" x="0" y="0" width="1" height="1">'
      '<feOffset x="0" y="0" width="25" height="20" dx="0" dy="0" result="cell"/><feTile in="cell"/></filter>',
      '<g filter="url(#t)"><rect x="0" y="0" width="200" height="200" fill="#eee"/>'
      '<circle cx="12" cy="10" r="8" fill="crimson"/><rect x="0" y="0" width="200" height="200" fill="none"/></g>')
# feImage of an element: rsvg draws it in the user space (as we do), resvg moves it by the subregion origin
fcase('filter_image_element', '<filter id="i" x="0" y="0" width="1" height="1"><feImage href="#thing"/></filter>'
      '<circle id="thing" cx="40" cy="40" r="25" fill="orange"/>',
      '<rect x="10" y="10" width="90" height="90" fill="black" filter="url(#i)"/>'
      '<rect x="110" y="10" width="80" height="80" fill="black" filter="url(#i)"/>')
# feImage of a raster: resvg samples like we do, rsvg fades the edges
fcase('filter_image_data', '<filter id="j" x="0" y="0" width="1" height="1"><feImage preserveAspectRatio="none" xlink:href="data:image/png;base64,'
      + png_b64(4, 4, lambda x, y: (x * 60, y * 60, 255 - x * 50, 255)) + '"/></filter>'
      '<filter id="k" x="0" y="0" width="1" height="1"><feImage xlink:href="data:image/png;base64,'
      + png_b64(8, 4, lambda x, y: (200, x * 30, y * 60, 255)) + '"/></filter>',
      '<rect x="110" y="110" width="80" height="80" fill="black" filter="url(#j)"/>'
      '<rect x="10" y="10" width="120" height="80" fill="black" filter="url(#k)"/>', psnr=27.0)
fcase('filter_turbulence', '<filter id="t" x="0" y="0" width="1" height="1"><feTurbulence type="turbulence" baseFrequency="0.05" numOctaves="2" seed="3"/></filter>'
      '<filter id="f" x="0" y="0" width="1" height="1"><feTurbulence type="fractalNoise" baseFrequency="0.03 0.08" numOctaves="3"/></filter>'
      '<filter id="s" x="0" y="0" width="1" height="1"><feTurbulence baseFrequency="0.07" numOctaves="1" stitchTiles="stitch" seed="-7.6"/></filter>',
      '<rect x="0" y="0" width="200" height="95" filter="url(#t)"/>'
      '<rect x="0" y="100" width="95" height="100" filter="url(#f)"/>'
      '<rect x="105" y="100" width="95" height="100" filter="url(#s)"/>')
fcase('filter_displacement', '<filter id="d" x="0" y="0" width="1" height="1"><feTurbulence baseFrequency="0.04" numOctaves="2" result="n"/>'
      '<feDisplacementMap in="SourceGraphic" in2="n" scale="20" xChannelSelector="R" yChannelSelector="G"/></filter>',
      '<g filter="url(#d)"><rect width="200" height="200" fill="white"/>'
      + ''.join(f'<rect x="{i*20}" y="0" width="10" height="200" fill="#336"/>' for i in range(10)) + '</g>')
fcase('filter_convolve', '<filter id="e"><feConvolveMatrix order="3" kernelMatrix="-2 -1 0 -1 1 1 0 1 2"/></filter>'
      '<filter id="d"><feConvolveMatrix order="3" kernelMatrix="0 -1 0 -1 4 -1 0 -1 0" divisor="1" bias="0" preserveAlpha="true" edgeMode="none"/></filter>'
      '<filter id="b"><feConvolveMatrix order="5 3" kernelMatrix="1 1 1 1 1 1 1 1 1 1 1 1 1 1 1" targetX="1"/></filter>',
      '<rect x="20" y="20" width="160" height="50" fill="url(#gg)" filter="url(#e)"/>'
      '<linearGradient id="gg"><stop offset="0" stop-color="#933"/><stop offset="1" stop-color="#39c"/></linearGradient>'
      '<circle cx="60" cy="130" r="40" fill="url(#gg)" filter="url(#d)"/>'
      '<rect x="120" y="100" width="60" height="60" fill="none" stroke="black" stroke-width="3" filter="url(#b)"/>')
fcase('filter_lighting_diffuse', '<filter id="d"><feGaussianBlur in="SourceAlpha" stdDeviation="3" result="b"/>'
      '<feDiffuseLighting in="b" surfaceScale="5" diffuseConstant="1" lighting-color="#ffe0c0"><feDistantLight azimuth="45" elevation="40"/></feDiffuseLighting>'
      '<feComposite in2="SourceAlpha" operator="in"/></filter>'
      '<filter id="p" x="0" y="0" width="1" height="1"><feDiffuseLighting surfaceScale="2"><fePointLight x="150" y="60" z="30"/></feDiffuseLighting></filter>'
      '<filter id="s" x="0" y="0" width="1" height="1"><feDiffuseLighting><feSpotLight x="60" y="110" z="60" pointsAtX="90" pointsAtY="190" pointsAtZ="0" specularExponent="2" limitingConeAngle="30"/></feDiffuseLighting></filter>',
      '<circle cx="50" cy="50" r="40" fill="black" filter="url(#d)"/>'
      '<rect x="100" y="10" width="90" height="90" fill="none" filter="url(#p)"/>'
      '<rect x="10" y="110" width="180" height="80" filter="url(#s)"/>', psnr=24.0)
fcase('filter_lighting_specular', '<filter id="s"><feGaussianBlur in="SourceAlpha" stdDeviation="4" result="b"/>'
      '<feSpecularLighting in="b" surfaceScale="5" specularConstant="1" specularExponent="20" lighting-color="white" result="sp">'
      '<fePointLight x="60" y="40" z="80"/></feSpecularLighting>'
      '<feComposite in="sp" in2="SourceAlpha" operator="in" result="sp2"/>'
      '<feComposite in="SourceGraphic" in2="sp2" operator="arithmetic" k1="0" k2="1" k3="1" k4="0"/></filter>',
      '<circle cx="100" cy="100" r="70" fill="#2a6" filter="url(#s)"/>', psnr=24.0)
fcase('filter_units', '<filter id="u" filterUnits="userSpaceOnUse" x="20" y="20" width="120" height="100">'
      '<feFlood flood-color="khaki"/><feComposite in="SourceGraphic"/></filter>'
      '<filter id="p" primitiveUnits="objectBoundingBox"><feGaussianBlur stdDeviation="0.03"/>'
      '<feOffset dx="0.1" dy="0.05"/></filter>'
      '<filter id="r" x="10%" y="10%" width="50%" height="80%"><feFlood flood-color="pink" x="0" width="20"/></filter>',
      '<circle cx="60" cy="60" r="50" fill="teal" filter="url(#u)"/>'
      '<rect x="110" y="110" width="80" height="60" fill="maroon" filter="url(#p)"/>'
      '<rect x="10" y="130" width="90" height="60" fill="gray" filter="url(#r)"/>')
fcase('filter_srgb', '<filter id="l"><feGaussianBlur stdDeviation="6"/></filter>'
      '<filter id="s" color-interpolation-filters="sRGB"><feGaussianBlur stdDeviation="6"/></filter>'
      '<filter id="m" style="color-interpolation-filters:sRGB"><feFlood flood-color="#808080" result="g"/>'
      '<feBlend in="SourceGraphic" in2="g" mode="multiply" color-interpolation-filters="linearRGB"/></filter>',
      '<rect x="20" y="20" width="60" height="60" fill="red" stroke="blue" stroke-width="10" filter="url(#l)"/>'
      '<rect x="120" y="20" width="60" height="60" fill="red" stroke="blue" stroke-width="10" filter="url(#s)"/>'
      '<rect x="40" y="120" width="120" height="60" fill="#3c9" filter="url(#m)"/>')
fcase('filter_transformed', '<filter id="b"><feGaussianBlur stdDeviation="3"/><feOffset dx="4" dy="0"/></filter>',
      '<g transform="translate(100,100) rotate(30) scale(1.5 1)" filter="url(#b)">'
      '<rect x="-40" y="-25" width="80" height="50" fill="darkcyan"/></g>'
      '<g transform="scale(0.5)"><circle cx="60" cy="60" r="40" fill="red" filter="url(#b)"/></g>')
fcase('filter_edge_cases', '<filter id="empty"/><filter id="z"><feGaussianBlur stdDeviation="0"/></filter>'
      '<filter id="bad"><feFoo/><feOffset dx="3" dy="3"/></filter>',
      '<rect x="10" y="10" width="80" height="80" fill="red" filter="url(#empty)"/>'
      '<rect x="110" y="10" width="80" height="80" fill="green" filter="url(#z)"/>'
      '<rect x="10" y="110" width="80" height="80" fill="red" filter="url(#missing)"/>'
      '<rect x="110" y="110" width="80" height="80" fill="blue" filter="url(#bad)"/>')
fcase('filter_opacity_clip', '<filter id="b"><feGaussianBlur stdDeviation="4"/></filter>'
      '<clipPath id="c"><rect x="0" y="0" width="100" height="200"/></clipPath>',
      '<circle cx="100" cy="100" r="60" fill="purple" filter="url(#b)" clip-path="url(#c)" opacity="0.6"/>'
      '<rect x="120" y="20" width="60" height="60" fill="orange" style="filter:url(#b)"/>')



# ---- svgplus: optional selection from the W3C SVG 1.1 test suite --------
# SVG_W3C_DIR = the suite's root (with svg/ and images/). Text is removed
# (it needs the suite's SVG font) and images are copied next to the files.
W3C = ['filters-blend-01-b', 'filters-color-01-b', 'filters-color-02-b', 'filters-composite-02-b',
       'filters-composite-03-f', 'filters-composite-05-f', 'filters-comptran-01-b', 'filters-conv-01-f',
       'filters-conv-02-f', 'filters-conv-03-f', 'filters-conv-04-f', 'filters-conv-05-f', 'filters-diffuse-01-f',
       'filters-displace-01-f', 'filters-displace-02-f', 'filters-example-01-b', 'filters-felem-01-b',
       'filters-felem-02-f', 'filters-gauss-01-b', 'filters-gauss-02-f', 'filters-gauss-03-f', 'filters-image-01-b',
       'filters-image-02-b', 'filters-image-03-f', 'filters-image-04-f', 'filters-image-05-f', 'filters-light-01-f',
       'filters-light-02-f', 'filters-light-03-f', 'filters-light-04-f', 'filters-light-05-f', 'filters-morph-01-f',
       'filters-offset-01-b', 'filters-offset-02-b', 'filters-specular-01-f', 'filters-tile-01-b',
       'filters-turb-01-f', 'filters-turb-02-f', 'painting-marker-01-f', 'painting-marker-02-f',
       'painting-marker-03-f', 'painting-marker-04-f', 'painting-marker-05-f', 'painting-marker-06-f',
       'painting-marker-07-f', 'painting-marker-properties-01-f', 'pservers-pattern-01-b', 'pservers-pattern-02-f',
       'pservers-pattern-03-f', 'pservers-pattern-04-f', 'pservers-pattern-05-f', 'pservers-pattern-06-f',
       'pservers-pattern-07-f', 'pservers-pattern-08-f', 'pservers-pattern-09-f']
w3c_dir = os.environ.get('SVG_W3C_DIR', '')
if w3c_dir and os.path.isdir(os.path.join(w3c_dir, 'svg')):
    import re
    os.makedirs(os.path.join(out, 'images'), exist_ok=True)
    for f in os.listdir(os.path.join(w3c_dir, 'images')):
        if f.lower().endswith(('.png', '.jpg', '.jpeg')):
            shutil.copy(os.path.join(w3c_dir, 'images', f), os.path.join(out, 'images', f))
    for n in W3C:
        fn = os.path.join(w3c_dir, 'svg', n + '.svg')
        if not os.path.exists(fn):
            continue
        t = open(fn, encoding='utf-8').read()
        t = re.sub(r'<text\b.*?</text>', '', t, flags=re.S)
        t = t.replace('../images/', 'images/')
        # the references differ between themselves on a few files: lower bars.
        # light-05 lights with elevation 270 (H = L + eye is zero: the direction
        # is rounding noise, rsvg and resvg mirror each other there)
        bar = {'filters-light-05-f': 18.0}.get(n, 22.0)
        cases.append(('w3c_' + n.replace('-', '_'), t, 480, 360, bar))

manifest = []
have_rsvg = shutil.which('rsvg-convert') is not None
import resvg_py
rsvg_env = dict(os.environ)
if FONT_FILE:
    conf = os.path.join(out, 'fonts.conf')
    with open(conf, 'w') as f:
        f.write('<?xml version="1.0"?><fontconfig><include ignore_missing="yes">/etc/fonts/fonts.conf</include>'
                f'<dir>{out}</dir><cachedir>{out}/fccache</cachedir></fontconfig>')
    rsvg_env['FONTCONFIG_FILE'] = conf
for name, raw, w, h, psnr in cases:
    p = os.path.join(out, name + '.svg')
    with open(p, 'w') as f:
        f.write(raw)
    png = resvg_py.svg_to_bytes(svg_path=p, width=w, height=h,
                                font_files=[FONT_FILE] if FONT_FILE else None)
    with open(os.path.join(out, name + '.resvg.png'), 'wb') as f:
        f.write(bytes(png))
    if have_rsvg:
        subprocess.run(['rsvg-convert', '-w', str(w), '-h', str(h), '-o',
                        os.path.join(out, name + '.rsvg.png'), p], check=False,
                       stderr=subprocess.DEVNULL, env=rsvg_env)
    manifest.append(f'{name} {w} {h} {psnr}')

# svgz
with open(os.path.join(out, 'circle_ellipse.svg'), 'rb') as f:
    data = f.read()
with open(os.path.join(out, 'compressed.svgz'), 'wb') as f:
    f.write(gzip.compress(data))
with open(os.path.join(out, 'manifest.txt'), 'w') as f:
    f.write('\n'.join(manifest) + '\n')
print(f'{len(cases)} cases written to {out}')
