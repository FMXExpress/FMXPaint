unit ImgFxEdge;

(*
  FMXPaint - the edges of the outer layer effects, measured against the
  merged images Photoshop stores in its files (the psd-tools test corpus).

  Stroke
  - Photoshop measures a stroke's distance with a 5 x 5 chamfer transform,
    not an exact Euclidean one: a step across costs 1, a diagonal step
    362/256 (sqrt 2) and a knight's step 572/256 (sqrt 5, in 8.8 fixed
    point). The corners of thin strokes show it: a pixel one across and k
    up from a square's corner is k + 0.234 away, not sqrt(k*k + 1).
  - A partly covered pixel of alpha a is an edge 0.5 - a from its centre;
    the distance of any other pixel is the shortest chamfer path to one
    such edge pixel plus that pixel's own offset (FxStrokeDistance).
  - The band of the stroke is read off that signed distance as before:
    outside [0, size], inside [-size, 0], centred [-size/2, size/2], each
    pixel covered by the part of its unit span inside the band:
        alpha = clamp(U - D + 0.5) * clamp(D - L + 0.5)  for the band [L, U].

  Drop shadow and Softer outer glow (FxOuterCoverage)
  - Spread: Grow = round(size * spread / 100) whole pixels (half up); the
    shape grows like an outside stroke, A' = clamp(Grow + 0.5 - D) with the
    chamfer distance D above.
  - Blur: two passes of a box (size - Grow) pixels wide, its fractional
    ends weighted by half the fraction each: a triangle kernel, separable,
    0 past the edges (not a Gaussian).
  - Then the glow's gain (100 / range), the contour, and the offset. A drop
    shadow moves by whole pixels: its offset is rounded half away from 0
    (FxEdgeWhole).

  Precise outer glow (FxPreciseOuter)
  - Seeds 1 - a at every pixel with a > 0, chamfer distance D, and
        V = clamp(1 - max(D - Grow, 0) / (size - Grow + 1)) / 2
    times the gain, then the contour.

  Soft shadows and glows in the "special eight" modes (FxEdgeSoftBlend)
  - Photoshop does not fade the blended colour by the coverage k (coverage
    x effect opacity x layer opacity) but moves the effect's colour towards
    the mode's neutral one first and blends at full strength:
        S' = N + (S - N) k,  result = Blend(B, S')
    with N = 1 for Color / Linear Burn, 1/2 for Vivid / Linear Light and 0
    for Color / Linear Dodge and Difference. Hard Mix:
        result = clamp((B - k (1 - S)) / (1 - k)).
    Where the backdrop is transparent (alpha DA) the effect's own colour
    covers k of what is left: alpha = DA + k (1 - DA).

  All of it works on Single planes, so the 8- and 16-bit compositors share
  it (FxEdgeSoft8 / FxEdgeSoft16 only convert); it keeps no state and is
  safe to call from several threads at once.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Math, ImgCore, ImgHiBit, ImgLayerFx;

const
  FxChamferA = 1.0;
  FxChamferB = 362 / 256;
  FxChamferC = 572 / 256;
  FxEdgeFar = 1e9;

(* the signed distance of each pixel to the edge of the coverage A (W x H,
   0..1): positive outside, negative inside, 0.5 - a in a partial pixel.
   No edge at all on a side: +/- FxEdgeFar *)
procedure FxStrokeDistance(const A: TFxSingleArray; W, H: Integer; out D: TFxSingleArray);

(* the chamfer transform of seeds S (FxEdgeFar = no seed) in place *)
procedure FxChamfer(var S: TFxSingleArray; W, H: Integer);

