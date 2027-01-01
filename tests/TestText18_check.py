"""Cross-check helper for TestText18.dpr (run by the test, not by hand).

  python3 TestText18_check.py LIST

LIST holds lines 'FILE<TAB>LANGUAGE<TAB>FXLN' for PSD files FMXPaint wrote:
each file's first type layer is read with psd-tools (MIT), which parses
the TySh block and its engine data independently of FMXPaint; the first
style run's Language must be LANGUAGE (the TySh number Photoshop has for
the layer's language, 0 for one without), and the layer must carry
FMXPaint's own 'fxLn' block exactly when FXLN is 1. Prints PASS / FAIL
lines, exit code 1 on a failure.
"""
import sys
import logging

logging.disable(logging.CRITICAL)

try:
    from psd_tools import PSDImage
except Exception:  # pragma: no cover
    PSDImage = None


def run_langs(layer):
    ed = layer.engine_dict
    ra = ed['StyleRun']['RunArray']
    out = []
    for r in ra:
        sd = r['StyleSheet']['StyleSheetData']
        out.append(int(sd['Language']) if 'Language' in sd else None)
    return out


def has_fxln(layer):
    for k in layer.tagged_blocks.keys():
        kb = getattr(k, 'value', k)
        if isinstance(kb, str):
            kb = kb.encode('latin-1')
        if kb == b'fxLn':
            return True
    return False


def main(a):
    if PSDImage is None:
        print('SKIP: psd-tools missing')
        return 0
    bad = 0
    n = 0
    for line in open(a[0], encoding='utf-8'):
        line = line.rstrip('\n')
        if not line:
            continue
        f, lang, fx = line.split('\t')
        n += 1
        try:
            p = PSDImage.open(f)
            ls = [l for l in p.descendants() if l.kind == 'type']
            got = run_langs(ls[0])
            fxg = has_fxln(ls[0])
        except Exception as e:  # a file psd-tools cannot read
            print('FAIL psd-tools:', f, repr(e))
            bad += 1
            continue
        ok = got[0] == int(lang) and fxg == (fx == '1')
        if not ok:
            print('FAIL psd-tools:', f, 'Language', got, 'fxLn', fxg, 'expected', lang, fx)
            bad += 1
    print('psd-tools: %d files, %d bad' % (n, bad))
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
