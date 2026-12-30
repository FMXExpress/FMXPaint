unit ImgExposure;

(*
  FMXPaint - the Exposure adjustment's formula (adjmore workstream).

  8 and 16-bit documents (gamma-encoded values v 0..1), as before and as
  Photoshop does for them (the image's tone curve approximated by 2.2):
      l   = v ^ 2.2
      out = (max(0, l 2^Exposure + Offset)) ^ (1 / Gamma) ^ (1 / 2.2)

  32-bit documents (Linear = True): Photoshop applies exposure, offset and
  gamma straight to the linear-light floats:
      out = (max(0, v 2^Exposure + Offset)) ^ (1 / Gamma)
  FMXPaint opens a 32-bit file as a 16-bit document holding the linear
  values (ImgPsd), and an Exposure layer read from such a file is set to
  Linear. Values above 1 are clipped when the file is read, so a negative
  exposure cannot bring back highlights that were brighter than white in
  the 32-bit file (Photoshop keeps them).

  Gamma is clamped to 0.01 .. 9.99 as Photoshop does.

  GREYSCALE documents (greyadj; ExposureMapGrey): Photoshop linearises a
  grey value through the tone curve of the file's grey profile (the
  'kTRC' of the embedded ICC profile; Photoshop's default grey working
  space is "Dot Gain 20%"), not through 2.2:
      l   = TRC(v)
      out = TRC^-1(min(1, max(0, l 2^Exposure + Offset))) ^ (1 / Gamma)
  TRC is the profile's table, linearly interpolated (and inverted by
  linear interpolation). Without a profile, TRC(v) = v ^ 1.75 (within
  0.003 of "Dot Gain 20%" everywhere). Checked on psd-tools'
  adjustments/exposure_grayscale.psd (four Exposure layers, every input
  level present): with the file's own table max 3 levels (at the darkest
  inputs), mean 0.02; with gamma 1.75, max 3, mean 0.3; with 2.2 (the RGB
  form), max 26.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Math;

type
  (* a grey profile's tone curve: entries 0..65535 for inputs spread evenly
     over 0..1 (at least 2); empty = v ^ 1.75 *)
  TExpTrc = array of Word;

const
  ExpGreyGamma = 1.75;
  ExpGammaMin = 0.01;
  ExpGammaMax = 9.99;

