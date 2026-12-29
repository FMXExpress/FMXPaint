unit LumCanvas;

(*
  Lumina Image Studio - the image view control.
  Draws the document composite (cached bitmap, partial updates during
  strokes), marching ants, grids, object handles and tool overlays.
  Handles zoom, scrolling and panning, and maps mouse positions to
  document coordinates.
*)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  FMX.Types, FMX.Controls, FMX.Graphics, FMX.StdCtrls,
  ImgCore, ImgMask, LumBridge;

type
  TOverlayEvent = procedure(Sender: TObject; ACanvas: TCanvas) of object;
  TViewMouseEvent = procedure(Sender: TObject; Button: TMouseButton;
    Shift: TShiftState; const ScreenPt: TPointF) of object;
  TViewMoveEvent = procedure(Sender: TObject; Shift: TShiftState;
    const ScreenPt: TPointF) of object;

  TLumView = class(TControl)
  private
    FDoc: TImgDocument;
    FComp: TRaster;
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
    FOnOverlay: TOverlayEvent;
    FOnViewMouseDown: TViewMouseEvent;
    FOnViewMouseMove: TViewMoveEvent;
    FOnViewMouseUp: TViewMouseEvent;
    FOnZoomChanged: TNotifyEvent;
    procedure AntTick(Sender: TObject);
    procedure BarChange(Sender: TObject);
    procedure UpdateBars;
    procedure ClampScroll;
    procedure CompositeRect(const R: TIntRect);
    procedure EnsureBitmap;
    procedure RebuildAnts;
    procedure DrawAnts;
    procedure DrawGrid(const ViewR: TRectF);
    procedure DrawObjectBox;
    procedure DrawBrushCursor;
    procedure SetZoomValue(Z: Single);
    procedure SetShowGrid(const Value: Boolean);
    procedure SetBrushRadius(const Value: Single);
    procedure SetShowObjectBox(const Value: Boolean);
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
    property MousePos: TPointF read FMouse;
    property MouseInside: Boolean read FMouseInside;
    property OnOverlay: TOverlayEvent read FOnOverlay write FOnOverlay;
    property OnViewMouseDown: TViewMouseEvent read FOnViewMouseDown write FOnViewMouseDown;
    property OnViewMouseMove: TViewMoveEvent read FOnViewMouseMove write FOnViewMouseMove;
    property OnViewMouseUp: TViewMouseEvent read FOnViewMouseUp write FOnViewMouseUp;
    property OnZoomChanged: TNotifyEvent read FOnZoomChanged write FOnZoomChanged;
  end;

const
  ZoomLevels: array[0..17] of Single = (0.1, 0.125, 0.1667, 0.25, 0.3333, 0.5,
    0.6667, 0.75, 1, 1.5, 2, 3, 4, 6, 8, 10, 12, 16);
  BarSize = 16;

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

(* ---------- TLumView ---------- *)

constructor TLumView.Create(AOwner: TComponent);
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
  Cursor := crCross;
end;

destructor TLumView.Destroy;
begin
  FAntTimer.Enabled := False;
  FComp.Free;
  FBmp.Free;
  inherited;
end;

procedure TLumView.SetDocument(ADoc: TImgDocument);
begin
  FDoc := ADoc;
  FNeedFull := True;
  FMaskDirty := True;
  UpdateBars;
  Repaint;
end;

procedure TLumView.InvalidateAll;
begin
  FNeedFull := True;
  FMaskDirty := True;
  UpdateBars;
  Repaint;
end;

procedure TLumView.InvalidateDocRect(const R: TIntRect);
begin
  if RectIsEmpty(R) then Exit;
  FDirty := UnionIntRect(FDirty, R);
  Repaint;
end;

procedure TLumView.MaskChanged;
begin
  FMaskDirty := True;
  Repaint;
end;

function TLumView.ViewRect: TRectF;
begin
  Result := RectF(0, 0, Max(1, Width - BarSize), Max(1, Height - BarSize));
end;

function TLumView.OriginX: Single;
var
  IW, VW: Single;
begin
  if FDoc = nil then Exit(0);
  IW := FDoc.Width * FZoom;
  VW := ViewRect.Width;
  if IW <= VW then Result := Round((VW - IW) / 2)
  else Result := -Round(FScrollX);
end;

function TLumView.OriginY: Single;
var
  IH, VH: Single;
begin
  if FDoc = nil then Exit(0);
  IH := FDoc.Height * FZoom;
  VH := ViewRect.Height;
  if IH <= VH then Result := Round((VH - IH) / 2)
  else Result := -Round(FScrollY);
end;

function TLumView.DocToScreen(const P: TPointF): TPointF;
begin
  Result.X := OriginX + P.X * FZoom;
  Result.Y := OriginY + P.Y * FZoom;
end;

function TLumView.DocToScreen(X, Y: Single): TPointF;
begin
  Result := DocToScreen(PointF(X, Y));
end;

