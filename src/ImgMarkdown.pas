unit ImgMarkdown;

(*
  FMXPaint - Markdown as the Agent panel shows a model's answer, with no
  FMX, so FPC compiles and tests it (tests/TestMarkdown20.dpr); the app
  draws the blocks (app/FPMarkdown.pas).

  Adapted from PasClaw (github.com/FMXExpress/PasClaw, MIT licence,
  Copyright (c) 2026 FMXExpress):
    - the inline spans are PasClaw Studio's PasclawInline.pas (code spans
      first, then images, links, <https://...>, bare URLs, then **bold**,
      *italic*, ~~strike~~ over what is left; http(s) / mailto links only;
      a bare URL's end and its short form). Taken out: citations and
      sources, the image gate and hosts list. Added: backslash escapes,
      code spans of several backticks, link titles, __bold__ / _italic_
      kept off intraword underscores, emphasis that needs a non-space
      inside its delimiters ("2 * 3 * 4" stays text), entities.
    - the block rules are those of PasClaw.Client.Markdown's
      MarkdownToBlocks (a flat list of blocks, prose lines joined into one
      paragraph, an unterminated fence keeps its code) and Studio's chat
      renderer (MasterDetail.pas AddBodyTextBlock / RenderBodyBlocks:
      tables with or without outer pipes, found by their separator row;
      ordered items "12." and "3)"; rules of -, * or _; #### headings;
      the bullet glyph per depth). Added: nested lists by indentation with
      continuation lines and paragraphs inside items, block quotes that
      hold any block (nested too), ~~~ fences, setext headings, task
      items, column alignment, hard line breaks.

  PasClaw's licence:
    Permission is hereby granted, free of charge, to any person obtaining a
    copy of this software and associated documentation files (the
    "Software"), to deal in the Software without restriction, including
    without limitation the rights to use, copy, modify, merge, publish,
    distribute, sublicense, and/or sell copies of the Software, and to
    permit persons to whom the Software is furnished to do so, subject to
    the following conditions: The above copyright notice and this
    permission notice shall be included in all copies or substantial
    portions of the Software. THE SOFTWARE IS PROVIDED "AS IS", WITHOUT
    WARRANTY OF ANY KIND, EXPRESS OR IMPLIED.

  Not supported (shown as text): HTML, indented code blocks (a model's
  four-space list continuation would turn into code), reference links.

  Strings: FPC's string is UTF-8 bytes here, Delphi's UTF-16; the parser
  only looks at ASCII characters, so both work unchanged.
*)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}
{$H+}

interface

