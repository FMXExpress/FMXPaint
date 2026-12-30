unit ImgFxStroke;

(*
  FMXPaint - the stroke layer effect as Photoshop composites it, measured
  against the merged images Photoshop stores in its files (the psd-tools
  test corpus).

  Inside and centre strokes knock the layer out (FxStrokeKnock)
  - The part of a stroke inside the shape does not go over the layer's
    pixels: it replaces them. Under it the layer is cut away, whatever the
    stroke's opacity or blend mode, and the stroke is blended onto what is
    below the layer, like its outside part. A 30 % Multiply stroke darkens
    the backdrop, not the layer's fill (layer_comps, shape 4: the fill's
    white is gone from under its 1 px centre stroke).
  - The cut is the shape eroded by the stroke's inner width w (the size,
    or half of it for a centred stroke), read off the stroke's signed
    distance D as K = clamp(D + w + 0.5); the layer keeps E = A (1 - K) of
    its alpha A. On the edge pixel of a centred 1 px stroke (D = 0.5 - A)
    E = A (A - 0.5): Photoshop's fill shows through by that much there.
  - The stroke covers the band (the coverage it always had), but no more
    of the pixel than the layer leaves: S = min(band, 1 - E). Both are
    multiplied by the paint's own alpha (a gradient or pattern stroke).
  - At 100 % Normal over an opaque shape this is what drawing the inside
    part over the layer gave; it differs at the edge pixels of thin
    centred strokes and wherever the stroke is not opaque Normal.

  Classic smoothness at a stop the colour turns back at (FxClassicBend)
  - Classic smoothness eases each stop-to-stop segment as the cubic
    Hermite h01 + m (h10 + h11), m = 1 - k, k = smoothness / 200: the
    (1 - k) u + k smoothstep(u) bend.
  - At a stop where the gradient's colour runs back the way it came (the
    chords before and after it point within about 25 degrees of opposite:
    cosine < -0.9) Photoshop gives that end of the segment the tangent
    1 - 2k instead, 0 at full smoothness: the colour rests on the stop like
    a peak. stroke-effects "Gradient" (blue, yellow, blue at 10/50/90 %)
    then matches to 1 level where the plain bend was 19 off, and
    layer_comps, shape 5 (red, dark red, red) gains as well. Stops whose
    chords turn by less (the rainbow of effect-stroke-gradient, cosine
    -0.66 and above) keep the plain bend: flattening them there is worse.

  Patterns turned half way and scaled up (FxPatternHalfTurn)
  - Photoshop resamples the tile on its own, its edges clamped (not
    wrapped), to the scaled size, then turns it and tiles the result: the
    seams between tiles show. Its resampling is a 4-tap filter; fitted
    on pattern-rotated-scale "overlay-200-180" (a 40 px noise tile at
    200 %, 180 degrees) by least squares it is, at phase 1/4, taps -1..2:
    -0.034, 0.778, 0.318, -0.064 (mirrored at 3/4), separable (the second
    singular value of each fitted 4 x 4 kernel is under 1 % of the first).
    It is no Mitchell-Netravali cubic (the best of those is 0.03 off). At
    other phases the weights are read off that table by distance
    (linearly, 1 at 0, 0 at 1 and 2), normalised: only 2x is checked.
  - The turned tile's columns run (W - 1) - (x - ax) mod W and its rows
    (H - 2) - (y - ay - 1) mod H (W, H: the scaled size); the row -1
    samples the tile's clamped edge.
  - Upright scaled patterns keep the wrapped linear (or block) sampling
    Photoshop uses there (patterns.psd at 200 % matches), and other
    angles the bilinear turn about the anchor.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Math, ImgCore, ImgLayerFx;

(* the stroke band (Band) and the cut of the layer under it (Cut), both
   0..1, from the signed distance D (positive outside) of N pixels, for a
   stroke of Size pixels at Position (1 inside, 2 centre) *)
procedure FxStrokeKnock(const D: TFxSingleArray; N: Integer; Size: Double; Position: Integer;
  out Band, Cut: TFxSingleArray);

