# TestText16: writes src/ImgTextUseData.inc (the Universal Shaping Engine
# categories ImgTextShape uses) from the Unicode Character Database files
# (Unicode License; run with python3 -I):
#   TestText16_ucd.py <dir with IndicSyllabicCategory.txt,
#                      IndicPositionalCategory.txt, UnicodeData.txt> <out.inc>
#                     [<IndicSyllabicCategory-Additional.txt>
#                      <IndicPositionalCategory-Additional.txt>]
# The two optional files are Microsoft's USE overrides of the Unicode
# categories (as published with HarfBuzz, src/ms-use, MIT licence); they
# are read, not included.
# The categories are derived as Microsoft's "Creating and supporting
# OpenType fonts for the Universal Shaping Engine" defines them (the
# Indic syllabic and positional categories and the general category),
# with the splits HarfBuzz's table generator documents (HVM for Sinhala
# al-lakuna, Sakot, symbol modifiers); out of the USE blocks only the
# generic placeholders, joiners and variation selectors are kept.
# Also the canonical decompositions of two characters in those blocks.
import sys, os, unicodedata
d, out = sys.argv[1], sys.argv[2]

def ranges(fn):
    for line in open(os.path.join(d, fn), encoding='utf-8'):
        line = line.split('#')[0].strip()
        if not line:
            continue
        f = [x.strip() for x in line.split(';')]
        cp = f[0]
        if '..' in cp:
            a, b = cp.split('..')
            a, b = int(a, 16), int(b, 16)
        else:
            a = b = int(cp, 16)
        yield a, b, f

gc = {}
first = None
for line in open(os.path.join(d, 'UnicodeData.txt'), encoding='utf-8'):
    f = line.split(';')
    c = int(f[0], 16)
    if f[1].endswith('First>'):
        first = c
        continue
    if f[1].endswith('Last>'):
        for x in range(first, c + 1):
            gc[x] = f[2]
        continue
    gc[c] = f[2]
isc, ipc = {}, {}
for a, b, f in ranges('IndicSyllabicCategory.txt'):
    for c in range(a, b + 1):
        isc[c] = f[1]
for a, b, f in ranges('IndicPositionalCategory.txt'):
    for c in range(a, b + 1):
        ipc[c] = f[1]
if len(sys.argv) > 4:
    for a, b, f in ranges(os.path.abspath(sys.argv[3])):
        for c in range(a, b + 1):
            isc[c] = 'Syllable_Modifier' if f[1] == 'Consonant_Final_Modifier' else f[1]
    for a, b, f in ranges(os.path.abspath(sys.argv[4])):
        for c in range(a, b + 1):
            ipc[c] = 'Not_Applicable' if f[1] == 'NA' else f[1]

blocks = [(0x0D80, 0x0DFF), (0x0F00, 0x0FFF), (0x1700, 0x177F), (0x1900, 0x1AAF), (0x1B00, 0x1C4F),
          (0x1CC0, 0x1CFF), (0xA800, 0xA82F), (0xA880, 0xA8DF), (0xA900, 0xA9DF), (0xAA00, 0xAA5F),
          (0xAA80, 0xAAFF), (0xABC0, 0xABFF), (0x10A00, 0x10A5F), (0x11000, 0x11AFF), (0x11C00, 0x11DBF),
          (0x11EE0, 0x11F5F)]

def in_blocks(c):
    return any(a <= c <= b for a, b in blocks)

def udi(c):
    return c in (0x00AD, 0x034F, 0x061C) or 0x115F <= c <= 0x1160 or 0x17B4 <= c <= 0x17B5 or \
        0x180B <= c <= 0x180F or 0x200B <= c <= 0x200F or 0x202A <= c <= 0x202E or 0x2060 <= c <= 0x206F or \
        c == 0x3164 or 0xFE00 <= c <= 0xFE0F or c == 0xFEFF or c == 0xFFA0 or 0x1BCA0 <= c <= 0x1BCA3 or \
        0x1D173 <= c <= 0x1D17A or 0xE0000 <= c <= 0xE0FFF

