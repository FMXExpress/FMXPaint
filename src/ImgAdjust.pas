unit ImgAdjust;

(*
  FMXPaint - adjustment layers (non-destructive tone and colour changes).

  An adjustment object (TAdjustmentObject) sits in the document's object
  list like any layer, but holds no picture. It holds:
    - an adjustment type and its parameters (TAdjustParams, a plain record
      so a command can be recorded and replayed without the dialog),
    - a mask: the object's own Raster. A pixel's mask value is its
      luminance times its alpha (white = full effect, black or erased =
      none); outside the raster the effect is full. Because the mask is
      the object's raster, every painting tool, fill, gradient, effect,
      the move and transform tools, the image geometry commands and undo
      work on it without special code,
    - Opacity, BlendMode, Visible, Locked and Name, as every object.

  When the document is composited, the adjustment is applied to the
  composite of everything below it; the result is blended with that
  composite by the blend mode, then by mask * opacity.

  Caching: every visible adjustment keeps the composite of the objects
  below it (document size, transparent background) together with a
  signature of those objects (identity, position, opacity, blend mode,
  visibility, parameter revision). A parameter change of one adjustment
  therefore re-renders only that adjustment and what lies above it.
  Pixel changes are reported through TImgDocument.InvalidateAdjustCaches
  (TImgDocument.Changed does it for the whole image; the view reports the
  rectangles a brush stroke touched), which marks the dirty part of every
  cache; only that part is recomposited.

  Types: Levels, Curves, Brightness/Contrast, Hue/Saturation, Color
  Balance, Exposure, Invert, Threshold, Posterize, Gradient Map, Channel
  Mixer (with Monochrome = Black & White), Photo Filter, and Filter: any
  effect of ImgFilters applied live (blur, sharpen, ...).
  Levels and Curves use ImgTone's lookup tables; Brightness/Contrast,
  Invert, Threshold, Posterize and the Filter type run the ImgFilters
  effect itself, so a layer looks exactly like the same command applied
  destructively. Hue/Saturation runs ImgHueSat (Photoshop's formula, with
  colorize and the colour ranges), as the destructive Hue/Saturation
  effect does.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgTone, ImgFilters, ImgBlend,
  ImgAdjustMore, (* smartadj: Black & White, Selective Color, Vibrance, Color Lookup *)
  ImgHueSat, (* huesat: Photoshop's Hue/Saturation (colorize, ranges) *)
  ImgGradMap, ImgShadowHigh, ImgExposure; (* adjmore *)

type
  TAdjustKind = (akLevels, akCurves, akBrightContrast, akHueSat, akColorBalance,
    akExposure, akInvert, akThreshold, akPosterize, akGradientMap, akChannelMixer,
    akPhotoFilter, akFilter,
    (* ---- smartadj: engine in ImgAdjustMore (parameters in TAdjustParams.More) ---- *)
    akBlackWhite, akSelectiveColor, akVibrance, akColorLookup);

  (* one output channel of the channel mixer: percent of R, G, B and a
     constant (percent of 255) *)
  TMixerRow = array[0..3] of Integer;
  TMixerMatrix = array[0..2] of TMixerRow;
  (* [tone range: shadows, midtones, highlights][cyan-red, magenta-green,
     yellow-blue], each -100..100 *)
  TBalanceRanges = array[0..2, 0..2] of Integer;
  TAdjustFilterParams = array[0..2] of Single;

  TAdjustParams = record
    Kind: TAdjustKind;
    (* akLevels *)
    Levels: TLevelsSet;
    (* akCurves *)
    Curves: TCurveSet;
    (* akBrightContrast: -100..100 each (BcModern: brightness -150..150,
       contrast -50..100) *)
    Brightness, Contrast: Integer;
    (* akHueSat: -180..180, -100..100, -100..100 *)
    Hue, Saturation, Lightness: Integer;
    (* akColorBalance *)
    Balance: TBalanceRanges;
    BalancePreserveLum: Boolean;
    (* akExposure: stops -5..5, offset -0.5..0.5, gamma 0.10..9.99 *)
    Exposure, ExpOffset, ExpGamma: Single;
    (* akThreshold: 0..255 (luminance >= level becomes white) *)
    Threshold: Integer;
    (* akPosterize: 2..64 levels per channel *)
    PosterizeLevels: Integer;
    (* akGradientMap: luminance 0 -> GradStart, 255 -> GradEnd *)
    GradStart, GradEnd: TPixel;
    GradReverse: Boolean;
    (* akChannelMixer; Monochrome: every channel takes the red row *)
    Mixer: TMixerMatrix;
    Monochrome: Boolean;
    (* akPhotoFilter: density 0..100 *)
    PhotoColor: TPixel;
    PhotoDensity: Integer;
    PhotoPreserveLum: Boolean;
    (* akFilter: an ImgFilters effect by name, its parameters and colour *)
    FilterName: string;
    FilterParams: TAdjustFilterParams;
    FilterColor: TPixel;
    (* ---- smartadj: akBlackWhite, akSelectiveColor, akVibrance, akColorLookup ---- *)
    More: TAdjustMore;
    (* ---- end smartadj ---- *)
    (* ---- curvesbc: Brightness/Contrast: False = Photoshop's "Use Legacy"
       formula (exact; FMXPaint's own), True = Photoshop's modern form
       (approximated, ImgAdjustPs) ---- *)
    BcModern: Boolean;
    (* ---- huesat: akHueSat beyond the master Hue, Saturation, Lightness:
       colorize and the six colour ranges (ImgHueSat) ---- *)
    HueSatX: THueSatExtra;
    (* ---- end huesat ---- *)
    (* ---- adjmore: akGradientMap: every setting of Photoshop's gradient
       (stops, midpoints, opacity stops, smoothness, method, dither, noise;
       ImgGradMap); GradStart / GradEnd set its first and last stop colours.
       akFilter 'Shadows/Highlights': all ten settings (ImgShadowHigh;
       FilterParams hold shadows, highlights and the shadow radius and win
       over ShX). akExposure: ExpLinear = Photoshop's 32-bit form (linear
       light, ImgExposure) ---- *)
    GradX: TGradMapX;
    ShX: TShParams;
    ExpLinear: Boolean;
    (* ---- end adjmore ---- *)
    (* ---- greyadj: akExposure in a greyscale document: linearised
       through the grey profile's curve ExpTrc (empty = gamma 1.75), as
       Photoshop does (ImgExposure.ExposureMapGrey); ExpLinear wins ---- *)
    ExpGrey: Boolean;
    ExpTrc: TExpTrc;
    (* ---- end greyadj ---- *)
  end;

  { TAdjustmentObject }

  (* layers: paints the clipping layers onto the adjusted colours T (same
     size as the destination area, at TLeft, TTop in document coordinates) *)
  TAdjustClipProc = procedure(T: TRaster; Ctx: Pointer);

  TAdjustmentObject = class(TImgObject)
  private
    FParams: TAdjustParams;
    FRev: Cardinal;
    (* compiled form of FParams *)
    FCompRev: Cardinal;
    FLuts: TToneLuts;
    FFilterIndex: Integer;
    FFilterP: TFilterParamArray;
    (* composite of the objects below (document coordinates) *)
    FBelow: TRaster;
    FBelowSig: UInt64;
    FBelowDirty: TIntRect;
    FBelowGen: Cardinal;
    (* Filter type: the filter applied to FBelow *)
    FFiltOut: TRaster;
    FFiltGen, FFiltRev: Cardinal;
    FFiltValid: Boolean;
    (* ---- adjmore: the gradient map's table, and the document position of
       the raster ApplyKernel works on (the dither pattern) ---- *)
    FGmMap: TGmMap8;
    FOrgX, FOrgY: Integer;
    (* ---- end adjmore ---- *)
    procedure Compile;
    procedure ApplyKernel(R: TRaster);
    procedure BlendBack(Dest, Adj: TRaster; AdjOffX, AdjOffY, DestLeft, DestTop: Integer;
      const R: TIntRect);
    procedure ApplyFromBelow(Dest: TRaster; const R: TIntRect);
    function GetParams: TAdjustParams;
    procedure SetParams(const Value: TAdjustParams);
  public
    (* the mask is AWidth x AHeight, white (full effect) *)
    constructor CreateAdjust(const AName: string; AWidth, AHeight: Integer;
      const AParams: TAdjustParams);
    destructor Destroy; override;
    function Clone: TImgObject; override;
    function IsAdjustment: Boolean; override;
    procedure ApplyAdjustment(Dest: TRaster; DestLeft, DestTop: Integer;
      const R: TIntRect); override;
    procedure InvalidateAdjustCache(const R: TIntRect); override;
    (* layers: as ApplyAdjustment over the whole of Dest, with layers
       clipped to the adjustment painted onto the adjusted colours (opaque)
       before they are blended back, as Photoshop does; the alpha of Dest
       is kept *)
    procedure ApplyAdjustmentClipped(Dest: TRaster; DestLeft, DestTop: Integer;
      Clip: TAdjustClipProc; Ctx: Pointer);
    (* mask value 0..255 at a document position *)
    function MaskAt(DocX, DocY: Integer): Byte;
    (* ---- shapemask ---- the mask's Density (0..255, 255 = as painted)
       and Feather (pixels) as a layer mask's (ImgMaskFx; PSD mask
       parameters). MaskRaster: the effective mask the compositors read,
       the same size and place as Raster (Raster itself without a setting;
       else built by ImgMaskFx and owned here); EffMaskAt reads it as MaskAt
       reads Raster. MaskFxCanvas: the document's canvas while compositing
       (ImgMaskFx.MaskFxPrepare sets it). *)
  public
    MaskDensity: Byte;
    MaskFeather: Double;
    MaskFxCache: TObject;
    MaskFxHash: UInt64;
    MaskFxCanvas: TIntRect;
    function MaskHasFx: Boolean;
    function MaskRaster: TRaster;
    function EffMaskAt(DocX, DocY: Integer): Byte;
    (* ---- end shapemask ---- *)
  public
    (* True when the adjustment only looks at each pixel (not the Filter type) *)
    function Pointwise: Boolean;
    (* frees the cached composites (they are rebuilt on demand) *)
    procedure DropCache;
    function Kind: TAdjustKind;
    (* deep copies in and out; setting bumps Revision *)
    property Params: TAdjustParams read GetParams write SetParams;
    property Revision: Cardinal read FRev;
    (* number of times the cache below was (partly) re-rendered: for tests *)
    property CacheGeneration: Cardinal read FBelowGen;
  end;

const
  AdjustKindNames: array[TAdjustKind] of string = ('Levels', 'Curves',
    'Brightness/Contrast', 'Hue/Saturation', 'Color Balance', 'Exposure', 'Invert',
    'Threshold', 'Posterize', 'Gradient Map', 'Channel Mixer', 'Photo Filter', 'Filter',
    'Black & White', 'Selective Color', 'Vibrance', 'Color Lookup' (* smartadj *));
  (* stable ids for files (never renumber); 14..17: smartadj, written only in
     the payload's extension (the version-1 part holds a stand-in kind that
     older readers know) *)
  AdjustKindIds: array[TAdjustKind] of Byte = (1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13,
    14, 15, 16, 17);

