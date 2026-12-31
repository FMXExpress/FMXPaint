program TestText13;

(*
  FMXPaint - engine tests for the text13 work:

  1. Photoshop's warp constructions (ImgTextWarp, adapted from Patchy,
     MIT): the control points of Arc, the exact raising of the 4 x 3 Wave
     and the 3 x 3 quadratic Inflate to the 4 x 4 patch, the distortions
     (rows scaled first, then columns, each about its end points'
     midpoint), Arch at other bends, Twist the same in both orientations.
  2. warped text is drawn forwards through a lattice of the warp
     (ImgTextLayer): where the strong distortions fold the patch over,
     the layers both show.
  3. combining marks: composed where the font has the precomposed
     character (ImgUniCompose), else drawn as glyphs of their own at the
     font's GPOS mark positions; rendered against HarfBuzz (Pillow's raqm
     layout, TestText13_hbref.py) in DejaVu Sans, if installed, and
     against the cluster drawn without positioning (as before).

  Working files go to FMX_TEST_OUT (default /tmp/fxt_text13/).
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgTextLayer, ImgOtKern, ImgTextWarp, ImgUniCompose;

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

function Near(A, B: Double; Tol: Double = 1e-6): Boolean;
begin
  Result := Abs(A - B) <= Tol;
end;

function MkW(St: TTxWarpStyle; Bend, H, V: Double): TTxWarp;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.Style := St;
  Result.Bend := Bend;
  Result.HDist := H;
  Result.VDist := V;
  Result.L := 0;
  Result.T := 0;
  Result.R := 40;
  Result.B := 30;
end;

procedure Pt(const W: TTxWarp; U, V: Double; out X, Y: Double);
begin
  TxWarpPoint(W, W.L + (W.R - W.L) * U, W.T + (W.B - W.T) * V, X, Y);
end;

(* ====================================================================== *)
(* 1. constructions                                                        *)
(* ====================================================================== *)

procedure TestConstructions;
var
  W: TTxWarp;
  P, Q: TTxWarpMesh;
  X, Y, X2, Y2, Th, S, Hd, B0, B1: Double;
  K: Integer;
  Ok: Boolean;
