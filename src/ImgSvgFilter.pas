unit ImgSvgFilter;

(*
  FMXPaint - pixel operations for SVG filter effects (pure Pascal).

  Images are TFxImage: W x H pixels of premultiplied RGBA in Single
  (0..1), tagged with the colour space they hold (sRGB or linearRGB).
  Every primitive writes a new image of the same size whose pixels outside
  the primitive subregion R are transparent black. The SVG side
  (ImgSvg.pas) parses the filter elements, works out the regions in
  device pixels and chains the results.

  Implemented from the SVG 1.1 / Filter Effects 1 specifications:
  feGaussianBlur (three box blurs from 2.0 on, a Gaussian kernel below;
  edgeMode), feOffset, feFlood, feBlend (all CSS blend modes), feComposite
  (all operators, arithmetic included), feMerge, feColorMatrix,
  feComponentTransfer, feMorphology, feTile, feTurbulence (the spec's
  reference noise), feDisplacementMap, feConvolveMatrix and the lighting
  filters (distant, point and spot lights).

  Compiles with Free Pascal ({$MODE DELPHI}) and Delphi 11+.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}

interface

uses
  SysUtils, Math, ImgSvgRaster;

type
  TFxPlane = array of Single;
  TFxDoubles = TDoubleArray;

  TFxRect = record
    X0, Y0, X1, Y1: Integer;    (* X1 / Y1 exclusive *)
  end;

  TFxImage = class
  public
    W, H: Integer;
    Px: TFxPlane;               (* 4 per pixel: R G B A, premultiplied *)
    Linear: Boolean;
    constructor Create(AW, AH: Integer);
    function Clone: TFxImage;
    procedure ClipTo(const R: TFxRect);
  end;

  TFxEdge = (feNone, feDuplicate, feWrap);

  TFxBlendMode = (fbNormal, fbMultiply, fbScreen, fbDarken, fbLighten, fbOverlay, fbColorDodge,
    fbColorBurn, fbHardLight, fbSoftLight, fbDifference, fbExclusion, fbHue, fbSaturation,
    fbColor, fbLuminosity);

  TFxCompositeOp = (fcOver, fcIn, fcOut, fcAtop, fcXor, fcLighter, fcArithmetic);

  TFxTransferKind = (ftIdentity, ftTable, ftDiscrete, ftLinear, ftGamma);
  TFxTransfer = record
    Kind: TFxTransferKind;
    Table: TFxDoubles;
    Slope, Intercept, Amplitude, Exponent, Offset: Double;
  end;
  TFxTransfers = array[0..3] of TFxTransfer;

  TFxMatrix = array[0..19] of Double;

  TFxLightKind = (flNone, flDistant, flPoint, flSpot);
  TFxLight = record
    Kind: TFxLightKind;
    Azimuth, Elevation: Double;          (* degrees, distant *)
    X, Y, Z: Double;                     (* device pixels, point / spot *)
    PX, PY, PZ: Double;                  (* pointsAt, spot *)
    SpecExp: Double;                     (* spot specularExponent *)
    Cone: Double;                        (* limitingConeAngle in degrees, <= 0 none *)
    R, G, B: Double;                     (* light colour in the working space *)
  end;

  (* device pixel (buffer coordinates + offset) -> filter user space *)
  TFxMap = record
    A, B, C, D, E, F: Double;
  end;

function FxRect(X0, Y0, X1, Y1: Integer): TFxRect;
function FxIntersect(const A, B: TFxRect): TFxRect;
function FxUnion(const A, B: TFxRect): TFxRect;
function FxEmpty(const R: TFxRect): Boolean;

procedure FxConvertSpace(Img: TFxImage; ToLinear: Boolean);
(* rounds to 8-bit steps, premultiplied (the precision of the references) *)
procedure FxQuantize(Img: TFxImage);
function SrgbToLinear(C: Double): Double;
function LinearToSrgb(C: Double): Double;

function FxSourceAlpha(Src: TFxImage): TFxImage;
function FxGaussianBlur(Src: TFxImage; SX, SY: Double; Edge: TFxEdge; const R: TFxRect): TFxImage;
function FxOffset(Src: TFxImage; DX, DY: Double; const R: TFxRect): TFxImage;
function FxFlood(W, H: Integer; CR, CG, CB, CA: Double; const R: TFxRect): TFxImage;
function FxBlend(Top, Bottom: TFxImage; Mode: TFxBlendMode; const R: TFxRect): TFxImage;
function FxComposite(A, B: TFxImage; Op: TFxCompositeOp; K1, K2, K3, K4: Double; const R: TFxRect): TFxImage;
(* src-over of Layer onto Dst, in place *)
procedure FxOver(Dst, Layer: TFxImage);
function FxColorMatrix(Src: TFxImage; const M: TFxMatrix; const R: TFxRect): TFxImage;
function FxComponentTransfer(Src: TFxImage; const F: TFxTransfers; const R: TFxRect): TFxImage;
function FxMorphology(Src: TFxImage; Dilate: Boolean; RX, RY: Integer; const R: TFxRect): TFxImage;
function FxTile(Src: TFxImage; const SrcR, R: TFxRect): TFxImage;
(* Map converts buffer pixel corners to user space; Tile* is the stitching tile in user space *)
function FxTurbulence(W, H: Integer; const Map: TFxMap; BFX, BFY: Double; Octaves: Integer;
  Seed: Double; Fractal, Stitch: Boolean; TileX, TileY, TileW, TileH: Double; const R: TFxRect): TFxImage;
function FxDisplacement(Src, Map: TFxImage; ScaleX, ScaleY: Double; XCh, YCh: Integer; const R: TFxRect): TFxImage;
function FxConvolve(Src: TFxImage; OX, OY: Integer; const Kernel: TFxDoubles; Divisor, Bias: Double;
  TX, TY: Integer; Edge: TFxEdge; PreserveAlpha: Boolean; const R: TFxRect): TFxImage;
(* OffX / OffY: device position of buffer pixel 0,0 (for point and spot lights) *)
function FxLighting(Src: TFxImage; Specular: Boolean; const L: TFxLight; SurfaceScale, Constant,
  Exponent: Double; OffX, OffY: Integer; const R: TFxRect): TFxImage;

implementation

function FxRect(X0, Y0, X1, Y1: Integer): TFxRect;
begin
  Result.X0 := X0; Result.Y0 := Y0; Result.X1 := X1; Result.Y1 := Y1;
end;

function FxIntersect(const A, B: TFxRect): TFxRect;
begin
  Result.X0 := Max(A.X0, B.X0);
  Result.Y0 := Max(A.Y0, B.Y0);
  Result.X1 := Min(A.X1, B.X1);
  Result.Y1 := Min(A.Y1, B.Y1);
  if Result.X1 < Result.X0 then Result.X1 := Result.X0;
  if Result.Y1 < Result.Y0 then Result.Y1 := Result.Y0;
end;

function FxUnion(const A, B: TFxRect): TFxRect;
begin
  if FxEmpty(A) then begin Result := B; Exit; end;
  if FxEmpty(B) then begin Result := A; Exit; end;
  Result.X0 := Min(A.X0, B.X0);
  Result.Y0 := Min(A.Y0, B.Y0);
  Result.X1 := Max(A.X1, B.X1);
  Result.Y1 := Max(A.Y1, B.Y1);
