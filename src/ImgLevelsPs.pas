unit ImgLevelsPs;

(*
  FMXPaint - the midtone (gamma) curve of Levels as Photoshop draws it
  (greyadj workstream).

  With x the input after the black / white points (0..1) and g the gamma
  slider, the textbook curve is x ^ (1 / g). For g > 1 (brightening) that
  curve is infinitely steep at black; Photoshop is not: near black its
  curve is a straight line through 0,
      y = s x            for x < c
      y = x ^ (1 / g)    for x >= c,     s = 2 g - 1/2,  c = s ^ (1 / (1/g - 1))
  (c is where the line meets the power curve, so the curve is continuous).
  g <= 1: the plain power curve.

  Derived from Photoshop's own renderings in the MIT-licensed psd-tools
  corpus: adjustments/levels_grayscale.psd (gammas 1.52 with black point
  39, 1.78 with black point 44: Photoshop's output just above the black
  point is up to 11 levels below the power curve, then rises linearly
  with slope about 2.6 and 3.3 per unit) and adjustments/levels_rgb.psd
  (blue gamma 2.12 under a linear master: slope about 4; gamma 1.22: a
  short toe). A line from the origin with slope s, joined to the power
  curve where they meet, fits those four gammas with s = 2 g - 1/2 (best
  linear fit; every table entry of the 16 channel/master combinations of
  the two files within 3 levels, against 11 for the power curve). Only
  those four gamma values above 1 were seen; s between them is the same
  straight line, not measured. Photoshop's actual construction is not
  published.
  (cmyk15) Replaced by the toe Patchy (MIT) fitted on Photoshop 2026
  ramps at gammas 1.2 to 9.99 (within 3/65535 up to gamma 3): below
  t = 2 ^ (-g - 1 / (g - 1)) a cubic Hermite segment from black with
  slope 2 ^ g that meets the power curve in value and slope at t. CMYK
  Levels run on the stored values, where saturated inks sit in the toe:
  Patchy's adjustment-records cmyk.psd (eleven stacked Levels) max 25 ->
  23, mean 7.89 -> 6.51 (with the adjustments' vector masks of the lab15
  workstream: max 8 -> 3, mean 2.33 -> 0.58); psd-tools' levels_cmyk max
  12 -> 10, levels_grayscale 3 -> 2, levels_rgb mean 0.61 -> 0.59.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  Math;

(* the midtone curve at T (0..1, clamped) for gamma G (> 0) *)
function PsLevelsGamma(T, G: Double): Double;
(* cmyk15: the curve's slope at black, and where its toe meets the power
   curve (0 = no toe: G <= 1) *)
function PsLevelsToeSlope(G: Double): Double;
function PsLevelsToeEnd(G: Double): Double;

implementation

(* ---- cmyk15 ---- the toe as Patchy (MIT, SethRobinson/Patchy,
   src/core/adjustment_layer.cpp photoshop_levels_gamma) fits it on
   Photoshop 2026 ramps: below t = 2^(-g - 1/(g - 1)) a cubic Hermite
   segment leaves black at slope 2^g and meets the power curve in value
   and slope at t *)
function PsLevelsToeEnd(G: Double): Double;
begin
  if G <= 1 then Result := 0
  else Result := Power(2, -G - 1 / (G - 1));
end;

function PsLevelsToeSlope(G: Double): Double;
begin
  if G <= 1 then Result := 0
  else Result := Power(2, G);
end;

function PsLevelsGamma(T, G: Double): Double;
var
  P, TE, EV, ES, SS, U, U2, U3: Double;
begin
  if T <= 0 then Exit(0);
  if T >= 1 then Exit(1);
  if (G <= 0) or (G = 1) then Exit(T);
  P := 1 / G;
  if G > 1 then
  begin
    TE := PsLevelsToeEnd(G);
    if T < TE then
    begin
      EV := Power(TE, P);
      ES := P * EV / TE;
      SS := PsLevelsToeSlope(G);
      U := T / TE;
      U2 := U * U;
      U3 := U2 * U;
      Result := (U3 - 2 * U2 + U) * TE * SS + (3 * U2 - 2 * U3) * EV + (U3 - U2) * TE * ES;
      Exit;
    end;
  end;
  Result := Power(T, P);
end;
(* ---- end cmyk15 ---- *)

end.
