unit FPGradMap;

(*
  FMXPaint - the gradient editor of the Gradient Map adjustment layer
  (adjmore). The engine is ImgGradMap.

  Solid gradients: the bar shows the gradient; the markers under it are
  its colour stops (the selected one filled), the diamond between the
  selected stop and the next is their midpoint. Click under the bar to add
  a stop (it takes the colour the gradient has there), drag a stop to move
  it, drag it down off the bar (or press Delete) to remove it, double-click
  it (or press Colour...) to change its colour; drag the diamond to move
  the midpoint (Photoshop keeps it on the right-hand stop). The boxes take
  location and midpoint in % as well.
  Interpolation: Classic, Perceptual, Linear or Smooth, and Smoothness.
  Opacity stops are kept for the file but a gradient map does not use them.

  Noise gradients: roughness, colour model, the channel ranges, Restrict
  colours, Add transparency (kept for the file) and the seed (Randomize).

  Reverse and Dither apply to both. EditGradientMap works on a copy of the
  parameters and calls Live with every change (after a short pause).
*)

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  System.Math.Vectors, System.TypInfo,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.StdCtrls, FMX.ListBox,
  FMX.Layouts, FMX.SpinBox, FMX.EditBox, FMX.Objects, FMX.Edit,
  ImgCore, ImgAdjust, ImgGradMap, FPBridge, FPDialogs;

type
  TGradMapPreviewProc = procedure(const P: TAdjustParams) of object;

(* the dialog; False when cancelled *)
function EditGradientMap(var P: TAdjustParams; Live: TGradMapPreviewProc): Boolean;

implementation

const
  BarL = 14;
  BarW = 460;
  BarTop = 6;
  BarH = 34;
  StopTop = BarTop + BarH + 2;
  StopH = 14;
  BoxH = StopTop + StopH + 18;
  MethodItems: array[0..3] of string = ('Classic', 'Perceptual', 'Linear', 'Smooth');
  MethodIds: array[0..3] of string = (GmMethodClassic, GmMethodPerceptual, GmMethodLinear,
    GmMethodSmooth);
  ModelItems: array[0..2] of string = ('RGB', 'HSB', 'Lab');
  ModelIds: array[0..2] of Integer = (GmModelRGB, GmModelHSB, GmModelLab);
  RangeNames: array[0..2, 0..2] of string = (('R', 'G', 'B'), ('H', 'S', 'B'), ('L', 'a', 'b'));

type
  TGradMapDlg = class(TFPDialog)
  private
    FP: TAdjustParams;
    FLive: TGradMapPreviewProc;
    FUpdating: Boolean;
    FSel: Integer;              (* the selected colour stop *)
    FDrag: Integer;             (* -1 none, 0 stop, 1 midpoint *)
    FDragOff: Boolean;          (* dragged off the bar: delete on release *)
    FName: TEdit;
    FType: TComboBox;
    FBox: TPaintBox;
    (* solid *)
    FSolid: TLayout;
    FMethod: TComboBox;
    FSmooth: TTrackBar;
    FSmoothSpin: TSpinBox;
    FLoc, FMid: TSpinBox;
    FColorBtn, FDelBtn: TButton;
    FSwatch: TRectangle;
    FStopInfo: TLabel;
    (* noise *)
    FNoise: TLayout;
    FRough: TTrackBar;
    FRoughSpin: TSpinBox;
    FModel: TComboBox;
    FRangeLbl: array[0..2] of TLabel;
    FMin, FMax: array[0..2] of TSpinBox;
    FRestrict, FAddTr: TCheckBox;
    FSeedLbl: TLabel;
    (* both *)
    FReverse, FDither, FPreview: TCheckBox;
    FTimer: TTimer;
    function X: TGradMapX;
    procedure StoreX(const AX: TGradMapX);
    function LocToX(Loc: Integer): Single;
    function XToLoc(PX: Single): Integer;
    function MidX(I: Integer): Single;
    procedure LoadAll;
    procedure LoadStop;
    procedure Changed;
    procedure TimerTick(Sender: TObject);
    procedure BoxPaint(Sender: TObject; Canvas: TCanvas);
    procedure BoxDown(Sender: TObject; Button: TMouseButton; Shift: TShiftState; PX, PY: Single);
    procedure BoxMove(Sender: TObject; Shift: TShiftState; PX, PY: Single);
    procedure BoxUp(Sender: TObject; Button: TMouseButton; Shift: TShiftState; PX, PY: Single);
    procedure BoxDblClick(Sender: TObject);
    procedure AnyChange(Sender: TObject);
    procedure SmoothTrack(Sender: TObject);
    procedure RoughTrack(Sender: TObject);
    procedure StopSpinChange(Sender: TObject);
    procedure ColorClick(Sender: TObject);
    procedure DeleteClick(Sender: TObject);
    procedure RandomizeClick(Sender: TObject);
    procedure ResetClick(Sender: TObject);
    procedure GradKeyDown(Sender: TObject; var Key: Word; var KeyChar: WideChar; Shift: TShiftState);
  public
    constructor CreateFor(const P: TAdjustParams; ALive: TGradMapPreviewProc);
    property Params: TAdjustParams read FP;
  end;