end;

function FxEmpty(const R: TFxRect): Boolean;
begin
  Result := (R.X1 <= R.X0) or (R.Y1 <= R.Y0);
end;

{ TFxImage }

constructor TFxImage.Create(AW, AH: Integer);
begin
  inherited Create;
  W := Max(0, AW);
  H := Max(0, AH);
  SetLength(Px, W * H * 4);
  if Length(Px) > 0 then FillChar(Px[0], Length(Px) * SizeOf(Single), 0);
end;

function TFxImage.Clone: TFxImage;
begin
  Result := TFxImage.Create(W, H);
  if Length(Px) > 0 then Move(Px[0], Result.Px[0], Length(Px) * SizeOf(Single));
  Result.Linear := Linear;
end;

procedure TFxImage.ClipTo(const R: TFxRect);
var
  X, Y, I: Integer;
begin
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      if (X < R.X0) or (X >= R.X1) or (Y < R.Y0) or (Y >= R.Y1) then
      begin
        I := (Y * W + X) * 4;
        Px[I] := 0; Px[I + 1] := 0; Px[I + 2] := 0; Px[I + 3] := 0;
      end;
end;

function NewLike(Src: TFxImage): TFxImage;
begin
  Result := TFxImage.Create(Src.W, Src.H);
  Result.Linear := Src.Linear;
end;

function ClampR(const R: TFxRect; W, H: Integer): TFxRect;
begin
  Result := FxIntersect(R, FxRect(0, 0, W, H));
end;

function Clamp01(V: Double): Double; inline;
begin
  if V < 0 then Result := 0 else if V > 1 then Result := 1 else Result := V;
end;

(* ---------------------------------------------------------------- colour spaces *)

function SrgbToLinear(C: Double): Double;
begin
  if C <= 0.04045 then Result := C / 12.92
  else Result := Power((C + 0.055) / 1.055, 2.4);
end;

function LinearToSrgb(C: Double): Double;
begin
  if C <= 0.0031308 then Result := C * 12.92
  else Result := 1.055 * Power(C, 1 / 2.4) - 0.055;
end;

var
  LutToLin, LutToSrgb: array[0..4096] of Single;
  LutsReady: Boolean = False;

procedure InitLuts;
var
  I: Integer;
begin
  for I := 0 to 4096 do
  begin
    LutToLin[I] := SrgbToLinear(I / 4096);
    LutToSrgb[I] := LinearToSrgb(I / 4096);
  end;
  LutsReady := True;
end;

function LutGet(const Lut: array of Single; V: Single): Single;
var
  F: Single;
  I: Integer;
begin
  if V <= 0 then begin Result := 0; Exit; end;
  if V >= 1 then begin Result := 1; Exit; end;
  F := V * 4096;
  I := Trunc(F);
  F := F - I;
  Result := Lut[I] + (Lut[I + 1] - Lut[I]) * F;
end;

procedure FxConvertSpace(Img: TFxImage; ToLinear: Boolean);
var
  I, N: Integer;
  A: Single;
begin
  if Img.Linear = ToLinear then Exit;
  if not LutsReady then InitLuts;
  N := Img.W * Img.H;
  for I := 0 to N - 1 do
  begin
    A := Img.Px[I * 4 + 3];
    if A <= 0 then Continue;
    if ToLinear then
    begin
      Img.Px[I * 4] := LutGet(LutToLin, Img.Px[I * 4] / A) * A;
      Img.Px[I * 4 + 1] := LutGet(LutToLin, Img.Px[I * 4 + 1] / A) * A;
      Img.Px[I * 4 + 2] := LutGet(LutToLin, Img.Px[I * 4 + 2] / A) * A;
    end
    else
    begin
      Img.Px[I * 4] := LutGet(LutToSrgb, Img.Px[I * 4] / A) * A;
      Img.Px[I * 4 + 1] := LutGet(LutToSrgb, Img.Px[I * 4 + 1] / A) * A;
      Img.Px[I * 4 + 2] := LutGet(LutToSrgb, Img.Px[I * 4 + 2] / A) * A;
    end;
  end;
  Img.Linear := ToLinear;
end;

procedure FxQuantize(Img: TFxImage);
var
  I, A: Integer;
begin
  for I := 0 to Img.W * Img.H - 1 do
  begin
    A := Round(Clamp01(Img.Px[I * 4 + 3]) * 255);
    Img.Px[I * 4 + 3] := A / 255;
    Img.Px[I * 4] := Min(A, Round(Clamp01(Img.Px[I * 4]) * 255)) / 255;
    Img.Px[I * 4 + 1] := Min(A, Round(Clamp01(Img.Px[I * 4 + 1]) * 255)) / 255;
    Img.Px[I * 4 + 2] := Min(A, Round(Clamp01(Img.Px[I * 4 + 2]) * 255)) / 255;
  end;
end;

function FxSourceAlpha(Src: TFxImage): TFxImage;
var
  I: Integer;
begin
  Result := NewLike(Src);
  for I := 0 to Src.W * Src.H - 1 do
    Result.Px[I * 4 + 3] := Src.Px[I * 4 + 3];
end;

(* ---------------------------------------------------------------- blur *)

(* one 1-D box blur of size D over a line of N values with stride S.
   Out[x] = sum(In[x - T .. x - T + D - 1]) / D *)
procedure BoxLine(const Src: TFxPlane; var Dst: TFxPlane; Base, Stride, N, D, T: Integer; Edge: TFxEdge);
var
  X, K, J, C: Integer;
  Sum: array[0..3] of Double;
  function At(I, Ch: Integer): Single;
  begin
    if (I < 0) or (I >= N) then
    begin
      case Edge of
        feDuplicate: if I < 0 then I := 0 else I := N - 1;
        feWrap:
          begin
            I := I mod N;
            if I < 0 then Inc(I, N);
          end;
      else
        begin
          At := 0;
          Exit;
        end;
      end;
    end;
    At := Src[Base + I * Stride + Ch];
  end;
begin
  for C := 0 to 3 do Sum[C] := 0;
  for K := -T to -T + D - 1 do
    for C := 0 to 3 do Sum[C] := Sum[C] + At(K, C);
  for X := 0 to N - 1 do
  begin
    J := Base + X * Stride;
    for C := 0 to 3 do Dst[J + C] := Sum[C] / D;
    for C := 0 to 3 do
      Sum[C] := Sum[C] + At(X - T + D, C) - At(X - T, C);
  end;
end;

procedure GaussLine(const Src: TFxPlane; var Dst: TFxPlane; Base, Stride, N: Integer;
  const Kern: TFxDoubles; Rad: Integer; Edge: TFxEdge);
var
  X, K, I, C, J: Integer;
  S: array[0..3] of Double;
begin
  for X := 0 to N - 1 do
  begin
    for C := 0 to 3 do S[C] := 0;
    for K := -Rad to Rad do
    begin
      I := X + K;
      if (I < 0) or (I >= N) then
        case Edge of
          feDuplicate: if I < 0 then I := 0 else I := N - 1;
          feWrap:
            begin
              I := I mod N;
              if I < 0 then Inc(I, N);
            end;
        else
          Continue;
        end;
      J := Base + I * Stride;
      for C := 0 to 3 do S[C] := S[C] + Src[J + C] * Kern[K + Rad];
    end;
    J := Base + X * Stride;
    for C := 0 to 3 do Dst[J + C] := S[C];
  end;
