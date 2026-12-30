"""Cross-check for TestSmartFx2: reads the PSD the test writes
(FMX_TEST_OUT/smartfx2_mask.psd) with psd-tools and checks the smart
filter mask: the global 'FEid' block parses, its item's id is the smart
object's 'placed' id, the mask's rectangle and pixels are the test's
pattern, and filterMaskEnable is true.

Usage: python3 tests/TestSmartFx2_xcheck.py <FMX_TEST_OUT dir>
Prints "TestSmartFx2_xcheck: N passed, M failed".
"""
import os
import sys

from psd_tools import PSDImage
from psd_tools.constants import Tag

passed = failed = 0


def check(ok, msg):
    global passed, failed
    if ok:
        passed += 1
        print("PASS", msg)
    else:
        failed += 1
        print("FAIL", msg)


def main():
    path = os.path.join(sys.argv[1] if len(sys.argv) > 1 else ".", "smartfx2_mask.psd")
    psd = PSDImage.open(path)
    blocks = psd.low_level.layer_and_mask_information.tagged_blocks
    fx = blocks.get_data(Tag.FILTER_EFFECTS2) if blocks is not None else None
    check(fx is not None and len(fx) == 1, "psd-tools reads the 'FEid' block with one item")
    smart = [l for l in psd.descendants() if l.kind == "smartobject"]
    check(len(smart) == 1, "one smart object layer")
    if fx is None or not smart:
        return
    item = fx[0]
    sold = smart[0].tagged_blocks.get_data(Tag.SMART_OBJECT_LAYER_DATA1).data
    placed = sold.get(b"placed").value.strip("\x00")
    check(item.uuid == placed, "the item's id is the layer's placed id (%s)" % item.uuid)
    ffx = sold.get(b"filterFX")
    check(bool(ffx.get(b"filterMaskEnable")), "filterMaskEnable is true")
    ex = item.extra
    check(ex is not None and ex.is_written, "the item has the mask (extra)")
    top, left, bottom, right = ex.rectangle
    check((top, left, bottom, right) == (4, 5, 24, 35), "the mask's rectangle (%d %d %d %d)" % (top, left, bottom, right))
    w, h = right - left, bottom - top
    check(ex.compression == 0 and len(ex.data) == w * h, "raw 8-bit mask data, %d bytes" % len(ex.data))
    ok = all(ex.data[y * w + x] == (x * 9) & 255 for y in range(h) for x in range(w))
    check(ok, "the mask's pixels are the test's pattern")
    check(item.depth == 8 and len(item.channels) == item.max_channels + 2, "depth and channel list")


main()
print("TestSmartFx2_xcheck: %d passed, %d failed" % (passed, failed))
sys.exit(1 if failed else 0)
