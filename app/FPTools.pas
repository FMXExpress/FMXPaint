unit FPTools;

(*
  FMXPaint - tool controller.
  A mouse state machine that turns view mouse events into engine calls
  (masks, brushes, fills, shapes, crop, text ...). Every modifying action
  pushes an undo step first.
*)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  System.Math.Vectors,
  FMX.Types, FMX.Controls, FMX.Graphics,
  ImgCore, ImgMask, ImgPaint, ImgUndo, ImgTransform, ImgGuides, FPBridge, FPCanvas;

type
  TFPTool = (ltPicker, ltMaskRect, ltMaskEllipse, ltMaskLasso, ltMaskPolygon,
    ltMagicWand, ltColorRange, ltMaskPaint, ltCrop, ltHand, ltZoom, ltEyedropper,
    ltPaint, ltAirbrush, ltEraser, ltClone, ltHeal, ltSpotHeal, ltSmudge, ltBlur, ltSharpen,
    ltLighten, ltDarken, ltTint, ltColorReplace,
    ltFill, ltGradient, ltLine, ltRectShape, ltEllipseShape, ltPolygonShape, ltText);

  TToolOptions = record
    Tolerance: Integer;
    Contiguous: Boolean;
    SampleMerged: Boolean;
    MaskOp: TMaskOp;
    Feather: Integer;
    GradientKind: TGradientKind;
    Repeats: Integer;
    LineWidth: Single;
    Filled: Boolean;
    Opacity: Byte;          (* fill / gradient / shapes *)
    ShapeLayer: Boolean;    (* shapeedit: shapes become vector shape layers *)
  end;

  TStatusEvent = procedure(Sender: TObject; const Msg: string) of object;
  TTextRequestEvent = function(Sender: TObject; var P: TTextParams): Boolean of object;
  (* ---- shapeedit ---- a new shape layer: Kind rect / ellipse / polygon,
     R its box or Pts its corners (document pixels); the host runs the
     object.shape-new command (its own undo step) *)
  TShapeLayerEvent = procedure(Sender: TObject; const Kind: string; const R: TIntRect;
    const Pts: TFPointArray) of object;

  TToolController = class
  private
    FDoc: TImgDocument;
    FView: TFPView;
    FUndo: TUndoStack;
    FEngine: TBrushEngine;
    FTool: TFPTool;
    FDown: Boolean;
    FButton: TMouseButton;
    FShift: TShiftState;
    FStartS, FCurS: TPointF;      (* screen *)
    FStart, FCur, FLast: TPointF; (* document *)
    FPoints: TFPointArray;
    FPolyActive: Boolean;
    FPolyOp: TMaskOp;
    FMoveObj: TImgObject;
    FMoveOrig: TPoint;
    FMoveDone: TPoint; (* layers: offset already applied to a moved group *)
    FMovePushed: Boolean;
    FCropRect: TIntRect;
    FHasCrop: Boolean;
    FStroking: Boolean;
    FMaskPainting: Boolean;
    FMaskAdd: Boolean;
    FBusy: Boolean;
    FHoldTimer: TTimer;
    (* object transform drag (Object Picker handles) *)
    FXform: Boolean;
    FXHandle: Integer;
    FXObj: TImgObject;
    FXRect: TRectF;          (* object box in document coordinates at drag start *)
    FXT: TObjTransform;
    FXBmp: TBitmap;          (* the object's pixels for the live preview *)
    FXGrab: TPointF;         (* handle position minus mouse-down position (doc) *)
    FXWasVisible: Boolean;
    (* zoom tool *)
    FZoomOut: Boolean;
    (* ---- snapping and fixed ratio / size marquee (guides workstream) ---- *)
    FDownShift: TShiftState;   (* modifier keys at mouse-down *)
    FRawCur: TPointF;          (* pointer in document coordinates, not snapped *)
    (* ---- end snapping / marquee fields ---- *)
    FOnStatus: TStatusEvent;
    FOnColorsChanged: TNotifyEvent;
    FOnActiveChanged: TNotifyEvent;
    FOnTextRequest: TTextRequestEvent;
    FOnShapeLayer: TShapeLayerEvent; (* shapeedit *)
    procedure Status(const S: string);
    (* ---- snapping and fixed ratio / size marquee (guides workstream) ---- *)
    function DocPt(const S: TPointF): TPointF;
    function MarqueeRect: TIntRect;
    procedure MarqueeStatus(const R: TIntRect);
    function OpFromShift(Shift: TShiftState): TMaskOp;
    function DragRect(Constrain: Boolean): TIntRect;
    function ConstrainEnd(const A, B: TPointF; Shift: TShiftState): TPointF;
    function BrushKind(T: TFPTool; out K: TToolKind): Boolean;
    function CheckPaintable: Boolean;
    procedure FlushDirty;
    procedure FinishPolygon;
    procedure ApplyCrop;
    procedure DoText(const P: TPointF);
    procedure UpdateCursor;
    procedure DrawPolyline(ACanvas: TCanvas; const Pts: TFPointArray; Closed: Boolean);
    procedure SetTool(const Value: TFPTool);
    procedure HoldTick(Sender: TObject);
    function HandleCursor(H: Integer): TCursor;
    procedure HoverCursor(const S: TPointF);
    procedure BeginTransform(H: Integer; const P: TPointF);
    procedure UpdateTransform(const P: TPointF; Shift: TShiftState);
    procedure EndTransform(Commit: Boolean);
    procedure DrawTransformPreview(ACanvas: TCanvas);
    procedure DrawCloneSource(ACanvas: TCanvas);
    function ZoomDragged: Boolean;
  public
    Options: TToolOptions;
    Brushes: array[TFPTool] of TBrushSettings;
    Primary, Secondary: TPixel;
    constructor Create;
    destructor Destroy; override;
    procedure Attach(ADoc: TImgDocument; AView: TFPView; AUndo: TUndoStack);
    procedure Detach;
    procedure MouseDown(Button: TMouseButton; Shift: TShiftState; const S: TPointF);
    procedure MouseMove(Shift: TShiftState; const S: TPointF);
    procedure MouseUp(Button: TMouseButton; Shift: TShiftState; const S: TPointF);
    function KeyDown(var Key: Word; KeyChar: Char; Shift: TShiftState): Boolean;
    procedure DrawOverlay(Sender: TObject; ACanvas: TCanvas);
    procedure Cancel;
    function IsBrushTool: Boolean;
    function CurrentBrush: TBrushSettings;
    procedure SetBrushSize(V: Single);
    procedure UpdateBrushCursor;
    function HasPendingCrop: Boolean;
    procedure CommitCrop;
    (* Applies brush settings to tool T (brush presets): the settings the
       property bar shows and the engine uses from the next stroke. The
       colour field is left to the primary / secondary colour. *)
    procedure ApplyBrush(T: TFPTool; const S: TBrushSettings);
    property Tool: TFPTool read FTool write SetTool;
    (* a mouse drag (stroke, move, mask drag ...) is in progress *)
    property Dragging: Boolean read FDown;
    property Doc: TImgDocument read FDoc;
    property Undo: TUndoStack read FUndo;
    property Busy: Boolean read FBusy;
    property OnStatus: TStatusEvent read FOnStatus write FOnStatus;
    property OnColorsChanged: TNotifyEvent read FOnColorsChanged write FOnColorsChanged;
    property OnActiveChanged: TNotifyEvent read FOnActiveChanged write FOnActiveChanged;
    property OnTextRequest: TTextRequestEvent read FOnTextRequest write FOnTextRequest;
    property OnShapeLayer: TShapeLayerEvent read FOnShapeLayer write FOnShapeLayer; (* shapeedit *)
  end;

function ToolName(T: TFPTool): string;
function ToolHint(T: TFPTool): string;
function MaskOpName(Op: TMaskOp): string;
(* engine brush kind of a toolbox tool; False for non-brush tools *)
function FPToolToKind(T: TFPTool; out K: TToolKind): Boolean;
function KindToFPTool(K: TToolKind): TFPTool;

(* ---- smartplus ---- *)
type
  TSmartPaintRefusedProc = procedure(const Msg: string);
var
  (* set by FPSmartObj: offers Convert to Pixels / a new layer when a
     painting tool is used on a smart object *)
  SmartPaintRefusedHook: TSmartPaintRefusedProc = nil;
(* ---- end smartplus ---- *)
(* ---- shapemask ---- set by FPShapePaint: offers Rasterize Shape / a new
   layer when a painting tool is used on a shape or fill layer *)
var
  ShapePaintRefusedHook: TSmartPaintRefusedProc = nil;
(* ---- end shapemask ---- *)

implementation

uses
  ImgSelCmd, (* smartplus: the selection tools run (and record) macro commands *)
  ImgSmartObj, (* smartplus: painting tools refuse smart objects *)
  ImgShapeMask, (* shapemask: painting tools refuse shape and fill layers *)
  ImgHiBit, (* hifx: the transform tool resamples 16-bit objects at 16 bits *)
  ImgLayers, (* layers: the move tool moves a whole group *)
  FPTextEdit; (* livetext: editing text objects in place *)

function FPToolToKind(T: TFPTool; out K: TToolKind): Boolean;
begin
  Result := True;
  case T of
    ltPaint: K := tkPaint;
    ltAirbrush: K := tkAirbrush;
    ltEraser: K := tkEraser;
    ltClone: K := tkClone;
    ltHeal: K := tkHeal;
    ltSpotHeal: K := tkSpotHeal;
    ltSmudge: K := tkSmudge;
    ltBlur: K := tkBlurBrush;
    ltSharpen: K := tkSharpenBrush;
    ltLighten: K := tkLighten;
    ltDarken: K := tkDarken;
    ltTint: K := tkTint;
    ltColorReplace: K := tkColorReplace;
  else
    K := tkPaint;
    Result := False;
  end;
end;

function KindToFPTool(K: TToolKind): TFPTool;
const
  Map: array[TToolKind] of TFPTool = (ltPaint, ltAirbrush, ltEraser, ltClone,
    ltSmudge, ltBlur, ltSharpen, ltLighten, ltDarken, ltTint, ltColorReplace,
    ltHeal, ltSpotHeal);
begin
  Result := Map[K];
end;

function ToolName(T: TFPTool): string;
const
  N: array[TFPTool] of string = ('Object Picker', 'Rectangle Mask', 'Ellipse Mask',
    'Freehand Mask', 'Polygon Mask', 'Magic Wand', 'Color Range Mask', 'Paint-on Mask',
    'Crop', 'Hand', 'Zoom', 'Eyedropper',
    'Paint Brush', 'Airbrush', 'Eraser', 'Clone', 'Healing Brush', 'Spot Healing Brush', 'Smudge', 'Blur Brush', 'Sharpen Brush',
    'Lighten', 'Darken', 'Tint', 'Color Replace',
    'Flood Fill', 'Gradient', 'Line', 'Rectangle', 'Ellipse', 'Polygon', 'Text');
begin
  Result := N[T];
end;

function ToolHint(T: TFPTool): string;
begin
  case T of
    ltPicker: Result := 'Object Picker (V) - click to pick an object, drag to move it; handles resize and rotate';
    ltMaskRect: Result := 'Rectangle Mask (M) - drag; Shift/Alt at the start add/subtract, then Shift (or Ctrl) makes a square, Alt draws from the centre';
    ltMaskEllipse: Result := 'Ellipse Mask - drag; Shift/Alt at the start add/subtract, then Shift (or Ctrl) makes a circle, Alt draws from the centre';
    ltMaskLasso: Result := 'Freehand Mask (L) - drag around an area';
    ltMaskPolygon: Result := 'Polygon Mask - click points, double-click or Enter to close';
    ltMagicWand: Result := 'Magic Wand (W) - mask similar colours';
    ltColorRange: Result := 'Color Range Mask - mask a colour everywhere in the image';
    ltMaskPaint: Result := 'Paint-on Mask - paint the mask; Alt erases it';
    ltCrop: Result := 'Crop (C) - drag a rectangle, Enter or double-click to crop';
    ltHand: Result := 'Hand (H) - drag to scroll the view';
    ltZoom: Result := 'Zoom (Z) - click to zoom in, Alt-click or right-click to zoom out, drag a box to zoom to it';
    ltEyedropper: Result := 'Eyedropper (I) - left click sets primary, right click secondary';
    ltPaint: Result := 'Paint Brush (B)';
    ltAirbrush: Result := 'Airbrush (A)';
    ltEraser: Result := 'Eraser (E)';
    ltClone: Result := 'Clone (S) - Alt-click (or Ctrl-click) to set the source';
    ltHeal: Result := 'Healing Brush (J) - Alt-click (or Ctrl-click) to set the source; blends texture into the surroundings';
    ltSpotHeal: Result := 'Spot Healing Brush (J) - paint over a blemish, no source needed';
    ltSmudge: Result := 'Smudge';
    ltBlur: Result := 'Blur Brush';
    ltSharpen: Result := 'Sharpen Brush';
    ltLighten: Result := 'Lighten Brush';
    ltDarken: Result := 'Darken Brush';
    ltTint: Result := 'Tint Brush';
    ltColorReplace: Result := 'Color Replace Brush';
    ltFill: Result := 'Flood Fill (K)';
    ltGradient: Result := 'Gradient (G) - drag from start to end colour';
    ltLine: Result := 'Line (N) - Shift snaps to 45 degrees';
    ltRectShape: Result := 'Rectangle (R) - Shift makes a square';
    ltEllipseShape: Result := 'Ellipse (O) - Shift makes a circle';
    ltPolygonShape: Result := 'Polygon (P) - click points, double-click or Enter to finish';
    ltText: Result := 'Text (T) - click where the text should go';
  else
    Result := ToolName(T);
  end;
end;

function MaskOpName(Op: TMaskOp): string;
begin
  case Op of
    moReplace: Result := 'New';
    moAdd: Result := 'Add';
    moSubtract: Result := 'Subtract';
  else
    Result := 'Intersect';
  end;
end;

(* ---------- TToolController ---------- *)

constructor TToolController.Create;
var
  T: TFPTool;
begin
  inherited Create;
  for T := Low(TFPTool) to High(TFPTool) do
    Brushes[T] := DefaultBrushSettings;
  Brushes[ltAirbrush].Hardness := 0.1;
  Brushes[ltAirbrush].Flow := 40;
  Brushes[ltAirbrush].Size := 40;
  Brushes[ltEraser].Size := 24;
  Brushes[ltSmudge].Flow := 128;
  Brushes[ltMaskPaint].Size := 30;
  Brushes[ltMaskPaint].Hardness := 0.8;
  Options.Tolerance := 32;
  Options.Contiguous := True;
  Options.SampleMerged := False;
  Options.MaskOp := moReplace;
  Options.Feather := 0;
  Options.GradientKind := gkLinear;
  Options.Repeats := 1;
  Options.LineWidth := 3;
  Options.Filled := False;
  Options.Opacity := 255;
  Options.ShapeLayer := False; (* shapeedit *)
  Primary := clBlackPx;
  Secondary := clWhitePx;
  FTool := ltPaint;
  FHoldTimer := TTimer.Create(nil);
  FHoldTimer.Enabled := False;
  FHoldTimer.Interval := 60;
  FHoldTimer.OnTimer := HoldTick;
end;

destructor TToolController.Destroy;
begin
  FXBmp.Free;
  FHoldTimer.Free;
  FEngine.Free;
  inherited;
end;

procedure TToolController.Attach(ADoc: TImgDocument; AView: TFPView; AUndo: TUndoStack);
begin
  TextEditCommit; (* ---- livetext ---- *)
  Cancel;
  FDoc := ADoc;
  FView := AView;
  FUndo := AUndo;
  if FEngine = nil then FEngine := TBrushEngine.Create(ADoc)
  else FEngine.SetDocument(ADoc);
  if FView <> nil then
  begin
    FView.OnOverlay := DrawOverlay;
    UpdateBrushCursor;
    UpdateCursor;
  end;
end;

procedure TToolController.Detach;
begin
  TextEditCommit; (* ---- livetext ---- *)
  Cancel;
  FDoc := nil;
  FView := nil;
  FUndo := nil;
  if FEngine <> nil then FEngine.SetDocument(nil);
end;

procedure TToolController.Status(const S: string);
begin
  if Assigned(FOnStatus) then FOnStatus(Self, S);
end;

procedure TToolController.SetTool(const Value: TFPTool);
begin
  if FTool = Value then Exit;
  (* ---- livetext: leaving the Text tool commits the text being edited ---- *)
  if (FTool = ltText) or not (Value in [ltText, ltPicker]) then TextEditCommit;
  (* ---- end livetext ---- *)
  Cancel;
  FTool := Value;
  UpdateBrushCursor;
  UpdateCursor;
  if FView <> nil then FView.Repaint;
end;

function TToolController.IsBrushTool: Boolean;
var
  K: TToolKind;
begin
  Result := BrushKind(FTool, K) or (FTool = ltMaskPaint);
end;

function TToolController.CurrentBrush: TBrushSettings;
begin
  Result := Brushes[FTool];
end;

procedure TToolController.SetBrushSize(V: Single);
begin
  Brushes[FTool].Size := EnsureRange(V, 1, 500);
  UpdateBrushCursor;
end;

procedure TToolController.UpdateBrushCursor;
begin
  if FView = nil then Exit;
  if IsBrushTool then FView.BrushRadius := Brushes[FTool].Size / 2
  else FView.BrushRadius := 0;
end;

procedure TToolController.UpdateCursor;
begin
  if FView = nil then Exit;
  (* guides are dragged with the Object Picker *)
  FView.AllowGuideGrab := FTool = ltPicker;
  case FTool of
    ltHand: FView.Cursor := crHandPoint;
    ltPicker: FView.Cursor := crArrow;
    ltText: FView.Cursor := crIBeam;
  else
    FView.Cursor := crCross;
  end;
end;

function TToolController.BrushKind(T: TFPTool; out K: TToolKind): Boolean;
begin
  Result := FPToolToKind(T, K);
end;

procedure TToolController.ApplyBrush(T: TFPTool; const S: TBrushSettings);
var
  C: TPixel;
  K: TToolKind;
begin
  C := Brushes[T].Color;
  Brushes[T] := S;
  Brushes[T].Color := C;
  (* the engine copies the settings at StrokeBegin; keep it in step when idle *)
  if (FEngine <> nil) and not FStroking and FPToolToKind(T, K) and (T = FTool) then
  begin
    FEngine.Tool := K;
    C := FEngine.Settings.Color;
    FEngine.Settings := S;
    FEngine.Settings.Color := C;
  end;
  if T = FTool then UpdateBrushCursor;
end;

function TToolController.OpFromShift(Shift: TShiftState): TMaskOp;
begin
  if (ssShift in Shift) and (ssAlt in Shift) then Result := moIntersect
  else if ssShift in Shift then Result := moAdd
  else if ssAlt in Shift then Result := moSubtract
  else Result := Options.MaskOp;
end;

function TToolController.ConstrainEnd(const A, B: TPointF; Shift: TShiftState): TPointF;
var
  DX, DY, Ang, Len: Single;
begin
  Result := B;
  if not (ssShift in Shift) then Exit;
  DX := B.X - A.X; DY := B.Y - A.Y;
  Len := Sqrt(DX * DX + DY * DY);
  Ang := Round(ArcTan2(DY, DX) / (Pi / 4)) * (Pi / 4);
  Result := PointF(A.X + Cos(Ang) * Len, A.Y + Sin(Ang) * Len);
end;

function TToolController.DragRect(Constrain: Boolean): TIntRect;
var
  X1, Y1, X2, Y2, W, H, S: Integer;
begin
  X1 := Round(FStart.X); Y1 := Round(FStart.Y);
  X2 := Round(FCur.X); Y2 := Round(FCur.Y);
  if Constrain then
  begin
    W := X2 - X1; H := Y2 - Y1;
    S := Max(Abs(W), Abs(H));
    if W < 0 then X2 := X1 - S else X2 := X1 + S;
    if H < 0 then Y2 := Y1 - S else Y2 := Y1 + S;
  end;
  Result := IntRect(Min(X1, X2), Min(Y1, Y2), Max(X1, X2), Max(Y1, Y2));
end;

function TToolController.CheckPaintable: Boolean;
var
  Msg: string; (* smartplus *)
begin
  Result := (FDoc <> nil) and CanPaintActive(FDoc);
  (* ---- smartplus: a smart object is redrawn from its embedded file, so
     painting tools refuse it and offer Convert to Pixels or a new layer ---- *)
  if Result and SmartPaintRefused(FDoc, Msg) then
  begin
    FDown := False;
    Status(Msg);
    if Assigned(SmartPaintRefusedHook) then SmartPaintRefusedHook(Msg);
    Exit(False);
  end;
  (* ---- end smartplus ---- *)
  (* ---- shapemask: a shape or fill layer is drawn from its path and fill,
     so painting tools refuse it and offer Rasterize Shape or a new layer ---- *)
  if Result and ShapePaintRefused(FDoc, Msg) then
  begin
    FDown := False;
    Status(Msg);
    if Assigned(ShapePaintRefusedHook) then ShapePaintRefusedHook(Msg);
    Exit(False);
  end;
  (* ---- end shapemask ---- *)
  if not Result then
    Status('The active object is hidden or locked')
  else if FDoc.Active.IsAdjustment then (* adjustment layers *)
    Status('Painting the adjustment layer''s mask: white = full effect, black or erased = none');
end;

procedure TToolController.FlushDirty;
var
  R: TIntRect;
begin
  if (FEngine = nil) or (FView = nil) then Exit;
  R := FEngine.DirtyRect;
  FEngine.ResetDirty;
  if not RectIsEmpty(R) then FView.InvalidateDocRect(R);
end;

function TToolController.HasPendingCrop: Boolean;
begin
  Result := FHasCrop and not RectIsEmpty(FCropRect);
end;

procedure TToolController.CommitCrop;
begin
  ApplyCrop;
end;

procedure TToolController.ApplyCrop;
var
  R: TIntRect;
begin
  if not HasPendingCrop or (FDoc = nil) then Exit;
  R := IntersectIntRect(FCropRect, IntRect(0, 0, FDoc.Width, FDoc.Height));
  FHasCrop := False;
  if RectIsEmpty(R) then Exit;
  FUndo.Push('Crop');
  FDoc.CropTo(R);
  GuidesOffset(FDoc, -R.Left, -R.Top); (* guides stay on the same content *)
  if FView <> nil then FView.InvalidateAll;
  Status(Format('Cropped to %d x %d', [FDoc.Width, FDoc.Height]));
end;

procedure TToolController.HoldTick(Sender: TObject);
begin
  if FStroking and (FTool = ltAirbrush) and (FEngine <> nil) and FEngine.IsStroking then
  begin
    FEngine.StrokeHold;
    FlushDirty;
  end
  else
    FHoldTimer.Enabled := False;
end;

procedure TToolController.Cancel;
begin
  FHoldTimer.Enabled := False;
  if FXform then EndTransform(False);
  if FStroking and (FEngine <> nil) then
  begin
    FEngine.StrokeEnd;
    FStroking := False;
  end;
  FDown := False;
  FPolyActive := False;
  FPoints := nil;
  FHasCrop := False;
  FMaskPainting := False;
  FMoveObj := nil;
  if FView <> nil then
  begin
    FView.EndPan;
    UpdateCursor;
    FView.Repaint;
  end;
end;

procedure TToolController.FinishPolygon;
var
  N: Integer;
begin
  FPolyActive := False;
  N := Length(FPoints);
  if N < 3 then
  begin
    FPoints := nil;
    if FView <> nil then FView.Repaint;
    Exit;
  end;
  if FTool = ltMaskPolygon then
  begin
    (* ---- smartplus ---- *)
    SelRun(FDoc, FUndo, 'mask.polygon', SelPointsParams(FPoints, FPolyOp, Options.Feather, True),
      'Polygon Mask');
    (* ---- end smartplus ---- *)
  end
  (* ---- shapeedit ---- *)
  else if (FTool = ltPolygonShape) and Options.ShapeLayer and Assigned(FOnShapeLayer) then
  begin
    if Length(FPoints) >= 3 then FOnShapeLayer(Self, 'polygon', IntRect(0, 0, 0, 0), FPoints);
  end
  (* ---- end shapeedit ---- *)
  else if FTool = ltPolygonShape then
  begin
    if CheckPaintable then
    begin
      FUndo.Push('Polygon');
      DrawPolygonShape(FDoc, FPoints, Options.Filled, Options.LineWidth, Primary, Options.Opacity);
      FDoc.Changed;
    end;
  end;
  FPoints := nil;
  if FView <> nil then FView.InvalidateAll;
end;

procedure TToolController.DoText(const P: TPointF);
var
  TP: TTextParams;
  R: TRaster;
  Obj: TImgObject;
begin
  if not Assigned(FOnTextRequest) then Exit;
  TP.Text := '';
  TP.FontFamily := '';
  TP.FontSize := 0;
  TP.Bold := False;
  TP.Italic := False;
  TP.Color := Primary;
  if not FOnTextRequest(Self, TP) then Exit;
  if Trim(TP.Text) = '' then Exit;
  R := RenderTextToRaster(TP);
  try
    FUndo.Push('Text');
    Obj := TImgObject.Create('Text: ' + Copy(Trim(TP.Text), 1, 20), 0, 0);
    Obj.Raster.Assign(R);
    Obj.Left := Round(P.X);
    Obj.Top := Round(P.Y);
    FDoc.ActiveIndex := FDoc.Count - 1;
    FDoc.AddObject(Obj);
  finally
    R.Free;
  end;
  if FView <> nil then FView.InvalidateAll;
end;

procedure TToolController.MouseDown(Button: TMouseButton; Shift: TShiftState; const S: TPointF);
var
  K: TToolKind;
  P: TPointF;
  I, PX, PY: Integer;
  Obj: TImgObject;
  C: TPixel;
  B: TBrushSettings;
begin
  if (FDoc = nil) or (FView = nil) or FBusy then Exit;
  (* ---- livetext: clicks for text editing (Text tool, double-click with
     the Object Picker, the text being edited) ---- *)
  if TextEditMouseDown(FTool = ltText, FTool = ltPicker, FDoc, FView, FUndo, Primary,
    Button, Shift, S) then
  begin
    FDown := False;
    Exit;
  end;
  (* ---- end livetext ---- *)
  P := DocPt(S);
  FDown := True;
  FButton := Button;
  FShift := Shift;
  FDownShift := Shift;
  FStartS := S; FCurS := S;
  FStart := P; FCur := P; FLast := P;
  PX := Floor(P.X); PY := Floor(P.Y);

  (* polygon tools: click adds points *)
  if FTool in [ltMaskPolygon, ltPolygonShape] then
  begin
    FDown := False;
    if (Button = TMouseButton.mbRight) or ((ssDouble in Shift) and FPolyActive) then
    begin
      FinishPolygon;
      Exit;
    end;
    if FPolyActive and (Length(FPoints) >= 3) and
      (Hypot(FView.DocToScreen(PointF(FPoints[0].X, FPoints[0].Y)).X - S.X,
             FView.DocToScreen(PointF(FPoints[0].X, FPoints[0].Y)).Y - S.Y) < 6) then
    begin
      FinishPolygon;
      Exit;
    end;
    if not FPolyActive then
    begin
      FPoints := nil;
      FPolyActive := True;
      FPolyOp := OpFromShift(Shift);
    end;
    SetLength(FPoints, Length(FPoints) + 1);
    FPoints[High(FPoints)] := FPoint(P.X, P.Y);
    FView.Repaint;
    Exit;
  end;

  case FTool of
    ltHand:
      FView.BeginPan(S);
    ltZoom:
      (* resolved on mouse-up: a click zooms by one step, a drag zooms to the box *)
      FZoomOut := (ssAlt in Shift) or (Button = TMouseButton.mbRight);
    ltEyedropper:
      begin
        FDown := False;
        if (PX < 0) or (PY < 0) or (PX >= FDoc.Width) or (PY >= FDoc.Height) then Exit;
        C := PickColor(FDoc, PX, PY, True);
        C.A := 255;
        if Button = TMouseButton.mbRight then Secondary := C else Primary := C;
        if Assigned(FOnColorsChanged) then FOnColorsChanged(Self);
      end;
    ltPicker:
      begin
        FMoveObj := nil;
        I := FView.ObjectHandleAt(S);
        if (Button = TMouseButton.mbLeft) and (I >= ohTopLeft) and (I <= ohRotate) and
          (FDoc.Active <> nil) then
        begin
          Obj := FDoc.Active;
          if Obj.Locked then
          begin
            FDown := False;
            Status('Object is locked');
          end
          else if not Obj.Visible then
          begin
            FDown := False;
            Status('Object is hidden');
          end
          else
            BeginTransform(I, P);
          Exit;
        end;
        for I := FDoc.Count - 1 downto 0 do
        begin
          Obj := FDoc[I];
          if Obj.Visible and (PX >= Obj.Left) and (PY >= Obj.Top) and
            (PX < Obj.Left + Obj.Raster.Width) and (PY < Obj.Top + Obj.Raster.Height) and
            (Obj.Raster[PX - Obj.Left, PY - Obj.Top].A > 0) then
          begin
            (* layers: with a group active, a click on its contents moves the group *)
            if FDoc.ActiveLayer.IsGroup and (I >= UnitStart(FDoc, FDoc.ActiveIndex)) and
              (I < FDoc.ActiveIndex) then Break;
            if FDoc.ActiveIndex <> I then
            begin
              FDoc.ActiveIndex := I;
              if Assigned(FOnActiveChanged) then FOnActiveChanged(Self);
            end;
            Break;
          end;
        end;
        Obj := FDoc.ActiveLayer; (* layers: the object (its linked mask follows) *)
        if (Obj <> nil) and not Obj.Locked then
        begin
          FMoveObj := Obj;
          FMoveOrig := Point(Obj.Left, Obj.Top);
          FMoveDone := Point(0, 0);
          FMovePushed := False;
          FView.Cursor := crSizeAll;
        end
        else if (Obj <> nil) and Obj.Locked then
          Status('Object is locked');
        FView.Repaint;
      end;
    ltMagicWand, ltColorRange:
      begin
        FDown := False;
        if (PX < 0) or (PY < 0) or (PX >= FDoc.Width) or (PY >= FDoc.Height) then Exit;
        (* ---- smartplus: through the recorded commands ---- *)
        if FTool = ltMagicWand then
          SelRun(FDoc, FUndo, 'mask.wand', SelWandParams(PX, PY, Options.Tolerance, Options.Contiguous,
            True, OpFromShift(Shift)), ToolName(FTool))
        else
          SelRun(FDoc, FUndo, 'mask.color-range', SelColorRangeParams(PX, PY, Options.Tolerance, True,
            OpFromShift(Shift)), ToolName(FTool));
        (* ---- end smartplus ---- *)
        FView.MaskChanged;
      end;
    ltMaskPaint:
      begin
        FUndo.Push('Paint Mask');
        FMaskPainting := True;
        FMaskAdd := not (ssAlt in Shift) and (Button <> TMouseButton.mbRight);
        B := Brushes[ltMaskPaint];
        MaskPaint(FDoc.Mask, P.X, P.Y, P.X, P.Y, B.Size / 2, B.Hardness, FMaskAdd);
        FView.MaskChanged;
      end;
    ltFill:
      begin
        FDown := False;
        if (PX < 0) or (PY < 0) or (PX >= FDoc.Width) or (PY >= FDoc.Height) then Exit;
        if not CheckPaintable then Exit;
        FUndo.Push('Flood Fill');
        if Button = TMouseButton.mbRight then C := Secondary else C := Primary;
        FloodFill(FDoc, PX, PY, C, Options.Tolerance, Options.Opacity, Options.SampleMerged);
        FView.InvalidateAll;
      end;
    ltText:
      begin
        FDown := False;
        DoText(P);
      end;
    ltCrop:
      begin
        if (ssDouble in Shift) and HasPendingCrop then
        begin
          FDown := False;
          ApplyCrop;
          Exit;
        end;
        FHasCrop := True;
        if MarqueeOpts.Style = msFixedSize then FCropRect := MarqueeRect
        else FCropRect := IntRect(Round(P.X), Round(P.Y), Round(P.X), Round(P.Y));
      end;
    ltMaskLasso:
      begin
        SetLength(FPoints, 1);
        FPoints[0] := FPoint(P.X, P.Y);
      end;
  else
    if BrushKind(FTool, K) then
    begin
      (* Alt-click, or Ctrl-click where the window manager takes Alt-click *)
      if (FTool in [ltClone, ltHeal]) and ((ssAlt in Shift) or (ssCtrl in Shift)) then
      begin
        FDown := False;
        FEngine.SetCloneSource(PX, PY);
        Status(Format('Source set at %d, %d', [PX, PY]));
        FView.Repaint;
        Exit;
      end;
      if (FTool in [ltClone, ltHeal]) and not FEngine.HasCloneSource then
      begin
        FDown := False;
        Status('Alt-click (or Ctrl-click) to set the source first');
        Exit;
      end;
      if not CheckPaintable then
      begin
        FDown := False;
        Exit;
      end;
      FUndo.Push(ToolName(FTool));
      FEngine.Tool := K;
      B := Brushes[FTool];
      if Button = TMouseButton.mbRight then B.Color := Secondary else B.Color := Primary;
      FEngine.Settings := B;
      FEngine.StrokeBegin(P.X, P.Y);
      FStroking := True;
      FlushDirty;
      FHoldTimer.Enabled := FTool = ltAirbrush;
    end;
  end;
end;

procedure TToolController.MouseMove(Shift: TShiftState; const S: TPointF);
var
  P: TPointF;
  DX, DY: Integer;
  B: TBrushSettings;
  SL, SW, SD: Double;
begin
  if (FDoc = nil) or (FView = nil) then Exit;
  if TextEditMouseMove(Shift, S) then Exit; (* ---- livetext ---- *)
  P := DocPt(S);
  if FPolyActive then
  begin
    FCur := P;
    FView.Repaint;
    Exit;
  end;
  if not FDown then
  begin
    if FTool = ltPicker then HoverCursor(S);
    Exit;
  end;
  FCurS := S;
  FCur := P;
  FShift := Shift;
  case FTool of
    ltHand:
      FView.PanTo(S);
    ltZoom:
      FView.Repaint;
    ltPicker:
      if FXform then
        UpdateTransform(P, Shift)
      else if FMoveObj <> nil then
      begin
        DX := Round(P.X - FStart.X);
        DY := Round(P.Y - FStart.Y);
        (* snap the object's edges or centre to guides, grid and image edges *)
        if FView.SnapActive then
        begin
          SL := FMoveOrig.X + (P.X - FStart.X);
          SW := FMoveObj.Raster.Width;
          if FView.SnapDocSpan(0, [SL, SL + SW / 2, SL + SW], SD) then
            DX := RoundHalfUp(SL + SD) - FMoveOrig.X;
          SL := FMoveOrig.Y + (P.Y - FStart.Y);
          SW := FMoveObj.Raster.Height;
          if FView.SnapDocSpan(1, [SL, SL + SW / 2, SL + SW], SD) then
            DY := RoundHalfUp(SL + SD) - FMoveOrig.Y;
        end;
        if not FMovePushed and ((DX <> 0) or (DY <> 0)) then
        begin
          FUndo.Push('Move Object');
          FMovePushed := True;
        end;
        if FMovePushed and FMoveObj.IsGroup then
        begin
          (* layers: every object of the group moves *)
          OffsetUnit(FDoc, FDoc.ActiveIndex, DX - FMoveDone.X, DY - FMoveDone.Y);
          FMoveDone := Point(DX, DY);
          FView.InvalidateAll;
          Status(Format('Group moved by %d, %d', [DX, DY]));
        end
        else if FMovePushed then
        begin
          FMoveObj.Left := FMoveOrig.X + DX;
          FMoveObj.Top := FMoveOrig.Y + DY;
          FView.InvalidateAll;
          Status(Format('Object at %d, %d', [FMoveObj.Left, FMoveObj.Top]));
        end;
      end;
    ltMaskPaint:
      if FMaskPainting then
      begin
        B := Brushes[ltMaskPaint];
        MaskPaint(FDoc.Mask, FLast.X, FLast.Y, P.X, P.Y, B.Size / 2, B.Hardness, FMaskAdd);
        FView.MaskChanged;
      end;
    ltMaskLasso:
      begin
        if Hypot(P.X - FLast.X, P.Y - FLast.Y) * FView.Zoom >= 2 then
        begin
          SetLength(FPoints, Length(FPoints) + 1);
          FPoints[High(FPoints)] := FPoint(P.X, P.Y);
        end
        else
        begin
          FView.Repaint;
          Exit;
        end;
        FView.Repaint;
      end;
    ltCrop:
      begin
        FCropRect := MarqueeRect;
        MarqueeStatus(FCropRect);
        FView.Repaint;
      end;
    ltMaskRect, ltMaskEllipse:
      begin
        MarqueeStatus(MarqueeRect);
        FView.Repaint;
      end;
    ltGradient, ltLine, ltRectShape, ltEllipseShape:
      FView.Repaint;
  else
    if FStroking then
    begin
      FEngine.StrokeTo(P.X, P.Y);
      FlushDirty;
    end;
  end;
  FLast := P;
end;

procedure TToolController.MouseUp(Button: TMouseButton; Shift: TShiftState; const S: TPointF);
var
  P, E: TPointF;
  R: TIntRect;
  C1, C2: TPixel;
begin
  if (FDoc = nil) or (FView = nil) then Exit;
  if TextEditMouseUp(Button, Shift, S) then Exit; (* ---- livetext ---- *)
  if not FDown then Exit;
  FDown := False;
  P := DocPt(S);
  FCur := P;
  FShift := Shift;
  case FTool of
    ltHand:
      begin
        FView.EndPan;
        UpdateCursor;
      end;
    ltPicker:
      if FXform then
      begin
        UpdateTransform(P, Shift);
        EndTransform(True);
        HoverCursor(S);
      end
      else
      begin
        if FMovePushed then FDoc.Changed;
        FMoveObj := nil;
        UpdateCursor;
        HoverCursor(S);
        FView.InvalidateAll;
      end;
    ltZoom:
      begin
        FCurS := S;
        if not ZoomDragged then
        begin
          if FZoomOut then FView.ZoomOutAt(FStartS) else FView.ZoomInAt(FStartS);
        end
        else if FZoomOut then
          FView.ZoomOutAt(PointF((FStartS.X + S.X) / 2, (FStartS.Y + S.Y) / 2))
        else
          FView.ZoomToDocRect(RectF(Min(FStart.X, P.X), Min(FStart.Y, P.Y),
            Max(FStart.X, P.X), Max(FStart.Y, P.Y)));
        FView.Repaint;
      end;
    ltMaskRect, ltMaskEllipse:
      begin
        R := MarqueeRect;
        if (RectWidth(R) < 1) or (RectHeight(R) < 1) then
        begin
          (* a simple click with the replace op clears the mask *)
          if (OpFromShift(FDownShift) = moReplace) and FDoc.HasSelection then
            SelRun(FDoc, FUndo, 'mask.none', nil, 'Mask None'); (* smartplus *)
        end
        else
        begin
          (* the mask op comes from the keys held at mouse-down; keys pressed
             during the drag constrain (Shift square, Alt from centre) *)
          (* ---- smartplus: recorded, with the rectangle as drawn ---- *)
          if FTool = ltMaskRect then
            SelRun(FDoc, FUndo, 'mask.rect', SelRectParams(R, OpFromShift(FDownShift), Options.Feather),
              ToolName(FTool))
          else
            SelRun(FDoc, FUndo, 'mask.ellipse', SelEllipseParams(R, OpFromShift(FDownShift),
              Options.Feather, True), ToolName(FTool));
          (* ---- end smartplus ---- *)
          Status(Format('Mask %d x %d px at %d, %d', [RectWidth(R), RectHeight(R), R.Left, R.Top]));
        end;
        FView.MaskChanged;
      end;
    ltMaskLasso:
      begin
        if Length(FPoints) >= 3 then
        begin
          SelRun(FDoc, FUndo, 'mask.lasso', SelPointsParams(FPoints, OpFromShift(FShift),
            Options.Feather, True), 'Freehand Mask'); (* smartplus *)
        end;
        FPoints := nil;
        FView.MaskChanged;
      end;
    ltMaskPaint:
      begin
        FMaskPainting := False;
        FDoc.Changed;
        FView.MaskChanged;
      end;
    ltCrop:
      begin
        FCropRect := MarqueeRect;
        FHasCrop := (RectWidth(FCropRect) > 1) and (RectHeight(FCropRect) > 1);
        if FHasCrop then
          Status('Press Enter or double-click to crop, Esc to cancel');
        FView.Repaint;
      end;
    ltGradient:
      begin
        E := ConstrainEnd(FStart, P, Shift);
        if (Hypot(E.X - FStart.X, E.Y - FStart.Y) >= 1) and CheckPaintable then
        begin
          FUndo.Push('Gradient');
          if FButton = TMouseButton.mbRight then
          begin
            C1 := Secondary; C2 := Primary;
          end
          else
          begin
            C1 := Primary; C2 := Secondary;
          end;
          GradientFill(FDoc, FStart.X, FStart.Y, E.X, E.Y, C1, C2, Options.GradientKind,
            Options.Opacity, Max(1, Options.Repeats));
          FView.InvalidateAll;
        end
        else
          FView.Repaint;
      end;
    ltLine:
      begin
        E := ConstrainEnd(FStart, P, Shift);
        if CheckPaintable then
        begin
          FUndo.Push('Line');
          DrawLine(FDoc, FStart.X, FStart.Y, E.X, E.Y, Options.LineWidth, Primary, Options.Opacity);
          FView.InvalidateAll;
        end;
      end;
    ltRectShape, ltEllipseShape:
      begin
        R := DragRect(ssShift in Shift);
        (* ---- shapeedit ---- *)
        if Options.ShapeLayer and Assigned(FOnShapeLayer) then
        begin
          if (RectWidth(R) >= 1) and (RectHeight(R) >= 1) then
          begin
            if FTool = ltRectShape then FOnShapeLayer(Self, 'rect', R, nil)
            else FOnShapeLayer(Self, 'ellipse', R, nil);
          end;
          FView.InvalidateAll;
        end
        else
        (* ---- end shapeedit ---- *)
        if (RectWidth(R) >= 1) and (RectHeight(R) >= 1) and CheckPaintable then
        begin
          FUndo.Push(ToolName(FTool));
          if FTool = ltRectShape then
            DrawRectShape(FDoc, R, Options.Filled, Options.LineWidth, Primary, Options.Opacity)
          else
            DrawEllipseShape(FDoc, R, Options.Filled, Options.LineWidth, Primary, Options.Opacity);
          FView.InvalidateAll;
        end
        else
          FView.Repaint;
      end;
  else
    if FStroking then
    begin
      FHoldTimer.Enabled := False;
      FEngine.StrokeTo(P.X, P.Y);
      FEngine.StrokeEnd;
      FStroking := False;
      FlushDirty;
    end;
  end;
end;

function TToolController.KeyDown(var Key: Word; KeyChar: Char; Shift: TShiftState): Boolean;
var
  Obj: TImgObject;
  DX, DY: Integer;
begin
  Result := False;
  if FDoc = nil then Exit;
  if TextEditKeyDown(Key, KeyChar, Shift) then Exit(True); (* ---- livetext ---- *)
  if Key = vkEscape then
  begin
    if FPolyActive or FHasCrop or FDown then
    begin
      Cancel;
      Result := True;
    end;
  end
  else if Key = vkReturn then
  begin
    if FPolyActive then
    begin
      FinishPolygon;
      Result := True;
    end
    else if HasPendingCrop then
    begin
      ApplyCrop;
      Result := True;
    end;
  end
  else if (Key = vkBack) and FPolyActive and (Length(FPoints) > 0) then
  begin
    SetLength(FPoints, Length(FPoints) - 1);
    if FView <> nil then FView.Repaint;
    Result := True;
  end
  else if (FTool = ltPicker) and ((Key = vkLeft) or (Key = vkRight) or (Key = vkUp) or (Key = vkDown)) then
  begin
    Obj := FDoc.Active;
    if (Obj = nil) or Obj.Locked then Exit;
    DX := 0; DY := 0;
    case Key of
      vkLeft: DX := -1;
      vkRight: DX := 1;
      vkUp: DY := -1;
      vkDown: DY := 1;
    end;
    if ssShift in Shift then
    begin
      DX := DX * 10; DY := DY * 10;
    end;
    FUndo.Push('Nudge Object');
    if FDoc.ActiveLayer.IsGroup then OffsetUnit(FDoc, FDoc.ActiveIndex, DX, DY) (* layers *)
    else
    begin
      Obj.Left := Obj.Left + DX;
      Obj.Top := Obj.Top + DY;
    end;
    FDoc.Changed;
    if FView <> nil then FView.InvalidateAll;
    Result := True;
  end;
  if Result then Key := 0;
end;

(* ---------- snapping and fixed ratio / size marquee (guides workstream) ---------- *)

const
  (* tools whose points snap to guides, grid lines and image edges *)
  SnapTools: set of TFPTool = [ltMaskRect, ltMaskEllipse, ltMaskPolygon, ltCrop,
    ltLine, ltRectShape, ltEllipseShape, ltPolygonShape, ltGradient, ltText];

function TToolController.DocPt(const S: TPointF): TPointF;
begin
  FRawCur := FView.ScreenToDoc(S);
  if FTool in SnapTools then Result := FView.SnapDocPoint(FRawCur)
  else Result := FRawCur;
end;

function TToolController.MarqueeRect: TIntRect;
var
  Square, Centre: Boolean;
  W, H: Integer;
  D: Double;
begin
  if FTool = ltCrop then
  begin
    Square := ssShift in FShift;
    Centre := ssAlt in FShift;
  end
  else
  begin
    (* Shift / Alt held at mouse-down pick the mask op; pressed later they constrain *)
    Square := (ssCtrl in FShift) or ((ssShift in FShift) and not (ssShift in FDownShift));
    Centre := (ssAlt in FShift) and not (ssAlt in FDownShift);
  end;
  if MarqueeOpts.Style = msFixedSize then
  begin
    FixedSizePixels(MarqueeOpts, FDoc.DPI, W, H);
    Result := MarqueeFixedRect(W, H, FRawCur.X, FRawCur.Y, Centre);
    (* snapping moves the rectangle; the size never changes *)
    if FView.SnapDocSpan(0, [Result.Left, (Result.Left + Result.Right) / 2, Result.Right], D) then
    begin
      Inc(Result.Left, RoundHalfUp(D));
      Result.Right := Result.Left + W;
    end;
    if FView.SnapDocSpan(1, [Result.Top, (Result.Top + Result.Bottom) / 2, Result.Bottom], D) then
    begin
      Inc(Result.Top, RoundHalfUp(D));
      Result.Bottom := Result.Top + H;
    end;
  end
  else
    Result := MarqueeDragRect(MarqueeOpts, FStart.X, FStart.Y, FCur.X, FCur.Y, Square, Centre);
end;

procedure TToolController.MarqueeStatus(const R: TIntRect);
var
  U: TRulerUnit;
  S: string;
begin
  U := GuidePrefs.Units;
  S := Format('%s x %s %s', [FormatUnitValue(PixelsToUnits(RectWidth(R), U, FDoc.DPI), 2),
    FormatUnitValue(PixelsToUnits(RectHeight(R), U, FDoc.DPI), 2), RulerUnitAbbrev[U]]);
  if U <> ruPixels then S := S + Format('  (%d x %d px)', [RectWidth(R), RectHeight(R)]);
  Status(S + Format('  at %d, %d', [R.Left, R.Top]));
end;

(* ---------- clone / healing source cursor ---------- *)

(* A brush-sized circle with a crosshair where the source tool samples:
   at the source point right after Alt-click, at cursor + offset while
   hovering (aligned mode) and during a stroke. Overlay only. *)
procedure TToolController.DrawCloneSource(ACanvas: TCanvas);
var
  Pending: Boolean;
  SX, SY, DX, DY: Integer;
  P: TPointF;
  C: TPointF;
  R: Single;
  E: TRectF;
begin
  if (FView = nil) or (FEngine = nil) or not (FTool in [ltClone, ltHeal]) then Exit;
  if not FEngine.GetCloneState(Pending, SX, SY, DX, DY) then Exit;
  if FStroking and FEngine.IsStroking then
    P := PointF(FCur.X + DX, FCur.Y + DY)
  else if Pending then
    P := PointF(SX + 0.5, SY + 0.5)
  else if FView.MouseInside then
  begin
    P := FView.ScreenToDoc(FView.MousePos);
    P := PointF(P.X + DX, P.Y + DY);
  end
  else
    Exit;
  C := FView.DocToScreen(P.X, P.Y);
  R := Max(3, Brushes[FTool].Size / 2 * FView.Zoom);
  E := RectF(C.X - R, C.Y - R, C.X + R, C.Y + R);
  ACanvas.Stroke.Kind := TBrushKind.Solid;
  ACanvas.Stroke.Dash := TStrokeDash.Solid;
  ACanvas.Stroke.Thickness := 1;
  ACanvas.Stroke.Color := $E0000000;
  ACanvas.DrawEllipse(E, 1);
  ACanvas.DrawLine(PointF(C.X - 6, C.Y + 0.5), PointF(C.X + 7, C.Y + 0.5), 1);
  ACanvas.DrawLine(PointF(C.X + 0.5, C.Y - 6), PointF(C.X + 0.5, C.Y + 7), 1);
  E.Inflate(-1, -1);
  ACanvas.Stroke.Color := $E0FFFFFF;
  ACanvas.DrawEllipse(E, 1);
  ACanvas.DrawLine(PointF(C.X - 6, C.Y - 0.5), PointF(C.X + 7, C.Y - 0.5), 1);
  ACanvas.DrawLine(PointF(C.X - 0.5, C.Y - 6), PointF(C.X - 0.5, C.Y + 7), 1);
end;

(* ---------- zoom marquee ---------- *)

function TToolController.ZoomDragged: Boolean;
begin
  (* tiny drags count as clicks *)
  Result := (Abs(FCurS.X - FStartS.X) >= 5) or (Abs(FCurS.Y - FStartS.Y) >= 5);
end;

(* ---------- object transform handles ---------- *)

const
  (* direction of each handle from the box centre: -1, 0 or 1 *)
  HandleDX: array[0..7] of Integer = (-1, 0, 1, 1, 1, 0, -1, -1);
  HandleDY: array[0..7] of Integer = (-1, -1, -1, 0, 1, 1, 1, 0);

function TToolController.HandleCursor(H: Integer): TCursor;
begin
  case H of
    ohTopLeft, ohBottomRight: Result := crSizeNWSE;
    ohTopRight, ohBottomLeft: Result := crSizeNESW;
    ohTop, ohBottom: Result := crSizeNS;
    ohLeft, ohRight: Result := crSizeWE;
    ohRotate: Result := crHandPoint; (* FMX has no rotate cursor *)
  else
    Result := crArrow;
  end;
end;

procedure TToolController.HoverCursor(const S: TPointF);
var
  H: Integer;
  C: TCursor;
begin
  if (FView = nil) or (FDoc = nil) then Exit;
  H := FView.ObjectHandleAt(S);
  if (FDoc.Active = nil) or FDoc.Active.Locked then H := ohNone;
  C := HandleCursor(H);
  if FView.Cursor <> C then FView.Cursor := C;
end;

procedure TToolController.BeginTransform(H: Integer; const P: TPointF);
var
  Obj: TImgObject;
  W, Hh, CX, CY: Single;
begin
  Obj := FDoc.Active;
  FXObj := Obj;
  FXHandle := H;
  W := Obj.Raster.Width;
  Hh := Obj.Raster.Height;
  FXRect := RectF(Obj.Left, Obj.Top, Obj.Left + W, Obj.Top + Hh);
  CX := Obj.Left + W / 2;
  CY := Obj.Top + Hh / 2;
  FXT := IdentityTransform(CX, CY);
  if (H >= ohTopLeft) and (H <= ohLeft) then
    FXGrab := PointF(CX + HandleDX[H] * W / 2 - P.X, CY + HandleDY[H] * Hh / 2 - P.Y)
  else
    FXGrab := PointF(0, 0);
  if FXBmp = nil then FXBmp := TBitmap.Create;
  RasterToBitmap(Obj.Raster, FXBmp);
  (* hide the object in the cached composite once; the overlay draws it
     transformed through the canvas matrix while the mouse moves *)
  FXWasVisible := Obj.Visible;
  Obj.Visible := False;
  FXform := True;
  FView.TransformActive := True;
  FView.Cursor := HandleCursor(H);
  FView.InvalidateAll;
end;

procedure TToolController.UpdateTransform(const P: TPointF; Shift: TShiftState);
var
  W, H, CX, CY, PX, PY, SX, SY, M, A0, A1, Ang: Single;
  HX, HY: Integer;
  MX, MY: Single;
begin
  if not FXform then Exit;
  W := FXRect.Width;
  H := FXRect.Height;
  CX := (FXRect.Left + FXRect.Right) / 2;
  CY := (FXRect.Top + FXRect.Bottom) / 2;
  if FXHandle = ohRotate then
  begin
    A0 := ArcTan2(FStart.Y - CY, FStart.X - CX);
    A1 := ArcTan2(P.Y - CY, P.X - CX);
    Ang := RadToDeg(A1 - A0);
    while Ang > 180 do Ang := Ang - 360;
    while Ang <= -180 do Ang := Ang + 360;
    if ssShift in Shift then Ang := Round(Ang / 15) * 15;
    FXT := IdentityTransform(CX, CY);
    FXT.Angle := Ang;
    Status(Format('Rotate %.1f'#$B0, [Ang]));
  end
  else
  begin
    HX := HandleDX[FXHandle];
    HY := HandleDY[FXHandle];
    MX := P.X + FXGrab.X;
    MY := P.Y + FXGrab.Y;
    (* the opposite handle stays put; Alt scales around the centre *)
    if HX = 0 then
    begin
      PX := CX; SX := 1;
    end
    else if ssAlt in Shift then
    begin
      PX := CX; SX := (MX - CX) / (HX * W / 2);
    end
    else
    begin
      PX := CX - HX * W / 2; SX := (MX - PX) / (HX * W);
    end;
    if HY = 0 then
    begin
      PY := CY; SY := 1;
    end
    else if ssAlt in Shift then
    begin
      PY := CY; SY := (MY - CY) / (HY * H / 2);
    end
    else
    begin
      PY := CY - HY * H / 2; SY := (MY - PY) / (HY * H);
    end;
    if ssShift in Shift then
    begin
      if (HX <> 0) and (HY <> 0) then
      begin
        M := Max(Abs(SX), Abs(SY));
        if SX < 0 then SX := -M else SX := M;
        if SY < 0 then SY := -M else SY := M;
      end
      else if HX <> 0 then
        SY := Abs(SX)
      else
        SX := Abs(SY);
    end;
    (* never collapse below one pixel *)
    if Abs(SX) * W < 1 then
    begin
      if SX < 0 then SX := -1 / W else SX := 1 / W;
    end;
    if Abs(SY) * H < 1 then
    begin
      if SY < 0 then SY := -1 / H else SY := 1 / H;
    end;
    FXT := IdentityTransform(PX, PY);
    FXT.ScaleX := SX;
    FXT.ScaleY := SY;
    Status(Format('Scale %.0f%% x %.0f%%  (%d x %d px)',
      [SX * 100, SY * 100, Round(Abs(SX) * W), Round(Abs(SY) * H)]));
  end;
  FView.Repaint;
end;

procedure TToolController.EndTransform(Commit: Boolean);
var
  Obj: TImgObject;
  T: TObjTransform;
  Changed: Boolean;
begin
  if not FXform then Exit;
  FXform := False;
  Obj := FXObj;
  FXObj := nil;
  T := FXT;
  Obj.Visible := FXWasVisible;
  if FView <> nil then FView.TransformActive := False;
  Changed := (Abs(T.ScaleX - 1) > 1E-4) or (Abs(T.ScaleY - 1) > 1E-4) or (Abs(T.Angle) > 0.01);
  if Commit and Changed and (FDoc <> nil) then
  begin
    FUndo.Push('Transform Object');
    FBusy := True;
    try
      HiTransformObject(FDoc, Obj, T, rqBicubic); (* hifx: 8-bit objects: TransformObject *)
    finally
      FBusy := False;
    end;
    FDoc.Changed;
    Status(Format('Object is now %d x %d at %d, %d',
      [Obj.Raster.Width, Obj.Raster.Height, Obj.Left, Obj.Top]));
  end;
  if FView <> nil then
  begin
    UpdateCursor;
    FView.InvalidateAll;
  end;
end;

procedure TToolController.DrawTransformPreview(ACanvas: TCanvas);
var
  Saved, M: TMatrix;
  Z: Single;
  Pts: array[0..3] of TFPoint;
  S: array[0..3] of TPointF;
  I: Integer;
  C: TPointF;
begin
  if (FXObj = nil) or (FXBmp = nil) then Exit;
  Z := FView.Zoom;
  (* object pixels -> document: move the pivot to the origin, scale, rotate,
     move back; document -> view: zoom and offset *)
  M := TMatrix.CreateTranslation(FXRect.Left - FXT.PivotX, FXRect.Top - FXT.PivotY) *
    TMatrix.CreateScaling(FXT.ScaleX, FXT.ScaleY) *
    TMatrix.CreateRotation(DegToRad(FXT.Angle)) *
    TMatrix.CreateTranslation(FXT.PivotX, FXT.PivotY) *
    TMatrix.CreateScaling(Z, Z) *
    TMatrix.CreateTranslation(FView.OriginX, FView.OriginY);
  Saved := ACanvas.Matrix;
  try
    ACanvas.SetMatrix(M * Saved);
    ACanvas.DrawBitmap(FXBmp, RectF(0, 0, FXBmp.Width, FXBmp.Height),
      RectF(0, 0, FXRect.Width, FXRect.Height), FXObj.Opacity / 255, False);
  finally
    ACanvas.SetMatrix(Saved);
  end;
  (* transformed outline *)
  TransformedCorners(FXT, FXRect.Left, FXRect.Top, FXRect.Right, FXRect.Bottom, Pts);
  for I := 0 to 3 do S[I] := FView.DocToScreen(Pts[I].X, Pts[I].Y);
  ACanvas.Stroke.Thickness := 1;
  ACanvas.Stroke.Dash := TStrokeDash.Solid;
  ACanvas.Stroke.Color := TAlphaColors.Black;
  for I := 0 to 3 do ACanvas.DrawLine(S[I], S[(I + 1) mod 4], 1);
  ACanvas.Stroke.Color := TAlphaColors.White;
  ACanvas.Stroke.Dash := TStrokeDash.Dash;
  for I := 0 to 3 do ACanvas.DrawLine(S[I], S[(I + 1) mod 4], 1);
  ACanvas.Stroke.Dash := TStrokeDash.Solid;
  (* pivot marker *)
  C := FView.DocToScreen(FXT.PivotX, FXT.PivotY);
  ACanvas.Stroke.Color := $FF0078D7;
  ACanvas.DrawLine(PointF(C.X - 5, C.Y), PointF(C.X + 5, C.Y), 1);
  ACanvas.DrawLine(PointF(C.X, C.Y - 5), PointF(C.X, C.Y + 5), 1);
end;

procedure TToolController.DrawPolyline(ACanvas: TCanvas; const Pts: TFPointArray; Closed: Boolean);
var
  I: Integer;
  A, B: TPointF;
begin
  if Length(Pts) < 2 then Exit;
  for I := 1 to High(Pts) do
  begin
    A := FView.DocToScreen(Pts[I - 1].X, Pts[I - 1].Y);
    B := FView.DocToScreen(Pts[I].X, Pts[I].Y);
    ACanvas.DrawLine(A, B, 1);
  end;
  if Closed then
  begin
    A := FView.DocToScreen(Pts[High(Pts)].X, Pts[High(Pts)].Y);
    B := FView.DocToScreen(Pts[0].X, Pts[0].Y);
    ACanvas.DrawLine(A, B, 1);
  end;
end;

procedure TToolController.DrawOverlay(Sender: TObject; ACanvas: TCanvas);
var
  R: TRectF;
  A, B, E: TPointF;
  Pts: TFPointArray;
  N: Integer;
  ClrA, ClrB: TAlphaColor;

  procedure DualRect(const RR: TRectF; Ellipse: Boolean);
  begin
    ACanvas.Stroke.Dash := TStrokeDash.Solid;
    ACanvas.Stroke.Color := TAlphaColors.Black;
    if Ellipse then ACanvas.DrawEllipse(RR, 1) else ACanvas.DrawRect(RR, 0, 0, AllCorners, 1);
    ACanvas.Stroke.Color := TAlphaColors.White;
    ACanvas.Stroke.Dash := TStrokeDash.Dash;
    if Ellipse then ACanvas.DrawEllipse(RR, 1) else ACanvas.DrawRect(RR, 0, 0, AllCorners, 1);
    ACanvas.Stroke.Dash := TStrokeDash.Solid;
  end;

  function ScreenRect(const IR: TIntRect): TRectF;
  begin
    Result := FView.DocRectToScreen(IR);
    Result := RectF(Round(Result.Left) + 0.5, Round(Result.Top) + 0.5,
      Round(Result.Right) + 0.5, Round(Result.Bottom) + 0.5);
  end;

begin
  if (FDoc = nil) or (FView = nil) then Exit;
  ACanvas.Stroke.Kind := TBrushKind.Solid;
  ACanvas.Stroke.Thickness := 1;
  ACanvas.Fill.Kind := TBrushKind.Solid;
  ClrA := PixelToAlphaColor(Primary);
  ClrB := PixelToAlphaColor(Secondary);

  (* crop rectangle with darkened surroundings *)
  if FHasCrop and (FTool = ltCrop) then
  begin
    R := ScreenRect(FCropRect);
    ACanvas.Fill.Color := $80000000;
    ACanvas.FillRect(RectF(0, 0, FView.Width, R.Top), 0, 0, AllCorners, 1);
    ACanvas.FillRect(RectF(0, R.Bottom, FView.Width, FView.Height), 0, 0, AllCorners, 1);
    ACanvas.FillRect(RectF(0, R.Top, R.Left, R.Bottom), 0, 0, AllCorners, 1);
    ACanvas.FillRect(RectF(R.Right, R.Top, FView.Width, R.Bottom), 0, 0, AllCorners, 1);
    DualRect(R, False);
  end;

  if FPolyActive and (Length(FPoints) > 0) then
  begin
    Pts := Copy(FPoints);
    N := Length(Pts);
    SetLength(Pts, N + 1);
    Pts[N] := FPoint(FCur.X, FCur.Y);
    ACanvas.Stroke.Dash := TStrokeDash.Solid;
    ACanvas.Stroke.Color := TAlphaColors.Black;
    DrawPolyline(ACanvas, Pts, False);
    ACanvas.Stroke.Color := TAlphaColors.White;
    ACanvas.Stroke.Dash := TStrokeDash.Dash;
    DrawPolyline(ACanvas, Pts, False);
    ACanvas.Stroke.Dash := TStrokeDash.Solid;
    A := FView.DocToScreen(FPoints[0].X, FPoints[0].Y);
    ACanvas.Fill.Color := TAlphaColors.Yellow;
    ACanvas.FillEllipse(RectF(A.X - 3, A.Y - 3, A.X + 3, A.Y + 3), 1);
    Exit;
  end;

  DrawCloneSource(ACanvas);
  TextEditDrawOverlay(ACanvas, FView); (* ---- livetext ---- *)
  if not FDown then Exit;
  case FTool of
    ltPicker:
      if FXform then DrawTransformPreview(ACanvas);
    ltZoom:
      if ZoomDragged then
        DualRect(RectF(Round(Min(FStartS.X, FCurS.X)) + 0.5, Round(Min(FStartS.Y, FCurS.Y)) + 0.5,
          Round(Max(FStartS.X, FCurS.X)) + 0.5, Round(Max(FStartS.Y, FCurS.Y)) + 0.5), False);
    ltMaskRect, ltMaskEllipse:
      DualRect(ScreenRect(MarqueeRect), FTool = ltMaskEllipse);
    ltRectShape, ltEllipseShape:
      begin
        R := ScreenRect(DragRect(ssShift in FShift));
        ACanvas.Stroke.Color := ClrA;
        ACanvas.Stroke.Thickness := Max(1, Options.LineWidth * FView.Zoom);
        if Options.Filled then
        begin
          ACanvas.Fill.Color := ClrA;
          if FTool = ltRectShape then ACanvas.FillRect(R, 0, 0, AllCorners, 0.6)
          else ACanvas.FillEllipse(R, 0.6);
        end
        else if FTool = ltRectShape then ACanvas.DrawRect(R, 0, 0, AllCorners, 0.8)
        else ACanvas.DrawEllipse(R, 0.8);
        ACanvas.Stroke.Thickness := 1;
      end;
    ltLine:
      begin
        E := ConstrainEnd(FStart, FCur, FShift);
        A := FView.DocToScreen(FStart.X, FStart.Y);
        B := FView.DocToScreen(E.X, E.Y);
        ACanvas.Stroke.Color := ClrA;
        ACanvas.Stroke.Thickness := Max(1, Options.LineWidth * FView.Zoom);
        ACanvas.DrawLine(A, B, 0.8);
        ACanvas.Stroke.Thickness := 1;
      end;
    ltGradient:
      begin
        E := ConstrainEnd(FStart, FCur, FShift);
        A := FView.DocToScreen(FStart.X, FStart.Y);
        B := FView.DocToScreen(E.X, E.Y);
        ACanvas.Stroke.Color := TAlphaColors.Black;
        ACanvas.Stroke.Thickness := 3;
        ACanvas.DrawLine(A, B, 1);
        ACanvas.Stroke.Color := TAlphaColors.White;
        ACanvas.Stroke.Thickness := 1;
        ACanvas.DrawLine(A, B, 1);
        ACanvas.Fill.Color := ClrA;
        ACanvas.FillEllipse(RectF(A.X - 5, A.Y - 5, A.X + 5, A.Y + 5), 1);
        ACanvas.DrawEllipse(RectF(A.X - 5, A.Y - 5, A.X + 5, A.Y + 5), 1);
        ACanvas.Fill.Color := ClrB;
        ACanvas.FillEllipse(RectF(B.X - 5, B.Y - 5, B.X + 5, B.Y + 5), 1);
        ACanvas.DrawEllipse(RectF(B.X - 5, B.Y - 5, B.X + 5, B.Y + 5), 1);
      end;
    ltMaskLasso:
      begin
        ACanvas.Stroke.Dash := TStrokeDash.Solid;
        ACanvas.Stroke.Color := TAlphaColors.Black;
        DrawPolyline(ACanvas, FPoints, False);
        ACanvas.Stroke.Color := TAlphaColors.White;
        ACanvas.Stroke.Dash := TStrokeDash.Dot;
        DrawPolyline(ACanvas, FPoints, False);
        ACanvas.Stroke.Dash := TStrokeDash.Solid;
      end;
  end;
end;

end.