end;

(* blurs the rectangle R of Img along one axis *)
procedure BlurAxis(Img: TFxImage; Std: Double; Vertical: Boolean; Edge: TFxEdge; const R: TFxRect);
var
  D, Line, NLines, N, Base, Stride, Rad, K: Integer;
  Tmp, Tmp2: TFxPlane;
  Kern: TFxDoubles;
  Sum: Double;
begin
  if Std <= 0 then Exit;
  if Vertical then
  begin
    N := R.Y1 - R.Y0;
    NLines := R.X1 - R.X0;
    Stride := Img.W * 4;
  end
  else
  begin
    N := R.X1 - R.X0;
    NLines := R.Y1 - R.Y0;
    Stride := 4;
  end;
  if (N <= 0) or (NLines <= 0) then Exit;
  SetLength(Tmp, Length(Img.Px));
  SetLength(Tmp2, Length(Img.Px));
  if Std >= 2.0 then
  begin
    D := Floor(Std * 3 * Sqrt(2 * Pi) / 4 + 0.5);
    if D < 1 then D := 1;
    for Line := 0 to NLines - 1 do
    begin
      if Vertical then Base := (R.Y0 * Img.W + R.X0 + Line) * 4
      else Base := ((R.Y0 + Line) * Img.W + R.X0) * 4;
      if Odd(D) then
      begin
        BoxLine(Img.Px, Tmp, Base, Stride, N, D, D div 2, Edge);
        BoxLine(Tmp, Tmp2, Base, Stride, N, D, D div 2, Edge);
        BoxLine(Tmp2, Img.Px, Base, Stride, N, D, D div 2, Edge);
      end
      else
      begin
        BoxLine(Img.Px, Tmp, Base, Stride, N, D, D div 2, Edge);
        BoxLine(Tmp, Tmp2, Base, Stride, N, D, D div 2 - 1, Edge);
        BoxLine(Tmp2, Img.Px, Base, Stride, N, D + 1, D div 2, Edge);
      end;
    end;
  end
  else
  begin
    Rad := Ceil(Std * 3);
    if Rad < 1 then Rad := 1;
    SetLength(Kern, 2 * Rad + 1);
    Sum := 0;
    for K := -Rad to Rad do
    begin
      Kern[K + Rad] := Exp(-K * K / (2 * Std * Std));
      Sum := Sum + Kern[K + Rad];
    end;
    for K := 0 to 2 * Rad do Kern[K] := Kern[K] / Sum;
    for Line := 0 to NLines - 1 do
    begin
      if Vertical then Base := (R.Y0 * Img.W + R.X0 + Line) * 4
      else Base := ((R.Y0 + Line) * Img.W + R.X0) * 4;
      GaussLine(Img.Px, Tmp, Base, Stride, N, Kern, Rad, Edge);
    end;
    for Line := 0 to NLines - 1 do
    begin
      if Vertical then Base := (R.Y0 * Img.W + R.X0 + Line) * 4
      else Base := ((R.Y0 + Line) * Img.W + R.X0) * 4;
      for K := 0 to N - 1 do
      begin
        Img.Px[Base + K * Stride] := Tmp[Base + K * Stride];
        Img.Px[Base + K * Stride + 1] := Tmp[Base + K * Stride + 1];
        Img.Px[Base + K * Stride + 2] := Tmp[Base + K * Stride + 2];
        Img.Px[Base + K * Stride + 3] := Tmp[Base + K * Stride + 3];
      end;
    end;
  end;
end;

function FxGaussianBlur(Src: TFxImage; SX, SY: Double; Edge: TFxEdge; const R: TFxRect): TFxImage;
var
  RR: TFxRect;
begin
  RR := ClampR(R, Src.W, Src.H);
  Result := Src.Clone;
  Result.ClipTo(RR);
  if (SX < 0) or (SY < 0) then
  begin
    Result.ClipTo(FxRect(0, 0, 0, 0));
    Exit;
  end;
  BlurAxis(Result, SX, False, Edge, RR);
  BlurAxis(Result, SY, True, Edge, RR);
end;

(* ---------------------------------------------------------------- offset / flood *)

function FxOffset(Src: TFxImage; DX, DY: Double; const R: TFxRect): TFxImage;
var
  X, Y, C, IX, IY: Integer;
  FX, FY, PXf, PYf: Double;
  RR: TFxRect;
  function Get(PX, PY, Ch: Integer): Double;
  begin
    if (PX < 0) or (PY < 0) or (PX >= Src.W) or (PY >= Src.H) then Get := 0
    else Get := Src.Px[(PY * Src.W + PX) * 4 + Ch];
  end;
begin
  Result := NewLike(Src);
  RR := ClampR(R, Src.W, Src.H);
  for Y := RR.Y0 to RR.Y1 - 1 do
    for X := RR.X0 to RR.X1 - 1 do
    begin
      PXf := X - DX;
      PYf := Y - DY;
      IX := Floor(PXf + 1E-6);
      IY := Floor(PYf + 1E-6);
      FX := PXf - IX;
      FY := PYf - IY;
      if FX < 1E-6 then FX := 0;
      if FY < 1E-6 then FY := 0;
      for C := 0 to 3 do
        Result.Px[(Y * Src.W + X) * 4 + C] :=
          Get(IX, IY, C) * (1 - FX) * (1 - FY) + Get(IX + 1, IY, C) * FX * (1 - FY) +
          Get(IX, IY + 1, C) * (1 - FX) * FY + Get(IX + 1, IY + 1, C) * FX * FY;
    end;
end;

function FxFlood(W, H: Integer; CR, CG, CB, CA: Double; const R: TFxRect): TFxImage;
var
  X, Y, I: Integer;
  RR: TFxRect;
begin
  Result := TFxImage.Create(W, H);
  RR := ClampR(R, W, H);
  for Y := RR.Y0 to RR.Y1 - 1 do
    for X := RR.X0 to RR.X1 - 1 do
    begin
      I := (Y * W + X) * 4;
      Result.Px[I] := CR * CA;
      Result.Px[I + 1] := CG * CA;
      Result.Px[I + 2] := CB * CA;
      Result.Px[I + 3] := CA;
    end;
end;

(* ---------------------------------------------------------------- blend / composite *)

function Lum(R, G, B: Double): Double; inline;
begin
  Result := 0.3 * R + 0.59 * G + 0.11 * B;
end;

procedure ClipColor(var R, G, B: Double);
var
  L, N, X: Double;
begin
  L := Lum(R, G, B);
  N := Min(R, Min(G, B));
  X := Max(R, Max(G, B));
  if N < 0 then
  begin
    R := L + (R - L) * L / (L - N);
    G := L + (G - L) * L / (L - N);
    B := L + (B - L) * L / (L - N);
  end;
  if X > 1 then
  begin
    R := L + (R - L) * (1 - L) / (X - L);
    G := L + (G - L) * (1 - L) / (X - L);
    B := L + (B - L) * (1 - L) / (X - L);
  end;
end;

procedure SetLum(var R, G, B: Double; L: Double);
var
  D: Double;
