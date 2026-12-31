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
  - The tile's edge pixels (pat12): the sample position is held 0.075 px
    inside the tile's first and last pixel ((K + 0.5) / Sc - 0.5 would be
    -0.25 at 2x). Fitted on the same layer, where the seams between copies
    were 9 levels off on average and 13 % of the layer over 8: the edge
    column's weights come out as 0.94, 0.09, -0.03 on its first three
    source pixels by least squares; held positions from 0.05 to 0.1 fit
    alike. With it the layer is 1.3 mean, 0.7 % over 8, and the file
    matches. Only 2x is checked.
  - Upright scaled patterns keep the wrapped linear (or block) sampling
    Photoshop uses there (patterns.psd at 200 % matches).

  Patterns at other turns (FxPatternTurned; pat11)
  - Photoshop scales the tile first, on its own, to whole levels: up with
    the 4-tap filter above (edges clamped), down by the area average
    (webtoon pattern.psd at 50 %: closer than a cubic). It then turns that
    tile once and pastes copies of it at whole pixels: every copy is the
    same, the seams between them are crisp (the turn samples the tile
    with its edges clamped, not wrapped) and the inside is smooth.
  - The turn: th = -Angle (clockwise on the screen), the lattice
    a = (cos th, sin th) SW, b = (-sin th, cos th) SH (SW x SH: the scaled
    tile). A pixel belongs to the copy (I, J) its top left corner falls
    in, I = floor(((x - ax) cos th + (y - ay) sin th) / SW), J likewise;
    the copy's corner o = anchor + I a + J b is moved to whole pixels by
    its centre: Q = round(o + h) - round(h - t) (h = (a + b) / 2, t the
    least corner of the turned tile), and its content starts at
    Q - t + e. The pixel's centre is turned back into the tile and
    sampled with the a = -0.75 cubic, clamped, the result clipped to
    0..255.
  - e depends on the angle: (0.0715, -0.1125) px at 60 degrees modulo 90
    (fitted on psd-zoo pattern_angle_30 and pattern_overlay_angle,
    pattern_angle_negative_scale_200 at 200 %, webtoon pattern.psd at
    50 %; all four agree), about (0.15, -0.35) at 45 (psd-zoo
    stroke_pattern_angle), 0 at the right angles; linear between, which
    no file checks (FxPatternTurnPhase).
  - Fitted (mean difference per channel, Photoshop's own pixels):
    pattern_angle_30 1.1 (21.5 before), pattern_angle_negative_scale_200
    0.6 (13.2), webtoon 1.2 (6.3), pattern_overlay_angle 1.1 (21.6). pattern_angle_45_scale_50 stays 11.9 (50.6 before):
    neither this nor a turn before the scaling explains it.
  - Scaled up by a fraction (pattern-overlay-rotation "overlay-30-
    scale150", Krita pattern2 at 363 %) the copies are about a pixel off
    in a way the model does not explain: those keep the old sampling,
    the bilinear turn about the anchor, wrapped.
  - pat12, on those two: both patterns are 946 px, so each layer lies in
    one or two copies and only the copy's offset matters. With the
    offset fitted freely, the model (the 4-tap scaling, then the cubic
    turn) gives mean 0.42, max 3 on overlay-30-scale150 (red channel)
    and 1.6 on pattern2 (its seam included). The fitted offsets are
    (-0.81, -0.38) and (0.00, +0.40) px, against (0.07, 0.39) and
    (0.03, -0.24) from the placement rule and the 60 / 45 degree phases
    above; none of the rounding variants tried (centre, bounding box
    floor or ceiling, least corner) gives both. Two files at two
    angles do not fix a rule, so they stay on the old sampling.
  - pat12, psd-zoo pattern_angle_45_scale_50 (an 8 px tile after the
    scaling, 11.3 px across at 45 degrees): no turn kernel (cubic
    a = -0.25 .. -0.75, linear) and no phase on a 0.5 px grid from -1
    to 1 brings it under mean 11.9; the errors repeat with the whole-
    pixel copies, so it is their placement at this size that differs.

  Smooth gradients' opacity (FxSmoothAlphaTable; pat12)
  - The Smooth method eases opacity with the spline of its colours (the
    stops and the middles between them, the same end and inner
    tangents), run on the square root of the opacity and squared after.
    psd-zoo gradient_interp_smooth_transparency (one colour, 100 % to
    0 %): max 1, mean 0.70 (63 and 40.0 when opacity was mixed
    linearly). A square root lets a constant opacity stay constant; with
    only 0 and 100 % checked, squaring a linear mix would fit as well.
  - Not modelled: a Smooth stop the colour turns back at in a and b
    (effects/gradient-overlay-smooth "three-colors", red / green / blue:
    11 off before the green stop; even freely fitted tangents leave 3),
    and two stops at one location ("hard-edge": Photoshop holds about
    halfway between the outer and the inner colour on each side, 19 off).

  Classic gradients (FxClassicValue; pat13)
  - Each channel is a cubic Hermite curve between its stops whose
    tangents are Catmull-Rom's, (previous chord + chord) / 2 (a missing
    chord counts 0), pulled towards the chord by the smoothness, and the
    result is held to the segment's two end values; the midpoint maps
    each side of it linearly to half way. This is the model published by
    Ilia Malanin, "Photoshop Algorithms Arcana: Classic gradient
    interpolation" (pastila.org; Apache-2.0 companion code
    github.com/mayakwd/photoshop-algorithms-arcana-rs), written anew
    here. It gives the shapestroke turning-stop rule above for free (the
    tangent is 0 where the chords are opposite) and fixes the greyscale
    gradient fills: colormodes/4x4_16bit_grayscale and 4x4_32bit_grayscale
    match exactly (10 and 18 levels off before; a three-stop ramp gives
    50.0 and 172.4 half way along each segment, Photoshop 50.01 and
    172.39). The linear midpoint took effect-stroke-gradient (opacity
    midpoints 70 %, 20 %) from DIFFERS to MATCH and layer_comps from 17
    to 16 levels, against the power curve. Tangents from slopes scaled
    by the segments' lengths (same on evenly spaced stops) were worse on
    layer_params. Opacity stops keep the old bend: Catmull-Rom made
    effect-stroke-gradient and layer_params slightly worse there.

  Smooth gradients' turning stops and hard edges (pat13)
  - Each of the spline's colour components (OKLab L, a, b) is held to the
    range of its segment's two ends: where a component turns back at a
    stop (red / green / blue: L and b peak at green) the curve no longer
    overshoots. gradient-overlay-smooth "three-colors": max 11 -> 1.
  - Two stops at one location: the tangent at each of them is 2.5 times
    the chord across the edge, with no run in position
    (FxSmoothEdgeTangent); with the hold above, the colour rests near the
    middle before the edge and steps across it. Fitted on "hard-edge"
    (19 -> 5 levels; 0.75 to 0.85 in L all fit within 5): one layer, one
    rule.

  The box of an effect's gradient (FxHalfBounds; pat13)
  - Aligned gradient overlays and strokes span the box of the layer's
    pixels that are at least half covered, not of every pixel it touches:
    the antialiased top and bottom rows of effect-stroke-gradient's text
    (alpha 119) are outside it. Its noise stroke went from 49 to 2 levels
    off; no other corpus or reference file changed.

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

