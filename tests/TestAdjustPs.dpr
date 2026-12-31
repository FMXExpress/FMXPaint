program TestAdjustPs;

(*
  FMXPaint - Curves and Brightness/Contrast as Photoshop computes them
  (ImgAdjustPs; the formulas are in its header).

  - the natural spline against values computed by hand, the flat ends,
    two-point lines and the 15-bit rounding of the 8-bit table;
  - curve tables against Photoshop's own rendering of curves_rgb.psd
    (psd-tools test files: values read from the merged image);
  - channel curve then composite curve;
  - 16 bits: the spline at every 16-bit value;
  - Brightness/Contrast legacy against brightnesscontrast_legacy_rgb.psd
    (contrast 57) and brightnesscontrast_legacy_grayscale.psd (contrast
    -26), the modern form against brightnesscontrast_rgb.psd (within the
    approximation), the destructive command = the layer, 8 and 16 bits;
  - the 16-bit table cache: a change of the form, brightness or a curve
    point never brings back a table built for other settings;
  - files: .fxp payload, JSON settings and PSD ('brit' + 'CgEd', the
    curves mapping form) keep the settings; greyscale curves.

  Prints "TestAdjustPs: N passed, M failed".
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgTone, ImgFilters, ImgAdjust, ImgAdjustPs, ImgHiBit,
  ImgLayers, ImgLayersHi, ImgMacro, ImgAdjustCmd, ImgPsd, ImgPsdLayers, ImgFile;

var
  Passed, Failed: Integer;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then
    Inc(Passed)
  else
  begin
    Inc(Failed);
    WriteLn('FAIL ', Msg);
  end;
end;

function Pts(const V: array of Integer): TCurvePoints;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(V) div 2);
  for I := 0 to High(Result) do
  begin
    Result[I].X := V[I * 2];
    Result[I].Y := V[I * 2 + 1];
  end;
end;

(* Photoshop stores (output, input): the corpus lists are given that way *)
function PsPts(const V: array of Integer): TCurvePoints;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(V) div 2);
  for I := 0 to High(Result) do
  begin
    Result[I].Y := V[I * 2];
    Result[I].X := V[I * 2 + 1];
  end;
end;