begin
  D := L - Lum(R, G, B);
  R := R + D; G := G + D; B := B + D;
  ClipColor(R, G, B);
end;

function Sat(R, G, B: Double): Double; inline;
begin
  Result := Max(R, Max(G, B)) - Min(R, Min(G, B));
end;

procedure SetSat(var R, G, B: Double; S: Double);
var
  C: array[0..2] of Double;
  IMax, IMin, IMid, K: Integer;
begin
  C[0] := R; C[1] := G; C[2] := B;
  IMax := 0; IMin := 0;
  for K := 1 to 2 do
  begin
    if C[K] > C[IMax] then IMax := K;
    if C[K] < C[IMin] then IMin := K;
  end;
  if IMax = IMin then
  begin
    R := 0; G := 0; B := 0;
    Exit;
  end;
  IMid := 3 - IMax - IMin;
  C[IMid] := (C[IMid] - C[IMin]) * S / (C[IMax] - C[IMin]);
  C[IMax] := S;
  C[IMin] := 0;
  R := C[0]; G := C[1]; B := C[2];
end;

function BlendSep(Mode: TFxBlendMode; Cb, Cs: Double): Double;
var
  D: Double;
begin
  case Mode of
    fbMultiply: Result := Cb * Cs;
    fbScreen: Result := Cb + Cs - Cb * Cs;
    fbDarken: Result := Min(Cb, Cs);
    fbLighten: Result := Max(Cb, Cs);
    fbOverlay: Result := BlendSep(fbHardLight, Cs, Cb);
    fbColorDodge:
      if Cb = 0 then Result := 0
      else if Cs >= 1 then Result := 1
      else Result := Min(1, Cb / (1 - Cs));
    fbColorBurn:
      if Cb >= 1 then Result := 1
      else if Cs <= 0 then Result := 0
      else Result := 1 - Min(1, (1 - Cb) / Cs);
    fbHardLight:
      if Cs <= 0.5 then Result := Cb * 2 * Cs
      else Result := BlendSep(fbScreen, Cb, 2 * Cs - 1);
    fbSoftLight:
      begin
        if Cb <= 0.25 then D := ((16 * Cb - 12) * Cb + 4) * Cb
        else D := Sqrt(Cb);
        if Cs <= 0.5 then Result := Cb - (1 - 2 * Cs) * Cb * (1 - Cb)
        else Result := Cb + (2 * Cs - 1) * (D - Cb);
      end;
    fbDifference: Result := Abs(Cb - Cs);
    fbExclusion: Result := Cb + Cs - 2 * Cb * Cs;
  else
    Result := Cs;
  end;
end;

function FxBlend(Top, Bottom: TFxImage; Mode: TFxBlendMode; const R: TFxRect): TFxImage;
var
  X, Y, I, C: Integer;
  RR: TFxRect;
  AS_, AB, Cs: array[0..2] of Double;
  Cb: array[0..2] of Double;
  Bl: array[0..2] of Double;
  Sa, Ba: Double;
begin
  Result := NewLike(Bottom);
  RR := ClampR(R, Bottom.W, Bottom.H);
  for Y := RR.Y0 to RR.Y1 - 1 do
    for X := RR.X0 to RR.X1 - 1 do
    begin
      I := (Y * Bottom.W + X) * 4;
      Sa := Top.Px[I + 3];
      Ba := Bottom.Px[I + 3];
      for C := 0 to 2 do
      begin
        AS_[C] := Top.Px[I + C];
        AB[C] := Bottom.Px[I + C];
        if Sa > 0 then Cs[C] := Clamp01(AS_[C] / Sa) else Cs[C] := 0;
        if Ba > 0 then Cb[C] := Clamp01(AB[C] / Ba) else Cb[C] := 0;
      end;
      if Mode in [fbHue, fbSaturation, fbColor, fbLuminosity] then
      begin
        case Mode of
          fbHue:
            begin
              Bl[0] := Cs[0]; Bl[1] := Cs[1]; Bl[2] := Cs[2];
              SetSat(Bl[0], Bl[1], Bl[2], Sat(Cb[0], Cb[1], Cb[2]));
              SetLum(Bl[0], Bl[1], Bl[2], Lum(Cb[0], Cb[1], Cb[2]));
            end;
          fbSaturation:
            begin
              Bl[0] := Cb[0]; Bl[1] := Cb[1]; Bl[2] := Cb[2];
              SetSat(Bl[0], Bl[1], Bl[2], Sat(Cs[0], Cs[1], Cs[2]));
              SetLum(Bl[0], Bl[1], Bl[2], Lum(Cb[0], Cb[1], Cb[2]));
            end;
          fbColor:
            begin
              Bl[0] := Cs[0]; Bl[1] := Cs[1]; Bl[2] := Cs[2];
              SetLum(Bl[0], Bl[1], Bl[2], Lum(Cb[0], Cb[1], Cb[2]));
            end;
        else
          begin
            Bl[0] := Cb[0]; Bl[1] := Cb[1]; Bl[2] := Cb[2];
            SetLum(Bl[0], Bl[1], Bl[2], Lum(Cs[0], Cs[1], Cs[2]));
          end;
        end;
      end
      else
        for C := 0 to 2 do Bl[C] := BlendSep(Mode, Cb[C], Cs[C]);
      for C := 0 to 2 do
        Result.Px[I + C] := (1 - Ba) * AS_[C] + (1 - Sa) * AB[C] + Sa * Ba * Bl[C];
      Result.Px[I + 3] := Sa + Ba - Sa * Ba;
    end;
end;

function FxComposite(A, B: TFxImage; Op: TFxCompositeOp; K1, K2, K3, K4: Double; const R: TFxRect): TFxImage;
var
  X, Y, I, C: Integer;
  RR: TFxRect;
  Aa, Ba, FA, FB, V: Double;
begin
  Result := NewLike(B);
  RR := ClampR(R, B.W, B.H);
  for Y := RR.Y0 to RR.Y1 - 1 do
    for X := RR.X0 to RR.X1 - 1 do
    begin
      I := (Y * B.W + X) * 4;
      Aa := A.Px[I + 3];
      Ba := B.Px[I + 3];
      if Op = fcArithmetic then
      begin
        for C := 0 to 3 do
        begin
          V := K1 * A.Px[I + C] * B.Px[I + C] + K2 * A.Px[I + C] + K3 * B.Px[I + C] + K4;
          Result.Px[I + C] := Clamp01(V);
        end;
        for C := 0 to 2 do
          if Result.Px[I + C] > Result.Px[I + 3] then Result.Px[I + C] := Result.Px[I + 3];
        Continue;
      end;
      case Op of
        fcIn: begin FA := Ba; FB := 0; end;
        fcOut: begin FA := 1 - Ba; FB := 0; end;
        fcAtop: begin FA := Ba; FB := 1 - Aa; end;
        fcXor: begin FA := 1 - Ba; FB := 1 - Aa; end;
        fcLighter: begin FA := 1; FB := 1; end;
      else
        begin FA := 1; FB := 1 - Aa; end;
      end;
      for C := 0 to 3 do
        Result.Px[I + C] := Min(1.0, A.Px[I + C] * FA + B.Px[I + C] * FB);
    end;
end;

