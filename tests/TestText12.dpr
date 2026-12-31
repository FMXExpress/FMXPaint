program TestText12;

(*
  FMXPaint - engine tests for the text12 work:

  1. OpenType GPOS cursive and mark attachment (ImgOtKern, lookup types 3
     to 6, with Features = OtAllGposFeatures): every case of
     TestText12_hb.inc, HarfBuzz's positions (uharfbuzz; its GPOS
     features on against off) of strings with combining marks in fonts
     installed here (Latin, Greek, Hebrew points, Devanagari, Thai,
     Arabic harakat on presentation forms and on lam-alef) and of Arabic
     and Latin strings in a synthetic font built by TestText12_mkfont.py
     with fontTools (cursive attachment right to left and left to right,
     anchors of formats 1 to 3, mark to base, mark to ligature, mark to
     mark with a mark filtering set, marks with an advance); fonts not
     installed and a missing fontTools are skipped.
  2. the layout applies cursive attachment (TTxRasterizer.FontPositions).
  3. Photoshop's horizontal / vertical text scale.
  4. the vertical and horizontal distortion of text warps.

  Working files go to FMX_TEST_OUT (default /tmp/fxt_text12/).
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgTextLayer, ImgOtKern, ImgTextWarp;

{$I TestText12_hb.inc}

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

function Python: string;
begin
  if FileExists('/usr/bin/python3') then Result := '/usr/bin/python3'
  else if FileExists('/usr/local/bin/python3') then Result := '/usr/local/bin/python3'
  else Result := '';
end;

function ReadBytes(const F: string): TBytes;
var
  S: TFileStream;
begin
  S := TFileStream.Create(F, fmOpenRead or fmShareDenyWrite);
  try
    SetLength(Result, S.Size);
    if S.Size > 0 then S.ReadBuffer(Result[0], S.Size);
  finally
    S.Free;
  end;
end;

function Split(const S: string; Sep: Char): TStringList;
begin
  Result := TStringList.Create;
  Result.Delimiter := Sep;
  Result.StrictDelimiter := True;
  Result.DelimitedText := S;
end;

(* ====================================================================== *)
(* 1. GPOS attachment against HarfBuzz                                     *)
(* ====================================================================== *)

var
  SynthFont: string = '';

function MakeSynthFont: string;
begin
  Result := OutDir + 'fx_marktest.ttf';
  if FileExists(Result) then DeleteFile(Result);
  if (Python = '') or not FileExists(TestsDir + 'TestText12_mkfont.py') or
    (ExecuteProcess(Python, ['-c', 'import fontTools.feaLib']) <> 0) then
  begin
    Result := '';
    Exit;
  end;
  Flush(Output);
  if (ExecuteProcess(Python, ['-I', TestsDir + 'TestText12_mkfont.py', Result]) <> 0) or not FileExists(Result) then
    Result := '';
end;

function CaseMatches(K: TOtKern; const C: string; var Shown: Integer): Boolean;
var
  F, Cs, Ds: TStringList;
  Codes: TOtCardArray;
  P: TOtPosArray;
  I, J, X, ExpX, ExpY, Tot, Sum: Integer;
  Rtl: Boolean;
  Msg: string;
begin
  F := Split(C, '|');
  Cs := Split(F[2], ' ');
  Ds := Split(F[3], ' ');
  try
    Rtl := F[1] = '1';
    SetLength(Codes, Cs.Count);
    for I := 0 to Cs.Count - 1 do Codes[I] := StrToInt('$' + Cs[I]);
    if not K.PositionChars(Codes, '', P) then
    begin
      SetLength(P, Length(Codes));
      for I := 0 to High(P) do FillChar(P[I], SizeOf(P[I]), 0);
    end;
    Result := True;
    Msg := '';
    Tot := 0;
    for I := 0 to High(P) do Inc(Tot, P[I].XAdv);
    for I := 0 to Ds.Count - 1 do
    begin
      J := Pos(',', Ds[I]);
      ExpX := StrToInt(Copy(Ds[I], 1, J - 1));
      ExpY := StrToInt(Copy(Ds[I], J + 1, MaxInt));
      Sum := 0;
      if Rtl then
      begin
        for J := I + 1 to High(P) do Inc(Sum, P[J].XAdv);
      end
      else
        for J := 0 to I - 1 do Inc(Sum, P[J].XAdv);
      X := Sum + P[I].XPlace;
      if (X <> ExpX) or (P[I].YPlace <> ExpY) then
      begin
        Result := False;
        Msg := Msg + Format(' [%d: %d,%d expected %d,%d]', [I, X, P[I].YPlace, ExpX, ExpY]);
      end;
    end;
    if Tot <> StrToInt(F[4]) then
    begin
      Result := False;
      Msg := Msg + Format(' [total %d expected %s]', [Tot, F[4]]);
    end;
    if (not Result) and (Shown < 10) then
    begin
      Inc(Shown);
      WriteLn('  ', C, ':', Msg);
    end;
  finally
    F.Free;
    Cs.Free;
    Ds.Free;
  end;
