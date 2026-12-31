unit ImgLabAdj;

(*
  FMXPaint - adjustment layers of a Lab document drawn in Lab (lab14),
  for ImgWorkSpaceAdj's kernel:
    - Brightness/Contrast: Photoshop keeps a Lab flag, the 'brit' block's
      byte after its three values or the 'CgEd' descriptor's 'Lab '
      boolean. Set, the curve acts on L only; cleared, the same curve acts
      on all three stored components (Patchy's docs/psd-native-color.md,
      MIT, measured against Photoshop 28 exports). LabBcFlag reads it.
    - Gradient Map: the ramp's input is L* / 100 and a Classic gradient
      of Lab stops is interpolated per channel (Patchy, as above). Stops
      Photoshop stored as Lab ('grdm' colour space 7: L 0..10000, a and b
      signed hundredths) keep their values; other stops are taken from
      their RGB colour. LabGmTable builds the ramp; noise gradients and
      the Perceptual / Linear / Smooth methods are not handled (the RGB
      path draws them). NO PHOTOSHOP REFERENCE FILE: Patchy's statement
      only; the interpolation is ImgLabGrad's Classic Lab gradient
      (checked against psd-tools colormodes/4x4_8bit_lab.psd in lab13).

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgAdjust;

const
  LabGmSize = 1024;

type
  (* L, a, b (L 0..100, a and b -128..127) per entry, 0 .. LabGmSize *)
  TLabGmTable = array of Double;

(* the Lab flag of a Brightness/Contrast block ('brit' or 'CgEd' data);
   Def when the block does not say *)
function LabBcFlag(const Key: string; const Data: TBytes; Def: Boolean): Boolean;

(* the Gradient Map's ramp in Lab; False when it is not one drawn in Lab *)
function LabGmTable(const P: TAdjustParams; out T: TLabGmTable): Boolean;

(* the ramp at Z (0..1): L, a, b *)
procedure LabGmAt(const T: TLabGmTable; Z: Double; out L, A, B: Double);

implementation

uses
  ImgPsdLayers, ImgGradMap, ImgLabGrad, ImgLabStore;

function LabBcFlag(const Key: string; const Data: TBytes; Def: Boolean): Boolean;
begin
  Result := Def;
  if Key = 'brit' then
  begin
    if Length(Data) >= 7 then Result := Data[6] <> 0;
  end
  else if Key = 'CgEd' then
    Result := PsdDescBool(Data, 0, Length(Data), 'Lab ', Def);
end;

function SignedW(W: Word): Integer;
begin
  if W >= 32768 then Result := Integer(W) - 65536 else Result := W;
end;

function LabGmTable(const P: TAdjustParams; out T: TLabGmTable): Boolean;
var
  X: TGradMapX;
  S: TLabStopArr;
  I, J, N: Integer;
  Px: TPixel;
  Tmp: TLabStop;
  Z, Sm: Double;
  V: TLabVec;
begin
  T := nil;
  Result := False;
  X := GmEffective(P.GradX, P.GradStart, P.GradEnd);
  if X.Noise or ((X.Method <> '') and (X.Method <> GmMethodClassic)) then Exit;
  N := Length(X.Stops);
  if N = 0 then Exit;
  SetLength(S, N);
  for I := 0 to N - 1 do
  begin
    S[I].Loc := EnsureRange(X.Stops[I].Loc, 0, 4096);
    S[I].Mid := EnsureRange(X.Stops[I].Mid, 0, 100);
    if X.Stops[I].PsdSpace = 7 then
    begin
      S[I].Lab[0] := EnsureRange(X.Stops[I].PsdWords[0] / 100, 0, 100);
      S[I].Lab[1] := EnsureRange(SignedW(X.Stops[I].PsdWords[1]) / 100, -128, 127);
      S[I].Lab[2] := EnsureRange(SignedW(X.Stops[I].PsdWords[2]) / 100, -128, 127);
    end
    else
    begin
      Px := X.Stops[I].Color;
      LabPxFromRgb8(Px);
      S[I].Lab[0] := Px.R / 2.55;
      S[I].Lab[1] := Px.G - 128;
      S[I].Lab[2] := Px.B - 128;
    end;
  end;
  (* sorted by location (stable) *)
  for I := 1 to N - 1 do
  begin
    Tmp := S[I];
    J := I - 1;
    while (J >= 0) and (S[J].Loc > Tmp.Loc) do
    begin
      S[J + 1] := S[J];
      Dec(J);
    end;
    S[J + 1] := Tmp;
  end;
  Sm := EnsureRange(X.Smooth, 0, 4096) * 100 / 4096;
  SetLength(T, (LabGmSize + 1) * 3);
  for I := 0 to LabGmSize do
  begin
    Z := I / LabGmSize;
    if P.GradReverse then Z := 1 - Z;
    LabGradientAt(S, Sm, Z, V);
    T[I * 3] := V[0];
    T[I * 3 + 1] := V[1];
    T[I * 3 + 2] := V[2];
  end;
  Result := True;
end;

procedure LabGmAt(const T: TLabGmTable; Z: Double; out L, A, B: Double);
var
  I: Integer;
  F: Double;
begin
  Z := EnsureRange(Z, 0, 1) * LabGmSize;
  I := Trunc(Z);
  if I >= LabGmSize then
  begin
    I := LabGmSize - 1;
    F := 1;
  end
  else F := Z - I;
  L := T[I * 3] + (T[I * 3 + 3] - T[I * 3]) * F;
  A := T[I * 3 + 1] + (T[I * 3 + 4] - T[I * 3 + 1]) * F;
  B := T[I * 3 + 2] + (T[I * 3 + 5] - T[I * 3 + 2]) * F;
end;

end.
