program TestAdjExact;

(*
  FMXPaint - adjustment layers against Photoshop's own results
  (adjexact workstream; the formulas are in the headers of ImgAdjustMore
  and ImgHueSat).

  - Selective Color: Photoshop's selectivecolor_rgb.psd (relative,
    absolute, then relative -100..100 on white) gives 255 -> 234 on every
    channel, through 70,59,49; the relative / absolute forms, the range
    weights (whites, neutrals, blacks, the hue ranges) and their limits;
  - Vibrance: the four colours of smart-complex-four-10.psd (vibrance +25)
    within a level (comp16: the colours under the layer as the round 15
    compositor gives them, exact elsewhere); grey and fully saturated
    colours stay; a boost lowers the smaller channels (comp16: Photoshop
    moves the largest channel a little and the hue too - Patchy's
    Photoshop 2026 table: 85,85,119 -> 55,55,124 and 17,68,204 ->
    3,66,204 at +100 - so neither is held any more; TestComp16 checks
    that table); dull skin colours move less than dull blues; a
    reduction and the Saturation slider (-100: grey; comp12: Patchy's
    model); 8 and 16 bits agree;
  - Vibrance round trips: JSON (adjust.add / adjust.get), the .fxp
    payload and a whole .fxp document, a PSD 'vibA' block (read back as a
    live layer, also without this program's 'FMXv' key, as Photoshop
    writes it) and a whole PSD document;
  - Hue/Saturation colorize: the saturation goes through q(s) / 255
    (45 -> 0.447);
  - Photo Filter: a colour stored as Lab (Photoshop's colour record,
    space 7) is read and exact;
  - with PSD_CORPUS / FMX_PSD_CORPUS set: selectivecolor_rgb.psd and the
    Vibrance file composite as Photoshop's merged image says.

  Prints "TestAdjExact: N passed, M failed".
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgHiBit, ImgAdjust, ImgAdjustMore, ImgHueSat, ImgLayers,
  ImgJson, ImgMacro, ImgAdjustCmd, ImgPsd, ImgPsdLayers, ImgPsdAdjMore, ImgPsdDesc, ImgFile;

var
  Passed, Failed: Integer;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then Inc(Passed)
  else
  begin
    Inc(Failed);
    WriteLn('FAIL: ', Msg);
  end;
end;

function PxStr(const P: TPixel): string;
begin
  Result := Format('%d,%d,%d', [P.R, P.G, P.B]);
end;

function Apply8(K: TAdjustKind; const M: TAdjustMore; R, G, B: Byte): TPixel;
var
  T: TRaster;
  MK: TMoreKind;
begin
  T := TRaster.Create(1, 1);
  try
    T[0, 0] := MakePixel(R, G, B, 255);
    AdjustMoreKindOf(K, MK);
    MoreApply8(MK, M, T);
    Result := T[0, 0];
  finally
    T.Free;
  end;
end;

function Is3(const P: TPixel; R, G, B: Integer): Boolean;
begin
  Result := (P.R = R) and (P.G = G) and (P.B = B);
end;

(* ---------------------------------------------------------------------- *)

procedure SetRow(var M: TAdjustMore; I, C, Mg, Y, K: Integer);
begin
  M.Sel[I][0] := C;
  M.Sel[I][1] := Mg;
  M.Sel[I][2] := Y;
  M.Sel[I][3] := K;
end;

procedure TestSelective;
var
  P: TAdjustParams;
  M1, M2, M3, M: TAdjustMore;
  Px: TPixel;
