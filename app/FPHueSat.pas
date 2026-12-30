unit FPHueSat;

(*
  FMXPaint - the Hue/Saturation dialog of the adjustment layers (huesat).

  Edit: Master or one colour range (Reds, Yellows, Greens, Cyans, Blues,
  Magentas), each with its own hue, saturation and lightness; Colorize
  gives every pixel one hue and saturation (the ranges are not used then).
  The colour bar shows the hues before (top) and after (bottom) the
  adjustment; for a range, its four sliders sit between the bars: the
  inner pair (squares) marks where the range acts fully, the outer pair
  (triangles) where its fall-off ends. Drag a slider, or drag between the
  inner pair to move the whole range; the four boxes below take the
  values in degrees as well. The engine is ImgHueSat.

  EditHueSat works on a copy of the parameters and calls Live with every
  change (after a short pause) so the canvas shows the result; the caller
  resets the layer afterwards and applies the returned parameters.
*)

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  System.TypInfo, System.Math.Vectors,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.StdCtrls, FMX.ListBox,
  FMX.Layouts, FMX.SpinBox, FMX.EditBox, FMX.Objects,
  ImgCore, ImgAdjust, ImgHueSat, FPBridge, FPDialogs;

type
  THueSatPreviewProc = procedure(const P: TAdjustParams) of object;

(* the dialog; False when cancelled *)
function EditHueSat(var P: TAdjustParams; Live: THueSatPreviewProc): Boolean;

implementation

const
  EditNames: array[0..HsRangeCount] of string = ('Master', 'Reds', 'Yellows', 'Greens',
    'Cyans', 'Blues', 'Magentas');
  SliderNames: array[0..3] of string = ('Begin ramp', 'Begin', 'End', 'End ramp');
  (* the colour bar: one pixel per degree *)
  BarL = 16;
  BarW = 360;
  BarTopY = 4;
  BarH = 14;
  HandleY = 20;
  HandleH = 12;
  BotY = 34;
  BoxH = 52;

