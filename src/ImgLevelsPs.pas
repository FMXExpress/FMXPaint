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

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  Math;

(* the midtone curve at T (0..1, clamped) for gamma G (> 0) *)
function PsLevelsGamma(T, G: Double): Double;
(* the slope of the straight part near black (0 = none: G <= 1) *)
function PsLevelsToeSlope(G: Double): Double;

implementation

function PsLevelsToeSlope(G: Double): Double;
begin
  if G <= 1 then Result := 0
  else Result := 2 * G - 0.5;
end;

function PsLevelsGamma(T, G: Double): Double;
var
  P, S, C: Double;
begin
  if T <= 0 then Exit(0);
  if T >= 1 then Exit(1);
  if (G <= 0) or (G = 1) then Exit(T);
  P := 1 / G;
  if G > 1 then
  begin
    S := PsLevelsToeSlope(G);
    if S > 1 then
    begin
      C := Power(S, 1 / (P - 1));
      if T < C then Exit(S * T);
    end;
  end;
  Result := Power(T, P);
end;

end.
