unit ImgVibrance;

(*
  FMXPaint - Photoshop's legacy Vibrance adjustment ('vibA' without
  useLegacy false), as a fitted per-pixel model (comp12).

  Photoshop does not publish the formula. This is the model of the
  MIT-licensed Patchy editor (src/core/adjustment_layer.cpp,
  vibrance_transfer; docs/adjustment-kinds.md, "Vibrance"), fitted by its
  authors by least squares on Photoshop 2026 captures (a 64 x 68 colour
  grid at 14 settings, held out on 4096 random colours at 9 more), ported
  here with its constants. Copyright (c) the Patchy authors, MIT licence.

  In linear light each pixel is scaled by a gain k about a pivot grey P on
  its own grey axis, so its hue stays:
    high = max channel, low = min channel, s = 1 - low / high, v = vibrance / 100
    P = high * (1 - c0 * (1 - high)^c1 * s^c2 * (1 - s)^c3)
    dark = min(1, high / c4)^c5
    v < 0: k = 1 + v * (1 - 0.75 * dark * s^1.788)
    v > 0: k = 1 + w * 0.888 * dark * v^1.137 * (1 - s)^1.012 * s^0.597 * high^-0.423
    channel' = clamp(P + k * (channel - P), 0, 1)
  w is 0.83 for reds to oranges (see VibRedWeight). Then the Saturation
  slider moves each channel about the grey 0.288 R + 0.712 G (linear).

  (comp16) Two terms refitted for a boost of reds to oranges, whose
  red-sector depth D (Patchy's hue weight) now also scales with the amount
  and lowers the pivot: w = 1 - D (0.170 + 0.106 (1 - v)), P -= 0.738 D
  (1 - s) (high - low). Fitted (least squares, scipy) on Photoshop 2026's
  own values that Patchy (MIT) publishes in its test
  vibrance_matches_photoshop_2026_calibration (12 colours, the five
  settings with a boost) and on the corpus' Photoshop colours (psd-tools'
  smart-complex-four-10.psd at +25, read after the round 15 compositor
  made the colours under the Vibrance layer exact; psd-zoo's vibrance.psd
  at +50 / +20). On Photoshop's 180 boost values: mean 1.01 -> 0.68
  levels, max 10 -> 9, 107 -> 112 exact; leaving out each of the 12
  colours in turn and refitting, the left-out colour misses by 0.73 on
  average (max 9). The four corpus colours: within 1 level (were 2 to 3).
  A boost now uses this model for every pixel (comp12's HSB fit, made on
  colours the old compositor got slightly wrong, is no longer used).

  Its published tolerance against Photoshop: mean 0.4 to 2 levels, largest
  11 on held-out settings. The corpus checks (comp12): the four colours of
  psd-tools' smart-complex-four-10.psd (+25), the Vibrance -6 /
  Saturation +2 layer of fill_adjustments.psd, and psd-zoo's (CC0)
  vibrance.psd (+50 / +20).

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

(* R, G, B: encoded sRGB 0..1, changed in place (encoded, unrounded) *)
procedure VibranceLegacy(Vibrance, Saturation: Integer; var R, G, B: Double);

implementation

uses
  Math;

function ToLin(V: Double): Double;
begin
  if V < 0 then V := 0;
  if V > 1 then V := 1;
  if V <= 0.04045 then Result := V / 12.92
  else Result := Power((V + 0.055) / 1.055, 2.4);
end;

function ToEnc(V: Double): Double;
begin
  if V < 0 then V := 0;
  if V > 1 then V := 1;
  if V <= 0.0031308 then Result := 12.92 * V
  else Result := 1.055 * Power(V, 1 / 2.4) - 0.055;
end;

function Cl(V: Double): Double;
begin
  if V < 0 then Result := 0
  else if V > 1 then Result := 1
  else Result := V;
end;

function Pw(X, E: Double): Double;
begin
  if X <= 0 then Result := 0 else Result := Power(X, E);
end;

(* how far a colour is in the red to orange sector (0..1): 1 while red is
   the largest channel and green sits at most 0.522 of the way from the
   smallest to the largest, easing to 0 by 0.740 on the yellow side, and
   linearly across the red-magenta sector on the other (Patchy) *)
function VibRedDepth(R, G, B, Hi, Lo: Double): Double;
var
  Fr: Double;
begin
  Result := 0;
  if (R <> Hi) or (Hi <= Lo) then Exit;
  Fr := (G + B - Lo - Lo) / (Hi - Lo);
  if G >= B then Result := Cl((0.740 - Fr) / (0.740 - 0.522))
  else Result := 1 - Fr;
end;

procedure VibranceLegacy(Vibrance, Saturation: Integer; var R, G, B: Double);
var
  L: array[0..2] of Double;
  Hi, Lo, A, S, Piv, Dark, K, Gr, Sc, D: Double;
  C0, C1, C2, C3, C4, C5: Double;
  I: Integer;
begin
  Vibrance := EnsureRange(Vibrance, -100, 100);
  Saturation := EnsureRange(Saturation, -100, 100);
  L[0] := ToLin(R);
  L[1] := ToLin(G);
  L[2] := ToLin(B);
  Hi := Max(L[0], Max(L[1], L[2]));
  Lo := Min(L[0], Min(L[1], L[2]));
  if (Vibrance <> 0) and (Hi > 0) and (Hi > Lo) then
  begin
    A := Vibrance / 100;
    S := 1 - Lo / Hi;
    if A < 0 then
    begin
      C0 := 1.93; C1 := 0.863; C2 := 1.136; C3 := 0.800; C4 := 0.0488; C5 := 0.740;
    end
    else
    begin
      C0 := 0.890; C1 := 1.623; C2 := 2.663; C3 := 0.0669; C4 := 0.0747; C5 := 1.102;
    end;
    Piv := Hi * (1 - C0 * Pw(1 - Hi, C1) * Pw(S, C2) * Pw(1 - S, C3));
    Dark := Pw(Min(1, Hi / C4), C5);
    if A < 0 then K := 1 + A * (1 - 0.75 * Dark * Pw(S, 1.788))
    else
    begin
      (* ---- comp16 ---- reds to oranges: the boost's weight 1 - D (0.170
         + 0.106 (1 - v)) (Patchy: 1 - 0.170 D) and the pivot lowered by
         0.738 D (1 - s) (high - low) *)
      D := VibRedDepth(L[0], L[1], L[2], Hi, Lo);
      Piv := Piv - 0.738 * D * (1 - S) * (Hi - Lo);
      K := 1 + (1 - D * (0.170 + 0.106 * (1 - A))) * 0.888 * Dark * Pw(A, 1.137) *
        Pw(1 - S, 1.012) * Pw(S, 0.597) * Power(Hi, -0.423);
      (* ---- end comp16 ---- *)
    end;
    for I := 0 to 2 do L[I] := Cl(Piv + K * (L[I] - Piv));
  end;
  if Saturation <> 0 then
  begin
    Gr := 0.288 * L[0] + 0.712 * L[1];
    Sc := 1 + Saturation / 100;
    for I := 0 to 2 do L[I] := Gr + Sc * (L[I] - Gr);
  end;
  R := ToEnc(L[0]);
  G := ToEnc(L[1]);
  B := ToEnc(L[2]);
end;

end.
