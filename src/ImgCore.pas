unit ImgCore;

(*
  FMXPaint - core raster engine.
  Pure Object Pascal: compiles with Free Pascal ({$MODE DELPHI}) and Delphi.
  No UI dependencies. Every other engine unit builds on the types here.

  Conventions
  - TPixel is BGRA, 8 bits per channel, straight (non-premultiplied) alpha.
    That memory layout matches FMX TAlphaColor on little-endian targets.
  - A document is a stack of "objects" (layers). Objects[0] is the base
    (background) object and is drawn first; higher indices are drawn on top.
  - The document selection is a TMask (0 = not selected, 255 = fully
    selected). An empty mask (HasSelection = False) means "whole image".
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}

interface

uses
  SysUtils, Classes, Math, Contnrs;

type
  TPixel = packed record
    B, G, R, A: Byte;
  end;
  PPixel = ^TPixel;
  TPixelArray = array[0..(MaxInt div SizeOf(TPixel)) - 1] of TPixel;
  PPixelArray = ^TPixelArray;
  TPixelDynArray = array of TPixel;

  TIntRect = record
    Left, Top, Right, Bottom: Integer; (* Right/Bottom are exclusive *)
  end;

  TFPoint = record
    X, Y: Single;
  end;
  TFPointArray = array of TFPoint;

  TIntSeg = record
    X1, Y1, X2, Y2: Integer;
  end;
  TIntSegArray = array of TIntSeg;

  (* Files store Ord(TBlendMode): new modes are only ever appended.
     The modes after bmColorBurn are computed by ImgBlend (one place for the
     maths, shared with the 16-bit compositor). bmAdd is Photoshop's Linear
     Dodge (Add). bmPassThrough is for groups; a single layer draws as Normal. *)
  TBlendMode = (bmNormal, bmMultiply, bmScreen, bmOverlay, bmDarken,
    bmLighten, bmDifference, bmAdd, bmSubtract, bmColorDodge, bmColorBurn,
    (* ---- blend modes added for Photoshop parity ---- *)
    bmSoftLight, bmHardLight, bmVividLight, bmLinearLight, bmPinLight, bmHardMix,
    bmExclusion, bmDivide, bmLinearBurn, bmDarkerColor, bmLighterColor,
    bmHue, bmSaturation, bmColor, bmLuminosity, bmDissolve, bmPassThrough);

  { TRaster }

  TRaster = class
  private
    FWidth, FHeight: Integer;
    FData: TPixelDynArray;
    function GetPixel(X, Y: Integer): TPixel;
    procedure SetPixel(X, Y: Integer; const Value: TPixel);
  public
    constructor Create(AWidth, AHeight: Integer); overload;
    constructor Create(AWidth, AHeight: Integer; const Fill: TPixel); overload;
    procedure SetSize(AWidth, AHeight: Integer);
    procedure Clear(const Fill: TPixel);
    procedure Assign(Source: TRaster);
    function Clone: TRaster;
    function Scanline(Y: Integer): PPixelArray; inline;
    function PixelPtr(X, Y: Integer): PPixel; inline;
    function InBounds(X, Y: Integer): Boolean; inline;
    function BoundsRect: TIntRect;
    (* Copies a rectangle of Source to (DX,DY) in Self, clipped, no blending *)
    procedure CopyRect(Source: TRaster; const SrcRect: TIntRect; DX, DY: Integer);
    (* Alpha-composites Source onto Self at (DX,DY) *)
    (* prec14: mixes as a layer in the compositors (BlendPixelLayerAt) *)
    procedure Draw(Source: TRaster; DX, DY: Integer; Opacity: Byte = 255;
      Mode: TBlendMode = bmNormal);
    procedure Crop(const R: TIntRect);
    procedure FlipHorizontal;
    procedure FlipVertical;
    procedure Rotate90CW;
    procedure Rotate90CCW;
    procedure Rotate180;
    (* Bilinear resample to a new size *)
    procedure Resample(NewWidth, NewHeight: Integer);
    (* Enlarge/shrink canvas; old content placed at (OffX,OffY) *)
    procedure ResizeCanvas(NewWidth, NewHeight, OffX, OffY: Integer; const Fill: TPixel);
    (* Bilinear sample with edge clamping, coordinates in pixels *)
    function SampleBilinear(FX, FY: Single): TPixel;
    property Width: Integer read FWidth;
    property Height: Integer read FHeight;
    property Pixels[X, Y: Integer]: TPixel read GetPixel write SetPixel; default;
    property Data: TPixelDynArray read FData;
  end;

  { TMask }

  TMask = class
  private
    FWidth, FHeight: Integer;
    FData: TBytes;
    function GetValue(X, Y: Integer): Byte;
    procedure SetValue(X, Y: Integer; Value: Byte);
  public
    constructor Create(AWidth, AHeight: Integer);
    procedure SetSize(AWidth, AHeight: Integer);
    procedure Clear;                      (* everything 0 *)
    procedure Fill(Value: Byte);
    procedure Assign(Source: TMask);
    function Clone: TMask;
    procedure Invert;
    function IsEmpty: Boolean;            (* all 0 *)
    function Bounds: TIntRect;            (* bounding box of non-zero, empty rect if none *)
    function RowPtr(Y: Integer): PByte; inline;
    (* geometry, mirroring TRaster *)
    procedure FlipHorizontal;
    procedure FlipVertical;
    procedure Rotate90CW;
    procedure Rotate90CCW;
    procedure Rotate180;
    (* new size, old content placed at (OffX,OffY), rest 0 *)
    procedure ResizeCanvas(NewWidth, NewHeight, OffX, OffY: Integer);
    property Width: Integer read FWidth;
    property Height: Integer read FHeight;
    property Values[X, Y: Integer]: Byte read GetValue write SetValue; default;
  end;

  (* ---- hibit: high bit depth companion raster ----
     The class is abstract here; ImgHiBit.TRaster16 implements it and sets
     HiRasterClass. In a 16-bit document every object carries one (Hi)
     next to its 8-bit Raster, which stays the display/proxy copy:
     Raster = Hi rounded to 8 bits wherever Hi is valid. Operations without a
     16-bit path change Raster only; SyncHi then rebuilds Hi from Raster for
     the pixels that no longer match (they lose their extra precision). *)
  TRasterHi = class;
  TRasterHiClass = class of TRasterHi;
  TRasterHi = class
  public
    constructor Create(AWidth, AHeight: Integer); virtual;
    function HiWidth: Integer; virtual; abstract;
    function HiHeight: Integer; virtual; abstract;
    function CloneHi: TRasterHi; virtual; abstract;
    (* geometry, mirroring TRaster *)
    procedure HiCrop(const R: TIntRect); virtual; abstract;
    procedure HiFlipHorizontal; virtual; abstract;
    procedure HiFlipVertical; virtual; abstract;
    procedure HiRotate90CW; virtual; abstract;
    procedure HiRotate90CCW; virtual; abstract;
    procedure HiRotate180; virtual; abstract;
    procedure HiResample(NewWidth, NewHeight: Integer); virtual; abstract;
    procedure HiResizeCanvas(NewWidth, NewHeight, OffX, OffY: Integer; const Fill: TPixel); virtual; abstract;
    (* alpha-composites Source (same class) onto Self at (DX,DY) *)
    procedure HiDraw(Source: TRasterHi; DX, DY: Integer; Opacity: Byte; Mode: TBlendMode); virtual; abstract;
    (* Dest := Self rounded to 8 bits (resized to match) *)
    procedure ToRaster(Dest: TRaster); virtual; abstract;
    (* Self := Src widened (exact: v * 257) *)
    procedure FromRaster(Src: TRaster); virtual; abstract;
    (* Rebuilds the pixels whose 8-bit rounding differs from Src (all of them
       when the size differs). Returns the number of pixels rebuilt. *)
    function SyncFrom(Src: TRaster): Int64; virtual; abstract;
    (* raw storage, for undo hashing and compares *)
    function DataPtr: Pointer; virtual; abstract;
    function DataBytes: Int64; virtual; abstract;
  end;

  { TImgObject - a layer in Picture-Publisher-style terms }

  TLayerMask = class;

  (* ---- fxpsd ----
     Per-object data a feature unit owns (ImgLayerFx: layer effects). The
     object frees it and CopyLayerProps clones it. *)
  TImgObjectExtra = class
  public
    function CloneExtra: TImgObjectExtra; virtual; abstract;
    (* draws something: the object needs the general compositor *)
    function IsActive: Boolean; virtual; abstract;
  end;
  (* ---- end fxpsd ---- *)

  TImgObject = class
  public
    Name: string;
    Raster: TRaster;
    Left, Top: Integer;       (* position of Raster inside the document *)
    Opacity: Byte;
    Visible: Boolean;
    Locked: Boolean;
    BlendMode: TBlendMode;
    Hi: TRasterHi;            (* hibit: 16-bit companion of Raster, nil in 8-bit documents *)
    constructor Create(const AName: string; AWidth, AHeight: Integer);
    destructor Destroy; override;
    function Clone: TImgObject; virtual;
    function DocRect: TIntRect;
    (* ---- adjustment layers (ImgAdjust) ----
       An adjustment object holds no picture: its Raster is its mask and it
       changes the composite of everything below it. Plain objects answer
       False / do nothing. *)
    function IsAdjustment: Boolean; virtual;
    (* Applies the adjustment, through its mask, opacity and blend mode, to
       Dest inside R (Dest coordinates); Dest pixel (x,y) is document pixel
       (x + DestLeft, y + DestTop). *)
    procedure ApplyAdjustment(Dest: TRaster; DestLeft, DestTop: Integer;
      const R: TIntRect); virtual;
    (* the pixels below changed inside R (document coordinates): drop
       whatever the object cached about them *)
    procedure InvalidateAdjustCache(const R: TIntRect); virtual;
    (* ---- end adjustment layers ---- *)
    (* ---- layers: groups, layer masks, clipping, PSD round trip ----
       (ImgLayers composites and edits them; ImgPsdLayers reads / writes
       them in PSD files)
       Groups live in the flat object list: a group object (TImgGroup,
       no pixels) sits ABOVE its children, which are the run of objects
       directly below it with a greater Depth. Depth 0 = top level. *)
  public
    Depth: Integer;
    (* clipping mask: the object only shows where the base below it (the
       nearest unclipped object at the same depth) is opaque *)
    Clipped: Boolean;
    (* grey layer mask (owned), nil = none *)
    LayerMask: TLayerMask;
    (* PSD: 0 plain pixels, 1 text, 2 smart object, 3 shape / fill, 4 other
       (objects-panel badge); PsdKeep: raw PSD blocks kept for the round
       trip (ImgPsdLayers; dropped once the pixels change) *)
    PsdKind: Byte;
    PsdKeep: TBytes;
    (* anti-aliased text: the coverage is mixed in gamma space with the
       document's TextGamma (Photoshop's "Blend Text Colors Using Gamma") *)
    TextGammaBlend: Boolean;
    (* ---- fxpsd ---- layer effects (ImgLayerFx.TLayerFx), nil = none *)
    LayerFx: TImgObjectExtra;
    (* ---- end fxpsd ---- *)
    (* ---- vecstroke ---- the vector path of a shape layer
       (ImgPsdVector.TVecShape), nil = none *)
    VecShape: TImgObjectExtra;
    (* ---- end vecstroke ---- *)
    (* ---- labmix ---- an adjustment's own data for a CMYK / Lab working
       space (ImgWorkSpaceAdj; e.g. the C, M, Y, K curves of a CMYK file),
       with a signature of the parameters it belongs to *)
    WsAdjust: TBytes;
    (* ---- end labmix ---- *)
    (* ---- cmykdata ---- the CMYK channels the object was read with
       (ImgCmykPlane.TCmykPlane), nil = none *)
    CmykData: TImgObjectExtra;
    (* ---- end cmykdata ---- *)
    (* ---- shapemask ---- a group that is an artboard
       (ImgArtboard.TArtboard), nil = none *)
    Artboard: TImgObjectExtra;
    (* ---- end shapemask ---- *)
    (* ---- frame12 ---- a group that is a Photoshop frame
       (ImgFrame.TFrame), nil = none *)
    Frame: TImgObjectExtra;
    (* ---- end frame12 ---- *)
    (* ---- lab13 ---- the Lab channels the object was read with
       (ImgLabPlane.TLabPlane), nil = none *)
    LabData: TImgObjectExtra;
    (* ---- end lab13 ---- *)
    function IsGroup: Boolean; virtual;
    (* copies Depth, Clipped, a clone of LayerMask, PsdKind, PsdKeep,
       TextGammaBlend *)
    procedure CopyLayerProps(Source: TImgObject);
    (* ---- end layers ---- *)
  end;

  (* ---- layers ----
     A layer mask is an object too, so every painting tool, fill, effect
     and the move tool edit it when the document targets the mask
     (TImgDocument.MaskTarget makes Doc.Active return it). Its Raster is
     grey: the mask value of a pixel is luminance * alpha (white = shown,
     black or erased = hidden); outside the raster it is DefaultColor.
     Left / Top are document coordinates. Linked: the mask follows its
     owner's moves (OwnerLeft / OwnerTop remember where the owner was). *)
  TLayerMask = class(TImgObject)
  public
    DefaultColor: Byte;
    Enabled: Boolean;
    Linked: Boolean;
    OwnerLeft, OwnerTop: Integer;
    (* ---- maskfeather ---- Photoshop's mask Density and Feather
       (ImgMaskFx, ImgVecMask): Density 0..255 (255 = the mask as painted; a hidden
       pixel v becomes 255 - Density * (255 - v) / 255), Feather in pixels
       (a blur of the mask, 0 = none). FxCache: the effective mask built
       from them (ImgMaskFx owns it; FxKey / FxHash say what it was built
       from); freed with the mask, not cloned. *)
    Density: Byte;
    Feather: Double;
    FxCache: TObject;
    FxKey: string;
    FxHash: UInt64;
    (* the document's canvas while compositing (ImgMaskFx.MaskFxPrepare
       sets it): past it the feather repeats the canvas edge *)
    FxCanvas: TIntRect;
    destructor Destroy; override;
    (* ---- end maskfeather ---- *)
    constructor CreateMask(AWidth, AHeight: Integer; Fill: Byte);
    function Clone: TImgObject; override;
    function ValueAt(DocX, DocY: Integer): Byte;
    (* follows the owner's move when linked *)
    procedure SyncToOwner(Owner: TImgObject);
  end;

  (* a folder of objects: no pixels of its own *)
  TImgGroup = class(TImgObject)
  public
    Collapsed: Boolean;
    constructor CreateGroup(const AName: string);
    function Clone: TImgObject; override;
    function IsGroup: Boolean; override;
  end;
  (* ---- end layers ---- *)

  { TImgDocument }

  TImgDocument = class;
  (* ImgAdjust installs this: composites a document holding adjustment
     objects into Dest (document size) inside R *)
  TAdjustCompositeProc = procedure(Doc: TImgDocument; Dest: TRaster;
    const R: TIntRect; Checker: Boolean);

  TImgDocument = class
  private
    FWidth, FHeight: Integer;
    FObjects: TObjectList;
    FActiveIndex: Integer;
    FMask: TMask;
    FOnChange: TNotifyEvent;
    FUpdateCount: Integer;
    FChangeStamp: Cardinal;   (* hibit *)
    function GetObject(Index: Integer): TImgObject;
    function GetCount: Integer;
    function GetActive: TImgObject;
    procedure SetActiveIndex(Value: Integer);
  public
    FileName: string;
    Modified: Boolean;
    DPI: Integer;
    (* --- colour management (ImgIcc): the document's ICC profile; empty =
       sRGB. Pixels are in this space. Copied by Clone/AssignFrom. --- *)
    IccProfile: TBytes;
    (* --- end colour management --- *)
    (* ---- hibit ---- *)
    BitDepth: Integer;        (* bits per channel: 8 (default) or 16 *)
    HiPrecisionLost: Int64;   (* pixels SyncHi had to rebuild from 8 bits (never reset by the engine) *)
    HiWarned: Boolean;        (* the UI told the user about it *)
    (* 16-bit documents: makes every object's Hi match its Raster (creates
       missing ones, rebuilds pixels changed by 8-bit operations).
       8-bit documents: frees any Hi. *)
    procedure SyncHi;
    function IsHiBit: Boolean;
    (* adjustment layers + hibit: a visible adjustment object needs the 8-bit
       compositor (the 16-bit one only knows pixel objects) *)
    function HasVisibleAdjustment: Boolean;
    property ChangeStamp: Cardinal read FChangeStamp;  (* incremented by Changed *)
    (* ---- end hibit ---- *)
    (* ---- layers ----
       MaskTarget: paint / edit the layer mask of the active object (Active
       then returns the mask object); MaskView: show that mask alone.
       Neither is saved nor undone (view state). *)
  public
    MaskTarget: Boolean;
    MaskView: Boolean;
    (* PSD: raw document-level blocks (linked smart-object data, patterns,
       text engine data) kept for the round trip (ImgPsdLayers) *)
    PsdGlobalKeep: TBytes;
    (* the gamma text objects (TextGammaBlend) are mixed with; 1 = plain *)
    TextGamma: Single;
    (* the document's colour space for mixing: True = Lab (a Lab file);
       the pixels are still RGB, semi-transparent ones mix in Lab *)
    LabBlend: Boolean;
    (* ---- fxpsd ---- Photoshop's "global light" of the layer effects
       (degrees; defaults 120 / 30) *)
    FxGlobalAngle, FxGlobalAltitude: Double;
    (* ---- end fxpsd ---- *)
    (* ---- labmix ---- the CMYK working space (ImgWorkSpace): True = a
       CMYK file; blending and semi-transparent mixing happen in CMYK
       through CmykBlendIcc (empty = FMXPaint's generic CMYK profile).
       The pixels stay RGB. Never together with LabBlend. *)
    CmykBlend: Boolean;
    CmykBlendIcc: TBytes;
    (* ---- end labmix ---- *)
    (* ---- compose32 ---- the linear-light working space (ImgWorkSpace,
       a 32-bit file): the pixels stay sRGB-encoded; blending, opacity,
       masks and semi-transparent pixels mix in linear light. Never
       together with LabBlend / CmykBlend. *)
    LinearBlend: Boolean;
    (* ---- end compose32 ---- *)
    (* ---- greyadj ---- the document's colour mode: True = greyscale
       (Image > Mode > Grayscale, or a greyscale PSD): the pixels stay RGB
       with R = G = B; PSD / PSB files are saved as greyscale (ImgGreyMode).
       GreyIcc: the grey profile (a PSD's own; empty = none) *)
    GreyMode: Boolean;
    GreyIcc: TBytes;
    (* ---- end greyadj ---- *)
    (* ---- compose2 ---- a 32-bit document with values above 1 (HDR): its
       16-bit samples hold linear / LinearScale, sRGB-encoded (ImgLinear32);
       0 or 1 = no scale. A power of 2. *)
    LinearScale: Double;
    (* ---- end compose2 ---- *)
    (* ---- prec14 ---- the 8-bit mixes truncate as before instead of
       rounding (BlendPixelTrunc): set for PSD files whose merged image was
       not made by Photoshop (ImgPrec14.PsdTruncWriter); not saved *)
    BlendTrunc8: Boolean;
    (* ---- end prec14 ---- *)
    (* the object at ActiveIndex, never the mask *)
    function ActiveLayer: TImgObject;
    (* some object is a group, nested, clipped or has an enabled mask, or
       the mask is viewed: needs ImgLayers' compositor *)
    function HasLayerStructure: Boolean;
    (* HasVisibleAdjustment or HasLayerStructure: the 16-bit compositor
       falls back to the 8-bit one *)
    function NeedsGeneralCompositor: Boolean;
    (* repairs Depth values after objects were added, deleted or moved *)
    procedure NormalizeDepths;
    (* low level: insert / take out without depth rules or Changed *)
    procedure InsertObjectAt(Index: Integer; Obj: TImgObject);
    function ExtractObjectAt(Index: Integer): TImgObject;
    (* masks follow their owners' moves; image geometry for the masks *)
    procedure SyncLayerMasks;
    procedure LayerMaskGeometry(Op, A, B, C, D: Integer);
    (* ---- end layers ---- *)
    constructor Create(AWidth, AHeight: Integer; const Background: TPixel);
    destructor Destroy; override;
    function Clone: TImgDocument;
    procedure AssignFrom(Source: TImgDocument); (* deep copy, keeps OnChange *)
    procedure Changed;
    procedure BeginUpdate;
    procedure EndUpdate;
    (* Object management *)
    function AddObject(const AName: string): TImgObject; overload;   (* transparent, doc size *)
    function AddObject(Obj: TImgObject): TImgObject; overload;       (* takes ownership, inserts above active *)
    procedure DeleteObject(Index: Integer);
    procedure MoveObject(FromIndex, ToIndex: Integer);
    function DuplicateObject(Index: Integer): TImgObject;
    procedure MergeDown(Index: Integer);
    procedure Flatten;
    (* Selection helpers *)
    function HasSelection: Boolean;
    procedure SelectAll;
    procedure SelectNone;
    (* Raw mask value at a document coordinate. Callers check HasSelection
       ONCE per operation; when it is False the whole image is selected. *)
    function SelectionAt(X, Y: Integer): Byte; inline;
    (* Rendering: composites all visible objects into Dest (resized to doc size).
       If Checker is True, transparent areas show a grey checkerboard. *)
    procedure Composite(Dest: TRaster; Checker: Boolean = False);
    (* ---- adjustment layers ----
       HasAdjustments: some visible object is an adjustment.
       CompositeRect renders only R (document coordinates) into Dest, which
       must already be document-sized (the view's partial updates).
       InvalidateAdjustCaches: pixels changed outside the document's own
       methods (all, or inside R); Changed does it for everything. *)
    function HasAdjustments: Boolean;
    procedure CompositeRect(Dest: TRaster; const R: TIntRect; Checker: Boolean);
    procedure InvalidateAdjustCaches; overload;
    procedure InvalidateAdjustCaches(const R: TIntRect); overload;
    (* replaces Objects[Index] (freed) by Obj (owned) *)
    procedure ReplaceObject(Index: Integer; Obj: TImgObject);
    (* ---- end adjustment layers ---- *)
    (* Whole-document geometry, applied to every object and the mask *)
    procedure ResizeImage(NewWidth, NewHeight: Integer);
    procedure ResizeCanvas(NewWidth, NewHeight, OffX, OffY: Integer);
    procedure CropTo(const R: TIntRect);
    procedure RotateImage90CW;
    procedure RotateImage90CCW;
    procedure RotateImage180;
    procedure FlipImageHorizontal;
    procedure FlipImageVertical;
    property Width: Integer read FWidth;
    property Height: Integer read FHeight;
    property Count: Integer read GetCount;
    property Objects[Index: Integer]: TImgObject read GetObject; default;
    property ActiveIndex: Integer read FActiveIndex write SetActiveIndex;
    property Active: TImgObject read GetActive;
    property Mask: TMask read FMask;
    property OnChange: TNotifyEvent read FOnChange write FOnChange;
  end;

(* ---- document lifetime hook ----
   Units that keep per-document data in a registry keyed by the document
   (ImgGuides, ...) register a hook that runs at the start of
   TImgDocument.Destroy, so a later document at the same address never
   inherits stale data. *)
type
  TDocDestroyHook = procedure(Doc: TImgDocument);
procedure AddDocDestroyHook(Hook: TDocDestroyHook);

(* Helpers *)
function MakePixel(R, G, B: Byte; A: Byte = 255): TPixel; inline;
function FPoint(X, Y: Single): TFPoint; inline;
function Clamp255(V: Integer): Byte; inline;
function ClampF255(V: Single): Byte; inline;
function IntRect(L, T, R, B: Integer): TIntRect; inline;
function RectWidth(const R: TIntRect): Integer; inline;
function RectHeight(const R: TIntRect): Integer; inline;
function RectIsEmpty(const R: TIntRect): Boolean; inline;
function IntersectIntRect(const A, B: TIntRect): TIntRect;
function UnionIntRect(const A, B: TIntRect): TIntRect;
function Luminance(const P: TPixel): Byte; inline;
function LerpPixel(const A, B: TPixel; T: Byte): TPixel; inline;
(* Blends Src over Dst with the given mode and extra 0..255 coverage *)
procedure BlendPixel(var Dst: TPixel; const Src: TPixel; Mode: TBlendMode; Coverage: Byte);
(* The same at document position (X, Y): needed by Dissolve (elsewhere it
   draws as Normal) *)
procedure BlendPixelAt(var Dst: TPixel; const Src: TPixel; Mode: TBlendMode; Coverage: Byte;
  X, Y: Integer);
(* ---- prec14 ---- the compositors' mixes (ImgPrec14): over an opaque
   backdrop Photoshop rounds to the nearest level where BlendPixel (kept
   for tools and filters) truncates.
   BlendPixelLayer(At): a layer's own pixels; Normal, Darken, Lighten,
   Multiply, Screen and Overlay rounded.
   BlendPixelPs(At): layer effects; Normal, Darken and Lighten rounded.
   BlendPixelTrunc(At): the truncating mix (= BlendPixel), named so. *)
procedure BlendPixelTrunc(var Dst: TPixel; const Src: TPixel; Mode: TBlendMode; Coverage: Byte);
procedure BlendPixelTruncAt(var Dst: TPixel; const Src: TPixel; Mode: TBlendMode; Coverage: Byte;
  X, Y: Integer);
procedure BlendPixelLayerAt(var Dst: TPixel; const Src: TPixel; Mode: TBlendMode; Coverage: Byte;
  X, Y: Integer);
procedure BlendPixelLayer(var Dst: TPixel; const Src: TPixel; Mode: TBlendMode; Coverage: Byte);
procedure BlendPixelPs(var Dst: TPixel; const Src: TPixel; Mode: TBlendMode; Coverage: Byte);
procedure BlendPixelPsAt(var Dst: TPixel; const Src: TPixel; Mode: TBlendMode; Coverage: Byte;
  X, Y: Integer);
(* ---- end prec14 ---- *)
procedure RGBToHSL(R, G, B: Byte; out H, S, L: Single);   (* H 0..360, S/L 0..1 *)
procedure HSLToRGB(H, S, L: Single; out R, G, B: Byte);
function BlendModeName(M: TBlendMode): string;

var
  (* set by ImgAdjust's initialization *)
  AdjustCompositeProc: TAdjustCompositeProc = nil;
  (* ---- layers: set by ImgLayers' initialization ---- *)
  LayerCompositeProc: TAdjustCompositeProc = nil;
  (* merges Doc[Index] into the object below when groups, masks or
     clipping are involved; returns False to use the plain merge *)
  LayerMergeDownProc: function(Doc: TImgDocument; Index: Integer): Boolean = nil;
  (* layers: the 16-bit general compositor (set by ImgLayersHi): the whole
     document into Dest (an object of HiRasterClass, resized) *)
  HiLayerCompositeProc: procedure(Doc: TImgDocument; Dest: TRasterHi) = nil;
  (* hibit: concrete high-depth raster class (set by ImgHiBit) *)
  HiRasterClass: TRasterHiClass = nil;
  (* ---- textplus: the geometry operations of TImgDocument (Image Size,
     Canvas Size, crop, rotate, flip) call this before they change
     anything (Phase 0) and once the objects are done (Phase 1, the
     document still has its old size). Op: 0 resize (A, B = new size),
     1 canvas (A, B = new size, C, D = offset), 2 crop (A, B = the crop's
     left / top), 3 rotate 90 CW, 4 rotate 90 CCW, 5 rotate 180, 6 flip
     horizontal, 7 flip vertical. Set by ImgTextGeom (live text keeps its
     text). ---- *)
  DocGeometryHook: procedure(Doc: TImgDocument; Phase, Op, A, B, C, D: Integer) = nil;
  (* ---- end textplus ---- *)
  (* ---- greyadj ---- sets a document's colour mode (greyscale or RGB)
     and what depends on it (ImgGreyMode); nil: GreyMode alone is set *)
  DocGreyModeHook: procedure(Doc: TImgDocument; Grey: Boolean) = nil;
  (* ---- end greyadj ---- *)

const
  clTransparentPx: TPixel = (B: 0; G: 0; R: 0; A: 0);
  clWhitePx: TPixel = (B: 255; G: 255; R: 255; A: 255);
  clBlackPx: TPixel = (B: 0; G: 0; R: 0; A: 255);

implementation

uses
  ImgBlend, (* blend modes after Color Burn *)
  ImgComp15; (* comp15 *)

(* ---------- helpers ---------- *)

function MakePixel(R, G, B: Byte; A: Byte): TPixel;
begin
  Result.R := R; Result.G := G; Result.B := B; Result.A := A;
end;

function FPoint(X, Y: Single): TFPoint;
begin
  Result.X := X; Result.Y := Y;
end;

function Clamp255(V: Integer): Byte;
begin
  if V < 0 then Result := 0
  else if V > 255 then Result := 255
  else Result := V;
end;

function ClampF255(V: Single): Byte;
begin
  if V <= 0 then Result := 0
  else if V >= 255 then Result := 255
  else Result := Round(V);
end;

function IntRect(L, T, R, B: Integer): TIntRect;
begin
  Result.Left := L; Result.Top := T; Result.Right := R; Result.Bottom := B;
end;

function RectWidth(const R: TIntRect): Integer;
begin
  Result := R.Right - R.Left;
end;

function RectHeight(const R: TIntRect): Integer;
begin
  Result := R.Bottom - R.Top;
end;

function RectIsEmpty(const R: TIntRect): Boolean;
begin
  Result := (R.Right <= R.Left) or (R.Bottom <= R.Top);
end;

function IntersectIntRect(const A, B: TIntRect): TIntRect;
begin
  Result.Left := Max(A.Left, B.Left);
  Result.Top := Max(A.Top, B.Top);
  Result.Right := Min(A.Right, B.Right);
  Result.Bottom := Min(A.Bottom, B.Bottom);
  if RectIsEmpty(Result) then Result := IntRect(0, 0, 0, 0);
end;

function UnionIntRect(const A, B: TIntRect): TIntRect;
begin
  if RectIsEmpty(A) then Exit(B);
  if RectIsEmpty(B) then Exit(A);
  Result.Left := Min(A.Left, B.Left);
  Result.Top := Min(A.Top, B.Top);
  Result.Right := Max(A.Right, B.Right);
  Result.Bottom := Max(A.Bottom, B.Bottom);
end;

function Luminance(const P: TPixel): Byte;
begin
  Result := (P.R * 77 + P.G * 150 + P.B * 29) shr 8;
end;

function LerpPixel(const A, B: TPixel; T: Byte): TPixel;
begin
  Result.R := A.R + ((Integer(B.R) - A.R) * T) div 255;
  Result.G := A.G + ((Integer(B.G) - A.G) * T) div 255;
  Result.B := A.B + ((Integer(B.B) - A.B) * T) div 255;
  Result.A := A.A + ((Integer(B.A) - A.A) * T) div 255;
end;

function BlendChannel(D, S: Integer; Mode: TBlendMode): Integer; inline;
begin
  case Mode of
    bmMultiply: Result := (D * S) div 255;
    bmScreen: Result := 255 - ((255 - D) * (255 - S)) div 255;
    bmOverlay:
      if D < 128 then Result := (2 * D * S) div 255
      else Result := 255 - (2 * (255 - D) * (255 - S)) div 255;
    bmDarken: Result := Min(D, S);
    bmLighten: Result := Max(D, S);
    bmDifference: Result := Abs(D - S);
    bmAdd: Result := Min(255, D + S);
    bmSubtract: Result := Max(0, D - S);
    (* backdrop extremes first, as Photoshop (see ImgBlend) *)
    bmColorDodge:
      if D <= 0 then Result := 0
      else if S >= 255 then Result := 255 else Result := Min(255, (D * 255) div (255 - S));
    bmColorBurn:
      if D >= 255 then Result := 255
      else if S <= 0 then Result := 0 else Result := Max(0, 255 - ((255 - D) * 255) div S);
  else
    Result := S;
  end;
end;

(* ---- prec14 ---- Multiply, Screen and Overlay rounded (as Photoshop) *)
function BlendChannelRnd(D, S: Integer; Mode: TBlendMode): Integer; inline;
begin
  case Mode of
    bmMultiply: Result := (D * S + 127) div 255;
    bmScreen: Result := 255 - ((255 - D) * (255 - S) + 127) div 255;
    bmOverlay:
      if D < 128 then Result := (2 * D * S + 127) div 255
      else Result := 255 - (2 * (255 - D) * (255 - S) + 127) div 255;
  else
    Result := BlendChannel(D, S, Mode);
  end;
end;
(* ---- end prec14 ---- *)

(* ---- prec14 ---- Rnd: an opaque backdrop mixed with rounding (the
   modes ImgPrec14 measured): 0 none (truncated), 1 Normal, Darken and
   Lighten, 2 also Multiply, Screen and Overlay *)
procedure BlendPixelEx(var Dst: TPixel; const Src: TPixel; Mode: TBlendMode; Coverage: Byte;
  Rnd: Integer);
var
  SA, DA, OA: Integer;
  SR, SG, SB: Integer;
begin
  (* ---- comp15 ---- ImgComp15's rules: premultiplied 8-bit mixing over
     pixels that are not opaque and, for layers (Rnd 2), Photoshop's own
     8-bit kernels with a rounded mix in every mode *)
  if Rnd >= 1 then
  begin
    Comp15Blend(Dst, Src, Mode, Coverage, Rnd);
    Exit;
  end;
  (* ---- end comp15 ---- *)
  SA := (Src.A * Coverage + 127) div 255;
  if SA = 0 then Exit;
  DA := Dst.A;
  if (Mode = bmNormal) or (Mode = bmDissolve) or (Mode = bmPassThrough) then
  begin
    SR := Src.R; SG := Src.G; SB := Src.B;
  end
  else if BlendIsExtended(Mode) then
  begin
    BlendRGB8(Mode, Dst.R, Dst.G, Dst.B, Src.R, Src.G, Src.B, SR, SG, SB);
    SR := Src.R + ((SR - Src.R) * DA) div 255;
    SG := Src.G + ((SG - Src.G) * DA) div 255;
    SB := Src.B + ((SB - Src.B) * DA) div 255;
  end
  (* ---- prec14 ---- *)
  else if (Rnd >= 2) and (DA = 255) and (Mode in [bmMultiply, bmScreen, bmOverlay]) then
  begin
    SR := BlendChannelRnd(Dst.R, Src.R, Mode);
    SG := BlendChannelRnd(Dst.G, Src.G, Mode);
    SB := BlendChannelRnd(Dst.B, Src.B, Mode);
  end
  (* ---- end prec14 ---- *)
  else
  begin
    (* the blended colour is only used where there is a destination *)
    SR := Src.R + ((BlendChannel(Dst.R, Src.R, Mode) - Src.R) * DA) div 255;
    SG := Src.G + ((BlendChannel(Dst.G, Src.G, Mode) - Src.G) * DA) div 255;
    SB := Src.B + ((BlendChannel(Dst.B, Src.B, Mode) - Src.B) * DA) div 255;
  end;
  if DA = 255 then
  begin
    (* ---- prec14 ---- *)
    if ((Rnd >= 1) and (Mode in [bmNormal, bmDissolve, bmPassThrough, bmDarken, bmLighten])) or
      ((Rnd >= 2) and (Mode in [bmMultiply, bmScreen, bmOverlay])) then
    begin
      Dst.R := (SR * SA + Dst.R * (255 - SA) + 127) div 255;
      Dst.G := (SG * SA + Dst.G * (255 - SA) + 127) div 255;
      Dst.B := (SB * SA + Dst.B * (255 - SA) + 127) div 255;
      Exit;
    end;
    (* ---- end prec14 ---- *)
    Dst.R := Dst.R + ((SR - Dst.R) * SA) div 255;
    Dst.G := Dst.G + ((SG - Dst.G) * SA) div 255;
    Dst.B := Dst.B + ((SB - Dst.B) * SA) div 255;
    Exit;
  end;
  OA := SA + (DA * (255 - SA)) div 255;
  if OA = 0 then
  begin
    Dst := clTransparentPx;
    Exit;
  end;
  Dst.R := Clamp255((SR * SA + (Dst.R * DA * (255 - SA)) div 255) div OA);
  Dst.G := Clamp255((SG * SA + (Dst.G * DA * (255 - SA)) div 255) div OA);
  Dst.B := Clamp255((SB * SA + (Dst.B * DA * (255 - SA)) div 255) div OA);
  Dst.A := OA;
end;

(* ---- prec14 ---- *)
procedure BlendPixel(var Dst: TPixel; const Src: TPixel; Mode: TBlendMode; Coverage: Byte);
begin
  BlendPixelEx(Dst, Src, Mode, Coverage, 0);
end;

procedure BlendPixelPs(var Dst: TPixel; const Src: TPixel; Mode: TBlendMode; Coverage: Byte);
begin
  BlendPixelEx(Dst, Src, Mode, Coverage, 1);
end;

procedure BlendPixelTrunc(var Dst: TPixel; const Src: TPixel; Mode: TBlendMode; Coverage: Byte);
begin
  BlendPixelEx(Dst, Src, Mode, Coverage, 0);
end;

procedure BlendPixelLevelAt(var Dst: TPixel; const Src: TPixel; Mode: TBlendMode; Coverage: Byte;
  X, Y, Level: Integer);
var
  P: TPixel;
begin
  if Mode <> bmDissolve then
  begin
    BlendPixelEx(Dst, Src, Mode, Coverage, Level);
    Exit;
  end;
  if not DissolveKeep(X, Y, (Src.A * Coverage + 127) div 255) then Exit;
  P := Src;
  P.A := 255;
  BlendPixelEx(Dst, P, bmNormal, 255, Level);
end;

procedure BlendPixelLayer(var Dst: TPixel; const Src: TPixel; Mode: TBlendMode; Coverage: Byte);
begin
  BlendPixelEx(Dst, Src, Mode, Coverage, 2);
end;

procedure BlendPixelTruncAt(var Dst: TPixel; const Src: TPixel; Mode: TBlendMode; Coverage: Byte;
  X, Y: Integer);
begin
  BlendPixelLevelAt(Dst, Src, Mode, Coverage, X, Y, 0);
end;

procedure BlendPixelPsAt(var Dst: TPixel; const Src: TPixel; Mode: TBlendMode; Coverage: Byte;
  X, Y: Integer);
begin
  BlendPixelLevelAt(Dst, Src, Mode, Coverage, X, Y, 1);
end;

procedure BlendPixelLayerAt(var Dst: TPixel; const Src: TPixel; Mode: TBlendMode; Coverage: Byte;
  X, Y: Integer);
begin
  BlendPixelLevelAt(Dst, Src, Mode, Coverage, X, Y, 2);
end;
(* ---- end prec14 ---- *)

procedure BlendPixelAt(var Dst: TPixel; const Src: TPixel; Mode: TBlendMode; Coverage: Byte;
  X, Y: Integer);
var
  P: TPixel;
begin
  if Mode <> bmDissolve then
  begin
    BlendPixel(Dst, Src, Mode, Coverage);
    Exit;
  end;
  if not DissolveKeep(X, Y, (Src.A * Coverage + 127) div 255) then Exit;
  P := Src;
  P.A := 255;
  BlendPixel(Dst, P, bmNormal, 255);
end;

procedure RGBToHSL(R, G, B: Byte; out H, S, L: Single);
var
  RF, GF, BF, MaxC, MinC, D: Single;
begin
  RF := R / 255; GF := G / 255; BF := B / 255;
  MaxC := Max(RF, Max(GF, BF));
  MinC := Min(RF, Min(GF, BF));
  L := (MaxC + MinC) / 2;
  if MaxC = MinC then
  begin
    H := 0; S := 0;
    Exit;
  end;
  D := MaxC - MinC;
  if L > 0.5 then S := D / (2 - MaxC - MinC) else S := D / (MaxC + MinC);
  if MaxC = RF then
  begin
    H := (GF - BF) / D;
    if GF < BF then H := H + 6;
  end
  else if MaxC = GF then H := (BF - RF) / D + 2
  else H := (RF - GF) / D + 4;
  H := H * 60;
end;

function HueToRGB(P, Q, T: Single): Single;
begin
  if T < 0 then T := T + 1;
  if T > 1 then T := T - 1;
  if T < 1 / 6 then Exit(P + (Q - P) * 6 * T);
  if T < 1 / 2 then Exit(Q);
  if T < 2 / 3 then Exit(P + (Q - P) * (2 / 3 - T) * 6);
  Result := P;
end;

procedure HSLToRGB(H, S, L: Single; out R, G, B: Byte);
var
  P, Q, HN: Single;
begin
  if S <= 0 then
  begin
    R := ClampF255(L * 255); G := R; B := R;
    Exit;
  end;
  HN := H / 360;
  HN := HN - Floor(HN);
  if L < 0.5 then Q := L * (1 + S) else Q := L + S - L * S;
  P := 2 * L - Q;
  R := ClampF255(HueToRGB(P, Q, HN + 1 / 3) * 255);
  G := ClampF255(HueToRGB(P, Q, HN) * 255);
  B := ClampF255(HueToRGB(P, Q, HN - 1 / 3) * 255);
end;

function BlendModeName(M: TBlendMode): string;
const
  Names: array[TBlendMode] of string = ('Normal', 'Multiply', 'Screen',
    'Overlay', 'Darken', 'Lighten', 'Difference', 'Add', 'Subtract',
    'Color Dodge', 'Color Burn',
    'Soft Light', 'Hard Light', 'Vivid Light', 'Linear Light', 'Pin Light', 'Hard Mix',
    'Exclusion', 'Divide', 'Linear Burn', 'Darker Color', 'Lighter Color',
    'Hue', 'Saturation', 'Color', 'Luminosity', 'Dissolve', 'Pass Through');
begin
  Result := Names[M];
end;

(* ---------- TRaster ---------- *)

constructor TRaster.Create(AWidth, AHeight: Integer);
begin
  inherited Create;
  SetSize(AWidth, AHeight);
end;

constructor TRaster.Create(AWidth, AHeight: Integer; const Fill: TPixel);
begin
  Create(AWidth, AHeight);
  Clear(Fill);
end;

procedure TRaster.SetSize(AWidth, AHeight: Integer);
begin
  if AWidth < 0 then AWidth := 0;
  if AHeight < 0 then AHeight := 0;
  FWidth := AWidth;
  FHeight := AHeight;
  FData := nil;
  SetLength(FData, FWidth * FHeight); (* zero-filled = transparent *)
end;

procedure TRaster.Clear(const Fill: TPixel);
var
  I: Integer;
begin
  for I := 0 to High(FData) do FData[I] := Fill;
end;

procedure TRaster.Assign(Source: TRaster);
begin
  FWidth := Source.FWidth;
  FHeight := Source.FHeight;
  FData := Copy(Source.FData);
end;

function TRaster.Clone: TRaster;
begin
  Result := TRaster.Create(0, 0);
  Result.Assign(Self);
end;

function TRaster.Scanline(Y: Integer): PPixelArray;
begin
  if FData = nil then Exit(nil);
  Result := @FData[Y * FWidth];
end;

function TRaster.PixelPtr(X, Y: Integer): PPixel;
begin
  if FData = nil then Exit(nil);
  Result := @FData[Y * FWidth + X];
end;

function TRaster.InBounds(X, Y: Integer): Boolean;
begin
  Result := (X >= 0) and (Y >= 0) and (X < FWidth) and (Y < FHeight);
end;

function TRaster.BoundsRect: TIntRect;
begin
  Result := IntRect(0, 0, FWidth, FHeight);
end;

function TRaster.GetPixel(X, Y: Integer): TPixel;
begin
  if InBounds(X, Y) then Result := FData[Y * FWidth + X]
  else Result := clTransparentPx;
end;

procedure TRaster.SetPixel(X, Y: Integer; const Value: TPixel);
begin
  if InBounds(X, Y) then FData[Y * FWidth + X] := Value;
end;

procedure TRaster.CopyRect(Source: TRaster; const SrcRect: TIntRect; DX, DY: Integer);
var
  R: TIntRect;
  Y, W: Integer;
begin
  R := IntersectIntRect(SrcRect, Source.BoundsRect);
  Inc(DX, R.Left - SrcRect.Left);
  Inc(DY, R.Top - SrcRect.Top);
  (* clip against destination *)
  if DX < 0 then begin Dec(R.Left, DX); DX := 0; end;
  if DY < 0 then begin Dec(R.Top, DY); DY := 0; end;
  if DX + RectWidth(R) > FWidth then R.Right := R.Left + FWidth - DX;
  if DY + RectHeight(R) > FHeight then R.Bottom := R.Top + FHeight - DY;
  if RectIsEmpty(R) then Exit;
  W := RectWidth(R);
  for Y := 0 to RectHeight(R) - 1 do
    Move(Source.FData[(R.Top + Y) * Source.FWidth + R.Left],
      FData[(DY + Y) * FWidth + DX], W * SizeOf(TPixel));
end;

procedure TRaster.Draw(Source: TRaster; DX, DY: Integer; Opacity: Byte; Mode: TBlendMode);
var
  X, Y, X0, Y0, X1, Y1: Integer;
  S, D: PPixel;
begin
  if Opacity = 0 then Exit;
  X0 := Max(0, DX); Y0 := Max(0, DY);
  X1 := Min(FWidth, DX + Source.FWidth);
  Y1 := Min(FHeight, DY + Source.FHeight);
  if (X1 <= X0) or (Y1 <= Y0) then Exit;
  for Y := Y0 to Y1 - 1 do
  begin
    S := @Source.FData[(Y - DY) * Source.FWidth + (X0 - DX)];
    D := @FData[Y * FWidth + X0];
    for X := X0 to X1 - 1 do
    begin
      if S^.A <> 0 then BlendPixelLayerAt(D^, S^, Mode, Opacity, X, Y); (* prec14: was BlendPixelAt *)
      Inc(S); Inc(D);
    end;
  end;
end;

procedure TRaster.Crop(const R: TIntRect);
var
  Tmp: TRaster;
begin
  if RectIsEmpty(R) then Exit;
  Tmp := TRaster.Create(RectWidth(R), RectHeight(R));
  try
    Tmp.CopyRect(Self, R, 0, 0);
    Assign(Tmp);
  finally
    Tmp.Free;
  end;
end;

procedure TRaster.FlipHorizontal;
var
  X, Y: Integer;
  Row: PPixelArray;
  T: TPixel;
begin
  for Y := 0 to FHeight - 1 do
  begin
    Row := Scanline(Y);
    for X := 0 to FWidth div 2 - 1 do
    begin
      T := Row^[X];
      Row^[X] := Row^[FWidth - 1 - X];
      Row^[FWidth - 1 - X] := T;
    end;
  end;
end;

procedure TRaster.FlipVertical;
var
  Y, RowBytes: Integer;
  Tmp: TPixelDynArray;
begin
  RowBytes := FWidth * SizeOf(TPixel);
  if RowBytes = 0 then Exit;
  SetLength(Tmp, FWidth);
  for Y := 0 to FHeight div 2 - 1 do
  begin
    Move(FData[Y * FWidth], Tmp[0], RowBytes);
    Move(FData[(FHeight - 1 - Y) * FWidth], FData[Y * FWidth], RowBytes);
    Move(Tmp[0], FData[(FHeight - 1 - Y) * FWidth], RowBytes);
  end;
end;

procedure TRaster.Rotate90CW;
var
  NewData: TPixelDynArray;
  X, Y, NW, NH: Integer;
begin
  NW := FHeight; NH := FWidth;
  SetLength(NewData, NW * NH);
  for Y := 0 to FHeight - 1 do
    for X := 0 to FWidth - 1 do
      NewData[X * NW + (NW - 1 - Y)] := FData[Y * FWidth + X];
  FData := NewData;
  FWidth := NW; FHeight := NH;
end;

procedure TRaster.Rotate90CCW;
var
  NewData: TPixelDynArray;
  X, Y, NW, NH: Integer;
begin
  NW := FHeight; NH := FWidth;
  SetLength(NewData, NW * NH);
  for Y := 0 to FHeight - 1 do
    for X := 0 to FWidth - 1 do
      NewData[(NH - 1 - X) * NW + Y] := FData[Y * FWidth + X];
  FData := NewData;
  FWidth := NW; FHeight := NH;
end;

procedure TRaster.Rotate180;
var
  I, N: Integer;
  T: TPixel;
begin
  N := Length(FData);
  for I := 0 to N div 2 - 1 do
  begin
    T := FData[I];
    FData[I] := FData[N - 1 - I];
    FData[N - 1 - I] := T;
  end;
end;

function TRaster.SampleBilinear(FX, FY: Single): TPixel;
var
  X0, Y0, X1, Y1: Integer;
  TX, TY: Single;
  P00, P10, P01, P11: TPixel;

  function Mix(A, B, C, D: Byte): Byte;
  begin
    Result := ClampF255((A * (1 - TX) + B * TX) * (1 - TY) + (C * (1 - TX) + D * TX) * TY);
  end;

begin
  if (FWidth = 0) or (FHeight = 0) then Exit(clTransparentPx);
  if FX < 0 then FX := 0;
  if FY < 0 then FY := 0;
  if FX > FWidth - 1 then FX := FWidth - 1;
  if FY > FHeight - 1 then FY := FHeight - 1;
  X0 := Trunc(FX); Y0 := Trunc(FY);
  X1 := Min(X0 + 1, FWidth - 1); Y1 := Min(Y0 + 1, FHeight - 1);
  TX := FX - X0; TY := FY - Y0;
  P00 := FData[Y0 * FWidth + X0]; P10 := FData[Y0 * FWidth + X1];
  P01 := FData[Y1 * FWidth + X0]; P11 := FData[Y1 * FWidth + X1];
  Result.R := Mix(P00.R, P10.R, P01.R, P11.R);
  Result.G := Mix(P00.G, P10.G, P01.G, P11.G);
  Result.B := Mix(P00.B, P10.B, P01.B, P11.B);
  Result.A := Mix(P00.A, P10.A, P01.A, P11.A);
end;

procedure TRaster.Resample(NewWidth, NewHeight: Integer);
var
  Tmp: TRaster;
  X, Y: Integer;
  SX, SY: Single;
begin
  if (NewWidth < 1) or (NewHeight < 1) then Exit;
  if (NewWidth = FWidth) and (NewHeight = FHeight) then Exit;
  Tmp := TRaster.Create(NewWidth, NewHeight);
  try
    SX := FWidth / NewWidth;
    SY := FHeight / NewHeight;
    for Y := 0 to NewHeight - 1 do
      for X := 0 to NewWidth - 1 do
        Tmp.FData[Y * NewWidth + X] := SampleBilinear((X + 0.5) * SX - 0.5, (Y + 0.5) * SY - 0.5);
    Assign(Tmp);
  finally
    Tmp.Free;
  end;
end;

procedure TRaster.ResizeCanvas(NewWidth, NewHeight, OffX, OffY: Integer; const Fill: TPixel);
var
  Tmp: TRaster;
begin
  Tmp := TRaster.Create(NewWidth, NewHeight, Fill);
  try
    Tmp.CopyRect(Self, BoundsRect, OffX, OffY);
    Assign(Tmp);
  finally
    Tmp.Free;
  end;
end;

(* ---------- TMask ---------- *)

constructor TMask.Create(AWidth, AHeight: Integer);
begin
  inherited Create;
  SetSize(AWidth, AHeight);
end;

procedure TMask.SetSize(AWidth, AHeight: Integer);
begin
  FWidth := Max(0, AWidth);
  FHeight := Max(0, AHeight);
  FData := nil;
  SetLength(FData, FWidth * FHeight);
end;

procedure TMask.Clear;
begin
  Fill(0);
end;

procedure TMask.Fill(Value: Byte);
begin
  if Length(FData) > 0 then FillChar(FData[0], Length(FData), Value);
end;

procedure TMask.Assign(Source: TMask);
begin
  FWidth := Source.FWidth;
  FHeight := Source.FHeight;
  FData := Copy(Source.FData);
end;

function TMask.Clone: TMask;
begin
  Result := TMask.Create(0, 0);
  Result.Assign(Self);
end;

procedure TMask.Invert;
var
  I: Integer;
begin
  for I := 0 to High(FData) do FData[I] := 255 - FData[I];
end;

function TMask.IsEmpty: Boolean;
var
  I: Integer;
begin
  for I := 0 to High(FData) do
    if FData[I] <> 0 then Exit(False);
  Result := True;
end;

function TMask.Bounds: TIntRect;
var
  X, Y: Integer;
  P: PByte;
begin
  Result := IntRect(MaxInt, MaxInt, -1, -1);
  for Y := 0 to FHeight - 1 do
  begin
    P := RowPtr(Y);
    for X := 0 to FWidth - 1 do
    begin
      if P^ <> 0 then
      begin
        if X < Result.Left then Result.Left := X;
        if X >= Result.Right then Result.Right := X + 1;
        if Y < Result.Top then Result.Top := Y;
        if Y >= Result.Bottom then Result.Bottom := Y + 1;
      end;
      Inc(P);
    end;
  end;
  if Result.Right < 0 then Result := IntRect(0, 0, 0, 0);
end;

function TMask.RowPtr(Y: Integer): PByte;
begin
  if FData = nil then Exit(nil);
  Result := @FData[Y * FWidth];
end;

procedure TMask.FlipHorizontal;
var
  X, Y, Row: Integer;
  T: Byte;
begin
  for Y := 0 to FHeight - 1 do
  begin
    Row := Y * FWidth;
    for X := 0 to FWidth div 2 - 1 do
    begin
      T := FData[Row + X];
      FData[Row + X] := FData[Row + FWidth - 1 - X];
      FData[Row + FWidth - 1 - X] := T;
    end;
  end;
end;

procedure TMask.FlipVertical;
var
  Y: Integer;
  Tmp: TBytes;
begin
  if FWidth = 0 then Exit;
  SetLength(Tmp, FWidth);
  for Y := 0 to FHeight div 2 - 1 do
  begin
    Move(FData[Y * FWidth], Tmp[0], FWidth);
    Move(FData[(FHeight - 1 - Y) * FWidth], FData[Y * FWidth], FWidth);
    Move(Tmp[0], FData[(FHeight - 1 - Y) * FWidth], FWidth);
  end;
end;

procedure TMask.Rotate90CW;
var
  NewData: TBytes;
  X, Y, NW, NH: Integer;
begin
  NW := FHeight; NH := FWidth;
  SetLength(NewData, NW * NH);
  for Y := 0 to FHeight - 1 do
    for X := 0 to FWidth - 1 do
      NewData[X * NW + (NW - 1 - Y)] := FData[Y * FWidth + X];
  FData := NewData;
  FWidth := NW; FHeight := NH;
end;

procedure TMask.Rotate90CCW;
var
  NewData: TBytes;
  X, Y, NW, NH: Integer;
begin
  NW := FHeight; NH := FWidth;
  SetLength(NewData, NW * NH);
  for Y := 0 to FHeight - 1 do
    for X := 0 to FWidth - 1 do
      NewData[(NH - 1 - X) * NW + Y] := FData[Y * FWidth + X];
  FData := NewData;
  FWidth := NW; FHeight := NH;
end;

procedure TMask.Rotate180;
var
  I, N: Integer;
  T: Byte;
begin
  N := Length(FData);
  for I := 0 to N div 2 - 1 do
  begin
    T := FData[I];
    FData[I] := FData[N - 1 - I];
    FData[N - 1 - I] := T;
  end;
end;

procedure TMask.ResizeCanvas(NewWidth, NewHeight, OffX, OffY: Integer);
var
  Old: TMask;
  Y, X0, X1: Integer;
begin
  Old := Clone;
  try
    SetSize(NewWidth, NewHeight);
    X0 := Max(0, OffX);
    X1 := Min(FWidth, OffX + Old.FWidth);
    if X1 <= X0 then Exit;
    for Y := Max(0, OffY) to Min(FHeight, OffY + Old.FHeight) - 1 do
      Move(Old.FData[(Y - OffY) * Old.FWidth + (X0 - OffX)], FData[Y * FWidth + X0], X1 - X0);
  finally
    Old.Free;
  end;
end;

function TMask.GetValue(X, Y: Integer): Byte;
begin
  if (X >= 0) and (Y >= 0) and (X < FWidth) and (Y < FHeight) then
    Result := FData[Y * FWidth + X]
  else
    Result := 0;
end;

procedure TMask.SetValue(X, Y: Integer; Value: Byte);
begin
  if (X >= 0) and (Y >= 0) and (X < FWidth) and (Y < FHeight) then
    FData[Y * FWidth + X] := Value;
end;

(* ---------- TRasterHi (hibit) ---------- *)

constructor TRasterHi.Create(AWidth, AHeight: Integer);
begin
  inherited Create;
end;

(* ---------- TImgObject ---------- *)

constructor TImgObject.Create(const AName: string; AWidth, AHeight: Integer);
begin
  inherited Create;
  Name := AName;
  Raster := TRaster.Create(AWidth, AHeight);
  Opacity := 255;
  Visible := True;
  BlendMode := bmNormal;
end;

destructor TImgObject.Destroy;
begin
  LayerMask.Free; (* layers *)
  LayerFx.Free; (* fxpsd *)
  VecShape.Free; (* vecstroke *)
  CmykData.Free; (* cmykdata *)
  Artboard.Free; (* shapemask *)
  Frame.Free; (* frame12 *)
  LabData.Free; (* lab13 *)
  Hi.Free;
  Raster.Free;
  inherited;
end;

function TImgObject.Clone: TImgObject;
begin
  Result := TImgObject.Create(Name, 0, 0);
  Result.Raster.Assign(Raster);
  Result.Left := Left;
  Result.Top := Top;
  Result.Opacity := Opacity;
  Result.Visible := Visible;
  Result.Locked := Locked;
  Result.BlendMode := BlendMode;
  if Hi <> nil then Result.Hi := Hi.CloneHi;
  Result.CopyLayerProps(Self); (* layers *)
end;

function TImgObject.DocRect: TIntRect;
begin
  Result := IntRect(Left, Top, Left + Raster.Width, Top + Raster.Height);
end;

(* ---- adjustment layers: plain objects ---- *)

function TImgObject.IsAdjustment: Boolean;
begin
  Result := False;
end;

procedure TImgObject.ApplyAdjustment(Dest: TRaster; DestLeft, DestTop: Integer;
  const R: TIntRect);
begin
end;

procedure TImgObject.InvalidateAdjustCache(const R: TIntRect);
begin
end;
(* ---- end adjustment layers ---- *)

(* ---------- layers ---------- *)

function TImgObject.IsGroup: Boolean;
begin
  Result := False;
end;

procedure TImgObject.CopyLayerProps(Source: TImgObject);
begin
  if Source = Self then Exit;
  Depth := Source.Depth;
  Clipped := Source.Clipped;
  FreeAndNil(LayerMask);
  if Source.LayerMask <> nil then LayerMask := TLayerMask(Source.LayerMask.Clone);
  PsdKind := Source.PsdKind;
  PsdKeep := Copy(Source.PsdKeep, 0, Length(Source.PsdKeep));
  TextGammaBlend := Source.TextGammaBlend;
  (* ---- fxpsd ---- *)
  FreeAndNil(LayerFx);
  if Source.LayerFx <> nil then LayerFx := Source.LayerFx.CloneExtra;
  (* ---- end fxpsd ---- *)
  (* ---- vecstroke ---- *)
  FreeAndNil(VecShape);
  if Source.VecShape <> nil then VecShape := Source.VecShape.CloneExtra;
  (* ---- end vecstroke ---- *)
  WsAdjust := Copy(Source.WsAdjust, 0, Length(Source.WsAdjust)); (* labmix *)
  (* ---- cmykdata ---- *)
  FreeAndNil(CmykData);
  if Source.CmykData <> nil then CmykData := Source.CmykData.CloneExtra;
  (* ---- end cmykdata ---- *)
  (* ---- shapemask ---- *)
  FreeAndNil(Artboard);
  if Source.Artboard <> nil then Artboard := Source.Artboard.CloneExtra;
  (* ---- end shapemask ---- *)
  (* ---- frame12 ---- *)
  FreeAndNil(Frame);
  if Source.Frame <> nil then Frame := Source.Frame.CloneExtra;
  (* ---- end frame12 ---- *)
  (* ---- lab13 ---- *)
  FreeAndNil(LabData);
  if Source.LabData <> nil then LabData := Source.LabData.CloneExtra;
  (* ---- end lab13 ---- *)
end;

constructor TLayerMask.CreateMask(AWidth, AHeight: Integer; Fill: Byte);
begin
  inherited Create('Layer mask', AWidth, AHeight);
  Raster.Clear(MakePixel(Fill, Fill, Fill, 255));
  DefaultColor := Fill;
  Enabled := True;
  Linked := True;
  Density := 255; (* maskfeather *)
end;

(* ---- maskfeather ---- *)
destructor TLayerMask.Destroy;
begin
  FreeAndNil(FxCache);
  inherited Destroy;
end;
(* ---- end maskfeather ---- *)

function TLayerMask.Clone: TImgObject;
var
  M: TLayerMask;
begin
  M := TLayerMask.CreateMask(0, 0, DefaultColor);
  M.Name := Name;
  M.Raster.Assign(Raster);
  M.Left := Left;
  M.Top := Top;
  M.Opacity := Opacity;
  M.Visible := Visible;
  M.Locked := Locked;
  M.BlendMode := BlendMode;
  M.Enabled := Enabled;
  M.Linked := Linked;
  M.OwnerLeft := OwnerLeft;
  M.OwnerTop := OwnerTop;
  M.Density := Density; (* maskfeather *)
  M.Feather := Feather; (* maskfeather *)
  Result := M;
end;

function TLayerMask.ValueAt(DocX, DocY: Integer): Byte;
var
  X, Y: Integer;
  P: PPixel;
begin
  X := DocX - Left;
  Y := DocY - Top;
  if (X >= 0) and (Y >= 0) and (X < Raster.Width) and (Y < Raster.Height) then
  begin
    P := Raster.PixelPtr(X, Y);
    Result := (Luminance(P^) * P^.A + 127) div 255;
  end
  else
    Result := DefaultColor;
end;

procedure TLayerMask.SyncToOwner(Owner: TImgObject);
begin
  if (Owner.Left = OwnerLeft) and (Owner.Top = OwnerTop) then Exit;
  if Linked then
  begin
    Inc(Left, Owner.Left - OwnerLeft);
    Inc(Top, Owner.Top - OwnerTop);
  end;
  OwnerLeft := Owner.Left;
  OwnerTop := Owner.Top;
end;

constructor TImgGroup.CreateGroup(const AName: string);
begin
  inherited Create(AName, 0, 0);
  BlendMode := bmPassThrough;
end;

function TImgGroup.Clone: TImgObject;
var
  G: TImgGroup;
begin
  G := TImgGroup.CreateGroup(Name);
  G.Left := Left;
  G.Top := Top;
  G.Opacity := Opacity;
  G.Visible := Visible;
  G.Locked := Locked;
  G.BlendMode := BlendMode;
  G.Collapsed := Collapsed;
  G.CopyLayerProps(Self);
  Result := G;
end;

function TImgGroup.IsGroup: Boolean;
begin
  Result := True;
end;
(* ---------- end layers ---------- *)

(* ---------- document lifetime hook ---------- *)

type
  TDocDestroyHookArray = array of TDocDestroyHook;

var
  GDocDestroyHooks: TDocDestroyHookArray;

procedure AddDocDestroyHook(Hook: TDocDestroyHook);
var
  N: Integer;
begin
  N := Length(GDocDestroyHooks);
  SetLength(GDocDestroyHooks, N + 1);
  GDocDestroyHooks[N] := Hook;
end;

procedure RunDocDestroyHooks(Doc: TImgDocument);
var
  I: Integer;
begin
  for I := 0 to High(GDocDestroyHooks) do GDocDestroyHooks[I](Doc);
end;

(* ---------- TImgDocument ---------- *)

constructor TImgDocument.Create(AWidth, AHeight: Integer; const Background: TPixel);
var
  Base: TImgObject;
begin
  inherited Create;
  FWidth := Max(1, AWidth);
  FHeight := Max(1, AHeight);
  FObjects := TObjectList.Create(True);
  FMask := TMask.Create(FWidth, FHeight);
  DPI := 96;
  BitDepth := 8;
  TextGamma := 1; (* layers *)
  FxGlobalAngle := 120; (* fxpsd *)
  FxGlobalAltitude := 30; (* fxpsd *)
  Base := TImgObject.Create('Background', FWidth, FHeight);
  Base.Raster.Clear(Background);
  FObjects.Add(Base);
  FActiveIndex := 0;
end;

destructor TImgDocument.Destroy;
begin
  RunDocDestroyHooks(Self);
  FObjects.Free;
  FMask.Free;
  inherited;
end;

procedure TImgDocument.AssignFrom(Source: TImgDocument);
var
  I: Integer;
begin
  if Source = Self then Exit;
  FWidth := Source.FWidth;
  FHeight := Source.FHeight;
  FObjects.Clear;
  for I := 0 to Source.Count - 1 do
    FObjects.Add(Source[I].Clone);
  FActiveIndex := Source.FActiveIndex;
  FMask.Assign(Source.FMask);
  FileName := Source.FileName;
  Modified := Source.Modified;
  DPI := Source.DPI;
  IccProfile := Copy(Source.IccProfile, 0, Length(Source.IccProfile)); (* colour management *)
  BitDepth := Source.BitDepth;
  HiWarned := Source.HiWarned;
  PsdGlobalKeep := Copy(Source.PsdGlobalKeep, 0, Length(Source.PsdGlobalKeep)); (* layers *)
  TextGamma := Source.TextGamma; (* layers *)
  LabBlend := Source.LabBlend; (* layers *)
  FxGlobalAngle := Source.FxGlobalAngle; (* fxpsd *)
  FxGlobalAltitude := Source.FxGlobalAltitude; (* fxpsd *)
  CmykBlend := Source.CmykBlend; (* labmix *)
  CmykBlendIcc := Source.CmykBlendIcc; (* labmix: shared, never written in place *)
  LinearBlend := Source.LinearBlend; (* compose32 *)
  GreyMode := Source.GreyMode; (* greyadj *)
  GreyIcc := Source.GreyIcc; (* greyadj: shared, never written in place *)
  LinearScale := Source.LinearScale; (* compose2 *)
  BlendTrunc8 := Source.BlendTrunc8; (* prec14 *)
end;

function TImgDocument.Clone: TImgDocument;
begin
  Result := TImgDocument.Create(1, 1, clTransparentPx);
  Result.AssignFrom(Self);
end;

procedure TImgDocument.Changed;
begin
  InvalidateAdjustCaches;
  Inc(FChangeStamp);
  Modified := True;
  if (FUpdateCount = 0) and Assigned(FOnChange) then FOnChange(Self);
end;

procedure TImgDocument.BeginUpdate;
begin
  Inc(FUpdateCount);
end;

procedure TImgDocument.EndUpdate;
begin
  Dec(FUpdateCount);
  if FUpdateCount = 0 then Changed;
end;

(* ---------- layers ---------- *)

function TImgDocument.ActiveLayer: TImgObject;
begin
  if (FActiveIndex >= 0) and (FActiveIndex < FObjects.Count) then
    Result := GetObject(FActiveIndex)
  else
    Result := nil;
end;

function TImgDocument.HasLayerStructure: Boolean;
var
  I: Integer;
  O: TImgObject;
begin
  Result := True;
  if MaskView then Exit;
  for I := 0 to FObjects.Count - 1 do
  begin
    O := GetObject(I);
    if O.IsGroup or (O.Depth > 0) or O.Clipped then Exit;
    if (O.LayerMask <> nil) and O.LayerMask.Enabled then Exit;
    if O.TextGammaBlend and (Abs(TextGamma - 1) > 0.001) then Exit;
    if (O.LayerFx <> nil) and O.LayerFx.IsActive then Exit; (* fxpsd *)
    if (O.VecShape <> nil) and O.VecShape.IsActive then Exit; (* vecshape: vector masks *)
  end;
  if LabBlend and (FObjects.Count > 1) then Exit;
  if CmykBlend and (FObjects.Count > 1) then Exit; (* labmix *)
  if LinearBlend and (FObjects.Count > 1) then Exit; (* compose32 *)
  if LinearScale > 1 then Exit; (* compose2: HDR: shown through the compositor's tone map *)
  Result := False;
end;

function TImgDocument.NeedsGeneralCompositor: Boolean;
begin
  Result := HasVisibleAdjustment or HasLayerStructure;
end;

procedure TImgDocument.NormalizeDepths;
var
  I, D, Open: Integer;
  O: TImgObject;
begin
  (* top-down: Open = how many groups enclose the next object *)
  Open := 0;
  for I := FObjects.Count - 1 downto 0 do
  begin
    O := GetObject(I);
    D := O.Depth;
    if D < 0 then D := 0;
    if D > Open then D := Open;
    O.Depth := D;
    if O.IsGroup then Open := D + 1 else Open := D;
  end;
end;

(* ---------- hibit ---------- *)

function TImgDocument.IsHiBit: Boolean;
begin
  Result := (BitDepth = 16) and (HiRasterClass <> nil);
end;

function TImgDocument.HasVisibleAdjustment: Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to FObjects.Count - 1 do
    if GetObject(I).Visible and GetObject(I).IsAdjustment then
    begin
      Result := True;
      Exit;
    end;
end;

procedure TImgDocument.SyncHi;
var
  I: Integer;
  Obj: TImgObject;
begin
  for I := 0 to FObjects.Count - 1 do
  begin
    Obj := GetObject(I);
    if not IsHiBit then
      FreeAndNil(Obj.Hi)
    else if Obj.Hi = nil then
    begin
      Obj.Hi := HiRasterClass.Create(Obj.Raster.Width, Obj.Raster.Height);
      Obj.Hi.FromRaster(Obj.Raster);
    end
    else
      Inc(HiPrecisionLost, Obj.Hi.SyncFrom(Obj.Raster));
  end;
end;

function TImgDocument.GetObject(Index: Integer): TImgObject;
begin
  Result := TImgObject(FObjects[Index]);
end;

function TImgDocument.GetCount: Integer;
begin
  Result := FObjects.Count;
end;

function TImgDocument.GetActive: TImgObject;
begin
  if (FActiveIndex >= 0) and (FActiveIndex < FObjects.Count) then
    Result := GetObject(FActiveIndex)
  else
    Result := nil;
  (* ---- layers: the layer mask when it is the edit target ---- *)
  if MaskTarget and (Result <> nil) and (Result.LayerMask <> nil) then
  begin
    Result.LayerMask.SyncToOwner(Result);
    Result := Result.LayerMask;
  end;
end;

procedure TImgDocument.SetActiveIndex(Value: Integer);
begin
  if Value < 0 then Value := 0;
  if Value >= FObjects.Count then Value := FObjects.Count - 1;
  FActiveIndex := Value;
end;

function TImgDocument.AddObject(const AName: string): TImgObject;
begin
  Result := AddObject(TImgObject.Create(AName, FWidth, FHeight));
end;

function TImgDocument.AddObject(Obj: TImgObject): TImgObject;
begin
  FActiveIndex := FActiveIndex + 1;
  if FActiveIndex > FObjects.Count then FActiveIndex := FObjects.Count;
  (* ---- layers: the new object joins the group of the object below it ---- *)
  if (FActiveIndex > 0) and (Obj.Depth = 0) then
    Obj.Depth := GetObject(FActiveIndex - 1).Depth;
  (* ---- end layers ---- *)
  FObjects.Insert(FActiveIndex, Obj);
  Result := Obj;
  Changed;
end;

procedure TImgDocument.DeleteObject(Index: Integer);
begin
  if (FObjects.Count <= 1) or (Index < 0) or (Index >= FObjects.Count) then Exit;
  FObjects.Delete(Index);
  if FActiveIndex >= FObjects.Count then FActiveIndex := FObjects.Count - 1;
  NormalizeDepths; (* layers: children of a deleted group move up a level *)
  Changed;
end;

(* ---- layers ---- *)
procedure TImgDocument.InsertObjectAt(Index: Integer; Obj: TImgObject);
begin
  if Index < 0 then Index := 0;
  if Index > FObjects.Count then Index := FObjects.Count;
  FObjects.Insert(Index, Obj);
end;

function TImgDocument.ExtractObjectAt(Index: Integer): TImgObject;
begin
  Result := GetObject(Index);
  FObjects.OwnsObjects := False;
  try
    FObjects.Delete(Index);
  finally
    FObjects.OwnsObjects := True;
  end;
end;
procedure TImgDocument.SyncLayerMasks;
var
  I: Integer;
begin
  for I := 0 to FObjects.Count - 1 do
    if GetObject(I).LayerMask <> nil then GetObject(I).LayerMask.SyncToOwner(GetObject(I));
end;

(* Op: 0 resize to A x B, 1 canvas A x B with offset C, D, 2 crop at A, B,
   3 rotate cw, 4 ccw, 5 180, 6 flip h, 7 flip v. Called after the objects
   were transformed and before the document size changes. *)
procedure TImgDocument.LayerMaskGeometry(Op, A, B, C, D: Integer);
var
  I, OldL: Integer;
  O: TImgObject;
  M: TLayerMask;
  SX, SY: Double;
begin
  if Assigned(DocGeometryHook) then DocGeometryHook(Self, 1, Op, A, B, C, D); (* textplus *)
  for I := 0 to FObjects.Count - 1 do
  begin
    O := GetObject(I);
    M := O.LayerMask;
    if M = nil then Continue;
    case Op of
      0:
        begin
          SX := A / FWidth;
          SY := B / FHeight;
          M.Raster.Resample(Max(1, Round(M.Raster.Width * SX)), Max(1, Round(M.Raster.Height * SY)));
          M.Left := Round(M.Left * SX);
          M.Top := Round(M.Top * SY);
        end;
      1:
        begin
          Inc(M.Left, C);
          Inc(M.Top, D);
        end;
      2:
        begin
          Dec(M.Left, A);
          Dec(M.Top, B);
        end;
      3:
        begin
          OldL := M.Left;
          M.Left := FHeight - (M.Top + M.Raster.Height);
          M.Top := OldL;
          M.Raster.Rotate90CW;
        end;
      4:
        begin
          OldL := M.Top;
          M.Top := FWidth - (M.Left + M.Raster.Width);
          M.Left := OldL;
          M.Raster.Rotate90CCW;
        end;
      5:
        begin
          M.Left := FWidth - (M.Left + M.Raster.Width);
          M.Top := FHeight - (M.Top + M.Raster.Height);
          M.Raster.Rotate180;
        end;
      6:
        begin
          M.Left := FWidth - (M.Left + M.Raster.Width);
          M.Raster.FlipHorizontal;
        end;
      7:
        begin
          M.Top := FHeight - (M.Top + M.Raster.Height);
          M.Raster.FlipVertical;
        end;
    end;
    M.OwnerLeft := O.Left;
    M.OwnerTop := O.Top;
  end;
end;
(* ---- end layers ---- *)

procedure TImgDocument.MoveObject(FromIndex, ToIndex: Integer);
begin
  if (FromIndex < 0) or (FromIndex >= FObjects.Count) then Exit;
  if ToIndex < 0 then ToIndex := 0;
  if ToIndex >= FObjects.Count then ToIndex := FObjects.Count - 1;
  if FromIndex = ToIndex then Exit;
  FObjects.Move(FromIndex, ToIndex);
  if FActiveIndex = FromIndex then FActiveIndex := ToIndex;
  NormalizeDepths; (* layers *)
  Changed;
end;

function TImgDocument.DuplicateObject(Index: Integer): TImgObject;
begin
  Result := GetObject(Index).Clone;
  Result.Name := Result.Name + ' copy';
  FActiveIndex := Index;
  AddObject(Result);
end;

procedure TImgDocument.MergeDown(Index: Integer);
var
  Upper, Lower: TImgObject;
  R: TIntRect;
  Merged: TRaster;
  MergedHi: TRasterHi;
begin
  if (Index <= 0) or (Index >= FObjects.Count) then Exit;
  (* ---- layers: groups, masks, clipping ---- *)
  if Assigned(LayerMergeDownProc) and LayerMergeDownProc(Self, Index) then Exit;
  (* ---- end layers ---- *)
  Upper := GetObject(Index);
  Lower := GetObject(Index - 1);
  (* ---- adjustment layers: an adjustment merges into the pixels below it;
     nothing merges into an adjustment ---- *)
  if Lower.IsAdjustment then Exit;
  if Upper.IsAdjustment then
  begin
    if Upper.Visible and Lower.Visible then
      Upper.ApplyAdjustment(Lower.Raster, Lower.Left, Lower.Top, Lower.Raster.BoundsRect);
    FObjects.Delete(Index);
    FActiveIndex := Index - 1;
    Changed;
    Exit;
  end;
  (* ---- end adjustment layers ---- *)
  R := UnionIntRect(Upper.DocRect, Lower.DocRect);
  SyncHi; (* hibit *)
  Merged := TRaster.Create(RectWidth(R), RectHeight(R));
  try
    if Lower.Visible then
      Merged.Draw(Lower.Raster, Lower.Left - R.Left, Lower.Top - R.Top, Lower.Opacity, bmNormal);
    if Upper.Visible then
      Merged.Draw(Upper.Raster, Upper.Left - R.Left, Upper.Top - R.Top, Upper.Opacity, Upper.BlendMode);
    Lower.Raster.Assign(Merged);
  finally
    Merged.Free;
  end;
  (* hibit: in a 16-bit document merge the 16-bit data; the proxy follows *)
  if IsHiBit then
  begin
    MergedHi := HiRasterClass.Create(RectWidth(R), RectHeight(R));
    try
      if Lower.Visible then
        MergedHi.HiDraw(Lower.Hi, Lower.Left - R.Left, Lower.Top - R.Top, Lower.Opacity, bmNormal);
      if Upper.Visible then
        MergedHi.HiDraw(Upper.Hi, Upper.Left - R.Left, Upper.Top - R.Top, Upper.Opacity, Upper.BlendMode);
    except
      MergedHi.Free;
      raise;
    end;
    Lower.Hi.Free;
    Lower.Hi := MergedHi;
    Lower.Hi.ToRaster(Lower.Raster);
  end;
  Lower.Left := R.Left;
  Lower.Top := R.Top;
  Lower.Opacity := 255;
  Lower.Visible := True;
  Lower.BlendMode := bmNormal;
  FObjects.Delete(Index);
  FActiveIndex := Index - 1;
  Changed;
end;

procedure TImgDocument.Flatten;
var
  Flat: TRaster;
  Base: TImgObject;
  FlatHi: TRasterHi;
  I: Integer;
begin
  (* hibit: composite in 16 bits *)
  SyncHi;
  if IsHiBit and (not NeedsGeneralCompositor or Assigned(HiLayerCompositeProc)) then (* layers *)
  begin
    FlatHi := HiRasterClass.Create(FWidth, FHeight);
    try
      (* layers: groups, masks, clipping and adjustments in 16 bits *)
      if NeedsGeneralCompositor then HiLayerCompositeProc(Self, FlatHi)
      else
      for I := 0 to FObjects.Count - 1 do
        if GetObject(I).Visible then
          FlatHi.HiDraw(GetObject(I).Hi, GetObject(I).Left, GetObject(I).Top,
            GetObject(I).Opacity, GetObject(I).BlendMode);
      FObjects.Clear;
      Base := TImgObject.Create('Background', 0, 0);
      Base.Hi := FlatHi;
      FlatHi := nil;
      Base.Hi.ToRaster(Base.Raster);
      FObjects.Add(Base);
      FActiveIndex := 0;
    finally
      FlatHi.Free;
    end;
    Changed;
    Exit;
  end;
  Flat := TRaster.Create(FWidth, FHeight);
  try
    Composite(Flat, False);
    FObjects.Clear;
    Base := TImgObject.Create('Background', 0, 0);
    Base.Raster.Assign(Flat);
    FObjects.Add(Base);
    FActiveIndex := 0;
  finally
    Flat.Free;
  end;
  Changed;
end;

function TImgDocument.HasSelection: Boolean;
begin
  Result := not FMask.IsEmpty;
end;

procedure TImgDocument.SelectAll;
begin
  FMask.Fill(255);
  Changed;
end;

procedure TImgDocument.SelectNone;
begin
  FMask.Clear;
  Changed;
end;

function TImgDocument.SelectionAt(X, Y: Integer): Byte;
begin
  Result := FMask[X, Y];
end;

(* ---- prec14 ---- Dest.Draw at a rounding level (BlendPixelEx) *)
procedure DrawObjLevel(Dest: TRaster; Obj: TImgObject; Level: Integer);
var
  R: TIntRect;
  X, Y: Integer;
  P, S: PPixel;
begin
  if Obj.Opacity = 0 then Exit;
  R := IntersectIntRect(IntRect(0, 0, Dest.Width, Dest.Height), Obj.DocRect);
  if RectIsEmpty(R) then Exit;
  for Y := R.Top to R.Bottom - 1 do
  begin
    P := Dest.PixelPtr(R.Left, Y);
    S := Obj.Raster.PixelPtr(R.Left - Obj.Left, Y - Obj.Top);
    for X := R.Left to R.Right - 1 do
    begin
      if S^.A <> 0 then BlendPixelLevelAt(P^, S^, Obj.BlendMode, Obj.Opacity, X, Y, Level);
      Inc(P); Inc(S);
    end;
  end;
end;
(* ---- end prec14 ---- *)

procedure TImgDocument.Composite(Dest: TRaster; Checker: Boolean);
var
  I, X, Y: Integer;
  Obj: TImgObject;
  P: PPixel;
  C: Byte;
begin
  (* ---- layers ---- *)
  if Assigned(LayerCompositeProc) and HasLayerStructure then
  begin
    if (Dest.Width <> FWidth) or (Dest.Height <> FHeight) then Dest.SetSize(FWidth, FHeight);
    LayerCompositeProc(Self, Dest, IntRect(0, 0, FWidth, FHeight), Checker);
    Exit;
  end;
  (* ---- end layers ---- *)
  (* ---- adjustment layers ---- *)
  if Assigned(AdjustCompositeProc) and HasAdjustments then
  begin
    if (Dest.Width <> FWidth) or (Dest.Height <> FHeight) then Dest.SetSize(FWidth, FHeight);
    AdjustCompositeProc(Self, Dest, IntRect(0, 0, FWidth, FHeight), Checker);
    Exit;
  end;
  (* ---- end adjustment layers ---- *)
  Dest.SetSize(FWidth, FHeight);
  if Checker then
  begin
    for Y := 0 to FHeight - 1 do
    begin
      P := Dest.PixelPtr(0, Y);
      for X := 0 to FWidth - 1 do
      begin
        if ((X shr 3) xor (Y shr 3)) and 1 = 0 then C := 255 else C := 204;
        P^ := MakePixel(C, C, C);
        Inc(P);
      end;
    end;
  end;
  for I := 0 to FObjects.Count - 1 do
  begin
    Obj := GetObject(I);
    if Obj.Visible then
      DrawObjLevel(Dest, Obj, 2 - 2 * Ord(BlendTrunc8)); (* prec14: was Dest.Draw *)
  end;
end;

(* ---- adjustment layers ---- *)

function TImgDocument.HasAdjustments: Boolean;
var
  I: Integer;
begin
  for I := 0 to FObjects.Count - 1 do
    if GetObject(I).Visible and GetObject(I).IsAdjustment then Exit(True);
  Result := False;
end;

procedure TImgDocument.CompositeRect(Dest: TRaster; const R: TIntRect; Checker: Boolean);
var
  CR, OR_: TIntRect;
  I, X, Y: Integer;
  Obj: TImgObject;
  P, S: PPixel;
  C: Byte;
begin
  if (Dest.Width <> FWidth) or (Dest.Height <> FHeight) then
  begin
    Composite(Dest, Checker);
    Exit;
  end;
  CR := IntersectIntRect(R, IntRect(0, 0, FWidth, FHeight));
  if RectIsEmpty(CR) then Exit;
  (* ---- layers ---- *)
  if Assigned(LayerCompositeProc) and HasLayerStructure then
  begin
    LayerCompositeProc(Self, Dest, CR, Checker);
    Exit;
  end;
  (* ---- end layers ---- *)
  if Assigned(AdjustCompositeProc) and HasAdjustments then
  begin
    AdjustCompositeProc(Self, Dest, CR, Checker);
    Exit;
  end;
  for Y := CR.Top to CR.Bottom - 1 do
  begin
    P := Dest.PixelPtr(CR.Left, Y);
    for X := CR.Left to CR.Right - 1 do
    begin
      if not Checker then P^ := clTransparentPx
      else
      begin
        if ((X shr 3) xor (Y shr 3)) and 1 = 0 then C := 255 else C := 204;
        P^ := MakePixel(C, C, C);
      end;
      Inc(P);
    end;
  end;
  for I := 0 to FObjects.Count - 1 do
  begin
    Obj := GetObject(I);
    if not Obj.Visible or (Obj.Opacity = 0) then Continue;
    OR_ := IntersectIntRect(CR, Obj.DocRect);
    if RectIsEmpty(OR_) then Continue;
    for Y := OR_.Top to OR_.Bottom - 1 do
    begin
      P := Dest.PixelPtr(OR_.Left, Y);
      S := Obj.Raster.PixelPtr(OR_.Left - Obj.Left, Y - Obj.Top);
      for X := OR_.Left to OR_.Right - 1 do
      begin
        if S^.A <> 0 then
          BlendPixelLevelAt(P^, S^, Obj.BlendMode, Obj.Opacity, X, Y, 2 - 2 * Ord(BlendTrunc8)); (* prec14 *)
        Inc(P); Inc(S);
      end;
    end;
  end;
end;

procedure TImgDocument.InvalidateAdjustCaches;
begin
  InvalidateAdjustCaches(IntRect(-MaxInt div 2, -MaxInt div 2, MaxInt div 2, MaxInt div 2));
end;

procedure TImgDocument.InvalidateAdjustCaches(const R: TIntRect);
var
  I: Integer;
begin
  if FObjects = nil then Exit;
  for I := 0 to FObjects.Count - 1 do
    GetObject(I).InvalidateAdjustCache(R);
end;

procedure TImgDocument.ReplaceObject(Index: Integer; Obj: TImgObject);
begin
  if (Index < 0) or (Index >= FObjects.Count) or (Obj = nil) then Exit;
  if FObjects[Index] = Obj then Exit;
  FObjects[Index] := Obj; (* the list owns its objects: the old one is freed *)
  Changed;
end;
(* ---- end adjustment layers ---- *)

procedure TImgDocument.ResizeImage(NewWidth, NewHeight: Integer);
var
  I: Integer;
  Obj: TImgObject;
  SX, SY: Double;
  NewMask: TMask;
  X, Y: Integer;
begin
  SyncLayerMasks; (* layers *)
  if Assigned(DocGeometryHook) then DocGeometryHook(Self, 0, 0, NewWidth, NewHeight, 0, 0); (* textplus *)
  if (NewWidth < 1) or (NewHeight < 1) then Exit;
  SX := NewWidth / FWidth;
  SY := NewHeight / FHeight;
  SyncHi; (* hibit *)
  for I := 0 to FObjects.Count - 1 do
  begin
    Obj := GetObject(I);
    if Obj.Hi <> nil then
    begin
      (* hibit: resample the 16-bit data, the proxy follows *)
      Obj.Hi.HiResample(Max(1, Round(Obj.Raster.Width * SX)), Max(1, Round(Obj.Raster.Height * SY)));
      Obj.Hi.ToRaster(Obj.Raster);
    end
    else
    Obj.Raster.Resample(Max(1, Round(Obj.Raster.Width * SX)), Max(1, Round(Obj.Raster.Height * SY)));
    Obj.Left := Round(Obj.Left * SX);
    Obj.Top := Round(Obj.Top * SY);
  end;
  LayerMaskGeometry(0, NewWidth, NewHeight, 0, 0); (* layers *)
  NewMask := TMask.Create(NewWidth, NewHeight);
  try
    if not FMask.IsEmpty then
      for Y := 0 to NewHeight - 1 do
        for X := 0 to NewWidth - 1 do
          NewMask[X, Y] := FMask[Trunc(X / SX), Trunc(Y / SY)];
    FMask.Assign(NewMask);
  finally
    NewMask.Free;
  end;
  FWidth := NewWidth;
  FHeight := NewHeight;
  Changed;
end;

procedure TImgDocument.ResizeCanvas(NewWidth, NewHeight, OffX, OffY: Integer);
var
  I: Integer;
  Obj: TImgObject;
begin
  SyncLayerMasks; (* layers *)
  if Assigned(DocGeometryHook) then DocGeometryHook(Self, 0, 1, NewWidth, NewHeight, OffX, OffY); (* textplus *)
  if (NewWidth < 1) or (NewHeight < 1) then Exit;
  SyncHi; (* hibit *)
  for I := 0 to FObjects.Count - 1 do
  begin
    Obj := GetObject(I);
    if I = 0 then
    begin
      (* the background object grows with the canvas, filled with white *)
      if Obj.Hi <> nil then
        Obj.Hi.HiResizeCanvas(NewWidth, NewHeight, Obj.Left + OffX, Obj.Top + OffY, clWhitePx);
      Obj.Raster.ResizeCanvas(NewWidth, NewHeight, Obj.Left + OffX, Obj.Top + OffY, clWhitePx);
      Obj.Left := 0;
      Obj.Top := 0;
    end
    else
    begin
      Inc(Obj.Left, OffX);
      Inc(Obj.Top, OffY);
    end;
  end;
  LayerMaskGeometry(1, NewWidth, NewHeight, OffX, OffY); (* layers *)
  FMask.ResizeCanvas(NewWidth, NewHeight, OffX, OffY);
  FWidth := NewWidth;
  FHeight := NewHeight;
  Changed;
end;

procedure TImgDocument.CropTo(const R: TIntRect);
var
  CR: TIntRect;
  I: Integer;
  Obj: TImgObject;
begin
  SyncLayerMasks; (* layers *)
  if Assigned(DocGeometryHook) then DocGeometryHook(Self, 0, 2, R.Left, R.Top, 0, 0); (* textplus *)
  CR := IntersectIntRect(R, IntRect(0, 0, FWidth, FHeight));
  if RectIsEmpty(CR) then Exit;
  SyncHi; (* hibit *)
  for I := 0 to FObjects.Count - 1 do
  begin
    Obj := GetObject(I);
    Dec(Obj.Left, CR.Left);
    Dec(Obj.Top, CR.Top);
    if I = 0 then
    begin
      if Obj.Hi <> nil then
        Obj.Hi.HiResizeCanvas(RectWidth(CR), RectHeight(CR), Obj.Left, Obj.Top, clTransparentPx);
      Obj.Raster.ResizeCanvas(RectWidth(CR), RectHeight(CR), Obj.Left, Obj.Top, clTransparentPx);
      Obj.Left := 0;
      Obj.Top := 0;
    end;
  end;
  LayerMaskGeometry(2, CR.Left, CR.Top, 0, 0); (* layers *)
  FMask.ResizeCanvas(RectWidth(CR), RectHeight(CR), -CR.Left, -CR.Top);
  FWidth := RectWidth(CR);
  FHeight := RectHeight(CR);
  Changed;
end;

procedure TImgDocument.RotateImage90CW;
var
  I, OldL: Integer;
  Obj: TImgObject;
begin
  SyncLayerMasks; (* layers *)
  if Assigned(DocGeometryHook) then DocGeometryHook(Self, 0, 3, 0, 0, 0, 0); (* textplus *)
  for I := 0 to FObjects.Count - 1 do
  begin
    Obj := GetObject(I);
    OldL := Obj.Left;
    Obj.Left := FHeight - (Obj.Top + Obj.Raster.Height);
    Obj.Top := OldL;
    Obj.Raster.Rotate90CW;
    if Obj.Hi <> nil then Obj.Hi.HiRotate90CW; (* hibit *)
  end;
  LayerMaskGeometry(3, 0, 0, 0, 0); (* layers *)
  FMask.Rotate90CW;
  I := FWidth; FWidth := FHeight; FHeight := I;
  Changed;
end;

procedure TImgDocument.RotateImage90CCW;
var
  I, OldT: Integer;
  Obj: TImgObject;
begin
  SyncLayerMasks; (* layers *)
  if Assigned(DocGeometryHook) then DocGeometryHook(Self, 0, 4, 0, 0, 0, 0); (* textplus *)
  for I := 0 to FObjects.Count - 1 do
  begin
    Obj := GetObject(I);
    OldT := Obj.Top;
    Obj.Top := FWidth - (Obj.Left + Obj.Raster.Width);
    Obj.Left := OldT;
    Obj.Raster.Rotate90CCW;
    if Obj.Hi <> nil then Obj.Hi.HiRotate90CCW; (* hibit *)
  end;
  LayerMaskGeometry(4, 0, 0, 0, 0); (* layers *)
  FMask.Rotate90CCW;
  I := FWidth; FWidth := FHeight; FHeight := I;
  Changed;
end;

procedure TImgDocument.RotateImage180;
var
  I: Integer;
  Obj: TImgObject;
begin
  SyncLayerMasks; (* layers *)
  if Assigned(DocGeometryHook) then DocGeometryHook(Self, 0, 5, 0, 0, 0, 0); (* textplus *)
  for I := 0 to FObjects.Count - 1 do
  begin
    Obj := GetObject(I);
    Obj.Left := FWidth - (Obj.Left + Obj.Raster.Width);
    Obj.Top := FHeight - (Obj.Top + Obj.Raster.Height);
    Obj.Raster.Rotate180;
    if Obj.Hi <> nil then Obj.Hi.HiRotate180; (* hibit *)
  end;
  LayerMaskGeometry(5, 0, 0, 0, 0); (* layers *)
  FMask.Rotate180;
  Changed;
end;

procedure TImgDocument.FlipImageHorizontal;
var
  I: Integer;
  Obj: TImgObject;
begin
  SyncLayerMasks; (* layers *)
  if Assigned(DocGeometryHook) then DocGeometryHook(Self, 0, 6, 0, 0, 0, 0); (* textplus *)
  for I := 0 to FObjects.Count - 1 do
  begin
    Obj := GetObject(I);
    Obj.Left := FWidth - (Obj.Left + Obj.Raster.Width);
    Obj.Raster.FlipHorizontal;
    if Obj.Hi <> nil then Obj.Hi.HiFlipHorizontal; (* hibit *)
  end;
  LayerMaskGeometry(6, 0, 0, 0, 0); (* layers *)
  FMask.FlipHorizontal;
  Changed;
end;

procedure TImgDocument.FlipImageVertical;
var
  I: Integer;
  Obj: TImgObject;
begin
  SyncLayerMasks; (* layers *)
  if Assigned(DocGeometryHook) then DocGeometryHook(Self, 0, 7, 0, 0, 0, 0); (* textplus *)
  for I := 0 to FObjects.Count - 1 do
  begin
    Obj := GetObject(I);
    Obj.Top := FHeight - (Obj.Top + Obj.Raster.Height);
    Obj.Raster.FlipVertical;
    if Obj.Hi <> nil then Obj.Hi.HiFlipVertical; (* hibit *)
  end;
  LayerMaskGeometry(7, 0, 0, 0, 0); (* layers *)
  FMask.FlipVertical;
  Changed;
end;

end.