procedure FxOver(Dst, Layer: TFxImage);
var
  I, C: Integer;
  A: Single;
begin
  for I := 0 to Dst.W * Dst.H - 1 do
  begin
    A := Layer.Px[I * 4 + 3];
    if A <= 0 then Continue;
    for C := 0 to 3 do
      Dst.Px[I * 4 + C] := Layer.Px[I * 4 + C] + Dst.Px[I * 4 + C] * (1 - A);
  end;
end;

(* ---------------------------------------------------------------- colour matrix / transfer *)

function FxColorMatrix(Src: TFxImage; const M: TFxMatrix; const R: TFxRect): TFxImage;
var
  X, Y, I, C: Integer;
  RR: TFxRect;
  V: array[0..3] of Double;
  O: array[0..3] of Double;
  A: Double;
begin
  Result := NewLike(Src);
  RR := ClampR(R, Src.W, Src.H);
  for Y := RR.Y0 to RR.Y1 - 1 do
    for X := RR.X0 to RR.X1 - 1 do
    begin
      I := (Y * Src.W + X) * 4;
      A := Src.Px[I + 3];
      for C := 0 to 2 do
        if A > 0 then V[C] := Src.Px[I + C] / A else V[C] := 0;
      V[3] := A;
      for C := 0 to 3 do
        O[C] := Clamp01(M[C * 5] * V[0] + M[C * 5 + 1] * V[1] + M[C * 5 + 2] * V[2] + M[C * 5 + 3] * V[3] +
          M[C * 5 + 4]);
      for C := 0 to 2 do Result.Px[I + C] := O[C] * O[3];
      Result.Px[I + 3] := O[3];
    end;
end;

function Transfer(const F: TFxTransfer; C: Double): Double;
var
  N, K: Integer;
  T: Double;
begin
  case F.Kind of
    ftTable:
      begin
        N := Length(F.Table) - 1;
        if N < 0 then begin Result := C; Exit; end;
        if N = 0 then begin Result := F.Table[0]; Exit; end;
        K := Floor(C * N);
        if K >= N then begin Result := F.Table[N]; Exit; end;
        if K < 0 then K := 0;
        T := C * N - K;
        Result := F.Table[K] + T * (F.Table[K + 1] - F.Table[K]);
      end;
    ftDiscrete:
      begin
        N := Length(F.Table);
        if N = 0 then begin Result := C; Exit; end;
        K := Floor(C * N);
        if K >= N then K := N - 1;
        if K < 0 then K := 0;
        Result := F.Table[K];
      end;
    ftLinear: Result := F.Slope * C + F.Intercept;
    ftGamma: Result := F.Amplitude * Power(Max(0, C), F.Exponent) + F.Offset;
  else
    Result := C;
  end;
  Result := Clamp01(Result);
end;

function FxComponentTransfer(Src: TFxImage; const F: TFxTransfers; const R: TFxRect): TFxImage;
var
  X, Y, I, C: Integer;
  RR: TFxRect;
  V: array[0..3] of Double;
  A: Double;
begin
  Result := NewLike(Src);
  RR := ClampR(R, Src.W, Src.H);
  for Y := RR.Y0 to RR.Y1 - 1 do
    for X := RR.X0 to RR.X1 - 1 do
    begin
      I := (Y * Src.W + X) * 4;
      A := Src.Px[I + 3];
      for C := 0 to 2 do
        if A > 0 then V[C] := Src.Px[I + C] / A else V[C] := 0;
      V[3] := A;
      for C := 0 to 3 do V[C] := Transfer(F[C], V[C]);
      for C := 0 to 2 do Result.Px[I + C] := V[C] * V[3];
      Result.Px[I + 3] := V[3];
    end;
end;

(* ---------------------------------------------------------------- morphology / tile *)

function FxMorphology(Src: TFxImage; Dilate: Boolean; RX, RY: Integer; const R: TFxRect): TFxImage;
var
  Tmp: TFxImage;
  X, Y, K, C, I: Integer;
  RR: TFxRect;
  V, S: Single;
begin
  RR := ClampR(R, Src.W, Src.H);
  Result := NewLike(Src);
  if (RX < 0) or (RY < 0) then Exit;
  Tmp := NewLike(Src);
  try
    for Y := RR.Y0 to RR.Y1 - 1 do
      for X := RR.X0 to RR.X1 - 1 do
        for C := 0 to 3 do
        begin
          if Dilate then V := 0 else V := 1;
          for K := X - RX to X + RX do
          begin
            if (K < RR.X0) or (K >= RR.X1) then S := 0
            else S := Src.Px[(Y * Src.W + K) * 4 + C];
            if Dilate then begin if S > V then V := S; end
            else if S < V then V := S;
          end;
          Tmp.Px[(Y * Src.W + X) * 4 + C] := V;
        end;
    for Y := RR.Y0 to RR.Y1 - 1 do
      for X := RR.X0 to RR.X1 - 1 do
        for C := 0 to 3 do
        begin
          if Dilate then V := 0 else V := 1;
          for K := Y - RY to Y + RY do
          begin
            if (K < RR.Y0) or (K >= RR.Y1) then S := 0
            else S := Tmp.Px[(K * Src.W + X) * 4 + C];
            if Dilate then begin if S > V then V := S; end
            else if S < V then V := S;
          end;
          I := (Y * Src.W + X) * 4 + C;
          Result.Px[I] := V;
        end;
  finally
    Tmp.Free;
  end;
end;

function FxTile(Src: TFxImage; const SrcR, R: TFxRect): TFxImage;
var
  X, Y, SX, SY, TW, TH, C: Integer;
  RR, SR: TFxRect;
begin
  Result := NewLike(Src);
  SR := ClampR(SrcR, Src.W, Src.H);
  RR := ClampR(R, Src.W, Src.H);
  TW := SrcR.X1 - SrcR.X0;
  TH := SrcR.Y1 - SrcR.Y0;
  if (TW <= 0) or (TH <= 0) then Exit;
  for Y := RR.Y0 to RR.Y1 - 1 do
  begin
    SY := (Y - SrcR.Y0) mod TH;
    if SY < 0 then Inc(SY, TH);
    SY := SY + SrcR.Y0;
    if (SY < SR.Y0) or (SY >= SR.Y1) then Continue;
    for X := RR.X0 to RR.X1 - 1 do
    begin
      SX := (X - SrcR.X0) mod TW;
      if SX < 0 then Inc(SX, TW);
      SX := SX + SrcR.X0;
      if (SX < SR.X0) or (SX >= SR.X1) then Continue;
      for C := 0 to 3 do
        Result.Px[(Y * Src.W + X) * 4 + C] := Src.Px[(SY * Src.W + SX) * 4 + C];
    end;
  end;
end;

(* ---------------------------------------------------------------- turbulence *)
(* the reference implementation of the SVG 1.1 specification, section 15.25 *)

const
  BSize = $100;
  BM = $FF;
  PerlinN = $1000;
  RandM = 2147483647;
  RandA = 16807;
  RandQ = 127773;
  RandR = 2836;

type
  TTurbState = record
    Lattice: array[0..BSize + BSize + 1] of Integer;
    Grad: array[0..3, 0..BSize + BSize + 1, 0..1] of Double;
  end;
  TStitch = record
    Width, Height, WrapX, WrapY: Integer;
  end;

