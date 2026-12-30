"""FMXPaint - TestShapeEdit cross-check with psd-tools.

Reads the shapeedit_*.psd files TestShapeEdit writes (argument 1: its
FMX_TEST_OUT folder) and checks that psd-tools sees real shape layers with
the fill and stroke FMXPaint wrote: the layer kind, the fill block, the
stroke's width, alignment, caps, joins, dashes and opacity, the vector
path's bounds. Prints one line per check and a summary; exit code 1 when
one fails.
"""
import os
import sys

from psd_tools import PSDImage
from psd_tools.constants import Tag

npass = 0
nfail = 0


def check(cond, msg):
    global npass, nfail
    if cond:
        npass += 1
        print("PASS", msg)
    else:
        nfail += 1
        print("FAIL", msg)


def shape_layer(path):
    psd = PSDImage.open(path)
    layers = [l for l in psd.descendants()]
    return psd, layers[-1] if layers else None


def enum_of(desc, key):
    v = desc.get(key)
    return getattr(v, "enum", v)


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else os.environ.get("FMX_TEST_OUT", ".")

    psd, layer = shape_layer(os.path.join(out, "shapeedit_grad.psd"))
    check(layer is not None and layer.kind == "shape", "grad: psd-tools reads a shape layer (%s)" % (layer and layer.kind))
    check(Tag.GRADIENT_FILL_SETTING in layer.tagged_blocks, "grad: the fill is a gradient (GdFl)")
    check(Tag.VECTOR_STROKE_CONTENT_DATA in layer.tagged_blocks, "grad: vscg holds the fill content")
    grad = layer.tagged_blocks.get_data(Tag.GRADIENT_FILL_SETTING)
    stops = grad.get(b"Grad").get(b"Clrs")
    check(len(stops) == 3, "grad: three colour stops (%d)" % len(stops))
    st = layer.stroke
    check(st is not None and st.enabled, "grad: the stroke is on")
    check(abs(st.line_width - 6) < 1e-6, "grad: stroke width 6 (%s)" % st.line_width)
    check(str(st.line_alignment).lower().endswith("outer"), "grad: outside stroke (%s)" % st.line_alignment)
    check(st.line_cap_type == "round" and st.line_join_type == "round", "grad: round caps and joins")
    check(len(st.line_dash_set) == 2 and float(st.line_dash_set[0]) == 2.0, "grad: dashes 2 1")
    check(abs(st.opacity - 80) < 1e-6, "grad: stroke opacity 80 (%s)" % st.opacity)
    content = st.low_level.get(b"strokeStyleContent")
    check(content is not None and content.classID == b"solidColorLayer", "grad: the stroke's colour content")
    check(st.fill_enabled, "grad: the fill is on")
    vm = layer.vector_mask
    check(vm is not None and len(vm.paths) == 1 and len(vm.paths[0]) == 4, "grad: the path: one subpath of 4 knots")
    if vm is not None:
        w, h = psd.width, psd.height
        xs = [k.anchor[1] * w for k in vm.paths[0]]
        ys = [k.anchor[0] * h for k in vm.paths[0]]
        check(abs(min(xs) - 20) < 0.01 and abs(max(xs) - 120) < 0.01 and abs(min(ys) - 20) < 0.01 and
              abs(max(ys) - 100) < 0.01, "grad: the path's box 20,20 - 120,100")

    psd, layer = shape_layer(os.path.join(out, "shapeedit_nofill.psd"))
    st = layer.stroke
    check(layer.kind == "shape" and not st.fill_enabled, "nofill: a shape with its fill off")
    check(abs(st.line_width - 3) < 1e-6 and str(st.line_alignment).lower().endswith("inner"),
          "nofill: an inside stroke of 3")

    psd, layer = shape_layer(os.path.join(out, "shapeedit_pattern.psd"))
    check(layer.kind == "shape" and Tag.PATTERN_FILL_SETTING in layer.tagged_blocks, "pattern: a pattern-filled shape (PtFl)")
    ptfl = layer.tagged_blocks.get_data(Tag.PATTERN_FILL_SETTING)
    pid = ptfl.get(b"Ptrn").get(b"Idnt").value.strip("\x00")
    pats = psd.low_level.layer_and_mask_information.tagged_blocks.get_data(Tag.PATTERNS1)
    ids = [str(p.pattern_id).strip("\x00") for p in pats] if pats else []
    check(pid in ids, "pattern: the document's Patt block holds the shape's pattern (%s)" % pid)
    check(layer.vector_mask is not None and len(layer.vector_mask.paths[0]) == 4, "pattern: the ellipse path (4 knots)")

    psd, layer = shape_layer(os.path.join(out, "shapeedit_moved.psd"))
    vm = layer.vector_mask
    xs = [k.anchor[1] * psd.width for k in vm.paths[0]]
    check(layer.kind == "shape" and abs(min(xs) - 27) < 0.01, "moved: the path moved with the shape (%.2f)" % min(xs))

    print("TestShapeEdit_xcheck: %d passed, %d failed" % (npass, nfail))
    return 1 if nfail else 0


if __name__ == "__main__":
    sys.exit(main())