(* ---- shapemask ---- builds an adjustment's effective mask (ImgMaskFx
   sets it); nil: masks have no density or feather *)
type
  TAdjMaskFxFunc = function(A: TAdjustmentObject): TRaster;
var
  AdjMaskFxHook: TAdjMaskFxFunc = nil;
(* ---- end shapemask ---- *)

function AdjustDefaults(Kind: TAdjustKind): TAdjustParams;
(* Channel Mixer preset that turns the picture to grey (40 % R, 40 % G, 20 % B) *)
function AdjustBlackWhiteDefaults: TAdjustParams;
(* a Filter-type layer for ImgFilters effect FilterName with its defaults *)
function AdjustFilterDefaults(const FilterName: string): TAdjustParams;
(* copy with its own curve point arrays *)
function AdjustParamsCopy(const P: TAdjustParams): TAdjustParams;
function AdjustParamsEqual(const A, B: TAdjustParams): Boolean;
(* the display name for a layer: 'Hue/Saturation', 'Filter: Gaussian Blur' *)
function AdjustParamsCaption(const P: TAdjustParams): string;

(* Applies the adjustment destructively to a whole raster (no mask, alpha
   kept except by the Filter type): the reference a layer must match, and
   the plain command for macro replay. *)
procedure ApplyAdjustParams(R: TRaster; const P: TAdjustParams);

(* Creates an adjustment object above the active object (doc size mask;
   when the document has a selection, the mask is the selection) and makes
   it active. No undo push. *)
function AddAdjustmentLayer(Doc: TImgDocument; const P: TAdjustParams;
  const AName: string = ''): TAdjustmentObject;
function IsAdjustmentObject(Obj: TImgObject): Boolean;
(* Doc[Index] as an adjustment object, or nil *)
function AdjustmentAt(Doc: TImgDocument; Index: Integer): TAdjustmentObject;
(* the composite of Doc[0..Count-1] (Count objects from the bottom) *)
procedure CompositeBelow(Doc: TImgDocument; Count: Integer; Dest: TRaster);

(* mask <-> selection *)
procedure AdjustMaskFromSelection(Doc: TImgDocument; Obj: TAdjustmentObject);
procedure AdjustMaskToSelection(Doc: TImgDocument; Obj: TAdjustmentObject);
procedure AdjustMaskInvert(Obj: TAdjustmentObject);
procedure AdjustMaskReset(Doc: TImgDocument; Obj: TAdjustmentObject);

(* For writers that store objects one by one (PSD layers, TIFF pages):
   merges everything up to the topmost visible adjustment into one bottom
   object (so it looks the same) and drops hidden adjustments. *)
procedure BakeAdjustments(Doc: TImgDocument);
function DocHasAdjustmentObjects(Doc: TImgDocument): Boolean;

(* Objects-palette badge: a half black / half white disc in the lower right
   corner of a thumbnail (the thumbnail itself shows the mask) *)
procedure DrawAdjustBadge(Thumb: TRaster);

(* .fxp payload: the parameters as bytes (little-endian, versioned) *)
function AdjustParamsToBytes(const P: TAdjustParams): TBytes;
(* False on a malformed or unknown payload *)
function AdjustParamsFromBytes(const B: TBytes; Ofs, Len: Integer; out P: TAdjustParams): Boolean;