function TLumView.ScreenToDoc(const P: TPointF): TPointF;
begin
  Result.X := (P.X - OriginX) / FZoom;
  Result.Y := (P.Y - OriginY) / FZoom;
end;

function TLumView.DocRectToScreen(const R: TIntRect): TRectF;
var
  A, B: TPointF;
begin
  A := DocToScreen(R.Left, R.Top);
  B := DocToScreen(R.Right, R.Bottom);
  Result := RectF(A.X, A.Y, B.X, B.Y);
end;

procedure TLumView.ClampScroll;
var
  MX, MY: Single;
begin
  if FDoc = nil then Exit;
  MX := Max(0, FDoc.Width * FZoom - ViewRect.Width);
  MY := Max(0, FDoc.Height * FZoom - ViewRect.Height);
  FScrollX := EnsureRange(FScrollX, 0, MX);
  FScrollY := EnsureRange(FScrollY, 0, MY);
end;

procedure TLumView.UpdateBars;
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

procedure TLumView.BarChange(Sender: TObject);
begin
  if FUpdatingBars then Exit;
  FScrollX := FHBar.Value;
  FScrollY := FVBar.Value;
  ClampScroll;
  Repaint;
end;

procedure TLumView.Resize;
begin
  inherited;
  if FFitPending and (Width > BarSize * 3) and (Height > BarSize * 3) then
    RequestFit
  else
    UpdateBars;
end;

procedure TLumView.RequestFit;
begin
  if (FDoc = nil) or (Width <= BarSize * 3) or (Height <= BarSize * 3) then
  begin
    FFitPending := True;
    Exit;
  end;
  FFitPending := False;
  ZoomFit;
  if FZoom > 1 then ZoomActual;
end;

procedure TLumView.SetZoomValue(Z: Single);
begin
  ZoomAt(Z, PointF(ViewRect.Width / 2, ViewRect.Height / 2));
end;

procedure TLumView.ZoomAt(NewZoom: Single; const ScreenPt: TPointF);
var
  D: TPointF;
begin
  NewZoom := EnsureRange(NewZoom, 0.1, 16);
  if FDoc = nil then
  begin
    FZoom := NewZoom;
    Exit;
  end;
  D := ScreenToDoc(ScreenPt);
  FZoom := NewZoom;
  FScrollX := D.X * FZoom - ScreenPt.X;
  FScrollY := D.Y * FZoom - ScreenPt.Y;
  UpdateBars;
  Repaint;
  if Assigned(FOnZoomChanged) then FOnZoomChanged(Self);
end;

procedure TLumView.ZoomInAt(const ScreenPt: TPointF);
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

procedure TLumView.ZoomOutAt(const ScreenPt: TPointF);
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

procedure TLumView.ZoomIn;
begin
  ZoomInAt(PointF(ViewRect.Width / 2, ViewRect.Height / 2));
end;

procedure TLumView.ZoomOut;
begin
  ZoomOutAt(PointF(ViewRect.Width / 2, ViewRect.Height / 2));
end;

procedure TLumView.ZoomFit;
var
  VR: TRectF;
  Z: Single;
begin
  if FDoc = nil then Exit;
  VR := ViewRect;
  Z := Min((VR.Width - 8) / FDoc.Width, (VR.Height - 8) / FDoc.Height);
  Z := EnsureRange(Z, 0.1, 16);
  FZoom := Z;
  FScrollX := 0; FScrollY := 0;
  UpdateBars;
  Repaint;
  if Assigned(FOnZoomChanged) then FOnZoomChanged(Self);
end;

procedure TLumView.ZoomActual;
begin
  ZoomAt(1, PointF(ViewRect.Width / 2, ViewRect.Height / 2));
end;

procedure TLumView.ScrollBy(DX, DY: Single);
begin
  FScrollX := FScrollX + DX;
  FScrollY := FScrollY + DY;
  UpdateBars;
  Repaint;
end;

procedure TLumView.BeginPan(const ScreenPt: TPointF);
begin
  FPanning := True;
  FPanStart := ScreenPt;
  FPanScroll := PointF(FScrollX, FScrollY);
  Cursor := crSizeAll;
end;

procedure TLumView.PanTo(const ScreenPt: TPointF);
begin
  if not FPanning then Exit;
  FScrollX := FPanScroll.X - (ScreenPt.X - FPanStart.X);
  FScrollY := FPanScroll.Y - (ScreenPt.Y - FPanStart.Y);
  UpdateBars;
  Repaint;
end;

procedure TLumView.EndPan;
begin
  FPanning := False;
  Cursor := crCross;
end;

procedure TLumView.SetShowGrid(const Value: Boolean);
begin
  FShowGrid := Value;
  Repaint;
end;

procedure TLumView.SetBrushRadius(const Value: Single);
begin
  if FBrushRadius <> Value then
  begin
    FBrushRadius := Value;
    Repaint;
  end;
end;

procedure TLumView.SetShowObjectBox(const Value: Boolean);
begin
  FShowObjectBox := Value;
  Repaint;
end;

(* ---------- compositing ---------- *)