function TurbRandom(Seed: Int64): Int64;
begin
  Result := RandA * (Seed mod RandQ) - RandR * (Seed div RandQ);
  if Result <= 0 then Result := Result + RandM;
end;

procedure TurbInit(var S: TTurbState; Seed: Int64);
var
  I, J, K: Integer;
  L: Double;
begin
  if Seed <= 0 then Seed := -(Seed mod (RandM - 1)) + 1;
  if Seed > RandM - 1 then Seed := RandM - 1;
  for K := 0 to 3 do
    for I := 0 to BSize - 1 do
    begin
      S.Lattice[I] := I;
      for J := 0 to 1 do
      begin
        Seed := TurbRandom(Seed);
        S.Grad[K, I, J] := ((Seed mod (BSize + BSize)) - BSize) / BSize;
      end;
      L := Sqrt(S.Grad[K, I, 0] * S.Grad[K, I, 0] + S.Grad[K, I, 1] * S.Grad[K, I, 1]);
      if L > 0 then
      begin
        S.Grad[K, I, 0] := S.Grad[K, I, 0] / L;
        S.Grad[K, I, 1] := S.Grad[K, I, 1] / L;
      end;
    end;
  I := BSize - 1;
  while I > 0 do
  begin
    K := S.Lattice[I];
    Seed := TurbRandom(Seed);
    J := Seed mod BSize;
    S.Lattice[I] := S.Lattice[J];
    S.Lattice[J] := K;
    Dec(I);
  end;
  for I := 0 to BSize + 1 do
  begin
    S.Lattice[BSize + I] := S.Lattice[I];
    for K := 0 to 3 do
      for J := 0 to 1 do
        S.Grad[K, BSize + I, J] := S.Grad[K, I, J];
  end;
end;

function SCurve(T: Double): Double; inline;
begin
  Result := T * T * (3 - 2 * T);
end;

function Noise2(const S: TTurbState; Ch: Integer; VX, VY: Double; Stitch: Boolean; const St: TStitch): Double;
var
  BX0, BX1, BY0, BY1, B00, B10, B01, B11, I, J: Integer;
  RX0, RX1, RY0, RY1, SX, SY, A, B, T, U, V: Double;
begin
  (* the lattice indices are masked after the stitching test (the 1.1 text
     masks first, which turns stitching off; implementations fix that) *)
  T := VX + PerlinN;
  BX0 := Trunc(T);
  BX1 := BX0 + 1;
  RX0 := T - Trunc(T);
  RX1 := RX0 - 1;
  T := VY + PerlinN;
  BY0 := Trunc(T);
  BY1 := BY0 + 1;
  RY0 := T - Trunc(T);
  RY1 := RY0 - 1;
  if Stitch then
  begin
    if BX0 >= St.WrapX then Dec(BX0, St.Width);
    if BX1 >= St.WrapX then Dec(BX1, St.Width);
    if BY0 >= St.WrapY then Dec(BY0, St.Height);
    if BY1 >= St.WrapY then Dec(BY1, St.Height);
  end;
  BX0 := BX0 and BM; BX1 := BX1 and BM; BY0 := BY0 and BM; BY1 := BY1 and BM;
  I := S.Lattice[BX0];
  J := S.Lattice[BX1];
  B00 := S.Lattice[I + BY0];
  B10 := S.Lattice[J + BY0];
  B01 := S.Lattice[I + BY1];
  B11 := S.Lattice[J + BY1];
  SX := SCurve(RX0);
  SY := SCurve(RY0);
  U := RX0 * S.Grad[Ch, B00, 0] + RY0 * S.Grad[Ch, B00, 1];
  V := RX1 * S.Grad[Ch, B10, 0] + RY0 * S.Grad[Ch, B10, 1];
  A := U + SX * (V - U);
  U := RX0 * S.Grad[Ch, B01, 0] + RY1 * S.Grad[Ch, B01, 1];
  V := RX1 * S.Grad[Ch, B11, 0] + RY1 * S.Grad[Ch, B11, 1];
  B := U + SX * (V - U);
  Result := A + SY * (B - A);
end;

function Turbulence(const S: TTurbState; Ch: Integer; PX, PY, FX, FY: Double; Octaves: Integer;
  Fractal, DoStitch: Boolean; TX, TY, TW, TH: Double): Double;
var
  St: TStitch;
  Lo, Hi, VX, VY, Ratio, N: Double;
  O: Integer;
begin
  FillChar(St, SizeOf(St), 0);
  if DoStitch then
  begin
    if FX <> 0 then
    begin
      Lo := Floor(TW * FX) / TW;
      Hi := Ceil(TW * FX) / TW;
      if (Lo > 0) and (FX / Lo < Hi / FX) then FX := Lo else FX := Hi;
    end;
    if FY <> 0 then
    begin
      Lo := Floor(TH * FY) / TH;
      Hi := Ceil(TH * FY) / TH;
      if (Lo > 0) and (FY / Lo < Hi / FY) then FY := Lo else FY := Hi;
    end;
    St.Width := Trunc(TW * FX + 0.5);
    St.WrapX := Trunc(TX * FX + PerlinN + St.Width);
    St.Height := Trunc(TH * FY + 0.5);
    St.WrapY := Trunc(TY * FY + PerlinN + St.Height);
  end;
  Result := 0;
  VX := PX * FX;
  VY := PY * FY;
  Ratio := 1;
  for O := 0 to Octaves - 1 do
  begin
    N := Noise2(S, Ch, VX, VY, DoStitch, St);
    if Fractal then Result := Result + N / Ratio
    else Result := Result + Abs(N) / Ratio;
    VX := VX * 2;
    VY := VY * 2;
    Ratio := Ratio * 2;
    if DoStitch then
    begin
      St.Width := St.Width * 2;
      St.WrapX := 2 * St.WrapX - PerlinN;
      St.Height := St.Height * 2;
      St.WrapY := 2 * St.WrapY - PerlinN;
    end;
  end;
end;

function FxTurbulence(W, H: Integer; const Map: TFxMap; BFX, BFY: Double; Octaves: Integer;
  Seed: Double; Fractal, Stitch: Boolean; TileX, TileY, TileW, TileH: Double; const R: TFxRect): TFxImage;
var
  S: TTurbState;
  X, Y, C, I: Integer;
  UX, UY, V: Double;
  O: array[0..3] of Double;
  RR: TFxRect;
begin
  Result := TFxImage.Create(W, H);
  RR := ClampR(R, W, H);
  if (BFX < 0) or (BFY < 0) then Exit;
  TurbInit(S, Trunc(Seed));   (* Filter Effects: truncated towards zero *)
  if (TileW <= 0) or (TileH <= 0) then Stitch := False;
  for Y := RR.Y0 to RR.Y1 - 1 do
    for X := RR.X0 to RR.X1 - 1 do
    begin
      UX := Map.A * X + Map.C * Y + Map.E;
      UY := Map.B * X + Map.D * Y + Map.F;
      for C := 0 to 3 do
      begin
        V := Turbulence(S, C, UX, UY, BFX, BFY, Octaves, Fractal, Stitch, TileX, TileY, TileW, TileH);
        if Fractal then V := (V + 1) / 2;
        O[C] := Clamp01(V);
      end;
      I := (Y * W + X) * 4;
      Result.Px[I] := O[0] * O[3];
      Result.Px[I + 1] := O[1] * O[3];
      Result.Px[I + 2] := O[2] * O[3];
      Result.Px[I + 3] := O[3];
    end;
