unit ImgPaint;

(*
  FMXPaint - painting engine.
  Brush strokes (paint, airbrush, eraser, clone, smudge and the retouch
  brushes), flood fill, gradients, antialiased lines and shapes and the
  colour picker.

  Coordinate conventions
  - Every coordinate passed in is a DOCUMENT coordinate. The routines map
    it onto the active object's raster through Obj.Left / Obj.Top and clip
    to that raster; a raster is never grown.
  - Point based input (brush positions, line end points, polygon vertices,
    gradient end points) uses "pixel centres on integers": pixel (I, J) is
    sampled at (I, J). Integer mouse positions therefore give crisp
    results.
  - TIntRect based input (rectangles, ellipses) is an area: the rectangle
    covers the pixels Left..Right-1 / Top..Bottom-1 exactly.
  - If the document has a selection (checked once per operation), the
    per-pixel coverage is multiplied by the mask value at the document
    coordinate; pixels outside the document are then unselected.
  - Painting on a locked or invisible object does nothing.

  Notification
  - The stand-alone routines call Doc.Changed once when they changed
    something.
  - TBrushEngine calls Doc.Changed in StrokeEnd (and also after each
    StrokeTo when NotifyEachSegment is True). Use DirtyRect to repaint
    only the touched area while a stroke is in progress.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, Contnrs, ImgCore;

type
  (* tkHeal: like tkClone while dragging, then a Poisson heal of the whole
     stroke at StrokeEnd. tkSpotHeal: needs no source; the stroke shows a
     grey tint while dragging and is healed from its surroundings at StrokeEnd. *)
  TToolKind = (tkPaint, tkAirbrush, tkEraser, tkClone, tkSmudge, tkBlurBrush, tkSharpenBrush,
               tkLighten, tkDarken, tkTint, tkColorReplace,
               tkHeal, tkSpotHeal);  (* healing brushes: see ImgHeal *)
  TBrushShape = (bsRound, bsSquare, bsHorzSlash, bsVertSlash, bsDiagSlash);

  TBrushSettings = record
    Size: Single;       (* diameter px, 1..500 *)
    Hardness: Single;   (* 0..1, 1 = hard edge *)
    Opacity: Byte;      (* max per-stroke opacity *)
    Flow: Byte;         (* per-dab strength, used by airbrush/smudge/retouch *)
    Spacing: Single;    (* fraction of Size between dabs, e.g. 0.15 *)
    Shape: TBrushShape;
    Color: TPixel;      (* primary colour *)
  end;

  TByteDynArray = array of Byte;

  TPaintTarget = class; (* hipaint *)

  TBrushEngine = class
  private
    FDoc: TImgDocument;
    FObj: TImgObject;
    FStroking: Boolean;      (* between StrokeBegin and StrokeEnd *)
    FActive: Boolean;        (* stroke in progress and the object is paintable *)
    FTool: TToolKind;        (* tool and settings frozen at StrokeBegin *)
    FS: TBrushSettings;
    FW, FH, FOX, FOY: Integer;
    FDocW, FDocH: Integer;
    FHasSel: Boolean;
    FMask: TMask;
    FIsBackground: Boolean;
    FOrig: TPixelDynArray;   (* stroke-start snapshot of the raster *)
    FCov: TByteDynArray;     (* per-stroke coverage *)
    FTmp: TPixelDynArray;    (* scratch for blur / sharpen *)
    FTmpX0, FTmpY0, FTmpW, FTmpH: Integer;
    FSmudge: TPixelDynArray; (* smudge carry buffer *)
    FSmudgeValid: array of Boolean;
    FSmudgeW: Integer;
    FSmX0, FSmY0: Integer;
    FLastX, FLastY: Single;
    FCarry: Single;          (* distance travelled since the last dab *)
    FDirty: TIntRect;
    FCloneSrcX, FCloneSrcY: Integer;
    FClonePending, FCloneValid: Boolean;
    FCloneDX, FCloneDY: Integer;
    FReplaceTarget: TPixel;
    FReplaceTargetSet: Boolean;
    FTintH, FTintS: Single;
    (* dab geometry *)
    FR, FT, FHard: Single;
    FTarget: TPaintTarget;   (* hipaint: depth-specific pixel target, nil = the 8-bit code below *)
    procedure AddDirty(const R: TIntRect);
    function DabCoverage(DX, DY: Single): Integer;
    procedure Dab(CX, CY: Single);
    procedure ApplyPixel(Idx, X, Y, C: Integer);
    procedure PrepareTemp(X0, Y0, X1, Y1: Integer);
    procedure FreeBuffers;
    procedure FinishHeal;
  public
    Tool: TToolKind;
    Settings: TBrushSettings;
    (* extras *)
    EraseColor: TPixel;          (* what the eraser paints on Objects[0]; default white *)
    ReplaceTolerance: Integer;   (* tkColorReplace: 0..255, default 48 *)
    NotifyEachSegment: Boolean;  (* call Doc.Changed after every StrokeTo; default False *)
    constructor Create(ADoc: TImgDocument);
    destructor Destroy; override;
    procedure SetDocument(ADoc: TImgDocument);
    procedure SetCloneSource(DocX, DocY: Integer); (* source point; the offset is fixed at the first StrokeBegin after this *)
    procedure StrokeBegin(X, Y: Single);
    procedure StrokeTo(X, Y: Single);
    procedure StrokeEnd;
    function DirtyRect: TIntRect;  (* doc coords touched since ResetDirty *)
    procedure ResetDirty;
    (* extras *)
    procedure StrokeHold;          (* one more dab at the current position (airbrush dwell, call from a timer) *)
    function IsStroking: Boolean;
    function HasCloneSource: Boolean;
    procedure GetCloneOffset(out DX, DY: Integer); (* source minus destination; fixed at the first clone StrokeBegin after SetCloneSource *)
    (* source point state for drawing the source cursor: Pending = the
       source point (SrcX, SrcY) is set but no stroke has fixed the offset
       yet; otherwise (DX, DY) is the aligned offset. False = no source *)
    function GetCloneState(out Pending: Boolean; out SrcX, SrcY, DX, DY: Integer): Boolean;
    function SpacingPx: Single;    (* distance between dabs for the current Settings *)
    property Document: TImgDocument read FDoc;
  end;

  TGradientKind = (gkLinear, gkRadial, gkConical, gkSquare, gkDiamond, gkMirrorLinear);

  (* ---- hipaint: depth-specific targets ----
     TBrushEngine owns everything that does not depend on the pixel format:
     the frozen tool and settings, the dab spacing along the stroke, the dab
     rectangle clipped to the object and the selection, and the dirty
     rectangle. Per-pixel work is done by the built-in 8-bit code, unless
     PaintTargetFactory returns a target at StrokeBegin (ImgHiPaint does for
     16-bit documents): the engine then hands every dab to Target.Dab and
     allocates none of its 8-bit buffers. The protected accessors give a
     subclass in another unit read access to the engine's stroke state. *)
  TPaintTarget = class
  protected
    FEngine: TBrushEngine;
    function Doc: TImgDocument;
    function Obj: TImgObject;
    function Tool: TToolKind;                 (* frozen at StrokeBegin *)
    function Settings: TBrushSettings;        (* frozen and clamped at StrokeBegin *)
    function Radius: Single;                  (* FS.Size / 2 *)
    function SlashHalfWidth: Single;          (* half thickness of the slash shapes *)
    function Hardness: Single;
    function HasSel: Boolean;
    function SelMask: TMask;
    function IsBackground: Boolean;
    function EraseColor: TPixel;
    function ReplaceTolerance: Integer;
    procedure CloneOffset(out DX, DY: Integer);
    procedure TintHS(out H, S: Single);
    procedure AddDirtyRaster(X0, Y0, X1, Y1: Integer); (* raster coords, inclusive *)
  public
    constructor Create(AEngine: TBrushEngine); virtual;
    (* one dab centred at raster (RX, RY); X0..X1 / Y0..Y1 (inclusive, raster
       coordinates) is the clipped area it may touch (empty when X0 > X1) *)
    procedure Dab(RX, RY: Single; X0, Y0, X1, Y1: Integer); virtual; abstract;
    (* at StrokeEnd, after the last dab, while the stroke state is still
       valid (the healing brushes solve here) *)
    procedure StrokeFinished; virtual;
  end;
  (* returns nil to use the 8-bit code (also for tools the target does not know) *)
  TPaintTargetFactory = function(Engine: TBrushEngine): TPaintTarget;
  (* the stand-alone fills and shapes: True when the hook did the work *)
  TPaintCoverageHook = function(Doc: TImgDocument; X0, Y0, W, H: Integer;
    const Data: TByteDynArray; const Color: TPixel; Opacity: Byte): Boolean;
  TPaintFloodHook = function(Doc: TImgDocument; const Region: TIntRect;
    const Filled: TByteDynArray; const Color: TPixel; Opacity: Byte): Boolean;
  TPaintGradientHook = function(Doc: TImgDocument; X1, Y1, X2, Y2: Single; const C1, C2: TPixel;
    Kind: TGradientKind; Opacity: Byte; Repeats: Integer): Boolean;

var
  PaintTargetFactory: TPaintTargetFactory = nil;
  PaintCoverageHook: TPaintCoverageHook = nil;   (* lines, rectangles, ellipses, polygons *)
  PaintFloodHook: TPaintFloodHook = nil;         (* flood fill, after the region is found *)
  PaintGradientHook: TPaintGradientHook = nil;
  (* ---- end hipaint ---- *)

function DefaultBrushSettings: TBrushSettings;

procedure FloodFill(Doc: TImgDocument; X, Y: Integer; const Color: TPixel; Tolerance: Integer;
  Opacity: Byte; SampleComposite: Boolean);
procedure GradientFill(Doc: TImgDocument; X1, Y1, X2, Y2: Single; const C1, C2: TPixel;
  Kind: TGradientKind; Opacity: Byte; Repeats: Integer = 1);
procedure DrawLine(Doc: TImgDocument; X1, Y1, X2, Y2, LineWidth: Single; const Color: TPixel; Opacity: Byte);
procedure DrawRectShape(Doc: TImgDocument; const R: TIntRect; Filled: Boolean; LineWidth: Single; const Color: TPixel; Opacity: Byte);
procedure DrawEllipseShape(Doc: TImgDocument; const R: TIntRect; Filled: Boolean; LineWidth: Single; const Color: TPixel; Opacity: Byte);
procedure DrawPolygonShape(Doc: TImgDocument; const Pts: TFPointArray; Filled: Boolean; LineWidth: Single; const Color: TPixel; Opacity: Byte);
function PickColor(Doc: TImgDocument; X, Y: Integer; SampleComposite: Boolean): TPixel;

(* extras *)
function ToolKindName(T: TToolKind): string;
function BrushShapeName(S: TBrushShape): string;
function GradientKindName(K: TGradientKind): string;
(* Alpha-correct (premultiplied) mix of A towards B, T = 0..255 *)
function MixPixelPremul(const A, B: TPixel; T: Integer): TPixel;
(* Composite colour of the visible objects at one document pixel *)
function CompositePixelAt(Doc: TImgDocument; X, Y: Integer): TPixel;
(* True when the active object exists, is visible and not locked *)
function CanPaintActive(Doc: TImgDocument): Boolean;

implementation

uses
  ImgHeal;

type
  TByteArr = array[0..MaxInt - 1] of Byte;
  PByteArr = ^TByteArr;
  TSingleDynArray = array of Single;

const
  Bayer4: array[0..3, 0..3] of Byte = (
    (0, 8, 2, 10),
    (12, 4, 14, 6),
    (3, 11, 1, 9),
    (15, 7, 13, 5));

(* ---------- helpers ---------- *)

function DefaultBrushSettings: TBrushSettings;
begin
  Result.Size := 20;
  Result.Hardness := 0.8;
  Result.Opacity := 255;
  Result.Flow := 128;
  Result.Spacing := 0.15;
  Result.Shape := bsRound;
  Result.Color := clBlackPx;
end;

function ToolKindName(T: TToolKind): string;
const
  Names: array[TToolKind] of string = ('Paint', 'Airbrush', 'Eraser', 'Clone',
    'Smudge', 'Blur', 'Sharpen', 'Lighten', 'Darken', 'Tint', 'Color Replace',
    'Healing', 'Spot Healing');
begin
  Result := Names[T];
end;

function BrushShapeName(S: TBrushShape): string;
const
  Names: array[TBrushShape] of string = ('Round', 'Square', 'Horizontal Slash',
    'Vertical Slash', 'Diagonal Slash');
begin
  Result := Names[S];
end;

function GradientKindName(K: TGradientKind): string;
const
  Names: array[TGradientKind] of string = ('Linear', 'Radial', 'Conical',
    'Square', 'Diamond', 'Mirrored Linear');
begin
  Result := Names[K];
end;

function ClampF(V, Lo, Hi: Single): Single; inline;
begin
  if V < Lo then Result := Lo
  else if V > Hi then Result := Hi
  else Result := V;
end;

function MixPixelPremul(const A, B: TPixel; T: Integer): TPixel;
var
  WA, WB, Den: Integer;
begin
  if T <= 0 then Exit(A);
  if T >= 255 then Exit(B);
  WA := A.A * (255 - T);
  WB := B.A * T;
  Den := WA + WB;
  if Den = 0 then
  begin
    (* both transparent: keep straight colour interpolation, alpha 0 *)
    Result := LerpPixel(A, B, T);
    Result.A := 0;
    Exit;
  end;
  Result.R := (A.R * WA + B.R * WB + Den div 2) div Den;
  Result.G := (A.G * WA + B.G * WB + Den div 2) div Den;
  Result.B := (A.B * WA + B.B * WB + Den div 2) div Den;
  Result.A := (Den + 127) div 255;
end;

function CanPaintActive(Doc: TImgDocument): Boolean;
var
  Obj: TImgObject;
begin
  Result := False;
  if Doc = nil then Exit;
  Obj := Doc.Active;
  if Obj = nil then Exit;
  Result := Obj.Visible and not Obj.Locked and (Obj.Raster.Width > 0) and (Obj.Raster.Height > 0);
end;

function CompositePixelAt(Doc: TImgDocument; X, Y: Integer): TPixel;
var
  I: Integer;
  Obj: TImgObject;
  S: TPixel;
  One: TRaster;
begin
  Result := clTransparentPx;
  if (X < 0) or (Y < 0) or (X >= Doc.Width) or (Y >= Doc.Height) then Exit;
  for I := 0 to Doc.Count - 1 do
  begin
    Obj := Doc[I];
    if not Obj.Visible then Continue;
    (* ---- adjustment layers ---- *)
    if Obj.IsAdjustment then
    begin
      One := TRaster.Create(1, 1);
      try
        One.Pixels[0, 0] := Result;
        Obj.ApplyAdjustment(One, X, Y, One.BoundsRect);
        Result := One.Pixels[0, 0];
      finally
        One.Free;
      end;
      Continue;
    end;
    (* ---- end adjustment layers ---- *)
    if not Obj.Raster.InBounds(X - Obj.Left, Y - Obj.Top) then Continue;
    S := Obj.Raster.PixelPtr(X - Obj.Left, Y - Obj.Top)^;
    if S.A <> 0 then
      if Doc.BlendTrunc8 then BlendPixelTruncAt(Result, S, Obj.BlendMode, Obj.Opacity, X, Y) (* prec14 *)
      else BlendPixelLayerAt(Result, S, Obj.BlendMode, Obj.Opacity, X, Y); (* prec14: as the compositors *)
  end;
end;

function PickColor(Doc: TImgDocument; X, Y: Integer; SampleComposite: Boolean): TPixel;
var
  Obj: TImgObject;
begin
  Result := clTransparentPx;
  if Doc = nil then Exit;
  if SampleComposite then
    Result := CompositePixelAt(Doc, X, Y)
  else
  begin
    Obj := Doc.Active;
    if Obj <> nil then Result := Obj.Raster[X - Obj.Left, Y - Obj.Top];
  end;
end;

(* ---------- coverage buffers for shapes ---------- *)

type
  TCoverage = record
    X0, Y0, W, H: Integer;  (* document coordinates of Data[0] *)
    Data: TByteDynArray;
  end;

(* Target area for a shape: Bounds (doc coords) clipped to the active
   object's raster and, when there is a selection, to the document *)
function PrepareCoverage(Doc: TImgDocument; const Bounds: TIntRect; out Cov: TCoverage): Boolean;
var
  R: TIntRect;
begin
  Result := False;
  Cov.W := 0; Cov.H := 0; Cov.Data := nil;
  if not CanPaintActive(Doc) then Exit;
  R := IntersectIntRect(Bounds, Doc.Active.DocRect);
  if RectIsEmpty(R) then Exit;
  Cov.X0 := R.Left; Cov.Y0 := R.Top;
  Cov.W := RectWidth(R); Cov.H := RectHeight(R);
  SetLength(Cov.Data, Cov.W * Cov.H);
  Result := True;
end;

(* Composites Color through the coverage onto the active object *)
procedure ApplyCoverage(Doc: TImgDocument; const Cov: TCoverage; const Color: TPixel; Opacity: Byte);
var
  Obj: TImgObject;
  HasSel, Any: Boolean;
  X, Y, DX, DY, C, M: Integer;
  Src: PByteArr;
  Row: PPixelArray;
  MRow: PByteArr;
begin
  if (Cov.W <= 0) or (Cov.H <= 0) or (Opacity = 0) or (Color.A = 0) then Exit;
  (* ---- hipaint ---- *)
  if Assigned(PaintCoverageHook) and
    PaintCoverageHook(Doc, Cov.X0, Cov.Y0, Cov.W, Cov.H, Cov.Data, Color, Opacity) then Exit;
  (* ---- end hipaint ---- *)
  Obj := Doc.Active;
  HasSel := Doc.HasSelection;
  Any := False;
  MRow := nil;
  for Y := 0 to Cov.H - 1 do
  begin
    DY := Cov.Y0 + Y;
    if HasSel then
    begin
      if (DY < 0) or (DY >= Doc.Height) then Continue;
      MRow := PByteArr(Doc.Mask.RowPtr(DY));
    end;
    Src := PByteArr(@Cov.Data[Y * Cov.W]);
    Row := Obj.Raster.Scanline(DY - Obj.Top);
    for X := 0 to Cov.W - 1 do
    begin
      C := Src^[X];
      if C = 0 then Continue;
      DX := Cov.X0 + X;
      if HasSel then
      begin
        if (DX < 0) or (DX >= Doc.Width) then Continue;
        M := MRow^[DX];
        if M = 0 then Continue;
        C := (C * M + 127) div 255;
      end;
      C := (C * Opacity + 127) div 255;
      if C = 0 then Continue;
      BlendPixel(Row^[DX - Obj.Left], Color, bmNormal, C);
      Any := True;
    end;
  end;
  if Any then Doc.Changed;
end;

procedure CovMax(var Cov: TCoverage; Idx: Integer; V: Single); inline;
var
  B: Integer;
begin
  if V <= 0 then Exit;
  if V >= 1 then B := 255 else B := Round(V * 255);
  if B > Cov.Data[Idx] then Cov.Data[Idx] := B;
end;

(* Antialiased capsule (round caps) of half width HW into Cov, max-combined.
   Point convention: pixel (I, J) is sampled at (I, J). *)
procedure CapsuleCoverage(var Cov: TCoverage; X1, Y1, X2, Y2, HW, Scale: Single);
var
  X, Y, BX0, BY0, BX1, BY1: Integer;
  DX, DY, L2, T, PX, PY, D: Single;
begin
  BX0 := Max(Cov.X0, Floor(Min(X1, X2) - HW - 1));
  BY0 := Max(Cov.Y0, Floor(Min(Y1, Y2) - HW - 1));
  BX1 := Min(Cov.X0 + Cov.W - 1, Ceil(Max(X1, X2) + HW + 1));
  BY1 := Min(Cov.Y0 + Cov.H - 1, Ceil(Max(Y1, Y2) + HW + 1));
  DX := X2 - X1; DY := Y2 - Y1;
  L2 := DX * DX + DY * DY;
  for Y := BY0 to BY1 do
    for X := BX0 to BX1 do
    begin
      PX := X - X1; PY := Y - Y1;
      if L2 > 1E-9 then
      begin
        T := (PX * DX + PY * DY) / L2;
        if T < 0 then T := 0 else if T > 1 then T := 1;
        PX := PX - T * DX; PY := PY - T * DY;
      end;
      D := Sqrt(PX * PX + PY * PY);
      CovMax(Cov, (Y - Cov.Y0) * Cov.W + (X - Cov.X0), ClampF(HW - D + 0.5, 0, 1) * Scale);
    end;
end;

procedure DrawLine(Doc: TImgDocument; X1, Y1, X2, Y2, LineWidth: Single; const Color: TPixel; Opacity: Byte);
var
  Cov: TCoverage;
  HW, Scale: Single;
  B: TIntRect;
begin
  if LineWidth <= 0 then Exit;
  if LineWidth < 1 then begin HW := 0.5; Scale := LineWidth; end
  else begin HW := LineWidth / 2; Scale := 1; end;
  B := IntRect(Floor(Min(X1, X2) - HW - 1), Floor(Min(Y1, Y2) - HW - 1),
    Ceil(Max(X1, X2) + HW + 1) + 1, Ceil(Max(Y1, Y2) + HW + 1) + 1);
  if not PrepareCoverage(Doc, B, Cov) then Exit;
  CapsuleCoverage(Cov, X1, Y1, X2, Y2, HW, Scale);
  ApplyCoverage(Doc, Cov, Color, Opacity);
end;

function Overlap1D(A0, A1, B0, B1: Single): Single; inline;
begin
  Result := Min(A1, B1) - Max(A0, B0);
  if Result < 0 then Result := 0;
end;

procedure DrawRectShape(Doc: TImgDocument; const R: TIntRect; Filled: Boolean; LineWidth: Single; const Color: TPixel; Opacity: Byte);
var
  Cov: TCoverage;
  X, Y: Integer;
  IL, IT, IR, IB, V, VI: Single;
  HasInner: Boolean;
begin
  if RectIsEmpty(R) then Exit;
  if (not Filled) and (LineWidth <= 0) then Exit;
  if not PrepareCoverage(Doc, R, Cov) then Exit;
  IL := R.Left + LineWidth; IT := R.Top + LineWidth;
  IR := R.Right - LineWidth; IB := R.Bottom - LineWidth;
  HasInner := (not Filled) and (IR > IL) and (IB > IT);
  for Y := Cov.Y0 to Cov.Y0 + Cov.H - 1 do
    for X := Cov.X0 to Cov.X0 + Cov.W - 1 do
    begin
      V := 1; (* pixel lies inside R: Cov is clipped to R *)
      if HasInner then
      begin
        VI := Overlap1D(X, X + 1, IL, IR) * Overlap1D(Y, Y + 1, IT, IB);
        V := V - VI;
      end;
      CovMax(Cov, (Y - Cov.Y0) * Cov.W + (X - Cov.X0), V);
    end;
  ApplyCoverage(Doc, Cov, Color, Opacity);
end;

(* approximate signed distance (pixels) to the ellipse with radii A, B *)
function EllipseDist(DX, DY, A, B: Single): Single; inline;
var
  F, GX, GY, G: Single;
begin
  F := (DX * DX) / (A * A) + (DY * DY) / (B * B) - 1;
  GX := 2 * DX / (A * A);
  GY := 2 * DY / (B * B);
  G := Sqrt(GX * GX + GY * GY);
  if G < 1E-6 then Result := -Min(A, B)
  else Result := F / G;
end;

procedure DrawEllipseShape(Doc: TImgDocument; const R: TIntRect; Filled: Boolean; LineWidth: Single; const Color: TPixel; Opacity: Byte);
var
  Cov: TCoverage;
  X, Y: Integer;
  CX, CY, A, B, AI, BI, PX, PY, V, VI: Single;
  HasInner: Boolean;
begin
  if RectIsEmpty(R) then Exit;
  if (not Filled) and (LineWidth <= 0) then Exit;
  if not PrepareCoverage(Doc, R, Cov) then Exit;
  A := RectWidth(R) / 2; B := RectHeight(R) / 2;
  CX := R.Left + A; CY := R.Top + B;
  AI := A - LineWidth; BI := B - LineWidth;
  HasInner := (not Filled) and (AI > 0) and (BI > 0);
  for Y := Cov.Y0 to Cov.Y0 + Cov.H - 1 do
    for X := Cov.X0 to Cov.X0 + Cov.W - 1 do
    begin
      PX := X + 0.5 - CX; PY := Y + 0.5 - CY;
      V := ClampF(0.5 - EllipseDist(PX, PY, A, B), 0, 1);
      if (V > 0) and HasInner then
      begin
        VI := ClampF(0.5 - EllipseDist(PX, PY, AI, BI), 0, 1);
        V := V - VI;
      end;
      CovMax(Cov, (Y - Cov.Y0) * Cov.W + (X - Cov.X0), V);
    end;
  ApplyCoverage(Doc, Cov, Color, Opacity);
end;

(* Antialiased non-zero polygon fill: 4 sub-scanlines per row with exact
   horizontal span coverage. Point convention. *)
procedure PolygonFillCoverage(var Cov: TCoverage; const Pts: TFPointArray);
const
  SubRows = 4;
type
  TCross = record X: Single; Dir: Integer; end;
var
  Acc: TSingleDynArray;
  Cross: array of TCross;
  NC, I, J, K, N, Y, S, Wind, IA, IB: Integer;
  SY, X1, Y1, X2, Y2, UA, UB, Wt: Single;
  Tmp: TCross;

  procedure AddSpan(XA, XB: Single);
  var
    Q: Integer;
  begin
    UA := XA + 0.5 - Cov.X0;
    UB := XB + 0.5 - Cov.X0;
    if UA < 0 then UA := 0;
    if UB > Cov.W then UB := Cov.W;
    if UB <= UA then Exit;
    IA := Floor(UA); IB := Floor(UB);
    if IA = IB then
    begin
      if IA < Cov.W then Acc[IA] := Acc[IA] + (UB - UA) * Wt;
      Exit;
    end;
    Acc[IA] := Acc[IA] + (IA + 1 - UA) * Wt;
    for Q := IA + 1 to IB - 1 do Acc[Q] := Acc[Q] + Wt;
    if IB < Cov.W then Acc[IB] := Acc[IB] + (UB - IB) * Wt;
  end;

begin
  N := Length(Pts);
  if N < 3 then Exit;
  SetLength(Acc, Cov.W);
  SetLength(Cross, N);
  Wt := 1 / SubRows;
  for Y := Cov.Y0 to Cov.Y0 + Cov.H - 1 do
  begin
    for I := 0 to Cov.W - 1 do Acc[I] := 0;
    for S := 0 to SubRows - 1 do
    begin
      SY := Y - 0.5 + (S + 0.5) / SubRows;
      NC := 0;
      for I := 0 to N - 1 do
      begin
        J := (I + 1) mod N;
        X1 := Pts[I].X; Y1 := Pts[I].Y; X2 := Pts[J].X; Y2 := Pts[J].Y;
        if Y1 = Y2 then Continue;
        if ((SY >= Y1) and (SY < Y2)) or ((SY >= Y2) and (SY < Y1)) then
        begin
          Cross[NC].X := X1 + (SY - Y1) * (X2 - X1) / (Y2 - Y1);
          if Y2 > Y1 then Cross[NC].Dir := 1 else Cross[NC].Dir := -1;
          Inc(NC);
        end;
      end;
      (* insertion sort, NC is small *)
      for I := 1 to NC - 1 do
      begin
        Tmp := Cross[I];
        K := I - 1;
        while (K >= 0) and (Cross[K].X > Tmp.X) do
        begin
          Cross[K + 1] := Cross[K];
          Dec(K);
        end;
        Cross[K + 1] := Tmp;
      end;
      Wind := 0;
      for I := 0 to NC - 2 do
      begin
        Inc(Wind, Cross[I].Dir);
        if Wind <> 0 then AddSpan(Cross[I].X, Cross[I + 1].X);
      end;
    end;
    for I := 0 to Cov.W - 1 do
      CovMax(Cov, (Y - Cov.Y0) * Cov.W + I, Acc[I]);
  end;
end;

procedure DrawPolygonShape(Doc: TImgDocument; const Pts: TFPointArray; Filled: Boolean; LineWidth: Single; const Color: TPixel; Opacity: Byte);
var
  Cov: TCoverage;
  I, N: Integer;
  MinX, MinY, MaxX, MaxY, HW, Scale: Single;
begin
  N := Length(Pts);
  if N = 0 then Exit;
  if (not Filled) and (LineWidth <= 0) then Exit;
  MinX := Pts[0].X; MaxX := MinX; MinY := Pts[0].Y; MaxY := MinY;
  for I := 1 to N - 1 do
  begin
    MinX := Min(MinX, Pts[I].X); MaxX := Max(MaxX, Pts[I].X);
    MinY := Min(MinY, Pts[I].Y); MaxY := Max(MaxY, Pts[I].Y);
  end;
  if LineWidth < 1 then begin HW := 0.5; Scale := Max(0, LineWidth); end
  else begin HW := LineWidth / 2; Scale := 1; end;
  if Filled then begin HW := 0; Scale := 0; end;
  if not PrepareCoverage(Doc, IntRect(Floor(MinX - HW - 2), Floor(MinY - HW - 2),
    Ceil(MaxX + HW + 2) + 1, Ceil(MaxY + HW + 2) + 1), Cov) then Exit;
  if Filled then
  begin
    if N >= 3 then PolygonFillCoverage(Cov, Pts);
  end
  else if N = 1 then
    CapsuleCoverage(Cov, Pts[0].X, Pts[0].Y, Pts[0].X, Pts[0].Y, HW, Scale)
  else if N = 2 then
    CapsuleCoverage(Cov, Pts[0].X, Pts[0].Y, Pts[1].X, Pts[1].Y, HW, Scale)
  else
    for I := 0 to N - 1 do
      CapsuleCoverage(Cov, Pts[I].X, Pts[I].Y, Pts[(I + 1) mod N].X, Pts[(I + 1) mod N].Y, HW, Scale);
  ApplyCoverage(Doc, Cov, Color, Opacity);
end;

(* ---------- flood fill ---------- *)

function PixelDistance(const A, B: TPixel): Integer; inline;
var
  D, MA: Integer;
begin
  Result := Abs(Integer(A.A) - B.A);
  MA := Min(A.A, B.A);
  if MA = 0 then Exit;
  D := Max(Abs(Integer(A.R) - B.R), Max(Abs(Integer(A.G) - B.G), Abs(Integer(A.B) - B.B)));
  D := (D * MA + 127) div 255;
  if D > Result then Result := D;
end;

procedure FloodFill(Doc: TImgDocument; X, Y: Integer; const Color: TPixel; Tolerance: Integer;
  Opacity: Byte; SampleComposite: Boolean);
var
  Obj: TImgObject;
  Comp: TRaster;
  HasSel: Boolean;
  Region: TIntRect;  (* raster coordinates *)
  RW, RH, RX, RY, L, R, I, J, YY, SP, Idx, C, M: Integer;
  Filled: TByteDynArray;
  Stack: array of Integer;
  Seed: TPixel;
  Row: PPixelArray;
  Any: Boolean;

  function Sample(PX, PY: Integer): TPixel;  (* raster coords *)
  begin
    if SampleComposite then
      Result := Comp.PixelPtr(PX + Obj.Left, PY + Obj.Top)^
    else
      Result := Obj.Raster.PixelPtr(PX, PY)^;
  end;

  function Fillable(PX, PY: Integer): Boolean;  (* raster coords, inside Region *)
  begin
    if Filled[(PY - Region.Top) * RW + (PX - Region.Left)] <> 0 then Exit(False);
    if HasSel and (PByteArr(Doc.Mask.RowPtr(PY + Obj.Top))^[PX + Obj.Left] = 0) then Exit(False);
    Result := PixelDistance(Sample(PX, PY), Seed) <= Tolerance;
  end;

  procedure Push(PX, PY: Integer);
  begin
    if SP + 2 > Length(Stack) then SetLength(Stack, Length(Stack) * 2 + 64);
    Stack[SP] := PX; Stack[SP + 1] := PY;
    Inc(SP, 2);
  end;

  procedure ScanRow(PY: Integer);
  var
    Q: Integer;
    InRun: Boolean;
  begin
    if (PY < Region.Top) or (PY >= Region.Bottom) then Exit;
    InRun := False;
    for Q := L to R do
    begin
      if Fillable(Q, PY) then
      begin
        if not InRun then begin Push(Q, PY); InRun := True; end;
      end
      else
        InRun := False;
    end;
  end;

begin
  if not CanPaintActive(Doc) or (Opacity = 0) then Exit;
  Obj := Doc.Active;
  HasSel := Doc.HasSelection;
  Region := Obj.Raster.BoundsRect;
  if SampleComposite or HasSel then
    Region := IntersectIntRect(Region, IntRect(-Obj.Left, -Obj.Top, Doc.Width - Obj.Left, Doc.Height - Obj.Top));
  RX := X - Obj.Left; RY := Y - Obj.Top;
  if RectIsEmpty(Region) or (RX < Region.Left) or (RY < Region.Top) or
    (RX >= Region.Right) or (RY >= Region.Bottom) then Exit;
  RW := RectWidth(Region); RH := RectHeight(Region);
  Comp := nil;
  try
    if SampleComposite then
    begin
      Comp := TRaster.Create(Doc.Width, Doc.Height);
      Doc.Composite(Comp, False);
    end;
    SetLength(Filled, RW * RH);
    Seed := Sample(RX, RY);
    if not Fillable(RX, RY) then Exit;
    SP := 0;
    Push(RX, RY);
    while SP > 0 do
    begin
      Dec(SP, 2);
      L := Stack[SP]; YY := Stack[SP + 1];
      if not Fillable(L, YY) then Continue;
      R := L;
      while (L - 1 >= Region.Left) and Fillable(L - 1, YY) do Dec(L);
      while (R + 1 < Region.Right) and Fillable(R + 1, YY) do Inc(R);
      for I := L to R do Filled[(YY - Region.Top) * RW + (I - Region.Left)] := 1;
      ScanRow(YY - 1);
      ScanRow(YY + 1);
    end;
    (* ---- hipaint ---- *)
    if Assigned(PaintFloodHook) and PaintFloodHook(Doc, Region, Filled, Color, Opacity) then Exit;
    (* ---- end hipaint ---- *)
    (* composite *)
    Any := False;
    for J := 0 to RH - 1 do
    begin
      Row := Obj.Raster.Scanline(J + Region.Top);
      for I := 0 to RW - 1 do
      begin
        Idx := J * RW + I;
        if Filled[Idx] = 0 then Continue;
        C := Opacity;
        if HasSel then
        begin
          M := PByteArr(Doc.Mask.RowPtr(J + Region.Top + Obj.Top))^[I + Region.Left + Obj.Left];
          C := (C * M + 127) div 255;
        end;
        if C = 0 then Continue;
        BlendPixel(Row^[I + Region.Left], Color, bmNormal, C);
        Any := True;
      end;
    end;
    if Any then Doc.Changed;
  finally
    Comp.Free;
  end;
end;

(* ---------- gradients ---------- *)

procedure GradientFill(Doc: TImgDocument; X1, Y1, X2, Y2: Single; const C1, C2: TPixel;
  Kind: TGradientKind; Opacity: Byte; Repeats: Integer);
var
  Obj: TImgObject;
  HasSel: Boolean;
  Area: TIntRect;  (* doc coords *)
  X, Y, M, C: Integer;
  DX, DY, Len, Len2, UX, UY, PX, PY, U, V, T, S, Th, Base, Dith: Single;
  P: TPixel;
  Row: PPixelArray;
  MRow: PByteArr;
  Any: Boolean;

  function Chan(A, B: Byte): Byte;
  var
    F: Single;
    Q: Integer;
  begin
    F := A + (Integer(B) - A) * T + Dith;
    Q := Floor(F);
    if Q < 0 then Q := 0 else if Q > 255 then Q := 255;
    Result := Q;
  end;

begin
  if not CanPaintActive(Doc) or (Opacity = 0) then Exit;
  if Repeats < 1 then Repeats := 1;
  (* ---- hipaint ---- *)
  if Assigned(PaintGradientHook) and
    PaintGradientHook(Doc, X1, Y1, X2, Y2, C1, C2, Kind, Opacity, Repeats) then Exit;
  (* ---- end hipaint ---- *)
  Obj := Doc.Active;
  HasSel := Doc.HasSelection;
  Area := Obj.DocRect;
  if HasSel then
  begin
    Area := IntersectIntRect(Area, Doc.Mask.Bounds);
    if RectIsEmpty(Area) then Exit;
  end;
  DX := X2 - X1; DY := Y2 - Y1;
  Len2 := DX * DX + DY * DY;
  if Len2 < 1E-6 then begin Len2 := 1E-6; DX := 1E-3; DY := 0; end;
  Len := Sqrt(Len2);
  UX := DX / Len; UY := DY / Len;
  Base := ArcTan2(DY, DX);
  Any := False;
  MRow := nil;
  for Y := Area.Top to Area.Bottom - 1 do
  begin
    Row := Obj.Raster.Scanline(Y - Obj.Top);
    if HasSel then MRow := PByteArr(Doc.Mask.RowPtr(Y));
    for X := Area.Left to Area.Right - 1 do
    begin
      C := Opacity;
      if HasSel then
      begin
        M := MRow^[X];
        if M = 0 then Continue;
        C := (C * M + 127) div 255;
        if C = 0 then Continue;
      end;
      PX := X - X1; PY := Y - Y1;
      U := (PX * UX + PY * UY) / Len;   (* along *)
      V := (PY * UX - PX * UY) / Len;   (* across *)
      case Kind of
        gkLinear: T := U;
        gkMirrorLinear: T := Abs(U);
        gkRadial: T := Sqrt(U * U + V * V);
        gkSquare: T := Max(Abs(U), Abs(V));
        gkDiamond: T := Abs(U) + Abs(V);
        gkConical:
          begin
            if (PX = 0) and (PY = 0) then T := 0
            else
            begin
              Th := ArcTan2(PY, PX) - Base;
              while Th < 0 do Th := Th + 2 * Pi;
              while Th >= 2 * Pi do Th := Th - 2 * Pi;
              T := Th / (2 * Pi);
            end;
          end;
      else
        T := U;
      end;
      if T < 0 then T := 0;
      if T > 1 then T := 1;
      if Repeats > 1 then
      begin
        S := T * Repeats;
        if S >= Repeats then T := 1 else T := S - Floor(S);
      end;
      Dith := (Bayer4[Y and 3, X and 3] + 0.5) / 16;
      P.R := Chan(C1.R, C2.R);
      P.G := Chan(C1.G, C2.G);
      P.B := Chan(C1.B, C2.B);
      P.A := Chan(C1.A, C2.A);
      if P.A = 0 then Continue;
      BlendPixel(Row^[X - Obj.Left], P, bmNormal, C);
      Any := True;
    end;
  end;
  if Any then Doc.Changed;
end;

(* ---------- TBrushEngine ---------- *)

constructor TBrushEngine.Create(ADoc: TImgDocument);
begin
  inherited Create;
  FDoc := ADoc;
  Tool := tkPaint;
  Settings := DefaultBrushSettings;
  EraseColor := clWhitePx;
  ReplaceTolerance := 48;
  FDirty := IntRect(0, 0, 0, 0);
end;

destructor TBrushEngine.Destroy;
begin
  FreeBuffers;
  inherited;
end;

procedure TBrushEngine.FreeBuffers;
begin
  FOrig := nil;
  FCov := nil;
  FTmp := nil;
  FSmudge := nil;
  FSmudgeValid := nil;
  FreeAndNil(FTarget); (* hipaint *)
end;

procedure TBrushEngine.SetDocument(ADoc: TImgDocument);
begin
  FStroking := False;
  FActive := False;
  FObj := nil;
  FreeBuffers;
  (* re-attaching the same document keeps the clone / healing source *)
  if ADoc <> FDoc then
  begin
    FClonePending := False;
    FCloneValid := False;
  end;
  FDoc := ADoc;
  ResetDirty;
end;

procedure TBrushEngine.SetCloneSource(DocX, DocY: Integer);
begin
  FCloneSrcX := DocX;
  FCloneSrcY := DocY;
  FClonePending := True;
end;

function TBrushEngine.GetCloneState(out Pending: Boolean; out SrcX, SrcY, DX, DY: Integer): Boolean;
begin
  Pending := FClonePending;
  SrcX := FCloneSrcX; SrcY := FCloneSrcY;
  DX := FCloneDX; DY := FCloneDY;
  Result := FCloneValid or FClonePending;
end;

function TBrushEngine.HasCloneSource: Boolean;
begin
  Result := FCloneValid or FClonePending;
end;

procedure TBrushEngine.GetCloneOffset(out DX, DY: Integer);
begin
  DX := FCloneDX;
  DY := FCloneDY;
end;

function TBrushEngine.IsStroking: Boolean;
begin
  Result := FStroking;
end;

function TBrushEngine.SpacingPx: Single;
begin
  Result := Max(0.5, Max(1, Settings.Size) * Max(0.01, Settings.Spacing));
end;

function TBrushEngine.DirtyRect: TIntRect;
begin
  Result := FDirty;
end;

procedure TBrushEngine.ResetDirty;
begin
  FDirty := IntRect(0, 0, 0, 0);
end;

procedure TBrushEngine.AddDirty(const R: TIntRect);
begin
  FDirty := UnionIntRect(FDirty, R);
end;

function TBrushEngine.DabCoverage(DX, DY: Single): Integer;
var
  D, U, V, AU, AV, E1, E2, Edge, DN, F, T: Single;
begin
  case FS.Shape of
    bsRound:
      begin
        D := Sqrt(DX * DX + DY * DY);
        Edge := FR - D + 0.5;
        if Edge <= 0 then Exit(0);
        if Edge > 1 then Edge := 1;
        DN := D / FR;
      end;
    bsSquare:
      begin
        AU := Abs(DX); AV := Abs(DY);
        E1 := FR - AU + 0.5; E2 := FR - AV + 0.5;
        if (E1 <= 0) or (E2 <= 0) then Exit(0);
        if E1 > 1 then E1 := 1;
        if E2 > 1 then E2 := 1;
        Edge := E1 * E2;
        DN := Max(AU, AV) / FR;
      end;
  else
    begin
      case FS.Shape of
        bsHorzSlash: begin U := DX; V := DY; end;
        bsVertSlash: begin U := DY; V := DX; end;
      else
        begin
          (* "/" : along (1,-1) in screen coordinates *)
          U := (DX - DY) * 0.70710678;
          V := (DX + DY) * 0.70710678;
        end;
      end;
      AU := Abs(U); AV := Abs(V);
      E1 := FR - AU + 0.5; E2 := FT - AV + 0.5;
      if (E1 <= 0) or (E2 <= 0) then Exit(0);
      if E1 > 1 then E1 := 1;
      if E2 > 1 then E2 := 1;
      Edge := E1 * E2;
      DN := Max(AU / FR, AV / FT);
    end;
  end;
  if (FHard >= 0.999) or (DN <= FHard) then F := 1
  else if DN >= 1 then F := 0
  else
  begin
    T := (DN - FHard) / (1 - FHard);
    F := 1 - T * T * (3 - 2 * T);
  end;
  Result := Round(Edge * F * 255);
end;

procedure TBrushEngine.PrepareTemp(X0, Y0, X1, Y1: Integer);
var
  Y: Integer;
begin
  FTmpX0 := Max(0, X0 - 1);
  FTmpY0 := Max(0, Y0 - 1);
  FTmpW := Min(FW - 1, X1 + 1) - FTmpX0 + 1;
  FTmpH := Min(FH - 1, Y1 + 1) - FTmpY0 + 1;
  if Length(FTmp) < FTmpW * FTmpH then SetLength(FTmp, FTmpW * FTmpH);
  for Y := 0 to FTmpH - 1 do
    Move(FObj.Raster.PixelPtr(FTmpX0, FTmpY0 + Y)^, FTmp[Y * FTmpW], FTmpW * SizeOf(TPixel));
end;

procedure TBrushEngine.ApplyPixel(Idx, X, Y, C: Integer);
var
  P, Q: TPixel;
  Raster: TRaster;
  NC, S, Amt, I, J, SI, TX, TY, N, SA, SR, SG, SB, Dist, Tol, Wt, Delta: Integer;
  L, HH, SS: Single;
  R, G, B: Byte;
begin
  Raster := FObj.Raster;
  case FTool of
    tkPaint, tkEraser, tkAirbrush, tkClone, tkColorReplace, tkHeal, tkSpotHeal:
      begin
        if FTool = tkAirbrush then
        begin
          Amt := (C * FS.Flow + 127) div 255;
          NC := FCov[Idx];
          if NC >= FS.Opacity then Exit;
          S := NC + ((FS.Opacity - NC) * Amt + 127) div 255;
          if (S = NC) and (Amt > 0) then S := NC + 1;
          NC := S;
        end
        else
        begin
          NC := (C * FS.Opacity + 127) div 255;
          if NC <= FCov[Idx] then Exit;
        end;
        FCov[Idx] := NC;
        P := FOrig[Idx];
        case FTool of
          tkPaint, tkAirbrush:
            BlendPixel(P, FS.Color, bmNormal, NC);
          tkEraser:
            if FIsBackground then
              BlendPixel(P, EraseColor, bmNormal, NC)
            else
              P.A := (P.A * (255 - NC) + 127) div 255;
          tkClone, tkHeal:
            begin
              TX := X + FCloneDX; TY := Y + FCloneDY;
              if (TX < 0) or (TY < 0) or (TX >= FW) or (TY >= FH) then
              begin
                FCov[Idx] := 0;
                Exit;
              end;
              P := MixPixelPremul(P, FOrig[TY * FW + TX], NC);
            end;
          tkSpotHeal:
            P := MixPixelPremul(P, MakePixel(96, 96, 96, 255), NC div 2);
          tkColorReplace:
            begin
              Tol := ReplaceTolerance;
              Dist := PixelDistance(P, FReplaceTarget);
              if Dist > Tol then Exit;
              (* full strength up to half the tolerance, then a linear falloff *)
              if Dist * 2 <= Tol then Wt := NC
              else Wt := (NC * (Tol - Dist) * 2 + Tol div 2) div Max(1, Tol);
              Delta := Integer(Luminance(P)) - Luminance(FReplaceTarget);
              Q.R := Clamp255(FS.Color.R + Delta);
              Q.G := Clamp255(FS.Color.G + Delta);
              Q.B := Clamp255(FS.Color.B + Delta);
              Q.A := P.A;
              P := LerpPixel(P, Q, Min(255, Wt));
            end;
        end;
        Raster.Data[Idx] := P;
      end;
    tkSmudge:
      begin
        TX := X - FSmX0; TY := Y - FSmY0;
        if (TX < 0) or (TY < 0) or (TX >= FSmudgeW) or (TY >= FSmudgeW) then Exit;
        SI := TY * FSmudgeW + TX;
        P := Raster.Data[Idx];
        if not FSmudgeValid[SI] then
        begin
          FSmudge[SI] := P;
          FSmudgeValid[SI] := True;
          Exit;
        end;
        Q := MixPixelPremul(P, FSmudge[SI], FS.Flow);
        S := (C * FS.Opacity + 127) div 255;
        Raster.Data[Idx] := MixPixelPremul(P, Q, S);
        FSmudge[SI] := Q;
      end;
    tkBlurBrush, tkSharpenBrush:
      begin
        SA := 0; SR := 0; SG := 0; SB := 0; N := 0;
        for J := Y - 1 to Y + 1 do
        begin
          if (J < FTmpY0) or (J >= FTmpY0 + FTmpH) then Continue;
          for I := X - 1 to X + 1 do
          begin
            if (I < FTmpX0) or (I >= FTmpX0 + FTmpW) then Continue;
            Q := FTmp[(J - FTmpY0) * FTmpW + (I - FTmpX0)];
            Inc(SA, Q.A);
            Inc(SR, Q.R * Q.A); Inc(SG, Q.G * Q.A); Inc(SB, Q.B * Q.A);
            Inc(N);
          end;
        end;
        P := FTmp[(Y - FTmpY0) * FTmpW + (X - FTmpX0)];
        if (N = 0) then Exit;
        if SA > 0 then
        begin
          Q.R := (SR + SA div 2) div SA;
          Q.G := (SG + SA div 2) div SA;
          Q.B := (SB + SA div 2) div SA;
        end
        else
        begin
          Q.R := P.R; Q.G := P.G; Q.B := P.B;
        end;
        Q.A := (SA + N div 2) div N;
        S := (C * FS.Flow + 127) div 255;
        S := (S * FS.Opacity + 127) div 255;
        if FTool = tkBlurBrush then
          Raster.Data[Idx] := MixPixelPremul(P, Q, S)
        else
        begin
          (* unsharp: P + (P - blur) *)
          Q.R := Clamp255(2 * P.R - Q.R);
          Q.G := Clamp255(2 * P.G - Q.G);
          Q.B := Clamp255(2 * P.B - Q.B);
          Q.A := P.A;
          Raster.Data[Idx] := LerpPixel(P, Q, S div 2);
        end;
      end;
    tkLighten, tkDarken, tkTint:
      begin
        S := (C * FS.Flow + 127) div 255;
        S := (S * FS.Opacity + 127) div 255;
        Amt := (S + 2) div 4;   (* gentle per-dab step; builds up *)
        if Amt = 0 then Amt := 1;
        P := Raster.Data[Idx];
        case FTool of
          tkLighten:
            begin
              P.R := P.R + ((255 - P.R) * Amt + 127) div 255;
              P.G := P.G + ((255 - P.G) * Amt + 127) div 255;
              P.B := P.B + ((255 - P.B) * Amt + 127) div 255;
            end;
          tkDarken:
            begin
              P.R := P.R - (P.R * Amt + 127) div 255;
              P.G := P.G - (P.G * Amt + 127) div 255;
              P.B := P.B - (P.B * Amt + 127) div 255;
            end;
        else
          begin
            RGBToHSL(P.R, P.G, P.B, HH, SS, L);
            HSLToRGB(FTintH, FTintS, L, R, G, B);
            Q.R := R; Q.G := G; Q.B := B; Q.A := P.A;
            P := LerpPixel(P, Q, Amt);
          end;
        end;
        Raster.Data[Idx] := P;
      end;
  end;
end;

procedure TBrushEngine.Dab(CX, CY: Single);
var
  RX, RY, E: Single;
  X0, Y0, X1, Y1, X, Y, C, M, Half: Integer;
  MRow: PByteArr;
begin
  RX := CX - FOX; RY := CY - FOY;
  E := FR + 1.5;
  X0 := Max(0, Floor(RX - E)); X1 := Min(FW - 1, Ceil(RX + E));
  Y0 := Max(0, Floor(RY - E)); Y1 := Min(FH - 1, Ceil(RY + E));
  if FHasSel then
  begin
    X0 := Max(X0, -FOX); X1 := Min(X1, FDocW - 1 - FOX);
    Y0 := Max(Y0, -FOY); Y1 := Min(Y1, FDocH - 1 - FOY);
  end;
  (* ---- hipaint ---- *)
  if FTarget <> nil then
  begin
    FTarget.Dab(RX, RY, X0, Y0, X1, Y1);
    Exit;
  end;
  (* ---- end hipaint ---- *)
  if FTool = tkSmudge then
  begin
    (* the carry buffer travels with the dab *)
    Half := FSmudgeW div 2;
    FSmX0 := Round(RX) - Half;
    FSmY0 := Round(RY) - Half;
  end;
  if (X0 > X1) or (Y0 > Y1) then Exit;
  if (FTool = tkColorReplace) and not FReplaceTargetSet then
  begin
    (* the colour to replace is sampled under the first dab centre that
       lies on the object *)
    X := Round(RX); Y := Round(RY);
    if (X < 0) or (Y < 0) or (X >= FW) or (Y >= FH) then Exit;
    FReplaceTarget := FOrig[Y * FW + X];
    FReplaceTargetSet := True;
  end;
  AddDirty(IntRect(X0 + FOX, Y0 + FOY, X1 + 1 + FOX, Y1 + 1 + FOY));
  if FTool in [tkBlurBrush, tkSharpenBrush] then PrepareTemp(X0, Y0, X1, Y1);
  MRow := nil;
  for Y := Y0 to Y1 do
  begin
    if FHasSel then MRow := PByteArr(FMask.RowPtr(Y + FOY));
    for X := X0 to X1 do
    begin
      C := DabCoverage(X - RX, Y - RY);
      if C <= 0 then Continue;
      if FHasSel then
      begin
        M := MRow^[X + FOX];
        if M = 0 then Continue;
        C := (C * M + 127) div 255;
        if C = 0 then Continue;
      end;
      ApplyPixel(Y * FW + X, X, Y, C);
    end;
  end;
end;

procedure TBrushEngine.StrokeBegin(X, Y: Single);
var
  P: TPixel;
  L: Integer;
  TintL: Single;
begin
  if FStroking then StrokeEnd;
  FStroking := True;
  FActive := False;
  FTool := Tool;
  FS := Settings;
  FLastX := X; FLastY := Y;
  FCarry := 0;
  if FTool in [tkClone, tkHeal] then
  begin
    if FClonePending then
    begin
      FCloneDX := FCloneSrcX - Round(X);
      FCloneDY := FCloneSrcY - Round(Y);
      FCloneValid := True;
      FClonePending := False;
    end;
    if not FCloneValid then Exit;
  end;
  if not CanPaintActive(FDoc) then Exit;
  FObj := FDoc.Active;
  if FS.Size < 1 then FS.Size := 1;
  if FS.Size > 500 then FS.Size := 500;
  FS.Hardness := ClampF(FS.Hardness, 0, 1);
  if FS.Spacing < 0.01 then FS.Spacing := 0.01;
  FR := FS.Size / 2;
  FT := Max(0.5, FS.Size * 0.075);
  if FT > FR then FT := FR;
  FHard := FS.Hardness;
  FW := FObj.Raster.Width; FH := FObj.Raster.Height;
  FOX := FObj.Left; FOY := FObj.Top;
  FDocW := FDoc.Width; FDocH := FDoc.Height;
  FHasSel := FDoc.HasSelection;
  FMask := FDoc.Mask;
  FIsBackground := FObj = FDoc[0];
  (* ---- hipaint ---- *)
  FreeAndNil(FTarget);
  if Assigned(PaintTargetFactory) then FTarget := PaintTargetFactory(Self);
  (* ---- end hipaint ---- *)
  if (FTarget = nil) and (FTool in [tkPaint, tkEraser, tkAirbrush, tkClone, tkColorReplace, tkHeal, tkSpotHeal]) then
  begin
    FOrig := Copy(FObj.Raster.Data);
    FCov := nil;
    SetLength(FCov, FW * FH);
  end;
  FReplaceTargetSet := False;
  if FTool = tkTint then
  begin
    P := FS.Color;
    RGBToHSL(P.R, P.G, P.B, FTintH, FTintS, TintL);
  end;
  if (FTarget = nil) and (FTool = tkSmudge) then
  begin
    FSmudgeW := Ceil(FS.Size) + 5;
    L := FSmudgeW * FSmudgeW;
    SetLength(FSmudge, L);
    FSmudgeValid := nil;
    SetLength(FSmudgeValid, L);
  end;
  FActive := True;
  Dab(X, Y);
end;

procedure TBrushEngine.StrokeTo(X, Y: Single);
var
  DX, DY, Len, Step, Pos: Single;
begin
  if not FStroking then
  begin
    StrokeBegin(X, Y);
    Exit;
  end;
  if not FActive then
  begin
    FLastX := X; FLastY := Y;
    Exit;
  end;
  DX := X - FLastX; DY := Y - FLastY;
  Len := Sqrt(DX * DX + DY * DY);
  if Len < 1E-6 then Exit;
  Step := Max(0.5, FS.Size * FS.Spacing);
  Pos := Step - FCarry;
  while Pos <= Len do
  begin
    Dab(FLastX + DX * Pos / Len, FLastY + DY * Pos / Len);
    Pos := Pos + Step;
  end;
  FCarry := Len - (Pos - Step);
  FLastX := X; FLastY := Y;
  if NotifyEachSegment then FDoc.Changed;
end;

procedure TBrushEngine.StrokeHold;
begin
  if FStroking and FActive then
  begin
    Dab(FLastX, FLastY);
    if NotifyEachSegment then FDoc.Changed;
  end;
end;

(* ---------- hipaint: TPaintTarget ---------- *)

constructor TPaintTarget.Create(AEngine: TBrushEngine);
begin
  inherited Create;
  FEngine := AEngine;
end;

function TPaintTarget.Doc: TImgDocument;
begin
  Result := FEngine.FDoc;
end;

function TPaintTarget.Obj: TImgObject;
begin
  Result := FEngine.FObj;
end;

function TPaintTarget.Tool: TToolKind;
begin
  Result := FEngine.FTool;
end;

function TPaintTarget.Settings: TBrushSettings;
begin
  Result := FEngine.FS;
end;

function TPaintTarget.Radius: Single;
begin
  Result := FEngine.FR;
end;

function TPaintTarget.SlashHalfWidth: Single;
begin
  Result := FEngine.FT;
end;

function TPaintTarget.Hardness: Single;
begin
  Result := FEngine.FHard;
end;

function TPaintTarget.HasSel: Boolean;
begin
  Result := FEngine.FHasSel;
end;

function TPaintTarget.SelMask: TMask;
begin
  Result := FEngine.FMask;
end;

function TPaintTarget.IsBackground: Boolean;
begin
  Result := FEngine.FIsBackground;
end;

function TPaintTarget.EraseColor: TPixel;
begin
  Result := FEngine.EraseColor;
end;

function TPaintTarget.ReplaceTolerance: Integer;
begin
  Result := FEngine.ReplaceTolerance;
end;

procedure TPaintTarget.CloneOffset(out DX, DY: Integer);
begin
  DX := FEngine.FCloneDX;
  DY := FEngine.FCloneDY;
end;

procedure TPaintTarget.TintHS(out H, S: Single);
begin
  H := FEngine.FTintH;
  S := FEngine.FTintS;
end;

procedure TPaintTarget.StrokeFinished;
begin
end;

procedure TPaintTarget.AddDirtyRaster(X0, Y0, X1, Y1: Integer);
begin
  FEngine.AddDirty(IntRect(X0 + FEngine.FOX, Y0 + FEngine.FOY, X1 + 1 + FEngine.FOX, Y1 + 1 + FEngine.FOY));
end;

(* ---------- end hipaint ---------- *)

procedure TBrushEngine.FinishHeal;
var
  R: TIntRect;
begin
  if FTool = tkHeal then
    R := HealRaster(FObj.Raster, FOrig, FCov, FCloneDX, FCloneDY)
  else
    R := SpotHealRaster(FObj.Raster, FOrig, FCov, FS.Size, 1);
  if not RectIsEmpty(R) then
    AddDirty(IntRect(R.Left + FOX, R.Top + FOY, R.Right + FOX, R.Bottom + FOY));
end;

procedure TBrushEngine.StrokeEnd;
var
  WasActive: Boolean;
begin
  if not FStroking then Exit;
  WasActive := FActive;
  (* finish the stroke at its end point when the last dab lags behind *)
  if FActive and (FCarry >= 1) then Dab(FLastX, FLastY);
  (* healing brushes: solve over the whole stroke *)
  (* ---- hipaint: a target finishes its own stroke ---- *)
  if FActive and (FTarget <> nil) then FTarget.StrokeFinished
  else
  (* ---- end hipaint ---- *)
  if FActive and (FTool in [tkHeal, tkSpotHeal]) then FinishHeal;
  FStroking := False;
  FActive := False;
  FObj := nil;
  FreeBuffers;
  if WasActive and (FDoc <> nil) then FDoc.Changed;
end;

end.