procedure TLumView.CompositeRect(const R: TIntRect);
var
  X, Y, I: Integer;
  P, S: PPixel;
  C: Byte;
  Obj: TImgObject;
  OR_: TIntRect;
begin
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
        if S^.A <> 0 then BlendPixel(P^, S^, Obj.BlendMode, Obj.Opacity);
        Inc(P); Inc(S);
      end;
    end;
  end;
end;

procedure TLumView.EnsureBitmap;
var
  R: TIntRect;
begin
  if FDoc = nil then Exit;
  if (FComp.Width <> FDoc.Width) or (FComp.Height <> FDoc.Height) then
    FNeedFull := True;
  if FNeedFull then
  begin
    FDoc.Composite(FComp, True);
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
      RasterRectToBitmap(FComp, FBmp, R);
    end;
  end;
end;

procedure TLumView.RebuildAnts;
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

procedure TLumView.AntTick(Sender: TObject);
begin
  FAntPhase := (FAntPhase + 1) mod 8;
  if Length(FAnts) > 0 then Repaint;
end;

procedure TLumView.DrawAnts;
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

procedure TLumView.DrawGrid(const ViewR: TRectF);
var
  X0, Y0, X1, Y1, I: Integer;
  TL, BR: TPointF;
  S: Single;
  Step: Integer;
begin
  TL := ScreenToDoc(PointF(0, 0));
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
  if FShowGrid and (FGridSize > 0) then
  begin
    Step := FGridSize;
    while Step * FZoom < 6 do Step := Step * 2;
    Canvas.Stroke.Color := $A00078D7;
    I := (X0 div Step) * Step;
    while I <= X1 do
    begin
      S := Round(OriginX + I * FZoom) + 0.5;
      Canvas.DrawLine(PointF(S, Max(0, OriginY)), PointF(S, Min(ViewR.Bottom, OriginY + FDoc.Height * FZoom)), 0.6);
      Inc(I, Step);
    end;
    I := (Y0 div Step) * Step;
    while I <= Y1 do
    begin
      S := Round(OriginY + I * FZoom) + 0.5;
      Canvas.DrawLine(PointF(Max(0, OriginX), S), PointF(Min(ViewR.Right, OriginX + FDoc.Width * FZoom), S), 0.6);
      Inc(I, Step);
    end;
  end;
end;

procedure TLumView.DrawObjectBox;
var
  Obj: TImgObject;
  R: TRectF;
  Pts: array[0..7] of TPointF;
  I: Integer;
  H: TRectF;
begin
  Obj := FDoc.Active;
  if (Obj = nil) or (FDoc.ActiveIndex = 0) then Exit;
  R := DocRectToScreen(Obj.DocRect);
  R := RectF(Round(R.Left) + 0.5, Round(R.Top) + 0.5, Round(R.Right) - 0.5, Round(R.Bottom) - 0.5);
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
end;

procedure TLumView.DrawBrushCursor;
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

procedure TLumView.Paint;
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
    TL := ScreenToDoc(PointF(0, 0));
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
    if FShowObjectBox then DrawObjectBox;
    DrawAnts;
    if Assigned(FOnOverlay) then FOnOverlay(Self, Canvas);
    DrawBrushCursor;
  finally
    Canvas.RestoreState(St);
  end;
end;

(* ---------- mouse ---------- *)

procedure TLumView.MouseDown(Button: TMouseButton; Shift: TShiftState; X, Y: Single);
begin
  inherited;
  if CanFocus and not IsFocused then SetFocus;
  FMouse := PointF(X, Y);
  if (Button = TMouseButton.mbMiddle) or FSpaceDown then
  begin
    FToolOwnsMouse := False;
    BeginPan(FMouse);
    Exit;
  end;
  FToolOwnsMouse := True;
  if Assigned(FOnViewMouseDown) then FOnViewMouseDown(Self, Button, Shift, FMouse);
end;

procedure TLumView.MouseMove(Shift: TShiftState; X, Y: Single);
begin
  inherited;
  FMouse := PointF(X, Y);
  FMouseInside := True;
  if FPanning and not FToolOwnsMouse then
  begin
    PanTo(FMouse);
    Exit;
  end;
  if Assigned(FOnViewMouseMove) then FOnViewMouseMove(Self, Shift, FMouse);
  if FBrushRadius > 0 then Repaint;
end;

procedure TLumView.MouseUp(Button: TMouseButton; Shift: TShiftState; X, Y: Single);
begin
  inherited;
  FMouse := PointF(X, Y);
  if FPanning and not FToolOwnsMouse then
  begin
    EndPan;
    Exit;
  end;
  FToolOwnsMouse := False;
  if Assigned(FOnViewMouseUp) then FOnViewMouseUp(Self, Button, Shift, FMouse);
end;

procedure TLumView.MouseWheel(Shift: TShiftState; WheelDelta: Integer; var Handled: Boolean);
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

procedure TLumView.DoMouseLeave;
begin
  inherited;
  FMouseInside := False;
  Repaint;
end;

end.
