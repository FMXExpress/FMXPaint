"""Cross-check helper for TestTextLayer.dpr (run by the test, not by hand).

  python3 TestTextLayer_xcheck.py ref OUT FILE...   writes to OUT (UTF-8),
      for every type layer of each PSD (in file order, as psd-tools reads
      it), one line
      "file|index|text|run lengths|font sizes|justifications|shape type|fonts"
      (text with \\n for paragraph ends, lists comma separated).
  python3 TestTextLayer_xcheck.py check FILE EXPECT...  reads the type
      layers of FILE (written by FMXPaint) and checks that the texts, in
      order, equal EXPECT...; prints PASS / FAIL lines, exit code 1 on a
      failure.

psd-tools (MIT) parses the TySh blocks and their EngineData independently
of FMXPaint's parser.
"""
import os
import sys

try:
    from psd_tools import PSDImage
except Exception:  # pragma: no cover
    PSDImage = None


def sv(x):
    v = getattr(x, 'value', x)
    if isinstance(v, bytes):
        v = v.decode('latin-1')
    return str(v)


def esc(s):
    return s.replace('\\', '\\\\').replace('\r', '\\n').replace('|', '\\p')


def layers(path):
    p = PSDImage.open(path)
    return [l for l in p.descendants() if l.kind == 'type']


def ref(out, files):
    o = open(out, 'w', encoding='utf-8', newline='\n')
    for f in files:
        for i, l in enumerate(layers(f)):
            ed = l.engine_dict
            sr = ed['StyleRun']
            pr = ed['ParagraphRun']
            rd = l.resource_dict
            fonts = [sv(x['Name']) for x in rd['FontSet']]
            sizes = []
            names = []
            for r in sr['RunArray']:
                ssd = r['StyleSheet']['StyleSheetData']
                sizes.append('%g' % float(ssd.get('FontSize', 0)))
                k = ssd.get('Font', None)
                names.append(fonts[int(k)] if k is not None and int(k) < len(fonts) else '')
            just = []
            for r in pr['RunArray']:
                just.append(str(int(r['ParagraphSheet']['Properties'].get('Justification', 0))))
            shape = int(ed['Rendered']['Shapes']['Children'][0]['Cookie']['Photoshop']['ShapeType'])
            text = sv(ed['Editor']['Text'])
            o.write('|'.join([os.path.basename(f), str(i), esc(text),
                              ','.join(str(int(x)) for x in sr['RunLengthArray']),
                              ','.join(sizes), ','.join(just), str(shape), ','.join(names)]) + '\n')
    o.close()


def check(path, expect):
    bad = 0
    try:
        ls = layers(path)
    except Exception as e:
        print('FAIL psd-tools cannot read %s: %s' % (path, e))
        return 1
    got = [sv(l.engine_dict['Editor']['Text']).rstrip('\r').replace('\r', '\n') for l in ls]
    if len(got) != len(expect):
        print('FAIL %s: %d type layers, expected %d (%r)' % (os.path.basename(path), len(got), len(expect), got))
        return 1
    for g, e in zip(got, expect):
        if g == e:
            print('PASS psd-tools reads %s text %r' % (os.path.basename(path), e))
        else:
            print('FAIL psd-tools reads %s text %r, expected %r' % (os.path.basename(path), g, e))
            bad += 1
    # the descriptor's 'Txt ' must agree with the EngineData
    for l in ls:
        t = l.tagged_blocks.get_data(b'TySh')
        txt = sv(t.text_data[b'Txt ']).rstrip('\x00')
        ed = sv(l.engine_dict['Editor']['Text']).rstrip('\r')
        if txt.replace('\r', '\n') != ed.replace('\r', '\n'):
            print('FAIL %s: descriptor text %r <> engine text %r' % (os.path.basename(path), txt, ed))
            bad += 1
        else:
            print('PASS %s: descriptor and engine text agree' % os.path.basename(path))
    return 1 if bad else 0


def main():
    try:
        sys.stdout.reconfigure(encoding='utf-8')
    except Exception:
        pass
    if PSDImage is None:
        print('SKIP psd-tools missing')
        return 2
    if len(sys.argv) >= 4 and sys.argv[1] == 'ref':
        ref(sys.argv[2], sys.argv[3:])
        return 0
    if len(sys.argv) >= 3 and sys.argv[1] == 'check':
        return check(sys.argv[2], [a.replace('\\n', '\n') for a in sys.argv[3:]])
    print(__doc__)
    return 2


if __name__ == '__main__':
    sys.exit(main())