(* spread: the shape grown by Grow pixels, its new edge antialiased like a
   stroke's (Grow 0: the shape itself) *)
procedure FxEdgeSpread(const Shape: TFxSingleArray; W, H: Integer; Grow: Double; out A: TFxSingleArray);

(* Photoshop's blur of a shadow or glow of size Radius *)
procedure FxEdgeBlur(var P: TFxSingleArray; W, H: Integer; Radius: Double);

(* moves P by (DX, DY), bilinear; 0 comes in *)
procedure FxEdgeShift(var P: TFxSingleArray; W, H: Integer; DX, DY: Double);

(* a drop shadow's offset in whole pixels: V rounded half away from 0 *)
function FxEdgeWhole(V: Double): Double;

(* a drop shadow's or a Softer outer glow's coverage of the shape *)
procedure FxOuterCoverage(const Shape: TFxSingleArray; W, H: Integer; Size, SpreadPct, DX, DY: Double;
  const Contour: TFxContour; Gain: Double; out Cov: TFxSingleArray);

(* a Precise outer glow: linear in the distance from the shape, measured
   from each pixel of the shape by its missing coverage (1 - a) *)
procedure FxPreciseOuter(const Shape: TFxSingleArray; W, H: Integer; Size, SpreadPct, Gain: Double;
  const Contour: TFxContour; out Cov: TFxSingleArray);

(* the modes in which a soft shadow or glow does not fade its colour by its
   coverage but moves it towards the mode's neutral colour (Photoshop's
   "special eight": Color Burn, Linear Burn, Color Dodge, Linear Dodge,
   Vivid Light, Linear Light, Hard Mix, Difference) *)
function FxEdgeSoftMode(M: TBlendMode): Boolean;

(* a shadow's or glow's colour S (0..1) onto the backdrop D at coverage K
   (coverage x opacity, 0..1) in one of those modes *)
procedure FxEdgeSoftBlend(M: TBlendMode; var DR, DG, DB, DA: Double; SR, SG, SB, K: Double);
procedure FxEdgeSoft8(var D: TPixel; const S: TPixel; M: TBlendMode; K: Double);
procedure FxEdgeSoft16(var D: TPixel16; const S: TPixel16; M: TBlendMode; K: Double);

implementation

uses
  ImgBlend;

function FxEdgeSoftMode(M: TBlendMode): Boolean;
begin
  Result := M in [bmColorBurn, bmLinearBurn, bmColorDodge, bmAdd, bmVividLight, bmLinearLight,
    bmHardMix, bmDifference];
end;

function SoftNeutral(M: TBlendMode): Double;
begin
  case M of
    bmColorBurn, bmLinearBurn: Result := 1;
    bmVividLight, bmLinearLight: Result := 0.5;
  else
    Result := 0;
  end;
end;

function HardMixK(B, S, K: Double): Double;
begin
  (* fitted: Hard Mix at coverage K thresholds less sharply *)
  if K >= 1 - 1e-6 then
  begin
    if B + S >= 1 then Result := 1 else Result := 0;
  end
  else
    Result := EnsureRange((B - K * (1 - S)) / (1 - K), 0, 1);
end;

procedure FxEdgeSoftBlend(M: TBlendMode; var DR, DG, DB, DA: Double; SR, SG, SB, K: Double);
var
  N, A: Double;
  Cb, Cs, X: TBlendRGB;
begin
  K := EnsureRange(K, 0, 1);
  if K <= 0 then Exit;
  Cb.R := DR;
  Cb.G := DG;
  Cb.B := DB;
  if M = bmHardMix then
  begin
    X.R := HardMixK(DR, SR, K);
    X.G := HardMixK(DG, SG, K);
    X.B := HardMixK(DB, SB, K);
  end
  else
  begin
    N := SoftNeutral(M);
    Cs.R := N + (SR - N) * K;
    Cs.G := N + (SG - N) * K;
    Cs.B := N + (SB - N) * K;
    BlendRGBF(M, Cb, Cs, X);
  end;
  (* over a transparent backdrop the effect is its colour at coverage K *)
  A := DA + K * (1 - DA);
  if A <= 0 then Exit;
  DR := EnsureRange((DA * X.R + (1 - DA) * K * SR) / A, 0, 1);
  DG := EnsureRange((DA * X.G + (1 - DA) * K * SG) / A, 0, 1);
  DB := EnsureRange((DA * X.B + (1 - DA) * K * SB) / A, 0, 1);
  DA := A;
end;

procedure FxEdgeSoft8(var D: TPixel; const S: TPixel; M: TBlendMode; K: Double);
var
  R, G, B, A: Double;
begin
  R := D.R / 255;
  G := D.G / 255;
  B := D.B / 255;
  A := D.A / 255;
  FxEdgeSoftBlend(M, R, G, B, A, S.R / 255, S.G / 255, S.B / 255, K);
  D.R := Round(R * 255);
  D.G := Round(G * 255);
  D.B := Round(B * 255);
  D.A := Round(A * 255);
end;

procedure FxEdgeSoft16(var D: TPixel16; const S: TPixel16; M: TBlendMode; K: Double);
var
  R, G, B, A: Double;
begin
  R := D.R / 65535;
  G := D.G / 65535;
  B := D.B / 65535;
  A := D.A / 65535;
  FxEdgeSoftBlend(M, R, G, B, A, S.R / 65535, S.G / 65535, S.B / 65535, K);
  D.R := Round(R * 65535);
  D.G := Round(G * 65535);
  D.B := Round(B * 65535);
  D.A := Round(A * 65535);
end;

procedure FxPreciseOuter(const Shape: TFxSingleArray; W, H: Integer; Size, SpreadPct, Gain: Double;
  const Contour: TFxContour; out Cov: TFxSingleArray);
var
  I: Integer;
  Grow, V: Double;
begin
  SetLength(Cov, W * H);
  for I := 0 to W * H - 1 do
    if Shape[I] > 0 then Cov[I] := 1 - Shape[I] else Cov[I] := FxEdgeFar;
  FxChamfer(Cov, W, H);
  Size := EnsureRange(Size, 0, 250);
  Grow := Size * EnsureRange(SpreadPct, 0, 100) / 100;
  for I := 0 to W * H - 1 do
  begin
    if Cov[I] >= FxEdgeFar then V := 0
    else V := EnsureRange(1 - Max(Cov[I] - Grow, 0) / (Size - Grow + 1), 0, 1) * 0.5;
    V := Min(V * Gain, 1);
    if not FxContourIsLinear(Contour) then V := FxContourEval(Contour, V);
    Cov[I] := V;
  end;
end;

procedure FxChamfer(var S: TFxSingleArray; W, H: Integer);
const
  (* the forward half of the 5 x 5 mask: (dx, dy, weight index) *)
  FX: array[0..7] of Integer = (-1, -1, 0, 1, -2, -1, 1, 2);
  FY: array[0..7] of Integer = (0, -1, -1, -1, -1, -2, -2, -1);
  FW: array[0..7] of Integer = (0, 1, 0, 1, 2, 2, 2, 2);
var
  X, Y, K, NX, NY, I: Integer;
  V, C: Single;
  Wt: array[0..2] of Single;
begin
  if W * H = 0 then Exit;
  Wt[0] := FxChamferA;
  Wt[1] := FxChamferB;
  Wt[2] := FxChamferC;
  (* forward *)
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
    begin
      I := Y * W + X;
      V := S[I];
      for K := 0 to 7 do
      begin
        NX := X + FX[K];
        NY := Y + FY[K];
        if (NX < 0) or (NX >= W) or (NY < 0) then Continue;
        C := S[NY * W + NX];
        if C >= FxEdgeFar then Continue;
        C := C + Wt[FW[K]];
        if C < V then V := C;
      end;
      S[I] := V;
    end;
  (* backward *)
  for Y := H - 1 downto 0 do
    for X := W - 1 downto 0 do
    begin
      I := Y * W + X;
      V := S[I];
      for K := 0 to 7 do
      begin
        NX := X - FX[K];
        NY := Y - FY[K];
        if (NX < 0) or (NX >= W) or (NY >= H) then Continue;
        C := S[NY * W + NX];
        if C >= FxEdgeFar then Continue;
        C := C + Wt[FW[K]];
        if C < V then V := C;
      end;
      S[I] := V;
    end;
end;

procedure FxStrokeDistance(const A: TFxSingleArray; W, H: Integer; out D: TFxSingleArray);
var
  I, N: Integer;
  SO, SI: TFxSingleArray;
begin
  N := W * H;
  SetLength(D, N);
  SetLength(SO, N);
  SetLength(SI, N);
  for I := 0 to N - 1 do
  begin
    (* seen from outside: pixels that hold some of the shape *)
    if A[I] > 0 then SO[I] := 0.5 - A[I] else SO[I] := FxEdgeFar;
    (* seen from inside: pixels that miss some of it *)
    if A[I] < 1 then SI[I] := A[I] - 0.5 else SI[I] := FxEdgeFar;
  end;
  FxChamfer(SO, W, H);
  FxChamfer(SI, W, H);
  for I := 0 to N - 1 do
  begin
    if A[I] <= 0 then D[I] := SO[I]
    else if A[I] >= 1 then
    begin
      if SI[I] >= FxEdgeFar then D[I] := -FxEdgeFar else D[I] := -SI[I];
    end
    else
      D[I] := 0.5 - A[I];
  end;
end;

function FxEdgeWhole(V: Double): Double;
begin
  if V < 0 then Result := -Floor(-V + 0.5) else Result := Floor(V + 0.5);
end;

procedure FxEdgeSpread(const Shape: TFxSingleArray; W, H: Integer; Grow: Double; out A: TFxSingleArray);
var
  I: Integer;
  D: TFxSingleArray;
begin
  SetLength(A, W * H);
  if Grow <= 0 then
  begin
    for I := 0 to W * H - 1 do A[I] := Shape[I];
    Exit;
  end;
  FxStrokeDistance(Shape, W, H, D);
  for I := 0 to W * H - 1 do A[I] := EnsureRange(Grow + 0.5 - D[I], 0, 1);
end;

procedure FxEdgeBlur(var P: TFxSingleArray; W, H: Integer; Radius: Double);
var
  K, R, N, X, Y, I, J: Integer;
  S, Fr: Double;
  Box, Ker: array of Double;
  Line, Tmp: array of Double;
begin
  if (Radius <= 0) or (W * H = 0) then Exit;
  (* two passes of a box Radius pixels wide (its ends fractional): a
     triangle reaching Radius pixels out *)
  N := Floor(Radius + 1e-9);
  Fr := Radius - N;
  SetLength(Box, N + 2);
  Box[0] := Fr / 2;
  for K := 1 to N do Box[K] := 1;
  Box[N + 1] := Fr / 2;
  R := N + 1;
  SetLength(Ker, 2 * R + 1);
  for K := 0 to 2 * R do Ker[K] := 0;
  for I := 0 to N + 1 do
    for J := 0 to N + 1 do Ker[I + J] := Ker[I + J] + Box[I] * Box[J];
  S := 0;
  for K := 0 to 2 * R do S := S + Ker[K];
  for K := 0 to 2 * R do Ker[K] := Ker[K] / S;
  (* trim zero ends *)
  while (R > 0) and (Ker[0] <= 0) do
  begin
    for K := 0 to 2 * R - 2 do Ker[K] := Ker[K + 1];
    Dec(R);
  end;
  SetLength(Line, Max(W, H) + 2 * R);
  SetLength(Tmp, Max(W, H));
  for Y := 0 to H - 1 do
  begin
    for I := 0 to R - 1 do Line[I] := 0;
    for X := 0 to W - 1 do Line[X + R] := P[Y * W + X];
    for I := W + R to W + 2 * R - 1 do Line[I] := 0;
    for X := 0 to W - 1 do
    begin
      S := 0;
      for J := 0 to 2 * R do S := S + Ker[J] * Line[X + J];
      Tmp[X] := S;
    end;
    for X := 0 to W - 1 do P[Y * W + X] := Tmp[X];
  end;
  for X := 0 to W - 1 do
  begin
    for I := 0 to R - 1 do Line[I] := 0;
    for Y := 0 to H - 1 do Line[Y + R] := P[Y * W + X];
    for I := H + R to H + 2 * R - 1 do Line[I] := 0;
    for Y := 0 to H - 1 do
    begin
      S := 0;
      for J := 0 to 2 * R do S := S + Ker[J] * Line[Y + J];
      Tmp[Y] := S;
    end;
    for Y := 0 to H - 1 do P[Y * W + X] := Tmp[Y];
  end;
end;

procedure FxEdgeShift(var P: TFxSingleArray; W, H: Integer; DX, DY: Double);
var
  X, Y, IX, IY: Integer;
  FX, FY, SX, SY: Double;
  Q: TFxSingleArray;

  function At(AX, AY: Integer): Double;
  begin
    if (AX < 0) or (AY < 0) or (AX >= W) or (AY >= H) then At := 0
    else At := P[AY * W + AX];
  end;

begin
  if (Abs(DX) < 1e-9) and (Abs(DY) < 1e-9) then Exit;
  SetLength(Q, W * H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
    begin
      SX := X - DX;
      SY := Y - DY;
      IX := Floor(SX);
      IY := Floor(SY);
      FX := SX - IX;
      FY := SY - IY;
      Q[Y * W + X] := (1 - FY) * ((1 - FX) * At(IX, IY) + FX * At(IX + 1, IY)) +
        FY * ((1 - FX) * At(IX, IY + 1) + FX * At(IX + 1, IY + 1));
    end;
  P := Q;
end;

procedure FxOuterCoverage(const Shape: TFxSingleArray; W, H: Integer; Size, SpreadPct, DX, DY: Double;
  const Contour: TFxContour; Gain: Double; out Cov: TFxSingleArray);
var
  I: Integer;
  Grow: Double;
begin
  Size := EnsureRange(Size, 0, 250);
  (* the spread is a whole number of pixels, rounded half up *)
  Grow := Floor(Size * EnsureRange(SpreadPct, 0, 100) / 100 + 0.5 + 1e-9);
  FxEdgeSpread(Shape, W, H, Grow, Cov);
  FxEdgeBlur(Cov, W, H, Size - Grow);
  if Gain <> 1 then
    for I := 0 to W * H - 1 do Cov[I] := Min(Cov[I] * Gain, 1);
  if not FxContourIsLinear(Contour) then
    for I := 0 to W * H - 1 do Cov[I] := FxContourEval(Contour, Cov[I]);
  FxEdgeShift(Cov, W, H, DX, DY);
  for I := 0 to W * H - 1 do Cov[I] := EnsureRange(Cov[I], 0, 1);
end;

end.