function LayoutAt(Owner: TFmxObject; X, Y, W, H: Single): TLayout;
begin
  Result := TLayout.Create(Owner);
  Result.Parent := Owner;
  Result.SetBounds(X, Y, W, H);
end;

constructor TGradMapDlg.CreateFor(const P: TAdjustParams; ALive: TGradMapPreviewProc);
var
  I: Integer;
  B: TButton;
  L: TLabel;
  Y: Single;
begin
  inherited CreateDlg('Gradient Map (adjustment layer)', 520, 470);
  FP := AdjustParamsCopy(P);
  FP.GradX := GmEffective(FP.GradX, FP.GradStart, FP.GradEnd);
  FLive := ALive;
  FDrag := -1;
  FSel := 0;
  AddLabel('Name:', 16, 15, 60);
  FName := AddEdit(80, 12, 230, GmName(FP.GradX));
  FName.OnChange := AnyChange;
  AddLabel('Type:', 330, 15, 44);
  FType := AddCombo(376, 12, 128, ['Solid', 'Noise'], Ord(FP.GradX.Noise));
  FType.OnChange := AnyChange;
  FBox := TPaintBox.Create(Self);
  FBox.Parent := Self;
  FBox.SetBounds(16 - BarL + 8, 46, BarW + 2 * BarL, BoxH);
  FBox.AutoCapture := True;
  FBox.HitTest := True;
  FBox.OnPaint := BoxPaint;
  FBox.OnMouseDown := BoxDown;
  FBox.OnMouseMove := BoxMove;
  FBox.OnMouseUp := BoxUp;
  FBox.OnDblClick := BoxDblClick;
  Y := 46 + BoxH + 8;

  (* solid *)
  FSolid := LayoutAt(Self, 0, Y, 520, 200);
  L := AddLabel('Location %', 16, 4, 80); L.Parent := FSolid;
  FLoc := AddSpin(100, 0, 80, 0, 100, 0); FLoc.Parent := FSolid;
  SetEnumProp(FLoc, 'ValueType', 'Float');
  FLoc.DecimalDigits := 1;
  FLoc.OnChange := StopSpinChange;
  L := AddLabel('Midpoint %', 196, 4, 80); L.Parent := FSolid;
  FMid := AddSpin(280, 0, 70, 5, 95, 50); FMid.Parent := FSolid;
  FMid.OnChange := StopSpinChange;
  FSwatch := TRectangle.Create(Self);
  FSwatch.Parent := FSolid;
  FSwatch.SetBounds(366, 2, 26, 22);
  FSwatch.HitTest := False;
  FColorBtn := AddButton('Colour...', 398, 0, 106); FColorBtn.Parent := FSolid;
  FColorBtn.OnClick := ColorClick;
  FStopInfo := AddLabel('', 16, 34, 380); FStopInfo.Parent := FSolid;
  FDelBtn := AddButton('Delete stop', 398, 32, 106); FDelBtn.Parent := FSolid;
  FDelBtn.OnClick := DeleteClick;
  L := AddLabel('Interpolation', 16, 72, 90); L.Parent := FSolid;
  I := 0;
  while (I < 3) and (MethodIds[I] <> FP.GradX.Method) do Inc(I);
  FMethod := AddCombo(110, 68, 150, MethodItems, I); FMethod.Parent := FSolid;
  FMethod.OnChange := AnyChange;
  L := AddLabel('Smoothness %', 16, 108, 90); L.Parent := FSolid;
  FSmooth := AddTrack(110, 104, 290, 0, 100, 100); FSmooth.Parent := FSolid;
  FSmooth.OnChange := SmoothTrack;
  FSmoothSpin := AddSpin(410, 102, 94, 0, 100, 100); FSmoothSpin.Parent := FSolid;
  FSmoothSpin.OnChange := AnyChange;
  L := AddLabel('Click under the bar to add a stop; drag a stop off the bar to remove it; ' +
    'double-click a stop for its colour.', 16, 142, 488);
  L.Parent := FSolid;
  L.WordWrap := True;
  L.Height := 36;

  (* noise *)
  FNoise := LayoutAt(Self, 0, Y, 520, 200);
  L := AddLabel('Roughness %', 16, 4, 90); L.Parent := FNoise;
  FRough := AddTrack(110, 0, 290, 0, 100, 50); FRough.Parent := FNoise;
  FRough.OnChange := RoughTrack;
  FRoughSpin := AddSpin(410, -2, 94, 0, 100, 50); FRoughSpin.Parent := FNoise;
  FRoughSpin.OnChange := AnyChange;
  L := AddLabel('Colour model', 16, 40, 90); L.Parent := FNoise;
  FModel := AddCombo(110, 36, 110, ModelItems, 0); FModel.Parent := FNoise;
  FModel.OnChange := AnyChange;
  FRestrict := AddCheck('Restrict colours', 240, 38, FP.GradX.RestrictColors, 130);
  FRestrict.Parent := FNoise;
  FRestrict.OnChange := AnyChange;
  FAddTr := AddCheck('Add transparency', 374, 38, FP.GradX.AddTransparency, 140);
  FAddTr.Parent := FNoise;
  FAddTr.OnChange := AnyChange;
  for I := 0 to 2 do
  begin
    FRangeLbl[I] := AddLabel('', 16, 76 + I * 30, 90); FRangeLbl[I].Parent := FNoise;
    FMin[I] := AddSpin(110, 72 + I * 30, 90, 0, 100, 0); FMin[I].Parent := FNoise;
    FMin[I].OnChange := AnyChange;
    FMax[I] := AddSpin(210, 72 + I * 30, 90, 0, 100, 100); FMax[I].Parent := FNoise;
    FMax[I].OnChange := AnyChange;
  end;
  L := AddLabel('min / max %', 310, 76, 100); L.Parent := FNoise;
  FSeedLbl := AddLabel('', 310, 136, 120); FSeedLbl.Parent := FNoise;
  B := AddButton('Randomize', 434, 132, 70); B.Parent := FNoise;
  B.OnClick := RandomizeClick;

  FReverse := AddCheck('Reverse', 16, ClientHeight - 72, FP.GradReverse, 100);
  FReverse.OnChange := AnyChange;
  FDither := AddCheck('Dither', 120, ClientHeight - 72, FP.GradX.Dither, 100);
  FDither.OnChange := AnyChange;
  FPreview := AddCheck('Preview', 16, ClientHeight - 36, True, 90);
  FPreview.OnChange := AnyChange;
  B := AddButton('Reset', 110, ClientHeight - 40, 80);
  B.OnClick := ResetClick;
  AddOkCancel;
  OnKeyDown := GradKeyDown;
  FTimer := TTimer.Create(Self);
  FTimer.Interval := 60;
  FTimer.Enabled := False;
  FTimer.OnTimer := TimerTick;
  LoadAll;