end;

procedure TestAttachHarfBuzz;
var
  Fi, I, Ok, Bad, N, Shown, AllOk, AllN: Integer;
  K: TOtKern;
  Name: string;
begin
  SynthFont := MakeSynthFont;
  if SynthFont = '' then WriteLn('SKIP: the synthetic font (python3 with fontTools needed)');
  AllOk := 0;
  AllN := 0;
  for Fi := -1 to High(Hb12Fonts) do
  begin
    if Fi < 0 then Name := SynthFont else Name := Hb12Fonts[Fi];
    if (Name = '') or not FileExists(Name) then
    begin
      if Fi >= 0 then WriteLn('SKIP: cases of ', Name, ' (not installed)');
      Continue;
    end;
    K := TOtKern.Create;
    try
      Check(K.LoadFont(ReadBytes(Name)), 'attach: loads ' + ExtractFileName(Name));
      K.Features := OtAllGposFeatures;
      Ok := 0;
      Bad := 0;
      N := 0;
      Shown := 0;
      for I := 0 to High(Hb12Cases) do
        if StrToInt(Copy(Hb12Cases[I], 1, Pos('|', Hb12Cases[I]) - 1)) = Fi then
        begin
          Inc(N);
          if CaseMatches(K, Hb12Cases[I], Shown) then Inc(Ok) else Inc(Bad);
        end;
      Inc(AllOk, Ok);
      Inc(AllN, N);
      Check((Bad = 0) and (N > 0), 'attach: ' + IntToStr(Ok) + ' of ' + IntToStr(N) + ' strings of ' +
        ExtractFileName(Name) + ' positioned as HarfBuzz');
    finally
      K.Free;
    end;
  end;
  WriteLn('attach: ', AllOk, ' of ', AllN, ' strings in all');
end;

(* ====================================================================== *)
(* 2. the layout applies the attachments                                   *)
(* ====================================================================== *)

type
  TFileFontRasterizer = class(TTxBoxRasterizer)
  public
    Path: string;
    function FontFile(const F: TTxFont; out APath: string; out Index: Integer): Boolean; override;
  end;

function TFileFontRasterizer.FontFile(const F: TTxFont; out APath: string; out Index: Integer): Boolean;
begin
  APath := Path;
  Index := 0;
  Result := FileExists(Path);
end;

function Near(A, B: Double; Tol: Double = 1e-3): Boolean;
begin
  Result := Abs(A - B) <= Tol;
end;

procedure TestLayoutCursive;
var
  R: TFileFontRasterizer;
  Box: TTxBoxRasterizer;
  M: TTxModel;
  Fl, F0: TTxFlow;
  S: TTxStyle;
  Adj: TTxGlyphAdjArray;
  Ch: TTxStrArray;
  Tf: TTxFont;
  K: TOtKern;
