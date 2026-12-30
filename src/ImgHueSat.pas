unit ImgHueSat;

(*
  FMXPaint - Hue/Saturation as Photoshop computes it (huesat workstream).

  The parameters of the Hue/Saturation adjustment beyond the master hue,
  saturation and lightness (which stay in ImgAdjust.TAdjustParams.Hue,
  Saturation, Lightness for older files, macros and JSON): Colorize, and
  six colour ranges (Reds, Yellows, Greens, Cyans, Blues, Magentas), each
  with its own hue, saturation and lightness and Photoshop's four range
  sliders. The engine (8 and 16 bits), the 'hue2' / 'hue ' block of a
  Photoshop file, and the .fxp extension of the parameters.

  The formulas were derived from Photoshop's own renderings: the merged
  image Photoshop stores in a PSD file, compared with the layers under
  each adjustment, for the test files of the MIT-licensed psd-tools
  project (tests/psd_files/adjustments/huesaturation_rgb, _saturation_rgb,
  _lightness_rgb, _colorize_rgb: sixteen adjustment layers, 8550 pixels
  of known input each). Rounding inside Photoshop is not fully known; the
  formulas below reproduce those files to within a mean of 0.02 .. 0.9
  levels per pixel (most pixels exact or off by one; see TestHueSat).

  Notation: values 0..255 (16 bits: 0..65535, the same formulas on that
  scale), mx / mn the largest / smallest channel, L = (mx + mn) / 2,
  S the HSL saturation, H the HSL (hexcone) hue in degrees.
    q(v) = trunc(v * 2.55)            (a slider -100..100 as -255..255)

  RANGE WEIGHT of a range with sliders a (begin ramp), b (begin), c (end),
  d (end ramp), all in degrees and read going round the circle from a:
    w(h) = (h - a) / (b - a)   between a and b,
           1                   between b and c,
           (d - h) / (d - c)   between c and d,
           0                   elsewhere
  taken at h = H - 0.5 (fitted: the ramps sit half a degree late).
  Overlapping ranges ADD.

  MASTER LIGHTNESS (first, on each channel, rounded): with l = q(Lightness)
    l >= 0:  c := round(c + (255 - c) * l / 255)
    l <  0:  c := round(c * (255 + l) / 255)
  then everything else is computed from the result (the hue that weights
  the ranges included).

  RANGE LIGHTNESS: t = clamp(sum w_i * Lightness_i, -100, 100) / 100
    t >= 0:  c := c + (mx - c) * t     (towards the largest channel)
    t <  0:  c := c + (c - mn) * t     (towards the smallest)
  (Photoshop's range lightness keeps the value of a colour and fades it
  to grey; the master lightness fades to white or black.)

  HUE: the hue turns by Hue + sum w_i * Hue_i degrees; mx and mn stay.

  SATURATION: a slider value s as a factor
    m(s) = (255 + q(s)) / 255                 s <= 0
    m(s) = 255 / max(2, 255 - q(s))           s >  0   (+100: 127.5)
  M = m(Saturation) * max(0, 1 + sum w_i * (m(Saturation_i) - 1))
  (the ranges add their factors' excess, the master multiplies),
  S' = min(1, S * M), and every channel moves from L by S' / S:
    c := L + (c - L) * S' / S
  Last the channels are rounded (and clamped).

  COLORIZE (the ranges are not used):
    L = floor((mx + mn) / 2), l = q(ColorizeLightness),
    L' = round(L + (255 - L) * l / 255) or round(L * (255 + l) / 255),
    out = HSL(ColorizeHue, q(ColorizeSaturation) / 255, L'), rounded.
    (adjexact: the saturation through q, as the other sliders: 45 ->
    114 / 255 = 0.447; the outputs of huesaturation_colorize_rgb give
    0.446, 0.658 and 0.247 for 45, 66 and 25. Unresolved: the colorize
    hue lands up to 0.6 degree off (206 acts as 206.6, 242 as 241.6),
    a level or two on the middle channel.)

  The 'hue2' block (and the older 'hue '): u16 version, u8 colorize, u8
  pad, colorize hue (-180..180), saturation, lightness (i16 each), master
  hue, saturation, lightness, then six ranges of four sliders and three
  values (i16 each); Photoshop may append more bytes, which are kept and
  written back unchanged.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore;

const
  HsRangeCount = 6;
  HsRangeNames: array[0..HsRangeCount - 1] of string = ('Reds', 'Yellows', 'Greens',
    'Cyans', 'Blues', 'Magentas');
  HsRangeKeys: array[0..HsRangeCount - 1] of string = ('reds', 'yellows', 'greens',
    'cyans', 'blues', 'magentas');

type
  (* a 16-bit pixel as ImgHiBit.TPixel16 lays it out (this unit stays free
     of ImgHiBit: ImgFilters uses it, and ImgHiBit's effects register
     after ImgFilters' own) *)
  THsPixel16 = packed record
    B, G, R, A: Word;
  end;
  PHsPixel16 = ^THsPixel16;

  (* one colour range: sliders A (begin ramp), B (begin), C (end), D (end
     ramp) in degrees 0..359, read going round from A; its hue -180..180,
     saturation and lightness -100..100 *)
  THsRange = record
    A, B, C, D: Integer;
    Hue, Sat, Light: Integer;
  end;
  THsRanges = array[0..HsRangeCount - 1] of THsRange;

  THueSatExtra = record
    Colorize: Boolean;
    ColHue: Integer;     (* 0..359 *)
    ColSat: Integer;     (* 0..100 *)
    ColLight: Integer;   (* -100..100 *)
    Ranges: THsRanges;
    (* Photoshop: the block's version (2 = 'hue2', below 2 = the older 'hue ')
       and bytes after the range records, written back unchanged *)
    PsdVersion: Integer;
    PsdTail: TBytes;
  end;

(* Photoshop's default sliders of range I (Reds 315/345/15/45, ...) *)
function HsRangeDefault(I: Integer): THsRange;
function HueSatExtraDefaults: THueSatExtra;
(* True when X does nothing more than the master settings do (no
   colorize, no range values, default sliders, no Photoshop extras) *)
function HueSatExtraIsDefault(const X: THueSatExtra): Boolean;
function HueSatExtraEqual(const A, B: THueSatExtra): Boolean;
(* sliders in order going round the circle from A *)
function HsRangeSlidersValid(A, B, C, D: Integer): Boolean;
(* weight 0..1 of range R at hue H (degrees) *)
function HsRangeWeight(const R: THsRange; H: Double): Double;
(* the range a hue (degrees) belongs to by default: 0 Reds .. 5 Magentas *)
function HsRangeOfHue(H: Double): Integer;

(* the colour of the range bar at hue H (degrees) *)
function HsHueColor(H: Double): TPixel;

(* the master lightness as a per-channel table (8 bits: 256 entries) *)
procedure HueSatLightLut8(Light: Integer; out L: array of Byte);
(* 16 bits: L must hold 65536 entries *)
procedure HueSatLightLut16(Light: Integer; var L: array of Word);

(* the adjustment on a whole raster (alpha kept) *)
procedure HueSatApply8(R: TRaster; Hue, Sat, Light: Integer; const X: THueSatExtra);
(* Count 16-bit pixels (ImgHiBit.TPixel16) at Data; LightLut: the master
   lightness table of HueSatLightLut16, or empty to build it here *)
procedure HueSatApply16(Data: Pointer; Count: Integer; Hue, Sat, Light: Integer;
  const X: THueSatExtra; const LightLut: array of Word);
(* one colour (tests, the dialog's swatches) *)
function HueSatPixel(const P: TPixel; Hue, Sat, Light: Integer; const X: THueSatExtra): TPixel;

(* Photoshop's 'hue2' / 'hue ' block (D[Ofs .. Ofs + Len - 1]) *)
function HsPsdRead(const D: TBytes; Ofs, Len: Integer; out Hue, Sat, Light: Integer;
  out X: THueSatExtra): Boolean;
function HsPsdWrite(Hue, Sat, Light: Integer; const X: THueSatExtra): TBytes;
(* the block key Photoshop uses for X ('hue2', or 'hue ' for version 0) *)
function HsPsdKey(const X: THueSatExtra): string;

(* .fxp: the extra settings (little-endian, versioned) *)
function HueSatExtraToBytes(const X: THueSatExtra): TBytes;
function HueSatExtraFromBytes(const B: TBytes; Ofs, Len: Integer; out X: THueSatExtra): Boolean;

implementation

const
  DefSliders: array[0..HsRangeCount - 1, 0..3] of Integer = (
    (315, 345, 15, 45), (15, 45, 75, 105), (75, 105, 135, 165),
    (135, 165, 195, 225), (195, 225, 255, 285), (255, 285, 315, 345));
  (* the ramps sit half a degree late (fitted to Photoshop's renderings) *)
  WeightHueOffset = -0.5;

function HsRangeDefault(I: Integer): THsRange;
begin
  I := EnsureRange(I, 0, HsRangeCount - 1);
  Result.A := DefSliders[I, 0];
  Result.B := DefSliders[I, 1];
  Result.C := DefSliders[I, 2];
  Result.D := DefSliders[I, 3];
  Result.Hue := 0;
  Result.Sat := 0;
  Result.Light := 0;
end;

function HueSatExtraDefaults: THueSatExtra;
var
  I: Integer;
begin
  Result.Colorize := False;
  Result.ColHue := 0;
  Result.ColSat := 25;
  Result.ColLight := 0;
  for I := 0 to HsRangeCount - 1 do Result.Ranges[I] := HsRangeDefault(I);
  Result.PsdVersion := 2;
  Result.PsdTail := nil;
end;

function SameRange(const A, B: THsRange): Boolean;
begin
  Result := (A.A = B.A) and (A.B = B.B) and (A.C = B.C) and (A.D = B.D) and
    (A.Hue = B.Hue) and (A.Sat = B.Sat) and (A.Light = B.Light);
end;

function HueSatExtraEqual(const A, B: THueSatExtra): Boolean;
var
  I: Integer;
begin
  Result := (A.Colorize = B.Colorize) and (A.ColHue = B.ColHue) and (A.ColSat = B.ColSat) and
    (A.ColLight = B.ColLight) and (A.PsdVersion = B.PsdVersion) and
    (Length(A.PsdTail) = Length(B.PsdTail));
  if not Result then Exit;
  for I := 0 to HsRangeCount - 1 do
    if not SameRange(A.Ranges[I], B.Ranges[I]) then Exit(False);
  if (Length(A.PsdTail) > 0) and not CompareMem(@A.PsdTail[0], @B.PsdTail[0], Length(A.PsdTail)) then
    Result := False;
end;

function HueSatExtraIsDefault(const X: THueSatExtra): Boolean;
begin
  Result := HueSatExtraEqual(X, HueSatExtraDefaults);
end;

function Rel(V, A: Integer): Integer;
begin
  Result := ((V - A) mod 360 + 360) mod 360;
end;

function HsRangeSlidersValid(A, B, C, D: Integer): Boolean;
begin
  Result := (A >= 0) and (A < 360) and (B >= 0) and (B < 360) and (C >= 0) and (C < 360) and
    (D >= 0) and (D < 360) and (Rel(B, A) <= Rel(C, A)) and (Rel(C, A) <= Rel(D, A));
end;

function HsRangeWeight(const R: THsRange; H: Double): Double;
var
  B, C, D: Integer;
  X: Double;
begin
  B := Rel(R.B, R.A);
  C := Rel(R.C, R.A);
  D := Rel(R.D, R.A);
  X := H - R.A;
  X := X - 360 * Floor(X / 360);
  if X < B then Result := X / B
  else if X <= C then Result := 1
  else if X < D then Result := (D - X) / (D - C)
  else Result := 0;
end;

function HsRangeOfHue(H: Double): Integer;
begin
  H := H - 360 * Floor(H / 360);
  Result := Floor((H + 30) / 60) mod 6;
end;

(* ---------------------------------------------------------------------- *)
(* HSL helpers (doubles on the scale 0..Top)                               *)
(* ---------------------------------------------------------------------- *)

function HueOf(R, G, B, Mx, Mn: Double): Double;
var
  D: Double;
begin
  D := Mx - Mn;
  if D <= 0 then Exit(0);
  if Mx = R then
  begin
    Result := (G - B) / D;
    if Result < 0 then Result := Result + 6;
  end
  else if Mx = G then Result := (B - R) / D + 2
  else Result := (R - G) / D + 4;
  Result := Result * 60;
end;

(* the channels of hue H (degrees) with the given largest and smallest *)
procedure FromHue(H, Mx, Mn: Double; out R, G, B: Double);
var
  K: Integer;
  F, Up, Dn: Double;
begin
  H := H - 360 * Floor(H / 360);
  if H >= 360 then H := 0;
  K := Trunc(H / 60);
  if K > 5 then K := 5;
  F := H / 60 - K;
  Up := Mn + (Mx - Mn) * F;
  Dn := Mx - (Mx - Mn) * F;
  case K of
    0: begin R := Mx; G := Up; B := Mn; end;
    1: begin R := Dn; G := Mx; B := Mn; end;
    2: begin R := Mn; G := Mx; B := Up; end;
    3: begin R := Mn; G := Dn; B := Mx; end;
    4: begin R := Up; G := Mn; B := Mx; end;
  else
    begin R := Mx; G := Mn; B := Dn; end;
  end;
end;

function HsHueColor(H: Double): TPixel;
var
  R, G, B: Double;
begin
  FromHue(H, 255, 0, R, G, B);
  Result := MakePixel(Round(R), Round(G), Round(B), 255);
end;

(* q(v) = trunc(v * 2.55) *)
function Q255(V: Integer): Integer;
begin
  Result := (V * 255) div 100;
end;

function LightOp(C, Top: Double; LV: Integer): Double;
begin
  if LV >= 0 then Result := C + (Top - C) * LV / 255
  else Result := C * (255 + LV) / 255;
end;

function RoundHalfUp(V: Double): Integer;
begin
  Result := Floor(V + 0.5);
end;

procedure HueSatLightLut8(Light: Integer; out L: array of Byte);
var
  I, LV: Integer;
begin
  LV := Q255(EnsureRange(Light, -100, 100));
  for I := 0 to Min(255, High(L)) do L[I] := EnsureRange(RoundHalfUp(LightOp(I, 255, LV)), 0, 255);
end;

procedure HueSatLightLut16(Light: Integer; var L: array of Word);
var
  I, LV: Integer;
begin
  LV := Q255(EnsureRange(Light, -100, 100));
  for I := 0 to Min(65535, High(L)) do L[I] := EnsureRange(RoundHalfUp(LightOp(I, 65535, LV)), 0, 65535);
end;

(* ---------------------------------------------------------------------- *)
(* the prepared settings                                                   *)
(* ---------------------------------------------------------------------- *)

type
  THsActive = record
    R: THsRange;
    MSat: Double;   (* m(Sat) - 1 *)
  end;

  THsPrep = record
    Colorize: Boolean;
    ColHue, ColSat: Double;
    ColLV: Integer;
    Hue: Double;
    MMaster: Double;
    N: Integer;
    Act: array[0..HsRangeCount - 1] of THsActive;
    Identity: Boolean; (* after the master lightness nothing changes *)
  end;

function SatFactor(S: Integer): Double;
var
  V: Integer;
begin
  V := Q255(EnsureRange(S, -100, 100));
  if V <= 0 then Result := (255 + V) / 255
  else Result := 255 / Max(2, 255 - V);
end;

procedure Prepare(Hue, Sat, Light: Integer; const X: THueSatExtra; out P: THsPrep);
var
  I: Integer;
  R: THsRange;
begin
  P.Colorize := X.Colorize;
  P.ColHue := ((X.ColHue mod 360) + 360) mod 360;
  P.ColSat := Q255(EnsureRange(X.ColSat, 0, 100)) / 255; (* adjexact: q(s) / 255 *)
  P.ColLV := Q255(EnsureRange(X.ColLight, -100, 100));
  P.Hue := Hue;
  P.MMaster := SatFactor(Sat);
  P.N := 0;
  for I := 0 to HsRangeCount - 1 do
  begin
    R := X.Ranges[I];
    if (R.Hue = 0) and (R.Sat = 0) and (R.Light = 0) then Continue;
    if not HsRangeSlidersValid(R.A, R.B, R.C, R.D) then Continue;
    P.Act[P.N].R := R;
    P.Act[P.N].MSat := SatFactor(R.Sat) - 1;
    Inc(P.N);
  end;
  P.Identity := (not P.Colorize) and (P.N = 0) and (Hue mod 360 = 0) and (Sat = 0);
end;

(* R, G, B: the channels after the master lightness (0..Top); returns the
   result, not yet rounded *)
procedure HsCore(const P: THsPrep; Top: Double; var R, G, B: Double);
var
  Mx, Mn, H, W, DH, LS, M, T, L, S, S2, Ratio: Double;
  I: Integer;
begin
  Mx := Max(R, Max(G, B));
  Mn := Min(R, Min(G, B));
  if Mx <= Mn then Exit; (* grey: no hue, nothing to saturate *)
  H := HueOf(R, G, B, Mx, Mn);
  DH := P.Hue;
  LS := 0;
  M := 1;
  if P.N > 0 then
  begin
    for I := 0 to P.N - 1 do
    begin
      W := HsRangeWeight(P.Act[I].R, H + WeightHueOffset);
      if W <= 0 then Continue;
      DH := DH + W * P.Act[I].R.Hue;
      LS := LS + W * P.Act[I].R.Light;
      M := M + W * P.Act[I].MSat;
    end;
    if M < 1E-9 then M := 0; (* the ramps' rounding: weights that sum to 1 *)
  end;
  M := M * P.MMaster;
  (* range lightness: towards the largest / smallest channel *)
  if LS <> 0 then
  begin
    T := EnsureRange(LS, -100, 100) / 100;
    if T > 0 then
    begin
      R := R + (Mx - R) * T;
      G := G + (Mx - G) * T;
      B := B + (Mx - B) * T;
    end
    else
    begin
      R := R + (R - Mn) * T;
      G := G + (G - Mn) * T;
      B := B + (B - Mn) * T;
    end;
    Mx := Max(R, Max(G, B));
    Mn := Min(R, Min(G, B));
  end;
  (* hue: the largest and smallest channel stay *)
  if DH <> 0 then FromHue(H + DH, Mx, Mn, R, G, B);
  (* saturation in HSL, lightness kept *)
  if (M <> 1) and (Mx > Mn) then
  begin
    L := (Mx + Mn) / 2;
    if L <= Top / 2 then S := (Mx - Mn) / (Mx + Mn)
    else S := (Mx - Mn) / (2 * Top - Mx - Mn);
    S2 := S * M;
    if S2 > 1 then S2 := 1;
    if S > 0 then Ratio := S2 / S else Ratio := 1;
    R := L + (R - L) * Ratio;
    G := L + (G - L) * Ratio;
    B := L + (B - L) * Ratio;
  end;
end;

(* colorize: Lum = floor((mx + mn) / 2) of the input (0..Top) *)
procedure HsColorize(const P: THsPrep; Top: Double; Lum: Integer; out R, G, B: Double);
var
  L, C: Double;
begin
  L := RoundHalfUp(LightOp(Lum, Top, P.ColLV));
  if L <= Top / 2 then C := L * P.ColSat else C := (Top - L) * P.ColSat;
  FromHue(P.ColHue, L + C, L - C, R, G, B);
end;

function ClampRound(V, Top: Double): Integer;
begin
  Result := RoundHalfUp(V);
  if Result < 0 then Result := 0
  else if Result > Top then Result := Round(Top);
end;

procedure HueSatApply8(R: TRaster; Hue, Sat, Light: Integer; const X: THueSatExtra);
var
  P: THsPrep;
  Lut: array[0..255] of Byte;
  I, N: Integer;
  Q: PPixel;
  FR, FG, FB: Double;
begin
  N := R.Width * R.Height;
  if N = 0 then Exit;
  Prepare(Hue, Sat, Light, X, P);
  HueSatLightLut8(Light, Lut);
  Q := R.PixelPtr(0, 0);
  for I := 0 to N - 1 do
  begin
    if P.Colorize then
    begin
      HsColorize(P, 255, (Max(Q^.R, Max(Q^.G, Q^.B)) + Min(Q^.R, Min(Q^.G, Q^.B))) div 2, FR, FG, FB);
      Q^.R := ClampRound(FR, 255);
      Q^.G := ClampRound(FG, 255);
      Q^.B := ClampRound(FB, 255);
    end
    else
    begin
      Q^.R := Lut[Q^.R];
      Q^.G := Lut[Q^.G];
      Q^.B := Lut[Q^.B];
      if not P.Identity then
      begin
        FR := Q^.R;
        FG := Q^.G;
        FB := Q^.B;
        HsCore(P, 255, FR, FG, FB);
        Q^.R := ClampRound(FR, 255);
        Q^.G := ClampRound(FG, 255);
        Q^.B := ClampRound(FB, 255);
      end;
    end;
    Inc(Q);
  end;
end;

procedure HueSatApply16(Data: Pointer; Count: Integer; Hue, Sat, Light: Integer;
  const X: THueSatExtra; const LightLut: array of Word);
var
  P: THsPrep;
  Lut: array of Word;
  I, N: Integer;
  Q: PHsPixel16;
  FR, FG, FB: Double;
begin
  N := Count;
  if (N <= 0) or (Data = nil) then Exit;
  Prepare(Hue, Sat, Light, X, P);
  Lut := nil;
  SetLength(Lut, 65536);
  if Length(LightLut) >= 65536 then
  begin
    for I := 0 to 65535 do Lut[I] := LightLut[I];
  end
  else if not P.Colorize then HueSatLightLut16(Light, Lut);
  Q := Data;
  for I := 0 to N - 1 do
  begin
    if P.Colorize then
    begin
      HsColorize(P, 65535, (Integer(Max(Q^.R, Max(Q^.G, Q^.B))) + Min(Q^.R, Min(Q^.G, Q^.B))) div 2,
        FR, FG, FB);
      Q^.R := ClampRound(FR, 65535);
      Q^.G := ClampRound(FG, 65535);
      Q^.B := ClampRound(FB, 65535);
    end
    else
    begin
      Q^.R := Lut[Q^.R];
      Q^.G := Lut[Q^.G];
      Q^.B := Lut[Q^.B];
      if not P.Identity then
      begin
        FR := Q^.R;
        FG := Q^.G;
        FB := Q^.B;
        HsCore(P, 65535, FR, FG, FB);
        Q^.R := ClampRound(FR, 65535);
        Q^.G := ClampRound(FG, 65535);
        Q^.B := ClampRound(FB, 65535);
      end;
    end;
    Inc(Q);
  end;
end;

function HueSatPixel(const P: TPixel; Hue, Sat, Light: Integer; const X: THueSatExtra): TPixel;
var
  R: TRaster;
begin
  R := TRaster.Create(1, 1);
  try
    R[0, 0] := P;
    HueSatApply8(R, Hue, Sat, Light, X);
    Result := R[0, 0];
  finally
    R.Free;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* Photoshop's block                                                       *)
(* ---------------------------------------------------------------------- *)

function BI16(const D: TBytes; P: Integer): Integer;
begin
  Result := (D[P] shl 8) or D[P + 1];
  if Result >= $8000 then Result := Result - $10000;
end;

function HsPsdRead(const D: TBytes; Ofs, Len: Integer; out Hue, Sat, Light: Integer;
  out X: THueSatExtra): Boolean;
var
  I, Q, E: Integer;
  R: THsRange;
begin
  X := HueSatExtraDefaults;
  Hue := 0;
  Sat := 0;
  Light := 0;
  Result := False;
  if (Ofs < 0) or (Len < 16) or (Ofs + Len > Length(D)) then Exit;
  E := Ofs + Len;
  X.PsdVersion := (D[Ofs] shl 8) or D[Ofs + 1];
  X.Colorize := D[Ofs + 2] <> 0;
  X.ColHue := ((BI16(D, Ofs + 4) mod 360) + 360) mod 360;
  X.ColSat := EnsureRange(BI16(D, Ofs + 6), 0, 100);
  X.ColLight := EnsureRange(BI16(D, Ofs + 8), -100, 100);
  Hue := EnsureRange(BI16(D, Ofs + 10), -180, 180);
  Sat := EnsureRange(BI16(D, Ofs + 12), -100, 100);
  Light := EnsureRange(BI16(D, Ofs + 14), -100, 100);
  Q := Ofs + 16;
  for I := 0 to HsRangeCount - 1 do
  begin
    if Q + 14 > E then Break;
    R.A := ((BI16(D, Q) mod 360) + 360) mod 360;
    R.B := ((BI16(D, Q + 2) mod 360) + 360) mod 360;
    R.C := ((BI16(D, Q + 4) mod 360) + 360) mod 360;
    R.D := ((BI16(D, Q + 6) mod 360) + 360) mod 360;
    R.Hue := EnsureRange(BI16(D, Q + 8), -180, 180);
    R.Sat := EnsureRange(BI16(D, Q + 10), -100, 100);
    R.Light := EnsureRange(BI16(D, Q + 12), -100, 100);
    X.Ranges[I] := R;
    Inc(Q, 14);
  end;
  if Q < E then X.PsdTail := Copy(D, Q, E - Q);
  Result := True;
end;

procedure W16(var B: TBytes; var N: Integer; V: Integer);
begin
  B[N] := (V shr 8) and $FF;
  B[N + 1] := V and $FF;
  Inc(N, 2);
end;

function HsPsdWrite(Hue, Sat, Light: Integer; const X: THueSatExtra): TBytes;
var
  N, I, CH: Integer;
begin
  Result := nil;
  SetLength(Result, 16 + HsRangeCount * 14 + Length(X.PsdTail));
  N := 0;
  W16(Result, N, X.PsdVersion);
  Result[2] := Ord(X.Colorize);
  Result[3] := 0;
  N := 4;
  CH := ((X.ColHue mod 360) + 360) mod 360;
  if CH > 180 then CH := CH - 360;
  W16(Result, N, CH);
  W16(Result, N, X.ColSat);
  W16(Result, N, X.ColLight);
  W16(Result, N, Hue);
  W16(Result, N, Sat);
  W16(Result, N, Light);
  for I := 0 to HsRangeCount - 1 do
  begin
    W16(Result, N, X.Ranges[I].A);
    W16(Result, N, X.Ranges[I].B);
    W16(Result, N, X.Ranges[I].C);
    W16(Result, N, X.Ranges[I].D);
    W16(Result, N, X.Ranges[I].Hue);
    W16(Result, N, X.Ranges[I].Sat);
    W16(Result, N, X.Ranges[I].Light);
  end;
  for I := 0 to High(X.PsdTail) do Result[N + I] := X.PsdTail[I];
end;

function HsPsdKey(const X: THueSatExtra): string;
begin
  if X.PsdVersion < 2 then Result := 'hue ' else Result := 'hue2';
end;

(* ---------------------------------------------------------------------- *)
(* .fxp                                                                    *)
(* ---------------------------------------------------------------------- *)

const
  HsBytesVersion = 1;

procedure L16(var B: TBytes; var N: Integer; V: Integer);
begin
  if N + 2 > Length(B) then SetLength(B, (N + 2) * 2);
  B[N] := V and $FF;
  B[N + 1] := (V shr 8) and $FF;
  Inc(N, 2);
end;

function HueSatExtraToBytes(const X: THueSatExtra): TBytes;
var
  N, I: Integer;
begin
  Result := nil;
  SetLength(Result, 64);
  N := 0;
  L16(Result, N, HsBytesVersion);
  L16(Result, N, Ord(X.Colorize));
  L16(Result, N, X.ColHue);
  L16(Result, N, X.ColSat);
  L16(Result, N, X.ColLight);
  for I := 0 to HsRangeCount - 1 do
  begin
    L16(Result, N, X.Ranges[I].A);
    L16(Result, N, X.Ranges[I].B);
    L16(Result, N, X.Ranges[I].C);
    L16(Result, N, X.Ranges[I].D);
    L16(Result, N, X.Ranges[I].Hue);
    L16(Result, N, X.Ranges[I].Sat);
    L16(Result, N, X.Ranges[I].Light);
  end;
  L16(Result, N, X.PsdVersion);
  L16(Result, N, Length(X.PsdTail));
  if N + Length(X.PsdTail) > Length(Result) then SetLength(Result, N + Length(X.PsdTail));
  for I := 0 to High(X.PsdTail) do Result[N + I] := X.PsdTail[I];
  Inc(N, Length(X.PsdTail));
  SetLength(Result, N);
end;

function RL16(const B: TBytes; var P: Integer; E: Integer): Integer;
begin
  if P + 2 > E then
  begin
    Result := 0;
    P := E + 1;
    Exit;
  end;
  Result := B[P] or (B[P + 1] shl 8);
  if Result >= $8000 then Result := Result - $10000;
  Inc(P, 2);
end;

function RDeg(const B: TBytes; var P: Integer; E: Integer): Integer;
begin
  Result := ((RL16(B, P, E) mod 360) + 360) mod 360;
end;

function HueSatExtraFromBytes(const B: TBytes; Ofs, Len: Integer; out X: THueSatExtra): Boolean;
var
  P, E, I, T: Integer;
begin
  X := HueSatExtraDefaults;
  Result := False;
  if (Ofs < 0) or (Len < 2) or (Ofs + Len > Length(B)) then Exit;
  P := Ofs;
  E := Ofs + Len;
  if RL16(B, P, E) <> HsBytesVersion then Exit;
  X.Colorize := RL16(B, P, E) <> 0;
  X.ColHue := RDeg(B, P, E);
  X.ColSat := EnsureRange(RL16(B, P, E), 0, 100);
  X.ColLight := EnsureRange(RL16(B, P, E), -100, 100);
  for I := 0 to HsRangeCount - 1 do
  begin
    X.Ranges[I].A := RDeg(B, P, E);
    X.Ranges[I].B := RDeg(B, P, E);
    X.Ranges[I].C := RDeg(B, P, E);
    X.Ranges[I].D := RDeg(B, P, E);
    X.Ranges[I].Hue := EnsureRange(RL16(B, P, E), -180, 180);
    X.Ranges[I].Sat := EnsureRange(RL16(B, P, E), -100, 100);
    X.Ranges[I].Light := EnsureRange(RL16(B, P, E), -100, 100);
  end;
  X.PsdVersion := RL16(B, P, E) and $FFFF;
  T := RL16(B, P, E) and $FFFF;
  if (P > E) or (T > E - P) then
  begin
    X := HueSatExtraDefaults;
    Exit;
  end;
  X.PsdTail := Copy(B, P, T);
  Result := True;
end;

end.