(* Band := min(Band, 1 - A (1 - Cut)): the stroke where the layer is cut
   away; A = the layer's alpha (0..1) *)
procedure FxStrokeKnockBand(var Band: TFxSingleArray; const Cut, A: TFxSingleArray);

(* does the colour turn back at stop I (not an end stop)? *)
function FxClassicTurn(const G: TFxGradient; I: Integer): Boolean;

(* Classic segment parameter U (0..1, midpoint applied) bent for
   smoothness BendK (0..0.5), with Turn0 / Turn1 the turning ends *)
function FxClassicBend(U, BendK: Double; Turn0, Turn1: Boolean): Double;

(* pattern colour and alpha over WR for a pattern at a half turn scaled
   up by Sc (> 1), tiled from (AX, AY); False when it does not apply *)
function FxPatternHalfTurn(Pat: TRaster; Sc, Angle, AX, AY: Double; const WR: TIntRect;
  var Col, Alpha: TFxSingleArray): Boolean;

implementation

const
  TurnCos = -0.9;

function FxClassicTurn(const G: TFxGradient; I: Integer): Boolean;
var
  AR, AG, AB, BR, BG, BB, NA, NB: Double;
begin
  Result := False;
  if (I <= 0) or (I >= High(G.Stops)) then Exit;
  if (G.Stops[I].Loc <= G.Stops[I - 1].Loc) or (G.Stops[I + 1].Loc <= G.Stops[I].Loc) then Exit;
  AR := G.Stops[I].Color.R - G.Stops[I - 1].Color.R;
  AG := G.Stops[I].Color.G - G.Stops[I - 1].Color.G;
  AB := G.Stops[I].Color.B - G.Stops[I - 1].Color.B;
  BR := G.Stops[I + 1].Color.R - G.Stops[I].Color.R;
  BG := G.Stops[I + 1].Color.G - G.Stops[I].Color.G;
  BB := G.Stops[I + 1].Color.B - G.Stops[I].Color.B;
  NA := Sqrt(AR * AR + AG * AG + AB * AB);
  NB := Sqrt(BR * BR + BG * BG + BB * BB);
  if (NA < 1e-9) or (NB < 1e-9) then Exit;
  Result := (AR * BR + AG * BG + AB * BB) / (NA * NB) < TurnCos;
end;

function FxClassicBend(U, BendK: Double; Turn0, Turn1: Boolean): Double;
var
  M0, M1, U2, U3: Double;
begin
  U := EnsureRange(U, 0, 1);
  BendK := EnsureRange(BendK, 0, 0.5);
  if Turn0 then M0 := 1 - 2 * BendK else M0 := 1 - BendK;
  if Turn1 then M1 := 1 - 2 * BendK else M1 := 1 - BendK;
  U2 := U * U;
  U3 := U2 * U;
  Result := (3 * U2 - 2 * U3) + M0 * (U3 - 2 * U2 + U) + M1 * (U3 - U2);
end;


procedure FxStrokeKnock(const D: TFxSingleArray; N: Integer; Size: Double; Position: Integer;
  out Band, Cut: TFxSingleArray);
var
  I: Integer;
  Lo, Hi, Inner: Double;
begin
  SetLength(Band, N);
  SetLength(Cut, N);
  if Position = 2 then
  begin
    Lo := -Size / 2;
    Hi := Size / 2;
  end
  else
  begin
    Lo := -Size;
    Hi := 0;
  end;
  Inner := -Lo;
  for I := 0 to N - 1 do
  begin
    if Size <= 0 then
    begin
      Band[I] := 0;
      Cut[I] := 0;
      Continue;
    end;
    Band[I] := EnsureRange(Hi - D[I] + 0.5, 0, 1) * EnsureRange(D[I] - Lo + 0.5, 0, 1);
    Cut[I] := EnsureRange(D[I] + Inner + 0.5, 0, 1);
  end;
end;

procedure FxStrokeKnockBand(var Band: TFxSingleArray; const Cut, A: TFxSingleArray);
var
  I: Integer;
  E: Double;
begin
  for I := 0 to High(Band) do
  begin
    E := A[I] * (1 - Cut[I]);
    if Band[I] > 1 - E then Band[I] := Max(1 - E, 0);
  end;
end;

type
  TKernel4 = array[0..3] of Double;

(* the measured kernel, by distance *)
function KernelAt(D: Double): Double;
const
  KD: array[0..6] of Double = (0, 0.25, 0.75, 1, 1.25, 1.75, 2);
  KV: array[0..6] of Double = (1, 0.7778, 0.3178, 0, -0.0337, -0.0637, 0);
var
  I: Integer;
begin
  D := Abs(D);
  Result := 0;
  if D >= 2 then Exit;
  for I := 0 to 5 do
    if D <= KD[I + 1] then
    begin
      Result := KV[I] + (KV[I + 1] - KV[I]) * (D - KD[I]) / (KD[I + 1] - KD[I]);
      Exit;
    end;
end;

procedure Weights(T: Double; out K: TKernel4);
var
  S: Double;
  I: Integer;
begin
  K[0] := KernelAt(1 + T);
  K[1] := KernelAt(T);
  K[2] := KernelAt(1 - T);
  K[3] := KernelAt(2 - T);
  S := K[0] + K[1] + K[2] + K[3];
  if Abs(S) < 1e-9 then S := 1;
  for I := 0 to 3 do K[I] := K[I] / S;
end;

(* for each output index along an axis: the 4 source taps and weights *)
procedure AxisTaps(Start, Count, Size, Scaled, First: Integer; Lead: Integer; Sc: Double;
  var Idx: TFxIntArray; var Wt: TFxSingleArray);
var
  I, K, F, Q, T: Integer;
  Src: Double;
  Kw: TKernel4;
begin
  SetLength(Idx, Count * 4);
  SetLength(Wt, Count * 4);
  for I := 0 to Count - 1 do
  begin
    K := (Start + I - First - Lead) mod Scaled;
    if K < 0 then Inc(K, Scaled);
    K := Scaled - 1 - Lead - K;
    Src := (K + 0.5) / Sc - 0.5;
    F := Floor(Src);
    Weights(Src - F, Kw);
    for Q := 0 to 3 do
    begin
      T := EnsureRange(F - 1 + Q, 0, Size - 1);
      Idx[I * 4 + Q] := T;
      Wt[I * 4 + Q] := Kw[Q];
    end;
  end;
end;

function FxPatternHalfTurn(Pat: TRaster; Sc, Angle, AX, AY: Double; const WR: TIntRect;
  var Col, Alpha: TFxSingleArray): Boolean;
var
  A: Double;
  PW, PH, SW, SH, W, H, X, Y, I, Q, Q2, C: Integer;
  XI, YI: TFxIntArray;
  XW, YW: TFxSingleArray;
  Rows: TFxSingleArray;
  V: array[0..3] of Double;
  P: TPixel;
  Wy: Double;
begin
  Result := False;
  if (Pat = nil) or (Pat.Width = 0) or (Pat.Height = 0) or (Sc <= 1 + 1e-9) then Exit;
  A := Angle - 360 * Floor(Angle / 360);
  if Abs(A - 180) > 1e-6 then Exit;
  Result := True;
  PW := Pat.Width;
  PH := Pat.Height;
  SW := Max(1, Round(PW * Sc));
  SH := Max(1, Round(PH * Sc));
  W := RectWidth(WR);
  H := RectHeight(WR);
  SetLength(Col, W * H * 3);
  SetLength(Alpha, W * H);
  AxisTaps(WR.Left, W, PW, SW, Round(AX), 0, Sc, XI, XW);
  AxisTaps(WR.Top, H, PH, SH, Round(AY), 1, Sc, YI, YW);
  (* across first: every pattern row at the output columns *)
  SetLength(Rows, PH * W * 4);
  for Y := 0 to PH - 1 do
    for X := 0 to W - 1 do
    begin
      for C := 0 to 3 do V[C] := 0;
      for Q := 0 to 3 do
      begin
        P := Pat.Data[Y * PW + XI[X * 4 + Q]];
        V[0] := V[0] + P.R * XW[X * 4 + Q];
        V[1] := V[1] + P.G * XW[X * 4 + Q];
        V[2] := V[2] + P.B * XW[X * 4 + Q];
        V[3] := V[3] + P.A * XW[X * 4 + Q];
      end;
      for C := 0 to 3 do Rows[(Y * W + X) * 4 + C] := V[C];
    end;
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
    begin
      for C := 0 to 3 do V[C] := 0;
      for Q := 0 to 3 do
      begin
        Q2 := (YI[Y * 4 + Q] * W + X) * 4;
        Wy := YW[Y * 4 + Q];
        for C := 0 to 3 do V[C] := V[C] + Rows[Q2 + C] * Wy;
      end;
      I := Y * W + X;
      Col[I * 3] := EnsureRange(V[0] / 255, 0, 1);
      Col[I * 3 + 1] := EnsureRange(V[1] / 255, 0, 1);
      Col[I * 3 + 2] := EnsureRange(V[2] / 255, 0, 1);
      Alpha[I] := EnsureRange(V[3] / 255, 0, 1);
    end;
end;

end.