begin
  if SynthFont = '' then
  begin
    WriteLn('SKIP: layout with cursive attachment (no synthetic font)');
    Exit;
  end;
  R := TFileFontRasterizer.Create;
  R.Path := SynthFont;
  Box := TTxBoxRasterizer.Create;
  try
    Tf.Family := 'Arial';
    Tf.Bold := False;
    Tf.Italic := False;
    Tf.Size := 100;
    SetLength(Ch, 2);
    Ch[0] := 'c';
    Ch[1] := 'd';
    (* HarfBuzz: c's exit (450, -60) meets d's entry (20, -10) *)
    Check(R.FontPositions(Tf, Ch, '', Adj) and Near(Adj[0].DAdv, -3) and Near(Adj[1].DX, -2) and
      Near(Adj[1].DAdv, -2) and Near(Adj[1].DY, -5) and Near(Adj[0].DY, 0), 'rasterizer: cursive attachment in pixels');
    S := DefaultTxStyle;
    S.Family := 'Arial';
    S.Size := 100;
    M := NewPointTextModel('cdc', S, 0, 0);
    try
      F0 := LayoutText(M, Box, 1);
      Fl := LayoutText(M, R, 1);
      try
        Check(Near(Fl.Glyphs[1].X, F0.Glyphs[1].X - 3) and Near(Fl.Glyphs[1].OffX, -2) and
          Near(Fl.Glyphs[1].OffY, -5), 'layout: cursive advances and placements');
      finally
        Fl.Free;
        F0.Free;
      end;
    finally
      M.Free;
    end;
  finally
    R.Free;
    Box.Free;
  end;
  (* the pair kerning stays the 'kern' feature's alone *)
  K := TOtKern.Create;
  try
    K.LoadFont(ReadBytes(SynthFont));
    K.Features := OtAllGposFeatures;
    Check(K.CharKern(Ord('c'), Ord('d')) = 0, 'pair kerning: cursive attachment is not kerning');
  finally
    K.Free;
  end;
end;

(* ====================================================================== *)
(* 3. horizontal / vertical scale                                          *)
(* ====================================================================== *)

(* the text's coverage cropped to its ink *)
function InkCrop(R: TRaster; out W, H: Integer): TRaster;
var
  X, Y, X0, Y0, X1, Y1: Integer;
begin
  X0 := MaxInt; Y0 := MaxInt; X1 := -1; Y1 := -1;
  for Y := 0 to R.Height - 1 do
    for X := 0 to R.Width - 1 do
      if R.PixelPtr(X, Y)^.A > 0 then
      begin
        X0 := Min(X0, X); Y0 := Min(Y0, Y); X1 := Max(X1, X); Y1 := Max(Y1, Y);
      end;
  W := Max(0, X1 - X0 + 1);
  H := Max(0, Y1 - Y0 + 1);
  Result := TRaster.Create(Max(1, W), Max(1, H));
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      Result.PixelPtr(X, Y)^ := R.PixelPtr(X0 + X, Y0 + Y)^;
end;

function RenderStyled(const Txt: string; Size, HS, VS: Single): TRaster;
var
  M: TTxModel;
  S: TTxStyle;
  Box: TTxBoxRasterizer;
  L, T: Integer;
begin
  S := DefaultTxStyle;
  S.Family := 'Arial';
  S.Size := Size;
  S.HScale := HS;
  S.VScale := VS;
  M := NewPointTextModel(Txt, S, 20, 120);
  Box := TTxBoxRasterizer.Create;
  try
    Result := RenderTextModel(M, Box, L, T);
  finally
    Box.Free;
    M.Free;
  end;
end;

procedure TestScaleDrawing;
var
  A, B, CA, CB: TRaster;
  WA, HA, WB, HB, X, Y, D, MaxD: Integer;
begin
  (* 20 px at 200 % height is drawn as 40 px at 50 % width: the glyphs
     drawn at the larger size, not a 20 px bitmap magnified *)
  A := RenderStyled('HIH', 40, 0.5, 1);
  B := RenderStyled('HIH', 20, 1, 2);
  CA := InkCrop(A, WA, HA);
  CB := InkCrop(B, WB, HB);
  try
    MaxD := 0;
    if (WA = WB) and (HA = HB) then
      for Y := 0 to HA - 1 do
        for X := 0 to WA - 1 do
        begin
          D := Abs(CA.PixelPtr(X, Y)^.A - CB.PixelPtr(X, Y)^.A);
          if D > MaxD then MaxD := D;
        end
    else MaxD := 999;
    Check(MaxD <= 2, Format('scale: 20 px x 2 high = 40 px x 0.5 wide (%dx%d, %dx%d, max %d)', [WA, HA, WB, HB, MaxD]));
  finally
    A.Free; B.Free; CA.Free; CB.Free;
  end;
end;

(* ====================================================================== *)
(* 4. vertical distortion                                                  *)
(* ====================================================================== *)

procedure TestVDist;
var
  U, V, U1, V1, U2, V2, X, Y, WX, WY, BX, BY: Double;
  W: TTxWarp;
  I, J, Bad: Integer;
begin
  U := 0.7;
  V := -0.4;
  TxVDistMap(0, U, V);
  Check(Near(U, 0.7, 1e-12) and Near(V, -0.4, 1e-12), 'vdist: none is the identity');
  (* 50 %: the top edge narrower, the bottom wider, the height foreshortened
     (Photoshop's vdistort.psd fit: A 0.889, C -0.488, Q 0.442) *)
  U1 := 1; V1 := -1; TxVDistMap(0.5, U1, V1);
  U2 := 1; V2 := 1; TxVDistMap(0.5, U2, V2);
  Check((U1 < 0.62) and (U1 > 0.57) and (U2 > 1.7) and (U2 < 1.77), Format('vdist 50 %%: top %.3f, bottom %.3f wide', [U1, U2]));
  Check((V2 - V1 > 1.1) and (V2 - V1 < 1.25), Format('vdist 50 %%: height %.3f of 2', [V2 - V1]));
  U := 0; V := 0; TxVDistMap(0.5, U, V);
  Check(Near(U, 0) and Near(V, 0), 'vdist: the centre stays');
  (* negative: the same upside down *)
  U := 1; V := 1; TxVDistMap(-0.5, U, V);
  Check(Near(U, U1, 1e-9) and Near(V, -V1, 1e-9), 'vdist -50 %: the bottom narrower');
  (* 100 % and points beyond the box stay finite *)
  U := 1; V := 3; TxVDistMap(1, U, V);
  Check(not IsNan(U) and not IsInfinite(U) and (Abs(U) < 10) and (Abs(V) < 20), 'vdist 100 %: finite');
  (* the warp of an Arc 30 % with it is undone by TxUnwarpPoint *)
  W.Style := twArc;
  W.Bend := 0.3;
  W.HDist := 0;
  W.VDist := 0.5;
  W.Vertical := False;
  W.L := 50; W.T := 96; W.R := 182; W.B := 127.6;
  Bad := 0;
  for I := 0 to 6 do
    for J := 0 to 4 do
    begin
      X := W.L + (W.R - W.L) * I / 6;
      Y := W.T + (W.B - W.T) * J / 4;
      TxWarpPoint(W, X, Y, WX, WY);
      BX := (W.L + W.R) / 2;
      BY := (W.T + W.B) / 2;
      if not TxUnwarpPoint(W, WX, WY, BX, BY) or not Near(BX, X, 0.05) or not Near(BY, Y, 0.05) then
      begin
        Inc(Bad);
        WriteLn(Format('  %.2f,%.2f -> %.2f,%.2f -> %.2f,%.2f', [X, Y, WX, WY, BX, BY]));
      end;
    end;
  Check(Bad = 0, 'vdist: the warp is undone within 0.05 px (' + IntToStr(Bad) + ' of 35 off)');
end;

begin
  Passed := 0;
  Failed := 0;
  TestsDir := GetEnvironmentVariable('FMX_TESTS_DIR');
  if TestsDir = '' then TestsDir := ExtractFilePath(ParamStr(0));
  TestsDir := IncludeTrailingPathDelimiter(TestsDir);
  OutDir := GetEnvironmentVariable('FMX_TEST_OUT');
  if OutDir = '' then OutDir := '/tmp/fxt_text12/';
  OutDir := IncludeTrailingPathDelimiter(OutDir);
  ForceDirectories(OutDir);
  TestAttachHarfBuzz;
  TestLayoutCursive;
  TestScaleDrawing;
  TestVDist;
  WriteLn('TestText12: ', Passed, ' passed, ', Failed, ' failed');
  if Failed > 0 then Halt(1);
end.