end;

(* ---------------------------------------------------------------- displacement / convolution *)

function FxDisplacement(Src, Map: TFxImage; ScaleX, ScaleY: Double; XCh, YCh: Integer; const R: TFxRect): TFxImage;
var
  X, Y, I, J, SX, SY, C: Integer;
  RR: TFxRect;
  A, CX, CY: Double;
begin
  Result := NewLike(Src);
  RR := ClampR(R, Src.W, Src.H);
  for Y := RR.Y0 to RR.Y1 - 1 do
    for X := RR.X0 to RR.X1 - 1 do
    begin
      I := (Y * Src.W + X) * 4;
      A := Map.Px[I + 3];
      if XCh = 3 then CX := A
      else if A > 0 then CX := Map.Px[I + XCh] / A else CX := 0;
      if YCh = 3 then CY := A
      else if A > 0 then CY := Map.Px[I + YCh] / A else CY := 0;
      SX := Round(X + ScaleX * (CX - 0.5));   (* nearest pixel, as resvg *)   (* like resvg: towards zero *)
      SY := Round(Y + ScaleY * (CY - 0.5));
      if (SX < RR.X0) or (SY < RR.Y0) or (SX >= RR.X1) or (SY >= RR.Y1) then Continue;
      J := (SY * Src.W + SX) * 4;
      for C := 0 to 3 do Result.Px[I + C] := Src.Px[J + C];
    end;
end;

function FxConvolve(Src: TFxImage; OX, OY: Integer; const Kernel: TFxDoubles; Divisor, Bias: Double;
  TX, TY: Integer; Edge: TFxEdge; PreserveAlpha: Boolean; const R: TFxRect): TFxImage;
var
  X, Y, I, J, PX, PY, C, RW, RH: Integer;
  RR: TFxRect;
  S: array[0..3] of Double;
  K, A, V: Double;
  Ok: Boolean;
begin
  Result := NewLike(Src);
  RR := ClampR(R, Src.W, Src.H);
  if (OX < 1) or (OY < 1) or (Length(Kernel) <> OX * OY) or (Divisor = 0) then Exit;
  RW := RR.X1 - RR.X0;
  RH := RR.Y1 - RR.Y0;
  if (RW <= 0) or (RH <= 0) then Exit;
  for Y := RR.Y0 to RR.Y1 - 1 do
    for X := RR.X0 to RR.X1 - 1 do
    begin
      for C := 0 to 3 do S[C] := 0;
      for J := 0 to OY - 1 do
        for I := 0 to OX - 1 do
        begin
          PX := X - TX + I;
          PY := Y - TY + J;
          Ok := True;
          if (PX < RR.X0) or (PX >= RR.X1) then
            case Edge of
              feDuplicate: PX := EnsureRange(PX, RR.X0, RR.X1 - 1);
              feWrap:
                begin
                  PX := (PX - RR.X0) mod RW;
                  if PX < 0 then Inc(PX, RW);
                  PX := PX + RR.X0;
                end;
            else
              Ok := False;
            end;
          if (PY < RR.Y0) or (PY >= RR.Y1) then
            case Edge of
              feDuplicate: PY := EnsureRange(PY, RR.Y0, RR.Y1 - 1);
              feWrap:
                begin
                  PY := (PY - RR.Y0) mod RH;
                  if PY < 0 then Inc(PY, RH);
                  PY := PY + RR.Y0;
                end;
            else
              Ok := False;
            end;
          if not Ok then Continue;
          K := Kernel[(OY - 1 - J) * OX + (OX - 1 - I)];
          if K = 0 then Continue;
          if PreserveAlpha then
          begin
            A := Src.Px[(PY * Src.W + PX) * 4 + 3];
            for C := 0 to 2 do
              if A > 0 then S[C] := S[C] + Src.Px[(PY * Src.W + PX) * 4 + C] / A * K;
          end
          else
            for C := 0 to 3 do S[C] := S[C] + Src.Px[(PY * Src.W + PX) * 4 + C] * K;
        end;
      I := (Y * Src.W + X) * 4;
      if PreserveAlpha then
      begin
        A := Src.Px[I + 3];
        for C := 0 to 2 do
          Result.Px[I + C] := Clamp01(S[C] / Divisor + Bias) * A;
        Result.Px[I + 3] := A;
      end
      else
      begin
        A := Clamp01(S[3] / Divisor + Bias);
        for C := 0 to 2 do
        begin
          V := S[C] / Divisor + Bias * A;
          if V > A then V := A;
          if V < 0 then V := 0;
          Result.Px[I + C] := V;
        end;
        Result.Px[I + 3] := A;
      end;
    end;
end;

(* ---------------------------------------------------------------- lighting *)

function FxLighting(Src: TFxImage; Specular: Boolean; const L: TFxLight; SurfaceScale, Constant,
  Exponent: Double; OffX, OffY: Integer; const R: TFxRect): TFxImage;
var
  X, Y, I, X0, Y0, X1, Y1: Integer;
  RR: TFxRect;
  NX, NY, FX, FY, Z, LX, LY, LZ, Len, NDotL, HX, HY, HZ, NDotH, F, CR, CG, CB, SX, SY, SZ, Dot,
    CosCone, A: Double;
  function Alpha(PX, PY: Integer): Double;
  begin
    Alpha := Src.Px[(PY * Src.W + PX) * 4 + 3];
  end;