begin
  (* the three layers of selectivecolor_rgb.psd, rows: reds, yellows,
     greens, cyans, blues, magentas, whites, neutrals, blacks *)
  P := AdjustDefaults(akSelectiveColor);
  M1 := P.More;
  SetRow(M1, 0, -50, -47, -44, -41); SetRow(M1, 1, -38, -35, -32, -29); SetRow(M1, 2, -26, -23, -20, -17);
  SetRow(M1, 3, -14, -11, -8, -5); SetRow(M1, 4, -2, 1, 4, 7); SetRow(M1, 5, 10, 13, 16, 19);
  SetRow(M1, 6, 22, 25, 28, 31); SetRow(M1, 7, 34, 37, 40, 43); SetRow(M1, 8, 46, 49, 52, 55);
  M1.SelAbsolute := False;
  M2 := P.More;
  SetRow(M2, 0, -45, -42, -39, -36); SetRow(M2, 1, -33, -30, -27, -24); SetRow(M2, 2, -21, -18, -15, -12);
  SetRow(M2, 3, -9, -6, -3, 0); SetRow(M2, 4, 3, 6, 9, 12); SetRow(M2, 5, 15, 18, 21, 24);
  SetRow(M2, 6, 27, 30, 33, 36); SetRow(M2, 7, 39, 42, 45, 48); SetRow(M2, 8, 51, 54, 57, 60);
  M2.SelAbsolute := True;
  M3 := P.More;
  SetRow(M3, 0, 100, 100, 100, 100); SetRow(M3, 1, 100, 100, 96, 87); SetRow(M3, 2, 78, 69, 60, 51);
  SetRow(M3, 3, 42, 33, 24, 15); SetRow(M3, 4, 6, -3, -12, -21); SetRow(M3, 5, -30, -39, -48, -57);
  SetRow(M3, 6, -66, -75, -84, -93); SetRow(M3, 7, -100, -100, -100, -100); SetRow(M3, 8, -100, -100, -100, -100);
  M3.SelAbsolute := False;
  Px := Apply8(akSelectiveColor, M1, 255, 255, 255);
  Check(Is3(Px, 255, 255, 255), 'Selective Color: relative leaves pure white (no ink): ' + PxStr(Px));
  Px := Apply8(akSelectiveColor, M2, Px.R, Px.G, Px.B);
  Check(Is3(Px, 70, 59, 49), 'Selective Color: absolute whites 27/30/33/36 on white: ' + PxStr(Px) + ', expected 70,59,49');
  Px := Apply8(akSelectiveColor, M3, Px.R, Px.G, Px.B);
  Check(Is3(Px, 234, 234, 234), 'Selective Color: Photoshop''s 234,234,234 (selectivecolor_rgb.psd): ' + PxStr(Px));
  (* single settings worked by hand: d = (-1 - a) k - a *)
  M := P.More;
  SetRow(M, 0, 50, 0, 0, 0); (* reds: +50% cyan, absolute *)
  M.SelAbsolute := True;
  Px := Apply8(akSelectiveColor, M, 255, 0, 0);
  Check(Is3(Px, 128, 0, 0), 'Selective Color: absolute +50% cyan on pure red halves R: ' + PxStr(Px));
  M.SelAbsolute := False;
  Px := Apply8(akSelectiveColor, M, 255, 0, 0);
  Check(Is3(Px, 255, 0, 0), 'Selective Color: relative cyan on pure red (no cyan there) does nothing: ' + PxStr(Px));
  Px := Apply8(akSelectiveColor, M, 255, 51, 51);
  Check(Is3(Px, 255, 51, 51), 'Selective Color: relative cyan where R = 255 does nothing: ' + PxStr(Px));
  M := P.More;
  SetRow(M, 8, 0, 0, 0, -100); (* blacks: -100% black, relative *)
  Px := Apply8(akSelectiveColor, M, 0, 0, 0);
  Check(Is3(Px, 255, 255, 255), 'Selective Color: blacks -100% black lifts black to white: ' + PxStr(Px));
  Px := Apply8(akSelectiveColor, M, 200, 200, 200);
  Check(Is3(Px, 200, 200, 200), 'Selective Color: blacks leave light greys: ' + PxStr(Px));
  M := P.More;
  SetRow(M, 7, 0, 0, 0, 100); (* neutrals +100% black, absolute *)
  M.SelAbsolute := True;
  Px := Apply8(akSelectiveColor, M, 128, 128, 128);
  Check(Px.R <= 1, 'Selective Color: neutrals +100% black on mid grey gives black: ' + PxStr(Px));
  Px := Apply8(akSelectiveColor, M, 255, 255, 255);
  Check(Is3(Px, 255, 255, 255), 'Selective Color: neutrals do not touch white: ' + PxStr(Px));
