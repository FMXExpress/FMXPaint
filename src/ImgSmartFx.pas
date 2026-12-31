unit ImgSmartFx;

(*
  FMXPaint - more smart filters (smartplus workstream).

  The Photoshop filters and adjustments a smart object's 'filterFX' list
  can hold beyond the thirteen ImgSmartObj maps itself: their parameters
  as Photoshop writes them in the filter's descriptor (the 'Fltr' object
  of a 'filterFX' item), the same settings as a vector of numbers for
  FMXPaint (the Smart Filters dialog's sliders, the macro commands' p0..
  p9) and the effect that draws them.

  Each entry has an id ('PS:Twirl'; ImgSmartObj stores it as the filter's
  FilterName: older builds do not know the id and keep such a filter
  without drawing it), the name shown ('Twirl'), Photoshop's class
  ('Twrl'), parameter names and ranges, and a kind:

    distortions   Twirl, Pinch, Spherize, Ripple, Wave, ZigZag, Polar
                  Coordinates, Offset - inverse mapping with bilinear
                  sampling of premultiplied colour (edges: transparent,
                  repeated or wrapped as the filter says)
    blur / noise  Lens Blur (an iris polygon of 3..8 sides with blade
                  curvature and rotation, specular highlights, uniform or
                  Gaussian, mono or colour noise - smart15; the depth map
                  is not modelled), Surface Blur, Smart Sharpen, Reduce Noise,
                  Dust & Scratches, Maximum, Minimum, Average
    artistic      Oil Paint (smoothing, strokes along the edges, a lit
                  relief with bristles - smart15, see PsOilPaint),
                  Crystallize (FMXPaint's)
    adjustments   Hue/Saturation, Levels, Curves, Brightness/Contrast,
                  Color Balance, Exposure, Threshold, Posterize,
                  Desaturate, Vibrance, Black & White, Photo Filter,
                  Channel Mixer, Equalize - drawn by ImgAdjust
                  (ApplyAdjustParams), the engine adjustment layers use.
                  The whole setting (curve points, colour ranges, every
                  channel) is kept as ImgAdjust's bytes (the filter's
                  Data); the sliders override its main values.

  Exact: Offset, Average, Maximum / Minimum (square), Dust & Scratches,
  and the adjustments as far as ImgAdjust matches Photoshop (see there).
  Photoshop's own formulas for the distortions, Lens Blur, Surface Blur,
  Smart Sharpen, Reduce Noise and Oil Paint are not published: these are
  close in kind, not equal (a PSD keeps Photoshop's pixels unless the
  render agrees with them, ImgSmartObj).

  smartfx2: Camera Raw Filter, Lens Correction and Liquify are drawn by
  ImgSmartFx2 (approximations, see there).

  Not mapped (listed by SmartFxLeftOut): Shake Reduction, Vanishing Point,
  Adaptive Wide Angle (reasons: ImgSmartFx2.SmartFx2KeptWhy),
  Variations.

  smart13: Shadows/Highlights ('adaptCorrect') is drawn by ImgShadowHigh
  through ImgSmartSh (keys from a Photoshop-made file; the drawing is not
  verified against Photoshop's).

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgPsdDesc;

type
  TSmartFxValues = array of Single;

  TSmartFxKind = (sfTwirl, sfPinch, sfSpherize, sfRipple, sfWave, sfZigZag, sfPolar,
    sfOffset, sfLensBlur, sfSurfaceBlur, sfSmartSharpen, sfReduceNoise, sfDust,
    sfMaximum, sfMinimum, sfAverage, sfOilPaint, sfCrystallize,
    sfCameraRaw, sfLensCorr, sfLiquify, (* smartfx2 (ImgSmartFx2) *)
    sfShadowHigh, (* smart13 (ImgSmartSh) *)
    sfHueSat, sfLevels, sfCurves, sfBrightCon, sfBalance, sfExposure, sfThreshold,
    sfPosterize, sfDesaturate, sfVibrance, sfBlackWhite, sfPhotoFilter, sfMixer,
    sfEqualize);

const
  SmartFxIdPrefix = 'PS:';
  SmartFxMaxParams = 14; (* smartfx2: 14 for Camera Raw's sliders *)

function SmartFxCount: Integer;
function SmartFxName(I: Integer): string;   (* 'Twirl' *)
function SmartFxId(I: Integer): string;     (* 'PS:Twirl' *)
function SmartFxClass(I: Integer): string;  (* 'Twrl' *)
function SmartFxKind(I: Integer): TSmartFxKind;
(* offered in the Smart Filters dialog's Add list (Curves and Channel
   Mixer are read from files only: no sliders hold their settings) *)
function SmartFxAddable(I: Integer): Boolean;
function SmartFxIsAdjustment(I: Integer): Boolean;
function SmartFxFindId(const Id: string): Integer;
(* by name shown or id; -1 when none *)
function SmartFxFindName(const Name: string): Integer;
function SmartFxFindClass(const C: string): Integer;
function SmartFxParamCount(I: Integer): Integer;
function SmartFxParamName(I, K: Integer): string;
procedure SmartFxParamRange(I, K: Integer; out Lo, Hi: Single);
function SmartFxDefaults(I: Integer): TSmartFxValues;

(* Photoshop's 'Fltr' object of a 'filterFX' item to values (and, for the
   adjustments, the whole setting as ImgAdjust bytes) *)
procedure SmartFxFromDesc(I: Integer; Fltr: TPsdDescNode; out V: TSmartFxValues; out Data: TBytes);
(* writes V / Data into Fltr (an 'Objc' of the filter's class): the
   members this unit knows are set, others are kept *)
procedure SmartFxToDesc(I: Integer; const V: TSmartFxValues; const Data: TBytes; Fltr: TPsdDescNode);
(* draws the filter on R in place *)
procedure SmartFxApply(I: Integer; const V: TSmartFxValues; const Data: TBytes; R: TRaster);
(* how far the filter spreads pixels outward (padding for the render) *)
function SmartFxSpread(I: Integer; const V: TSmartFxValues): Integer;
(* a Photoshop filter class this program knows of but does not draw: its
   name, '' for other classes *)
(* smartfx2: False for a filter whose stored data could not be read (a
   Liquify mesh that does not decode): it is kept, not drawn *)
function SmartFxCanDraw(I: Integer; const Data: TBytes): Boolean;
function SmartFxLeftOut(const C: string): string;

(* ---- the effects, for direct use and tests ---- *)
procedure PsTwirl(R: TRaster; AngleDeg: Single);
procedure PsPinch(R: TRaster; Amount: Single);
procedure PsSpherize(R: TRaster; Amount: Single; Mode: Integer);
procedure PsRipple(R: TRaster; Amount: Single; Size: Integer);
procedure PsWave(R: TRaster; Gens, WLMin, WLMax, AmpMin, AmpMax, ScaleH, ScaleV: Single;
  WaveType, Undefined: Integer; Seed: Integer);
procedure PsZigZag(R: TRaster; Amount, Ridges: Single; Style: Integer);
procedure PsPolar(R: TRaster; PolarToRect: Boolean);
(* Undefined: 0 transparent, 1 repeat edge pixels, 2 wrap around *)
procedure PsOffset(R: TRaster; DX, DY: Integer; Undefined: Integer);
procedure PsLensBlur(R: TRaster; Radius, Brightness, Threshold, Noise: Single);
(* smart15: the iris as Photoshop's dialog describes it: Sides (3..8,
   triangle .. octagon), BladeCurv 0..100 (0 the polygon, 100 a disc),
   Rotation (degrees); noise Uniform or Gaussian, Monochromatic or per
   channel. PsLensBlur = a disc with monochromatic uniform noise. *)
procedure PsLensBlurEx(R: TRaster; Radius, Brightness, Threshold, Noise: Single;
  Sides: Integer; BladeCurv, Rotation: Single; Gaussian, Mono: Boolean);
procedure PsSurfaceBlur(R: TRaster; Radius, Threshold: Single);
procedure PsSmartSharpen(R: TRaster; Amount, Radius, NoiseReduction: Single);
procedure PsReduceNoise(R: TRaster; Strength, Preserve, ColorNoise, Sharpen: Single);
procedure PsDustScratches(R: TRaster; Radius, Threshold: Integer);
procedure PsMaxMin(R: TRaster; Radius: Integer; IsMax: Boolean);
procedure PsAverage(R: TRaster);
procedure PsOilPaint(R: TRaster; Stylization, Cleanliness, Scale, Bristle: Single;
  Lighting: Boolean; AngleDeg, Shine: Single);

implementation

uses
  ImgFilters, ImgTone, ImgAdjust, ImgAdjustMore, ImgHueSat,
  ImgSmartFx2, (* smartfx2 *)
  ImgShadowHigh, ImgSmartSh; (* smart13 *)

type
  TParamDef = record
    Name: string;
    Lo, Hi, Def: Single;
  end;

  TFxDef = record
    Name, PsClass: string;
    Kind: TSmartFxKind;
    Addable: Boolean;
    N: Integer;
    P: array[0..SmartFxMaxParams - 1] of TParamDef;
  end;

var
  GDefs: array of TFxDef;

procedure Def(const AName, AClass: string; AKind: TSmartFxKind; AAddable: Boolean);
var
  N: Integer;
begin
  N := Length(GDefs);
  SetLength(GDefs, N + 1);
  GDefs[N].Name := AName;
  GDefs[N].PsClass := AClass;
  GDefs[N].Kind := AKind;
  GDefs[N].Addable := AAddable;
  GDefs[N].N := 0;
end;

procedure Par(const AName: string; ALo, AHi, ADef: Single);
var
  N, K: Integer;
begin
  N := High(GDefs);
  K := GDefs[N].N;
  GDefs[N].P[K].Name := AName;
  GDefs[N].P[K].Lo := ALo;
  GDefs[N].P[K].Hi := AHi;
  GDefs[N].P[K].Def := ADef;
  GDefs[N].N := K + 1;
end;

procedure BuildDefs;
var
  K: Integer; (* smartfx2 *)
  Lo, Hi: Single;
