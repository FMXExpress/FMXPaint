unit ImgLayerFx;

(*
  FMXPaint - layer effects ("layer styles"): the model, the renderer and the
  compositor hooks.

  Model
  - TLayerFx (TImgObject.LayerFx) holds an object's effects (TLayerEffect,
    any number of each kind), the master switch, the "scale effects"
    factor, the fill opacity (which fades the object's own pixels but not
    its effects) and a few PSD round-trip items (the raw lfx2 / lmfx /
    lrFX blocks and the signature of the parameters they were read with,
    the effects reference point, "Blend interior effects as group").
  - The document holds Photoshop's "global light" (TImgDocument.FxGlobalAngle
    / FxGlobalAltitude); an effect with UseGlobal takes its angle (and the
    bevel its altitude) from there.
  - Text form (macro parameter, .fxp chunk): JSON, see LayerFxToJson.

  Rendering (Photoshop's order, bottom to top)
    drop shadows, outer glows, the outside of a stroke and of an outer
    bevel / emboss: painted onto the backdrop with their own blend modes;
    the object's pixels (fill opacity), then inside them pattern, gradient
    and colour overlays, satin, inner glow, inner shadow, the inside of
    the stroke, bevel and emboss: composited into the object's own canvas
    with their own blend modes ("Blend interior effects as group" off and
    the object in a mode other than Normal: they go onto the backdrop
    after the object instead).
  The whole result is faded by the object's opacity; the object's layer
  mask is applied to its pixels before the effects are computed.
  - Shapes: the object's alpha after its mask (a group: its isolated
    composite; a clipping base: the clipping group's composite).
  - Stroke: a band of the signed distance to the shape's edge read off its
    coverage (a partial pixel of alpha a puts the edge 0.5 - a from its
    centre), outside [0, size], inside [-size, 0] or centred.
  - Shadows and glows: spread / choke grows the (inverted) shape by
    distance transforms, then a gaussian blur of what is left of the size
    (sigma 0.45 * radius, cut off at the radius), the contour, the offset
    (bilinear); a glow's range scales its falloff; Precise glows fall off
    linearly with the exact distance.
  - Gradients: Photoshop's line through the layer box (or the canvas) at
    the angle, scaled and offset; linear / radial / angle / reflected /
    diamond; stops mixed in sRGB (Classic, smoothness), linear light or
    OKLab (Perceptual).
  - Bevel and emboss, satin: height maps from the distance field lit from
    the light's angle and altitude (approximations of Photoshop's).
  - ---- fxglow ---- inner glows, inner shadows, satin and gradient glows
    follow Photoshop's edge model (triangle blur, whole-pixel offsets and
    chokes; ImgFxGlow); inner glows, shadows and satin in the special
    modes mix towards the mode's neutral colour as the bevel does.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, Contnrs, ImgCore, ImgHiBit,
  ImgNoiseGrad; (* pat13: noise gradients *)