(* ---- pat11 ---- pattern colour and alpha over WR for a pattern turned
   by Angle (degrees, counter-clockwise) and scaled by Sc, tiled from
   (AX, AY) as copies of one turned tile (see the notes above); False
   when it does not apply (upright patterns) *)
function FxPatternTurned(Pat: TRaster; Sc, Angle, AX, AY: Double; const WR: TIntRect;
  var Col, Alpha: TFxSingleArray): Boolean;
(* the scaled tile Photoshop turns: SW x SH pixels, R G B A 0..255
   (whole numbers), from Pat scaled by Sc (Sc > 1: the measured 4-tap
   kernel, edges clamped; Sc < 1: the area average) *)
procedure FxPatternScaledTile(Pat: TRaster; Sc: Double; out SW, SH: Integer; out S: TFxSingleArray);
(* the sub-pixel offset of the turned tile in its copies, by angle *)
procedure FxPatternTurnPhase(Angle: Double; out EX, EY: Double);
(* ---- pat12 ---- the opacity of a Smooth gradient into T[I * 4 + 3]
   (T: N + 1 entries R G B A over 0..1, as FxGradientTable fills it) *)
procedure FxSmoothAlphaTable(const G: TFxGradient; N: Integer; var T: TFxSingleArray);
(* is this turn and scale (1 = 100 %) one a Photoshop
   reference checks to match (see the notes above)? *)
