unit ImgAdjustPs;

(*
  FMXPaint - Curves and Brightness/Contrast computed as Photoshop computes
  them. The formulas below were derived from Photoshop's own renderings:
  the merged (flattened) image Photoshop stores in a PSD file, compared
  with the layers under each adjustment, for the test files of the
  MIT-licensed psd-tools project (tests/psd_files/adjustments/curves_rgb,
  brightnesscontrast_legacy_rgb, brightnesscontrast_rgb, ...).

  CURVES (exact, 8 bits: every table entry of curves_rgb.psd within 1)
  - The curve through the points (x ascending, one point per x) is the
    NATURAL cubic spline: second derivative 0 at the first and the last
    point, C2 between. No monotone limiting: the curve overshoots between
    points (a curve through (91,115) (182,133) rises to 229 at 124) and is
    then clamped to 0..255.
  - Left of the first point the output is the first point's y, right of
    the last point the last point's y (flat). Two points: a straight line.
  - 8 bits: a 256-entry table per channel; value i -> spline(i), clamped,
    rounded through Photoshop's 15-bit scale:
        Q = round(v * 32768 / 255),  out = round(Q * 255 / 32768)
    (this settles the exact .5 cases: 76.5 -> 76 but 25.5 -> 26).
  - Per-channel curve first, then the composite (RGB) curve, each as an
    8-bit table: out = Master[Channel[in]] (verified on curves_rgb.psd,
    the other order is off by up to 255).
  - 16 bits (no 16-bit Curves file in the corpus, so not verified): the
    spline is evaluated at every 16-bit value (x / 257), not a 256-entry
    table interpolated; channel then composite without rounding between.
  - The 'curv' block's "mapping" form (256 output values per channel, a
    curve drawn with the pencil) becomes 256 points: the natural spline
    through every integer point gives back the same table exactly.

  BRIGHTNESS/CONTRAST, "Use Legacy" (exact: brightnesscontrast_legacy_rgb,
  contrast 57, every one of the 246 input values present; and
  brightnesscontrast_legacy_grayscale, contrast -26, which matches with
  the negative branch)
    m = 127 (the descriptor's 'means'), c = round(|Contrast| * 2.55)
    Contrast >= 0:  out = m + roundAway((in + Brightness - m) * 255 / (255 - c))
    Contrast <  0:  out = m + roundAway((in - m) * (255 - c) / 255) + Brightness
    clamped to 0..255; roundAway rounds halves away from zero. Contrast
    100 (c = 255) is a threshold at m - Brightness (not in the corpus).
    Brightness is added before the contrast stretch when contrast >= 0
    and after it when contrast < 0. This is the formula of FMXPaint's own
    Brightness/Contrast (layers and the destructive command): the 'brit'
    block FMXPaint writes is what Photoshop reads as legacy.

  BRIGHTNESS/CONTRAST, modern (adj11: exact on every Photoshop-made
  reference we have - the four tables of brightnesscontrast_rgb.psd and
  brightnesscontrast_grayscale.psd, Patchy's photoshop-brightness-contrast-
  modern.psd (40 / 25, 23 input values) and psd-zoo adjustment/brightness.psd
  (50 / 25); the model is the one documented by the MIT-licensed Patchy
  project (docs/adjustments-calibration.md), written here from that
  description). It does not depend on the image: four different images
  give the same tables; the stored 'means' is not used.
    on 0..1: out = contrast(brightness(in)), one rounding at the end
    brightness b in 1..100: sigma = 2^(b/110) (multiplied out in 110th
      roots of 2), f(v) = sigma * v while that stays <= 0.5, then a cubic
      Hermite from (0.5/sigma, 0.5, slope sigma) to (1, 1, slope tau),
      tau = max(0.1, 1 / (1 + 12 (sigma - 1))), clamped to 1;
      b in 101..150: f_(b-100) after f_100; b < 0: the inverse of f_(-b)
      (64 bisection steps).
    contrast c: beta = 1 - 0.0076 c; y = (2 - 2 beta) v^2 + beta v for
      v <= 0.5, mirrored through (0.5, 0.5) above.
  Ranges: Brightness -150..150, Contrast -50..100 (legacy: -100..100 each).
  (Before adj11 an approximate logistic fit was used here, off by up to 17.)

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgTone;

type
  TPsDblArr = array of Double;

  (* a prepared natural cubic spline *)
  TPsSpline = record
    N: Integer;
    X, Y, M: TPsDblArr; (* M: second derivatives at the points *)
  end;

(* Pts need not be sorted; equal x: the later point wins (CurveNormalize) *)
procedure PsSplinePrepare(const Pts: TCurvePoints; out S: TPsSpline);
(* the spline at X (0..255 scale, fractional), flat outside the points,
   NOT clamped; no points: X *)
function PsSplineEval(const S: TPsSpline; X: Double): Double;
(* the curve at X clamped to 0..255 *)
function PsCurveEval(const Pts: TCurvePoints; X: Double): Double;
(* Photoshop's 8-bit table of one curve *)
procedure PsCurveLut(const Pts: TCurvePoints; out Lut: TToneLut);
(* a 0..255 value -> 8 bits through the 15-bit scale *)
function PsRound15(V: Double): Integer;
(* a 'curv' mapping (256 output values) as curve points *)
function PsCurveMapToPoints(const Map: array of Byte): TCurvePoints;
(* True when the points are one per integer x (a mapping) *)
function PsCurveIsMap(const Pts: TCurvePoints): Boolean;

(* the largest step between neighbouring entries of the curve set's 8-bit
   tables (channel then composite): above 8, one level of rounding in the
   layers below shows as more than 8 levels in the result *)
function PsCurveSetMaxStep(const S: TCurveSet): Integer;

(* Brightness/Contrast on the 0..255 scale, X fractional, clamped, not
   rounded (16 bits: X = v / 257, result * 257) *)
function PsBCLegacyF(Brightness, Contrast: Integer; X: Double): Double;
function PsBCModernF(Brightness, Contrast: Integer; X: Double): Double;
function PsBCF(Brightness, Contrast: Integer; Modern: Boolean; X: Double): Double;
(* 8-bit tables (legacy: with the exact rounding above) *)
procedure PsBCLegacyLut(Brightness, Contrast: Integer; out Lut: TToneLut);
procedure PsBCModernLut(Brightness, Contrast: Integer; out Lut: TToneLut);
procedure PsBCLut(Brightness, Contrast: Integer; Modern: Boolean; out Lut: TToneLut);

const
  PsBCMean = 127;
  PsBrightMinModern = -150;
  PsBrightMaxModern = 150;
  PsContrastMinModern = -50;
  PsContrastMaxModern = 100;

(* the 'CgEd' block data (descriptor version 16, as Photoshop writes it)
   of a Brightness/Contrast layer *)
function PsBCDescriptorBlock(Brightness, Contrast: Integer; Legacy: Boolean): TBytes;

implementation

function PsRound15(V: Double): Integer;
var
  Q: Integer;
begin
  if V <= 0 then Exit(0);
  if V >= 255 then Exit(255);
  Q := Trunc(V * 32768 / 255 + 0.5);
  Result := Trunc(Q * 255 / 32768 + 0.5);
  if Result > 255 then Result := 255;
end;

procedure PsSplinePrepare(const Pts: TCurvePoints; out S: TPsSpline);
var
  P: TCurvePoints;
  I, N: Integer;
  A, B, C, R: TPsDblArr;
  H0, H1, W: Double;
begin
  P := CurveNormalize(Pts);
  N := Length(P);
  S.N := N;
  SetLength(S.X, N);
  SetLength(S.Y, N);
  SetLength(S.M, N);
  for I := 0 to N - 1 do
  begin
    S.X[I] := P[I].X;
    S.Y[I] := P[I].Y;
    S.M[I] := 0;
  end;
  if N < 3 then Exit;
  (* tridiagonal system for the inner second derivatives (Thomas) *)
  SetLength(A, N);
  SetLength(B, N);
  SetLength(C, N);
  SetLength(R, N);
  for I := 1 to N - 2 do
  begin
    H0 := S.X[I] - S.X[I - 1];
    H1 := S.X[I + 1] - S.X[I];
    A[I] := H0 / 6;
    B[I] := (H0 + H1) / 3;
    C[I] := H1 / 6;
    R[I] := (S.Y[I + 1] - S.Y[I]) / H1 - (S.Y[I] - S.Y[I - 1]) / H0;
  end;
  for I := 2 to N - 2 do
  begin
    W := A[I] / B[I - 1];
    B[I] := B[I] - W * C[I - 1];
    R[I] := R[I] - W * R[I - 1];
  end;
  S.M[N - 2] := R[N - 2] / B[N - 2];
  for I := N - 3 downto 1 do
    S.M[I] := (R[I] - C[I] * S.M[I + 1]) / B[I];
end;

function PsSplineEval(const S: TPsSpline; X: Double): Double;
var
  K: Integer;
  H, A, B: Double;
begin
  if S.N = 0 then Exit(X);
  if (S.N = 1) or (X <= S.X[0]) then Exit(S.Y[0]);
  if X >= S.X[S.N - 1] then Exit(S.Y[S.N - 1]);
  K := 0;
  while (K < S.N - 2) and (X > S.X[K + 1]) do Inc(K);
  H := S.X[K + 1] - S.X[K];
  A := (S.X[K + 1] - X) / H;
  B := (X - S.X[K]) / H;
  Result := A * S.Y[K] + B * S.Y[K + 1] +
    ((A * A * A - A) * S.M[K] + (B * B * B - B) * S.M[K + 1]) * H * H / 6;
end;

function PsCurveEval(const Pts: TCurvePoints; X: Double): Double;
var
  S: TPsSpline;
begin
  PsSplinePrepare(Pts, S);
  Result := EnsureRange(PsSplineEval(S, X), 0, 255);
end;

procedure PsCurveLut(const Pts: TCurvePoints; out Lut: TToneLut);
var
  S: TPsSpline;
  I: Integer;
begin
  PsSplinePrepare(Pts, S);
  if S.N = 0 then
  begin
    for I := 0 to 255 do Lut[I] := I;
    Exit;
  end;
  for I := 0 to 255 do Lut[I] := PsRound15(PsSplineEval(S, I));
end;

function PsCurveMapToPoints(const Map: array of Byte): TCurvePoints;
var
  I, N: Integer;
begin
  Result := nil;
  N := Min(256, Length(Map));
  SetLength(Result, N);
  for I := 0 to N - 1 do
  begin
    Result[I].X := I;
    Result[I].Y := Map[I];
  end;
  if N < 2 then CurveReset(Result);
end;

function PsCurveIsMap(const Pts: TCurvePoints): Boolean;
var
  I: Integer;
begin
  Result := Length(Pts) = 256;
  if Result then
    for I := 0 to 255 do
      if Pts[I].X <> I then Exit(False);
end;

function PsCurveSetMaxStep(const S: TCurveSet): Integer;
var
  L: TToneLuts;
  I: Integer;
begin
  CurveSetToLuts(S, L);
  Result := 0;
  for I := 0 to 254 do
  begin
    Result := Max(Result, Abs(L.R[I + 1] - L.R[I]));
    Result := Max(Result, Abs(L.G[I + 1] - L.G[I]));
    Result := Max(Result, Abs(L.B[I + 1] - L.B[I]));
  end;
end;

(* ---------- Brightness/Contrast ---------- *)

function RoundAway(V: Double): Integer;
begin
  if V >= 0 then Result := Trunc(V + 0.5) else Result := -Trunc(-V + 0.5);
end;

function ContrastLevel(Contrast: Integer): Integer;
begin
  Result := Trunc(Abs(Contrast) * 2.55 + 0.5);
  if Result > 255 then Result := 255;
end;

function PsBCLegacyF(Brightness, Contrast: Integer; X: Double): Double;
var
  C: Integer;
begin
  C := ContrastLevel(Contrast);
  if Contrast >= 0 then
  begin
    if C >= 255 then
    begin
      if X + Brightness > PsBCMean then Result := 255 else Result := 0;
      Exit;
    end;
    Result := (X + Brightness - PsBCMean) * 255 / (255 - C) + PsBCMean;
  end
  else
    Result := (X - PsBCMean) * (255 - C) / 255 + PsBCMean + Brightness;
  Result := EnsureRange(Result, 0, 255);
end;

procedure PsBCLegacyLut(Brightness, Contrast: Integer; out Lut: TToneLut);
var
  I, C, V: Integer;
begin
  C := ContrastLevel(Contrast);
  for I := 0 to 255 do
  begin
    if Contrast >= 0 then
    begin
      if C >= 255 then
      begin
        if I + Brightness > PsBCMean then V := 255 else V := 0;
      end
      else
        V := PsBCMean + RoundAway((I + Brightness - PsBCMean) * 255 / (255 - C));
    end
    else
      V := PsBCMean + RoundAway((I - PsBCMean) * (255 - C) / 255) + Brightness;
    Lut[I] := EnsureRange(V, 0, 255);
  end;
end;

(* ---- adj11 ---- the modern form (see the unit header) *)
const
  PsBCGainStep = 1.006321233202252; (* 2^(1/110) *)

(* sigma = 2^(B/110), multiplied out step by step *)
function ModernGain(B: Integer): Double;
var
  I: Integer;
begin
  Result := 1;
  for I := 1 to B do Result := Result * PsBCGainStep;
end;

(* brightness 0..100 on 0..1: a ray of slope sigma up to output 0.5, then
   one cubic Hermite to (1, 1) with end slope tau *)
function ModernBrightCore(B: Integer; V: Double): Double;
var
  S, R0, H, T, Tau: Double;
begin
  S := ModernGain(B);
  R0 := 0.5 / S;
  if V <= R0 then Exit(S * V);
  H := 1 - R0;
  T := (V - R0) / H;
  Tau := 1 / (1 + 12 * (S - 1));
  if Tau < 0.1 then Tau := 0.1;
  Result := ((2 * T - 3) * T * T + 1) * 0.5 + ((T - 2) * T + 1) * T * H * S +
    (3 - 2 * T) * T * T + (T - 1) * T * T * H * Tau;
  if Result > 1 then Result := 1;
end;

function ModernBrightPos(B: Integer; V: Double): Double;
begin
  if B <= 100 then Result := ModernBrightCore(B, V)
  else Result := ModernBrightCore(B - 100, ModernBrightCore(100, V));
end;

(* negative brightness: the inverse of the positive curve (bisection) *)
function ModernBright(B: Integer; V: Double): Double;
var
  I: Integer;
  Lo, Hi, Mid: Double;
begin
  if B = 0 then Exit(V);
  if B > 0 then Exit(ModernBrightPos(B, V));
  if V <= 0 then Exit(0);
  if V >= 1 then Exit(1);
  Lo := 0;
  Hi := 1;
  for I := 1 to 64 do
  begin
    Mid := 0.5 * (Lo + Hi);
    if ModernBrightPos(-B, Mid) < V then Lo := Mid else Hi := Mid;
  end;
  Result := 0.5 * (Lo + Hi);
end;

(* contrast: a parabola in each half through (0.5, 0.5), slope beta at 0 *)
function ModernContrast(C: Integer; V: Double): Double;
var
  Beta, Alpha, W: Double;
begin
  Beta := 1 - 0.0076 * C;
  Alpha := 2 - 2 * Beta;
  if V <= 0.5 then Result := (Alpha * V + Beta) * V
  else
  begin
    W := 1 - V;
    Result := 1 - (Alpha * W + Beta) * W;
  end;
end;

function PsBCModernF(Brightness, Contrast: Integer; X: Double): Double;
var
  B, C: Integer;
begin
  B := EnsureRange(Brightness, PsBrightMinModern, PsBrightMaxModern);
  C := EnsureRange(Contrast, PsContrastMinModern, PsContrastMaxModern);
  Result := EnsureRange(255 * ModernContrast(C, ModernBright(B, EnsureRange(X / 255, 0, 1))), 0, 255);
end;

procedure PsBCModernLut(Brightness, Contrast: Integer; out Lut: TToneLut);
var
  I: Integer;
begin
  for I := 0 to 255 do Lut[I] := EnsureRange(Trunc(PsBCModernF(Brightness, Contrast, I) + 0.5), 0, 255);
end;
(* ---- end adj11 ---- *)

function PsBCF(Brightness, Contrast: Integer; Modern: Boolean; X: Double): Double;
begin
  if Modern then Result := PsBCModernF(Brightness, Contrast, X)
  else Result := PsBCLegacyF(Brightness, Contrast, X);
end;

procedure PsBCLut(Brightness, Contrast: Integer; Modern: Boolean; out Lut: TToneLut);
begin
  if Modern then PsBCModernLut(Brightness, Contrast, Lut)
  else PsBCLegacyLut(Brightness, Contrast, Lut);
end;

(* ---------- the CgEd descriptor ---------- *)

type
  TPsOut = record
    B: TBytes;
    N: Integer;
  end;

procedure OB(var O: TPsOut; V: Integer);
begin
  if O.N >= Length(O.B) then SetLength(O.B, O.N * 2 + 64);
  O.B[O.N] := Byte(V);
  Inc(O.N);
end;

procedure O32(var O: TPsOut; V: Cardinal);
begin
  OB(O, V shr 24);
  OB(O, (V shr 16) and 255);
  OB(O, (V shr 8) and 255);
  OB(O, V and 255);
end;

procedure OStr(var O: TPsOut; const S: string);
var
  I: Integer;
begin
  for I := 1 to Length(S) do OB(O, Ord(S[I]));
end;

(* a key: 4 chars with length 0, else its length and chars *)
procedure OKey(var O: TPsOut; const K: string);
begin
  if Length(K) = 4 then O32(O, 0) else O32(O, Length(K));
  OStr(O, K);
end;

procedure OLong(var O: TPsOut; const K: string; V: Integer);
begin
  OKey(O, K);
  OStr(O, 'long');
  O32(O, Cardinal(V));
end;

procedure OBool(var O: TPsOut; const K: string; V: Boolean);
begin
  OKey(O, K);
  OStr(O, 'bool');
  OB(O, Ord(V));
end;

function PsBCDescriptorBlock(Brightness, Contrast: Integer; Legacy: Boolean): TBytes;
var
  O: TPsOut;
begin
  O.B := nil;
  O.N := 0;
  O32(O, 16);          (* descriptor version *)
  O32(O, 1);           (* name: one UTF-16 char, 0 *)
  OB(O, 0);
  OB(O, 0);
  O32(O, 0);
  OStr(O, 'null');     (* class id *)
  O32(O, 7);
  OLong(O, 'Vrsn', 1);
  OLong(O, 'Brgh', Brightness);
  OLong(O, 'Cntr', Contrast);
  OLong(O, 'means', PsBCMean);
  OBool(O, 'Lab ', False);
  OBool(O, 'useLegacy', Legacy);
  OBool(O, 'Auto', False);
  while O.N mod 4 <> 0 do OB(O, 0);
  SetLength(O.B, O.N);
  Result := O.B;
end;

end.