(* ---- smartadj ---- *)
(* the ImgAdjustMore kind of K; False for the older kinds *)
function AdjustMoreKindOf(K: TAdjustKind; out MK: TMoreKind): Boolean;
(* the kind older readers get in place of a newer one (Black & White: the
   channel mixer's grey; the others: Curves without points) *)
function AdjustStandIn(const P: TAdjustParams): TAdjustParams;
(* ---- end smartadj ---- *)

(* ---- greyadj: called by AddAdjustmentLayer once the object is in the
   document (ImgGreyMode: an Exposure layer in a greyscale document) ---- *)
var
  AdjustNewLayerHook: procedure(Doc: TImgDocument; A: TAdjustmentObject) = nil;

(* the compositor installed into ImgCore *)
procedure AdjustComposite(Doc: TImgDocument; Dest: TRaster; const R: TIntRect; Checker: Boolean);

implementation

uses
  ImgAdjustPs, (* curvesbc *)
  ImgPhotoFilter, ImgColorBalancePs; (* comp12 *)

type
  TIntArray = array of Integer;

var
  GRev: Cardinal = 0;

function NextRev: Cardinal;
begin
  Inc(GRev);
  if GRev = 0 then Inc(GRev);
  Result := GRev;
end;

(* ====================================================================== *)
(* parameters                                                              *)
(* ====================================================================== *)

function AdjustDefaults(Kind: TAdjustKind): TAdjustParams;
var
  I: Integer;
begin
  Result.Kind := Kind;
  LevelsSetReset(Result.Levels);
  CurveSetReset(Result.Curves);
  Result.Brightness := 0;
  Result.Contrast := 0;
  Result.Hue := 0;
  Result.Saturation := 0;
  Result.Lightness := 0;
  FillChar(Result.Balance, SizeOf(Result.Balance), 0);
  Result.BalancePreserveLum := True;
  Result.Exposure := 0;
  Result.ExpOffset := 0;
  Result.ExpGamma := 1;
  Result.Threshold := 128;
  Result.PosterizeLevels := 4;
  Result.GradStart := clBlackPx;
  Result.GradEnd := clWhitePx;
  Result.GradReverse := False;
  FillChar(Result.Mixer, SizeOf(Result.Mixer), 0);
  for I := 0 to 2 do Result.Mixer[I][I] := 100;
  Result.Monochrome := False;
  Result.PhotoColor := MakePixel(236, 138, 0); (* warming orange *)
  Result.PhotoDensity := 25;
  Result.PhotoPreserveLum := True;
  Result.FilterName := '';
  Result.FilterParams[0] := 0;
  Result.FilterParams[1] := 0;
  Result.FilterParams[2] := 0;
  Result.FilterColor := clBlackPx;
  Result.More := AdjustMoreDefaults; (* smartadj *)
  Result.BcModern := False; (* curvesbc *)
  Result.HueSatX := HueSatExtraDefaults; (* huesat *)
  (* ---- adjmore ---- *)
  Result.GradX := GmDefaults;
  Result.ShX := ShDefaults;
  Result.ExpLinear := False;
  (* ---- end adjmore ---- *)
  Result.ExpGrey := False; (* greyadj *)
  Result.ExpTrc := nil;
end;

function AdjustBlackWhiteDefaults: TAdjustParams;
begin
  Result := AdjustDefaults(akChannelMixer);
  Result.Monochrome := True;
  Result.Mixer[0][0] := 40;
  Result.Mixer[0][1] := 40;
  Result.Mixer[0][2] := 20;
end;

function AdjustFilterDefaults(const FilterName: string): TAdjustParams;
var
  Idx, I: Integer;
  D: TFilterParamArray;
begin
  Result := AdjustDefaults(akFilter);
  Result.FilterName := FilterName;
  Idx := FindFilter(FilterName);
  if Idx >= 0 then
  begin
    D := FilterDefaults(Idx);
    for I := 0 to Min(2, High(D)) do Result.FilterParams[I] := D[I];
  end;
  (* ---- adjmore ---- *)
  if SameText(FilterName, ShFilterName) then
    Result.ShX := ShFromFilterParams(Result.FilterParams[0], Result.FilterParams[1],
      Result.FilterParams[2]);
  (* ---- end adjmore ---- *)
end;

function AdjustParamsCopy(const P: TAdjustParams): TAdjustParams;
var
  C: TToneChannel;
begin
  Result := P;
  for C := Low(TToneChannel) to High(TToneChannel) do
    Result.Curves.Points[C] := Copy(P.Curves.Points[C]);
  Result.GradX := GmCopy(P.GradX); (* adjmore *)
end;

function AdjustParamsCaption(const P: TAdjustParams): string;
begin
  if P.Kind = akFilter then Result := 'Filter: ' + P.FilterName
  else if (P.Kind = akChannelMixer) and P.Monochrome then Result := 'Black & White'
  else Result := AdjustKindNames[P.Kind];
end;

(* ====================================================================== *)
(* compiled kernels                                                        *)
(* ====================================================================== *)

(* adjmore: the formula is ImgExposure's (8 / 16 bits as before; 32-bit
   documents in linear light) *)
procedure ExposureLut(const P: TAdjustParams; out L: TToneLut);
var
  I: Integer;
begin
  for I := 0 to 255 do
    if P.ExpGrey and not P.ExpLinear then (* greyadj *)
      L[I] := ClampF255(255 * ExposureMapGrey(I / 255, P.Exposure, P.ExpOffset, P.ExpGamma, P.ExpTrc))
    else
      L[I] := ClampF255(255 * ExposureMap(I / 255, P.Exposure, P.ExpOffset, P.ExpGamma, P.ExpLinear));
end;

procedure BalanceLuts(const P: TAdjustParams; out L: TToneLuts);
(* ---- comp12 ---- Photoshop's Color Balance: one Levels record per
   channel (ImgColorBalancePs), Preserve Luminosity included *)
var
  I, C: Integer;
  Rec: TCbRecord;
  B: TCbBalance;
  V: Byte;
begin
  IdentityLuts(L);
  for I := 0 to 2 do
    for C := 0 to 2 do B[I, C] := P.Balance[I][C];
  for C := 0 to 2 do
  begin
    CbChannelRecord(B, P.BalancePreserveLum, C, Rec);
    for I := 0 to 255 do
    begin
      V := EnsureRange(Floor(CbTransfer(I, Rec, True) + 0.5), 0, 255);
      case C of
        0: L.R[I] := V;
        1: L.G[I] := V;
      else
        L.B[I] := V;
      end;
    end;
  end;
end;
(* ---- end comp12 ---- *)

procedure TAdjustmentObject.Compile;
var
  P: TAdjustParams;
  FN: string;
begin
  if FCompRev = FRev then Exit;
  FCompRev := FRev;
  P := FParams;
  IdentityLuts(FLuts);
  FFilterIndex := -1;
  FFilterP := nil;
  case P.Kind of
    akLevels:
      begin
        LevelsSetToLuts(P.Levels, FLuts);
        IdentityLut(FLuts.A);
      end;
    akCurves:
      begin
        CurveSetToLuts(P.Curves, FLuts);
        IdentityLut(FLuts.A);
      end;
    akExposure:
      begin
        ExposureLut(P, FLuts.R);
        FLuts.G := FLuts.R;
        FLuts.B := FLuts.R;
      end;
    akColorBalance: BalanceLuts(P, FLuts);
    (* ---- curvesbc ---- Photoshop's legacy (= the destructive command's) or
       modern table (ImgAdjustPs) *)
    akBrightContrast:
      begin
        PsBCLut(P.Brightness, P.Contrast, P.BcModern, FLuts.R);
        FLuts.G := FLuts.R;
        FLuts.B := FLuts.R;
      end;
    (* ---- end curvesbc ---- *)
    (* ---- adjmore ---- *)
    akGradientMap:
      GmBuildMap8(GmEffective(P.GradX, P.GradStart, P.GradEnd), P.GradReverse, FGmMap);
    (* ---- end adjmore ---- *)
  end;
  FN := '';
  case P.Kind of
    (* huesat: akHueSat runs ImgHueSat (ApplyKernel) *)
    akInvert: FN := 'Invert';
    akThreshold:
      begin
        FN := 'Threshold';
        SetLength(FFilterP, 1);
        FFilterP[0] := P.Threshold;
      end;
    akPosterize:
      begin
        FN := 'Posterize';
        SetLength(FFilterP, 1);
        FFilterP[0] := P.PosterizeLevels;
      end;
    akFilter:
      begin
        FN := P.FilterName;
        SetLength(FFilterP, 3);
        FFilterP[0] := P.FilterParams[0];
        FFilterP[1] := P.FilterParams[1];
        FFilterP[2] := P.FilterParams[2];
      end;
  end;
  if FN <> '' then FFilterIndex := FindFilter(FN);
end;

procedure KernelMixer(R: TRaster; const P: TAdjustParams);
var
  I, N, C: Integer;
  Q: PPixel;
  V: array[0..2] of Byte;
  SR, SG, SB: Integer;
begin
  N := R.Width * R.Height;
  if N = 0 then Exit;
  Q := R.PixelPtr(0, 0);
  for I := 0 to N - 1 do
  begin
    SR := Q^.R; SG := Q^.G; SB := Q^.B;
    V[0] := 0;
    for C := 0 to 2 do
    begin
      if P.Monochrome and (C > 0) then
        V[C] := V[0]
      else
        V[C] := ClampF255((P.Mixer[C][0] * SR + P.Mixer[C][1] * SG + P.Mixer[C][2] * SB +
          P.Mixer[C][3] * 255) / 100);
    end;
    Q^.R := V[0];
    Q^.G := V[1];
    Q^.B := V[2];
    Inc(Q);
  end;
end;

procedure KernelPhotoFilter(R: TRaster; const P: TAdjustParams);
(* ---- comp12 ---- Photoshop's Photo Filter: a filter in D50 XYZ
   (ImgPhotoFilter) *)
var
  I, N: Integer;
  Q: PPixel;
  F: TPhotoFilterPs;
  VR, VG, VB: Double;
begin
  N := R.Width * R.Height;
  if N = 0 then Exit;
  PhotoFilterPrepare(F, P.PhotoColor.R, P.PhotoColor.G, P.PhotoColor.B, P.PhotoDensity, P.PhotoPreserveLum);
  Q := R.PixelPtr(0, 0);
  for I := 0 to N - 1 do
  begin
    VR := Q^.R;
    VG := Q^.G;
    VB := Q^.B;
    PhotoFilterPixel(F, True, VR, VG, VB);
    Q^.R := EnsureRange(Floor(VR + 0.5), 0, 255);
    Q^.G := EnsureRange(Floor(VG + 0.5), 0, 255);
    Q^.B := EnsureRange(Floor(VB + 0.5), 0, 255);
    Inc(Q);
  end;
end;
(* ---- end comp12 ---- *)

procedure KernelBalance(R: TRaster; const P: TAdjustParams; const L: TToneLuts);
var
  I, N: Integer;
  Q: PPixel;
  T: TPixel;
begin
  N := R.Width * R.Height;
  if N = 0 then Exit;
  Q := R.PixelPtr(0, 0);
  for I := 0 to N - 1 do
  begin
    T := Q^;
    T.R := L.R[Q^.R];
    T.G := L.G[Q^.G];
    T.B := L.B[Q^.B];
    (* comp12: Preserve Luminosity is in the tables (ImgColorBalancePs) *)
    Q^ := T;
    Inc(Q);
  end;
end;

procedure TAdjustmentObject.ApplyKernel(R: TRaster);
var
  MK: TMoreKind; (* smartadj *)
begin
  Compile;
  (* ---- smartadj ---- *)
  if AdjustMoreKindOf(FParams.Kind, MK) then
  begin
    MoreApply8(MK, FParams.More, R);
    Exit;
  end;
  (* ---- end smartadj ---- *)
  case FParams.Kind of
    akLevels, akCurves, akExposure,
    akBrightContrast: (* curvesbc *)
      ApplyToneLuts(R, nil, 0, 0, FLuts);
    akColorBalance:
      KernelBalance(R, FParams, FLuts);
    akGradientMap: (* adjmore: every gradient setting (ImgGradMap) *)
      GmApplyMap8(R, FGmMap, FParams.GradX.Dither, FOrgX, FOrgY);
    akChannelMixer:
      KernelMixer(R, FParams);
    akPhotoFilter:
      KernelPhotoFilter(R, FParams);
    akHueSat: (* huesat *)
      HueSatApply8(R, FParams.Hue, FParams.Saturation, FParams.Lightness, FParams.HueSatX);
  else
    (* ---- adjmore: Shadows/Highlights with all its settings ---- *)
    if (FParams.Kind = akFilter) and SameText(FParams.FilterName, ShFilterName) then
      ShApply8(R, ShWithFilterParams(FParams.ShX, FParams.FilterParams[0], FParams.FilterParams[1],
        FParams.FilterParams[2]))
    else
    (* ---- end adjmore ---- *)
    if FFilterIndex >= 0 then
      ApplyFilter(FFilterIndex, R, nil, 0, 0, FFilterP, FParams.FilterColor, nil);
  end;