end;

(* ---------------------------------------------------------------------- *)

procedure TestVibrance;
const
  (* smart-complex-four-10.psd: the colour below the Vibrance layer and
     Photoshop's merged image (vibrance +25). comp16: the inputs are the
     round 15 compositor's (135,105,108 / 206,88,120 / 215,91,120 were
     the older compositor's, a level off) *)
  Ins: array[0..3, 0..2] of Byte = ((232, 137, 108), (134, 105, 108), (206, 89, 120), (216, 91, 120));
  Outs: array[0..3, 0..2] of Byte = ((232, 134, 103), (135, 104, 108), (206, 84, 117), (216, 86, 117));
var
  P: TAdjustParams;
  M: TAdjustMore;
  Px, Q: TPixel;
  I, Worst, H: Integer;
  R8: TRaster;
  R16: TRaster16;
  MK: TMoreKind;
  SkinGain, BlueGain: Double;
begin
  P := AdjustDefaults(akVibrance);
  M := P.More;
  M.Vibrance := 25;
  for I := 0 to 3 do
  begin
    Px := Apply8(akVibrance, M, Ins[I, 0], Ins[I, 1], Ins[I, 2]);
    Check((Abs(Px.R - Outs[I, 0]) <= 1) and (Abs(Px.G - Outs[I, 1]) <= 1) and (Abs(Px.B - Outs[I, 2]) <= 1),
      Format('Vibrance +25 = Photoshop within 1 on %d,%d,%d: %s, expected %d,%d,%d',
      [Ins[I, 0], Ins[I, 1], Ins[I, 2], PxStr(Px), Outs[I, 0], Outs[I, 1], Outs[I, 2]]));
  end;
  M.Vibrance := 100;
  Px := Apply8(akVibrance, M, 128, 128, 128);
  Check(Is3(Px, 128, 128, 128), 'Vibrance: grey stays');
  Px := Apply8(akVibrance, M, 0, 0, 255);
  Check(Is3(Px, 0, 0, 255), 'Vibrance: a fully saturated colour stays');
  Px := Apply8(akVibrance, M, 100, 140, 180);
  (* comp16: Photoshop's own +100 raises the largest channel of a dull
     colour a little (85,85,119 -> 55,55,124) *)
  Check((Abs(Px.B - 180) <= 6) and (Px.R < 100) and (Px.G < 140), 'Vibrance: the largest channel moves little, the others drop: ' + PxStr(Px));
  (* dull skin (orange, saturation 0.25) moves less than a dull blue *)
  Q := Apply8(akVibrance, M, 200, 170, 150);
  SkinGain := (200 - Q.B) / 50;
  Q := Apply8(akVibrance, M, 150, 170, 200);
  BlueGain := (200 - Q.R) / 50;
  Check(SkinGain - 1 < (BlueGain - 1) * 0.5, Format('Vibrance: dull skin protected (%.3f against %.3f)', [SkinGain, BlueGain]));
  (* ---- comp12 ---- a reduction and the Saturation slider follow
     Patchy's fitted model (ImgVibrance), in linear light about the grey
     0.288 R + 0.712 G: the largest channel is not held *)
  M.Vibrance := -100;
  Px := Apply8(akVibrance, M, 100, 140, 180);
  Check((Px.B - Px.R < 80) and (Px.R > 100) and (Px.B > Px.G) and (Px.G > Px.R),
    'Vibrance -100 lowers the saturation, the hue order kept: ' + PxStr(Px));
  M.Vibrance := 0;
  M.VibSaturation := -100;
  Px := Apply8(akVibrance, M, 30, 140, 220);
  Check((Px.R = Px.G) and (Px.G = Px.B) and (Px.R > 30) and (Px.R < 220),
    'Vibrance: Saturation -100 gives a grey: ' + PxStr(Px));
  M.VibSaturation := 50;
  Px := Apply8(akVibrance, M, 110, 140, 220);
  Check((Px.B - Px.R > 110) and (Px.B >= 220) and (Px.R < 110),
    'Vibrance: Saturation +50 raises the saturation: ' + PxStr(Px));
  (* ---- end comp12 ---- *)
  (* 8 and 16 bits *)
  M.Vibrance := 60;
  M.VibSaturation := 10;
  AdjustMoreKindOf(akVibrance, MK);
  R8 := TRaster.Create(64, 1);
  R16 := TRaster16.Create(64, 1);
  try
    for I := 0 to 63 do
    begin
      H := I * 4;
      R8[I, 0] := MakePixel(H, 255 - H, (H * 7) and 255, 255);
      R16[I, 0] := MakePixel16(H * 257, (255 - H) * 257, ((H * 7) and 255) * 257, 65535);
    end;
    MoreApply8(MK, M, R8);
    MoreApply16(MK, M, R16);
    Worst := 0;
    for I := 0 to 63 do
    begin
      Worst := Max(Worst, Abs(R8[I, 0].R - Round(R16[I, 0].R / 257)));
      Worst := Max(Worst, Abs(R8[I, 0].G - Round(R16[I, 0].G / 257)));
      Worst := Max(Worst, Abs(R8[I, 0].B - Round(R16[I, 0].B / 257)));
    end;
    Check(Worst <= 1, Format('Vibrance: 16 bits = 8 bits within one level (%d)', [Worst]));
  finally
    R8.Free;
    R16.Free;
  end;
end;

(* ---------------------------------------------------------------------- *)

function VibOf(D: TImgDocument; out P: TAdjustParams): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to D.Count - 1 do
    if (D[I] is TAdjustmentObject) and (TAdjustmentObject(D[I]).Params.Kind = akVibrance) then
    begin
      P := TAdjustmentObject(D[I]).Params;
      Exit(True);
    end;
end;

procedure TestVibranceTrips;
var
  P, Q: TAdjustParams;
  B: TBytes;
  Key, S: string;
  Exact: Boolean;
  D, D2: TImgDocument;
  MP: TMacroParams;
  A: TAdjustmentObject;
  St: TMemoryStream;
  I: Integer;
  Same: Boolean;
  R1, R2: TRaster;
  Desc: TPsdDescNode;
  O: TPdOut;
begin
  P := AdjustDefaults(akVibrance);
  P.More.Vibrance := 37;
  P.More.VibSaturation := -12;
  (* JSON *)
  Q := AdjustParamsFromJson(AdjustParamsToJson(P));
  Check(AdjustParamsEqual(P, Q) and (Q.More.Vibrance = 37) and (Q.More.VibSaturation = -12), 'Vibrance: JSON round trip');
  Q := AdjustParamsFromJson('{"kind":"vibrance","vibrance":-40,"saturation":15}');
  Check((Q.Kind = akVibrance) and (Q.More.Vibrance = -40) and (Q.More.VibSaturation = 15), 'Vibrance: JSON keys');
  D := TImgDocument.Create(8, 8, clWhitePx);
  MP := TMacroParams.Create;
  try
    MP.SetStr('kind', 'vibrance');
    MP.SetInt('vibrance', 22);
    MP.SetInt('saturation', 5);
    ExecuteMacroCommand(D, AdjustAddId, MP);
    A := AdjustmentAt(D, D.ActiveIndex);
    Check((A <> nil) and (A.Params.More.Vibrance = 22) and (A.Params.More.VibSaturation = 5), 'Vibrance: adjust.add');
    MP.Clear;
    S := StringReplace(RunMacroQuery(D, AdjustGetId, MP), ' ', '', [rfReplaceAll]);
    Check((Pos('"vibrance":22', S) > 0) and (Pos('"saturation":5', S) > 0), 'Vibrance: adjust.get: ' + S);
  finally
    MP.Free;
    D.Free;
  end;
  (* .fxp payload and document *)
  B := AdjustParamsToBytes(P);
  Check(AdjustParamsFromBytes(B, 0, Length(B), Q) and AdjustParamsEqual(P, Q), 'Vibrance: .fxp payload round trip');
  D := TImgDocument.Create(16, 16, MakePixel(200, 120, 90, 255));
  D2 := nil;
  St := TMemoryStream.Create;
  try
    AddAdjustmentLayer(D, P);
    SaveNativeToStream(D, St);
    St.Position := 0;
    D2 := LoadNativeFromStream(St);
    Check(VibOf(D2, Q) and AdjustParamsEqual(P, Q), 'Vibrance: .fxp document round trip');
  finally
    St.Free;
    D.Free;
    D2.Free;
  end;
  (* PSD block: live, with or without this program's key *)
  Check(PsdWriteAdjustment(P, Key, B) and (Key = 'vibA'), 'Vibrance: PSD writes a vibA block');
  Check(PsdReadAdjustment(Key, B, 0, Length(B), Q, Exact) and AdjustParamsEqual(P, Q), 'Vibrance: vibA round trip');
  (* a Photoshop block: descriptor 'vibrance' 25 only (no 'FMXv', no 'Strt') *)
  Desc := PsdDescNew('null', #0);
  try
    Desc.SetInt('vibrance', 25);
    O.B := nil;
    O.N := 0;
    PdW32(O, 16);
    PdWBytes(O, PsdDescWrite(Desc));
    B := PdDone(O);
  finally
    Desc.Free;
  end;
  Check(PsdReadAdjustment('vibA', B, 0, Length(B), Q, Exact) and (Q.Kind = akVibrance) and
    (Q.More.Vibrance = 25) and (Q.More.VibSaturation = 0), 'Vibrance: Photoshop''s block (no FMXv key) reads as a live layer');
  Check(not PsdAdjustmentMatchesPhotoshop(Q), 'Vibrance: a changing Photoshop layer is listed as computed differently');
  Q.More.Vibrance := 0;
  Check(PsdAdjustmentMatchesPhotoshop(Q), 'Vibrance: a no-change layer matches');
  (* whole PSD document *)
  D := TImgDocument.Create(16, 16, MakePixel(200, 120, 90, 255));
  D2 := nil;
  St := TMemoryStream.Create;
  R1 := TRaster.Create(16, 16);
  R2 := TRaster.Create(16, 16);
  try
    D.Objects[0].Raster.Clear(MakePixel(60, 150, 220, 255));
    AddAdjustmentLayer(D, P);
    SavePsdToStream(D, St);
    St.Position := 0;
    D2 := LoadPsdFromStream(St);
    Check(VibOf(D2, Q) and (Q.More.Vibrance = 37) and (Q.More.VibSaturation = -12), 'Vibrance: PSD document round trip');
    D.Composite(R1, False);
    D2.Composite(R2, False);
    Same := True;
    for I := 0 to 255 do
      if (Abs(R1.Data[I].R - R2.Data[I].R) > 1) or (Abs(R1.Data[I].B - R2.Data[I].B) > 1) then Same := False;
    Check(Same and (R1.Data[0].R <> 60), 'Vibrance: the PSD round trip composites the same (and the layer works)');
  finally
    R1.Free;
    R2.Free;
    St.Free;
    D.Free;
    D2.Free;
  end;
end;

(* ---------------------------------------------------------------------- *)

procedure TestColorizeAndPhotoFilter;
var
  X: THueSatExtra;
  Px: TPixel;
  S: Double;
  B: TBytes;
  P: TAdjustParams;
  Exact: Boolean;
begin
  X := HueSatExtraDefaults;
  X.Colorize := True;
  X.ColHue := 0;
  X.ColSat := 45;
  X.ColLight := 0;
  Px := HueSatPixel(MakePixel(128, 128, 128, 255), 0, 0, 0, X);
  S := (Px.R - Px.B) / (Px.R + Px.B);
  Check(Abs(S - 114 / 255) < 0.005, Format('colorize: saturation 45 acts as 114 / 255 = 0.447 (%.4f)', [S]));
  (* Photo Filter, version 2, colour space 7 (Lab 67.06, 32, 120: the
     Warming Filter colour of fill_adjustments.psd), density 25 *)
  B := TBytes.Create(0, 2, 0, 7, $1A, $32, $0C, $80, $2E, $E0, 0, 0, 0, 0, 0, $19, 1);
  Check(PsdReadAdjustment('phfl', B, 0, Length(B), P, Exact) and Exact, 'Photo Filter: a Lab colour record is exact');
  Check((P.PhotoColor.R > 220) and (P.PhotoColor.G > 120) and (P.PhotoColor.G < 170) and (P.PhotoColor.B < 40) and
    (P.PhotoDensity = 25) and P.PhotoPreserveLum, 'Photo Filter: Lab 67/32/120 is the warming orange: ' + PxStr(P.PhotoColor));
end;

(* ---------------------------------------------------------------------- *)

function CorpusDir: string;
begin
  Result := GetEnvironmentVariable('FMX_PSD_CORPUS');
  if Result = '' then Result := GetEnvironmentVariable('PSD_CORPUS');
end;

procedure CompareWithMerged(const Fn: string; MaxTol: Integer; const Msg: string);
var
  Ed, Pv: TImgDocument;
  A, B: TRaster;
  I, D, Worst: Integer;
  Wp, P: TPixel;
begin
  Ed := LoadImageFile(Fn);
  PsdForcePreview := True;
  try
    Pv := LoadImageFile(Fn);
  finally
    PsdForcePreview := False;
  end;
  A := TRaster.Create(Ed.Width, Ed.Height);
  B := TRaster.Create(Ed.Width, Ed.Height);
  try
    Ed.Composite(A, False);
    Pv.Composite(B, False);
    Worst := 0;
    for I := 0 to A.Width * A.Height - 1 do
    begin
      Wp := MakePixel(255, 255, 255, 255);
      P := A.Data[I];
      BlendPixel(Wp, P, bmNormal, 255);
      A.Data[I] := Wp;
      Wp := MakePixel(255, 255, 255, 255);
      P := B.Data[I];
      BlendPixel(Wp, P, bmNormal, 255);
      D := Max(Abs(Wp.R - A.Data[I].R), Max(Abs(Wp.G - A.Data[I].G), Abs(Wp.B - A.Data[I].B)));
      Worst := Max(Worst, D);
    end;
    Check(Worst <= MaxTol, Format('%s: largest difference %d', [Msg, Worst]));
  finally
    A.Free;
    B.Free;
    Ed.Free;
    Pv.Free;
  end;
end;

procedure TestCorpus;
var
  Dir: string;
begin
  Dir := CorpusDir;
  if (Dir = '') or not DirectoryExists(Dir) then
  begin
    WriteLn('  (no PSD corpus: the corpus checks are skipped)');
    Exit;
  end;
  Dir := IncludeTrailingPathDelimiter(Dir);
  CompareWithMerged(Dir + 'adjustments' + PathDelim + 'selectivecolor_rgb.psd', 0,
    'selectivecolor_rgb.psd = Photoshop');
  CompareWithMerged(Dir + 'adjustments' + PathDelim + 'selectivecolor_cmyk.psd', 0,
    'selectivecolor_cmyk.psd = Photoshop');
  CompareWithMerged(Dir + 'layers' + PathDelim + 'vibrance.psd', 0, 'layers/vibrance.psd = Photoshop');
  CompareWithMerged(Dir + 'layers' + PathDelim + 'photo-filter.psd', 0, 'layers/photo-filter.psd = Photoshop');
end;

begin
  Passed := 0;
  Failed := 0;
  TestSelective;
  TestVibrance;
  TestVibranceTrips;
  TestColorizeAndPhotoFilter;
  TestCorpus;
  WriteLn(Format('TestAdjExact: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
