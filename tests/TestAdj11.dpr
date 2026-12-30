program TestAdj11;

(*
  FMXPaint - checks for the adj11 work:
  - modern Brightness/Contrast (ImgAdjustPs): the closed form now used,
    against values Photoshop gave (the tables listed in TestAdjustPs and
    the two inputs-outputs sets noted below), and its own properties
    (identity, black and white kept, monotone, negative brightness the
    inverse of positive, the 16-bit form agreeing with the table);
  - a Brightness/Contrast smart filter whose descriptor has no useLegacy
    key reads as the legacy form (Photoshop renders it so);
  - an adjustment layer whose layer mask is disabled in the PSD covers
    the whole image (a synthetic file: saved, mask flag set, read back).
  All fixtures are made here; no external file is read.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgTone, ImgAdjust, ImgAdjustPs, ImgLayers, ImgPsd, ImgPsdLayers,
  ImgPsdDesc, ImgSmartFx, ImgFile;

var
  Passed, Failed: Integer;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then Inc(Passed)
  else
  begin
    Inc(Failed);
    WriteLn('FAIL ', Msg);
  end;
end;

procedure CheckPairs(B, C: Integer; const InOut: array of Integer; const Name: string);
var
  L: TToneLut;
  I, Worst: Integer;
begin
  PsBCModernLut(B, C, L);
  Worst := 0;
  I := 0;
  while I < High(InOut) do
  begin
    Worst := Max(Worst, Abs(L[InOut[I]] - InOut[I + 1]));
    Inc(I, 2);
  end;
  Check(Worst = 0, Format('%s: modern B/C (%d, %d) exact (worst %d)', [Name, B, C, Worst]));
end;

procedure TestModernTables;
const
  (* inputs 0, 16, ..., 240 of four layers (as in TestAdjustPs) *)
  B: array[0..3] of Integer = (150, 23, -31, -95);
  C: array[0..3] of Integer = (-21, 70, 47, -50);
  T: array[0..3, 0..15] of Integer = (
    (0, 46, 87, 124, 158, 188, 210, 226, 236, 243, 248, 251, 252, 254, 254, 255),
    (0, 10, 23, 39, 57, 79, 103, 130, 157, 180, 200, 216, 229, 239, 247, 252),
    (0, 9, 19, 30, 42, 54, 68, 83, 99, 116, 134, 153, 171, 190, 209, 230),
    (0, 12, 23, 34, 45, 55, 65, 74, 82, 91, 100, 109, 119, 129, 144, 170));
var
  K, I, Worst: Integer;
  L: TToneLut;
begin
  for K := 0 to 3 do
  begin
    PsBCModernLut(B[K], C[K], L);
    Worst := 0;
    for I := 0 to 15 do Worst := Max(Worst, Abs(L[I * 16] - T[K][I]));
    Check(Worst = 0, Format('modern B/C (%d, %d) table exact (worst %d)', [B[K], C[K], Worst]));
  end;
  (* brightness 40, contrast 25: input -> output pairs *)
  CheckPairs(40, 25, [15, 16, 20, 22, 32, 36, 44, 51, 45, 52, 56, 66, 65, 78, 68, 82, 75, 92, 80, 99,
    90, 114, 92, 117, 104, 135, 105, 136, 115, 151, 135, 176, 140, 182, 165, 207, 190, 227, 195, 230,
    215, 242, 225, 246, 240, 251], '23 values');
  (* brightness 50, contrast 25 on a flat 128 *)
  CheckPairs(50, 25, [128, 177], 'flat grey');
end;

procedure TestModernProperties;
var
  B, C, I, Worst, Prev: Integer;
  L: TToneLut;
  Mono, Ends: Boolean;
  X, Y, Err: Double;
begin
  PsBCModernLut(0, 0, L);
  Worst := 0;
  for I := 0 to 255 do Worst := Max(Worst, Abs(L[I] - I));
  Check(Worst = 0, 'modern (0, 0) is the identity');
  Mono := True;
  Ends := True;
  B := -150;
  while B <= 150 do
  begin
    C := -50;
    while C <= 100 do
    begin
      PsBCModernLut(B, C, L);
      Prev := -1;
      for I := 0 to 255 do
      begin
        if L[I] < Prev then Mono := False;
        Prev := L[I];
      end;
      if (L[0] <> 0) or (L[255] <> 255) then Ends := False;
      Inc(C, 25);
    end;
    Inc(B, 30);
  end;
  Check(Mono, 'modern B/C tables never fall');
  Check(Ends, 'modern B/C keeps black and white');
  (* negative brightness undoes positive (contrast 0) *)
  Err := 0;
  for B := 1 to 150 do
    for I := 1 to 254 do
    begin
      X := I;
      Y := PsBCModernF(-B, 0, PsBCModernF(B, 0, X));
      Err := Max(Err, Abs(Y - X));
    end;
  Check(Err < 1E-6, Format('brightness -b inverts +b (err %.2g)', [Err]));
  (* the continuous form (16 bits) agrees with the table *)
  PsBCModernLut(85, -50, L);
  Worst := 0;
  for I := 0 to 255 do Worst := Max(Worst, Abs(Round(PsBCModernF(85, -50, I)) - L[I]));
  Check(Worst = 0, 'continuous form = table');
  (* ranges: values outside are clamped *)
  PsBCModernLut(150, 100, L);
  Check(Abs(PsBCModernF(400, 300, 100) - L[100]) <= 0.5, 'out-of-range settings are clamped');
  (* brightness 100 composes: 150 = 50 after 100 *)
  X := PsBCModernF(150, 0, 60);
  Y := PsBCModernF(50, 0, PsBCModernF(100, 0, 60));
  Check(Abs(X - Y) < 1E-9, 'brightness above 100 composes two curves');
end;

procedure TestSmartFilterLegacyDefault;
var
  N: TPsdDescNode;
  V: TSmartFxValues;
  Data: TBytes;
  I: Integer;
begin
  I := SmartFxFindClass('BrgC');
  Check(I >= 0, 'BrgC smart filter known');
  if I < 0 then Exit;
  N := PsdDescNew('BrgC');
  try
    N.SetInt('Brgh', -35);
    N.SetInt('Cntr', 45);
    SmartFxFromDesc(I, N, V, Data);
    Check((Length(V) >= 3) and (V[2] = 1), 'no useLegacy key: the legacy form');
    N.SetBool('useLegacy', False);
    SmartFxFromDesc(I, N, V, Data);
    Check((Length(V) >= 3) and (V[2] = 0), 'useLegacy false: the modern form');
    N.SetBool('useLegacy', True);
    SmartFxFromDesc(I, N, V, Data);
    Check((Length(V) >= 3) and (V[2] = 1), 'useLegacy true: the legacy form');
  finally
    N.Free;
  end;
end;

(* finds the 20-byte layer mask data of the only masked layer and sets its
   "disabled" flag (bit 1) *)
function DisableMask(S: TMemoryStream): Boolean;
var
  P: PByte;
  I, N: Integer;
begin
  Result := False;
  P := S.Memory;
  N := S.Size;
  for I := 0 to N - 24 do
    if (P[I] = 0) and (P[I + 1] = 0) and (P[I + 2] = 0) and (P[I + 3] = 20) and
      (P[I + 4] = 0) and (P[I + 5] = 0) and (P[I + 6] = 0) and (P[I + 7] = 0) and (* top 0 *)
      (P[I + 22] = 0) and (P[I + 23] = 0) and ((P[I + 20] = 0) or (P[I + 20] = 255)) then
    begin
      P[I + 21] := P[I + 21] or 2;
      Exit(True);
    end;
end;

procedure TestDisabledAdjustmentMask;
var
  D, D2: TImgDocument;
  A: TAdjustmentObject;
  P: TAdjustParams;
  S: TMemoryStream;
  R: TRaster;
  X, Y: Integer;
  Inside, Outside: TPixel;
begin
  D := TImgDocument.Create(16, 8, clWhitePx);
  D2 := nil;
  S := TMemoryStream.Create;
  R := TRaster.Create(16, 8);
  try
    for Y := 0 to 7 do
      for X := 0 to 15 do
        D[0].Raster[X, Y] := MakePixel(100, 100, 100, 255);
    D.ActiveIndex := 0;
    P := AdjustDefaults(akInvert);
    A := AddAdjustmentLayer(D, P);
    (* the adjustment's mask: right half only *)
    for Y := 0 to A.Raster.Height - 1 do
      for X := 0 to A.Raster.Width - 1 do
        if X + A.Left < 8 then A.Raster[X, Y] := MakePixel(0, 0, 0, 255)
        else A.Raster[X, Y] := MakePixel(255, 255, 255, 255);
    SavePsdToStream(D, S);
    (* as saved (mask on): only the right half is inverted *)
    S.Position := 0;
    D2 := LoadPsdFromStream(S);
    D2.Composite(R, False);
    Check((R[2, 3].R = 100) and (R[12, 3].R = 155), Format('mask on: left kept, right inverted (%d, %d)',
      [R[2, 3].R, R[12, 3].R]));
    FreeAndNil(D2);
    Check(DisableMask(S), 'synthetic file: mask flags found');
    S.Position := 0;
    D2 := LoadPsdFromStream(S);
    D2.Composite(R, False);
    Inside := R[12, 3];
    Outside := R[2, 3];
    Check((Inside.R = 155) and (Outside.R = 155), Format('mask off: the whole image inverted (%d, %d)',
      [Outside.R, Inside.R]));
  finally
    R.Free;
    S.Free;
    D.Free;
    D2.Free;
  end;
end;

begin
  Passed := 0;
  Failed := 0;
  TestModernTables;
  TestModernProperties;
  TestSmartFilterLegacyDefault;
  TestDisabledAdjustmentMask;
  WriteLn(Format('TestAdj11: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
