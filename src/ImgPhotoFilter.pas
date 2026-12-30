unit ImgPhotoFilter;

(*
  FMXPaint - Photoshop's Photo Filter adjustment, per pixel (comp12).

  The model is the one the MIT-licensed Patchy editor calibrated on
  Photoshop 2026 (docs/adjustment-kinds.md, "Photo Filter";
  src/core/adjustment_layer.cpp, photo_filter_transfer), ported with its
  constants. Copyright (c) the Patchy authors, MIT licence.

  - The source and the filter colour (sRGB) go to CIE XYZ under D50
    through the Bradford-adapted sRGB matrix of the ICC sRGB profile;
  - each component becomes  source * (1 - d + d * filter / white)
    (d = density 0..1, white = the D50 white of that matrix);
  - back to sRGB, clipped to the gamut; at 8 bits rounded half up.
  - Preserve Luminosity: PDF SetLum on that result with the luma
    (30 R + 59 G + 11 B) / 100 (rounded to a whole level at 8 bits) of
    the source, then ClipColor.
  Patchy reports every probe value within one level of Photoshop without
  Preserve Luminosity, and 89 % exact with it (bright colours whose
  channel passes 255 clip up to 7 levels differently).

  FMXPaint's earlier Photo Filter (a multiply in encoded RGB) was 19
  levels off psd-zoo's (CC0) photo_filter.psd; this is 0 off there.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

type
  TPhotoFilterPs = record
    Gain: array[0..2] of Double;  (* per XYZ component *)
    Preserve: Boolean;
  end;

(* FR, FG, FB: the filter colour 0..255; Density 0..100 *)
procedure PhotoFilterPrepare(out F: TPhotoFilterPs; FR, FG, FB: Integer; Density: Integer;
  PreserveLum: Boolean);
(* R, G, B on the 0..255 scale, changed in place; ByteStages: the 8-bit
   path (rounded results) *)
procedure PhotoFilterPixel(const F: TPhotoFilterPs; ByteStages: Boolean; var R, G, B: Double);

implementation

uses
  Math;

const
  M: array[0..2, 0..2] of Double = (
    (0.4360747, 0.3850649, 0.1430804),
    (0.2225045, 0.7168786, 0.0606169),
    (0.0139322, 0.0971045, 0.7141733));

var
  MInv: array[0..2, 0..2] of Double;
  WhiteD50: array[0..2] of Double;
  LinTab: array[0..255] of Double;

function ToLin255(V: Double): Double;
begin
  V := EnsureRange(V, 0, 255) / 255;
  if V <= 0.04045 then Result := V / 12.92
  else Result := Power((V + 0.055) / 1.055, 2.4);
end;

function ToEnc255(V: Double): Double;
begin
  V := EnsureRange(V, 0, 1);
  if V <= 0.0031308 then Result := 255 * 12.92 * V
  else Result := 255 * (1.055 * Power(V, 1 / 2.4) - 0.055);
end;

function Lin(V: Double): Double;
var
  I: Integer;
begin
  I := Round(V);
  if (I >= 0) and (I <= 255) and (Abs(V - I) < 1E-9) then Result := LinTab[I]
  else Result := ToLin255(V);
end;

procedure Invert3;
var
  Det: Double;
begin
  Det := M[0, 0] * (M[1, 1] * M[2, 2] - M[1, 2] * M[2, 1]) -
         M[0, 1] * (M[1, 0] * M[2, 2] - M[1, 2] * M[2, 0]) +
         M[0, 2] * (M[1, 0] * M[2, 1] - M[1, 1] * M[2, 0]);
  MInv[0, 0] := (M[1, 1] * M[2, 2] - M[1, 2] * M[2, 1]) / Det;
  MInv[0, 1] := (M[0, 2] * M[2, 1] - M[0, 1] * M[2, 2]) / Det;
  MInv[0, 2] := (M[0, 1] * M[1, 2] - M[0, 2] * M[1, 1]) / Det;
  MInv[1, 0] := (M[1, 2] * M[2, 0] - M[1, 0] * M[2, 2]) / Det;
  MInv[1, 1] := (M[0, 0] * M[2, 2] - M[0, 2] * M[2, 0]) / Det;
  MInv[1, 2] := (M[0, 2] * M[1, 0] - M[0, 0] * M[1, 2]) / Det;
  MInv[2, 0] := (M[1, 0] * M[2, 1] - M[1, 1] * M[2, 0]) / Det;
  MInv[2, 1] := (M[0, 1] * M[2, 0] - M[0, 0] * M[2, 1]) / Det;
  MInv[2, 2] := (M[0, 0] * M[1, 1] - M[0, 1] * M[1, 0]) / Det;
end;

procedure PhotoFilterPrepare(out F: TPhotoFilterPs; FR, FG, FB: Integer; Density: Integer;
  PreserveLum: Boolean);
var
  L: array[0..2] of Double;
  C: Integer;
  D, X: Double;
begin
  L[0] := LinTab[EnsureRange(FR, 0, 255)];
  L[1] := LinTab[EnsureRange(FG, 0, 255)];
  L[2] := LinTab[EnsureRange(FB, 0, 255)];
  D := EnsureRange(Density, 0, 100) / 100;
  for C := 0 to 2 do
  begin
    X := M[C, 0] * L[0] + M[C, 1] * L[1] + M[C, 2] * L[2];
    F.Gain[C] := 1 - D + D * X / WhiteD50[C];
  end;
  F.Preserve := PreserveLum;
end;

function Luma(R, G, B: Double; ByteStages: Boolean): Double;
begin
  Result := (30 * R + 59 * G + 11 * B) / 100;
  if ByteStages then Result := Floor(Result + 0.5);
end;

procedure PhotoFilterPixel(const F: TPhotoFilterPs; ByteStages: Boolean; var R, G, B: Double);
var
  L, X, O: array[0..2] of Double;
  C: Integer;
  Shift, Lu, Lo, Hi: Double;
begin
  L[0] := Lin(R);
  L[1] := Lin(G);
  L[2] := Lin(B);
  for C := 0 to 2 do
    X[C] := (M[C, 0] * L[0] + M[C, 1] * L[1] + M[C, 2] * L[2]) * F.Gain[C];
  for C := 0 to 2 do
  begin
    O[C] := ToEnc255(MInv[C, 0] * X[0] + MInv[C, 1] * X[1] + MInv[C, 2] * X[2]);
    if ByteStages then O[C] := Floor(O[C] + 0.5);
  end;
  if F.Preserve then
  begin
    Shift := Luma(R, G, B, ByteStages) - Luma(O[0], O[1], O[2], ByteStages);
    for C := 0 to 2 do O[C] := O[C] + Shift;
    Lu := Luma(O[0], O[1], O[2], ByteStages);
    Lo := Min(O[0], Min(O[1], O[2]));
    Hi := Max(O[0], Max(O[1], O[2]));
    if (Lo < 0) and (Lu > Lo) then
      for C := 0 to 2 do O[C] := Lu + (O[C] - Lu) * Lu / (Lu - Lo);
    if (Hi > 255) and (Hi > Lu) then
      for C := 0 to 2 do O[C] := Lu + (O[C] - Lu) * (255 - Lu) / (Hi - Lu);
  end;
  R := O[0];
  G := O[1];
  B := O[2];
end;

procedure Init;
var
  I, C: Integer;
begin
  for I := 0 to 255 do LinTab[I] := ToLin255(I);
  Invert3;
  for C := 0 to 2 do WhiteD50[C] := M[C, 0] + M[C, 1] + M[C, 2];
end;

initialization
  Init;

end.
