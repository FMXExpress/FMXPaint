unit FPCanvas;

(*
  FMXPaint - the image view control.
  Draws the document composite (cached bitmap, partial updates during
  strokes), marching ants, grids, object handles and tool overlays.
  Handles zoom, scrolling and panning, and maps mouse positions to
  document coordinates.
*)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  System.Math.Vectors,
  FMX.Types, FMX.Controls, FMX.Graphics, FMX.StdCtrls,
  ImgCore, ImgMask, ImgGuides, FPBridge,
  ImgArtboard, ImgPsdGuides; (* frame12: artboard guides *)

type
  TOverlayEvent = procedure(Sender: TObject; ACanvas: TCanvas) of object;
  TViewMouseEvent = procedure(Sender: TObject; Button: TMouseButton;
    Shift: TShiftState; const ScreenPt: TPointF) of object;
  TViewMoveEvent = procedure(Sender: TObject; Shift: TShiftState;
    const ScreenPt: TPointF) of object;
  (* rulers / guides: Desc is the undo step name of a guide edit about to happen *)
  TViewTextEvent = procedure(Sender: TObject; const Desc: string) of object;

  (* --- colour management (FPColour) ---
     Converts rectangle R of the composite Src (document pixels) into Dst
     (same size) for the screen. False = show Src as it is. Never changes
     the document. *)
  TViewDisplayHook = function(Doc: TImgDocument; Src, Dst: TRaster; const R: TIntRect): Boolean;
  (* --- end colour management --- *)

  TFPView = class(TControl)
  private
    FDoc: TImgDocument;
    FComp: TRaster;
    FDisp: TRaster;  (* colour management: display-converted composite, or nil *)
    FBmp: TBitmap;
    FZoom: Single;
    FScrollX, FScrollY: Single;
    FHBar, FVBar: TScrollBar;
    FUpdatingBars: Boolean;
    FNeedFull: Boolean;
    FDirty: TIntRect;
    FMaskDirty: Boolean;
    FAnts: TIntSegArray;
    FAntPhase: Integer;
    FAntTimer: TTimer;
    FShowGrid: Boolean;
    FGridSize: Integer;
    FPanning: Boolean;
    FPanStart: TPointF;
    FPanScroll: TPointF;
    FSpaceDown: Boolean;
    FMouse: TPointF;
    FMouseInside: Boolean;
    FBrushRadius: Single;
    FShowObjectBox: Boolean;
    FToolOwnsMouse: Boolean;
    FFitPending: Boolean;
    FAutoFit: Boolean; (* fitted by RequestFit and not zoomed or scrolled since: refit on resize *)
    FTransformActive: Boolean;
    FOnOverlay: TOverlayEvent;
    FOnViewMouseDown: TViewMouseEvent;
    FOnViewMouseMove: TViewMoveEvent;
    FOnViewMouseUp: TViewMouseEvent;
    FOnZoomChanged: TNotifyEvent;
    (* ---- hiperf ---- *)
    FPartial: Boolean;       (* only FPartRect of FComp / FBmp is up to date *)
    FPartRect: TIntRect;
    FRefineFull: Boolean;    (* the next full composite is the whole image *)
    FRefineTimer: TTimer;
    (* ---- end hiperf ---- *)
    (* ---- rulers, guides, grid (guides workstream) ---- *)
    FRulerH, FRulerV: TBitmap;   (* cached ruler strips *)
    FRulerKey: string;
    FGDrag: Integer;             (* gdNone, gdNew, gdMove, gdOrigin *)
    FGOrient: TGuideOrientation;
    FGIndex: Integer;
    FGPos, FGOrig: Double;
    FGOriginPt: TPointF;         (* origin drag: document point *)
    FAllowGuideGrab: Boolean;
    FHoverCursor: TCursor;       (* cursor set by guide / ruler hover *)
    FHoverActive: Boolean;
    FOnGuideEdit: TViewTextEvent;
    FOnGuidesChanged: TNotifyEvent;
    FOnRulerMenu: TViewMouseEvent;
    FOnGuideStatus: TViewTextEvent;
    function RulerPx: Single;
    function Guides: TGuideList;
    procedure RenderRulers;
    procedure DrawRulers;
    procedure DrawGuides;
    procedure DrawArtGuides(O: TImgObject; const VR: TRectF); (* frame12 *)
    procedure DrawUnitGrid(const ViewR: TRectF);
    function GuideAtScreen(const P: TPointF): Integer;
    function GuideMouseDown(Button: TMouseButton; Shift: TShiftState; const P: TPointF): Boolean;
    procedure GuideMouseMove(const P: TPointF);
    procedure GuideMouseUp(const P: TPointF);
    procedure GuideHover(const P: TPointF);
    procedure GuideEdit(const Desc: string);
    procedure GuidesChanged;
    procedure GuideStatus(const S: string);
    (* ---- end rulers, guides, grid ---- *)
    procedure AntTick(Sender: TObject);
    procedure BarChange(Sender: TObject);
    procedure UpdateBars;
    procedure ClampScroll;
    procedure CompositeRect(const R: TIntRect);
    procedure EnsureBitmap;
    (* ---- hiperf: large layered documents composited where seen first ---- *)
    function VisibleDocRect: TIntRect;
    function PartialFirst: Boolean;
    procedure PartialCover;
    procedure RefineTick(Sender: TObject);
    (* ---- end hiperf ---- *)
    procedure RebuildAnts;
    procedure DrawAnts;
    procedure DrawGrid(const ViewR: TRectF);
    procedure DrawObjectBox;
    procedure DrawBrushCursor;
    procedure SetZoomValue(Z: Single);
    procedure SetShowGrid(const Value: Boolean);
    procedure SetBrushRadius(const Value: Single);
    procedure SetShowObjectBox(const Value: Boolean);
    procedure SetTransformActive(const Value: Boolean);
    function ObjectBoxScreen(out R: TRectF): Boolean;
  protected
    procedure Paint; override;
    procedure Resize; override;
    procedure MouseDown(Button: TMouseButton; Shift: TShiftState; X, Y: Single); override;
    procedure MouseMove(Shift: TShiftState; X, Y: Single); override;
    procedure MouseUp(Button: TMouseButton; Shift: TShiftState; X, Y: Single); override;
    procedure MouseWheel(Shift: TShiftState; WheelDelta: Integer; var Handled: Boolean); override;
    procedure DoMouseLeave; override;
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;
    procedure SetDocument(ADoc: TImgDocument);
    procedure InvalidateAll;
    procedure InvalidateDocRect(const R: TIntRect);
    (* adjustment layers: recomposite everything but keep the document's
       adjustment caches (after an adjustment's parameters changed) *)
    procedure RefreshComposite;
    procedure MaskChanged;
    function ViewRect: TRectF;
    function OriginX: Single;
    function OriginY: Single;
    function DocToScreen(const P: TPointF): TPointF; overload;
    function DocToScreen(X, Y: Single): TPointF; overload;
    function ScreenToDoc(const P: TPointF): TPointF;
    function DocRectToScreen(const R: TIntRect): TRectF;
    procedure ZoomAt(NewZoom: Single; const ScreenPt: TPointF);
    procedure ZoomIn; overload;
    procedure ZoomOut; overload;
    procedure ZoomInAt(const ScreenPt: TPointF);
    procedure ZoomOutAt(const ScreenPt: TPointF);
    procedure ZoomFit;
    (* zooms and scrolls so the document rectangle R fills the view
       (clamped to the 10%..1600% limits) *)
    procedure ZoomToDocRect(const R: TRectF);
    (* which object handle (ohTopLeft..ohLeft, ohRotate, ohInside) is under
       a screen point, or ohNone; only for the active non-background object *)
    function ObjectHandleAt(const ScreenPt: TPointF): Integer;
    (* fit without enlarging past 100%; deferred until the control has a size *)
    procedure RequestFit;
    procedure ZoomActual;
    procedure BeginPan(const ScreenPt: TPointF);
    procedure PanTo(const ScreenPt: TPointF);
    procedure EndPan;
    procedure ScrollBy(DX, DY: Single);
    property Document: TImgDocument read FDoc;
    property Zoom: Single read FZoom write SetZoomValue;
    property ShowGrid: Boolean read FShowGrid write SetShowGrid;
    property GridSize: Integer read FGridSize write FGridSize;
    property SpaceDown: Boolean read FSpaceDown write FSpaceDown;
    property BrushRadius: Single read FBrushRadius write SetBrushRadius; (* doc px; 0 = none *)
    property ShowObjectBox: Boolean read FShowObjectBox write SetShowObjectBox;
    (* while True the object box is not drawn (a tool draws a transform preview) *)
    property TransformActive: Boolean read FTransformActive write SetTransformActive;
    property MousePos: TPointF read FMouse;
    property MouseInside: Boolean read FMouseInside;
    property OnOverlay: TOverlayEvent read FOnOverlay write FOnOverlay;
    property OnViewMouseDown: TViewMouseEvent read FOnViewMouseDown write FOnViewMouseDown;
    property OnViewMouseMove: TViewMoveEvent read FOnViewMouseMove write FOnViewMouseMove;
    property OnViewMouseUp: TViewMouseEvent read FOnViewMouseUp write FOnViewMouseUp;
    property OnZoomChanged: TNotifyEvent read FOnZoomChanged write FOnZoomChanged;
    (* ---- rulers, guides, grid, snapping (guides workstream) ----
       Visibility, units and colours come from ImgGuides.GuidePrefs (shared
       by every view); the guides themselves from DocGuides(Document). *)
    (* view centre in control coordinates *)
    function ViewCentre: TPointF;
    (* call after GuidePrefs changed (units, colours, rulers on/off) *)
    procedure GuidePrefsChanged;
    (* True when any snapping applies (snap to guides with guides shown, or
       snap to grid) *)
    function SnapActive: Boolean;
    procedure BuildSnapContext(out C: TSnapContext; WithGuides: Boolean = True);
    (* snaps a document point to guides, grid lines and document edges
       (within SnapScreenPx screen pixels); unchanged when snapping is off *)
    function SnapDocPoint(const P: TPointF): TPointF;
    (* shift that puts one of Vals (document X when Axis = 0, Y when 1) on a
       snap target; False when snapping is off or nothing is close *)
    function SnapDocSpan(Axis: Integer; const Vals: array of Double; out Delta: Double): Boolean;
    (* guides can be grabbed and dragged in the image (the Object Picker) *)
    property AllowGuideGrab: Boolean read FAllowGuideGrab write FAllowGuideGrab;
    (* before a guide edit (push undo with Desc) / after guides or the ruler origin changed *)
    property OnGuideEdit: TViewTextEvent read FOnGuideEdit write FOnGuideEdit;
    property OnGuidesChanged: TNotifyEvent read FOnGuidesChanged write FOnGuidesChanged;
    (* right click on a ruler *)
    property OnRulerMenu: TViewMouseEvent read FOnRulerMenu write FOnRulerMenu;
    property OnGuideStatus: TViewTextEvent read FOnGuideStatus write FOnGuideStatus;
    (* ---- end rulers, guides, grid, snapping ---- *)
  end;

const
  ZoomLevels: array[0..17] of Single = (0.1, 0.125, 0.1667, 0.25, 0.3333, 0.5,
    0.6667, 0.75, 1, 1.5, 2, 3, 4, 6, 8, 10, 12, 16);
  BarSize = 16;
  MinZoom = 0.1;
  MaxZoom = 16;

  (* object handle codes; 0..7 run clockwise from the top-left corner *)
  ohNone = -1;
  ohTopLeft = 0; ohTop = 1; ohTopRight = 2; ohRight = 3;
  ohBottomRight = 4; ohBottom = 5; ohBottomLeft = 6; ohLeft = 7;
  ohRotate = 8;
  ohInside = 9;
  (* screen distance of the rotate handle above the top edge *)
  RotateHandleGap = 22;
  (* rulers and snapping *)
  RulerSize = 18;
  SnapScreenPx = 6;
  GuideGrabPx = 4;
  gdNone = 0; gdNew = 1; gdMove = 2; gdOrigin = 3;

var
  ViewDisplayHook: TViewDisplayHook = nil; (* colour management, set by FPColour *)

implementation

(* ---------- segment merging for marching ants ---------- *)

procedure SortSegs(var A: TIntSegArray; L, R: Integer; Horz: Boolean);
var
  I, J: Integer;
  P, T: TIntSeg;

  function Less(const X, Y: TIntSeg): Boolean;
  begin
    if Horz then
      Result := (X.Y1 < Y.Y1) or ((X.Y1 = Y.Y1) and (X.X1 < Y.X1))
    else
      Result := (X.X1 < Y.X1) or ((X.X1 = Y.X1) and (X.Y1 < Y.Y1));
  end;

begin
  while L < R do
  begin
    I := L; J := R;
    P := A[(L + R) shr 1];
    repeat
      while Less(A[I], P) do Inc(I);
      while Less(P, A[J]) do Dec(J);
      if I <= J then
      begin
        T := A[I]; A[I] := A[J]; A[J] := T;
        Inc(I); Dec(J);
      end;
    until I > J;
    if J - L < R - I then
    begin
      if L < J then SortSegs(A, L, J, Horz);
      L := I;
    end
    else
    begin
      if I < R then SortSegs(A, I, R, Horz);
      R := J;
    end;
  end;
end;

function MergeSegs(const Segs: TIntSegArray): TIntSegArray;
var
  H, V: TIntSegArray;
  NH, NV, I, N: Integer;
  S: TIntSeg;
  T: Integer;
begin
  SetLength(H, Length(Segs));
  SetLength(V, Length(Segs));
  NH := 0; NV := 0;
  for I := 0 to High(Segs) do
  begin
    S := Segs[I];
    if S.Y1 = S.Y2 then
    begin
      if S.X1 > S.X2 then begin T := S.X1; S.X1 := S.X2; S.X2 := T; end;
      H[NH] := S; Inc(NH);
    end
    else
    begin
      if S.Y1 > S.Y2 then begin T := S.Y1; S.Y1 := S.Y2; S.Y2 := T; end;
      V[NV] := S; Inc(NV);
    end;
  end;
  SetLength(H, NH);
  SetLength(V, NV);
  if NH > 1 then SortSegs(H, 0, NH - 1, True);
  if NV > 1 then SortSegs(V, 0, NV - 1, False);
  SetLength(Result, NH + NV);
  N := 0;
  for I := 0 to NH - 1 do
  begin
    if (N > 0) and (Result[N - 1].Y1 = Result[N - 1].Y2) and
      (Result[N - 1].Y1 = H[I].Y1) and (Result[N - 1].X2 = H[I].X1) then
      Result[N - 1].X2 := H[I].X2
    else
    begin
      Result[N] := H[I]; Inc(N);
    end;
  end;
  for I := 0 to NV - 1 do
  begin
    if (N > 0) and (Result[N - 1].X1 = Result[N - 1].X2) and
      (Result[N - 1].Y1 <> Result[N - 1].Y2) and
      (Result[N - 1].X1 = V[I].X1) and (Result[N - 1].Y2 = V[I].Y1) then
      Result[N - 1].Y2 := V[I].Y2
    else
    begin
      Result[N] := V[I]; Inc(N);
    end;
  end;
  SetLength(Result, N);
end;

(* ---------- TFPView ---------- *)

constructor TFPView.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  HitTest := True;
  CanFocus := True;
  AutoCapture := True;
  ClipChildren := True;
  FZoom := 1;
  FGridSize := 32;
  FShowObjectBox := True;
  FComp := TRaster.Create(1, 1);
  FBmp := TBitmap.Create(1, 1);
  FNeedFull := True;
  FMaskDirty := True;
  FHBar := TScrollBar.Create(Self);
  FHBar.Parent := Self;
  FHBar.Orientation := TOrientation.Horizontal;
  FHBar.OnChange := BarChange;
  FHBar.Stored := False;
  FVBar := TScrollBar.Create(Self);
  FVBar.Parent := Self;
  FVBar.Orientation := TOrientation.Vertical;
  FVBar.OnChange := BarChange;
  FVBar.Stored := False;
  FAntTimer := TTimer.Create(Self);
  FAntTimer.Interval := 160;
  FAntTimer.OnTimer := AntTick;
  FAntTimer.Enabled := False;
  (* ---- hiperf ---- *)
  FRefineTimer := TTimer.Create(Self);
  FRefineTimer.Interval := 250;
  FRefineTimer.OnTimer := RefineTick;
  FRefineTimer.Enabled := False;
  (* ---- end hiperf ---- *)
  Cursor := crCross;
end;

destructor TFPView.Destroy;
begin
  FAntTimer.Enabled := False;
  FRefineTimer.Enabled := False; (* hiperf *)
  FComp.Free;
  FDisp.Free; (* colour management *)
  FBmp.Free;
  FRulerH.Free;
  FRulerV.Free;
  inherited;
end;

procedure TFPView.SetDocument(ADoc: TImgDocument);
begin
  FDoc := ADoc;
  FNeedFull := True;
  FMaskDirty := True;
  UpdateBars;
  Repaint;
end;

procedure TFPView.InvalidateAll;
begin
  if FDoc <> nil then FDoc.InvalidateAdjustCaches; (* adjustment layers *)
  FNeedFull := True;
  FMaskDirty := True;
  UpdateBars;
  Repaint;
end;

procedure TFPView.InvalidateDocRect(const R: TIntRect);
begin
  if RectIsEmpty(R) then Exit;
  if FDoc <> nil then FDoc.InvalidateAdjustCaches(R); (* adjustment layers *)
  FDirty := UnionIntRect(FDirty, R);
  Repaint;
end;

(* ---- adjustment layers ---- *)
procedure TFPView.RefreshComposite;
begin
  FNeedFull := True;
  Repaint;
end;
(* ---- end adjustment layers ---- *)

procedure TFPView.MaskChanged;
begin
  FMaskDirty := True;
  Repaint;
end;

function TFPView.ViewRect: TRectF;
var
  R: Single;
begin
  (* rulers take a strip at the top and on the left *)
  R := RulerPx;
  Result := RectF(R, R, Max(R + 1, Width - BarSize), Max(R + 1, Height - BarSize));
end;

function TFPView.OriginX: Single;
var
  IW, VW: Single;
begin
  if FDoc = nil then Exit(0);
  IW := FDoc.Width * FZoom;
  VW := ViewRect.Width;
  if IW <= VW then Result := ViewRect.Left + Round((VW - IW) / 2)
  else Result := ViewRect.Left - Round(FScrollX);
end;

function TFPView.OriginY: Single;
var
  IH, VH: Single;
begin
  if FDoc = nil then Exit(0);
  IH := FDoc.Height * FZoom;
  VH := ViewRect.Height;
  if IH <= VH then Result := ViewRect.Top + Round((VH - IH) / 2)
  else Result := ViewRect.Top - Round(FScrollY);
end;

function TFPView.DocToScreen(const P: TPointF): TPointF;
begin
  Result.X := OriginX + P.X * FZoom;
  Result.Y := OriginY + P.Y * FZoom;
end;

function TFPView.DocToScreen(X, Y: Single): TPointF;
begin
  Result := DocToScreen(PointF(X, Y));
end;

function TFPView.ScreenToDoc(const P: TPointF): TPointF;
begin
  Result.X := (P.X - OriginX) / FZoom;
  Result.Y := (P.Y - OriginY) / FZoom;
end;

function TFPView.DocRectToScreen(const R: TIntRect): TRectF;
var
  A, B: TPointF;
begin
  A := DocToScreen(R.Left, R.Top);
  B := DocToScreen(R.Right, R.Bottom);
  Result := RectF(A.X, A.Y, B.X, B.Y);
end;

procedure TFPView.ClampScroll;
var
  MX, MY: Single;
begin
  if FDoc = nil then Exit;
  MX := Max(0, FDoc.Width * FZoom - ViewRect.Width);
  MY := Max(0, FDoc.Height * FZoom - ViewRect.Height);
  FScrollX := EnsureRange(FScrollX, 0, MX);
  FScrollY := EnsureRange(FScrollY, 0, MY);
end;

procedure TFPView.UpdateBars;
var
  VR: TRectF;
  IW, IH: Single;
begin
  VR := ViewRect;
  FHBar.SetBounds(0, Height - BarSize, Max(1, Width - BarSize), BarSize);
  FVBar.SetBounds(Width - BarSize, 0, BarSize, Max(1, Height - BarSize));
  if FDoc = nil then Exit;
  ClampScroll;
  IW := FDoc.Width * FZoom;
  IH := FDoc.Height * FZoom;
  FUpdatingBars := True;
  try
    FHBar.Enabled := IW > VR.Width;
    FHBar.Min := 0;
    FHBar.Max := Max(IW, VR.Width);
    FHBar.ViewportSize := VR.Width;
    FHBar.SmallChange := 32;
    FHBar.Value := FScrollX;
    FVBar.Enabled := IH > VR.Height;
    FVBar.Min := 0;
    FVBar.Max := Max(IH, VR.Height);
    FVBar.ViewportSize := VR.Height;
    FVBar.SmallChange := 32;
    FVBar.Value := FScrollY;
  finally
    FUpdatingBars := False;
  end;
end;

procedure TFPView.BarChange(Sender: TObject);
begin
  if FUpdatingBars then Exit;
  FAutoFit := False;
  FScrollX := FHBar.Value;
  FScrollY := FVBar.Value;
  ClampScroll;
  Repaint;
end;

procedure TFPView.Resize;
begin
  inherited;
  (* a newly opened image keeps fitting while the window and panels settle
     (start-up, the agent column opening), until the user zooms or scrolls *)
  if (FFitPending or FAutoFit) and (Width > BarSize * 3) and (Height > BarSize * 3) then
    RequestFit
  else
    UpdateBars;
end;

procedure TFPView.RequestFit;
begin
  if (FDoc = nil) or (Width <= BarSize * 3) or (Height <= BarSize * 3) then
  begin
    FFitPending := True;
    Exit;
  end;
  FFitPending := False;
  ZoomFit;
  if FZoom > 1 then ZoomActual;
  FAutoFit := True;
end;

procedure TFPView.SetZoomValue(Z: Single);
begin
  ZoomAt(Z, ViewCentre);
end;

procedure TFPView.ZoomAt(NewZoom: Single; const ScreenPt: TPointF);
var
  D: TPointF;
begin
  NewZoom := EnsureRange(NewZoom, MinZoom, MaxZoom);
  FAutoFit := False;
  if FDoc = nil then
  begin
    FZoom := NewZoom;
    Exit;
  end;
  D := ScreenToDoc(ScreenPt);
  FZoom := NewZoom;
  FScrollX := D.X * FZoom - (ScreenPt.X - ViewRect.Left);
  FScrollY := D.Y * FZoom - (ScreenPt.Y - ViewRect.Top);
  UpdateBars;
  Repaint;
  if Assigned(FOnZoomChanged) then FOnZoomChanged(Self);
end;

procedure TFPView.ZoomInAt(const ScreenPt: TPointF);
var
  I: Integer;
begin
  for I := 0 to High(ZoomLevels) do
    if ZoomLevels[I] > FZoom + 0.001 then
    begin
      ZoomAt(ZoomLevels[I], ScreenPt);
      Exit;
    end;
end;

procedure TFPView.ZoomOutAt(const ScreenPt: TPointF);
var
  I: Integer;
begin
  for I := High(ZoomLevels) downto 0 do
    if ZoomLevels[I] < FZoom - 0.001 then
    begin
      ZoomAt(ZoomLevels[I], ScreenPt);
      Exit;
    end;
end;

procedure TFPView.ZoomIn;
begin
  ZoomInAt(ViewCentre);
end;

procedure TFPView.ZoomOut;
begin
  ZoomOutAt(ViewCentre);
end;

procedure TFPView.ZoomFit;
var
  VR: TRectF;
  Z: Single;
begin
  if FDoc = nil then Exit;
  VR := ViewRect;
  Z := Min((VR.Width - 8) / FDoc.Width, (VR.Height - 8) / FDoc.Height);
  Z := EnsureRange(Z, MinZoom, MaxZoom);
  FZoom := Z;
  FScrollX := 0; FScrollY := 0;
  UpdateBars;
  Repaint;
  if Assigned(FOnZoomChanged) then FOnZoomChanged(Self);
end;

procedure TFPView.ZoomToDocRect(const R: TRectF);
var
  VR: TRectF;
  Z, CX, CY: Single;
begin
  if (FDoc = nil) or (R.Width <= 0) or (R.Height <= 0) then Exit;
  FAutoFit := False;
  VR := ViewRect;
  Z := Min(VR.Width / R.Width, VR.Height / R.Height);
  Z := EnsureRange(Z, MinZoom, MaxZoom);
  CX := (R.Left + R.Right) / 2;
  CY := (R.Top + R.Bottom) / 2;
  FZoom := Z;
  FScrollX := CX * Z - VR.Width / 2;
  FScrollY := CY * Z - VR.Height / 2;
  UpdateBars; (* clamps the scroll position *)
  Repaint;
  if Assigned(FOnZoomChanged) then FOnZoomChanged(Self);
end;

procedure TFPView.ZoomActual;
begin
  ZoomAt(1, ViewCentre);
end;

procedure TFPView.ScrollBy(DX, DY: Single);
begin
  FAutoFit := False;
  FScrollX := FScrollX + DX;
  FScrollY := FScrollY + DY;
  UpdateBars;
  Repaint;
end;

procedure TFPView.BeginPan(const ScreenPt: TPointF);
begin
  FPanning := True;
  FPanStart := ScreenPt;
  FPanScroll := PointF(FScrollX, FScrollY);
  Cursor := crSizeAll;
end;

procedure TFPView.PanTo(const ScreenPt: TPointF);
begin
  if not FPanning then Exit;
  FAutoFit := False;
  FScrollX := FPanScroll.X - (ScreenPt.X - FPanStart.X);
  FScrollY := FPanScroll.Y - (ScreenPt.Y - FPanStart.Y);
  UpdateBars;
  Repaint;
end;

procedure TFPView.EndPan;
begin
  FPanning := False;
  Cursor := crCross;
end;

procedure TFPView.SetShowGrid(const Value: Boolean);
begin
  FShowGrid := Value;
  Repaint;
end;

procedure TFPView.SetBrushRadius(const Value: Single);
begin
  if FBrushRadius <> Value then
  begin
    FBrushRadius := Value;
    Repaint;
  end;
end;

procedure TFPView.SetShowObjectBox(const Value: Boolean);
begin
  FShowObjectBox := Value;
  Repaint;
end;

procedure TFPView.SetTransformActive(const Value: Boolean);
begin
  if FTransformActive = Value then Exit;
  FTransformActive := Value;
  Repaint;
end;

function TFPView.ObjectBoxScreen(out R: TRectF): Boolean;
var
  Obj: TImgObject;
begin
  Result := False;
  R := RectF(0, 0, 0, 0);
  if (FDoc = nil) or not FShowObjectBox then Exit;
  Obj := FDoc.Active;
  if (Obj = nil) or (FDoc.ActiveIndex = 0) then Exit;
  R := DocRectToScreen(Obj.DocRect);
  R := RectF(Round(R.Left) + 0.5, Round(R.Top) + 0.5, Round(R.Right) - 0.5, Round(R.Bottom) - 0.5);
  Result := True;
end;

function TFPView.ObjectHandleAt(const ScreenPt: TPointF): Integer;
const
  Grab = 5;
  RotZone = 18;
var
  R: TRectF;
  Pts: array[0..7] of TPointF;
  I: Integer;
  D: Single;
  Inside: Boolean;
begin
  Result := ohNone;
  if not ObjectBoxScreen(R) then Exit;
  Pts[0] := PointF(R.Left, R.Top);
  Pts[1] := PointF((R.Left + R.Right) / 2, R.Top);
  Pts[2] := PointF(R.Right, R.Top);
  Pts[3] := PointF(R.Right, (R.Top + R.Bottom) / 2);
  Pts[4] := PointF(R.Right, R.Bottom);
  Pts[5] := PointF((R.Left + R.Right) / 2, R.Bottom);
  Pts[6] := PointF(R.Left, R.Bottom);
  Pts[7] := PointF(R.Left, (R.Top + R.Bottom) / 2);
  (* the rotate knob above the top edge *)
  if Hypot(ScreenPt.X - Pts[1].X, ScreenPt.Y - (R.Top - RotateHandleGap)) <= Grab + 1 then
    Exit(ohRotate);
  (* corners win over edges when a small object makes them overlap *)
  I := 0;
  while I <= 7 do
  begin
    if (Abs(ScreenPt.X - Pts[I].X) <= Grab) and (Abs(ScreenPt.Y - Pts[I].Y) <= Grab) then
      Exit(I);
    Inc(I, 2);
  end;
  I := 1;
  while I <= 7 do
  begin
    if (Abs(ScreenPt.X - Pts[I].X) <= Grab) and (Abs(ScreenPt.Y - Pts[I].Y) <= Grab) then
      Exit(I);
    Inc(I, 2);
  end;
  Inside := (ScreenPt.X >= R.Left) and (ScreenPt.X <= R.Right) and
    (ScreenPt.Y >= R.Top) and (ScreenPt.Y <= R.Bottom);
  if Inside then Exit(ohInside);
  (* just outside a corner: rotate *)
  I := 0;
  while I <= 7 do
  begin
    D := Hypot(ScreenPt.X - Pts[I].X, ScreenPt.Y - Pts[I].Y);
    if D <= RotZone then Exit(ohRotate);
    Inc(I, 2);
  end;
end;

(* ---------- compositing ---------- *)

procedure TFPView.CompositeRect(const R: TIntRect);
var
  X, Y, I: Integer;
  P, S: PPixel;
  C: Byte;
  Obj: TImgObject;
  OR_: TIntRect;
begin
  (* ---- adjustment layers: the engine composites them ---- *)
  if FDoc.HasAdjustments or FDoc.HasLayerStructure then (* layers: groups, masks, clipping *)
  begin
    FDoc.CompositeRect(FComp, R, True);
    Exit;
  end;
  (* ---- end adjustment layers ---- *)
  for Y := R.Top to R.Bottom - 1 do
  begin
    P := FComp.PixelPtr(R.Left, Y);
    for X := R.Left to R.Right - 1 do
    begin
      if ((X shr 3) xor (Y shr 3)) and 1 = 0 then C := 255 else C := 204;
      P^ := MakePixel(C, C, C);
      Inc(P);
    end;
  end;
  for I := 0 to FDoc.Count - 1 do
  begin
    Obj := FDoc[I];
    if not Obj.Visible or (Obj.Opacity = 0) then Continue;
    OR_ := IntersectIntRect(R, Obj.DocRect);
    if RectIsEmpty(OR_) then Continue;
    for Y := OR_.Top to OR_.Bottom - 1 do
    begin
      P := FComp.PixelPtr(OR_.Left, Y);
      S := Obj.Raster.PixelPtr(OR_.Left - Obj.Left, Y - Obj.Top);
      for X := OR_.Left to OR_.Right - 1 do
      begin
        if S^.A <> 0 then BlendPixelAt(P^, S^, Obj.BlendMode, Obj.Opacity, X, Y);
        Inc(P); Inc(S);
      end;
    end;
  end;
end;

(* ---- hiperf ---- *)

(* the document pixels the view shows, with a margin *)
function TFPView.VisibleDocRect: TIntRect;
var
  VR: TRectF;
  TL, BR: TPointF;
begin
  VR := ViewRect;
  TL := ScreenToDoc(PointF(VR.Left, VR.Top));
  BR := ScreenToDoc(PointF(VR.Right, VR.Bottom));
  Result := IntRect(Floor(TL.X) - 32, Floor(TL.Y) - 32, Ceil(BR.X) + 33, Ceil(BR.Y) + 33);
  Result := IntersectIntRect(Result, IntRect(0, 0, FDoc.Width, FDoc.Height));
end;

(* A full recomposite of a large layered document (16-bit, groups, masks,
   adjustments) is done for the visible part first; the rest follows when
   the view is idle (RefineTick). The pixels shown are the same as a full
   composite gives. False: composite everything now. *)
function TFPView.PartialFirst: Boolean;
var
  VisR: TIntRect;
begin
  Result := False;
  if FRefineFull then Exit;
  if not (FDoc.IsHiBit or FDoc.HasLayerStructure or FDoc.HasAdjustments) then Exit;
  if Int64(FDoc.Width) * FDoc.Height < 4000000 then Exit;
  VisR := VisibleDocRect;
  if RectIsEmpty(VisR) then Exit;
  if Int64(RectWidth(VisR)) * RectHeight(VisR) * 10 > Int64(FDoc.Width) * FDoc.Height * 6 then Exit;
  if (FComp.Width <> FDoc.Width) or (FComp.Height <> FDoc.Height) then FComp.SetSize(FDoc.Width, FDoc.Height);
  if (FBmp.Width <> FDoc.Width) or (FBmp.Height <> FDoc.Height) then FBmp.SetSize(FDoc.Width, FDoc.Height);
  CompositeRect(VisR);
  if Assigned(ViewDisplayHook) then
  begin
    if (FDisp = nil) or (FDisp.Width <> FComp.Width) or (FDisp.Height <> FComp.Height) then
    begin
      FreeAndNil(FDisp);
      FDisp := TRaster.Create(FComp.Width, FComp.Height);
    end;
    if ViewDisplayHook(FDoc, FComp, FDisp, VisR) then RasterRectToBitmap(FDisp, FBmp, VisR)
    else
    begin
      FreeAndNil(FDisp);
      RasterRectToBitmap(FComp, FBmp, VisR);
    end;
  end
  else
    RasterRectToBitmap(FComp, FBmp, VisR);
  FPartial := True;
  FPartRect := VisR;
  FNeedFull := False;
  FDirty := IntRect(0, 0, 0, 0);
  (* restarted on every change: the whole image once the view is idle *)
  FRefineTimer.Enabled := False;
  FRefineTimer.Enabled := True;
  Result := True;
end;

(* scrolled or zoomed while partial: the newly visible part *)
procedure TFPView.PartialCover;
var
  VisR, U: TIntRect;
begin
  VisR := VisibleDocRect;
  if RectIsEmpty(VisR) then Exit;
  U := IntersectIntRect(VisR, FPartRect);
  if (U.Left = VisR.Left) and (U.Top = VisR.Top) and (U.Right = VisR.Right) and
    (U.Bottom = VisR.Bottom) then Exit;
  CompositeRect(VisR);
  if Assigned(ViewDisplayHook) and (FDisp <> nil) and (FDisp.Width = FComp.Width) and
    (FDisp.Height = FComp.Height) and ViewDisplayHook(FDoc, FComp, FDisp, VisR) then
    RasterRectToBitmap(FDisp, FBmp, VisR)
  else
    RasterRectToBitmap(FComp, FBmp, VisR);
  FPartRect := VisR;
  FRefineTimer.Enabled := False;
  FRefineTimer.Enabled := True;
end;

procedure TFPView.RefineTick(Sender: TObject);
begin
  FRefineTimer.Enabled := False;
  if not FPartial or (FDoc = nil) then Exit;
  if FToolOwnsMouse or FPanning then
  begin
    FRefineTimer.Enabled := True; (* not in the middle of a stroke *)
    Exit;
  end;
  FNeedFull := True;
  FRefineFull := True;
  Repaint;
end;

(* ---- end hiperf ---- *)

procedure TFPView.EnsureBitmap;
var
  R: TIntRect;
begin
  if FDoc = nil then Exit;
  if (FComp.Width <> FDoc.Width) or (FComp.Height <> FDoc.Height) then
    FNeedFull := True;
  if FNeedFull and PartialFirst then Exit; (* hiperf *)
  if FPartial and not FNeedFull then PartialCover; (* hiperf *)
  if FNeedFull then
  begin
    FPartial := False; (* hiperf *)
    FRefineFull := False;
    FRefineTimer.Enabled := False;
    FDoc.Composite(FComp, True);
    (* --- colour management --- *)
    if Assigned(ViewDisplayHook) then
    begin
      if (FDisp = nil) or (FDisp.Width <> FComp.Width) or (FDisp.Height <> FComp.Height) then
      begin
        FreeAndNil(FDisp);
        FDisp := TRaster.Create(FComp.Width, FComp.Height);
      end;
      if ViewDisplayHook(FDoc, FComp, FDisp, FComp.BoundsRect) then
        RasterToBitmap(FDisp, FBmp)
      else
      begin
        FreeAndNil(FDisp);
        RasterToBitmap(FComp, FBmp);
      end;
    end
    else
    (* --- end colour management --- *)
    RasterToBitmap(FComp, FBmp);
    FNeedFull := False;
    FDirty := IntRect(0, 0, 0, 0);
  end
  else if not RectIsEmpty(FDirty) then
  begin
    R := IntersectIntRect(FDirty, FComp.BoundsRect);
    FDirty := IntRect(0, 0, 0, 0);
    if not RectIsEmpty(R) then
    begin
      CompositeRect(R);
      (* --- colour management --- *)
      if Assigned(ViewDisplayHook) and (FDisp <> nil) and (FDisp.Width = FComp.Width) and
        (FDisp.Height = FComp.Height) and ViewDisplayHook(FDoc, FComp, FDisp, R) then
        RasterRectToBitmap(FDisp, FBmp, R)
      else
      (* --- end colour management --- *)
      RasterRectToBitmap(FComp, FBmp, R);
    end;
  end;
end;

procedure TFPView.RebuildAnts;
var
  Segs: TIntSegArray;
begin
  FMaskDirty := False;
  FAnts := nil;
  if (FDoc <> nil) and FDoc.HasSelection then
  begin
    MaskEdges(FDoc.Mask, Segs);
    FAnts := MergeSegs(Segs);
  end;
  FAntTimer.Enabled := (Length(FAnts) > 0) and (Length(FAnts) < 150000);
end;

procedure TFPView.AntTick(Sender: TObject);
begin
  FAntPhase := (FAntPhase + 1) mod 8;
  if Length(FAnts) > 0 then Repaint;
end;

procedure TFPView.DrawAnts;
var
  I: Integer;
  A, B: TPointF;
  VR: TRectF;
begin
  if Length(FAnts) = 0 then Exit;
  VR := ViewRect;
  Canvas.Stroke.Kind := TBrushKind.Solid;
  Canvas.Stroke.Thickness := 1;
  (* black solid base *)
  Canvas.Stroke.Dash := TStrokeDash.Solid;
  Canvas.Stroke.Color := TAlphaColors.Black;
  for I := 0 to High(FAnts) do
  begin
    A := DocToScreen(FAnts[I].X1, FAnts[I].Y1);
    B := DocToScreen(FAnts[I].X2, FAnts[I].Y2);
    if (Max(A.X, B.X) < -2) or (Min(A.X, B.X) > VR.Right + 2) or
      (Max(A.Y, B.Y) < -2) or (Min(A.Y, B.Y) > VR.Bottom + 2) then Continue;
    A.X := A.X + 0.5; A.Y := A.Y + 0.5; B.X := B.X + 0.5; B.Y := B.Y + 0.5;
    Canvas.DrawLine(A, B, 1);
  end;
  (* white animated dashes on top *)
  Canvas.Stroke.Color := TAlphaColors.White;
  Canvas.Stroke.SetCustomDash([4, 4], FAntPhase);
  for I := 0 to High(FAnts) do
  begin
    A := DocToScreen(FAnts[I].X1, FAnts[I].Y1);
    B := DocToScreen(FAnts[I].X2, FAnts[I].Y2);
    if (Max(A.X, B.X) < -2) or (Min(A.X, B.X) > VR.Right + 2) or
      (Max(A.Y, B.Y) < -2) or (Min(A.Y, B.Y) > VR.Bottom + 2) then Continue;
    A.X := A.X + 0.5; A.Y := A.Y + 0.5; B.X := B.X + 0.5; B.Y := B.Y + 0.5;
    Canvas.DrawLine(A, B, 1);
  end;
  Canvas.Stroke.Dash := TStrokeDash.Solid;
end;

procedure TFPView.DrawGrid(const ViewR: TRectF);
var
  X0, Y0, X1, Y1, I: Integer;
  TL, BR: TPointF;
  S: Single;
begin
  TL := ScreenToDoc(PointF(ViewR.Left, ViewR.Top));
  BR := ScreenToDoc(PointF(ViewR.Right, ViewR.Bottom));
  X0 := Max(0, Floor(TL.X));
  Y0 := Max(0, Floor(TL.Y));
  X1 := Min(FDoc.Width, Ceil(BR.X));
  Y1 := Min(FDoc.Height, Ceil(BR.Y));
  Canvas.Stroke.Kind := TBrushKind.Solid;
  Canvas.Stroke.Dash := TStrokeDash.Solid;
  Canvas.Stroke.Thickness := 1;
  if FZoom >= 8 then
  begin
    Canvas.Stroke.Color := $50808080;
    for I := X0 to X1 do
    begin
      S := Round(OriginX + I * FZoom) + 0.5;
      Canvas.DrawLine(PointF(S, Max(0, OriginY)), PointF(S, Min(ViewR.Bottom, OriginY + FDoc.Height * FZoom)), 1);
    end;
    for I := Y0 to Y1 do
    begin
      S := Round(OriginY + I * FZoom) + 0.5;
      Canvas.DrawLine(PointF(Max(0, OriginX), S), PointF(Min(ViewR.Right, OriginX + FDoc.Width * FZoom), S), 1);
    end;
  end;
  (* the user grid (spacing in ruler units, from the ruler origin) *)
  if FShowGrid then DrawUnitGrid(ViewR);
end;

procedure TFPView.DrawObjectBox;
var
  R: TRectF;
  Pts: array[0..7] of TPointF;
  I: Integer;
  H: TRectF;
  K: TPointF;
begin
  if FTransformActive or not ObjectBoxScreen(R) then Exit;
  Canvas.Stroke.Kind := TBrushKind.Solid;
  Canvas.Stroke.Thickness := 1;
  Canvas.Stroke.Color := $FF0078D7;
  Canvas.Stroke.Dash := TStrokeDash.Dash;
  Canvas.DrawRect(R, 0, 0, AllCorners, 1);
  Canvas.Stroke.Dash := TStrokeDash.Solid;
  Pts[0] := PointF(R.Left, R.Top);
  Pts[1] := PointF((R.Left + R.Right) / 2, R.Top);
  Pts[2] := PointF(R.Right, R.Top);
  Pts[3] := PointF(R.Right, (R.Top + R.Bottom) / 2);
  Pts[4] := PointF(R.Right, R.Bottom);
  Pts[5] := PointF((R.Left + R.Right) / 2, R.Bottom);
  Pts[6] := PointF(R.Left, R.Bottom);
  Pts[7] := PointF(R.Left, (R.Top + R.Bottom) / 2);
  Canvas.Fill.Kind := TBrushKind.Solid;
  Canvas.Fill.Color := TAlphaColors.White;
  for I := 0 to 7 do
  begin
    H := RectF(Round(Pts[I].X) - 3.5, Round(Pts[I].Y) - 3.5, Round(Pts[I].X) + 3.5, Round(Pts[I].Y) + 3.5);
    Canvas.FillRect(H, 0, 0, AllCorners, 1);
    Canvas.DrawRect(H, 0, 0, AllCorners, 1);
  end;
  (* rotate knob on a stem above the top-centre handle *)
  if FDoc.Active.Locked then Exit;
  K := PointF(Round(Pts[1].X) + 0.5, Round(R.Top - RotateHandleGap) + 0.5);
  Canvas.DrawLine(PointF(K.X, R.Top - 4), PointF(K.X, K.Y + 4), 1);
  H := RectF(K.X - 4, K.Y - 4, K.X + 4, K.Y + 4);
  Canvas.FillEllipse(H, 1);
  Canvas.DrawEllipse(H, 1);
end;

procedure TFPView.DrawBrushCursor;
var
  R: Single;
  E: TRectF;
begin
  if (FBrushRadius <= 0) or not FMouseInside or FPanning then Exit;
  R := Max(2, FBrushRadius * FZoom);
  E := RectF(FMouse.X - R, FMouse.Y - R, FMouse.X + R, FMouse.Y + R);
  Canvas.Stroke.Kind := TBrushKind.Solid;
  Canvas.Stroke.Dash := TStrokeDash.Solid;
  Canvas.Stroke.Thickness := 1;
  Canvas.Stroke.Color := $C0000000;
  Canvas.DrawEllipse(E, 1);
  E.Inflate(-1, -1);
  Canvas.Stroke.Color := $C0FFFFFF;
  Canvas.DrawEllipse(E, 1);
end;

procedure TFPView.Paint;
var
  VR, Src, Dst: TRectF;
  TL, BR: TPointF;
  SX0, SY0, SX1, SY1: Integer;
  St: TCanvasSaveState;
begin
  VR := ViewRect;
  Canvas.Fill.Kind := TBrushKind.Solid;
  Canvas.Fill.Color := $FF505358;
  Canvas.FillRect(RectF(0, 0, Width, Height), 0, 0, AllCorners, 1);
  if FDoc = nil then Exit;
  EnsureBitmap;
  if FMaskDirty then RebuildAnts;
  St := Canvas.SaveState;
  try
    Canvas.IntersectClipRect(VR);
    (* visible part of the document, snapped to whole pixels *)
    TL := ScreenToDoc(PointF(VR.Left, VR.Top));
    BR := ScreenToDoc(PointF(VR.Right, VR.Bottom));
    SX0 := Max(0, Floor(TL.X));
    SY0 := Max(0, Floor(TL.Y));
    SX1 := Min(FDoc.Width, Ceil(BR.X) + 1);
    SY1 := Min(FDoc.Height, Ceil(BR.Y) + 1);
    if (SX1 > SX0) and (SY1 > SY0) then
    begin
      Src := RectF(SX0, SY0, SX1, SY1);
      Dst := RectF(OriginX + SX0 * FZoom, OriginY + SY0 * FZoom,
        OriginX + SX1 * FZoom, OriginY + SY1 * FZoom);
      Canvas.DrawBitmap(FBmp, Src, Dst, 1, FZoom >= 1);
    end;
    (* frame *)
    Canvas.Stroke.Kind := TBrushKind.Solid;
    Canvas.Stroke.Dash := TStrokeDash.Solid;
    Canvas.Stroke.Thickness := 1;
    Canvas.Stroke.Color := $FF202020;
    Dst := DocRectToScreen(IntRect(0, 0, FDoc.Width, FDoc.Height));
    Canvas.DrawRect(RectF(Dst.Left - 0.5, Dst.Top - 0.5, Dst.Right + 0.5, Dst.Bottom + 0.5), 0, 0, AllCorners, 1);
    DrawGrid(VR);
    DrawGuides;
    if FShowObjectBox then DrawObjectBox;
    DrawAnts;
    if Assigned(FOnOverlay) then FOnOverlay(Self, Canvas);
    DrawBrushCursor;
  finally
    Canvas.RestoreState(St);
  end;
  DrawRulers;
end;

(* ---------- mouse ---------- *)

procedure TFPView.MouseDown(Button: TMouseButton; Shift: TShiftState; X, Y: Single);
begin
  inherited;
  if CanFocus and not IsFocused then SetFocus;
  FMouse := PointF(X, Y);
  (* rulers and guides take the click before tools do *)
  if (FDoc <> nil) and not FSpaceDown and (Button <> TMouseButton.mbMiddle) and
    GuideMouseDown(Button, Shift, FMouse) then
  begin
    FToolOwnsMouse := False;
    Exit;
  end;
  if (Button = TMouseButton.mbMiddle) or FSpaceDown then
  begin
    FToolOwnsMouse := False;
    BeginPan(FMouse);
    Exit;
  end;
  FToolOwnsMouse := True;
  if Assigned(FOnViewMouseDown) then FOnViewMouseDown(Self, Button, Shift, FMouse);
end;

procedure TFPView.MouseMove(Shift: TShiftState; X, Y: Single);
begin
  inherited;
  FMouse := PointF(X, Y);
  FMouseInside := True;
  if FGDrag <> gdNone then
  begin
    GuideMouseMove(FMouse);
    Exit;
  end;
  if FPanning and not FToolOwnsMouse then
  begin
    PanTo(FMouse);
    Exit;
  end;
  if Assigned(FOnViewMouseMove) then FOnViewMouseMove(Self, Shift, FMouse);
  if not FToolOwnsMouse then GuideHover(FMouse);
  (* the ruler cursor markers follow the mouse *)
  if (FBrushRadius > 0) or GuidePrefs.ShowRulers then Repaint;
end;

procedure TFPView.MouseUp(Button: TMouseButton; Shift: TShiftState; X, Y: Single);
begin
  inherited;
  FMouse := PointF(X, Y);
  if FGDrag <> gdNone then
  begin
    GuideMouseUp(FMouse);
    Exit;
  end;
  if FPanning and not FToolOwnsMouse then
  begin
    EndPan;
    Exit;
  end;
  FToolOwnsMouse := False;
  if Assigned(FOnViewMouseUp) then FOnViewMouseUp(Self, Button, Shift, FMouse);
end;

procedure TFPView.MouseWheel(Shift: TShiftState; WheelDelta: Integer; var Handled: Boolean);
begin
  inherited;
  if Handled then Exit;
  Handled := True;
  if ssCtrl in Shift then
  begin
    if ssShift in Shift then ScrollBy(-WheelDelta / 2, 0)
    else ScrollBy(0, -WheelDelta / 2);
  end
  else if WheelDelta > 0 then
    ZoomInAt(FMouse)
  else if WheelDelta < 0 then
    ZoomOutAt(FMouse);
end;

procedure TFPView.DoMouseLeave;
begin
  inherited;
  FMouseInside := False;
  Repaint;
end;

(* ====================================================================== *)
(* rulers, guides, grid and snapping (guides workstream)                  *)
(* ====================================================================== *)

function TFPView.RulerPx: Single;
begin
  if GuidePrefs.ShowRulers then Result := RulerSize else Result := 0;
end;

function TFPView.ViewCentre: TPointF;
var
  VR: TRectF;
begin
  VR := ViewRect;
  Result := PointF((VR.Left + VR.Right) / 2, (VR.Top + VR.Bottom) / 2);
end;

function TFPView.Guides: TGuideList;
begin
  Result := DocGuides(FDoc);
end;

procedure TFPView.GuidePrefsChanged;
begin
  FRulerKey := '';
  UpdateBars;
  Repaint;
end;

procedure TFPView.GuideEdit(const Desc: string);
begin
  if Assigned(FOnGuideEdit) then FOnGuideEdit(Self, Desc);
end;

procedure TFPView.GuidesChanged;
begin
  FRulerKey := '';
  if Assigned(FOnGuidesChanged) then FOnGuidesChanged(Self);
  Repaint;
end;

procedure TFPView.GuideStatus(const S: string);
begin
  if Assigned(FOnGuideStatus) then FOnGuideStatus(Self, S);
end;

(* ---------- snapping ---------- *)

function TFPView.SnapActive: Boolean;
begin
  Result := (FDoc <> nil) and ((GuidePrefs.SnapToGuides and GuidePrefs.ShowGuides) or
    GuidePrefs.SnapToGrid);
end;

procedure TFPView.BuildSnapContext(out C: TSnapContext; WithGuides: Boolean);
var
  L: TGuideList;
begin
  InitSnapContext(C);
  if not SnapActive then Exit;
  C.Tolerance := SnapScreenPx / FZoom;
  C.UseEdges := True;
  C.DocW := FDoc.Width;
  C.DocH := FDoc.Height;
  L := DocGuides(FDoc, False);
  if WithGuides and GuidePrefs.SnapToGuides and GuidePrefs.ShowGuides and (L <> nil) then
    SnapContextAddGuides(C, L);
  if GuidePrefs.SnapToGrid then
  begin
    C.UseGrid := True;
    C.GridStep := GridStepPixels(GuidePrefs, FDoc.DPI);
    if L <> nil then
    begin
      C.GridOX := L.OriginX;
      C.GridOY := L.OriginY;
    end;
  end;
end;

function TFPView.SnapDocPoint(const P: TPointF): TPointF;
var
  C: TSnapContext;
  X, Y: Double;
begin
  Result := P;
  if not SnapActive then Exit;
  BuildSnapContext(C);
  X := P.X;
  Y := P.Y;
  if SnapPoint(C, X, Y) <> 0 then Result := PointF(X, Y);
end;

function TFPView.SnapDocSpan(Axis: Integer; const Vals: array of Double; out Delta: Double): Boolean;
var
  C: TSnapContext;
begin
  Delta := 0;
  Result := False;
  if not SnapActive then Exit;
  BuildSnapContext(C);
  Result := SnapSpan(C, Axis, Vals, Delta);
end;

(* ---------- drawing ---------- *)

procedure TFPView.DrawUnitGrid(const ViewR: TRectF);
var
  Step, OX, OY, X0, X1, Y0, Y1, V: Double;
  Sub, K, K0, K1: Integer;
  L: TGuideList;
  TL, BR: TPointF;
  S, Top, Bot, Lft, Rgt: Single;
  Major, Minor: TAlphaColor;
begin
  Sub := Max(1, GuidePrefs.GridSubdiv);
  Step := GridStepPixels(GuidePrefs, FDoc.DPI);
  if not (Step > 0) then Exit;
  (* thin out lines that would be closer than 5 screen pixels *)
  if Step * FZoom < 5 then
  begin
    Step := Step * Sub;
    Sub := 1;
    while Step * FZoom < 5 do Step := Step * 2;
  end;
  L := DocGuides(FDoc, False);
  OX := 0; OY := 0;
  if L <> nil then
  begin
    OX := L.OriginX;
    OY := L.OriginY;
  end;
  TL := ScreenToDoc(PointF(ViewR.Left, ViewR.Top));
  BR := ScreenToDoc(PointF(ViewR.Right, ViewR.Bottom));
  X0 := Max(0, TL.X); X1 := Min(FDoc.Width, BR.X);
  Y0 := Max(0, TL.Y); Y1 := Min(FDoc.Height, BR.Y);
  if (X1 < X0) or (Y1 < Y0) then Exit;
  Lft := Max(ViewR.Left, OriginX);
  Rgt := Min(ViewR.Right, OriginX + FDoc.Width * FZoom);
  Top := Max(ViewR.Top, OriginY);
  Bot := Min(ViewR.Bottom, OriginY + FDoc.Height * FZoom);
  Major := GuidePrefs.GridColor;
  Minor := (((Major shr 24) div 2) shl 24) or (Major and $FFFFFF);
  Canvas.Stroke.Kind := TBrushKind.Solid;
  Canvas.Stroke.Dash := TStrokeDash.Solid;
  Canvas.Stroke.Thickness := 1;
  K0 := Ceil((X0 - OX) / Step);
  K1 := Floor((X1 - OX) / Step);
  if K1 - K0 < 4000 then
    for K := K0 to K1 do
    begin
      V := OX + K * Step;
      S := Round(OriginX + V * FZoom) + 0.5;
      if K mod Sub = 0 then Canvas.Stroke.Color := Major else Canvas.Stroke.Color := Minor;
      Canvas.DrawLine(PointF(S, Top), PointF(S, Bot), 1);
    end;
  K0 := Ceil((Y0 - OY) / Step);
  K1 := Floor((Y1 - OY) / Step);
  if K1 - K0 < 4000 then
    for K := K0 to K1 do
    begin
      V := OY + K * Step;
      S := Round(OriginY + V * FZoom) + 0.5;
      if K mod Sub = 0 then Canvas.Stroke.Color := Major else Canvas.Stroke.Color := Minor;
      Canvas.DrawLine(PointF(Lft, S), PointF(Rgt, S), 1);
    end;
end;

(* ---- frame12 ---- *)
procedure TFPView.DrawArtGuides(O: TImgObject; const VR: TRectF);
var
  A: TArtboard;
  R: TIntRect;
  J: Integer;
  S, X0, X1, Y0, Y1: Single;
begin
  A := ObjArtboard(O);
  if (A = nil) or (Length(A.Guides) = 0) then Exit;
  R := ArtRect(O);
  X0 := OriginX + R.Left * FZoom;
  if X0 < VR.Left then X0 := VR.Left;
  X1 := OriginX + R.Right * FZoom;
  if X1 > VR.Right then X1 := VR.Right;
  Y0 := OriginY + R.Top * FZoom;
  if Y0 < VR.Top then Y0 := VR.Top;
  Y1 := OriginY + R.Bottom * FZoom;
  if Y1 > VR.Bottom then Y1 := VR.Bottom;
  if (X1 <= X0) or (Y1 <= Y0) then Exit;
  Canvas.Stroke.Dash := TStrokeDash.Solid;
  for J := 0 to High(A.Guides) do
    if A.Guides[J].Vertical then
    begin
      S := Round(OriginX + ArtGuideDocPos(O, A.Guides[J]) * FZoom) + 0.5;
      if (S >= X0) and (S <= X1) then Canvas.DrawLine(PointF(S, Y0), PointF(S, Y1), 1);
    end
    else
    begin
      S := Round(OriginY + ArtGuideDocPos(O, A.Guides[J]) * FZoom) + 0.5;
      if (S >= Y0) and (S <= Y1) then Canvas.DrawLine(PointF(X0, S), PointF(X1, S), 1);
    end;
end;
(* ---- end frame12 ---- *)

procedure TFPView.DrawGuides;
var
  L: TGuideList;
  I: Integer;
  VR: TRectF;
  S: Single;
  G: TGuide;

  procedure Line(O: TGuideOrientation; Pos: Double; Dashed: Boolean);
  begin
    if Dashed then Canvas.Stroke.Dash := TStrokeDash.Dash
    else Canvas.Stroke.Dash := TStrokeDash.Solid;
    if O = goHorizontal then
    begin
      S := Round(OriginY + Pos * FZoom) + 0.5;
      if (S >= VR.Top) and (S <= VR.Bottom) then
        Canvas.DrawLine(PointF(VR.Left, S), PointF(VR.Right, S), 1);
    end
    else
    begin
      S := Round(OriginX + Pos * FZoom) + 0.5;
      if (S >= VR.Left) and (S <= VR.Right) then
        Canvas.DrawLine(PointF(S, VR.Top), PointF(S, VR.Bottom), 1);
    end;
  end;

begin
  VR := ViewRect;
  Canvas.Stroke.Kind := TBrushKind.Solid;
  Canvas.Stroke.Thickness := 1;
  Canvas.Stroke.Color := GuidePrefs.GuideColor;
  L := DocGuides(FDoc, False);
  if GuidePrefs.ShowGuides and (L <> nil) then
    for I := 0 to L.Count - 1 do
    begin
      G := L[I];
      (* a guide being dragged off the view is about to be deleted: dashed *)
      Line(G.Orientation, G.Position, (FGDrag = gdMove) and (I = FGIndex) and
        not VR.Contains(FMouse));
    end;
  (* ---- frame12 ---- an artboard's own guides, across the artboard only *)
  if GuidePrefs.ShowGuides and (FDoc <> nil) then
    for I := 0 to FDoc.Count - 1 do
      if FDoc[I].IsGroup and FDoc[I].Visible and (ObjArtboard(FDoc[I]) <> nil) then
        DrawArtGuides(FDoc[I], VR);
  (* ---- end frame12 ---- *)
  if FGDrag = gdNew then
    Line(FGOrient, FGPos, not VR.Contains(FMouse));
  if FGDrag = gdOrigin then
  begin
    Canvas.Stroke.Color := $C0000000;
    Line(goHorizontal, FGOriginPt.Y, True);
    Line(goVertical, FGOriginPt.X, True);
  end;
  Canvas.Stroke.Dash := TStrokeDash.Solid;
end;

procedure TFPView.RenderRulers;
const
  BgColor = $FFF2F2F2;
  TickColor = $FF505050;
var
  VR: TRectF;
  Sc, PPU, Major, Minor, U0, U1, U, OrgX, OrgY, Len: Double;
  Sub, K, K0, K1, Pass: Integer;
  L: TGuideList;
  B: TBitmap;
  Cv: TCanvas;
  P, Ext: Single;
  Saved: TMatrix;
  Txt: string;
begin
  VR := ViewRect;
  Sc := Canvas.Scale;
  if Sc <= 0 then Sc := 1;
  L := DocGuides(FDoc, False);
  OrgX := 0; OrgY := 0;
  if L <> nil then
  begin
    OrgX := L.OriginX;
    OrgY := L.OriginY;
  end;
  PPU := PixelsPerUnit(GuidePrefs.Units, FDoc.DPI);
  RulerSteps(GuidePrefs.Units, PPU * FZoom, 50, 4, Major, Sub);
  Minor := Major / Sub;
  if FRulerH = nil then FRulerH := TBitmap.Create;
  if FRulerV = nil then FRulerV := TBitmap.Create;
  for Pass := 0 to 1 do
  begin
    if Pass = 0 then
    begin
      B := FRulerH;
      B.SetSize(Max(1, Round(VR.Width * Sc)), Max(1, Round(RulerSize * Sc)));
      Ext := VR.Width;
    end
    else
    begin
      B := FRulerV;
      B.SetSize(Max(1, Round(RulerSize * Sc)), Max(1, Round(VR.Height * Sc)));
      Ext := VR.Height;
    end;
    B.BitmapScale := Sc;
    Cv := B.Canvas;
    if not Cv.BeginScene then Continue;
    try
      Cv.Fill.Kind := TBrushKind.Solid;
      Cv.Fill.Color := BgColor;
      Cv.FillRect(RectF(0, 0, B.Width / Sc, B.Height / Sc), 0, 0, AllCorners, 1);
      Cv.Stroke.Kind := TBrushKind.Solid;
      Cv.Stroke.Dash := TStrokeDash.Solid;
      Cv.Stroke.Thickness := 1;
      Cv.Stroke.Color := TickColor;
      Cv.Fill.Color := $FF202020;
      Cv.Font.Size := 9;
      (* units visible along this ruler *)
      if Pass = 0 then
      begin
        U0 := ((VR.Left - OriginX) / FZoom - OrgX) / PPU;
        U1 := ((VR.Right - OriginX) / FZoom - OrgX) / PPU;
      end
      else
      begin
        U0 := ((VR.Top - OriginY) / FZoom - OrgY) / PPU;
        U1 := ((VR.Bottom - OriginY) / FZoom - OrgY) / PPU;
      end;
      K0 := Floor(U0 / Minor) - 1;
      K1 := Ceil(U1 / Minor) + 1;
      if K1 - K0 < 20000 then
        for K := K0 to K1 do
        begin
          U := K * Minor;
          (* the same document -> screen mapping as the image itself *)
          if Pass = 0 then
            P := Round(OriginX + (OrgX + U * PPU) * FZoom - VR.Left) + 0.5
          else
            P := Round(OriginY + (OrgY + U * PPU) * FZoom - VR.Top) + 0.5;
          if (P < -1) or (P > Ext + 1) then Continue;
          if K mod Sub = 0 then Len := RulerSize
          else if (Sub mod 2 = 0) and (K mod (Sub div 2) = 0) then Len := 8
          else Len := 4;
          if Pass = 0 then
            Cv.DrawLine(PointF(P, RulerSize - Len), PointF(P, RulerSize), 1)
          else
            Cv.DrawLine(PointF(RulerSize - Len, P), PointF(RulerSize, P), 1);
          if K mod Sub = 0 then
          begin
            Txt := FormatUnitValue(U, 3);
            if Pass = 0 then
              Cv.FillText(RectF(P + 2, 0, P + 70, 11), Txt, False, 1, [],
                TTextAlign.Leading, TTextAlign.Leading)
            else
            begin
              (* left ruler: text reads bottom to top, ending at the tick *)
              Saved := Cv.Matrix;
              Cv.SetMatrix(TMatrix.CreateRotation(-Pi / 2) *
                TMatrix.CreateTranslation(0, P - 2) * Saved);
              Cv.FillText(RectF(0, 0, 68, 11), Txt, False, 1, [],
                TTextAlign.Leading, TTextAlign.Leading);
              Cv.SetMatrix(Saved);
            end;
          end;
        end;
      (* edge towards the image *)
      Cv.Stroke.Color := $FF909090;
      if Pass = 0 then
        Cv.DrawLine(PointF(0, RulerSize - 0.5), PointF(Ext, RulerSize - 0.5), 1)
      else
        Cv.DrawLine(PointF(RulerSize - 0.5, 0), PointF(RulerSize - 0.5, Ext), 1);
    finally
      Cv.EndScene;
    end;
  end;
end;

procedure TFPView.DrawRulers;
var
  VR: TRectF;
  L: TGuideList;
  OX, OY: Double;
  Key: string;
  M: Single;
  C: TPointF;
begin
  if not GuidePrefs.ShowRulers or (FDoc = nil) then Exit;
  VR := ViewRect;
  L := DocGuides(FDoc, False);
  OX := 0; OY := 0;
  if L <> nil then
  begin
    OX := L.OriginX;
    OY := L.OriginY;
  end;
  (* re-render the strips only when what they show changes *)
  Key := Format('%g|%g|%g|%g|%g|%g|%g|%d|%d|%g', [FZoom, OriginX, OriginY, VR.Width,
    VR.Height, OX, OY, Ord(GuidePrefs.Units), FDoc.DPI, Canvas.Scale]);
  if (Key <> FRulerKey) or (FRulerH = nil) then
  begin
    RenderRulers;
    FRulerKey := Key;
  end;
  Canvas.DrawBitmap(FRulerH, RectF(0, 0, FRulerH.Width, FRulerH.Height),
    RectF(VR.Left, 0, VR.Right, RulerSize), 1, True);
  Canvas.DrawBitmap(FRulerV, RectF(0, 0, FRulerV.Width, FRulerV.Height),
    RectF(0, VR.Top, RulerSize, VR.Bottom), 1, True);
  (* corner box: drag from here to move the origin, double-click resets *)
  Canvas.Fill.Kind := TBrushKind.Solid;
  Canvas.Fill.Color := $FFE4E4E4;
  Canvas.FillRect(RectF(0, 0, RulerSize, RulerSize), 0, 0, AllCorners, 1);
  Canvas.Stroke.Kind := TBrushKind.Solid;
  Canvas.Stroke.Dash := TStrokeDash.Solid;
  Canvas.Stroke.Thickness := 1;
  Canvas.Stroke.Color := $FF707070;
  Canvas.DrawLine(PointF(4, 9.5), PointF(15, 9.5), 1);
  Canvas.DrawLine(PointF(9.5, 4), PointF(9.5, 15), 1);
  Canvas.DrawRect(RectF(6.5, 6.5, 12.5, 12.5), 0, 0, AllCorners, 1);
  Canvas.Stroke.Color := $FF909090;
  Canvas.DrawLine(PointF(RulerSize - 0.5, 0), PointF(RulerSize - 0.5, RulerSize), 1);
  Canvas.DrawLine(PointF(0, RulerSize - 0.5), PointF(RulerSize, RulerSize - 0.5), 1);
  (* cursor markers *)
  if FMouseInside or (FGDrag <> gdNone) then
  begin
    Canvas.Stroke.Color := $FFD02020;
    M := Round(FMouse.X) + 0.5;
    if (M >= VR.Left) and (M <= VR.Right) then
      Canvas.DrawLine(PointF(M, 0), PointF(M, RulerSize - 1), 1);
    M := Round(FMouse.Y) + 0.5;
    if (M >= VR.Top) and (M <= VR.Bottom) then
      Canvas.DrawLine(PointF(0, M), PointF(RulerSize - 1, M), 1);
  end;
  (* origin marks on the rulers *)
  C := DocToScreen(OX, OY);
  Canvas.Fill.Color := $FF0078D7;
  if (C.X >= VR.Left) and (C.X <= VR.Right) then
    Canvas.FillRect(RectF(Round(C.X) - 1, RulerSize - 3, Round(C.X) + 2, RulerSize), 0, 0, AllCorners, 1);
  if (C.Y >= VR.Top) and (C.Y <= VR.Bottom) then
    Canvas.FillRect(RectF(RulerSize - 3, Round(C.Y) - 1, RulerSize, Round(C.Y) + 2), 0, 0, AllCorners, 1);
end;

(* ---------- mouse ---------- *)

function TFPView.GuideAtScreen(const P: TPointF): Integer;
var
  L: TGuideList;
  D: TPointF;
begin
  Result := -1;
  L := DocGuides(FDoc, False);
  if (L = nil) or not GuidePrefs.ShowGuides then Exit;
  D := ScreenToDoc(P);
  Result := L.HitTest(D.X, D.Y, GuideGrabPx / FZoom);
end;

function TFPView.GuideMouseDown(Button: TMouseButton; Shift: TShiftState; const P: TPointF): Boolean;
var
  VR: TRectF;
  RS: Single;
  L: TGuideList;
  I: Integer;
  D: TPointF;
begin
  Result := False;
  VR := ViewRect;
  RS := RulerPx;
  if RS > 0 then
  begin
    if (P.X < RS) and (P.Y < RS) then
    begin
      Result := True;
      if ssDouble in Shift then
      begin
        L := Guides;
        L.OriginX := 0;
        L.OriginY := 0;
        FGDrag := gdNone;
        GuidesChanged;
        GuideStatus('Ruler origin reset');
      end
      else if Button = TMouseButton.mbLeft then
      begin
        FGDrag := gdOrigin;
        FGOriginPt := ScreenToDoc(P);
      end;
      Exit;
    end;
    if ((P.Y < RS) and (P.X < VR.Right)) or ((P.X < RS) and (P.Y < VR.Bottom)) then
    begin
      Result := True;
      if Button = TMouseButton.mbRight then
      begin
        if Assigned(FOnRulerMenu) then FOnRulerMenu(Self, Button, Shift, P);
        Exit;
      end;
      if Button <> TMouseButton.mbLeft then Exit;
      if not GuidePrefs.ShowGuides then
      begin
        GuidePrefs.ShowGuides := True;
        GuidesChanged;
      end;
      D := ScreenToDoc(P);
      FGDrag := gdNew;
      FGIndex := -1;
      (* the top ruler gives a horizontal guide, the left one a vertical guide *)
      if P.Y < RS then
      begin
        FGOrient := goHorizontal;
        FGPos := D.Y;
      end
      else
      begin
        FGOrient := goVertical;
        FGPos := D.X;
      end;
      Repaint;
      Exit;
    end;
  end;
  if FAllowGuideGrab and (Button = TMouseButton.mbLeft) and VR.Contains(P) and
    GuidePrefs.ShowGuides and not GuidePrefs.LockGuides then
  begin
    I := GuideAtScreen(P);
    if I >= 0 then
    begin
      L := Guides;
      FGDrag := gdMove;
      FGIndex := I;
      FGOrient := L[I].Orientation;
      FGOrig := L[I].Position;
      FGPos := FGOrig;
      Result := True;
    end;
  end;
end;

procedure TFPView.GuideMouseMove(const P: TPointF);
var
  D: TPointF;
  C: TSnapContext;
  V, S: Double;
  X, Y: Double;
  Ax: Integer;
  VR: TRectF;
begin
  VR := ViewRect;
  D := ScreenToDoc(P);
  case FGDrag of
    gdNew, gdMove:
      begin
        if FGOrient = goHorizontal then
        begin
          V := D.Y;
          Ax := 1;
        end
        else
        begin
          V := D.X;
          Ax := 0;
        end;
        (* a guide snaps to grid lines and the image edges, not to other guides *)
        BuildSnapContext(C, False);
        if SnapActive and SnapAxis(C, Ax, V, S) then V := S;
        FGPos := V;
        if FGDrag = gdMove then Guides.SetPosition(FGIndex, V);
        if not VR.Contains(P) and (FGDrag = gdMove) then
          GuideStatus('Release to delete the guide')
        else if not VR.Contains(P) then
          GuideStatus('Drag into the image to place the guide')
        else
          GuideStatus(Format('Guide at %s %s', [FormatUnitValue(PixelsToUnits(V -
            IfThen(FGOrient = goHorizontal, Guides.OriginY, Guides.OriginX),
            GuidePrefs.Units, FDoc.DPI), 2), RulerUnitAbbrev[GuidePrefs.Units]]));
      end;
    gdOrigin:
      begin
        X := D.X;
        Y := D.Y;
        BuildSnapContext(C);
        if SnapActive then SnapPoint(C, X, Y);
        FGOriginPt := PointF(X, Y);
        GuideStatus(Format('Ruler origin at %s, %s px', [FormatUnitValue(X, 2), FormatUnitValue(Y, 2)]));
      end;
  end;
  Repaint;
end;

procedure TFPView.GuideMouseUp(const P: TPointF);
var
  Inside: Boolean;
  L: TGuideList;
  Kind: Integer;
begin
  Kind := FGDrag;
  FGDrag := gdNone;
  Inside := ViewRect.Contains(P);
  L := Guides;
  case Kind of
    gdNew:
      if Inside then
      begin
        GuideEdit('New Guide');
        L.Add(FGOrient, FGPos);
        GuidesChanged;
      end;
    gdMove:
      begin
        (* back to the old position first, so the undo step records it *)
        L.SetPosition(FGIndex, FGOrig);
        if not Inside then
        begin
          GuideEdit('Delete Guide');
          L.Delete(FGIndex);
          GuidesChanged;
          GuideStatus('Guide deleted');
        end
        else if FGPos <> FGOrig then
        begin
          GuideEdit('Move Guide');
          L.SetPosition(FGIndex, FGPos);
          GuidesChanged;
        end;
      end;
    gdOrigin:
      begin
        L.OriginX := FGOriginPt.X;
        L.OriginY := FGOriginPt.Y;
        GuidesChanged;
      end;
  end;
  FGIndex := -1;
  Repaint;
end;

procedure TFPView.GuideHover(const P: TPointF);
var
  C: TCursor;
  Want: Boolean;
  I: Integer;
  RS: Single;
begin
  Want := False;
  C := crDefault;
  RS := RulerPx;
  if (FDoc <> nil) and (RS > 0) and ((P.X < RS) or (P.Y < RS)) then
  begin
    Want := True;
    C := crArrow;
  end
  else if (FDoc <> nil) and FAllowGuideGrab and not GuidePrefs.LockGuides and ViewRect.Contains(P) then
  begin
    I := GuideAtScreen(P);
    if I >= 0 then
    begin
      Want := True;
      if Guides.Items[I].Orientation = goHorizontal then C := crSizeNS else C := crSizeWE;
    end;
  end;
  if Want then
  begin
    if not FHoverActive then
    begin
      FHoverActive := True;
      FHoverCursor := Cursor;
    end;
    if Cursor <> C then Cursor := C;
  end
  else if FHoverActive then
  begin
    FHoverActive := False;
    (* restore unless a tool changed the cursor meanwhile *)
    if (Cursor = crArrow) or (Cursor = crSizeNS) or (Cursor = crSizeWE) then
      Cursor := FHoverCursor;
  end;
end;

end.
