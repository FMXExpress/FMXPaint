unit FPGradEdit;

(*
  FMXPaint - a small gradient editor (ImgLayerFx.TFxGradient).

  The bar shows the gradient over a checkerboard; colour stops sit under
  it, opacity stops over it.
  - click a stop to select it, drag it along to move it, drag it well
    away from the bar (or press Delete) to remove it (two of a kind stay);
  - click beside the others to add a stop there (its colour / opacity is
    the gradient's at that place);
  - double-click a colour stop (or the swatch) to choose its colour;
  - the row below edits the selected stop: location and midpoint (the
    point between it and the stop before where their colours mix half
    and half), colour or opacity.
  OnChange fires after every change.
*)

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math, System.Math.Vectors,
  FMX.Types, FMX.Controls, FMX.Graphics, FMX.StdCtrls, FMX.Layouts, FMX.Objects,
  FMX.SpinBox, FMX.EditBox,
  ImgCore, ImgLayerFx;

type
  TFPGradientEdit = class(TLayout)
  private
    FGrad: TFxGradient;
    FMethod: string;
    FBox: TPaintBox;
    FSwatch: TRectangle;
    FLoc, FMid, FOpac: TSpinBox;
    FLblOpac, FLblColor: TLabel;
    FDel: TButton;
    FSelAlpha: Boolean;       (* the selection is an opacity stop *)
    FSel: Integer;
    FDragging, FDragOff: Boolean;
    FFilling: Boolean;
    FOnChange: TNotifyEvent;
    FBar: array[0..255] of TAlphaColor; (* the gradient along the bar *)
    function BarRect: TRectF;
    function LocToX(Loc: Integer): Single;
    function XToLoc(X: Single): Integer;
    procedure Rebuild;
    procedure BoxPaint(Sender: TObject; Canvas: TCanvas);
    procedure BoxDown(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Single);
    procedure BoxMove(Sender: TObject; Shift: TShiftState; X, Y: Single);
    procedure BoxUp(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Single);
    procedure BoxDbl(Sender: TObject);
    procedure SpinChange(Sender: TObject);
    procedure SwatchClick(Sender: TObject);
    procedure DelClick(Sender: TObject);
    procedure SyncRow;
    procedure Changed;
    procedure SortStops;
    procedure SetGradient(const G: TFxGradient);
    function HitStop(X, Y: Single; out IsAlpha: Boolean): Integer;
  public
    constructor Create(AOwner: TComponent); override;
    procedure DeleteSelected;
    property Gradient: TFxGradient read FGrad write SetGradient;
    property Method: string read FMethod write FMethod;
    property OnChange: TNotifyEvent read FOnChange write FOnChange;
  end;

(* a copy with its own stop arrays *)
function CopyGradient(const G: TFxGradient): TFxGradient;

implementation

uses
  FPBridge, FPDialogs;

const
  BarTop = 14;
  BarH = 24;
  Margin = 8;
  RowY = 62;
  Row2Y = 92;

function Argb(R, G, B: Integer; A: Integer = 255): TAlphaColor;
begin
  Result := (TAlphaColor(EnsureRange(A, 0, 255)) shl 24) or (TAlphaColor(EnsureRange(R, 0, 255)) shl 16) or
    (TAlphaColor(EnsureRange(G, 0, 255)) shl 8) or TAlphaColor(EnsureRange(B, 0, 255));
end;

function CopyGradient(const G: TFxGradient): TFxGradient;
begin
  Result := G;
  Result.Stops := Copy(G.Stops, 0, Length(G.Stops));
  Result.Alphas := Copy(G.Alphas, 0, Length(G.Alphas));
end;

constructor TFPGradientEdit.Create(AOwner: TComponent);
var
  L: TLabel;

  function Lbl(const T: string; X, Y, W: Single): TLabel;
  begin
    Result := TLabel.Create(Self);
    Result.Parent := Self;
    Result.SetBounds(X, Y + 2, W, 20);
    Result.Text := T;
  end;

  function Spin(X, Y, W, AMin, AMax: Single): TSpinBox;
  begin
    Result := TSpinBox.Create(Self);
    Result.Parent := Self;
    Result.SetBounds(X, Y, W, 24);
    Result.Min := AMin;
    Result.Max := AMax;
    Result.OnChange := SpinChange;
  end;

begin
  inherited Create(AOwner);
  FMethod := 'Gcls';
  FGrad := FxGradientDefault(MakePixel(0, 0, 0), MakePixel(255, 255, 255));
  FSel := 0;
  Width := 310;
  Height := 120;
  FBox := TPaintBox.Create(Self);
  FBox.Parent := Self;
  FBox.SetBounds(0, 0, Width, RowY - 4);
  FBox.HitTest := True;
  FBox.AutoCapture := True;
  FBox.OnPaint := BoxPaint;
  FBox.OnMouseDown := BoxDown;
  FBox.OnMouseMove := BoxMove;
  FBox.OnMouseUp := BoxUp;
  FBox.OnDblClick := BoxDbl;
  (* the selected stop: location, midpoint / colour or opacity *)
  L := Lbl('Location', 0, RowY, 58);
  L.TextSettings.WordWrap := False;
  FLoc := Spin(60, RowY, 80, 0, 100);
  Lbl('Mid', 150, RowY, 30);
  FMid := Spin(180, RowY, 80, 5, 95);
  FLblColor := Lbl('Colour', 0, Row2Y, 58);
  FSwatch := TRectangle.Create(Self);
  FSwatch.Parent := Self;
  FSwatch.SetBounds(60, Row2Y + 1, 40, 22);
  FSwatch.Stroke.Color := TAlphaColors.Gray;
  FSwatch.HitTest := True;
  FSwatch.Cursor := crHandPoint;
  FSwatch.OnClick := SwatchClick;
  FLblOpac := Lbl('Opacity', 0, Row2Y, 58);
  FOpac := Spin(60, Row2Y, 80, 0, 100);
  FDel := TButton.Create(Self);
  FDel.Parent := Self;
  FDel.SetBounds(180, Row2Y, 80, 24);
  FDel.Text := 'Delete Stop';
  FDel.OnClick := DelClick;
  Rebuild;
  SyncRow;
end;

function TFPGradientEdit.BarRect: TRectF;
begin
  Result := RectF(Margin, BarTop, FBox.Width - Margin, BarTop + BarH);
end;

function TFPGradientEdit.LocToX(Loc: Integer): Single;
var
  R: TRectF;
begin
  R := BarRect;
  Result := R.Left + Loc / 4096 * R.Width;
end;

function TFPGradientEdit.XToLoc(X: Single): Integer;
var
  R: TRectF;
begin
  R := BarRect;
  Result := EnsureRange(Round((X - R.Left) / Max(R.Width, 1) * 4096), 0, 4096);
end;

procedure TFPGradientEdit.Rebuild;
var
  T: TFxSingleArray;
  I: Integer;
begin
  FxGradientTable(FGrad, FMethod, 255, T);
  for I := 0 to 255 do
    FBar[I] := Argb(Round(T[I * 4] * 255), Round(T[I * 4 + 1] * 255), Round(T[I * 4 + 2] * 255),
      Round(T[I * 4 + 3] * 255));
  FBox.Repaint;
end;

procedure TFPGradientEdit.SetGradient(const G: TFxGradient);
begin
  FGrad := CopyGradient(G);
  if Length(FGrad.Stops) = 0 then FGrad.Stops := FxGradientDefault(MakePixel(0, 0, 0), MakePixel(255, 255, 255)).Stops;
  if Length(FGrad.Alphas) = 0 then FGrad.Alphas := FxGradientDefault(MakePixel(0, 0, 0), MakePixel(255, 255, 255)).Alphas;
  FSel := EnsureRange(FSel, 0, High(FGrad.Stops));
  FSelAlpha := False;
  Rebuild;
  SyncRow;
end;

procedure TFPGradientEdit.BoxPaint(Sender: TObject; Canvas: TCanvas);
var
  R: TRectF;
  X, Y: Single;
  I: Integer;
  P: TPolygon;
  Sel: Boolean;
  C: TPixel;
begin
  R := BarRect;
  Canvas.Fill.Kind := TBrushKind.Solid;
  (* checkerboard *)
  Y := R.Top;
  while Y < R.Bottom do
  begin
    X := R.Left;
    while X < R.Right do
    begin
      if (Round((X - R.Left) / 6) + Round((Y - R.Top) / 6)) mod 2 = 0 then Canvas.Fill.Color := $FFFFFFFF
      else Canvas.Fill.Color := $FFC8C8C8;
      Canvas.FillRect(RectF(X, Y, Min(X + 6, R.Right), Min(Y + 6, R.Bottom)), 0, 0, [], 1);
      X := X + 6;
    end;
    Y := Y + 6;
  end;
  (* the gradient, a column at a time *)
  X := R.Left;
  while X < R.Right do
  begin
    Canvas.Fill.Color := FBar[EnsureRange(Round((X - R.Left) / Max(R.Width, 1) * 255), 0, 255)];
    Canvas.FillRect(RectF(X, R.Top, Min(X + 1, R.Right), R.Bottom), 0, 0, [], 1);
    X := X + 1;
  end;
  Canvas.Stroke.Kind := TBrushKind.Solid;
  Canvas.Stroke.Color := TAlphaColors.Gray;
  Canvas.Stroke.Thickness := 1;
  Canvas.DrawRect(R, 0, 0, [], 1);
  (* opacity stops over the bar *)
  for I := 0 to High(FGrad.Alphas) do
  begin
    if FDragOff and FSelAlpha and (I = FSel) then Continue;
    X := LocToX(FGrad.Alphas[I].Loc);
    SetLength(P, 3);
    P[0] := PointF(X, BarTop - 1);
    P[1] := PointF(X - 6, BarTop - 12);
    P[2] := PointF(X + 6, BarTop - 12);
    Sel := FSelAlpha and (I = FSel);
    C.R := Round(255 - FGrad.Alphas[I].Opacity * 2.55);
    Canvas.Fill.Color := Argb(C.R, C.R, C.R);
    Canvas.FillPolygon(P, 1);
    if Sel then Canvas.Stroke.Color := TAlphaColors.Red else Canvas.Stroke.Color := TAlphaColors.Black;
    Canvas.DrawPolygon(P, 1);
  end;
  (* colour stops under it *)
  for I := 0 to High(FGrad.Stops) do
  begin
    if FDragOff and not FSelAlpha and (I = FSel) then Continue;
    X := LocToX(FGrad.Stops[I].Loc);
    SetLength(P, 3);
    P[0] := PointF(X, R.Bottom + 1);
    P[1] := PointF(X - 6, R.Bottom + 12);
    P[2] := PointF(X + 6, R.Bottom + 12);
    Sel := (not FSelAlpha) and (I = FSel);
    Canvas.Fill.Color := PixelToAlphaColor(FGrad.Stops[I].Color) or $FF000000;
    Canvas.FillPolygon(P, 1);
    if Sel then Canvas.Stroke.Color := TAlphaColors.Red else Canvas.Stroke.Color := TAlphaColors.Black;
    Canvas.DrawPolygon(P, 1);
  end;
end;

function TFPGradientEdit.HitStop(X, Y: Single; out IsAlpha: Boolean): Integer;
var
  I: Integer;
  Best: Single;
  R: TRectF;
begin
  Result := -1;
  R := BarRect;
  IsAlpha := Y < R.Top + R.Height / 2;
  Best := 7;
  if IsAlpha then
  begin
    for I := 0 to High(FGrad.Alphas) do
      if Abs(LocToX(FGrad.Alphas[I].Loc) - X) < Best then
      begin
        Best := Abs(LocToX(FGrad.Alphas[I].Loc) - X);
        Result := I;
      end;
  end
  else
    for I := 0 to High(FGrad.Stops) do
      if Abs(LocToX(FGrad.Stops[I].Loc) - X) < Best then
      begin
        Best := Abs(LocToX(FGrad.Stops[I].Loc) - X);
        Result := I;
      end;
end;

procedure TFPGradientEdit.BoxDown(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Single);
var
  I, N, Loc: Integer;
  IsAlpha: Boolean;
  R, G, B, A: Double;
  Z: Double;
begin
  I := HitStop(X, Y, IsAlpha);
  (* a click inside the bar itself only selects *)
  if (I < 0) and (Y > BarTop + 4) and (Y < BarTop + BarH - 4) then Exit;
  if I < 0 then
  begin
    (* a new stop, with the gradient's colour / opacity there *)
    Loc := XToLoc(X);
    Z := Loc / 4096;
    FxGradientAt(FGrad, FMethod, Z, R, G, B, A);
    if IsAlpha then
    begin
      N := Length(FGrad.Alphas);
      SetLength(FGrad.Alphas, N + 1);
      FGrad.Alphas[N].Loc := Loc;
      FGrad.Alphas[N].Mid := 50;
      FGrad.Alphas[N].Opacity := Round(A * 100);
    end
    else
    begin
      N := Length(FGrad.Stops);
      SetLength(FGrad.Stops, N + 1);
      FGrad.Stops[N].Loc := Loc;
      FGrad.Stops[N].Mid := 50;
      FGrad.Stops[N].Color := MakePixel(Round(R * 255), Round(G * 255), Round(B * 255));
    end;
    FSelAlpha := IsAlpha;
    FSel := N;
    SortStops;
    FGrad.Name := 'Custom';
    Changed;
  end
  else
  begin
    FSelAlpha := IsAlpha;
    FSel := I;
    SyncRow;
    FBox.Repaint;
  end;
  FDragging := True;
  FDragOff := False;
end;

procedure TFPGradientEdit.BoxMove(Sender: TObject; Shift: TShiftState; X, Y: Single);
var
  Off: Boolean;
  N: Integer;
begin
  if not FDragging then Exit;
  if FSelAlpha then N := Length(FGrad.Alphas) else N := Length(FGrad.Stops);
  Off := (N > 2) and ((Y < -20) or (Y > FBox.Height + 20));
  if Off <> FDragOff then
  begin
    FDragOff := Off;
    FBox.Repaint;
  end;
  if Off then Exit;
  if FSelAlpha then FGrad.Alphas[FSel].Loc := XToLoc(X) else FGrad.Stops[FSel].Loc := XToLoc(X);
  FGrad.Name := 'Custom';
  Rebuild;
  SyncRow;
  if Assigned(FOnChange) then FOnChange(Self);
end;

procedure TFPGradientEdit.BoxUp(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Single);
begin
  if not FDragging then Exit;
  FDragging := False;
  if FDragOff then
  begin
    FDragOff := False;
    DeleteSelected;
    Exit;
  end;
  SortStops;
  Changed;
end;

procedure TFPGradientEdit.BoxDbl(Sender: TObject);
begin
  if not FSelAlpha then SwatchClick(nil);
end;

procedure TFPGradientEdit.SortStops;
var
  I, J: Integer;
  S: TFxGradStop;
  A: TFxGradAlpha;
begin
  for I := 1 to High(FGrad.Stops) do
  begin
    J := I;
    while (J > 0) and (FGrad.Stops[J - 1].Loc > FGrad.Stops[J].Loc) do
    begin
      S := FGrad.Stops[J - 1];
      FGrad.Stops[J - 1] := FGrad.Stops[J];
      FGrad.Stops[J] := S;
      if not FSelAlpha then
      begin
        if FSel = J then FSel := J - 1
        else if FSel = J - 1 then FSel := J;
      end;
      Dec(J);
    end;
  end;
  for I := 1 to High(FGrad.Alphas) do
  begin
    J := I;
    while (J > 0) and (FGrad.Alphas[J - 1].Loc > FGrad.Alphas[J].Loc) do
    begin
      A := FGrad.Alphas[J - 1];
      FGrad.Alphas[J - 1] := FGrad.Alphas[J];
      FGrad.Alphas[J] := A;
      if FSelAlpha then
      begin
        if FSel = J then FSel := J - 1
        else if FSel = J - 1 then FSel := J;
      end;
      Dec(J);
    end;
  end;
end;

procedure TFPGradientEdit.DeleteSelected;
var
  I: Integer;
begin
  if FSelAlpha then
  begin
    if Length(FGrad.Alphas) <= 2 then Exit;
    for I := FSel to High(FGrad.Alphas) - 1 do FGrad.Alphas[I] := FGrad.Alphas[I + 1];
    SetLength(FGrad.Alphas, Length(FGrad.Alphas) - 1);
    FSel := EnsureRange(FSel, 0, High(FGrad.Alphas));
  end
  else
  begin
    if Length(FGrad.Stops) <= 2 then Exit;
    for I := FSel to High(FGrad.Stops) - 1 do FGrad.Stops[I] := FGrad.Stops[I + 1];
    SetLength(FGrad.Stops, Length(FGrad.Stops) - 1);
    FSel := EnsureRange(FSel, 0, High(FGrad.Stops));
  end;
  FGrad.Name := 'Custom';
  Changed;
end;

procedure TFPGradientEdit.DelClick(Sender: TObject);
begin
  DeleteSelected;
end;

procedure TFPGradientEdit.SyncRow;
begin
  FFilling := True;
  try
    FLblColor.Visible := not FSelAlpha;
    FSwatch.Visible := not FSelAlpha;
    FLblOpac.Visible := FSelAlpha;
    FOpac.Visible := FSelAlpha;
    if FSelAlpha and (FSel <= High(FGrad.Alphas)) then
    begin
      FLoc.Value := Round(FGrad.Alphas[FSel].Loc / 40.96);
      FMid.Value := FGrad.Alphas[FSel].Mid;
      FOpac.Value := Round(FGrad.Alphas[FSel].Opacity);
    end
    else if not FSelAlpha and (FSel <= High(FGrad.Stops)) then
    begin
      FLoc.Value := Round(FGrad.Stops[FSel].Loc / 40.96);
      FMid.Value := FGrad.Stops[FSel].Mid;
      FSwatch.Fill.Color := PixelToAlphaColor(FGrad.Stops[FSel].Color) or $FF000000;
    end;
    if FSelAlpha then FDel.Enabled := Length(FGrad.Alphas) > 2 else FDel.Enabled := Length(FGrad.Stops) > 2;
  finally
    FFilling := False;
  end;
end;

procedure TFPGradientEdit.SpinChange(Sender: TObject);
begin
  if FFilling then Exit;
  if FSelAlpha then
  begin
    if FSel > High(FGrad.Alphas) then Exit;
    FGrad.Alphas[FSel].Loc := EnsureRange(Round(FLoc.Value * 40.96), 0, 4096);
    FGrad.Alphas[FSel].Mid := EnsureRange(Round(FMid.Value), 5, 95);
    FGrad.Alphas[FSel].Opacity := EnsureRange(FOpac.Value, 0, 100);
  end
  else
  begin
    if FSel > High(FGrad.Stops) then Exit;
    FGrad.Stops[FSel].Loc := EnsureRange(Round(FLoc.Value * 40.96), 0, 4096);
    FGrad.Stops[FSel].Mid := EnsureRange(Round(FMid.Value), 5, 95);
  end;
  FGrad.Name := 'Custom';
  SortStops;
  Changed;
end;

procedure TFPGradientEdit.SwatchClick(Sender: TObject);
var
  C: TPixel;
begin
  if FSelAlpha or (FSel > High(FGrad.Stops)) then Exit;
  C := FGrad.Stops[FSel].Color;
  if not DlgPickColor(C, 'Gradient Stop') then Exit;
  C.A := 255;
  FGrad.Stops[FSel].Color := C;
  FGrad.Name := 'Custom';
  FGrad.Noise := False;
  Changed;
end;

procedure TFPGradientEdit.Changed;
begin
  Rebuild;
  SyncRow;
  if Assigned(FOnChange) then FOnChange(Self);
end;

end.
