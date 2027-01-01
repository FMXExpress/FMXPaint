program TestMarkdown20;

(*
  FMXPaint - Markdown for the Agent panel (src/ImgMarkdown.pas): inline
  spans (code, links, bare and <> URLs, images, bold / italic / strike,
  escapes, entities, URL safety) and blocks (paragraphs, ATX and setext
  headings, fences, rules, nested bullet / numbered / task lists, quotes
  holding blocks, GitHub tables with alignment), CommonMark-ish cases.

  Many inline cases come from PasClaw's src/tests/studio_inline_tests.pas
  (github.com/FMXExpress/PasClaw, MIT licence, Copyright (c) 2026
  FMXExpress), which tests the PasclawInline code ImgMarkdown adapts;
  citations and the image gate are gone, so those cases are not here.

  Build: fpc -Mdelphi -O2 -Fusrc -Fisrc tests/TestMarkdown20.dpr
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  SysUtils, ImgMarkdown;

var
  Passed: Integer = 0;
  Failed: Integer = 0;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then Inc(Passed)
  else
  begin
    Inc(Failed);
    WriteLn('FAIL: ', Msg);
  end;
end;

procedure Eq(const Got, Want, Msg: string);
begin
  if Got = Want then Inc(Passed)
  else
  begin
    Inc(Failed);
    WriteLn('FAIL: ', Msg);
    WriteLn('  got:  ', StringReplace(Got, #10, '\n', [rfReplaceAll]));
    WriteLn('  want: ', StringReplace(Want, #10, '\n', [rfReplaceAll]));
  end;
end;

function D(const S: string): string;
begin
  Result := MdSpansDump(MdInline(S));
end;

function B(const S: string): string;
begin
  Result := MdDump(MdParse(S));
end;

procedure TestInline;
begin
  (* PasClaw's cases *)
  Eq(D('plain words'), 'plain words', 'plain');
  Eq(D('a **b** c'), 'a <b>b</b> c', 'bold');
  Eq(D('a *b* c'), 'a <i>b</i> c', 'italic');
  Eq(D('a ~~b~~ c'), 'a <s>b</s> c', 'strike');
  Eq(D('***x***'), '<b><i>x</i></b>', 'three stars');
  Eq(D('*a' + #10 + 'b*'), '*a' + #10 + 'b*', 'italic stops at a line end');
  Eq(D('**unclosed'), '**unclosed', 'unclosed bold stays');
  Eq(D('2 * 3'), '2 * 3', 'a lone star');
  Eq(D('use `a*b*c` now'), 'use <code>a*b*c</code> now', 'code keeps stars');
  Eq(D('`https://x.io`'), '<code>https://x.io</code>', 'a URL in code is no link');
  Eq(D('``'), '``', 'empty code');
  Eq(D('[docs](https://x.io/d)'), '<a https://x.io/d>docs</a>', 'link');
  Eq(D('[**docs**](https://x.io/d)'), '<a https://x.io/d>docs</a>', 'link text emphasis');
  Eq(D('**see [a](https://x.io)**'), '<b>see </b><b><a https://x.io>a</a></b>', 'bold across a link');
  Eq(D('[`README.md`](https://x.io/r)'), '<a https://x.io/r>README.md</a>', 'code inside link text');
  Eq(D('[m](mailto:a@b.c)'), '<a mailto:a@b.c>m</a>', 'mailto link');
  Eq(D('[x](javascript:alert(1))'), '[x](javascript:alert(1))', 'javascript: is text');
  Eq(D('[x](file:///etc/passwd)'), '[x](file:///etc/passwd)', 'file: is text');
  Eq(D('[a](https://x.io/p q)'), '[a](<a https://x.io/p>x.io/p</a> q)', 'space ends a link URL');
  Eq(D('![cat](https://i.io/c.png)'), '<img https://i.io/c.png>cat</img>', 'image');
  Eq(D('go <https://x.io/a> now'), 'go <a https://x.io/a>x.io/a</a> now', 'angle');
  Eq(D('see https://x.io/a.'), 'see <a https://x.io/a>x.io/a</a>.', 'bare URL, full stop');
  Eq(D('(see https://x.io/a_(b))'), '(see <a https://x.io/a_(b)>x.io/a_(b)</a>)', 'bare URL, parens');
  Eq(D('**https://x.io**'), '<b><a https://x.io>x.io</a></b>', 'bold URL');
  Eq(D('https://'), 'https://', 'scheme alone');
  Eq(D('a' + #1 + 'b'), 'a b', 'a marker in the text');
  (* added rules *)
  Eq(D('2 * 3 * 4'), '2 * 3 * 4', 'stars with spaces are no emphasis');
  Eq(D('**a *b* c**'), '<b>a </b><b><i>b</i></b><b> c</b>', 'italic inside bold');
  Eq(D('__init__ and snake_case_name'), '<b>init</b> and snake_case_name', 'underscores');
  Eq(D('_it_ x'), '<i>it</i> x', 'underscore italic');
  Eq(D('\*not\* \`x\`'), '*not* `x`', 'escapes');
  Eq(D('`` a`b ``'), '<code>a`b</code>', 'double backtick code');
  Eq(D('`a\`'), '<code>a\</code>', 'no escape in code');
  Eq(D('[t](https://x.io "Title")'), '<a https://x.io>t</a>', 'link title');
  Eq(D('[w](https://en.wikipedia.org/wiki/A_(b))'), '<a https://en.wikipedia.org/wiki/A_(b)>w</a>', 'parens in a link');
  Eq(D('&lt;b&gt; &amp; &#65;&#x42;'), '<b> & AB', 'entities');
  Eq(D('`&amp;`'), '<code>&amp;</code>', 'entities stay in code');
  Eq(D('<mailto:a@b.c>'), '<a mailto:a@b.c>a@b.c</a>', 'angle mailto');
  Eq(D('xhttps://x.io'), 'xhttps://x.io', 'a scheme inside a word');
  Check(MdLinkAllowed('https://x.io/a'), 'https allowed');
  Check(MdLinkAllowed('mailto:a@b.c'), 'mailto allowed');
  Check(not MdLinkAllowed('javascript:alert(1)'), 'javascript refused');
  Check(not MdLinkAllowed('https://x.io/a b'), 'space refused');
  Check(not MdLinkAllowed('file:///c:/x'), 'file refused');
  Check(Length(MdInline(StringOfChar('[', 3000) + StringOfChar('*', 3000))) = 1, 'brackets and stars');
end;

procedure TestBlocks;
begin
  Eq(B(''), '', 'empty');
  Eq(B('one' + #10 + 'two' + #10#10 + 'three'), 'P0 one two' + #10 + '+P0 three', 'paragraphs');
  Eq(B('hard  ' + #10 + 'break\' + #10 + 'x'), 'P0 hard' + #10 + 'break' + #10 + 'x', 'hard breaks');
  Eq(B('# One' + #10 + '### Three ###' + #10 + '####### seven'),
    'H1 One' + #10 + 'H3 Three' + #10 + 'P0 ####### seven', 'ATX headings');
  Eq(B('#tag'), 'P0 #tag', 'no space: not a heading');
  Eq(B('Title' + #10 + '=====' + #10 + 'Sub' + #10 + '---'), 'H1 Title' + #10 + 'H2 Sub', 'setext');
  Eq(B('a' + #10#10 + '---' + #10 + '* * *' + #10 + '___'), 'P0 a' + #10 + 'R' + #10 + 'R' + #10 + 'R', 'rules');
  Eq(B('```pascal' + #10 + 'begin' + #10 + '  x := 1;' + #10 + '```' + #10 + 'after'),
    'C0 pascal|begin' + #10 + '  x := 1;' + #10 + 'P0 after', 'fence');
  Eq(B('~~~' + #10 + '```' + #10 + '~~~'), 'C0 |```', 'tilde fence holds backticks');
  Eq(B('```' + #10 + 'open'), 'C0 |open', 'unterminated fence keeps its code');
  Eq(B('```' + #10 + '**x** `y`' + #10 + '```'), 'C0 |**x** `y`', 'no inline in code');
  Eq(B('- a' + #10 + '- b' + #10 + '* c'), 'I0 - a' + #10 + 'I0 - b' + #10 + 'I0 - c', 'bullets');
  Eq(B('1. a' + #10 + '1. b' + #10 + '1. c'), 'I0 1. a' + #10 + 'I0 2. b' + #10 + 'I0 3. c', 'numbered from the first');
  Eq(B('3) a' + #10 + '4) b'), 'I0 3. a' + #10 + 'I0 4. b', 'start number and )');
  Eq(B('- a' + #10 + '  - b' + #10 + '    - c' + #10 + '  - d' + #10 + '- e'),
    'I0 - a' + #10 + 'I1 - b' + #10 + 'I2 - c' + #10 + 'I1 - d' + #10 + 'I0 - e', 'nested bullets');
  Eq(B('1. one' + #10 + '   - sub' + #10 + '2. two'),
    'I0 1. one' + #10 + 'I1 - sub' + #10 + 'I0 2. two', 'bullets inside numbers keep the count');
  Eq(B('- item' + #10 + 'lazy line'), 'I0 - item lazy line', 'lazy continuation');
  Eq(B('- item' + #10#10 + '  more text' + #10#10 + 'out'),
    'I0 - item' + #10 + '+P1 more text' + #10 + '+P0 out', 'paragraph inside an item');
  Eq(B('- a' + #10#10 + '- b'), 'I0 - a' + #10 + '+I0 - b', 'loose list');
  Eq(B('- [ ] todo' + #10 + '- [x] done'), 'I0 - [ ] todo' + #10 + 'I0 - [x] done', 'task items');
  Eq(B('text' + #10 + '2. not a list'), 'P0 text 2. not a list', 'only 1. interrupts a paragraph');
  Eq(B('text' + #10 + '- list'), 'P0 text' + #10 + 'I0 - list', 'a bullet interrupts a paragraph');
  Eq(B('- a' + #10 + '  ```' + #10 + '  code' + #10 + '  ```'), 'I0 - a' + #10 + 'C1 |code', 'fence in an item');
  Eq(B('> quoted **b**' + #10 + 'lazy'), '>P0 quoted <b>b</b> lazy', 'quote with lazy line');
  Eq(B('> # H' + #10 + '> - x' + #10 + '>> deeper'), '>H1 H' + #10 + '>I0 - x' + #10 + '>>P0 deeper', 'quote holds blocks');
  Eq(B('| a | b |' + #10 + '|:--|--:|' + #10 + '| 1 | `x|y` |' + #10 + '| 3 \| 4 |'),
    'TLR a|b;1|<code>x|y</code>;3 | 4|', 'table, alignment, pipes in code and escaped');
  Eq(B('Name | Value' + #10 + '--- | :---:' + #10 + 'a | **b**' + #10#10 + 'after'),
    'TC Name|Value;a|<b>b</b>' + #10 + '+P0 after', 'table without outer pipes');
  Eq(B('a | b' + #10 + 'no separator'), 'P0 a | b no separator', 'pipes alone are text');
  Eq(B('| a | b |' + #10 + '|---|' + #10), 'P0 | a | b | |---|', 'column count must match');
  Eq(B('Intro:' + #10 + '| h |' + #10 + '|---|' + #10 + '| c |'), 'P0 Intro:' + #10 + 'T h;c', 'table after a paragraph line');
  Eq(B('  indented para'), 'P0 indented para', 'indented text is a paragraph');
  Eq(MdPlainText(MdParse('# T' + #10#10 + '- a' + #10 + '- **b**' + #10#10 + '| x | y |' + #10 + '|---|---|' + #10 + '| 1 | 2 |')),
    'T' + sLineBreak + sLineBreak + MdBulletGlyph(0) + ' a' + sLineBreak + MdBulletGlyph(0) + ' b' +
    sLineBreak + sLineBreak + 'x'#9'y' + sLineBreak + '1'#9'2', 'plain text');
end;

procedure TestLarge;
var
  S: string;
  I: Integer;
  T0: TDateTime;
  R: TMdBlocks;
begin
  S := '';
  for I := 1 to 400 do
    S := S + '## Part ' + IntToStr(I) + #10 + 'Some **bold** and `code` with https://x.io/' + IntToStr(I) +
      ' and *more* text.' + #10 + '- item one' + #10 + '  - nested [l](https://y.io)' + #10#10;
  T0 := Now;
  R := MdParse(S);
  Check(Length(R) = 1600, 'many blocks: ' + IntToStr(Length(R)));
  Check((Now - T0) * 86400 < 2.0, 'parsed fast');
end;

begin
  TestInline;
  TestBlocks;
  TestLarge;
  WriteLn('TestMarkdown20: ', Passed, ' passed, ', Failed, ' failed');
  if Failed > 0 then Halt(1);
end.