# the categories, in Pascal's numbering (ImgTextShape's Ux constants)
names = ['O', 'B', 'N', 'GB', 'CGJ', 'SUB', 'H', 'HN', 'ZWNJ', 'WJ', 'R', 'CS', 'IS', 'RK', 'HVM', 'Sk',
         'FAbv', 'FBlw', 'FPst', 'MAbv', 'MBlw', 'MPst', 'MPre', 'CMAbv', 'CMBlw', 'VAbv', 'VBlw', 'VPst',
         'VPre', 'VMAbv', 'VMBlw', 'VMPst', 'VMPre', 'SMAbv', 'SMBlw', 'FMAbv', 'FMBlw', 'FMPst']
num = {n: i for i, n in enumerate(names)}

def base_cat(U, S, D, G):
    sym_mod = S == 'Symbol_Modifier' or (len(sys.argv) <= 4 and 0x1B6B <= U <= 0x1B73)
    if S in ('Number', 'Consonant', 'Consonant_Head_Letter', 'Tone_Letter', 'Vowel_Independent') or \
            (G == 'Lo' and S in ('Avagraha', 'Bindu', 'Consonant_Final', 'Consonant_Medial',
                                 'Consonant_Subjoined', 'Vowel', 'Vowel_Dependent')):
        return 'B'
    if S == 'Brahmi_Joining_Number':
        return 'N'
    if S == 'Consonant_Placeholder' or U in (0x2015, 0x2022, 0x25FB, 0x25FC, 0x25FD, 0x25FE):
        return 'GB'
    if S == 'Joiner' or (D and G in ('Mc', 'Me', 'Mn')):
        return 'CGJ'
    if (S == 'Consonant_Final' and G != 'Lo') or S == 'Consonant_Succeeding_Repha':
        return 'F'
    if S == 'Syllable_Modifier':
        return 'FM'
    if (S == 'Consonant_Medial' and G != 'Lo') or S == 'Consonant_Initial_Postfixed':
        return 'M'
    if S in ('Nukta', 'Gemination_Mark', 'Consonant_Killer'):
        return 'CM'
    if S == 'Consonant_Subjoined' and G != 'Lo':
        return 'SUB'
    if S == 'Consonant_With_Stacker':
        return 'CS'
    if U == 0x0DCA:
        return 'HVM'
    if S == 'Virama':
        return 'H'
    if S == 'Number_Joiner':
        return 'HN'
    if U == 0x1A60:
        return 'Sk'
    if S == 'Invisible_Stacker':
        return 'IS'
    if S == 'Non_Joiner':
        return 'ZWNJ'
    if S == 'Reordering_Killer':
        return 'RK'
    if S in ('Consonant_Preceding_Repha', 'Consonant_Prefixed'):
        return 'R'
    if sym_mod:
        return 'SM'
    if S == 'Pure_Killer' or (G != 'Lo' and S in ('Vowel', 'Vowel_Dependent')):
        return 'V'
    if S in ('Tone_Mark', 'Cantillation_Mark', 'Register_Shifter', 'Visarga') or (G != 'Lo' and S == 'Bindu'):
        return 'VM'
    if (D and U not in (0x115F, 0x1160, 0x3164, 0xFFA0, 0x1BCA0, 0x1BCA1, 0x1BCA2, 0x1BCA3) and S == 'Other') or G == 'Cn':
        return 'WJ'
    return 'O'

pos_of = {
    'F': {'Abv': ['Top'], 'Blw': ['Bottom'], 'Pst': ['Right']},
    'M': {'Abv': ['Top'], 'Blw': ['Bottom', 'Bottom_And_Left', 'Bottom_And_Right'], 'Pst': ['Right'],
          'Pre': ['Left', 'Top_And_Bottom_And_Left']},
    'CM': {'Abv': ['Top'], 'Blw': ['Bottom', 'Overstruck']},
    'V': {'Abv': ['Top', 'Top_And_Bottom', 'Top_And_Bottom_And_Right', 'Top_And_Right'],
          'Blw': ['Bottom', 'Overstruck', 'Bottom_And_Right'], 'Pst': ['Right'],
          'Pre': ['Left', 'Top_And_Left', 'Top_And_Left_And_Right', 'Left_And_Right']},
    'VM': {'Abv': ['Top'], 'Blw': ['Bottom', 'Overstruck'], 'Pst': ['Right'], 'Pre': ['Left']},
    'SM': {'Abv': ['Top'], 'Blw': ['Bottom']},
    'FM': {'Abv': ['Top'], 'Blw': ['Bottom'], 'Pst': ['Not_Applicable']},
}