begin
  Result := NewLike(Src);
  RR := ClampR(R, Src.W, Src.H);
  if FxEmpty(RR) then Exit;
  X0 := RR.X0; Y0 := RR.Y0; X1 := RR.X1 - 1; Y1 := RR.Y1 - 1;
  SX := 0; SY := 0; SZ := 0;
  if L.Kind = flSpot then
  begin
    SX := L.PX - L.X; SY := L.PY - L.Y; SZ := L.PZ - L.Z;
    Len := Sqrt(SX * SX + SY * SY + SZ * SZ);
    if Len > 0 then begin SX := SX / Len; SY := SY / Len; SZ := SZ / Len; end;
  end;
  if (L.Kind = flSpot) and (L.Cone > 0) then CosCone := Cos(DegToRad(Abs(L.Cone))) else CosCone := -2;
  for Y := Y0 to Y1 do
    for X := X0 to X1 do
    begin
      (* surface normal: Sobel on the interior, the reduced kernels of the spec on edges *)
      if X1 = X0 then begin NX := 0; FX := 0; end
      else if X = X0 then
      begin
        FX := 2 / 3;
        if Y = Y0 then NX := 2 * Alpha(X + 1, Y) - 2 * Alpha(X, Y) + Alpha(X + 1, Min(Y + 1, Y1)) - Alpha(X, Min(Y + 1, Y1))
        else if Y = Y1 then NX := 2 * Alpha(X + 1, Y) - 2 * Alpha(X, Y) + Alpha(X + 1, Y - 1) - Alpha(X, Y - 1)
        else
        begin
          FX := 1 / 2;
          NX := Alpha(X + 1, Y - 1) - Alpha(X, Y - 1) + 2 * Alpha(X + 1, Y) - 2 * Alpha(X, Y) +
            Alpha(X + 1, Y + 1) - Alpha(X, Y + 1);
        end;
      end
      else if X = X1 then
      begin
        FX := 2 / 3;
        if Y = Y0 then NX := 2 * Alpha(X, Y) - 2 * Alpha(X - 1, Y) + Alpha(X, Min(Y + 1, Y1)) - Alpha(X - 1, Min(Y + 1, Y1))
        else if Y = Y1 then NX := 2 * Alpha(X, Y) - 2 * Alpha(X - 1, Y) + Alpha(X, Y - 1) - Alpha(X - 1, Y - 1)
        else
        begin
          FX := 1 / 2;
          NX := Alpha(X, Y - 1) - Alpha(X - 1, Y - 1) + 2 * Alpha(X, Y) - 2 * Alpha(X - 1, Y) +
            Alpha(X, Y + 1) - Alpha(X - 1, Y + 1);
        end;
      end
      else
      begin
        if Y = Y0 then
        begin
          FX := 1 / 3;
          NX := 2 * Alpha(X + 1, Y) - 2 * Alpha(X - 1, Y) + Alpha(X + 1, Min(Y + 1, Y1)) - Alpha(X - 1, Min(Y + 1, Y1));
        end
        else if Y = Y1 then
        begin
          FX := 1 / 3;
          NX := 2 * Alpha(X + 1, Y) - 2 * Alpha(X - 1, Y) + Alpha(X + 1, Y - 1) - Alpha(X - 1, Y - 1);
        end
        else
        begin
          FX := 1 / 4;
          NX := Alpha(X + 1, Y - 1) - Alpha(X - 1, Y - 1) + 2 * Alpha(X + 1, Y) - 2 * Alpha(X - 1, Y) +
            Alpha(X + 1, Y + 1) - Alpha(X - 1, Y + 1);
        end;
      end;
      if Y1 = Y0 then begin NY := 0; FY := 0; end
      else if Y = Y0 then
      begin
        FY := 2 / 3;
        if X = X0 then NY := 2 * Alpha(X, Y + 1) - 2 * Alpha(X, Y) + Alpha(Min(X + 1, X1), Y + 1) - Alpha(Min(X + 1, X1), Y)
        else if X = X1 then NY := 2 * Alpha(X, Y + 1) - 2 * Alpha(X, Y) + Alpha(X - 1, Y + 1) - Alpha(X - 1, Y)
        else
        begin
          FY := 1 / 2;
          NY := Alpha(X - 1, Y + 1) - Alpha(X - 1, Y) + 2 * Alpha(X, Y + 1) - 2 * Alpha(X, Y) +
            Alpha(X + 1, Y + 1) - Alpha(X + 1, Y);
        end;
      end
      else if Y = Y1 then
      begin
        FY := 2 / 3;
        if X = X0 then NY := 2 * Alpha(X, Y) - 2 * Alpha(X, Y - 1) + Alpha(Min(X + 1, X1), Y) - Alpha(Min(X + 1, X1), Y - 1)
        else if X = X1 then NY := 2 * Alpha(X, Y) - 2 * Alpha(X, Y - 1) + Alpha(X - 1, Y) - Alpha(X - 1, Y - 1)
        else
        begin
          FY := 1 / 2;
          NY := Alpha(X - 1, Y) - Alpha(X - 1, Y - 1) + 2 * Alpha(X, Y) - 2 * Alpha(X, Y - 1) +
            Alpha(X + 1, Y) - Alpha(X + 1, Y - 1);
        end;
      end
      else
      begin
        if X = X0 then
        begin
          FY := 1 / 3;
          NY := 2 * Alpha(X, Y + 1) - 2 * Alpha(X, Y - 1) + Alpha(Min(X + 1, X1), Y + 1) - Alpha(Min(X + 1, X1), Y - 1);
        end
        else if X = X1 then
        begin
          FY := 1 / 3;
          NY := 2 * Alpha(X, Y + 1) - 2 * Alpha(X, Y - 1) + Alpha(X - 1, Y + 1) - Alpha(X - 1, Y - 1);
        end
        else
        begin
          FY := 1 / 4;
          NY := Alpha(X - 1, Y + 1) - Alpha(X - 1, Y - 1) + 2 * Alpha(X, Y + 1) - 2 * Alpha(X, Y - 1) +
            Alpha(X + 1, Y + 1) - Alpha(X + 1, Y - 1);
        end;
      end;
      NX := -SurfaceScale * FX * NX;
      NY := -SurfaceScale * FY * NY;
      Len := Sqrt(NX * NX + NY * NY + 1);
      NX := NX / Len; NY := NY / Len;
      Z := 1 / Len;
      (* light vector *)
      CR := L.R; CG := L.G; CB := L.B;
      case L.Kind of
        flDistant:
          begin
            LX := Cos(DegToRad(L.Azimuth)) * Cos(DegToRad(L.Elevation));
            LY := Sin(DegToRad(L.Azimuth)) * Cos(DegToRad(L.Elevation));
            LZ := Sin(DegToRad(L.Elevation));
          end;
        flPoint, flSpot:
          begin
            LX := L.X - (X + OffX);
            LY := L.Y - (Y + OffY);
            LZ := L.Z - SurfaceScale * Alpha(X, Y);
            Len := Sqrt(LX * LX + LY * LY + LZ * LZ);
            if Len > 0 then begin LX := LX / Len; LY := LY / Len; LZ := LZ / Len; end;
            if L.Kind = flSpot then
            begin
              Dot := -(LX * SX + LY * SY + LZ * SZ);
              if (Dot <= 0) or (Dot < CosCone) then
              begin
                CR := 0; CG := 0; CB := 0;
              end
              else
              begin
                F := Power(Dot, L.SpecExp);
                CR := CR * F; CG := CG * F; CB := CB * F;
              end;
            end;
          end;
      else
        begin
          LX := 0; LY := 0; LZ := 1;
        end;
      end;
      I := (Y * Src.W + X) * 4;
      if Specular then
      begin
        HX := LX; HY := LY; HZ := LZ + 1;
        Len := Sqrt(HX * HX + HY * HY + HZ * HZ);
        if Len > 0 then NDotH := (NX * HX + NY * HY + Z * HZ) / Len else NDotH := 0;
        if NDotH <= 0 then F := 0 else F := Constant * Power(NDotH, Exponent);
        CR := Clamp01(F * CR); CG := Clamp01(F * CG); CB := Clamp01(F * CB);
        A := Max(CR, Max(CG, CB));
        (* alpha = max(r, g, b); like the reference renderers the colour is
           stored as it is, which reads as premultiplied by that alpha *)
        Result.Px[I] := CR;
        Result.Px[I + 1] := CG;
        Result.Px[I + 2] := CB;
        Result.Px[I + 3] := A;
      end
      else
      begin
        NDotL := NX * LX + NY * LY + Z * LZ;
        F := Constant * NDotL;
        Result.Px[I] := Clamp01(F * CR);
        Result.Px[I + 1] := Clamp01(F * CG);
        Result.Px[I + 2] := Clamp01(F * CB);
        Result.Px[I + 3] := 1;
      end;
    end;
end;

end.