end;

procedure ApplyAdjustParams(R: TRaster; const P: TAdjustParams);
var
  O: TAdjustmentObject;
begin
  O := TAdjustmentObject.CreateAdjust('', 0, 0, P);
  try
    O.ApplyKernel(R);
  finally
    O.Free;
  end;
end;

(* ====================================================================== *)
(* TAdjustmentObject                                                       *)
(* ====================================================================== *)

constructor TAdjustmentObject.CreateAdjust(const AName: string; AWidth, AHeight: Integer;
  const AParams: TAdjustParams);
begin
  inherited Create(AName, AWidth, AHeight);
  Raster.Clear(clWhitePx);
  FParams := AdjustParamsCopy(AParams);
  FRev := NextRev;
  FCompRev := 0;
  FFilterIndex := -1;
  FBelowDirty := IntRect(0, 0, 0, 0);
  MaskDensity := 255; (* shapemask *)
end;

destructor TAdjustmentObject.Destroy;
begin
  FBelow.Free;
  FFiltOut.Free;
  MaskFxCache.Free; (* shapemask *)
  inherited;
end;


function TAdjustmentObject.Clone: TImgObject;
var
  O: TAdjustmentObject;
begin
  O := TAdjustmentObject.CreateAdjust(Name, 0, 0, FParams);
  O.Raster.Assign(Raster);
  O.Left := Left;
  O.Top := Top;
  O.Opacity := Opacity;
  O.Visible := Visible;
  O.Locked := Locked;
  O.BlendMode := BlendMode;
  O.CopyLayerProps(Self); (* layers: depth, clipping, PSD data *)
  O.MaskDensity := MaskDensity; (* shapemask *)
  O.MaskFeather := MaskFeather; (* shapemask *)
  Result := O;
end;

function TAdjustmentObject.IsAdjustment: Boolean;
begin
  Result := True;
end;

function TAdjustmentObject.Kind: TAdjustKind;
begin
  Result := FParams.Kind;
end;

function TAdjustmentObject.Pointwise: Boolean;
begin
  Result := FParams.Kind <> akFilter;
end;

function TAdjustmentObject.GetParams: TAdjustParams;
begin
  Result := AdjustParamsCopy(FParams);
end;

procedure TAdjustmentObject.SetParams(const Value: TAdjustParams);
begin
  FParams := AdjustParamsCopy(Value);
  FRev := NextRev;
  FFiltValid := False;
end;

procedure TAdjustmentObject.DropCache;
begin
  FreeAndNil(FBelow);
  FreeAndNil(FFiltOut);
  FFiltValid := False;
end;

procedure TAdjustmentObject.InvalidateAdjustCache(const R: TIntRect);
begin
  if RectIsEmpty(R) then Exit;
  FBelowDirty := UnionIntRect(FBelowDirty, R);
end;

function MaskFromPixel(const Q: TPixel): Byte; inline;
begin
  Result := (Luminance(Q) * Q.A + 127) div 255;
end;

function TAdjustmentObject.MaskAt(DocX, DocY: Integer): Byte;
var
  X, Y: Integer;
begin
  X := DocX - Left;
  Y := DocY - Top;
  if Raster.InBounds(X, Y) then Result := MaskFromPixel(Raster.PixelPtr(X, Y)^)
  else Result := 255;
end;

(* ---- shapemask ---- *)
function TAdjustmentObject.MaskHasFx: Boolean;
begin
  Result := (MaskDensity < 255) or (MaskFeather > 0);
end;

function TAdjustmentObject.MaskRaster: TRaster;
begin
  Result := Raster;
  if MaskHasFx and Assigned(AdjMaskFxHook) then
  begin
    Result := AdjMaskFxHook(Self);
    if Result = nil then Result := Raster;
  end;
end;

function TAdjustmentObject.EffMaskAt(DocX, DocY: Integer): Byte;
var
  X, Y: Integer;
  R: TRaster;
begin
  R := MaskRaster;
  X := DocX - Left;
  Y := DocY - Top;
  if R.InBounds(X, Y) then Result := MaskFromPixel(R.PixelPtr(X, Y)^)
  else Result := 255;
end;
(* ---- end shapemask ---- *)

(* Dest (x,y) in R := blend of Dest and Adj (x - AdjOffX, y - AdjOffY) by
   blend mode, then by mask * opacity. Dest (x,y) is document
   (x + DestLeft, y + DestTop). *)
procedure TAdjustmentObject.BlendBack(Dest, Adj: TRaster; AdjOffX, AdjOffY,
  DestLeft, DestTop: Integer; const R: TIntRect);
var
  X, Y, MX, MY, MW, C, Op, M: Integer;
  D, S: PPixel;
  MRow: PPixelArray;
  Res, Bo, Bs: TPixel;
  Normal: Boolean;
  MR: TRaster; (* shapemask *)
