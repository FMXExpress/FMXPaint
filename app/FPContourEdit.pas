unit FPContourEdit;

(*
  FMXPaint - a small contour editor for layer effects (ImgLayerFx.TFxContour).

  A square graph, input along, output up (0..255). Presets: Linear, Cone,
  Cone - Inverted, Gaussian, Half Round, Ring, Ring - Double, Rolling
  Slope - Descending, Rounded Steps, Sawtooth.
  - click beside the curve to add a point, drag a point to move it (the
    end points move up and down only), drag it off the graph (or press
    Delete) to remove it;
  - "Corner" makes the selected point a corner (straight lines on both
    sides when every point is one; else the curve stays smooth).
  OnChange fires after every change.
*)

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  System.Math.Vectors,
  FMX.Types, FMX.Controls, FMX.Graphics, FMX.StdCtrls, FMX.Layouts, FMX.ListBox, FMX.Objects,
  ImgCore, ImgLayerFx;

type
  TFPContourEdit = class(TLayout)
  private
    FContour: TFxContour;
    FBox: TPaintBox;
    FPresets: TComboBox;
    FCorner: TCheckBox;
    FDel: TButton;
    FSel: Integer;
    FDragging, FDragOff: Boolean;
    FFilling: Boolean;
    FOnChange: TNotifyEvent;
    function GraphRect: TRectF;
    function ToX(V: Double): Single;
    function ToY(V: Double): Single;
    procedure BoxPaint(Sender: TObject; Canvas: TCanvas);
    procedure BoxDown(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Single);
    procedure BoxMove(Sender: TObject; Shift: TShiftState; X, Y: Single);
    procedure BoxUp(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Single);
    procedure PresetChange(Sender: TObject);
    procedure CornerChange(Sender: TObject);
    procedure DelClick(Sender: TObject);
    procedure SetContour(const C: TFxContour);
    procedure Changed;
    procedure SyncControls;
    procedure Normalise;
  public
    constructor Create(AOwner: TComponent); override;
    procedure DeleteSelected;
    function GetContour: TFxContour;
    property Contour: TFxContour read GetContour write SetContour;
    property OnChange: TNotifyEvent read FOnChange write FOnChange;
  end;

const
  ContourPresetCount = 10;
  ContourPresetNames: array[0..ContourPresetCount - 1] of string = ('Linear', 'Cone', 'Cone - Inverted',
    'Gaussian', 'Half Round', 'Ring', 'Ring - Double', 'Rolling Slope - Descending', 'Rounded Steps',
    'Sawtooth');
  ContourPresetPoints: array[0..ContourPresetCount - 1] of string = ('0,0* 255,255*',
    '0,0* 128,255* 255,0*', '0,255* 128,0* 255,255*',
    '0,0 64,22 128,128 192,233 255,255', '0,0 40,140 100,220 180,250 255,255',
    '0,0 64,200 128,255 192,200 255,0', '0,0 48,255 96,60 160,255 208,60 255,0',
    '0,255 64,232 128,128 192,24 255,0', '0,0 48,8 80,120 128,128 176,136 208,248 255,255',
    '0,0* 84,255* 85,0* 170,255* 171,0* 255,255*');

function ContourPreset(I: Integer): TFxContour;
(* the preset a contour is (by its points), -1 = custom *)
function ContourPresetOf(const C: TFxContour): Integer;

implementation

const
  GMargin = 6;
  GSize = 128;

function ContourPreset(I: Integer): TFxContour;
begin
  Result := FxTextToContour(ContourPresetPoints[EnsureRange(I, 0, ContourPresetCount - 1)]);
  Result.Name := ContourPresetNames[EnsureRange(I, 0, ContourPresetCount - 1)];
end;

function ContourPresetOf(const C: TFxContour): Integer;
var
  I: Integer;
begin
  if FxContourIsLinear(C) then Exit(0);
  for I := 1 to ContourPresetCount - 1 do
    if FxContourToText(C) = FxContourToText(FxTextToContour(ContourPresetPoints[I])) then Exit(I);
  Result := -1;
end;

constructor TFPContourEdit.Create(AOwner: TComponent);
var
  I: Integer;
begin
  inherited Create(AOwner);
  Width := 310;
  Height := GSize + 2 * GMargin;
  FContour := ContourPreset(0);
  FSel := -1;
  FBox := TPaintBox.Create(Self);
  FBox.Parent := Self;
  FBox.SetBounds(0, 0, GSize + 2 * GMargin, GSize + 2 * GMargin);
  FBox.HitTest := True;
  FBox.AutoCapture := True;
  FBox.OnPaint := BoxPaint;
  FBox.OnMouseDown := BoxDown;
  FBox.OnMouseMove := BoxMove;
  FBox.OnMouseUp := BoxUp;
  FPresets := TComboBox.Create(Self);
  FPresets.Parent := Self;
  FPresets.SetBounds(GSize + 2 * GMargin + 8, GMargin, 162, 24);
  for I := 0 to ContourPresetCount - 1 do FPresets.Items.Add(ContourPresetNames[I]);
  FPresets.Items.Add('Custom');
  FPresets.OnChange := PresetChange;
  FCorner := TCheckBox.Create(Self);
  FCorner.Parent := Self;
  FCorner.SetBounds(GSize + 2 * GMargin + 8, GMargin + 32, 120, 22);
  FCorner.Text := 'Corner';
  FCorner.OnChange := CornerChange;
  FDel := TButton.Create(Self);
  FDel.Parent := Self;
  FDel.SetBounds(GSize + 2 * GMargin + 8, GMargin + 60, 110, 24);
  FDel.Text := 'Delete Point';
  FDel.OnClick := DelClick;
  SyncControls;
