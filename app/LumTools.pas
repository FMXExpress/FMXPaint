unit LumTools;

(*
  Lumina Image Studio - tool controller.
  A mouse state machine that turns view mouse events into engine calls
  (masks, brushes, fills, shapes, crop, text ...). Every modifying action
  pushes an undo step first.
*)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  FMX.Types, FMX.Controls, FMX.Graphics,
  ImgCore, ImgMask, ImgPaint, ImgUndo, LumBridge, LumCanvas;

type
  TLumTool = (ltPicker, ltMaskRect, ltMaskEllipse, ltMaskLasso, ltMaskPolygon,
    ltMagicWand, ltColorRange, ltMaskPaint, ltCrop, ltHand, ltZoom, ltEyedropper,
    ltPaint, ltAirbrush, ltEraser, ltClone, ltSmudge, ltBlur, ltSharpen,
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
  end;

  TStatusEvent = procedure(Sender: TObject; const Msg: string) of object;
  TTextRequestEvent = function(Sender: TObject; var P: TTextParams): Boolean of object;

  TToolController = class
  private
    FDoc: TImgDocument;
    FView: TLumView;
    FUndo: TUndoStack;
    FEngine: TBrushEngine;
    FTool: TLumTool;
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
    FMovePushed: Boolean;
    FCropRect: TIntRect;
    FHasCrop: Boolean;
    FStroking: Boolean;
    FMaskPainting: Boolean;
    FMaskAdd: Boolean;
    FBusy: Boolean;
    FHoldTimer: TTimer;
    FOnStatus: TStatusEvent;
    FOnColorsChanged: TNotifyEvent;
    FOnActiveChanged: TNotifyEvent;
    FOnTextRequest: TTextRequestEvent;
    procedure Status(const S: string);
    function OpFromShift(Shift: TShiftState): TMaskOp;
    function DragRect(Constrain: Boolean): TIntRect;
    function ConstrainEnd(const A, B: TPointF; Shift: TShiftState): TPointF;
    function BrushKind(T: TLumTool; out K: TToolKind): Boolean;
    function CheckPaintable: Boolean;
    procedure FlushDirty;
    procedure FinishPolygon;
    procedure ApplyCrop;
    procedure DoText(const P: TPointF);
    function CompositeSource: TRaster;
    procedure UpdateCursor;
    procedure DrawPolyline(ACanvas: TCanvas; const Pts: TFPointArray; Closed: Boolean);
    procedure SetTool(const Value: TLumTool);
    procedure HoldTick(Sender: TObject);
  public
    Options: TToolOptions;
    Brushes: array[TLumTool] of TBrushSettings;
    Primary, Secondary: TPixel;
    constructor Create;
    destructor Destroy; override;
    procedure Attach(ADoc: TImgDocument; AView: TLumView; AUndo: TUndoStack);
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
    property Tool: TLumTool read FTool write SetTool;
    property Doc: TImgDocument read FDoc;
    property Undo: TUndoStack read FUndo;
    property Busy: Boolean read FBusy;
    property OnStatus: TStatusEvent read FOnStatus write FOnStatus;
    property OnColorsChanged: TNotifyEvent read FOnColorsChanged write FOnColorsChanged;
    property OnActiveChanged: TNotifyEvent read FOnActiveChanged write FOnActiveChanged;
    property OnTextRequest: TTextRequestEvent read FOnTextRequest write FOnTextRequest;
  end;

function ToolName(T: TLumTool): string;
function ToolHint(T: TLumTool): string;
function MaskOpName(Op: TMaskOp): string;

implementation

function ToolName(T: TLumTool): string;
const
  N: array[TLumTool] of string = ('Object Picker', 'Rectangle Mask', 'Ellipse Mask',
    'Freehand Mask', 'Polygon Mask', 'Magic Wand', 'Color Range Mask', 'Paint-on Mask',
    'Crop', 'Hand', 'Zoom', 'Eyedropper',
    'Paint Brush', 'Airbrush', 'Eraser', 'Clone', 'Smudge', 'Blur Brush', 'Sharpen Brush',
    'Lighten', 'Darken', 'Tint', 'Color Replace',
    'Flood Fill', 'Gradient', 'Line', 'Rectangle', 'Ellipse', 'Polygon', 'Text');
begin
  Result := N[T];
end;

function ToolHint(T: TLumTool): string;
begin
  case T of
    ltPicker: Result := 'Object Picker (V) - click to pick the object under the cursor, drag to move it';
    ltMaskRect: Result := 'Rectangle Mask (M) - drag; Shift adds, Alt subtracts, Ctrl makes a square';
    ltMaskEllipse: Result := 'Ellipse Mask - drag; Shift adds, Alt subtracts, Ctrl makes a circle';
    ltMaskLasso: Result := 'Freehand Mask (L) - drag around an area';
    ltMaskPolygon: Result := 'Polygon Mask - click points, double-click or Enter to close';
    ltMagicWand: Result := 'Magic Wand (W) - mask similar colours';
    ltColorRange: Result := 'Color Range Mask - mask a colour everywhere in the image';
    ltMaskPaint: Result := 'Paint-on Mask - paint the mask; Alt erases it';
    ltCrop: Result := 'Crop (C) - drag a rectangle, Enter or double-click to crop';
    ltHand: Result := 'Hand (H) - drag to scroll the view';
    ltZoom: Result := 'Zoom (Z) - click to zoom in, Alt-click or right-click to zoom out';
    ltEyedropper: Result := 'Eyedropper (I) - left click sets primary, right click secondary';
    ltPaint: Result := 'Paint Brush (B)';
    ltAirbrush: Result := 'Airbrush (A)';
    ltEraser: Result := 'Eraser (E)';
    ltClone: Result := 'Clone (S) - Alt-click to set the source';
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
  T: TLumTool;
begin
  inherited Create;
  for T := Low(TLumTool) to High(TLumTool) do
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
  FHoldTimer.Free;
  FEngine.Free;
  inherited;
end;

procedure TToolController.Attach(ADoc: TImgDocument; AView: TLumView; AUndo: TUndoStack);
begin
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

procedure TToolController.SetTool(const Value: TLumTool);
begin
  if FTool = Value then Exit;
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
  case FTool of
    ltHand: FView.Cursor := crHandPoint;
    ltPicker: FView.Cursor := crArrow;
    ltText: FView.Cursor := crIBeam;
  else
    FView.Cursor := crCross;
  end;
end;

function TToolController.BrushKind(T: TLumTool; out K: TToolKind): Boolean;
begin
  Result := True;
  case T of
    ltPaint: K := tkPaint;
    ltAirbrush: K := tkAirbrush;
    ltEraser: K := tkEraser;
    ltClone: K := tkClone;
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
begin
  Result := (FDoc <> nil) and CanPaintActive(FDoc);
  if not Result then
    Status('The active object is hidden or locked');
end;

function TToolController.CompositeSource: TRaster;
begin
  Result := TRaster.Create(FDoc.Width, FDoc.Height);
  FDoc.Composite(Result, False);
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
    FUndo.Push('Polygon Mask');
    MaskPolygon(FDoc.Mask, FPoints, FPolyOp, Options.Feather);
    FDoc.Changed;
  end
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
  Src: TRaster;
  C: TPixel;
  B: TBrushSettings;
begin
  if (FDoc = nil) or (FView = nil) or FBusy then Exit;
  P := FView.ScreenToDoc(S);
  FDown := True;
  FButton := Button;
  FShift := Shift;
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
      begin
        FDown := False;
        if (ssAlt in Shift) or (Button = TMouseButton.mbRight) then FView.ZoomOutAt(S)
        else FView.ZoomInAt(S);
      end;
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
        for I := FDoc.Count - 1 downto 0 do
        begin
          Obj := FDoc[I];
          if Obj.Visible and (PX >= Obj.Left) and (PY >= Obj.Top) and
            (PX < Obj.Left + Obj.Raster.Width) and (PY < Obj.Top + Obj.Raster.Height) and
            (Obj.Raster[PX - Obj.Left, PY - Obj.Top].A > 0) then
          begin
            if FDoc.ActiveIndex <> I then
            begin
              FDoc.ActiveIndex := I;
              if Assigned(FOnActiveChanged) then FOnActiveChanged(Self);
            end;
            Break;
          end;
        end;
        Obj := FDoc.Active;
        if (Obj <> nil) and not Obj.Locked then
        begin
          FMoveObj := Obj;
          FMoveOrig := Point(Obj.Left, Obj.Top);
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
        Src := CompositeSource;
        try
          FUndo.Push(ToolName(FTool));
          if FTool = ltMagicWand then
            MaskMagicWand(FDoc.Mask, Src, PX, PY, Options.Tolerance, Options.Contiguous, OpFromShift(Shift))
          else
            MaskColorRange(FDoc.Mask, Src, Src[PX, PY], Options.Tolerance, OpFromShift(Shift));
        finally
          Src.Free;
        end;
        FDoc.Changed;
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
        FCropRect := IntRect(Round(P.X), Round(P.Y), Round(P.X), Round(P.Y));
      end;
    ltMaskLasso:
      begin
        SetLength(FPoints, 1);
        FPoints[0] := FPoint(P.X, P.Y);
      end;
  else
    if BrushKind(FTool, K) then
    begin
      if (FTool = ltClone) and (ssAlt in Shift) then
      begin
        FDown := False;
        FEngine.SetCloneSource(PX, PY);
        Status(Format('Clone source set at %d, %d', [PX, PY]));
        Exit;
      end;
      if (FTool = ltClone) and not FEngine.HasCloneSource then
      begin
        FDown := False;
        Status('Alt-click to set the clone source first');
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
begin
  if (FDoc = nil) or (FView = nil) then Exit;
  P := FView.ScreenToDoc(S);
  if FPolyActive then
  begin
    FCur := P;
    FView.Repaint;
    Exit;
  end;
  if not FDown then Exit;
  FCurS := S;
  FCur := P;
  FShift := Shift;
  case FTool of
    ltHand:
      FView.PanTo(S);
    ltPicker:
      if FMoveObj <> nil then
      begin
        DX := Round(P.X - FStart.X);
        DY := Round(P.Y - FStart.Y);
        if not FMovePushed and ((DX <> 0) or (DY <> 0)) then
        begin
          FUndo.Push('Move Object');
          FMovePushed := True;
        end;
        if FMovePushed then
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
        FCropRect := DragRect(ssShift in Shift);
        FView.Repaint;
      end;
    ltMaskRect, ltMaskEllipse, ltGradient, ltLine, ltRectShape, ltEllipseShape:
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
  if not FDown then Exit;
  FDown := False;
  P := FView.ScreenToDoc(S);
  FCur := P;
  case FTool of
    ltHand:
      begin
        FView.EndPan;
        UpdateCursor;
      end;
    ltPicker:
      begin
        if FMovePushed then FDoc.Changed;
        FMoveObj := nil;
        UpdateCursor;
        FView.InvalidateAll;
      end;
    ltMaskRect, ltMaskEllipse:
      begin
        R := DragRect(ssCtrl in Shift);
        if (RectWidth(R) < 1) or (RectHeight(R) < 1) then
        begin
          (* a simple click with the replace op clears the mask *)
          if (OpFromShift(Shift) = moReplace) and FDoc.HasSelection then
          begin
            FUndo.Push('Mask None');
            FDoc.SelectNone;
          end;
        end
        else
        begin
          FUndo.Push(ToolName(FTool));
          if FTool = ltMaskRect then
            MaskRect(FDoc.Mask, R, OpFromShift(FShift), Options.Feather)
          else
            MaskEllipse(FDoc.Mask, R, OpFromShift(FShift), Options.Feather);
          FDoc.Changed;
        end;
        FView.MaskChanged;
      end;
    ltMaskLasso:
      begin
        if Length(FPoints) >= 3 then
        begin
          FUndo.Push('Freehand Mask');
          MaskPolygon(FDoc.Mask, FPoints, OpFromShift(FShift), Options.Feather);
          FDoc.Changed;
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
        FCropRect := DragRect(ssShift in Shift);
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
    Obj.Left := Obj.Left + DX;
    Obj.Top := Obj.Top + DY;
    FDoc.Changed;
    if FView <> nil then FView.InvalidateAll;
    Result := True;
  end;
  if Result then Key := 0;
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

  if not FDown then Exit;
  case FTool of
    ltMaskRect, ltMaskEllipse:
      DualRect(ScreenRect(DragRect(ssCtrl in FShift)), FTool = ltMaskEllipse);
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