begin
  Def('Twirl', 'Twrl', sfTwirl, True);
  Par('Angle', -999, 999, 50);
  Def('Pinch', 'Pnch', sfPinch, True);
  Par('Amount %', -100, 100, 50);
  Def('Spherize', 'Sphr', sfSpherize, True);
  Par('Amount %', -100, 100, 100); Par('Mode (0 normal, 1 horizontal, 2 vertical)', 0, 2, 0);
  Def('Ripple', 'Rple', sfRipple, True);
  Par('Amount %', -999, 999, 100); Par('Size (0 small, 1 medium, 2 large)', 0, 2, 1);
  Def('Wave', 'Wave', sfWave, True);
  Par('Generators', 1, 999, 5); Par('Wavelength min', 1, 998, 10); Par('Wavelength max', 2, 999, 120);
  Par('Amplitude min', 1, 998, 5); Par('Amplitude max', 2, 999, 35); Par('Scale horizontal %', 1, 100, 100);
  Par('Scale vertical %', 1, 100, 100); Par('Type (0 sine, 1 triangle, 2 square)', 0, 2, 0);
  Par('Edges (0 wrap, 1 repeat)', 0, 1, 1); Par('Seed', 0, 99999, 1);
  Def('ZigZag', 'ZgZg', sfZigZag, True);
  Par('Amount', -100, 100, 10); Par('Ridges', 0, 20, 5);
  Par('Style (0 pond ripples, 1 out from centre, 2 around centre)', 0, 2, 0);
  Def('Polar Coordinates', 'Plr ', sfPolar, True);
  Par('Polar to rectangular (0 / 1)', 0, 1, 0);
  Def('Offset', 'Ofst', sfOffset, True);
  Par('Horizontal', -30000, 30000, 10); Par('Vertical', -30000, 30000, 10);
  Par('Edges (0 transparent, 1 repeat, 2 wrap)', 0, 2, 2);
  Def('Lens Blur', 'Bokh', sfLensBlur, True);
  Par('Radius', 0, 100, 15); Par('Specular brightness', 0, 100, 0); Par('Specular threshold', 0, 255, 255);
  Par('Noise', 0, 100, 0);
  (* smart15: the iris and the noise's kind *)
  Par('Iris sides (3 triangle .. 8 octagon)', 3, 8, 6); Par('Blade curvature', 0, 100, 0);
  Par('Iris rotation', 0, 360, 0); Par('Noise Gaussian (0 / 1)', 0, 1, 0);
  Par('Noise monochromatic (0 / 1)', 0, 1, 0);
  Def('Surface Blur', 'surfaceBlur', sfSurfaceBlur, True);
  Par('Radius', 1, 100, 5); Par('Threshold', 2, 255, 15);
  Def('Smart Sharpen', 'smartSharpen', sfSmartSharpen, True);
  Par('Amount %', 1, 500, 100); Par('Radius', 0.1, 64, 1); Par('Reduce noise %', 0, 100, 10);
  Def('Reduce Noise', 'denoise', sfReduceNoise, True);
  Par('Strength', 0, 10, 6); Par('Preserve details %', 0, 100, 60); Par('Reduce colour noise %', 0, 100, 45);
  Par('Sharpen details %', 0, 100, 25);
  Def('Dust & Scratches', 'DstS', sfDust, True);
  Par('Radius', 1, 100, 1); Par('Threshold', 0, 255, 0);
  Def('Maximum', 'Mxm ', sfMaximum, True);
  Par('Radius', 1, 500, 1);
  Def('Minimum', 'Mnm ', sfMinimum, True);
  Par('Radius', 1, 500, 1);
  Def('Average', 'Avrg', sfAverage, True);
  Def('Oil Paint', 'oilPaint', sfOilPaint, True);
  Par('Stylization', 0.1, 10, 4); Par('Cleanliness', 0, 10, 5); Par('Scale', 0.1, 10, 1);
  Par('Bristle detail', 0, 10, 0); Par('Lighting (0 / 1)', 0, 1, 1); Par('Angle', -180, 180, -60);
  Par('Shine', 0, 10, 1);
  Def('Crystallize', 'Crst', sfCrystallize, True);
  Par('Cell size', 3, 100, 10);
  (* ---- smartfx2 ---- *)
  Def('Camera Raw Filter', 'Adobe Camera Raw Filter', sfCameraRaw, True);
  for K := 0 to CrsSliderCount - 1 do
  begin
    CrsRange(K, Lo, Hi);
    Par(CrsName(K), Lo, Hi, CrsDefaults.V[K]);
  end;
  Def('Lens Correction', 'LnCr', sfLensCorr, True); (* smartui: Photoshop's class, as files hold it *)
  Par('Remove distortion', -100, 100, 0); Par('Vertical perspective', -100, 100, 0);
  Par('Horizontal perspective', -100, 100, 0); Par('Angle', -360, 360, 0); Par('Scale %', 50, 150, 100);
  Par('Red / cyan fringe', -100, 100, 0); Par('Blue / yellow fringe', -100, 100, 0);
  Par('Vignette amount', -100, 100, 0); Par('Vignette midpoint', 0, 100, 50);
  Par('Edges (0 transparent, 1 extend)', 0, 1, 0);
  Def('Liquify', 'LqFy', sfLiquify, True); (* smartui: added with its editor *)
  (* ---- smart13: Shadows/Highlights (ImgSmartSh) ---- *)
  Def('Shadows/Highlights', SmartShClass, sfShadowHigh, True);
  Par('Shadows amount %', 0, 100, 35); Par('Shadows tone %', 0, 100, 50); Par('Shadows radius', 0, 2500, 30);
  Par('Highlights amount %', 0, 100, 0); Par('Highlights tone %', 0, 100, 50); Par('Highlights radius', 0, 2500, 30);
  Par('Color', -100, 100, 20); Par('Midtone', -100, 100, 0); Par('Black clip %', 0, 50, 0.01);
  Par('White clip %', 0, 50, 0.01);
  (* ---- end smart13 ---- *)
  (* ---- end smartfx2 ---- *)
  (* adjustments *)
  Def('Hue/Saturation', 'HStr', sfHueSat, True);
  Par('Hue', -180, 180, 0); Par('Saturation', -100, 100, 0); Par('Lightness', -100, 100, 0);
  Def('Levels', 'Lvls', sfLevels, True);
  Par('Input black', 0, 253, 0); Par('Input white', 2, 255, 255); Par('Gamma', 0.1, 9.99, 1);
  Def('Curves', 'Crvs', sfCurves, False);
  Def('Brightness/Contrast', 'BrgC', sfBrightCon, True);
  Par('Brightness', -150, 150, 0); Par('Contrast', -100, 100, 0); Par('Use legacy (0 / 1)', 0, 1, 0);
  Def('Color Balance', 'ClrB', sfBalance, True);
  Par('Cyan - Red', -100, 100, 0); Par('Magenta - Green', -100, 100, 0); Par('Yellow - Blue', -100, 100, 0);
  Par('Preserve luminosity (0 / 1)', 0, 1, 1);
  Def('Exposure', 'Exps', sfExposure, True);
  Par('Exposure', -20, 20, 0); Par('Offset', -0.5, 0.5, 0); Par('Gamma', 0.01, 9.99, 1);
  Def('Threshold', 'Thrs', sfThreshold, True);
  Par('Level', 1, 255, 128);
  Def('Posterize', 'Pstr', sfPosterize, True);
  Par('Levels', 2, 255, 4);
  Def('Desaturate', 'Dstt', sfDesaturate, True);
  Def('Vibrance', 'vibrance', sfVibrance, True);
  Par('Vibrance', -100, 100, 0); Par('Saturation', -100, 100, 0);
  Def('Black & White', 'BanW', sfBlackWhite, True);
  Par('Reds', -200, 300, 40); Par('Yellows', -200, 300, 60); Par('Greens', -200, 300, 40);
  Par('Cyans', -200, 300, 60); Par('Blues', -200, 300, 20); Par('Magentas', -200, 300, 80);
  Def('Photo Filter', 'photoFilter', sfPhotoFilter, True);
  Par('Density %', 1, 100, 25); Par('Preserve luminosity (0 / 1)', 0, 1, 1);
  Def('Channel Mixer', 'ChnM', sfMixer, False);
  Def('Equalize', 'Eqlz', sfEqualize, True);
end;

function SmartFxCount: Integer;
begin
  Result := Length(GDefs);
end;

function Valid(I: Integer): Boolean;
begin
  Result := (I >= 0) and (I < Length(GDefs));
end;

function SmartFxName(I: Integer): string;
begin
  if Valid(I) then Result := GDefs[I].Name else Result := '';
end;

function SmartFxId(I: Integer): string;
begin
  if Valid(I) then Result := SmartFxIdPrefix + GDefs[I].Name else Result := '';
end;

function SmartFxClass(I: Integer): string;
begin
  if Valid(I) then Result := GDefs[I].PsClass else Result := '';
end;

function SmartFxKind(I: Integer): TSmartFxKind;
begin
  if Valid(I) then Result := GDefs[I].Kind else Result := sfTwirl;
end;

function SmartFxAddable(I: Integer): Boolean;
begin
  Result := Valid(I) and GDefs[I].Addable;
end;

function SmartFxIsAdjustment(I: Integer): Boolean;
begin
  Result := Valid(I) and (GDefs[I].Kind >= sfHueSat);
end;

function SmartFxFindId(const Id: string): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to High(GDefs) do
    if SameText(SmartFxIdPrefix + GDefs[I].Name, Id) then Exit(I);
end;

function SmartFxFindName(const Name: string): Integer;
var
  I: Integer;
begin
  Result := SmartFxFindId(Name);
  if Result >= 0 then Exit;
  for I := 0 to High(GDefs) do
    if SameText(GDefs[I].Name, Name) then Exit(I);
end;

function SmartFxFindClass(const C: string): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to High(GDefs) do
    if GDefs[I].PsClass = C then Exit(I);
  (* ---- smartfx2: other spellings of the class ---- *)
  if (C = 'lensCorrection') or (C = 'Adobe Lens Correction') then Result := SmartFxFindClass('LnCr')
  else if C = 'liquify' then Result := SmartFxFindClass('LqFy');
  (* ---- end smartfx2 ---- *)
end;

function SmartFxParamCount(I: Integer): Integer;
begin
  if Valid(I) then Result := GDefs[I].N else Result := 0;
end;

function SmartFxParamName(I, K: Integer): string;
begin
  Result := '';
  if Valid(I) and (K >= 0) and (K < GDefs[I].N) then Result := GDefs[I].P[K].Name;
end;

procedure SmartFxParamRange(I, K: Integer; out Lo, Hi: Single);
begin
  Lo := 0;
  Hi := 100;
  if Valid(I) and (K >= 0) and (K < GDefs[I].N) then
  begin
    Lo := GDefs[I].P[K].Lo;
    Hi := GDefs[I].P[K].Hi;
  end;
end;

function SmartFxDefaults(I: Integer): TSmartFxValues;
var
  K: Integer;
begin
  Result := nil;
  if not Valid(I) then Exit;
  SetLength(Result, GDefs[I].N);
  for K := 0 to GDefs[I].N - 1 do Result[K] := GDefs[I].P[K].Def;
end;

function SmartFxLeftOut(const C: string): string;
begin
  if (C = 'LqFy') or (C = 'liquify') then Result := 'Liquify' (* smartfx2: drawn when its mesh decodes *)
  else if (C = 'shakeReduction') or (C = 'ShkR') then Result := 'Shake Reduction'
  else if (C = 'VnPt') or (C = 'vanishingPoint') then Result := 'Vanishing Point'
  else if C = 'Vrtn' then Result := 'Variations'
  else if (C = 'adaptiveWideAngle') or (C = 'AdWA') or SameText(C, '22C3EEBF-A978-4ca9-91DF-E4F0CCEE5ACE') then
    Result := 'Adaptive Wide Angle' (* smartui: ag-psd's class id *)
  else Result := '';
end;

(* ====================================================================== *)
(* premultiplied float planes and sampling                                 *)
(* ====================================================================== *)

type
  TFArr = array of Single;
  TPlane = record
    W, H: Integer;
    D: TFArr;     (* R, G, B, A premultiplied, 0..255 *)
  end;
  TC4 = array[0..3] of Single;

function ToPlane(R: TRaster): TPlane;
var
  X, Y, I: Integer;
  P: PPixel;
  A: Single;
begin
  Result.W := R.Width;
  Result.H := R.Height;
  SetLength(Result.D, 4 * R.Width * R.Height);
  I := 0;
  for Y := 0 to R.Height - 1 do
  begin
    if R.Width = 0 then Break;
    P := R.PixelPtr(0, Y);
    for X := 0 to R.Width - 1 do
    begin
      A := P^.A / 255;
      Result.D[I] := P^.R * A;
      Result.D[I + 1] := P^.G * A;
      Result.D[I + 2] := P^.B * A;
      Result.D[I + 3] := P^.A;
      Inc(I, 4);
      Inc(P);
    end;
  end;
end;

procedure FromPlane(const Pl: TPlane; R: TRaster);
var
  X, Y, I: Integer;
  P: PPixel;
  A, K: Single;
begin
  I := 0;
  for Y := 0 to R.Height - 1 do
  begin
    if R.Width = 0 then Break;
    P := R.PixelPtr(0, Y);
    for X := 0 to R.Width - 1 do
    begin
      A := Pl.D[I + 3];
      if A <= 0.5 then
        P^ := MakePixel(0, 0, 0, 0)
      else
      begin
        K := 255 / A;
        P^.R := ClampF255(Pl.D[I] * K);
        P^.G := ClampF255(Pl.D[I + 1] * K);
        P^.B := ClampF255(Pl.D[I + 2] * K);
        P^.A := ClampF255(A);
      end;
      Inc(I, 4);
      Inc(P);
    end;
  end;
end;

const
  edTransparent = 0;
  edClamp = 1;
  edWrap = 2;

procedure Fetch(const Pl: TPlane; X, Y, Edge: Integer; var C: TC4; Wt: Single);
var
  I: Integer;
begin
  if (X < 0) or (Y < 0) or (X >= Pl.W) or (Y >= Pl.H) then
  begin
    case Edge of
      edClamp:
        begin
          X := EnsureRange(X, 0, Pl.W - 1);
          Y := EnsureRange(Y, 0, Pl.H - 1);
        end;
      edWrap:
        begin
          X := X mod Pl.W;
          if X < 0 then Inc(X, Pl.W);
          Y := Y mod Pl.H;
          if Y < 0 then Inc(Y, Pl.H);
        end;
    else
      Exit;
    end;
  end;
  I := 4 * (Y * Pl.W + X);
  C[0] := C[0] + Pl.D[I] * Wt;
  C[1] := C[1] + Pl.D[I + 1] * Wt;
  C[2] := C[2] + Pl.D[I + 2] * Wt;
  C[3] := C[3] + Pl.D[I + 3] * Wt;
end;

(* bilinear at (X, Y); pixel centres at i + 0.5 *)
procedure Sample(const Pl: TPlane; X, Y: Double; Edge: Integer; out C: TC4);
var
  FX, FY, TX, TY: Double;
  IX, IY: Integer;
begin
  C[0] := 0; C[1] := 0; C[2] := 0; C[3] := 0;
  if (Pl.W = 0) or (Pl.H = 0) then Exit;
  FX := X - 0.5;
  FY := Y - 0.5;
  if (Abs(FX) > 1E7) or (Abs(FY) > 1E7) then Exit;
  IX := Floor(FX);
  IY := Floor(FY);
  TX := FX - IX;
  TY := FY - IY;
  if TX < 1E-9 then TX := 0;
  if TY < 1E-9 then TY := 0;
  Fetch(Pl, IX, IY, Edge, C, (1 - TX) * (1 - TY));
  if TX > 0 then Fetch(Pl, IX + 1, IY, Edge, C, TX * (1 - TY));
  if TY > 0 then
  begin
    Fetch(Pl, IX, IY + 1, Edge, C, (1 - TX) * TY);
    if TX > 0 then Fetch(Pl, IX + 1, IY + 1, Edge, C, TX * TY);
  end;
end;

(* ====================================================================== *)
(* distortions                                                             *)
(* ====================================================================== *)

type
  TWaveGen = record
    LX, LY, AX, AY, PX, PY: Double; (* wavelength, amplitude, phase for x / y displacement *)
  end;
  TWaveGens = array of TWaveGen;

  TMapCtx = record
    Kind: TSmartFxKind;
    W, H: Integer;
    CX, CY, RX, RY, R: Double;
    A0, A1, A2: Double;
    I0, I1: Integer;
    Gens: TWaveGens;
  end;

function WaveFn(T: Double; Typ: Integer): Double;
var
  S: Double;
begin
  S := Sin(T);
  case Typ of
    1: Result := 2 / Pi * ArcSin(EnsureRange(S, -1, 1));
    2: if S >= 0 then Result := 1 else Result := -1;
  else
    Result := S;
  end;
end;

(* source position of output point (X, Y); False = the pixel stays *)
function MapSrc(const C: TMapCtx; X, Y: Double; out SX, SY: Double): Boolean;
var
  DX, DY, NX, NY, D, F, T, Th, RS: Double;
  G: Integer;
begin
  SX := X;
  SY := Y;
  Result := True;
  DX := X - C.CX;
  DY := Y - C.CY;
  case C.Kind of
    sfTwirl:
      begin
        D := Sqrt(DX * DX + DY * DY);
        if (D >= C.R) or (C.R <= 0) then Exit(False);
        T := 1 - D / C.R;
        Th := C.A0 * T * T;
        SX := C.CX + DX * Cos(Th) + DY * Sin(Th);
        SY := C.CY - DX * Sin(Th) + DY * Cos(Th);
      end;
    sfPinch:
      begin
        if (C.RX <= 0) or (C.RY <= 0) then Exit(False);
        NX := DX / C.RX;
        NY := DY / C.RY;
        D := Sqrt(NX * NX + NY * NY);
        if (D >= 1) or (D < 1E-9) then Exit(False);
        F := Power(Sin(Pi / 2 * D), -C.A0);
        SX := C.CX + DX * F;
        SY := C.CY + DY * F;
      end;
    sfSpherize:
      begin
        if (C.RX <= 0) or (C.RY <= 0) then Exit(False);
        NX := DX / C.RX;
        NY := DY / C.RY;
        case C.I0 of
          1: D := Abs(NX);
          2: D := Abs(NY);
        else
          D := Sqrt(NX * NX + NY * NY);
        end;
        if (D >= 1) or (D < 1E-9) then Exit(False);
        (* A0 > 0 bulges (the centre grows): source radius d^(1+a);
           A0 < 0 pinches: d^(1/(1-a)) *)
        if C.A0 >= 0 then RS := Power(D, 1 + C.A0) else RS := Power(D, 1 / (1 - C.A0));
        F := RS / D;
        case C.I0 of
          1: SX := C.CX + DX * F;
          2: SY := C.CY + DY * F;
        else
          begin
            SX := C.CX + DX * F;
            SY := C.CY + DY * F;
          end;
        end;
      end;
    sfRipple:
      begin
        (* A0 amplitude in pixels, A1 wavelength *)
        SX := X + C.A0 * Sin(2 * Pi * Y / C.A1);
        SY := Y + C.A0 * Sin(2 * Pi * X / C.A1);
      end;
    sfWave:
      begin
        NX := 0;
        NY := 0;
        for G := 0 to High(C.Gens) do
        begin
          NX := NX + C.Gens[G].AX * WaveFn(2 * Pi * Y / C.Gens[G].LX + C.Gens[G].PX, C.I0);
          NY := NY + C.Gens[G].AY * WaveFn(2 * Pi * X / C.Gens[G].LY + C.Gens[G].PY, C.I0);
        end;
        if Length(C.Gens) > 0 then
        begin
          NX := NX / Length(C.Gens);
          NY := NY / Length(C.Gens);
        end;
        SX := X + NX * C.A0;
        SY := Y + NY * C.A1;
      end;
    sfZigZag:
      begin
        D := Sqrt(DX * DX + DY * DY);
        if (D >= C.R) or (C.R <= 0) or (D < 1E-9) then Exit(False);
        T := D / C.R;
        F := C.A0 * Sin(2 * Pi * C.A1 * T) * (1 - T);
        Th := ArcTan2(DY, DX);
        RS := D;
        (* 0 pond ripples: radius and angle; 1 out from centre: radius;
           2 around centre: angle *)
        if C.I0 <> 2 then RS := D + F * C.R * 0.1;
        if C.I0 <> 1 then Th := Th + F * 0.5;
        SX := C.CX + RS * Cos(Th);
        SY := C.CY + RS * Sin(Th);
      end;
    sfPolar:
      begin
        if C.I0 = 0 then
        begin
          (* rectangular to polar: the top row goes to the centre, the
             left edge to 12 o'clock, going clockwise *)
          if (C.RX <= 0) or (C.RY <= 0) then Exit(False);
          NX := DX / C.RX;
          NY := DY / C.RY;
          D := Sqrt(NX * NX + NY * NY);
          Th := ArcTan2(NX, -NY);
          if Th < 0 then Th := Th + 2 * Pi;
          SX := Th / (2 * Pi) * C.W;
          SY := D * C.H;
        end
        else
        begin
          (* polar to rectangular *)
          Th := X / C.W * 2 * Pi;
          D := Y / C.H;
          SX := C.CX + D * C.RX * Sin(Th);
          SY := C.CY - D * C.RY * Cos(Th);
        end;
      end;
  else
    Result := False;
  end;
end;

procedure Distort(R: TRaster; const C: TMapCtx; Edge: Integer);
var
  Pl: TPlane;
  X, Y, I: Integer;
  SX, SY: Double;
  Col: TC4;
  P: PPixel;
  A, K: Single;
begin
  if (R.Width = 0) or (R.Height = 0) then Exit;
  Pl := ToPlane(R);
  for Y := 0 to R.Height - 1 do
  begin
    P := R.PixelPtr(0, Y);
    for X := 0 to R.Width - 1 do
    begin
      if MapSrc(C, X + 0.5, Y + 0.5, SX, SY) then
      begin
        if C.Kind = sfPolar then
        begin
          (* the angle wraps, the radius repeats the last row *)
          Sample(Pl, SX, EnsureRange(SY, 0.5, R.Height - 0.5), edWrap, Col);
        end
        else
          Sample(Pl, SX, SY, Edge, Col);
        A := Col[3];
        if A <= 0.5 then P^ := MakePixel(0, 0, 0, 0)
        else
        begin
          K := 255 / A;
          P^.R := ClampF255(Col[0] * K);
          P^.G := ClampF255(Col[1] * K);
          P^.B := ClampF255(Col[2] * K);
          P^.A := ClampF255(A);
        end;
      end
      else
      begin
        I := 4 * (Y * R.Width + X);
        A := Pl.D[I + 3];
        if A > 0.5 then
        begin
          K := 255 / A;
          P^.R := ClampF255(Pl.D[I] * K);
          P^.G := ClampF255(Pl.D[I + 1] * K);
          P^.B := ClampF255(Pl.D[I + 2] * K);
        end;
      end;
      Inc(P);
    end;
  end;
end;

function Ctx(R: TRaster; K: TSmartFxKind): TMapCtx;
begin
  Result.Kind := K;
  Result.W := R.Width;
  Result.H := R.Height;
  Result.CX := R.Width / 2;
  Result.CY := R.Height / 2;
  Result.RX := R.Width / 2;
  Result.RY := R.Height / 2;
  Result.R := Min(R.Width, R.Height) / 2;
  Result.A0 := 0;
  Result.A1 := 0;
  Result.A2 := 0;
  Result.I0 := 0;
  Result.I1 := 0;
  Result.Gens := nil;
end;

procedure PsTwirl(R: TRaster; AngleDeg: Single);
var
  C: TMapCtx;
begin
  if AngleDeg = 0 then Exit;
  C := Ctx(R, sfTwirl);
  C.A0 := AngleDeg * Pi / 180;
  Distort(R, C, edClamp);
end;

procedure PsPinch(R: TRaster; Amount: Single);
var
  C: TMapCtx;
begin
  if Amount = 0 then Exit;
  C := Ctx(R, sfPinch);
  C.A0 := EnsureRange(Amount, -100, 100) / 100;
  Distort(R, C, edClamp);
end;

procedure PsSpherize(R: TRaster; Amount: Single; Mode: Integer);
var
  C: TMapCtx;
begin
  if Amount = 0 then Exit;
  C := Ctx(R, sfSpherize);
  C.A0 := EnsureRange(Amount, -100, 100) / 100;
  C.I0 := EnsureRange(Mode, 0, 2);
  Distort(R, C, edClamp);
end;

procedure PsRipple(R: TRaster; Amount: Single; Size: Integer);
const
  Lens: array[0..2] of Double = (8, 16, 32);
var
  C: TMapCtx;
begin
  if Amount = 0 then Exit;
  C := Ctx(R, sfRipple);
  C.A1 := Lens[EnsureRange(Size, 0, 2)];
  C.A0 := Amount / 100 * C.A1 * 0.15;
  Distort(R, C, edClamp);
end;

(* a small generator of its own, so a seed always gives the same waves *)
function NextRand(var S: Cardinal): Double;
begin
  S := S * 1664525 + 1013904223;
  Result := (S shr 8) / 16777216.0;
end;

procedure PsWave(R: TRaster; Gens, WLMin, WLMax, AmpMin, AmpMax, ScaleH, ScaleV: Single;
  WaveType, Undefined: Integer; Seed: Integer);
var
  C: TMapCtx;
  G, N: Integer;
  S: Cardinal;
  Lo, Hi: Single;
begin
  C := Ctx(R, sfWave);
  N := EnsureRange(Round(Gens), 1, 999);
  SetLength(C.Gens, N);
  S := Cardinal(Seed) * 2654435761 + 12345;
  Lo := Max(1, Min(WLMin, WLMax));
  Hi := Max(Lo, Max(WLMin, WLMax));
  for G := 0 to N - 1 do
  begin
    C.Gens[G].LX := Lo + (Hi - Lo) * NextRand(S);
    C.Gens[G].LY := Lo + (Hi - Lo) * NextRand(S);
    C.Gens[G].PX := 2 * Pi * NextRand(S);
    C.Gens[G].PY := 2 * Pi * NextRand(S);
  end;
  Lo := Max(0, Min(AmpMin, AmpMax));
  Hi := Max(Lo, Max(AmpMin, AmpMax));
  for G := 0 to N - 1 do
  begin
    C.Gens[G].AX := Lo + (Hi - Lo) * NextRand(S);
    C.Gens[G].AY := Lo + (Hi - Lo) * NextRand(S);
  end;
  C.A0 := EnsureRange(ScaleH, 0, 100) / 100;
  C.A1 := EnsureRange(ScaleV, 0, 100) / 100;
  C.I0 := EnsureRange(WaveType, 0, 2);
  if Undefined = 0 then Distort(R, C, edWrap) else Distort(R, C, edClamp);
end;

procedure PsZigZag(R: TRaster; Amount, Ridges: Single; Style: Integer);
var
  C: TMapCtx;
begin
  if (Amount = 0) or (Ridges <= 0) then Exit;
  C := Ctx(R, sfZigZag);
  C.A0 := EnsureRange(Amount, -100, 100) / 100;
  C.A1 := Ridges;
  C.I0 := EnsureRange(Style, 0, 2);
  Distort(R, C, edClamp);
end;

procedure PsPolar(R: TRaster; PolarToRect: Boolean);
var
  C: TMapCtx;
begin
  C := Ctx(R, sfPolar);
  if PolarToRect then C.I0 := 1;
  Distort(R, C, edClamp);
end;

procedure PsOffset(R: TRaster; DX, DY: Integer; Undefined: Integer);
var
  S: TRaster;
  X, Y, SX, SY, W, H: Integer;
begin
  W := R.Width;
  H := R.Height;
  if (W = 0) or (H = 0) or ((DX = 0) and (DY = 0)) then Exit;
  S := R.Clone;
  try
    for Y := 0 to H - 1 do
      for X := 0 to W - 1 do
      begin
        SX := X - DX;
        SY := Y - DY;
        if (SX < 0) or (SY < 0) or (SX >= W) or (SY >= H) then
        begin
          case Undefined of
            1:
              begin
                SX := EnsureRange(SX, 0, W - 1);
                SY := EnsureRange(SY, 0, H - 1);
              end;
            2:
              begin
                SX := SX mod W;
                if SX < 0 then Inc(SX, W);
                SY := SY mod H;
                if SY < 0 then Inc(SY, H);
              end;
          else
            begin
              R[X, Y] := MakePixel(0, 0, 0, 0);
              Continue;
            end;
          end;
        end;
        R[X, Y] := S[SX, SY];
      end;
  finally
    S.Free;
  end;
end;

(* ====================================================================== *)
(* blur, noise, sharpen                                                    *)
(* ====================================================================== *)

function PixLum(const P: TPixel): Single;
begin
  Result := 0.299 * P.R + 0.587 * P.G + 0.114 * P.B;
end;

procedure PsLensBlur(R: TRaster; Radius, Brightness, Threshold, Noise: Single);
begin
  PsLensBlurEx(R, Radius, Brightness, Threshold, Noise, 6, 100, 0, False, True);
end;

(* ---- smart15: the iris polygon's row spans (convex: one span a row) ---- *)
procedure IrisSpans(RR, Sides: Integer; Curv, RotDeg: Single; var SL, SR: array of Integer; out Area: Single);
var
  DY, DX, N: Integer;
  Ap, Th, Seg, Rp, Rad, Ro, C: Double;
begin
  N := EnsureRange(Sides, 3, 8);
  C := EnsureRange(Curv, 0, 100) / 100;
  Seg := 2 * Pi / N;
  Ap := Cos(Pi / N);
  Ro := RR + 0.5;
  Area := 0;
  for DY := -RR to RR do
  begin
    SL[DY + RR] := 1;
    SR[DY + RR] := 0;
    for DX := -RR to RR do
    begin
      Th := ArcTan2(DY, DX) - RotDeg * Pi / 180 - Pi / 2;
      Th := Th - Seg * Floor(Th / Seg);
      Rp := Ro * Ap / Cos(Th - Seg / 2);
      Rad := (1 - C) * Rp + C * Ro;
      if Sqrt(DX * DX + DY * DY) <= Rad then
      begin
        if SL[DY + RR] > SR[DY + RR] then SL[DY + RR] := DX;
        SR[DY + RR] := DX;
      end;
    end;
    if SR[DY + RR] >= SL[DY + RR] then Area := Area + SR[DY + RR] - SL[DY + RR] + 1;
  end;
end;

function GaussRand(var S: Cardinal): Single;
var
  U1, U2: Single;
begin
  U1 := Max(1E-7, NextRand(S));
  U2 := NextRand(S);
  Result := Sqrt(-2 * Ln(U1)) * Cos(2 * Pi * U2);
end;
(* ---- end smart15 ---- *)

procedure PsLensBlurEx(R: TRaster; Radius, Brightness, Threshold, Noise: Single;
  Sides: Integer; BladeCurv, Rotation: Single; Gaussian, Mono: Boolean);
var
  Pl, Out: TPlane;
  Pre: TFArr;
  W, H, X, Y, DY, RR, I, C, X0, X1, Row, N: Integer;
  Boost, Area, Lum, V: Single;
  Acc: TC4;
  S: Cardinal;
  P: PPixel;
  Spans: array of Integer;
  SLs, SRs: array of Integer; (* smart15 *)
  VC: array[0..2] of Single;
begin
  W := R.Width;
  H := R.Height;
  if (W = 0) or (H = 0) then Exit;
  RR := Round(EnsureRange(Radius, 0, 100));
  Pl := ToPlane(R);
  (* specular highlights: bright pixels get brighter before the blur *)
  if (Brightness > 0) and (Threshold < 255) then
  begin
    Boost := 1 + Brightness / 100 * 4;
    for I := 0 to W * H - 1 do
      if Pl.D[4 * I + 3] > 0 then
      begin
        Lum := (0.299 * Pl.D[4 * I] + 0.587 * Pl.D[4 * I + 1] + 0.114 * Pl.D[4 * I + 2]) * 255 /
          Pl.D[4 * I + 3];
        if Lum >= Threshold then
          for C := 0 to 2 do Pl.D[4 * I + C] := Pl.D[4 * I + C] * Boost;
      end;
  end;
  if RR >= 1 then
  begin
    (* disc kernel: per row, prefix sums; the half width of each row *)
    SetLength(Spans, 2 * RR + 1);
    SetLength(SLs, 2 * RR + 1);
    SetLength(SRs, 2 * RR + 1);
    Area := 0;
    if BladeCurv >= 100 then
      for DY := -RR to RR do
      begin
        Spans[DY + RR] := Trunc(Sqrt(Max(0, RR * RR + 0.5 * RR - DY * DY)));
        SLs[DY + RR] := -Spans[DY + RR];
        SRs[DY + RR] := Spans[DY + RR];
        Area := Area + 2 * Spans[DY + RR] + 1;
      end
    else
      IrisSpans(RR, Sides, BladeCurv, Rotation, SLs, SRs, Area); (* smart15 *)
    if Area < 1 then Area := 1;
    SetLength(Pre, 4 * (W + 1) * H);
    for Y := 0 to H - 1 do
    begin
      Row := 4 * (W + 1) * Y;
      for C := 0 to 3 do Pre[Row + C] := 0;
      for X := 0 to W - 1 do
        for C := 0 to 3 do
          Pre[Row + 4 * (X + 1) + C] := Pre[Row + 4 * X + C] + Pl.D[4 * (Y * W + X) + C];
    end;
    Out.W := W;
    Out.H := H;
    SetLength(Out.D, 4 * W * H);
    for Y := 0 to H - 1 do
      for X := 0 to W - 1 do
      begin
        Acc[0] := 0; Acc[1] := 0; Acc[2] := 0; Acc[3] := 0;
        for DY := -RR to RR do
        begin
          if (Y + DY < 0) or (Y + DY >= H) then Continue;
          if SRs[DY + RR] < SLs[DY + RR] then Continue;
          X0 := Max(0, X + SLs[DY + RR]);
          X1 := Min(W - 1, X + SRs[DY + RR]);
          if X1 < X0 then Continue;
          Row := 4 * (W + 1) * (Y + DY);
          for C := 0 to 3 do
            Acc[C] := Acc[C] + Pre[Row + 4 * (X1 + 1) + C] - Pre[Row + 4 * X0 + C];
        end;
        for C := 0 to 3 do Out.D[4 * (Y * W + X) + C] := Acc[C] / Area;
      end;
    Pl := Out;
  end;
  (* the boost can push colour past the alpha: clamp premultiplied *)
  for I := 0 to W * H - 1 do
    for C := 0 to 2 do
      if Pl.D[4 * I + C] > Pl.D[4 * I + 3] * 255 / 255 then Pl.D[4 * I + C] := Pl.D[4 * I + 3];
  FromPlane(Pl, R);
  if Noise > 0 then
  begin
    S := 4242;
    N := Round(Noise * 2.55);
    for Y := 0 to H - 1 do
    begin
      P := R.PixelPtr(0, Y);
      for X := 0 to W - 1 do
      begin
        if P^.A > 0 then
        begin
          (* smart15: uniform (width N) or Gaussian (the same spread),
             one value for the three channels or one each *)
          for C := 0 to 2 do
            if (C = 0) or not Mono then
            begin
              if Gaussian then VC[C] := GaussRand(S) * N / Sqrt(12)
              else VC[C] := (NextRand(S) - 0.5) * N;
            end
            else VC[C] := VC[0];
          V := VC[0];
          P^.R := ClampF255(P^.R + V);
          P^.G := ClampF255(P^.G + VC[1]);
          P^.B := ClampF255(P^.B + VC[2]);
        end;
        Inc(P);
      end;
    end;
  end;
end;

(* Surface Blur: in a (2r+1)^2 window, each pixel weighs
   max(0, 1 - |v - centre| / (2.5 * threshold)) per channel (times its
   alpha); a sliding histogram per channel keeps it independent of r *)
procedure PsSurfaceBlur(R: TRaster; Radius, Threshold: Single);
var
  Src: TRaster;
  W, H, X, Y, RR, C, V, Lo, Hi, YY, XX: Integer;
  Hist: array[0..2, 0..255] of Integer;
  Wt: array[0..510] of Single;
  T25, Sum, SumW, F: Single;
  P: PPixel;
  Q: TPixel;

  procedure AddCol(CX, Sign: Integer);
  var
    J: Integer;
    S: TPixel;
  begin
    if (CX < 0) or (CX >= W) then Exit;
    for J := Max(0, Y - RR) to Min(H - 1, Y + RR) do
    begin
      S := Src[CX, J];
      if S.A = 0 then Continue;
      Inc(Hist[0][S.R], Sign * S.A);
      Inc(Hist[1][S.G], Sign * S.A);
      Inc(Hist[2][S.B], Sign * S.A);
    end;
  end;

begin
  W := R.Width;
  H := R.Height;
  RR := Round(EnsureRange(Radius, 1, 100));
  if (W = 0) or (H = 0) then Exit;
  T25 := 2.5 * EnsureRange(Threshold, 2, 255);
  for V := 0 to 510 do
  begin
    F := 1 - Abs(V - 255) / T25;
    if F < 0 then F := 0;
    Wt[V] := F;
  end;
  Src := R.Clone;
  try
    for Y := 0 to H - 1 do
    begin
      FillChar(Hist, SizeOf(Hist), 0);
      for XX := -RR to RR - 1 do AddCol(XX, 1);
      P := R.PixelPtr(0, Y);
      for X := 0 to W - 1 do
      begin
        AddCol(X + RR, 1);
        AddCol(X - RR - 1, -1);
        Q := Src[X, Y];
        if Q.A > 0 then
          for C := 0 to 2 do
          begin
            case C of
              0: V := Q.R;
              1: V := Q.G;
            else
              V := Q.B;
            end;
            Lo := Max(0, Trunc(V - T25));
            Hi := Min(255, Ceil(V + T25));
            Sum := 0;
            SumW := 0;
            for YY := Lo to Hi do
              if Hist[C][YY] <> 0 then
              begin
                F := Wt[YY - V + 255] * Hist[C][YY];
                Sum := Sum + F * YY;
                SumW := SumW + F;
              end;
            if SumW > 0 then
              case C of
                0: P^.R := ClampF255(Sum / SumW);
                1: P^.G := ClampF255(Sum / SumW);
              else
                P^.B := ClampF255(Sum / SumW);
              end;
          end;
        Inc(P);
      end;
    end;
  finally
    Src.Free;
  end;
end;

procedure Unsharp(R: TRaster; Sigma, Amount, DetailSigma: Single);
var
  B: TRaster;
  Dt: TFArr;
  W, H, I, C: Integer;
  P, Q: PPixel;
  V: Single;
begin
  W := R.Width;
  H := R.Height;
  if (W = 0) or (H = 0) or (Amount = 0) then Exit;
  B := R.Clone;
  try
    GaussianBlurRaster(B, Max(0.1, Sigma));
    SetLength(Dt, 4 * W * H);
    P := R.PixelPtr(0, 0);
    Q := B.PixelPtr(0, 0);
    for I := 0 to W * H - 1 do
    begin
      Dt[4 * I] := P^.R - Q^.R;
      Dt[4 * I + 1] := P^.G - Q^.G;
      Dt[4 * I + 2] := P^.B - Q^.B;
      Dt[4 * I + 3] := 255;
      Inc(P);
      Inc(Q);
    end;
    if DetailSigma > 0.05 then
    begin
      (* the detail layer smoothed: fine noise is not sharpened *)
      B.Free;
      B := TRaster.Create(W, H);
      P := B.PixelPtr(0, 0);
      for I := 0 to W * H - 1 do
      begin
        P^ := MakePixel(ClampF255(128 + Dt[4 * I] / 2), ClampF255(128 + Dt[4 * I + 1] / 2),
          ClampF255(128 + Dt[4 * I + 2] / 2), 255);
        Inc(P);
      end;
      GaussianBlurRaster(B, DetailSigma);
      P := B.PixelPtr(0, 0);
      for I := 0 to W * H - 1 do
      begin
        Dt[4 * I] := (P^.R - 128) * 2;
        Dt[4 * I + 1] := (P^.G - 128) * 2;
        Dt[4 * I + 2] := (P^.B - 128) * 2;
        Inc(P);
      end;
    end;
    P := R.PixelPtr(0, 0);
    for I := 0 to W * H - 1 do
    begin
      if P^.A > 0 then
        for C := 0 to 2 do
        begin
          V := Dt[4 * I + C] * Amount;
          case C of
            0: P^.R := ClampF255(P^.R + V);
            1: P^.G := ClampF255(P^.G + V);
          else
            P^.B := ClampF255(P^.B + V);
          end;
        end;
      Inc(P);
    end;
  finally
    B.Free;
  end;
end;

procedure PsSmartSharpen(R: TRaster; Amount, Radius, NoiseReduction: Single);
begin
  Unsharp(R, EnsureRange(Radius, 0.1, 64), EnsureRange(Amount, 0, 500) / 100,
    EnsureRange(NoiseReduction, 0, 100) / 100 * 1.5);
end;

procedure PsReduceNoise(R: TRaster; Strength, Preserve, ColorNoise, Sharpen: Single);
var
  W, H, I: Integer;
  Cb, Cr: TRaster;
  P, Q, S: PPixel;
  Y0, U, V: Single;
begin
  W := R.Width;
  H := R.Height;
  if (W = 0) or (H = 0) then Exit;
  Strength := EnsureRange(Strength, 0, 10);
  if Strength > 0 then
    PsSurfaceBlur(R, 1 + Round(Strength / 4), 2 + Strength * 6 * (1 - EnsureRange(Preserve, 0, 100) / 100));
  if ColorNoise > 0 then
  begin
    (* blur the colour difference planes, keep the luminance *)
    Cb := TRaster.Create(W, H);
    Cr := TRaster.Create(W, H);
    try
      P := R.PixelPtr(0, 0);
      Q := Cb.PixelPtr(0, 0);
      S := Cr.PixelPtr(0, 0);
      for I := 0 to W * H - 1 do
      begin
        Y0 := PixLum(P^);
        U := 128 + (P^.B - Y0) * 0.564;
        V := 128 + (P^.R - Y0) * 0.713;
        Q^ := MakePixel(ClampF255(U), ClampF255(U), ClampF255(U), P^.A);
        S^ := MakePixel(ClampF255(V), ClampF255(V), ClampF255(V), P^.A);
        Inc(P); Inc(Q); Inc(S);
      end;
      GaussianBlurRaster(Cb, EnsureRange(ColorNoise, 0, 100) / 100 * 3);
      GaussianBlurRaster(Cr, EnsureRange(ColorNoise, 0, 100) / 100 * 3);
      P := R.PixelPtr(0, 0);
      Q := Cb.PixelPtr(0, 0);
      S := Cr.PixelPtr(0, 0);
      for I := 0 to W * H - 1 do
      begin
        if P^.A > 0 then
        begin
          Y0 := PixLum(P^);
          U := (Q^.R - 128) / 0.564;
          V := (S^.R - 128) / 0.713;
          P^.R := ClampF255(Y0 + V);
          P^.B := ClampF255(Y0 + U);
          P^.G := ClampF255((Y0 - 0.299 * (Y0 + V) - 0.114 * (Y0 + U)) / 0.587);
        end;
        Inc(P); Inc(Q); Inc(S);
      end;
    finally
      Cb.Free;
      Cr.Free;
    end;
  end;
  if Sharpen > 0 then Unsharp(R, 1, EnsureRange(Sharpen, 0, 100) / 100, 0);
end;

procedure PsDustScratches(R: TRaster; Radius, Threshold: Integer);
var
  M: TRaster;
  I, D: Integer;
  P, Q: PPixel;
begin
  if (R.Width = 0) or (R.Height = 0) or (Radius < 1) then Exit;
  M := TRaster.Create(R.Width, R.Height);
  try
    MedianRaster(R, M, Radius);
    P := R.PixelPtr(0, 0);
    Q := M.PixelPtr(0, 0);
    for I := 0 to R.Width * R.Height - 1 do
    begin
      D := Max(Max(Abs(P^.R - Q^.R), Abs(P^.G - Q^.G)), Abs(P^.B - Q^.B));
      if D > Threshold then
      begin
        P^.R := Q^.R;
        P^.G := Q^.G;
        P^.B := Q^.B;
      end;
      Inc(P);
      Inc(Q);
    end;
  finally
    M.Free;
  end;
end;

(* square Maximum / Minimum: separable, per channel and alpha *)
procedure PsMaxMin(R: TRaster; Radius: Integer; IsMax: Boolean);
var
  T: TRaster;
  W, H, X, Y, K, C, Best, V: Integer;
  S: TPixel;

  function Chan(const P: TPixel; Ch: Integer): Integer;
  begin
    case Ch of
      0: Chan := P.R;
      1: Chan := P.G;
      2: Chan := P.B;
    else
      Chan := P.A;
    end;
  end;

  procedure SetChan(var P: TPixel; Ch, Val: Integer);
  begin
    case Ch of
      0: P.R := Val;
      1: P.G := Val;
      2: P.B := Val;
    else
      P.A := Val;
    end;
  end;

begin
  W := R.Width;
  H := R.Height;
  if (W = 0) or (H = 0) or (Radius < 1) then Exit;
  T := R.Clone;
  try
    (* horizontal into T *)
    for Y := 0 to H - 1 do
      for X := 0 to W - 1 do
      begin
        S := R[X, Y];
        for C := 0 to 3 do
        begin
          Best := Chan(R[X, Y], C);
          for K := Max(0, X - Radius) to Min(W - 1, X + Radius) do
          begin
            V := Chan(R[K, Y], C);
            if IsMax then
            begin
              if V > Best then Best := V;
            end
            else if V < Best then Best := V;
          end;
          SetChan(S, C, Best);
        end;
        T[X, Y] := S;
      end;
    (* vertical back into R *)
    for Y := 0 to H - 1 do
      for X := 0 to W - 1 do
      begin
        S := T[X, Y];
        for C := 0 to 3 do
        begin
          Best := Chan(T[X, Y], C);
          for K := Max(0, Y - Radius) to Min(H - 1, Y + Radius) do
          begin
            V := Chan(T[X, K], C);
            if IsMax then
            begin
              if V > Best then Best := V;
            end
            else if V < Best then Best := V;
          end;
          SetChan(S, C, Best);
        end;
        R[X, Y] := S;
      end;
  finally
    T.Free;
  end;
end;

procedure PsAverage(R: TRaster);
var
  I, N: Integer;
  P: PPixel;
  SR, SG, SB, SA: Double;
begin
  N := R.Width * R.Height;
  if N = 0 then Exit;
  SR := 0; SG := 0; SB := 0; SA := 0;
  P := R.PixelPtr(0, 0);
  for I := 0 to N - 1 do
  begin
    SR := SR + P^.R * P^.A;
    SG := SG + P^.G * P^.A;
    SB := SB + P^.B * P^.A;
    SA := SA + P^.A;
    Inc(P);
  end;
  if SA <= 0 then Exit;
  P := R.PixelPtr(0, 0);
  for I := 0 to N - 1 do
  begin
    if P^.A > 0 then
    begin
      P^.R := ClampF255(SR / SA);
      P^.G := ClampF255(SG / SA);
      P^.B := ClampF255(SB / SA);
    end;
    Inc(P);
  end;
end;

(* ---- smart15: Oil Paint after Adobe's description of its sliders
   (helpx "Oil Paint filter"): Stylization the smoothness of the strokes,
   Cleanliness their length, Scale the thickness of the paint (the
   relief), Bristle Detail how much the brush hairs show; Angle turns the
   light over that relief (not the strokes) and Shine its strength.
   Photoshop's algorithm is not published; this follows those roles:
   FMXPaint's Oil Paint (radius from Stylization) smooths the colour, a
   line-integral smear along the local edge direction (the structure
   tensor's minor axis) draws strokes as long as Cleanliness asks, and
   the relief is the smeared luminance plus bristle streaks (noise smeared
   along the same strokes), lit from Angle. Not checked against
   Photoshop: no Photoshop-made file with Oil Paint was found. ---- *)
procedure PsOilPaint(R: TRaster; Stylization, Cleanliness, Scale, Bristle: Single;
  Lighting: Boolean; AngleDeg, Shine: Single);
var
  Fi, W, H, X, Y, K, L, Sgn, XI, YI: Integer;
  Src: TRaster;
  Lum, TX, TY, Hgt, Nz: array of Single;
  Jxx, Jxy, Jyy: array of Single;
  GX, GY, A, B, C, Ang, PX, PY, SR, SG, SB, SA, Wt, WS, LX, LY, Dot, Kk, V, DX, DY, Hh: Single;
  P, Q: PPixel;
  S: Cardinal;

  procedure Blur3(var F: array of Single; Sigma: Single);
  var
    Tmp: TRaster;
    I: Integer;
    M: Single;
  begin
    (* through a grey raster: GaussianBlurRaster works on TRaster *)
    M := 0;
    for I := 0 to W * H - 1 do M := Max(M, Abs(F[I]));
    if M < 1E-9 then Exit;
    Tmp := TRaster.Create(W, H);
    try
      for I := 0 to W * H - 1 do
        Tmp.PixelPtr(I mod W, I div W)^ := MakePixel(Round(127.5 + 127.5 * F[I] / M), 0, 0, 255);
      GaussianBlurRaster(Tmp, Sigma);
      for I := 0 to W * H - 1 do F[I] := (Tmp.PixelPtr(I mod W, I div W)^.R - 127.5) / 127.5 * M;
    finally
      Tmp.Free;
    end;
  end;

  function LumAt(XX, YY: Integer): Single;
  begin
    LumAt := Lum[EnsureRange(YY, 0, H - 1) * W + EnsureRange(XX, 0, W - 1)];
  end;

begin
  W := R.Width;
  H := R.Height;
  if (W = 0) or (H = 0) then Exit;
  Fi := FindFilter('Oil Paint');
  if Fi >= 0 then
    ApplyFilter(Fi, R, nil, 0, 0, [EnsureRange(Round(EnsureRange(Stylization, 0.1, 10)), 1, 10), 24], clBlackPx);
  (* the stroke direction: the structure tensor of the luminance *)
  SetLength(Lum, W * H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do Lum[Y * W + X] := PixLum(R[X, Y]);
  SetLength(Jxx, W * H); SetLength(Jxy, W * H); SetLength(Jyy, W * H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
    begin
      GX := (LumAt(X + 1, Y) - LumAt(X - 1, Y)) / 2;
      GY := (LumAt(X, Y + 1) - LumAt(X, Y - 1)) / 2;
      Jxx[Y * W + X] := GX * GX; Jxy[Y * W + X] := GX * GY; Jyy[Y * W + X] := GY * GY;
    end;
  Blur3(Jxx, 2); Blur3(Jxy, 2); Blur3(Jyy, 2);
  SetLength(TX, W * H); SetLength(TY, W * H);
  for K := 0 to W * H - 1 do
  begin
    A := Jxx[K]; B := Jxy[K]; C := Jyy[K];
    Ang := 0.5 * ArcTan2(2 * B, A - C) + Pi / 2; (* along the edges *)
    TX[K] := Cos(Ang); TY[K] := Sin(Ang);
  end;
  (* strokes: colour (and the bristle noise) smeared along the direction *)
  L := Round(EnsureRange(Cleanliness, 0, 10) * 1.5);
  S := 9173;
  SetLength(Nz, W * H);
  for K := 0 to W * H - 1 do Nz[K] := NextRand(S) - 0.5;
  SetLength(Hgt, W * H);
  Src := R.Clone;
  try
    for Y := 0 to H - 1 do
      for X := 0 to W - 1 do
      begin
        Q := Src.PixelPtr(X, Y);
        SR := Q^.R * Q^.A; SG := Q^.G * Q^.A; SB := Q^.B * Q^.A; SA := Q^.A; WS := 1;
        Hh := Nz[Y * W + X];
        for Sgn := -1 to 1 do
        begin
          if Sgn = 0 then Continue;
          PX := X; PY := Y;
          DX := TX[Y * W + X] * Sgn; DY := TY[Y * W + X] * Sgn;
          for K := 1 to L do
          begin
            PX := PX + DX; PY := PY + DY;
            XI := Round(PX); YI := Round(PY);
            if (XI < 0) or (YI < 0) or (XI >= W) or (YI >= H) then Break;
            (* follow the field, keeping the sense of travel *)
            if TX[YI * W + XI] * DX + TY[YI * W + XI] * DY >= 0 then
            begin DX := TX[YI * W + XI]; DY := TY[YI * W + XI]; end
            else begin DX := -TX[YI * W + XI]; DY := -TY[YI * W + XI]; end;
            Wt := 1 - K / (L + 1);
            Q := Src.PixelPtr(XI, YI);
            SR := SR + Wt * Q^.R * Q^.A; SG := SG + Wt * Q^.G * Q^.A; SB := SB + Wt * Q^.B * Q^.A;
            SA := SA + Wt * Q^.A; WS := WS + Wt;
            Hh := Hh + Wt * Nz[YI * W + XI];
          end;
        end;
        P := R.PixelPtr(X, Y);
        if SA > 0 then
        begin
          P^.R := ClampF255(SR / SA); P^.G := ClampF255(SG / SA); P^.B := ClampF255(SB / SA);
          P^.A := ClampF255(SA / WS);
        end;
        Hgt[Y * W + X] := Hh / WS;
      end;
  finally
    Src.Free;
  end;
  if not Lighting or (Shine <= 0) then Exit;
  (* the relief: paint thickness (Scale) on the luminance, bristles on top *)
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      Hgt[Y * W + X] := PixLum(R[X, Y]) / 255 * EnsureRange(Scale, 0.1, 10) +
        Hgt[Y * W + X] * EnsureRange(Bristle, 0, 10) * 0.6;
  for K := 0 to W * H - 1 do Lum[K] := Hgt[K];
  LX := Cos(AngleDeg * Pi / 180);
  LY := -Sin(AngleDeg * Pi / 180);
  Kk := EnsureRange(Shine, 0, 10) * 18;
  for Y := 0 to H - 1 do
  begin
    P := R.PixelPtr(0, Y);
    for X := 0 to W - 1 do
    begin
      if P^.A > 0 then
      begin
        GX := LumAt(X + 1, Y) - LumAt(X - 1, Y);
        GY := LumAt(X, Y + 1) - LumAt(X, Y - 1);
        Dot := -(GX * LX + GY * LY);
        V := Dot * Kk;
        P^.R := ClampF255(P^.R + V);
        P^.G := ClampF255(P^.G + V);
        P^.B := ClampF255(P^.B + V);
      end;
      Inc(P);
    end;
  end;
end;

(* ====================================================================== *)
(* adjustments                                                             *)
(* ====================================================================== *)

function KindToAdjust(K: TSmartFxKind): TAdjustKind;
begin
  case K of
    sfHueSat, sfDesaturate: Result := akHueSat;
    sfLevels: Result := akLevels;
    sfCurves: Result := akCurves;
    sfBrightCon: Result := akBrightContrast;
    sfBalance: Result := akColorBalance;
    sfExposure: Result := akExposure;
    sfThreshold: Result := akThreshold;
    sfPosterize: Result := akPosterize;
    sfVibrance: Result := akVibrance;
    sfBlackWhite: Result := akBlackWhite;
    sfPhotoFilter: Result := akPhotoFilter;
    sfMixer: Result := akChannelMixer;
  else
    Result := akFilter;
  end;
end;

(* the full setting: Data when it holds this kind, else defaults; then
   the sliders *)
function AdjustOf(K: TSmartFxKind; const V: TSmartFxValues; const Data: TBytes): TAdjustParams;
var
  AK: TAdjustKind;
  I: Integer;

  function Val(N: Integer; D: Single): Single;
  begin
    if N < Length(V) then Val := V[N] else Val := D;
  end;

begin
  AK := KindToAdjust(K);
  if (Length(Data) = 0) or not AdjustParamsFromBytes(Data, 0, Length(Data), Result) or
    (Result.Kind <> AK) then
    Result := AdjustDefaults(AK);
  case K of
    sfHueSat:
      begin
        Result.Hue := EnsureRange(Round(Val(0, 0)), -180, 180);
        Result.Saturation := EnsureRange(Round(Val(1, 0)), -100, 100);
        Result.Lightness := EnsureRange(Round(Val(2, 0)), -100, 100);
      end;
    sfDesaturate:
      begin
        Result.Hue := 0;
        Result.Saturation := -100;
        Result.Lightness := 0;
      end;
    sfLevels:
      begin
        Result.Levels[tcMaster].InBlack := EnsureRange(Round(Val(0, 0)), 0, 253);
        Result.Levels[tcMaster].InWhite := EnsureRange(Round(Val(1, 255)),
          Result.Levels[tcMaster].InBlack + 2, 255);
        Result.Levels[tcMaster].Gamma := EnsureRange(Val(2, 1), 0.1, 9.99);
      end;
    sfBrightCon:
      begin
        Result.BcModern := Val(2, 0) < 0.5;
        if Result.BcModern then
        begin
          Result.Brightness := EnsureRange(Round(Val(0, 0)), -150, 150);
          Result.Contrast := EnsureRange(Round(Val(1, 0)), -50, 100);
        end
        else
        begin
          Result.Brightness := EnsureRange(Round(Val(0, 0)), -100, 100);
          Result.Contrast := EnsureRange(Round(Val(1, 0)), -100, 100);
        end;
      end;
    sfBalance:
      begin
        for I := 0 to 2 do Result.Balance[1][I] := EnsureRange(Round(Val(I, 0)), -100, 100);
        Result.BalancePreserveLum := Val(3, 1) >= 0.5;
      end;
    sfExposure:
      begin
        Result.Exposure := EnsureRange(Val(0, 0), -20, 20);
        Result.ExpOffset := EnsureRange(Val(1, 0), -0.5, 0.5);
        Result.ExpGamma := EnsureRange(Val(2, 1), 0.01, 9.99);
      end;
    sfThreshold: Result.Threshold := EnsureRange(Round(Val(0, 128)), 1, 255);
    sfPosterize: Result.PosterizeLevels := EnsureRange(Round(Val(0, 4)), 2, 255);
    sfVibrance:
      begin
        Result.More.Vibrance := EnsureRange(Round(Val(0, 0)), -100, 100);
        Result.More.VibSaturation := EnsureRange(Round(Val(1, 0)), -100, 100);
      end;
    sfBlackWhite:
      for I := 0 to 5 do Result.More.BW[I] := Round(Val(I, Result.More.BW[I]));
    sfPhotoFilter:
      begin
        Result.PhotoDensity := EnsureRange(Round(Val(0, 25)), 1, 100);
        Result.PhotoPreserveLum := Val(1, 1) >= 0.5;
      end;
  end;
end;

(* ---- descriptor helpers ---- *)

function NumOf(N: TPsdDescNode; const Key: string; Def: Double): Double;
var
  C: TPsdDescNode;
begin
  Result := Def;
  if N = nil then Exit;
  C := N.Find(Key);
  if C = nil then Exit;
  if (C.Typ = 'UntF') or (C.Typ = 'doub') then Result := C.DblVal
  else if (C.Typ = 'long') or (C.Typ = 'comp') or (C.Typ = 'bool') then Result := C.IntVal;
end;

function EnumIndex(N: TPsdDescNode; const Key: string; const Values: array of string; Def: Integer): Integer;
var
  E: string;
  I: Integer;
begin
  Result := Def;
  if (N = nil) or (N.Find(Key) = nil) then Exit;
  E := N.GetEnum(Key, '');
  for I := 0 to High(Values) do
    if Values[I] = E then Exit(I);
end;

(* the channel an 'obj ' reference names: 0 composite, 1 red, 2 green, 3 blue *)
function ChannelOfRef(N: TPsdDescNode): Integer;
var
  I: Integer;
  K: string;
begin
  Result := 0;
  if (N = nil) or (Length(N.Raw) < 4) then Exit;
  for I := Length(N.Raw) - 4 downto 0 do
  begin
    K := Chr(N.Raw[I]) + Chr(N.Raw[I + 1]) + Chr(N.Raw[I + 2]) + Chr(N.Raw[I + 3]);
    if K = 'Cmps' then Exit(0);
    if K = 'Rd  ' then Exit(1);
    if K = 'Grn ' then Exit(2);
    if K = 'Bl  ' then Exit(3);
  end;
end;

(* a channel reference as Photoshop writes it: one 'Enmr' item *)
function ChannelRef(Ch: Integer): TPsdDescNode;
const
  Ids: array[0..3] of string = ('Cmps', 'Rd  ', 'Grn ', 'Bl  ');
var
  O: TPdOut;
begin
  O.B := nil;
  O.N := 0;
  PdW32(O, 1);
  PdWKey(O, 'Enmr');
  PdW32(O, 0);                      (* the class's name: empty *)
  PdW32(O, 0); PdWKey(O, 'Chnl');   (* class *)
  PdW32(O, 0); PdWKey(O, 'Chnl');   (* enumeration type *)
  PdW32(O, 0); PdWKey(O, Ids[EnsureRange(Ch, 0, 3)]);
  Result := TPsdDescNode.Create('Chnl', 'obj ');
  Result.Raw := PdDone(O);
end;

function ToneCh(Ch: Integer): TToneChannel;
begin
  case Ch of
    1: Result := tcRed;
    2: Result := tcGreen;
    3: Result := tcBlue;
  else
    Result := tcMaster;
  end;
end;

function NewLong(V: Integer): TPsdDescNode;
begin
  Result := TPsdDescNode.Create('', 'long');
  Result.IntVal := V;
end;

function NewList(const Key: string): TPsdDescNode;
begin
  Result := TPsdDescNode.Create(Key, 'VlLs');
end;

procedure Replace(Parent, N: TPsdDescNode);
var
  I: Integer;
begin
  I := Parent.IndexOf(N.Key);
  if I >= 0 then
  begin
    Parent.Delete(I);
    Parent.Insert(I, N);
  end
  else
    Parent.Add(N);
end;

function ListObj(L: TPsdDescNode; I: Integer): TPsdDescNode;
begin
  Result := nil;
  if (L <> nil) and (I < L.Count) and ((L[I].Typ = 'Objc') or (L[I].Typ = 'GlbO')) then Result := L[I];
end;

function LongAt(L: TPsdDescNode; I: Integer; Def: Integer): Integer;
begin
  Result := Def;
  if (L = nil) or (I >= L.Count) then Exit;
  if (L[I].Typ = 'long') or (L[I].Typ = 'comp') then Result := L[I].IntVal
  else if (L[I].Typ = 'doub') or (L[I].Typ = 'UntF') then Result := Round(L[I].DblVal);
end;

(* sRGB of a Photoshop colour object (RGBC, or Lab 'LbCl') *)
function ColorOfDesc(N: TPsdDescNode; const Def: TPixel): TPixel;
var
  L, A, B, X, Y, Z, R, G, Bl: Double;

  function Finv(T: Double): Double;
  begin
    if T > 6 / 29 then Finv := T * T * T else Finv := 3 * Sqr(6 / 29) * (T - 4 / 29);
  end;

  function Gam(V: Double): Byte;
  begin
    V := EnsureRange(V, 0, 1);
    if V <= 0.0031308 then V := 12.92 * V else V := 1.055 * Power(V, 1 / 2.4) - 0.055;
    Gam := ClampF255(V * 255);
  end;

begin
  Result := Def;
  if N = nil then Exit;
  if N.ClassId = 'LbCl' then
  begin
    L := NumOf(N, 'Lmnc', 50);
    A := NumOf(N, 'A   ', 0);
    B := NumOf(N, 'B   ', 0);
    Y := (L + 16) / 116;
    X := 0.96422 * Finv(Y + A / 500);
    Z := 0.82521 * Finv(Y - B / 200);
    Y := Finv(Y);
    (* D50 XYZ to linear sRGB (Bradford-adapted) *)
    R := 3.1338561 * X - 1.6168667 * Y - 0.4906146 * Z;
    G := -0.9787684 * X + 1.9161415 * Y + 0.0334540 * Z;
    Bl := 0.0719453 * X - 0.2289914 * Y + 1.4052427 * Z;
    Result := MakePixel(Gam(R), Gam(G), Gam(Bl), 255);
  end
  else
    Result := MakePixel(ClampF255(NumOf(N, 'Rd  ', Def.R)), ClampF255(NumOf(N, 'Grn ', Def.G)),
      ClampF255(NumOf(N, 'Bl  ', Def.B)), 255);
end;

procedure AdjFromDesc(K: TSmartFxKind; F: TPsdDescNode; var A: TAdjustParams);
const
  BWKeys: array[0..5] of string = ('Rd  ', 'Yllw', 'Grn ', 'Cyn ', 'Bl  ', 'Mgnt');
  MixKeys: array[0..2] of string = ('Rd  ', 'Grn ', 'Bl  ');
var
  L, O, Pt, Lst: TPsdDescNode;
  I, J, Ch, R0: Integer;
  T: TToneChannel;
  Pts: TCurvePoints;
begin
  case K of
    sfHueSat:
      begin
        A.HueSatX.Colorize := F.GetBool('Clrz', False);
        L := F.Find('Adjs');
        if L <> nil then
          for I := 0 to L.Count - 1 do
          begin
            O := ListObj(L, I);
            if O = nil then Continue;
            R0 := Integer(O.GetInt('LclR', 0));
            if (R0 >= 1) and (R0 <= HsRangeCount) then
            begin
              A.HueSatX.Ranges[R0 - 1].A := Integer(O.GetInt('BgnR', A.HueSatX.Ranges[R0 - 1].A));
              A.HueSatX.Ranges[R0 - 1].B := Integer(O.GetInt('BgnS', A.HueSatX.Ranges[R0 - 1].B));
              A.HueSatX.Ranges[R0 - 1].C := Integer(O.GetInt('EndS', A.HueSatX.Ranges[R0 - 1].C));
              A.HueSatX.Ranges[R0 - 1].D := Integer(O.GetInt('EndR', A.HueSatX.Ranges[R0 - 1].D));
              A.HueSatX.Ranges[R0 - 1].Hue := Round(NumOf(O, 'H   ', 0));
              A.HueSatX.Ranges[R0 - 1].Sat := Round(NumOf(O, 'Strt', 0));
              A.HueSatX.Ranges[R0 - 1].Light := Round(NumOf(O, 'Lght', 0));
            end
            else if A.HueSatX.Colorize then
            begin
              A.HueSatX.ColHue := EnsureRange(Round(NumOf(O, 'H   ', 0)), 0, 359);
              A.HueSatX.ColSat := EnsureRange(Round(NumOf(O, 'Strt', 25)), 0, 100);
              A.HueSatX.ColLight := EnsureRange(Round(NumOf(O, 'Lght', 0)), -100, 100);
            end
            else
            begin
              A.Hue := EnsureRange(Round(NumOf(O, 'H   ', 0)), -180, 180);
              A.Saturation := EnsureRange(Round(NumOf(O, 'Strt', 0)), -100, 100);
              A.Lightness := EnsureRange(Round(NumOf(O, 'Lght', 0)), -100, 100);
            end;
          end;
      end;
    sfLevels:
      begin
        L := F.Find('Adjs');
        if L <> nil then
          for I := 0 to L.Count - 1 do
          begin
            O := ListObj(L, I);
            if O = nil then Continue;
            T := ToneCh(ChannelOfRef(O.Find('Chnl')));
            Lst := O.Find('Inpt');
            A.Levels[T].InBlack := EnsureRange(LongAt(Lst, 0, 0), 0, 253);
            A.Levels[T].InWhite := EnsureRange(LongAt(Lst, 1, 255), A.Levels[T].InBlack + 2, 255);
            Lst := O.Find('Otpt');
            A.Levels[T].OutBlack := EnsureRange(LongAt(Lst, 0, 0), 0, 255);
            A.Levels[T].OutWhite := EnsureRange(LongAt(Lst, 1, 255), 0, 255);
            A.Levels[T].Gamma := EnsureRange(NumOf(O, 'Gmm ', 1), 0.1, 9.99);
          end;
      end;
    sfCurves:
      begin
        L := F.Find('Adjs');
        if L <> nil then
          for I := 0 to L.Count - 1 do
          begin
            O := ListObj(L, I);
            if O = nil then Continue;
            T := ToneCh(ChannelOfRef(O.Find('Chnl')));
            Lst := O.Find('Crv ');
            if Lst = nil then Continue;
            Pts := nil;
            for J := 0 to Lst.Count - 1 do
            begin
              Pt := ListObj(Lst, J);
              if Pt = nil then Continue;
              SetLength(Pts, Length(Pts) + 1);
              Pts[High(Pts)].X := EnsureRange(Round(NumOf(Pt, 'Hrzn', 0)), 0, 255);
              Pts[High(Pts)].Y := EnsureRange(Round(NumOf(Pt, 'Vrtc', 0)), 0, 255);
            end;
            if Length(Pts) >= 2 then A.Curves.Points[T] := CurveNormalize(Pts);
          end;
      end;
    sfBalance:
      begin
        Lst := F.Find('ShdL');
        for I := 0 to 2 do A.Balance[0][I] := EnsureRange(LongAt(Lst, I, 0), -100, 100);
        Lst := F.Find('MdtL');
        for I := 0 to 2 do A.Balance[1][I] := EnsureRange(LongAt(Lst, I, 0), -100, 100);
        Lst := F.Find('HghL');
        for I := 0 to 2 do A.Balance[2][I] := EnsureRange(LongAt(Lst, I, 0), -100, 100);
        A.BalancePreserveLum := F.GetBool('PrsL', True);
      end;
    sfBlackWhite:
      begin
        for I := 0 to 5 do A.More.BW[I] := Round(NumOf(F, BWKeys[I], A.More.BW[I]));
        A.More.BWTint := F.GetBool('useTint', False);
        A.More.BWTintColor := ColorOfDesc(F.Find('tintColor'), A.More.BWTintColor);
      end;
    sfPhotoFilter:
      begin
        A.PhotoColor := ColorOfDesc(F.Find('Clr '), A.PhotoColor);
        A.PhotoDensity := EnsureRange(Round(NumOf(F, 'Dnst', 25)), 1, 100);
        A.PhotoPreserveLum := F.GetBool('PrsL', True);
      end;
    sfMixer:
      begin
        A.Monochrome := F.GetBool('Mnch', False);
        for Ch := 0 to 2 do
        begin
          if A.Monochrome then
          begin
            if Ch > 0 then
            begin
              A.Mixer[Ch] := A.Mixer[0];
              Continue;
            end;
            O := F.Find('Gry ');
            if O = nil then O := F.Find(MixKeys[Ch]);
          end
          else
            O := F.Find(MixKeys[Ch]);
          if O = nil then Continue;
          for J := 0 to 2 do A.Mixer[Ch][J] := Round(NumOf(O, MixKeys[J], A.Mixer[Ch][J]));
          A.Mixer[Ch][3] := Round(NumOf(O, 'Cnst', 0));
        end;
      end;
  end;
end;

procedure AdjToDesc(K: TSmartFxKind; const A: TAdjustParams; F: TPsdDescNode);
const
  BWKeys: array[0..5] of string = ('Rd  ', 'Yllw', 'Grn ', 'Cyn ', 'Bl  ', 'Mgnt');
  MixKeys: array[0..2] of string = ('Rd  ', 'Grn ', 'Bl  ');
var
  L, O, Lst, Pt: TPsdDescNode;
  I, J, Ch: Integer;
  T: TToneChannel;

  function RangeObj(Ix: Integer): TPsdDescNode;
  begin
    RangeObj := TPsdDescNode.Create('', 'Objc');
    RangeObj.ClassId := 'Hst2';
    RangeObj.Name := '';
  end;

begin
  case K of
    sfHueSat:
      begin
        F.SetEnum('presetKind', 'presetKindType', 'presetKindCustom');
        F.SetBool('Clrz', A.HueSatX.Colorize);
        L := NewList('Adjs');
        O := RangeObj(0);
        if A.HueSatX.Colorize then
        begin
          O.SetInt('H   ', A.HueSatX.ColHue);
          O.SetInt('Strt', A.HueSatX.ColSat);
          O.SetInt('Lght', A.HueSatX.ColLight);
        end
        else
        begin
          O.SetInt('H   ', A.Hue);
          O.SetInt('Strt', A.Saturation);
          O.SetInt('Lght', A.Lightness);
        end;
        L.Add(O);
        if not A.HueSatX.Colorize then
          for I := 0 to HsRangeCount - 1 do
            if (A.HueSatX.Ranges[I].Hue <> 0) or (A.HueSatX.Ranges[I].Sat <> 0) or
              (A.HueSatX.Ranges[I].Light <> 0) then
            begin
              O := RangeObj(I);
              O.SetInt('LclR', I + 1);
              O.SetInt('BgnR', A.HueSatX.Ranges[I].A);
              O.SetInt('BgnS', A.HueSatX.Ranges[I].B);
              O.SetInt('EndS', A.HueSatX.Ranges[I].C);
              O.SetInt('EndR', A.HueSatX.Ranges[I].D);
              O.SetInt('H   ', A.HueSatX.Ranges[I].Hue);
              O.SetInt('Strt', A.HueSatX.Ranges[I].Sat);
              O.SetInt('Lght', A.HueSatX.Ranges[I].Light);
              L.Add(O);
            end;
        Replace(F, L);
      end;
    sfLevels:
      begin
        F.SetEnum('presetKind', 'presetKindType', 'presetKindCustom');
        L := NewList('Adjs');
        for Ch := 0 to 3 do
        begin
          T := ToneCh(Ch);
          if (Ch > 0) and LevelsIsIdentity(A.Levels[T]) then Continue;
          O := TPsdDescNode.Create('', 'Objc');
          O.ClassId := 'LvlA';
          O.Add(ChannelRef(Ch));
          Lst := NewList('Inpt');
          Lst.Add(NewLong(A.Levels[T].InBlack));
          Lst.Add(NewLong(A.Levels[T].InWhite));
          O.Add(Lst);
          O.SetDbl('Gmm ', A.Levels[T].Gamma);
          Lst := NewList('Otpt');
          Lst.Add(NewLong(A.Levels[T].OutBlack));
          Lst.Add(NewLong(A.Levels[T].OutWhite));
          O.Add(Lst);
          L.Add(O);
        end;
        Replace(F, L);
      end;
    sfCurves:
      begin
        F.SetEnum('presetKind', 'presetKindType', 'presetKindCustom');
        L := NewList('Adjs');
        for Ch := 0 to 3 do
        begin
          T := ToneCh(Ch);
          if (Ch > 0) and CurveIsIdentity(A.Curves.Points[T]) then Continue;
          O := TPsdDescNode.Create('', 'Objc');
          O.ClassId := 'CrvA';
          O.Add(ChannelRef(Ch));
          Lst := NewList('Crv ');
          if Length(A.Curves.Points[T]) = 0 then
          begin
            for J := 0 to 1 do
            begin
              Pt := TPsdDescNode.Create('', 'Objc');
              Pt.ClassId := 'Pnt ';
              Pt.SetDbl('Hrzn', J * 255);
              Pt.SetDbl('Vrtc', J * 255);
              Lst.Add(Pt);
            end;
          end
          else
            for J := 0 to High(A.Curves.Points[T]) do
            begin
              Pt := TPsdDescNode.Create('', 'Objc');
              Pt.ClassId := 'Pnt ';
              Pt.SetDbl('Hrzn', A.Curves.Points[T][J].X);
              Pt.SetDbl('Vrtc', A.Curves.Points[T][J].Y);
              Lst.Add(Pt);
            end;
          O.Add(Lst);
          L.Add(O);
        end;
        Replace(F, L);
      end;
    sfBrightCon:
      begin
        F.SetInt('Brgh', A.Brightness);
        F.SetInt('Cntr', A.Contrast);
        F.SetBool('useLegacy', not A.BcModern);
      end;
    sfBalance:
      begin
        for I := 0 to 2 do
        begin
          case I of
            0: Lst := NewList('ShdL');
            1: Lst := NewList('MdtL');
          else
            Lst := NewList('HghL');
          end;
          for J := 0 to 2 do Lst.Add(NewLong(A.Balance[I][J]));
          Replace(F, Lst);
        end;
        F.SetBool('PrsL', A.BalancePreserveLum);
      end;
    sfExposure:
      begin
        F.SetEnum('presetKind', 'presetKindType', 'presetKindCustom');
        F.SetDbl('Exps', A.Exposure);
        F.SetDbl('Ofst', A.ExpOffset);
        F.SetDbl('gammaCorrection', A.ExpGamma);
      end;
    sfThreshold: F.SetInt('Lvl ', A.Threshold);
    sfPosterize: F.SetInt('Lvls', A.PosterizeLevels);
    sfVibrance:
      begin
        F.SetInt('vibrance', A.More.Vibrance);
        F.SetInt('Strt', A.More.VibSaturation);
      end;
    sfBlackWhite:
      begin
        for I := 0 to 5 do F.SetInt(BWKeys[I], A.More.BW[I]);
        F.SetBool('useTint', A.More.BWTint);
        O := F.AddObj('tintColor', 'RGBC');
        O.SetDbl('Rd  ', A.More.BWTintColor.R);
        O.SetDbl('Grn ', A.More.BWTintColor.G);
        O.SetDbl('Bl  ', A.More.BWTintColor.B);
      end;
    sfPhotoFilter:
      begin
        O := F.AddObj('Clr ', 'RGBC');
        O.SetDbl('Rd  ', A.PhotoColor.R);
        O.SetDbl('Grn ', A.PhotoColor.G);
        O.SetDbl('Bl  ', A.PhotoColor.B);
        F.SetInt('Dnst', A.PhotoDensity);
        F.SetBool('PrsL', A.PhotoPreserveLum);
      end;
    sfMixer:
      begin
        F.SetBool('Mnch', A.Monochrome);
        for Ch := 0 to 2 do
        begin
          if A.Monochrome and (Ch > 0) then Break;
          if A.Monochrome then O := F.AddObj('Gry ', 'ChMx') else O := F.AddObj(MixKeys[Ch], 'ChMx');
          for J := 0 to 2 do O.SetUnit(MixKeys[J], '#Prc', A.Mixer[Ch][J]);
          O.SetUnit('Cnst', '#Prc', A.Mixer[Ch][3]);
        end;
      end;
  end;
end;

(* the slider values of a full adjustment setting *)
function SlidersOf(K: TSmartFxKind; const A: TAdjustParams): TSmartFxValues;
var
  I: Integer;
begin
  Result := nil;
  case K of
    sfHueSat:
      begin
        SetLength(Result, 3);
        Result[0] := A.Hue; Result[1] := A.Saturation; Result[2] := A.Lightness;
      end;
    sfLevels:
      begin
        SetLength(Result, 3);
        Result[0] := A.Levels[tcMaster].InBlack;
        Result[1] := A.Levels[tcMaster].InWhite;
        Result[2] := A.Levels[tcMaster].Gamma;
      end;
    sfBrightCon:
      begin
        SetLength(Result, 3);
        Result[0] := A.Brightness; Result[1] := A.Contrast; Result[2] := Ord(not A.BcModern);
      end;
    sfBalance:
      begin
        SetLength(Result, 4);
        for I := 0 to 2 do Result[I] := A.Balance[1][I];
        Result[3] := Ord(A.BalancePreserveLum);
      end;
    sfExposure:
      begin
        SetLength(Result, 3);
        Result[0] := A.Exposure; Result[1] := A.ExpOffset; Result[2] := A.ExpGamma;
      end;
    sfThreshold:
      begin
        SetLength(Result, 1);
        Result[0] := A.Threshold;
      end;
    sfPosterize:
      begin
        SetLength(Result, 1);
        Result[0] := A.PosterizeLevels;
      end;
    sfVibrance:
      begin
        SetLength(Result, 2);
        Result[0] := A.More.Vibrance; Result[1] := A.More.VibSaturation;
      end;
    sfBlackWhite:
      begin
        SetLength(Result, 6);
        for I := 0 to 5 do Result[I] := A.More.BW[I];
      end;
    sfPhotoFilter:
      begin
        SetLength(Result, 2);
        Result[0] := A.PhotoDensity; Result[1] := Ord(A.PhotoPreserveLum);
      end;
  end;
end;

(* ====================================================================== *)
(* descriptors                                                             *)
(* ====================================================================== *)

(* ---- smartfx2: Camera Raw's whole setting with the sliders over it ---- *)
function CrsMerged(const V: TSmartFxValues; const Data: TBytes): TCrsSettings;
var
  N: Integer;
begin
  if not CrsFromBytes(Data, Result) then Result := CrsDefaults;
  for N := 0 to Min(CrsSliderCount, Length(V)) - 1 do Result.V[N] := V[N];
end;

function LensValues(const V: TSmartFxValues): TFx2Values;
var
  N: Integer;
begin
  Result := LensDefaults;
  for N := 0 to Min(LensCount, Length(V)) - 1 do Result[N] := V[N];
end;

function SmartFxCanDraw(I: Integer; const Data: TBytes): Boolean;
begin
  Result := Valid(I) and ((GDefs[I].Kind <> sfLiquify) or (Length(Data) > 0));
end;
(* ---- end smartfx2 ---- *)

procedure SmartFxFromDesc(I: Integer; Fltr: TPsdDescNode; out V: TSmartFxValues; out Data: TBytes);
var
  ShP: TShParams; (* smart13 *)
  ShV: TSmartShValues;
  Crs: TCrsSettings; (* smartfx2 *)
  LV: TFx2Values;
  Why: string;
  N: Integer;
  K: TSmartFxKind;
  A: TAdjustParams;
  L, O: TPsdDescNode;

  procedure SetV(N: Integer; X: Double);
  begin
    if N < Length(V) then V[N] := X;
  end;

begin
  V := SmartFxDefaults(I);
  Data := nil;
  if not Valid(I) or (Fltr = nil) then Exit;
  K := GDefs[I].Kind;
  if K >= sfHueSat then
  begin
    A := AdjustOf(K, V, nil);
    case K of
      sfBrightCon:
        begin
          A.BcModern := not Fltr.GetBool('useLegacy', True); (* ---- adj11 ---- no key: Photoshop renders the legacy form *)
          A.Brightness := Round(NumOf(Fltr, 'Brgh', 0));
          A.Contrast := Round(NumOf(Fltr, 'Cntr', 0));
        end;
      sfExposure:
        begin
          A.Exposure := NumOf(Fltr, 'Exps', 0);
          A.ExpOffset := NumOf(Fltr, 'Ofst', 0);
          A.ExpGamma := NumOf(Fltr, 'gammaCorrection', 1);
        end;
      sfThreshold: A.Threshold := EnsureRange(Round(NumOf(Fltr, 'Lvl ', 128)), 1, 255);
      sfPosterize: A.PosterizeLevels := EnsureRange(Round(NumOf(Fltr, 'Lvls', 4)), 2, 255);
      sfVibrance:
        begin
          A.More.Vibrance := EnsureRange(Round(NumOf(Fltr, 'vibrance', 0)), -100, 100);
          A.More.VibSaturation := EnsureRange(Round(NumOf(Fltr, 'Strt', 0)), -100, 100);
        end;
    else
      AdjFromDesc(K, Fltr, A);
    end;
    if K <> sfDesaturate then
    begin
      Data := AdjustParamsToBytes(A);
      V := SlidersOf(K, A);
    end;
    Exit;
  end;
  case K of
    sfTwirl: SetV(0, NumOf(Fltr, 'Angl', 50));
    sfPinch: SetV(0, NumOf(Fltr, 'Amnt', 50));
    sfSpherize:
      begin
        SetV(0, NumOf(Fltr, 'Amnt', 100));
        SetV(1, EnumIndex(Fltr, 'SphM', ['Nrml', 'HrzO', 'VrtO'], 0));
      end;
    sfRipple:
      begin
        SetV(0, NumOf(Fltr, 'Amnt', 100));
        SetV(1, EnumIndex(Fltr, 'RplS', ['Sml ', 'Mdm ', 'Lrg '], 1));
      end;
    sfWave:
      begin
        SetV(0, NumOf(Fltr, 'NmbG', 5));
        SetV(1, NumOf(Fltr, 'WLMn', 10));
        SetV(2, NumOf(Fltr, 'WLMx', 120));
        SetV(3, NumOf(Fltr, 'AmMn', 5));
        SetV(4, NumOf(Fltr, 'AmMx', 35));
        SetV(5, NumOf(Fltr, 'SclH', 100));
        SetV(6, NumOf(Fltr, 'SclV', 100));
        SetV(7, EnumIndex(Fltr, 'Wvtp', ['WvSn', 'WvTr', 'WvSq'], 0));
        SetV(8, EnumIndex(Fltr, 'UndA', ['WrpA', 'RptE'], 1));
        SetV(9, NumOf(Fltr, 'RndS', 1));
      end;
    sfZigZag:
      begin
        SetV(0, NumOf(Fltr, 'Amnt', 10));
        SetV(1, NumOf(Fltr, 'NmbR', 5));
        SetV(2, EnumIndex(Fltr, 'ZZTy', ['PndR', 'OtFr', 'ArnC'], 0));
      end;
    sfPolar: SetV(0, EnumIndex(Fltr, 'Cnvr', ['RctP', 'PlrR'], 0));
    sfOffset:
      begin
        SetV(0, NumOf(Fltr, 'Hrzn', 0));
        SetV(1, NumOf(Fltr, 'Vrtc', 0));
        SetV(2, EnumIndex(Fltr, 'Fl  ', ['Bckg', 'Rpt ', 'Wrp '], 2));
      end;
    sfLensBlur:
      begin
        SetV(0, NumOf(Fltr, 'BkIb', 15));
        SetV(1, NumOf(Fltr, 'BkSb', 0));
        SetV(2, NumOf(Fltr, 'BkSt', 255));
        SetV(3, NumOf(Fltr, 'BkNa', 0));
        (* ---- smart15: iris shape / curvature / rotation, noise kind.
           The enumeration values of 'BkIs' and 'BkNt' are not published:
           these names are guesses (an integer is read as the sides) ---- *)
        if Fltr.Find('BkIs') <> nil then
        begin
          if (Fltr.Find('BkIs').Typ = 'long') then SetV(4, Fltr.GetInt('BkIs', 6))
          else SetV(4, 3 + EnumIndex(Fltr, 'BkIs', ['Trng', 'Sqr ', 'Pntg', 'Hxgn', 'Hptg', 'Octg'], 3));
        end;
        SetV(5, NumOf(Fltr, 'BkIc', 0));
        SetV(6, NumOf(Fltr, 'BkIr', 0));
        SetV(7, EnumIndex(Fltr, 'BkNt', ['Unfr', 'Gsn '], 0));
        SetV(8, Ord(Fltr.GetBool('BkNm', False)));
        (* ---- end smart15 ---- *)
      end;
    sfSurfaceBlur:
      begin
        SetV(0, NumOf(Fltr, 'Rds ', 5));
        SetV(1, NumOf(Fltr, 'Thsh', 15));
      end;
    sfSmartSharpen:
      begin
        SetV(0, NumOf(Fltr, 'Amnt', 100));
        SetV(1, NumOf(Fltr, 'Rds ', 1));
        SetV(2, NumOf(Fltr, 'noiseReduction', 10));
      end;
    sfReduceNoise:
      begin
        L := Fltr.Find('channelDenoise');
        O := ListObj(L, 0);
        if O <> nil then
        begin
          SetV(0, NumOf(O, 'Amnt', 6));
          SetV(1, NumOf(O, 'EdgF', 60));
        end;
        SetV(2, NumOf(Fltr, 'ClNs', 45));
        SetV(3, NumOf(Fltr, 'Shrp', 25));
      end;
    sfDust:
      begin
        SetV(0, NumOf(Fltr, 'Rds ', 1));
        SetV(1, NumOf(Fltr, 'Thsh', 0));
      end;
    sfMaximum, sfMinimum: SetV(0, NumOf(Fltr, 'Rds ', 1));
    sfOilPaint:
      begin
        SetV(0, NumOf(Fltr, 'stylization', 4));
        SetV(1, NumOf(Fltr, 'cleanliness', 5));
        SetV(2, NumOf(Fltr, 'brushScale', 1));
        SetV(3, NumOf(Fltr, 'microBrush', 0));
        SetV(4, Ord(Fltr.GetBool('lightingOn', True)));
        SetV(5, NumOf(Fltr, 'LghD', -60));
        SetV(6, NumOf(Fltr, 'specularity', 1));
      end;
    sfCrystallize: SetV(0, NumOf(Fltr, 'ClSz', 10));
    (* ---- smartfx2 ---- *)
    sfCameraRaw:
      begin
        CrsFromDesc(Fltr, Crs);
        Data := CrsToBytes(Crs);
        for N := 0 to CrsSliderCount - 1 do SetV(N, Crs.V[N]);
      end;
    sfLensCorr:
      begin
        LensFromDesc(Fltr, LV);
        for N := 0 to High(LV) do SetV(N, LV[N]);
      end;
    sfLiquify: LiquifyFromDesc(Fltr, Data, Why);
    (* ---- end smartfx2 ---- *)
    sfShadowHigh: (* smart13 *)
      begin
        SmartShFromDesc(Fltr, ShP);
        SmartShValues(ShP, ShV);
        for N := 0 to High(ShV) do SetV(N, ShV[N]);
      end;
  end;
end;

procedure SmartFxToDesc(I: Integer; const V: TSmartFxValues; const Data: TBytes; Fltr: TPsdDescNode);
const
  SphM: array[0..2] of string = ('Nrml', 'HrzO', 'VrtO');
  RplS: array[0..2] of string = ('Sml ', 'Mdm ', 'Lrg ');
  Wvtp: array[0..2] of string = ('WvSn', 'WvTr', 'WvSq');
  UndA: array[0..1] of string = ('WrpA', 'RptE');
  ZZTy: array[0..2] of string = ('PndR', 'OtFr', 'ArnC');
  Cnvr: array[0..1] of string = ('RctP', 'PlrR');
  FlMd: array[0..2] of string = ('Bckg', 'Rpt ', 'Wrp ');
var
  K: TSmartFxKind;
  L, O: TPsdDescNode;

  function G(N: Integer): Single;
  begin
    if N < Length(V) then G := V[N] else G := GDefs[I].P[N].Def;
  end;

  function GI(N, Hi: Integer): Integer;
  begin
    GI := EnsureRange(Round(G(N)), 0, Hi);
  end;

begin
  if not Valid(I) or (Fltr = nil) then Exit;
  K := GDefs[I].Kind;
  if K >= sfHueSat then
  begin
    if K <> sfDesaturate then AdjToDesc(K, AdjustOf(K, V, Data), Fltr);
    Exit;
  end;
  case K of
    sfTwirl: Fltr.SetInt('Angl', Round(G(0)));
    sfPinch: Fltr.SetInt('Amnt', Round(G(0)));
    sfSpherize:
      begin
        Fltr.SetInt('Amnt', Round(G(0)));
        Fltr.SetEnum('SphM', 'SphM', SphM[GI(1, 2)]);
      end;
    sfRipple:
      begin
        Fltr.SetInt('Amnt', Round(G(0)));
        Fltr.SetEnum('RplS', 'RplS', RplS[GI(1, 2)]);
      end;
    sfWave:
      begin
        Fltr.SetEnum('Wvtp', 'Wvtp', Wvtp[GI(7, 2)]);
        Fltr.SetInt('NmbG', Round(G(0)));
        Fltr.SetInt('WLMn', Round(G(1)));
        Fltr.SetInt('WLMx', Round(G(2)));
        Fltr.SetInt('AmMn', Round(G(3)));
        Fltr.SetInt('AmMx', Round(G(4)));
        Fltr.SetInt('SclH', Round(G(5)));
        Fltr.SetInt('SclV', Round(G(6)));
        Fltr.SetEnum('UndA', 'UndA', UndA[GI(8, 1)]);
        Fltr.SetInt('RndS', Round(G(9)));
      end;
    sfZigZag:
      begin
        Fltr.SetInt('Amnt', Round(G(0)));
        Fltr.SetInt('NmbR', Round(G(1)));
        Fltr.SetEnum('ZZTy', 'ZZTy', ZZTy[GI(2, 2)]);
      end;
    sfPolar: Fltr.SetEnum('Cnvr', 'Cnvr', Cnvr[GI(0, 1)]);
    sfOffset:
      begin
        Fltr.SetInt('Hrzn', Round(G(0)));
        Fltr.SetInt('Vrtc', Round(G(1)));
        Fltr.SetEnum('Fl  ', 'FlMd', FlMd[GI(2, 2)]);
      end;
    sfLensBlur:
      begin
        Fltr.SetInt('BkIb', Round(G(0)));
        Fltr.SetInt('BkSb', Round(G(1)));
        Fltr.SetInt('BkSt', Round(G(2)));
        Fltr.SetInt('BkNa', Round(G(3)));
        (* ---- smart15 (the enumerations only where the file had them) ---- *)
        Fltr.SetInt('BkIc', Round(G(5)));
        Fltr.SetInt('BkIr', Round(G(6)));
        Fltr.SetBool('BkNm', G(8) >= 0.5);
        (* ---- end smart15 ---- *)
      end;
    sfSurfaceBlur:
      begin
        Fltr.SetUnit('Rds ', '#Pxl', G(0));
        Fltr.SetInt('Thsh', Round(G(1)));
      end;
    sfSmartSharpen:
      begin
        Fltr.SetUnit('Amnt', '#Prc', G(0));
        Fltr.SetUnit('Rds ', '#Pxl', G(1));
        Fltr.SetUnit('noiseReduction', '#Prc', G(2));
      end;
    sfReduceNoise:
      begin
        L := Fltr.Find('channelDenoise');
        O := ListObj(L, 0);
        if O = nil then
        begin
          L := NewList('channelDenoise');
          O := TPsdDescNode.Create('', 'Objc');
          O.ClassId := 'channelDenoiseParams';
          O.Add(ChannelRef(0));
          L.Add(O);
          Replace(Fltr, L);
        end;
        O.SetInt('Amnt', Round(G(0)));
        O.SetInt('EdgF', Round(G(1)));
        Fltr.SetInt('ClNs', Round(G(2)));
        Fltr.SetInt('Shrp', Round(G(3)));
      end;
    sfDust:
      begin
        Fltr.SetInt('Rds ', Round(G(0)));
        Fltr.SetInt('Thsh', Round(G(1)));
      end;
    sfMaximum, sfMinimum: Fltr.SetUnit('Rds ', '#Pxl', G(0));
    sfOilPaint:
      begin
        Fltr.SetDbl('stylization', G(0));
        Fltr.SetDbl('cleanliness', G(1));
        Fltr.SetDbl('brushScale', G(2));
        Fltr.SetDbl('microBrush', G(3));
        Fltr.SetBool('lightingOn', G(4) >= 0.5);
        Fltr.SetInt('LghD', Round(G(5)));
        Fltr.SetDbl('specularity', G(6));
      end;
    sfCrystallize: Fltr.SetInt('ClSz', Round(G(0)));
    sfCameraRaw: CrsToDesc(CrsMerged(V, Data), Fltr); (* smartfx2 *)
    sfLensCorr: LensToDesc(LensValues(V), Fltr);
    sfLiquify: LiquifyToDesc(Data, Fltr); (* smartui: the mesh, unchanged ones as read *)
    sfShadowHigh: SmartShToDesc(SmartShParams(V), Fltr); (* smart13 *)
  end;
end;

(* ====================================================================== *)
(* drawing                                                                 *)
(* ====================================================================== *)

procedure SmartFxApply(I: Integer; const V: TSmartFxValues; const Data: TBytes; R: TRaster);
var
  K: TSmartFxKind;
  Fi: Integer;

  function G(N: Integer): Single;
  begin
    if N < Length(V) then G := V[N] else G := GDefs[I].P[N].Def;
  end;

begin
  if not Valid(I) or (R.Width = 0) or (R.Height = 0) then Exit;
  K := GDefs[I].Kind;
  case K of
    sfTwirl: PsTwirl(R, G(0));
    sfPinch: PsPinch(R, G(0));
    sfSpherize: PsSpherize(R, G(0), Round(G(1)));
    sfRipple: PsRipple(R, G(0), Round(G(1)));
    sfWave: PsWave(R, G(0), G(1), G(2), G(3), G(4), G(5), G(6), Round(G(7)), Round(G(8)), Round(G(9)));
    sfZigZag: PsZigZag(R, G(0), G(1), Round(G(2)));
    sfPolar: PsPolar(R, G(0) >= 0.5);
    sfOffset: PsOffset(R, Round(G(0)), Round(G(1)), Round(G(2)));
    sfLensBlur: PsLensBlurEx(R, G(0), G(1), G(2), G(3), Round(G(4)), G(5), G(6), G(7) >= 0.5, G(8) >= 0.5); (* smart15 *)
    sfSurfaceBlur: PsSurfaceBlur(R, G(0), G(1));
    sfSmartSharpen: PsSmartSharpen(R, G(0), G(1), G(2));
    sfReduceNoise: PsReduceNoise(R, G(0), G(1), G(2), G(3));
    sfDust: PsDustScratches(R, Round(G(0)), Round(G(1)));
    sfMaximum: PsMaxMin(R, Round(G(0)), True);
    sfMinimum: PsMaxMin(R, Round(G(0)), False);
    sfAverage: PsAverage(R);
    sfOilPaint: PsOilPaint(R, G(0), G(1), G(2), G(3), G(4) >= 0.5, G(5), G(6));
    sfCrystallize:
      begin
        Fi := FindFilter('Crystallize');
        if Fi >= 0 then ApplyFilter(Fi, R, nil, 0, 0, [EnsureRange(G(0), 3, 100)], clBlackPx);
      end;
    sfEqualize:
      begin
        Fi := FindFilter('Equalize');
        if Fi >= 0 then ApplyFilter(Fi, R, nil, 0, 0, [], clBlackPx);
      end;
    sfCameraRaw: CrsApply(CrsMerged(V, Data), R); (* smartfx2 *)
    sfLensCorr: LensApply(LensValues(V), R);
    sfLiquify: LiquifyApply(Data, R);
    sfShadowHigh: SmartShApply(SmartShParams(V), R); (* smart13 *)
  else
    ApplyAdjustParams(R, AdjustOf(K, V, Data));
  end;
end;

function SmartFxSpread(I: Integer; const V: TSmartFxValues): Integer;

  function G(N: Integer): Single;
  begin
    if N < Length(V) then G := V[N] else G := GDefs[I].P[N].Def;
  end;

begin
  Result := 0;
  if not Valid(I) then Exit;
  case GDefs[I].Kind of
    sfLensBlur, sfSurfaceBlur, sfMaximum: Result := Ceil(Abs(G(0))) + 1;
    sfSmartSharpen: Result := Ceil(G(1) * 3) + 1;
  end;
end;

initialization
  BuildDefs;
  Fx2SurfaceBlur := PsSurfaceBlur; (* smartfx2 *)

end.
