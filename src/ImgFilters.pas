unit ImgFilters;

(*
  FMXPaint - filter and effects engine.

  Every effect is a plain procedure working on a TRaster in place. The
  registry (FilterCount / FilterInfo / FindFilter) describes the effects
  and their parameters so the UI can build dialogs generically.

  ApplyFilter runs the effect on the whole raster and then, when a mask is
  given, blends the result with the original by mask value.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, Contnrs, ImgCore;

type
  TFilterParamInfo = record
    Name: string; MinValue, MaxValue, DefValue: Single;
    (* True when the value is a length in pixels (radius, distance, offset, cell size...),
       so a preview on a downscaled copy should scale it; False for angles, percentages,
       amounts, thresholds and counts *)
    Spatial: Boolean;
  end;

  TFilterInfo = record
    Name: string;      (* e.g. 'Gaussian Blur' *)
    Category: string;  (* 'Adjust', 'Blur', 'Sharpen', 'Edge', 'Artistic', 'Distort', 'Noise', 'Stylize', 'Web' *)
    ParamCount: Integer; (* 0..3 *)
    Params: array[0..2] of TFilterParamInfo;
    UsesColor: Boolean;  (* filter also uses the Color argument *)
  end;

  TFilterProgress = procedure(Percent: Integer) of object;

  TBytePlane = array of Byte;
  TFilterParamArray = array of Single;

function FilterCount: Integer;
function FilterInfo(Index: Integer): TFilterInfo;
function FindFilter(const Name: string): Integer; (* -1 if none *)

(* Applies filter Index to Raster in place. Mask may be nil; when non-nil and not empty,
   raster pixel (x,y) corresponds to mask pixel (x+MaskOffX, y+MaskOffY) and the result is
   blended with the original by mask value (0 keeps original, 255 full effect).
   P holds ParamCount values (missing ones take defaults). Progress may be nil; called with 0..100. *)
procedure ApplyFilter(Index: Integer; Raster: TRaster; Mask: TMask; MaskOffX, MaskOffY: Integer;
  const P: array of Single; const Color: TPixel; Progress: TFilterProgress = nil);

(* ---- extra public helpers ---- *)

(* Distinct category names in registry order *)
procedure GetFilterCategories(List: TStrings);
(* Default parameter values of a filter, ready to pass to ApplyFilter *)
function FilterDefaults(Index: Integer): TFilterParamArray;
(* returns a copy of P with each Spatial param multiplied by Scale (keeps at least the param's MinValue, and >0 when MinValue>0) *)
function ScaleSpatialParams(Index: Integer; const P: array of Single; Scale: Single): TFilterParamArray;
(* Gaussian blur (three box passes), alpha-correct; Sigma in pixels *)
procedure GaussianBlurRaster(R: TRaster; Sigma: Single);
(* Single box blur pass, alpha-correct *)
procedure BoxBlurRaster(R: TRaster; Radius: Integer);
(* Gaussian-ish blur of a W x H plane of bytes (e.g. a TMask via RowPtr(0)) *)
procedure BlurBytePlane(Data: PByte; W, H: Integer; Sigma: Single);
(* Median of a (2*Radius+1)^2 window per channel, Src and Dst same size, distinct objects *)
procedure MedianRaster(Src, Dst: TRaster; Radius: Integer);
(* Luminance of every pixel, row-major *)
function LuminancePlane(R: TRaster): TBytePlane;

implementation

uses
  ImgTone, ImgAdjustPs, (* curvesbc: Photoshop's Brightness/Contrast *)
  ImgHueSat, (* huesat: Photoshop's Hue/Saturation *)
  ImgShadowHigh; (* adjmore: Shadows/Highlights *)

type
  TFParams = array[0..2] of Single;
  TFilterProc = procedure(R: TRaster; const P: TFParams; const C: TPixel);
  TByteArr = array[0..MaxInt div 2] of Byte;
  PByteArr = ^TByteArr;
  TPix4 = array[0..3] of Byte;
  PPix4 = ^TPix4;
  TIntArr = array of Integer;
  TSingleArr = array of Single;
  TLut = array[0..255] of Byte;
  TRowTable = array of PPixelArray;

var
  GInfos: array of TFilterInfo;
  GProcs: array of TFilterProc;
  GEmptyInfo: TFilterInfo;
  GProgress: TFilterProgress;
  GLastPct: Integer;
  GSeed: Cardinal;

(* ======================================================================
   Depth-generic effect kernels (8-bit instance)

   The kernels live in ImgFxBody.inc, written once against the TFx* names
   below. This unit compiles them for 8 bits per channel; ImgHiFx compiles
   the same source for 16 bits (TRaster16). FXS is the factor from the
   0..255 scale the parameters use to the channel scale (1 here).
   ====================================================================== *)

type
  TFxRaster = TRaster;
  TFxPixel = TPixel;
  PFxRow = PPixelArray;
  TFxChan = Byte;
  PFxChan = PByte;
  PFxChanArr = PByteArr;
  PFxPix4 = PPix4;
  TFxPlane = TBytePlane;
  TFxLut = TLut;
  TFxRowTable = TRowTable;
  TFxAcc = Integer;
  TFxAccArr = TIntArr;
  TFxHist = array[0..255] of Integer;
  TFxMedHist = array[0..1023] of Integer;

const
  FXMAX = 255;
  FXS = 1;
  FXBITS = 8;
  FXHALF = 127;
  FXBOXONE = 65536;
  FXBOXHALF = 32768;
  FXBOXSHIFT = 16;
  FxTransparent: TPixel = (B: 0; G: 0; R: 0; A: 0);

(* ClampF255 / Clamp255 of ImgCore *)
function ClampFx(V: Single): Byte; inline;
begin
  if V <= 0 then Result := 0
  else if V >= 255 then Result := 255
  else Result := Round(V);
end;

function ClampFxI(V: Integer): Byte; inline;
begin
  if V < 0 then Result := 0
  else if V > 255 then Result := 255
  else Result := V;
end;

function FxLum(const P: TPixel): Byte; inline;
begin
  Result := Luminance(P);
end;

function FxColor(const C: TPixel): TPixel; inline;
begin
  Result := C;
end;

(* threshold T on the 0..255 scale for "value >= T" / "value > T" tests *)
function FxThrGE(T: Integer): Integer; inline;
begin
  Result := T;
end;

function FxThrGT(T: Integer): Integer; inline;
begin
  Result := T;
end;

procedure FxLutInit(var L: TFxLut); inline;
begin
end;

procedure FxHistInit(var H: TFxHist); inline;
begin
end;

procedure FxMedHistInit(var H: TFxMedHist); inline;
begin
end;

{$I ImgFxBody.inc}

(* ======================================================================
   ADJUST (16-bit versions of these: ImgHiBit)
   ====================================================================== *)

(* ---- curvesbc ---- Photoshop's legacy Brightness/Contrast (ImgAdjustPs) *)
procedure FltBrightContrast(R: TRaster; const P: TFParams; const C: TPixel);
var
  L: TLut;
  T: TToneLut;
  I: Integer;
begin
  PsBCLegacyLut(Round(P[0]), Round(P[1]), T);
  for I := 0 to 255 do L[I] := T[I];
  ApplyLut(R, L, L, L);
end;
(* ---- end curvesbc ---- *)

(* ---- huesat: Photoshop's Hue/Saturation (ImgHueSat), master settings only,
   the same engine as a Hue/Saturation adjustment layer ---- *)
procedure FltHSL(R: TRaster; const P: TFParams; const C: TPixel);
begin
  HueSatApply8(R, Round(EnsureRange(P[0], -180, 180)), Round(EnsureRange(P[1], -100, 100)),
    Round(EnsureRange(P[2], -100, 100)), HueSatExtraDefaults);
end;
(* ---- end huesat ---- *)

procedure FltGamma(R: TRaster; const P: TFParams; const C: TPixel);
var
  L: TLut;
  I: Integer;
  G: Single;
begin
  G := Max(0.01, P[0]);
  for I := 0 to 255 do L[I] := ClampF255(255 * Power(I / 255, 1 / G));
  ApplyLut(R, L, L, L);
end;

procedure FltLevels(R: TRaster; const P: TFParams; const C: TPixel);
var
  L: TLut;
  I: Integer;
  B, Wh, G, T: Single;
begin
  B := P[0]; Wh := P[1]; G := Max(0.01, P[2]);
  if Wh < B + 1 then Wh := B + 1;
  for I := 0 to 255 do
  begin
    T := ClampF((I - B) / (Wh - B), 0, 1);
    L[I] := ClampF255(255 * Power(T, 1 / G));
  end;
  ApplyLut(R, L, L, L);
end;

procedure FltColorBalance(R: TRaster; const P: TFParams; const C: TPixel);
var
  LR, LG, LB: TLut;
  I: Integer;
  W: Single;
begin
  for I := 0 to 255 do
  begin
    (* shift strongest in the midtones, but still active near the ends *)
    W := 1.28 * (1 - 0.5 * Abs(I - 127.5) / 127.5);
    LR[I] := ClampF255(I + P[0] * W);
    LG[I] := ClampF255(I + P[1] * W);
    LB[I] := ClampF255(I + P[2] * W);
  end;
  ApplyLut(R, LR, LG, LB);
end;

procedure FltInvert(R: TRaster; const P: TFParams; const C: TPixel);
var
  L: TLut;
  I: Integer;
begin
  for I := 0 to 255 do L[I] := 255 - I;
  ApplyLut(R, L, L, L);
end;

procedure FltGrayscale(R: TRaster; const P: TFParams; const C: TPixel);
var
  X, Y: Integer;
  Row: PPixelArray;
  V: Byte;
begin
  for Y := 0 to R.Height - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to R.Width - 1 do
    begin
      V := Luminance(Row^[X]);
      Row^[X].R := V; Row^[X].G := V; Row^[X].B := V;
    end;
    Prog(Y, R.Height);
  end;
end;

procedure FltSepia(R: TRaster; const P: TFParams; const C: TPixel);
var
  X, Y: Integer;
  Row: PPixelArray;
  A, NR, NG, NB: Single;
  Px: TPixel;
begin
  A := P[0] / 100;
  for Y := 0 to R.Height - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to R.Width - 1 do
    begin
      Px := Row^[X];
      NR := 0.393 * Px.R + 0.769 * Px.G + 0.189 * Px.B;
      NG := 0.349 * Px.R + 0.686 * Px.G + 0.168 * Px.B;
      NB := 0.272 * Px.R + 0.534 * Px.G + 0.131 * Px.B;
      Row^[X].R := ClampF255(Px.R + (NR - Px.R) * A);
      Row^[X].G := ClampF255(Px.G + (NG - Px.G) * A);
      Row^[X].B := ClampF255(Px.B + (NB - Px.B) * A);
    end;
    Prog(Y, R.Height);
  end;
end;

procedure FltThreshold(R: TRaster; const P: TFParams; const C: TPixel);
var
  X, Y, T: Integer;
  Row: PPixelArray;
  V: Byte;
begin
  T := Round(P[0]);
  for Y := 0 to R.Height - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to R.Width - 1 do
    begin
      if Luminance(Row^[X]) >= T then V := 255 else V := 0;
      Row^[X].R := V; Row^[X].G := V; Row^[X].B := V;
    end;
    Prog(Y, R.Height);
  end;
end;

procedure FltPosterize(R: TRaster; const P: TFParams; const C: TPixel);
var
  L: TLut;
begin
  MakeBandLut(Round(P[0]), L);
  ApplyLut(R, L, L, L);
end;

procedure FltColorize(R: TRaster; const P: TFParams; const C: TPixel);
var
  X, Y: Integer;
  Row: PPixelArray;
  HC, SC, LC, H, S, L, A: Single;
  NR, NG, NB: Byte;
  Px: TPixel;
begin
  RGBToHSL(C.R, C.G, C.B, HC, SC, LC);
  A := P[0] / 100;
  for Y := 0 to R.Height - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to R.Width - 1 do
    begin
      Px := Row^[X];
      RGBToHSL(Px.R, Px.G, Px.B, H, S, L);
      HSLToRGB(HC, SC, L, NR, NG, NB);
      Row^[X].R := ClampF255(Px.R + (NR - Px.R) * A);
      Row^[X].G := ClampF255(Px.G + (NG - Px.G) * A);
      Row^[X].B := ClampF255(Px.B + (NB - Px.B) * A);
    end;
    Prog(Y, R.Height);
  end;
end;

procedure FltDesaturate(R: TRaster; const P: TFParams; const C: TPixel);
var
  X, Y, V, A: Integer;
  Row: PPixelArray;
begin
  A := Round(P[0] * 2.55);
  for Y := 0 to R.Height - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to R.Width - 1 do
    begin
      V := Luminance(Row^[X]);
      Row^[X].R := Row^[X].R + ((V - Row^[X].R) * A) div 255;
      Row^[X].G := Row^[X].G + ((V - Row^[X].G) * A) div 255;
      Row^[X].B := Row^[X].B + ((V - Row^[X].B) * A) div 255;
    end;
    Prog(Y, R.Height);
  end;
end;

(* Each output channel is pulled toward (positive) or pushed away from
   (negative) its neighbour channel: R<-G, G<-B, B<-R *)
procedure FltChannelMixer(R: TRaster; const P: TFParams; const C: TPixel);
var
  X, Y: Integer;
  Row: PPixelArray;
  Px: TPixel;
  KRG, KGB, KBR: Single;
begin
  KRG := P[0] / 100; KGB := P[1] / 100; KBR := P[2] / 100;
  for Y := 0 to R.Height - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to R.Width - 1 do
    begin
      Px := Row^[X];
      Row^[X].R := ClampF255(Px.R + KRG * (Px.G - Px.R));
      Row^[X].G := ClampF255(Px.G + KGB * (Px.B - Px.G));
      Row^[X].B := ClampF255(Px.B + KBR * (Px.R - Px.B));
    end;
    Prog(Y, R.Height);
  end;
end;

(* ======================================================================
   Registry
   ====================================================================== *)

procedure AddFilter(const AName, ACat: string; AProc: TFilterProc; AUsesColor: Boolean = False);
var
  N: Integer;
begin
  N := Length(GInfos);
  SetLength(GInfos, N + 1);
  SetLength(GProcs, N + 1);
  GInfos[N] := GEmptyInfo;
  GInfos[N].Name := AName;
  GInfos[N].Category := ACat;
  GInfos[N].ParamCount := 0;
  GInfos[N].UsesColor := AUsesColor;
  GProcs[N] := AProc;
end;

procedure AddParam(const AName: string; AMin, AMax, ADef: Single);
var
  N, K: Integer;
begin
  N := High(GInfos);
  K := GInfos[N].ParamCount;
  if K > 2 then Exit;
  GInfos[N].Params[K].Name := AName;
  GInfos[N].Params[K].MinValue := AMin;
  GInfos[N].Params[K].MaxValue := AMax;
  GInfos[N].Params[K].DefValue := ADef;
  GInfos[N].ParamCount := K + 1;
end;

(* Same as AddParam, for a parameter that is a length in pixels *)
procedure AddSParam(const AName: string; AMin, AMax, ADef: Single);
var
  N, K: Integer;
begin
  N := High(GInfos);
  K := GInfos[N].ParamCount;
  if K > 2 then Exit;
  AddParam(AName, AMin, AMax, ADef);
  GInfos[N].Params[K].Spatial := True;
end;

(* ---- adjmore: Shadows/Highlights (ImgShadowHigh; the other seven
   settings at Photoshop's defaults here, all ten through the
   effect.shadows-highlights command and the Filter layer) ---- *)
procedure FltShadowHigh(R: TRaster; const P: TFParams; const C: TPixel);
begin
  ShApply8(R, ShFilterSettings(P[0], P[1], P[2]));
end;
(* ---- end adjmore ---- *)

procedure RegisterFilters;
begin
  (* Adjust *)
  AddFilter('Brightness/Contrast', 'Adjust', FltBrightContrast);
  AddParam('Brightness', -100, 100, 10); AddParam('Contrast', -100, 100, 10);
  AddFilter('Hue/Saturation/Lightness', 'Adjust', FltHSL);
  AddParam('Hue', -180, 180, 30); AddParam('Saturation', -100, 100, 0); AddParam('Lightness', -100, 100, 0);
  AddFilter('Gamma', 'Adjust', FltGamma);
  AddParam('Gamma', 0.1, 5, 1.5);
  AddFilter('Levels', 'Adjust', FltLevels);
  AddParam('Black Point', 0, 254, 10); AddParam('White Point', 1, 255, 245); AddParam('Gamma', 0.1, 5, 1);
  AddFilter('Color Balance', 'Adjust', FltColorBalance);
  AddParam('Red', -100, 100, 10); AddParam('Green', -100, 100, 0); AddParam('Blue', -100, 100, -10);
  AddFilter('Invert', 'Adjust', FltInvert);
  AddFilter('Grayscale', 'Adjust', FltGrayscale);
  AddFilter('Sepia', 'Adjust', FltSepia);
  AddParam('Amount', 0, 100, 100);
  AddFilter('Threshold', 'Adjust', FltThreshold);
  AddParam('Level', 0, 255, 128);
  AddFilter('Posterize', 'Adjust', FltPosterize);
  AddParam('Levels', 2, 64, 4);
  AddFilter('Equalize', 'Adjust', FltEqualize);
  AddFilter('Auto Contrast', 'Adjust', FltAutoContrast);
  AddParam('Clip %', 0, 10, 0.5);
  AddFilter('Colorize', 'Adjust', FltColorize, True);
  AddParam('Amount', 0, 100, 100);
  AddFilter('Desaturate', 'Adjust', FltDesaturate);
  AddParam('Amount', 0, 100, 50);
  AddFilter('Channel Mixer', 'Adjust', FltChannelMixer);
  AddParam('Red <- Green', -100, 100, 30); AddParam('Green <- Blue', -100, 100, 0); AddParam('Blue <- Red', -100, 100, 0);

  (* Blur *)
  AddFilter('Gaussian Blur', 'Blur', FltGaussian);
  AddSParam('Radius', 0.5, 100, 3);
  AddFilter('Box Blur', 'Blur', FltBoxBlur);
  AddSParam('Radius', 1, 100, 3);
  AddFilter('Motion Blur', 'Blur', FltMotionBlur);
  AddParam('Angle', 0, 360, 0); AddSParam('Distance', 1, 200, 10);
  AddFilter('Zoom Blur', 'Blur', FltZoomBlur);
  AddParam('Amount', 1, 100, 20); AddParam('Center X %', 0, 100, 50); AddParam('Center Y %', 0, 100, 50);
  AddFilter('Smart Blur', 'Blur', FltSmartBlur);
  AddSParam('Radius', 1, 20, 3); AddParam('Threshold', 1, 100, 25);
  AddFilter('Median', 'Blur', FltMedian);
  AddSParam('Radius', 1, 10, 1);

  (* Sharpen *)
  AddFilter('Sharpen', 'Sharpen', FltSharpen);
  AddParam('Amount', 0, 100, 50);
  AddFilter('Unsharp Mask', 'Sharpen', FltUnsharp);
  AddSParam('Radius', 0.5, 50, 2); AddParam('Amount', 0, 500, 100); AddParam('Threshold', 0, 255, 0);

  (* Edge *)
  AddFilter('Find Edges', 'Edge', FltFindEdges);
  AddFilter('Emboss', 'Edge', FltEmboss);
  AddParam('Angle', 0, 360, 135); AddParam('Depth', 1, 10, 3);
  AddFilter('Trace Contour', 'Edge', FltOutline);
  AddParam('Level', 0, 255, 128);
  AddFilter('Laplacian', 'Edge', FltLaplacian);
  AddParam('Strength', 1, 10, 2);

  (* Noise *)
  AddFilter('Add Noise', 'Noise', FltAddNoise);
  AddParam('Amount', 0, 100, 20); AddParam('Monochrome', 0, 1, 0);
  AddFilter('Despeckle', 'Noise', FltDespeckle);
  AddParam('Edge Threshold', 0, 255, 40);
  AddFilter('Dust & Scratches', 'Noise', FltDustScratches);
  AddSParam('Radius', 1, 10, 2); AddParam('Threshold', 0, 255, 30);

  (* Artistic *)
  AddFilter('Oil Paint', 'Artistic', FltOilPaint);
  AddSParam('Radius', 1, 10, 3); AddParam('Levels', 4, 64, 20);
  AddFilter('Watercolor', 'Artistic', FltWatercolor);
  AddSParam('Brush Size', 1, 5, 2); AddParam('Edge Intensity', 0, 100, 40);
  AddFilter('Pencil Sketch', 'Artistic', FltPencilSketch);
  AddSParam('Radius', 1, 30, 5); AddParam('Darkness', 0, 100, 50);
  AddFilter('Charcoal', 'Artistic', FltCharcoal);
  AddSParam('Thickness', 0, 10, 2); AddParam('Contrast', 1, 10, 3);
  AddFilter('Mosaic', 'Artistic', FltMosaic);
  AddSParam('Cell Size', 2, 100, 8);
  AddFilter('Crystallize', 'Artistic', FltCrystallize);
  AddSParam('Cell Size', 3, 100, 12);
  AddFilter('Posterized Cartoon', 'Artistic', FltCartoon);
  AddParam('Levels', 2, 16, 6); AddParam('Edge Threshold', 0, 255, 60);
  AddFilter('Glowing Edges', 'Artistic', FltGlowingEdges);
  AddSParam('Edge Width', 0, 10, 1); AddParam('Brightness', 1, 10, 2);
  AddFilter('Halftone', 'Artistic', FltHalftone);
  AddSParam('Cell Size', 3, 40, 8); AddParam('Angle', 0, 90, 45); AddParam('Color', 0, 1, 0);

  (* Distort *)
  AddFilter('Swirl', 'Distort', FltSwirl);
  AddParam('Angle', -720, 720, 90); AddParam('Radius %', 1, 100, 100);
  AddFilter('Pinch/Bulge', 'Distort', FltPinch);
  AddParam('Amount', -100, 100, 50);
  AddFilter('Ripple', 'Distort', FltRipple);
  AddSParam('Amplitude', 0, 100, 6); AddSParam('Wavelength', 2, 200, 30);
  AddFilter('Spherize', 'Distort', FltSpherize);
  AddParam('Amount', -100, 100, 60);
  AddFilter('Polar Coordinates', 'Distort', FltPolar);
  AddParam('Polar To Rect', 0, 1, 0);
  AddFilter('Offset', 'Distort', FltOffset);
  AddParam('Offset X %', -100, 100, 50); AddParam('Offset Y %', -100, 100, 50);
  AddFilter('Tile', 'Distort', FltTile);
  AddParam('Tiles', 1, 10, 2);

  (* Stylize *)
  AddFilter('Solarize', 'Stylize', FltSolarize);
  AddParam('Threshold', 0, 255, 128);
  AddFilter('Bevel', 'Stylize', FltBevel);
  AddSParam('Width', 1, 50, 8); AddParam('Depth', 1, 100, 50);
  AddFilter('Drop Shadow', 'Stylize', FltDropShadow, True);
  AddSParam('Offset X', -100, 100, 8); AddSParam('Offset Y', -100, 100, 8); AddSParam('Blur', 0, 50, 6);
  AddFilter('Glow', 'Stylize', FltGlow, True);
  AddSParam('Radius', 1, 50, 10); AddParam('Strength', 0, 100, 80);
  AddFilter('Vignette', 'Stylize', FltVignette);
  AddParam('Amount', 0, 100, 50); AddParam('Size', 0, 100, 60);
  AddFilter('Lens Flare', 'Stylize', FltLensFlare);
  AddParam('Brightness', 0, 200, 100); AddParam('Center X %', 0, 100, 30); AddParam('Center Y %', 0, 100, 30);
  AddFilter('Canvas Texture', 'Stylize', FltTexture);
  AddParam('Depth', 0, 100, 40); AddSParam('Scale', 1, 10, 2);

  (* Web *)
  AddFilter('Button Bevel', 'Web', FltButtonBevel);
  AddSParam('Width', 1, 100, 10); AddParam('Depth', 0, 100, 60);
  AddFilter('Web-safe Palette', 'Web', FltWebSafe);
  AddParam('Dither', 0, 1, 0);
  (* ---- adjmore (last, so the indices of the others stay) ---- *)
  AddFilter(ShFilterName, 'Adjust', FltShadowHigh);
  AddParam('Shadows', 0, 100, 35); AddParam('Highlights', 0, 100, 0);
  AddSParam('Radius', 0, ShRadiusMax, 30);
  (* ---- end adjmore ---- *)
end;

(* ======================================================================
   Public API
   ====================================================================== *)

function FilterCount: Integer;
begin
  Result := Length(GInfos);
end;

function FilterInfo(Index: Integer): TFilterInfo;
begin
  if (Index >= 0) and (Index < Length(GInfos)) then Result := GInfos[Index]
  else Result := GEmptyInfo;
end;

function FindFilter(const Name: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(GInfos) do
    if SameText(GInfos[I].Name, Name) then Exit(I);
  Result := -1;
end;

procedure GetFilterCategories(List: TStrings);
var
  I: Integer;
begin
  List.Clear;
  for I := 0 to High(GInfos) do
    if List.IndexOf(GInfos[I].Category) < 0 then List.Add(GInfos[I].Category);
end;

function FilterDefaults(Index: Integer): TFilterParamArray;
var
  I: Integer;
  Info: TFilterInfo;
begin
  Result := nil;
  Info := FilterInfo(Index);
  SetLength(Result, Info.ParamCount);
  for I := 0 to Info.ParamCount - 1 do
    Result[I] := Info.Params[I].DefValue;
end;

function ScaleSpatialParams(Index: Integer; const P: array of Single; Scale: Single): TFilterParamArray;
var
  I: Integer;
  Info: TFilterInfo;
  V: Single;
begin
  Result := nil;
  SetLength(Result, Length(P));
  for I := 0 to High(P) do
    Result[I] := P[I];
  if (Index < 0) or (Index >= Length(GInfos)) then Exit;
  Info := GInfos[Index];
  for I := 0 to Min(High(P), Info.ParamCount - 1) do
    if Info.Params[I].Spatial then
    begin
      V := P[I] * Scale;
      if V > Info.Params[I].MaxValue then V := Info.Params[I].MaxValue;
      if V < Info.Params[I].MinValue then V := Info.Params[I].MinValue;
      Result[I] := V;
    end;
end;

procedure ApplyFilter(Index: Integer; Raster: TRaster; Mask: TMask; MaskOffX, MaskOffY: Integer;
  const P: array of Single; const Color: TPixel; Progress: TFilterProgress);
var
  Info: TFilterInfo;
  Prm: TFParams;
  I, X, Y, MX, MY: Integer;
  Orig: TRaster;
  UseMask: Boolean;
  Row, ORow: PPixelArray;
  MRow: PByte;
  M: Byte;
begin
  if (Index < 0) or (Index >= Length(GInfos)) or (Raster = nil) then Exit;
  GProgress := Progress;
  GLastPct := -1;
  if Assigned(GProgress) then
  begin
    GLastPct := 0;
    GProgress(0);
  end;
  try
    if (Raster.Width > 0) and (Raster.Height > 0) then
    begin
      Info := GInfos[Index];
      for I := 0 to 2 do
      begin
        if I < Info.ParamCount then
        begin
          if I <= High(P) then Prm[I] := P[I] else Prm[I] := Info.Params[I].DefValue;
          Prm[I] := ClampF(Prm[I], Info.Params[I].MinValue, Info.Params[I].MaxValue);
        end
        else
          Prm[I] := 0;
      end;
      UseMask := (Mask <> nil) and (Mask.Width > 0) and (Mask.Height > 0) and (not Mask.IsEmpty);
      Orig := nil;
      if UseMask then Orig := Raster.Clone;
      try
        GProcs[Index](Raster, Prm, Color);
        if UseMask then
          for Y := 0 to Raster.Height - 1 do
          begin
            Row := Raster.Scanline(Y);
            ORow := Orig.Scanline(Y);
            MY := Y + MaskOffY;
            if (MY < 0) or (MY >= Mask.Height) then
            begin
              Move(ORow^[0], Row^[0], Raster.Width * SizeOf(TPixel));
              Continue;
            end;
            MRow := Mask.RowPtr(MY);
            for X := 0 to Raster.Width - 1 do
            begin
              MX := X + MaskOffX;
              if (MX < 0) or (MX >= Mask.Width) then M := 0
              else M := PByteArr(MRow)^[MX];
              if M = 0 then Row^[X] := ORow^[X]
              else if M < 255 then Row^[X] := LerpPixel(ORow^[X], Row^[X], M);
            end;
          end;
      finally
        Orig.Free;
      end;
    end;
  finally
    if Assigned(GProgress) then GProgress(100);
    GProgress := nil;
  end;
end;

initialization
  RegisterFilters;

end.