function FxPatternTurnChecked(Angle, Sc: Double): Boolean;
(* ---- end pat12 ---- *)
(* ---- pat13 ---- the Smooth spline's tangent (position, L, a, b) at a
   stop with another stop at its location (see the notes above) *)
procedure FxSmoothEdgeTangent(var TP, TL, TA, TB: Double);
(* the Classic curve of one channel on a segment from V0 to V1 at U
   (0..1, midpoint applied), Prev / Next the chords of the segments
   before and after it (0 at the ends), S the smoothness 0..1 *)
function FxClassicValue(V0, V1, Prev, Next, U, S: Double): Double;
(* the box (in WR's coordinates) of the pixels of Shape (WR's size, 0..1)
   at least half covered: the box a layer effect's gradient spans
   (Def when there are none) *)
function FxHalfBounds(const Shape: TFxSingleArray; const WR, Def: TIntRect): TIntRect;
(* ---- end pat13 ---- *)
(* the Stripes interpolation ('GIMs'): N + 1 entries R G B A 0..1 over
   0..1, each colour and opacity stop held from its location up to the
   next one's *)
procedure FxStripesTable(const G: TFxGradient; N: Integer; out T: TFxSingleArray);
(* ---- end pat11 ---- *)

implementation

const
  TurnCos = -0.9;
  (* pat12: how far inside its first (last) pixel the tile's edge pixel
     samples when the tile is scaled up for a half turn; fitted on
     pattern-rotated-scale "overlay-200-180" (0.05 .. 0.1 all fit) *)
  HalfTurnEdge = 0.075;
  (* pat13: the Smooth spline's tangent at a hard edge, as a multiple of
     the chord across the edge; fitted on gradient-overlay-smooth
     "hard-edge" (0.75 .. 0.85 of the 0.32 chord in L fit within 3) *)
  SmoothEdgeGain = 2.5;

(* ---- pat13 ---- *)
procedure FxSmoothEdgeTangent(var TP, TL, TA, TB: Double);
begin
  TP := 0;
  TL := TL * SmoothEdgeGain;
  TA := TA * SmoothEdgeGain;
  TB := TB * SmoothEdgeGain;
end;
function FxHalfBounds(const Shape: TFxSingleArray; const WR, Def: TIntRect): TIntRect;
var
  X, Y, W: Integer;
  L, T, R, B: Integer;
begin
  W := RectWidth(WR);
  L := MaxInt;
  T := MaxInt;
  R := -MaxInt;
  B := -MaxInt;
  for Y := 0 to RectHeight(WR) - 1 do
    for X := 0 to W - 1 do
      if Shape[Y * W + X] >= 0.5 then
      begin
        if X < L then L := X;
        if X > R then R := X;
        if Y < T then T := Y;
        if Y > B then B := Y;
      end;
  if R < L then Result := Def
  else Result := IntRect(L + WR.Left, T + WR.Top, R + 1 + WR.Left, B + 1 + WR.Top);
end;
function FxClassicValue(V0, V1, Prev, Next, U, S: Double): Double;
var
  C, M0, M1, T2, T3: Double;
begin
  C := V1 - V0;
  M0 := (1 - S) * C + S * (Prev + C) / 2;
  M1 := (1 - S) * C + S * (C + Next) / 2;
  T2 := U * U;
  T3 := T2 * U;
  Result := (2 * T3 - 3 * T2 + 1) * V0 + (T3 - 2 * T2 + U) * M0 + (3 * T2 - 2 * T3) * V1 + (T3 - T2) * M1;
  Result := EnsureRange(Result, Min(V0, V1), Max(V0, V1));
end;
(* ---- end pat13 ---- *)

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
    (* pat12: the edge pixels sample just inside the tile *)
    Src := EnsureRange(Src, HalfTurnEdge, Size - 1 - HalfTurnEdge);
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

(* ---- pat11 ---- turned patterns *)

type
  TAxisTap = record
    First, Count: Integer;  (* into TapIdx / TapWt *)
  end;
  TAxisTapArray = array of TAxisTap;

  TTurnTile = record
    PW, PH, SW, SH: Integer;
    Pat: TRaster;
    Whole: Boolean;              (* S built *)
    S: TFxSingleArray;
    XT, YT: TAxisTapArray;
    XI, YI: TFxIntArray;
    XW, YW: TFxSingleArray;
  end;

(* the taps along one axis: output K of Scaled from Size source pixels *)
procedure ScaleTaps(Size, Scaled: Integer; Sc: Double; out T: TAxisTapArray; out Idx: TFxIntArray;
  out Wt: TFxSingleArray);
var
  K, Q, N, I0, I: Integer;
  Src, Lo, Hi, W, Sum: Double;
  Kw: TKernel4;
begin
  SetLength(T, Scaled);
  SetLength(Idx, 0);
  SetLength(Wt, 0);
  N := 0;
  for K := 0 to Scaled - 1 do
  begin
    T[K].First := N;
    if Abs(Sc - 1) < 1e-9 then
    begin
      SetLength(Idx, N + 1);
      SetLength(Wt, N + 1);
      Idx[N] := EnsureRange(K, 0, Size - 1);
      Wt[N] := 1;
      Inc(N);
    end
    else if Sc > 1 then
    begin
      Src := (K + 0.5) / Sc - 0.5;
      I0 := Floor(Src);
      Weights(Src - I0, Kw);
      SetLength(Idx, N + 4);
      SetLength(Wt, N + 4);
      for Q := 0 to 3 do
      begin
        Idx[N] := EnsureRange(I0 - 1 + Q, 0, Size - 1);
        Wt[N] := Kw[Q];
        Inc(N);
      end;
    end
    else
    begin
      (* the source pixels under the output pixel, by the share covered *)
      Lo := K / Sc;
      Hi := Min((K + 1) / Sc, Size);
      if Hi <= Lo then Hi := Lo + 1;
      Sum := 0;
      I := Floor(Lo);
      while I < Hi do
      begin
        W := Min(Hi, I + 1) - Max(Lo, I);
        if W > 1e-12 then
        begin
          SetLength(Idx, N + 1);
          SetLength(Wt, N + 1);
          Idx[N] := EnsureRange(I, 0, Size - 1);
          Wt[N] := W;
          Sum := Sum + W;
          Inc(N);
        end;
        Inc(I);
      end;
      for Q := T[K].First to N - 1 do Wt[Q] := Wt[Q] / Sum;
    end;
    T[K].Count := N - T[K].First;
  end;
end;

procedure TilePixel(var TT: TTurnTile; SX, SY: Integer; var V: array of Double);
var
  A, B, C: Integer;
  P: TPixel;
  Wy, Wx: Double;
  Acc: array[0..3] of Double;
begin
  SX := EnsureRange(SX, 0, TT.SW - 1);
  SY := EnsureRange(SY, 0, TT.SH - 1);
  if TT.Whole then
  begin
    for C := 0 to 3 do V[C] := TT.S[(SY * TT.SW + SX) * 4 + C];
    Exit;
  end;
  for C := 0 to 3 do Acc[C] := 0;
  for A := TT.YT[SY].First to TT.YT[SY].First + TT.YT[SY].Count - 1 do
  begin
    Wy := TT.YW[A];
    for B := TT.XT[SX].First to TT.XT[SX].First + TT.XT[SX].Count - 1 do
    begin
      Wx := TT.XW[B] * Wy;
      P := TT.Pat.Data[TT.YI[A] * TT.PW + TT.XI[B]];
      Acc[0] := Acc[0] + P.R * Wx;
      Acc[1] := Acc[1] + P.G * Wx;
      Acc[2] := Acc[2] + P.B * Wx;
      Acc[3] := Acc[3] + P.A * Wx;
    end;
  end;
  for C := 0 to 3 do V[C] := EnsureRange(Round(Acc[C]), 0, 255);
end;

procedure TurnTileSetup(Pat: TRaster; Sc: Double; Build: Boolean; out TT: TTurnTile);
var
  X, Y, A, B, C: Integer;
  Row: TFxSingleArray;
  P: TPixel;
  W: Double;
  Acc: array[0..3] of Double;
begin
  TT.Pat := Pat;
  TT.PW := Pat.Width;
  TT.PH := Pat.Height;
  TT.SW := Max(1, Round(TT.PW * Sc));
  TT.SH := Max(1, Round(TT.PH * Sc));
  ScaleTaps(TT.PW, TT.SW, Sc, TT.XT, TT.XI, TT.XW);
  ScaleTaps(TT.PH, TT.SH, Sc, TT.YT, TT.YI, TT.YW);
  TT.Whole := Build and (Int64(TT.SW) * TT.SH <= 4194304);
  if not TT.Whole then Exit;
  (* across, then down; whole levels, as an 8-bit tile *)
  SetLength(Row, TT.PH * TT.SW * 4);
  for Y := 0 to TT.PH - 1 do
    for X := 0 to TT.SW - 1 do
    begin
      for C := 0 to 3 do Acc[C] := 0;
      for B := TT.XT[X].First to TT.XT[X].First + TT.XT[X].Count - 1 do
      begin
        P := Pat.Data[Y * TT.PW + TT.XI[B]];
        W := TT.XW[B];
        Acc[0] := Acc[0] + P.R * W;
        Acc[1] := Acc[1] + P.G * W;
        Acc[2] := Acc[2] + P.B * W;
        Acc[3] := Acc[3] + P.A * W;
      end;
      for C := 0 to 3 do Row[(Y * TT.SW + X) * 4 + C] := Acc[C];
    end;
  SetLength(TT.S, TT.SW * TT.SH * 4);
  for Y := 0 to TT.SH - 1 do
    for X := 0 to TT.SW - 1 do
    begin
      for C := 0 to 3 do Acc[C] := 0;
      for A := TT.YT[Y].First to TT.YT[Y].First + TT.YT[Y].Count - 1 do
      begin
        W := TT.YW[A];
        for C := 0 to 3 do Acc[C] := Acc[C] + Row[(TT.YI[A] * TT.SW + X) * 4 + C] * W;
      end;
      for C := 0 to 3 do TT.S[(Y * TT.SW + X) * 4 + C] := EnsureRange(Round(Acc[C]), 0, 255);
    end;
end;

procedure FxPatternScaledTile(Pat: TRaster; Sc: Double; out SW, SH: Integer; out S: TFxSingleArray);
var
  TT: TTurnTile;
  X, Y: Integer;
  V: array[0..3] of Double;
begin
  TurnTileSetup(Pat, Sc, True, TT);
  SW := TT.SW;
  SH := TT.SH;
  if TT.Whole then
  begin
    S := TT.S;
    Exit;
  end;
  SetLength(S, SW * SH * 4);
  for Y := 0 to SH - 1 do
    for X := 0 to SW - 1 do
    begin
      TilePixel(TT, X, Y, V);
      S[(Y * SW + X) * 4] := V[0];
      S[(Y * SW + X) * 4 + 1] := V[1];
      S[(Y * SW + X) * 4 + 2] := V[2];
      S[(Y * SW + X) * 4 + 3] := V[3];
    end;
end;

procedure FxPatternTurnPhase(Angle: Double; out EX, EY: Double);
const
  (* measured at a turn of 45 and 60 degrees (mod 90, clockwise on the
     screen); 0 at the right angles; linear between *)
  PA: array[0..3] of Double = (0, 45, 60, 90);
  PX: array[0..3] of Double = (0, 0.15, 0.0715, 0);
  PY: array[0..3] of Double = (0, -0.35, -0.1125, 0);
var
  F, T: Double;
  I: Integer;
begin
  F := -Angle;
  F := F - 90 * Floor(F / 90);
  EX := 0;
  EY := 0;
  for I := 0 to 2 do
    if (F >= PA[I]) and (F <= PA[I + 1]) then
    begin
      T := (F - PA[I]) / (PA[I + 1] - PA[I]);
      EX := PX[I] + (PX[I + 1] - PX[I]) * T;
      EY := PY[I] + (PY[I + 1] - PY[I]) * T;
      Exit;
    end;
end;

function Cubic75(T: Double): Double;
begin
  T := Abs(T);
  if T < 1 then Result := (1.25 * T - 2.25) * T * T + 1
  else if T < 2 then Result := ((-0.75 * T + 3.75) * T - 6) * T + 3
  else Result := 0;
end;

function FxPatternTurned(Pat: TRaster; Sc, Angle, AX, AY: Double; const WR: TIntRect;
  var Col, Alpha: TFxSingleArray): Boolean;
var
  TT: TTurnTile;
  W, H, X, Y, I, Q, R, C, IU, IV: Integer;
  Th, Ca, Sa, A0X, A0Y, B0X, B0Y, TLX, TLY, HX, HY, HalfX, HalfY, EX, EY: Double;
  PX, PY, TI, TJ, OX, OY, GX, GY, QX, QY, U, V, FU, FV: Double;
  WU, WV: array[0..3] of Double;
  Acc, S: array[0..3] of Double;
begin
  Result := False;
  if (Pat = nil) or (Pat.Width = 0) or (Pat.Height = 0) then Exit;
  if Abs(Angle - 360 * Round(Angle / 360)) < 1e-9 then Exit;
  (* scaled up by a fraction (150 %, 363 %): both such references are off
     by about a pixel of phase this does not explain; left to the old
     sampling *)
  if (Sc > 1 + 1e-9) and (Abs(Sc - Round(Sc)) > 1e-6) then Exit;
  Result := True;
  TurnTileSetup(Pat, Sc, True, TT);
  Th := -Angle * Pi / 180;
  Ca := Cos(Th);
  Sa := Sin(Th);
  A0X := Ca * TT.SW;
  A0Y := Sa * TT.SW;
  B0X := -Sa * TT.SH;
  B0Y := Ca * TT.SH;
  TLX := Min(Min(0, A0X), Min(B0X, A0X + B0X));
  TLY := Min(Min(0, A0Y), Min(B0Y, A0Y + B0Y));
  HX := (A0X + B0X) / 2;
  HY := (A0Y + B0Y) / 2;
  HalfX := HX - TLX;
  HalfY := HY - TLY;
  FxPatternTurnPhase(Angle, EX, EY);
  W := RectWidth(WR);
  H := RectHeight(WR);
  SetLength(Col, W * H * 3);
  SetLength(Alpha, W * H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
    begin
      (* the copy the pixel's corner falls in *)
      PX := X + WR.Left - AX;
      PY := Y + WR.Top - AY;
      TI := Floor((Ca * PX + Sa * PY) / TT.SW);
      TJ := Floor((-Sa * PX + Ca * PY) / TT.SH);
      OX := AX + TI * A0X + TJ * B0X;
      OY := AY + TI * A0Y + TJ * B0Y;
      (* the copy is placed at whole pixels by its centre *)
      GX := Floor(OX + HX + 0.5) - Floor(HalfX + 0.5) - TLX + EX;
      GY := Floor(OY + HY + 0.5) - Floor(HalfY + 0.5) - TLY + EY;
      QX := X + WR.Left + 0.5 - GX;
      QY := Y + WR.Top + 0.5 - GY;
      U := Ca * QX + Sa * QY - 0.5;
      V := -Sa * QX + Ca * QY - 0.5;
      IU := Floor(U);
      IV := Floor(V);
      FU := U - IU;
      FV := V - IV;
      for Q := 0 to 3 do
      begin
        WU[Q] := Cubic75(FU - (Q - 1));
        WV[Q] := Cubic75(FV - (Q - 1));
      end;
      for C := 0 to 3 do Acc[C] := 0;
      for R := 0 to 3 do
        for Q := 0 to 3 do
        begin
          TilePixel(TT, IU - 1 + Q, IV - 1 + R, S);
          for C := 0 to 3 do Acc[C] := Acc[C] + S[C] * WU[Q] * WV[R];
        end;
      I := Y * W + X;
      Col[I * 3] := EnsureRange(Acc[0] / 255, 0, 1);
      Col[I * 3 + 1] := EnsureRange(Acc[1] / 255, 0, 1);
      Col[I * 3 + 2] := EnsureRange(Acc[2] / 255, 0, 1);
      Alpha[I] := EnsureRange(Acc[3] / 255, 0, 1);
    end;
end;
(* ---- pat12 ---- *)
procedure FxSmoothAlphaTable(const G: TFxGradient; N: Integer; var T: TFxSingleArray);
const
  EndPos = 0.75;
  EndVal = 0.45;
type
  TPt = record P, V: Double; end;
var
  Pts, Tans: array of TPt;
  St: TFxGradAlphaArray;
  Tmp: TFxGradAlpha;
  NP, I, K, J, Samples, NS, Q: Integer;
  P0, P1: TPt;
  BP, BV, AP, AV, RB, RA, Share, Tt, H00, H10, H01, H11, Z, F, V: Double;
  SPos, SVal: array of Double;
begin
  if Length(G.Alphas) = 0 then Exit;
  St := Copy(G.Alphas, 0, Length(G.Alphas));
  if Length(St) = 1 then
  begin
    SetLength(St, 2);
    St[1] := St[0];
    St[0].Loc := 0;
    St[1].Loc := 4096;
  end;
  for I := 1 to High(St) do
  begin
    Tmp := St[I];
    K := I - 1;
    while (K >= 0) and (St[K].Loc > Tmp.Loc) do
    begin
      St[K + 1] := St[K];
      Dec(K);
    end;
    St[K + 1] := Tmp;
  end;
  (* the stops and the middles between them, in position and the square
     root of the opacity *)
  NP := 0;
  SetLength(Pts, 2 * Length(St));
  P0.P := 0;
  P0.V := 0;
  for I := 0 to High(St) do
  begin
    P1.P := St[I].Loc / 4096;
    P1.V := Sqrt(EnsureRange(St[I].Opacity / 100, 0, 1));
    if (I > 0) and (P1.P > P0.P) then
    begin
      Pts[NP].P := (P0.P + P1.P) / 2;
      Pts[NP].V := (P0.V + P1.V) / 2;
      Inc(NP);
    end;
    Pts[NP] := P1;
    Inc(NP);
    P0 := P1;
  end;
  SetLength(Pts, NP);
  if NP < 2 then Exit;
  SetLength(Tans, NP);
  Tans[0].P := (Pts[1].P - Pts[0].P) * EndPos;
  Tans[0].V := (Pts[1].V - Pts[0].V) * EndVal;
  Tans[NP - 1].P := (Pts[NP - 1].P - Pts[NP - 2].P) * EndPos;
  Tans[NP - 1].V := (Pts[NP - 1].V - Pts[NP - 2].V) * EndVal;
  for I := 1 to NP - 2 do
  begin
    BP := Pts[I].P - Pts[I - 1].P;
    BV := Pts[I].V - Pts[I - 1].V;
    AP := Pts[I + 1].P - Pts[I].P;
    AV := Pts[I + 1].V - Pts[I].V;
    RB := Sqrt(Max(BP, 0));
    RA := Sqrt(Max(AP, 0));
    if RB + RA > 0 then Share := RA / (RB + RA) else Share := 0.5;
    Tans[I].P := Share * BP + (1 - Share) * AP;
    if (Abs(BV) < 1e-9) or (Abs(AV) < 1e-9) then Tans[I].V := 0
    else Tans[I].V := Share * BV + (1 - Share) * AV;
  end;
  Samples := Max(2048 div (NP - 1), 16);
  NS := (NP - 1) * Samples;
  SetLength(SPos, NS);
  SetLength(SVal, NS);
  Q := 0;
  for I := 0 to NP - 2 do
    for J := 0 to Samples - 1 do
    begin
      Tt := J / (Samples - 1);
      H00 := 2 * Tt * Tt * Tt - 3 * Tt * Tt + 1;
      H10 := Tt * Tt * Tt - 2 * Tt * Tt + Tt;
      H01 := -2 * Tt * Tt * Tt + 3 * Tt * Tt;
      H11 := Tt * Tt * Tt - Tt * Tt;
      Z := H00 * Pts[I].P + H10 * Tans[I].P + H01 * Pts[I + 1].P + H11 * Tans[I + 1].P;
      Z := EnsureRange(Z, Pts[I].P, Pts[I + 1].P);
      if (Q > 0) and (Z < SPos[Q - 1]) then Z := SPos[Q - 1];
      SPos[Q] := Z;
      SVal[Q] := H00 * Pts[I].V + H10 * Tans[I].V + H01 * Pts[I + 1].V + H11 * Tans[I + 1].V;
      Inc(Q);
    end;
  K := 0;
  for I := 0 to N do
  begin
    Z := I / N;
    while (K < NS - 1) and (SPos[K + 1] <= Z) do Inc(K);
    if Z <= SPos[0] then V := SVal[0]
    else if K >= NS - 1 then V := SVal[NS - 1]
    else
    begin
      if SPos[K + 1] - SPos[K] > 1e-12 then F := (Z - SPos[K]) / (SPos[K + 1] - SPos[K]) else F := 1;
      V := SVal[K] + EnsureRange(F, 0, 1) * (SVal[K + 1] - SVal[K]);
    end;
    V := EnsureRange(V, 0, 1);
    T[I * 4 + 3] := V * V;
  end;
end;

function FxPatternTurnChecked(Angle, Sc: Double): Boolean;
var
  A: Double;
begin
  A := Angle - 360 * Floor(Angle / 360);
  (* a half turn scaled up: pattern-rotated-scale "overlay-200-180" *)
  Result := (Abs(A - 180) < 1e-6) and (Sc > 1 + 1e-9);
end;
(* ---- end pat12 ---- *)

procedure FxStripesTable(const G: TFxGradient; N: Integer; out T: TFxSingleArray);
var
  I, K, J: Integer;
  Z: Double;
  C: TPixel;
begin
  SetLength(T, (N + 1) * 4);
  for I := 0 to N do
  begin
    Z := I / N * 4096;
    K := 0;
    for J := 1 to High(G.Stops) do
      if Z >= G.Stops[J].Loc then K := J;
    C := G.Stops[K].Color;
    T[I * 4] := C.R / 255;
    T[I * 4 + 1] := C.G / 255;
    T[I * 4 + 2] := C.B / 255;
    if Length(G.Alphas) = 0 then T[I * 4 + 3] := 1
    else
    begin
      K := 0;
      for J := 1 to High(G.Alphas) do
        if Z >= G.Alphas[J].Loc then K := J;
      T[I * 4 + 3] := EnsureRange(G.Alphas[K].Opacity / 100, 0, 1);
    end;
  end;
end;
(* ---- end pat11 ---- *)

end.
