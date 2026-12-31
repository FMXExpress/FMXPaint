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
      their RGB colour. LabGmTable builds the ramp. lab15: noise
      gradients and the Perceptual / Linear / Smooth / Stripes methods
      too (LabGmMixed, LabGmNoise; no Photoshop reference). NO PHOTOSHOP REFERENCE FILE: Patchy's statement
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
  ImgPsdLayers, ImgGradMap, ImgLabGrad, ImgLabStore,
  ImgLayerFx, ImgLabFx, ImgNoiseGrad; (* lab15 *)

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

procedure ReverseTable(var T: TLabGmTable);
var
  I, C: Integer;
  V: Double;
begin
  for I := 0 to LabGmSize div 2 do
    for C := 0 to 2 do
    begin
      V := T[I * 3 + C];
      T[I * 3 + C] := T[(LabGmSize - I) * 3 + C];
      T[(LabGmSize - I) * 3 + C] := V;
    end;
end;

(* ---- lab15 ---- *)
(* a stop's Lab: Photoshop's Lab words (colour space 7), else its colour's *)
procedure StopLab(const S: TGmStop; out V: TLabVec);
var
  Px: TPixel;
begin
  if S.PsdSpace = 7 then
  begin
    V[0] := EnsureRange(S.PsdWords[0] / 100, 0, 100);
    V[1] := EnsureRange(SignedW(S.PsdWords[1]) / 100, -128, 127);
    V[2] := EnsureRange(SignedW(S.PsdWords[2]) / 100, -128, 127);
  end
  else
  begin
    Px := S.Color;
    LabPxFromRgb8(Px);
    V[0] := Px.R / 2.55;
    V[1] := Px.G - 128;
    V[2] := Px.B - 128;
  end;
end;

procedure PutEntry(var T: TLabGmTable; I: Integer; L, A, B: Double);
begin
  T[I * 3] := L;
  T[I * 3 + 1] := A;
  T[I * 3 + 2] := B;
end;

(* Perceptual, Linear, Smooth (and Stripes): the RGB ramp Photoshop's RGB
   Gradient Map draws (ImgGradMap.GmBuildTable), taken to Lab, with each
   stop moved onto its own Lab and the move spread linearly between the
   stops (as ImgLabFx does for fills). NO PHOTOSHOP REFERENCE. *)
function LabGmMixed(const X: TGradMapX; Reverse: Boolean; out T: TLabGmTable): Boolean;
var
  RT: TGmTable;
  I, K, M, Ch: Integer;
  Px: TPixel;
  Zs: array of Double;
  Corr: array of TLabVec;
  V, W: TLabVec;
  Z, U, Dl: Double;
  S: TGmStopArray;
  Tmp: TGmStop;
begin
  T := nil;
  Result := False;
  M := Length(X.Stops);
  if M = 0 then Exit;
  GmBuildTable(X, False, LabGmSize, RT);
  if Length(RT) <> (LabGmSize + 1) * 3 then Exit;
  SetLength(T, (LabGmSize + 1) * 3);
  for I := 0 to LabGmSize do
  begin
    Px := MakePixel(EnsureRange(Round(RT[I * 3] * 255), 0, 255), EnsureRange(Round(RT[I * 3 + 1] * 255), 0, 255),
      EnsureRange(Round(RT[I * 3 + 2] * 255), 0, 255));
    LabPxFromRgb8(Px);
    PutEntry(T, I, Px.R / 2.55, Px.G - 128, Px.B - 128);
  end;
  (* the stops by location *)
  S := Copy(X.Stops, 0, M);
  for I := 1 to M - 1 do
  begin
    Tmp := S[I];
    K := I - 1;
    while (K >= 0) and (S[K].Loc > Tmp.Loc) do
    begin
      S[K + 1] := S[K];
      Dec(K);
    end;
    S[K + 1] := Tmp;
  end;
  if X.Method <> 'GIMs' then
  begin
    SetLength(Zs, M);
    SetLength(Corr, M);
    for K := 0 to M - 1 do
    begin
      Zs[K] := EnsureRange(S[K].Loc / 4096, 0, 1);
      StopLab(S[K], V);
      Px := S[K].Color;
      LabPxFromRgb8(Px);
      W[0] := Px.R / 2.55;
      W[1] := Px.G - 128;
      W[2] := Px.B - 128;
      for Ch := 0 to 2 do Corr[K][Ch] := V[Ch] - W[Ch];
    end;
    for I := 0 to LabGmSize do
    begin
      Z := I / LabGmSize;
      for Ch := 0 to 2 do
      begin
        if Z <= Zs[0] then Dl := Corr[0][Ch]
        else if Z >= Zs[M - 1] then Dl := Corr[M - 1][Ch]
        else
        begin
          K := 0;
          while (K < M - 2) and (Z >= Zs[K + 1]) do Inc(K);
          if Zs[K + 1] - Zs[K] > 1e-12 then U := (Z - Zs[K]) / (Zs[K + 1] - Zs[K]) else U := 1;
          Dl := Corr[K][Ch] + U * (Corr[K + 1][Ch] - Corr[K][Ch]);
        end;
        T[I * 3 + Ch] := T[I * 3 + Ch] + Dl;
      end;
    end;
  end
  else
    (* Stripes: each stop's own Lab from its location on *)
    for I := 0 to LabGmSize do
    begin
      K := 0;
      for M := 0 to High(S) do
        if I / LabGmSize * 4096 >= S[M].Loc - 1e-6 then K := M;
      StopLab(S[K], V);
      PutEntry(T, I, V[0], V[1], V[2]);
    end;
  for I := 0 to LabGmSize do
  begin
    T[I * 3] := EnsureRange(T[I * 3], 0, 100);
    T[I * 3 + 1] := EnsureRange(T[I * 3 + 1], -128, 127);
    T[I * 3 + 2] := EnsureRange(T[I * 3 + 2], -128, 127);
  end;
  if Reverse then ReverseTable(T);
  Result := True;
end;

(* noise: the channels of Photoshop's generator (ImgNoiseGrad) as Lab for
   the Lab model, RGB and HSB read as Adobe RGB (1998), as lab14 found for
   noise fills (ImgLabFx.LabFxGradientTable). NO PHOTOSHOP REFERENCE for a
   Gradient Map. *)
function LabGmNoise(const X: TGradMapX; Reverse: Boolean; out T: TLabGmTable): Boolean;
var
  G: TFxGradient;
  LT: TLabVecArr;
  Al: TFxSingleArray;
  I, C: Integer;
begin
  G := FxGradientDefault(clBlackPx, clWhitePx);
  G.Noise := True;
  G.NSeed := X.Seed;
  G.NRough := EnsureRange(X.Roughness / 4096, 0, 1);
  if X.Model = GmModelHSB then G.NModel := NoiseModelHSB
  else if X.Model = GmModelLab then G.NModel := NoiseModelLab
  else G.NModel := NoiseModelRGB;
  G.NRestrict := X.RestrictColors;
  G.NTransp := False;
  for C := 0 to 3 do
  begin
    G.NMin[C] := X.MinC[C] / GmRangeMax;
    G.NMax[C] := X.MaxC[C] / GmRangeMax;
  end;
  LabFxGradientTable(nil, G, '', NoiseEntries - 1, LT, Al);
  SetLength(T, (LabGmSize + 1) * 3);
  for I := 0 to LabGmSize do
  begin
    C := EnsureRange(Round(I / LabGmSize * (NoiseEntries - 1)), 0, NoiseEntries - 1);
    PutEntry(T, I, LT[C][0], LT[C][1], LT[C][2]);
  end;
  if Reverse then ReverseTable(T);
  Result := True;
end;
(* ---- end lab15 ---- *)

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
  (* ---- lab15 ---- noise and the methods mixed in RGB *)
  if X.Noise then
  begin
    Result := LabGmNoise(X, P.GradReverse, T);
    Exit;
  end;
  if (X.Method <> '') and (X.Method <> GmMethodClassic) then
  begin
    Result := LabGmMixed(X, P.GradReverse, T);
    Exit;
  end;
  (* ---- end lab15 ---- *)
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