(* V 0..1 -> 0..1 *)
function ExposureMap(V, Exposure, Offset, Gamma: Double; Linear: Boolean): Double;
(* greyscale documents (Trc: the grey profile's curve, empty = gamma 1.75) *)
function ExposureMapGrey(V, Exposure, Offset, Gamma: Double; const Trc: TExpTrc): Double;
(* Trc at V (0..1) and its inverse *)
function ExpTrcEval(const Trc: TExpTrc; V: Double): Double;
function ExpTrcInverse(const Trc: TExpTrc; Y: Double): Double;
(* the 'kTRC' tag of an ICC grey profile as a table (gamma curves become
   256 entries); False when the profile has none *)
function ExpTrcFromIcc(const Icc: array of Byte; out Trc: TExpTrc): Boolean;

implementation

function ExposureMap(V, Exposure, Offset, Gamma: Double; Linear: Boolean): Double;
var
  M, G, L: Double;
begin
  M := Power(2, EnsureRange(Exposure, -20, 20));
  G := EnsureRange(Gamma, ExpGammaMin, ExpGammaMax);
  if V < 0 then V := 0;
  if Linear then
  begin
    L := V * M + Offset;
    if L <= 0 then Exit(0);
    Result := Power(L, 1 / G);
  end
  else
  begin
    L := Power(V, 2.2) * M + Offset;
    if L <= 0 then Exit(0);
    Result := Power(Power(L, 1 / 2.2), 1 / G);
  end;
  if Result > 1 then Result := 1;
end;

function ExpTrcEval(const Trc: TExpTrc; V: Double): Double;
var
  N, I: Integer;
  F: Double;
begin
  if V <= 0 then Exit(0);
  if V >= 1 then Exit(1);
  N := Length(Trc);
  if N < 2 then Exit(Power(V, ExpGreyGamma));
  F := V * (N - 1);
  I := Trunc(F);
  if I >= N - 1 then I := N - 2;
  F := F - I;
  Result := (Trc[I] + (Trc[I + 1] - Trc[I]) * F) / 65535;
end;

function ExpTrcInverse(const Trc: TExpTrc; Y: Double): Double;
var
  N, Lo, Hi, M: Integer;
  A, B: Double;
begin
  if Y <= 0 then Exit(0);
  if Y >= 1 then Exit(1);
  N := Length(Trc);
  if N < 2 then Exit(Power(Y, 1 / ExpGreyGamma));
  Y := Y * 65535;
  (* the last entry at or below Y (the table rises) *)
  Lo := 0;
  Hi := N - 1;
  if Y <= Trc[0] then Exit(0);
  if Y >= Trc[N - 1] then Exit(1);
  while Hi - Lo > 1 do
  begin
    M := (Lo + Hi) div 2;
    if Trc[M] <= Y then Lo := M else Hi := M;
  end;
  A := Trc[Lo];
  B := Trc[Hi];
  if B > A then Result := (Lo + (Y - A) / (B - A)) / (N - 1)
  else Result := Lo / (N - 1);
end;

function ExposureMapGrey(V, Exposure, Offset, Gamma: Double; const Trc: TExpTrc): Double;
var
  M, G, L: Double;
begin
  M := Power(2, EnsureRange(Exposure, -20, 20));
  G := EnsureRange(Gamma, ExpGammaMin, ExpGammaMax);
  L := ExpTrcEval(Trc, V) * M + Offset;
  if L <= 0 then Exit(0);
  if L > 1 then L := 1;
  Result := Power(ExpTrcInverse(Trc, L), 1 / G);
  if Result > 1 then Result := 1;
end;

function ExpTrcFromIcc(const Icc: array of Byte; out Trc: TExpTrc): Boolean;
var
  N, I, Ofs, Sz, Cnt, Lim: Integer;
  G: Double;

  function U32(P: Integer): Cardinal;
  begin
    Result := (Cardinal(Icc[P]) shl 24) or (Cardinal(Icc[P + 1]) shl 16) or
      (Cardinal(Icc[P + 2]) shl 8) or Icc[P + 3];
  end;

begin
  Result := False;
  Trc := nil;
  Lim := Length(Icc);
  if Lim < 132 then Exit;
  (* data colour space 'GRAY' *)
  if U32(16) <> $47524159 then Exit;
  N := U32(128);
  if (N < 0) or (N > 1000) or (132 + N * 12 > Lim) then Exit;
  for I := 0 to N - 1 do
    if U32(132 + I * 12) = $6B545243 then (* 'kTRC' *)
    begin
      Ofs := U32(136 + I * 12);
      Sz := U32(140 + I * 12);
      if (Ofs < 0) or (Sz < 12) or (Int64(Ofs) + Sz > Lim) then Exit;
      if U32(Ofs) <> $63757276 then Exit; (* 'curv'; 'para' is not read *)
      Cnt := U32(Ofs + 8);
      if (Cnt < 0) or (12 + Int64(Cnt) * 2 > Sz) then Exit;
      if Cnt <= 1 then
      begin
        if Cnt = 0 then G := 1
        else G := ((Icc[Ofs + 12] shl 8) or Icc[Ofs + 13]) / 256;
        if G <= 0 then Exit;
        SetLength(Trc, 256);
        for N := 0 to 255 do Trc[N] := Round(65535 * Power(N / 255, G));
      end
      else
      begin
        SetLength(Trc, Cnt);
        for N := 0 to Cnt - 1 do Trc[N] := (Icc[Ofs + 12 + N * 2] shl 8) or Icc[Ofs + 13 + N * 2];
        (* a falling table (some profiles store ink) is not used *)
        if Trc[Cnt - 1] < Trc[0] then
        begin
          Trc := nil;
          Exit;
        end;
      end;
      Exit(True);
    end;
end;

end.