type
  TMdSpanKind = (mkText, mkCode, mkLink, mkImage);

  TMdSpan = record
    Kind: TMdSpanKind;
    Text: string;     (* what is drawn; an image's alt text *)
    Url: string;      (* a link's or image's address *)
    Bold: Boolean;
    Italic: Boolean;
    Strike: Boolean;
  end;

  TMdSpans = array of TMdSpan;
  TMdCells = array of TMdSpans;      (* one table row *)
  TMdRows = array of TMdCells;
  TMdAlign = (maNone, maLeft, maCenter, maRight);
  TMdAligns = array of TMdAlign;

  TMdBlockKind = (mbParagraph, mbHeading, mbItem, mbCode, mbRule, mbTable);

  TMdBlock = record
    Kind: TMdBlockKind;
    Level: Integer;     (* a heading's 1..6 *)
    Indent: Integer;    (* list levels the block sits in: an item's marker
                           stands at Indent, its text at Indent + 1; a
                           paragraph / code / table inside an item at the
                           item's Indent + 1 *)
    Quote: Integer;     (* block quote depth *)
    Ordered: Boolean;   (* an item: numbered *)
    Number: Integer;    (* an ordered item's number *)
    Task: Integer;      (* an item: 0 none, 1 "[ ]", 2 "[x]" *)
    Gap: Boolean;       (* a blank line came before it *)
    Text: string;       (* the inline source; a code block's text *)
    Lang: string;       (* a fence's language *)
    Spans: TMdSpans;    (* Text parsed (paragraph, heading, item) *)
    Rows: TMdRows;      (* a table; row 0 is the header *)
    Aligns: TMdAligns;
  end;

  TMdBlocks = array of TMdBlock;

const
  (* The longest address made into a link: past it, text. *)
  MD_URL_MAX = 8192;

function MdParse(const S: string): TMdBlocks;
function MdInline(const S: string): TMdSpans;
(* The text the spans draw (an image as its alt text). *)
function MdSpansText(const Spans: TMdSpans): string;
(* The blocks as readable plain text: markers gone, bullets and numbers
   kept, a table's cells separated by tabs. *)
function MdPlainText(const B: TMdBlocks): string;
(* Whether a link may be opened: http(s) with a host, or mailto:. *)
function MdLinkAllowed(const Url: string): Boolean;
function MdShortUrl(const Url: string): string;
function MdTrimUrlEnd(const Url: string; out Tail: string): string;
(* The bullet drawn for an item at list depth D. *)
function MdBulletGlyph(D: Integer): string;
function MdTaskGlyph(Done: Boolean): string;
(* One line per block, for tests: "P text", "H2 text", "I1 3. text",
   "C lang|code", "R", "T a|b;c|d", inline marks as <b> <i> <s> <code>
   <a href>; a quote's blocks prefixed with ">" per level. *)
function MdDump(const B: TMdBlocks): string;
function MdSpansDump(const Spans: TMdSpans): string;

implementation

uses
  SysUtils, Classes;

const
  MARK = #1;   (* where a span set aside by an earlier pass stands *)
{$IFDEF FPC}
  ELLIPSIS = #$E2#$80#$A6;
  G_BULLET0 = #$E2#$80#$A2;   (* U+2022 *)
  G_BULLET1 = #$E2#$97#$A6;   (* U+25E6 *)
  G_BULLET2 = #$E2#$96#$AA;   (* U+25AA *)
  G_BOX = #$E2#$98#$90;       (* U+2610 *)
  G_BOXDONE = #$E2#$98#$91;   (* U+2611 *)
{$ELSE}
  ELLIPSIS = #$2026;
  G_BULLET0 = #$2022;
  G_BULLET1 = #$25E6;
  G_BULLET2 = #$25AA;
  G_BOX = #$2610;
  G_BOXDONE = #$2611;
{$ENDIF}
  F_BOLD = 1;
  F_ITALIC = 2;
  F_STRIKE = 4;

type
  TFlags = array of Byte;

function MdBulletGlyph(D: Integer): string;
begin
  case D mod 3 of
    0: Result := G_BULLET0;
    1: Result := G_BULLET1;
  else
    Result := G_BULLET2;
  end;
end;

function MdTaskGlyph(Done: Boolean): string;
begin
  if Done then Result := G_BOXDONE else Result := G_BOX;
end;

function IsSpace(C: Char): Boolean;
begin
  Result := C <= ' ';
end;

function IsAlnum(C: Char): Boolean;
begin
  Result := CharInSet(C, ['0'..'9', 'A'..'Z', 'a'..'z']) or (Ord(C) >= 128);
end;

function IsAsciiPunct(C: Char): Boolean;
begin
  Result := CharInSet(C, ['!'..'/', ':'..'@', '['..'`', '{'..'~']);
end;

function AtText(const S: string; P: Integer; const Sub: string;
  IgnoreCase: Boolean): Boolean;
var
  I: Integer;
  A, B: Char;
begin
  Result := False;
  if (P < 1) or (P + Length(Sub) - 1 > Length(S)) then Exit;
  for I := 1 to Length(Sub) do
  begin
    A := S[P + I - 1];
    B := Sub[I];
    if IgnoreCase then
    begin
      A := UpCase(A);
      B := UpCase(B);
    end;
    if A <> B then Exit;
  end;
  Result := True;
end;

function CountChar(const S: string; C: Char): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 1 to Length(S) do
    if S[I] = C then Inc(Result);
end;

(* A code point as this compiler's string: UTF-8 bytes or UTF-16. *)
function CodePointStr(CP: Cardinal): string;
begin
  if (CP = 0) or (CP > $10FFFF) or ((CP >= $D800) and (CP <= $DFFF)) then CP := $FFFD;
{$IFDEF FPC}
  if CP < $80 then
    Result := Chr(CP)
  else if CP < $800 then
    Result := Chr($C0 or (CP shr 6)) + Chr($80 or (CP and $3F))
  else if CP < $10000 then
    Result := Chr($E0 or (CP shr 12)) + Chr($80 or ((CP shr 6) and $3F)) +
      Chr($80 or (CP and $3F))
  else
    Result := Chr($F0 or (CP shr 18)) + Chr($80 or ((CP shr 12) and $3F)) +
      Chr($80 or ((CP shr 6) and $3F)) + Chr($80 or (CP and $3F));
{$ELSE}
  if CP < $10000 then
    Result := Char(CP)
  else
    Result := Char($D800 + ((CP - $10000) shr 10)) + Char($DC00 + ((CP - $10000) and $3FF));
{$ENDIF}
end;

(* &amp; &lt; &gt; &quot; &apos; &nbsp; &#N; &#xH; and a few more *)
function DecodeEntities(const S: string): string;
var
  I, J: Integer;
  Name: string;
  R: string;
  V: Cardinal;
  Ok: Boolean;
begin
  if Pos('&', S) = 0 then
  begin
    Result := S;
    Exit;
  end;
  Result := '';
  I := 1;
  while I <= Length(S) do
  begin
    if S[I] = '&' then
    begin
      J := I + 1;
      while (J <= Length(S)) and (J - I <= 10) and (S[J] <> ';') and
        CharInSet(S[J], ['#', '0'..'9', 'a'..'z', 'A'..'Z']) do
        Inc(J);
      if (J <= Length(S)) and (S[J] = ';') and (J > I + 1) then
      begin
        Name := Copy(S, I + 1, J - I - 1);
        R := '';
        if Name = 'amp' then R := '&'
        else if Name = 'lt' then R := '<'
        else if Name = 'gt' then R := '>'
        else if Name = 'quot' then R := '"'
        else if Name = 'apos' then R := ''''
        else if Name = 'nbsp' then R := CodePointStr($A0)
        else if Name = 'copy' then R := CodePointStr($A9)
        else if Name = 'reg' then R := CodePointStr($AE)
        else if Name = 'trade' then R := CodePointStr($2122)
        else if Name = 'mdash' then R := CodePointStr($2014)
        else if Name = 'ndash' then R := CodePointStr($2013)
        else if Name = 'hellip' then R := CodePointStr($2026)
        else if Name = 'times' then R := CodePointStr($D7)
        else if Name = 'deg' then R := CodePointStr($B0)
        else if (Length(Name) >= 2) and (Name[1] = '#') then
        begin
          Ok := True;
          V := 0;
          if CharInSet(Name[2], ['x', 'X']) then
          begin
            if Length(Name) < 3 then Ok := False;
            for J := 3 to Length(Name) do
              if CharInSet(Name[J], ['0'..'9']) then V := V * 16 + Cardinal(Ord(Name[J]) - 48)
              else if CharInSet(Name[J], ['a'..'f']) then V := V * 16 + Cardinal(Ord(Name[J]) - 87)
              else if CharInSet(Name[J], ['A'..'F']) then V := V * 16 + Cardinal(Ord(Name[J]) - 55)
              else Ok := False;
          end
          else
            for J := 2 to Length(Name) do
              if CharInSet(Name[J], ['0'..'9']) then V := V * 10 + Cardinal(Ord(Name[J]) - 48)
              else Ok := False;
          if Ok and (Length(Name) <= 9) then R := CodePointStr(V);
        end;
        if R <> '' then
        begin
          Result := Result + R;
          I := I + Length(Name) + 2;
          Continue;
        end;
      end;
    end;
    Result := Result + S[I];
    Inc(I);
  end;
end;

(* ====================================================================== *)
(* URLs (PasclawInline)                                                   *)
(* ====================================================================== *)

function MdTrimUrlEnd(const Url: string; out Tail: string): string;
var
  Last: Char;
begin
  Result := Url;
  Tail := '';
  while Result <> '' do
  begin
    Last := Result[Length(Result)];
    if CharInSet(Last, ['.', ',', ';', ':', '!', '?', '''', '"', '*', '_', '~']) or
      ((Last = ')') and (CountChar(Result, '(') < CountChar(Result, ')'))) then
    begin
      Tail := Last + Tail;
      SetLength(Result, Length(Result) - 1);
    end
    else
      Break;
  end;
end;

function MdShortUrl(const Url: string): string;
begin
  Result := Url;
  if AtText(Result, 1, 'https://', True) then Delete(Result, 1, 8)
  else if AtText(Result, 1, 'http://', True) then Delete(Result, 1, 7);
  if Length(Result) > 64 then Result := Copy(Result, 1, 61) + ELLIPSIS;
end;

(* 'https://' or 'http://' at P, lower case as PasClaw's web UI takes it. *)
function SchemeLen(const S: string; P: Integer): Integer;
begin
  if AtText(S, P, 'https://', False) then Result := 8
  else if AtText(S, P, 'http://', False) then Result := 7
  else Result := 0;
end;

function UrlHostOf(const Url: string): string;
var
  I, N, At: Integer;
begin
  Result := '';
  N := SchemeLen(LowerCase(Copy(Url, 1, 8)), 1);
  if N = 0 then Exit;
  I := N + 1;
  while (I <= Length(Url)) and not CharInSet(Url[I], ['/', '?', '#', '\']) do Inc(I);
  Result := Copy(Url, N + 1, I - N - 1);
  At := LastDelimiter('@', Result);
  if At > 0 then Delete(Result, 1, At);
  Result := LowerCase(Result);
end;

function MdLinkAllowed(const Url: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  if (Url = '') or (Length(Url) > MD_URL_MAX) then Exit;
  for I := 1 to Length(Url) do
    if IsSpace(Url[I]) or CharInSet(Url[I], ['"', '<', '>', '\', '`']) then Exit;
  if AtText(Url, 1, 'mailto:', True) then
  begin
    Result := Length(Url) > 7;
    Exit;
  end;
  Result := UrlHostOf(Url) <> '';
end;

(* ====================================================================== *)
(* inline passes (PasclawInline, extended)                                *)
(* ====================================================================== *)

type
  TTok = record
    Kind: TMdSpanKind;
    Text: string;
    Url: string;
  end;

  TToks = array of TTok;

  TWork = record
    S: string;       (* the text, a MARK for each token *)
    Toks: TToks;     (* the tokens, in the order of their marks *)
  end;

function MarksBefore(const S: string; P: Integer): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 1 to P - 1 do
    if S[I] = MARK then Inc(Result);
end;

(* What a stretch of the work says, its tokens put back as their text. *)
function Expand(const W: TWork; P, Len: Integer): string;
var
  I, K: Integer;
begin
  Result := '';
  K := MarksBefore(W.S, P);
  for I := P to P + Len - 1 do
    if W.S[I] = MARK then
    begin
      if K <= High(W.Toks) then Result := Result + W.Toks[K].Text;
      Inc(K);
    end
    else
      Result := Result + W.S[I];
end;

(* The stretch P..P+Len-1 becomes the token T (tokens inside it are taken
   in), and what follows is Tail then the rest. Returns where to go on. *)
function Put(var W: TWork; P, Len: Integer; const T: TTok; const Tail: string): Integer;
var
  Before, Inside, I: Integer;
begin
  Before := MarksBefore(W.S, P);
  Inside := 0;
  for I := P to P + Len - 1 do
    if W.S[I] = MARK then Inc(Inside);
  for I := Before to High(W.Toks) - Inside do
    W.Toks[I] := W.Toks[I + Inside];
  SetLength(W.Toks, Length(W.Toks) - Inside);
  SetLength(W.Toks, Length(W.Toks) + 1);
  for I := High(W.Toks) downto Before + 1 do
    W.Toks[I] := W.Toks[I - 1];
  W.Toks[Before] := T;
  W.S := Copy(W.S, 1, P - 1) + MARK + Tail + Copy(W.S, P + Len, MaxInt);
  Result := P + 1 + Length(Tail);
end;

function MakeTok(Kind: TMdSpanKind; const Text, Url: string): TTok;
begin
  Result.Kind := Kind;
  Result.Text := Text;
  Result.Url := Url;
end;

function RunLen(const S: string; P: Integer; C: Char): Integer;
begin
  Result := 0;
  while (P + Result <= Length(S)) and (S[P + Result] = C) do Inc(Result);
end;

(* A code span opening at P (a run of N backticks): the position of its
   closing run of exactly N, or 0. *)
function CodeClose(const S: string; P, N: Integer): Integer;
var
  J, K: Integer;
begin
  Result := 0;
  J := P + N;
  while J <= Length(S) do
  begin
    if S[J] = '`' then
    begin
      K := RunLen(S, J, '`');
      if K = N then
      begin
        Result := J;
        Exit;
      end;
      J := J + K;
    end
    else
      Inc(J);
  end;
end;

(* \X for ASCII punctuation: X as text no later pass sees (code spans are
   left for PassCode: escapes do not work inside them) *)
procedure PassEscapes(var W: TWork);
var
  I, N, C: Integer;
begin
  I := 1;
  while I <= Length(W.S) do
  begin
    if W.S[I] = '`' then
    begin
      N := RunLen(W.S, I, '`');
      C := CodeClose(W.S, I, N);
      if C > 0 then I := C + N else I := I + N;
      Continue;
    end;
    if (W.S[I] = '\') and (I < Length(W.S)) and IsAsciiPunct(W.S[I + 1]) then
    begin
      I := Put(W, I, 2, MakeTok(mkText, W.S[I + 1], ''), '');
      Continue;
    end;
    Inc(I);
  end;
end;

procedure PassCode(var W: TWork);
var
  I, N, C: Integer;
  T: string;
begin
  I := 1;
  while I <= Length(W.S) do
  begin
    if W.S[I] <> '`' then
    begin
      Inc(I);
      Continue;
    end;
    N := RunLen(W.S, I, '`');
    C := CodeClose(W.S, I, N);
    if C = 0 then
    begin
      I := I + N;
      Continue;
    end;
    T := Expand(W, I + N, C - I - N);
    T := StringReplace(T, #10, ' ', [rfReplaceAll]);
    (* one space each side is padding, as CommonMark has it *)
    if (Length(T) >= 2) and (T[1] = ' ') and (T[Length(T)] = ' ') and (Trim(T) <> '') then
      T := Copy(T, 2, Length(T) - 2);
    if T = '' then
    begin
      I := I + N;
      Continue;
    end;
    I := Put(W, I, C + N - I, MakeTok(mkCode, T, ''), '');
  end;
end;

(* An address in ( ) at P: http(s) (or, for a link, mailto:) and then no
   ) or space; returns its length, 0 when there is none. *)
function UrlAt(const S: string; P: Integer; Mail: Boolean): Integer;
var
  N, J, Depth: Integer;
begin
  Result := 0;
  N := SchemeLen(S, P);
  if (N = 0) and Mail and AtText(S, P, 'mailto:', False) then N := 7;
  if N = 0 then Exit;
  J := P + N;
  Depth := 0;
  while (J <= Length(S)) and not IsSpace(S[J]) and (S[J] <> MARK) do
  begin
    (* balanced parentheses stay in the address (Wikipedia links) *)
    if S[J] = '(' then Inc(Depth)
    else if S[J] = ')' then
    begin
      if Depth = 0 then Break;
      Dec(Depth);
    end;
    Inc(J);
  end;
  if (J = P + N) or (J - P > MD_URL_MAX) then Exit;
  Result := J - P;
end;

(* After an address at P: ")" or ' "title")'; the length through the ")",
   0 when neither follows. *)
function LinkTailLen(const S: string; P: Integer): Integer;
var
  J: Integer;
  Q: Char;
begin
  Result := 0;
  if P > Length(S) then Exit;
  if S[P] = ')' then
  begin
    Result := 1;
    Exit;
  end;
  J := P;
  while (J <= Length(S)) and (S[J] = ' ') do Inc(J);
  if (J = P) or (J > Length(S)) then Exit;
  Q := S[J];
  if Q = '(' then Q := ')'
  else if not CharInSet(Q, ['"', '''']) then Exit;
  Inc(J);
  while (J <= Length(S)) and (S[J] <> Q) and (S[J] <> MARK) do Inc(J);
  if (J > Length(S)) or (S[J] <> Q) then Exit;
  Inc(J);
  while (J <= Length(S)) and (S[J] = ' ') do Inc(J);
  if (J <= Length(S)) and (S[J] = ')') then Result := J - P + 1;
end;

function NoEmphasis(const T: string): string;
begin
  Result := StringReplace(T, '**', '', [rfReplaceAll]);
  Result := StringReplace(Result, '__', '', [rfReplaceAll]);
end;

(* [text](url) or, with Image, ![alt](url) *)
procedure PassLinks(var W: TWork; Image: Boolean);
var
  I, Start, Close, U, L: Integer;
  Url: string;
begin
  I := 1;
  while I <= Length(W.S) do
  begin
    if Image then
    begin
      if (W.S[I] <> '!') or (I = Length(W.S)) or (W.S[I + 1] <> '[') then
      begin
        Inc(I);
        Continue;
      end;
      Start := I + 1;
    end
    else
    begin
      if W.S[I] <> '[' then
      begin
        Inc(I);
        Continue;
      end;
      Start := I;
    end;
    Close := Start + 1;
    while (Close <= Length(W.S)) and (W.S[Close] <> ']') and (W.S[Close] <> '[') do Inc(Close);
    if (Close > Length(W.S)) or (W.S[Close] <> ']') or (Close >= Length(W.S)) or
      (W.S[Close + 1] <> '(') or ((Close = Start + 1) and not Image) then
    begin
      Inc(I);
      Continue;
    end;
    U := UrlAt(W.S, Close + 2, not Image);
    L := 0;
    if U > 0 then L := LinkTailLen(W.S, Close + 2 + U);
    if L = 0 then
    begin
      Inc(I);
      Continue;
    end;
    Url := Copy(W.S, Close + 2, U);
    if Image then
      I := Put(W, I, Close + 2 + U + L - I, MakeTok(mkImage,
        Expand(W, Start + 1, Close - Start - 1), Url), '')
    else
      I := Put(W, I, Close + 2 + U + L - I, MakeTok(mkLink,
        NoEmphasis(Expand(W, Start + 1, Close - Start - 1)), Url), '');
  end;
end;

procedure PassAngle(var W: TWork);
var
  I, J, N: Integer;
  Url: string;
begin
  I := 1;
  while I <= Length(W.S) do
  begin
    N := 0;
    if W.S[I] = '<' then
    begin
      N := SchemeLen(W.S, I + 1);
      if (N = 0) and AtText(W.S, I + 1, 'mailto:', False) then N := 7;
    end;
    if N = 0 then
    begin
      Inc(I);
      Continue;
    end;
    J := I + 1 + N;
    while (J <= Length(W.S)) and (W.S[J] <> '>') and not IsSpace(W.S[J]) and
      (W.S[J] <> MARK) do
      Inc(J);
    if (J > Length(W.S)) or (W.S[J] <> '>') or (J = I + 1 + N) or (J - I > MD_URL_MAX) then
    begin
      Inc(I);
      Continue;
    end;
    Url := Copy(W.S, I + 1, J - I - 1);
    if AtText(Url, 1, 'mailto:', False) then
      I := Put(W, I, J - I + 1, MakeTok(mkLink, Copy(Url, 8, MaxInt), Url), '')
    else
      I := Put(W, I, J - I + 1, MakeTok(mkLink, MdShortUrl(Url), Url), '');
  end;
end;

procedure PassBare(var W: TWork);
var
  I, J, N: Integer;
  Url, Tail: string;
begin
  I := 1;
  while I <= Length(W.S) do
  begin
    N := SchemeLen(W.S, I);
    if (N = 0) or ((I > 1) and IsAlnum(W.S[I - 1])) then
    begin
      Inc(I);
      Continue;
    end;
    J := I + N;
    while (J <= Length(W.S)) and not IsSpace(W.S[J]) and (W.S[J] <> MARK) and
      not CharInSet(W.S[J], ['"', '''', '<', '>']) do
      Inc(J);
    Url := MdTrimUrlEnd(Copy(W.S, I, J - I), Tail);
    if (Length(Url) <= N) or (Length(Url) > MD_URL_MAX) or (UrlHostOf(Url) = '') or
      (UrlHostOf(Url)[1] = '.') then
    begin
      I := J;
      Continue;
    end;
    I := Put(W, I, J - I, MakeTok(mkLink, MdShortUrl(Url), Url), Tail);
  end;
end;

(* One emphasis pass: Delim, then at least one character, then Delim: the
   delimiters go, the characters between take Flag. An opener is followed
   by a non-space, a closer preceded by one; with WordBound ("_") neither
   may touch a letter or digit outside, so snake_case stays. Delimiter
   characters that cannot close are passed over (**a *b* c** is bold). *)
procedure PassEmph(var S: string; var Flags: TFlags; const Delim: string;
  Flag: Byte; NoNewline, WordBound: Boolean);
var
  I, J, K, D, N: Integer;
  OutS: string;
  OutF: TFlags;
  Found: Boolean;

  procedure Emit(C: Char; F: Byte);
  begin
    Inc(N);
    if N > Length(OutS) then
    begin
      SetLength(OutS, N * 2 + 16);
      SetLength(OutF, N * 2 + 16);
    end;
    OutS[N] := C;
    OutF[N - 1] := F;
  end;

  function CanOpen(P: Integer): Boolean;
  begin
    (* a token (MARK) counts as a word, not as a space *)
    Result := (P + D <= Length(S)) and (S[P + D] <> Delim[1]) and
      ((S[P + D] = MARK) or not IsSpace(S[P + D])) and
      not (WordBound and (P > 1) and IsAlnum(S[P - 1]));
    (* inside a longer run of the same character: not this delimiter *)
    if Result and (Length(Delim) = 1) and (((P > 1) and (S[P - 1] = Delim[1])) or
      ((P < Length(S)) and (S[P + 1] = Delim[1]))) then
      Result := False;
  end;

  function CanClose(P: Integer): Boolean;
  begin
    Result := (P > 1) and ((S[P - 1] = MARK) or not IsSpace(S[P - 1])) and
      not (WordBound and (P + D <= Length(S)) and IsAlnum(S[P + D]));
  end;

begin
  D := Length(Delim);
  N := 0;
  OutS := '';
  OutF := nil;
  I := 1;
  while I <= Length(S) do
  begin
    if AtText(S, I, Delim, False) and CanOpen(I) then
    begin
      J := I + D;
      Found := False;
      while J <= Length(S) do
      begin
        if NoNewline and CharInSet(S[J], [#10, #13]) then Break;
        if (J > I + D) and AtText(S, J, Delim, False) and CanClose(J) then
        begin
          Found := True;
          Break;
        end;
        Inc(J);
      end;
      if Found then
      begin
        for K := I + D to J - 1 do
          Emit(S[K], Flags[K - 1] or Flag);
        I := J + D;
        Continue;
      end;
    end;
    Emit(S[I], Flags[I - 1]);
    Inc(I);
  end;
  SetLength(OutS, N);
  SetLength(OutF, N);
  S := OutS;
  Flags := OutF;
end;

function MdInline(const S: string): TMdSpans;
var
  W: TWork;
  Flags: TFlags;
  I, K: Integer;
  Run: string;
  RunF: Byte;
  Spans: TMdSpans;

  procedure Add(Kind: TMdSpanKind; const Text, Url: string; F: Byte);
  var
    N: Integer;
    T: string;
  begin
    if (Kind = mkText) and (Text = '') then Exit;
    T := Text;
    if Kind <> mkCode then T := DecodeEntities(T);
    N := Length(Spans);
    (* text next to text in the same style is one span *)
    if (Kind = mkText) and (N > 0) and (Spans[N - 1].Kind = mkText) and
      (Spans[N - 1].Bold = ((F and F_BOLD) <> 0)) and
      (Spans[N - 1].Italic = ((F and F_ITALIC) <> 0)) and
      (Spans[N - 1].Strike = ((F and F_STRIKE) <> 0)) then
    begin
      Spans[N - 1].Text := Spans[N - 1].Text + T;
      Exit;
    end;
    SetLength(Spans, N + 1);
    Spans[N].Kind := Kind;
    Spans[N].Text := T;
    Spans[N].Url := Url;
    Spans[N].Bold := (F and F_BOLD) <> 0;
    Spans[N].Italic := (F and F_ITALIC) <> 0;
    Spans[N].Strike := (F and F_STRIKE) <> 0;
  end;

begin
  Spans := nil;
  (* a MARK in the text itself would pass for one of ours *)
  W.S := StringReplace(S, MARK, ' ', [rfReplaceAll]);
  W.Toks := nil;
  PassEscapes(W);
  PassCode(W);
  PassLinks(W, True);
  PassLinks(W, False);
  PassAngle(W);
  PassBare(W);
  SetLength(Flags, Length(W.S));
  for I := 0 to High(Flags) do Flags[I] := 0;
  PassEmph(W.S, Flags, '**', F_BOLD, False, False);
  PassEmph(W.S, Flags, '__', F_BOLD, False, True);
  PassEmph(W.S, Flags, '*', F_ITALIC, True, False);
  PassEmph(W.S, Flags, '_', F_ITALIC, True, True);
  PassEmph(W.S, Flags, '~~', F_STRIKE, False, False);
  Run := '';
  RunF := 0;
  K := 0;
  for I := 1 to Length(W.S) do
  begin
    if (W.S[I] = MARK) or (Flags[I - 1] <> RunF) then
    begin
      Add(mkText, Run, '', RunF);
      Run := '';
      RunF := Flags[I - 1];
    end;
    if W.S[I] = MARK then
    begin
      if K <= High(W.Toks) then Add(W.Toks[K].Kind, W.Toks[K].Text, W.Toks[K].Url, Flags[I - 1]);
      Inc(K);
    end
    else
      Run := Run + W.S[I];
  end;
  Add(mkText, Run, '', RunF);
  Result := Spans;
end;

function MdSpansText(const Spans: TMdSpans): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(Spans) do Result := Result + Spans[I].Text;
end;

(* ====================================================================== *)
(* blocks                                                                 *)
(* ====================================================================== *)

(* leading tabs to four-column stops *)
function ExpandTabs(const L: string): string;
var
  I, Col: Integer;
begin
  if Pos(#9, L) = 0 then
  begin
    Result := L;
    Exit;
  end;
  Result := '';
  Col := 0;
  I := 1;
  while (I <= Length(L)) and CharInSet(L[I], [' ', #9]) do
  begin
    if L[I] = #9 then
    begin
      repeat
        Result := Result + ' ';
        Inc(Col);
      until Col mod 4 = 0;
    end
    else
    begin
      Result := Result + ' ';
      Inc(Col);
    end;
    Inc(I);
  end;
  Result := Result + Copy(L, I, MaxInt);
end;

function LeadSpaces(const L: string): Integer;
begin
  Result := 0;
  while (Result < Length(L)) and (L[Result + 1] = ' ') do Inc(Result);
end;

function IsRule(const T: string): Boolean;
var
  I, N: Integer;
  C: Char;
begin
  Result := False;
  if T = '' then Exit;
  C := T[1];
  if not CharInSet(C, ['-', '*', '_']) then Exit;
  N := 0;
  for I := 1 to Length(T) do
    if T[I] = C then Inc(N)
    else if not CharInSet(T[I], [' ', #9]) then Exit;
  Result := N >= 3;
end;

(* "===" or "---" (spaces after only): a setext underline; 1 or 2, else 0 *)
function SetextLevel(const T: string): Integer;
var
  S: string;
  I: Integer;
begin
  Result := 0;
  S := TrimRight(T);
  if S = '' then Exit;
  for I := 1 to Length(S) do
    if S[I] <> S[1] then Exit;
  if S[1] = '=' then Result := 1
  else if (S[1] = '-') and (Length(S) >= 2) then Result := 2;
end;

function HeadingAt(const T: string; out Level: Integer; out Body: string): Boolean;
var
  I, J: Integer;
begin
  Result := False;
  Level := 0;
  I := 1;
  while (I <= Length(T)) and (T[I] = '#') do Inc(I);
  if (I = 1) or (I > 7) then Exit;
  if (I <= Length(T)) and (T[I] <> ' ') and (T[I] <> #9) then Exit;
  Level := I - 1;
  Body := Trim(Copy(T, I, MaxInt));
  (* a closing run of #, after a space *)
  J := Length(Body);
  while (J > 0) and (Body[J] = '#') do Dec(J);
  if (J = 0) then Body := ''
  else if (J < Length(Body)) and (Body[J] = ' ') then Body := TrimRight(Copy(Body, 1, J));
  Result := True;
end;

(* "- ", "* ", "+ ", "12. ", "3) ": the marker's width (with the spaces
   after it, at most four of them taken), 0 when T starts no item *)
function ItemAt(const T: string; out Ordered: Boolean; out Num: Integer): Integer;
var
  I, Sp: Integer;
begin
  Result := 0;
  Ordered := False;
  Num := 0;
  if T = '' then Exit;
  if CharInSet(T[1], ['-', '*', '+']) then
    I := 2
  else
  begin
    I := 1;
    while (I <= Length(T)) and (I <= 9) and CharInSet(T[I], ['0'..'9']) do Inc(I);
    if (I = 1) or (I > Length(T)) or not CharInSet(T[I], ['.', ')']) then Exit;
    Num := StrToIntDef(Copy(T, 1, I - 1), 1);
    Ordered := True;
    Inc(I);
  end;
  if I > Length(T) then
  begin
    Result := I - 1;  (* an empty item *)
    Exit;
  end;
  if (T[I] <> ' ') and (T[I] <> #9) then Exit;
  Sp := 0;
  while (I + Sp <= Length(T)) and (T[I + Sp] = ' ') do Inc(Sp);
  if (Sp > 4) or (I + Sp > Length(T)) then Sp := 1;
  Result := I - 1 + Sp;
end;

function FenceAt(const T: string; out Ch: Char; out Len: Integer; out Lang: string): Boolean;
begin
  Result := False;
  Len := 0;
  Lang := '';
  if T = '' then Exit;
  Ch := T[1];
  if not CharInSet(Ch, ['`', '~']) then Exit;
  Len := RunLen(T, 1, Ch);
  if Len < 3 then Exit;
  Lang := Trim(Copy(T, Len + 1, MaxInt));
  if (Ch = '`') and (Pos('`', Lang) > 0) then Exit;
  if Pos(' ', Lang) > 0 then Lang := Copy(Lang, 1, Pos(' ', Lang) - 1);
  Result := True;
end;

(* a table row's cells: split at "|" outside code spans and not escaped;
   outer pipes optional *)
function SplitCells(const Line: string): TStringList;
var
  S, Cur: string;
  I, N, C: Integer;
begin
  Result := TStringList.Create;
  S := Trim(Line);
  if (S <> '') and (S[1] = '|') then Delete(S, 1, 1);
  if (S <> '') and (S[Length(S)] = '|') and ((Length(S) < 2) or (S[Length(S) - 1] <> '\')) then
    SetLength(S, Length(S) - 1);
  Cur := '';
  I := 1;
  while I <= Length(S) do
  begin
    if (S[I] = '\') and (I < Length(S)) and (S[I + 1] = '|') then
    begin
      Cur := Cur + '|';
      Inc(I, 2);
      Continue;
    end;
    if S[I] = '`' then
    begin
      N := RunLen(S, I, '`');
      C := CodeClose(S, I, N);
      if C > 0 then
      begin
        Cur := Cur + Copy(S, I, C + N - I);
        I := C + N;
        Continue;
      end;
      Cur := Cur + Copy(S, I, N);
      I := I + N;
      Continue;
    end;
    if S[I] = '|' then
    begin
      Result.Add(Trim(Cur));
      Cur := '';
    end
    else
      Cur := Cur + S[I];
    Inc(I);
  end;
  Result.Add(Trim(Cur));
end;

(* |---|:--:|--:| : the column count and alignments, 0 when not one *)
function SeparatorCols(const Line: string; out Aligns: TMdAligns): Integer;
var
  L: TStringList;
  I, J: Integer;
  C: string;
  Left, Right: Boolean;
begin
  Result := 0;
  Aligns := nil;
  if (Pos('-', Line) = 0) then Exit;
  if (Pos('|', Line) = 0) and (Pos(':', Line) = 0) then Exit;
  L := SplitCells(Line);
  try
    SetLength(Aligns, L.Count);
    for I := 0 to L.Count - 1 do
    begin
      C := L[I];
      if C = '' then Exit;
      Left := C[1] = ':';
      Right := C[Length(C)] = ':';
      if Left then Delete(C, 1, 1);
      if Right and (C <> '') then SetLength(C, Length(C) - 1);
      if C = '' then Exit;
      for J := 1 to Length(C) do
        if C[J] <> '-' then Exit;
      if Left and Right then Aligns[I] := maCenter
      else if Right then Aligns[I] := maRight
      else if Left then Aligns[I] := maLeft
      else Aligns[I] := maNone;
    end;
    Result := L.Count;
  finally
    L.Free;
  end;
end;

type
  TListLevel = record
    MarkerCol: Integer;
    Ordered: Boolean;
  end;

  TListLevels = array of TListLevel;
  TIntArray = array of Integer;
  TBoolArray = array of Boolean;

  TMdParser = class
  private
    FOut: TMdBlocks;
    FLines: TStringList;
    FStack: TListLevels;
    FSP: Integer;
    (* per list depth: the number the next sibling item takes *)
    FNext: TIntArray;
    FNextValid: TBoolArray;
    FNextOrdered: TBoolArray;
    FPara: string;
    FHas: Boolean;        (* a paragraph or item is being collected *)
    FPend: TMdBlock;
    FHardBreak: Boolean;  (* the last collected line ended in a hard break *)
    procedure Emit(var B: TMdBlock);
    procedure Flush;
    procedure FitStack(Ind: Integer);
    procedure ForgetListsFrom(D: Integer);
    procedure AddLine(const T: string);
    function StartsBlock(const T: string): Boolean;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Run(const Text: string);
  end;

constructor TMdParser.Create;
begin
  inherited Create;
  FLines := TStringList.Create;
end;

destructor TMdParser.Destroy;
begin
  FLines.Free;
  inherited;
end;

function NewBlock(K: TMdBlockKind): TMdBlock;
begin
  Result.Kind := K;
  Result.Level := 0;
  Result.Indent := 0;
  Result.Quote := 0;
  Result.Ordered := False;
  Result.Number := 0;
  Result.Task := 0;
  Result.Gap := False;
  Result.Text := '';
  Result.Lang := '';
  Result.Spans := nil;
  Result.Rows := nil;
  Result.Aligns := nil;
end;

procedure TMdParser.Emit(var B: TMdBlock);
var
  N: Integer;
begin
  if B.Kind in [mbParagraph, mbHeading, mbItem] then B.Spans := MdInline(B.Text);
  N := Length(FOut);
  SetLength(FOut, N + 1);
  FOut[N] := B;
end;

procedure TMdParser.Flush;
begin
  if not FHas then Exit;
  FHas := False;
  FPend.Text := TrimRight(FPara);
  FPara := '';
  FHardBreak := False;
  if (FPend.Kind = mbParagraph) and (FPend.Text = '') then Exit;
  Emit(FPend);
end;

procedure TMdParser.FitStack(Ind: Integer);
begin
  (* lenient nesting: two columns past the parent's marker is a child, as
     models indent *)
  while (FSP > 0) and (Ind < FStack[FSP - 1].MarkerCol + 2) do Dec(FSP);
end;

procedure TMdParser.ForgetListsFrom(D: Integer);
var
  I: Integer;
begin
  for I := D to High(FNextValid) do FNextValid[I] := False;
end;

(* one more line of the paragraph or item being collected; "  " or "\" at
   a line's end is a hard break, else a space *)
procedure TMdParser.AddLine(const T: string);
var
  L: string;
begin
  L := T;
  if FPara <> '' then
  begin
    if FHardBreak then FPara := FPara + #10 else FPara := FPara + ' ';
  end;
  FHardBreak := False;
  if (Length(L) >= 2) and (Copy(L, Length(L) - 1, 2) = '  ') then
    FHardBreak := True
  else if (L <> '') and (L[Length(L)] = '\') then
  begin
    FHardBreak := True;
    SetLength(L, Length(L) - 1);
  end;
  FPara := FPara + TrimRight(L);
end;

function TMdParser.StartsBlock(const T: string): Boolean;
var
  Lv, N: Integer;
  B: string;
  Ord_: Boolean;
  Ch: Char;
  Lang: string;
begin
  Result := (T <> '') and ((T[1] = '>') or IsRule(T) or HeadingAt(T, Lv, B) or
    FenceAt(T, Ch, Lv, Lang));
  if not Result and (ItemAt(T, Ord_, N) > 0) then
    (* an item interrupts a paragraph when it has text; a numbered one only
       when it is 1 (CommonMark), unless it is already in a list *)
    Result := (Trim(Copy(T, ItemAt(T, Ord_, N) + 1, MaxInt)) <> '') and
      (not Ord_ or (N = 1) or (FHas and (FPend.Kind = mbItem)));
end;

procedure TMdParser.Run(const Text: string);
var
  I, J, Ind, MW, Num, Lv, FLen, Cols, D, K, QStart: Integer;
  Raw, T, Body, Lang, L2, Sub: string;
  Blank, Ord_: Boolean;
  Ch: Char;
  B: TMdBlock;
  Cells: TStringList;
  Aligns: TMdAligns;
  Inner: TMdParser;
  Code: string;
begin
  FLines.Text := StringReplace(StringReplace(Text, #13#10, #10, [rfReplaceAll]), #13, #10,
    [rfReplaceAll]);
  FSP := 0;
  FHas := False;
  FPara := '';
  Blank := False;
  I := 0;
  while I < FLines.Count do
  begin
    Raw := ExpandTabs(FLines[I]);
    Ind := LeadSpaces(Raw);
    T := Copy(Raw, Ind + 1, MaxInt);
    if Trim(T) = '' then
    begin
      Flush;
      Blank := True;
      Inc(I);
      Continue;
    end;

    (* fenced code *)
    if FenceAt(T, Ch, FLen, Lang) then
    begin
      Flush;
      FitStack(Ind);
      ForgetListsFrom(FSP);
      Code := '';
      J := I + 1;
      while J < FLines.Count do
      begin
        L2 := ExpandTabs(FLines[J]);
        Sub := TrimLeft(L2);
        if (RunLen(Sub, 1, Ch) >= FLen) and (Trim(Copy(Sub, RunLen(Sub, 1, Ch) + 1, MaxInt)) = '') then
          Break;
        (* the fence's own indent comes off each line *)
        K := LeadSpaces(L2);
        if K > Ind then K := Ind;
        if J > I + 1 then Code := Code + #10;
        Code := Code + Copy(L2, K + 1, MaxInt);
        Inc(J);
      end;
      B := NewBlock(mbCode);
      B.Text := Code;
      B.Lang := Lang;
      B.Indent := FSP;
      B.Gap := Blank;
      Emit(B);
      I := J + 1;   (* past the closing fence; an unterminated one ends the text *)
      Blank := False;
      Continue;
    end;

    (* setext heading: a paragraph's underline *)
    Lv := SetextLevel(T);
    if (Lv > 0) and FHas and (FPend.Kind = mbParagraph) and not Blank and (Ind < 4) then
    begin
      FPend.Kind := mbHeading;
      FPend.Level := Lv;
      Flush;
      Inc(I);
      Continue;
    end;

    (* lazy continuation: a plain line right after a paragraph or item line *)
    if FHas and not Blank and not StartsBlock(T) and
      not ((Pos('|', T) > 0) and (I + 1 < FLines.Count) and
        (SeparatorCols(FLines[I + 1], Aligns) > 0) and (FPend.Kind <> mbItem)) then
    begin
      AddLine(T);
      Inc(I);
      Continue;
    end;

    (* ATX heading *)
    if HeadingAt(T, Lv, Body) then
    begin
      Flush;
      FitStack(Ind);
      ForgetListsFrom(FSP);
      B := NewBlock(mbHeading);
      B.Level := Lv;
      B.Text := Body;
      B.Indent := FSP;
      B.Gap := Blank;
      Emit(B);
      Blank := False;
      Inc(I);
      Continue;
    end;

    (* thematic break (before items: "* * *") *)
    if IsRule(T) then
    begin
      Flush;
      FitStack(Ind);
      ForgetListsFrom(FSP);
      B := NewBlock(mbRule);
      B.Indent := FSP;
      Emit(B);
      Blank := False;
      Inc(I);
      Continue;
    end;

    (* block quote: its lines (and lazy ones) parsed on their own *)
    if T[1] = '>' then
    begin
      Flush;
      FitStack(Ind);
      ForgetListsFrom(FSP);
      Sub := '';
      J := I;
      while J < FLines.Count do
      begin
        L2 := TrimLeft(ExpandTabs(FLines[J]));
        if (L2 <> '') and (L2[1] = '>') then
        begin
          Delete(L2, 1, 1);
          if (L2 <> '') and (L2[1] = ' ') then Delete(L2, 1, 1);
        end
        else if (L2 = '') or (J = I) or StartsBlock(L2) then
          Break;
        if J > I then Sub := Sub + #10;
        Sub := Sub + L2;
        Inc(J);
      end;
      Inner := TMdParser.Create;
      try
        Inner.Run(Sub);
        QStart := Length(FOut);
        SetLength(FOut, QStart + Length(Inner.FOut));
        for K := 0 to High(Inner.FOut) do
        begin
          FOut[QStart + K] := Inner.FOut[K];
          Inc(FOut[QStart + K].Quote);
          Inc(FOut[QStart + K].Indent, FSP);
        end;
        if (QStart < Length(FOut)) then FOut[QStart].Gap := Blank;
      finally
        Inner.Free;
      end;
      I := J;
      Blank := False;
      Continue;
    end;

    (* list item *)
    MW := ItemAt(T, Ord_, Num);
    if MW > 0 then
    begin
      Flush;
      FitStack(Ind);
      D := FSP;
      if D >= Length(FStack) then SetLength(FStack, D + 1);
      FStack[D].MarkerCol := Ind;
      FStack[D].Ordered := Ord_;
      FSP := D + 1;
      if D >= Length(FNext) then
      begin
        SetLength(FNext, D + 1);
        SetLength(FNextValid, D + 1);
        SetLength(FNextOrdered, D + 1);
        FNextValid[D] := False;
      end;
      if Ord_ then
      begin
        if FNextValid[D] and FNextOrdered[D] then Num := FNext[D];
        FNext[D] := Num + 1;
      end;
      FNextValid[D] := True;
      FNextOrdered[D] := Ord_;
      ForgetListsFrom(D + 1);
      FPend := NewBlock(mbItem);
      FPend.Indent := D;
      FPend.Ordered := Ord_;
      FPend.Number := Num;
      FPend.Gap := Blank;
      Body := Copy(T, MW + 1, MaxInt);
      if (Length(Body) >= 3) and (Body[1] = '[') and (Body[3] = ']') and
        CharInSet(Body[2], [' ', 'x', 'X']) and ((Length(Body) = 3) or (Body[4] = ' ')) then
      begin
        if Body[2] = ' ' then FPend.Task := 1 else FPend.Task := 2;
        Body := TrimLeft(Copy(Body, 4, MaxInt));
      end;
      FHas := True;
      FPara := '';
      FHardBreak := False;
      AddLine(Body);
      Blank := False;
      Inc(I);
      Continue;
    end;

    (* table: a row with pipes over a separator row *)
    if (Pos('|', T) > 0) and (I + 1 < FLines.Count) then
    begin
      Cols := SeparatorCols(FLines[I + 1], Aligns);
      Cells := SplitCells(T);
      try
        if (Cols > 0) and (Cols = Cells.Count) then
        begin
          Flush;
          FitStack(Ind);
          ForgetListsFrom(FSP);
          B := NewBlock(mbTable);
          B.Indent := FSP;
          B.Gap := Blank;
          B.Aligns := Aligns;
          SetLength(B.Rows, 1);
          SetLength(B.Rows[0], Cols);
          for K := 0 to Cols - 1 do B.Rows[0][K] := MdInline(Cells[K]);
          J := I + 2;
          while J < FLines.Count do
          begin
            L2 := Trim(ExpandTabs(FLines[J]));
            if (L2 = '') or (Pos('|', L2) = 0) or StartsBlock(L2) then Break;
            Cells.Free;
            Cells := SplitCells(L2);
            SetLength(B.Rows, Length(B.Rows) + 1);
            SetLength(B.Rows[High(B.Rows)], Cols);
            for K := 0 to Cols - 1 do
              if K < Cells.Count then B.Rows[High(B.Rows)][K] := MdInline(Cells[K])
              else B.Rows[High(B.Rows)][K] := nil;
            Inc(J);
          end;
          Emit(B);
          I := J;
          Blank := False;
          Continue;
        end;
      finally
        Cells.Free;
      end;
    end;

    (* a paragraph *)
    Flush;
    FitStack(Ind);
    ForgetListsFrom(FSP);
    FPend := NewBlock(mbParagraph);
    FPend.Indent := FSP;
    FPend.Gap := Blank;
    FHas := True;
    FPara := '';
    FHardBreak := False;
    AddLine(T);
    Blank := False;
    Inc(I);
  end;
  Flush;
end;

function MdParse(const S: string): TMdBlocks;
var
  P: TMdParser;
begin
  P := TMdParser.Create;
  try
    P.Run(S);
    Result := P.FOut;
  finally
    P.Free;
  end;
end;

(* ====================================================================== *)
(* text and dumps                                                         *)
(* ====================================================================== *)

function ItemMarker(const B: TMdBlock): string;
begin
  if B.Ordered then Result := IntToStr(B.Number) + '.'
  else Result := MdBulletGlyph(B.Indent);
  if B.Task > 0 then Result := Result + ' ' + MdTaskGlyph(B.Task = 2);
end;

function MdPlainText(const B: TMdBlocks): string;
var
  I, R, C: Integer;
  Pad, Line: string;
begin
  Result := '';
  for I := 0 to High(B) do
  begin
    if I > 0 then
    begin
      Result := Result + sLineBreak;
      (* a blank line between blocks, not between the items of a tight list *)
      if (B[I].Kind <> mbItem) or B[I].Gap or (B[I - 1].Kind <> mbItem) then
        Result := Result + sLineBreak;
    end;
    Pad := StringOfChar(' ', 2 * B[I].Indent);
    case B[I].Kind of
      mbParagraph, mbHeading:
        Result := Result + Pad + MdSpansText(B[I].Spans);
      mbItem:
        Result := Result + Pad + ItemMarker(B[I]) + ' ' + MdSpansText(B[I].Spans);
      mbCode:
        Result := Result + B[I].Text;
      mbRule:
        Result := Result + '---';
      mbTable:
        for R := 0 to High(B[I].Rows) do
        begin
          Line := '';
          for C := 0 to High(B[I].Rows[R]) do
          begin
            if C > 0 then Line := Line + #9;
            Line := Line + MdSpansText(B[I].Rows[R][C]);
          end;
          if R > 0 then Result := Result + sLineBreak;
          Result := Result + Pad + Line;
        end;
    end;
  end;
end;

function MdSpansDump(const Spans: TMdSpans): string;
var
  I: Integer;
  T: string;
begin
  Result := '';
  for I := 0 to High(Spans) do
  begin
    T := Spans[I].Text;
    case Spans[I].Kind of
      mkCode: T := '<code>' + T + '</code>';
      mkLink: T := '<a ' + Spans[I].Url + '>' + T + '</a>';
      mkImage: T := '<img ' + Spans[I].Url + '>' + T + '</img>';
    end;
    if Spans[I].Strike then T := '<s>' + T + '</s>';
    if Spans[I].Italic then T := '<i>' + T + '</i>';
    if Spans[I].Bold then T := '<b>' + T + '</b>';
    Result := Result + T;
  end;
end;

function MdDump(const B: TMdBlocks): string;
const
  AlignCh: array[TMdAlign] of string = ('', 'L', 'C', 'R');
var
  I, R, C: Integer;
  L: string;
begin
  Result := '';
  for I := 0 to High(B) do
  begin
    L := StringOfChar('>', B[I].Quote);
    if B[I].Gap then L := L + '+';
    case B[I].Kind of
      mbParagraph: L := L + 'P' + IntToStr(B[I].Indent) + ' ' + MdSpansDump(B[I].Spans);
      mbHeading: L := L + 'H' + IntToStr(B[I].Level) + ' ' + MdSpansDump(B[I].Spans);
      mbItem:
        begin
          L := L + 'I' + IntToStr(B[I].Indent) + ' ';
          if B[I].Ordered then L := L + IntToStr(B[I].Number) + '. ' else L := L + '- ';
          if B[I].Task = 1 then L := L + '[ ] ' else if B[I].Task = 2 then L := L + '[x] ';
          L := L + MdSpansDump(B[I].Spans);
        end;
      mbCode: L := L + 'C' + IntToStr(B[I].Indent) + ' ' + B[I].Lang + '|' + B[I].Text;
      mbRule: L := L + 'R';
      mbTable:
        begin
          L := L + 'T';
          for C := 0 to High(B[I].Aligns) do L := L + AlignCh[B[I].Aligns[C]];
          L := L + ' ';
          for R := 0 to High(B[I].Rows) do
          begin
            if R > 0 then L := L + ';';
            for C := 0 to High(B[I].Rows[R]) do
            begin
              if C > 0 then L := L + '|';
              L := L + MdSpansDump(B[I].Rows[R][C]);
            end;
          end;
        end;
    end;
    if Result <> '' then Result := Result + #10;
    Result := Result + L;
  end;
end;

end.
