"""Cross-check helper for TestTextPlus.dpr (run by the test, not by hand).

  python3 TestTextPlus_xcheck.py FILE STYLE BEND HDIST VDIST ROTATE XX XY YX YY TX TY

reads the first type layer of FILE (written by FMXPaint) with psd-tools
and checks its TySh transform and warp descriptor (warpStyle,
warpValue, warpPerspective, warpPerspectiveOther, warpRotate); prints
PASS / FAIL lines, exit code 1 on a failure.

psd-tools (MIT) parses the TySh block independently of FMXPaint.
"""
import sys

try:
    from psd_tools import PSDImage
    from psd_tools.constants import Tag
except Exception:  # pragma: no cover
    PSDImage = None


def sv(x):
    v = getattr(x, 'enum', getattr(x, 'value', x))
    if isinstance(v, bytes):
        v = v.decode('latin-1')
    return str(v)


def main(a):
    if PSDImage is None:
        print('SKIP: psd-tools missing')
        return 0
    f = a[0]
    style, rot = a[1], a[5]
    nums = [float(x) for x in (a[2], a[3], a[4])]
    tr = [float(x) for x in a[6:12]]
    p = PSDImage.open(f)
    ls = [l for l in p.descendants() if l.kind == 'type']
    if not ls:
        print('FAIL psd-tools: no type layer in', f)
        return 1
    b = ls[0].tagged_blocks.get_data(Tag.TYPE_TOOL_OBJECT_SETTING)
    w = b.warp
    bad = 0
    got = sv(w[b'warpStyle'])
    if got != style:
        print('FAIL psd-tools warpStyle', got, '!=', style)
        bad += 1
    for k, e in zip((b'warpValue', b'warpPerspective', b'warpPerspectiveOther'), nums):
        if abs(float(w[k]) - e) > 1e-3:
            print('FAIL psd-tools', k.decode(), float(w[k]), '!=', e)
            bad += 1
    got = sv(w[b'warpRotate'])
    if got != rot:
        print('FAIL psd-tools warpRotate', got, '!=', rot)
        bad += 1
    for i, (g, e) in enumerate(zip(b.transform, tr)):
        if abs(float(g) - e) > 1e-4:
            print('FAIL psd-tools transform[%d]' % i, g, '!=', e)
            bad += 1
    if bad == 0:
        print('PASS psd-tools: warp and transform of', f)
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
