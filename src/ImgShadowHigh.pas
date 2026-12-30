unit ImgShadowHigh;

(*
  FMXPaint - Shadows/Highlights (adjmore workstream): Photoshop's
  parameters (Image > Adjustments > Shadows/Highlights) on a local tone
  mapping of FMXPaint's own. Photoshop's algorithm is not published and
  there is no reference rendering in the test corpus, so the results look
  like Photoshop's (dark areas opened up, bright areas brought down, local
  detail kept, blacks and whites held by the clip settings) but do not
  match it pixel for pixel.

  PARAMETERS (Photoshop's ranges and defaults)
    Shadows:    Amount 0..100 % (35), Tone 0..100 % (50), Radius 0..2500 px (30)
    Highlights: Amount 0..100 % (0),  Tone 0..100 % (50), Radius 0..2500 px (30)
    Color -100..100 (+20), Midtone -100..100 (0),
    Black Clip, White Clip 0..50 % (0.01 %)

  ALGORITHM (values 0..1, the same at 8 and 16 bits; alpha is kept)
    Y  = 0.299 R + 0.587 G + 0.114 B                       (luma)
    Bs = gauss(Y, sigma = ShRadius / 2), Bh likewise with HiRadius
         (three box passes; radius 0: B = Y, a plain tone curve)
    weight  w(b, t) = smoothstep(clamp(1 - b / t', 0, 1)),
            t' = 0.05 + 0.95 Tone / 100                    (tonal width)
    lift    L(b) = b ^ 0.5
    shadows:    b' = b + As w(b, ts) (L(b) - b),  gs = min(b' / b, 8)  (As = Amount / 100)
                Y1 = soft(Y gs, Y)
    highlights: on h = 1 - Bh and 1 - Y1 alike: h' = h + Ah w(h, th) (L(h) - h),
                Y2 = 1 - soft((1 - Y1) h' / h, 1 - Y1)
         (the gain multiplies the pixel, not its base, so local contrast
          and detail survive; soft(v, y) eases a lifted value v of y into 1
          above the knee k = max(0.8, y): k + (1 - k) tanh((v - k) / (1 - k)))
    midtone:    Y3 = Y2 + 2 m (Y2 - 0.5) Y2 (1 - Y2)        (m = Midtone / 100;
                monotonic for |m| <= 1)
    colour:     every channel c := Y3 + (c - Y) k, with
                k0 = (min(Y3, 1 - Y3) + e) / (min(Y, 1 - Y) + e)  (the chroma
                     that keeps the HSL saturation), e = 1/512,
                k  = 1 + (k0 - 1) (Color + 100) / 200;
                out-of-range colours move towards Y3 until they fit (hue kept)
    clip:       the Black Clip / White Clip percentiles of the result's luma
                (lo, hi) become the result's darkest / brightest luma (rmin,
                rmax), so that much of the shadows and highlights is clipped
                to the ends of the corrected range (more clip, more contrast;
                0 % changes nothing; no stretch to full black and white):
                c := rmin + (c - lo) (rmax - rmin) / (hi - lo)
  With both amounts and the midtone at 0 the image is unchanged (the clip
  settings alone change nothing).

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
  No ImgHiBit dependency (ImgFilters uses this unit): 16-bit pixels are
  passed as a pointer to B, G, R, A words.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore;

const
  ShFilterName = 'Shadows/Highlights';
  ShRadiusMax = 2500;
  ShClipMax = 50;

type
  TShParams = record
    ShAmount, ShTone, ShRadius: Single;
    HiAmount, HiTone, HiRadius: Single;
    Color, Midtone: Single;
    BlackClip, WhiteClip: Single;   (* % *)
  end;

  TShPixel16 = packed record
    B, G, R, A: Word;
  end;
  PShPixel16 = ^TShPixel16;

function ShDefaults: TShParams;
(* clamped to the ranges above *)
function ShClamp(const S: TShParams): TShParams;
function ShEqual(const A, B: TShParams): Boolean;
(* the three values of the effect (Effects > Adjust > Shadows/Highlights,
   the Filter layer): shadows amount, highlights amount, radius (both
   radii), the rest at the defaults *)
function ShFromFilterParams(Shadows, Highlights, Radius: Single): TShParams;
(* X with the filter's three values in it (shadow radius: Radius) *)
function ShWithFilterParams(const X: TShParams; Shadows, Highlights, Radius: Single): TShParams;
(* True when S changes nothing *)
function ShIsIdentity(const S: TShParams): Boolean;

procedure ShApply8(R: TRaster; const S: TShParams);
(* W x H 16-bit pixels (B, G, R, A words) at Data *)
procedure ShApply16(Data: Pointer; W, H: Integer; const S: TShParams);
(* the luma tone change alone (tests): Y (0..1) with its blurred bases *)
function ShToneAt(const S: TShParams; Y, Bs, Bh: Double): Double;

(* the effect's settings from its three values: ShFilterOverride with them
   while ShFilterOverrideOn (set by the effect.shadows-highlights command
   around one run, so the effect's mask, undo and 16-bit paths serve all
   ten settings), else ShFromFilterParams *)
function ShFilterSettings(Shadows, Highlights, Radius: Single): TShParams;

var
  ShFilterOverride: TShParams;
  ShFilterOverrideOn: Boolean = False;

(* the macro keys of the seven settings the effect's three values leave out *)
const
  ShExtraKeys: array[0..7] of string = ('shadow-tone', 'shadow-radius', 'highlight-tone',
    'highlight-radius', 'color', 'midtone', 'black-clip', 'white-clip');
  ShExtraCaptions: array[0..7] of string = ('Shadow tone', 'Shadow radius', 'Highlight tone',
    'Highlight radius', 'Colour', 'Midtone', 'Black clip %', 'White clip %');
  ShExtraMin: array[0..7] of Single = (0, 0, 0, 0, -100, -100, 0, 0);
  ShExtraMax: array[0..7] of Single = (100, ShRadiusMax, 100, ShRadiusMax, 100, 100, ShClipMax, ShClipMax);
  ShExtraDef: array[0..7] of Single = (50, 30, 50, 30, 20, 0, 0.01, 0.01);
procedure ShSetExtra(var S: TShParams; Index: Integer; V: Single);
function ShGetExtra(const S: TShParams; Index: Integer): Single;

(* .fxp: the settings (little-endian, versioned) *)
function ShToBytes(const S: TShParams): TBytes;
function ShFromBytes(const B: TBytes; Ofs, Len: Integer; out S: TShParams): Boolean;

implementation

type
  TSingleArr = array of Single;

const
  ShBytesVersion = 1;
  LiftExp = 0.5;
  Eps = 1 / 512;

function ShDefaults: TShParams;
begin
  Result.ShAmount := 35;
  Result.ShTone := 50;
  Result.ShRadius := 30;
  Result.HiAmount := 0;
  Result.HiTone := 50;
  Result.HiRadius := 30;
  Result.Color := 20;
  Result.Midtone := 0;
  Result.BlackClip := 0.01;
  Result.WhiteClip := 0.01;
end;

function ShClamp(const S: TShParams): TShParams;
begin
  Result.ShAmount := EnsureRange(S.ShAmount, 0, 100);
  Result.ShTone := EnsureRange(S.ShTone, 0, 100);
  Result.ShRadius := EnsureRange(S.ShRadius, 0, ShRadiusMax);
  Result.HiAmount := EnsureRange(S.HiAmount, 0, 100);
  Result.HiTone := EnsureRange(S.HiTone, 0, 100);
  Result.HiRadius := EnsureRange(S.HiRadius, 0, ShRadiusMax);
  Result.Color := EnsureRange(S.Color, -100, 100);
  Result.Midtone := EnsureRange(S.Midtone, -100, 100);
  Result.BlackClip := EnsureRange(S.BlackClip, 0, ShClipMax);
  Result.WhiteClip := EnsureRange(S.WhiteClip, 0, ShClipMax);
end;

function ShEqual(const A, B: TShParams): Boolean;
begin
  Result := (A.ShAmount = B.ShAmount) and (A.ShTone = B.ShTone) and (A.ShRadius = B.ShRadius) and
    (A.HiAmount = B.HiAmount) and (A.HiTone = B.HiTone) and (A.HiRadius = B.HiRadius) and
    (A.Color = B.Color) and (A.Midtone = B.Midtone) and (A.BlackClip = B.BlackClip) and
    (A.WhiteClip = B.WhiteClip);
end;

function ShFromFilterParams(Shadows, Highlights, Radius: Single): TShParams;
begin
  Result := ShDefaults;
  Result.ShAmount := Shadows;
  Result.HiAmount := Highlights;
  Result.ShRadius := Radius;
  Result.HiRadius := Radius;
  Result := ShClamp(Result);
end;

function ShWithFilterParams(const X: TShParams; Shadows, Highlights, Radius: Single): TShParams;
begin
  Result := X;
  Result.ShAmount := Shadows;
  Result.HiAmount := Highlights;
  Result.ShRadius := Radius;
  Result := ShClamp(Result);
end;

function ShFilterSettings(Shadows, Highlights, Radius: Single): TShParams;
begin
  if ShFilterOverrideOn then
  begin
    Result := ShFilterOverride;
    Result.ShAmount := Shadows;
    Result.HiAmount := Highlights;
    Result := ShClamp(Result);
  end
  else
    Result := ShFromFilterParams(Shadows, Highlights, Radius);
end;

procedure ShSetExtra(var S: TShParams; Index: Integer; V: Single);
begin
  case Index of
    0: S.ShTone := V;
    1: S.ShRadius := V;
    2: S.HiTone := V;
    3: S.HiRadius := V;
    4: S.Color := V;
    5: S.Midtone := V;
    6: S.BlackClip := V;
    7: S.WhiteClip := V;
  end;
end;

function ShGetExtra(const S: TShParams; Index: Integer): Single;
begin
  case Index of
    0: Result := S.ShTone;
    1: Result := S.ShRadius;
    2: Result := S.HiTone;
    3: Result := S.HiRadius;
    4: Result := S.Color;
    5: Result := S.Midtone;
    6: Result := S.BlackClip;
  else
    Result := S.WhiteClip;
  end;
end;

function ShIsIdentity(const S: TShParams): Boolean;
begin
  Result := (S.ShAmount = 0) and (S.HiAmount = 0) and (S.Midtone = 0);
end;

(* ====================================================================== *)
(* tone                                                                    *)
(* ====================================================================== *)

function Weight(B, Tone: Double): Double; inline;
var
  T, W: Double;
begin
  T := 0.05 + 0.95 * EnsureRange(Tone, 0, 100) / 100;
  W := EnsureRange(1 - B / T, 0, 1);
  Result := W * W * (3 - 2 * W);
end;

(* the gain that lifts a base B by Amount (0..1) *)
function Gain(B, Amount, Tone: Double): Double; inline;
var
  B2: Double;
begin
  if (Amount <= 0) or (B >= 1) then Exit(1);
  if B < 1e-4 then B := 1e-4;
  B2 := B + Amount * Weight(B, Tone) * (Power(B, LiftExp) - B);
  Result := Min(B2 / B, 8);
end;

(* the lifted value V of Base eased into 1: unchanged up to the knee
   K = max(0.8, Base), above it K + (1 - K) tanh((V - K) / (1 - K)) *)
function Soft(V, Base: Double): Double; inline;
var
  K: Double;
begin
  K := Max(0.8, Base);
  if (V <= K) or (K >= 1) then Result := Min(V, 1)
  else Result := K + (1 - K) * Tanh((V - K) / (1 - K));
end;

function ShToneAt(const S: TShParams; Y, Bs, Bh: Double): Double;
var
  Y1, H, M: Double;
begin
  Y1 := Y;
  if S.ShAmount > 0 then Y1 := Soft(Y * Gain(Bs, S.ShAmount / 100, S.ShTone), Y);
  if S.HiAmount > 0 then
  begin
    H := 1 - Y1;
    H := Soft(H * Gain(1 - Bh, S.HiAmount / 100, S.HiTone), H);
    Y1 := 1 - H;
  end;
  M := S.Midtone / 100;
  if M <> 0 then Y1 := Y1 + 2 * M * (Y1 - 0.5) * Y1 * (1 - Y1);
  Result := EnsureRange(Y1, 0, 1);
end;

(* ====================================================================== *)
(* blur                                                                    *)
(* ====================================================================== *)

procedure BoxH(const Src: TSingleArr; var Dst: TSingleArr; W, H, R: Integer);
var
  X, Y, I, Row: Integer;
  Acc, Inv: Double;
begin
  Inv := 1 / (2 * R + 1);
  for Y := 0 to H - 1 do
  begin
    Row := Y * W;
    Acc := 0;
    for I := -R to R do Acc := Acc + Src[Row + EnsureRange(I, 0, W - 1)];
    for X := 0 to W - 1 do
    begin
      Dst[Row + X] := Acc * Inv;
      Acc := Acc + Src[Row + Min(X + R + 1, W - 1)] - Src[Row + Max(X - R, 0)];
    end;
  end;
end;

procedure BoxV(const Src: TSingleArr; var Dst: TSingleArr; W, H, R: Integer);
var
  X, Y, I: Integer;
  Acc, Inv: Double;
begin
  Inv := 1 / (2 * R + 1);
  for X := 0 to W - 1 do
  begin
    Acc := 0;
    for I := -R to R do Acc := Acc + Src[EnsureRange(I, 0, H - 1) * W + X];
    for Y := 0 to H - 1 do
    begin
      Dst[Y * W + X] := Acc * Inv;
      Acc := Acc + Src[Min(Y + R + 1, H - 1) * W + X] - Src[Max(Y - R, 0) * W + X];
    end;
  end;
end;

(* Gaussian of standard deviation Sigma (three box passes) *)
function Blurred(const P: TSingleArr; W, H: Integer; Sigma: Double): TSingleArr;
var
  R, K: Integer;
  T: TSingleArr;
begin
  Result := Copy(P, 0, Length(P));
  if (Sigma < 0.3) or (W * H = 0) then Exit;
  R := Trunc((Sqrt(12 * Sigma * Sigma / 3 + 1) - 1) / 2 + 0.5);
  R := Max(1, Min(R, Max(W, H)));
  SetLength(T, Length(P));
  for K := 1 to 3 do
  begin
    BoxH(Result, T, W, H, R);
    BoxV(T, Result, W, H, R);
  end;
end;

(* ====================================================================== *)
(* engine                                                                  *)
(* ====================================================================== *)

(* the percentile Pct (0..100) of the values V where Use is set *)
function Percentile(const V: TSingleArr; const Use: array of Boolean; Pct: Double): Double;
const
  Bins = 4096;
var
  H: array of Integer;
  I, N, K, Target, Acc: Integer;
begin
  SetLength(H, Bins);
  N := 0;
  for I := 0 to High(V) do
    if Use[I] then
    begin
      Inc(H[EnsureRange(Trunc(V[I] * (Bins - 1) + 0.5), 0, Bins - 1)]);
      Inc(N);
    end;
  if N = 0 then Exit(0);
  Target := Trunc(N * EnsureRange(Pct, 0, 100) / 100);
  Target := EnsureRange(Target, 0, N - 1);
  Acc := 0;
  for K := 0 to Bins - 1 do
  begin
    Acc := Acc + H[K];
    if Acc > Target then Exit(K / (Bins - 1));
  end;
  Result := 1;
end;

procedure Process(var R, G, B: TSingleArr; const Use: array of Boolean; W, H: Integer;
  const S0: TShParams);
var
  S: TShParams;
  N, I: Integer;
  Y, Bs, Bh: TSingleArr;
  Y0, Y3, K0, K, T, C, MaxC, MinC, F, Lo, Hi, Sc, RMin, RMax: Double;
  Cv: array[0..2] of Double;
  J: Integer;
  AnyUse: Boolean;
begin
  S := ShClamp(S0);
  N := W * H;
  if N = 0 then Exit;
  if ShIsIdentity(S) then Exit;
  SetLength(Y, N);
  AnyUse := False;
  for I := 0 to N - 1 do
  begin
    Y[I] := 0.299 * R[I] + 0.587 * G[I] + 0.114 * B[I];
    if Use[I] then AnyUse := True;
  end;
  if S.ShAmount > 0 then Bs := Blurred(Y, W, H, S.ShRadius / 2) else Bs := nil;
  if S.HiAmount > 0 then
  begin
    if (Bs <> nil) and (S.HiRadius = S.ShRadius) then Bh := Bs
    else Bh := Blurred(Y, W, H, S.HiRadius / 2);
  end
  else
    Bh := nil;
  T := (S.Color + 100) / 200;
  for I := 0 to N - 1 do
  begin
    Y0 := Y[I];
    if Bs <> nil then Lo := Bs[I] else Lo := Y0;
    if Bh <> nil then Hi := Bh[I] else Hi := Y0;
    Y3 := ShToneAt(S, Y0, Lo, Hi);
    if Y3 = Y0 then Continue;
    K0 := (Min(Y3, 1 - Y3) + Eps) / (Min(Y0, 1 - Y0) + Eps);
    K0 := EnsureRange(K0, 0, 8);
    K := 1 + (K0 - 1) * T;
    Cv[0] := Y3 + (R[I] - Y0) * K;
    Cv[1] := Y3 + (G[I] - Y0) * K;
    Cv[2] := Y3 + (B[I] - Y0) * K;
    MaxC := Max(Cv[0], Max(Cv[1], Cv[2]));
    MinC := Min(Cv[0], Min(Cv[1], Cv[2]));
    F := 1;
    if MaxC > 1 then F := Min(F, (1 - Y3) / Max(MaxC - Y3, 1e-9));
    if MinC < 0 then F := Min(F, Y3 / Max(Y3 - MinC, 1e-9));
    if F < 1 then
      for J := 0 to 2 do Cv[J] := Y3 + (Cv[J] - Y3) * F;
    R[I] := EnsureRange(Cv[0], 0, 1);
    G[I] := EnsureRange(Cv[1], 0, 1);
    B[I] := EnsureRange(Cv[2], 0, 1);
  end;
  (* black / white clip: the result's percentiles onto its own ends *)
  if not AnyUse or ((S.BlackClip = 0) and (S.WhiteClip = 0)) then Exit;
  RMin := 1;
  RMax := 0;
  for I := 0 to N - 1 do
  begin
    Y[I] := 0.299 * R[I] + 0.587 * G[I] + 0.114 * B[I];
    if Use[I] then
    begin
      if Y[I] < RMin then RMin := Y[I];
      if Y[I] > RMax then RMax := Y[I];
    end;
  end;
  if S.BlackClip > 0 then Lo := Max(RMin, Percentile(Y, Use, S.BlackClip)) else Lo := RMin;
  if S.WhiteClip > 0 then Hi := Min(RMax, Percentile(Y, Use, 100 - S.WhiteClip)) else Hi := RMax;
  if (Hi - Lo < 1 / 1024) or ((Lo <= RMin) and (Hi >= RMax)) then Exit;
  Sc := (RMax - RMin) / (Hi - Lo);
  for I := 0 to N - 1 do
  begin
    C := RMin + (R[I] - Lo) * Sc;
    R[I] := EnsureRange(C, 0, 1);
    C := RMin + (G[I] - Lo) * Sc;
    G[I] := EnsureRange(C, 0, 1);
    C := RMin + (B[I] - Lo) * Sc;
    B[I] := EnsureRange(C, 0, 1);
  end;
end;

procedure ShApply8(R: TRaster; const S: TShParams);
var
  PR, PG, PB: TSingleArr;
  Use: array of Boolean;
  N, I: Integer;
  Q: PPixel;
begin
  N := R.Width * R.Height;
  if (N = 0) or ShIsIdentity(ShClamp(S)) then Exit;
  SetLength(PR, N);
  SetLength(PG, N);
  SetLength(PB, N);
  SetLength(Use, N);
  Q := R.PixelPtr(0, 0);
  for I := 0 to N - 1 do
  begin
    PR[I] := Q^.R / 255;
    PG[I] := Q^.G / 255;
    PB[I] := Q^.B / 255;
    Use[I] := Q^.A > 0;
    Inc(Q);
  end;
  Process(PR, PG, PB, Use, R.Width, R.Height, S);
  Q := R.PixelPtr(0, 0);
  for I := 0 to N - 1 do
  begin
    Q^.R := Trunc(PR[I] * 255 + 0.5);
    Q^.G := Trunc(PG[I] * 255 + 0.5);
    Q^.B := Trunc(PB[I] * 255 + 0.5);
    Inc(Q);
  end;
end;

procedure ShApply16(Data: Pointer; W, H: Integer; const S: TShParams);
var
  PR, PG, PB: TSingleArr;
  Use: array of Boolean;
  N, I: Integer;
  Q: PShPixel16;
begin
  N := W * H;
  if (N <= 0) or (Data = nil) or ShIsIdentity(ShClamp(S)) then Exit;
  SetLength(PR, N);
  SetLength(PG, N);
  SetLength(PB, N);
  SetLength(Use, N);
  Q := PShPixel16(Data);
  for I := 0 to N - 1 do
  begin
    PR[I] := Q^.R / 65535;
    PG[I] := Q^.G / 65535;
    PB[I] := Q^.B / 65535;
    Use[I] := Q^.A > 0;
    Inc(Q);
  end;
  Process(PR, PG, PB, Use, W, H, S);
  Q := PShPixel16(Data);
  for I := 0 to N - 1 do
  begin
    Q^.R := Trunc(PR[I] * 65535 + 0.5);
    Q^.G := Trunc(PG[I] * 65535 + 0.5);
    Q^.B := Trunc(PB[I] * 65535 + 0.5);
    Inc(Q);
  end;
end;

(* ====================================================================== *)
(* .fxp                                                                    *)
(* ====================================================================== *)

function ShToBytes(const S: TShParams): TBytes;
var
  V: array[0..9] of Single;
  I, K: Integer;
  C: Cardinal;
begin
  V[0] := S.ShAmount; V[1] := S.ShTone; V[2] := S.ShRadius;
  V[3] := S.HiAmount; V[4] := S.HiTone; V[5] := S.HiRadius;
  V[6] := S.Color; V[7] := S.Midtone; V[8] := S.BlackClip; V[9] := S.WhiteClip;
  Result := nil;
  SetLength(Result, 2 + 10 * 4);
  Result[0] := ShBytesVersion and $FF;
  Result[1] := ShBytesVersion shr 8;
  for I := 0 to 9 do
  begin
    (* fixed point 1/65536 (exact for the dialog's values) *)
    C := Cardinal(Round(EnsureRange(V[I], -30000, 30000) * 65536));
    for K := 0 to 3 do Result[2 + I * 4 + K] := (C shr (8 * K)) and $FF;
  end;
end;

function ShFromBytes(const B: TBytes; Ofs, Len: Integer; out S: TShParams): Boolean;
var
  V: array[0..9] of Single;
  I, K: Integer;
  C: Cardinal;
begin
  S := ShDefaults;
  Result := False;
  if (Ofs < 0) or (Len < 42) or (Ofs + Len > Length(B)) then Exit;
  if (B[Ofs] or (B[Ofs + 1] shl 8)) <> ShBytesVersion then Exit;
  for I := 0 to 9 do
  begin
    C := 0;
    for K := 0 to 3 do C := C or (Cardinal(B[Ofs + 2 + I * 4 + K]) shl (8 * K));
    V[I] := Integer(C) / 65536;
  end;
  S.ShAmount := V[0]; S.ShTone := V[1]; S.ShRadius := V[2];
  S.HiAmount := V[3]; S.HiTone := V[4]; S.HiRadius := V[5];
  S.Color := V[6]; S.Midtone := V[7]; S.BlackClip := V[8]; S.WhiteClip := V[9];
  S := ShClamp(S);
  Result := True;
end;

end.