type
  THueSatDlg = class(TFPDialog)
  private
    FP: TAdjustParams;
    FLive: THueSatPreviewProc;
    FUpdating: Boolean;
    FEdit: TComboBox;
    FColorize: TCheckBox;
    FLbl: array[0..2] of TLabel;
    FTrack: array[0..2] of TTrackBar;
    FSpin: array[0..2] of TSpinBox;
    FBox: TPaintBox;
    FRangeLbl: TLabel;
    FRangeSpin: array[0..3] of TSpinBox;
    FRangeCap: array[0..3] of TLabel;
    FInfo: TLabel;
    FPreview: TCheckBox;
    FTimer: TTimer;
    FDrag: Integer;        (* -1 none, 0..3 one slider, 4 the whole range *)
    FDragDeg: Integer;
    FDragStart: THsRange;
    FDragBar: Integer;     (* the bar's start while dragging *)
    function RangeIndex: Integer;
    function BarStart: Integer;
    function DegToX(D: Double): Single;
    function XToDeg(X: Single): Integer;
    procedure BuildRows;
    function RowValue(I: Integer): Integer;
    procedure SetRowValue(I, V: Integer);
    procedure SetSliders(const R: THsRange);
    procedure Changed;
    procedure TrackChange(Sender: TObject);
    procedure SpinChange(Sender: TObject);
    procedure RangeSpinChange(Sender: TObject);
    procedure EditChange(Sender: TObject);
    procedure ColorizeChange(Sender: TObject);
    procedure PreviewChange(Sender: TObject);
    procedure ResetClick(Sender: TObject);
    procedure TimerTick(Sender: TObject);
    procedure BoxPaint(Sender: TObject; Canvas: TCanvas);
    procedure BoxDown(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Single);
    procedure BoxMove(Sender: TObject; Shift: TShiftState; X, Y: Single);
    procedure BoxUp(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Single);
  public
    constructor CreateFor(const P: TAdjustParams; ALive: THueSatPreviewProc);
    property Params: TAdjustParams read FP;
  end;

constructor THueSatDlg.CreateFor(const P: TAdjustParams; ALive: THueSatPreviewProc);
var
  I: Integer;
  Y: Single;
  B: TButton;
begin
  inherited CreateDlg('Hue/Saturation (adjustment layer)', 520, 430);
  FP := AdjustParamsCopy(P);
  FLive := ALive;
  FDrag := -1;
  AddLabel('Edit:', 16, 15, 110);
  FEdit := AddCombo(130, 14, 160, EditNames, 0);
  FEdit.OnChange := EditChange;
  FColorize := AddCheck('Colorize', 320, 14, FP.HueSatX.Colorize, 120);
  FColorize.OnChange := ColorizeChange;
  Y := 52;
  for I := 0 to 2 do
  begin
    FLbl[I] := AddLabel('', 16, Y + 1, 110);
    FTrack[I] := AddTrack(130, Y, 260, -100, 100, 0);
    FTrack[I].Tag := I;
    FTrack[I].OnChange := TrackChange;
    FSpin[I] := AddSpin(402, Y, 90, -100, 100, 0);
    FSpin[I].Tag := I;
    FSpin[I].OnChange := SpinChange;
    Y := Y + 34;
  end;
  FBox := TPaintBox.Create(Self);
  FBox.Parent := Self;
  FBox.SetBounds(130 - BarL, Y + 4, BarW + 2 * BarL, BoxH);
  FBox.AutoCapture := True;
  FBox.HitTest := True;
  FBox.OnPaint := BoxPaint;
  FBox.OnMouseDown := BoxDown;
  FBox.OnMouseMove := BoxMove;
  FBox.OnMouseUp := BoxUp;
  Y := Y + BoxH + 14;
  FRangeLbl := AddLabel('Range (degrees):', 16, Y + 21, 110);
  for I := 0 to 3 do
  begin
    FRangeCap[I] := AddLabel(SliderNames[I], 130 + I * 92, Y, 88);
    FRangeSpin[I] := AddSpin(130 + I * 92, Y + 18, 84, 0, 359, 0);
    FRangeSpin[I].Tag := I;
    FRangeSpin[I].OnChange := RangeSpinChange;
  end;
  FInfo := AddLabel('', 16, Y + 56, 488);
  FInfo.WordWrap := True;
  FInfo.Height := 40;
  FPreview := AddCheck('Preview', 16, ClientHeight - 36, True, 90);
  FPreview.OnChange := PreviewChange;
  B := AddButton('Reset', 110, ClientHeight - 40, 80);
  B.OnClick := ResetClick;
  AddOkCancel;
  FTimer := TTimer.Create(Self);
  FTimer.Interval := 40;
  FTimer.Enabled := False;
  FTimer.OnTimer := TimerTick;
  BuildRows;
end;

(* 0 = master, 1..6 = a range; colorize: master *)
function THueSatDlg.RangeIndex: Integer;
begin
  if FP.HueSatX.Colorize then Result := 0 else Result := Max(0, FEdit.ItemIndex);
end;

(* the hue at the bar's left end: the edited range in the middle *)
function THueSatDlg.BarStart: Integer;
var
  R: THsRange;
  K: Integer;
begin
  if FDrag >= 0 then Exit(FDragBar);
  K := RangeIndex;
  if K = 0 then Exit(180); (* cyan .. red .. cyan *)
  R := FP.HueSatX.Ranges[K - 1];
  Result := (R.B + (((R.C - R.B) mod 360 + 360) mod 360) div 2 + 180) mod 360;
end;

function THueSatDlg.DegToX(D: Double): Single;
var
  V: Double;
begin
  V := D - BarStart;
  V := V - 360 * Floor(V / 360);
  Result := BarL + V;
end;

function THueSatDlg.XToDeg(X: Single): Integer;
begin
  Result := ((Round(X - BarL) + BarStart) mod 360 + 360) mod 360;
end;

procedure THueSatDlg.BuildRows;
var
  I, K: Integer;
  Colz: Boolean;
  R: THsRange;
begin
  FUpdating := True;
  try
    Colz := FP.HueSatX.Colorize;
    FColorize.IsChecked := Colz;
    FEdit.Enabled := not Colz;
    if Colz then FEdit.ItemIndex := 0;
    FLbl[0].Text := 'Hue';
    FLbl[1].Text := 'Saturation';
    FLbl[2].Text := 'Lightness';
    for I := 0 to 2 do
    begin
      if Colz and (I = 0) then
      begin
        FTrack[I].Min := 0; FTrack[I].Max := 359;
        FSpin[I].Min := 0; FSpin[I].Max := 359;
      end
      else if Colz and (I = 1) then
      begin
        FTrack[I].Min := 0; FTrack[I].Max := 100;
        FSpin[I].Min := 0; FSpin[I].Max := 100;
      end
      else if I = 0 then
      begin
        FTrack[I].Min := -180; FTrack[I].Max := 180;
        FSpin[I].Min := -180; FSpin[I].Max := 180;
      end
      else
      begin
        FTrack[I].Min := -100; FTrack[I].Max := 100;
        FSpin[I].Min := -100; FSpin[I].Max := 100;
      end;
      FTrack[I].Value := RowValue(I);
      FSpin[I].Value := RowValue(I);
    end;
    K := RangeIndex;
    FRangeLbl.Visible := K > 0;
    for I := 0 to 3 do
    begin
      FRangeCap[I].Visible := K > 0;
      FRangeSpin[I].Visible := K > 0;
    end;
    if K > 0 then
    begin
      R := FP.HueSatX.Ranges[K - 1];
      FRangeSpin[0].Value := R.A;
      FRangeSpin[1].Value := R.B;
      FRangeSpin[2].Value := R.C;
      FRangeSpin[3].Value := R.D;
      FInfo.Text := 'Drag a slider between the bars, or between the squares to move the range. ' +
        'Squares: full effect; triangles: where the fall-off ends.';
    end
    else if Colz then
      FInfo.Text := 'Colorize: every pixel takes this hue and saturation; its lightness is kept.'
    else
      FInfo.Text := 'Master: every colour. Choose a colour under Edit to change only that range.';
  finally
    FUpdating := False;
  end;
  FBox.Repaint;
end;

function THueSatDlg.RowValue(I: Integer): Integer;
var
  K: Integer;
begin
  K := RangeIndex;
  if FP.HueSatX.Colorize then
    case I of
      0: Result := FP.HueSatX.ColHue;
      1: Result := FP.HueSatX.ColSat;
    else
      Result := FP.HueSatX.ColLight;
    end
  else if K = 0 then
    case I of
      0: Result := FP.Hue;
      1: Result := FP.Saturation;
    else
      Result := FP.Lightness;
    end
  else
    case I of
      0: Result := FP.HueSatX.Ranges[K - 1].Hue;
      1: Result := FP.HueSatX.Ranges[K - 1].Sat;
    else
      Result := FP.HueSatX.Ranges[K - 1].Light;
    end;
end;

procedure THueSatDlg.SetRowValue(I, V: Integer);
var
  K: Integer;
begin
  K := RangeIndex;
  if FP.HueSatX.Colorize then
    case I of
      0: FP.HueSatX.ColHue := EnsureRange(V, 0, 359);
      1: FP.HueSatX.ColSat := EnsureRange(V, 0, 100);
    else
      FP.HueSatX.ColLight := EnsureRange(V, -100, 100);
    end
  else if K = 0 then
    case I of
      0: FP.Hue := EnsureRange(V, -180, 180);
      1: FP.Saturation := EnsureRange(V, -100, 100);
    else
      FP.Lightness := EnsureRange(V, -100, 100);
    end
  else
    case I of
      0: FP.HueSatX.Ranges[K - 1].Hue := EnsureRange(V, -180, 180);
      1: FP.HueSatX.Ranges[K - 1].Sat := EnsureRange(V, -100, 100);
    else
      FP.HueSatX.Ranges[K - 1].Light := EnsureRange(V, -100, 100);
    end;
end;

(* new sliders for the edited range, when they are in order *)
procedure THueSatDlg.SetSliders(const R: THsRange);
var
  K: Integer;
begin
  K := RangeIndex;
  if K = 0 then Exit;
  if not HsRangeSlidersValid(R.A, R.B, R.C, R.D) then Exit;
  FP.HueSatX.Ranges[K - 1].A := R.A;
  FP.HueSatX.Ranges[K - 1].B := R.B;
  FP.HueSatX.Ranges[K - 1].C := R.C;
  FP.HueSatX.Ranges[K - 1].D := R.D;
  FUpdating := True;
  try
    FRangeSpin[0].Value := R.A;
    FRangeSpin[1].Value := R.B;
    FRangeSpin[2].Value := R.C;
    FRangeSpin[3].Value := R.D;
  finally
    FUpdating := False;
  end;
  FBox.Repaint;
  Changed;
end;

procedure THueSatDlg.Changed;
begin
  FTimer.Enabled := False;
  FTimer.Enabled := True;
  FBox.Repaint;
end;

procedure THueSatDlg.TimerTick(Sender: TObject);
var
  P: TAdjustParams;
begin
  FTimer.Enabled := False;
  if not Assigned(FLive) then Exit;
  if FPreview.IsChecked then FLive(FP)
  else
  begin
    (* preview off: show the picture without this adjustment *)
    P := AdjustParamsCopy(FP);
    P.Kind := akFilter;
    P.FilterName := '';
    FLive(P);
  end;
end;

procedure THueSatDlg.TrackChange(Sender: TObject);
var
  I: Integer;
begin
  if FUpdating then Exit;
  I := TTrackBar(Sender).Tag;
  SetRowValue(I, Round(TTrackBar(Sender).Value));
  FUpdating := True;
  try
    FSpin[I].Value := RowValue(I);
  finally
    FUpdating := False;
  end;
  Changed;
end;

procedure THueSatDlg.SpinChange(Sender: TObject);
var
  I: Integer;
begin
  if FUpdating then Exit;
  I := TSpinBox(Sender).Tag;
  SetRowValue(I, Round(TSpinBox(Sender).Value));
  FUpdating := True;
  try
    FTrack[I].Value := RowValue(I);
  finally
    FUpdating := False;
  end;
  Changed;
end;

procedure THueSatDlg.RangeSpinChange(Sender: TObject);
var
  K: Integer;
  R: THsRange;
begin
  if FUpdating then Exit;
  K := RangeIndex;
  if K = 0 then Exit;
  R := FP.HueSatX.Ranges[K - 1];
  case TSpinBox(Sender).Tag of
    0: R.A := Round(TSpinBox(Sender).Value);
    1: R.B := Round(TSpinBox(Sender).Value);
    2: R.C := Round(TSpinBox(Sender).Value);
  else
    R.D := Round(TSpinBox(Sender).Value);
  end;
  if HsRangeSlidersValid(R.A, R.B, R.C, R.D) then SetSliders(R)
  else
  begin
    (* out of order: back to the stored value *)
    FUpdating := True;
    try
      R := FP.HueSatX.Ranges[K - 1];
      case TSpinBox(Sender).Tag of
        0: TSpinBox(Sender).Value := R.A;
        1: TSpinBox(Sender).Value := R.B;
        2: TSpinBox(Sender).Value := R.C;
      else
        TSpinBox(Sender).Value := R.D;
      end;
    finally
      FUpdating := False;
    end;
  end;
end;

procedure THueSatDlg.EditChange(Sender: TObject);
begin
  if FUpdating then Exit;
  BuildRows;
end;

procedure THueSatDlg.ColorizeChange(Sender: TObject);
begin
  if FUpdating then Exit;
  FP.HueSatX.Colorize := FColorize.IsChecked;
  BuildRows;
  Changed;
end;

procedure THueSatDlg.PreviewChange(Sender: TObject);
begin
  Changed;
end;

procedure THueSatDlg.ResetClick(Sender: TObject);
begin
  FP := AdjustDefaults(akHueSat);
  BuildRows;
  Changed;
end;

procedure THueSatDlg.BoxPaint(Sender: TObject; Canvas: TCanvas);
var
  I, K, Start: Integer;
  H: Double;
  C: TPixel;
  R: THsRange;
  X: array[0..3] of Single;
  Px: TPointF;
  Tri: TPolygon;
begin
  Start := BarStart;
  Canvas.Fill.Kind := TBrushKind.Solid;
  for I := 0 to BarW - 1 do
  begin
    H := Start + I;
    C := HsHueColor(H);
    Canvas.Fill.Color := PixelToAlphaColor(C);
    Canvas.FillRect(RectF(BarL + I, BarTopY, BarL + I + 1.4, BarTopY + BarH), 0, 0, [], 1);
    C := HueSatPixel(C, FP.Hue, FP.Saturation, FP.Lightness, FP.HueSatX);
    Canvas.Fill.Color := PixelToAlphaColor(C);
    Canvas.FillRect(RectF(BarL + I, BotY, BarL + I + 1.4, BotY + BarH), 0, 0, [], 1);
  end;
  Canvas.Stroke.Kind := TBrushKind.Solid;
  Canvas.Stroke.Color := TAlphaColors.Gray;
  Canvas.Stroke.Thickness := 1;
  Canvas.DrawRect(RectF(BarL - 0.5, BarTopY - 0.5, BarL + BarW + 0.5, BarTopY + BarH + 0.5), 0, 0, [], 1);
  Canvas.DrawRect(RectF(BarL - 0.5, BotY - 0.5, BarL + BarW + 0.5, BotY + BarH + 0.5), 0, 0, [], 1);
  K := RangeIndex;
  if K = 0 then Exit;
  R := FP.HueSatX.Ranges[K - 1];
  X[0] := DegToX(R.A);
  X[1] := DegToX(R.B);
  X[2] := DegToX(R.C);
  X[3] := DegToX(R.D);
  (* the range: a grey band where it acts fully, lighter on the fall-off *)
  Canvas.Fill.Color := $FF808080;
  if X[1] <= X[2] then
    Canvas.FillRect(RectF(X[1], HandleY + 4, X[2], HandleY + 8), 0, 0, [], 1)
  else
  begin
    Canvas.FillRect(RectF(BarL, HandleY + 4, X[2], HandleY + 8), 0, 0, [], 1);
    Canvas.FillRect(RectF(X[1], HandleY + 4, BarL + BarW, HandleY + 8), 0, 0, [], 1);
  end;
  Canvas.Fill.Color := $FFC0C0C0;
  if X[0] <= X[1] then Canvas.FillRect(RectF(X[0], HandleY + 5, X[1], HandleY + 7), 0, 0, [], 1);
  if X[2] <= X[3] then Canvas.FillRect(RectF(X[2], HandleY + 5, X[3], HandleY + 7), 0, 0, [], 1);
  Canvas.Fill.Color := $FF303030;
  for I := 1 to 2 do
    Canvas.FillRect(RectF(X[I] - 3, HandleY + 1, X[I] + 3, HandleY + HandleH - 1), 0, 0, [], 1);
  for I := 0 to 3 do
    if I in [0, 3] then
    begin
      SetLength(Tri, 3);
      Px := PointF(X[I], HandleY);
      Tri[0] := PointF(Px.X, Px.Y + 1);
      Tri[1] := PointF(Px.X - 5, Px.Y + HandleH - 1);
      Tri[2] := PointF(Px.X + 5, Px.Y + HandleH - 1);
      Canvas.FillPolygon(Tri, 1);
    end;
end;

procedure THueSatDlg.BoxDown(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Single);
var
  K, I: Integer;
  R: THsRange;
  Hx: array[0..3] of Single;
  Best: Single;
  D: Integer;
begin
  FDrag := -1;
  K := RangeIndex;
  if K = 0 then Exit;
  FDragBar := BarStart;
  R := FP.HueSatX.Ranges[K - 1];
  Hx[0] := DegToX(R.A);
  Hx[1] := DegToX(R.B);
  Hx[2] := DegToX(R.C);
  Hx[3] := DegToX(R.D);
  Best := 7;
  for I := 0 to 3 do
    if Abs(Hx[I] - X) < Best then
    begin
      Best := Abs(Hx[I] - X);
      FDrag := I;
    end;
  D := XToDeg(X);
  if (FDrag < 0) and (HsRangeWeight(R, D) >= 1) then FDrag := 4;
  FDragDeg := D;
  FDragStart := R;
end;

procedure THueSatDlg.BoxMove(Sender: TObject; Shift: TShiftState; X, Y: Single);
var
  R: THsRange;
  D, Delta: Integer;
begin
  if (FDrag < 0) or (RangeIndex = 0) then Exit;
  X := EnsureRange(X, BarL, BarL + BarW - 1);
  D := XToDeg(X);
  R := FDragStart;
  case FDrag of
    0: R.A := D;
    1: R.B := D;
    2: R.C := D;
    3: R.D := D;
  else
    begin
      Delta := D - FDragDeg;
      R.A := ((R.A + Delta) mod 360 + 360) mod 360;
      R.B := ((R.B + Delta) mod 360 + 360) mod 360;
      R.C := ((R.C + Delta) mod 360 + 360) mod 360;
      R.D := ((R.D + Delta) mod 360 + 360) mod 360;
    end;
  end;
  SetSliders(R);
end;

procedure THueSatDlg.BoxUp(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Single);
begin
  if FDrag >= 0 then
  begin
    FDrag := -1;
    (* the bar is centred on the range again *)
    BuildRows;
  end;
end;

function EditHueSat(var P: TAdjustParams; Live: THueSatPreviewProc): Boolean;
var
  Dlg: THueSatDlg;
begin
  Dlg := THueSatDlg.CreateFor(P, Live);
  try
    Result := Dlg.Execute;
    Dlg.FTimer.Enabled := False;
    if Result then P := Dlg.Params;
  finally
    Dlg.Free;
  end;
end;

end.
