unit ImgSmartFx2;

(*
  FMXPaint - the remaining Photoshop smart filters (smartfx2 workstream):
  Camera Raw Filter, Lens Correction and Liquify are drawn; Adaptive Wide
  Angle, Vanishing Point and Shake Reduction are kept with a precise
  reason. ImgSmartFx lists them (ids 'PS:Camera Raw Filter', 'PS:Lens
  Correction', 'PS:Liquify') and calls this unit.

  EVERYTHING HERE IS AN APPROXIMATION. Adobe does not publish the formulas
  of Camera Raw, Lens Correction or Liquify, and the test corpus holds no
  PSD with these filters, so nothing could be compared with Photoshop's
  pixels. A PSD keeps Photoshop's pixels unless the render agrees with
  them (ImgSmartObj's import check), so a wrong guess costs a "kept"
  verdict, never a wrong picture.

  Camera Raw Filter (class 'Adobe Camera Raw Filter'). Its descriptor
  holds the settings as four-character keys (as Photoshop's ScriptListener
  logs them: 'Temp', 'Tint', 'Ex12', 'Cr12', 'Hi12', 'Sh12', 'Wh12',
  'Bk12', 'Cl12', 'Dhze', 'Vibr', 'Strt', 'Shrp', 'ShpR', 'ShpD', 'ShpM',
  'LNR ', 'CNR ', 'VigA', 'PCVA', 'PC_S'.., 'PC_1'.., 'HA_R'.., 'SA_R'..,
  'LA_R'.., 'STSH'.., 'PerV'.., 'CtoG', 'Crv '/'CrvR'/'CrvG'/'CrvB') and
  may carry XMP text with crs: settings (Adobe's published Camera Raw XMP
  names: IncrementalTemperature, Exposure2012, ToneCurvePV2012, ...); both
  are read, the keys win. The keys 'Txtr' (Texture), 'PCVM' / 'PCVR' /
  'PCVF' / 'PCVH' (post-crop vignette midpoint, roundness, feather,
  highlights) are guesses: no published log shows them (XMP names do).
  Drawn, in Camera Raw's order: transform (PerV, PerH, PerR, PerS, PerA,
  PerX, PerY) -> white balance (relative temperature / tint, as Camera Raw
  uses on non-raw pictures) -> exposure (linear light) -> contrast ->
  highlights / shadows (luminance masks over a blurred luminance) ->
  whites / blacks -> parametric and point tone curves (master, red,
  green, blue) -> clarity / texture (local contrast) -> dehaze (dark
  channel) -> HSL colour mixer (8 hue bands) -> split toning -> vibrance /
  saturation -> grey -> noise reduction (luminance: surface blur, colour:
  chroma blur) -> sharpening (luminance unsharp mask with edge masking)
  -> lens and post-crop vignette.
  Ignored: local adjustments (brush, gradients, radial filters, masks),
  lens profiles and their distortion / vignette / chromatic aberration
  data, Upright ('Upri' / 'GuUr' XMP), presets ('Pset'), looks ('Look'),
  camera profiles and calibration ('CamP', RHue..BSat), grain ('GRNA'),
  defringe ('DfPA'..), colour grading beyond split toning, retouch
  ('Rtch'), red eye ('REye'), Auto settings ('AuTn').

  Lens Correction (class 'lensCorrection'; 'LnCr' and 'Adobe Lens
  Correction' accepted). The key names are NOT verified against a file
  or a published log: several spellings are read for each setting
  (e.g. 'removeDistortion' / 'RmvD' / 'Dstr'); written are the stringID
  names, and members this unit does not know are kept. Drawn: remove
  distortion (radial, r * (1 - k r^2)), red/cyan and blue/yellow fringe
  (per-channel radial scale), vignette amount / midpoint, vertical /
  horizontal perspective (a 3-D rotation of the picture plane), angle,
  scale; edges transparent or extended. Lens profiles are ignored.

  Liquify (class 'LqFy' / 'liquify'). The mesh is raw data in the
  descriptor with the marker 'yfqLhseM' ("LqfyMesh" in little-endian
  four-character chunks). Public notes (Photoshop forum posts, a
  paint.net plug-in discussion) describe two layouts after the marker
  (u32 2, u32 width, u32 height): raw little-endian f32 (dx, dy) per
  mesh point, and per row run-length coded empty runs (i32 count) and
  data runs (i32 N, N f32 pairs). Both are decoded here when the data
  validates; the displacement moves each mesh point (a forward mesh,
  drawn with ImgWarp.MeshWarp). Newer Photoshop writes a compressed
  version 4 whose layout is not published: such a filter is kept with
  that reason.

  Kept (Photoshop's pixels stay; see SmartFx2KeptWhy for the reasons):
  Adaptive Wide Angle, Vanishing Point, Shake Reduction.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgPsdDesc;

const
  (* Camera Raw settings: the first CrsSliderCount are the dialog's sliders *)
  crTemp = 0; crTint = 1; crExposure = 2; crContrast = 3; crHighlights = 4; crShadows = 5;
  crWhites = 6; crBlacks = 7; crTexture = 8; crClarity = 9; crDehaze = 10; crVibrance = 11;
  crSaturation = 12; crSharpen = 13;
  CrsSliderCount = 14;
  crSharpRadius = 14; crSharpDetail = 15; crSharpMask = 16; crLumNR = 17; crColorNR = 18;
  crLensVig = 19; crVigAmount = 20; crVigMid = 21; crVigRound = 22; crVigFeather = 23;
  crVigHigh = 24; crParShadows = 25; crParDarks = 26; crParLights = 27; crParHighlights = 28;
  crParSplit1 = 29; crParSplit2 = 30; crParSplit3 = 31;
  crHue0 = 32; crSat0 = 40; crLum0 = 48; (* + 0..7: red, orange, yellow, green, aqua, blue, purple, magenta *)
  crSTSH = 56; crSTSS = 57; crSTHH = 58; crSTHS = 59; crSTB = 60;
  crPerV = 61; crPerH = 62; crPerR = 63; crPerS = 64; crPerA = 65; crPerX = 66; crPerY = 67;
  crGray = 68;
  CrsCount = 69;

  (* Lens Correction values (the sliders) *)
  lcDistort = 0; lcVert = 1; lcHoriz = 2; lcAngle = 3; lcScale = 4; lcCARed = 5; lcCABlue = 6;
  lcVigAmount = 7; lcVigMid = 8; lcEdge = 9;
  LensCount = 10;

type
  TFx2Values = array of Single;
  TCrsCurve = array of Integer; (* x0, y0, x1, y1, ... in 0..255 *)
  TCrsSettings = record
    V: array[0..CrsCount - 1] of Single;
    Curve: array[0..3] of TCrsCurve; (* master, red, green, blue; nil = straight *)
  end;

(* ---- Camera Raw ---- *)
function CrsDefaults: TCrsSettings;
function CrsName(K: Integer): string;
procedure CrsRange(K: Integer; out Lo, Hi: Single);
(* the settings of a 'Fltr' object (keys, then XMP crs: text it holds) *)
procedure CrsFromDesc(Fltr: TPsdDescNode; out S: TCrsSettings);
(* crs: settings in XMP text (attributes or elements) over S *)
procedure CrsFromXmp(const X: string; var S: TCrsSettings);
(* writes S into Fltr: the published keys always, the guessed ones when
   set or already there; crs: attributes of XMP text in Fltr are updated *)
procedure CrsToDesc(const S: TCrsSettings; Fltr: TPsdDescNode);
function CrsToBytes(const S: TCrsSettings): TBytes;
function CrsFromBytes(const B: TBytes; out S: TCrsSettings): Boolean;
function CrsIsIdentity(const S: TCrsSettings): Boolean;
procedure CrsApply(const S: TCrsSettings; R: TRaster);

(* ---- Lens Correction ---- *)
function LensDefaults: TFx2Values;
procedure LensFromDesc(Fltr: TPsdDescNode; out V: TFx2Values);
procedure LensToDesc(const V: TFx2Values; Fltr: TPsdDescNode);
procedure LensApply(const V: TFx2Values; R: TRaster);

(* ---- Liquify ---- *)
(* the mesh of a Liquify 'Fltr' object as this unit's bytes ('LQM1', i32
   width, i32 height, f32 dx, dy per point); False with Why when it cannot
   be decoded *)
function LiquifyFromDesc(Fltr: TPsdDescNode; out Data: TBytes; out Why: string): Boolean;
(* the same from the raw mesh bytes (marker 'yfqLhseM' inside) *)
function LiquifyDecodeMesh(const Raw: TBytes; out Data: TBytes; out Why: string): Boolean;
function LiquifyMeshBytes(GW, GH: Integer; const DX, DY: array of Single): TBytes;
procedure LiquifyApply(const Data: TBytes; R: TRaster);

(* ---- the shared geometry (Lens Correction, Camera Raw transform) ---- *)
type
  TGeoParams = record
    Distort: Double;       (* -100..100, + removes barrel distortion *)
    Vert, Horiz: Double;   (* -100..100 perspective *)
    AngleDeg: Double;      (* clockwise *)
    Scale: Double;         (* 1 = 100 % *)
    Aspect: Double;        (* -100..100 *)
    OffX, OffY: Double;    (* -100..100, share of half the size *)
    CARed, CABlue: Double; (* -100..100 *)
    VigAmount, VigMid: Double; (* -100..100 (+ lightens the corners), 0..100 *)
    Edge: Integer;         (* 0 transparent, 1 repeat the edge pixels *)
  end;
function GeoNone: TGeoParams;
procedure GeoApply(const G: TGeoParams; R: TRaster);

(* why a filter class is kept with Photoshop's pixels, without the filter's
   name ('' = not one of these); PsDesc: the 'filterFX' item, for the
   details *)
function SmartFx2KeptWhy(const Cls: string; const PsDesc: TBytes): string;

type
  TSurfaceBlurProc = procedure(R: TRaster; Radius, Threshold: Single);
var
  (* Camera Raw's luminance noise reduction: ImgSmartFx's Surface Blur, set
     by ImgSmartFx (no uses of it here, so the unit order stays simple) *)
  Fx2SurfaceBlur: TSurfaceBlurProc = nil;

implementation

uses
  ImgWarp, ImgTransform;

type
  TFArr = array of Single;
  TKeyDef = record
    Id, Xmp: string;
    Def, Lo, Hi: Single;
    Dbl, Known: Boolean;  (* written as 'doub'; the key is in a published log *)
  end;

const
  BandNames: array[0..7] of string = ('Red', 'Orange', 'Yellow', 'Green', 'Aqua', 'Blue', 'Purple', 'Magenta');
  BandIds: array[0..7] of string = ('R', 'O', 'Y', 'G', 'A', 'B', 'P', 'M');
  BandHue: array[0..8] of Single = (0, 30, 60, 120, 180, 240, 270, 300, 360);
  CurveIds: array[0..3] of string = ('Crv ', 'CrvR', 'CrvG', 'CrvB');
  CurveXmp: array[0..3] of string = ('ToneCurvePV2012', 'ToneCurvePV2012Red', 'ToneCurvePV2012Green',
    'ToneCurvePV2012Blue');

var
  Keys: array[0..CrsCount - 1] of TKeyDef;

procedure K(I: Integer; const AId, AXmp: string; ADef, ALo, AHi: Single; ADbl, AKnown: Boolean);
begin
  Keys[I].Id := AId;
  Keys[I].Xmp := AXmp;
  Keys[I].Def := ADef;
  Keys[I].Lo := ALo;
  Keys[I].Hi := AHi;
  Keys[I].Dbl := ADbl;
  Keys[I].Known := AKnown;
end;

procedure BuildKeys;
var
  B: Integer;
begin
  K(crTemp, 'Temp', 'IncrementalTemperature', 0, -100, 100, False, True);
  K(crTint, 'Tint', 'IncrementalTint', 0, -100, 100, False, True);
  K(crExposure, 'Ex12', 'Exposure2012', 0, -5, 5, True, True);
  K(crContrast, 'Cr12', 'Contrast2012', 0, -100, 100, False, True);
  K(crHighlights, 'Hi12', 'Highlights2012', 0, -100, 100, False, True);
  K(crShadows, 'Sh12', 'Shadows2012', 0, -100, 100, False, True);
  K(crWhites, 'Wh12', 'Whites2012', 0, -100, 100, False, True);
  K(crBlacks, 'Bk12', 'Blacks2012', 0, -100, 100, False, True);
  K(crTexture, 'Txtr', 'Texture', 0, -100, 100, False, False);
  K(crClarity, 'Cl12', 'Clarity2012', 0, -100, 100, False, True);
  K(crDehaze, 'Dhze', 'Dehaze', 0, -100, 100, False, True);
  K(crVibrance, 'Vibr', 'Vibrance', 0, -100, 100, False, True);
  K(crSaturation, 'Strt', 'Saturation', 0, -100, 100, False, True);
  K(crSharpen, 'Shrp', 'Sharpness', 0, 0, 150, False, True);
  K(crSharpRadius, 'ShpR', 'SharpenRadius', 1, 0.5, 3, True, True);
  K(crSharpDetail, 'ShpD', 'SharpenDetail', 25, 0, 100, False, True);
  K(crSharpMask, 'ShpM', 'SharpenEdgeMasking', 0, 0, 100, False, True);
  K(crLumNR, 'LNR ', 'LuminanceSmoothing', 0, 0, 100, False, True);
  K(crColorNR, 'CNR ', 'ColorNoiseReduction', 0, 0, 100, False, True);
  K(crLensVig, 'VigA', 'VignetteAmount', 0, -100, 100, False, True);
  K(crVigAmount, 'PCVA', 'PostCropVignetteAmount', 0, -100, 100, False, True);
  K(crVigMid, 'PCVM', 'PostCropVignetteMidpoint', 50, 0, 100, False, False);
  K(crVigRound, 'PCVR', 'PostCropVignetteRoundness', 0, -100, 100, False, False);
  K(crVigFeather, 'PCVF', 'PostCropVignetteFeather', 50, 0, 100, False, False);
  K(crVigHigh, 'PCVH', 'PostCropVignetteHighlightContrast', 0, 0, 100, False, False);
  K(crParShadows, 'PC_S', 'ParametricShadows', 0, -100, 100, False, True);
  K(crParDarks, 'PC_D', 'ParametricDarks', 0, -100, 100, False, True);
  K(crParLights, 'PC_L', 'ParametricLights', 0, -100, 100, False, True);
  K(crParHighlights, 'PC_H', 'ParametricHighlights', 0, -100, 100, False, True);
  K(crParSplit1, 'PC_1', 'ParametricShadowSplit', 25, 10, 70, False, True);
  K(crParSplit2, 'PC_2', 'ParametricMidtoneSplit', 50, 20, 80, False, True);
  K(crParSplit3, 'PC_3', 'ParametricHighlightSplit', 75, 30, 90, False, True);
  for B := 0 to 7 do
  begin
    K(crHue0 + B, 'HA_' + BandIds[B], 'HueAdjustment' + BandNames[B], 0, -100, 100, False, True);
    K(crSat0 + B, 'SA_' + BandIds[B], 'SaturationAdjustment' + BandNames[B], 0, -100, 100, False, True);
    K(crLum0 + B, 'LA_' + BandIds[B], 'LuminanceAdjustment' + BandNames[B], 0, -100, 100, False, True);
  end;
  K(crSTSH, 'STSH', 'SplitToningShadowHue', 0, 0, 360, False, True);
  K(crSTSS, 'STSS', 'SplitToningShadowSaturation', 0, 0, 100, False, True);
  K(crSTHH, 'STHH', 'SplitToningHighlightHue', 0, 0, 360, False, True);
  K(crSTHS, 'STHS', 'SplitToningHighlightSaturation', 0, 0, 100, False, True);
  K(crSTB, 'STB ', 'SplitToningBalance', 0, -100, 100, False, True);
  K(crPerV, 'PerV', 'PerspectiveVertical', 0, -100, 100, False, True);
  K(crPerH, 'PerH', 'PerspectiveHorizontal', 0, -100, 100, False, True);
  K(crPerR, 'PerR', 'PerspectiveRotate', 0, -10, 10, True, True);
  K(crPerS, 'PerS', 'PerspectiveScale', 100, 50, 150, False, True);
  K(crPerA, 'PerA', 'PerspectiveAspect', 0, -100, 100, False, True);
  K(crPerX, 'PerX', 'PerspectiveX', 0, -100, 100, True, True);
  K(crPerY, 'PerY', 'PerspectiveY', 0, -100, 100, True, True);
  K(crGray, 'CtoG', 'ConvertToGrayscale', 0, 0, 1, False, True);
end;

(* ====================================================================== *)
(* small helpers                                                           *)
(* ====================================================================== *)

function NumOf(N: TPsdDescNode; const Key: string; out V: Double): Boolean;
var
  C: TPsdDescNode;
begin
  Result := False;
  V := 0;
  if N = nil then Exit;
  C := N.Find(Key);
  if C = nil then Exit;
  if (C.Typ = 'long') or (C.Typ = 'comp') or (C.Typ = 'bool') then V := C.IntVal
  else if (C.Typ = 'doub') or (C.Typ = 'UntF') then V := C.DblVal
  else if C.Typ = 'TEXT' then
  begin
    if not TryStrToFloat(StringReplace(Trim(C.Str), ',', '.', []), V) then Exit;
  end
  else Exit;
  Result := not IsNan(V) and not IsInfinite(V);
end;

function ParseNum(const S: string; out V: Double): Boolean;
var
  T: string;
  Code: Integer;
begin
  T := Trim(S);
  if (T <> '') and (T[1] = '+') then Delete(T, 1, 1);
  T := StringReplace(T, ',', '.', []);
  if SameText(T, 'True') then T := '1'
  else if SameText(T, 'False') then T := '0';
  Val(T, V, Code);
  Result := (Code = 0) and not IsNan(V) and not IsInfinite(V);
end;

function Clamp01(V: Single): Single;
begin
  if V < 0 then Result := 0 else if V > 1 then Result := 1 else Result := V;
end;

function SmoothStep(E0, E1, X: Single): Single;
var
  T: Single;
begin
  if E1 <= E0 then
  begin
    if X >= E1 then Result := 1 else Result := 0;
    Exit;
  end;
  T := Clamp01((X - E0) / (E1 - E0));
  Result := T * T * (3 - 2 * T);
end;

var
  GLin: array[0..255] of Single;

function ToLin(V: Single): Single;
begin
  if V <= 0.04045 then Result := V / 12.92 else Result := Power((V + 0.055) / 1.055, 2.4);
end;

function ToSrgb(V: Single): Single;
begin
  if V <= 0 then Result := 0
  else if V <= 0.0031308 then Result := V * 12.92
  else Result := 1.055 * Power(V, 1 / 2.4) - 0.055;
end;

(* separable blur of a plane: three box passes (close to a Gaussian of
   sigma), edges repeated *)
procedure BlurPlane(var P: TFArr; W, H: Integer; Sigma: Single);
var
  Rd, Pass, X, Y, I, N, L: Integer;
  T: TFArr;
  S, Inv: Double;
begin
  if (W <= 0) or (H <= 0) or (Sigma < 0.3) then Exit;
  Rd := Max(1, Round(Sqrt(4 * Sigma * Sigma + 1) / 2));
  Inv := 1 / (2 * Rd + 1);
  N := Max(W, H);
  SetLength(T, N);
  for Pass := 1 to 3 do
  begin
    for Y := 0 to H - 1 do
    begin
      L := Y * W;
      S := 0;
      for I := -Rd to Rd do S := S + P[L + EnsureRange(I, 0, W - 1)];
      for X := 0 to W - 1 do
      begin
        T[X] := S * Inv;
        S := S + P[L + Min(W - 1, X + Rd + 1)] - P[L + Max(0, X - Rd)];
      end;
      for X := 0 to W - 1 do P[L + X] := T[X];
    end;
    for X := 0 to W - 1 do
    begin
      S := 0;
      for I := -Rd to Rd do S := S + P[EnsureRange(I, 0, H - 1) * W + X];
      for Y := 0 to H - 1 do
      begin
        T[Y] := S * Inv;
        S := S + P[Min(H - 1, Y + Rd + 1) * W + X] - P[Max(0, Y - Rd) * W + X];
      end;
      for Y := 0 to H - 1 do P[Y * W + X] := T[Y];
    end;
  end;
end;

(* ---- HSL ---- *)

procedure RgbToHsl(R, G, B: Single; out H, S, L: Single);
var
  Mx, Mn, D: Single;
begin
  Mx := Max(R, Max(G, B));
  Mn := Min(R, Min(G, B));
  L := (Mx + Mn) / 2;
  D := Mx - Mn;
  if D < 1E-6 then
  begin
    H := 0;
    S := 0;
    Exit;
  end;
  if L < 0.5 then S := D / (Mx + Mn) else S := D / Max(1E-6, 2 - Mx - Mn);
  if Mx = R then H := (G - B) / D
  else if Mx = G then H := 2 + (B - R) / D
  else H := 4 + (R - G) / D;
  H := H * 60;
  if H < 0 then H := H + 360;
end;

function HueC(P, Q, T: Single): Single;
begin
  if T < 0 then T := T + 1;
  if T > 1 then T := T - 1;
  if T < 1 / 6 then Result := P + (Q - P) * 6 * T
  else if T < 1 / 2 then Result := Q
  else if T < 2 / 3 then Result := P + (Q - P) * (2 / 3 - T) * 6
  else Result := P;
end;

procedure HslToRgb(H, S, L: Single; out R, G, B: Single);
var
  P, Q, Hh: Single;
begin
  if S <= 0 then
  begin
    R := L; G := L; B := L;
    Exit;
  end;
  if L < 0.5 then Q := L * (1 + S) else Q := L + S - L * S;
  P := 2 * L - Q;
  Hh := H / 360;
  R := HueC(P, Q, Hh + 1 / 3);
  G := HueC(P, Q, Hh);
  B := HueC(P, Q, Hh - 1 / 3);
end;

function Luma(R, G, B: Single): Single;
begin
  Result := 0.2126 * R + 0.7152 * G + 0.0722 * B;
end;

(* ---- curves: monotone cubic (Fritsch-Carlson) through the points ---- *)

type
  TLut = array[0..4095] of Single;

procedure CurveLut(const C: TCrsCurve; out L: TLut);
var
  N, I, J: Integer;
  Xs, Ys, M, D: array of Double;
  X, T, H, A, B: Double;
begin
  N := Length(C) div 2;
  if N < 2 then
  begin
    for I := 0 to High(L) do L[I] := I / High(L);
    Exit;
  end;
  SetLength(Xs, N);
  SetLength(Ys, N);
  for I := 0 to N - 1 do
  begin
    Xs[I] := EnsureRange(C[2 * I], 0, 255) / 255;
    Ys[I] := EnsureRange(C[2 * I + 1], 0, 255) / 255;
  end;
  (* sorted by x, duplicates dropped *)
  for I := 1 to N - 1 do
    for J := I downto 1 do
      if Xs[J] < Xs[J - 1] then
      begin
        X := Xs[J]; Xs[J] := Xs[J - 1]; Xs[J - 1] := X;
        X := Ys[J]; Ys[J] := Ys[J - 1]; Ys[J - 1] := X;
      end;
  J := 1;
  for I := 1 to N - 1 do
    if Xs[I] > Xs[J - 1] + 1E-6 then
    begin
      Xs[J] := Xs[I];
      Ys[J] := Ys[I];
      Inc(J);
    end;
  N := J;
  if N < 2 then
  begin
    for I := 0 to High(L) do L[I] := Ys[0];
    Exit;
  end;
  SetLength(D, N - 1);
  SetLength(M, N);
  for I := 0 to N - 2 do D[I] := (Ys[I + 1] - Ys[I]) / (Xs[I + 1] - Xs[I]);
  M[0] := D[0];
  M[N - 1] := D[N - 2];
  for I := 1 to N - 2 do
    if D[I - 1] * D[I] <= 0 then M[I] := 0 else M[I] := (D[I - 1] + D[I]) / 2;
  for I := 0 to N - 2 do
    if Abs(D[I]) < 1E-12 then
    begin
      M[I] := 0;
      M[I + 1] := 0;
    end
    else
    begin
      A := M[I] / D[I];
      B := M[I + 1] / D[I];
      T := A * A + B * B;
      if T > 9 then
      begin
        T := 3 / Sqrt(T);
        M[I] := T * A * D[I];
        M[I + 1] := T * B * D[I];
      end;
    end;
  J := 0;
  for I := 0 to High(L) do
  begin
    X := I / High(L);
    if X <= Xs[0] then L[I] := Ys[0]
    else if X >= Xs[N - 1] then L[I] := Ys[N - 1]
    else
    begin
      while (J < N - 2) and (X > Xs[J + 1]) do Inc(J);
      H := Xs[J + 1] - Xs[J];
      T := (X - Xs[J]) / H;
      L[I] := Clamp01((2 * T * T * T - 3 * T * T + 1) * Ys[J] + (T * T * T - 2 * T * T + T) * H * M[J] +
        (-2 * T * T * T + 3 * T * T) * Ys[J + 1] + (T * T * T - T * T) * H * M[J + 1]);
    end;
  end;
end;

function CurveIsStraight(const C: TCrsCurve): Boolean;
var
  I: Integer;
begin
  Result := True;
  for I := 0 to Length(C) div 2 - 1 do
    if C[2 * I] <> C[2 * I + 1] then Exit(False);
end;

function LutAt(const L: TLut; V: Single): Single;
var
  F: Single;
  I: Integer;
begin
  if V <= 0 then Exit(L[0]);
  if V >= 1 then Exit(L[High(L)]);
  F := V * High(L);
  I := Trunc(F);
  F := F - I;
  Result := L[I] + (L[I + 1] - L[I]) * F;
end;

(* ====================================================================== *)
(* Camera Raw settings                                                     *)
(* ====================================================================== *)

function CrsDefaults: TCrsSettings;
var
  I: Integer;
begin
  for I := 0 to CrsCount - 1 do Result.V[I] := Keys[I].Def;
  for I := 0 to 3 do Result.Curve[I] := nil;
end;

function CrsName(K: Integer): string;
begin
  case K of
    crTemp: Result := 'Temperature';
    crTint: Result := 'Tint';
    crExposure: Result := 'Exposure';
    crContrast: Result := 'Contrast';
    crHighlights: Result := 'Highlights';
    crShadows: Result := 'Shadows';
    crWhites: Result := 'Whites';
    crBlacks: Result := 'Blacks';
    crTexture: Result := 'Texture';
    crClarity: Result := 'Clarity';
    crDehaze: Result := 'Dehaze';
    crVibrance: Result := 'Vibrance';
    crSaturation: Result := 'Saturation';
    crSharpen: Result := 'Sharpening';
  else
    if (K >= 0) and (K < CrsCount) then Result := Keys[K].Xmp else Result := '';
  end;
end;

procedure CrsRange(K: Integer; out Lo, Hi: Single);
begin
  Lo := 0;
  Hi := 100;
  if (K >= 0) and (K < CrsCount) then
  begin
    Lo := Keys[K].Lo;
    Hi := Keys[K].Hi;
  end;
end;

function FindXmpName(const N: string): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to CrsCount - 1 do
    if Keys[I].Xmp = N then Exit(I);
end;

(* "x, y" items of an rdf:Seq between P and E *)
function ParseXmpCurve(const X: string; P, E: Integer): TCrsCurve;
var
  A, B, C: Integer;
  Item, SX, SY: string;
  VX, VY: Double;
begin
  Result := nil;
  while True do
  begin
    A := Pos('<rdf:li', Copy(X, P, E - P));
    if A = 0 then Break;
    A := P + A - 1;
    B := A;
    while (B < E) and (X[B] <> '>') do Inc(B);
    C := B;
    while (C < E) and (X[C] <> '<') do Inc(C);
    Item := Copy(X, B + 1, C - B - 1);
    P := C + 1;
    A := Pos(',', Item);
    if A = 0 then Continue;
    SX := Copy(Item, 1, A - 1);
    SY := Copy(Item, A + 1, MaxInt);
    if ParseNum(SX, VX) and ParseNum(SY, VY) then
    begin
      SetLength(Result, Length(Result) + 2);
      Result[High(Result) - 1] := EnsureRange(Round(VX), 0, 255);
      Result[High(Result)] := EnsureRange(Round(VY), 0, 255);
    end;
  end;
end;

procedure CrsFromXmp(const X: string; var S: TCrsSettings);
var
  P, Q, E, I, C, L: Integer;
  Name, Val_, EndTag: string;
  V: Double;
begin
  L := Length(X);
  P := 1;
  while P <= L do
  begin
    Q := Pos('crs:', Copy(X, P, L - P + 1));
    if Q = 0 then Break;
    P := P + Q - 1 + 4;
    (* an end tag '</crs:...' is skipped *)
    if (P - 5 >= 1) and (X[P - 5] = '/') then Continue;
    Q := P;
    while (Q <= L) and CharInSet(X[Q], ['A'..'Z', 'a'..'z', '0'..'9']) do Inc(Q);
    Name := Copy(X, P, Q - P);
    if Name = '' then Continue;
    I := FindXmpName(Name);
    C := -1;
    for E := 0 to 3 do
      if CurveXmp[E] = Name then C := E;
    if (Q + 1 <= L) and (X[Q] = '=') and (X[Q + 1] = '"') then
    begin
      E := Q + 2;
      while (E <= L) and (X[E] <> '"') do Inc(E);
      Val_ := Copy(X, Q + 2, E - Q - 2);
      if (I >= 0) and ParseNum(Val_, V) then S.V[I] := EnsureRange(V, Keys[I].Lo, Keys[I].Hi);
      P := E + 1;
    end
    else if (Q <= L) and (X[Q] = '>') then
    begin
      EndTag := '</crs:' + Name + '>';
      E := Pos(EndTag, Copy(X, Q, L - Q + 1));
      if E = 0 then Continue;
      E := Q + E - 1;
      if C >= 0 then S.Curve[C] := ParseXmpCurve(X, Q, E)
      else if (I >= 0) and ParseNum(Copy(X, Q + 1, E - Q - 1), V) then
        S.V[I] := EnsureRange(V, Keys[I].Lo, Keys[I].Hi);
      P := E + Length(EndTag);
    end;
  end;
end;

(* XMP text anywhere in N: TEXT and raw data members holding 'crs:' *)
procedure FindXmp(N: TPsdDescNode; var List: TStringList);
var
  I: Integer;
  T: string;
begin
  if N = nil then Exit;
  if N.Typ = 'TEXT' then
  begin
    if Pos('crs:', N.Str) > 0 then List.Add(N.Str);
  end
  else if ((N.Typ = 'tdta') or (N.Typ = 'alis')) and (Length(N.Raw) > 8) then
  begin
    SetLength(T, Length(N.Raw));
    for I := 0 to High(N.Raw) do T[I + 1] := Chr(N.Raw[I]);
    if Pos('crs:', T) > 0 then List.Add(T);
  end;
  for I := 0 to N.Count - 1 do FindXmp(N[I], List);
end;

procedure CrsFromDesc(Fltr: TPsdDescNode; out S: TCrsSettings);
var
  I, J: Integer;
  V: Double;
  L: TStringList;
  C: TPsdDescNode;
begin
  S := CrsDefaults;
  if Fltr = nil then Exit;
  L := TStringList.Create;
  try
    FindXmp(Fltr, L);
    for I := 0 to L.Count - 1 do CrsFromXmp(L[I], S);
  finally
    L.Free;
  end;
  for I := 0 to CrsCount - 1 do
    if NumOf(Fltr, Keys[I].Id, V) then S.V[I] := EnsureRange(V, Keys[I].Lo, Keys[I].Hi);
  for I := 0 to 3 do
  begin
    C := Fltr.Find(CurveIds[I]);
    if (C <> nil) and (C.Typ = 'VlLs') and (C.Count >= 4) then
    begin
      SetLength(S.Curve[I], (C.Count div 2) * 2);
      for J := 0 to High(S.Curve[I]) do
      begin
        if (C[J].Typ = 'doub') or (C[J].Typ = 'UntF') then V := C[J].DblVal else V := C[J].IntVal;
        S.Curve[I][J] := EnsureRange(Round(V), 0, 255);
      end;
    end;
  end;
end;

function FmtNum(V: Double; Dbl: Boolean): string;
begin
  if Dbl then
  begin
    Result := StringReplace(FormatFloat('0.00', V), ',', '.', []);
    if V > 0 then Result := '+' + Result;
  end
  else
  begin
    Result := IntToStr(Round(V));
    if Round(V) > 0 then Result := '+' + Result;
  end;
end;

(* updates the crs: attributes XMP text holds *)
function CrsUpdateXmp(const X: string; const S: TCrsSettings): string;
var
  I, P, E: Integer;
  Tag: string;
begin
  Result := X;
  for I := 0 to CrsCount - 1 do
  begin
    Tag := 'crs:' + Keys[I].Xmp + '="';
    P := Pos(Tag, Result);
    if P = 0 then Continue;
    P := P + Length(Tag);
    E := P;
    while (E <= Length(Result)) and (Result[E] <> '"') do Inc(E);
    if I = crGray then
    begin
      if S.V[I] >= 0.5 then Result := Copy(Result, 1, P - 1) + 'True' + Copy(Result, E, MaxInt)
      else Result := Copy(Result, 1, P - 1) + 'False' + Copy(Result, E, MaxInt);
    end
    else
      Result := Copy(Result, 1, P - 1) + FmtNum(S.V[I], Keys[I].Dbl or (I = crExposure)) + Copy(Result, E, MaxInt);
  end;
end;

procedure UpdateXmpIn(N: TPsdDescNode; const S: TCrsSettings);
var
  I: Integer;
  T: string;
begin
  if N = nil then Exit;
  if (N.Typ = 'TEXT') and (Pos('crs:', N.Str) > 0) then N.Str := CrsUpdateXmp(N.Str, S)
  else if (N.Typ = 'tdta') and (Length(N.Raw) > 8) then
  begin
    SetLength(T, Length(N.Raw));
    for I := 0 to High(N.Raw) do T[I + 1] := Chr(N.Raw[I]);
    if Pos('crs:', T) > 0 then
    begin
      T := CrsUpdateXmp(T, S);
      SetLength(N.Raw, Length(T));
      for I := 1 to Length(T) do N.Raw[I - 1] := Ord(T[I]) and $FF;
    end;
  end;
  for I := 0 to N.Count - 1 do UpdateXmpIn(N[I], S);
end;

procedure CrsToDesc(const S: TCrsSettings; Fltr: TPsdDescNode);
var
  I, J: Integer;
  L, N: TPsdDescNode;
  C: TCrsCurve;
begin
  if Fltr = nil then Exit;
  if Fltr.Find('CMod') = nil then Fltr.SetStr('CMod', 'Filter');
  for I := 0 to CrsCount - 1 do
  begin
    if not Keys[I].Known and (Fltr.Find(Keys[I].Id) = nil) and (Abs(S.V[I] - Keys[I].Def) < 1E-6) then Continue;
    if I = crGray then Fltr.SetBool(Keys[I].Id, S.V[I] >= 0.5)
    else if Keys[I].Dbl then Fltr.SetDbl(Keys[I].Id, S.V[I])
    else Fltr.SetInt(Keys[I].Id, Round(S.V[I]));
  end;
  for I := 0 to 3 do
  begin
    C := S.Curve[I];
    if Length(C) < 4 then
    begin
      SetLength(C, 4);
      C[0] := 0; C[1] := 0; C[2] := 255; C[3] := 255;
    end;
    L := TPsdDescNode.Create(CurveIds[I], 'VlLs');
    for J := 0 to High(C) do
    begin
      N := TPsdDescNode.Create('', 'long');
      N.IntVal := C[J];
      L.Add(N);
    end;
    J := Fltr.IndexOf(CurveIds[I]);
    if J >= 0 then
    begin
      Fltr.Delete(J);
      Fltr.Insert(J, L);
    end
    else
      Fltr.Add(L);
  end;
  UpdateXmpIn(Fltr, S);
end;

const
  CrsMagic = 'CRS1';

function CrsToBytes(const S: TCrsSettings): TBytes;
var
  M: TMemoryStream;
  I, J, N: Integer;
  F: Single;
  A: AnsiString;
begin
  M := TMemoryStream.Create;
  try
    A := CrsMagic;
    M.WriteBuffer(A[1], 4);
    N := CrsCount;
    M.WriteBuffer(N, 4);
    for I := 0 to CrsCount - 1 do
    begin
      F := S.V[I];
      M.WriteBuffer(F, 4);
    end;
    for I := 0 to 3 do
    begin
      N := Length(S.Curve[I]);
      M.WriteBuffer(N, 4);
      for J := 0 to N - 1 do
      begin
        N := S.Curve[I][J];
        M.WriteBuffer(N, 4);
      end;
    end;
    SetLength(Result, M.Size);
    if M.Size > 0 then Move(M.Memory^, Result[0], M.Size);
  finally
    M.Free;
  end;
end;

function CrsFromBytes(const B: TBytes; out S: TCrsSettings): Boolean;
var
  P, I, J, N, C: Integer;
  F: Single;

  function Rd32: Integer;
  var
    V: Integer;
  begin
    V := 0;
    if P + 4 <= Length(B) then Move(B[P], V, 4);
    Inc(P, 4);
    Rd32 := V;
  end;

begin
  S := CrsDefaults;
  Result := False;
  if (Length(B) < 8) or (Chr(B[0]) + Chr(B[1]) + Chr(B[2]) + Chr(B[3]) <> CrsMagic) then Exit;
  P := 4;
  N := Rd32;
  if (N < 0) or (P + 4 * N > Length(B)) then Exit;
  for I := 0 to N - 1 do
  begin
    Move(B[P], F, 4);
    Inc(P, 4);
    if (I < CrsCount) and not IsNan(F) then S.V[I] := F;
  end;
  for I := 0 to 3 do
  begin
    C := Rd32;
    if (C < 0) or (C > 4096) or (P + 4 * C > Length(B)) then Exit;
    SetLength(S.Curve[I], C);
    for J := 0 to C - 1 do S.Curve[I][J] := Rd32;
  end;
  Result := True;
end;

function CrsIsIdentity(const S: TCrsSettings): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to CrsCount - 1 do
    if Abs(S.V[I] - Keys[I].Def) > 1E-6 then
    begin
      (* splits and sharpen / vignette details alone change nothing *)
      if (I in [crParSplit1, crParSplit2, crParSplit3, crSharpRadius, crSharpDetail, crSharpMask,
        crVigMid, crVigRound, crVigFeather, crVigHigh, crSTSH, crSTHH, crSTB]) then Continue;
      Exit;
    end;
  for I := 0 to 3 do
    if not CurveIsStraight(S.Curve[I]) then Exit;
  Result := True;
end;

(* ====================================================================== *)
(* geometry                                                                *)
(* ====================================================================== *)

function GeoNone: TGeoParams;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.Scale := 1;
  Result.VigMid := 50;
end;

function GeoIsNone(const G: TGeoParams): Boolean;
begin
  Result := (G.Distort = 0) and (G.Vert = 0) and (G.Horiz = 0) and (G.AngleDeg = 0) and
    (Abs(G.Scale - 1) < 1E-9) and (G.Aspect = 0) and (G.OffX = 0) and (G.OffY = 0) and
    (G.CARed = 0) and (G.CABlue = 0) and (G.VigAmount = 0);
end;

type
  TPlane4 = record
    W, H: Integer;
    D: TFArr; (* premultiplied R, G, B, A in 0..1 *)
  end;

function ToPlane4(R: TRaster): TPlane4;
var
  I: Integer;
  P: PPixel;
  A: Single;
begin
  Result.W := R.Width;
  Result.H := R.Height;
  SetLength(Result.D, 4 * R.Width * R.Height);
  if R.Width * R.Height = 0 then Exit;
  P := R.PixelPtr(0, 0);
  for I := 0 to R.Width * R.Height - 1 do
  begin
    A := P^.A / 255;
    Result.D[4 * I] := P^.R / 255 * A;
    Result.D[4 * I + 1] := P^.G / 255 * A;
    Result.D[4 * I + 2] := P^.B / 255 * A;
    Result.D[4 * I + 3] := A;
    Inc(P);
  end;
end;

(* channel Ch of the plane at (X, Y) (pixel centres at integers), bilinear *)
function SampleCh(const Pl: TPlane4; X, Y: Double; Ch, Edge: Integer): Single;
var
  X0, Y0, XI, YI, I, J: Integer;
  FX, FY, Wt: Double;
  S: Double;
begin
  S := 0;
  X0 := Floor(X);
  Y0 := Floor(Y);
  FX := X - X0;
  FY := Y - Y0;
  for J := 0 to 1 do
    for I := 0 to 1 do
    begin
      if I = 0 then Wt := 1 - FX else Wt := FX;
      if J = 0 then Wt := Wt * (1 - FY) else Wt := Wt * FY;
      if Wt <= 0 then Continue;
      XI := X0 + I;
      YI := Y0 + J;
      if (XI < 0) or (YI < 0) or (XI >= Pl.W) or (YI >= Pl.H) then
      begin
        if Edge = 0 then Continue;
        XI := EnsureRange(XI, 0, Pl.W - 1);
        YI := EnsureRange(YI, 0, Pl.H - 1);
      end;
      S := S + Wt * Pl.D[4 * (YI * Pl.W + XI) + Ch];
    end;
  Result := S;
end;

procedure GeoApply(const G: TGeoParams; R: TRaster);
var
  Pl: TPlane4;
  W, H, X, Y, Ch: Integer;
  Cx, Cy, Rn, F, CosA, SinA, Sv, Cv, Sh, Chh, Kd, U, V, Ux, Uy, Uz, Tx, Ty, Tz, Rr, Fac, Fx, Fy: Double;
  Gain, R0, SX, SY, Sc: Double;
  C: array[0..3] of Single;
  P: PPixel;
  Inside: Boolean;
begin
  if (R.Width = 0) or (R.Height = 0) or GeoIsNone(G) then Exit;
  W := R.Width;
  H := R.Height;
  Pl := ToPlane4(R);
  Cx := W / 2;
  Cy := H / 2;
  Rn := 0.5 * Sqrt(Sqr(W) + Sqr(H));
  F := 1.2; (* focal length in half-diagonals (about a 80 degree diagonal view) *)
  CosA := Cos(G.AngleDeg * Pi / 180);
  SinA := Sin(G.AngleDeg * Pi / 180);
  Sv := Sin(G.Vert / 100 * 25 * Pi / 180);
  Cv := Cos(G.Vert / 100 * 25 * Pi / 180);
  Sh := Sin(G.Horiz / 100 * 25 * Pi / 180);
  Chh := Cos(G.Horiz / 100 * 25 * Pi / 180);
  Kd := G.Distort / 100 * 0.25;
  Fx := Power(2, G.Aspect / 200);
  Fy := 1 / Fx;
  Sc := Max(0.01, G.Scale);
  R0 := EnsureRange(G.VigMid, 0, 100) / 100 * 0.9;
  for Y := 0 to H - 1 do
  begin
    P := R.PixelPtr(0, Y);
    for X := 0 to W - 1 do
    begin
      (* output -> picture plane *)
      U := (X + 0.5 - Cx - G.OffX / 100 * Cx) / Sc / Fx;
      V := (Y + 0.5 - Cy - G.OffY / 100 * Cy) / Sc / Fy;
      Tx := U * CosA + V * SinA;
      Ty := -U * SinA + V * CosA;
      U := Tx / Rn;
      V := Ty / Rn;
      Inside := True;
      if (G.Vert <> 0) or (G.Horiz <> 0) then
      begin
        (* the inverse of a rotation about x (vertical) then y (horizontal) *)
        Ux := U;
        Uy := V;
        Uz := F;
        Tx := Ux * Chh - Uz * Sh;
        Tz := Ux * Sh + Uz * Chh;
        Ty := Uy * Cv + Tz * Sv;
        Tz := -Uy * Sv + Tz * Cv;
        if Tz <= 0.05 then Inside := False
        else
        begin
          U := F * Tx / Tz;
          V := F * Ty / Tz;
        end;
      end;
      if not Inside then
      begin
        P^ := MakePixel(0, 0, 0, 0);
        Inc(P);
        Continue;
      end;
      Rr := U * U + V * V;
      Fac := 1 - Kd * Rr;
      U := U * Fac;
      V := V * Fac;
      for Ch := 0 to 3 do
      begin
        Fac := 1;
        if Ch = 0 then Fac := 1 + G.CARed / 100 * 0.004
        else if Ch = 2 then Fac := 1 + G.CABlue / 100 * 0.004;
        SX := U * Fac * Rn + Cx - 0.5;
        SY := V * Fac * Rn + Cy - 0.5;
        C[Ch] := SampleCh(Pl, SX, SY, Ch, G.Edge);
      end;
      if G.VigAmount <> 0 then
      begin
        Gain := SmoothStep(R0, 1.0, Sqrt(U * U + V * V));
        Gain := Gain * G.VigAmount / 100;
        for Ch := 0 to 2 do
          if Gain > 0 then C[Ch] := C[Ch] + (C[3] - C[Ch]) * Gain * 0.6
          else C[Ch] := C[Ch] * (1 + Gain * 0.8);
      end;
      if C[3] <= 0.5 / 255 then P^ := MakePixel(0, 0, 0, 0)
      else
        P^ := MakePixel(ClampF255(C[0] / C[3] * 255), ClampF255(C[1] / C[3] * 255),
          ClampF255(C[2] / C[3] * 255), ClampF255(C[3] * 255));
      Inc(P);
    end;
  end;
end;

(* ====================================================================== *)
(* Camera Raw drawing                                                      *)
(* ====================================================================== *)

procedure ParametricLut(const S: TCrsSettings; var L: TLut);
var
  I: Integer;
  X, S1, S2, S3, D: Double;

  function Bump(X, A, B: Double): Double;
  var
    T: Double;
  begin
    (* a smooth bump over [A - w, B + w], 1 in the middle of [A, B] *)
    if B <= A then
    begin
      Bump := 0;
      Exit;
    end;
    T := (X - (A - (B - A) * 0.5)) / ((B - A) * 2);
    if (T <= 0) or (T >= 1) then Bump := 0 else Bump := Sqr(Sin(T * Pi));
  end;

begin
  S1 := S.V[crParSplit1] / 100;
  S2 := S.V[crParSplit2] / 100;
  S3 := S.V[crParSplit3] / 100;
  for I := 0 to High(L) do
  begin
    X := L[I];
    D := S.V[crParShadows] / 100 * Bump(X, 0, S1) + S.V[crParDarks] / 100 * Bump(X, S1, S2) +
      S.V[crParLights] / 100 * Bump(X, S2, S3) + S.V[crParHighlights] / 100 * Bump(X, S3, 1);
    (* the end points stay *)
    L[I] := Clamp01(X + D * 0.2 * Min(1, Min(X, 1 - X) * 8));
  end;
end;

procedure CrsApply(const S: TCrsSettings; R: TRaster);
var
  W, H, N, I, Bd, Ch: Integer;
  Rc, Gc, Bc, Al, Lp, Lb, Det, Det2, Dark: TFArr;
  P: PPixel;
  G: TGeoParams;
  Gr, Gg, Gb, Norm, E, Cn, Y, Y2, Ws, Wh, Bmp, Hh, Ss, Ll, T, Dh, Hs, Sa, La, Am, Sig: Double;
  Tone, Post: TLut;
  ChL: array[0..2] of TLut;
  HasCh: array[0..2] of Boolean;
  AnyHsl, AnyLocal: Boolean;
  Cr, Cg, Cb, TR, TG, TB: Single;
  Hf, Sf, Lf, Tf: Single;
  T2: TRaster;
  Q: PPixel;
begin
  if (R.Width = 0) or (R.Height = 0) or CrsIsIdentity(S) then Exit;
  (* transform first (Camera Raw's geometry comes before the tone) *)
  G := GeoNone;
  G.Vert := S.V[crPerV];
  G.Horiz := S.V[crPerH];
  G.AngleDeg := S.V[crPerR];
  G.Scale := S.V[crPerS] / 100;
  G.Aspect := S.V[crPerA];
  G.OffX := S.V[crPerX];
  G.OffY := S.V[crPerY];
  G.Edge := 0;
  GeoApply(G, R);
  W := R.Width;
  H := R.Height;
  N := W * H;
  SetLength(Rc, N);
  SetLength(Gc, N);
  SetLength(Bc, N);
  SetLength(Al, N);
  P := R.PixelPtr(0, 0);
  for I := 0 to N - 1 do
  begin
    Rc[I] := P^.R / 255;
    Gc[I] := P^.G / 255;
    Bc[I] := P^.B / 255;
    Al[I] := P^.A;
    Inc(P);
  end;
  (* white balance and exposure in linear light *)
  if (S.V[crTemp] <> 0) or (S.V[crTint] <> 0) or (S.V[crExposure] <> 0) then
  begin
    Gr := Power(2, 0.4 * S.V[crTemp] / 100);
    Gb := Power(2, -0.4 * S.V[crTemp] / 100);
    Gg := Power(2, -0.3 * S.V[crTint] / 100);
    Norm := Luma(Gr, Gg, Gb);
    E := Power(2, S.V[crExposure]) / Norm;
    for I := 0 to N - 1 do
    begin
      Rc[I] := Clamp01(ToSrgb(GLin[Round(Rc[I] * 255)] * Gr * E));
      Gc[I] := Clamp01(ToSrgb(GLin[Round(Gc[I] * 255)] * Gg * E));
      Bc[I] := Clamp01(ToSrgb(GLin[Round(Bc[I] * 255)] * Gb * E));
    end;
  end;
  (* contrast: an S curve about the middle *)
  if S.V[crContrast] <> 0 then
  begin
    Cn := S.V[crContrast] / 100;
    for I := 0 to High(Tone) do
    begin
      T := I / High(Tone);
      Tone[I] := Clamp01(T - Cn * 0.5 * Sin(2 * Pi * T) / (2 * Pi));
    end;
    for I := 0 to N - 1 do
    begin
      Rc[I] := LutAt(Tone, Rc[I]);
      Gc[I] := LutAt(Tone, Gc[I]);
      Bc[I] := LutAt(Tone, Bc[I]);
    end;
  end;
  (* highlights / shadows, clarity, texture: luminance with local masks *)
  AnyLocal := (S.V[crHighlights] <> 0) or (S.V[crShadows] <> 0) or (S.V[crClarity] <> 0) or
    (S.V[crTexture] <> 0);
  if AnyLocal then
  begin
    SetLength(Lp, N);
    for I := 0 to N - 1 do Lp[I] := Luma(Rc[I], Gc[I], Bc[I]);
    Lb := Copy(Lp);
    BlurPlane(Lb, W, H, Max(1.5, Min(W, H) / 60));
    if S.V[crClarity] <> 0 then
    begin
      Det := Copy(Lp);
      BlurPlane(Det, W, H, Max(2, Min(W, H) / 40));
    end;
    if S.V[crTexture] <> 0 then
    begin
      Det2 := Copy(Lp);
      BlurPlane(Det2, W, H, 2);
    end;
    for I := 0 to N - 1 do
    begin
      Y := Lp[I];
      Y2 := Y;
      if (S.V[crHighlights] <> 0) or (S.V[crShadows] <> 0) then
      begin
        T := 0.5 * Y + 0.5 * Lb[I];
        Ws := Sqr(1 - T);
        Wh := Sqr(T);
        Bmp := 4 * Y * (1 - Y);
        Y2 := Y2 + 0.4 * (S.V[crShadows] / 100 * Ws + S.V[crHighlights] / 100 * Wh) * Bmp;
      end;
      if S.V[crClarity] <> 0 then
        Y2 := Y2 + S.V[crClarity] / 100 * 0.6 * (Y - Det[I]) * (1 - Sqr(2 * Y - 1));
      if S.V[crTexture] <> 0 then
        Y2 := Y2 + S.V[crTexture] / 100 * 0.8 * (Y - Det2[I]);
      Y2 := Clamp01(Y2);
      if Y > 1E-4 then
      begin
        T := Y2 / Y;
        Rc[I] := Clamp01(Rc[I] * T);
        Gc[I] := Clamp01(Gc[I] * T);
        Bc[I] := Clamp01(Bc[I] * T);
      end
      else
      begin
        Rc[I] := Clamp01(Rc[I] + Y2 - Y);
        Gc[I] := Clamp01(Gc[I] + Y2 - Y);
        Bc[I] := Clamp01(Bc[I] + Y2 - Y);
      end;
    end;
  end;
  (* whites / blacks, parametric curve, point curve (master) *)
  for I := 0 to High(Post) do Post[I] := I / High(Post);
  if (S.V[crWhites] <> 0) or (S.V[crBlacks] <> 0) then
    for I := 0 to High(Post) do
    begin
      T := Post[I];
      Post[I] := Clamp01(T + S.V[crWhites] / 100 * 0.25 * Power(T, 3) * (1 - 0.5 * T) * 2 +
        S.V[crBlacks] / 100 * 0.2 * Power(1 - T, 3));
    end;
  if (S.V[crParShadows] <> 0) or (S.V[crParDarks] <> 0) or (S.V[crParLights] <> 0) or
    (S.V[crParHighlights] <> 0) then ParametricLut(S, Post);
  if not CurveIsStraight(S.Curve[0]) then
  begin
    CurveLut(S.Curve[0], Tone);
    for I := 0 to High(Post) do Post[I] := LutAt(Tone, Post[I]);
  end;
  for Ch := 0 to 2 do
  begin
    HasCh[Ch] := not CurveIsStraight(S.Curve[Ch + 1]);
    if HasCh[Ch] then CurveLut(S.Curve[Ch + 1], ChL[Ch]);
  end;
  for I := 0 to N - 1 do
  begin
    Rc[I] := LutAt(Post, Rc[I]);
    Gc[I] := LutAt(Post, Gc[I]);
    Bc[I] := LutAt(Post, Bc[I]);
    if HasCh[0] then Rc[I] := LutAt(ChL[0], Rc[I]);
    if HasCh[1] then Gc[I] := LutAt(ChL[1], Gc[I]);
    if HasCh[2] then Bc[I] := LutAt(ChL[2], Bc[I]);
  end;
  (* dehaze: the dark channel, blurred, as the haze *)
  if S.V[crDehaze] <> 0 then
  begin
    SetLength(Dark, N);
    for I := 0 to N - 1 do Dark[I] := Min(Rc[I], Min(Gc[I], Bc[I]));
    BlurPlane(Dark, W, H, Max(2, Min(W, H) / 50));
    Dh := S.V[crDehaze] / 100;
    for I := 0 to N - 1 do
      if Dh > 0 then
      begin
        T := Max(0.15, 1 - 0.85 * Dh * Dark[I]);
        Rc[I] := Clamp01((Rc[I] - (1 - T)) / T);
        Gc[I] := Clamp01((Gc[I] - (1 - T)) / T);
        Bc[I] := Clamp01((Bc[I] - (1 - T)) / T);
      end
      else
      begin
        T := -0.6 * Dh;
        Rc[I] := Rc[I] * (1 - T) + T * 0.85;
        Gc[I] := Gc[I] * (1 - T) + T * 0.85;
        Bc[I] := Bc[I] * (1 - T) + T * 0.85;
      end;
  end;
  (* colour: HSL mixer, split toning, vibrance / saturation, grey *)
  AnyHsl := False;
  for I := crHue0 to crLum0 + 7 do
    if S.V[I] <> 0 then AnyHsl := True;
  if AnyHsl or (S.V[crSTSS] <> 0) or (S.V[crSTHS] <> 0) or (S.V[crVibrance] <> 0) or
    (S.V[crSaturation] <> 0) or (S.V[crGray] >= 0.5) then
    for I := 0 to N - 1 do
    begin
      Cr := Rc[I]; Cg := Gc[I]; Cb := Bc[I];
      if AnyHsl then
      begin
        RgbToHsl(Cr, Cg, Cb, Hf, Sf, Lf);
        if Sf > 0 then
        begin
          Bd := 0;
          while (Bd < 7) and (Hf >= BandHue[Bd + 1]) do Inc(Bd);
          T := (Hf - BandHue[Bd]) / (BandHue[Bd + 1] - BandHue[Bd]);
          Hs := S.V[crHue0 + Bd] * (1 - T) + S.V[crHue0 + (Bd + 1) mod 8] * T;
          Sa := S.V[crSat0 + Bd] * (1 - T) + S.V[crSat0 + (Bd + 1) mod 8] * T;
          La := S.V[crLum0 + Bd] * (1 - T) + S.V[crLum0 + (Bd + 1) mod 8] * T;
          Hh := Hf + Hs / 100 * 30;
          if Hh < 0 then Hh := Hh + 360;
          if Hh >= 360 then Hh := Hh - 360;
          Ss := Clamp01(Sf * (1 + Sa / 100));
          Ll := Clamp01(Lf * (1 + La / 100 * 0.6 * Sf));
          HslToRgb(Hh, Ss, Ll, Cr, Cg, Cb);
        end;
      end;
      if (S.V[crSTSS] <> 0) or (S.V[crSTHS] <> 0) then
      begin
        Y := Luma(Cr, Cg, Cb);
        Ws := Clamp01(Sqr(1 - Y) * (1 - S.V[crSTB] / 100));
        Wh := Clamp01(Sqr(Y) * (1 + S.V[crSTB] / 100));
        HslToRgb(S.V[crSTSH], 1, 0.5, TR, TG, TB);
        Am := S.V[crSTSS] / 100 * 0.3 * Ws;
        Y2 := Luma(TR, TG, TB);
        Cr := Cr + (TR - Y2) * Am; Cg := Cg + (TG - Y2) * Am; Cb := Cb + (TB - Y2) * Am;
        HslToRgb(S.V[crSTHH], 1, 0.5, TR, TG, TB);
        Am := S.V[crSTHS] / 100 * 0.3 * Wh;
        Y2 := Luma(TR, TG, TB);
        Cr := Cr + (TR - Y2) * Am; Cg := Cg + (TG - Y2) * Am; Cb := Cb + (TB - Y2) * Am;
      end;
      if (S.V[crVibrance] <> 0) or (S.V[crSaturation] <> 0) then
      begin
        Y := Luma(Cr, Cg, Cb);
        Sf := Max(Cr, Max(Cg, Cb)) - Min(Cr, Min(Cg, Cb));
        Am := 1 + S.V[crSaturation] / 100;
        if S.V[crVibrance] > 0 then
        begin
          (* skin (red to yellow) protected a little *)
          RgbToHsl(Cr, Cg, Cb, Hf, Tf, Lf);
          T := 1;
          if (Hf < 50) or (Hf > 340) then T := 0.6;
          Am := Am * (1 + S.V[crVibrance] / 100 * (1 - Sf) * T);
        end
        else if S.V[crVibrance] < 0 then
          Am := Am * (1 + S.V[crVibrance] / 100 * (0.3 + 0.7 * Sf));
        Am := Max(0, Am);
        Cr := Y + (Cr - Y) * Am; Cg := Y + (Cg - Y) * Am; Cb := Y + (Cb - Y) * Am;
      end;
      if S.V[crGray] >= 0.5 then
      begin
        Y := Luma(Cr, Cg, Cb);
        Cr := Y; Cg := Y; Cb := Y;
      end;
      Rc[I] := Clamp01(Cr); Gc[I] := Clamp01(Cg); Bc[I] := Clamp01(Cb);
    end;
  (* colour noise: the chroma blurred, the luminance kept *)
  if S.V[crColorNR] > 0 then
  begin
    SetLength(Lp, N);
    SetLength(Det, N);
    SetLength(Det2, N);
    for I := 0 to N - 1 do
    begin
      Lp[I] := Luma(Rc[I], Gc[I], Bc[I]);
      Det[I] := Rc[I] - Lp[I];
      Det2[I] := Bc[I] - Lp[I];
    end;
    Sig := 0.5 + S.V[crColorNR] / 100 * 4;
    BlurPlane(Det, W, H, Sig);
    BlurPlane(Det2, W, H, Sig);
    for I := 0 to N - 1 do
    begin
      Cr := Lp[I] + Det[I];
      Cb := Lp[I] + Det2[I];
      Cg := (Lp[I] - 0.2126 * Cr - 0.0722 * Cb) / 0.7152;
      Rc[I] := Clamp01(Cr); Gc[I] := Clamp01(Cg); Bc[I] := Clamp01(Cb);
    end;
  end;
  (* sharpening: luminance unsharp mask, edge masking from the gradient *)
  if S.V[crSharpen] > 0 then
  begin
    SetLength(Lp, N);
    for I := 0 to N - 1 do Lp[I] := Luma(Rc[I], Gc[I], Bc[I]);
    Lb := Copy(Lp);
    BlurPlane(Lb, W, H, Max(0.5, S.V[crSharpRadius]));
    Am := S.V[crSharpen] / 100 * (0.6 + S.V[crSharpDetail] / 100);
    for I := 0 to N - 1 do
    begin
      T := 1;
      if S.V[crSharpMask] > 0 then
      begin
        Y := Abs(Lb[Min(N - 1, I + 1)] - Lb[Max(0, I - 1)]) + Abs(Lb[Min(N - 1, I + W)] - Lb[Max(0, I - W)]);
        T := SmoothStep(S.V[crSharpMask] / 100 * 0.08, S.V[crSharpMask] / 100 * 0.16 + 0.01, Y);
      end;
      Y := (Lp[I] - Lb[I]) * Am * T;
      Rc[I] := Clamp01(Rc[I] + Y); Gc[I] := Clamp01(Gc[I] + Y); Bc[I] := Clamp01(Bc[I] + Y);
    end;
  end;
  (* vignettes: the lens one (circle, fixed midpoint) and the post-crop one *)
  if (S.V[crVigAmount] <> 0) or (S.V[crLensVig] <> 0) then
    for I := 0 to N - 1 do
    begin
      Hh := ((I mod W) + 0.5 - W / 2) / (W / 2);
      Ll := ((I div W) + 0.5 - H / 2) / (H / 2);
      Am := 0;
      if S.V[crLensVig] <> 0 then
      begin
        T := Sqrt(Sqr(Hh * W) + Sqr(Ll * H)) / Sqrt(Sqr(W) + Sqr(H)); (* 0..1 at the corners *)
        Am := Am + S.V[crLensVig] / 100 * SmoothStep(0.3, 1, T);
      end;
      if S.V[crVigAmount] <> 0 then
      begin
        (* roundness -100 follows the frame, +100 a circle *)
        T := (S.V[crVigRound] + 100) / 200;
        Hs := Hh * (1 - T) + Hh * W / Max(W, H) * T;
        Sa := Ll * (1 - T) + Ll * H / Max(W, H) * T;
        Y := Sqrt(Hs * Hs + Sa * Sa) / Sqrt(2) * (1 - T) + Sqrt(Hs * Hs + Sa * Sa) * T;
        Dh := 1 - S.V[crVigMid] / 100 * 0.9;
        Am := Am + S.V[crVigAmount] / 100 * SmoothStep(Dh * (1 - S.V[crVigFeather] / 100), Dh + 0.4 *
          S.V[crVigFeather] / 100 + 0.01, Y);
      end;
      if Am > 0 then
      begin
        Rc[I] := Rc[I] + (1 - Rc[I]) * Am * 0.8;
        Gc[I] := Gc[I] + (1 - Gc[I]) * Am * 0.8;
        Bc[I] := Bc[I] + (1 - Bc[I]) * Am * 0.8;
      end
      else if Am < 0 then
      begin
        T := Max(0, 1 + Am * 0.9);
        (* highlight contrast keeps bright areas *)
        Y := Luma(Rc[I], Gc[I], Bc[I]);
        T := T + (1 - T) * S.V[crVigHigh] / 100 * SmoothStep(0.6, 1, Y);
        Rc[I] := Rc[I] * T; Gc[I] := Gc[I] * T; Bc[I] := Bc[I] * T;
      end;
    end;
  P := R.PixelPtr(0, 0);
  for I := 0 to N - 1 do
  begin
    P^.R := ClampF255(Rc[I] * 255);
    P^.G := ClampF255(Gc[I] * 255);
    P^.B := ClampF255(Bc[I] * 255);
    Inc(P);
  end;
  (* luminance noise: an edge-preserving blur, mixed in by the amount *)
  if (S.V[crLumNR] > 0) and Assigned(Fx2SurfaceBlur) then
  begin
    T2 := R.Clone;
    try
      Fx2SurfaceBlur(T2, 1 + S.V[crLumNR] / 20, 4 + S.V[crLumNR] * 0.3);
      Am := Min(1, S.V[crLumNR] / 50);
      P := R.PixelPtr(0, 0);
      Q := T2.PixelPtr(0, 0);
      for I := 0 to N - 1 do
      begin
        P^.R := ClampF255(P^.R + (Q^.R - P^.R) * Am);
        P^.G := ClampF255(P^.G + (Q^.G - P^.G) * Am);
        P^.B := ClampF255(P^.B + (Q^.B - P^.B) * Am);
        Inc(P);
        Inc(Q);
      end;
    finally
      T2.Free;
    end;
  end;
end;

(* ====================================================================== *)
(* Lens Correction                                                         *)
(* ====================================================================== *)

type
  TLensKey = record
    Names: string; (* spellings read, ',' separated; the first is written *)
    Def, Lo, Hi: Single;
  end;

const
  LensKeys: array[0..LensCount - 1] of TLensKey = (
    (Names: 'removeDistortion,RmvD,Dstr,distortion'; Def: 0; Lo: -100; Hi: 100),
    (Names: 'verticalPerspective,VrtP,vertical'; Def: 0; Lo: -100; Hi: 100),
    (Names: 'horizontalPerspective,HrzP,horizontal'; Def: 0; Lo: -100; Hi: 100),
    (Names: 'Angl,angle'; Def: 0; Lo: -360; Hi: 360),
    (Names: 'Scl ,scale'; Def: 100; Lo: 50; Hi: 150),
    (Names: 'chromaticRedCyan,CrcR,redCyanFringe'; Def: 0; Lo: -100; Hi: 100),
    (Names: 'chromaticBlueYellow,CrcB,blueYellowFringe'; Def: 0; Lo: -100; Hi: 100),
    (Names: 'vignetteAmount,VgnA'; Def: 0; Lo: -100; Hi: 100),
    (Names: 'vignetteMidpoint,VgnM'; Def: 50; Lo: 0; Hi: 100),
    (Names: 'edgeFill,EdgF'; Def: 0; Lo: 0; Hi: 1));

function NameAt(const Names: string; I: Integer): string;
var
  S: string;
  P, N: Integer;
begin
  S := Names + ',';
  N := 0;
  Result := '';
  while S <> '' do
  begin
    P := Pos(',', S);
    if N = I then Exit(Copy(S, 1, P - 1));
    Delete(S, 1, P);
    Inc(N);
  end;
end;

function LensDefaults: TFx2Values;
var
  I: Integer;
begin
  SetLength(Result, LensCount);
  for I := 0 to LensCount - 1 do Result[I] := LensKeys[I].Def;
end;

procedure LensFromDesc(Fltr: TPsdDescNode; out V: TFx2Values);
var
  I, J: Integer;
  D: Double;
  Nm, E: string;
  C: TPsdDescNode;
begin
  V := LensDefaults;
  if Fltr = nil then Exit;
  for I := 0 to LensCount - 1 do
  begin
    J := 0;
    repeat
      Nm := NameAt(LensKeys[I].Names, J);
      if Nm = '' then Break;
      if I = lcEdge then
      begin
        C := Fltr.Find(Nm);
        if (C <> nil) and (C.Typ = 'enum') then
        begin
          E := C.Str;
          (* edge extension repeats; transparency and background colour leave it empty *)
          if (E = 'edgeExtension') or (E = 'EdgE') or (E = 'Rpt ') then V[I] := 1 else V[I] := 0;
          Break;
        end;
      end
      else if NumOf(Fltr, Nm, D) then
      begin
        V[I] := EnsureRange(D, LensKeys[I].Lo, LensKeys[I].Hi);
        Break;
      end;
      Inc(J);
    until False;
  end;
end;

procedure LensToDesc(const V: TFx2Values; Fltr: TPsdDescNode);
var
  I, J: Integer;
  Nm, Hit: string;
  X: Single;
begin
  if Fltr = nil then Exit;
  for I := 0 to LensCount - 1 do
  begin
    if I < Length(V) then X := V[I] else X := LensKeys[I].Def;
    (* the spelling the descriptor already has, else the first *)
    Hit := NameAt(LensKeys[I].Names, 0);
    J := 0;
    repeat
      Nm := NameAt(LensKeys[I].Names, J);
      if Nm = '' then Break;
      if Fltr.Find(Nm) <> nil then
      begin
        Hit := Nm;
        Break;
      end;
      Inc(J);
    until False;
    if I = lcEdge then
    begin
      if X >= 0.5 then Fltr.SetEnum(Hit, Hit, 'edgeExtension') else Fltr.SetEnum(Hit, Hit, 'transparency');
    end
    else
      Fltr.SetDbl(Hit, X);
  end;
end;

procedure LensApply(const V: TFx2Values; R: TRaster);
var
  G: TGeoParams;

  function GV(I: Integer): Single;
  begin
    if I < Length(V) then GV := V[I] else GV := LensKeys[I].Def;
  end;

begin
  G := GeoNone;
  G.Distort := GV(lcDistort);
  G.Vert := GV(lcVert);
  G.Horiz := GV(lcHoriz);
  G.AngleDeg := GV(lcAngle);
  G.Scale := GV(lcScale) / 100;
  G.CARed := GV(lcCARed);
  G.CABlue := GV(lcCABlue);
  G.VigAmount := GV(lcVigAmount);
  G.VigMid := GV(lcVigMid);
  G.Edge := Round(GV(lcEdge));
  GeoApply(G, R);
end;

(* ====================================================================== *)
(* Liquify                                                                 *)
(* ====================================================================== *)

const
  LqMarker = 'yfqLhseM';
  LqMagic = 'LQM1';

function LeI32At(const B: TBytes; P: Integer): Integer;
begin
  Result := Integer(Cardinal(B[P]) or (Cardinal(B[P + 1]) shl 8) or (Cardinal(B[P + 2]) shl 16) or
    (Cardinal(B[P + 3]) shl 24));
end;

function BeI32At(const B: TBytes; P: Integer): Integer;
begin
  Result := Integer((Cardinal(B[P]) shl 24) or (Cardinal(B[P + 1]) shl 16) or (Cardinal(B[P + 2]) shl 8) or
    Cardinal(B[P + 3]));
end;

function LeF32At(const B: TBytes; P: Integer): Single;
var
  C: Cardinal;
  F: Single;
begin
  C := Cardinal(LeI32At(B, P));
  Move(C, F, 4);
  Result := F;
end;

function FindMarker(const B: TBytes): Integer;
var
  I, J: Integer;
  Ok: Boolean;
begin
  Result := -1;
  for I := 0 to Length(B) - Length(LqMarker) do
  begin
    Ok := True;
    for J := 1 to Length(LqMarker) do
      if B[I + J - 1] <> Ord(LqMarker[J]) then
      begin
        Ok := False;
        Break;
      end;
    if Ok then Exit(I);
  end;
end;

function LiquifyMeshBytes(GW, GH: Integer; const DX, DY: array of Single): TBytes;
var
  M: TMemoryStream;
  I: Integer;
  F: Single;
  A: AnsiString;
begin
  M := TMemoryStream.Create;
  try
    A := LqMagic;
    M.WriteBuffer(A[1], 4);
    M.WriteBuffer(GW, 4);
    M.WriteBuffer(GH, 4);
    for I := 0 to GW * GH - 1 do
    begin
      if I <= High(DX) then F := DX[I] else F := 0;
      M.WriteBuffer(F, 4);
      if I <= High(DY) then F := DY[I] else F := 0;
      M.WriteBuffer(F, 4);
    end;
    SetLength(Result, M.Size);
    Move(M.Memory^, Result[0], M.Size);
  finally
    M.Free;
  end;
end;

function SaneF(F: Single; Lim: Single): Boolean;
begin
  Result := not IsNan(F) and not IsInfinite(F) and (Abs(F) <= Lim);
end;

(* raw f32 pairs from P *)
function TryRaw(const B: TBytes; P, GW, GH: Integer; out DX, DY: TFArr): Boolean;
var
  I: Integer;
  Lim: Single;
begin
  Result := False;
  DX := nil;
  DY := nil;
  if (P < 0) or (Int64(GW) * GH * 8 > Length(B) - P) then Exit;
  (* allow a little trailing data, not a different layout *)
  if Length(B) - P - Int64(GW) * GH * 8 > 64 then Exit;
  Lim := 4 * Max(GW, GH) + 64;
  SetLength(DX, GW * GH);
  SetLength(DY, GW * GH);
  for I := 0 to GW * GH - 1 do
  begin
    DX[I] := LeF32At(B, P + 8 * I);
    DY[I] := LeF32At(B, P + 8 * I + 4);
    if not SaneF(DX[I], Lim) or not SaneF(DY[I], Lim) then Exit;
  end;
  Result := True;
end;

(* per row: alternating empty runs (i32 count) and data runs (i32 N, N
   f32 pairs), starting with an empty run *)
function TryRle(const B: TBytes; P, GW, GH: Integer; out DX, DY: TFArr): Boolean;
var
  Y, X, N, I: Integer;
  Empty: Boolean;
  Lim: Single;
begin
  Result := False;
  SetLength(DX, GW * GH);
  SetLength(DY, GW * GH);
  for I := 0 to GW * GH - 1 do
  begin
    DX[I] := 0;
    DY[I] := 0;
  end;
  Lim := 4 * Max(GW, GH) + 64;
  for Y := 0 to GH - 1 do
  begin
    X := 0;
    Empty := True;
    while X < GW do
    begin
      if P + 4 > Length(B) then Exit;
      N := LeI32At(B, P);
      Inc(P, 4);
      if (N < 0) or (X + N > GW) then Exit;
      if not Empty then
      begin
        if N = 0 then Exit;
        if P + 8 * N > Length(B) then Exit;
        for I := 0 to N - 1 do
        begin
          DX[Y * GW + X + I] := LeF32At(B, P);
          DY[Y * GW + X + I] := LeF32At(B, P + 4);
          if not SaneF(DX[Y * GW + X + I], Lim) or not SaneF(DY[Y * GW + X + I], Lim) then Exit;
          Inc(P, 8);
        end;
      end;
      Inc(X, N);
      Empty := not Empty;
    end;
  end;
  Result := Length(B) - P <= 64;
end;

function LiquifyDecodeMesh(const Raw: TBytes; out Data: TBytes; out Why: string): Boolean;
var
  M, Ver, GW, GH, Hd, S, E: Integer;
  DX, DY: TFArr;
  Starts: array[0..1] of Integer;
  Ok: Boolean;
begin
  Result := False;
  Data := nil;
  M := FindMarker(Raw);
  if M < 0 then
  begin
    Why := 'its mesh is not in the filter data';
    Exit;
  end;
  Ver := -1;
  if M >= 4 then
  begin
    Ver := LeI32At(Raw, M - 4);
    if (Ver < 0) or (Ver > 255) then Ver := BeI32At(Raw, M - 4);
  end;
  if M + 20 > Length(Raw) then
  begin
    Why := 'its mesh header is cut short';
    Exit;
  end;
  Hd := LeI32At(Raw, M + 8);
  GW := LeI32At(Raw, M + 12);
  GH := LeI32At(Raw, M + 16);
  if (GW <= 0) or (GH <= 0) or (GW > 30000) or (GH > 30000) then
  begin
    GW := BeI32At(Raw, M + 12);
    GH := BeI32At(Raw, M + 16);
  end;
  if (GW <= 1) or (GH <= 1) or (GW > 30000) or (GH > 30000) or (Int64(GW) * GH > 64000000) then
  begin
    Why := Format('its mesh (version %d) has a size this program cannot read', [Ver]);
    Exit;
  end;
  Starts[0] := M + 20;
  Starts[1] := M - 4 + 64;
  Ok := False;
  for S := 0 to 1 do
  begin
    E := Starts[S];
    if TryRaw(Raw, E, GW, GH, DX, DY) or TryRle(Raw, E, GW, GH, DX, DY) then
    begin
      Ok := True;
      Break;
    end;
  end;
  if not Ok then
  begin
    if Ver >= 4 then
      Why := Format('its mesh is stored compressed (version %d, %d x %d points), a layout Adobe has not ' +
        'published', [Ver, GW, GH])
    else
      Why := Format('its mesh (version %d, header %d, %d x %d points) is in a layout this program does not ' +
        'know', [Ver, Hd, GW, GH]);
    Exit;
  end;
  Data := LiquifyMeshBytes(GW, GH, DX, DY);
  Why := '';
  Result := True;
end;

function FindMeshRaw(N: TPsdDescNode): TBytes;
var
  I: Integer;
begin
  Result := nil;
  if N = nil then Exit;
  if (Length(N.Raw) > 20) and (FindMarker(N.Raw) >= 0) then Exit(N.Raw);
  for I := 0 to N.Count - 1 do
  begin
    Result := FindMeshRaw(N[I]);
    if Result <> nil then Exit;
  end;
end;

function LiquifyFromDesc(Fltr: TPsdDescNode; out Data: TBytes; out Why: string): Boolean;
var
  Raw: TBytes;
begin
  Data := nil;
  Raw := FindMeshRaw(Fltr);
  if Raw = nil then
  begin
    Why := 'its mesh is not in the filter data (Photoshop may keep it in a separate block)';
    Result := False;
    Exit;
  end;
  Result := LiquifyDecodeMesh(Raw, Data, Why);
end;

procedure LiquifyApply(const Data: TBytes; R: TRaster);
var
  GW, GH, Step, Cols, Rows, I, J, GI, GJ, OffX, OffY, X, Y, SX, SY: Integer;
  Mesh: TWarpMesh;
  Rest: TFPoint;
  FX, FY, DX, DY: Single;
  T: TRaster;
  P: Integer;
begin
  if (R.Width < 2) or (R.Height < 2) or (Length(Data) < 12) then Exit;
  if Chr(Data[0]) + Chr(Data[1]) + Chr(Data[2]) + Chr(Data[3]) <> LqMagic then Exit;
  GW := LeI32At(Data, 4);
  GH := LeI32At(Data, 8);
  if (GW < 2) or (GH < 2) or (12 + Int64(GW) * GH * 8 > Length(Data)) then Exit;
  (* a coarser mesh for MeshWarp: at most 256 cells a side *)
  Step := Max(1, Ceil(Max(GW, GH) / 257));
  Cols := Max(1, (GW - 1) div Step);
  Rows := Max(1, (GH - 1) div Step);
  Mesh := MakeMesh(R.Width, R.Height, Cols, Rows);
  (* the mesh spans the picture; displacements in mesh units scale to it *)
  FX := R.Width / Max(1, GW - 1);
  FY := R.Height / Max(1, GH - 1);
  if (Abs(GW - R.Width) <= 1) and (Abs(GH - R.Height) <= 1) then
  begin
    FX := 1;
    FY := 1;
  end;
  for J := 0 to Rows do
    for I := 0 to Cols do
    begin
      GI := Min(GW - 1, Round(I * (GW - 1) / Cols));
      GJ := Min(GH - 1, Round(J * (GH - 1) / Rows));
      P := 12 + 8 * (GJ * GW + GI);
      DX := LeF32At(Data, P);
      DY := LeF32At(Data, P + 4);
      Rest := MeshRestPoint(Mesh, I, J);
      SetMeshPoint(Mesh, I, J, FPoint(Rest.X + DX * FX, Rest.Y + DY * FY));
    end;
  if MeshIsIdentity(Mesh) then Exit;
  T := MeshWarp(R, Mesh, rqBilinear, OffX, OffY);
  try
    (* Liquify keeps the picture's frame *)
    for Y := 0 to R.Height - 1 do
      for X := 0 to R.Width - 1 do
      begin
        SX := X - OffX;
        SY := Y - OffY;
        if (SX >= 0) and (SY >= 0) and (SX < T.Width) and (SY < T.Height) then R[X, Y] := T[SX, SY]
        else R[X, Y] := MakePixel(0, 0, 0, 0);
      end;
  finally
    T.Free;
  end;
end;

(* ====================================================================== *)
(* the kept filters                                                        *)
(* ====================================================================== *)

function SmartFx2KeptWhy(const Cls: string; const PsDesc: TBytes): string;
var
  N, F: TPsdDescNode;
  Used: Integer;
  D: TBytes;
begin
  Result := '';
  if (Cls = 'adaptiveWideAngle') or (Cls = 'AdWA') then
    Result := 'its constraint lines and lens model are an unpublished binary, ' +
      'and the correction is solved from them by Adobe''s optimiser'
  else if (Cls = 'VnPt') or (Cls = 'vanishingPoint') then
    Result := 'its planes and the clone / paint strokes made in them are an ' +
      'unpublished binary that would have to be replayed with Adobe''s healing'
  else if (Cls = 'shakeReduction') or (Cls = 'ShkR') then
    Result := 'its estimated blur traces are an unpublished binary, and the ' +
      'deconvolution and artifact suppression are not published'
  else if (Cls = 'LqFy') or (Cls = 'liquify') then
  begin
    Result := 'its mesh could not be decoded';
    if Length(PsDesc) > 0 then
    begin
      N := PsdDescParse(PsDesc, 0, Length(PsDesc), Used);
      if N <> nil then
        try
          F := N.Find('Fltr');
          if F = nil then F := N;
          if LiquifyFromDesc(F, D, Result) then Result := '';
        finally
          N.Free;
        end;
    end;
  end;
end;

var
  I0: Integer;

initialization
  BuildKeys;
  for I0 := 0 to 255 do GLin[I0] := ToLin(I0 / 255);

end.