end;

function TGradMapDlg.X: TGradMapX;
begin
  Result := FP.GradX;
end;

(* the gradient's new settings; GradStart / GradEnd follow its end stops *)
procedure TGradMapDlg.StoreX(const AX: TGradMapX);
var
  C: TPixel;
begin
  FP.GradX := GmCopy(AX);
  C := GmFirstColor(FP.GradX);
  C.A := 255;
  FP.GradStart := C;
  C := GmLastColor(FP.GradX);
  C.A := 255;
  FP.GradEnd := C;
end;

function TGradMapDlg.LocToX(Loc: Integer): Single;
begin
  Result := BarL + Loc / GmLocMax * BarW;
end;

function TGradMapDlg.XToLoc(PX: Single): Integer;
begin
  Result := EnsureRange(Round((PX - BarL) / BarW * GmLocMax), 0, GmLocMax);
end;

(* the midpoint between stop I and I + 1 *)
function TGradMapDlg.MidX(I: Integer): Single;
var
  A, B: Integer;
begin
  A := FP.GradX.Stops[I].Loc;
  B := FP.GradX.Stops[I + 1].Loc;
  Result := LocToX(Round(A + (B - A) * FP.GradX.Stops[I + 1].Mid / 100));
end;

procedure TGradMapDlg.LoadAll;
var
  I, K: Integer;
  Noise: Boolean;
begin
  FUpdating := True;
  try
    Noise := FP.GradX.Noise;
    FType.ItemIndex := Ord(Noise);
    FSolid.Visible := not Noise;
    FNoise.Visible := Noise;
    K := 0;
    for I := 0 to 3 do
      if MethodIds[I] = FP.GradX.Method then K := I;
    FMethod.ItemIndex := K;
    FSmooth.Value := FP.GradX.Smooth * 100 / 4096;
    FSmoothSpin.Value := Round(FP.GradX.Smooth * 100 / 4096);
    FRough.Value := FP.GradX.Roughness * 100 / 4096;
    FRoughSpin.Value := Round(FP.GradX.Roughness * 100 / 4096);
    K := 0;
    for I := 0 to 2 do
      if ModelIds[I] = FP.GradX.Model then K := I;
    FModel.ItemIndex := K;
    for I := 0 to 2 do
    begin
      FRangeLbl[I].Text := RangeNames[K, I];
      FMin[I].Value := Round(FP.GradX.MinC[I] * 100 / GmRangeMax);
      FMax[I].Value := Round(FP.GradX.MaxC[I] * 100 / GmRangeMax);
    end;
    FRestrict.IsChecked := FP.GradX.RestrictColors;
    FAddTr.IsChecked := FP.GradX.AddTransparency;
    FSeedLbl.Text := 'Seed ' + IntToStr(FP.GradX.Seed);
    FReverse.IsChecked := FP.GradReverse;
    FDither.IsChecked := FP.GradX.Dither;
  finally
    FUpdating := False;
  end;
  LoadStop;
end;

procedure TGradMapDlg.LoadStop;
var
  N: Integer;
begin
  N := Length(FP.GradX.Stops);
  FSel := EnsureRange(FSel, 0, N - 1);
  FUpdating := True;
  try
    FLoc.Value := RoundTo(FP.GradX.Stops[FSel].Loc * 100 / GmLocMax, -1);
    FMid.Enabled := FSel < N - 1;
    if FSel < N - 1 then FMid.Value := FP.GradX.Stops[FSel + 1].Mid;
    FSwatch.Fill.Color := PixelToAlphaColor(FP.GradX.Stops[FSel].Color);
    FDelBtn.Enabled := N > 2;
    FStopInfo.Text := Format('Stop %d of %d', [FSel + 1, N]);
  finally
    FUpdating := False;
  end;
  FBox.Repaint;
end;

procedure TGradMapDlg.Changed;
begin
  FTimer.Enabled := False;
  FTimer.Enabled := True;
  FBox.Repaint;
end;

procedure TGradMapDlg.TimerTick(Sender: TObject);
var
  P: TAdjustParams;
begin
  FTimer.Enabled := False;
  if not Assigned(FLive) then Exit;
  if FPreview.IsChecked then FLive(FP)
  else
  begin
    (* preview off: the picture without this adjustment *)
    P := AdjustParamsCopy(FP);
    P.Kind := akFilter;
    P.FilterName := '';
    FLive(P);
  end;
end;

procedure TGradMapDlg.BoxPaint(Sender: TObject; Canvas: TCanvas);
var
  T: TGmTable;
  I: Integer;
  C: TAlphaColor;
  Xs: Single;
  Tri: TPolygon;
  S: TGmStop;
begin
  GmBuildTable(FP.GradX, False, BarW - 1, T);
  Canvas.Fill.Kind := TBrushKind.Solid;
  for I := 0 to BarW - 1 do
  begin
    C := $FF000000 or (Cardinal(Round(EnsureRange(T[I * 3], 0, 1) * 255)) shl 16) or
      (Cardinal(Round(EnsureRange(T[I * 3 + 1], 0, 1) * 255)) shl 8) or
      Cardinal(Round(EnsureRange(T[I * 3 + 2], 0, 1) * 255));
    Canvas.Fill.Color := C;
    Canvas.FillRect(RectF(BarL + I, BarTop, BarL + I + 1.4, BarTop + BarH), 0, 0, [], 1);
  end;
  Canvas.Stroke.Kind := TBrushKind.Solid;
  Canvas.Stroke.Color := TAlphaColors.Gray;
  Canvas.Stroke.Thickness := 1;
  Canvas.DrawRect(RectF(BarL - 0.5, BarTop - 0.5, BarL + BarW + 0.5, BarTop + BarH + 0.5), 0, 0, [], 1);
  if FP.GradX.Noise then Exit;
  (* the stops: a small house shape, filled with the stop's colour *)
  SetLength(Tri, 5);
  for I := 0 to High(FP.GradX.Stops) do
  begin
    S := FP.GradX.Stops[I];
    Xs := LocToX(S.Loc);
    Tri[0] := PointF(Xs, StopTop);
    Tri[1] := PointF(Xs + 6, StopTop + 5);
    Tri[2] := PointF(Xs + 6, StopTop + StopH);
    Tri[3] := PointF(Xs - 6, StopTop + StopH);
    Tri[4] := PointF(Xs - 6, StopTop + 5);
    Canvas.Fill.Color := PixelToAlphaColor(S.Color);
    Canvas.FillPolygon(Tri, 1);
    if I = FSel then
    begin
      Canvas.Stroke.Color := TAlphaColors.Black;
      Canvas.Stroke.Thickness := 2;
    end
    else
    begin
      Canvas.Stroke.Color := TAlphaColors.Gray;
      Canvas.Stroke.Thickness := 1;
    end;
    Canvas.DrawPolygon(Tri, 1);
  end;
  (* the midpoint after the selected stop *)
  if FSel < High(FP.GradX.Stops) then
  begin
    Xs := MidX(FSel);
    SetLength(Tri, 4);
    Tri[0] := PointF(Xs, StopTop + StopH + 2);
    Tri[1] := PointF(Xs + 5, StopTop + StopH + 7);
    Tri[2] := PointF(Xs, StopTop + StopH + 12);
    Tri[3] := PointF(Xs - 5, StopTop + StopH + 7);
    Canvas.Fill.Color := TAlphaColors.Black;
    Canvas.FillPolygon(Tri, 1);
  end;
end;

procedure TGradMapDlg.BoxDown(Sender: TObject; Button: TMouseButton; Shift: TShiftState; PX, PY: Single);
var
  I, Best: Integer;
  D, BestD: Single;
  G: TGradMapX;
  S: TGmStop;
begin
  FDrag := -1;
  FDragOff := False;
  if FP.GradX.Noise or (PY < StopTop - 2) then Exit;
  (* the midpoint *)
  if (PY > StopTop + StopH) and (FSel < High(FP.GradX.Stops)) and (Abs(PX - MidX(FSel)) <= 6) then
  begin
    FDrag := 1;
    Exit;
  end;
  Best := -1;
  BestD := 7;
  for I := 0 to High(FP.GradX.Stops) do
  begin
    D := Abs(PX - LocToX(FP.GradX.Stops[I].Loc));
    if D < BestD then
    begin
      BestD := D;
      Best := I;
    end;
  end;
  if Best < 0 then
  begin
    (* a new stop with the gradient's colour there *)
    G := GmCopy(FP.GradX);
    S := GmStopAt(G, XToLoc(PX) / GmLocMax);
    SetLength(G.Stops, Length(G.Stops) + 1);
    G.Stops[High(G.Stops)] := S;
    GmNormalize(G);
    StoreX(G);
    Best := 0;
    for I := 0 to High(FP.GradX.Stops) do
      if FP.GradX.Stops[I].Loc = S.Loc then Best := I;
    Changed;
  end;
  FSel := Best;
  FDrag := 0;
  LoadStop;
end;

procedure TGradMapDlg.BoxMove(Sender: TObject; Shift: TShiftState; PX, PY: Single);
var
  G: TGradMapX;
  S: TGmStop;
  I, A, B: Integer;
begin
  if FDrag < 0 then Exit;
  if FDrag = 1 then
  begin
    A := FP.GradX.Stops[FSel].Loc;
    B := FP.GradX.Stops[FSel + 1].Loc;
    if B <= A then Exit;
    FP.GradX.Stops[FSel + 1].Mid := EnsureRange(Round((XToLoc(PX) - A) * 100 / (B - A)), 5, 95);
    LoadStop;
    Changed;
    Exit;
  end;
  FDragOff := (PY > BoxH + 20) and (Length(FP.GradX.Stops) > 2);
  G := GmCopy(FP.GradX);
  S := G.Stops[FSel];
  S.Loc := XToLoc(PX);
  G.Stops[FSel] := S;
  (* keep the stop selected through the re-sort *)
  GmNormalize(G);
  for I := 0 to High(G.Stops) do
    if (G.Stops[I].Loc = S.Loc) and (G.Stops[I].Color.R = S.Color.R) and
      (G.Stops[I].Color.G = S.Color.G) and (G.Stops[I].Color.B = S.Color.B) then
      FSel := I;
  StoreX(G);
  LoadStop;
  Changed;
end;

procedure TGradMapDlg.BoxUp(Sender: TObject; Button: TMouseButton; Shift: TShiftState; PX, PY: Single);
begin
  if (FDrag = 0) and FDragOff then DeleteClick(nil);
  FDrag := -1;
  FDragOff := False;
end;

procedure TGradMapDlg.BoxDblClick(Sender: TObject);
begin
  if not FP.GradX.Noise then ColorClick(nil);
end;

procedure TGradMapDlg.AnyChange(Sender: TObject);
var
  G: TGradMapX;
  I: Integer;
begin
  if FUpdating then Exit;
  G := GmCopy(FP.GradX);
  if Sender = FName then GmSetName(G, FName.Text);
  G.Noise := FType.ItemIndex = 1;
  G.Method := MethodIds[EnsureRange(FMethod.ItemIndex, 0, 3)];
  if (G.Method <> GmMethodClassic) and (G.Version < 3) then G.Version := 3;
  if Sender = FSmoothSpin then
  begin
    G.Smooth := Round(FSmoothSpin.Value * 40.96);
    FUpdating := True;
    FSmooth.Value := FSmoothSpin.Value;
    FUpdating := False;
  end;
  if Sender = FRoughSpin then
  begin
    G.Roughness := Round(FRoughSpin.Value * 40.96);
    FUpdating := True;
    FRough.Value := FRoughSpin.Value;
    FUpdating := False;
  end;
  G.Model := ModelIds[EnsureRange(FModel.ItemIndex, 0, 2)];
  for I := 0 to 2 do
  begin
    G.MinC[I] := Round(FMin[I].Value * GmRangeMax / 100);
    G.MaxC[I] := Round(FMax[I].Value * GmRangeMax / 100);
    FRangeLbl[I].Text := RangeNames[EnsureRange(FModel.ItemIndex, 0, 2), I];
  end;
  G.RestrictColors := FRestrict.IsChecked;
  G.AddTransparency := FAddTr.IsChecked;
  G.Dither := FDither.IsChecked;
  FP.GradReverse := FReverse.IsChecked;
  StoreX(G);
  FSolid.Visible := not G.Noise;
  FNoise.Visible := G.Noise;
  Changed;
end;

procedure TGradMapDlg.SmoothTrack(Sender: TObject);
begin
  if FUpdating then Exit;
  FUpdating := True;
  FSmoothSpin.Value := Round(FSmooth.Value);
  FUpdating := False;
  FP.GradX.Smooth := Round(FSmooth.Value * 40.96);
  Changed;
end;

procedure TGradMapDlg.RoughTrack(Sender: TObject);
begin
  if FUpdating then Exit;
  FUpdating := True;
  FRoughSpin.Value := Round(FRough.Value);
  FUpdating := False;
  FP.GradX.Roughness := Round(FRough.Value * 40.96);
  Changed;
end;

procedure TGradMapDlg.StopSpinChange(Sender: TObject);
var
  G: TGradMapX;
  S: TGmStop;
  I: Integer;
begin
  if FUpdating then Exit;
  if Sender = FMid then
  begin
    if FSel < High(FP.GradX.Stops) then FP.GradX.Stops[FSel + 1].Mid := Round(FMid.Value);
    Changed;
    Exit;
  end;
  G := GmCopy(FP.GradX);
  S := G.Stops[FSel];
  S.Loc := EnsureRange(Round(FLoc.Value * GmLocMax / 100), 0, GmLocMax);
  G.Stops[FSel] := S;
  GmNormalize(G);
  for I := 0 to High(G.Stops) do
    if G.Stops[I].Loc = S.Loc then FSel := I;
  StoreX(G);
  FBox.Repaint;
  Changed;
end;

procedure TGradMapDlg.ColorClick(Sender: TObject);
var
  C: TPixel;
  G: TGradMapX;
begin
  C := FP.GradX.Stops[FSel].Color;
  if not DlgPickColor(C, 'Stop Colour') then Exit;
  C.A := 255;
  G := GmCopy(FP.GradX);
  G.Stops[FSel] := GmStop(G.Stops[FSel].Loc, G.Stops[FSel].Mid, C);
  StoreX(G);
  LoadStop;
  Changed;
end;

procedure TGradMapDlg.DeleteClick(Sender: TObject);
var
  G: TGradMapX;
  I: Integer;
begin
  if Length(FP.GradX.Stops) <= 2 then Exit;
  G := GmCopy(FP.GradX);
  for I := FSel to High(G.Stops) - 1 do G.Stops[I] := G.Stops[I + 1];
  SetLength(G.Stops, Length(G.Stops) - 1);
  StoreX(G);
  if FSel > High(FP.GradX.Stops) then FSel := High(FP.GradX.Stops);
  LoadStop;
  Changed;
end;

procedure TGradMapDlg.RandomizeClick(Sender: TObject);
begin
  FP.GradX.Seed := Cardinal(Random(MaxInt)) xor (Cardinal(Random(65536)) shl 16);
  FSeedLbl.Text := 'Seed ' + IntToStr(FP.GradX.Seed);
  Changed;
end;

procedure TGradMapDlg.ResetClick(Sender: TObject);
begin
  FP := AdjustDefaults(akGradientMap);
  FP.GradX := GmEffective(FP.GradX, FP.GradStart, FP.GradEnd);
  FSel := 0;
  LoadAll;
  Changed;
end;

procedure TGradMapDlg.GradKeyDown(Sender: TObject; var Key: Word; var KeyChar: WideChar;
  Shift: TShiftState);
begin
  if (Key = vkDelete) and not FP.GradX.Noise and not FName.IsFocused and not FLoc.IsFocused and
    not FMid.IsFocused then
  begin
    DeleteClick(nil);
    Key := 0;
  end;
end;

function EditGradientMap(var P: TAdjustParams; Live: TGradMapPreviewProc): Boolean;
var
  Dlg: TGradMapDlg;
begin
  Dlg := TGradMapDlg.CreateFor(P, Live);
  try
    Result := Dlg.Execute;
    Dlg.FTimer.Enabled := False;
    if Result then P := Dlg.Params;
  finally
    Dlg.Free;
  end;
end;

end.
