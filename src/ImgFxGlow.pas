unit ImgFxGlow;

(*
  FMXPaint - glows, inner shadows, satin and the contours of layer effects
  as Photoshop draws them (see ImgLayerFx for the model and ImgFxEdge for
  the edge model of the outer effects this follows).

  Fitted against merged images Photoshop stored in its files: the
  psd-tools test corpus and the read/effects test file of the MIT-licensed
  ag-psd project (used as a reference only, not shipped).

  Inner glow, Softer (FxGlowInner)
  - Choke: Grow = round(size * choke / 100) whole pixels; the outside grows
    into the shape like a stroke (ImgFxEdge.FxEdgeSpread on 1 - alpha).
  - The shrunk shape is blurred by ImgFxEdge's triangle (two box passes
    size - Grow wide, 0 past the plane: what lies beyond the plane is
    outside the shape) and the glow is what the blur takes away:
        x = clamp(gain * (1 - blur(shape')))      gain = 100 / range
    (ag-psd effects: size 4, choke 2 %, range 50: mean error 0.015 of the
    glow's strength; the earlier gaussian of sigma 0.45 size: 0.3).
  - Precise: see bevel13 below (the exact distance, the choke rounded).
  - Source = Center: the glow is the rest, x' = 1 - x, then the contour.

  Inner shadow (FxGlowInnerShadow)
  - the same edge model: the shape choked by round(size * choke / 100)
    whole pixels, the triangle blur of the rest of the size, moved by the
    offset rounded half away from 0 to whole pixels (as the drop shadow),
    and the strength is what it leaves uncovered, 1 - blur, through the
    contour (ag-psd effects: size 4, distance 14 at 61 degrees, choke 11 %:
    mean error 0.008 of the shadow's strength, max 0.026; the earlier
    gaussian with a bilinear offset: about 0.06).

  Satin (FxGlowSatin)
  - the shape blurred by the same triangle (size wide), moved by the
    offset both ways (each rounded to whole pixels), the difference of the
    two through the contour, inverted on Invert (layer_effects.psd: size
    35, distance 20 at -60 degrees, Multiply black: mean error 0.002 of the
    satin's strength, max 0.005; the earlier gaussian: 0.006, max 0.027).

  Contours (FxGlowContour)
  - a glow's or shadow's strength x (after the range) goes through the
    contour's curve (ImgLayerFx.FxContourEval, Photoshop's natural spline;
    layer_params.psd confirms it to 0.01 for a three-point curve).
    "Anti-aliased": see bevel13 below.

  Gradient glows (FxGlowGradientMap)
  - the strength through the contour, c, picks the gradient position
    t = 1 - c (the glow's strongest part takes the gradient's left end);
    the colour is the gradient's at t and the glow's alpha its opacity at
    t, faded in over the glow's outermost levels where the blur is all
    but gone:  alpha = A(t) * clamp((cov * 255 - 0.4) / 2.5, 0, 1)
    (layer_params.psd: a Hard Light glow of size 40, a three-stop
    gradient with opacity stops 100 / 90 / 10 %, a custom contour, range
    43 %: the position fits c = contour(cov / 0.43) to 0.01 over the whole
    glow).
  - pat13: the alpha is also held to Ramp * c, Ramp = (size / 10)^2
    (FxGlowGradientMap's Ramp, set by ImgLayerFx): the glow's outer part
    fades in over a few pixels, not only its last levels. PhotoCraft
    corpus (github.com/storytold/photocraft-corpus, MIT OR Apache-2.0)
    outer-glow-gradient.psd, a Normal glow of size 20, range 50 %, red /
    yellow / blue Classic at 100 % smoothness: per pixel the colour is on
    the Catmull-Rom curve (ImgFxStroke) within 2 levels and the alpha
    rises as 4 c up to c = 0.24; 172 -> 9 levels (mean 14.3 -> 1.1).
    layer_params' glow (size 40) wants a much steeper ramp: a constant 4
    or 2 / range took its mean from 0.34 to 0.38-0.39, size / 5 to 0.36,
    (size / 10)^2 = 16 keeps 0.34. Two references, so the size law is a
    fit, not a known rule. min(A, Ramp c), not A * Ramp c: the product
    made layer_params worse (0.69).
  - Jitter moves the position by a pseudo-random amount up to jitter % of
    the gradient, the same for the same pixel (Photoshop's random sequence
    is not known: this only matches it in amount, not in pattern).

  bevel13 (references: Patchy's calibration notes, docs/layer-effects-
  render*.md, MIT; the Photoshop 27.10 files of the PhotoCraft corpus,
  photoshop/effects, MIT or Apache-2.0; references only)
  - Satin with a curve: each blurred, moved matte goes through the curve,
    then the absolute difference (|C(a1) - C(a2)|): PhotoCraft
    satin-default 1.09 -> 0.10.
  - "Anti-aliased" contours (satin, inner glow, inner shadow, drop shadow,
    outer glow; FxContourPlaneAA): the curve at 3 x 3 points a third of a
    pixel apart towards +x and +y (bilinear), averaged: PhotoCraft
    satin-inverted-ramp-peak-aa 2.27 -> 0.14, outer-glow-contour-double-
    ring-r60 1.72 -> 0.42.
  - Precise inner glow: (size + 1 - d) / (size + 1 - G) / 2 x gain, G the
    choke rounded to whole pixels, d the exact distance to the nearest
    pixel below full coverage plus that pixel's coverage (Patchy's
    notes; was a chamfer distance): PhotoCraft
    inner-glow-center-precise-choke30 0.70 -> 0.29.
  - Gradient outer glow: bevel13's raw coverage / 0.12 rule (PhotoCraft
    outer-glow-gradient 18.2 -> 3.55) was replaced at the round 13 merge by
    pat13's fade-in ramp in FxGlowGradientMap (the same file 14.3 -> 1.1).

  All of it works on Single planes and keeps no state: safe from several
  threads at once.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Math, ImgCore, ImgLayerFx;

(* an inner glow's strength over the shape (W x H, 0..1), before its
   opacity; Precise: technique 1; Center: source 1 *)
procedure FxGlowInner(const Shape: TFxSingleArray; W, H: Integer; Size, ChokePct, Gain: Double;
  const Contour: TFxContour; AntiAlias, Precise, Center: Boolean; out Cov: TFxSingleArray);

(* an inner shadow's strength over the shape, before its opacity: the
   choked shape blurred, moved by (DX, DY) rounded to whole pixels, and
   what it leaves uncovered *)
procedure FxGlowInnerShadow(const Shape: TFxSingleArray; W, H: Integer; Size, ChokePct, DX, DY: Double;
  const Contour: TFxContour; AntiAlias: Boolean; out Cov: TFxSingleArray);

(* satin's strength over the shape, before its opacity: the shape blurred,
   moved by (DX, DY) and by (-DX, -DY) (rounded to whole pixels), the
   difference through the contour, inverted on Invert *)
procedure FxGlowSatin(const Shape: TFxSingleArray; W, H: Integer; Size, DX, DY: Double;
  const Contour: TFxContour; AntiAlias, Invert: Boolean; out Cov: TFxSingleArray);

(* ---- bevel13 ---- an anti-aliased contour over a plane of strengths
   (W x H, in place): the curve at 3 x 3 points a third of a pixel apart
   towards +x and +y (bilinear), averaged *)
procedure FxContourPlaneAA(var Cov: TFxSingleArray; W, H: Integer; const Contour: TFxContour);
(* the Linear contour (no points) *)
function FxLinearContour: TFxContour;

(* a contour on a strength 0..1 *)
function FxGlowContour(const Contour: TFxContour; AntiAlias: Boolean; V: Double): Double;

(* a gradient glow: Cov (the strength through the contour) becomes the
   colour Col (3 per pixel) and the alpha (in Cov); Raw: the glow's
   coverage before the range and contour (for the fade of its outer end);
   Jitter in %, Seed varies the jitter's pattern *)
procedure FxGlowGradientMap(const G: TFxGradient; var Cov: TFxSingleArray; const Raw: TFxSingleArray;
  W, H: Integer; Jitter: Double; Seed: Cardinal; out Col: TFxSingleArray; Ramp: Double);

implementation

uses
  ImgFxEdge;

procedure Choke(const Shape: TFxSingleArray; N, W, H: Integer; Grow: Double; out A: TFxSingleArray); forward;

function FxGlowContour(const Contour: TFxContour; AntiAlias: Boolean; V: Double): Double;
begin
  V := EnsureRange(V, 0, 1);
  if FxContourIsLinear(Contour) then
  begin
    Result := V;
    Exit;
  end;
  Result := FxContourEval(Contour, V);
end;

(* ---- bevel13 ---- the distance a Precise inner glow ramps on: a pixel
   below full coverage sits its coverage away from the edge, an opaque one
   the exact distance to the nearest such pixel plus that pixel's
   coverage; FxEdgeFar where the shape has no edge *)
procedure PreciseDistance(const Shape: TFxSingleArray; W, H: Integer; out D: TFxSingleArray);
var
  I, N: Integer;
  F: array of Boolean;
  Dist: TFxSingleArray;
  Nr: TFxIntArray;
begin
  N := W * H;
  SetLength(D, N);
  SetLength(F, N);
  for I := 0 to N - 1 do F[I] := Shape[I] < 254.5 / 255;
  FxDistance(F, W, H, Dist, Nr);
  for I := 0 to N - 1 do
    if F[I] then D[I] := Shape[I]
    else if Nr[I] < 0 then D[I] := FxEdgeFar
    else D[I] := Dist[I] + Shape[Nr[I]];
end;

procedure FxGlowInner(const Shape: TFxSingleArray; W, H: Integer; Size, ChokePct, Gain: Double;
  const Contour: TFxContour; AntiAlias, Precise, Center: Boolean; out Cov: TFxSingleArray);
var
  I, N: Integer;
  Grow, V: Double;
  Shk: TFxSingleArray;
begin
  N := W * H;
  SetLength(Cov, N);
  Size := EnsureRange(Size, 0, 250);
  if Precise then
  begin
    Grow := Size * EnsureRange(ChokePct, 0, 100) / 100;
    (* bevel13: the choke in whole pixels and the exact distance
       (PreciseDistance) in place of the chamfer *)
    Grow := Floor(Grow + 0.5 + 1e-9);
    PreciseDistance(Shape, W, H, Cov);
    for I := 0 to N - 1 do
    begin
      if Cov[I] >= FxEdgeFar then V := 0 (* nothing outside: no edge *)
      else V := Max((Size + 1 - Cov[I]) / Max(Size + 1 - Grow, 1e-6), 0) * 0.5;
      Cov[I] := Min(V * Gain, 1);
    end;
  end
  else
  begin
    Grow := Floor(Size * EnsureRange(ChokePct, 0, 100) / 100 + 0.5 + 1e-9);
    Choke(Shape, N, W, H, Grow, Shk);
    FxEdgeBlur(Shk, W, H, Size - Grow);
    for I := 0 to N - 1 do Cov[I] := EnsureRange(Gain * (1 - Shk[I]), 0, 1);
  end;
  for I := 0 to N - 1 do
  begin
    V := Cov[I];
    if Center then V := 1 - V;
    if AntiAlias then Cov[I] := V (* bevel13 *)
    else Cov[I] := FxGlowContour(Contour, AntiAlias, V);
  end;
  if AntiAlias and not FxContourIsLinear(Contour) then FxContourPlaneAA(Cov, W, H, Contour); (* bevel13 *)
end;

(* the shape shrunk by Grow whole pixels (its new edge antialiased) *)
procedure Choke(const Shape: TFxSingleArray; N, W, H: Integer; Grow: Double; out A: TFxSingleArray);
var
  I: Integer;
  Inv: TFxSingleArray;
begin
  if Grow > 0 then
  begin
    SetLength(Inv, N);
    for I := 0 to N - 1 do Inv[I] := 1 - Shape[I];
    FxEdgeSpread(Inv, W, H, Grow, A);
    for I := 0 to N - 1 do A[I] := 1 - A[I];
  end
  else
    A := Copy(Shape, 0, N);
end;

procedure FxGlowInnerShadow(const Shape: TFxSingleArray; W, H: Integer; Size, ChokePct, DX, DY: Double;
  const Contour: TFxContour; AntiAlias: Boolean; out Cov: TFxSingleArray);
var
  X, Y, M, PW, PH: Integer;
  Grow: Double;
  P, PC: TFxSingleArray;
begin
  Size := EnsureRange(Size, 0, 250);
  DX := FxEdgeWhole(DX);
  DY := FxEdgeWhole(DY);
  Grow := Floor(Size * EnsureRange(ChokePct, 0, 100) / 100 + 0.5 + 1e-9);
  (* on a plane padded by the offset and the blur, so that what moves in
     from beyond the plane is the blurred shape, not nothing *)
  M := Ceil(Max(Abs(DX), Abs(DY)) + Size) + 2;
  PW := W + 2 * M;
  PH := H + 2 * M;
  SetLength(P, PW * PH);
  for X := 0 to PW * PH - 1 do P[X] := 0;
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do P[(Y + M) * PW + X + M] := Shape[Y * W + X];
  Choke(P, PW * PH, PW, PH, Grow, PC);
  FxEdgeBlur(PC, PW, PH, Size - Grow);
  FxEdgeShift(PC, PW, PH, DX, DY);
  SetLength(Cov, W * H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      if AntiAlias then Cov[Y * W + X] := EnsureRange(1 - PC[(Y + M) * PW + X + M], 0, 1) (* bevel13 *)
      else Cov[Y * W + X] := FxGlowContour(Contour, AntiAlias, 1 - PC[(Y + M) * PW + X + M]);
  if AntiAlias and not FxContourIsLinear(Contour) then FxContourPlaneAA(Cov, W, H, Contour); (* bevel13 *)
end;

(* ---- bevel13 ---- P (W x H) at (X, Y), bilinear, clamped to the plane *)
function Bil(const P: TFxSingleArray; W, H: Integer; X, Y: Double): Double;
var
  XI, YI, X1, Y1: Integer;
  FX, FY: Double;
begin
  XI := Floor(X);
  YI := Floor(Y);
  FX := X - XI;
  FY := Y - YI;
  X1 := EnsureRange(XI + 1, 0, W - 1);
  Y1 := EnsureRange(YI + 1, 0, H - 1);
  XI := EnsureRange(XI, 0, W - 1);
  YI := EnsureRange(YI, 0, H - 1);
  Result := (P[YI * W + XI] * (1 - FX) + P[YI * W + X1] * FX) * (1 - FY) +
    (P[Y1 * W + XI] * (1 - FX) + P[Y1 * W + X1] * FX) * FY;
end;

function FxLinearContour: TFxContour;
begin
  Result.Name := '';
  SetLength(Result.Pts, 0);
end;

procedure FxContourPlaneAA(var Cov: TFxSingleArray; W, H: Integer; const Contour: TFxContour);
var
  X, Y, P, Q: Integer;
  Src: TFxSingleArray;
  V: Double;
begin
  if FxContourIsLinear(Contour) or (W <= 0) or (H <= 0) then Exit;
  Src := Copy(Cov, 0, W * H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
    begin
      V := 0;
      for P := 0 to 2 do
        for Q := 0 to 2 do
          V := V + FxContourEval(Contour, EnsureRange(Bil(Src, W, H, X + P / 3, Y + Q / 3), 0, 1));
      Cov[Y * W + X] := V / 9;
    end;
end;

procedure FxGlowSatin(const Shape: TFxSingleArray; W, H: Integer; Size, DX, DY: Double;
  const Contour: TFxContour; AntiAlias, Invert: Boolean; out Cov: TFxSingleArray);
var
  X, Y, M, PW, PH, I: Integer;
  A1, A2: TFxSingleArray;
  V, OX, OY: Double;
  P, Q: Integer;
begin
  Size := EnsureRange(Size, 0, 250);
  DX := FxEdgeWhole(DX);
  DY := FxEdgeWhole(DY);
  M := Ceil(Max(Abs(DX), Abs(DY)) + Size) + 2;
  PW := W + 2 * M;
  PH := H + 2 * M;
  SetLength(A1, PW * PH);
  for X := 0 to PW * PH - 1 do A1[X] := 0;
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do A1[(Y + M) * PW + X + M] := Shape[Y * W + X];
  FxEdgeBlur(A1, PW, PH, Size);
  A2 := Copy(A1, 0, Length(A1));
  FxEdgeShift(A1, PW, PH, DX, DY);
  FxEdgeShift(A2, PW, PH, -DX, -DY);
  SetLength(Cov, W * H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
    begin
      I := (Y + M) * PW + X + M;
      if FxContourIsLinear(Contour) then
        V := Abs(A1[I] - A2[I])
      else if AntiAlias then
      begin
        V := 0;
        for P := 0 to 2 do
          for Q := 0 to 2 do
          begin
            OX := P / 3;
            OY := Q / 3;
            V := V + Abs(FxGlowContour(Contour, False, Bil(A1, PW, PH, X + M + OX, Y + M + OY)) -
              FxGlowContour(Contour, False, Bil(A2, PW, PH, X + M + OX, Y + M + OY)));
          end;
        V := V / 9;
      end
      else
        V := Abs(FxGlowContour(Contour, AntiAlias, A1[I]) - FxGlowContour(Contour, AntiAlias, A2[I]));
      if Invert then V := 1 - V;
      Cov[Y * W + X] := V;
    end;
end;

(* a hash of the pixel index: 0..1 *)
function Jit(I: Integer; Seed: Cardinal): Double;
var
  X: Cardinal;
begin
  X := Cardinal(I) * 2654435761 + Seed * 40503 + 12345;
  X := X xor (X shr 15);
  X := X * 2246822519;
  X := X xor (X shr 13);
  X := X * 3266489917;
  X := X xor (X shr 16);
  Result := (X and $FFFFFF) / $FFFFFF;
end;

procedure FxGlowGradientMap(const G: TFxGradient; var Cov: TFxSingleArray; const Raw: TFxSingleArray;
  W, H: Integer; Jitter: Double; Seed: Cardinal; out Col: TFxSingleArray; Ramp: Double);
var
  I, K, N: Integer;
  T, Fade: Double;
  Tab: TFxSingleArray;
begin
  N := W * H;
  SetLength(Col, N * 3);
  FxGradientTable(G, 'Gcls', 4096, Tab);
  Jitter := EnsureRange(Jitter, 0, 100) / 100;
  for I := 0 to N - 1 do
  begin
    T := 1 - EnsureRange(Cov[I], 0, 1);
    if Jitter > 0 then T := EnsureRange(T + Jitter * (Jit(I, Seed) - 0.5), 0, 1);
    K := Round(T * 4096);
    Col[I * 3] := Tab[K * 4];
    Col[I * 3 + 1] := Tab[K * 4 + 1];
    Col[I * 3 + 2] := Tab[K * 4 + 2];
    if Length(Raw) = N then Fade := EnsureRange((Raw[I] * 255 - 0.4) / 2.5, 0, 1)
    else if Cov[I] > 0 then Fade := 1
    else Fade := 0;
    (* ---- pat13 ---- held to the fade-in ramp *)
    Cov[I] := Min(Tab[K * 4 + 3], Ramp * EnsureRange(1 - T, 0, 1)) * Fade;
    (* ---- end pat13 ---- *)
  end;
end;

end.