(* the table entries In[i] -> Out[i] read from Photoshop's merged image *)
procedure CheckTable(const L: TToneLut; const InOut: array of Integer; Tol: Integer; const Name: string);
var
  I, Bad, Worst: Integer;
begin
  Bad := 0;
  Worst := 0;
  for I := 0 to Length(InOut) div 2 - 1 do
    if Abs(L[InOut[I * 2]] - InOut[I * 2 + 1]) > Tol then
    begin
      Inc(Bad);
      Worst := Max(Worst, Abs(L[InOut[I * 2]] - InOut[I * 2 + 1]));
    end;
  Check(Bad = 0, Format('%s: %d of %d entries differ from Photoshop by more than %d (worst %d)',
    [Name, Bad, Length(InOut) div 2, Tol, Worst]));
end;

procedure TestSpline;
var
  S: TPsSpline;
  L: TToneLut;
begin
  (* (0,0) (100,150) (200,200): M1 = -0.015, so at 50 and 150 the cubic
     term adds 0.375 * 0.015 * 100^2 / 6 = 9.375 to the chords *)
  PsSplinePrepare(Pts([0, 0, 100, 150, 200, 200]), S);
  Check(Abs(PsSplineEval(S, 50) - 84.375) < 1E-9, 'natural spline at 50 = 84.375');
  Check(Abs(PsSplineEval(S, 150) - 184.375) < 1E-9, 'natural spline at 150 = 184.375');
  Check(Abs(PsSplineEval(S, 100) - 150) < 1E-9, 'the spline passes through the points');
  Check(Abs(PsSplineEval(S, 230) - 200) < 1E-9, 'flat right of the last point');
  (* unsorted input, a later point at the same x wins *)
  PsSplinePrepare(Pts([200, 200, 0, 0, 100, 7, 100, 150]), S);
  Check(Abs(PsSplineEval(S, 50) - 84.375) < 1E-9, 'points sorted, the later of two at one x wins');
  (* five points: the second derivatives solve the tridiagonal system *)
  PsSplinePrepare(Pts([0, 0, 64, 32, 128, 128, 192, 224, 255, 255]), S);
  Check(Abs(PsSplineEval(S, 64) - 32) + Abs(PsSplineEval(S, 192) - 224) < 1E-9, 'five points: through the points');
  Check(Abs(S.M[0]) + Abs(S.M[4]) < 1E-12, 'natural: no curvature at the ends');
  (* two points: a straight line, flat beyond *)
  PsCurveLut(Pts([0, 0, 200, 255]), L);
  Check((L[60] = 76) and (L[20] = 26), 'two points: 76.5 -> 76 and 25.5 -> 26 (15-bit rounding, as Photoshop)');
  Check((L[200] = 255) and (L[250] = 255) and (L[100] = 128), 'two points: the line, flat after the last point');
  Check((PsRound15(84.375) = 84) and (PsRound15(-3) = 0) and (PsRound15(300) = 255), 'PsRound15');
  PsCurveLut(Pts([49, 60, 255, 255]), L);
  Check((L[0] = 60) and (L[49] = 60), 'flat left of the first point');
  (* ImgTone's curve is Photoshop's now *)
  BuildCurveLut(Pts([0, 0, 100, 150, 200, 200]), L);
  Check((L[50] = 84) and (L[150] = 184), 'ImgTone.BuildCurveLut uses the natural spline');
  Check(Abs(EvalCurve(Pts([0, 0, 100, 150, 200, 200]), 150) - 184.375) < 1E-4, 'ImgTone.EvalCurve uses the natural spline');
end;

procedure TestCurvesCorpus;
var
  L: TToneLut;
  S: TCurveSet;
  T: TToneLuts;
begin
  (* curves_rgb.psd, 'Curves 3' (no composite curve): red and blue *)
  PsCurveLut(PsPts([0, 0, 70, 96, 169, 151, 255, 255]), L);
  CheckTable(L, [50, 22, 96, 70, 100, 76, 150, 167, 151, 169, 200, 225], 0, 'curves_rgb Curves 3 red');
  (* the blue curve overshoots far above its points (229 at 128) *)
  PsCurveLut(PsPts([0, 78, 115, 91, 133, 182, 255, 255]), L);
  CheckTable(L, [60, 0, 80, 19, 100, 172, 120, 227, 128, 229, 160, 173, 200, 131, 240, 211], 0,
    'curves_rgb Curves 3 blue (overshoot, clamped)');
  (* 'Curves 4': composite (0,0)-(200,255) after a red curve that dips to 0 *)
  CurveSetReset(S);
  S.Points[tcMaster] := PsPts([0, 0, 255, 200]);
  S.Points[tcRed] := PsPts([60, 49, 218, 94, 0, 102, 229, 185, 36, 195]);
  CurveSetToLuts(S, T);
  CheckTable(T.R, [0, 76, 20, 76, 40, 76, 96, 212, 150, 121, 230, 46], 0,
    'curves_rgb Curves 4 red: channel curve, then composite');
  (* 'Curves 1': composite and red (every entry of the file matches) *)
  CurveSetReset(S);
  S.Points[tcMaster] := PsPts([0, 0, 37, 49, 118, 95, 232, 197, 255, 255]);
  S.Points[tcRed] := PsPts([0, 11, 34, 33, 255, 238]);
  CurveSetToLuts(S, T);
  CheckTable(T.R, [0, 0, 32, 19, 64, 86, 96, 155, 128, 198, 160, 225, 192, 241, 224, 251], 0,
    'curves_rgb Curves 1 red');
end;

procedure TestCurves16;
var
  S: TCurveSet;
  L: THiLuts;
  L8: TToneLuts;
  I, Worst: Integer;
begin
  CurveSetReset(S);
  S.Points[tcMaster] := Pts([0, 0, 100, 150, 200, 200]);
  HiCurveSetToLuts(S, L);
  Check(Abs(L.R[50 * 257] - 84.375 * 257) <= 0.5, '16 bits: the spline at the 16-bit value (50 * 257)');
  Check(Abs(L.R[50 * 257 + 128] - PsCurveEval(S.Points[tcMaster], (50 * 257 + 128) / 257) * 257) <= 0.5,
    '16 bits: between the 8-bit steps, evaluated, not interpolated from a table');
  CurveSetToLuts(S, L8);
  Worst := 0;
  for I := 0 to 255 do Worst := Max(Worst, Abs(Round(L.R[I * 257] / 257) - L8.R[I]));
  Check(Worst <= 1, Format('16 bits and 8 bits agree (worst %d)', [Worst]));
end;

procedure TestBCLegacy;
var
  L: TToneLut;
  P: TAdjustParams;
  R, R2: TRaster;
  I, Worst: Integer;
  F: Double;
begin
  (* brightnesscontrast_legacy_rgb.psd: brightness 20, contrast 57 *)
  PsBCLegacyLut(20, 57, L);
  CheckTable(L, [40, 0, 53, 2, 54, 4, 60, 18, 74, 50, 96, 101, 100, 111, 107, 127, 128, 176,
    150, 227, 160, 250, 161, 252, 162, 255, 200, 255], 0, 'legacy B/C (20, 57) = Photoshop');
  (* brightnesscontrast_legacy_grayscale.psd: brightness -23, contrast -26 *)
  PsBCLegacyLut(-23, -26, L);
  CheckTable(L, [3, 12, 10, 17, 50, 47, 100, 84, 127, 104, 150, 121, 201, 159, 238, 186, 255, 199], 0,
    'legacy B/C (-23, -26) = Photoshop');
  PsBCLegacyLut(0, 0, L);
  Worst := 0;
  for I := 0 to 255 do Worst := Max(Worst, Abs(L[I] - I));
  Check(Worst = 0, 'legacy B/C (0, 0) is the identity');
  PsBCLegacyLut(10, 100, L);
  Check((L[116] = 0) and (L[118] = 255), 'contrast 100: a threshold at 127 - brightness');
  (* the destructive command is the layer's formula, 8 bits *)
  R := TRaster.Create(256, 1);
  R2 := TRaster.Create(256, 1);
  try
    for I := 0 to 255 do R[I, 0] := MakePixel(I, 255 - I, (I * 7) and 255, 255);
    R2.Assign(R);
    ApplyFilter(FindFilter('Brightness/Contrast'), R, nil, 0, 0, [20, 57], clBlackPx);
    P := AdjustDefaults(akBrightContrast);
    P.Brightness := 20;
    P.Contrast := 57;
    ApplyAdjustParams(R2, P);
    Worst := 0;
    PsBCLegacyLut(20, 57, L);
    for I := 0 to 255 do
      Worst := Max(Worst, Max(Abs(R[I, 0].R - L[I]), Abs(R2[I, 0].R - L[I])));
    Check(Worst = 0, 'Brightness/Contrast command and layer = Photoshop''s legacy table');
  finally
    R.Free;
    R2.Free;
  end;
  (* 16 bits: the continuous form within the 8-bit rounding *)
  Worst := 0;
  PsBCLegacyLut(20, 57, L);
  for I := 0 to 255 do
  begin
    F := PsBCLegacyF(20, 57, I);
    Worst := Max(Worst, Abs(Round(F) - L[I]));
  end;
  Check(Worst <= 1, 'legacy B/C: continuous form = table within 1');
end;

procedure TestBCModern;
const
  (* brightnesscontrast_rgb.psd: inputs 0, 16, ..., 240 for each layer *)
  B: array[0..3] of Integer = (150, 23, -31, -95);
  C: array[0..3] of Integer = (-21, 70, 47, -50);
  T: array[0..3, 0..15] of Integer = (
    (0, 46, 87, 124, 158, 188, 210, 226, 236, 243, 248, 251, 252, 254, 254, 255),
    (0, 10, 23, 39, 57, 79, 103, 130, 157, 180, 200, 216, 229, 239, 247, 252),
    (0, 9, 19, 30, 42, 54, 68, 83, 99, 116, 134, 153, 171, 190, 209, 230),
    (0, 12, 23, 34, 45, 55, 65, 74, 82, 91, 100, 109, 119, 129, 144, 170));
var
  K, I, Worst: Integer;
  L, LL: TToneLut;
  SM, SL: Double;
begin
  for K := 0 to 3 do
  begin
    PsBCModernLut(B[K], C[K], L);
    PsBCLegacyLut(EnsureRange(B[K], -100, 100), C[K], LL);
    Worst := 0;
    SM := 0;
    SL := 0;
    for I := 0 to 15 do
    begin
      Worst := Max(Worst, Abs(L[I * 16] - T[K][I]));
      SM := SM + Sqr(L[I * 16] - T[K][I]);
      SL := SL + Sqr(LL[I * 16] - T[K][I]);
    end;
    Check(Worst <= 12, Format('modern B/C (%d, %d) within the approximation (worst %d)', [B[K], C[K], Worst]));
    Check(SM * 25 < SL, Format('modern B/C (%d, %d): far nearer than the legacy formula (rms %.1f vs %.1f)',
      [B[K], C[K], Sqrt(SM / 16), Sqrt(SL / 16)]));
    Check((L[0] = 0) and (L[255] = 255), 'modern B/C keeps black and white');
  end;
  Worst := 0;
  PsBCModernLut(0, 0, L);
  for I := 0 to 255 do Worst := Max(Worst, Abs(L[I] - I));
  Check(Worst = 0, 'modern B/C (0, 0) is the identity');
end;

(* a 16-bit document: background ramp, one adjustment layer *)
function Doc16(const P: TAdjustParams; out A: TAdjustmentObject): TImgDocument;
var
  X, Y: Integer;
begin
  Result := TImgDocument.Create(64, 4, clWhitePx);
  for Y := 0 to 3 do
    for X := 0 to 63 do
      Result[0].Raster[X, Y] := MakePixel(X * 4, 255 - X * 4, (X * 9) and 255, 255);
  Result.ActiveIndex := 0;
  A := AddAdjustmentLayer(Result, P);
  HiSetDocumentDepth(Result, 16);
end;

function Same16(A, B: TRaster16): Boolean;
begin
  Result := (A.Width = B.Width) and (A.Height = B.Height) and
    ((A.Width * A.Height = 0) or CompareMem(@A.Data[0], @B.Data[0], A.Width * A.Height * SizeOf(TPixel16)));
end;

procedure TestCache;
var
  D, D2: TImgDocument;
  A: TAdjustmentObject;
  P: TAdjustParams;
  R1, R2, R3: TRaster16;
  Step: Integer;
  Ok: Boolean;
begin
  R1 := TRaster16.Create(0, 0);
  R2 := TRaster16.Create(0, 0);
  R3 := TRaster16.Create(0, 0);
  try
    for Step := 0 to 3 do
    begin
      P := AdjustDefaults(akBrightContrast);
      P.Brightness := 30;
      P.Contrast := 20;
      if Step = 3 then P := AdjustDefaults(akCurves);
      D := Doc16(P, A);
      HiLayersRender(D, R1, IntRect(0, 0, 64, 4));
      case Step of
        0: P.BcModern := True;          (* the form only *)
        1: P.Brightness := 31;          (* one level *)
        2: P.Contrast := -20;
        3: P.Curves.Points[tcMaster] := Pts([0, 0, 120, 150, 255, 255]);
      end;
      A.Params := P;
      HiLayersRender(D, R2, IntRect(0, 0, 64, 4));
      HiLayersFlushCaches;
      D2 := D.Clone;
      HiLayersRender(D2, R3, IntRect(0, 0, 64, 4));
      D2.Free;
      Ok := not Same16(R1, R2) and Same16(R2, R3);
      Check(Ok, Format('16-bit table cache: step %d follows the change of the settings', [Step]));
      D.Free;
    end;
    (* 16 bits: the B/C layer follows the continuous formula *)
    P := AdjustDefaults(akBrightContrast);
    P.Brightness := 20;
    P.Contrast := 57;
    D := Doc16(P, A);
    HiLayersRender(D, R1, IntRect(0, 0, 64, 4));
    (* comp15: <= 2 - the composite lies on Photoshop's 15-bit grid *)
    Check(Abs(R1[25, 0].R - PsBCLegacyF(20, 57, 100) * 257) <= 2,
      '16-bit B/C layer = the legacy formula at the 16-bit value');
    D.Free;
  finally
    R1.Free;
    R2.Free;
    R3.Free;
  end;
end;

function PsCurveLut8(const P: TCurvePoints; X: Integer): Integer;
var
  L: TToneLut;
begin
  PsCurveLut(P, L);
  Result := L[X];
end;

procedure TestFiles;
var
  P, Q: TAdjustParams;
  B, Blk: TBytes;
  Key: string;
  Exact: Boolean;
  Map: array[0..255] of Byte;
  I: Integer;
  L: TToneLut;
  D, D2: TImgDocument;
  A: TAdjustmentObject;
  S: TMemoryStream;
  Found: Boolean;
begin
  (* .fxp payload *)
  P := AdjustDefaults(akBrightContrast);
  P.Brightness := 140;
  P.Contrast := -45;
  P.BcModern := True;
  B := AdjustParamsToBytes(P);
  Check(AdjustParamsFromBytes(B, 0, Length(B), Q) and Q.BcModern and (Q.Brightness = 140) and (Q.Contrast = -45),
    '.fxp payload keeps the modern form and its ranges');
  P.BcModern := False;
  P.Brightness := 40;
  B := AdjustParamsToBytes(P);
  Check(AdjustParamsFromBytes(B, 0, Length(B), Q) and not Q.BcModern and (Q.Brightness = 40),
    '.fxp payload: legacy');
  (* JSON *)
  P.BcModern := True;
  P.Brightness := -120;
  P.Contrast := 90;
  Q := AdjustParamsFromJson(AdjustParamsToJson(P));
  Check(AdjustParamsEqual(P, Q), 'JSON round trip, modern');
  P.BcModern := False;
  P.Brightness := -60;
  Q := AdjustParamsFromJson(AdjustParamsToJson(P));
  Check(AdjustParamsEqual(P, Q) and (Pos('"use_legacy":true', StringReplace(AdjustParamsToJson(P), ' ', '', [rfReplaceAll])) > 0),
    'JSON round trip, legacy ("use_legacy": true)');
  Q := AdjustParamsFromJson('{"kind":"brightness-contrast","brightness":10}');
  Check(not Q.BcModern, 'JSON default: legacy');
  try
    AdjustParamsFromJson('{"kind":"brightness-contrast","brightness":130}');
    Check(False, 'JSON: legacy brightness 130 is rejected');
  except
    on E: EMacroError do Check(True, '');
  end;
  Q := AdjustParamsFromJson('{"kind":"brightness-contrast","brightness":130,"use_legacy":false}');
  Check(Q.BcModern and (Q.Brightness = 130), 'JSON: modern brightness 130');
  (* PSD: 'brit' + 'CgEd' *)
  Check(PsdWriteAdjustment(P, Key, Blk) and (Key = 'brit'), 'PSD: legacy writes brit');
  Check(not PsdWriteAdjustmentExtra(P, Key, Blk), 'PSD: legacy writes no CgEd');
  P.BcModern := True;
  P.Brightness := 150;
  P.Contrast := -21;
  Check(PsdWriteAdjustmentExtra(P, Key, Blk) and (Key = 'CgEd') and (Length(Blk) = 132), 'PSD: modern writes CgEd');
  Check(PsdReadAdjustment('CgEd', Blk, 0, Length(Blk), Q, Exact) and Q.BcModern and (Q.Brightness = 150) and
    (Q.Contrast = -21) and Exact, 'PSD: CgEd read back (modern, brightness 150)');
  Blk := PsBCDescriptorBlock(20, 57, True);
  Check(PsdReadAdjustment('CgEd', Blk, 0, Length(Blk), Q, Exact) and not Q.BcModern and (Q.Brightness = 20),
    'PSD: CgEd with useLegacy');
  (* a whole PSD file *)
  D := Doc16(P, A);
  D2 := nil;
  S := TMemoryStream.Create;
  try
    SavePsdToStream(D, S);
    S.Position := 0;
    D2 := LoadPsdFromStream(S);
    Found := False;
    for I := 0 to D2.Count - 1 do
      if D2[I] is TAdjustmentObject then
      begin
        Q := TAdjustmentObject(D2[I]).Params;
        Found := (Q.Kind = akBrightContrast) and Q.BcModern and (Q.Brightness = 150) and (Q.Contrast = -21);
      end;
    Check(Found, 'PSD file round trip keeps the modern form');
  finally
    S.Free;
    D.Free;
    D2.Free;
  end;
  (* the curves mapping form: u8 1, u16 1, u32 mask, 256 bytes per channel *)
  for I := 0 to 255 do Map[I] := (I * I) div 255;
  SetLength(Blk, 7 + 256);
  Blk[0] := 1; Blk[1] := 0; Blk[2] := 1;
  Blk[3] := 0; Blk[4] := 0; Blk[5] := 0; Blk[6] := 1;
  for I := 0 to 255 do Blk[7 + I] := Map[I];
  Check(PsdReadAdjustment('curv', Blk, 0, Length(Blk), Q, Exact) and (Q.Kind = akCurves) and
    (Length(Q.Curves.Points[tcMaster]) = 256), 'PSD: a curves mapping is read (256 points)');
  BuildCurveLut(Q.Curves.Points[tcMaster], L);
  Found := True;
  for I := 0 to 255 do if L[I] <> Map[I] then Found := False;
  Check(Found, 'the mapping''s table is given back exactly');
  Check(PsdWriteAdjustment(Q, Key, B) and (Key = 'curv') and (B[0] = 1), 'a 256-point curve is written as a mapping');
  Found := PsdReadAdjustment('curv', B, 0, Length(B), P, Exact);
  BuildCurveLut(P.Curves.Points[tcMaster], L);
  for I := 0 to 255 do if L[I] <> Map[I] then Found := False;
  for I := 0 to 255 do
    if PsCurveLut8(P.Curves.Points[tcRed], I) <> I then Found := False;
  Check(Found, 'the mapping round trip (composite kept, channels identity)');
  (* greyscale files: the grey channel's curve (id 1) is the composite *)
  P := AdjustDefaults(akCurves);
  P.Curves.Points[tcRed] := PsPts([0, 0, 147, 184, 255, 255]);
  PsdGrayChannelToMaster(P);
  Check((Length(P.Curves.Points[tcMaster]) = 3) and CurveIsIdentity(P.Curves.Points[tcRed]),
    'greyscale: the grey curve becomes the composite');
end;


begin
  Passed := 0;
  Failed := 0;
  TestSpline;
  TestCurvesCorpus;
  TestCurves16;
  TestBCLegacy;
  TestBCModern;
  TestCache;
  TestFiles;
  WriteLn(Format('TestAdjustPs: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