type
  TFxKind = (fxDropShadow, fxInnerShadow, fxOuterGlow, fxInnerGlow, fxBevel, fxSatin,
    fxColorOverlay, fxGradientOverlay, fxPatternOverlay, fxStroke);

  TFxSingleArray = array of Single;
  TFxIntArray = array of Integer;

  TFxGradStop = record
    Loc: Integer;      (* 0..4096 *)
    Mid: Integer;      (* 0..100, 50 = halfway *)
    Color: TPixel;
  end;
  TFxGradStopArray = array of TFxGradStop;
  TFxGradAlpha = record
    Loc, Mid: Integer;
    Opacity: Double;   (* 0..100 *)
  end;
  TFxGradAlphaArray = array of TFxGradAlpha;

  TFxGradient = record
    Name: string;
    Smooth: Double;    (* smoothness 0..100 *)
    Noise: Boolean;    (* a noise gradient (ImgNoiseGrad) *)
    Stops: TFxGradStopArray;
    Alphas: TFxGradAlphaArray;
    (* ---- pat13 ---- a noise gradient's settings *)
    NSeed: Cardinal;
    NRough: Double;        (* roughness 0..1 *)
    NModel: Integer;       (* NoiseModel* *)
    NRestrict, NTransp: Boolean;
    NMin, NMax: TNoiseRange;
    (* ---- end pat13 ---- *)
  end;

  TFxContourPt = record
    X, Y: Double;      (* 0..255 *)
    Corner: Boolean;
  end;
  TFxContourPtArray = array of TFxContourPt;
  TFxContour = record
    Name: string;
    Pts: TFxContourPtArray;   (* empty = linear *)
  end;

  TLayerEffect = class
  public
    Kind: TFxKind;
    Enabled: Boolean;
    Mode: TBlendMode;
    Opacity: Double;          (* 0..100 *)
    Color: TPixel;
    UseGlobal: Boolean;       (* angle (bevel: altitude too) from the document's global light *)
    Angle, Altitude: Double;  (* degrees *)
    Distance, Size: Double;   (* pixels *)
    Spread: Double;           (* spread / choke, 0..100 % *)
    Noise, Range, Jitter: Double;  (* % *)
    Knockout: Boolean;        (* drop shadow: the layer knocks it out *)
    AntiAlias: Boolean;
    Contour: TFxContour;
    Technique: Integer;       (* glows: 0 softer, 1 precise; bevel: 0 smooth, 1 chisel hard, 2 chisel soft *)
    Source: Integer;          (* inner glow: 0 edge, 1 centre *)
    UseGradient: Boolean;     (* glows *)
    Gradient: TFxGradient;    (* glows, gradient overlay, gradient stroke *)
    (* bevel and emboss *)
    BevelStyle: Integer;      (* 0 outer bevel, 1 inner bevel, 2 emboss, 3 pillow emboss, 4 stroke emboss *)
    Depth: Double;            (* % *)
    Up: Boolean;
    Soften: Double;
    HiMode, ShMode: TBlendMode;
    HiColor, ShColor: TPixel;
    HiOpacity, ShOpacity: Double;
    Gloss: TFxContour;
    UseTexture: Boolean;
    (* ---- shapeedit ---- bevel: its own contour (Photoshop's "Contour"
       item, 'useShape' / 'MpgS', its range 'Inpr') shapes the bevel's
       profile when UseShape; the texture ('useTexture', 'Ptrn', 'Scl ',
       'textureDepth', 'InvT', 'Algn', 'phase'): the pattern's lightness
       raises the surface by TexDepth % (Invert: its darkness), tiled at
       TexScale % from the layer's reference point (TexLink) or the
       document's origin, plus the phase *)
    UseShape: Boolean;
    TexPattern: TRaster;      (* owned, nil = none *)
    TexPatternId, TexPatternName: string;
    TexScale, TexDepth: Double;
    TexInvert, TexLink: Boolean;
    TexPhaseX, TexPhaseY: Double;
    (* ---- end shapeedit ---- *)
    GlossAA: Boolean;         (* bevel12: the gloss contour's "Anti-aliased" ('antialiasGloss') *)
    (* satin *)
    Invert: Boolean;
    (* gradient overlay / stroke *)
    GradStyle: Integer;       (* 0 linear, 1 radial, 2 angle, 3 reflected, 4 diamond *)
    Reverse, Align, Dither: Boolean;
    Scale: Double;            (* % (also the pattern scale) *)
    OffX, OffY: Double;       (* % of the box *)
    Method: string;           (* 'Gcls' classic, 'Perc' perceptual, 'Lnr ' linear, 'Smoo' smooth *)
    (* pattern overlay / stroke *)
    Pattern: TRaster;         (* owned, nil = none *)
    PatternId, PatternName: string;
    PatAngle: Double;
    PhaseX, PhaseY: Double;
    Link: Boolean;            (* tiling starts at the layer's reference point *)
    (* stroke *)
    Position: Integer;        (* 0 outside, 1 inside, 2 centre *)
    FillType: Integer;        (* 0 colour, 1 gradient, 2 pattern *)
    (* the descriptor the effect was read from (PSD round trip of what is not
       modelled); bytes of an 'Objc' body, empty for a new effect *)
    PsdDesc: TBytes;
    constructor Create(AKind: TFxKind);
    destructor Destroy; override;
    function Clone: TLayerEffect;
    procedure SetDefaults;
    (* below or beside the layer *)
    function IsOuter: Boolean;
    function EffAngle(Doc: TImgDocument): Double;
    function EffAltitude(Doc: TImgDocument): Double;
  end;

  TLayerFx = class(TImgObjectExtra)
  private
    FList: TObjectList;
    function GetEffect(I: Integer): TLayerEffect;
  public
    Master: Boolean;          (* "masterFXSwitch": all effects on / off *)
    ScaleFx: Double;          (* % ("Scale Effects") *)
    FillOpacity: Byte;        (* fades the layer's own pixels, not its effects *)
    BlendInterior: Boolean;   (* "Blend interior effects as group" *)
    (* layers clipped to this one paint over its interior effects (Photoshop:
       "Blend clipped layers as group" off); else the effects go on the
       clipping group's composite *)
    ClipsOver: Boolean;
    (* ---- blendopt ---- Advanced Blending (ImgBlendOpts): knockout (0 none,
       1 shallow, 2 deep) and "Transparency shapes layer" (Photoshop's
       'tsly', on by default: the layer's transparency shapes its blending
       and its fill opacity) *)
    Knockout: Byte;
    TransShapes: Boolean;
    (* ---- end blendopt ---- *)
    (* ---- compose2 ---- Advanced Blending's channel checkboxes: bit I set =
       channel I of the document's colour space (R, G, B / C, M, Y, K /
       L, a, b) is left out of the blend (PSD 'brst'; ImgChanBlend) *)
    ChanOff: Cardinal;
    (* ---- end compose2 ---- *)
    HasRef: Boolean;          (* the effects reference point, relative to the object *)
    RefX, RefY: Double;
    (* PSD round trip: the raw effect blocks as read (4-byte key, u32 length,
       data, repeated) and the parameter signature they belong to *)
    PsdRaw: TBytes;
    PsdSig: string;
    (* render cache (not cloned) *)
    Cache: TObject;
    constructor Create;
    destructor Destroy; override;
    function CloneExtra: TImgObjectExtra; override;
    function IsActive: Boolean; override;
    function Clone: TLayerFx;
    procedure Assign(Src: TLayerFx);
    procedure Clear;
    function Count: Integer;
    function Add(E: TLayerEffect): TLayerEffect;
    function AddNew(AKind: TFxKind): TLayerEffect;
    procedure Delete(I: Integer);
    procedure Move(FromIndex, ToIndex: Integer);
    function FirstOf(AKind: TFxKind): TLayerEffect;
    function EnabledCount: Integer;
    function HasKind(AKind: TFxKind): Boolean;
    (* the parameters as text (no PSD raw data), for signatures and compares *)
    function Signature: string;
    procedure DropCache;
    property Effects[I: Integer]: TLayerEffect read GetEffect; default;
  end;

const
  FxKindIds: array[TFxKind] of string = ('drop-shadow', 'inner-shadow', 'outer-glow',
    'inner-glow', 'bevel-emboss', 'satin', 'color-overlay', 'gradient-overlay',
    'pattern-overlay', 'stroke');
  FxKindNames: array[TFxKind] of string = ('Drop Shadow', 'Inner Shadow', 'Outer Glow',
    'Inner Glow', 'Bevel and Emboss', 'Satin', 'Color Overlay', 'Gradient Overlay',
    'Pattern Overlay', 'Stroke');
  (* Photoshop's layer-style list, top to bottom *)
  FxPanelOrder: array[0..9] of TFxKind = (fxBevel, fxStroke, fxInnerShadow, fxInnerGlow,
    fxSatin, fxColorOverlay, fxGradientOverlay, fxPatternOverlay, fxOuterGlow, fxDropShadow);

(* ---- access ---- *)
function ObjFx(O: TImgObject): TLayerFx;               (* nil when none *)
function EnsureObjFx(O: TImgObject): TLayerFx;         (* creates an empty one *)
function LayerFxActive(O: TImgObject): Boolean;        (* the compositor draws effects *)
(* layers clipped to O paint over its interior effects *)
function LayerFxClipsOver(O: TImgObject): Boolean;
procedure ClearObjFx(O: TImgObject);
function DocHasLayerFx(Doc: TImgDocument): Boolean;

(* ---- text form (JSON) ----
   {"enabled":true,"scale":100,"fill":255,"effects":[{"type":"drop-shadow",
    "enabled":true,"mode":"multiply","opacity":75,"color":"#000000",...},...]}
   Every effect key is optional (defaults: Photoshop's). Patterns are
   {"id","name","width","height","data":base64 BGRA}.
   ---- blendopt ---- the Advanced Blending options at the top level
   (ImgBlendOpts), written when not at their defaults: "blend-interior"
   (false), "clips-over" (false: "Blend clipped layers as group" on),
   "knockout" (0 none, 1 shallow, 2 deep), "transparency-shapes" (true).
   ---- end blendopt ----
   ---- compose2 ---- "channels-off" (0): bit I = channel I left out of
   the blend (ImgChanBlend). ---- end compose2 ---- *)
function LayerFxToJson(Fx: TLayerFx; WithPsd: Boolean = True): string;
(* raises an exception on malformed text *)
function LayerFxFromJson(const S: string): TLayerFx;
function FxBlendId(M: TBlendMode): string;
function FxBlendFromId(const S: string; Def: TBlendMode): TBlendMode;
function FxContourToText(const C: TFxContour): string;
function FxTextToContour(const S: string): TFxContour;
function FxGradientDefault(const A, B: TPixel): TFxGradient;
(* colour (0..1) and opacity (0..1) of a gradient at Z (0..1) *)
procedure FxGradientAt(const G: TFxGradient; const Method: string; Z: Double;
  out R, Gr, B, A: Double);
(* N + 1 entries of R, G, B, A (0..1) along the gradient *)
procedure FxGradientTable(const G: TFxGradient; const Method: string; N: Integer; out T: TFxSingleArray);
function FxContourEval(const C: TFxContour; V: Double): Double;  (* 0..1 -> 0..1 *)
(* ---- shapeedit ---- an effect alone as JSON (one item of "effects") *)
function FxEffectToJsonText(E: TLayerEffect): string;
function FxEffectFromJsonText(const S: string): TLayerEffect;
(* ---- end shapeedit ---- *)
function FxContourIsLinear(const C: TFxContour): Boolean;

(* ---- compositor hooks (ImgLayers / ImgLayersHi) ----
   LayerFxBegin8 paints what goes below the object onto Buf (which covers CR,
   document coordinates) and returns the object's pixels with fill opacity
   and the interior effects in them, placed at (OutL, OutT), for the caller
   to blend with the object's mode, opacity and mask. LayerFxEnd8 then paints
   the interior effects that go over the backdrop on their own (an object in
   a mode other than Normal). Content: the object's pixels (an object's
   raster, a group's or a clipping group's composite) with (CL, CT) its
   document position; Mask: the object's enabled layer mask or nil. *)
type
  TLayerFxPass = class
  public
    Styled: TRaster;
    Styled16: TRaster16;
    OutL, OutT: Integer;
    Render: TObject;          (* not owned *)
    Fx: TLayerFx;
    Doc: TImgDocument;
    Opacity: Byte;
    Mask: TLayerMask;
    Separate: Boolean;
    Mode: TBlendMode;
    TB: TIntRect;             (* the object's pixels' bounds *)
    Backdrop: TRaster;        (* Separate: Buf under the object, over TB and CR *)
    Backdrop16: TRaster16;
    BR: TIntRect;
    (* ---- blendopt ---- a special mode's fill opacity: the colours go
       towards SpecN by SpecF and the fill itself is taken as 100 % *)
    SpecFill: Boolean;
    SpecN, SpecF: Double;
    (* ---- end blendopt ---- *)
    (* ---- hifx16 ---- SR: the part of TB that Styled / Styled16 hold (TB
       inside the rectangle the pass was prepared for); Shared: Styled /
       Styled16 belong to the prepared pass this one was applied from *)
    SR: TIntRect;
    Shared: Boolean;
    (* ---- end hifx16 ---- *)
    (* ---- comp12 ---- Styled leaves out the effects that paint over the
       layers clipped to this one (TFxLayer.OverClips): LayerFxOverClips8 /
       16 draws them on the clipping group *)
    SkipOver: Boolean;
    (* the Fill that faded folded interior effects (TFxLayer.Fold) in
       Styled, else 1: the clipped layers of a SkipOver pass are masked by
       the base's shape, not its Fill (ImgClipFill) *)
    FoldFill: Double;
    (* ---- end comp12 ---- *)
    destructor Destroy; override;
  end;

function LayerFxBegin8(Doc: TImgDocument; O: TImgObject; Content: TRaster; CL, CT: Integer;
  Mask: TLayerMask; Mode: TBlendMode; Opacity: Byte; Buf: TRaster; const CR: TIntRect;
  SkipOver: Boolean = False): TLayerFxPass; (* comp12: SkipOver *)
procedure LayerFxEnd8(P: TLayerFxPass; Buf: TRaster; const CR: TIntRect);
function LayerFxBegin16(Doc: TImgDocument; O: TImgObject; Content: TRaster16; CL, CT: Integer;
  Mask: TLayerMask; Mode: TBlendMode; Opacity: Byte; Buf: TRaster16; const CR: TIntRect;
  SkipOver: Boolean = False): TLayerFxPass; (* comp12: SkipOver *)
procedure LayerFxEnd16(P: TLayerFxPass; Buf: TRaster16; const CR: TIntRect);

(* ---- hifx16 ---- the same in two steps, so that threads can share the
   work: LayerFxPrepare8 / 16 compute the effects and the object's styled
   pixels (only inside Limit, document coordinates) once, without a
   backdrop; LayerFxApply8 / 16 then paint what goes below the object onto
   Buf (covering CR, inside Limit) and return a pass for the caller to
   blend and to end as from LayerFxBegin8 / 16. The prepared pass is only
   read: several threads may apply it at once to different bands, and it
   must outlive the passes applied from it. LayerFxBegin8 / 16 =
   Prepare (Limit = everything) + Apply. *)
function LayerFxPrepare8(Doc: TImgDocument; O: TImgObject; Content: TRaster; CL, CT: Integer;
  Mask: TLayerMask; Mode: TBlendMode; Opacity: Byte; const Limit: TIntRect;
  SkipOver: Boolean = False): TLayerFxPass; (* comp12: SkipOver *)
function LayerFxApply8(Prep: TLayerFxPass; Buf: TRaster; const CR: TIntRect): TLayerFxPass;
(* ---- comp12 ---- "Blend clipped layers as group" off with "Blend
   interior effects as group" on: the Inner Shadow paints over the clipped
   layers (Photoshop; Patchy's docs/ps-compat.md, smart-complex-four-10.psd).
   Seed: the base with its other interior effects and the clipped layers on
   it, CR-sized; P prepared with SkipOver *)
(* ---- comp13 ---- a layer and its outer effects add up against the
   backdrop they both met (Photoshop; Patchy's MIT docs/ps-compat.md):
   the share of the outer effects the object's shape takes back at
   document (X, Y) (its shape, mask included, times its fill and opacity:
   what an opaque Normal object would cover), and whether P paints any
   outer effect. See ImgComp13. *)
function LayerFxPaintShare(P: TLayerFxPass; X, Y: Integer): Double;
function LayerFxHasOuter(P: TLayerFxPass): Boolean;
(* ---- end comp13 ---- *)
procedure LayerFxOverClips8(P: TLayerFxPass; Seed: TRaster; const CR: TIntRect);
procedure LayerFxOverClips16(P: TLayerFxPass; Seed: TRaster16; const CR: TIntRect);
(* ---- end comp12 ---- *)
function LayerFxPrepare16(Doc: TImgDocument; O: TImgObject; Content: TRaster16; CL, CT: Integer;
  Mask: TLayerMask; Mode: TBlendMode; Opacity: Byte; const Limit: TIntRect;
  SkipOver: Boolean = False): TLayerFxPass; (* comp12: SkipOver *)
function LayerFxApply16(Prep: TLayerFxPass; Buf: TRaster16; const CR: TIntRect): TLayerFxPass;
(* how far past the object's pixels its effects can paint (pixels; a fill
   layer's twice as far); 0 without active effects *)
function LayerFxExtent(O: TImgObject): Integer;
(* ---- end hifx16 ---- *)

(* ---- cmyk14 ---- what a pass paints, read by ImgCmykFxMix (a CMYK
   document's effects drawn on two stand-ins and mixed where they meet:
   Darker / Lighter Color). The arrays are the pass's own, to be read
   only, and live as long as the pass. *)
type
  TFxLayerView = record
    Outer, Band, Solid, AbsCov, Soft, Neutral, Cut, OverClips, Fold: Boolean;
    Mode: TBlendMode;
    Opacity: Double;
    Color: TPixel;
    Cov, Col: TFxSingleArray;
  end;
function LayerFxViewCount(P: TLayerFxPass): Integer;
procedure LayerFxView(P: TLayerFxPass; K: Integer; out V: TFxLayerView);
(* the render's rectangle and shape; HasAbs / HasFold / Linear as the
   render has them; False without a render *)
function LayerFxViewRender(P: TLayerFxPass; out WR: TIntRect; out Shape: TFxSingleArray;
  out HasAbs, HasFold, Linear: Boolean): Boolean;
(* ---- end cmyk14 ---- *)

(* ---- rendering, exposed for tests ---- *)
(* the coverage (0..1) of one effect over WR for a shape plane (WR sized,
   0..1), as the compositor uses it: outer effects absolute, interior ones a
   share of the shape *)
procedure FxRenderCoverage(Doc: TImgDocument; Fx: TLayerFx; E: TLayerEffect;
  const Shape: TFxSingleArray; const WR: TIntRect; out Cov: TFxSingleArray;
  Paint: Double = 1; const Cut: TFxSingleArray = nil);
(* how far the effects reach past the shape, in pixels *)
function LayerFxReach(Fx: TLayerFx): Integer;
(* the area a group with effects is composited on: CR, and as much of its
   children past CR as its effects can reach back in from *)
function LayerFxGroupArea(Doc: TImgDocument; First, Last: Integer; const CR: TIntRect): TIntRect;
(* exact Euclidean distance of every pixel to the nearest pixel where
   Feature is true (0 there); Big when there is none *)
procedure FxDistance(const Feature: array of Boolean; W, H: Integer; out Dist: TFxSingleArray;
  out Nearest: TFxIntArray);
(* gaussian blur, sigma 0.45 * Radius cut off at Radius; Outside = the value
   past the edges *)
procedure FxBlur(var P: TFxSingleArray; W, H: Integer; Radius: Double; Outside: Single);
(* signed distance to the edge of a coverage plane (negative inside) *)
procedure FxSignedDistance(const A: TFxSingleArray; W, H: Integer; out D: TFxSingleArray);
(* ---- vecshape ---- the colour planes of a gradient (laid out on Box) and
   of a pattern (tiled from AX, AY) over WR, as the overlays paint them:
   Col R, G, B and Alpha 0..1 per pixel (ImgVecFill draws fill layers) *)
procedure FxGradientPlane(E: TLayerEffect; const Box, WR: TIntRect; out Col, Alpha: TFxSingleArray);
procedure FxPatternPlane(E: TLayerEffect; AX, AY: Double; const WR: TIntRect; out Col, Alpha: TFxSingleArray);
(* a shape's own stroke, drawn over its overlays (set by ImgVecFill):
   coverage and colour (R, G, B per pixel) over WR, or False *)
type
  TFxOwnStrokeHook = function(O: TImgObject; const WR: TIntRect; const Shape: TFxSingleArray;
    out Cov, Col: TFxSingleArray): Boolean;
var
  FxOwnStrokeHook: TFxOwnStrokeHook = nil;
(* ---- end vecshape ---- *)

implementation

uses
  ImgBlend, ImgJson, ImgFile, ImgUndo, ImgTone,
  ImgBlendOpts, (* blendopt *)
  ImgPsdVector, (* vecstroke: strokes that follow a shape's path *)
  ImgFxEdge, (* fxedge: the edges of strokes, shadows and glows *)
  ImgFxGlow, (* fxglow: inner glows, gradient glows, contours *)
  ImgFxBevel, (* fxbevel *)
  ImgFxStroke, (* shapestroke *)
  ImgWorkSpace, ImgLinear32, (* compose2: effects in linear light *)
  ImgComp13; (* comp13 *)

const
  BigDist = 1e9;

(* ---- compose2 ---- an effect's colour mixed with the content in linear
   light (a 32-bit document): the values decoded, the mode's formula on the
   true values (the document's scale), encoded back by the caller *)
procedure LinBlendF(LinB: TObject; Mode: TBlendMode; const Bk, Sr: TBlendRGB; out Bl: TBlendRGB);
var
  Sc: Double;
  B2, S2: TBlendRGB;
begin
  Sc := TLinBlender(LinB).Scale;
  if Sc < 1 then Sc := 1;
  B2.R := Bk.R * Sc; B2.G := Bk.G * Sc; B2.B := Bk.B * Sc;
  S2.R := Sr.R * Sc; S2.G := Sr.G * Sc; S2.B := Sr.B * Sc;
  BlendRGBF(Mode, B2, S2, Bl);
  Bl.R := Bl.R / Sc; Bl.G := Bl.G / Sc; Bl.B := Bl.B / Sc;
end;
(* ---- end compose2 ---- *)

{ ====================================================================== }
{ model                                                                  }
{ ====================================================================== }

constructor TLayerEffect.Create(AKind: TFxKind);
begin
  inherited Create;
  Kind := AKind;
  SetDefaults;
end;

destructor TLayerEffect.Destroy;
begin
  Pattern.Free;
  TexPattern.Free; (* shapeedit *)
  inherited;
end;

procedure TLayerEffect.SetDefaults;
begin
  Enabled := True;
  Mode := bmNormal;
  Opacity := 100;
  Color := MakePixel(0, 0, 0);
  UseGlobal := True;
  Angle := 120;
  Altitude := 30;
  Distance := 5;
  Size := 5;
  Spread := 0;
  Noise := 0;
  Range := 50;
  Jitter := 0;
  Knockout := True;
  AntiAlias := False;
  GlossAA := False; (* bevel12 *)
  Contour.Name := 'Linear';
  Contour.Pts := nil;
  Technique := 0;
  Source := 0;
  UseGradient := False;
  Gradient := FxGradientDefault(MakePixel(0, 0, 0), MakePixel(255, 255, 255));
  BevelStyle := 1;
  Depth := 100;
  Up := True;
  Soften := 0;
  HiMode := bmScreen;
  ShMode := bmMultiply;
  HiColor := MakePixel(255, 255, 255);
  ShColor := MakePixel(0, 0, 0);
  HiOpacity := 75;
  ShOpacity := 75;
  Gloss.Name := 'Linear';
  Gloss.Pts := nil;
  UseTexture := False;
  (* ---- shapeedit ---- *)
  UseShape := False;
  FreeAndNil(TexPattern);
  TexPatternId := '';
  TexPatternName := '';
  TexScale := 100;
  TexDepth := 100;
  TexInvert := False;
  TexLink := True;
  TexPhaseX := 0;
  TexPhaseY := 0;
  (* ---- end shapeedit ---- *)
  Invert := True;
  GradStyle := 0;
  Reverse := False;
  Align := True;
  Dither := False;
  Scale := 100;
  OffX := 0;
  OffY := 0;
  Method := 'Gcls';
  FreeAndNil(Pattern);
  PatternId := '';
  PatternName := '';
  PatAngle := 0;
  PhaseX := 0;
  PhaseY := 0;
  Link := True;
  Position := 0;
  FillType := 0;
  case Kind of
    fxDropShadow:
      begin
        Mode := bmMultiply;
        Opacity := 75;
      end;
    fxInnerShadow:
      begin
        Mode := bmMultiply;
        Opacity := 75;
      end;
    fxOuterGlow, fxInnerGlow:
      begin
        Mode := bmScreen;
        Opacity := 75;
        Color := MakePixel(255, 255, 190);
        Size := 5;
        Distance := 0;
        Gradient := FxGradientDefault(MakePixel(255, 255, 190), MakePixel(255, 255, 190));
        if Kind = fxOuterGlow then Spread := 0;
      end;
    fxBevel:
      begin
        Size := 5;
        Distance := 0;
      end;
    fxSatin:
      begin
        Mode := bmMultiply;
        Opacity := 50;
        Angle := 19;
        UseGlobal := False;
        Distance := 11;
        Size := 14;
        (* Photoshop's default satin contour ("Gaussian") *)
        Contour.Name := 'Gaussian';
        Contour.Pts := FxTextToContour('0,0 64,22 128,128 192,233 255,255').Pts;
      end;
    fxColorOverlay:
      Color := MakePixel(255, 0, 0);
    fxGradientOverlay:
      Gradient := FxGradientDefault(MakePixel(0, 0, 0), MakePixel(255, 255, 255));
    fxStroke:
      begin
        Size := 3;
        Color := MakePixel(0, 0, 0);
        Distance := 0;
      end;
  end;
  if Kind in [fxGradientOverlay, fxPatternOverlay, fxStroke, fxColorOverlay] then
    Angle := 90;
  if Kind = fxGradientOverlay then UseGlobal := False;
end;

function TLayerEffect.Clone: TLayerEffect;
begin
  Result := TLayerEffect.Create(Kind);
  Result.Enabled := Enabled;
  Result.Mode := Mode;
  Result.Opacity := Opacity;
  Result.Color := Color;
  Result.UseGlobal := UseGlobal;
  Result.Angle := Angle;
  Result.Altitude := Altitude;
  Result.Distance := Distance;
  Result.Size := Size;
  Result.Spread := Spread;
  Result.Noise := Noise;
  Result.Range := Range;
  Result.Jitter := Jitter;
  Result.Knockout := Knockout;
  Result.AntiAlias := AntiAlias;
  Result.GlossAA := GlossAA; (* bevel12 *)
  Result.Contour.Name := Contour.Name;
  Result.Contour.Pts := Copy(Contour.Pts, 0, Length(Contour.Pts));
  Result.Technique := Technique;
  Result.Source := Source;
  Result.UseGradient := UseGradient;
  Result.Gradient := Gradient;
  Result.Gradient.Stops := Copy(Gradient.Stops, 0, Length(Gradient.Stops));
  Result.Gradient.Alphas := Copy(Gradient.Alphas, 0, Length(Gradient.Alphas));
  Result.BevelStyle := BevelStyle;
  Result.Depth := Depth;
  Result.Up := Up;
  Result.Soften := Soften;
  Result.HiMode := HiMode;
  Result.ShMode := ShMode;
  Result.HiColor := HiColor;
  Result.ShColor := ShColor;
  Result.HiOpacity := HiOpacity;
  Result.ShOpacity := ShOpacity;
  Result.Gloss.Name := Gloss.Name;
  Result.Gloss.Pts := Copy(Gloss.Pts, 0, Length(Gloss.Pts));
  Result.UseTexture := UseTexture;
  (* ---- shapeedit ---- *)
  Result.UseShape := UseShape;
  if TexPattern <> nil then Result.TexPattern := TexPattern.Clone;
  Result.TexPatternId := TexPatternId;
  Result.TexPatternName := TexPatternName;
  Result.TexScale := TexScale;
  Result.TexDepth := TexDepth;
  Result.TexInvert := TexInvert;
  Result.TexLink := TexLink;
  Result.TexPhaseX := TexPhaseX;
  Result.TexPhaseY := TexPhaseY;
  (* ---- end shapeedit ---- *)
  Result.Invert := Invert;
  Result.GradStyle := GradStyle;
  Result.Reverse := Reverse;
  Result.Align := Align;
  Result.Dither := Dither;
  Result.Scale := Scale;
  Result.OffX := OffX;
  Result.OffY := OffY;
  Result.Method := Method;
  if Pattern <> nil then Result.Pattern := Pattern.Clone;
  Result.PatternId := PatternId;
  Result.PatternName := PatternName;
  Result.PatAngle := PatAngle;
  Result.PhaseX := PhaseX;
  Result.PhaseY := PhaseY;
  Result.Link := Link;
  Result.Position := Position;
  Result.FillType := FillType;
  Result.PsdDesc := Copy(PsdDesc, 0, Length(PsdDesc));
end;

function TLayerEffect.IsOuter: Boolean;
begin
  Result := Kind in [fxDropShadow, fxOuterGlow];
end;

function TLayerEffect.EffAngle(Doc: TImgDocument): Double;
begin
  if UseGlobal and (Doc <> nil) then Result := Doc.FxGlobalAngle else Result := Angle;
end;

function TLayerEffect.EffAltitude(Doc: TImgDocument): Double;
begin
  if UseGlobal and (Doc <> nil) then Result := Doc.FxGlobalAltitude else Result := Altitude;
end;

{ TLayerFx }

constructor TLayerFx.Create;
begin
  inherited Create;
  FList := TObjectList.Create(True);
  Master := True;
  ScaleFx := 100;
  FillOpacity := 255;
  TransShapes := True; (* blendopt *)
end;

destructor TLayerFx.Destroy;
begin
  DropCache;
  FList.Free;
  inherited;
end;

function TLayerFx.GetEffect(I: Integer): TLayerEffect;
begin
  Result := TLayerEffect(FList[I]);
end;

function TLayerFx.Count: Integer;
begin
  Result := FList.Count;
end;

function TLayerFx.Add(E: TLayerEffect): TLayerEffect;
begin
  FList.Add(E);
  Result := E;
  DropCache;
end;

function TLayerFx.AddNew(AKind: TFxKind): TLayerEffect;
begin
  Result := Add(TLayerEffect.Create(AKind));
end;

procedure TLayerFx.Delete(I: Integer);
begin
  FList.Delete(I);
  DropCache;
end;

procedure TLayerFx.Move(FromIndex, ToIndex: Integer);
begin
  FList.Move(FromIndex, ToIndex);
  DropCache;
end;

procedure TLayerFx.Clear;
begin
  FList.Clear;
  DropCache;
end;

function TLayerFx.FirstOf(AKind: TFxKind): TLayerEffect;
var
  I: Integer;
begin
  for I := 0 to Count - 1 do
    if Effects[I].Kind = AKind then
    begin
      Result := Effects[I];
      Exit;
    end;
  Result := nil;
end;

function TLayerFx.HasKind(AKind: TFxKind): Boolean;
begin
  Result := FirstOf(AKind) <> nil;
end;

function TLayerFx.EnabledCount: Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to Count - 1 do
    if Effects[I].Enabled then Inc(Result);
end;

function TLayerFx.IsActive: Boolean;
begin
  Result := (Master and (EnabledCount > 0)) or (FillOpacity < 255)
    (* ---- blendopt ---- *) or (Knockout <> 0) or ClipsOver or not TransShapes
    or (ChanOff <> 0); (* compose2 *)
end;

procedure TLayerFx.Assign(Src: TLayerFx);
var
  I: Integer;
begin
  if Src = Self then Exit;
  FList.Clear;
  for I := 0 to Src.Count - 1 do FList.Add(Src[I].Clone);
  Master := Src.Master;
  ScaleFx := Src.ScaleFx;
  FillOpacity := Src.FillOpacity;
  BlendInterior := Src.BlendInterior;
  ClipsOver := Src.ClipsOver;
  Knockout := Src.Knockout;       (* blendopt *)
  TransShapes := Src.TransShapes; (* blendopt *)
  ChanOff := Src.ChanOff; (* compose2 *)
  HasRef := Src.HasRef;
  RefX := Src.RefX;
  RefY := Src.RefY;
  PsdRaw := Copy(Src.PsdRaw, 0, Length(Src.PsdRaw));
  PsdSig := Src.PsdSig;
  DropCache;
end;

function TLayerFx.Clone: TLayerFx;
begin
  Result := TLayerFx.Create;
  Result.Assign(Self);
end;

function TLayerFx.CloneExtra: TImgObjectExtra;
begin
  Result := Clone;
end;

function TLayerFx.Signature: string;
var
  T: TLayerFx;
begin
  (* ---- blendopt ---- the blending options are not part of the effects'
     signature (it tells whether the effect blocks read from a PSD file
     still hold) *)
  if (Knockout <> 0) or not TransShapes or (ChanOff <> 0) then (* compose2: ChanOff *)
  begin
    T := Clone;
    try
      T.Knockout := 0;
      T.TransShapes := True;
      T.ChanOff := 0; (* compose2 *)
      Result := LayerFxToJson(T, False);
    finally
      T.Free;
    end;
    Exit;
  end;
  (* ---- end blendopt ---- *)
  Result := LayerFxToJson(Self, False);
end;

procedure TLayerFx.DropCache;
begin
  FreeAndNil(Cache);
end;

{ ---- access ---- }

function ObjFx(O: TImgObject): TLayerFx;
begin
  Result := nil;
  if (O <> nil) and (O.LayerFx is TLayerFx) then Result := TLayerFx(O.LayerFx);
end;

function EnsureObjFx(O: TImgObject): TLayerFx;
begin
  Result := ObjFx(O);
  if Result = nil then
  begin
    FreeAndNil(O.LayerFx);
    Result := TLayerFx.Create;
    O.LayerFx := Result;
  end;
end;

function LayerFxActive(O: TImgObject): Boolean;
var
  F: TLayerFx;
begin
  F := ObjFx(O);
  (* ---- blendopt ---- only effects: fill opacity and the other blending
     options without effects are drawn by the compositor (ImgBlendOpts) *)
  Result := (F <> nil) and F.Master and (F.EnabledCount > 0) and not O.IsAdjustment;
  (* ---- end blendopt ---- *)
end;

function LayerFxClipsOver(O: TImgObject): Boolean;
begin
  (* ---- blendopt ---- with "Blend interior effects as group" (fitted on
     the clipping-order files); without it the effects go over the clipped layers,
     on the clipping group's composite *)
  Result := LayerFxActive(O) and ObjFx(O).ClipsOver and ObjFx(O).BlendInterior;
  (* ---- end blendopt ---- *)
end;

procedure ClearObjFx(O: TImgObject);
begin
  FreeAndNil(O.LayerFx);
end;

function DocHasLayerFx(Doc: TImgDocument): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to Doc.Count - 1 do
    if ObjFx(Doc[I]) <> nil then
    begin
      Result := True;
      Exit;
    end;
end;

{ ====================================================================== }
{ text form                                                              }
{ ====================================================================== }

const
  BlendIds: array[TBlendMode] of string = ('normal', 'multiply', 'screen', 'overlay',
    'darken', 'lighten', 'difference', 'linear-dodge', 'subtract', 'color-dodge', 'color-burn',
    'soft-light', 'hard-light', 'vivid-light', 'linear-light', 'pin-light', 'hard-mix',
    'exclusion', 'divide', 'linear-burn', 'darker-color', 'lighter-color',
    'hue', 'saturation', 'color', 'luminosity', 'dissolve', 'pass-through');
  TechIds: array[0..2] of string = ('smooth', 'chisel-hard', 'chisel-soft');
  BevelIds: array[0..4] of string = ('outer-bevel', 'inner-bevel', 'emboss', 'pillow-emboss',
    'stroke-emboss');
  GradIds: array[0..4] of string = ('linear', 'radial', 'angle', 'reflected', 'diamond');
  PosIds: array[0..2] of string = ('outside', 'inside', 'center');
  FillIds: array[0..2] of string = ('color', 'gradient', 'pattern');

function FxBlendId(M: TBlendMode): string;
begin
  Result := BlendIds[M];
end;

function FxBlendFromId(const S: string; Def: TBlendMode): TBlendMode;
var
  M: TBlendMode;
  L: string;
begin
  L := LowerCase(Trim(S));
  if L = 'add' then
  begin
    Result := bmAdd;
    Exit;
  end;
  for M := Low(TBlendMode) to High(TBlendMode) do
    if (BlendIds[M] = L) or (LowerCase(BlendModeName(M)) = L) then
    begin
      Result := M;
      Exit;
    end;
  Result := Def;
end;

function IdIndex(const Ids: array of string; const S: string; Def: Integer): Integer;
var
  I: Integer;
begin
  for I := 0 to High(Ids) do
    if Ids[I] = LowerCase(S) then
    begin
      Result := I;
      Exit;
    end;
  Result := Def;
end;

function ColorText(const C: TPixel): string;
begin
  Result := Format('#%.2X%.2X%.2X', [C.R, C.G, C.B]);
end;

function TextColor(const S: string; const Def: TPixel): TPixel;
var
  V: Integer;
  T: string;
begin
  T := Trim(S);
  if (Length(T) = 7) and (T[1] = '#') and TryStrToInt('$' + Copy(T, 2, 6), V) then
    Result := MakePixel((V shr 16) and 255, (V shr 8) and 255, V and 255)
  else
    Result := Def;
end;

function FNum(V: Double): string;
begin
  Result := JsonNumStr(V);
end;

function FxContourToText(const C: TFxContour): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(C.Pts) do
  begin
    if I > 0 then Result := Result + ' ';
    Result := Result + FNum(C.Pts[I].X) + ',' + FNum(C.Pts[I].Y);
    if C.Pts[I].Corner then Result := Result + '*';
  end;
end;

function ParseFloatDot(const S: string; out V: Double): Boolean;
var
  FS: TFormatSettings;
begin
  FS := FormatSettings;
  FS.DecimalSeparator := '.';
  Result := TryStrToFloat(Trim(S), V, FS);
end;

function FxTextToContour(const S: string): TFxContour;
var
  L: TStringList;
  I, P, N: Integer;
  T: string;
  X, Y: Double;
  Corner: Boolean;
begin
  Result.Name := '';
  Result.Pts := nil;
  L := TStringList.Create;
  try
    L.Delimiter := ' ';
    L.StrictDelimiter := True;
    L.DelimitedText := Trim(S);
    N := 0;
    for I := 0 to L.Count - 1 do
    begin
      T := Trim(L[I]);
      if T = '' then Continue;
      Corner := (T <> '') and (T[Length(T)] = '*');
      if Corner then Delete(T, Length(T), 1);
      P := Pos(',', T);
      if P = 0 then Continue;
      if not ParseFloatDot(Copy(T, 1, P - 1), X) or not ParseFloatDot(Copy(T, P + 1, MaxInt), Y) then Continue;
      SetLength(Result.Pts, N + 1);
      Result.Pts[N].X := EnsureRange(X, 0, 255);
      Result.Pts[N].Y := EnsureRange(Y, 0, 255);
      Result.Pts[N].Corner := Corner;
      Inc(N);
    end;
  finally
    L.Free;
  end;
end;

function FxGradientDefault(const A, B: TPixel): TFxGradient;
var
  I: Integer;
begin
  Result.Name := '';
  Result.Smooth := 100;
  Result.Noise := False;
  (* ---- pat13 ---- *)
  Result.NSeed := 0;
  Result.NRough := 0.5;
  Result.NModel := NoiseModelRGB;
  Result.NRestrict := False;
  Result.NTransp := False;
  for I := 0 to 3 do
  begin
    Result.NMin[I] := 0;
    Result.NMax[I] := 1;
  end;
  (* ---- end pat13 ---- *)
  SetLength(Result.Stops, 2);
  Result.Stops[0].Loc := 0;
  Result.Stops[0].Mid := 50;
  Result.Stops[0].Color := A;
  Result.Stops[1].Loc := 4096;
  Result.Stops[1].Mid := 50;
  Result.Stops[1].Color := B;
  SetLength(Result.Alphas, 2);
  Result.Alphas[0].Loc := 0;
  Result.Alphas[0].Mid := 50;
  Result.Alphas[0].Opacity := 100;
  Result.Alphas[1].Loc := 4096;
  Result.Alphas[1].Mid := 50;
  Result.Alphas[1].Opacity := 100;
end;

function GradientToJson(const G: TFxGradient): TJsonNode;
var
  I: Integer;
  S: string;
begin
  Result := TJsonNode.NewObject;
  Result.AddStr('name', G.Name);
  Result.AddNum('smooth', G.Smooth);
  if G.Noise then
  begin
    Result.AddBool('noise', True);
    (* ---- pat13 ---- *)
    Result.AddNum('nseed', G.NSeed);
    Result.AddNum('nrough', G.NRough);
    Result.AddStr('nmodel', NoiseModelKey(G.NModel));
    Result.AddBool('nrestrict', G.NRestrict);
    Result.AddBool('ntransp', G.NTransp);
    Result.AddStr('nrange', FNum(G.NMin[0]) + ' ' + FNum(G.NMin[1]) + ' ' + FNum(G.NMin[2]) + ' ' +
      FNum(G.NMin[3]) + ' ' + FNum(G.NMax[0]) + ' ' + FNum(G.NMax[1]) + ' ' + FNum(G.NMax[2]) + ' ' +
      FNum(G.NMax[3]));
    (* ---- end pat13 ---- *)
  end;
  S := '';
  for I := 0 to High(G.Stops) do
  begin
    if I > 0 then S := S + ' ';
    S := S + IntToStr(G.Stops[I].Loc) + ':' + IntToStr(G.Stops[I].Mid) + ':' + ColorText(G.Stops[I].Color);
  end;
  Result.AddStr('colors', S);
  S := '';
  for I := 0 to High(G.Alphas) do
  begin
    if I > 0 then S := S + ' ';
    S := S + IntToStr(G.Alphas[I].Loc) + ':' + IntToStr(G.Alphas[I].Mid) + ':' + FNum(G.Alphas[I].Opacity);
  end;
  Result.AddStr('alphas', S);
end;

procedure SplitWords(const S: string; L: TStringList);
begin
  L.Clear;
  L.Delimiter := ' ';
  L.StrictDelimiter := True;
  L.DelimitedText := Trim(S);
end;

function JsonToGradient(N: TJsonNode): TFxGradient;
var
  L, P: TStringList;
  I, K: Integer;
  V: Double;
begin
  Result := FxGradientDefault(MakePixel(0, 0, 0), MakePixel(255, 255, 255));
  if (N = nil) or (N.Kind <> jkObject) then Exit;
  Result.Name := N.GetStr('name', '');
  Result.Smooth := N.GetNum('smooth', 100);
  Result.Noise := N.GetBool('noise', False);
  L := TStringList.Create;
  P := TStringList.Create;
  try
    (* ---- pat13 ---- *)
    if Result.Noise then
    begin
      Result.NSeed := Cardinal(Round(EnsureRange(N.GetNum('nseed', 0), 0, 4294967295.0)));
      Result.NRough := EnsureRange(N.GetNum('nrough', 0.5), 0, 1);
      Result.NModel := NoiseModelOf(N.GetStr('nmodel', 'RGBC'));
      Result.NRestrict := N.GetBool('nrestrict', False);
      Result.NTransp := N.GetBool('ntransp', False);
      SplitWords(N.GetStr('nrange', ''), L);
      if L.Count = 8 then
        for I := 0 to 3 do
        begin
          if ParseFloatDot(L[I], V) then Result.NMin[I] := EnsureRange(V, 0, 1);
          if ParseFloatDot(L[I + 4], V) then Result.NMax[I] := EnsureRange(V, 0, 1);
        end;
    end;
    (* ---- end pat13 ---- *)
    P.Delimiter := ':';
    P.StrictDelimiter := True;
    if N.Has('colors') then
    begin
      SplitWords(N.GetStr('colors'), L);
      Result.Stops := nil;
      K := 0;
      for I := 0 to L.Count - 1 do
      begin
        if Trim(L[I]) = '' then Continue;
        P.DelimitedText := L[I];
        if P.Count < 3 then Continue;
        SetLength(Result.Stops, K + 1);
        Result.Stops[K].Loc := EnsureRange(StrToIntDef(P[0], 0), 0, 4096);
        Result.Stops[K].Mid := EnsureRange(StrToIntDef(P[1], 50), 0, 100);
        Result.Stops[K].Color := TextColor(P[2], MakePixel(0, 0, 0));
        Inc(K);
      end;
    end;
    if N.Has('alphas') then
    begin
      SplitWords(N.GetStr('alphas'), L);
      Result.Alphas := nil;
      K := 0;
      for I := 0 to L.Count - 1 do
      begin
        if Trim(L[I]) = '' then Continue;
        P.DelimitedText := L[I];
        if P.Count < 3 then Continue;
        SetLength(Result.Alphas, K + 1);
        Result.Alphas[K].Loc := EnsureRange(StrToIntDef(P[0], 0), 0, 4096);
        Result.Alphas[K].Mid := EnsureRange(StrToIntDef(P[1], 50), 0, 100);
        if not ParseFloatDot(P[2], V) then V := 100;
        Result.Alphas[K].Opacity := EnsureRange(V, 0, 100);
        Inc(K);
      end;
    end;
  finally
    L.Free;
    P.Free;
  end;
end;

function RasterToB64(R: TRaster): string;
var
  B: TBytes;
  I: Integer;
begin
  SetLength(B, R.Width * R.Height * 4);
  for I := 0 to R.Width * R.Height - 1 do
  begin
    B[I * 4] := R.Data[I].B;
    B[I * 4 + 1] := R.Data[I].G;
    B[I * 4 + 2] := R.Data[I].R;
    B[I * 4 + 3] := R.Data[I].A;
  end;
  Result := B64Encode(B);
end;

function B64ToRaster(const S: string; W, H: Integer): TRaster;
var
  B: TBytes;
  I: Integer;
begin
  Result := nil;
  if (W <= 0) or (H <= 0) or (Int64(W) * H > 64 * 1024 * 1024) then Exit;
  B := B64Decode(S);
  if Length(B) < W * H * 4 then Exit;
  Result := TRaster.Create(W, H);
  for I := 0 to W * H - 1 do
    Result.Data[I] := MakePixel(B[I * 4 + 2], B[I * 4 + 1], B[I * 4], B[I * 4 + 3]);
end;

(* a straight contour is written as '' (the default), however it was given *)
function ContourText(const C: TFxContour): string;
begin
  if FxContourIsLinear(C) then Result := '' else Result := FxContourToText(C);
end;

function EffectToJson(E: TLayerEffect; WithPsd: Boolean): TJsonNode;
var
  J, P: TJsonNode;
begin
  J := TJsonNode.NewObject;
  J.AddStr('type', FxKindIds[E.Kind]);
  J.AddBool('enabled', E.Enabled);
  J.AddStr('mode', FxBlendId(E.Mode));
  J.AddNum('opacity', E.Opacity);
  case E.Kind of
    fxDropShadow, fxInnerShadow:
      begin
        J.AddStr('color', ColorText(E.Color));
        J.AddBool('global-light', E.UseGlobal);
        J.AddNum('angle', E.Angle);
        J.AddNum('distance', E.Distance);
        J.AddNum('spread', E.Spread);
        J.AddNum('size', E.Size);
        J.AddNum('noise', E.Noise);
        J.AddStr('contour', ContourText(E.Contour));
        J.AddBool('anti-alias', E.AntiAlias);
        if E.Kind = fxDropShadow then J.AddBool('knockout', E.Knockout);
      end;
    fxOuterGlow, fxInnerGlow:
      begin
        J.AddStr('color', ColorText(E.Color));
        J.AddBool('use-gradient', E.UseGradient);
        J.Add('gradient', GradientToJson(E.Gradient));
        if E.Technique = 1 then J.AddStr('technique', 'precise') else J.AddStr('technique', 'softer');
        if E.Kind = fxInnerGlow then
        begin
          if E.Source = 1 then J.AddStr('source', 'center') else J.AddStr('source', 'edge');
        end;
        J.AddNum('spread', E.Spread);
        J.AddNum('size', E.Size);
        J.AddNum('range', E.Range);
        J.AddNum('jitter', E.Jitter);
        J.AddNum('noise', E.Noise);
        J.AddStr('contour', ContourText(E.Contour));
        J.AddBool('anti-alias', E.AntiAlias);
      end;
    fxBevel:
      begin
        J.AddStr('style', BevelIds[EnsureRange(E.BevelStyle, 0, 4)]);
        J.AddStr('technique', TechIds[EnsureRange(E.Technique, 0, 2)]);
        J.AddNum('depth', E.Depth);
        if E.Up then J.AddStr('direction', 'up') else J.AddStr('direction', 'down');
        J.AddNum('size', E.Size);
        J.AddNum('soften', E.Soften);
        J.AddBool('global-light', E.UseGlobal);
        J.AddNum('angle', E.Angle);
        J.AddNum('altitude', E.Altitude);
        J.AddStr('gloss-contour', ContourText(E.Gloss));
        if E.GlossAA then J.AddBool('gloss-anti-alias', True); (* bevel12 *)
        J.AddBool('anti-alias', E.AntiAlias);
        J.AddStr('highlight-mode', FxBlendId(E.HiMode));
        J.AddStr('highlight-color', ColorText(E.HiColor));
        J.AddNum('highlight-opacity', E.HiOpacity);
        J.AddStr('shadow-mode', FxBlendId(E.ShMode));
        J.AddStr('shadow-color', ColorText(E.ShColor));
        J.AddNum('shadow-opacity', E.ShOpacity);
        J.AddStr('contour', ContourText(E.Contour));
        if E.UseTexture then J.AddBool('texture', True);
        (* ---- shapeedit ---- the bevel's contour and texture *)
        if E.UseShape then
        begin
          J.AddBool('use-contour', True);
          J.AddNum('range', E.Range);
        end;
        if E.UseTexture or (E.TexPattern <> nil) then
        begin
          if E.TexPattern <> nil then
          begin
            P := J.AddObject('texture-pattern');
            P.AddStr('id', E.TexPatternId);
            P.AddStr('name', E.TexPatternName);
            P.AddInt('width', E.TexPattern.Width);
            P.AddInt('height', E.TexPattern.Height);
            P.AddStr('data', RasterToB64(E.TexPattern));
          end;
          J.AddNum('texture-scale', E.TexScale);
          J.AddNum('texture-depth', E.TexDepth);
          J.AddBool('texture-invert', E.TexInvert);
          J.AddBool('texture-link', E.TexLink);
          if (E.TexPhaseX <> 0) or (E.TexPhaseY <> 0) then
          begin
            J.AddNum('texture-phase-x', E.TexPhaseX);
            J.AddNum('texture-phase-y', E.TexPhaseY);
          end;
        end;
        (* ---- end shapeedit ---- *)
      end;
    fxSatin:
      begin
        J.AddStr('color', ColorText(E.Color));
        J.AddNum('angle', E.Angle);
        J.AddNum('distance', E.Distance);
        J.AddNum('size', E.Size);
        J.AddStr('contour', ContourText(E.Contour));
        J.AddBool('anti-alias', E.AntiAlias);
        J.AddBool('invert', E.Invert);
      end;
    fxColorOverlay:
      J.AddStr('color', ColorText(E.Color));
  end;
  if (E.Kind = fxGradientOverlay) or ((E.Kind = fxStroke) and (E.FillType = 1)) then
  begin
    J.Add('gradient', GradientToJson(E.Gradient));
    J.AddStr('style', GradIds[EnsureRange(E.GradStyle, 0, 4)]);
    J.AddNum('angle', E.Angle);
    J.AddNum('scale', E.Scale);
    J.AddBool('reverse', E.Reverse);
    J.AddBool('align', E.Align);
    J.AddBool('dither', E.Dither);
    J.AddNum('offset-x', E.OffX);
    J.AddNum('offset-y', E.OffY);
    J.AddStr('method', Trim(E.Method));
  end;
  if (E.Kind = fxPatternOverlay) or ((E.Kind = fxStroke) and (E.FillType = 2)) then
  begin
    P := J.AddObject('pattern');
    P.AddStr('id', E.PatternId);
    P.AddStr('name', E.PatternName);
    if E.Pattern <> nil then
    begin
      P.AddInt('width', E.Pattern.Width);
      P.AddInt('height', E.Pattern.Height);
      P.AddStr('data', RasterToB64(E.Pattern));
    end;
    J.AddNum('scale', E.Scale);
    J.AddNum('angle', E.PatAngle);
    J.AddBool('link', E.Link);
    J.AddNum('phase-x', E.PhaseX);
    J.AddNum('phase-y', E.PhaseY);
  end;
  if E.Kind = fxStroke then
  begin
    J.AddStr('position', PosIds[EnsureRange(E.Position, 0, 2)]);
    J.AddStr('fill', FillIds[EnsureRange(E.FillType, 0, 2)]);
    J.AddNum('size', E.Size);
    if E.FillType = 0 then J.AddStr('color', ColorText(E.Color));
  end;
  if WithPsd and (Length(E.PsdDesc) > 0) then J.AddStr('psd', B64Encode(E.PsdDesc));
  Result := J;
end;

function JsonToEffect(J: TJsonNode): TLayerEffect;
var
  K: TFxKind;
  Found: Boolean;
  T: string;
  P: TJsonNode;
begin
  T := LowerCase(J.GetStr('type', ''));
  Found := False;
  for K := Low(TFxKind) to High(TFxKind) do
    if FxKindIds[K] = T then
    begin
      Found := True;
      Break;
    end;
  if not Found then raise EJsonError.Create('layer effects: unknown effect type "' + T + '"');
  Result := TLayerEffect.Create(K);
  with Result do
  begin
    Enabled := J.GetBool('enabled', True);
    Mode := FxBlendFromId(J.GetStr('mode', FxBlendId(Mode)), Mode);
    Opacity := EnsureRange(J.GetNum('opacity', Opacity), 0, 100);
    Color := TextColor(J.GetStr('color', ''), Color);
    UseGlobal := J.GetBool('global-light', UseGlobal);
    Angle := J.GetNum('angle', Angle);
    Altitude := EnsureRange(J.GetNum('altitude', Altitude), 0, 90);
    Distance := EnsureRange(J.GetNum('distance', Distance), 0, 30000);
    Spread := EnsureRange(J.GetNum('spread', Spread), 0, 100);
    Size := EnsureRange(J.GetNum('size', Size), 0, 250);
    Noise := EnsureRange(J.GetNum('noise', Noise), 0, 100);
    Range := EnsureRange(J.GetNum('range', Range), 1, 100);
    Jitter := EnsureRange(J.GetNum('jitter', Jitter), 0, 100);
    Knockout := J.GetBool('knockout', Knockout);
    AntiAlias := J.GetBool('anti-alias', AntiAlias);
    if J.Has('contour') then Contour := FxTextToContour(J.GetStr('contour'));
    if J.Has('gloss-contour') then Gloss := FxTextToContour(J.GetStr('gloss-contour'));
    GlossAA := J.GetBool('gloss-anti-alias', GlossAA); (* bevel12 *)
    UseGradient := J.GetBool('use-gradient', UseGradient);
    if J.Has('gradient') then Gradient := JsonToGradient(J.Find('gradient'));
    if Kind = fxBevel then
      Technique := IdIndex(TechIds, J.GetStr('technique', TechIds[Technique]), Technique)
    else if Kind in [fxOuterGlow, fxInnerGlow] then
      Technique := Ord(LowerCase(J.GetStr('technique', 'softer')) = 'precise');
    Source := Ord(LowerCase(J.GetStr('source', 'edge')) = 'center');
    if Kind = fxBevel then
      BevelStyle := IdIndex(BevelIds, J.GetStr('style', BevelIds[BevelStyle]), BevelStyle)
    else if Kind in [fxGradientOverlay, fxStroke] then
      GradStyle := IdIndex(GradIds, J.GetStr('style', GradIds[GradStyle]), GradStyle);
    Depth := EnsureRange(J.GetNum('depth', Depth), 1, 1000);
    Up := LowerCase(J.GetStr('direction', 'up')) <> 'down';
    Soften := EnsureRange(J.GetNum('soften', Soften), 0, 16);
    HiMode := FxBlendFromId(J.GetStr('highlight-mode', FxBlendId(HiMode)), HiMode);
    HiColor := TextColor(J.GetStr('highlight-color', ''), HiColor);
    HiOpacity := EnsureRange(J.GetNum('highlight-opacity', HiOpacity), 0, 100);
    ShMode := FxBlendFromId(J.GetStr('shadow-mode', FxBlendId(ShMode)), ShMode);
    ShColor := TextColor(J.GetStr('shadow-color', ''), ShColor);
    ShOpacity := EnsureRange(J.GetNum('shadow-opacity', ShOpacity), 0, 100);
    UseTexture := J.GetBool('texture', False);
    Invert := J.GetBool('invert', Invert);
    Reverse := J.GetBool('reverse', Reverse);
    Align := J.GetBool('align', Align);
    Dither := J.GetBool('dither', Dither);
    Scale := EnsureRange(J.GetNum('scale', Scale), 1, 1000);
    OffX := J.GetNum('offset-x', OffX);
    OffY := J.GetNum('offset-y', OffY);
    T := J.GetStr('method', Trim(Method));
    if T = 'Lnr' then T := 'Lnr ';
    Method := T;
    Position := IdIndex(PosIds, J.GetStr('position', PosIds[Position]), Position);
    FillType := IdIndex(FillIds, J.GetStr('fill', FillIds[FillType]), FillType);
    if Kind = fxPatternOverlay then FillType := 2;
    if Kind = fxGradientOverlay then FillType := 1;
    P := J.Find('pattern');
    if (P <> nil) and (P.Kind = jkObject) then
    begin
      PatternId := P.GetStr('id', '');
      PatternName := P.GetStr('name', '');
      if P.Has('data') then
        Pattern := B64ToRaster(P.GetStr('data'), P.GetInt('width', 0), P.GetInt('height', 0));
      PatAngle := J.GetNum('angle', 0);
      if Kind = fxPatternOverlay then Angle := 90;
    end;
    Link := J.GetBool('link', Link);
    PhaseX := J.GetNum('phase-x', PhaseX);
    PhaseY := J.GetNum('phase-y', PhaseY);
    if J.Has('psd') then PsdDesc := B64Decode(J.GetStr('psd'));
    (* ---- shapeedit ---- *)
    UseShape := J.GetBool('use-contour', False);
    P := J.Find('texture-pattern');
    if (P <> nil) and (P.Kind = jkObject) then
    begin
      TexPatternId := P.GetStr('id', '');
      TexPatternName := P.GetStr('name', '');
      if P.Has('data') then
        TexPattern := B64ToRaster(P.GetStr('data'), P.GetInt('width', 0), P.GetInt('height', 0));
    end;
    TexScale := EnsureRange(J.GetNum('texture-scale', TexScale), 1, 1000);
    TexDepth := EnsureRange(J.GetNum('texture-depth', TexDepth), -1000, 1000);
    TexInvert := J.GetBool('texture-invert', TexInvert);
    TexLink := J.GetBool('texture-link', TexLink);
    TexPhaseX := J.GetNum('texture-phase-x', 0);
    TexPhaseY := J.GetNum('texture-phase-y', 0);
    (* ---- end shapeedit ---- *)
  end;
end;

(* ---- shapeedit ---- *)
function FxEffectToJsonText(E: TLayerEffect): string;
var
  J: TJsonNode;
begin
  J := EffectToJson(E, False);
  try
    Result := J.ToJson(False);
  finally
    J.Free;
  end;
end;

function FxEffectFromJsonText(const S: string): TLayerEffect;
var
  J: TJsonNode;
begin
  J := JsonParse(S);
  try
    if J.Kind <> jkObject then raise EJsonError.Create('layer effects: an object expected');
    Result := JsonToEffect(J);
  finally
    J.Free;
  end;
end;
(* ---- end shapeedit ---- *)

function LayerFxToJson(Fx: TLayerFx; WithPsd: Boolean): string;
var
  J, A: TJsonNode;
  I: Integer;
begin
  J := TJsonNode.NewObject;
  try
    J.AddBool('enabled', Fx.Master);
    J.AddNum('scale', Fx.ScaleFx);
    J.AddInt('fill', Fx.FillOpacity);
    if Fx.BlendInterior then J.AddBool('blend-interior', True);
    if Fx.ClipsOver then J.AddBool('clips-over', True);
    (* ---- blendopt ---- *)
    if Fx.Knockout <> 0 then J.AddInt('knockout', Fx.Knockout);
    if not Fx.TransShapes then J.AddBool('transparency-shapes', False);
    (* ---- end blendopt ---- *)
    if Fx.ChanOff <> 0 then J.AddInt('channels-off', Fx.ChanOff and $F); (* compose2 *)
    if Fx.HasRef then
    begin
      J.AddNum('ref-x', Fx.RefX);
      J.AddNum('ref-y', Fx.RefY);
    end;
    A := J.AddArray('effects');
    for I := 0 to Fx.Count - 1 do A.Add(EffectToJson(Fx[I], WithPsd));
    if WithPsd and (Length(Fx.PsdRaw) > 0) then
    begin
      J.AddStr('psd-raw', B64Encode(Fx.PsdRaw));
      J.AddStr('psd-sig', Fx.PsdSig);
    end;
    Result := J.ToJson(False);
  finally
    J.Free;
  end;
end;

function LayerFxFromJson(const S: string): TLayerFx;
var
  J, A: TJsonNode;
  I: Integer;
begin
  J := JsonParse(S);
  Result := TLayerFx.Create;
  try
    if J.Kind <> jkObject then raise EJsonError.Create('layer effects: an object expected');
    Result.Master := J.GetBool('enabled', True);
    Result.ScaleFx := EnsureRange(J.GetNum('scale', 100), 1, 1000);
    Result.FillOpacity := EnsureRange(J.GetInt('fill', 255), 0, 255);
    Result.BlendInterior := J.GetBool('blend-interior', False);
    Result.ClipsOver := J.GetBool('clips-over', False);
    Result.Knockout := EnsureRange(J.GetInt('knockout', 0), 0, 2);           (* blendopt *)
    Result.TransShapes := J.GetBool('transparency-shapes', True);          (* blendopt *)
    Result.ChanOff := Cardinal(EnsureRange(J.GetInt('channels-off', 0), 0, 15)); (* compose2 *)
    Result.HasRef := J.Has('ref-x');
    Result.RefX := J.GetNum('ref-x', 0);
    Result.RefY := J.GetNum('ref-y', 0);
    A := J.Find('effects');
    if A <> nil then
    begin
      if A.Kind <> jkArray then raise EJsonError.Create('layer effects: "effects" must be a list');
      for I := 0 to A.Count - 1 do
      begin
        if A.Items[I].Kind <> jkObject then raise EJsonError.Create('layer effects: an effect must be an object');
        Result.Add(JsonToEffect(A.Items[I]));
      end;
    end;
    if J.Has('psd-raw') then
    begin
      Result.PsdRaw := B64Decode(J.GetStr('psd-raw'));
      Result.PsdSig := J.GetStr('psd-sig', '');
    end;
  except
    J.Free;
    Result.Free;
    raise;
  end;
  J.Free;
end;

{ ====================================================================== }
{ contours and gradients                                                 }
{ ====================================================================== }

function FxContourIsLinear(const C: TFxContour): Boolean;
var
  I: Integer;
begin
  Result := True;
  for I := 0 to High(C.Pts) do
    if Abs(C.Pts[I].X - C.Pts[I].Y) > 0.5 then
    begin
      Result := False;
      Exit;
    end;
end;

function FxContourEval(const C: TFxContour; V: Double): Double;
var
  N, I, A, B: Integer; (* bevel11: A, B *)
  AllCorner: Boolean;
  Pts: TCurvePoints;
  X, T: Double;
begin
  N := Length(C.Pts);
  if (N < 2) or FxContourIsLinear(C) then
  begin
    Result := EnsureRange(V, 0, 1);
    Exit;
  end;
  X := EnsureRange(V, 0, 1) * 255;
  AllCorner := True;
  for I := 0 to N - 1 do
    if not C.Pts[I].Corner then AllCorner := False;
  if AllCorner or (N = 2) then
  begin
    if X <= C.Pts[0].X then
    begin
      Result := C.Pts[0].Y / 255;
      Exit;
    end;
    for I := 1 to N - 1 do
      if X <= C.Pts[I].X then
      begin
        if C.Pts[I].X - C.Pts[I - 1].X < 1e-9 then T := 1
        else T := (X - C.Pts[I - 1].X) / (C.Pts[I].X - C.Pts[I - 1].X);
        Result := (C.Pts[I - 1].Y + T * (C.Pts[I].Y - C.Pts[I - 1].Y)) / 255;
        Exit;
      end;
    Result := C.Pts[N - 1].Y / 255;
    Exit;
  end;
  (* ---- bevel11 ---- a corner point ends one smooth run and starts the
     next (Photoshop's contour editor): the spline runs between corners *)
  A := 0;
  B := N - 1;
  for I := 1 to N - 2 do
    if C.Pts[I].Corner then
    begin
      if X >= C.Pts[I].X then A := I
      else if B = N - 1 then B := I;
    end;
  SetLength(Pts, B - A + 1);
  for I := A to B do
  begin
    Pts[I - A].X := Round(C.Pts[I].X);
    Pts[I - A].Y := Round(C.Pts[I].Y);
  end;
  if (A > 0) and (X <= C.Pts[A].X) then Result := C.Pts[A].Y / 255
  else Result := EnsureRange(EvalCurve(Pts, X) / 255, 0, 1);
  (* ---- end bevel11 ---- *)
end;

function SrgbToLin(C: Double): Double;
begin
  if C <= 0.04045 then Result := C / 12.92 else Result := Power((C + 0.055) / 1.055, 2.4);
end;

function LinToSrgb(C: Double): Double;
begin
  C := EnsureRange(C, 0, 1);
  if C <= 0.0031308 then Result := 12.92 * C else Result := 1.055 * Power(C, 1 / 2.4) - 0.055;
end;

procedure ToOklab(R, G, B: Double; out L, A, Bb: Double);
var
  LL, M, S: Double;
begin
  R := SrgbToLin(R);
  G := SrgbToLin(G);
  B := SrgbToLin(B);
  LL := 0.4122214708 * R + 0.5363325363 * G + 0.0514459929 * B;
  M := 0.2119034982 * R + 0.6806995451 * G + 0.1073969566 * B;
  S := 0.0883024619 * R + 0.2817188376 * G + 0.6299787005 * B;
  LL := Sign(LL) * Power(Abs(LL), 1 / 3);
  M := Sign(M) * Power(Abs(M), 1 / 3);
  S := Sign(S) * Power(Abs(S), 1 / 3);
  L := 0.2104542553 * LL + 0.7936177850 * M - 0.0040720468 * S;
  A := 1.9779984951 * LL - 2.4285922050 * M + 0.4505937099 * S;
  Bb := 0.0259040371 * LL + 0.7827717662 * M - 0.8086757660 * S;
end;

procedure FromOklab(L, A, Bb: Double; out R, G, B: Double);
var
  LL, M, S: Double;
begin
  LL := L + 0.3963377774 * A + 0.2158037573 * Bb;
  M := L - 0.1055613458 * A - 0.0638541728 * Bb;
  S := L - 0.0894841775 * A - 1.2914855480 * Bb;
  LL := LL * LL * LL;
  M := M * M * M;
  S := S * S * S;
  R := LinToSrgb(4.0767416621 * LL - 3.3077115913 * M + 0.2309699292 * S);
  G := LinToSrgb(-1.2684380046 * LL + 2.6097574011 * M - 0.3413193965 * S);
  B := LinToSrgb(-0.0041960863 * LL - 0.7034186147 * M + 1.7076147010 * S);
end;

(* segment parameter: midpoint, then the smoothness bend *)
function Bend(U: Double; Mid: Integer; BendK: Double): Double;
var
  M: Double;
begin
  U := EnsureRange(U, 0, 1);
  if (Mid <> 50) and (Mid > 0) and (Mid < 100) then
  begin
    M := Mid / 100;
    (* ---- pat13 ---- the midpoint maps to half way, each side linearly
       (Photoshop Algorithms Arcana, Classic gradient interpolation; on
       the corpus better than the power curve: effect-stroke-gradient's
       opacity midpoints, layer_comps) *)
    if U <= M then U := U / (2 * M) else U := 0.5 + (U - M) / (2 * (1 - M));
    (* ---- end pat13 ---- *)
  end;
  Result := (1 - BendK) * U + BendK * U * U * (3 - 2 * U);
end;

type
  TFxVec4 = array[0..3] of Double;
  TFxVec4Array = array of TFxVec4;

(* ---- pat13 ---- *)

(* Catmull-Rom by index: the chords themselves, not slopes scaled by the
   segments' lengths (that variant, which lab13 fitted on an evenly spaced
   Lab file, took layer_params from mean 0.33 to 0.39 and
   effect-stroke-gradient from 0.25 to 0.26) *)
procedure ClassicCRAt(const G: TFxGradient; K: Integer; U, S: Double; out R, Gr, B: Double);
var
  C: Integer;
  V: array[0..3] of Double;
  Res: array[0..2] of Double;
  function Chan(const P: TPixel; Ch: Integer): Double;
  begin
    case Ch of
      0: Chan := P.R;
      1: Chan := P.G;
    else
      Chan := P.B;
    end;
  end;
begin
  for C := 0 to 2 do
  begin
    V[1] := Chan(G.Stops[K].Color, C);
    V[2] := Chan(G.Stops[K + 1].Color, C);
    if K > 0 then V[0] := V[1] - Chan(G.Stops[K - 1].Color, C) else V[0] := 0;
    if K + 2 <= High(G.Stops) then V[3] := Chan(G.Stops[K + 2].Color, C) - V[2] else V[3] := 0;
    Res[C] := FxClassicValue(V[1], V[2], V[0], V[3], U, S) / 255;
  end;
  R := EnsureRange(Res[0], 0, 1);
  Gr := EnsureRange(Res[1], 0, 1);
  B := EnsureRange(Res[2], 0, 1);
end;
(* ---- end pat13 ---- *)

(* colour of the stops between which Z falls, mixed in Space (0 sRGB,
   1 linear light, 2 OKLab) with the bend *)
procedure StopsAt(const G: TFxGradient; Space: Integer; BendK, Z: Double; out R, Gr, B: Double);
var
  I, N, K: Integer;
  U, X0, X1, L1, A1, B1, L2, A2, B2: Double;
  C0, C1: TPixel;
begin
  N := Length(G.Stops);
  R := 0;
  Gr := 0;
  B := 0;
  if N = 0 then Exit;
  if (N = 1) or (Z * 4096 <= G.Stops[0].Loc) then
  begin
    C0 := G.Stops[0].Color;
    R := C0.R / 255; Gr := C0.G / 255; B := C0.B / 255;
    Exit;
  end;
  if Z * 4096 >= G.Stops[N - 1].Loc then
  begin
    C0 := G.Stops[N - 1].Color;
    R := C0.R / 255; Gr := C0.G / 255; B := C0.B / 255;
    Exit;
  end;
  K := 0;
  for I := 0 to N - 2 do
    if Z * 4096 >= G.Stops[I].Loc then K := I;
  X0 := G.Stops[K].Loc / 4096;
  X1 := G.Stops[K + 1].Loc / 4096;
  if X1 - X0 > 1e-12 then U := (Z - X0) / (X1 - X0) else U := 1;
  (* ---- pat13 ---- Classic: Catmull-Rom tangents per channel, which
     also rest the curve on a stop the colour turns back at (the
     shapestroke FxClassicBend rule, kept for CMYK inks) *)
  if (Space = 0) and (BendK > 0) then
  begin
    ClassicCRAt(G, K, Bend(U, G.Stops[K + 1].Mid, 0), BendK * 2, R, Gr, B);
    Exit;
  end;
  (* ---- end pat13 ---- *)
  U := Bend(U, G.Stops[K + 1].Mid, BendK);
  C0 := G.Stops[K].Color;
  C1 := G.Stops[K + 1].Color;
  case Space of
    1:
      begin
        R := LinToSrgb(SrgbToLin(C0.R / 255) + U * (SrgbToLin(C1.R / 255) - SrgbToLin(C0.R / 255)));
        Gr := LinToSrgb(SrgbToLin(C0.G / 255) + U * (SrgbToLin(C1.G / 255) - SrgbToLin(C0.G / 255)));
        B := LinToSrgb(SrgbToLin(C0.B / 255) + U * (SrgbToLin(C1.B / 255) - SrgbToLin(C0.B / 255)));
      end;
    2:
      begin
        ToOklab(C0.R / 255, C0.G / 255, C0.B / 255, L1, A1, B1);
        ToOklab(C1.R / 255, C1.G / 255, C1.B / 255, L2, A2, B2);
        FromOklab(L1 + U * (L2 - L1), A1 + U * (A2 - A1), B1 + U * (B2 - B1), R, Gr, B);
      end;
  else
    R := (C0.R + U * (C1.R - C0.R)) / 255;
    Gr := (C0.G + U * (C1.G - C0.G)) / 255;
    B := (C0.B + U * (C1.B - C0.B)) / 255;
  end;
  R := EnsureRange(R, 0, 1);
  Gr := EnsureRange(Gr, 0, 1);
  B := EnsureRange(B, 0, 1);
end;

function AlphaAt(const G: TFxGradient; BendK, Z: Double): Double;
var
  I, N, K: Integer;
  U, X0, X1: Double;
begin
  N := Length(G.Alphas);
  if N = 0 then
    Result := 1
  else if (N = 1) or (Z * 4096 <= G.Alphas[0].Loc) then
    Result := G.Alphas[0].Opacity / 100
  else if Z * 4096 >= G.Alphas[N - 1].Loc then
    Result := G.Alphas[N - 1].Opacity / 100
  else
  begin
    K := 0;
    for I := 0 to N - 2 do
      if Z * 4096 >= G.Alphas[I].Loc then K := I;
    X0 := G.Alphas[K].Loc / 4096;
    X1 := G.Alphas[K + 1].Loc / 4096;
    if X1 - X0 > 1e-12 then U := (Z - X0) / (X1 - X0) else U := 1;
    U := Bend(U, G.Alphas[K + 1].Mid, BendK);
    Result := (G.Alphas[K].Opacity + U * (G.Alphas[K + 1].Opacity - G.Alphas[K].Opacity)) / 100;
  end;
end;

(* the Smooth method: a cubic Hermite spline in position and OKLab through
   the stops and the middles between them; its end tangents are shares of
   the end chords *)
procedure SmoothTable(const G: TFxGradient; N: Integer; var T: TFxSingleArray);
const
  EndPos = 0.75;
  EndCol = 0.45;
var
  Pts, Chords, Tans: TFxVec4Array;
  NP, I, K, J, Samples, NS, Q: Integer;
  P0, P1: TFxVec4;
  Bef, Aft: TFxVec4;
  RB, RA, Share, Tt, H00, H10, H01, H11, Z, R, Gr, B, PosV, F: Double;
  FlatB, FlatA: Boolean;
  SPos: array of Double;
  SCol: TFxVec4Array;
  St: TFxGradStopArray;
  Tmp: TFxGradStop;
begin
  St := Copy(G.Stops, 0, Length(G.Stops));
  if Length(St) = 1 then
  begin
    SetLength(St, 2);
    St[1] := St[0];
    St[0].Loc := 0;
    St[1].Loc := 4096;
  end;
  (* stable sort by location *)
  for I := 1 to High(St) do
  begin
    Tmp := St[I];
    K := I - 1;
    while (K >= 0) and (St[K].Loc > Tmp.Loc) do
    begin
      St[K + 1] := St[K];
      Dec(K);
    end;
    St[K + 1] := Tmp;
  end;
  NP := 0;
  SetLength(Pts, 2 * Length(St));
  for K := 0 to 3 do P0[K] := 0;
  for I := 0 to High(St) do
  begin
    P1[0] := St[I].Loc / 4096;
    ToOklab(St[I].Color.R / 255, St[I].Color.G / 255, St[I].Color.B / 255, P1[1], P1[2], P1[3]);
    if (I > 0) and (P1[0] > P0[0]) then
    begin
      for K := 0 to 3 do Pts[NP][K] := (P0[K] + P1[K]) / 2;
      Inc(NP);
    end;
    Pts[NP] := P1;
    Inc(NP);
    P0 := P1;
  end;
  SetLength(Pts, NP);
  if NP < 2 then Exit;
  SetLength(Chords, NP - 1);
  for I := 0 to NP - 2 do
    for K := 0 to 3 do Chords[I][K] := Pts[I + 1][K] - Pts[I][K];
  SetLength(Tans, NP);
  for K := 0 to 3 do
  begin
    if K = 0 then F := EndPos else F := EndCol;
    Tans[0][K] := Chords[0][K] * F;
    Tans[NP - 1][K] := Chords[NP - 2][K] * F;
  end;
  for I := 1 to NP - 2 do
  begin
    Bef := Chords[I - 1];
    Aft := Chords[I];
    RB := Sqrt(Max(Bef[0], 0));
    RA := Sqrt(Max(Aft[0], 0));
    if RB + RA > 0 then Share := RA / (RB + RA) else Share := 0.5;
    FlatB := (Abs(Bef[1]) < 1e-9) and (Abs(Bef[2]) < 1e-9) and (Abs(Bef[3]) < 1e-9);
    FlatA := (Abs(Aft[1]) < 1e-9) and (Abs(Aft[2]) < 1e-9) and (Abs(Aft[3]) < 1e-9);
    if FlatB then for K := 0 to 3 do Bef[K] := 0;
    if FlatA then for K := 0 to 3 do Aft[K] := 0;
    for K := 0 to 3 do Tans[I][K] := Share * Bef[K] + (1 - Share) * Aft[K];
    if FlatB or FlatA then
      for K := 1 to 3 do Tans[I][K] := 0;
    (* ---- pat13 ---- a hard edge (two stops at one location) *)
    if (RB = 0) or (RA = 0) then FxSmoothEdgeTangent(Tans[I][0], Tans[I][1], Tans[I][2], Tans[I][3]);
    (* ---- end pat13 ---- *)
  end;
  Samples := Max(2048 div (NP - 1), 16);
  NS := (NP - 1) * Samples;
  SetLength(SPos, NS);
  SetLength(SCol, NS);
  Q := 0;
  for I := 0 to NP - 2 do
    for J := 0 to Samples - 1 do
    begin
      Tt := J / (Samples - 1);
      H00 := 2 * Tt * Tt * Tt - 3 * Tt * Tt + 1;
      H10 := Tt * Tt * Tt - 2 * Tt * Tt + Tt;
      H01 := -2 * Tt * Tt * Tt + 3 * Tt * Tt;
      H11 := Tt * Tt * Tt - Tt * Tt;
      for K := 0 to 3 do
        SCol[Q][K] := H00 * Pts[I][K] + H10 * Tans[I][K] + H01 * Pts[I + 1][K] + H11 * Tans[I + 1][K];
      (* ---- pat13 ---- each colour component held to its segment's ends *)
      for K := 1 to 3 do
        SCol[Q][K] := EnsureRange(SCol[Q][K], Min(Pts[I][K], Pts[I + 1][K]), Max(Pts[I][K], Pts[I + 1][K]));
      (* ---- end pat13 ---- *)
      PosV := EnsureRange(SCol[Q][0], Pts[I][0], Pts[I + 1][0]);
      if (Q > 0) and (PosV < SPos[Q - 1]) then PosV := SPos[Q - 1];
      SPos[Q] := PosV;
      Inc(Q);
    end;
  (* look up by position (linear interpolation, like a table lookup) *)
  K := 0;
  for I := 0 to N do
  begin
    Z := I / N;
    while (K < NS - 1) and (SPos[K + 1] <= Z) do Inc(K);
    if Z <= SPos[0] then
      FromOklab(SCol[0][1], SCol[0][2], SCol[0][3], R, Gr, B)
    else if K >= NS - 1 then
      FromOklab(SCol[NS - 1][1], SCol[NS - 1][2], SCol[NS - 1][3], R, Gr, B)
    else
    begin
      if SPos[K + 1] - SPos[K] > 1e-12 then F := (Z - SPos[K]) / (SPos[K + 1] - SPos[K]) else F := 1;
      F := EnsureRange(F, 0, 1);
      (* np.interp mixes the converted sRGB colours *)
      FromOklab(SCol[K][1], SCol[K][2], SCol[K][3], P0[1], P0[2], P0[3]);
      FromOklab(SCol[K + 1][1], SCol[K + 1][2], SCol[K + 1][3], P1[1], P1[2], P1[3]);
      R := P0[1] + F * (P1[1] - P0[1]);
      Gr := P0[2] + F * (P1[2] - P0[2]);
      B := P0[3] + F * (P1[3] - P0[3]);
    end;
    T[I * 4] := EnsureRange(R, 0, 1);
    T[I * 4 + 1] := EnsureRange(Gr, 0, 1);
    T[I * 4 + 2] := EnsureRange(B, 0, 1);
  end;
end;

(* ---- pat13 ---- the noise ramp's 4097 entries resampled to N + 1 *)
procedure NoiseTableAt(const G: TFxGradient; N: Integer; out T: TFxSingleArray);
var
  NT: TNoiseTable;
  I, C, K: Integer;
  P, F: Double;
begin
  NoiseGradientTable(G.NSeed, G.NRough, G.NModel, G.NRestrict, G.NTransp, G.NMin, G.NMax, NT);
  SetLength(T, (N + 1) * 4);
  for I := 0 to N do
  begin
    P := I / N * (NoiseEntries - 1);
    K := Min(Floor(P), NoiseEntries - 2);
    F := P - K;
    for C := 0 to 3 do
      T[I * 4 + C] := NT[K * 4 + C] + F * (NT[(K + 1) * 4 + C] - NT[K * 4 + C]);
  end;
end;
(* ---- end pat13 ---- *)

procedure FxGradientTable(const G: TFxGradient; const Method: string; N: Integer; out T: TFxSingleArray);
var
  I, Space: Integer;
  BendK, R, Gr, B, Z: Double;
  Smooth: Boolean;
begin
  if N < 1 then N := 1;
  (* ---- pat13 ---- a noise gradient: Photoshop's generator (ImgNoiseGrad) *)
  if G.Noise then
  begin
    NoiseTableAt(G, N, T);
    Exit;
  end;
  (* ---- end pat13 ---- *)
  (* ---- pat11 ---- Stripes: each stop held up to the next (ImgFxStroke) *)
  if (Method = 'GIMs') and (Length(G.Stops) > 0) and not G.Noise then
  begin
    FxStripesTable(G, N, T);
    Exit;
  end;
  (* ---- end pat11 ---- *)
  SetLength(T, (N + 1) * 4);
  Space := 0;
  if Method = 'Lnr ' then Space := 1
  else if Method = 'Perc' then Space := 2;
  Smooth := (Method = 'Smoo') and (Length(G.Stops) > 0) and not G.Noise;
  BendK := EnsureRange(G.Smooth / 100, 0, 1) / 2;
  if Smooth then SmoothTable(G, N, T);
  for I := 0 to N do
  begin
    Z := I / N;
    if not Smooth then
    begin
      if Method = 'Smoo' then StopsAt(G, 0, 0, Z, R, Gr, B)
      else StopsAt(G, Space, BendK, Z, R, Gr, B);
      T[I * 4] := R;
      T[I * 4 + 1] := Gr;
      T[I * 4 + 2] := B;
    end;
    (* Classic eases opacity like the colour; the others mix it linearly *)
    if (Space = 0) and not (Method = 'Smoo') then T[I * 4 + 3] := EnsureRange(AlphaAt(G, BendK, Z), 0, 1)
    else T[I * 4 + 3] := EnsureRange(AlphaAt(G, 0, Z), 0, 1);
  end;
  if Smooth then FxSmoothAlphaTable(G, N, T); (* pat12: Smooth eases the opacity too *)
end;

procedure FxGradientAt(const G: TFxGradient; const Method: string; Z: Double;
  out R, Gr, B, A: Double);
var
  T: TFxSingleArray;
  K: Integer;
begin
  FxGradientTable(G, Method, 4096, T);
  K := Round(EnsureRange(Z, 0, 1) * 4096);
  R := T[K * 4];
  Gr := T[K * 4 + 1];
  B := T[K * 4 + 2];
  A := T[K * 4 + 3];
end;

{ ====================================================================== }
{ rendering primitives                                                   }
{ ====================================================================== }

(* 1-D squared distance transform (Felzenszwalb - Huttenlocher) with the
   index of the nearest source *)
procedure Dt1D(const F: TFxSingleArray; const FI: TFxIntArray; N: Integer;
  var D: TFxSingleArray; var DI: TFxIntArray; var V: TFxIntArray; var Z: TFxSingleArray);
var
  K, Q: Integer;
  S: Double;
begin
  K := 0;
  V[0] := 0;
  Z[0] := -1e30;
  Z[1] := 1e30;
  for Q := 1 to N - 1 do
  begin
    if F[Q] >= BigDist then Continue;
    if F[V[0]] >= BigDist then
    begin
      V[0] := Q;
      Continue;
    end;
    repeat
      S := ((F[Q] + Q * Q) - (F[V[K]] + V[K] * V[K])) / (2.0 * Q - 2.0 * V[K]);
      if S <= Z[K] then
      begin
        Dec(K);
        if K < 0 then Break;
      end
      else
        Break;
    until False;
    Inc(K);
    V[K] := Q;
    Z[K] := S;
    Z[K + 1] := 1e30;
    if K = 0 then Z[0] := -1e30;
  end;
  if F[V[0]] >= BigDist then
  begin
    for Q := 0 to N - 1 do
    begin
      D[Q] := BigDist;
      DI[Q] := -1;
    end;
    Exit;
  end;
  K := 0;
  for Q := 0 to N - 1 do
  begin
    while Z[K + 1] < Q do Inc(K);
    D[Q] := Sqr(Q - V[K]) + F[V[K]];
    DI[Q] := FI[V[K]];
  end;
end;

procedure FxDistance(const Feature: array of Boolean; W, H: Integer; out Dist: TFxSingleArray;
  out Nearest: TFxIntArray);
var
  X, Y, N: Integer;
  F, D, Z: TFxSingleArray;
  FI, DI, V: TFxIntArray;
  ColD: TFxSingleArray;
  ColI: TFxIntArray;
begin
  SetLength(Dist, W * H);
  SetLength(Nearest, W * H);
  if W * H = 0 then Exit;
  N := Max(W, H);
  SetLength(F, N);
  SetLength(D, N);
  SetLength(Z, N + 1);
  SetLength(FI, N);
  SetLength(DI, N);
  SetLength(V, N);
  SetLength(ColD, W * H);
  SetLength(ColI, W * H);
  (* columns: nearest feature row in the same column *)
  for X := 0 to W - 1 do
  begin
    for Y := 0 to H - 1 do
    begin
      if Feature[Y * W + X] then F[Y] := 0 else F[Y] := BigDist;
      FI[Y] := Y;
    end;
    Dt1D(F, FI, H, D, DI, V, Z);
    for Y := 0 to H - 1 do
    begin
      ColD[Y * W + X] := D[Y];
      if DI[Y] < 0 then ColI[Y * W + X] := -1 else ColI[Y * W + X] := DI[Y] * W + X;
    end;
  end;
  (* rows *)
  for Y := 0 to H - 1 do
  begin
    for X := 0 to W - 1 do
    begin
      F[X] := ColD[Y * W + X];
      FI[X] := ColI[Y * W + X];
    end;
    Dt1D(F, FI, W, D, DI, V, Z);
    for X := 0 to W - 1 do
    begin
      if D[X] >= BigDist then Dist[Y * W + X] := BigDist else Dist[Y * W + X] := Sqrt(D[X]);
      Nearest[Y * W + X] := DI[X];
    end;
  end;
end;

procedure FxSignedDistance(const A: TFxSingleArray; W, H: Integer; out D: TFxSingleArray);
var
  I, N: Integer;
  FOut, FIn: array of Boolean;
  DO_, DI_: TFxSingleArray;
  NO, NI: TFxIntArray;
  Q: Integer;
begin
  N := W * H;
  SetLength(D, N);
  SetLength(FOut, N);
  SetLength(FIn, N);
  for I := 0 to N - 1 do
  begin
    FOut[I] := A[I] > 0;      (* pixels that state an edge, seen from outside *)
    FIn[I] := A[I] < 1;       (* seen from inside *)
  end;
  FxDistance(FOut, W, H, DO_, NO);
  FxDistance(FIn, W, H, DI_, NI);
  for I := 0 to N - 1 do
  begin
    if A[I] <= 0 then
    begin
      Q := NO[I];
      if Q < 0 then D[I] := BigDist
      else D[I] := DO_[I] + (0.5 - A[Q]);
    end
    else if A[I] >= 1 then
    begin
      Q := NI[I];
      (* past the plane is transparent: the plane's border is an edge *)
      if Q < 0 then D[I] := -BigDist
      else D[I] := -(DI_[I] + (A[Q] - 0.5));
    end
    else
      D[I] := 0.5 - A[I];
  end;
end;

procedure FxBlur(var P: TFxSingleArray; W, H: Integer; Radius: Double; Outside: Single);
var
  K, R, X, Y, I, J: Integer;
  Sigma, S, Sum: Double;
  Ker: array of Double;
  Line, Tmp: array of Double;
begin
  if (Radius <= 0) or (W * H = 0) then Exit;
  Sigma := Radius * 0.45;
  if Sigma < 1e-3 then Exit;
  R := Trunc(Radius / Sigma * Sigma + 0.5);
  if R < 1 then R := 1;
  SetLength(Ker, 2 * R + 1);
  Sum := 0;
  for K := -R to R do
  begin
    Ker[K + R] := Exp(-0.5 * Sqr(K / Sigma));
    Sum := Sum + Ker[K + R];
  end;
  for K := 0 to 2 * R do Ker[K] := Ker[K] / Sum;
  SetLength(Line, Max(W, H) + 2 * R);
  SetLength(Tmp, Max(W, H));
  (* rows *)
  for Y := 0 to H - 1 do
  begin
    for I := 0 to R - 1 do Line[I] := Outside;
    for X := 0 to W - 1 do Line[X + R] := P[Y * W + X];
    for I := W + R to W + 2 * R - 1 do Line[I] := Outside;
    for X := 0 to W - 1 do
    begin
      S := 0;
      for J := 0 to 2 * R do S := S + Ker[J] * Line[X + J];
      Tmp[X] := S;
    end;
    for X := 0 to W - 1 do P[Y * W + X] := Tmp[X];
  end;
  (* columns *)
  for X := 0 to W - 1 do
  begin
    for I := 0 to R - 1 do Line[I] := Outside;
    for Y := 0 to H - 1 do Line[Y + R] := P[Y * W + X];
    for I := H + R to H + 2 * R - 1 do Line[I] := Outside;
    for Y := 0 to H - 1 do
    begin
      S := 0;
      for J := 0 to 2 * R do S := S + Ker[J] * Line[Y + J];
      Tmp[Y] := S;
    end;
    for Y := 0 to H - 1 do P[Y * W + X] := Tmp[Y];
  end;
end;

(* grey dilation of A by Grow pixels, a coverage level at a time *)
procedure FxSpread(var A: TFxSingleArray; W, H: Integer; Grow: Double);
const
  MaxLevels = 16;
var
  I, N, L, NL: Integer;
  Levels: array of Single;
  Inside: array of Boolean;
  Dist: TFxSingleArray;
  Near: TFxIntArray;
  Grown: TFxSingleArray;
  Below, Lv, Reach: Double;
  Any, All: Boolean;
  Lo, Hi: Single;
  Cnt: Integer;
begin
  N := W * H;
  if (N = 0) or (Grow <= 0) then Exit;
  (* the distinct coverages, at most MaxLevels of them *)
  Lo := 2;
  Hi := -1;
  Cnt := 0;
  for I := 0 to N - 1 do
    if A[I] > 0 then
    begin
      if A[I] < Lo then Lo := A[I];
      if A[I] > Hi then Hi := A[I];
      Inc(Cnt);
    end;
  if Cnt = 0 then Exit;
  SetLength(Levels, 0);
  NL := 0;
  (* collect distinct values (bounded) *)
  for I := 0 to N - 1 do
    if A[I] > 0 then
    begin
      L := 0;
      while (L < NL) and (Levels[L] <> A[I]) do Inc(L);
      if L = NL then
      begin
        if NL >= 64 then
        begin
          NL := -1;
          Break;
        end;
        SetLength(Levels, NL + 1);
        Levels[NL] := A[I];
        Inc(NL);
      end;
    end;
  if (NL < 0) or (NL > MaxLevels) then
  begin
    NL := MaxLevels;
    SetLength(Levels, NL);
    for L := 0 to NL - 1 do Levels[L] := Lo + (Hi - Lo) * L / (NL - 1);
  end
  else
  begin
    (* sort *)
    for I := 1 to NL - 1 do
    begin
      Lv := Levels[I];
      L := I - 1;
      while (L >= 0) and (Levels[L] > Lv) do
      begin
        Levels[L + 1] := Levels[L];
        Dec(L);
      end;
      Levels[L + 1] := Lv;
    end;
  end;
  SetLength(Grown, N);
  for I := 0 to N - 1 do Grown[I] := 0;
  SetLength(Inside, N);
  Below := 0;
  for L := 0 to NL - 1 do
  begin
    Any := False;
    All := True;
    for I := 0 to N - 1 do
    begin
      Inside[I] := A[I] >= Levels[L] - 1e-7;
      if Inside[I] then Any := True else All := False;
    end;
    if not Any then Break;
    if All then
    begin
      for I := 0 to N - 1 do Grown[I] := Grown[I] + (Levels[L] - Below);
    end
    else
    begin
      FxDistance(Inside, W, H, Dist, Near);
      for I := 0 to N - 1 do
      begin
        Reach := EnsureRange(Grow + 1 - Dist[I], 0, 1);
        Grown[I] := Grown[I] + (Levels[L] - Below) * Reach;
      end;
    end;
    Below := Levels[L];
  end;
  for I := 0 to N - 1 do
    if Grown[I] > A[I] then A[I] := Grown[I];
end;

(* moves P by (DX, DY) (bilinear); Outside fills what comes in *)
procedure FxShift(var P: TFxSingleArray; W, H: Integer; DX, DY: Double; Outside: Single);
var
  X, Y, IX, IY: Integer;
  FX, FY, SX, SY: Double;
  Q: TFxSingleArray;

  function At(AX, AY: Integer): Double;
  begin
    if (AX < 0) or (AY < 0) or (AX >= W) or (AY >= H) then At := Outside
    else At := P[AY * W + AX];
  end;

begin
  if (Abs(DX) < 1e-9) and (Abs(DY) < 1e-9) then Exit;
  SetLength(Q, W * H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
    begin
      SX := X - DX;
      SY := Y - DY;
      IX := Floor(SX);
      IY := Floor(SY);
      FX := SX - IX;
      FY := SY - IY;
      Q[Y * W + X] := (1 - FY) * ((1 - FX) * At(IX, IY) + FX * At(IX + 1, IY)) +
        FY * ((1 - FX) * At(IX, IY + 1) + FX * At(IX + 1, IY + 1));
    end;
  P := Q;
end;

procedure ShadowOffset(Distance, AngleDeg: Double; out DX, DY: Double);
var
  T: Double;
begin
  T := AngleDeg * Pi / 180;
  DX := RoundTo(-Distance * Cos(T), -6);
  DY := RoundTo(Distance * Sin(T), -6);
end;

{ ====================================================================== }
{ effect coverage                                                        }
{ ====================================================================== }

type
  (* one painted layer of the effects *)
  TFxLayer = class
  public
    Outer: Boolean;        (* onto the backdrop, before the object *)
    Band: Boolean;         (* outer stroke band: beside the object's final alpha *)
    Mode: TBlendMode;
    Opacity: Double;       (* 0..1 *)
    Cov: TFxSingleArray;   (* WR sized *)
    Solid: Boolean;
    Color: TPixel;
    Col: TFxSingleArray;   (* WR sized, R G B interleaved, 0..1 *)
    (* ---- vecstroke ---- an interior layer whose Cov is a share of the
       pixel, not of the object's pixels (the inside of a stroke that
       follows a vector path: it paints where the fill is transparent too) *)
    AbsCov: Boolean;
    (* ---- end vecstroke ---- *)
    Soft: Boolean; (* fxedge: a soft shadow or glow (FxEdgeSoftMode) *)
    (* ---- fxbevel ---- a special blend mode mixes by moving the colour to
       its neutral colour (ImgFxBevel.FxNeutralMix) *)
    Neutral: Boolean;
    (* ---- end fxbevel ---- *)
    (* ---- shapestroke ---- an interior layer that cuts the object away by
       Cov (no colour): under an inside or centred stroke (ImgFxStroke) *)
    Cut: Boolean;
    (* ---- end shapestroke ---- *)
    OverClips: Boolean; (* comp12: an Inner Shadow (LayerFxOverClips8) *)
    (* ---- comp12 ---- "Blend interior effects as group": an overlay,
       Satin or Inner Glow folded into the layer's colour before its Fill
       (Photoshop; Patchy's docs/ps-compat.md, advanced-blending.psd) *)
    Fold: Boolean;
    (* ---- end comp12 ---- *)
  end;

  TFxRender = class
  public
    Key: string;
    WR: TIntRect;
    Shape: TFxSingleArray;
    Paint: Double;  (* fill opacity times the object's opacity *)
    Layers: TObjectList;
    (* ---- vecstroke ---- the object's vector path (not owned) and the
       signed distance to it over WR (empty: the effects follow the pixels);
       VX0..VY1: the path's bounds in the document *)
    Vec: TVecShape;
    VecD: TFxSingleArray;
    VX0, VY0, VX1, VY1: Double;
    HasAbs: Boolean;
    HasFold: Boolean; (* comp12: a TFxLayer.Fold *)
    (* ---- end vecstroke ---- *)
    (* ---- compose2 ---- a linear-light document's blender (ImgLinear32):
       the effects' soft edges and blend modes mix linear values; nil else *)
    LinB: TObject;
    (* ---- end compose2 ---- *)
    constructor Create;
    destructor Destroy; override;
  end;

constructor TFxRender.Create;
begin
  inherited;
  Layers := TObjectList.Create(True);
end;

destructor TFxRender.Destroy;
begin
  Layers.Free;
  inherited;
end;

function LayerFxGroupArea(Doc: TImgDocument; First, Last: Integer; const CR: TIntRect): TIntRect;
var
  I, Reach: Integer;
  O: TImgObject;
  Lim: TIntRect;
begin
  Result := CR;
  if (Last < 0) or (Last + 1 >= Doc.Count) then Exit;
  Reach := LayerFxReach(ObjFx(Doc[Last + 1]));
  if Reach <= 0 then Exit;
  Lim := IntRect(CR.Left - Reach, CR.Top - Reach, CR.Right + Reach, CR.Bottom + Reach);
  for I := First to Last do
  begin
    O := Doc[I];
    if O.IsGroup or O.IsAdjustment or not O.Visible then Continue;
    Result := UnionIntRect(Result, IntersectIntRect(O.DocRect, Lim));
  end;
end;

function LayerFxReach(Fx: TLayerFx): Integer;
var
  I: Integer;
  E: TLayerEffect;
  R, S: Double;
begin
  R := 0;
  S := Fx.ScaleFx / 100;
  for I := 0 to Fx.Count - 1 do
  begin
    E := Fx[I];
    if not E.Enabled then Continue;
    case E.Kind of
      fxDropShadow: R := Max(R, (E.Size + E.Distance) * S);
      fxOuterGlow: R := Max(R, E.Size * S);
      fxStroke: if E.Position <> 1 then R := Max(R, E.Size * S);
      fxBevel: if E.BevelStyle <> 1 then R := Max(R, (E.Size + E.Soften + 2) * S); (* bevel11: the chisel's ramp, soften *)
    end;
  end;
  Result := Ceil(R) + 3;
end;

(* ---- hifx16 ---- *)
function LayerFxExtent(O: TImgObject): Integer;
begin
  Result := 0;
  if not LayerFxActive(O) then Exit;
  Result := LayerFxReach(ObjFx(O));
  if O.PsdKind = 3 then Result := 2 * Result; (* FillPastCanvas *)
end;
(* ---- end hifx16 ---- *)

procedure StrokeBand(const Shape: TFxSingleArray; W, H: Integer; Size: Double; Position: Integer;
  out Cov, Inside: TFxSingleArray);
var
  D: TFxSingleArray;
  I: Integer;
  Lo, Hi, C, Win, Bey: Double;

  function Band(DV, L, U: Double): Double;
  begin
    Band := EnsureRange(U - DV + 0.5, 0, 1) * EnsureRange(DV - L + 0.5, 0, 1);
  end;

begin
  SetLength(Cov, W * H);
  SetLength(Inside, W * H);
  case Position of
    1: begin Lo := -Size; Hi := 0; end;
    2: begin Lo := -Size / 2; Hi := Size / 2; end;
  else
    Lo := 0;
    Hi := Size;
  end;
  if Size <= 0 then
  begin
    for I := 0 to W * H - 1 do
    begin
      Cov[I] := 0;
      Inside[I] := 0;
    end;
    Exit;
  end;
  FxStrokeDistance(Shape, W, H, D); (* fxedge: Photoshop's chamfer distance *)
  for I := 0 to W * H - 1 do
  begin
    C := Band(D[I], Lo, Hi);
    Cov[I] := C;
    if Hi <= 0 then Inside[I] := C
    else if Lo >= 0 then Inside[I] := 0
    else
    begin
      Win := Band(D[I], Lo, 0);
      Bey := Band(D[I], 0, Hi);
      if Win + Bey > 0 then Inside[I] := C * Win / (Win + Bey) else Inside[I] := 0;
    end;
  end;
end;

(* ---- vecstroke ---- the stroke band read off a signed distance field
   (StrokeBand without the distance transform) *)
procedure StrokeBandD(const D: TFxSingleArray; N: Integer; Size: Double; Position: Integer;
  out Cov, Inside: TFxSingleArray);
var
  I: Integer;
  Lo, Hi, C, Win, Bey: Double;

  function Band(DV, L, U: Double): Double;
  begin
    Band := EnsureRange(U - DV + 0.5, 0, 1) * EnsureRange(DV - L + 0.5, 0, 1);
  end;

begin
  SetLength(Cov, N);
  SetLength(Inside, N);
  case Position of
    1: begin Lo := -Size; Hi := 0; end;
    2: begin Lo := -Size / 2; Hi := Size / 2; end;
  else
    Lo := 0;
    Hi := Size;
  end;
  for I := 0 to N - 1 do
  begin
    if Size <= 0 then C := 0 else C := Band(D[I], Lo, Hi);
    Cov[I] := C;
    if (Size <= 0) or (Lo >= 0) then Inside[I] := 0
    else if Hi <= 0 then Inside[I] := C
    else
    begin
      Win := Band(D[I], Lo, 0);
      Bey := Band(D[I], 0, Hi);
      if Win + Bey > 0 then Inside[I] := C * Win / (Win + Bey) else Inside[I] := 0;
    end;
  end;
end;

(* the object's path when its effects follow it: a shape layer (PSD kind
   3) whose path still describes its pixels, with a stroke or an overlay
   aligned with the layer (its box is the path's) *)
function FxVecFor(O: TImgObject; Fx: TLayerFx): TVecShape;
var
  I: Integer;
  Use: Boolean;
begin
  Result := nil;
  if (O = nil) or O.IsGroup or (O.PsdKind <> 3) or (Fx = nil) or not Fx.Master then Exit;
  Use := False;
  for I := 0 to Fx.Count - 1 do
    if Fx[I].Enabled and ((Fx[I].Kind = fxStroke) or
      ((Fx[I].Kind in [fxGradientOverlay, fxPatternOverlay]) and Fx[I].Align)) then Use := True;
  if not Use then Exit;
  Result := ObjVecShape(O);
end;
(* ---- end vecstroke ---- *)

(* the layer box: where the shape is not transparent *)
function ShapeBounds(const Shape: TFxSingleArray; const WR: TIntRect): TIntRect;
var
  X, Y, W: Integer;
  L, T, R, B: Integer;
begin
  W := RectWidth(WR);
  L := MaxInt;
  T := MaxInt;
  R := -MaxInt;
  B := -MaxInt;
  for Y := 0 to RectHeight(WR) - 1 do
    for X := 0 to W - 1 do
      if Shape[Y * W + X] > 0 then
      begin
        if X < L then L := X;
        if X > R then R := X;
        if Y < T then T := Y;
        if Y > B then B := Y;
      end;
  if R < L then Result := IntRect(0, 0, 0, 0)
  else Result := IntRect(L + WR.Left, T + WR.Top, R + 1 + WR.Left, B + 1 + WR.Top);
end;

(* ---- fx16 ---- a vector shape's own box for an aligned gradient: its
   path's bounds as they are, not out to whole pixels (Use False: the
   integer box). Photoshop: psd-tools layer_comps.psd / .psb, Patchy's
   arrows.psd, effects/shape-fx2.psd *)
type
  TFxGradBox = record
    Use: Boolean;
    X0, Y0, X1, Y1: Double;
  end;
(* ---- end fx16 ---- *)

(* Photoshop's gradient line through Box *)
procedure GradientLine(const Box: TIntRect; E: TLayerEffect; Centered: Boolean;
  const FB: TFxGradBox; out OX, OY, EX, EY: Double);
var
  Wd, Ht, X, Y, DX, DY, Half, Sc: Double;
  MX, MY, SX, SY, TX, TY, Across, Along: Integer;
  Ep: Double; (* fx16 *)
begin
  Sc := E.Scale / 100;
  Wd := Max(RectWidth(Box), 1);
  Ht := Max(RectHeight(Box), 1);
  X := Box.Left + Wd * (0.5 + E.OffX / 100);
  Y := Box.Top + Ht * (0.5 + E.OffY / 100);
  (* ---- fx16 ---- a shape's path box: the middle and the half-lengths
     from it, then snapped to whole pixels as the integer box's are, the
     values within 0.005 below a whole pixel counted as on it (arrows.psd:
     a path box from 260.9986 starts its ramp at 261; layer_comps.psd: a
     half-length of 2.9976 is 3) *)
  Ep := 1e-3;
  if FB.Use then
  begin
    Wd := Max(FB.X1 - FB.X0, 1);
    Ht := Max(FB.Y1 - FB.Y0, 1);
    X := FB.X0 + Wd * (0.5 + E.OffX / 100);
    Y := FB.Y0 + Ht * (0.5 + E.OffY / 100);
    Ep := 5e-3;
  end;
  (* ---- end fx16 ---- *)
  DX := Cos(E.Angle * Pi / 180);
  DY := -Sin(E.Angle * Pi / 180);
  Half := 0.5 / Max(Abs(DX) / Wd, Abs(DY) / Ht);
  DX := DX * Half;
  DY := DY * Half;
  MX := Floor(X + Ep);
  MY := Floor(Y + Ep);
  SX := Floor(X - DX + Ep);
  SY := Floor(Y - DY + Ep);
  TX := Floor(X + DX + Ep);
  TY := Floor(Y + DY + Ep);
  if Abs(Sc - 1) > 1e-9 then
  begin
    if DX >= 0 then Across := Trunc(DX * Sc + Ep) else Across := Trunc(DX * Sc - Ep);
    if DY >= 0 then Along := Trunc(DY * Sc + Ep) else Along := Trunc(DY * Sc - Ep);
    SX := MX - Across;
    SY := MY - Along;
    TX := MX + Across;
    TY := MY + Along;
  end;
  if Centered then
  begin
    OX := MX;
    OY := MY;
  end
  else
  begin
    OX := SX;
    OY := SY;
  end;
  EX := TX;
  EY := TY;
  if (OX = EX) and (OY = EY) then
  begin
    DX := DX * Sc;
    DY := DY * Sc;
    if Centered then
    begin
      OX := X;
      OY := Y;
    end
    else
    begin
      OX := X - DX;
      OY := Y - DY;
    end;
    EX := X + DX;
    EY := Y + DY;
  end;
end;

(* gradient colour and alpha over WR (inside Box's layout) *)
procedure GradientFillB(E: TLayerEffect; const Box, WR: TIntRect; const FB: TFxGradBox;
  out Col, Alpha: TFxSingleArray); forward; (* fx16 *)

procedure GradientFill(E: TLayerEffect; const Box, WR: TIntRect; out Col, Alpha: TFxSingleArray);
var
  FB: TFxGradBox;
begin
  FB.Use := False;
  FB.X0 := 0;
  FB.Y0 := 0;
  FB.X1 := 0;
  FB.Y1 := 0;
  GradientFillB(E, Box, WR, FB, Col, Alpha);
end;

procedure GradientFillB(E: TLayerEffect; const Box, WR: TIntRect; const FB: TFxGradBox;
  out Col, Alpha: TFxSingleArray);
var
  W, H, X, Y, I, K: Integer;
  OX, OY, EX, EY, DX, DY, Unt, PX, PY, Along, Beside, Z: Double;
  SX, SY, WX, WY: Double;
  Lut: array[0..4096] of array[0..3] of Single;
  Tab: TFxSingleArray;
begin
  W := RectWidth(WR);
  H := RectHeight(WR);
  SetLength(Col, W * H * 3);
  SetLength(Alpha, W * H);
  GradientLine(Box, E, E.GradStyle <> 0, FB, OX, OY, EX, EY);
  DX := EX - OX;
  DY := EY - OY;
  Unt := 1 / Max(DX * DX + DY * DY, 1e-12);
  FxGradientTable(E.Gradient, E.Method, 4096, Tab);
  for K := 0 to 4096 do
  begin
    Lut[K][0] := Tab[K * 4];
    Lut[K][1] := Tab[K * 4 + 1];
    Lut[K][2] := Tab[K * 4 + 2];
    Lut[K][3] := Tab[K * 4 + 3];
  end;
  if E.GradStyle = 4 then
  begin
    (* diamond: the sides nearest the middle at 45 degrees *)
    SX := (DX + DY) / 2;
    SY := (DY - DX) / 2;
    WX := Ceil(SX);
    WY := Ceil(SY);
    if (WX <> 0) or (WY <> 0) then
    begin
      SX := WX;
      SY := WY;
    end;
    Unt := 1 / Max(SX * SX + SY * SY, 1e-12);
    SX := SX * Unt;
    SY := SY * Unt;
  end
  else
  begin
    SX := 0;
    SY := 0;
  end;
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
    begin
      PX := X + WR.Left - OX;
      PY := Y + WR.Top - OY;
      Along := (PX * DX + PY * DY) * Unt;
      case E.GradStyle of
        1:
          begin
            Beside := (PY * DX - PX * DY) * Unt;
            Z := Sqrt(Along * Along + Beside * Beside);
          end;
        2:
          begin
            if (PX = 0) and (PY = 0) then Z := -ArcTan2(DY, DX) / (2 * Pi)
            else Z := ArcTan2(PY * DX - PX * DY, PX * DX + PY * DY) / (2 * Pi);
            Z := Z - Floor(Z);
          end;
        3: Z := Abs(Along);
        4: Z := Max(Abs(PX * SX + PY * SY), Abs(PY * SX - PX * SY));
      else
        Z := Along;
      end;
      Z := EnsureRange(Z, 0, 1);
      if E.Reverse then Z := 1 - Z;
      K := Round(Z * 4096);
      I := Y * W + X;
      Col[I * 3] := Lut[K][0];
      Col[I * 3 + 1] := Lut[K][1];
      Col[I * 3 + 2] := Lut[K][2];
      Alpha[I] := Lut[K][3];
    end;
end;

function GcdInt(A, B: Integer): Integer;
var
  T: Integer;
begin
  while B <> 0 do
  begin
    T := A mod B;
    A := B;
    B := T;
  end;
  Result := A;
end;

(* texels averaged before interpolating, a power of two that brings Scale
   times the block above one half (Photoshop) *)
function BlockSize(Scale: Double): Integer;
begin
  Result := 1;
  while Scale * Result * 2 <= 1 + 1e-9 do Result := Result * 2;
end;

function FMod(A, B: Double): Double;
begin
  Result := A - B * Int(A / B);
end;

function PMod(A, B: Double): Double;
begin
  Result := A - B * Floor(A / B);
end;

(* one axis of an upright tiling: Count samples from Origin of a line of Size
   values (Src[Base + K * Stride], 4 channels interleaved per value), tiled
   from Anchor at Scale; Dst[I * 4 + C] *)
procedure SampleAxis(const Src: TFxSingleArray; Base, Stride, Size: Integer; Origin, Count: Integer;
  Anchor, Scale: Double; var Dst: TFxSingleArray);
var
  Block, Tiles, I, C, F, Ix: Integer;
  Offset, At, W, Lo, Hi: Double;
  Cum: array of Double;

  function Integral(X: Double; Ch: Integer): Double;
  var
    Whole: Double;
    Idx: Integer;
    Part: Double;
  begin
    Whole := Floor(X / Size);
    Idx := Floor(X - Whole * Size);
    if Idx > Size - 1 then Idx := Size - 1;
    if Idx < 0 then Idx := 0;
    Part := X - Whole * Size - Idx;
    Integral := Whole * Cum[Size * 4 + Ch] + Cum[Idx * 4 + Ch] +
      Part * (Cum[(Idx + 1) * 4 + Ch] - Cum[Idx * 4 + Ch]);
  end;

begin
  Block := BlockSize(Scale);
  Tiles := Block div GcdInt(Size, Block);
  Offset := Origin - FMod(Anchor, Size * Scale * Tiles);
  if Block = 1 then
  begin
    for I := 0 to Count - 1 do
    begin
      At := PMod((I + Offset) / Scale, Size * Tiles);
      F := Floor(At);
      W := At - F;
      Ix := F mod Size;
      F := (F + 1) mod Size;
      for C := 0 to 3 do
        Dst[I * 4 + C] := Src[Base + Ix * Stride + C] +
          (Src[Base + F * Stride + C] - Src[Base + Ix * Stride + C]) * W;
    end;
    Exit;
  end;
  SetLength(Cum, (Size + 1) * 4);
  for C := 0 to 3 do Cum[C] := 0;
  for I := 0 to Size - 1 do
    for C := 0 to 3 do Cum[(I + 1) * 4 + C] := Cum[I * 4 + C] + Src[Base + I * Stride + C];
  for I := 0 to Count - 1 do
  begin
    At := PMod((I + Offset) / Scale, Size * Tiles);
    F := Floor(At / Block);
    W := At / Block - F;
    for C := 0 to 3 do
    begin
      Lo := (Integral((F + 0.0) * Block + Block, C) - Integral((F + 0.0) * Block, C)) / Block;
      Hi := (Integral((F + 1.0) * Block + Block, C) - Integral((F + 1.0) * Block, C)) / Block;
      Dst[I * 4 + C] := Lo + (Hi - Lo) * W;
    end;
  end;
end;

(* pattern colour and alpha over WR, tiled from (AX, AY) *)
procedure PatternFill(E: TLayerEffect; AX, AY: Double; const WR: TIntRect; out Col, Alpha: TFxSingleArray);
var
  W, H, X, Y, I, PW, PH, IX, IY: Integer;
  Sc, Ca, Sa, U, V, FX, FY, R, G, B, A, PX, PY: Double;
  P: TPixel;
  Pan, Row, Line, Outp: TFxSingleArray;

  procedure Sample(SX, SY: Integer; Wt: Double);
  var
    Q: TPixel;
  begin
    SX := SX mod PW;
    if SX < 0 then Inc(SX, PW);
    SY := SY mod PH;
    if SY < 0 then Inc(SY, PH);
    Q := E.Pattern.Data[SY * PW + SX];
    R := R + Q.R * Wt;
    G := G + Q.G * Wt;
    B := B + Q.B * Wt;
    A := A + Q.A * Wt;
  end;

begin
  W := RectWidth(WR);
  H := RectHeight(WR);
  SetLength(Col, W * H * 3);
  SetLength(Alpha, W * H);
  if (E.Pattern = nil) or (E.Pattern.Width = 0) or (E.Pattern.Height = 0) then
  begin
    for I := 0 to W * H - 1 do
    begin
      Col[I * 3] := 1;
      Col[I * 3 + 1] := 1;
      Col[I * 3 + 2] := 1;
      Alpha[I] := 1;
    end;
    Exit;
  end;
  PW := E.Pattern.Width;
  PH := E.Pattern.Height;
  Sc := E.Scale / 100;
  if Abs(E.PatAngle) < 1e-9 then Sc := Max(Sc, 0.01)
  else Sc := Max(Sc, 1 / Min(PW, PH));
  if Abs(Sc - 1) < 1e-12 then
  begin
    AX := Floor(AX + 0.5);
    AY := Floor(AY + 0.5);
  end;
  if (Abs(Sc - 1) < 1e-12) and (Abs(E.PatAngle) < 1e-9) then
  begin
    for Y := 0 to H - 1 do
      for X := 0 to W - 1 do
      begin
        I := Y * W + X;
        IX := (X + WR.Left - Round(AX)) mod PW;
        if IX < 0 then Inc(IX, PW);
        IY := (Y + WR.Top - Round(AY)) mod PH;
        if IY < 0 then Inc(IY, PH);
        P := E.Pattern.Data[IY * PW + IX];
        Col[I * 3] := P.R / 255;
        Col[I * 3 + 1] := P.G / 255;
        Col[I * 3 + 2] := P.B / 255;
        Alpha[I] := P.A / 255;
      end;
    Exit;
  end;
  if Abs(E.PatAngle) < 1e-9 then
  begin
    (* upright: across, then down; channels kept apart (not premultiplied) *)
    SetLength(Pan, PW * PH * 4);
    for I := 0 to PW * PH - 1 do
    begin
      P := E.Pattern.Data[I];
      Pan[I * 4] := P.R / 255;
      Pan[I * 4 + 1] := P.G / 255;
      Pan[I * 4 + 2] := P.B / 255;
      Pan[I * 4 + 3] := P.A / 255;
    end;
    SetLength(Row, PH * W * 4);
    SetLength(Line, W * 4);
    for IY := 0 to PH - 1 do
    begin
      SampleAxis(Pan, IY * PW * 4, 4, PW, WR.Left, W, AX, Sc, Line);
      Move(Line[0], Row[IY * W * 4], W * 4 * SizeOf(Single));
    end;
    SetLength(Outp, H * 4);
    for X := 0 to W - 1 do
    begin
      SampleAxis(Row, X * 4, W * 4, PH, WR.Top, H, AY, Sc, Outp);
      for Y := 0 to H - 1 do
      begin
        I := Y * W + X;
        Col[I * 3] := EnsureRange(Outp[Y * 4], 0, 1);
        Col[I * 3 + 1] := EnsureRange(Outp[Y * 4 + 1], 0, 1);
        Col[I * 3 + 2] := EnsureRange(Outp[Y * 4 + 2], 0, 1);
        Alpha[I] := EnsureRange(Outp[Y * 4 + 3], 0, 1);
      end;
    end;
    Exit;
  end;
  (* ---- shapestroke ---- a half turn scaled up: the tile resampled on
     its own, then turned (ImgFxStroke) *)
  if FxPatternHalfTurn(E.Pattern, Sc, E.PatAngle, AX, AY, WR, Col, Alpha) then Exit;
  (* ---- end shapestroke ---- *)
  (* ---- pat11 ---- other turns: copies of one turned tile (ImgFxStroke) *)
  if FxPatternTurned(E.Pattern, Sc, E.PatAngle, AX, AY, WR, Col, Alpha) then Exit;
  (* ---- end pat11 ---- *)
  (* rotated: pixel centres into the tile about the anchor (counter-clockwise
     by the angle), bilinear *)
  Ca := Cos(E.PatAngle * Pi / 180);
  Sa := Sin(E.PatAngle * Pi / 180);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
    begin
      I := Y * W + X;
      PX := X + WR.Left + 0.5 - AX;
      PY := Y + WR.Top + 0.5 - AY;
      U := (Ca * PX - Sa * PY) / Sc - 0.5;
      V := (Sa * PX + Ca * PY) / Sc - 0.5;
      IX := Floor(U);
      IY := Floor(V);
      FX := U - IX;
      FY := V - IY;
      R := 0;
      G := 0;
      B := 0;
      A := 0;
      Sample(IX, IY, (1 - FX) * (1 - FY));
      Sample(IX + 1, IY, FX * (1 - FY));
      Sample(IX, IY + 1, (1 - FX) * FY);
      Sample(IX + 1, IY + 1, FX * FY);
      Col[I * 3] := R / 255;
      Col[I * 3 + 1] := G / 255;
      Col[I * 3 + 2] := B / 255;
      Alpha[I] := A / 255;
    end;
end;

(* bevel and emboss: highlight and shadow coverages (shares inside, absolute outside) *)
(* ---- shapeedit ---- the bevel's texture: the height (0..1, times the
   shape) of its pattern's lightness over WR, tiled from (AX, AY) *)
procedure BevelTexture(E: TLayerEffect; const Shape: TFxSingleArray; const WR: TIntRect;
  AX, AY: Double; out T: TFxSingleArray);
var
  P: TLayerEffect;
  Col, Alpha: TFxSingleArray;
  I: Integer;
  L: Double;
begin
  P := TLayerEffect.Create(fxPatternOverlay);
  try
    P.Pattern := E.TexPattern;
    P.Scale := E.TexScale;
    P.PatAngle := 0;
    (* bevel12: the phase moves the texture only when it is linked with
       the layer (photoshop-bevel-subs.psd textureSub, unlinked, phase
       (-3, 5): drawn at the document's origin) *)
    if E.TexLink then PatternFill(P, AX + E.TexPhaseX, AY + E.TexPhaseY, WR, Col, Alpha)
    else PatternFill(P, AX, AY, WR, Col, Alpha);
  finally
    P.Pattern := nil;
    P.Free;
  end;
  SetLength(T, Length(Shape));
  for I := 0 to High(T) do
  begin
    L := (0.299 * Col[I * 3] + 0.587 * Col[I * 3 + 1] + 0.114 * Col[I * 3 + 2]) * Alpha[I];
    if E.TexInvert then L := 1 - L;
    T[I] := L; (* bevel11: the shape weights its slope (BevelCoverage) *)
  end;
end;

function BevelTextured(E: TLayerEffect): Boolean;
begin
  Result := E.UseTexture and (E.TexPattern <> nil) and (E.TexPattern.Width > 0) and
    (E.TexPattern.Height > 0) and (Abs(E.TexDepth) > 1e-9);
end;

(* where the texture starts: the layer's reference point when linked, else
   the document's origin; O may be nil (then the shape's box) *)
procedure BevelTexAnchor(E: TLayerEffect; Fx: TLayerFx; O: TImgObject; const Shape: TFxSingleArray;
  const WR: TIntRect; out AX, AY: Double);
var
  B: TIntRect;
begin
  AX := 0;
  AY := 0;
  if not E.TexLink then Exit;
  if (O <> nil) and (Fx <> nil) and Fx.HasRef then
  begin
    AX := Fx.RefX + O.Left;
    AY := Fx.RefY + O.Top;
  end
  else
  begin
    B := ShapeBounds(Shape, WR);
    AX := B.Left;
    AY := B.Top;
  end;
end;
(* ---- end shapeedit ---- *)

(* ---- bevel12 ---- where the texture's slope counts: on the layer
   (Shape) and, beside it (not for an inner bevel), wherever the bevel
   reaches: its height Ht, before the contour, above zero
   (photoshop-bevel-subs.psd textureSub) *)
procedure BevelTexMask(E: TLayerEffect; const Shape, Ht: TFxSingleArray; W, H: Integer;
  out TxM: TFxSingleArray);
var
  I: Integer;
begin
  TxM := Shape;
  if (E.BevelStyle = 1) or not BevelTextured(E) or (Length(Shape) <> W * H) then Exit;
  SetLength(TxM, W * H);
  for I := 0 to W * H - 1 do
    if (Shape[I] > 0) or (Ht[I] <= 1e-6) then TxM[I] := Shape[I] else TxM[I] := 1;
end;
(* ---- end bevel12 ---- *)

(* ---- stroke15 ---- the chisels' signed distance: the least of the
   distance to an edge pixel plus that pixel's own offset (0.5 - a seen
   from outside, a - 0.5 from inside), not the offset of the nearest edge
   pixel (FxSignedDistance). Fitted on the PhotoCraft Chisel Hard files:
   emboss 0.29 -> 0.01 %, pillow 0.30 -> 0.02 %, inner 0.34 -> 0.11 %,
   outer 0.75 -> 0.42 %, stroke 0.66 -> 0.53 % over 8 levels. The seed is
   carried by raster sweeps each way (8SSEDT-style propagation), twice;
   against a brute-force minimum over every seed within 14 px it differs
   by under 0.05 % of pixels over 8 levels *)
procedure ChiselDistance(const A: TFxSingleArray; W, H: Integer; out D: TFxSingleArray);
const
  FX: array[0..3] of Integer = (-1, -1, 0, 1);
  FY: array[0..3] of Integer = (0, -1, -1, -1);
var
  Side, I, X, Y, K, Pass, N: Integer;
  C, Off: TFxSingleArray;
  Seed: TFxIntArray;
  Inside: Boolean;

  procedure Relax(I2, NX, NY: Integer);
  var
    J, Q: Integer;
    T: Double;
  begin
    if (NX < 0) or (NY < 0) or (NX >= W) or (NY >= H) then Exit;
    J := NY * W + NX;
    Q := Seed[J];
    if (Q < 0) or (Q = Seed[I2]) then Exit;
    T := Sqrt(Sqr((Q mod W) - (I2 mod W)) + Sqr((Q div W) - (I2 div W))) + Off[Q];
    if T < C[I2] then
    begin
      C[I2] := T;
      Seed[I2] := Q;
    end;
  end;

begin
  N := W * H;
  SetLength(D, N);
  SetLength(C, N);
  SetLength(Off, N);
  SetLength(Seed, N);
  for Side := 0 to 1 do
  begin
    Inside := Side = 1;
    for I := 0 to N - 1 do
      if (not Inside and (A[I] > 0)) or (Inside and (A[I] < 1)) then
      begin
        if Inside then Off[I] := A[I] - 0.5 else Off[I] := 0.5 - A[I];
        C[I] := Off[I];
        Seed[I] := I;
      end
      else
      begin
        Off[I] := 0;
        C[I] := BigDist;
        Seed[I] := -1;
      end;
    for Pass := 0 to 1 do
    begin
      for Y := 0 to H - 1 do
      begin
        for X := 0 to W - 1 do
          for K := 0 to 3 do Relax(Y * W + X, X + FX[K], Y + FY[K]);
        for X := W - 2 downto 0 do Relax(Y * W + X, X + 1, Y);
      end;
      for Y := H - 1 downto 0 do
      begin
        for X := W - 1 downto 0 do
          for K := 0 to 3 do Relax(Y * W + X, X - FX[K], Y - FY[K]);
        for X := 1 to W - 1 do Relax(Y * W + X, X - 1, Y);
      end;
    end;
    for I := 0 to N - 1 do
      if Inside and (A[I] >= 1) then D[I] := -C[I]
      else if not Inside and (A[I] <= 0) then D[I] := C[I];
  end;
  for I := 0 to N - 1 do
    if (A[I] > 0) and (A[I] < 1) then D[I] := 0.5 - A[I];
end;
(* ---- end stroke15 ---- *)

(* ---- fx16 ---- whether a stroke emboss's first enabled stroke is
   centred on the edge *)
function FxStrokeEmbossCentred(Fx: TLayerFx): Boolean;
var
  J: Integer;
begin
  Result := False;
  for J := 0 to Fx.Count - 1 do
    if (Fx[J].Kind = fxStroke) and Fx[J].Enabled and (Fx[J].Size > 0) then
    begin
      Result := Fx[J].Position = 2;
      Exit;
    end;
end;
(* ---- end fx16 ---- *)

procedure BevelCoverage(Doc: TImgDocument; E: TLayerEffect; S: Double; const Shape: TFxSingleArray;
  W, H: Integer; out HiCov, ShCov: TFxSingleArray; const WR: TIntRect; TexAX, TexAY: Double;
  out OutHi, OutSh: TFxSingleArray; StyleOverride: Integer = -1); (* fxbevel: OutHi, OutSh; fx16: StyleOverride *)
var
  St: Integer; (* fx16: the style whose surface is lit *)
  D, Ht, Tx: TFxSingleArray;
  Ht0: TFxSingleArray; (* bevel11 *)
  TxM: TFxSingleArray; (* bevel12 *)
  Bin: TFxSingleArray; (* stroke15 *)
  I: Integer;
  Size, K, TK: Double;
begin
  St := E.BevelStyle;
  if StyleOverride >= 0 then St := StyleOverride; (* fx16 *)
  Size := Max(E.Size * S, 1);
  (* ---- fxbevel ---- Smooth: Photoshop's blurred alpha (ImgFxBevel) *)
  if E.Technique = 0 then
  begin
    FxBevelSmoothHeight(Shape, W, H, St, Size, E.Depth, E.Up, Ht, K);
    BevelTexMask(E, Shape, Ht, W, H, TxM); (* bevel12 *)
    if E.UseShape then FxBevelShapeContour(Ht, W * H, St, E.Range, E.Contour, E.AntiAlias); (* bevel11 *)
    if E.UseShape and E.AntiAlias then FxBevelContourAA(Ht, W, H); (* bevel13 *)
  end
  else
  (* ---- end fxbevel ---- *)
  (* ---- bevel11 ---- the chisels: the same height from the exact
     distance (ImgFxBevel.FxBevelChiselHeight) *)
  begin
    (* ---- stroke15 ---- Chisel Soft ("a modified distance measurement"):
       the same distance from the layer's alpha thresholded at a half, so
       its slopes carry the pixel staircase as streaks on curves
       (PhotoCraft chisel-soft files: 1.8 - 2.7 % -> 0.3 - 0.7 % over 8
       levels; thresholds 0.502, partial pixels kept as 0.5 - a, constant
       or quantised seed offsets, rounded distances, 3-4 / 5-7-11 / 3x3 /
       5x5 chamfers, city-block and chessboard were all worse) *)
    if E.Technique = 2 then
    begin
      SetLength(Bin, W * H);
      for I := 0 to W * H - 1 do
        if Shape[I] >= 0.5 then Bin[I] := 1 else Bin[I] := 0;
      ChiselDistance(Bin, W, H, D);
    end
    else
      ChiselDistance(Shape, W, H, D);
    (* ---- end stroke15 ---- *)
    FxBevelChiselHeight(D, W * H, St, E.Technique, Size, E.Depth, E.Up, Ht, K);
    BevelTexMask(E, Shape, Ht, W, H, TxM); (* bevel12 *)
    if E.UseShape then FxBevelShapeContour(Ht, W * H, St, E.Range, E.Contour, E.AntiAlias);
    if E.UseShape and E.AntiAlias then FxBevelContourAA(Ht, W, H); (* bevel13 *)
  end; (* fxbevel *)
  (* ---- bevel11 ---- softened (the unsoftened height kept, see below) *)
  Ht0 := nil;
  if E.Soften > 0 then
  begin
    if St <> 1 then Ht0 := Copy(Ht, 0, W * H);
  end;
  (* ---- end bevel11 ---- *)
  (* ---- shapeedit ---- the texture: its own relief, TexDepth % of 4 px *)
  Tx := nil;
  TK := 0;
  if BevelTextured(E) and (Length(Shape) = W * H) and (RectWidth(WR) = W) and (RectHeight(WR) = H) then
  begin
    BevelTexture(E, Shape, WR, TexAX, TexAY, Tx);
    TK := -4 * E.TexDepth / 100; (* bevel11: light parts of the pattern sink (Photoshop) *)
    if not E.Up then TK := -TK;
  end;
  (* ---- end shapeedit ---- *)
  (* ---- fxbevel ---- Photoshop's lighting (ImgFxBevel); OutHi / OutSh go
     beside the layer: the same, but for a smooth pillow emboss, lit turned
     over (the chisels' profile already turns over) *)
  (* ---- bevel11 ---- the texture's slope only on the layer (its edge
     makes no step); the chisels lit as the smooth bevel *)
  FxBevelLightTexAA(Ht, Tx, TxM, W, H, K, TK, E.EffAngle(Doc), E.EffAltitude(Doc), E.Gloss,
    E.GlossAA, E.UseShape or (E.Technique <> 0), True, False, HiCov, ShCov); (* bevel12: TxM, GlossAA, normals *)
  if St = 3 then (* every technique *)
    FxBevelLightTexAA(Ht, Tx, TxM, W, H, K, TK, E.EffAngle(Doc), E.EffAltitude(Doc), E.Gloss,
      E.GlossAA, E.UseShape or (E.Technique <> 0), True, True, OutHi, OutSh)
  else
  begin
    OutHi := HiCov;
    OutSh := ShCov;
  end;
  (* ---- end fxbevel ---- *)
  (* ---- fx16 ---- a smooth pillow emboss's outer half ends half the
     size from the edge (ImgFxBevel.FxPillowOuterCut) *)
  if (St = 3) and (E.Technique = 0) then FxPillowOuterCut(Shape, W, H, Size / 2, OutHi, OutSh);
  (* ---- end fx16 ---- *)
  (* ---- bevel13 ---- Soften blurs the finished signed shading (a
     pillow's two sides mixed by the layer's alpha first) *)
  if E.Soften > 0 then
  begin
    if St = 3 then
    begin
      for I := 0 to W * H - 1 do
      begin
        HiCov[I] := Shape[I] * HiCov[I] + (1 - Shape[I]) * OutHi[I];
        ShCov[I] := Shape[I] * ShCov[I] + (1 - Shape[I]) * OutSh[I];
      end;
    end;
    FxBevelSoftenShading(HiCov, ShCov, W, H, E.Soften * S);
    OutHi := HiCov;
    OutSh := ShCov;
  end;
  (* ---- bevel11 ---- with a gloss contour, beside the layer the softened
     bevel ends where the unsoftened one does (fitted on two files) *)
  if (Length(Ht0) = W * H) and not FxContourIsLinear(E.Gloss) then
  begin
    if St <> 3 then
    begin
      OutHi := Copy(HiCov, 0, W * H);
      OutSh := Copy(ShCov, 0, W * H);
    end;
    for I := 0 to W * H - 1 do
      if (Shape[I] < 1) and (Ht0[I] <= 1e-6) then
      begin
        OutHi[I] := 0;
        OutSh[I] := 0;
      end;
  end;
end;

(* what is left of a shadow or glow under a layer that knocks it out: the
   layer composites over it by Shape * Paint (fill times opacity) and the
   backdrop shows 1 - Shape of it, Cut (a stroke's outside band) knocked out
   beside *)
procedure Knock(var Cov: TFxSingleArray; const Shape: TFxSingleArray; Paint: Double;
  const Cut: TFxSingleArray);
var
  I: Integer;
  Rem, Sil: Double;
begin
  for I := 0 to High(Cov) do
  begin
    Rem := 1 - Shape[I] * Paint;
    Sil := Shape[I];
    if Length(Cut) > 0 then Sil := Min(Sil + Cut[I], 1);
    if Rem > 1e-6 then Cov[I] := Cov[I] * Min((1 - Sil) / Rem, 1)
    else Cov[I] := 0;
  end;
end;

procedure FxRenderCoverage(Doc: TImgDocument; Fx: TLayerFx; E: TLayerEffect;
  const Shape: TFxSingleArray; const WR: TIntRect; out Cov: TFxSingleArray;
  Paint: Double; const Cut: TFxSingleArray);
var
  W, H, I: Integer;
  S, DX, DY, Gain: Double;
  Ins, HiC, ShC: TFxSingleArray;
  OHi, OSh: TFxSingleArray; (* fxbevel *)
begin
  W := RectWidth(WR);
  H := RectHeight(WR);
  S := Fx.ScaleFx / 100;
  Gain := 100 / EnsureRange(E.Range, 1, 100);
  case E.Kind of
    fxDropShadow:
      begin
        ShadowOffset(E.Distance * S, E.EffAngle(Doc), DX, DY);
        (* ---- fxedge ---- a drop shadow moves by whole pixels (Photoshop) *)
        DX := FxEdgeWhole(DX);
        DY := FxEdgeWhole(DY);
        (* ---- end fxedge ---- *)
        if E.AntiAlias and not FxContourIsLinear(E.Contour) then (* bevel13: anti-aliased contour *)
        begin
          FxOuterCoverage(Shape, W, H, E.Size * S, E.Spread, DX, DY, FxLinearContour, 1, Cov);
          FxContourPlaneAA(Cov, W, H, E.Contour);
        end
        else
        FxOuterCoverage(Shape, W, H, E.Size * S, E.Spread, DX, DY, E.Contour, 1, Cov); (* fxedge *)
        if E.Knockout then Knock(Cov, Shape, Paint, Cut);
      end;
    fxInnerShadow:
      begin
        ShadowOffset(E.Distance * S, E.EffAngle(Doc), DX, DY);
        FxGlowInnerShadow(Shape, W, H, E.Size * S, E.Spread, DX, DY, E.Contour, E.AntiAlias, Cov); (* fxglow *)
      end;
    fxOuterGlow:
      begin
        if E.AntiAlias and not FxContourIsLinear(E.Contour) then (* bevel13: anti-aliased contour *)
        begin
          if E.Technique = 1 then FxPreciseOuter(Shape, W, H, E.Size * S, E.Spread, Gain, FxLinearContour, Cov)
          else FxOuterCoverage(Shape, W, H, E.Size * S, E.Spread, 0, 0, FxLinearContour, Gain, Cov);
          FxContourPlaneAA(Cov, W, H, E.Contour);
        end
        else
        if E.Technique = 1 then FxPreciseOuter(Shape, W, H, E.Size * S, E.Spread, Gain, E.Contour, Cov) (* fxedge *)
        else FxOuterCoverage(Shape, W, H, E.Size * S, E.Spread, 0, 0, E.Contour, Gain, Cov); (* fxedge *)
        Knock(Cov, Shape, Paint, Cut);
      end;
    fxInnerGlow:
      begin
        (* ---- fxglow ---- *)
        FxGlowInner(Shape, W, H, E.Size * S, E.Spread, Gain, E.Contour, E.AntiAlias,
          E.Technique = 1, E.Source = 1, Cov);
        (* ---- end fxglow ---- *)
      end;
    fxSatin: (* ---- fxglow ---- *)
      begin
        ShadowOffset(E.Distance * S, E.Angle, DX, DY);
        FxGlowSatin(Shape, W, H, E.Size * S, DX, DY, E.Contour, E.AntiAlias, E.Invert, Cov);
      end; (* ---- end fxglow ---- *)
    fxBevel:
      begin
        BevelTexAnchor(E, Fx, nil, Shape, WR, DX, DY); (* shapeedit *)
        BevelCoverage(Doc, E, S, Shape, W, H, HiC, ShC, WR, DX, DY, OHi, OSh); (* fxbevel: OHi, OSh *)
        SetLength(Cov, W * H);
        for I := 0 to W * H - 1 do
          if Shape[I] > 0 then Cov[I] := HiC[I] - ShC[I] else Cov[I] := OHi[I] - OSh[I]; (* fxbevel *)
      end;
    fxStroke:
      StrokeBand(Shape, W, H, E.Size * S, E.Position, Cov, Ins);
  else
    SetLength(Cov, W * H);
    for I := 0 to W * H - 1 do Cov[I] := 1;
  end;
end;

{ ---- building the layers of one object ---- }

function NewLayer(Outer: Boolean; Mode: TBlendMode; Opacity: Double; const Color: TPixel): TFxLayer;
begin
  Result := TFxLayer.Create;
  Result.Outer := Outer;
  Result.Mode := Mode;
  Result.Opacity := EnsureRange(Opacity / 100, 0, 1);
  Result.Solid := True;
  Result.Color := Color;
end;

(* an inner coverage is a share of the shape: divide a pixel coverage by it *)
procedure ToShare(var Cov: TFxSingleArray; const Shape: TFxSingleArray);
var
  I: Integer;
begin
  for I := 0 to High(Cov) do
    if Shape[I] > 0 then Cov[I] := EnsureRange(Cov[I] / Shape[I], 0, 1) else Cov[I] := 0;
end;

procedure PaintOf(E: TLayerEffect; Fx: TLayerFx; O: TImgObject; Doc: TImgDocument;
  Rd: TFxRender; L: TFxLayer; var Cov: TFxSingleArray);
var
  Col, Alpha: TFxSingleArray;
  Box: TIntRect;
  I: Integer;
  AX, AY: Double;
  Shape: TFxSingleArray;
  WR: TIntRect;
  FB: TFxGradBox; (* fx16 *)
  Gr: Double; (* fx16 *)
begin
  Shape := Rd.Shape;
  WR := Rd.WR;
  if E.FillType = 1 then
  begin
    if E.Align then Box := ShapeBounds(Shape, WR)
    else Box := IntRect(0, 0, Doc.Width, Doc.Height);
    (* ---- pat13 ---- the box of the pixels at least half covered *)
    if E.Align then Box := FxHalfBounds(Shape, WR, Box);
    (* ---- end pat13 ---- *)
    (* ---- vecstroke ---- a shape's box is its path's, out to whole pixels *)
    (* ---- fxbevel ---- both sides floored (Photoshop: effects/shape-fx2,
       a path from 0.92 to 29.61 makes the box 0..29) *)
    if E.Align and (Rd.Vec <> nil) then
      Box := IntRect(Floor(Rd.VX0 + 1e-4), Floor(Rd.VY0 + 1e-4),
        Floor(Rd.VX1 + 1e-4), Floor(Rd.VY1 + 1e-4));
    (* ---- end fxbevel ---- *)
    (* ---- end vecstroke ---- *)
    (* ---- fx16 ---- the gradient's line from the path's own box *)
    FB.Use := E.Align and (Rd.Vec <> nil) and (Rd.VX1 > Rd.VX0) and (Rd.VY1 > Rd.VY0);
    FB.X0 := Rd.VX0;
    FB.Y0 := Rd.VY0;
    FB.X1 := Rd.VX1;
    FB.Y1 := Rd.VY1;
    (* ---- end fx16 ---- *)
    if RectIsEmpty(Box) then Box := WR;
    if E.Kind = fxStroke then
    begin
      (* the stroke's ramp spans the stroke's own box *)
      if E.Position = 0 then
        Box := IntRect(Box.Left - Round(E.Size), Box.Top - Round(E.Size), Box.Right + Round(E.Size), Box.Bottom + Round(E.Size))
      else if E.Position = 2 then
        Box := IntRect(Box.Left - Round(E.Size / 2), Box.Top - Round(E.Size / 2),
          Box.Right + Round(E.Size / 2), Box.Bottom + Round(E.Size / 2));
      (* ---- fx16 ---- *)
      Gr := 0;
      if E.Position = 0 then Gr := Round(E.Size)
      else if E.Position = 2 then Gr := Round(E.Size / 2);
      FB.X0 := FB.X0 - Gr;
      FB.Y0 := FB.Y0 - Gr;
      FB.X1 := FB.X1 + Gr;
      FB.Y1 := FB.Y1 + Gr;
      (* ---- end fx16 ---- *)
    end;
    GradientFillB(E, Box, WR, FB, Col, Alpha); (* fx16 *)
  end
  else if E.FillType = 2 then
  begin
    AX := 0;
    AY := 0;
    if E.Link then
    begin
      if Fx.HasRef then
      begin
        AX := Fx.RefX + O.Left;
        AY := Fx.RefY + O.Top;
      end
      else
      begin
        (* no reference point: the layer's box (a stroke: its own box) *)
        Box := ShapeBounds(Shape, WR);
        AX := Box.Left;
        AY := Box.Top;
        if (E.Kind = fxStroke) and (E.Position <> 1) then
        begin
          AX := AX - Ceil(E.Size);
          AY := AY - Ceil(E.Size);
        end;
      end;
    end;
    AX := AX + E.PhaseX;
    AY := AY + E.PhaseY;
    PatternFill(E, AX, AY, WR, Col, Alpha);
  end
  else
    Exit;
  L.Solid := False;
  L.Col := Col;
  for I := 0 to High(Cov) do Cov[I] := Cov[I] * Alpha[I];
end;

(* the outside bands of the strokes *)
function StrokeCut(Fx: TLayerFx; Rd: TFxRender; S: Double): TFxSingleArray;
var
  J, I: Integer;
  E: TLayerEffect;
  Cov, Ins: TFxSingleArray;
begin
  Result := nil;
  for J := 0 to Fx.Count - 1 do
  begin
    E := Fx[J];
    if (E.Kind <> fxStroke) or not E.Enabled or (E.Position = 1) or (E.Size <= 0) then Continue;
    if Length(Rd.VecD) > 0 then (* vecstroke *)
      StrokeBandD(Rd.VecD, Length(Rd.VecD), E.Size * S, E.Position, Cov, Ins)
    else
      StrokeBand(Rd.Shape, RectWidth(Rd.WR), RectHeight(Rd.WR), E.Size * S, E.Position, Cov, Ins);
    if Result = nil then
    begin
      SetLength(Result, Length(Cov));
      for I := 0 to High(Cov) do Result[I] := 0;
    end;
    for I := 0 to High(Cov) do Result[I] := Max(Result[I], Cov[I] - Ins[I]);
  end;
end;

(* ---- bevel13 ---- the band a stroke emboss shades: the enabled
   strokes' bands (union) beside the layer (BOut, a share of what the
   layer leaves of the pixel) and on it (BIn, a share of the layer's
   pixel); False when no stroke is on (Photoshop then draws nothing) *)
function StrokeEmbossBand(Fx: TLayerFx; Rd: TFxRender; S: Double; out BOut, BIn: TFxSingleArray): Boolean;
var
  J, I, N: Integer;
  E: TLayerEffect;
  Cov, Ins: TFxSingleArray;
  V: Double;
begin
  Result := False;
  BOut := nil;
  BIn := nil;
  N := RectWidth(Rd.WR) * RectHeight(Rd.WR);
  for J := 0 to Fx.Count - 1 do
  begin
    E := Fx[J];
    if (E.Kind <> fxStroke) or not E.Enabled or (E.Size <= 0) then Continue;
    if Length(Rd.VecD) > 0 then
      StrokeBandD(Rd.VecD, Length(Rd.VecD), E.Size * S, E.Position, Cov, Ins)
    else
      StrokeBand(Rd.Shape, RectWidth(Rd.WR), RectHeight(Rd.WR), E.Size * S, E.Position, Cov, Ins);
    if (Length(Cov) <> N) or (Length(Ins) <> N) then Continue;
    if not Result then
    begin
      Result := True;
      SetLength(BOut, N);
      SetLength(BIn, N);
      for I := 0 to N - 1 do
      begin
        BOut[I] := 0;
        BIn[I] := 0;
      end;
    end;
    for I := 0 to N - 1 do
    begin
      if Rd.Shape[I] < 1 then V := EnsureRange((Cov[I] - Ins[I]) / (1 - Rd.Shape[I]), 0, 1) else V := 0;
      BOut[I] := Max(BOut[I], V);
      if Rd.Shape[I] > 0 then V := EnsureRange(Ins[I] / Rd.Shape[I], 0, 1) else V := 0;
      BIn[I] := Max(BIn[I], V);
    end;
  end;
end;
(* ---- end bevel13 ---- *)

(* ---- fx16 ---- a stroke emboss beside the layer shades the outside
   stroke's own colour, which then meets the backdrop by the stroke's
   coverage (PhotoCraft bevel-stroke-* files: on the stroke's
   anti-aliased rim the highlight keeps its full strength on the stroke's
   colour, where a shading laid over the pixel by the band's share fades
   it). OHi / OSh (already times KD) are folded into the colour of the
   outside stroke layer and cleared there *)
procedure FxShadeColour(Mode: TBlendMode; const C: TPixel; W: Double; var R, G, B: Double);
var
  ER, EG, EB: Double;
  Bk, Sr, Bl: TBlendRGB;
begin
  if W <= 0 then Exit;
  ER := C.R / 255;
  EG := C.G / 255;
  EB := C.B / 255;
  FxNeutralMix(Mode, ER, EG, EB, W);
  if W > 1 then W := 1;
  Bk.R := R; Bk.G := G; Bk.B := B;
  Sr.R := ER; Sr.G := EG; Sr.B := EB;
  BlendRGBF(Mode, Bk, Sr, Bl);
  R := R + (Bl.R - R) * W;
  G := G + (Bl.G - G) * W;
  B := B + (Bl.B - B) * W;
end;

procedure StrokeEmbossFold(E: TLayerEffect; Rd: TFxRender; N: Integer; var OHi, OSh: TFxSingleArray;
  const KD: TFxSingleArray);
var
  K, I, Found: Integer;
  L, St: TFxLayer;
  R, G, B, Sh, Hi: Double;
begin
  St := nil;
  Found := 0;
  for K := 0 to Rd.Layers.Count - 1 do
  begin
    L := TFxLayer(Rd.Layers[K]);
    if L.Outer and L.Band then
    begin
      St := L;
      Inc(Found);
    end;
  end;
  if (Found <> 1) or (Length(St.Cov) <> N) then Exit;
  if St.Solid then
  begin
    SetLength(St.Col, N * 3);
    for I := 0 to N - 1 do
    begin
      St.Col[I * 3] := St.Color.R / 255;
      St.Col[I * 3 + 1] := St.Color.G / 255;
      St.Col[I * 3 + 2] := St.Color.B / 255;
    end;
    St.Solid := False;
  end;
  if Length(St.Col) <> N * 3 then Exit;
  for I := 0 to N - 1 do
  begin
    if (Rd.Shape[I] >= 1) or (St.Cov[I] <= 0) or (KD[I] <= 0) then Continue;
    Sh := OSh[I] / KD[I] * E.ShOpacity / 100;
    Hi := OHi[I] / KD[I] * E.HiOpacity / 100;
    R := St.Col[I * 3];
    G := St.Col[I * 3 + 1];
    B := St.Col[I * 3 + 2];
    FxShadeColour(E.ShMode, E.ShColor, Sh, R, G, B);
    FxShadeColour(E.HiMode, E.HiColor, Hi, R, G, B);
    St.Col[I * 3] := R;
    St.Col[I * 3 + 1] := G;
    St.Col[I * 3 + 2] := B;
    OHi[I] := 0;
    OSh[I] := 0;
  end;
end;
(* ---- end fx16 ---- *)

(* ---- fxglow ---- a gradient glow's colour and alpha: the strength
   through the range and the contour picks the gradient's position, the
   fade of its outer end comes from the plain coverage, the layer knocks
   out the alpha (not the position) *)
procedure GradientGlow(Doc: TImgDocument; Fx: TLayerFx; E: TLayerEffect; Rd: TFxRender;
  const Cut: TFxSingleArray; out Cov, Col: TFxSingleArray);
var
  W, H, I: Integer;
  S, Gain, V: Double;
  Raw: TFxSingleArray;
  Lin: TFxContour;
begin
  W := RectWidth(Rd.WR);
  H := RectHeight(Rd.WR);
  S := Fx.ScaleFx / 100;
  Gain := 100 / EnsureRange(E.Range, 1, 100);
  Lin.Name := '';
  Lin.Pts := nil;
  if E.Kind = fxOuterGlow then
  begin
    if E.Technique = 1 then FxPreciseOuter(Rd.Shape, W, H, E.Size * S, E.Spread, 1, Lin, Raw)
    else FxOuterCoverage(Rd.Shape, W, H, E.Size * S, E.Spread, 0, 0, Lin, 1, Raw);
  end
  else
    FxGlowInner(Rd.Shape, W, H, E.Size * S, E.Spread, 1, Lin, E.AntiAlias, E.Technique = 1, False, Raw);
  SetLength(Cov, W * H);
  for I := 0 to W * H - 1 do
  begin
    V := EnsureRange(Raw[I] * Gain, 0, 1);
    if (E.Kind = fxInnerGlow) and (E.Source = 1) then V := 1 - V;
    Cov[I] := FxGlowContour(E.Contour, E.AntiAlias, V);
  end;
  if (E.Kind = fxInnerGlow) and (E.Source = 1) then Raw := nil;
  (* ---- pat13 ---- the alpha's fade-in ramp (ImgFxGlow) *)
  FxGlowGradientMap(E.Gradient, Cov, Raw, W, H, E.Jitter, 0, Col, Sqr(E.Size * S) / 100);
  (* ---- end pat13 ---- *)
  if E.Kind = fxOuterGlow then Knock(Cov, Rd.Shape, Rd.Paint, Cut);
end;
(* ---- end fxglow ---- *)

(* ---- shapestroke ---- an enabled effect of the kind *)
function FxKindOn(Fx: TLayerFx; K: TFxKind): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to Fx.Count - 1 do
    if (Fx[I].Kind = K) and Fx[I].Enabled then Result := True;
end;
(* ---- end shapestroke ---- *)

procedure BuildLayers(Doc: TImgDocument; O: TImgObject; Fx: TLayerFx; Rd: TFxRender);
var
  W, H, I, J, Pass: Integer;
  E: TLayerEffect;
  L, L2: TFxLayer;
  Cov, Ins, HiC, ShC, Out_: TFxSingleArray;
  S: Double;
  Order: array of TFxKind;
  K: TFxKind;
  Outer: Boolean;
  Cut: TFxSingleArray;
  CutDone: Boolean;
  OwnDone: Boolean; OwnCov, OwnCol: TFxSingleArray; (* vecshape *)
  TAX, TAY: Double; (* shapeedit *)
  OHi, OSh: TFxSingleArray; (* fxbevel *)
  KD, KCut: TFxSingleArray; (* shapestroke *)
begin
  Cut := nil;
  CutDone := False;
  W := RectWidth(Rd.WR);
  H := RectHeight(Rd.WR);
  S := Fx.ScaleFx / 100;
  (* bottom to top *)
  SetLength(Order, 10);
  for I := 0 to 9 do Order[I] := FxPanelOrder[9 - I];
  OwnDone := False; (* vecshape *)
  for Pass := 0 to 9 do
  begin
    K := Order[Pass];
    (* ---- vecshape ---- the shape's own stroke, over the overlays below *)
    if not OwnDone and (Pass > 0) and (Order[Pass - 1] = fxColorOverlay) then
    begin
      OwnDone := True;
      if Assigned(FxOwnStrokeHook) and FxOwnStrokeHook(O, Rd.WR, Rd.Shape, OwnCov, OwnCol) then
      begin
        L := NewLayer(False, bmNormal, 100, MakePixel(0, 0, 0, 255));
        L.Solid := False;
        L.Col := OwnCol;
        L.Cov := OwnCov;
        L.Fold := Fx.BlendInterior; (* comp12 *)
        Rd.Layers.Add(L);
      end;
    end;
    (* ---- end vecshape ---- *)
    (* the first of a kind in the list is the top one *)
    for J := Fx.Count - 1 downto 0 do
    begin
      E := Fx[J];
      if (E.Kind <> K) or not E.Enabled then Continue;
      if (E.Opacity <= 0) and not (K = fxBevel) and
        not ((K = fxStroke) and (E.Position in [1, 2])) (* comp13: a 0 % inside stroke still cuts *) then Continue;
      case K of
        fxDropShadow, fxOuterGlow, fxInnerShadow, fxInnerGlow, fxSatin:
          begin
            if (K in [fxDropShadow, fxOuterGlow]) and not CutDone then
            begin
              CutDone := True;
              Cut := StrokeCut(Fx, Rd, S);
            end;
            FxRenderCoverage(Doc, Fx, E, Rd.Shape, Rd.WR, Cov, Rd.Paint, Cut);
            Outer := K in [fxDropShadow, fxOuterGlow];
            L := NewLayer(Outer, E.Mode, E.Opacity, E.Color);
            L.Soft := Outer and FxEdgeSoftMode(E.Mode); (* fxedge *)
            (* ---- fxglow ---- inside, the special modes mix towards their
               neutral colour as the bevel's do *)
            L.Neutral := not Outer;
            (* ---- end fxglow ---- *)
            if (K in [fxOuterGlow, fxInnerGlow]) and E.UseGradient and (Length(E.Gradient.Stops) > 0) then
            begin
              (* ---- fxglow ---- a gradient glow: the colour follows the
                 falloff (ImgFxGlow) *)
              GradientGlow(Doc, Fx, E, Rd, Cut, Cov, L.Col);
              L.Solid := False;
              (* ---- end fxglow ---- *)
            end;
            L.Cov := Cov;
            L.OverClips := K = fxInnerShadow; (* comp12 *)
            (* ---- comp12 ---- *)
            L.Fold := Fx.BlendInterior and (K in [fxInnerGlow, fxSatin]);
            if L.Fold then Rd.HasFold := True;
            (* ---- end comp12 ---- *)
            Rd.Layers.Add(L);
          end;
        fxColorOverlay, fxGradientOverlay, fxPatternOverlay:
          begin
            SetLength(Cov, W * H);
            for I := 0 to W * H - 1 do
              if Rd.Shape[I] > 0 then Cov[I] := 1 else Cov[I] := 0;
            L := NewLayer(False, E.Mode, E.Opacity, E.Color);
            if K = fxGradientOverlay then E.FillType := 1
            else if K = fxPatternOverlay then E.FillType := 2
            else E.FillType := 0;
            PaintOf(E, Fx, O, Doc, Rd, L, Cov);
            L.Cov := Cov;
            (* ---- comp12 ---- *)
            L.Fold := Fx.BlendInterior;
            if L.Fold then Rd.HasFold := True;
            (* ---- end comp12 ---- *)
            Rd.Layers.Add(L);
          end;
        fxStroke:
          (* ---- shapestroke ---- an inside or centred stroke replaces the
             object under it (ImgFxStroke). An opaque Normal inside stroke
             of a raster shape gives the same drawn over the object, which
             keeps the interior in floating point. *)
          if ((E.Position = 2) or ((E.Position = 1) and ((E.Opacity < 100) or (E.Mode <> bmNormal) or
            (Length(Rd.VecD) > 0)))) and
            not FxKindOn(Fx, fxBevel) then
          begin
            if Length(Rd.VecD) > 0 then KD := Rd.VecD
            else FxStrokeDistance(Rd.Shape, W, H, KD);
            FxStrokeKnock(KD, W * H, E.Size * S, E.Position, Cov, KCut);
            L := NewLayer(True, E.Mode, E.Opacity, E.Color);
            L.Band := True;
            PaintOf(E, Fx, O, Doc, Rd, L, Cov);
            L2 := NewLayer(False, bmNormal, 100, E.Color);
            L2.Cut := True;
            if not L.Solid then PaintOf(E, Fx, O, Doc, Rd, L2, KCut);
            FxStrokeKnockBand(Cov, KCut, Rd.Shape);
            L.Cov := Cov;
            L2.Cov := KCut;
            Rd.Layers.Add(L);
            Rd.Layers.Add(L2);
          end
          else
          (* ---- end shapestroke ---- *)
          begin
            (* ---- vecstroke ---- a shape's stroke follows its path; its
               inside is a share of the pixel, not of the shape's pixels *)
            if Length(Rd.VecD) > 0 then
              StrokeBandD(Rd.VecD, W * H, E.Size * S, E.Position, Cov, Ins)
            else
              StrokeBand(Rd.Shape, W, H, E.Size * S, E.Position, Cov, Ins);
            SetLength(Out_, W * H);
            for I := 0 to W * H - 1 do Out_[I] := Cov[I] - Ins[I];
            if Length(Rd.VecD) = 0 then ToShare(Ins, Rd.Shape);
            (* ---- end vecstroke ---- *)
            (* outside part *)
            L := NewLayer(True, E.Mode, E.Opacity, E.Color);
            L.Band := True;
            PaintOf(E, Fx, O, Doc, Rd, L, Out_);
            L.Cov := Out_;
            (* inside part *)
            L2 := NewLayer(False, E.Mode, E.Opacity, E.Color);
            L2.Solid := L.Solid;
            L2.Col := L.Col;
            if not L.Solid then
            begin
              (* the paint's alpha was folded into Out_; fold it into Ins too *)
              PaintOf(E, Fx, O, Doc, Rd, L2, Ins);
            end;
            L2.Cov := Ins;
            (* ---- vecstroke ---- *)
            L2.AbsCov := Length(Rd.VecD) > 0;
            if L2.AbsCov then Rd.HasAbs := True;
            (* ---- end vecstroke ---- *)
            Rd.Layers.Add(L);
            Rd.Layers.Add(L2);
          end;
        fxBevel:
          begin
            BevelTexAnchor(E, Fx, O, Rd.Shape, Rd.WR, TAX, TAY); (* shapeedit *)
            (* ---- fx16 ---- a stroke emboss over a centred stroke lights
               the emboss's surface (half the size each side of the edge) *)
            if (E.BevelStyle = 4) and FxStrokeEmbossCentred(Fx) then
              BevelCoverage(Doc, E, S, Rd.Shape, W, H, HiC, ShC, Rd.WR, TAX, TAY, OHi, OSh, 2)
            else
            (* ---- end fx16 ---- *)
            BevelCoverage(Doc, E, S, Rd.Shape, W, H, HiC, ShC, Rd.WR, TAX, TAY, OHi, OSh); (* fxbevel *)
            (* ---- bevel13 ---- a stroke emboss: the layer's own bevel
               surface, shaded only across the strokes' band *)
            if E.BevelStyle = 4 then
            begin
              if not StrokeEmbossBand(Fx, Rd, S, KD, KCut) then Continue;
              OHi := Copy(OHi, 0, W * H);
              OSh := Copy(OSh, 0, W * H);
              HiC := Copy(HiC, 0, W * H);
              ShC := Copy(ShC, 0, W * H);
              for I := 0 to W * H - 1 do
              begin
                OHi[I] := OHi[I] * KD[I];
                OSh[I] := OSh[I] * KD[I];
                HiC[I] := HiC[I] * KCut[I];
                ShC[I] := ShC[I] * KCut[I];
              end;
              StrokeEmbossFold(E, Rd, W * H, OHi, OSh, KD); (* fx16 *)
            end;
            (* ---- end bevel13 ---- *)
            (* the outside of the bevel goes on the backdrop *)
            if E.BevelStyle <> 1 then
            begin
              SetLength(Out_, W * H);
              (* ---- fxbevel ---- in full beside the layer: its edge's own
                 alpha already lets the backdrop show by 1 - alpha *)
              for I := 0 to W * H - 1 do
                if Rd.Shape[I] < 1 then Out_[I] := OSh[I] else Out_[I] := 0;
              (* ---- end fxbevel ---- *)
              L := NewLayer(True, E.ShMode, E.ShOpacity, E.ShColor);
              L.Cov := Out_;
              L.Neutral := True; (* fxbevel *)
              Rd.Layers.Add(L);
              SetLength(Out_, W * H);
              (* ---- fxbevel ---- in full beside the layer: its edge's own
                 alpha already lets the backdrop show by 1 - alpha *)
              for I := 0 to W * H - 1 do
                if Rd.Shape[I] < 1 then Out_[I] := OHi[I] else Out_[I] := 0;
              (* ---- end fxbevel ---- *)
              L := NewLayer(True, E.HiMode, E.HiOpacity, E.HiColor);
              L.Cov := Out_;
              L.Neutral := True; (* fxbevel *)
              Rd.Layers.Add(L);
            end;
            if E.BevelStyle <> 0 then
            begin
              L := NewLayer(False, E.ShMode, E.ShOpacity, E.ShColor);
              L.Cov := Copy(ShC, 0, Length(ShC));
              L.Neutral := True; (* fxbevel *)
              Rd.Layers.Add(L);
              L := NewLayer(False, E.HiMode, E.HiOpacity, E.HiColor);
              L.Cov := Copy(HiC, 0, Length(HiC));
              L.Neutral := True; (* fxbevel *)
              Rd.Layers.Add(L);
            end;
          end;
      end;
    end;
  end;
end;


{ ====================================================================== }
{ compositing                                                            }
{ ====================================================================== }

destructor TLayerFxPass.Destroy;
begin
  if not Shared then (* hifx16 *)
  begin
    Styled.Free;
    Styled16.Free;
  end;
  Backdrop.Free;
  Backdrop16.Free;
  inherited;
end;

function HashShape(const A: TFxSingleArray): string;
var
  H: UInt64;
begin
  if Length(A) = 0 then H := 0 else H := HashMemory(@A[0], Length(A) * SizeOf(Single));
  Result := IntToHex(Int64(H), 16);
end;

function GetRender(Doc: TImgDocument; O: TImgObject; Fx: TLayerFx; const Shape: TFxSingleArray;
  const WR: TIntRect; Opacity: Byte; Vec: TVecShape; Mask: TLayerMask): TFxRender;
var
  Key: string;
  (* ---- vecstroke ---- *)
  J, X, Y, NBad: Integer;
  Cv: TFxSingleArray;
  (* ---- end vecstroke ---- *)
begin
  Key := Fx.Signature + Format('|%d,%d,%d,%d|%g,%g|%d,%d|%d|', [WR.Left, WR.Top, WR.Right, WR.Bottom,
    Doc.FxGlobalAngle, Doc.FxGlobalAltitude, O.Left, O.Top, Opacity]) + HashShape(Shape);
  if Vec <> nil then Key := Key + '|vec' + IntToHex(Int64(Vec.Sig), 16); (* vecstroke *)
  if DocWorkSpace(Doc) = wsLinear then Key := Key + Format('|lin%g', [Lin32DocScale(Doc)]); (* compose2 *)
  if (Fx.Cache is TFxRender) and (TFxRender(Fx.Cache).Key = Key) then
  begin
    Result := TFxRender(Fx.Cache);
    Exit;
  end;
  Fx.DropCache;
  Result := TFxRender.Create;
  try
    Result.Key := Key;
    Result.WR := WR;
    Result.Shape := Shape;
    if DocWorkSpace(Doc) = wsLinear then Result.LinB := Lin32BlenderFor(Doc); (* compose2 *)
    Result.Paint := Fx.FillOpacity / 255 * Opacity / 255;
    (* ---- vecstroke ---- the stroke follows the shape Photoshop draws
       the layer with: the filled path (through the layer mask) and the
       shape's own stroke, whatever the fill's transparency. That is the
       union of the path's coverage and the pixels (which hold the fill,
       the shape's stroke and Photoshop's pixel alignment of it). Where the
       pixels already hold all of the path, they are used as they are. *)
    if (Vec <> nil) and (Length(Shape) > 0) then
    begin
      Result.Vec := Vec;
      Vec.Bounds(Result.VX0, Result.VY0, Result.VX1, Result.VY1);
      Result.VX0 := Result.VX0 + O.Left;
      Result.VX1 := Result.VX1 + O.Left;
      Result.VY0 := Result.VY0 + O.Top;
      Result.VY1 := Result.VY1 + O.Top;
      SetLength(Cv, Length(Shape));
      VecCoverage(Vec, O.Left, O.Top, WR, Cv);
      NBad := 0;
      J := 0;
      for Y := WR.Top to WR.Bottom - 1 do
        for X := WR.Left to WR.Right - 1 do
        begin
          if Mask <> nil then Cv[J] := Cv[J] * Mask.ValueAt(X, Y) / 255;
          if ((Cv[J] >= 0.999) and (Shape[J] < 0.9)) or (Cv[J] > Shape[J] + 0.5) then Inc(NBad);
          if Shape[J] > Cv[J] then Cv[J] := Shape[J];
          (* ---- shapestroke ---- Photoshop measures the stroke from the
             shape's 8-bit coverage: a cell 0.999 covered is whole
             (effects/stroke-effects "Effect OutsetFrame": 93 -> 13) *)
          Cv[J] := Round(Cv[J] * 255) / 255;
          (* ---- end shapestroke ---- *)
          Inc(J);
        end;
      if NBad > 0 then FxStrokeDistance(Cv, RectWidth(WR), RectHeight(WR), Result.VecD); (* fxedge *)
    end;
    (* ---- end vecstroke ---- *)
    if Fx.Master then BuildLayers(Doc, O, Fx, Result);
  except
    Result.Free;
    raise;
  end;
  Fx.Cache := Result;
end;

(* the content's tight bounds (alpha > 0), document coordinates *)
function TightBounds8(Content: TRaster; CL, CT: Integer): TIntRect;
var
  X, Y, L, T, R, B: Integer;
  P: PPixel;
begin
  L := MaxInt;
  T := MaxInt;
  R := -1;
  B := -1;
  for Y := 0 to Content.Height - 1 do
  begin
    P := Content.PixelPtr(0, Y);
    for X := 0 to Content.Width - 1 do
    begin
      if P^.A <> 0 then
      begin
        if X < L then L := X;
        if X > R then R := X;
        if Y < T then T := Y;
        B := Y;
      end;
      Inc(P);
    end;
  end;
  if R < 0 then Result := IntRect(0, 0, 0, 0)
  else Result := IntRect(CL + L, CT + T, CL + R + 1, CT + B + 1);
end;

function TightBounds16(Content: TRaster16; CL, CT: Integer): TIntRect;
var
  X, Y, L, T, R, B: Integer;
  P: PPixel16;
begin
  L := MaxInt;
  T := MaxInt;
  R := -1;
  B := -1;
  for Y := 0 to Content.Height - 1 do
  begin
    P := Content.PixelPtr(0, Y);
    for X := 0 to Content.Width - 1 do
    begin
      if P^.A <> 0 then
      begin
        if X < L then L := X;
        if X > R then R := X;
        if Y < T then T := Y;
        B := Y;
      end;
      Inc(P);
    end;
  end;
  if R < 0 then Result := IntRect(0, 0, 0, 0)
  else Result := IntRect(CL + L, CT + T, CL + R + 1, CT + B + 1);
end;

function Grow(const R: TIntRect; N: Integer): TIntRect;
begin
  Result := IntRect(R.Left - N, R.Top - N, R.Right + N, R.Bottom + N);
end;

function MaskAt(M: TLayerMask; X, Y: Integer): Double;
begin
  if M = nil then Result := 1 else Result := M.ValueAt(X, Y) / 255;
end;

(* the object's own canvas: its colour (0..1) with fill opacity, the interior
   effects composited into it; ARel = alpha as a share of the content *)
procedure CanvasPixel(Rd: TFxRender; I: Integer; Fill: Double; Separate: Boolean;
  var R, G, B: Double; out ARel: Double; Filter: Integer = 0); (* comp12: Filter *)
var
  K: Integer;
  L: TFxLayer;
  W, ER, EG, EB, NR, NG, NB, A2: Double;
  BkC, SrC, Bl: TBlendRGB;
  Lin: Boolean; (* compose2 *)
  Folding: Boolean; (* comp12 *)
begin
  ARel := Fill;
  if Separate then Exit;
  (* ---- comp12 ---- the folded effects (the lowest in the panel) go on
     the layer's colour as if opaque; Fill then fades them with it *)
  Folding := Rd.HasFold and (Filter <> 2);
  if Folding then ARel := 1;
  (* ---- end comp12 ---- *)
  Lin := Rd.LinB <> nil; (* compose2 *)
  if Lin then
  begin
    R := Lin32Decode(R);
    G := Lin32Decode(G);
    B := Lin32Decode(B);
  end;
  for K := 0 to Rd.Layers.Count - 1 do
  begin
    L := TFxLayer(Rd.Layers[K]);
    if L.Outer then Continue;
    (* ---- comp12 ---- 1: without the OverClips layers, 2: only them *)
    if (Filter = 1) and L.OverClips then Continue;
    if (Filter = 2) and not L.OverClips then Continue;
    if Folding and not L.Fold then
    begin
      ARel := ARel * Fill;
      Folding := False;
    end;
    (* ---- end comp12 ---- *)
    W := L.Cov[I] * L.Opacity;
    if W <= 0 then Continue;
    (* ---- shapestroke ---- *)
    if L.Cut then
    begin
      ARel := ARel * (1 - Min(W, 1));
      Continue;
    end;
    (* ---- end shapestroke ---- *)
    if L.Solid then
    begin
      ER := L.Color.R / 255;
      EG := L.Color.G / 255;
      EB := L.Color.B / 255;
    end
    else
    begin
      ER := L.Col[I * 3];
      EG := L.Col[I * 3 + 1];
      EB := L.Col[I * 3 + 2];
    end;
    if L.Neutral and (ARel >= 1 - 1e-6) then FxNeutralMix(L.Mode, ER, EG, EB, W); (* fxbevel *)
    if Lin then (* compose2 *)
    begin
      ER := Lin32Decode(ER);
      EG := Lin32Decode(EG);
      EB := Lin32Decode(EB);
    end;
    if (ARel <= 0) or (L.Mode in [bmNormal, bmDissolve, bmPassThrough]) then
    begin
      NR := ER;
      NG := EG;
      NB := EB;
    end
    else
    begin
      BkC.R := R; BkC.G := G; BkC.B := B;
      SrC.R := ER; SrC.G := EG; SrC.B := EB;
      if Lin then LinBlendF(Rd.LinB, L.Mode, BkC, SrC, Bl) else (* compose2 *)
      BlendRGBF(L.Mode, BkC, SrC, Bl);
      NR := (1 - ARel) * ER + ARel * Bl.R;
      NG := (1 - ARel) * EG + ARel * Bl.G;
      NB := (1 - ARel) * EB + ARel * Bl.B;
    end;
    if W > 1 then W := 1;
    A2 := W + (1 - W) * ARel;
    if A2 > 0 then
    begin
      R := (W * NR + (1 - W) * ARel * R) / A2;
      G := (W * NG + (1 - W) * ARel * G) / A2;
      B := (W * NB + (1 - W) * ARel * B) / A2;
    end;
    ARel := A2;
  end;
  if Folding then ARel := ARel * Fill; (* comp12 *)
  if Lin then (* compose2 *)
  begin
    R := Lin32Encode(R);
    G := Lin32Encode(G);
    B := Lin32Encode(B);
  end;
end;

(* ---- vecstroke ----
   CanvasPixel with absolute alpha (SA = the content's alpha 0..1, A = the
   result's), for renders with Abs layers: a share layer paints over the
   content's footprint, an Abs layer over its own share of the pixel *)
procedure CanvasPixelAbs(Rd: TFxRender; I: Integer; Fill, SA: Double; Separate: Boolean;
  var R, G, B: Double; out A: Double; Filter: Integer = 0); (* comp12: Filter *)
var
  K: Integer;
  L: TFxLayer;
  W, Wa, Keep, Fr, ER, EG, EB, NR, NG, NB, A2: Double;
  BkC, SrC, Bl: TBlendRGB;
  Lin: Boolean; (* compose2 *)
begin
  A := Fill * SA;
  if Separate then Exit;
  Lin := Rd.LinB <> nil; (* compose2 *)
  if Lin then
  begin
    R := Lin32Decode(R);
    G := Lin32Decode(G);
    B := Lin32Decode(B);
  end;
  for K := 0 to Rd.Layers.Count - 1 do
  begin
    L := TFxLayer(Rd.Layers[K]);
    (* ---- comp12 ---- see CanvasPixel *)
    if (Filter = 1) and L.OverClips then Continue;
    if (Filter = 2) and not L.OverClips then Continue;
    (* ---- end comp12 ---- *)
    if L.Outer then Continue;
    W := L.Cov[I] * L.Opacity;
    if W <= 0 then Continue;
    if W > 1 then W := 1;
    (* ---- shapestroke ---- *)
    if L.Cut then
    begin
      A := A * (1 - W);
      Continue;
    end;
    (* ---- end shapestroke ---- *)
    if L.AbsCov then
    begin
      Wa := W;
      Keep := 1 - W;
      Fr := A;
    end
    else
    begin
      if SA <= 0 then Continue;
      Wa := W * SA;
      Keep := 1 - W;
      Fr := A / SA;
    end;
    if Fr > 1 then Fr := 1;
    if L.Solid then
    begin
      ER := L.Color.R / 255;
      EG := L.Color.G / 255;
      EB := L.Color.B / 255;
    end
    else
    begin
      ER := L.Col[I * 3];
      EG := L.Col[I * 3 + 1];
      EB := L.Col[I * 3 + 2];
    end;
    (* ---- fxbevel ---- *)
    if L.Neutral and (Fr >= 1 - 1e-6) and (A >= 1 - 1e-6) and (L.AbsCov or (SA >= 1 - 1e-6)) and
      FxNeutralMix(L.Mode, ER, EG, EB, W) then
    begin
      Wa := 1;
      Keep := 0;
    end;
    (* ---- end fxbevel ---- *)
    if Lin then (* compose2 *)
    begin
      ER := Lin32Decode(ER);
      EG := Lin32Decode(EG);
      EB := Lin32Decode(EB);
    end;
    if (Fr <= 0) or (L.Mode in [bmNormal, bmDissolve, bmPassThrough]) then
    begin
      NR := ER;
      NG := EG;
      NB := EB;
    end
    else
    begin
      BkC.R := R; BkC.G := G; BkC.B := B;
      SrC.R := ER; SrC.G := EG; SrC.B := EB;
      if Lin then LinBlendF(Rd.LinB, L.Mode, BkC, SrC, Bl) else (* compose2 *)
      BlendRGBF(L.Mode, BkC, SrC, Bl);
      NR := (1 - Fr) * ER + Fr * Bl.R;
      NG := (1 - Fr) * EG + Fr * Bl.G;
      NB := (1 - Fr) * EB + Fr * Bl.B;
    end;
    A2 := Wa + Keep * A;
    if A2 > 0 then
    begin
      R := (Wa * NR + Keep * A * R) / A2;
      G := (Wa * NG + Keep * A * G) / A2;
      B := (Wa * NB + Keep * A * B) / A2;
    end;
    A := A2;
  end;
  if Lin then (* compose2 *)
  begin
    R := Lin32Encode(R);
    G := Lin32Encode(G);
    B := Lin32Encode(B);
  end;
end;

(* an Abs layer covers pixel I *)
function AbsAt(Rd: TFxRender; I: Integer): Boolean;
var
  K: Integer;
  L: TFxLayer;
begin
  Result := False;
  if not Rd.HasAbs then Exit;
  for K := 0 to Rd.Layers.Count - 1 do
  begin
    L := TFxLayer(Rd.Layers[K]);
    if L.AbsCov and (L.Cov[I] > 0) then
    begin
      Result := True;
      Exit;
    end;
  end;
end;
(* ---- end vecstroke ---- *)

function IsSeparate(Fx: TLayerFx; Mode: TBlendMode): Boolean;
begin
  Result := (Mode <> bmNormal) and (Mode <> bmPassThrough) and not Fx.BlendInterior;
end;

function HasInner(Rd: TFxRender): Boolean;
var
  K: Integer;
begin
  Result := False;
  for K := 0 to Rd.Layers.Count - 1 do
    if not TFxLayer(Rd.Layers[K]).Outer then
    begin
      Result := True;
      Exit;
    end;
end;

function MakeShape(const TB, WR: TIntRect; Content: TRaster; Content16: TRaster16;
  CL, CT: Integer; Mask: TLayerMask): TFxSingleArray;
var
  X, Y, W: Integer;
  A: Double;
begin
  Result := nil;
  W := RectWidth(WR);
  SetLength(Result, W * RectHeight(WR));
  for X := 0 to High(Result) do Result[X] := 0;
  for Y := TB.Top to TB.Bottom - 1 do
    for X := TB.Left to TB.Right - 1 do
    begin
      if Content <> nil then A := Content.PixelPtr(X - CL, Y - CT)^.A / 255
      else A := Content16.PixelPtr(X - CL, Y - CT)^.A / 65535;
      if A > 0 then
        Result[(Y - WR.Top) * W + (X - WR.Left)] := A * MaskAt(Mask, X, Y);
      (* ---- stroke15 ---- an 8-bit layer's alpha through its mask is an
         8-bit value too: products under half a level are no edge at all
         (TwelveMonkeys fruit-cmyk-MeSa, the stroke round its masked
         fruit: 66 -> 14 pixels over 8 levels, max 39 -> 26) *)
      if (A > 0) and (Mask <> nil) and (Content <> nil) then
        Result[(Y - WR.Top) * W + (X - WR.Left)] := Round(Result[(Y - WR.Top) * W + (X - WR.Left)] * 255) / 255;
      (* ---- end stroke15 ---- *)
    end;
end;

(* a solid colour, gradient or pattern fill layer (PSD kind 3) is endless:
   its pixels cover the whole canvas, opaque, and what lies past the canvas
   casts shadows and glows too *)
function FillPastCanvas(Doc: TImgDocument; O: TImgObject; const TB: TIntRect; Content: TRaster;
  Content16: TRaster16; CL, CT: Integer): Boolean;

  function Opaque(X, Y: Integer): Boolean;
  begin
    if Content <> nil then Opaque := Content.PixelPtr(X - CL, Y - CT)^.A = 255
    else Opaque := Content16.PixelPtr(X - CL, Y - CT)^.A = 65535;
  end;

begin
  Result := (O.PsdKind = 3) and not O.IsGroup and (TB.Left = 0) and (TB.Top = 0) and
    (TB.Right = Doc.Width) and (TB.Bottom = Doc.Height) and (CL <= 0) and (CT <= 0) and
    Opaque(0, 0) and Opaque(Doc.Width - 1, 0) and Opaque(0, Doc.Height - 1) and
    Opaque(Doc.Width - 1, Doc.Height - 1) and Opaque(Doc.Width div 2, Doc.Height div 2);
end;

function PrepPass(Doc: TImgDocument; O: TImgObject; Content: TRaster; Content16: TRaster16;
  CL, CT: Integer; Mask: TLayerMask; Mode: TBlendMode; Opacity: Byte; out TB: TIntRect): TLayerFxPass;
var
  Fx: TLayerFx;
  WR: TIntRect;
  Shape: TFxSingleArray;
  Reach, X, Y, W: Integer;
  Inf: Boolean;
  (* ---- vecstroke ---- *)
  Vec: TVecShape;
  VX0, VY0, VX1, VY1: Double;
  CW, CH: Integer;
  (* ---- end vecstroke ---- *)
begin
  Fx := ObjFx(O);
  Result := TLayerFxPass.Create;
  Result.Fx := Fx;
  Result.Doc := Doc;
  Result.Opacity := Opacity;
  Result.Mask := Mask;
  Result.Separate := IsSeparate(Fx, Mode);
  Result.Mode := Mode;
  if Result.Mode = bmDissolve then Result.Mode := bmNormal;
  if Content <> nil then TB := TightBounds8(Content, CL, CT)
  else TB := TightBounds16(Content16, CL, CT);
  (* ---- vecstroke ---- the inside of a stroke that follows the path
     paints inside the path where the pixels are transparent too *)
  Vec := FxVecFor(O, Fx);
  if (Vec <> nil) and not RectIsEmpty(TB) and Vec.Bounds(VX0, VY0, VX1, VY1) then
  begin
    if Content <> nil then
    begin
      CW := Content.Width;
      CH := Content.Height;
    end
    else
    begin
      CW := Content16.Width;
      CH := Content16.Height;
    end;
    TB := IntersectIntRect(UnionIntRect(TB, IntRect(Floor(VX0 + O.Left), Floor(VY0 + O.Top),
      Ceil(VX1 + O.Left), Ceil(VY1 + O.Top))), IntRect(CL, CT, CL + CW, CT + CH));
  end;
  (* ---- end vecstroke ---- *)
  if Fx.Master then Reach := LayerFxReach(Fx) else Reach := 1;
  Inf := FillPastCanvas(Doc, O, TB, Content, Content16, CL, CT);
  if Inf then WR := Grow(TB, 2 * Reach) else WR := Grow(TB, Reach);
  if RectIsEmpty(TB) then WR := IntRect(0, 0, 0, 0);
  Shape := MakeShape(TB, WR, Content, Content16, CL, CT, Mask);
  if Inf then
  begin
    (* a fill layer goes on past the canvas, as far as its mask lets it *)
    W := RectWidth(WR);
    for Y := WR.Top to WR.Bottom - 1 do
      for X := WR.Left to WR.Right - 1 do
        if (X < TB.Left) or (X >= TB.Right) or (Y < TB.Top) or (Y >= TB.Bottom) then
          Shape[(Y - WR.Top) * W + (X - WR.Left)] := MaskAt(Mask, X, Y);
  end;
  Result.Render := GetRender(Doc, O, Fx, Shape, WR, Opacity, Vec, Mask);
  Result.TB := TB;
  if Result.Separate and not HasInner(TFxRender(Result.Render)) then Result.Separate := False;
end;

(* interior effects that go over the backdrop on their own (an object in a
   mode other than Normal, without "Blend interior effects as group"): each
   blends with what the object made of the backdrop and takes its share
   from the object's own contribution. Colours 0..1. *)
procedure SeparatePixel(P: TLayerFxPass; I: Integer; const Lc: TBlendRGB; SA, M: Double;
  const Bd: TBlendRGB; BdA: Double; out Res: TBlendRGB; out ResA: Double);
var
  Rd: TFxRender;
  K: Integer;
  L: TFxLayer;
  Op, Fill, Paint, Cover, Alpha, W, D: Double;
  Full, Painted, Delta, Color, E, Bl, Own: TBlendRGB;
  Cv: Double; (* vecstroke *)
begin
  Rd := TFxRender(P.Render);
  Op := P.Opacity / 255;
  Fill := P.Fx.FillOpacity / 255;
  if P.SpecFill then Fill := 1; (* blendopt *)
  Paint := SA * M * Op;
  Cover := Rd.Shape[I] * Op;
  BlendRGBF(P.Mode, Bd, Lc, Full);
  Painted.R := Bd.R + Fill * (Full.R - Bd.R);
  Painted.G := Bd.G + Fill * (Full.G - Bd.G);
  Painted.B := Bd.B + Fill * (Full.B - Bd.B);
  Delta.R := Paint * (Full.R - Bd.R);
  Delta.G := Paint * (Full.G - Bd.G);
  Delta.B := Paint * (Full.B - Bd.B);
  Alpha := Paint;
  Color := Lc;
  for K := 0 to Rd.Layers.Count - 1 do
  begin
    L := TFxLayer(Rd.Layers[K]);
    if L.Outer then Continue;
    W := L.Cov[I] * L.Opacity;
    if W <= 0 then Continue;
    if W > 1 then W := 1;
    (* ---- shapestroke ---- *)
    if L.Cut then
    begin
      Alpha := Alpha * (1 - W);
      Delta.R := (1 - W) * Delta.R;
      Delta.G := (1 - W) * Delta.G;
      Delta.B := (1 - W) * Delta.B;
      Continue;
    end;
    (* ---- end shapestroke ---- *)
    if L.Solid then
    begin
      E.R := L.Color.R / 255;
      E.G := L.Color.G / 255;
      E.B := L.Color.B / 255;
    end
    else
    begin
      E.R := L.Col[I * 3];
      E.G := L.Col[I * 3 + 1];
      E.B := L.Col[I * 3 + 2];
    end;
    BlendRGBF(L.Mode, Painted, E, Bl);
    BlendRGBF(L.Mode, Color, E, Own);
    (* ---- vecstroke ---- an Abs layer covers its share of the pixel *)
    if L.AbsCov then Cv := Op else Cv := Cover;
    (* ---- end vecstroke ---- *)
    D := (1 - W) * Alpha + W * Cv;
    if D > 0 then
    begin
      Color.R := ((1 - W) * Alpha * Color.R + W * Cv * Own.R) / D;
      Color.G := ((1 - W) * Alpha * Color.G + W * Cv * Own.G) / D;
      Color.B := ((1 - W) * Alpha * Color.B + W * Cv * Own.B) / D;
    end
    else
      Color := Own;
    Delta.R := (1 - W) * Delta.R + W * Cv * (Bl.R - Bd.R);
    Delta.G := (1 - W) * Delta.G + W * Cv * (Bl.G - Bd.G);
    Delta.B := (1 - W) * Delta.B + W * Cv * (Bl.B - Bd.B);
    Alpha := D;
    Painted.R := (1 - W) * Painted.R + W * Bl.R;
    Painted.G := (1 - W) * Painted.G + W * Bl.G;
    Painted.B := (1 - W) * Painted.B + W * Bl.B;
  end;
  Alpha := EnsureRange(Alpha, 0, 1);
  if Alpha <= 0 then
  begin
    Res := Bd;
    ResA := BdA;
    Exit;
  end;
  (* the source: its own colour over no backdrop, what it reached over one *)
  Own.R := (1 - BdA) * Color.R + BdA * (Bd.R + Delta.R / Alpha);
  Own.G := (1 - BdA) * Color.G + BdA * (Bd.G + Delta.G / Alpha);
  Own.B := (1 - BdA) * Color.B + BdA * (Bd.B + Delta.B / Alpha);
  ResA := Alpha + BdA * (1 - Alpha);
  Res.R := (Alpha * Own.R + (1 - Alpha) * BdA * Bd.R) / ResA;
  Res.G := (Alpha * Own.G + (1 - Alpha) * BdA * Bd.G) / ResA;
  Res.B := (Alpha * Own.B + (1 - Alpha) * BdA * Bd.B) / ResA;
end;

(* ---- fxbevel ---- an outer layer in a special mode over an opaque
   backdrop pixel: its colour moved to the neutral colour by W, blended in
   full, faded by the object's opacity *)
procedure NeutralOuter8(L: TFxLayer; I: Integer; W: Double; Opacity: Byte; var D: TPixel);
var
  R, G, B: Double;
  S: TPixel;
begin
  if L.Solid then
  begin
    R := L.Color.R / 255;
    G := L.Color.G / 255;
    B := L.Color.B / 255;
  end
  else
  begin
    R := L.Col[I * 3];
    G := L.Col[I * 3 + 1];
    B := L.Col[I * 3 + 2];
  end;
  FxNeutralMix(L.Mode, R, G, B, W);
  S := MakePixel(ClampF255(R * 255), ClampF255(G * 255), ClampF255(B * 255));
  S.A := 255;
  if Opacity > 0 then BlendPixelPs(D, S, L.Mode, Opacity); (* prec14: was BlendPixel *)
end;

(* ---- end fxbevel ---- *)

(* the outer layers onto Buf; Covered(x) = the object's final alpha *)
procedure PaintOuter8(P: TLayerFxPass; Buf: TRaster; const CR: TIntRect);
var
  Rd: TFxRender;
  K, X, Y, W, I: Integer;
  L: TFxLayer;
  R: TIntRect;
  C, Cv: Double;
  S: TPixel;
  D: PPixel;
  Cov: Integer;
begin
  Rd := TFxRender(P.Render);
  W := RectWidth(Rd.WR);
  R := IntersectIntRect(Rd.WR, CR);
  if RectIsEmpty(R) then Exit;
  for K := 0 to Rd.Layers.Count - 1 do
  begin
    L := TFxLayer(Rd.Layers[K]);
    if not L.Outer then Continue;
    for Y := R.Top to R.Bottom - 1 do
    begin
      D := Buf.PixelPtr(R.Left - CR.Left, Y - CR.Top);
      for X := R.Left to R.Right - 1 do
      begin
        I := (Y - Rd.WR.Top) * W + (X - Rd.WR.Left);
        C := L.Cov[I];
        if (C > 0) and L.Band then
        begin
          Cv := 0;
          if (P.Styled <> nil) and (X >= P.SR.Left) and (X < P.SR.Right) and (Y >= P.SR.Top) and (Y < P.SR.Bottom) then
            Cv := P.Styled.PixelPtr(X - P.SR.Left, Y - P.SR.Top)^.A / 255 * MaskAt(P.Mask, X, Y) * P.Opacity / 255;
          if Cv >= 1 then C := 0 else C := Min(C / (1 - Cv), 1);
        end;
        Cov := Round(C * L.Opacity * P.Opacity);
        (* ---- fxbevel ---- *)
        if L.Neutral and FillIsSpecial(L.Mode) and (D^.A = 255) and (C * L.Opacity > 0) then
          NeutralOuter8(L, I, C * L.Opacity, P.Opacity, D^)
        else
        (* ---- end fxbevel ---- *)
        if Cov > 0 then
        begin
          if L.Solid then S := L.Color
          else S := MakePixel(ClampF255(L.Col[I * 3] * 255), ClampF255(L.Col[I * 3 + 1] * 255),
            ClampF255(L.Col[I * 3 + 2] * 255));
          S.A := 255;
          if L.Soft then FxEdgeSoft8(D^, S, L.Mode, C * L.Opacity * P.Opacity / 255) (* fxedge *)
          else BlendPixelPsAt(D^, S, L.Mode, Min(Cov, 255), X, Y); (* prec14: was BlendPixelAt *)
        end;
        Inc(D);
      end;
    end;
  end;
end;

(* ---- hifx16 ---- LayerFxBegin8 in two steps (see the interface) *)
function LayerFxPrepare8(Doc: TImgDocument; O: TImgObject; Content: TRaster; CL, CT: Integer;
  Mask: TLayerMask; Mode: TBlendMode; Opacity: Byte; const Limit: TIntRect;
  SkipOver: Boolean): TLayerFxPass; (* comp12: SkipOver *)
var
  TB, SR: TIntRect; (* hifx16: SR *)
  Rd: TFxRender;
  X, Y, W, I: Integer;
  Src: TPixel;
  D: PPixel;
  R, G, B, ARel, Fill: Double;
  Sub: TRaster; (* compose32 *)
begin
  (* ---- compose32 ---- "Transparency shapes layer" off (ImgBlendOpts) *)
  Sub := FillShapesContent8(O, Content, CL, CT, Mode);
  if Sub <> nil then
  try
    Result := LayerFxPrepare8(Doc, O, Sub, CL, CT, Mask, Mode, Opacity, Limit, SkipOver); (* comp12 *)
    Exit;
  finally
    Sub.Free;
  end;
  (* ---- end compose32 ---- *)
  Result := PrepPass(Doc, O, Content, nil, CL, CT, Mask, Mode, Opacity, TB);
  Result.SkipOver := SkipOver and not Result.Separate; (* comp12 *)
  Rd := TFxRender(Result.Render);
  Result.OutL := TB.Left;
  Result.OutT := TB.Top;
  Result.SR := TB; (* hifx16 *)
  if RectIsEmpty(TB) then Exit;
  Fill := Result.Fx.FillOpacity / 255;
  (* ---- comp12 ---- *)
  Result.FoldFill := 1;
  if Result.SkipOver and Rd.HasFold then Result.FoldFill := Fill;
  (* ---- end comp12 ---- *)
  (* ---- blendopt ---- the special modes: fill opacity moves the colours
     towards the mode's neutral colour (ImgBlendOpts) *)
  Result.SpecFill := FillSpecialFor(Result.Fx, Result.Mode, Result.SpecN);
  if Result.SpecFill then
  begin
    Result.SpecF := Fill;
    Fill := 1;
  end;
  (* ---- end blendopt ---- *)
  (* ---- hifx16 ---- the styled pixels only inside Limit *)
  SR := IntersectIntRect(TB, Limit);
  if RectIsEmpty(SR) then SR := IntRect(TB.Left, TB.Top, TB.Left, TB.Top);
  Result.SR := SR;
  Result.OutL := SR.Left;
  Result.OutT := SR.Top;
  if RectIsEmpty(SR) then Exit;
  (* ---- end hifx16 ---- *)
  W := RectWidth(Rd.WR);
  Result.Styled := TRaster.Create(RectWidth(SR), RectHeight(SR)); (* hifx16: SR *)
  for Y := SR.Top to SR.Bottom - 1 do
  begin
    D := Result.Styled.PixelPtr(0, Y - SR.Top);
    for X := SR.Left to SR.Right - 1 do
    begin
      Src := Content.PixelPtr(X - CL, Y - CT)^;
      (* ---- vecstroke ---- *)
      if Rd.HasAbs then
      begin
        I := (Y - Rd.WR.Top) * W + (X - Rd.WR.Left);
        if (Src.A <> 0) or AbsAt(Rd, I) then
        begin
          R := Src.R / 255;
          G := Src.G / 255;
          B := Src.B / 255;
          if Result.SpecFill then FillNeutralize(Result.SpecN, Result.SpecF, R, G, B); (* blendopt *)
          CanvasPixelAbs(Rd, I, Fill, Src.A / 255, Result.Separate, R, G, B, ARel, Ord(Result.SkipOver)); (* comp12 *)
          D^ := MakePixel(ClampF255(R * 255), ClampF255(G * 255), ClampF255(B * 255),
            ClampF255(ARel * 255));
        end
        else
          D^ := clTransparentPx;
      end
      else
      (* ---- end vecstroke ---- *)
      if Src.A <> 0 then
      begin
        I := (Y - Rd.WR.Top) * W + (X - Rd.WR.Left);
        R := Src.R / 255;
        G := Src.G / 255;
        B := Src.B / 255;
        if Result.SpecFill then FillNeutralize(Result.SpecN, Result.SpecF, R, G, B); (* blendopt *)
        CanvasPixel(Rd, I, Fill, Result.Separate, R, G, B, ARel, Ord(Result.SkipOver)); (* comp12 *)
        D^ := MakePixel(ClampF255(R * 255), ClampF255(G * 255), ClampF255(B * 255),
          ClampF255(ARel * Src.A));
      end
      else
        D^ := clTransparentPx;
      Inc(D);
    end;
  end;
end;

(* what goes below the object, onto Buf; the backdrop it goes over on its own *)
procedure PaintPass8(P: TLayerFxPass; Buf: TRaster; const CR: TIntRect);
begin
  if RectIsEmpty(P.TB) then Exit;
  PaintOuter8(P, Buf, CR);
  if P.Separate then
  begin
    P.BR := IntersectIntRect(P.SR, CR);
    if not RectIsEmpty(P.BR) then
    begin
      P.Backdrop := TRaster.Create(RectWidth(P.BR), RectHeight(P.BR));
      P.Backdrop.CopyRect(Buf, IntRect(P.BR.Left - CR.Left, P.BR.Top - CR.Top,
        P.BR.Right - CR.Left, P.BR.Bottom - CR.Top), 0, 0);
    end;
  end;
end;

function LayerFxApply8(Prep: TLayerFxPass; Buf: TRaster; const CR: TIntRect): TLayerFxPass;
begin
  Result := TLayerFxPass.Create;
  Result.Shared := True;
  Result.Styled := Prep.Styled;
  Result.Styled16 := Prep.Styled16;
  Result.OutL := Prep.OutL;
  Result.OutT := Prep.OutT;
  Result.Render := Prep.Render;
  Result.Fx := Prep.Fx;
  Result.Doc := Prep.Doc;
  Result.Opacity := Prep.Opacity;
  Result.Mask := Prep.Mask;
  Result.Separate := Prep.Separate;
  Result.Mode := Prep.Mode;
  Result.TB := Prep.TB;
  Result.SR := Prep.SR;
  Result.SpecFill := Prep.SpecFill;
  Result.SpecN := Prep.SpecN;
  Result.SpecF := Prep.SpecF;
  Result.SkipOver := Prep.SkipOver; (* comp12 *)
  Result.FoldFill := Prep.FoldFill; (* comp12 *)
  PaintPass8(Result, Buf, CR);
end;

function LayerFxBegin8(Doc: TImgDocument; O: TImgObject; Content: TRaster; CL, CT: Integer;
  Mask: TLayerMask; Mode: TBlendMode; Opacity: Byte; Buf: TRaster; const CR: TIntRect;
  SkipOver: Boolean): TLayerFxPass; (* comp12: SkipOver *)
begin
  Result := LayerFxPrepare8(Doc, O, Content, CL, CT, Mask, Mode, Opacity,
    IntRect(-(1 shl 29), -(1 shl 29), 1 shl 29, 1 shl 29), SkipOver); (* comp12: SkipOver *)
  try
    PaintPass8(Result, Buf, CR);
  except
    Result.Free;
    raise;
  end;
end;
(* ---- end hifx16 ---- *)

procedure LayerFxEnd8(P: TLayerFxPass; Buf: TRaster; const CR: TIntRect);
var
  Rd: TFxRender;
  X, Y, W, I: Integer;
  S, B: TPixel;
  D: PPixel;
  Lc, Bd, Res: TBlendRGB;
  ResA: Double;
begin
  if not P.Separate or (P.Backdrop = nil) or (P.Styled = nil) then Exit;
  Rd := TFxRender(P.Render);
  W := RectWidth(Rd.WR);
  for Y := P.BR.Top to P.BR.Bottom - 1 do
  begin
    D := Buf.PixelPtr(P.BR.Left - CR.Left, Y - CR.Top);
    for X := P.BR.Left to P.BR.Right - 1 do
    begin
      S := P.Styled.PixelPtr(X - P.OutL, Y - P.OutT)^; (* hifx16: OutL / OutT *)
      I := (Y - Rd.WR.Top) * W + (X - Rd.WR.Left);
      if (S.A <> 0) or AbsAt(Rd, I) then (* vecstroke: AbsAt *)
      begin
        B := P.Backdrop.PixelPtr(X - P.BR.Left, Y - P.BR.Top)^;
        Lc.R := S.R / 255; Lc.G := S.G / 255; Lc.B := S.B / 255;
        Bd.R := B.R / 255; Bd.G := B.G / 255; Bd.B := B.B / 255;
        SeparatePixel(P, I, Lc, S.A / 255, MaskAt(P.Mask, X, Y), Bd, B.A / 255, Res, ResA);
        D^ := MakePixel(ClampF255(Res.R * 255), ClampF255(Res.G * 255), ClampF255(Res.B * 255),
          ClampF255(ResA * 255));
      end;
      Inc(D);
    end;
  end;
end;

function Px16(R, G, B: Double): TPixel16;
begin
  Result.R := ClampD65535(R * 65535);
  Result.G := ClampD65535(G * 65535);
  Result.B := ClampD65535(B * 65535);
  Result.A := 65535;
end;

(* ---- fxbevel ---- *)
procedure NeutralOuter16(L: TFxLayer; I: Integer; W: Double; Opacity: Byte; var D: TPixel16);
var
  R, G, B: Double;
  S: TPixel16;
begin
  if L.Solid then
  begin
    R := L.Color.R / 255;
    G := L.Color.G / 255;
    B := L.Color.B / 255;
  end
  else
  begin
    R := L.Col[I * 3];
    G := L.Col[I * 3 + 1];
    B := L.Col[I * 3 + 2];
  end;
  FxNeutralMix(L.Mode, R, G, B, W);
  S := Px16(R, G, B);
  S.A := 65535;
  if Opacity > 0 then BlendPixel16(D, S, L.Mode, Round(Opacity / 255 * 65535));
end;
(* ---- end fxbevel ---- *)

procedure PaintOuter16(P: TLayerFxPass; Buf: TRaster16; const CR: TIntRect);
var
  Rd: TFxRender;
  K, X, Y, W, I, Cov: Integer;
  L: TFxLayer;
  R: TIntRect;
  C, Cv: Double;
  S: TPixel16;
  D: PPixel16;
begin
  Rd := TFxRender(P.Render);
  W := RectWidth(Rd.WR);
  R := IntersectIntRect(Rd.WR, CR);
  if RectIsEmpty(R) then Exit;
  for K := 0 to Rd.Layers.Count - 1 do
  begin
    L := TFxLayer(Rd.Layers[K]);
    if not L.Outer then Continue;
    for Y := R.Top to R.Bottom - 1 do
    begin
      D := Buf.PixelPtr(R.Left - CR.Left, Y - CR.Top);
      for X := R.Left to R.Right - 1 do
      begin
        I := (Y - Rd.WR.Top) * W + (X - Rd.WR.Left);
        C := L.Cov[I];
        if (C > 0) and L.Band then
        begin
          Cv := 0;
          if (P.Styled16 <> nil) and (X >= P.SR.Left) and (X < P.SR.Right) and (Y >= P.SR.Top) and (Y < P.SR.Bottom) then
            Cv := P.Styled16.PixelPtr(X - P.SR.Left, Y - P.SR.Top)^.A / 65535 * MaskAt(P.Mask, X, Y) * P.Opacity / 255;
          if Cv >= 1 then C := 0 else C := Min(C / (1 - Cv), 1);
        end;
        Cov := Round(C * L.Opacity * P.Opacity / 255 * 65535);
        (* ---- fxbevel ---- *)
        if L.Neutral and FillIsSpecial(L.Mode) and (D^.A = 65535) and (C * L.Opacity > 0) then
          NeutralOuter16(L, I, C * L.Opacity, P.Opacity, D^)
        else
        (* ---- end fxbevel ---- *)
        if Cov > 0 then
        begin
          if L.Solid then S := Px8To16(L.Color)
          else S := Px16(L.Col[I * 3], L.Col[I * 3 + 1], L.Col[I * 3 + 2]);
          S.A := 65535;
          (* ---- compose2 ---- linear light: the edge's coverage mixes linear values *)
          if Rd.LinB <> nil then
          begin
            if L.Mode = bmDissolve then
            begin
              (* ---- cmyk15 ---- Dissolve as above *)
              if DissolveKeep16(X, Y, Min(Cov, 65535)) then
                TLinBlender(Rd.LinB).Blend16(D^.R, D^.G, D^.B, D^.A, S.R, S.G, S.B, S.A, bmNormal, 65535);
              (* ---- end cmyk15 ---- *)
            end
            else
              TLinBlender(Rd.LinB).Blend16(D^.R, D^.G, D^.B, D^.A, S.R, S.G, S.B, S.A, L.Mode, Min(Cov, 65535));
          end
          else
          (* ---- end compose2 ---- *)
          if L.Soft then FxEdgeSoft16(D^, S, L.Mode, C * L.Opacity * P.Opacity / 255) (* fxedge *)
          (* ---- cmyk15 ---- Dissolve: the pixel drawn whole where the
             document position's threshold is below the coverage, as at 8
             bits (BlendPixelPsAt) and as layers (ImgLayersHi) *)
          else if L.Mode = bmDissolve then
          begin
            if DissolveKeep16(X, Y, Min(Cov, 65535)) then BlendPixel16(D^, S, bmNormal, 65535);
          end
          (* ---- end cmyk15 ---- *)
          else BlendPixel16(D^, S, L.Mode, Min(Cov, 65535));
        end;
        Inc(D);
      end;
    end;
  end;
end;

(* ---- hifx16 ---- LayerFxBegin16 in two steps (see the interface) *)
function LayerFxPrepare16(Doc: TImgDocument; O: TImgObject; Content: TRaster16; CL, CT: Integer;
  Mask: TLayerMask; Mode: TBlendMode; Opacity: Byte; const Limit: TIntRect;
  SkipOver: Boolean): TLayerFxPass; (* comp12: SkipOver *)
var
  TB, SR: TIntRect; (* hifx16: SR *)
  Rd: TFxRender;
  X, Y, W, I: Integer;
  Src: TPixel16;
  D: PPixel16;
  R, G, B, ARel, Fill: Double;
  Sub: TRaster16; (* compose32 *)
begin
  (* ---- compose32 ---- "Transparency shapes layer" off (ImgBlendOpts) *)
  Sub := FillShapesContent16(O, Content, CL, CT, Mode);
  if Sub <> nil then
  try
    Result := LayerFxPrepare16(Doc, O, Sub, CL, CT, Mask, Mode, Opacity, Limit, SkipOver); (* comp12 *)
    Exit;
  finally
    Sub.Free;
  end;
  (* ---- end compose32 ---- *)
  Result := PrepPass(Doc, O, nil, Content, CL, CT, Mask, Mode, Opacity, TB);
  Result.SkipOver := SkipOver and not Result.Separate; (* comp12 *)
  Rd := TFxRender(Result.Render);
  Result.OutL := TB.Left;
  Result.OutT := TB.Top;
  Result.SR := TB; (* hifx16 *)
  if RectIsEmpty(TB) then Exit;
  Fill := Result.Fx.FillOpacity / 255;
  (* ---- comp12 ---- *)
  Result.FoldFill := 1;
  if Result.SkipOver and Rd.HasFold then Result.FoldFill := Fill;
  (* ---- end comp12 ---- *)
  (* ---- blendopt ---- the special modes: fill opacity moves the colours
     towards the mode's neutral colour (ImgBlendOpts) *)
  Result.SpecFill := FillSpecialFor(Result.Fx, Result.Mode, Result.SpecN);
  if Result.SpecFill then
  begin
    Result.SpecF := Fill;
    Fill := 1;
  end;
  (* ---- end blendopt ---- *)
  (* ---- hifx16 ---- the styled pixels only inside Limit *)
  SR := IntersectIntRect(TB, Limit);
  if RectIsEmpty(SR) then SR := IntRect(TB.Left, TB.Top, TB.Left, TB.Top);
  Result.SR := SR;
  Result.OutL := SR.Left;
  Result.OutT := SR.Top;
  if RectIsEmpty(SR) then Exit;
  (* ---- end hifx16 ---- *)
  W := RectWidth(Rd.WR);
  Result.Styled16 := TRaster16.Create(RectWidth(SR), RectHeight(SR)); (* hifx16: SR *)
  for Y := SR.Top to SR.Bottom - 1 do
  begin
    D := Result.Styled16.PixelPtr(0, Y - SR.Top);
    for X := SR.Left to SR.Right - 1 do
    begin
      Src := Content.PixelPtr(X - CL, Y - CT)^;
      (* ---- vecstroke ---- *)
      if Rd.HasAbs then
      begin
        I := (Y - Rd.WR.Top) * W + (X - Rd.WR.Left);
        if (Src.A <> 0) or AbsAt(Rd, I) then
        begin
          R := Src.R / 65535;
          G := Src.G / 65535;
          B := Src.B / 65535;
          if Result.SpecFill then FillNeutralize(Result.SpecN, Result.SpecF, R, G, B); (* blendopt *)
          CanvasPixelAbs(Rd, I, Fill, Src.A / 65535, Result.Separate, R, G, B, ARel, Ord(Result.SkipOver)); (* comp12 *)
          D^ := Px16(R, G, B);
          D^.A := ClampD65535(ARel * 65535);
        end
        else
        begin
          D^.R := 0; D^.G := 0; D^.B := 0; D^.A := 0;
        end;
      end
      else
      (* ---- end vecstroke ---- *)
      if Src.A <> 0 then
      begin
        I := (Y - Rd.WR.Top) * W + (X - Rd.WR.Left);
        R := Src.R / 65535;
        G := Src.G / 65535;
        B := Src.B / 65535;
        if Result.SpecFill then FillNeutralize(Result.SpecN, Result.SpecF, R, G, B); (* blendopt *)
        CanvasPixel(Rd, I, Fill, Result.Separate, R, G, B, ARel, Ord(Result.SkipOver)); (* comp12 *)
        D^ := Px16(R, G, B);
        D^.A := ClampD65535(ARel * Src.A);
      end
      else
      begin
        D^.R := 0; D^.G := 0; D^.B := 0; D^.A := 0;
      end;
      Inc(D);
    end;
  end;
end;

(* ---- comp12 ---- the effects that paint over the clipped layers *)
(* ---- comp13 ---- *)
function LayerFxPaintShare(P: TLayerFxPass; X, Y: Integer): Double;
var
  Rd: TFxRender;
begin
  Result := 0;
  if (P = nil) or (P.Render = nil) then Exit;
  Rd := TFxRender(P.Render);
  if (X < Rd.WR.Left) or (X >= Rd.WR.Right) or (Y < Rd.WR.Top) or (Y >= Rd.WR.Bottom) then Exit;
  Result := Rd.Shape[(Y - Rd.WR.Top) * RectWidth(Rd.WR) + (X - Rd.WR.Left)] * Rd.Paint;
end;

function LayerFxHasOuter(P: TLayerFxPass): Boolean;
var
  Rd: TFxRender;
  K: Integer;
begin
  Result := False;
  if (P = nil) or (P.Render = nil) or RectIsEmpty(P.TB) then Exit;
  Rd := TFxRender(P.Render);
  for K := 0 to Rd.Layers.Count - 1 do
    if TFxLayer(Rd.Layers[K]).Outer and not TFxLayer(Rd.Layers[K]).Band then
    begin
      Result := True;
      Exit;
    end;
end;
(* ---- end comp13 ---- *)

procedure LayerFxOverClips8(P: TLayerFxPass; Seed: TRaster; const CR: TIntRect);
var
  Rd: TFxRender;
  X, Y, W, I: Integer;
  R, G, B, ARel: Double;
  D: PPixel;
  BR: TIntRect;
begin
  if (P = nil) or not P.SkipOver or (P.Render = nil) or RectIsEmpty(P.TB) then Exit;
  Rd := TFxRender(P.Render);
  W := RectWidth(Rd.WR);
  BR := IntersectIntRect(IntersectIntRect(P.TB, Rd.WR), CR);
  for Y := BR.Top to BR.Bottom - 1 do
  begin
    D := Seed.PixelPtr(BR.Left - CR.Left, Y - CR.Top);
    for X := BR.Left to BR.Right - 1 do
    begin
      if D^.A <> 0 then
      begin
        I := (Y - Rd.WR.Top) * W + (X - Rd.WR.Left);
        R := D^.R / 255;
        G := D^.G / 255;
        B := D^.B / 255;
        CanvasPixel(Rd, I, 1, False, R, G, B, ARel, 2);
        D^.R := ClampF255(R * 255);
        D^.G := ClampF255(G * 255);
        D^.B := ClampF255(B * 255);
      end;
      Inc(D);
    end;
  end;
end;

procedure LayerFxOverClips16(P: TLayerFxPass; Seed: TRaster16; const CR: TIntRect);
var
  Rd: TFxRender;
  X, Y, W, I: Integer;
  R, G, B, ARel: Double;
  D: PPixel16;
  BR: TIntRect;
begin
  if (P = nil) or not P.SkipOver or (P.Render = nil) or RectIsEmpty(P.TB) then Exit;
  Rd := TFxRender(P.Render);
  W := RectWidth(Rd.WR);
  BR := IntersectIntRect(IntersectIntRect(P.TB, Rd.WR), CR);
  for Y := BR.Top to BR.Bottom - 1 do
  begin
    D := Seed.PixelPtr(BR.Left - CR.Left, Y - CR.Top);
    for X := BR.Left to BR.Right - 1 do
    begin
      if D^.A <> 0 then
      begin
        I := (Y - Rd.WR.Top) * W + (X - Rd.WR.Left);
        R := D^.R / 65535;
        G := D^.G / 65535;
        B := D^.B / 65535;
        CanvasPixel(Rd, I, 1, False, R, G, B, ARel, 2);
        D^.R := ClampD65535(R * 65535);
        D^.G := ClampD65535(G * 65535);
        D^.B := ClampD65535(B * 65535);
      end;
      Inc(D);
    end;
  end;
end;
(* ---- end comp12 ---- *)

(* what goes below the object, onto Buf; the backdrop it goes over on its own *)
procedure PaintPass16(P: TLayerFxPass; Buf: TRaster16; const CR: TIntRect);
begin
  if RectIsEmpty(P.TB) then Exit;
  PaintOuter16(P, Buf, CR);
  if P.Separate then
  begin
    P.BR := IntersectIntRect(P.SR, CR);
    if not RectIsEmpty(P.BR) then
    begin
      P.Backdrop16 := TRaster16.Create(RectWidth(P.BR), RectHeight(P.BR));
      P.Backdrop16.CopyRect(Buf, IntRect(P.BR.Left - CR.Left, P.BR.Top - CR.Top,
        P.BR.Right - CR.Left, P.BR.Bottom - CR.Top), 0, 0);
    end;
  end;
end;

function LayerFxApply16(Prep: TLayerFxPass; Buf: TRaster16; const CR: TIntRect): TLayerFxPass;
begin
  Result := TLayerFxPass.Create;
  Result.Shared := True;
  Result.Styled := Prep.Styled;
  Result.Styled16 := Prep.Styled16;
  Result.OutL := Prep.OutL;
  Result.OutT := Prep.OutT;
  Result.Render := Prep.Render;
  Result.Fx := Prep.Fx;
  Result.Doc := Prep.Doc;
  Result.Opacity := Prep.Opacity;
  Result.Mask := Prep.Mask;
  Result.Separate := Prep.Separate;
  Result.Mode := Prep.Mode;
  Result.TB := Prep.TB;
  Result.SR := Prep.SR;
  Result.SpecFill := Prep.SpecFill;
  Result.SpecN := Prep.SpecN;
  Result.SpecF := Prep.SpecF;
  Result.SkipOver := Prep.SkipOver; (* comp12 *)
  Result.FoldFill := Prep.FoldFill; (* comp12 *)
  PaintPass16(Result, Buf, CR);
end;

function LayerFxBegin16(Doc: TImgDocument; O: TImgObject; Content: TRaster16; CL, CT: Integer;
  Mask: TLayerMask; Mode: TBlendMode; Opacity: Byte; Buf: TRaster16; const CR: TIntRect;
  SkipOver: Boolean): TLayerFxPass; (* comp12: SkipOver *)
begin
  Result := LayerFxPrepare16(Doc, O, Content, CL, CT, Mask, Mode, Opacity,
    IntRect(-(1 shl 29), -(1 shl 29), 1 shl 29, 1 shl 29), SkipOver); (* comp12: SkipOver *)
  try
    PaintPass16(Result, Buf, CR);
  except
    Result.Free;
    raise;
  end;
end;
(* ---- end hifx16 ---- *)

procedure LayerFxEnd16(P: TLayerFxPass; Buf: TRaster16; const CR: TIntRect);
var
  Rd: TFxRender;
  X, Y, W, I: Integer;
  S, B: TPixel16;
  D: PPixel16;
  Lc, Bd, Res: TBlendRGB;
  ResA: Double;
begin
  if not P.Separate or (P.Backdrop16 = nil) or (P.Styled16 = nil) then Exit;
  Rd := TFxRender(P.Render);
  W := RectWidth(Rd.WR);
  for Y := P.BR.Top to P.BR.Bottom - 1 do
  begin
    D := Buf.PixelPtr(P.BR.Left - CR.Left, Y - CR.Top);
    for X := P.BR.Left to P.BR.Right - 1 do
    begin
      S := P.Styled16.PixelPtr(X - P.OutL, Y - P.OutT)^; (* hifx16: OutL / OutT *)
      I := (Y - Rd.WR.Top) * W + (X - Rd.WR.Left);
      if (S.A <> 0) or AbsAt(Rd, I) then (* vecstroke: AbsAt *)
      begin
        B := P.Backdrop16.PixelPtr(X - P.BR.Left, Y - P.BR.Top)^;
        Lc.R := S.R / 65535; Lc.G := S.G / 65535; Lc.B := S.B / 65535;
        Bd.R := B.R / 65535; Bd.G := B.G / 65535; Bd.B := B.B / 65535;
        SeparatePixel(P, I, Lc, S.A / 65535, MaskAt(P.Mask, X, Y), Bd, B.A / 65535, Res, ResA);
        D^ := Px16(Res.R, Res.G, Res.B);
        D^.A := ClampD65535(ResA * 65535);
      end;
      Inc(D);
    end;
  end;
end;

(* ---- cmyk14 ---- *)
function LayerFxViewCount(P: TLayerFxPass): Integer;
begin
  Result := 0;
  if (P <> nil) and (P.Render <> nil) then Result := TFxRender(P.Render).Layers.Count;
end;

procedure LayerFxView(P: TLayerFxPass; K: Integer; out V: TFxLayerView);
var
  L: TFxLayer;
begin
  L := TFxLayer(TFxRender(P.Render).Layers[K]);
  V.Outer := L.Outer;
  V.Band := L.Band;
  V.Solid := L.Solid;
  V.AbsCov := L.AbsCov;
  V.Soft := L.Soft;
  V.Neutral := L.Neutral;
  V.Cut := L.Cut;
  V.OverClips := L.OverClips;
  V.Fold := L.Fold;
  V.Mode := L.Mode;
  V.Opacity := L.Opacity;
  V.Color := L.Color;
  V.Cov := L.Cov;
  V.Col := L.Col;
end;

function LayerFxViewRender(P: TLayerFxPass; out WR: TIntRect; out Shape: TFxSingleArray;
  out HasAbs, HasFold, Linear: Boolean): Boolean;
var
  Rd: TFxRender;
begin
  Result := (P <> nil) and (P.Render <> nil);
  WR := IntRect(0, 0, 0, 0);
  Shape := nil;
  HasAbs := False;
  HasFold := False;
  Linear := False;
  if not Result then Exit;
  Rd := TFxRender(P.Render);
  WR := Rd.WR;
  Shape := Rd.Shape;
  HasAbs := Rd.HasAbs;
  HasFold := Rd.HasFold;
  Linear := Rd.LinB <> nil;
end;
(* ---- end cmyk14 ---- *)

{ ====================================================================== }
{ .fxp chunk 'LYFX' and undo                                             }
{ ====================================================================== }

(* 'LYFX': entries of u32 index ($FFFFFFFF = the document: f64 global angle,
   f64 global altitude), u32 length, UTF-8 JSON (LayerFxToJson) *)

procedure PutU32LE(S: TStream; V: Cardinal);
var
  B: array[0..3] of Byte;
begin
  B[0] := V and $FF;
  B[1] := (V shr 8) and $FF;
  B[2] := (V shr 16) and $FF;
  B[3] := (V shr 24) and $FF;
  S.WriteBuffer(B, 4);
end;

function GetU32LE(const D: TBytes; P: Integer): Cardinal;
begin
  Result := Cardinal(D[P]) or (Cardinal(D[P + 1]) shl 8) or (Cardinal(D[P + 2]) shl 16) or
    (Cardinal(D[P + 3]) shl 24);
end;

procedure SaveFxChunk(Doc: TImgDocument; Data: TStream);
var
  I: Integer;
  B: TBytes;
  F: TLayerFx;
  V: Double;
begin
  if not DocHasLayerFx(Doc) and (Doc.FxGlobalAngle = 120) and (Doc.FxGlobalAltitude = 30) then Exit;
  PutU32LE(Data, $FFFFFFFF);
  PutU32LE(Data, 16);
  V := Doc.FxGlobalAngle;
  Data.WriteBuffer(V, 8);
  V := Doc.FxGlobalAltitude;
  Data.WriteBuffer(V, 8);
  for I := 0 to Doc.Count - 1 do
  begin
    F := ObjFx(Doc[I]);
    if F = nil then Continue;
    B := Utf8Bytes(LayerFxToJson(F, True));
    PutU32LE(Data, I);
    PutU32LE(Data, Length(B));
    if Length(B) > 0 then Data.WriteBuffer(B[0], Length(B));
  end;
end;

procedure LoadFxChunk(Doc: TImgDocument; const Data: TBytes; Ofs, Len: Integer);
var
  P, E, N: Integer;
  Idx: Cardinal;
  V: Double;
  F: TLayerFx;
begin
  P := Ofs;
  E := Ofs + Len;
  while P + 8 <= E do
  begin
    Idx := GetU32LE(Data, P);
    N := Integer(GetU32LE(Data, P + 4));
    Inc(P, 8);
    if (N < 0) or (P + N > E) then Exit;
    if Idx = $FFFFFFFF then
    begin
      if N >= 16 then
      begin
        Move(Data[P], V, 8);
        if not IsNan(V) then Doc.FxGlobalAngle := V;
        Move(Data[P + 8], V, 8);
        if not IsNan(V) then Doc.FxGlobalAltitude := V;
      end;
    end
    else if Integer(Idx) < Doc.Count then
    begin
      try
        F := LayerFxFromJson(Utf8String(Data, P, N));
        FreeAndNil(Doc[Idx].LayerFx);
        Doc[Idx].LayerFx := F;
      except
        (* a damaged entry: the object keeps no effects *)
      end;
    end;
    Inc(P, N);
  end;
end;

type
  TFxUndoData = class
  public
    Angle, Altitude: Double;
    List: TObjectList;  (* per object index: TLayerFx clone or nil *)
    constructor Create;
    destructor Destroy; override;
  end;

constructor TFxUndoData.Create;
begin
  inherited;
  List := TObjectList.Create(True);
end;

destructor TFxUndoData.Destroy;
begin
  List.Free;
  inherited;
end;

function FxUndoCapture(Doc: TImgDocument): TObject;
var
  U: TFxUndoData;
  I: Integer;
  F: TLayerFx;
begin
  U := TFxUndoData.Create;
  U.Angle := Doc.FxGlobalAngle;
  U.Altitude := Doc.FxGlobalAltitude;
  for I := 0 to Doc.Count - 1 do
  begin
    F := ObjFx(Doc[I]);
    if F = nil then U.List.Add(nil) else U.List.Add(F.Clone);
  end;
  Result := U;
end;

procedure FxUndoRestore(Doc: TImgDocument; Data: TObject);
var
  U: TFxUndoData;
  I: Integer;
begin
  if not (Data is TFxUndoData) then Exit;
  U := TFxUndoData(Data);
  Doc.FxGlobalAngle := U.Angle;
  Doc.FxGlobalAltitude := U.Altitude;
  for I := 0 to Doc.Count - 1 do
  begin
    FreeAndNil(Doc[I].LayerFx);
    if (I < U.List.Count) and (U.List[I] <> nil) then Doc[I].LayerFx := TLayerFx(U.List[I]).Clone;
  end;
end;


(* ---- vecshape ---- *)
procedure FxGradientPlane(E: TLayerEffect; const Box, WR: TIntRect; out Col, Alpha: TFxSingleArray);
begin
  GradientFill(E, Box, WR, Col, Alpha);
end;

procedure FxPatternPlane(E: TLayerEffect; AX, AY: Double; const WR: TIntRect; out Col, Alpha: TFxSingleArray);
begin
  PatternFill(E, AX, AY, WR, Col, Alpha);
end;
(* ---- end vecshape ---- *)

initialization
  RegisterFxpChunk('LYFX', SaveFxChunk, LoadFxChunk);
  RegisterUndoExtension(FxUndoCapture, FxUndoRestore);
end.