# where the HarfBuzz reference (15.0, newer Unicode data) classifies
# differently from the 15.1 data (found by TestText16): Batak pangolat and
# panongonan as invisible stackers
local = {0x1BF2: 'Invisible_Stacker', 0x1BF3: 'Invisible_Stacker'}

def use_cat(U):
    S = local.get(U, isc.get(U, 'Other'))
    P = ipc.get(U, 'Not_Applicable')
    G = gc.get(U, 'Cn')
    D = udi(U)
    if 0x1CE2 <= U <= 0x1CE8:
        S = 'Cantillation_Mark'
    if 0x0F18 <= U <= 0x0F19 or 0x0F3E <= U <= 0x0F3F:
        S = 'Vowel_Dependent'
    if U == 0x1CED:
        S = 'Tone_Mark'
    if U in (0x11302, 0x11303, 0x114C1):
        P = 'Top'
    c = base_cat(U, S, D, G)
    if c in pos_of:
        for k, v in pos_of[c].items():
            if P in v:
                return c + k
        # a position the mapping does not have: the first one
        return c + list(pos_of[c])[0]
    return c

rs = []
for c in range(0, 0x11F60):
    if in_blocks(c):
        v = use_cat(c)
        if gc.get(c, 'Cn') == 'Cn':
            v = 'O'
    else:
        v = use_cat(c)
        if v not in ('GB', 'CGJ', 'ZWNJ', 'WJ') or (v == 'WJ' and gc.get(c, 'Cn') == 'Cn'):
            v = 'O'
    n = num[v] | (128 if gc.get(c, 'Cn') in ('Mn', 'Mc', 'Me') else 0)
    if n == 0:
        continue
    if rs and rs[-1][1] == c - 1 and rs[-1][2] == n:
        rs[-1][1] = c
    else:
        rs.append([c, c, n])
dec = []
for c in range(0, 0x11F60):
    if not in_blocks(c):
        continue
    dd = unicodedata.decomposition(chr(c))
    if dd and not dd.startswith('<'):
        p = [int(x, 16) for x in dd.split()]
        if len(p) == 2:
            dec.append((c, p[0], p[1]))

with open(out, 'w') as o:
    o.write('(* text16: generated by tests/TestText16_ucd.py from the Unicode Character\n'
            '   Database %s (IndicSyllabicCategory, IndicPositionalCategory,\n'
            '   UnicodeData)%s; do not edit *)\n\n' % (unicodedata.unidata_version,
            ' and Microsoft\'s USE overrides' if len(sys.argv) > 4 else ''))
    o.write('const\n  TxuCatCount = %d;\n' % len(rs))
    o.write('  (* lo, hi, the USE category (Ux) + 128 for a mark (Mn Mc Me) *)\n')
    o.write('  TxuCats: array[0..TxuCatCount * 3 - 1] of Cardinal = (\n')
    items = ['$%X, $%X, %d' % tuple(r) for r in rs]
    for i in range(0, len(items), 4):
        o.write('    ' + ', '.join(items[i:i + 4]) + (',\n' if i + 4 < len(items) else ');\n'))
    o.write('  TxuDecCount = %d;\n' % len(dec))
    o.write('  (* the canonical decompositions: the character, its two parts *)\n')
    o.write('  TxuDec: array[0..TxuDecCount * 3 - 1] of Cardinal = (\n')
    items = ['$%X, $%X, $%X' % t for t in dec]
    for i in range(0, len(items), 4):
        o.write('    ' + ', '.join(items[i:i + 4]) + (',\n' if i + 4 < len(items) else ');\n'))
