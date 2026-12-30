"""Reference paths for TestVectorShape.dpr (run by the test, not by hand).

  python3 TestVectorShape_ref.py CORPUS OUT

Reads every .psd / .psb under CORPUS with psd-tools and writes, for each
layer with a vector mask or vector shape (vmsk / vsms), its path to OUT:

  F|relative path|layer name|occurrence|inverted|disabled|subpaths|ordinal
  S|closed|operation|knots
  K|x|y|in x|in y|out x|out y        (document pixels, knot by knot)

The occurrence counts earlier layers of the same name in the file; the
ordinal counts the layers before it that are not groups (for layers
psd-tools reads without a name).
Files psd-tools cannot open are left out. Exit code 2 without psd-tools.
"""
import logging
import os
import sys

logging.disable(logging.CRITICAL)

try:
    from psd_tools import PSDImage
except Exception:
    sys.exit(2)


def clean(s):
    return s.replace("|", "/").replace("\n", " ").replace("\r", " ")


def main():
    root, out = sys.argv[1], sys.argv[2]
    lines = []
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames.sort()
        for fn in sorted(filenames):
            if not fn.lower().endswith((".psd", ".psb")):
                continue
            path = os.path.join(dirpath, fn)
            rel = os.path.relpath(path, root).replace(os.sep, "/")
            try:
                psd = PSDImage.open(path)
                w, h = psd.width, psd.height
                seen = {}
                rec = []
                ordinal = -1
                for layer in psd.descendants():
                    if not layer.is_group():
                        ordinal += 1
                    name = layer.name
                    occ = seen.get(name, 0)
                    seen[name] = occ + 1
                    vm = layer.vector_mask
                    if vm is None:
                        continue
                    paths = list(vm.paths)
                    rec.append("F|%s|%s|%d|%d|%d|%d|%d" % (
                        rel, clean(name), occ, int(bool(vm.inverted)),
                        int(bool(vm.disabled)), len(paths), ordinal))
                    for sp in paths:
                        knots = list(sp)
                        rec.append("S|%d|%d|%d" % (int(bool(sp.is_closed())),
                                                   int(sp.operation), len(knots)))
                        for k in knots:
                            ay, ax = k.anchor
                            py, px = k.preceding
                            ly, lx = k.leaving
                            rec.append("K|%.6f|%.6f|%.6f|%.6f|%.6f|%.6f" % (
                                ax * w, ay * h, px * w, py * h, lx * w, ly * h))
                lines.extend(rec)
            except Exception:
                continue
    with open(out, "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")


if __name__ == "__main__":
    main()
