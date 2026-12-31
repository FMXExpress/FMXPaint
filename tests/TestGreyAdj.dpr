program TestGreyAdj;

(*
  FMXPaint - greyscale documents and the adjustments Photoshop computes
  differently for them (greyadj workstream; the formulas are in the
  headers of ImgGreyMode, ImgExposure and ImgLevelsPs).

  - Levels' midtone curve (ImgLevelsPs): the plain power curve for
    gamma <= 1, a straight line from black for gamma > 1 that meets the
    power curve; the 8-bit table of levels_grayscale.psd's third layer
    against Photoshop's own values (read off its merged image);
  - Exposure in a greyscale document: through the grey profile's curve
    (a synthetic ICC grey profile is parsed), gamma 1.75 without one; the
    8 and 16-bit tables agree;
  - the document's colour mode: mode.grayscale / mode.rgb, undo, the
    .fxp chunk 'GREY', new Exposure layers in a grey document;
  - greyscale PSD and PSB files (8 and 16 bits): colour mode 1, two
    merged channels, no channels 1 / 2 in the layers, layers / masks /
    Levels / Curves / Exposure read back, a coloured layer stored as its
    luminance, the profile stored; Levels and Curves blocks in the grey
    channel's record as Photoshop keeps them;
  - with python3 and psd-tools: the written files opened by psd-tools
    (tests/TestGreyAdj_psdtools.py): greyscale, and its composite equal to
    the merged image;
  - with PSD_CORPUS / FMX_PSD_CORPUS set: exposure_grayscale,
    levels_grayscale and levels_rgb composite within 3 levels of
    Photoshop's merged image, and the grey corpus files round-trip as
    greyscale.

  Prints "TestGreyAdj: N passed, M failed".
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgHiBit, ImgTone, ImgAdjust, ImgExposure, ImgLevelsPs,
  ImgLayers, ImgMacro, ImgUndo, ImgPsd, ImgPsdLayers, ImgFile, ImgGreyMode;

var
  Passed, Failed, Skipped: Integer;
  OutDir: string;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then Inc(Passed)
  else
  begin
    Inc(Failed);
    WriteLn('FAIL: ', Msg);
  end;
end;

function CorpusDir: string;
begin
  Result := GetEnvironmentVariable('FMX_PSD_CORPUS');
  if Result = '' then Result := GetEnvironmentVariable('PSD_CORPUS');
end;

(* ---------------------------------------------------------------------- *)

procedure TestLevelsToe;
var
  P: TLevelsParams;
  L: TToneLut;
  HL: THiLut;
  G, S, C, Prev, V: Double;
  I, MaxErr: Integer;
  Ok: Boolean;
const
  (* levels_grayscale.psd, layer "Levels 3" (input 44..214, gamma 1.78):
     Photoshop's output for inputs 45.. (read off the merged image) *)
  PsIn: array[0..9] of Integer = (45, 47, 49, 51, 53, 55, 57, 61, 70, 86);
  PsOut: array[0..9] of Integer = (7, 17, 26, 35, 43, 51, 58, 70, 89, 116);
begin
  (* gamma <= 1: the power curve *)
  Check(Abs(PsLevelsGamma(0.3, 0.67) - Power(0.3, 1 / 0.67)) < 1e-12, 'levels: gamma 0.67 is the power curve');
  Check(PsLevelsGamma(0.5, 1) = 0.5, 'levels: gamma 1 is the identity');
  Check((PsLevelsGamma(0, 2) = 0) and (PsLevelsGamma(1, 2) = 1), 'levels: ends fixed');
  (* ---- cmyk15 ---- gamma > 1: a cubic toe from black (slope 2^g) that
     meets the power curve in value and slope (Patchy's fit, ImgLevelsPs) *)
  G := 1.78;
  S := PsLevelsToeSlope(G);
  Check(Abs(S - Power(2, G)) < 1e-9, 'levels: slope 2^g at black');
  C := PsLevelsToeEnd(G);
  Check(Abs(C - Power(2, -G - 1 / (G - 1))) < 1e-12, 'levels: the toe ends at 2^(-g - 1/(g - 1))');
  Check(Abs(PsLevelsGamma(1e-7, G) / 1e-7 - S) < 1e-3 * S, 'levels: leaves black at that slope');
  Check(Abs(PsLevelsGamma(C * 2, G) - Power(C * 2, 1 / G)) < 1e-12, 'levels: power curve above the toe');
  Check(Abs(PsLevelsGamma(C * (1 - 1e-9), G) - Power(C, 1 / G)) < 1e-6, 'levels: continuous at the join');
  Check(Abs((PsLevelsGamma(C, G) - PsLevelsGamma(C * (1 - 1e-6), G)) / (C * 1e-6) -
    Power(C, 1 / G - 1) / G) < 1e-3 * Power(C, 1 / G - 1) / G, 'levels: smooth at the join');
  (* ---- end cmyk15 ---- *)
  Ok := True;
  Prev := -1;
  for I := 0 to 1000 do
  begin
    V := PsLevelsGamma(I / 1000, 2.5);
    if V < Prev then Ok := False;
    Prev := V;
  end;
  Check(Ok, 'levels: the curve rises');
  (* Photoshop's own table *)
  LevelsReset(P);
  P.InBlack := 44;
  P.InWhite := 214;
  P.Gamma := 1.78;
  BuildLevelsLut(P, L);
  MaxErr := 0;
  for I := 0 to High(PsIn) do MaxErr := Max(MaxErr, Abs(L[PsIn[I]] - PsOut[I]));
  Check(MaxErr <= 3, Format('levels: Photoshop''s gamma 1.78 table within 3 (max %d)', [MaxErr]));
  Check(Abs(Round(255 * Power((45 - 44) / 170, 1 / 1.78)) - PsOut[0]) > 3,
    'levels: the plain power curve is off there (the reason for the toe)');
  (* 8 and 16 bits agree *)
  HiLevelsLut(P, HL);
  Check(Abs(HL[50 * 257] / 257 - L[50]) <= 0.5, 'levels: 16-bit curve = 8-bit table');
end;

(* ---------------------------------------------------------------------- *)

(* a minimal ICC grey profile: header, one kTRC tag (a gamma curve) *)
function GreyProfile(Gamma: Double): TBytes;
var
  B: TBytes;
  G: Integer;

  procedure P32(At: Integer; V: Cardinal);
  begin
    B[At] := V shr 24;
    B[At + 1] := (V shr 16) and 255;
    B[At + 2] := (V shr 8) and 255;
    B[At + 3] := V and 255;
  end;

begin
  SetLength(B, 160);
  FillChar(B[0], Length(B), 0);
  P32(0, 160);
  P32(12, $6D6E7472); (* 'mntr' *)
  P32(16, $47524159); (* 'GRAY' *)
  P32(20, $58595A20); (* 'XYZ ' *)
  P32(36, $61637370); (* 'acsp' *)
  P32(128, 1);
  P32(132, $6B545243); (* 'kTRC' *)
  P32(136, 144);
  P32(140, 14);
  P32(144, $63757276); (* 'curv' *)
  P32(152, 1);
  G := Round(Gamma * 256);
  B[156] := G shr 8;
  B[157] := G and 255;
  Result := B;
end;

procedure TestExposure;
var
  T: TExpTrc;
  I, MaxD: Integer;
  V, Y: Double;
  P: TAdjustParams;
  A: TAdjustmentObject;
  R: TRaster;
  X: TBytes;
  Q: TAdjustParams;
begin
  Check(ExpTrcFromIcc(GreyProfile(1.8), T) and (Length(T) = 256), 'exposure: kTRC of a grey profile read');
  Check(Abs(ExpTrcEval(T, 0.5) - Power(0.5, 1.8)) < 0.001, 'exposure: the curve is the profile''s gamma');
  MaxD := 0;
  for I := 1 to 99 do
  begin
    V := I / 100;
    Y := ExpTrcEval(T, V);
    MaxD := Max(MaxD, Round(1e5 * Abs(ExpTrcInverse(T, Y) - V)));
  end;
  Check(MaxD <= 10, 'exposure: the inverse curve undoes the curve');
  T := nil;
  Check(Abs(ExpTrcEval(T, 0.4) - Power(0.4, 1.75)) < 1e-12, 'exposure: no profile = gamma 1.75');
  (* the grey form: exposure +1 doubles the light through the curve *)
  V := ExposureMapGrey(0.3, 1, 0, 1, T);
  Check(Abs(V - Power(2 * Power(0.3, 1.75), 1 / 1.75)) < 1e-9, 'exposure: grey form with gamma 1.75');
  Check(Abs(ExposureMapGrey(0.3, 0, 0, 1, T) - 0.3) < 1e-6, 'exposure: 0 / 0 / 1 is the identity');
  Check(Abs(ExposureMapGrey(0.3, 1, 0, 1, T) - ExposureMap(0.3, 1, 0, 1, False)) > 0.01,
    'exposure: grey differs from the RGB form (2.2)');
  (* an adjustment layer: 8 and 16 bits, the .fxp payload *)
  P := AdjustDefaults(akExposure);
  P.Exposure := 1.25;
  P.ExpGamma := 1.52;
  P.ExpGrey := True;
  ExpTrcFromIcc(GreyProfile(1.8), P.ExpTrc);
  X := AdjustParamsToBytes(P);
  Check(AdjustParamsFromBytes(X, 0, Length(X), Q) and Q.ExpGrey and (Length(Q.ExpTrc) = 256) and
    (Q.ExpTrc[128] = P.ExpTrc[128]), 'exposure: the grey curve survives the .fxp payload');
  Check(AdjustParamsEqual(P, Q), 'exposure: payload round trip is equal');
  Q.ExpGrey := False;
  Q.ExpTrc := nil;
  Check(not AdjustParamsEqual(P, Q), 'exposure: grey and RGB params differ');
  R := TRaster.Create(1, 1);
  try
    R.Data[0] := MakePixel(77, 77, 77);
    ApplyAdjustParams(R, P);
    I := R.Data[0].R;
    V := 255 * ExposureMapGrey(77 / 255, 1.25, 0, 1.52, P.ExpTrc);
    Check(Abs(I - V) <= 0.5 + 1e-9, Format('exposure: the layer uses the grey form (%d vs %.2f)', [I, V]));
  finally
    R.Free;
  end;
  A := TAdjustmentObject.CreateAdjust('E', 4, 4, P);
  try
    Check(A.Params.ExpGrey, 'exposure: object keeps the grey flag');
  finally
    A.Free;
  end;
end;

(* ---------------------------------------------------------------------- *)

function NewGreyTestDoc(Hi: Boolean): TImgDocument;
var
  D: TImgDocument;
  O: TImgObject;
  X, Y: Integer;
  P: TAdjustParams;
begin
  D := TImgDocument.Create(24, 16, MakePixel(255, 255, 255));
  for Y := 0 to 15 do
    for X := 0 to 23 do
      D[0].Raster.Data[Y * 24 + X] := MakePixel(X * 10, X * 10, X * 10);
  O := D.AddObject('colour');
  O.Raster.SetSize(10, 8);
  for Y := 0 to 7 do
    for X := 0 to 9 do
      O.Raster.Data[Y * 10 + X] := MakePixel(200, 40 + X * 10, 20, 128 + Y * 16);
  O.Left := 3;
  O.Top := 4;
  O.Opacity := 200;
  P := AdjustDefaults(akLevels);
  P.Levels[tcMaster].InBlack := 20;
  P.Levels[tcMaster].Gamma := 1.4;
  AddAdjustmentLayer(D, P, 'Levels');
  P := AdjustDefaults(akCurves);
  SetLength(P.Curves.Points[tcMaster], 3);
  P.Curves.Points[tcMaster][0].X := 0;
  P.Curves.Points[tcMaster][0].Y := 0;
  P.Curves.Points[tcMaster][1].X := 120;
  P.Curves.Points[tcMaster][1].Y := 150;
  P.Curves.Points[tcMaster][2].X := 255;
  P.Curves.Points[tcMaster][2].Y := 255;
  AddAdjustmentLayer(D, P, 'Curves');
  ExecuteMacroCommand(D, 'mode.grayscale', nil);
  P := AdjustDefaults(akExposure);
  P.Exposure := 0.5;
  AddAdjustmentLayer(D, P, 'Exposure');
  if Hi then
  begin
    D.BitDepth := 16;
    D.SyncHi;
  end;
  Result := D;
end;

function MaxDiff(A, B: TImgDocument): Integer;
var
  RA, RB: TRaster;
  I: Integer;
begin
  RA := TRaster.Create(0, 0);
  RB := TRaster.Create(0, 0);
  try
    A.Composite(RA, False);
    B.Composite(RB, False);
    if (RA.Width <> RB.Width) or (RA.Height <> RB.Height) then Exit(999);
    Result := 0;
    for I := 0 to RA.Width * RA.Height - 1 do
    begin
      Result := Max(Result, Abs(RA.Data[I].R - RB.Data[I].R));
      Result := Max(Result, Abs(RA.Data[I].G - RB.Data[I].G));
      Result := Max(Result, Abs(RA.Data[I].B - RB.Data[I].B));
      Result := Max(Result, Abs(RA.Data[I].A - RB.Data[I].A));
    end;
  finally
    RA.Free;
    RB.Free;
  end;
end;

function ExposureOf(D: TImgDocument): TAdjustmentObject;
var
  I: Integer;
begin
  Result := nil;
  for I := 0 to D.Count - 1 do
    if (D[I] is TAdjustmentObject) and (TAdjustmentObject(D[I]).Params.Kind = akExposure) then
      Exit(TAdjustmentObject(D[I]));
end;

procedure TestMode;
var
  D, E: TImgDocument;
  U: TUndoStack;
  FN: string;
  P: TAdjustParams;
  A: TAdjustmentObject;
  I: Integer;
  Grey: Boolean;
begin
  Check(FindMacroCommand('mode.rgb') <> nil, 'mode: mode.rgb registered');
  D := TImgDocument.Create(8, 8, MakePixel(10, 200, 30));
  try
    Check(not D.GreyMode, 'mode: a new document is RGB');
    P := AdjustDefaults(akExposure);
    AddAdjustmentLayer(D, P, 'E');
    Check(not ExposureOf(D).Params.ExpGrey, 'mode: RGB exposure');
    U := TUndoStack.Create(D);
    try
      U.Push('Grayscale');
      ExecuteMacroCommand(D, 'mode.grayscale', nil);
      Check(D.GreyMode, 'mode: grayscale sets the mode');
      Check((D[0].Raster.Data[0].R = D[0].Raster.Data[0].G) and (D[0].Raster.Data[0].G = D[0].Raster.Data[0].B),
        'mode: pixels grey');
      Check(ExposureOf(D).Params.ExpGrey, 'mode: exposure layers follow');
      U.Undo;
      Check(not D.GreyMode, 'mode: undo restores RGB');
      U.Redo;
      Check(D.GreyMode, 'mode: redo restores greyscale');
      U.Push('RGB');
      ExecuteMacroCommand(D, 'mode.rgb', nil);
      Check(not D.GreyMode and not ExposureOf(D).Params.ExpGrey, 'mode: mode.rgb back to RGB');
      U.Undo;
      Check(D.GreyMode, 'mode: undo of RGB Color');
    finally
      U.Free;
    end;
    (* a new exposure layer in a grey document *)
    A := AddAdjustmentLayer(D, AdjustDefaults(akExposure), 'E2');
    Check(A.Params.ExpGrey, 'mode: a new Exposure layer in a grey document is grey');
    ExecuteMacroCommand(D, 'mode.sepia', nil);
    Check(not D.GreyMode, 'mode: sepia makes it RGB');
    ExecuteMacroCommand(D, 'mode.grayscale', nil);
    (* .fxp *)
    D.GreyIcc := GreyProfile(2.0);
    GreyUpdateAdjustments(D);
    FN := OutDir + 'grey.fxp';
    SaveImageFile(D, FN);
    E := LoadImageFile(FN);
    try
      Check(E.GreyMode and (Length(E.GreyIcc) = 160), 'fxp: mode and profile kept');
      Grey := True;
      for I := 0 to E.Count - 1 do
        if (E[I] is TAdjustmentObject) and (TAdjustmentObject(E[I]).Params.Kind = akExposure) then
          Grey := Grey and TAdjustmentObject(E[I]).Params.ExpGrey and
            (Length(TAdjustmentObject(E[I]).Params.ExpTrc) = 256);
      Check(Grey, 'fxp: exposure layers grey with the profile''s curve');
      Check(MaxDiff(D, E) = 0, 'fxp: same picture');
    finally
      E.Free;
    end;
    ExecuteMacroCommand(D, 'mode.rgb', nil);
    SaveImageFile(D, FN);
    E := LoadImageFile(FN);
    try
      Check(not E.GreyMode, 'fxp: an RGB document stays RGB');
    finally
      E.Free;
    end;
  finally
    D.Free;
  end;
end;

(* ---------------------------------------------------------------------- *)

function ReadFileBytes(const FN: string): TBytes;
var
  S: TFileStream;
begin
  Result := nil;
  S := TFileStream.Create(FN, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Result, S.Size);
    if S.Size > 0 then S.ReadBuffer(Result[0], S.Size);
  finally
    S.Free;
  end;
end;

function BE16(const B: TBytes; P: Int64): Integer;
begin
  Result := (B[P] shl 8) or B[P + 1];
end;

function BE32(const B: TBytes; P: Int64): Int64;
begin
  Result := (Int64(B[P]) shl 24) or (B[P + 1] shl 16) or (B[P + 2] shl 8) or B[P + 3];
end;

(* the channel ids of every layer record; False when malformed *)
function LayerChannelIds(const B: TBytes; out Ids: string; out NRec: Integer): Boolean;
var
  P, L: Int64;
  Big: Boolean;
  I, J, N: Integer;
begin
  Result := False;
  Ids := '';
  NRec := 0;
  Big := BE16(B, 4) = 2;
  P := 26;
  P := P + 4 + BE32(B, P);
  P := P + 4 + BE32(B, P);
  if Big then P := P + 8 else P := P + 4; (* layer and mask section length *)
  if Big then P := P + 8 else P := P + 4; (* layer info length *)
  NRec := Abs(SmallInt(BE16(B, P)));
  Inc(P, 2);
  for I := 0 to NRec - 1 do
  begin
    Inc(P, 16);
    N := BE16(B, P);
    Inc(P, 2);
    for J := 0 to N - 1 do
    begin
      Ids := Ids + IntToStr(SmallInt(BE16(B, P))) + ',';
      if Big then Inc(P, 10) else Inc(P, 6);
    end;
    Ids := Ids + ';';
    Inc(P, 12);
    L := BE32(B, P);
    Inc(P, 4 + L);
    if P > Length(B) then Exit;
  end;
  Result := True;
end;

function FindBlock(const B: TBytes; const Key: AnsiString; From: Int64): Int64;
var
  I: Int64;
  K: AnsiString;
begin
  K := '8BIM' + Key;
  for I := From to Length(B) - 8 do
    if (B[I] = Ord(K[1])) and CompareMem(@B[I], @K[1], 8) then Exit(I);
  Result := -1;
end;

(* image resource 1039 (ICC profile) in the resources section *)
function HasIccResource(const B: TBytes): Boolean;
var
  P, E, L: Int64;
begin
  Result := False;
  P := 26;
  P := P + 4 + BE32(B, P);
  E := P + 4 + BE32(B, P);
  Inc(P, 4);
  while P + 12 <= E do
  begin
    if BE16(B, P + 4) = 1039 then Exit(True);
    Inc(P, 6);
    L := B[P] + 1;
    if Odd(L) then Inc(L);
    Inc(P, L);
    L := BE32(B, P);
    Inc(P, 4 + L + (L and 1));
  end;
end;

procedure TestPsd(Hi, Big: Boolean; const Tag: string);
var
  D, E: TImgDocument;
  FN, Ids: string;
  B: TBytes;
  NRec, I: Integer;
  P: Int64;
  Ok: Boolean;
  A: TAdjustmentObject;
begin
  D := NewGreyTestDoc(Hi);
  try
    D.GreyIcc := GreyProfile(1.8);
    GreyUpdateAdjustments(D);
    if Big then FN := OutDir + 'grey_' + Tag + '.psb' else FN := OutDir + 'grey_' + Tag + '.psd';
    SaveImageFile(D, FN);
    B := ReadFileBytes(FN);
    Check(BE16(B, 24) = 1, Tag + ': colour mode 1 (greyscale)');
    Check(BE16(B, 12) = 2, Tag + ': two merged channels (grey, alpha)');
    if Hi then Check(BE16(B, 22) = 16, Tag + ': 16 bits') else Check(BE16(B, 22) = 8, Tag + ': 8 bits');
    if Big then Check(BE16(B, 4) = 2, Tag + ': PSB');
    Check(LayerChannelIds(B, Ids, NRec), Tag + ': layer records parse');
    Check((NRec = D.Count) and (Pos(',1,', ',' + Ids) = 0) and (Pos(',2,', ',' + Ids) = 0),
      Tag + ': no channels 1 / 2 (' + Ids + ')');
    Check(Pos('-1,0,', Ids) > 0, Tag + ': transparency and grey channels');
    Check(FindBlock(B, 'curv', 0) > 0, Tag + ': curves block');
    P := FindBlock(B, 'curv', 0);
    if P > 0 then
      Check(BE32(B, P + 12 + 3) = 2, Tag + ': curve on the grey channel (bit 1)');
    P := FindBlock(B, 'levl', 0);
    if P > 0 then
      Check((BE16(B, P + 12 + 2) = 0) and (BE16(B, P + 12 + 12) = 20) and (BE16(B, P + 12 + 20) = 140),
        Tag + ': levels in the grey record (record 1)');
    Check(HasIccResource(B), Tag + ': the grey profile stored (resource 1039)');
    E := LoadImageFile(FN);
    try
      Check(E.GreyMode, Tag + ': read back as greyscale');
      Check(Length(E.GreyIcc) = 160, Tag + ': profile kept');
      Check(E.Count = D.Count, Tag + ': same objects');
      Check(HiDocIs16(E) = Hi, Tag + ': same depth');
      A := ExposureOf(E);
      Check((A <> nil) and A.Params.ExpGrey and (Length(A.Params.ExpTrc) = 256), Tag + ': grey exposure');
      Ok := True;
      for I := 0 to E[1].Raster.Width * E[1].Raster.Height - 1 do
        if (E[1].Raster.Data[I].R <> E[1].Raster.Data[I].G) or (E[1].Raster.Data[I].R <> E[1].Raster.Data[I].B) then
          Ok := False;
      Check(Ok, Tag + ': the coloured layer is grey in the file');
      if E[1].Raster.Width * E[1].Raster.Height > 0 then
        Check(Abs(E[1].Raster.Data[0].R - Luminance(D[1].Raster.Data[0])) <= 1,
          Tag + ': ... as its luminance');
      (* the coloured layer turned grey: compare after making D grey too *)
      RasterToGrayscale(D[1].Raster);
      if Hi then D.SyncHi;
      I := MaxDiff(D, E);
      Check(I <= 1, Format('%s: same picture (max %d)', [Tag, I]));
    finally
      E.Free;
    end;
  finally
    D.Free;
  end;
end;

(* pixel layers only (psd-tools composites those itself) *)
procedure SavePixelOnly(Hi: Boolean; const FN: string);
var
  D: TImgDocument;
  I: Integer;
begin
  D := NewGreyTestDoc(Hi);
  try
    for I := D.Count - 1 downto 0 do
      if D[I] is TAdjustmentObject then D.DeleteObject(I);
    SaveImageFile(D, FN);
  finally
    D.Free;
  end;
end;

procedure TestPsdTools;
var
  Script, Py, Args: string;
  Code: Integer;
begin
  Script := GetEnvironmentVariable('FMX_TESTS_DIR');
  if Script = '' then Script := ExtractFilePath(ParamStr(0)) + '..' + PathDelim + 'tests';
  Script := IncludeTrailingPathDelimiter(Script) + 'TestGreyAdj_psdtools.py';
  Py := GetEnvironmentVariable('FMX_PYTHON');
  if Py = '' then Py := '/usr/bin/env';
  if not FileExists(Script) or not FileExists(Py) then
  begin
    WriteLn('  (psd-tools check skipped: no script or python)');
    Inc(Skipped);
    Exit;
  end;
  if Py = '/usr/bin/env' then Args := 'python3 -P "' + Script + '" ' else Args := '-P "' + Script + '" ';
  SavePixelOnly(False, OutDir + 'greypx_8.psd');
  SavePixelOnly(True, OutDir + 'greypx_16.psd');
  Args := Args + '"' + OutDir + 'grey_8.psd" "' + OutDir + 'grey_16.psd" "' + OutDir + 'grey_8b.psb" "' +
    OutDir + 'greypx_8.psd" "' + OutDir + 'greypx_16.psd"';
  {$IFDEF FPC}
  try
    Code := ExecuteProcess(Py, Args);
  except
    Code := -1;
  end;
  {$ELSE}
  Code := 2; (* Delphi: no ExecuteProcess; run the script by hand *)
  {$ENDIF}
  if Code = 2 then
  begin
    WriteLn('  (psd-tools check skipped: psd-tools not installed)');
    Inc(Skipped);
  end
  else
    Check(Code = 0, 'psd-tools reads the files as greyscale and their composite matches (exit ' +
      IntToStr(Code) + ')');
end;

(* ---------------------------------------------------------------------- *)

function CompareWithMerged(const FN: string): Integer;
var
  D, Pv: TImgDocument;
  A, B: TRaster;
  I: Integer;
begin
  Result := 999;
  D := LoadImageFile(FN);
  try
    PsdForcePreview := True;
    try
      Pv := LoadImageFile(FN);
    finally
      PsdForcePreview := False;
    end;
    try
      A := TRaster.Create(0, 0);
      B := TRaster.Create(0, 0);
      try
        D.Composite(A, False);
        Pv.Composite(B, False);
        Result := 0;
        for I := 0 to A.Width * A.Height - 1 do
          if A.Data[I].A > 0 then
          begin
            Result := Max(Result, Abs(A.Data[I].R - B.Data[I].R));
            Result := Max(Result, Abs(A.Data[I].G - B.Data[I].G));
            Result := Max(Result, Abs(A.Data[I].B - B.Data[I].B));
          end;
      finally
        A.Free;
        B.Free;
      end;
    finally
      Pv.Free;
    end;
  finally
    D.Free;
  end;
end;

procedure TestCorpus;
var
  Dir, FN, Name: string;
  M, I: Integer;
  D, E: TImgDocument;
  B: TBytes;
const
  Files: array[0..2] of string = ('exposure_grayscale', 'levels_grayscale', 'levels_rgb');
  GreyFiles: array[0..4] of string = ('adjustments/exposure_grayscale', 'adjustments/levels_grayscale',
    'adjustments/curves_grayscale', 'colormodes/4x4_16bit_grayscale', 'colormodes/4x4_8bit_grayscale');
begin
  Dir := CorpusDir;
  if (Dir = '') or not DirectoryExists(Dir) then
  begin
    WriteLn('  (no PSD corpus: the corpus checks are skipped)');
    Inc(Skipped);
    Exit;
  end;
  Dir := IncludeTrailingPathDelimiter(Dir);
  for I := 0 to High(Files) do
  begin
    M := CompareWithMerged(Dir + 'adjustments' + PathDelim + Files[I] + '.psd');
    Check(M <= 3, Format('%s.psd within 3 of Photoshop (max %d)', [Files[I], M]));
  end;
  for I := 0 to High(GreyFiles) do
  begin
    FN := Dir + StringReplace(GreyFiles[I], '/', PathDelim, [rfReplaceAll]) + '.psd';
    Name := ExtractFileName(FN);
    D := LoadImageFile(FN);
    try
      Check(D.GreyMode, Name + ': read as greyscale');
      SaveImageFile(D, OutDir + 'rt_' + Name);
      B := ReadFileBytes(OutDir + 'rt_' + Name);
      Check(BE16(B, 24) = 1, Name + ': saved as greyscale');
      E := LoadImageFile(OutDir + 'rt_' + Name);
      try
        Check(E.GreyMode and (MaxDiff(D, E) = 0), Name + ': round trip as greyscale, same picture');
      finally
        E.Free;
      end;
    finally
      D.Free;
    end;
  end;
end;

(* round10: a 32-bit grey file (written through the 32-bit writer) is saved
   as a 32-bit greyscale PSD and reopens grey with the same layers *)
procedure TestGrey32;
var
  Src, Dst: string;
  D, E: TImgDocument;
  F: TFileStream;
  H: array[0..25] of Byte;
begin
  if CorpusDir = '' then
  begin
    Inc(Skipped);
    Exit;
  end;
  Src := IncludeTrailingPathDelimiter(CorpusDir) + 'colormodes' + PathDelim + '4x4_32bit_grayscale.psd';
  if not FileExists(Src) then
  begin
    Inc(Skipped);
    Exit;
  end;
  Dst := OutDir + 'greyadj_32bit_grey.psd';
  D := LoadImageFile(Src);
  try
    Check(D.GreyMode, 'grey32: opens as a grey document');
    SaveImageFile(D, Dst);
    F := TFileStream.Create(Dst, fmOpenRead or fmShareDenyNone);
    try
      F.ReadBuffer(H, SizeOf(H));
    finally
      F.Free;
    end;
    Check((H[22] shl 8 or H[23]) = 32, 'grey32: saved at 32 bits');
    Check((H[24] shl 8 or H[25]) = 1, 'grey32: saved in greyscale mode');
    E := LoadImageFile(Dst);
    try
      Check(E.GreyMode and (E.Count = D.Count), 'grey32: reopens grey with the same layers');
    finally
      E.Free;
    end;
  finally
    D.Free;
  end;
end;

begin
  Passed := 0;
  Failed := 0;
  Skipped := 0;
  OutDir := GetEnvironmentVariable('FMX_TEST_OUT');
  {$IFDEF FPC}
  if OutDir = '' then OutDir := GetTempDir;
  {$ELSE}
  if OutDir = '' then OutDir := GetEnvironmentVariable('TEMP');
  {$ENDIF}
  OutDir := IncludeTrailingPathDelimiter(OutDir);
  TestLevelsToe;
  TestExposure;
  TestMode;
  TestPsd(False, False, '8');
  TestPsd(True, False, '16');
  TestPsd(False, True, '8b');
  TestPsd(True, True, '16b');
  TestPsdTools;
  TestCorpus;
  TestGrey32;
  WriteLn(Format('TestGreyAdj: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