begin
  (* Arc +50 over 40 x 30: the top corners swung about the bottom ones
     (radius 30), both rows arcs of half angle 45 degrees *)
  W := MkW(twArc, 0.5, 0, 0);
  TxWarpMeshOf(W, P);
  Th := Pi / 4;
  S := Sin(Th);
  Check(Near(P[0].X, -30 * S) and Near(P[0].Y, 30 * (1 - Cos(Th))) and Near(P[3].X, 40 + 30 * S) and
    Near(P[12].X, 0) and Near(P[12].Y, 30) and Near(P[15].X, 40) and Near(P[15].Y, 30), 'arc 50: the corners');
  (* the bottom row's handles: (4/3) tan(Th/2) R along the end tangents *)
  Hd := 4 / 3 * Tan(Th / 2) * (40 / (2 * S));
  Check(Near(P[13].X, Hd * Cos(Th)) and Near(P[13].Y, 30 - Hd * S) and Near(P[14].X, 40 - Hd * Cos(Th)),
    'arc 50: the bottom row''s handles');
  (* a 4 x 2 mesh raised: the middle rows a third and two thirds of the
     way *)
  Check(Near(P[4].X, (2 * P[0].X + P[12].X) / 3) and Near(P[8].Y, (P[0].Y + 2 * P[12].Y) / 3),
    'arc 50: raised from 4 x 2 exactly');
  (* Wave 50 (4 x 3, the middle row +D / -D, D = 2 H bend = 30): at
     u = 1/4, v = 1/2 the quadratic in v weights the middle row 1/2 *)
  W := MkW(twWave, 0.5, 0, 0);
  Pt(W, 0.25, 0.5, X, Y);
  Check(Near(Y, 15 + 0.5 * 30 * (3 * 0.25 * Sqr(0.75) - 3 * Sqr(0.25) * 0.75), 1e-9) and Near(X, 10, 1e-9),
    Format('wave 50: the 4 x 3 patch raised exactly (y %.5f)', [Y]));
  (* Inflate 50 (3 x 3 quadratic, the edge midpoints out by H bend / 2):
     the top edge's middle at -7.5 / 2 *)
  W := MkW(twInflate, 0.5, 0, 0);
  Pt(W, 0.5, 0, X, Y);
  Pt(W, 0, 0.5, X2, Y2);
  Check(Near(Y, -3.75, 1e-9) and Near(X, 20, 1e-9) and Near(X2, -5, 1e-9) and Near(Y2, 15, 1e-9),
    'inflate 50: the quadratic patch raised exactly');
  (* the distortions: rows first (v 30 %), then columns (h 50 %) *)
  W := MkW(twArc, 0, 0.5, 0.3);
  Pt(W, 0, 0, X, Y);
  Pt(W, 1, 1, X2, Y2);
  Check(Near(X, 3) and Near(Y, 7.5) and Near(X2, 49) and Near(Y2, 37.5), 'distortions: rows, then columns');
  Pt(W, 0, 1, X, Y);
  Pt(W, 1, 0, X2, Y2);
  Check(Near(X, -3) and Near(Y, 22.5) and Near(X2, 31) and Near(Y2, -7.5), 'distortions: the other corners');
  (* Arch at -100 / -50 / 50 / 100: both edges bow the same way by the
     same amount *)
  Ok := True;
  for K := 0 to 3 do
  begin
    W := MkW(twArch, -1 + K * 2 / 3, 0, 0);
    if K = 1 then W.Bend := -0.5;
    if K = 2 then W.Bend := 0.5;
    Pt(W, 0.5, 0, X, B0);
    Pt(W, 0.5, 1, X2, B1);
    Th := Abs(W.Bend) * Pi / 2;
    (* the arc row's middle: 3/4 of the handle's rise *)
    Hd := 3 / 4 * 4 / 3 * Tan(Th / 2) * (40 / (2 * Sin(Th))) * Sin(Th);
    if not Near(B0, -Sign(W.Bend) * Hd, 1e-6) or not Near(B1 - B0, 30, 1e-6) then Ok := False;
  end;
  Check(Ok, 'arch at -100, -50, 50, 100: both edges bow alike');
  (* Twist: the same mesh in both orientations *)
  W := MkW(twTwist, 0.6, 0.3, 0);
  TxWarpMeshOf(W, P);
  W.Vertical := True;
  TxWarpMeshOf(W, Q);
  Ok := True;
  for K := 0 to 15 do
    if not Near(P[K].X, Q[K].X) or not Near(P[K].Y, Q[K].Y) then Ok := False;
  Check(Ok, 'twist: the same in both orientations');
  (* Flag vertical: the horizontal construction over the swapped box *)
  W := MkW(twFlag, 0.5, 0, 0);
  W.Vertical := True;
  W.R := 30;
  W.B := 40;
  Pt(W, 0.3, 0.6, X, Y);
  W := MkW(twFlag, 0.5, 0, 0);
  Pt(W, 0.6, 0.3, X2, Y2);
  Check(Near(X, Y2) and Near(Y, X2), 'flag vertical: the axes swapped');
  (* bend 0 with no distortion is the identity *)
  W := MkW(twShellLower, 0, 0, 0);
  Pt(W, 0.37, 0.81, X, Y);
  Check(Near(X, 0.37 * 40) and Near(Y, 0.81 * 30), 'bend 0: the identity');
end;

(* ====================================================================== *)
(* 2. folded warps are drawn forwards                                      *)
(* ====================================================================== *)

procedure TestFolded;
var
  St: TTxStyle;
  M: TTxModel;
  R: TTxBoxRasterizer;
  Ras: TRaster;
  AL, AT, X, Y, N: Integer;
  W: TTxWarp;
  Fl: TTxFlow;
  P1X, P1Y, P2X, P2Y, U, V: Double;
begin
  R := TTxBoxRasterizer.Create;
  St := DefaultTxStyle;
  St.Family := 'Arial';
  St.Size := 28;
  M := NewPointTextModel('MMMMMMMM', St, 50, 120);
  try
    M.SetWarp(twArc, 30, 0, 50, False);
    Fl := LayoutText(M, R, 1);
    try
      W := TxModelWarp(M, Fl);
    finally
      Fl.Free;
    end;
    (* the patch folds: two points of the box land on one spot *)
    TxWarpPoint(W, W.L, W.T, P1X, P1Y);
    U := W.L;
    V := W.T;
    N := 0;
    for X := 1 to 40 do
    begin
      TxWarpPoint(W, W.L + X * 0.25, W.T + X * 0.1, P2X, P2Y);
      if Hypot(P2X - P1X, P2Y - P1Y) < 1.5 then Inc(N);
    end;
    Check(N > 1, Format('vertical distortion 50 %%: the patch folds near the ends (%d)', [N]));
    Ras := RenderTextModel(M, R, AL, AT);
    try
      (* the box rasterizer's ink: the middle of every letter, through the
         warp, is drawn *)
      N := 0;
      for X := 0 to 7 do
      begin
        U := W.L + (W.R - W.L) * (X + 0.5) / 8;
        V := (W.T + W.B) / 2;
        TxWarpPoint(W, U, V, P1X, P1Y);
        P1X := P1X + M.TX - AL;
        P1Y := P1Y + M.TY - AT;
        if (P1X >= 0) and (P1Y >= 0) and (P1X < Ras.Width) and (P1Y < Ras.Height) and
          (Ras.PixelPtr(Trunc(P1X), Trunc(P1Y))^.A > 128) then Inc(N);
      end;
      Check(N = 8, Format('warped text: every letter drawn through the warp (%d of 8)', [N]));
      (* and the folded corner too *)
      TxWarpPoint(W, W.L + 1, W.T + 1, P1X, P1Y);
      X := Trunc(P1X + M.TX - AL);
      Y := Trunc(P1Y + M.TY - AT);
      Check((X >= 0) and (Y >= 0) and (X < Ras.Width) and (Y < Ras.Height) and (Ras.PixelPtr(X, Y)^.A > 0),
        'warped text: the folded corner is drawn');
    finally
      Ras.Free;
    end;
  finally
    M.Free;
    R.Free;
  end;
end;

(* ====================================================================== *)
(* 3. combining marks against HarfBuzz                                     *)
(* ====================================================================== *)

type
  TAtGl = class
    W, H, OX, OY: Integer;
    Px: TBytes;
  end;

  TAtlasRast = class(TTxRasterizer)
  public
    Path: string;
    Ot: TOtKern;
    Glyphs: TStringList;
    function HasFont(const Family: string): Boolean; override;
    procedure Metrics(const F: TTxFont; out Ascent, Descent: Single); override;
    function Advance(const F: TTxFont; const Ch: UnicodeString): Single; override;
    procedure DrawGlyphs(const F: TTxFont; const G: TTxDrawGlyphs; Cov: TRaster); override;
    function FontFile(const F: TTxFont; out APath: string; out Index: Integer): Boolean; override;
  end;

function KeyOf(const S: UnicodeString): string;
var
  I: Integer;
begin
  Result := '';
  for I := 1 to Length(S) do
  begin
    if Result <> '' then Result := Result + '.';
    Result := Result + IntToHex(Ord(S[I]), 1);
  end;
end;

function TAtlasRast.HasFont(const Family: string): Boolean;
begin
  Result := True;
end;

procedure TAtlasRast.Metrics(const F: TTxFont; out Ascent, Descent: Single);
begin
  Ascent := 0.928 * F.Size;
  Descent := 0.236 * F.Size;
end;

function TAtlasRast.Advance(const F: TTxFont; const Ch: UnicodeString): Single;
begin
  Result := 0;
  if Ch = '' then Exit;
  Result := Ot.GlyphAdvance(Ot.GlyphOf(Ord(Ch[1]))) * F.Size / Ot.UnitsPerEm;
end;

procedure TAtlasRast.DrawGlyphs(const F: TTxFont; const G: TTxDrawGlyphs; Cov: TRaster);
var
  I, K, X, Y, A, B, S, SX, SY, GX4, GY4: Integer;
  Gl: TAtGl;
  P: PPixel;
begin
  for I := 0 to High(G) do
  begin
    K := Glyphs.IndexOf(KeyOf(G[I].Ch));
    if K < 0 then
    begin
      WriteLn('  no atlas glyph ', KeyOf(G[I].Ch));
      Continue;
    end;
    Gl := TAtGl(Glyphs.Objects[K]);
    GX4 := Round(G[I].X * 4) + Gl.OX;
    GY4 := Round(G[I].Y * 4) + Gl.OY;
    for Y := Floor(GY4 / 4) to Ceil((GY4 + Gl.H) / 4) do
      for X := Floor(GX4 / 4) to Ceil((GX4 + Gl.W) / 4) do
      begin
        if (X < 0) or (Y < 0) or (X >= Cov.Width) or (Y >= Cov.Height) then Continue;
        S := 0;
        for B := 0 to 3 do
          for A := 0 to 3 do
          begin
            SX := X * 4 + A - GX4;
            SY := Y * 4 + B - GY4;
            if (SX >= 0) and (SY >= 0) and (SX < Gl.W) and (SY < Gl.H) then S := S + Gl.Px[SY * Gl.W + SX];
          end;
        S := S div 16;
        P := Cov.PixelPtr(X, Y);
        (* glyphs add up (a mark over its base) *)
        P^.A := Min(255, P^.A + S);
      end;
  end;
end;

function TAtlasRast.FontFile(const F: TTxFont; out APath: string; out Index: Integer): Boolean;
begin
  APath := Path;
  Index := 0;
  Result := True;
end;

function HexBytes(const S: string): TBytes;
var
  I: Integer;
begin
  SetLength(Result, Length(S) div 2);
  for I := 0 to High(Result) do Result[I] := StrToInt('$' + Copy(S, I * 2 + 1, 2));
end;

procedure LoadAtlas(R: TAtlasRast; const Fn: string);
var
  L, Parts: TStringList;
  I: Integer;
  G: TAtGl;
begin
  L := TStringList.Create;
  Parts := TStringList.Create;
  try
    Parts.Delimiter := ' ';
    Parts.StrictDelimiter := True;
    L.LoadFromFile(Fn);
    I := 0;
    while I + 1 < L.Count do
    begin
      Parts.DelimitedText := L[I];
      G := TAtGl.Create;
      G.W := StrToInt(Parts[1]);
      G.H := StrToInt(Parts[2]);
      G.OX := StrToInt(Parts[3]);
      G.OY := StrToInt(Parts[4]);
      G.Px := HexBytes(L[I + 1]);
      R.Glyphs.AddObject(Parts[0], G);
      Inc(I, 2);
    end;
  finally
    L.Free;
    Parts.Free;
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

function Python: string;
begin
  if FileExists('/usr/bin/python3') then Result := '/usr/bin/python3'
  else if FileExists('/usr/local/bin/python3') then Result := '/usr/local/bin/python3'
  else Result := '';
end;

const
  FontPath = '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf';
  Size = 24;
  (* strings (code points): marks the font's GPOS attaches (no
     precomposed form; Q + caron: HarfBuzz substitutes a capital caron
     first, GSUB, not done here), a mark to mark stack, a base with one mark that
     composes and one left over, and plain composition *)
  MarkStrings: array[0..7] of string = ('71.301', '67.303', '79.331', '51.30C', '14B.301', '78.323.302',
    '41.308.323', '65.323.302');

function StrOf(const Hex: string): UnicodeString;
var
  L: TStringList;
  I: Integer;
begin
  L := TStringList.Create;
  try
    L.Delimiter := '.';
    L.DelimitedText := Hex;
    Result := '';
    for I := 0 to L.Count - 1 do Result := Result + WideChar(StrToInt('$' + L[I]));
  finally
    L.Free;
  end;
end;

(* our rendering of S against the reference: alpha IoU and mean
   difference (levels) *)
procedure Compare(R: TAtlasRast; const S: UnicodeString; const RefFile: string; out IoU, Mean: Double);
var
  St: TTxStyle;
  M: TTxModel;
  Ras: TRaster;
  L: TStringList;
  Ref: TBytes;
  W, H, AL, AT, X, Y, K: Integer;
  A, B, Inter, Uni, Sum: Double;
begin
  L := TStringList.Create;
  try
    L.LoadFromFile(RefFile);
    K := Pos(' ', L[0]);
    W := StrToInt(Copy(L[0], 1, K - 1));
    H := StrToInt(Copy(L[0], K + 1, 9));
    Ref := HexBytes(L[1]);
  finally
    L.Free;
  end;
  St := DefaultTxStyle;
  St.Family := 'DejaVu Sans';
  St.Size := Size;
  M := NewPointTextModel(S, St, 16, 48);
  try
    Ras := RenderTextModel(M, R, AL, AT);
    try
      Inter := 0;
      Uni := 0;
      Sum := 0;
      for Y := 0 to H - 1 do
        for X := 0 to W - 1 do
        begin
          A := 0;
          if (X - AL >= 0) and (Y - AT >= 0) and (X - AL < Ras.Width) and (Y - AT < Ras.Height) then
            A := Ras.PixelPtr(X - AL, Y - AT)^.A;
          B := Ref[Y * W + X];
          Inter := Inter + Min(A, B);
          Uni := Uni + Max(A, B);
          Sum := Sum + Abs(A - B);
        end;
      IoU := Inter / Max(Uni, 1e-9);
      Mean := Sum / (W * H);
    finally
      Ras.Free;
    end;
  finally
    M.Free;
  end;
end;

procedure TestMarks;
var
  R: TAtlasRast;
  Dir: string;
  Args: array of string;
  I: Integer;
  IoU, Mean, IoU0, Mean0, MinIoU, MinGain: Double;
  Fl: TTxFlow;
  M: TTxModel;
  St: TTxStyle;
  Ok: Boolean;
begin
  if not FileExists(FontPath) or (Python = '') or
    (ExecuteProcess(Python, ['-I', '-c', 'from PIL import features; import sys; sys.exit(0 if features.check("raqm") else 1)']) <> 0) then
  begin
    WriteLn('SKIP: combining marks against HarfBuzz (DejaVu Sans, python3 with Pillow and raqm needed)');
    Exit;
  end;
  Dir := OutDir + 'marks';
  ForceDirectories(Dir);
  SetLength(Args, 5 + Length(MarkStrings));
  Args[0] := '-I';
  Args[1] := TestsDir + 'TestText13_hbref.py';
  Args[2] := FontPath;
  Args[3] := IntToStr(Size);
  Args[4] := Dir;
  for I := 0 to High(MarkStrings) do Args[5 + I] := MarkStrings[I];
  Flush(Output);
  if ExecuteProcess(Python, Args) <> 0 then
  begin
    Check(False, 'marks: the HarfBuzz references (TestText13_hbref.py)');
    Exit;
  end;
  R := TAtlasRast.Create;
  R.Path := FontPath;
  R.Ot := TOtKern.Create;
  R.Glyphs := TStringList.Create;
  R.Glyphs.OwnsObjects := True;
  try
    Check(R.Ot.LoadFont(ReadBytes(FontPath)), 'marks: DejaVu Sans loads');
    LoadAtlas(R, Dir + '/atlas.txt');
    St := DefaultTxStyle;
    St.Family := 'DejaVu Sans';
    St.Size := Size;
    (* the layout: q + acute is two glyphs, the mark without an advance or
       text of its own, at HarfBuzz's offset (-165 / 2048 em) *)
    M := NewPointTextModel(StrOf('71.301'), St, 0, 0);
    try
      Fl := LayoutText(M, R, 1);
      try
        Check((Length(Fl.Glyphs) = 2) and (Fl.Glyphs[1].Ch = WideChar($301)) and (Fl.Glyphs[1].Count = 0) and
          (Fl.Glyphs[0].Count = 2) and Near(Fl.Glyphs[1].Adv, 0) and Near(Fl.Glyphs[1].OffX, -165 * Size / 2048, 1e-3),
          'marks: q + acute laid out as base and positioned mark');
      finally
        Fl.Free;
      end;
    finally
      M.Free;
    end;
    (* e + dot below + circumflex composes to U+1EC7 (in the font) *)
    M := NewPointTextModel(StrOf('65.323.302'), St, 0, 0);
    try
      Fl := LayoutText(M, R, 1);
      try
        Check((Length(Fl.Glyphs) = 1) and (Fl.Glyphs[0].Ch = WideChar($1EC7)) and (Fl.Glyphs[0].Count = 3),
          'marks: e + dot below + circumflex composed (U+1EC7)');
      finally
        Fl.Free;
      end;
    finally
      M.Free;
    end;
    (* A + diaeresis + dot below: canonical order, A + dot below = U+1EA0,
       the diaeresis left over and attached (as HarfBuzz) *)
    M := NewPointTextModel(StrOf('41.308.323'), St, 0, 0);
    try
      Fl := LayoutText(M, R, 1);
      try
        Check((Length(Fl.Glyphs) = 2) and (Fl.Glyphs[0].Ch = WideChar($1EA0)) and (Fl.Glyphs[1].Ch = WideChar($308)),
          'marks: A + diaeresis + dot below as U+1EA0 + diaeresis');
      finally
        Fl.Free;
      end;
    finally
      M.Free;
    end;
    Check((UcCompose($41, $301) = $C1) and (UcCompose($71, $301) = 0) and (UcCombiningClass($323) = 220) and
      (UcCombiningClass($301) = 230) and (UcCombiningClass($41) = 0), 'marks: the Unicode tables');
    (* rendered against HarfBuzz, and against the cluster drawn without
       positioning *)
    MinIoU := 1;
    MinGain := 1E9;
    Ok := True;
    for I := 0 to High(MarkStrings) do
    begin
      TxSeparateMarks := True;
      Compare(R, StrOf(MarkStrings[I]), Dir + '/ref' + IntToStr(I) + '.txt', IoU, Mean);
      TxSeparateMarks := False;
      Compare(R, StrOf(MarkStrings[I]), Dir + '/ref' + IntToStr(I) + '.txt', IoU0, Mean0);
      TxSeparateMarks := True;
      WriteLn(Format('  %-12s IoU %.4f mean %.3f   (cluster drawn as before: IoU %.4f mean %.3f)',
        [MarkStrings[I], IoU, Mean, IoU0, Mean0]));
      (* Q + caron: HarfBuzz takes the capital caron glyph (GSUB 'ccmp'),
         which the layout does not substitute *)
      if MarkStrings[I] = '51.30C' then Check(IoU > 0.9, 'marks: Q + caron near HarfBuzz (no GSUB ccmp: its capital caron)')
      else MinIoU := Min(MinIoU, IoU);
      if IoU < IoU0 - 1e-6 then Ok := False;
      MinGain := Min(MinGain, IoU - IoU0);
    end;
    Check(MinIoU > 0.98, Format('marks: the other strings drawn as HarfBuzz draws them (alpha IoU >= %.4f)', [MinIoU]));
    Check(Ok, Format('marks: never worse than the cluster drawn as before (least gain %.4f)', [MinGain]));
  finally
    R.Ot.Free;
    R.Glyphs.Free;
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
  if OutDir = '' then OutDir := '/tmp/fxt_text13/';
  OutDir := IncludeTrailingPathDelimiter(OutDir);
  ForceDirectories(OutDir);
  TestConstructions;
  TestFolded;
  TestMarks;
  WriteLn('TestText13: ', Passed, ' passed, ', Failed, ' failed');
  if Failed > 0 then Halt(1);
end.