begin
  Op := Opacity;
  if Op = 0 then Exit;
  Normal := (BlendMode = bmNormal) or (BlendMode = bmDissolve) or (BlendMode = bmPassThrough);
  MR := MaskRaster; (* shapemask: with its density and feather *)
  MW := MR.Width;
  for Y := R.Top to R.Bottom - 1 do
  begin
    D := Dest.PixelPtr(R.Left, Y);
    S := Adj.PixelPtr(R.Left - AdjOffX, Y - AdjOffY);
    MY := Y + DestTop - Top;
    if (MY >= 0) and (MY < MR.Height) then MRow := MR.Scanline(MY) else MRow := nil;
    MX := R.Left + DestLeft - Left;
    for X := R.Left to R.Right - 1 do
    begin
      if (MRow <> nil) and (MX >= 0) and (MX < MW) then M := MaskFromPixel(MRow^[MX])
      else M := 255;
      Inc(MX);
      if Op = 255 then C := M else C := (M * Op + 127) div 255;
      if C > 0 then
      begin
        Res := S^;
        if not Normal then
        begin
          Bo := D^;
          Bo.A := 255;
          Bs := S^;
          Bs.A := 255;
          BlendPixelLayer(Bo, Bs, BlendMode, 255); (* prec14: was BlendPixel, as a layer's *)
          Res.R := Bo.R;
          Res.G := Bo.G;
          Res.B := Bo.B;
        end;
        if BlendMode = bmDissolve then
        begin
          (* whole pixels, where the position's hash is below the coverage *)
          if DissolveKeep(X + DestLeft, Y + DestTop, C) then D^ := Res;
        end
        else if C = 255 then D^ := Res
        (* ---- prec14 ---- over an opaque pixel the mix rounds, as a layer's
           (ImgPrec14) *)
        else if (D^.A = 255) and (Res.A = 255) and (BlendMode in [bmNormal, bmPassThrough,
          bmDarken, bmLighten, bmMultiply, bmScreen, bmOverlay]) then
        begin
          D^.R := (Res.R * C + D^.R * (255 - C) + 127) div 255;
          D^.G := (Res.G * C + D^.G * (255 - C) + 127) div 255;
          D^.B := (Res.B * C + D^.B * (255 - C) + 127) div 255;
        end
        (* ---- end prec14 ---- *)
        else D^ := LerpPixel(D^, Res, C);
      end;
      Inc(D);
      Inc(S);
    end;
  end;
end;

procedure TAdjustmentObject.ApplyAdjustment(Dest: TRaster; DestLeft, DestTop: Integer;
  const R: TIntRect);
var
  CR: TIntRect;
  T: TRaster;
begin
  CR := IntersectIntRect(R, Dest.BoundsRect);
  if RectIsEmpty(CR) or (Opacity = 0) then Exit;
  if Pointwise then
  begin
    T := TRaster.Create(RectWidth(CR), RectHeight(CR));
    try
      T.CopyRect(Dest, CR, 0, 0);
      FOrgX := CR.Left + DestLeft; (* adjmore *)
      FOrgY := CR.Top + DestTop;
      ApplyKernel(T);
      BlendBack(Dest, T, CR.Left, CR.Top, DestLeft, DestTop, CR);
    finally
      T.Free;
    end;
  end
  else
  begin
    T := Dest.Clone;
    try
      FOrgX := DestLeft; (* adjmore *)
      FOrgY := DestTop;
      ApplyKernel(T);
      BlendBack(Dest, T, 0, 0, DestLeft, DestTop, CR);
    finally
      T.Free;
    end;
  end;
end;

procedure TAdjustmentObject.ApplyAdjustmentClipped(Dest: TRaster; DestLeft, DestTop: Integer;
  Clip: TAdjustClipProc; Ctx: Pointer);
var
  T: TRaster;
  I, N: Integer;
  P, Q: PPixel;
begin
  if Opacity = 0 then Exit;
  T := Dest.Clone;
  try
    FOrgX := DestLeft; (* adjmore *)
    FOrgY := DestTop;
    ApplyKernel(T);
    N := T.Width * T.Height;
    if N > 0 then
    begin
      P := T.PixelPtr(0, 0);
      for I := 0 to N - 1 do
      begin
        P^.A := 255;
        Inc(P);
      end;
    end;
    Clip(T, Ctx);
    if N > 0 then
    begin
      P := T.PixelPtr(0, 0);
      Q := Dest.PixelPtr(0, 0);
      for I := 0 to N - 1 do
      begin
        P^.A := Q^.A;
        Inc(P);
        Inc(Q);
      end;
    end;
    BlendBack(Dest, T, 0, 0, DestLeft, DestTop, Dest.BoundsRect);
  finally
    T.Free;
  end;
end;

(* Dest holds the composite below inside R (a copy of FBelow there) *)
procedure TAdjustmentObject.ApplyFromBelow(Dest: TRaster; const R: TIntRect);
begin
  if Opacity = 0 then Exit;
  if Pointwise or (FBelow = nil) then
  begin
    ApplyAdjustment(Dest, 0, 0, R);
    Exit;
  end;
  if (not FFiltValid) or (FFiltGen <> FBelowGen) or (FFiltRev <> FRev) or (FFiltOut = nil) then
  begin
    if FFiltOut = nil then FFiltOut := TRaster.Create(0, 0);
    FFiltOut.Assign(FBelow);
    FOrgX := 0; (* adjmore *)
    FOrgY := 0;
    ApplyKernel(FFiltOut);
    FFiltGen := FBelowGen;
    FFiltRev := FRev;
    FFiltValid := True;
  end;
  BlendBack(Dest, FFiltOut, 0, 0, 0, 0, R);
end;

(* ====================================================================== *)
(* compositing                                                             *)
(* ====================================================================== *)

procedure DrawObjRect(Dest: TRaster; Obj: TImgObject; const R: TIntRect; Trunc: Boolean = False);
var
  OR_: TIntRect;
  X, Y: Integer;
  P, S: PPixel;
begin
  if (not Obj.Visible) or (Obj.Opacity = 0) or Obj.IsAdjustment then Exit;
  OR_ := IntersectIntRect(R, Obj.DocRect);
  if RectIsEmpty(OR_) then Exit;
  for Y := OR_.Top to OR_.Bottom - 1 do
  begin
    P := Dest.PixelPtr(OR_.Left, Y);
    S := Obj.Raster.PixelPtr(OR_.Left - Obj.Left, Y - Obj.Top);
    for X := OR_.Left to OR_.Right - 1 do
    begin
      if S^.A <> 0 then
        if Trunc then BlendPixelTruncAt(P^, S^, Obj.BlendMode, Obj.Opacity, X, Y) (* prec14: BlendTrunc8 *)
        else BlendPixelLayerAt(P^, S^, Obj.BlendMode, Obj.Opacity, X, Y); (* prec14: was BlendPixelAt *)
      Inc(P);
      Inc(S);
    end;
  end;
end;

procedure ClearRectPx(Dest: TRaster; const R: TIntRect);
var
  Y: Integer;
begin
  for Y := R.Top to R.Bottom - 1 do
    FillChar(Dest.PixelPtr(R.Left, Y)^, RectWidth(R) * SizeOf(TPixel), 0);
end;

procedure HashIn(var H: UInt64; V: UInt64);
const
  Prime: UInt64 = $100000001B3;
begin
  H := (H xor V) * Prime;
end;

function BelowSignature(Doc: TImgDocument; K: Integer): UInt64;
var
  I: Integer;
  O: TImgObject;
begin
  Result := UInt64($CBF29CE484222325);
  HashIn(Result, Cardinal(Doc.Width));
  HashIn(Result, Cardinal(Doc.Height));
  HashIn(Result, Cardinal(K));
  for I := 0 to K - 1 do
  begin
    O := Doc[I];
    HashIn(Result, UInt64(NativeUInt(O)));
    HashIn(Result, UInt64(NativeUInt(O.Raster)));
    HashIn(Result, Cardinal(O.Raster.Width));
    HashIn(Result, Cardinal(O.Raster.Height));
    HashIn(Result, Cardinal(O.Left));
    HashIn(Result, Cardinal(O.Top));
    HashIn(Result, O.Opacity or (Ord(O.Visible) shl 8) or (Ord(O.BlendMode) shl 16));
    if O is TAdjustmentObject then HashIn(Result, TAdjustmentObject(O).FRev);
  end;
end;

(* makes Doc[K].FBelow valid; J is the next visible adjustment below K (or -1),
   whose cache is already valid *)
procedure EnsureBelow(Doc: TImgDocument; K, J: Integer);
var
  A, B: TAdjustmentObject;
  Sig: UInt64;
  Full, D: TIntRect;
  I, First: Integer;
begin
  A := TAdjustmentObject(Doc[K]);
  Full := IntRect(0, 0, Doc.Width, Doc.Height);
  Sig := BelowSignature(Doc, K);
  if (A.FBelow = nil) or (A.FBelow.Width <> Doc.Width) or (A.FBelow.Height <> Doc.Height) or
    (Sig <> A.FBelowSig) then
  begin
    if A.FBelow = nil then A.FBelow := TRaster.Create(0, 0);
    if (A.FBelow.Width <> Doc.Width) or (A.FBelow.Height <> Doc.Height) then
      A.FBelow.SetSize(Doc.Width, Doc.Height);
    A.FBelowSig := Sig;
    A.FBelowDirty := Full;
  end;
  D := IntersectIntRect(A.FBelowDirty, Full);
  A.FBelowDirty := IntRect(0, 0, 0, 0);
  if RectIsEmpty(D) then Exit;
  if J < 0 then
  begin
    ClearRectPx(A.FBelow, D);
    First := 0;
  end
  else
  begin
    B := TAdjustmentObject(Doc[J]);
    A.FBelow.CopyRect(B.FBelow, D, D.Left, D.Top);
    B.ApplyFromBelow(A.FBelow, D);
    First := J + 1;
  end;
  for I := First to K - 1 do DrawObjRect(A.FBelow, Doc[I], D, Doc.BlendTrunc8);
  Inc(A.FBelowGen);
end;

procedure AdjustComposite(Doc: TImgDocument; Dest: TRaster; const R: TIntRect; Checker: Boolean);
var
  Adj: TIntArray;
  I, N, Prev, X, Y: Integer;
  T: TAdjustmentObject;
  CR: TIntRect;
  P: PPixel;
  C: Byte;
  Bg: TPixel;
begin
  if (Dest.Width <> Doc.Width) or (Dest.Height <> Doc.Height) then
    Dest.SetSize(Doc.Width, Doc.Height);
  CR := IntersectIntRect(R, IntRect(0, 0, Doc.Width, Doc.Height));
  (* ---- shapemask ---- a feathered mask repeats the canvas edge past it *)
  for I := 0 to Doc.Count - 1 do
    if Doc[I] is TAdjustmentObject then
      TAdjustmentObject(Doc[I]).MaskFxCanvas := IntRect(0, 0, Doc.Width, Doc.Height);
  (* ---- end shapemask ---- *)
  if RectIsEmpty(CR) then Exit;
  N := 0;
  SetLength(Adj, Doc.Count);
  for I := 0 to Doc.Count - 1 do
    if Doc[I].Visible and (Doc[I] is TAdjustmentObject) then
    begin
      Adj[N] := I;
      Inc(N);
    end;
  if N = 0 then
  begin
    ClearRectPx(Dest, CR);
    for I := 0 to Doc.Count - 1 do DrawObjRect(Dest, Doc[I], CR, Doc.BlendTrunc8);
  end
  else
  begin
    Prev := -1;
    for I := 0 to N - 1 do
    begin
      EnsureBelow(Doc, Adj[I], Prev);
      Prev := Adj[I];
    end;
    T := TAdjustmentObject(Doc[Prev]);
    Dest.CopyRect(T.FBelow, CR, CR.Left, CR.Top);
    T.ApplyFromBelow(Dest, CR);
    for I := Prev + 1 to Doc.Count - 1 do DrawObjRect(Dest, Doc[I], CR, Doc.BlendTrunc8);
  end;
  if Checker then
    for Y := CR.Top to CR.Bottom - 1 do
    begin
      P := Dest.PixelPtr(CR.Left, Y);
      for X := CR.Left to CR.Right - 1 do
      begin
        if P^.A < 255 then
        begin
          if ((X shr 3) xor (Y shr 3)) and 1 = 0 then C := 255 else C := 204;
          Bg := MakePixel(C, C, C);
          if P^.A > 0 then BlendPixel(Bg, P^, bmNormal, 255);
          P^ := Bg;
        end;
        Inc(P);
      end;
    end;
end;

procedure CompositeBelow(Doc: TImgDocument; Count: Integer; Dest: TRaster);
var
  I, Prev: Integer;
  Full: TIntRect;
begin
  Dest.SetSize(Doc.Width, Doc.Height);
  Full := IntRect(0, 0, Doc.Width, Doc.Height);
  Count := Min(Count, Doc.Count);
  Prev := -1;
  for I := 0 to Count - 1 do
    if Doc[I].Visible and (Doc[I] is TAdjustmentObject) then
    begin
      EnsureBelow(Doc, I, Prev);
      Prev := I;
    end;
  if Prev < 0 then
  begin
    for I := 0 to Count - 1 do DrawObjRect(Dest, Doc[I], Full, Doc.BlendTrunc8);
    Exit;
  end;
  Dest.Assign(TAdjustmentObject(Doc[Prev]).FBelow);
  TAdjustmentObject(Doc[Prev]).ApplyFromBelow(Dest, Full);
  for I := Prev + 1 to Count - 1 do DrawObjRect(Dest, Doc[I], Full, Doc.BlendTrunc8);
end;

(* ====================================================================== *)
(* document helpers                                                        *)
(* ====================================================================== *)

function IsAdjustmentObject(Obj: TImgObject): Boolean;
begin
  Result := Obj is TAdjustmentObject;
end;

function AdjustmentAt(Doc: TImgDocument; Index: Integer): TAdjustmentObject;
begin
  Result := nil;
  if (Doc = nil) or (Index < 0) or (Index >= Doc.Count) then Exit;
  if Doc[Index] is TAdjustmentObject then Result := TAdjustmentObject(Doc[Index]);
end;

function DocHasAdjustmentObjects(Doc: TImgDocument): Boolean;
var
  I: Integer;
begin
  for I := 0 to Doc.Count - 1 do
    if Doc[I] is TAdjustmentObject then Exit(True);
  Result := False;
end;

procedure AdjustMaskFromSelection(Doc: TImgDocument; Obj: TAdjustmentObject);
var
  X, Y: Integer;
  V: Byte;
  P: PPixel;
begin
  Obj.Raster.SetSize(Doc.Width, Doc.Height);
  Obj.Left := 0;
  Obj.Top := 0;
  for Y := 0 to Doc.Height - 1 do
  begin
    P := Obj.Raster.PixelPtr(0, Y);
    for X := 0 to Doc.Width - 1 do
    begin
      if Doc.HasSelection then V := Doc.SelectionAt(X, Y) else V := 255;
      P^ := MakePixel(V, V, V);
      Inc(P);
    end;
  end;
end;

procedure AdjustMaskToSelection(Doc: TImgDocument; Obj: TAdjustmentObject);
var
  X, Y: Integer;
begin
  for Y := 0 to Doc.Height - 1 do
    for X := 0 to Doc.Width - 1 do
      Doc.Mask[X, Y] := Obj.MaskAt(X, Y);
end;

procedure AdjustMaskInvert(Obj: TAdjustmentObject);
var
  I, N: Integer;
  P: PPixel;
  V: Byte;
begin
  N := Obj.Raster.Width * Obj.Raster.Height;
  if N = 0 then Exit;
  P := Obj.Raster.PixelPtr(0, 0);
  for I := 0 to N - 1 do
  begin
    V := 255 - MaskFromPixel(P^);
    P^ := MakePixel(V, V, V);
    Inc(P);
  end;
end;

procedure AdjustMaskReset(Doc: TImgDocument; Obj: TAdjustmentObject);
begin
  Obj.Raster.SetSize(Doc.Width, Doc.Height);
  Obj.Raster.Clear(clWhitePx);
  Obj.Left := 0;
  Obj.Top := 0;
end;

function AddAdjustmentLayer(Doc: TImgDocument; const P: TAdjustParams;
  const AName: string): TAdjustmentObject;
var
  N: string;
begin
  N := AName;
  if N = '' then N := AdjustParamsCaption(P);
  Result := TAdjustmentObject.CreateAdjust(N, Doc.Width, Doc.Height, P);
  if Doc.HasSelection then AdjustMaskFromSelection(Doc, Result);
  Doc.AddObject(Result);
  if Assigned(AdjustNewLayerHook) then AdjustNewLayerHook(Doc, Result); (* greyadj *)
end;

procedure BakeAdjustments(Doc: TImgDocument);
var
  I, Top_: Integer;
  Flat: TRaster;
  Base: TImgObject;
begin
  Top_ := -1;
  for I := 0 to Doc.Count - 1 do
    if Doc[I].Visible and (Doc[I] is TAdjustmentObject) then Top_ := I;
  Doc.BeginUpdate;
  try
    if Top_ >= 0 then
    begin
      Flat := TRaster.Create(0, 0);
      try
        CompositeBelow(Doc, Top_ + 1, Flat);
        Base := TImgObject.Create(Doc[0].Name, 0, 0);
        Base.Raster.Assign(Flat);
      finally
        Flat.Free;
      end;
      for I := Top_ downto 1 do Doc.DeleteObject(I);
      Doc.ReplaceObject(0, Base);
    end;
    for I := Doc.Count - 1 downto 0 do
      if (Doc[I] is TAdjustmentObject) and (Doc.Count > 1) then Doc.DeleteObject(I);
    if Doc.Count = 1 then
      if Doc[0] is TAdjustmentObject then
      begin
        Base := TImgObject.Create(Doc[0].Name, Doc.Width, Doc.Height);
        Doc.ReplaceObject(0, Base);
      end;
    Doc.ActiveIndex := Min(Doc.ActiveIndex, Doc.Count - 1);
  finally
    Doc.EndUpdate;
  end;
end;

procedure DrawAdjustBadge(Thumb: TRaster);
var
  X, Y, CX, CY, Rad: Integer;
  D: Double;
  C: TPixel;
  A: Integer;
begin
  Rad := Max(4, Min(Thumb.Width, Thumb.Height) div 4);
  CX := Thumb.Width - Rad - 3;
  CY := Thumb.Height - Rad - 3;
  for Y := CY - Rad - 1 to CY + Rad + 1 do
    for X := CX - Rad - 1 to CX + Rad + 1 do
    begin
      if not Thumb.InBounds(X, Y) then Continue;
      D := Sqrt(Sqr(X + 0.5 - CX) + Sqr(Y + 0.5 - CY));
      if D > Rad + 1 then Continue;
      if D > Rad - 0.5 then C := MakePixel(40, 60, 90)       (* ring *)
      else if X + 0.5 < CX + (Y + 0.5 - CY) * 0.4 then C := MakePixel(20, 20, 20)
      else C := MakePixel(250, 250, 250);
      A := Round(EnsureRange(Rad + 1 - D, 0, 1) * 255);
      BlendPixel(Thumb.PixelPtr(X, Y)^, C, bmNormal, A);
    end;
end;

(* ====================================================================== *)
(* serialisation                                                           *)
(* ====================================================================== *)

const
  AdjPayloadVersion = 1;

type
  TByteWriter = record
    B: TBytes;
    N: Integer;
  end;

procedure WB(var W: TByteWriter; V: Byte);
begin
  if W.N >= Length(W.B) then SetLength(W.B, Max(64, Length(W.B) * 2));
  W.B[W.N] := V;
  Inc(W.N);
end;

procedure W16(var W: TByteWriter; V: Integer);
begin
  WB(W, V and $FF);
  WB(W, (V shr 8) and $FF);
end;

procedure W32(var W: TByteWriter; V: Integer);
begin
  WB(W, V and $FF);
  WB(W, (V shr 8) and $FF);
  WB(W, (V shr 16) and $FF);
  WB(W, (V shr 24) and $FF);
end;

(* singles as fixed point 1/65536 (exact for the slider values) *)
procedure WF(var W: TByteWriter; V: Single);
begin
  W32(W, Round(EnsureRange(V, -30000, 30000) * 65536));
end;

procedure WPx(var W: TByteWriter; const P: TPixel);
begin
  WB(W, P.B); WB(W, P.G); WB(W, P.R); WB(W, P.A);
end;

procedure WStr(var W: TByteWriter; const S: string);
var
  U: UTF8String;
  I: Integer;
begin
  U := UTF8String(S);
  W32(W, Length(U));
  for I := 1 to Length(U) do WB(W, Ord(U[I]));
end;

(* smartadj: P is what version-1 readers get (AdjustStandIn), P0 the real
   parameters *)
function ParamsToBytesOf(const P, P0: TAdjustParams): TBytes;
var
  W: TByteWriter;
  C: TToneChannel;
  I, J: Integer;
  MK: TMoreKind;    (* smartadj *)
  XB: TBytes;       (* smartadj *)
begin
  W.B := nil;
  W.N := 0;
  W16(W, AdjPayloadVersion);
  WB(W, AdjustKindIds[P.Kind]);
  for C := Low(TToneChannel) to High(TToneChannel) do
  begin
    W32(W, P.Levels[C].InBlack);
    W32(W, P.Levels[C].InWhite);
    WF(W, P.Levels[C].Gamma);
    W32(W, P.Levels[C].OutBlack);
    W32(W, P.Levels[C].OutWhite);
  end;
  for C := Low(TToneChannel) to High(TToneChannel) do
  begin
    W32(W, Length(P.Curves.Points[C]));
    for I := 0 to High(P.Curves.Points[C]) do
    begin
      W16(W, P.Curves.Points[C][I].X);
      W16(W, P.Curves.Points[C][I].Y);
    end;
  end;
  W32(W, P.Brightness);
  W32(W, P.Contrast);
  W32(W, P.Hue);
  W32(W, P.Saturation);
  W32(W, P.Lightness);
  for I := 0 to 2 do
    for J := 0 to 2 do W32(W, P.Balance[I][J]);
  WB(W, Ord(P.BalancePreserveLum));
  WF(W, P.Exposure);
  WF(W, P.ExpOffset);
  WF(W, P.ExpGamma);
  W32(W, P.Threshold);
  W32(W, P.PosterizeLevels);
  WPx(W, P.GradStart);
  WPx(W, P.GradEnd);
  WB(W, Ord(P.GradReverse));
  for I := 0 to 2 do
    for J := 0 to 3 do W32(W, P.Mixer[I][J]);
  WB(W, Ord(P.Monochrome));
  WPx(W, P.PhotoColor);
  W32(W, P.PhotoDensity);
  WB(W, Ord(P.PhotoPreserveLum));
  WStr(W, P.FilterName);
  for I := 0 to 2 do WF(W, P.FilterParams[I]);
  WPx(W, P.FilterColor);
  (* ---- smartadj: extension 'MORE', u8 real kind id, u32 length, ImgAdjustMore
     payload (readers of version 1 ignore what follows the fields above) ---- *)
  if AdjustMoreKindOf(P0.Kind, MK) then
  begin
    WB(W, Ord('M')); WB(W, Ord('O')); WB(W, Ord('R')); WB(W, Ord('E'));
    WB(W, AdjustKindIds[P0.Kind]);
    XB := AdjustMoreToBytes(P0.More);
    W32(W, Length(XB));
    for I := 0 to High(XB) do WB(W, XB[I]);
  end;
  (* ---- end smartadj ---- *)
  (* ---- curvesbc: extension 'BCMD', u8 1 = Photoshop's modern
     Brightness/Contrast (written only then; absent = legacy) ---- *)
  if (P0.Kind = akBrightContrast) and P0.BcModern then
  begin
    WB(W, Ord('B')); WB(W, Ord('C')); WB(W, Ord('M')); WB(W, Ord('D'));
    WB(W, 1);
  end;
  (* ---- end curvesbc ---- *)
  (* ---- huesat: extension 'HSX2', u32 length, ImgHueSat payload: colorize
     and the colour ranges (written only when they do something or carry
     Photoshop data; absent = defaults) ---- *)
  if (P0.Kind = akHueSat) and not HueSatExtraIsDefault(P0.HueSatX) then
  begin
    WB(W, Ord('H')); WB(W, Ord('S')); WB(W, Ord('X')); WB(W, Ord('2'));
    XB := HueSatExtraToBytes(P0.HueSatX);
    W32(W, Length(XB));
    for I := 0 to High(XB) do WB(W, XB[I]);
  end;
  (* ---- end huesat ---- *)
  (* ---- adjmore: 'GMX1' + u32 length + ImgGradMap payload (every gradient
     setting); 'EXPL' + u8 1 (32-bit exposure, written only then); 'SHX1' +
     u32 length + ImgShadowHigh payload (Shadows/Highlights filter layers) ---- *)
  if P0.Kind = akGradientMap then
  begin
    WB(W, Ord('G')); WB(W, Ord('M')); WB(W, Ord('X')); WB(W, Ord('1'));
    XB := GmToBytes(GmEffective(P0.GradX, P0.GradStart, P0.GradEnd)); (* canonical *)
    W32(W, Length(XB));
    for I := 0 to High(XB) do WB(W, XB[I]);
  end;
  if (P0.Kind = akExposure) and P0.ExpLinear then
  begin
    WB(W, Ord('E')); WB(W, Ord('X')); WB(W, Ord('P')); WB(W, Ord('L'));
    WB(W, 1);
  end;
  if (P0.Kind = akFilter) and SameText(P0.FilterName, ShFilterName) then
  begin
    WB(W, Ord('S')); WB(W, Ord('H')); WB(W, Ord('X')); WB(W, Ord('1'));
    XB := ShToBytes(ShWithFilterParams(P0.ShX, P0.FilterParams[0], P0.FilterParams[1],
      P0.FilterParams[2])); (* canonical: the filter's three values win *)
    W32(W, Length(XB));
    for I := 0 to High(XB) do WB(W, XB[I]);
  end;
  (* ---- end adjmore ---- *)
  (* ---- greyadj: 'EXPG' + u16 count + count u16 (the grey curve; 0 =
     gamma 1.75), only for a greyscale Exposure ---- *)
  if (P0.Kind = akExposure) and P0.ExpGrey then
  begin
    WB(W, Ord('E')); WB(W, Ord('X')); WB(W, Ord('P')); WB(W, Ord('G'));
    I := Min(Length(P0.ExpTrc), 4096);
    if I < 2 then I := 0;
    WB(W, I and 255); WB(W, I shr 8);
    for J := 0 to I - 1 do
    begin
      WB(W, P0.ExpTrc[J] and 255);
      WB(W, P0.ExpTrc[J] shr 8);
    end;
  end;
  (* ---- end greyadj ---- *)
  SetLength(W.B, W.N);
  Result := W.B;
end;

function AdjustParamsToBytes(const P: TAdjustParams): TBytes;
begin
  Result := ParamsToBytesOf(AdjustStandIn(P), P); (* smartadj *)
end;

type
  TByteReader = record
    B: TBytes;
    P, Lim: Integer;
    Ok: Boolean;
  end;

function RB(var R: TByteReader): Integer;
begin
  if R.P >= R.Lim then
  begin
    R.Ok := False;
    Exit(0);
  end;
  Result := R.B[R.P];
  Inc(R.P);
end;

function R16(var R: TByteReader): Integer;
begin
  Result := RB(R);
  Result := Result or (RB(R) shl 8);
end;

function R32(var R: TByteReader): Integer;
var
  V: Cardinal;
begin
  V := Cardinal(RB(R));
  V := V or (Cardinal(RB(R)) shl 8);
  V := V or (Cardinal(RB(R)) shl 16);
  V := V or (Cardinal(RB(R)) shl 24);
  Result := Integer(V);
end;

function RF(var R: TByteReader): Single;
begin
  Result := R32(R) / 65536;
end;

function RPx(var R: TByteReader): TPixel;
begin
  Result.B := RB(R);
  Result.G := RB(R);
  Result.R := RB(R);
  Result.A := RB(R);
end;

function RStr(var R: TByteReader): string;
var
  N, I: Integer;
  U: UTF8String;
begin
  Result := '';
  N := R32(R);
  if (N < 0) or (N > R.Lim - R.P) or (N > 4096) then
  begin
    R.Ok := False;
    Exit;
  end;
  SetLength(U, N);
  for I := 1 to N do U[I] := AnsiChar(RB(R));
  Result := string(U);
end;

function AdjustParamsEqual(const A, B: TAdjustParams): Boolean;
var
  X, Y: TBytes;
begin
  X := AdjustParamsToBytes(A);
  Y := AdjustParamsToBytes(B);
  Result := (Length(X) = Length(Y)) and ((Length(X) = 0) or CompareMem(@X[0], @Y[0], Length(X)));
end;

function AdjustParamsFromBytes(const B: TBytes; Ofs, Len: Integer; out P: TAdjustParams): Boolean;
var
  R: TByteReader;
  C: TToneChannel;
  I, J, N, Id: Integer;
  K, Found: TAdjustKind;
  HasKind: Boolean;
  GmHas, ShHas: Boolean; (* adjmore *)
begin
  P := AdjustDefaults(akLevels);
  Result := False;
  if (Ofs < 0) or (Len < 3) or (Ofs + Len > Length(B)) then Exit;
  R.B := B;
  R.P := Ofs;
  R.Lim := Ofs + Len;
  R.Ok := True;
  if R16(R) <> AdjPayloadVersion then Exit;
  Id := RB(R);
  HasKind := False;
  Found := akLevels;
  for K := Low(TAdjustKind) to High(TAdjustKind) do
    if AdjustKindIds[K] = Id then
    begin
      Found := K;
      HasKind := True;
    end;
  if not HasKind then Exit;
  P.Kind := Found;
  for C := Low(TToneChannel) to High(TToneChannel) do
  begin
    P.Levels[C].InBlack := EnsureRange(R32(R), 0, 254);
    P.Levels[C].InWhite := EnsureRange(R32(R), P.Levels[C].InBlack + 1, 255);
    P.Levels[C].Gamma := EnsureRange(RF(R), MinGamma, MaxGamma);
    P.Levels[C].OutBlack := EnsureRange(R32(R), 0, 255);
    P.Levels[C].OutWhite := EnsureRange(R32(R), 0, 255);
  end;
  for C := Low(TToneChannel) to High(TToneChannel) do
  begin
    N := R32(R);
    if (N < 0) or (N > 256) then Exit;
    SetLength(P.Curves.Points[C], N);
    for I := 0 to N - 1 do
    begin
      P.Curves.Points[C][I].X := EnsureRange(R16(R), 0, 255);
      P.Curves.Points[C][I].Y := EnsureRange(R16(R), 0, 255);
    end;
    if N > 0 then P.Curves.Points[C] := CurveNormalize(P.Curves.Points[C])
    else CurveReset(P.Curves.Points[C]);
  end;
  P.Brightness := EnsureRange(R32(R), -150, 150); (* curvesbc: modern range *)
  P.Contrast := EnsureRange(R32(R), -100, 100);
  P.Hue := EnsureRange(R32(R), -180, 180);
  P.Saturation := EnsureRange(R32(R), -100, 100);
  P.Lightness := EnsureRange(R32(R), -100, 100);
  for I := 0 to 2 do
    for J := 0 to 2 do P.Balance[I][J] := EnsureRange(R32(R), -100, 100);
  P.BalancePreserveLum := RB(R) <> 0;
  P.Exposure := EnsureRange(RF(R), -20, 20);
  P.ExpOffset := EnsureRange(RF(R), -1, 1);
  P.ExpGamma := EnsureRange(RF(R), MinGamma, MaxGamma);
  P.Threshold := EnsureRange(R32(R), 0, 255);
  P.PosterizeLevels := EnsureRange(R32(R), 2, 64);
  P.GradStart := RPx(R);
  P.GradEnd := RPx(R);
  P.GradReverse := RB(R) <> 0;
  for I := 0 to 2 do
    for J := 0 to 3 do P.Mixer[I][J] := EnsureRange(R32(R), -200, 200);
  P.Monochrome := RB(R) <> 0;
  P.PhotoColor := RPx(R);
  P.PhotoDensity := EnsureRange(R32(R), 0, 100);
  P.PhotoPreserveLum := RB(R) <> 0;
  P.FilterName := RStr(R);
  for I := 0 to 2 do P.FilterParams[I] := RF(R);
  P.FilterColor := RPx(R);
  (* ---- smartadj: the extension of the newer kinds ---- *)
  if R.Ok and (R.P + 9 <= R.Lim) and (R.B[R.P] = Ord('M')) and (R.B[R.P + 1] = Ord('O')) and
    (R.B[R.P + 2] = Ord('R')) and (R.B[R.P + 3] = Ord('E')) then
  begin
    Inc(R.P, 4);
    Id := RB(R);
    N := R32(R);
    HasKind := False;
    for K := Low(TAdjustKind) to High(TAdjustKind) do
      if AdjustKindIds[K] = Id then
      begin
        Found := K;
        HasKind := True;
      end;
    if (not HasKind) or (N < 0) or (N > R.Lim - R.P) then Exit;
    if not AdjustMoreFromBytes(R.B, R.P, N, P.More) then Exit;
    Inc(R.P, N);
    P.Kind := Found;
  end;
  (* ---- end smartadj ---- *)
  (* ---- curvesbc ---- *)
  if R.Ok and (R.P + 5 <= R.Lim) and (R.B[R.P] = Ord('B')) and (R.B[R.P + 1] = Ord('C')) and
    (R.B[R.P + 2] = Ord('M')) and (R.B[R.P + 3] = Ord('D')) then
  begin
    Inc(R.P, 4);
    P.BcModern := RB(R) = 1;
  end;
  if P.Kind <> akBrightContrast then P.BcModern := False
  else if not P.BcModern then
  begin
    P.Brightness := EnsureRange(P.Brightness, -100, 100);
    P.Contrast := EnsureRange(P.Contrast, -100, 100);
  end
  else
    P.Contrast := EnsureRange(P.Contrast, PsContrastMinModern, PsContrastMaxModern);
  (* ---- end curvesbc ---- *)
  (* ---- huesat ---- *)
  if R.Ok and (R.P + 8 <= R.Lim) and (R.B[R.P] = Ord('H')) and (R.B[R.P + 1] = Ord('S')) and
    (R.B[R.P + 2] = Ord('X')) and (R.B[R.P + 3] = Ord('2')) then
  begin
    Inc(R.P, 4);
    N := R32(R);
    if (N < 0) or (N > R.Lim - R.P) then Exit;
    if not HueSatExtraFromBytes(R.B, R.P, N, P.HueSatX) then Exit;
    Inc(R.P, N);
  end;
  if P.Kind <> akHueSat then P.HueSatX := HueSatExtraDefaults;
  (* ---- end huesat ---- *)
  (* ---- adjmore ---- *)
  GmHas := False;
  if R.Ok and (R.P + 8 <= R.Lim) and (R.B[R.P] = Ord('G')) and (R.B[R.P + 1] = Ord('M')) and
    (R.B[R.P + 2] = Ord('X')) and (R.B[R.P + 3] = Ord('1')) then
  begin
    Inc(R.P, 4);
    N := R32(R);
    if (N < 0) or (N > R.Lim - R.P) then Exit;
    if not GmFromBytes(R.B, R.P, N, P.GradX) then Exit;
    Inc(R.P, N);
    GmHas := True;
  end;
  if (P.Kind = akGradientMap) and not GmHas then P.GradX := GmTwoStops(P.GradStart, P.GradEnd)
  else if P.Kind <> akGradientMap then P.GradX := GmDefaults;
  if R.Ok and (R.P + 5 <= R.Lim) and (R.B[R.P] = Ord('E')) and (R.B[R.P + 1] = Ord('X')) and
    (R.B[R.P + 2] = Ord('P')) and (R.B[R.P + 3] = Ord('L')) then
  begin
    Inc(R.P, 4);
    P.ExpLinear := RB(R) = 1;
  end;
  if P.Kind <> akExposure then P.ExpLinear := False;
  ShHas := False;
  if R.Ok and (R.P + 8 <= R.Lim) and (R.B[R.P] = Ord('S')) and (R.B[R.P + 1] = Ord('H')) and
    (R.B[R.P + 2] = Ord('X')) and (R.B[R.P + 3] = Ord('1')) then
  begin
    Inc(R.P, 4);
    N := R32(R);
    if (N < 0) or (N > R.Lim - R.P) then Exit;
    if not ShFromBytes(R.B, R.P, N, P.ShX) then Exit;
    Inc(R.P, N);
    ShHas := True;
  end;
  if (P.Kind = akFilter) and SameText(P.FilterName, ShFilterName) then
  begin
    if not ShHas then
      P.ShX := ShFromFilterParams(P.FilterParams[0], P.FilterParams[1], P.FilterParams[2]);
  end
  else
    P.ShX := ShDefaults;
  (* ---- end adjmore ---- *)
  (* ---- greyadj ---- *)
  if R.Ok and (R.P + 6 <= R.Lim) and (R.B[R.P] = Ord('E')) and (R.B[R.P + 1] = Ord('X')) and
    (R.B[R.P + 2] = Ord('P')) and (R.B[R.P + 3] = Ord('G')) then
  begin
    N := R.B[R.P + 4] or (R.B[R.P + 5] shl 8);
    if R.P + 6 + N * 2 > R.Lim then
      R.Ok := False (* a cut short curve: the payload is damaged *)
    else
    begin
      Inc(R.P, 6);
      P.ExpGrey := True;
      SetLength(P.ExpTrc, N);
      for I := 0 to N - 1 do
        P.ExpTrc[I] := R.B[R.P + I * 2] or (R.B[R.P + I * 2 + 1] shl 8);
      Inc(R.P, N * 2);
    end;
  end;
  if P.Kind <> akExposure then
  begin
    P.ExpGrey := False;
    P.ExpTrc := nil;
  end;
  (* ---- end greyadj ---- *)
  (* later versions may append fields: they are ignored here *)
  Result := R.Ok;
end;

(* ---- smartadj ---- *)
function AdjustMoreKindOf(K: TAdjustKind; out MK: TMoreKind): Boolean;
begin
  Result := True;
  MK := mkBlackWhite;
  case K of
    akBlackWhite: MK := mkBlackWhite;
    akSelectiveColor: MK := mkSelectiveColor;
    akVibrance: MK := mkVibrance;
    akColorLookup: MK := mkColorLookup;
  else
    Result := False;
  end;
end;

function AdjustStandIn(const P: TAdjustParams): TAdjustParams;
var
  MK: TMoreKind;
begin
  Result := P;
  if not AdjustMoreKindOf(P.Kind, MK) then Exit;
  if P.Kind = akBlackWhite then
  begin
    Result := AdjustBlackWhiteDefaults;
    Result.More := P.More;
  end
  else
  begin
    Result := AdjustDefaults(akCurves);
    Result.More := P.More;
  end;
end;
(* ---- end smartadj ---- *)

initialization
  AdjustCompositeProc := AdjustComposite;

end.
