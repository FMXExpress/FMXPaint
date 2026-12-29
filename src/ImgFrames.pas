unit ImgFrames;

(*
  FMXPaint - decorative frames and edge masks.

  Everything is procedural (hash-based value noise); no artwork is bundled.

  A frame is drawn in a band along the outer edge of a W x H area. The band
  is FrameMargins wide on each side (the "Instant Print" style has a wide
  bottom, "Film Strip" wide top and bottom bands). Two ways to apply it:
    - over the picture: the band covers the outer part of the image;
    - expand canvas: the document grows by the margins first, so the whole
      picture stays visible inside the frame.
  RenderFrame returns the frame as an overlay raster (transparent where the
  picture shows). Edge styles (rounded corners, torn paper, stamp edge,
  spray edge, vignette, film holes) can instead cut the picture: with
  Params.Transparent they also return a "keep" mask (255 = keep, 0 = cut),
  and ApplyFrame multiplies the alpha of every object by it.

  All feature sizes (grain, tears, perforations) are proportional to
  Params.Width, so a frame rendered on a small preview with
  ScaleFrameParams looks like the full-size result.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgMask;

type
  TFrameStyle = (fsSolidMat, fsDoubleLine, fsWood, fsBrushedMetal,
    fsRoundedCorners, fsVignette, fsTornPaper, fsStampEdge, fsFilmStrip,
    fsInstantPrint, fsShadowMat, fsSprayEdge);

  TFrameParams = record
    Style: TFrameStyle;
    Width: Integer;        (* band width in pixels (corner radius for rounded) *)
    Color: TPixel;         (* main colour: mat, wood, metal, paper rim ... *)
    Color2: TPixel;        (* accent: lines, holes, background, shadow *)
    Roughness: Integer;    (* 0..100 *)
    Seed: Integer;
    Transparent: Boolean;  (* edge styles: cut the picture instead of painting *)
  end;

  TEdgeMaskKind = (emRounded, emTorn, emVignette);

const
  FrameStyleFirst = fsSolidMat;
  FrameStyleLast = fsSprayEdge;

function FrameStyleName(S: TFrameStyle): string;
(* True when the style can cut the picture (Params.Transparent is used) *)
function FrameStyleCanCut(S: TFrameStyle): Boolean;
(* True when the style has an accent colour that matters *)
function FrameStyleUsesColor2(S: TFrameStyle): Boolean;
function DefaultFrameParams(S: TFrameStyle): TFrameParams;
(* Width scaled for a preview of a picture scaled by Factor *)
function ScaleFrameParams(const P: TFrameParams; Factor: Single): TFrameParams;
(* band widths of the frame; also what Expand adds to the canvas *)
procedure FrameMargins(const P: TFrameParams; out L, T, R, B: Integer);

(* Frame overlay for a W x H area. When Cut is not nil it is resized to
   W x H and receives the keep mask (all 255 when nothing is cut). *)
function RenderFrame(W, H: Integer; const P: TFrameParams; Cut: TMask): TRaster;

(* Applies the frame to the whole document: optional canvas expansion, the
   cut (if any) on every object, and the overlay as a new top object named
   'Frame - <style>' which becomes active. Returns the new object, or nil
   when the frame only cuts (nothing to add). Callers push undo first. *)
function ApplyFrame(Doc: TImgDocument; const P: TFrameParams; Expand: Boolean): TImgObject;

(* Framed copy of Src (for previews); the caller frees the result *)
function FramePreview(Src: TRaster; const P: TFrameParams; Expand: Boolean): TRaster;

(* Edge shapes as masks: 255 inside the kept area, 0 at the cut edge.
   Size = corner radius / tear depth / fade width. *)
function EdgeMaskName(K: TEdgeMaskKind): string;
function MakeEdgeMask(W, H: Integer; Kind: TEdgeMaskKind; Size, Roughness, Seed: Integer): TMask;
(* Combines the edge shape into Doc.Mask. With no selection the whole image
   counts as selected for Subtract / Intersect. *)
procedure ApplyEdgeMask(Doc: TImgDocument; Kind: TEdgeMaskKind; Size, Roughness, Seed: Integer;
  Op: TMaskOp);

(* deterministic noise helpers (0..1), exposed for tests and other units *)
function FrameHash(X, Y, Seed: Integer): Cardinal;
function FrameRand(X, Y, Seed: Integer): Single;
function FrameNoise1(T: Single; Seed: Integer): Single;
function FrameNoise2(X, Y: Single; Seed: Integer): Single;

implementation

type
  TSingleArr = array of Single;
  TByteArr = array[0..MaxInt div 2] of Byte;
  PByteArr = ^TByteArr;

  TFrameCtx = record
    W, H: Integer;
    L, T, R, B: Integer;
    P: TFrameParams;
    Rough: Single;              (* 0..1 *)
    X, Y: Integer;
    PX, PY: Single;             (* pixel centre *)
    DL, DR, DT, DB: Single;     (* distance to the outer edges *)
    Side: Integer;              (* 0 top, 1 right, 2 bottom, 3 left *)
    U: Single;                  (* coordinate along the side *)
    D: Single;                  (* depth from the outer edge, pixels *)
    M: Single;                  (* band width of that side *)
    V: Single;                  (* D / M, 0 outer .. 1 inner *)
    Seam: Single;               (* distance to the mitre line, pixels *)
    OffT, OffB, OffL, OffR: TSingleArr;   (* torn edge offsets *)
  end;

const
  StyleNames: array[TFrameStyle] of string = (
    'Solid Mat', 'Double Line', 'Wood Moulding', 'Brushed Metal',
    'Rounded Corners', 'Soft Vignette', 'Torn Paper', 'Stamp Edge',
    'Film Strip', 'Instant Print', 'Shadow Mat', 'Spray Edge');

(* ---------- noise ---------- *)

function FrameHash(X, Y, Seed: Integer): Cardinal;
var
  H: Cardinal;
begin
  H := Cardinal(X) * 374761393 + Cardinal(Y) * 668265263 + Cardinal(Seed) * 2246822519;
  H := (H xor (H shr 13)) * 1274126177;
  H := H xor (H shr 16);
  Result := H;
end;

function FrameRand(X, Y, Seed: Integer): Single;
begin
  Result := (FrameHash(X, Y, Seed) and $FFFFFF) / 16777216.0;
end;

function SmoothT(T: Single): Single; inline;
begin
  Result := T * T * (3 - 2 * T);
end;

function FrameNoise1(T: Single; Seed: Integer): Single;
var
  I: Integer;
  F: Single;
begin
  I := Floor(T);
  F := SmoothT(T - I);
  Result := FrameRand(I, 7919, Seed) * (1 - F) + FrameRand(I + 1, 7919, Seed) * F;
end;

function FrameNoise2(X, Y: Single; Seed: Integer): Single;
var
  IX, IY: Integer;
  FX, FY, A, B: Single;
begin
  IX := Floor(X); IY := Floor(Y);
  FX := SmoothT(X - IX); FY := SmoothT(Y - IY);
  A := FrameRand(IX, IY, Seed) * (1 - FX) + FrameRand(IX + 1, IY, Seed) * FX;
  B := FrameRand(IX, IY + 1, Seed) * (1 - FX) + FrameRand(IX + 1, IY + 1, Seed) * FX;
  Result := A * (1 - FY) + B * FY;
end;

function Fbm1(T: Single; Seed, Octaves: Integer; Persist: Single): Single;
var
  I: Integer;
  Amp, Sum, Norm, F: Single;
begin
  Sum := 0; Norm := 0; Amp := 1; F := 1;
  for I := 0 to Octaves - 1 do
  begin
    Sum := Sum + Amp * FrameNoise1(T * F, Seed + I * 131);
    Norm := Norm + Amp;
    Amp := Amp * Persist;
    F := F * 2.03;
  end;
  Result := Sum / Norm;
end;

function Fbm2(X, Y: Single; Seed, Octaves: Integer): Single;
var
  I: Integer;
  Amp, Sum, Norm, F: Single;
begin
  Sum := 0; Norm := 0; Amp := 1; F := 1;
  for I := 0 to Octaves - 1 do
  begin
    Sum := Sum + Amp * FrameNoise2(X * F, Y * F, Seed + I * 97);
    Norm := Norm + Amp;
    Amp := Amp * 0.5;
    F := F * 2.01;
  end;
  Result := Sum / Norm;
end;

function Clamp01(V: Single): Single; inline;
begin
  if V < 0 then Result := 0
  else if V > 1 then Result := 1
  else Result := V;
end;

function SmoothStep(E0, E1, X: Single): Single;
begin
  if E1 <= E0 then
  begin
    if X < E0 then Result := 0 else Result := 1;
    Exit;
  end;
  Result := SmoothT(Clamp01((X - E0) / (E1 - E0)));
end;

(* ---------- colour helpers ---------- *)

function Shade(const C: TPixel; F: Single): TPixel;
begin
  Result.R := ClampF255(C.R * F);
  Result.G := ClampF255(C.G * F);
  Result.B := ClampF255(C.B * F);
  Result.A := C.A;
end;

function Lighten(const C: TPixel; F: Single): TPixel;  (* F 0..1 towards white *)
begin
  Result.R := ClampF255(C.R + (255 - C.R) * F);
  Result.G := ClampF255(C.G + (255 - C.G) * F);
  Result.B := ClampF255(C.B + (255 - C.B) * F);
  Result.A := C.A;
end;

function Mix(const A, B: TPixel; T: Single): TPixel;
begin
  T := Clamp01(T);
  Result.R := ClampF255(A.R + (B.R - A.R) * T);
  Result.G := ClampF255(A.G + (B.G - A.G) * T);
  Result.B := ClampF255(A.B + (B.B - A.B) * T);
  Result.A := ClampF255(A.A + (B.A - A.A) * T);
end;

function WithAlpha(const C: TPixel; A: Single): TPixel;
begin
  Result := C;
  Result.A := ClampF255(C.A * Clamp01(A));
end;

(* ---------- public info ---------- *)

function FrameStyleName(S: TFrameStyle): string;
begin
  Result := StyleNames[S];
end;

function FrameStyleCanCut(S: TFrameStyle): Boolean;
begin
  Result := S in [fsRoundedCorners, fsVignette, fsTornPaper, fsStampEdge,
    fsFilmStrip, fsSprayEdge];
end;

function FrameStyleUsesColor2(S: TFrameStyle): Boolean;
begin
  Result := S in [fsDoubleLine, fsTornPaper, fsStampEdge, fsFilmStrip, fsShadowMat];
end;

function DefaultFrameParams(S: TFrameStyle): TFrameParams;
begin
  Result.Style := S;
  Result.Width := 32;
  Result.Roughness := 50;
  Result.Seed := 1;
  Result.Transparent := False;
  Result.Color := MakePixel(240, 236, 226);
  Result.Color2 := MakePixel(40, 40, 40);
  case S of
    fsSolidMat: Result.Roughness := 15;
    fsDoubleLine:
      begin
        Result.Color := MakePixel(246, 243, 235);
        Result.Color2 := MakePixel(120, 96, 60);
        Result.Roughness := 0;
      end;
    fsWood: Result.Color := MakePixel(150, 96, 52);
    fsBrushedMetal: Result.Color := MakePixel(196, 198, 204);
    fsRoundedCorners:
      begin
        Result.Color := clWhitePx;
        Result.Transparent := True;
      end;
    fsVignette:
      begin
        Result.Color := clWhitePx;
        Result.Width := 48;
        Result.Roughness := 20;
      end;
    fsTornPaper:
      begin
        Result.Color := MakePixel(250, 249, 244);
        Result.Color2 := MakePixel(60, 56, 52);
        Result.Transparent := True;
      end;
    fsStampEdge:
      begin
        Result.Color := MakePixel(252, 251, 247);
        Result.Color2 := MakePixel(90, 90, 90);
        Result.Roughness := 10;
        Result.Transparent := True;
      end;
    fsFilmStrip:
      begin
        Result.Color := MakePixel(22, 20, 18);
        Result.Color2 := MakePixel(235, 232, 225);
        Result.Roughness := 30;
      end;
    fsInstantPrint:
      begin
        Result.Color := MakePixel(246, 245, 240);
        Result.Width := 24;
        Result.Roughness := 20;
      end;
    fsShadowMat:
      begin
        Result.Color := MakePixel(232, 228, 218);
        Result.Color2 := MakePixel(0, 0, 0, 140);
        Result.Roughness := 0;
      end;
    fsSprayEdge:
      begin
        Result.Color := clWhitePx;
        Result.Transparent := True;
        Result.Roughness := 60;
      end;
  end;
end;

function ScaleFrameParams(const P: TFrameParams; Factor: Single): TFrameParams;
begin
  Result := P;
  Result.Width := Max(1, Round(P.Width * Factor));
end;

procedure FrameMargins(const P: TFrameParams; out L, T, R, B: Integer);
var
  Wd: Integer;
begin
  Wd := Max(1, P.Width);
  L := Wd; T := Wd; R := Wd; B := Wd;
  case P.Style of
    fsFilmStrip:
      begin
        L := Max(1, Wd div 5);
        R := L;
      end;
    fsInstantPrint: B := Max(Wd + 1, Round(Wd * 3.2));
  end;
end;

(* ---------- style pixels ---------- *)

(* Each routine fills Px (overlay, straight alpha) and Keep (0..1) for one
   band pixel. Keep defaults to 1. *)

procedure PixSolidMat(const C: TFrameCtx; out Px: TPixel; var Keep: Single);
var
  BW, F: Single;
begin
  BW := Max(1.0, C.M / 16);
  Px := C.P.Color;
  if C.Rough > 0 then
  begin
    F := 1 + (FrameRand(C.X, C.Y, C.P.Seed) - 0.5) * 0.12 * C.Rough
      + (FrameNoise2(C.PX / 6, C.PY / 6, C.P.Seed + 5) - 0.5) * 0.06 * C.Rough;
    Px := Shade(Px, F);
  end;
  (* bevelled core of the window cut *)
  if C.M - C.D < BW then
    case C.Side of
      0, 3: Px := Lighten(C.P.Color, 0.75);
    else
      Px := Shade(Lighten(C.P.Color, 0.5), 0.9);
    end;
end;

procedure PixDoubleLine(const C: TFrameCtx; out Px: TPixel; var Keep: Single);
var
  LW, P1, P2: Single;
begin
  LW := Max(1.0, C.M / 14);
  P1 := C.M * 0.25;
  P2 := C.M * 0.62;
  Px := C.P.Color;
  if C.Rough > 0 then
    Px := Shade(Px, 1 + (FrameRand(C.X, C.Y, C.P.Seed) - 0.5) * 0.1 * C.Rough);
  if ((C.D >= P1) and (C.D < P1 + LW)) or ((C.D >= P2) and (C.D < P2 + LW * 0.6)) then
    Px := C.P.Color2;
end;

procedure PixWood(const C: TFrameCtx; out Px: TPixel; var Keep: Single);
var
  S, G, Ring, Fib, F, Prof: Single;
  Dark: TPixel;
begin
  S := Max(2.0, C.M);
  (* grain lines run along the moulding, wobbling *)
  G := C.D / (S * 0.16) + Fbm2(C.U / (S * 1.6), C.D / (S * 0.6), C.P.Seed + C.Side * 101, 4)
    * (2 + 4 * C.Rough);
  Ring := 0.5 + 0.5 * Sin(2 * Pi * G);
  Ring := Power(Ring, 0.6);
  Fib := (FrameRand(Round(C.U / 3), Round(C.D * 2), C.P.Seed + C.Side) - 0.5) * 0.08;
  Dark := Shade(C.P.Color, 0.55);
  Px := Mix(Dark, C.P.Color, Ring);
  (* moulding profile: raised outer lip, sloping to a dark inner rebate *)
  Prof := 1.12 - 0.3 * C.V;
  if C.V < 0.08 then Prof := 1.25;
  if C.V > 0.9 then Prof := 0.62;
  case C.Side of
    0: F := 1.08;
    1: F := 0.94;
    2: F := 0.86;
  else
    F := 1.0;
  end;
  Px := Shade(Px, Prof * F + Fib);
  if C.Seam < 0.8 then Px := Shade(Px, 0.7);
end;

procedure PixMetal(const C: TFrameCtx; out Px: TPixel; var Keep: Single);
var
  S, N, F, Prof: Single;
begin
  S := Max(2.0, C.M);
  N := 0.6 * FrameNoise2(C.U / (S * 1.5), C.D / 1.3, C.P.Seed + C.Side * 31)
     + 0.4 * FrameNoise2(C.U / (S * 0.4), C.D / 0.6, C.P.Seed + 7 + C.Side * 31);
  F := 0.86 + (N - 0.5) * (0.15 + 0.35 * C.Rough);
  (* convex bevel: light towards the outside on top/left, dark on bottom/right *)
  case C.Side of
    0: Prof := 1.18 - 0.25 * C.V;
    3: Prof := 1.10 - 0.18 * C.V;
    1: Prof := 0.86 + 0.08 * C.V;
  else
    Prof := 0.74 + 0.1 * C.V;
  end;
  Px := Shade(C.P.Color, F * Prof);
  if C.D < 1 then Px := Lighten(Px, 0.5);
  if C.M - C.D < 1 then Px := Shade(Px, 0.45);
  if C.Seam < 0.7 then Px := Shade(Px, 0.8);
end;

function RoundedCover(const C: TFrameCtx; Rad: Single): Single;
var
  CX, CY, Dx, Dy: Single;
begin
  Result := 1;
  if Rad <= 0 then Exit;
  if C.PX < Rad then CX := Rad
  else if C.PX > C.W - Rad then CX := C.W - Rad
  else Exit;
  if C.PY < Rad then CY := Rad
  else if C.PY > C.H - Rad then CY := C.H - Rad
  else Exit;
  Dx := C.PX - CX; Dy := C.PY - CY;
  Result := Clamp01(Rad - Sqrt(Dx * Dx + Dy * Dy) + 0.5);
end;

procedure PixRounded(const C: TFrameCtx; out Px: TPixel; var Keep: Single);
var
  Rad, Cov: Single;
begin
  Rad := Min(C.P.Width, Min(C.W, C.H) div 2);
  Cov := RoundedCover(C, Rad);
  Keep := Cov;
  Px := WithAlpha(C.P.Color, 1 - Cov);
end;

function VignetteKeep(const C: TFrameCtx; Wd: Single): Single;
var
  F, WX, WY: Single;
begin
  if C.Rough > 0 then
  begin
    F := 1 + (Fbm2(C.PX / Max(2.0, Wd * 0.7), C.PY / Max(2.0, Wd * 0.7), C.P.Seed, 3) - 0.5)
      * 0.9 * C.Rough;
    Wd := Wd * F;
  end;
  WX := Min(C.DL, C.DR);
  WY := Min(C.DT, C.DB);
  Result := SmoothStep(0, Wd, WX) * SmoothStep(0, Wd, WY);
end;

procedure PixVignette(const C: TFrameCtx; out Px: TPixel; var Keep: Single);
begin
  Keep := VignetteKeep(C, Max(1, C.P.Width));
  Px := WithAlpha(C.P.Color, 1 - Keep);
end;

function TornMargin(const C: TFrameCtx): Single;
var
  V: Single;
begin
  (* signed distance inside the torn outline (min over the four sides) *)
  Result := C.DT - C.OffT[C.X];
  V := C.DB - C.OffB[C.X]; if V < Result then Result := V;
  V := C.DL - C.OffL[C.Y]; if V < Result then Result := V;
  V := C.DR - C.OffR[C.Y]; if V < Result then Result := V;
end;

procedure PixTorn(const C: TFrameCtx; out Px: TPixel; var Keep: Single);
var
  Mg, Rim, A: Single;
begin
  Mg := TornMargin(C);
  Rim := Max(1.5, C.P.Width * 0.14) * (0.5 + FrameNoise1(C.U / Max(1.0, C.P.Width * 0.08),
    C.P.Seed + 55 + C.Side));
  A := Clamp01(Mg + 0.5);
  Keep := A;
  if Mg < Rim + 0.5 then
  begin
    (* paper fibres: a white rim with a soft inner edge *)
    Px := WithAlpha(C.P.Color, A * Clamp01(Rim + 0.5 - Mg));
    if (Mg > 0) and (FrameRand(C.X, C.Y, C.P.Seed + 3) < 0.12) then
      Px := WithAlpha(Shade(C.P.Color, 0.93), A);
  end
  else
    Px := clTransparentPx;
end;

procedure PixStamp(const C: TFrameCtx; out Px: TPixel; var Keep: Single);
var
  Len, Rad, Sp, Pos, Dx, Dist, R2, Hc: Single;
  N, K: Integer;
begin
  Px := C.P.Color;
  Rad := Max(1.5, C.M * 0.36);
  if (C.Side = 0) or (C.Side = 2) then Len := C.W else Len := C.H;
  N := Max(1, Round(Len / (Rad * 2.8)));
  Sp := Len / N;
  K := Floor(C.U / Sp);
  Pos := (K + 0.5) * Sp;
  R2 := Rad * (1 + (FrameRand(K, C.Side, C.P.Seed) - 0.5) * 0.5 * C.Rough);
  Dx := C.U - Pos;
  Dist := Sqrt(Dx * Dx + C.D * C.D);
  Hc := Clamp01(R2 - Dist + 0.5);
  (* the four corners are cut as quarter holes too *)
  Dist := Sqrt(Sqr(Min(C.DL, C.DR)) + Sqr(Min(C.DT, C.DB)));
  Hc := Max(Hc, Clamp01(Rad - Dist + 0.5));
  (* thin printed line at the inner border *)
  if (C.M - C.D < Max(1.0, C.M / 18)) then Px := Shade(C.P.Color, 0.82);
  if C.P.Transparent then
  begin
    Keep := 1 - Hc;
    Px := WithAlpha(Px, 1 - Hc);
  end
  else
    Px := Mix(Px, C.P.Color2, Hc);
end;

procedure PixFilm(const C: TFrameCtx; out Px: TPixel; var Keep: Single);
var
  Band, CY, HH, HW, Rad, Pitch, CX, QX, QY, Sdf, Hc: Single;
  N, K: Integer;
begin
  Px := C.P.Color;
  if C.Rough > 0 then
    Px := Shade(Lighten(Px, 0.05 * C.Rough * FrameRand(C.X, C.Y, C.P.Seed)),
      1 + (FrameRand(C.X + 1, C.Y, C.P.Seed) - 0.5) * 0.3 * C.Rough);
  if (C.Y < C.T) or (C.Y >= C.H - C.B) then
  begin
    if C.Y < C.T then
    begin
      Band := C.T; CY := C.T * 0.5;
    end
    else
    begin
      Band := C.B; CY := C.H - C.B * 0.5;
    end;
    HH := Band * 0.42;
    HW := HH * 0.72;
    Rad := HW * 0.22;
    N := Max(1, Round(C.W / (HW * 2.1)));
    Pitch := C.W / N;
    K := Floor(C.PX / Pitch);
    CX := (K + 0.5) * Pitch;
    QX := Abs(C.PX - CX) - (HW * 0.5 - Rad);
    QY := Abs(C.PY - CY) - (HH * 0.5 - Rad);
    Sdf := Sqrt(Sqr(Max(QX, 0)) + Sqr(Max(QY, 0))) + Min(Max(QX, QY), 0) - Rad;
    Hc := Clamp01(0.5 - Sdf);
    if C.P.Transparent then
    begin
      Keep := 1 - Hc;
      Px := WithAlpha(Px, 1 - Hc);
    end
    else
      Px := Mix(Px, C.P.Color2, Hc);
  end;
end;

procedure PixInstant(const C: TFrameCtx; out Px: TPixel; var Keep: Single);
var
  F: Single;
begin
  Px := C.P.Color;
  F := 1;
  if C.Rough > 0 then
    F := 1 + (FrameNoise2(C.PX / 3, C.PY / 3, C.P.Seed) - 0.5) * 0.06 * C.Rough
      + (FrameRand(C.X, C.Y, C.P.Seed) - 0.5) * 0.04 * C.Rough;
  (* recessed picture: a soft shadow along the inside edge *)
  if C.M - C.D < 3 then F := F * (0.86 + 0.045 * (C.M - C.D));
  if C.D < 1 then F := F * 0.9;
  Px := Shade(Px, F);
end;

procedure PixShadowMat(const C: TFrameCtx; out Px: TPixel; var Keep: Single);
var
  S, Dx, Dy, Dd, A: Single;
begin
  Px := C.P.Color;
  if C.Rough > 0 then
    Px := Shade(Px, 1 + (FrameRand(C.X, C.Y, C.P.Seed) - 0.5) * 0.08 * C.Rough);
  S := Max(2.0, C.P.Width / 5);
  Dx := Max(0, Max((C.L + S) - C.PX, C.PX - (C.W - C.R + S)));
  Dy := Max(0, Max((C.T + S) - C.PY, C.PY - (C.H - C.B + S)));
  Dd := Sqrt(Dx * Dx + Dy * Dy);
  A := (1 - SmoothStep(0, S * 2.2, Dd)) * (C.P.Color2.A / 255);
  if A > 0 then
    Px := Mix(Px, MakePixel(C.P.Color2.R, C.P.Color2.G, C.P.Color2.B), A);
end;

procedure PixSpray(const C: TFrameCtx; out Px: TPixel; var Keep: Single);
var
  Pr, Rn, Amt, Tt: Single;
begin
  Pr := VignetteKeep(C, Max(1, C.P.Width));
  Rn := 0.65 * FrameRand(C.X, C.Y, C.P.Seed)
    + 0.35 * FrameNoise2(C.PX / 2.5, C.PY / 2.5, C.P.Seed + 9);
  Amt := 0.3 + 0.7 * C.Rough;
  Tt := Pr + (Rn - 0.5) * Amt;
  if Tt >= 0.5 then Keep := 1 else Keep := 0;
  if Keep > 0 then Px := clTransparentPx
  else Px := C.P.Color;
end;

(* ---------- rendering ---------- *)

procedure PrepareTorn(var C: TFrameCtx);
var
  Wd, Per: Single;

  procedure Fill(var A: TSingleArr; N, Sd: Integer);
  var
    J: Integer;
  begin
    SetLength(A, N);
    for J := 0 to N - 1 do
      A[J] := Wd * (0.12 + 0.62 * Fbm1(J / Max(1.0, Wd * 1.1), Sd, 5, Per));
  end;

begin
  Wd := Max(1, C.P.Width);
  Per := 0.3 + 0.4 * C.Rough;
  Fill(C.OffT, C.W, C.P.Seed + 11);
  Fill(C.OffB, C.W, C.P.Seed + 23);
  Fill(C.OffL, C.H, C.P.Seed + 37);
  Fill(C.OffR, C.H, C.P.Seed + 41);
end;

function RenderFrame(W, H: Integer; const P: TFrameParams; Cut: TMask): TRaster;
var
  C: TFrameCtx;
  X, Y: Integer;
  NT, NR, NB, NL, Best, Second: Single;
  Px, Bg: TPixel;
  Keep: Single;
  UseCut: Boolean;
  Row: PPixelArray;
  MRow: PByte;
begin
  W := Max(1, W); H := Max(1, H);
  Result := TRaster.Create(W, H);
  Result.Clear(clTransparentPx);
  if Cut <> nil then
  begin
    Cut.SetSize(W, H);
    Cut.Fill(255);
  end;
  UseCut := (Cut <> nil) and P.Transparent and FrameStyleCanCut(P.Style);
  FillChar(C, SizeOf(C), 0);
  C.W := W; C.H := H;
  C.P := P;
  C.P.Width := Max(1, P.Width);
  C.Rough := Clamp01(P.Roughness / 100);
  FrameMargins(C.P, C.L, C.T, C.R, C.B);
  if C.P.Style = fsTornPaper then PrepareTorn(C);
  for Y := 0 to H - 1 do
  begin
    Row := Result.Scanline(Y);
    if UseCut then MRow := Cut.RowPtr(Y) else MRow := nil;
    for X := 0 to W - 1 do
    begin
      if (X >= C.L) and (X < W - C.R) and (Y >= C.T) and (Y < H - C.B) then
      begin
        if MRow <> nil then Inc(MRow);
        Continue;
      end;
      C.X := X; C.Y := Y;
      C.PX := X + 0.5; C.PY := Y + 0.5;
      C.DL := C.PX; C.DR := W - C.PX; C.DT := C.PY; C.DB := H - C.PY;
      (* nearest side by normalised depth gives mitred corners *)
      NT := C.DT / C.T; NR := C.DR / C.R; NB := C.DB / C.B; NL := C.DL / C.L;
      C.Side := 0; Best := NT; Second := 1E9;
      if NR < Best then begin Second := Best; Best := NR; C.Side := 1; end else Second := Min(Second, NR);
      if NB < Best then begin Second := Best; Best := NB; C.Side := 2; end else Second := Min(Second, NB);
      if NL < Best then begin Second := Best; Best := NL; C.Side := 3; end else Second := Min(Second, NL);
      case C.Side of
        0: begin C.U := C.PX; C.D := C.DT; C.M := C.T; end;
        1: begin C.U := C.PY; C.D := C.DR; C.M := C.R; end;
        2: begin C.U := C.PX; C.D := C.DB; C.M := C.B; end;
      else
        begin C.U := C.PY; C.D := C.DL; C.M := C.L; end;
      end;
      C.V := Clamp01(C.D / C.M);
      C.Seam := (Second - Best) * C.M;
      Keep := 1;
      Px := clTransparentPx;
      case C.P.Style of
        fsSolidMat: PixSolidMat(C, Px, Keep);
        fsDoubleLine: PixDoubleLine(C, Px, Keep);
        fsWood: PixWood(C, Px, Keep);
        fsBrushedMetal: PixMetal(C, Px, Keep);
        fsRoundedCorners: PixRounded(C, Px, Keep);
        fsVignette: PixVignette(C, Px, Keep);
        fsTornPaper: PixTorn(C, Px, Keep);
        fsStampEdge: PixStamp(C, Px, Keep);
        fsFilmStrip: PixFilm(C, Px, Keep);
        fsInstantPrint: PixInstant(C, Px, Keep);
        fsShadowMat: PixShadowMat(C, Px, Keep);
        fsSprayEdge: PixSpray(C, Px, Keep);
      end;
      if FrameStyleCanCut(C.P.Style) then
      begin
        if UseCut or P.Transparent then
        begin
          (* cut styles: the cut part is transparent in the overlay as well *)
          if C.P.Style in [fsRoundedCorners, fsVignette, fsSprayEdge] then
            Px := clTransparentPx;
          if MRow <> nil then MRow^ := ClampF255(Keep * 255);
        end
        else if (C.P.Style = fsTornPaper) and (Keep < 1) then
        begin
          (* painted background beyond the tear, paper rim on top *)
          Bg := WithAlpha(MakePixel(C.P.Color2.R, C.P.Color2.G, C.P.Color2.B), 1 - Keep);
          BlendPixel(Bg, Px, bmNormal, 255);
          Px := Bg;
        end;
      end;
      Row^[X] := Px;
      if MRow <> nil then Inc(MRow);
    end;
  end;
end;

procedure ApplyCutToRaster(R: TRaster; OX, OY: Integer; Cut: TMask);
var
  X, Y, DX, DY: Integer;
  Row: PPixelArray;
  M: PByteArr;
begin
  for Y := 0 to R.Height - 1 do
  begin
    DY := Y + OY;
    if (DY < 0) or (DY >= Cut.Height) then Continue;
    Row := R.Scanline(Y);
    M := PByteArr(Cut.RowPtr(DY));
    for X := 0 to R.Width - 1 do
    begin
      DX := X + OX;
      if (DX < 0) or (DX >= Cut.Width) then Continue;
      Row^[X].A := (Row^[X].A * M^[DX] + 127) div 255;
    end;
  end;
end;

function HasAnyAlpha(R: TRaster): Boolean;
var
  I: Integer;
begin
  for I := 0 to R.Width * R.Height - 1 do
    if R.Data[I].A <> 0 then Exit(True);
  Result := False;
end;

function ApplyFrame(Doc: TImgDocument; const P: TFrameParams; Expand: Boolean): TImgObject;
var
  L, T, R, B, I: Integer;
  Overlay: TRaster;
  Cut: TMask;
  Obj: TImgObject;
begin
  Result := nil;
  if Doc = nil then Exit;
  Doc.BeginUpdate;
  try
    if Expand then
    begin
      FrameMargins(P, L, T, R, B);
      Doc.ResizeCanvas(Doc.Width + L + R, Doc.Height + T + B, L, T);
    end;
    Cut := nil;
    if P.Transparent and FrameStyleCanCut(P.Style) then Cut := TMask.Create(0, 0);
    try
      Overlay := RenderFrame(Doc.Width, Doc.Height, P, Cut);
      try
        if Cut <> nil then
          for I := 0 to Doc.Count - 1 do
            ApplyCutToRaster(Doc[I].Raster, Doc[I].Left, Doc[I].Top, Cut);
        if HasAnyAlpha(Overlay) then
        begin
          Obj := TImgObject.Create('Frame - ' + FrameStyleName(P.Style), 0, 0);
          Obj.Raster.Assign(Overlay);
          Doc.ActiveIndex := Doc.Count - 1;
          Doc.AddObject(Obj);
          Result := Obj;
        end;
      finally
        Overlay.Free;
      end;
    finally
      Cut.Free;
    end;
    Doc.Modified := True;
  finally
    Doc.EndUpdate;
  end;
end;

function FramePreview(Src: TRaster; const P: TFrameParams; Expand: Boolean): TRaster;
var
  L, T, R, B: Integer;
  Overlay: TRaster;
  Cut: TMask;
begin
  Result := Src.Clone;
  if Expand then
  begin
    FrameMargins(P, L, T, R, B);
    Result.ResizeCanvas(Src.Width + L + R, Src.Height + T + B, L, T, clWhitePx);
  end;
  Cut := nil;
  if P.Transparent and FrameStyleCanCut(P.Style) then Cut := TMask.Create(0, 0);
  try
    Overlay := RenderFrame(Result.Width, Result.Height, P, Cut);
    try
      if Cut <> nil then ApplyCutToRaster(Result, 0, 0, Cut);
      Result.Draw(Overlay, 0, 0);
    finally
      Overlay.Free;
    end;
  finally
    Cut.Free;
  end;
end;

(* ---------- edge masks ---------- *)

function EdgeMaskName(K: TEdgeMaskKind): string;
begin
  case K of
    emRounded: Result := 'Rounded';
    emTorn: Result := 'Torn';
  else
    Result := 'Vignette';
  end;
end;

function MakeEdgeMask(W, H: Integer; Kind: TEdgeMaskKind; Size, Roughness, Seed: Integer): TMask;
var
  P: TFrameParams;
  Tmp: TRaster;
begin
  case Kind of
    emRounded: P := DefaultFrameParams(fsRoundedCorners);
    emTorn: P := DefaultFrameParams(fsTornPaper);
  else
    P := DefaultFrameParams(fsVignette);
  end;
  P.Width := Max(1, Size);
  P.Roughness := Roughness;
  P.Seed := Seed;
  P.Transparent := True;
  Result := TMask.Create(W, H);
  Tmp := RenderFrame(W, H, P, Result);
  Tmp.Free;
end;

procedure ApplyEdgeMask(Doc: TImgDocument; Kind: TEdgeMaskKind; Size, Roughness, Seed: Integer;
  Op: TMaskOp);
var
  Shape: TMask;
begin
  if Doc = nil then Exit;
  Shape := MakeEdgeMask(Doc.Width, Doc.Height, Kind, Size, Roughness, Seed);
  try
    if (not Doc.HasSelection) and (Op in [moSubtract, moIntersect]) then
      Doc.Mask.Fill(255);
    CombineMask(Doc.Mask, Shape, Op);
  finally
    Shape.Free;
  end;
  Doc.Changed;
end;

end.