end;

function TFPContourEdit.GraphRect: TRectF;
begin
  Result := RectF(GMargin, GMargin, GMargin + GSize, GMargin + GSize);
end;

function TFPContourEdit.ToX(V: Double): Single;
begin
  Result := GMargin + V / 255 * GSize;
end;

function TFPContourEdit.ToY(V: Double): Single;
begin
  Result := GMargin + GSize - V / 255 * GSize;
end;

(* a copy: the editor changes its points in place *)
function TFPContourEdit.GetContour: TFxContour;
begin
  Result.Name := FContour.Name;
  Result.Pts := Copy(FContour.Pts, 0, Length(FContour.Pts));
end;

procedure TFPContourEdit.SetContour(const C: TFxContour);
begin
  FContour.Name := C.Name;
  FContour.Pts := Copy(C.Pts, 0, Length(C.Pts));
  if Length(FContour.Pts) < 2 then FContour := ContourPreset(0);
  Normalise;
  FSel := -1;
  SyncControls;
  FBox.Repaint;
end;

(* the end points at 0 and 255, the points in order *)
procedure TFPContourEdit.Normalise;
var
  I, J: Integer;
  P: TFxContourPt;
begin
  for I := 1 to High(FContour.Pts) do
  begin
    J := I;
    while (J > 0) and (FContour.Pts[J - 1].X > FContour.Pts[J].X) do
    begin
      P := FContour.Pts[J - 1];
      FContour.Pts[J - 1] := FContour.Pts[J];
      FContour.Pts[J] := P;
      if FSel = J then FSel := J - 1 else if FSel = J - 1 then FSel := J;
      Dec(J);
    end;
  end;
  if Length(FContour.Pts) >= 2 then
  begin
    FContour.Pts[0].X := 0;
    FContour.Pts[High(FContour.Pts)].X := 255;
  end;
end;

procedure TFPContourEdit.BoxPaint(Sender: TObject; Canvas: TCanvas);
var
  R: TRectF;
  I: Integer;
  Path: TPathData;
  V, X: Double;
  P: TFxContour;
  Sz: Single;
begin
  R := GraphRect;
  Canvas.Fill.Kind := TBrushKind.Solid;
  Canvas.Fill.Color := $FFF4F4F4;
  Canvas.FillRect(RectF(0, 0, FBox.Width, FBox.Height), 0, 0, [], 1);
  Canvas.Fill.Color := TAlphaColors.White;
  Canvas.FillRect(R, 0, 0, [], 1);
  Canvas.Stroke.Kind := TBrushKind.Solid;
  Canvas.Stroke.Thickness := 1;
  Canvas.Stroke.Color := $FFDDDDDD;
  for I := 1 to 3 do
  begin
    X := Round(GMargin + I * GSize / 4) + 0.5;
    Canvas.DrawLine(PointF(X, R.Top), PointF(X, R.Bottom), 1);
    Canvas.DrawLine(PointF(R.Left, X), PointF(R.Right, X), 1);
  end;
  Canvas.Stroke.Color := TAlphaColors.Gray;
  Canvas.DrawRect(R, 0, 0, [], 1);
  P := FContour;
  if FDragOff and (FSel > 0) and (FSel < High(P.Pts)) then
  begin
    P.Pts := Copy(FContour.Pts, 0, Length(FContour.Pts));
    for I := FSel to High(P.Pts) - 1 do P.Pts[I] := P.Pts[I + 1];
    SetLength(P.Pts, Length(P.Pts) - 1);
  end;
  Path := TPathData.Create;
  try
    for I := 0 to GSize do
    begin
      V := FxContourEval(P, I / GSize) * 255;
      if I = 0 then Path.MoveTo(PointF(ToX(I / GSize * 255), ToY(V)))
      else Path.LineTo(PointF(ToX(I / GSize * 255), ToY(V)));
    end;
    Canvas.Stroke.Color := TAlphaColors.Black;
    Canvas.Stroke.Thickness := 2;
    Canvas.DrawPath(Path, 1);
  finally
    Path.Free;
  end;
  Canvas.Stroke.Thickness := 1;
  for I := 0 to High(P.Pts) do
  begin
    if (I = FSel) and not FDragOff then Sz := 4.5 else Sz := 3;
    if (I = FSel) and not FDragOff then Canvas.Fill.Color := TAlphaColors.Red
    else Canvas.Fill.Color := TAlphaColors.White;
    Canvas.FillRect(RectF(ToX(P.Pts[I].X) - Sz, ToY(P.Pts[I].Y) - Sz, ToX(P.Pts[I].X) + Sz, ToY(P.Pts[I].Y) + Sz),
      0, 0, [], 1);
    Canvas.Stroke.Color := TAlphaColors.Black;
    Canvas.DrawRect(RectF(ToX(P.Pts[I].X) - Sz, ToY(P.Pts[I].Y) - Sz, ToX(P.Pts[I].X) + Sz, ToY(P.Pts[I].Y) + Sz),
      0, 0, [], 1);
  end;
