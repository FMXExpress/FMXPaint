program TestText14;

(*
  FMXPaint - engine tests for the rtl14 work:

  1. grapheme clusters (ImgTxGrapheme, UAX #29 of Unicode 15.1): cases of
     each rule, and the whole of GraphemeBreakTest.txt when
     UCD_GRAPHEME_TEST names it; what Backspace and Delete remove.
  2. GSUB (ImgOtGsub) on a small font table written here: single (both
     formats), alternate, contextual (format 3), reverse chaining, the
     lookup flag's mark skipping, ligatures over marks and the component
     each mark follows.
  3. TrueType outlines drawn by glyph index (ImgGlyphOutline) against
     FreeType (Pillow), and text without marks (the rasterizer's own
     difference from FreeType's, for scale).
  4. marks in right-to-left and complex scripts, GSUB 'ccmp' / 'rlig',
     marks outside the BMP and text without kerning, against HarfBuzz
     (uharfbuzz's glyphs and positions, Pillow's raqm drawing;
     TestText14_hbref.py) in DejaVu Sans, Liberation Sans and FreeSerif
     where installed: the same glyphs at the same positions, and the
     rendering's alpha IoU, against the drawing of before (the cluster
     drawn by the rasterizer).
  5. the caret by grapheme clusters: over a base and its marks, inside the
     lam-alef ligature, in right-to-left text; hit testing.

  Working files go to FMX_TEST_OUT (default /tmp/fxt_text14/).
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgTextLayer, ImgOtKern, ImgOtGsub, ImgGlyphOutline, ImgTxGrapheme,
  ImgUniCompose;

var
  Passed, Failed: Integer;
  OutDir, TestsDir: string;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then
  begin
    Inc(Passed);
    WriteLn('PASS ', Msg);
  end
  else
  begin
    Inc(Failed);
    WriteLn('FAIL ', Msg);
  end;
end;

function U(C: Cardinal): UnicodeString;
begin
  if C >= $10000 then
    Result := WideChar($D800 + ((C - $10000) shr 10)) + WideChar($DC00 + ((C - $10000) and $3FF))
  else Result := WideChar(C);
end;

function StrOf(const Hex: string): UnicodeString;
var
  L: TStringList;
  I: Integer;
begin
  L := TStringList.Create;
  try
    L.Delimiter := '.';
    L.StrictDelimiter := True;
    L.DelimitedText := Hex;
    Result := '';
    for I := 0 to L.Count - 1 do Result := Result + U(StrToInt('$' + L[I]));
  finally
    L.Free;
  end;
end;

function ReadBytes(const F: string): TBytes;
var
  S: TFileStream;
begin
  S := TFileStream.Create(F, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Result, S.Size);
    if S.Size > 0 then S.ReadBuffer(Result[0], S.Size);
  finally
    S.Free;
  end;
end;

function HexBytes(const S: string): TBytes;
var
  I: Integer;
begin
  SetLength(Result, Length(S) div 2);
  for I := 0 to High(Result) do Result[I] := StrToInt('$' + Copy(S, I * 2 + 1, 2));
end;

(* ====================================================================== *)
(* 1. grapheme clusters                                                    *)
(* ====================================================================== *)

function BoundsStr(const S: UnicodeString): string;
var
  B: TTxBoolArray;
  I: Integer;
begin
  TxGraphemeBounds(S, B);
  Result := '';
  for I := 0 to Length(S) do
    if B[I] then Result := Result + IntToStr(I) + ' ';
  Result := Trim(Result);
end;

procedure TestGraphemes;
var
  L, Parts: TStringList;
  I, K, Pass, Fail: Integer;
  Line, Tok, Fn: string;
  S: UnicodeString;
  Exp: array of Boolean;
  B: TTxBoolArray;
  Ok: Boolean;
begin
  (* GB9: a base and its marks; GB3 CR LF; GB6-8 Hangul jamo; GB9c a
     Devanagari conjunct; GB11 an emoji ZWJ sequence; GB12 flags *)
  Check(BoundsStr(StrOf('65.301.78')) = '0 2 3', 'graphemes: e + acute, x');
  Check(BoundsStr(StrOf('5D1.5BC.5B8.5D2')) = '0 3 4', 'graphemes: bet + dagesh + qamats, gimel');
  Check(BoundsStr(StrOf('D.A.41')) = '0 2 3', 'graphemes: CR LF');
  Check(BoundsStr(StrOf('1100.1161.11A8.41')) = '0 3 4', 'graphemes: Hangul L V T');
  Check(BoundsStr(StrOf('915.94D.937.93F')) = '0 4', 'graphemes: Devanagari k + virama + ss + i (GB9c)');
  Check(BoundsStr(StrOf('1F468.200D.1F469.200D.1F467')) = '0 8', 'graphemes: an emoji ZWJ family');
  Check(BoundsStr(StrOf('1F1EB.1F1F7.1F1E9.1F1EA.1F1EE')) = '0 4 8 10', 'graphemes: flags pair up');
  Check(BoundsStr(StrOf('1D158.1D167.41')) = '0 4 5', 'graphemes: a mark outside the BMP');
  (* the whole test file *)
  Fn := GetEnvironmentVariable('UCD_GRAPHEME_TEST');
  if (Fn <> '') and FileExists(Fn) then
  begin
    L := TStringList.Create;
    Parts := TStringList.Create;
    try
      Parts.Delimiter := ' ';
      Parts.StrictDelimiter := True;
      L.LoadFromFile(Fn);
      Pass := 0;
      Fail := 0;
      for I := 0 to L.Count - 1 do
      begin
        Line := L[I];
        K := Pos('#', Line);
        if K > 0 then Line := Copy(Line, 1, K - 1);
        Line := Trim(Line);
        if Line = '' then Continue;
        Parts.DelimitedText := Line;
        S := '';
        SetLength(Exp, 0);
        for K := 0 to Parts.Count - 1 do
        begin
          Tok := Parts[K];
          if Tok = '' then Continue;
          if Tok = #$C3#$B7 then
          begin
            SetLength(Exp, Length(S) + 1);
            Exp[Length(S)] := True;
          end
          else if Tok = #$C3#$97 then
          begin
            SetLength(Exp, Length(S) + 1);
            Exp[Length(S)] := False;
          end
          else S := S + U(StrToInt('$' + Tok));
        end;
        SetLength(Exp, Length(S) + 1);
        TxGraphemeBounds(S, B);
        Ok := True;
        for K := 0 to Length(S) do
          if (K = Length(S)) or not ((Ord(S[K + 1]) >= $DC00) and (Ord(S[K + 1]) <= $DFFF)) then
            if B[K] <> Exp[K] then Ok := False;
        if Ok then Inc(Pass) else Inc(Fail);
      end;
      Check((Fail = 0) and (Pass > 1000), Format('graphemes: GraphemeBreakTest.txt %d passed, %d failed', [Pass, Fail]));
    finally
      L.Free;
      Parts.Free;
    end;
  end
  else WriteLn('SKIP: GraphemeBreakTest.txt (set UCD_GRAPHEME_TEST)');
  (* Backspace: the last mark alone, a surrogate pair whole, an emoji
     sequence and a flag whole; Delete: the whole cluster *)
  S := StrOf('65.301.302');
  Check(TxBackspaceStart(S, 3) = 2, 'backspace: deletes the last mark');
  S := StrOf('5D1.5BC.5B8');
  Check((TxBackspaceStart(S, 3) = 2) and (TxDeleteEnd(S, 0) = 3), 'backspace: the qamats alone; delete: the cluster');
  S := StrOf('41.1D158.1D167');
  Check((TxBackspaceStart(S, 5) = 3) and (TxBackspaceStart(S, 3) = 1), 'backspace: marks and bases outside the BMP');
  S := StrOf('41.1F468.200D.1F469');
  Check(TxBackspaceStart(S, 6) = 1, 'backspace: an emoji ZWJ sequence whole');
  S := StrOf('1F1EB.1F1F7');
  Check(TxBackspaceStart(S, 4) = 0, 'backspace: a flag whole');
  S := StrOf('2764.FE0F');
  Check(TxBackspaceStart(S, 2) = 0, 'backspace: a variation sequence whole');
  Check((TxNextGrapheme(StrOf('65.301.78'), 0) = 2) and (TxPrevGrapheme(StrOf('65.301.78'), 2) = 0),
    'graphemes: next / previous');
end;

(* ====================================================================== *)
(* 2. GSUB on a table written here                                         *)
(* ====================================================================== *)

type
  TByteBuf = class
    B: TBytes;
    procedure W16(V: Integer);
    procedure W32(V: Cardinal);
    procedure Tag(const T: string);
    function Pos: Integer;
    procedure Put16(At, V: Integer);
  end;

procedure TByteBuf.W16(V: Integer);
begin
  SetLength(B, Length(B) + 2);
  B[High(B) - 1] := (V shr 8) and $FF;
  B[High(B)] := V and $FF;
end;

procedure TByteBuf.W32(V: Cardinal);
begin
  W16(V shr 16);
  W16(V and $FFFF);
end;

procedure TByteBuf.Tag(const T: string);
var
  I: Integer;
begin
  for I := 1 to 4 do
  begin
    SetLength(B, Length(B) + 1);
    B[High(B)] := Ord(T[I]);
  end;
end;

function TByteBuf.Pos: Integer;
begin
  Result := Length(B);
end;

procedure TByteBuf.Put16(At, V: Integer);
begin
  B[At] := (V shr 8) and $FF;
  B[At + 1] := V and $FF;
end;

(* a coverage table (format 1) of the glyphs *)
procedure Cov(Bf: TByteBuf; const G: array of Integer);
var
  I: Integer;
begin
  Bf.W16(1);
  Bf.W16(Length(G));
  for I := 0 to High(G) do Bf.W16(G[I]);
end;

(* the test GSUB: script DFLT, feature 'ccmp' with lookups 0..5:
     0 single fmt 1: glyph 10 -> 11 (delta 1)
     1 single fmt 2: 20 -> 21, 22 -> 23
     2 ligature, ignoring marks: 30 31 -> 32
     3 alternate: 40 -> its first alternate 41
     4 contextual fmt 3: 50 then 51: lookup 0 at the second... (51 -> 51:
       lookup 6 at position 1 turns 51 into 52)
     5 reverse chaining: 60 before 61 -> 62
     6 single fmt 1 (not in the feature): delta +1 *)
function BuildGsub: TBytes;
var
  Bf: TByteBuf;
  LL, LOfs: array of Integer;
  K, P0, ScrP, FeaP, LkP, S: Integer;

  procedure BeginLookup(Typ, Flag: Integer);
  begin
    LOfs[K] := Bf.Pos;
    Bf.W16(Typ);
    Bf.W16(Flag);
    Bf.W16(1);
    Bf.W16(8); (* the subtable right after this header (6 + 2) *)
  end;

begin
  Bf := TByteBuf.Create;
  try
    SetLength(LL, 7);
    SetLength(LOfs, 7);
    Bf.W32($00010000);
    Bf.W16(10); (* script list *)
    Bf.W16(0);  (* feature list, later *)
    Bf.W16(0);  (* lookup list, later *)
    (* script list at 10: one script DFLT, default langsys, feature 0 *)
    ScrP := Bf.Pos;
    Bf.W16(1);
    Bf.Tag('DFLT');
    Bf.W16(8);       (* script table at ScrP + 8 *)
    Bf.W16(4);       (* default langsys at script + 4 *)
    Bf.W16(0);       (* no other langsys *)
    Bf.W16(0);       (* lookup order *)
    Bf.W16($FFFF);   (* no required feature *)
    Bf.W16(1);
    Bf.W16(0);
    (* feature list *)
    FeaP := Bf.Pos;
    Bf.Put16(6, FeaP);
    Bf.W16(1);
    Bf.Tag('ccmp');
    Bf.W16(8);
    Bf.W16(0);  (* params *)
    Bf.W16(6);
    for K := 0 to 5 do Bf.W16(K);
    (* lookup list *)
    LkP := Bf.Pos;
    Bf.Put16(8, LkP);
    Bf.W16(7);
    P0 := Bf.Pos;
    for K := 0 to 6 do Bf.W16(0);
    (* 0: single fmt 1, coverage {10}, delta 1 *)
    K := 0;
    BeginLookup(1, 0);
    S := Bf.Pos;
    Bf.W16(1); Bf.W16(6); Bf.W16(1);
    Cov(Bf, [10]);
    (* 1: single fmt 2 *)
    K := 1;
    BeginLookup(1, 0);
    Bf.W16(2); Bf.W16(10); Bf.W16(2); Bf.W16(21); Bf.W16(23);
    Cov(Bf, [20, 22]);
    (* 2: ligature 30 31 -> 32, ignore marks (flag 8) *)
    K := 2;
    BeginLookup(4, 8);
    S := Bf.Pos;
    Bf.W16(1); Bf.W16(8); Bf.W16(1); Bf.W16(14);
    Cov(Bf, [30]);               (* at S + 8: 6 bytes *)
    (* ligature set at S + 14 *)
    Bf.W16(1); Bf.W16(4);
    Bf.W16(32); Bf.W16(2); Bf.W16(31);
    (* 3: alternate 40 -> {41, 42} *)
    K := 3;
    BeginLookup(3, 0);
    Bf.W16(1); Bf.W16(8); Bf.W16(1); Bf.W16(14);
    Cov(Bf, [40]);
    Bf.W16(2); Bf.W16(41); Bf.W16(42);
    (* 4: contextual fmt 3: input {50} {51}; lookup 6 at position 1 *)
    K := 4;
    BeginLookup(5, 0);
    S := Bf.Pos;
    Bf.W16(3); Bf.W16(2); Bf.W16(1); Bf.W16(14); Bf.W16(20); Bf.W16(1); Bf.W16(6);
    Cov(Bf, [50]);
    Cov(Bf, [51]);
    (* 5: reverse chaining: coverage {61}, backtrack {60}, no lookahead, 61 -> 62 *)
    K := 5;
    BeginLookup(8, 0);
    S := Bf.Pos;
    Bf.W16(1); Bf.W16(16); Bf.W16(1); Bf.W16(22); Bf.W16(0); Bf.W16(1); Bf.W16(62); Bf.W16(0);
    Cov(Bf, [61]);  (* S + 16 *)
    Cov(Bf, [60]);  (* S + 22 *)
    (* 6: single fmt 1 delta 1 for {51} *)
    K := 6;
    BeginLookup(1, 0);
    Bf.W16(1); Bf.W16(6); Bf.W16(1);
    Cov(Bf, [51]);
    for K := 0 to 6 do Bf.Put16(P0 + 2 * K, LOfs[K] - LkP);
    Result := Copy(Bf.B, 0, Length(Bf.B));
    if S = 0 then ;
  finally
    Bf.Free;
  end;
end;

function GsubRun(G: TOtGsub; const Gl, Mk: array of Integer; out LC: TOtIntArray): string;
var
  A, Cl, M: TOtIntArray;
  I: Integer;
begin
  SetLength(A, Length(Gl));
  SetLength(Cl, Length(Gl));
  SetLength(M, Length(Gl));
  for I := 0 to High(Gl) do
  begin
    A[I] := Gl[I];
    Cl[I] := I;
    if I <= High(Mk) then M[I] := Mk[I] else M[I] := 0;
  end;
  G.Apply('DFLT', '', 'ccmp', A, Cl, M, LC);
  Result := '';
  for I := 0 to High(A) do Result := Result + IntToStr(A[I]) + ' ';
  Result := Trim(Result);
end;

procedure TestGsubTable;
var
  G: TOtGsub;
  LC: TOtIntArray;
  R: string;
begin
  G := TOtGsub.Create;
  try
    Check(G.Load(BuildGsub, nil), 'gsub: the written table loads');
    Check(GsubRun(G, [10, 20, 22, 5], [], LC) = '11 21 23 5', 'gsub: single substitution, both formats');
    R := GsubRun(G, [30, 99, 31, 7], [0, 1, 0, 0], LC);
    Check((R = '32 99 7') and (LC[1] = 1), 'gsub: a ligature over a mark; the mark follows component 1 (' + R + ')');
    Check(GsubRun(G, [30, 31], [], LC) = '32', 'gsub: a ligature');
    Check(GsubRun(G, [30, 99, 31], [0, 0, 0], LC) = '30 99 31', 'gsub: not over a base');
    Check(GsubRun(G, [40], [], LC) = '41', 'gsub: the first alternate');
    Check((GsubRun(G, [50, 51], [], LC) = '50 52') and (GsubRun(G, [51], [], LC) = '51'),
      'gsub: contextual (format 3) with a nested lookup');
    Check((GsubRun(G, [60, 61], [], LC) = '60 62') and (GsubRun(G, [61, 61], [], LC) = '61 61'),
      'gsub: reverse chaining');
  finally
    G.Free;
  end;
end;

(* ====================================================================== *)
(* the outline rasterizer used for the comparisons                         *)
(* ====================================================================== *)

type
  TOutlineRast = class(TTxRasterizer)
  public
    Path: string;
    Ot: TOtKern;
    Outl: TGlyfOutlines;
    Asc, Desc: Integer;
    function HasFont(const Family: string): Boolean; override;
    procedure Metrics(const F: TTxFont; out Ascent, Descent: Single); override;
    function Advance(const F: TTxFont; const Ch: UnicodeString): Single; override;
    procedure DrawGlyphs(const F: TTxFont; const G: TTxDrawGlyphs; Cov: TRaster); override;
    function FontFile(const F: TTxFont; out APath: string; out Index: Integer): Boolean; override;
    function Load(const APath: string): Boolean;
    destructor Destroy; override;
  end;

function TOutlineRast.Load(const APath: string): Boolean;
var
  Fnt, Gl, Lo, Hd, Mx, Hh: TBytes;
begin
  Path := APath;
  Fnt := ReadBytes(APath);
  Ot := TOtKern.Create;
  Ot.LoadFont(Fnt);
  SfntTable(Fnt, 'glyf', 0, Gl);
  SfntTable(Fnt, 'loca', 0, Lo);
  SfntTable(Fnt, 'head', 0, Hd);
  SfntTable(Fnt, 'maxp', 0, Mx);
  SfntTable(Fnt, 'hhea', 0, Hh);
  Asc := OtS16(Hh, 4);
  Desc := -OtS16(Hh, 6);
  Outl := TGlyfOutlines.Create;
  Result := Outl.Load(Gl, Lo, Hd, Mx);
end;

destructor TOutlineRast.Destroy;
begin
  Ot.Free;
  Outl.Free;
  inherited;
end;

function TOutlineRast.HasFont(const Family: string): Boolean;
begin
  Result := True;
end;

procedure TOutlineRast.Metrics(const F: TTxFont; out Ascent, Descent: Single);
begin
  Ascent := Asc * F.Size / Ot.UnitsPerEm;
  Descent := Desc * F.Size / Ot.UnitsPerEm;
end;

function TOutlineRast.Advance(const F: TTxFont; const Ch: UnicodeString): Single;
var
  I, N: Integer;
  C: Cardinal;
begin
  Result := 0;
  I := 1;
  while I <= Length(Ch) do
  begin
    C := TxCodeAt(Ch, I, N);
    Result := Result + Ot.GlyphAdvance(Ot.GlyphOf(C)) * F.Size / Ot.UnitsPerEm;
    Inc(I, N);
  end;
end;

(* each character's glyph at the pen, advancing by the font's advances (a
   cluster as a basic, unshaped layout draws it) *)
procedure TOutlineRast.DrawGlyphs(const F: TTxFont; const G: TTxDrawGlyphs; Cov: TRaster);
var
  P: TGlyphPath;
  I, J, N, Gl: Integer;
  X: Double;
  C: Cardinal;
begin
  P := TGlyphPath.Create;
  try
    for I := 0 to High(G) do
    begin
      X := G[I].X;
      J := 1;
      while J <= Length(G[I].Ch) do
      begin
        C := TxCodeAt(G[I].Ch, J, N);
        Inc(J, N);
        if (C = 13) or (C = 32) or (C = 9) then
        begin
          X := X + Ot.GlyphAdvance(Ot.GlyphOf(C)) * F.Size / Ot.UnitsPerEm;
          Continue;
        end;
        Gl := Ot.GlyphOf(C);
        Outl.AddGlyph(Gl, X, G[I].Y, F.Size / Ot.UnitsPerEm, P);
        X := X + Ot.GlyphAdvance(Gl) * F.Size / Ot.UnitsPerEm;
      end;
    end;
    P.Fill(Cov);
  finally
    P.Free;
  end;
end;

function TOutlineRast.FontFile(const F: TTxFont; out APath: string; out Index: Integer): Boolean;
begin
  APath := Path;
  Index := 0;
  Result := True;
end;

function Python: string;
begin
  if FileExists('/usr/bin/python3') then Result := '/usr/bin/python3'
  else if FileExists('/usr/local/bin/python3') then Result := '/usr/local/bin/python3'
  else Result := '';
end;

const
  Size = 24;

function LoadRef(const Fn: string; out W, H: Integer): TBytes;
var
  L: TStringList;
  K: Integer;
begin
  L := TStringList.Create;
  try
    L.LoadFromFile(Fn);
    K := Pos(' ', L[0]);
    W := StrToInt(Copy(L[0], 1, K - 1));
    H := StrToInt(Copy(L[0], K + 1, 9));
    Result := HexBytes(L[1]);
  finally
    L.Free;
  end;
end;

function NewModel(const S: UnicodeString; NoKern: Boolean): TTxModel;
var
  St: TTxStyle;
begin
  St := DefaultTxStyle;
  St.Family := 'Test';
  St.Size := Size;
  if NoKern then St.KernMode := tkNone;
  Result := NewPointTextModel(S, St, 16, 48);
end;

procedure Compare(R: TTxRasterizer; const S: UnicodeString; NoKern: Boolean; const RefFile: string; out IoU: Double);
var
  M: TTxModel;
  Ras: TRaster;
  Ref: TBytes;
  W, H, AL, AT, X, Y: Integer;
  A, B, Inter, Uni: Double;
begin
  Ref := LoadRef(RefFile, W, H);
  M := NewModel(S, NoKern);
  try
    Ras := RenderTextModel(M, R, AL, AT);
    try
      Inter := 0;
      Uni := 0;
      for Y := 0 to H - 1 do
        for X := 0 to W - 1 do
        begin
          A := 0;
          if (X - AL >= 0) and (Y - AT >= 0) and (X - AL < Ras.Width) and (Y - AT < Ras.Height) then
            A := Ras.PixelPtr(X - AL, Y - AT)^.A;
          B := Ref[Y * W + X];
          Inter := Inter + Min(A, B);
          Uni := Uni + Max(A, B);
        end;
      IoU := Inter / Max(Uni, 1e-9);
    finally
      Ras.Free;
    end;
  finally
    M.Free;
  end;
end;

function FirstCodeOf(const S: UnicodeString): Cardinal;
var
  N: Integer;
begin
  Result := TxCodeAt(S, 1, N);
end;

(* two glyphs drawn alike: the same, or the same advance and outline
   (a presentation form's glyph and the nominal letter's, as HarfBuzz
   picks it) *)
function GlyphsAlike(R: TOutlineRast; A, B: Integer): Boolean;
var
  PA, PB: TGlyphPath;
  L1, T1, R1, B1, L2, T2, R2, B2: Double;
begin
  Result := A = B;
  if Result or (R.Ot.GlyphAdvance(A) <> R.Ot.GlyphAdvance(B)) then Exit;
  PA := TGlyphPath.Create;
  PB := TGlyphPath.Create;
  try
    R.Outl.AddGlyph(A, 0, 0, 1, PA);
    R.Outl.AddGlyph(B, 0, 0, 1, PB);
    Result := PA.Bounds(L1, T1, R1, B1) and PB.Bounds(L2, T2, R2, B2) and (Abs(L1 - L2) < 0.5) and
      (Abs(T1 - T2) < 0.5) and (Abs(R1 - R2) < 0.5) and (Abs(B1 - B2) < 0.5);
  finally
    PA.Free;
    PB.Free;
  end;
end;

(* our glyphs against HarfBuzz's: every HarfBuzz glyph (id, pen + offset)
   has one of ours with the same id within Tol font units *)
function ComparePositions(R: TOutlineRast; const S: UnicodeString; NoKern: Boolean; const PosFile: string;
  out NMatch, NHb, NOurs: Integer; out MaxErr: Double): Boolean;
var
  L, Parts: TStringList;
  M: TTxModel;
  Fl: TTxFlow;
  I, J, Best, Upem, Gid: Integer;
  Pen, HX, HY, D, BD, Sc: Double;
  Used: array of Boolean;
begin
  Result := False;
  NMatch := 0;
  NHb := 0;
  NOurs := 0;
  MaxErr := 0;
  if not FileExists(PosFile) then Exit;
  L := TStringList.Create;
  Parts := TStringList.Create;
  M := NewModel(S, NoKern);
  Fl := nil;
  try
    Parts.Delimiter := ' ';
    L.LoadFromFile(PosFile);
    Upem := StrToInt(Trim(L[0]));
    Fl := LayoutText(M, R, 1);
    Sc := Upem / Size;
    NOurs := 0;
    for J := 0 to High(Fl.Glyphs) do
      if not Fl.Glyphs[J].Brk and (Fl.Glyphs[J].Ch <> '') then Inc(NOurs);
    SetLength(Used, Length(Fl.Glyphs));
    for J := 0 to High(Used) do Used[J] := False;
    Pen := 0;
    for I := 1 to L.Count - 1 do
    begin
      Parts.DelimitedText := L[I];
      if Parts.Count < 4 then Continue;
      Inc(NHb);
      Gid := StrToInt(Parts[0]);
      HX := Pen + StrToInt(Parts[2]);
      HY := StrToInt(Parts[3]);
      Pen := Pen + StrToInt(Parts[1]);
      Best := -1;
      BD := 1E9;
      for J := 0 to High(Fl.Glyphs) do
      begin
        if Used[J] or Fl.Glyphs[J].Brk or (Fl.Glyphs[J].Ch = '') then Continue;
        if Fl.Glyphs[J].Gid > 0 then
        begin
          if not GlyphsAlike(R, Fl.Glyphs[J].Gid, Gid) then Continue;
        end
        else if (Length(Fl.Glyphs[J].Ch) > 2) or not GlyphsAlike(R, R.Ot.GlyphOf(FirstCodeOf(Fl.Glyphs[J].Ch)), Gid) then
          Continue;
        D := Max(Abs((Fl.Glyphs[J].X + Fl.Glyphs[J].OffX) * Sc - HX), Abs(Fl.Glyphs[J].OffY * Sc - HY));
        if D < BD then
        begin
          BD := D;
          Best := J;
        end;
      end;
      if Best >= 0 then
      begin
        Used[Best] := True;
        MaxErr := Max(MaxErr, BD);
        if BD <= 1.5 then Inc(NMatch);
      end
      else MaxErr := 1E9;
    end;
    Result := (NMatch = NHb) and (NOurs = NHb);
    if not Result then
    begin
      Write('    HarfBuzz:');
      for I := 1 to L.Count - 1 do Write(' [', L[I], ']');
      WriteLn;
      Write('    ours:');
      for J := 0 to High(Fl.Glyphs) do
        if not Fl.Glyphs[J].Brk and (Fl.Glyphs[J].Ch <> '') then
        begin
          Gid := Fl.Glyphs[J].Gid;
          if Gid <= 0 then Gid := R.Ot.GlyphOf(FirstCodeOf(Fl.Glyphs[J].Ch));
          Write(Format(' [%d %.0f %.0f]', [Gid, (Fl.Glyphs[J].X + Fl.Glyphs[J].OffX) * Sc, Fl.Glyphs[J].OffY * Sc]));
        end;
      WriteLn;
    end;
  finally
    Fl.Free;
    M.Free;
    L.Free;
    Parts.Free;
  end;
end;

(* ====================================================================== *)
(* 3., 4. against HarfBuzz                                                 *)
(* ====================================================================== *)

type
  TCase = record
    Font: string;
    Str: string;     (* hex code points, 'nk:' = without kerning *)
    What: string;
  end;

const
  FDejaVu = '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf';
  FLib = '/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf';
  FFree = '/usr/share/fonts/truetype/freefont/FreeSerif.ttf';
  NCases = 27;
  Cases: array[0..NCases - 1] of TCase = (
    (Font: FDejaVu; Str: '5E9.5C1.5B8.5DC.5D5.5B9.5DD'; What: 'Hebrew shalom with niqqud'),
    (Font: FDejaVu; Str: '5D1.5BC.5B0.5E8.5B5.5D0.5E9.5C1.5B4.5D9.5EA'; What: 'Hebrew bereshit'),
    (Font: FDejaVu; Str: '5D1.5B8.5B0.5BD'; What: 'Hebrew qamats, sheva, meteg (reordered)'),
    (Font: FDejaVu; Str: '628.64E.64A.652.62A.64C'; What: 'Arabic bayt with harakat'),
    (Font: FDejaVu; Str: '645.64F.62D.64E.645.651.64E.62F.64C'; What: 'Arabic Muhammad (shadda + fatha, rlig)'),
    (Font: FDejaVu; Str: '644.64E.627'; What: 'Arabic lam + fatha + alef (lam-alef over a mark)'),
    (Font: FDejaVu; Str: '644.627.64E'; What: 'Arabic lam-alef + fatha'),
    (Font: FDejaVu; Str: '627.644.633.651.64E.644.64E.627.645.64F'; What: 'Arabic as-salamu'),
    (Font: FDejaVu; Str: '628.627.654'; What: 'Arabic alef + hamza above composed in its joining form'),
    (Font: FDejaVu; Str: '51.30C'; What: 'Latin Q + caron (capital caron, ccmp)'),
    (Font: FDejaVu; Str: '6A.301'; What: 'Latin j + acute (dotless j, ccmp)'),
    (Font: FDejaVu; Str: '69.30B'; What: 'Latin i + double acute (dotless i, ccmp)'),
    (Font: FDejaVu; Str: '69.303.323'; What: 'Latin i + tilde + dot below (dotless, ccmp)'),
    (Font: FDejaVu; Str: '58.30C.56.30A.4A.30C'; What: 'Latin X V J with capital marks'),
    (Font: FDejaVu; Str: 'nk:5E9.5C1.5B8.5DC.5D5.5B9.5DD'; What: 'Hebrew without kerning'),
    (Font: FDejaVu; Str: 'nk:71.301.41.56.51.30C'; What: 'Latin without kerning'),
    (Font: FDejaVu; Str: 'nk:628.64E.64A.652.62A.64C'; What: 'Arabic without kerning'),
    (Font: FLib; Str: '5E9.5C1.5BC'; What: 'Liberation: shin + shin dot + dagesh, one ligature'),
    (Font: FLib; Str: '5E9.5C1.5B8.5DC.5D5.5B9.5DD'; What: 'Liberation: shalom'),
    (Font: FLib; Str: '5D1.5BC.5B8'; What: 'Liberation: bet + dagesh + qamats'),
    (Font: FLib; Str: '51.30C'; What: 'Liberation: Q + caron'),
    (Font: FFree; Str: '5D1.5BC.5B0.5E8.5B5.5D0.5E9.5C1.5B4.5D9.5EA'; What: 'FreeSerif: bereshit'),
    (Font: FFree; Str: '628.651.64E.64A.652.62A.64C'; What: 'FreeSerif: Arabic with shadda + fatha'),
    (Font: FFree; Str: '644.64E.627'; What: 'FreeSerif: lam + fatha + alef'),
    (Font: FFree; Str: '6A.301.51.30C'; What: 'FreeSerif: dotless j, Q + caron'),
    (Font: FFree; Str: '1D158.1D167.1D15D.1D17B'; What: 'FreeSerif: musical marks outside the BMP'),
    (Font: FFree; Str: 'nk:1D158.1D167'; What: 'FreeSerif: a mark outside the BMP without kerning'));

  (* text without marks: the rasterizer's own difference from FreeType *)
  NPlain = 3;
  Plain: array[0..NPlain - 1] of TCase = (
    (Font: FDejaVu; Str: '48.61.6D.62.75.72.67.66.6F.6E.74.73'; What: 'Latin'),
    (Font: FDejaVu; Str: '5E9.5DC.5D5.5DD.20.5E2.5D5.5DC.5DD'; What: 'Hebrew'),
    (Font: FDejaVu; Str: '628.64A.62A.20.627.644.633.644.627.645'; What: 'Arabic'));

procedure RunCases(const FontPath: string; const Cs: array of TCase; Plain: Boolean; var MinGain, MinIoU: Double;
  var AllPos: Boolean; var Done: Integer);
var
  R: TOutlineRast;
  Dir: string;
  Args: array of string;
  I, K, NM, NH, NO: Integer;
  IoU, IoU0, IoUNoSub, Err: Double;
  S: UnicodeString;
  NoKern, PosOk: Boolean;
  Hex: string;
  Idx: array of Integer;
begin
  SetLength(Idx, 0);
  for I := 0 to High(Cs) do
    if Cs[I].Font = FontPath then
    begin
      SetLength(Idx, Length(Idx) + 1);
      Idx[High(Idx)] := I;
    end;
  if Length(Idx) = 0 then Exit;
  if not FileExists(FontPath) then
  begin
    WriteLn('SKIP: ', FontPath, ' not installed');
    Exit;
  end;
  Dir := OutDir + 'hb' + IntToStr(Ord(Plain)) + '_' + ChangeFileExt(ExtractFileName(FontPath), '');
  ForceDirectories(Dir);
  SetLength(Args, 5 + Length(Idx));
  Args[0] := '-I';
  Args[1] := TestsDir + 'TestText14_hbref.py';
  Args[2] := FontPath;
  Args[3] := IntToStr(Size);
  Args[4] := Dir;
  for K := 0 to High(Idx) do Args[5 + K] := Cs[Idx[K]].Str;
  Flush(Output);
  if ExecuteProcess(Python, Args) <> 0 then
  begin
    Check(False, 'HarfBuzz references (TestText14_hbref.py) for ' + FontPath);
    Exit;
  end;
  R := TOutlineRast.Create;
  try
    Check(R.Load(FontPath), 'outlines: ' + ExtractFileName(FontPath) + ' loads');
    for K := 0 to High(Idx) do
    begin
      Hex := Cs[Idx[K]].Str;
      NoKern := Copy(Hex, 1, 3) = 'nk:';
      if NoKern then Delete(Hex, 1, 3);
      S := StrOf(Hex);
      TxShapeMarks14 := True;
      TxShapeGsub := True;
      Compare(R, S, NoKern, Dir + '/ref' + IntToStr(K) + '.txt', IoU);
      if Plain then
      begin
        WriteLn(Format('  %-8s %-40s IoU %.4f (no marks: the rasterizer against FreeType)',
          [ExtractFileName(FontPath), Cs[Idx[K]].What, IoU]));
        Check(IoU > 0.85, 'outlines: ' + Cs[Idx[K]].What + ' text near FreeType''s (hinted) drawing');
        MinIoU := Min(MinIoU, IoU);
        Continue;
      end;
      PosOk := ComparePositions(R, S, NoKern, Dir + '/pos' + IntToStr(K) + '.txt', NM, NH, NO, Err);
      TxShapeGsub := False;
      Compare(R, S, NoKern, Dir + '/ref' + IntToStr(K) + '.txt', IoUNoSub);
      TxShapeGsub := True;
      TxShapeMarks14 := False;
      Compare(R, S, NoKern, Dir + '/ref' + IntToStr(K) + '.txt', IoU0);
      TxShapeMarks14 := True;
      WriteLn(Format('  %-8s %-55s IoU %.4f  (no GSUB %.4f; as before %.4f)  glyphs %d/%d (ours %d), max error %.2f units',
        [Copy(ExtractFileName(FontPath), 1, 8), Cs[Idx[K]].What, IoU, IoUNoSub, IoU0, NM, NH, NO, Err]));
      Check(PosOk, Cs[Idx[K]].What + ': HarfBuzz''s glyphs at HarfBuzz''s positions');
      Check(IoU >= IoU0 - 1e-6, Cs[Idx[K]].What + Format(': not worse than before (%.4f >= %.4f)', [IoU, IoU0]));
      if not PosOk then AllPos := False;
      MinGain := Min(MinGain, IoU - IoU0);
      MinIoU := Min(MinIoU, IoU);
      Inc(Done);
    end;
  finally
    R.Free;
  end;
end;

procedure TestAgainstHarfBuzz;
var
  MinGain, MinIoU, PlainMin: Double;
  AllPos: Boolean;
  Done: Integer;
begin
  if (Python = '') or
    (ExecuteProcess(Python, ['-I', '-c', 'from PIL import features; import sys; sys.exit(0 if features.check("raqm") else 1)']) <> 0) then
  begin
    WriteLn('SKIP: against HarfBuzz (python3 with Pillow and raqm needed)');
    Exit;
  end;
  MinGain := 1E9;
  MinIoU := 1;
  PlainMin := 1;
  AllPos := True;
  Done := 0;
  RunCases(FDejaVu, Plain, True, MinGain, PlainMin, AllPos, Done);
  RunCases(FDejaVu, Cases, False, MinGain, MinIoU, AllPos, Done);
  RunCases(FLib, Cases, False, MinGain, MinIoU, AllPos, Done);
  RunCases(FFree, Cases, False, MinGain, MinIoU, AllPos, Done);
  if Done > 0 then
    WriteLn(Format('  %d cases: least IoU %.4f, least gain over before %.4f; text without marks: least IoU %.4f',
      [Done, MinIoU, MinGain, PlainMin]));
end;

(* ====================================================================== *)
(* 5. the caret                                                            *)
(* ====================================================================== *)

procedure TestCaret;
var
  M: TTxModel;
  Fl: TTxFlow;
  R: TTxBoxRasterizer;
  St: TTxStyle;
  X1, X2, X3, T, B: Single;
  I, H: Integer;
  Ok: Boolean;
begin
  R := TTxBoxRasterizer.Create;
  St := DefaultTxStyle;
  St.Size := 20;
  try
    (* a base and two marks the box rasterizer draws together: one step *)
    M := NewPointTextModel(StrOf('61.65.301.302.62'), St, 0, 0);
    try
      Fl := LayoutText(M, R, 1);
      try
        Check((Fl.VisualMove(1, 1) = 4) and (Fl.VisualMove(4, -1) = 1) and not Fl.CaretStop(2) and not Fl.CaretStop(3),
          'caret: steps over a base and its marks');
        Ok := True;
        for I := 0 to 40 do
        begin
          H := Fl.HitTest(I * 2, -5);
          if not Fl.CaretStop(H) then Ok := False;
        end;
        Check(Ok, 'caret: hit testing lands on cluster boundaries only');
      finally
        Fl.Free;
      end;
    finally
      M.Free;
    end;
    (* a mark outside the BMP: one cluster with its base *)
    M := NewPointTextModel(StrOf('41.1D158.1D167.42'), St, 0, 0);
    try
      Fl := LayoutText(M, R, 1);
      try
        Check((Fl.VisualMove(1, 1) = 5) and (Fl.VisualMove(5, -1) = 1), 'caret: a base and a mark outside the BMP');
      finally
        Fl.Free;
      end;
    finally
      M.Free;
    end;
    (* right-to-left: bet + dagesh + qamats, gimel: the caret moves left
       over the whole cluster *)
    M := NewPointTextModel(StrOf('5D1.5BC.5B8.5D2'), St, 0, 0);
    try
      Fl := LayoutText(M, R, 1);
      try
        Fl.CaretPos(0, X1, T, B);
        Fl.CaretPos(3, X2, T, B);
        Check((Fl.VisualMove(0, -1) = 3) and (Fl.VisualMove(3, 1) = 0) and (X2 < X1),
          'caret: right to left over a base and its points');
      finally
        Fl.Free;
      end;
    finally
      M.Free;
    end;
    (* the lam-alef ligature (one glyph, two clusters): a stop inside it,
       half-way *)
    M := NewPointTextModel(StrOf('628.644.627.628'), St, 0, 0);
    try
      Fl := LayoutText(M, R, 1);
      try
        Fl.CaretPos(1, X1, T, B);
        Fl.CaretPos(2, X2, T, B);
        Fl.CaretPos(3, X3, T, B);
        Check(Fl.CaretStop(2) and (X3 < X2) and (X2 < X1) and (Abs(X2 - (X1 + X3) / 2) < 0.01),
          Format('caret: inside the lam-alef ligature, half-way (%.2f %.2f %.2f)', [X1, X2, X3]));
        Check((Fl.VisualMove(1, -1) = 2) and (Fl.VisualMove(2, -1) = 3), 'caret: steps into and out of the ligature');
      finally
        Fl.Free;
      end;
    finally
      M.Free;
    end;
  finally
    R.Free;
  end;
end;

(* ====================================================================== *)
(* layout: separate marks in right-to-left text                            *)
(* ====================================================================== *)

procedure TestLayout;
var
  R: TOutlineRast;
  M: TTxModel;
  Fl: TTxFlow;
  I, NMk: Integer;
  Ok: Boolean;
begin
  if not FileExists(FDejaVu) then
  begin
    WriteLn('SKIP: layout with DejaVu Sans (not installed)');
    Exit;
  end;
  R := TOutlineRast.Create;
  try
    R.Load(FDejaVu);
    (* bet + dagesh + qamats: a base and two marks of their own, right to
       left, at the base's position *)
    M := NewModel(StrOf('5D1.5BC.5B8'), False);
    try
      Fl := LayoutText(M, R, 1);
      try
        Ok := (Length(Fl.Glyphs) = 3) and (Fl.Glyphs[0].Count = 3) and (Fl.Glyphs[1].Count = 0) and
          (Fl.Glyphs[2].Count = 0) and (Fl.Glyphs[1].MarkG = 1) and Odd(Fl.Glyphs[1].Level) and
          (Abs(Fl.Glyphs[1].X - Fl.Glyphs[0].X) < 1e-4) and (Fl.Glyphs[1].Adv = 0) and (Fl.Glyphs[1].Gid > 0);
        Check(Ok, 'layout: Hebrew points as glyphs of their own, right to left, drawn from the outlines');
      finally
        Fl.Free;
      end;
    finally
      M.Free;
    end;
    (* Q + caron: the capital caron, by glyph index *)
    M := NewModel(StrOf('51.30C'), False);
    try
      Fl := LayoutText(M, R, 1);
      try
        Check((Length(Fl.Glyphs) = 2) and (Fl.Glyphs[1].Gid > 0) and (Fl.Glyphs[1].Gid <> R.Ot.GlyphOf($30C)),
          'layout: Q + caron takes the font''s capital caron (GSUB ccmp)');
      finally
        Fl.Free;
      end;
    finally
      M.Free;
    end;
    (* without kerning the marks are still glyphs of their own *)
    M := NewModel(StrOf('71.301.5D1.5BC'), True);
    try
      Fl := LayoutText(M, R, 1);
      try
        NMk := 0;
        for I := 0 to High(Fl.Glyphs) do
          if Fl.Glyphs[I].MarkG = 1 then Inc(NMk);
        Check(NMk = 2, 'layout: kerning None still positions the marks');
      finally
        Fl.Free;
      end;
    finally
      M.Free;
    end;
    (* the switch: as before round 14 *)
    TxShapeMarks14 := False;
    M := NewModel(StrOf('5D1.5BC.5B8'), False);
    try
      Fl := LayoutText(M, R, 1);
      try
        Check(Length(Fl.Glyphs) = 1, 'layout: TxShapeMarks14 off: the cluster as one glyph (as before)');
      finally
        Fl.Free;
      end;
    finally
      M.Free;
      TxShapeMarks14 := True;
    end;
    Check((TxModCombiningClass($5C1) = 10) and (TxModCombiningClass($651) = 27) and
      (TxModCombiningClass($301) = 230) and TxArabicMcm($654), 'layout: HarfBuzz''s modified combining classes');
  finally
    R.Free;
  end;
end;

begin
  Passed := 0;
  Failed := 0;
  TestsDir := GetEnvironmentVariable('FMX_TESTS_DIR');
  if TestsDir = '' then TestsDir := ExtractFilePath(ParamStr(0));
  TestsDir := IncludeTrailingPathDelimiter(TestsDir);
  OutDir := GetEnvironmentVariable('FMX_TEST_OUT');
  if OutDir = '' then OutDir := '/tmp/fxt_text14/';
  OutDir := IncludeTrailingPathDelimiter(OutDir);
  ForceDirectories(OutDir);
  TestGraphemes;
  TestGsubTable;
  TestLayout;
  TestCaret;
  TestAgainstHarfBuzz;
  WriteLn('TestText14: ', Passed, ' passed, ', Failed, ' failed');
  if Failed > 0 then Halt(1);
end.