end;

procedure TFPContourEdit.BoxDown(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Single);
var
  I, N, Best: Integer;
  D, BD, VX, VY: Double;
begin
  Best := -1;
  BD := 7;
  for I := 0 to High(FContour.Pts) do
  begin
    D := Hypot(ToX(FContour.Pts[I].X) - X, ToY(FContour.Pts[I].Y) - Y);
    if D < BD then
    begin
      BD := D;
      Best := I;
    end;
  end;
  if Best < 0 then
  begin
    VX := EnsureRange((X - GMargin) / GSize * 255, 1, 254);
    VY := EnsureRange((GMargin + GSize - Y) / GSize * 255, 0, 255);
    N := Length(FContour.Pts);
    SetLength(FContour.Pts, N + 1);
    FContour.Pts[N].X := Round(VX);
    FContour.Pts[N].Y := Round(VY);
    FContour.Pts[N].Corner := False;
    FSel := N;
    Normalise;
    FContour.Name := 'Custom';
    Changed;
  end
  else
  begin
    FSel := Best;
    SyncControls;
    FBox.Repaint;
  end;
  FDragging := True;
  FDragOff := False;
end;

procedure TFPContourEdit.BoxMove(Sender: TObject; Shift: TShiftState; X, Y: Single);
var
  Off: Boolean;
  VX: Double;
begin
  if not FDragging or (FSel < 0) then Exit;
  Off := (FSel > 0) and (FSel < High(FContour.Pts)) and
    ((X < -16) or (Y < -16) or (X > FBox.Width + 16) or (Y > FBox.Height + 16));
  if Off <> FDragOff then
  begin
    FDragOff := Off;
    FBox.Repaint;
  end;
  if Off then Exit;
  FContour.Pts[FSel].Y := Round(EnsureRange((GMargin + GSize - Y) / GSize * 255, 0, 255));
  if (FSel > 0) and (FSel < High(FContour.Pts)) then
  begin
    VX := EnsureRange((X - GMargin) / GSize * 255, FContour.Pts[FSel - 1].X + 1, FContour.Pts[FSel + 1].X - 1);
    FContour.Pts[FSel].X := Round(VX);
  end;
  FContour.Name := 'Custom';
  FBox.Repaint;
  if Assigned(FOnChange) then FOnChange(Self);
end;

procedure TFPContourEdit.BoxUp(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Single);
begin
  if not FDragging then Exit;
  FDragging := False;
  if FDragOff then
  begin
    FDragOff := False;
    DeleteSelected;
    Exit;
  end;
  Changed;
end;

procedure TFPContourEdit.DeleteSelected;
var
  I: Integer;
begin
  if (FSel <= 0) or (FSel >= High(FContour.Pts)) then Exit;
  for I := FSel to High(FContour.Pts) - 1 do FContour.Pts[I] := FContour.Pts[I + 1];
  SetLength(FContour.Pts, Length(FContour.Pts) - 1);
  FSel := -1;
  FContour.Name := 'Custom';
  Changed;
end;

procedure TFPContourEdit.DelClick(Sender: TObject);
begin
  DeleteSelected;
end;

procedure TFPContourEdit.PresetChange(Sender: TObject);
begin
  if FFilling then Exit;
  if (FPresets.ItemIndex < 0) or (FPresets.ItemIndex >= ContourPresetCount) then Exit;
  FContour := ContourPreset(FPresets.ItemIndex);
  FSel := -1;
  Changed;
end;

procedure TFPContourEdit.CornerChange(Sender: TObject);
begin
  if FFilling or (FSel < 0) or (FSel > High(FContour.Pts)) then Exit;
  FContour.Pts[FSel].Corner := FCorner.IsChecked;
  FContour.Name := 'Custom';
  Changed;
end;

procedure TFPContourEdit.SyncControls;
var
  I: Integer;
begin
  FFilling := True;
  try
    I := ContourPresetOf(FContour);
    if I < 0 then FPresets.ItemIndex := ContourPresetCount else FPresets.ItemIndex := I;
    FCorner.Enabled := (FSel >= 0) and (FSel <= High(FContour.Pts));
    FCorner.IsChecked := FCorner.Enabled and FContour.Pts[FSel].Corner;
    FDel.Enabled := (FSel > 0) and (FSel < High(FContour.Pts));
  finally
    FFilling := False;
  end;
end;

procedure TFPContourEdit.Changed;
begin
  SyncControls;
  FBox.Repaint;
  if Assigned(FOnChange) then FOnChange(Self);
end;

end.
