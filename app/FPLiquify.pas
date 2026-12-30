unit FPLiquify;

(*
  FMXPaint - the Liquify dialog (ImgLiquify): Effects > Liquify... (the
  Filter menu of FMXPaint) on a pixel layer, and the Liquify smart filter
  of a smart object (from the Smart Filters dialog: add Liquify, or Edit
  Mesh... on one).

  Tools: forward warp, reconstruct, twirl clockwise / counter-clockwise,
  pucker, bloat, push left, freeze and thaw mask; brush size, density,
  pressure and rate. The preview is drawn at a reduced size (the canvas
  fits the box) through the mesh as it is edited; the tools that act in
  place (twirl, pucker, bloat, reconstruct, freeze, thaw) keep acting
  while the mouse is held still. Every stroke is recorded as text
  (ImgLiquify.LiqReplay), and OK runs one macro command with the strokes
  ('filter.liquify', or 'object.smart-filter-liquify'), so the result is
  one undo step, recorded in macros, and drawn at full size.
*)

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.StdCtrls, FMX.Objects,
  ImgCore, ImgMacro, ImgSmartObj, ImgLiquify, ImgSmartUiCmd, FPBridge, FPPlugins;

(* the Liquify dialog on the active pixel layer *)
procedure ShowLiquifyLayer(Host: TFPHost);
(* on the active smart object's filter K (-1: a new Liquify filter at the
   end, added on OK); True when OK changed it *)
function ShowLiquifySmart(Host: TFPHost; K: Integer): Boolean;

(* ---- for the screenshot harness: the open dialog makes one stroke ---- *)
procedure LiquifyTestStroke(const Pts: array of Single);

implementation

const
  BoxW = 620;
  BoxH = 500;
  PanelX = 645;
  PanelW = 210;
  ToolCaptions: array[TLiqTool] of string = ('Forward Warp', 'Reconstruct', 'Twirl Clockwise',
    'Twirl Counter-clockwise', 'Pucker', 'Bloat', 'Push Left', 'Freeze Mask', 'Thaw Mask');

type
  TLiqDlg = class(TForm)
  private
    FHost: TFPHost;
    FMesh: TLiquifyMesh;
    FSmall: TRaster;            (* the picture under the mesh, reduced *)
    FSmallL, FSmallT, FSmallS: Single;
    FOut: TRaster;
    FPrev, FFrz, FChecker: TBitmap;
    FDocW, FDocH: Integer;
    FViewS, FOffX, FOffY: Single;
    FBox: TPaintBox;
    FTools: array[TLiqTool] of TRadioButton;
    FSize, FDensity, FPressure, FRate: TTrackBar;
    FSizeL, FDensityL, FPressureL, FRateL: TLabel;
    FShowMesh, FShowFrz: TCheckBox;
    FInfo: TLabel;
    FTimer: TTimer;
    FPanelY: Single;
    (* the stroke being drawn *)
    FDown: Boolean;
    FStroke: TLiqStroke;
    FPts: array of Single;
    FMouse: TPointF;
    FMouseIn: Boolean;
    FDirty, FFrzDirty: Boolean;
    FStrokes: string;
    FCount: Integer;
    function AddLabel(const AText: string; W: Single = PanelW): TLabel;
    function AddTrack(const ACaption: string; AMin, AMax, AValue: Single; out ValLbl: TLabel): TTrackBar;
    function AddButton(const AText: string; X, Y, W: Single; AResult: TModalResult = mrNone): TButton;
    function Tool: TLiqTool;
    function Brush: TLiqBrush;
    function ScrToDoc(X, Y: Single): TPointF;
    function DocToScr(X, Y: Single): TPointF;
    procedure AddPoint(const P: TPointF);
    procedure EndStroke;
    procedure Render;
    procedure RenderFreeze;
    procedure BoxPaint(Sender: TObject; Canvas: TCanvas);
    procedure BoxDown(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Single);
    procedure BoxMove(Sender: TObject; Shift: TShiftState; X, Y: Single);
    procedure BoxUp(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Single);
    procedure BoxLeave(Sender: TObject);
    procedure TimerTick(Sender: TObject);
    procedure TrackChange(Sender: TObject);
    procedure ViewChange(Sender: TObject);
    procedure ResetClick(Sender: TObject);
  public
    constructor CreateFor(AHost: TFPHost; const ACaption: string; Src: TRaster; SrcL, SrcT: Integer;
      AMesh: TLiquifyMesh);
    destructor Destroy; override;
    procedure Stroke(const Pts: array of Single);
    property Strokes: string read FStrokes;
    property StrokeCount: Integer read FCount;
  end;

var
  OpenDlg: TLiqDlg = nil;

{ TLiqDlg }

constructor TLiqDlg.CreateFor(AHost: TFPHost; const ACaption: string; Src: TRaster; SrcL, SrcT: Integer;
  AMesh: TLiquifyMesh);
var
  T: TLiqTool;
  B: TButton;
  Side: Integer;
  Tmp: TRaster;
begin
  inherited CreateNew(nil);
  FHost := AHost;
  FMesh := AMesh;
  Caption := ACaption;
  BorderStyle := TFmxFormBorderStyle.Single;
  BorderIcons := [TBorderIcon.biSystemMenu];
  Position := TFormPosition.MainFormCenter;
  ClientWidth := PanelX + PanelW + 15;
  ClientHeight := BoxH + 20;
  FDocW := Max(1, FHost.Doc.Width);
  FDocH := Max(1, FHost.Doc.Height);
  (* the canvas fits the box, at most at full size *)
  FViewS := Min(1, Min((BoxW - 20) / FDocW, (BoxH - 20) / FDocH));
  FOffX := (BoxW - FDocW * FViewS) / 2;
  FOffY := (BoxH - FDocH * FViewS) / 2;
  Side := Max(1, Ceil(Max(Src.Width, Src.Height) * FViewS));
  FSmall := DownscaleRaster(Src, Side);
  FSmallS := FSmall.Width / Max(1, Src.Width);
  FSmallL := SrcL;
  FSmallT := SrcT;
  FOut := TRaster.Create(Max(1, Ceil(FDocW * FViewS)), Max(1, Ceil(FDocH * FViewS)));
  FPrev := TBitmap.Create;
  FFrz := TBitmap.Create;
  FChecker := TBitmap.Create;
  Tmp := TRaster.Create(BoxW, BoxH);
  try
    RasterToBitmapChecker(Tmp, FChecker);
  finally
    Tmp.Free;
  end;
  FBox := TPaintBox.Create(Self);
  FBox.Parent := Self;
  FBox.SetBounds(10, 10, BoxW, BoxH);
  FBox.AutoCapture := True;
  FBox.HitTest := True;
  FBox.OnPaint := BoxPaint;
  FBox.OnMouseDown := BoxDown;
  FBox.OnMouseMove := BoxMove;
  FBox.OnMouseUp := BoxUp;
  FBox.OnMouseLeave := BoxLeave;
  FPanelY := 8;
  AddLabel('Tool');
  for T := Low(TLiqTool) to High(TLiqTool) do
  begin
    FTools[T] := TRadioButton.Create(Self);
    FTools[T].Parent := Self;
    FTools[T].GroupName := 'fpliquifytool';
    FTools[T].SetBounds(PanelX + 8, FPanelY, PanelW - 8, 20);
    FTools[T].Text := ToolCaptions[T];
    FTools[T].IsChecked := T = ltForward;
    FPanelY := FPanelY + 21;
  end;
  FPanelY := FPanelY + 6;
  FSize := AddTrack('Brush size', 1, 600, 60, FSizeL);
  FDensity := AddTrack('Brush density', 0, 100, 50, FDensityL);
  FPressure := AddTrack('Brush pressure', 1, 100, 100, FPressureL);
  FRate := AddTrack('Brush rate (in-place tools)', 0, 100, 80, FRateL);
  FShowMesh := TCheckBox.Create(Self);
  FShowMesh.Parent := Self;
  FShowMesh.SetBounds(PanelX, FPanelY, PanelW, 20);
  FShowMesh.Text := 'Show mesh';
  FShowMesh.OnChange := ViewChange;
  FPanelY := FPanelY + 22;
  FShowFrz := TCheckBox.Create(Self);
  FShowFrz.Parent := Self;
  FShowFrz.SetBounds(PanelX, FPanelY, PanelW, 20);
  FShowFrz.Text := 'Show frozen areas';
  FShowFrz.IsChecked := True;
  FShowFrz.OnChange := ViewChange;
  FPanelY := FPanelY + 26;
  B := AddButton('Reconstruct All', PanelX, FPanelY, PanelW);
  B.OnClick := ResetClick;
  FPanelY := FPanelY + 36;
  FInfo := TLabel.Create(Self);
  FInfo.Parent := Self;
  FInfo.SetBounds(PanelX, FPanelY, PanelW, 40);
  FInfo.WordWrap := True;
  FInfo.TextSettings.VertAlign := TTextAlign.Leading;
  FPanelY := FPanelY + 44;
  (* the panel decides the height when it is taller than the box *)
  ClientHeight := Max(BoxH + 20, Ceil(FPanelY) + 40);
  B := AddButton('OK', PanelX, ClientHeight - 40, 100, mrOk);
  B.Default := True;
  B := AddButton('Cancel', PanelX + PanelW - 100, ClientHeight - 40, 100, mrCancel);
  B.Cancel := True;
  FTimer := TTimer.Create(Self);
  FTimer.Interval := 40;
  FTimer.OnTimer := TimerTick;
  FTimer.Enabled := True;
  TrackChange(nil);
  FFrzDirty := True;
  Render;
end;

destructor TLiqDlg.Destroy;
begin
  if OpenDlg = Self then OpenDlg := nil;
  FSmall.Free;
  FOut.Free;
  FPrev.Free;
  FFrz.Free;
  FChecker.Free;
  inherited;
end;

function TLiqDlg.AddLabel(const AText: string; W: Single): TLabel;
begin
  Result := TLabel.Create(Self);
  Result.Parent := Self;
  Result.SetBounds(PanelX, FPanelY, W, 20);
  Result.Text := AText;
  FPanelY := FPanelY + 21;
end;

function TLiqDlg.AddTrack(const ACaption: string; AMin, AMax, AValue: Single; out ValLbl: TLabel): TTrackBar;
var
  L: TLabel;
begin
  L := AddLabel(ACaption, PanelW - 44);
  ValLbl := TLabel.Create(Self);
  ValLbl.Parent := Self;
  ValLbl.SetBounds(PanelX + PanelW - 44, L.Position.Y, 44, 20);
  ValLbl.TextSettings.HorzAlign := TTextAlign.Trailing;
  Result := TTrackBar.Create(Self);
  Result.Parent := Self;
  Result.SetBounds(PanelX, FPanelY, PanelW, 20);
  Result.Min := AMin;
  Result.Max := AMax;
  Result.Value := AValue;
  Result.OnChange := TrackChange;
  FPanelY := FPanelY + 26;
end;

function TLiqDlg.AddButton(const AText: string; X, Y, W: Single; AResult: TModalResult): TButton;
begin
  Result := TButton.Create(Self);
  Result.Parent := Self;
  Result.SetBounds(X, Y, W, 28);
  Result.Text := AText;
  Result.ModalResult := AResult;
end;

function TLiqDlg.Tool: TLiqTool;
var
  T: TLiqTool;
begin
  Result := ltForward;
  for T := Low(TLiqTool) to High(TLiqTool) do
    if FTools[T].IsChecked then Result := T;
end;

function TLiqDlg.Brush: TLiqBrush;
begin
  Result := LiqBrush(Round(FSize.Value), Round(FDensity.Value), Round(FPressure.Value), Round(FRate.Value));
end;

function TLiqDlg.ScrToDoc(X, Y: Single): TPointF;
begin
  (* to 0.01 px, as the recorded text has it *)
  Result := PointF(Round((X - FOffX) / FViewS * 100) / 100, Round((Y - FOffY) / FViewS * 100) / 100);
end;

function TLiqDlg.DocToScr(X, Y: Single): TPointF;
begin
  Result := PointF(FOffX + X * FViewS, FOffY + Y * FViewS);
end;

procedure TLiqDlg.AddPoint(const P: TPointF);
var
  N: Integer;
begin
  N := Length(FPts);
  SetLength(FPts, N + 2);
  FPts[N] := P.X;
  FPts[N + 1] := P.Y;
end;

procedure TLiqDlg.EndStroke;
begin
  if not FDown then Exit;
  FDown := False;
  if Length(FPts) = 0 then Exit;
  if FStrokes <> '' then FStrokes := FStrokes + ';';
  FStrokes := FStrokes + LiqStrokeText(FStroke.Tool, FStroke.Brush, FPts);
  FPts := nil;
  Inc(FCount);
  FInfo.Text := Format('%d stroke(s). OK applies them at full size.', [FCount]);
end;

procedure TLiqDlg.Render;
begin
  LiqRender(FMesh, FSmall, FSmallL, FSmallT, FSmallS, FOut, 0, 0, FViewS);
  RasterToBitmap(FOut, FPrev);
  if FFrzDirty then RenderFreeze;
  FDirty := False;
  FBox.Repaint;
end;

procedure TLiqDlg.RenderFreeze;
var
  R: TRaster;
  I: Integer;
  A: Integer;
begin
  FFrzDirty := False;
  R := TRaster.Create(FMesh.GW, FMesh.GH);
  try
    for I := 0 to FMesh.GW * FMesh.GH - 1 do
    begin
      A := Round(EnsureRange(FMesh.Freeze[I], 0, 1) * 140);
      R.Data[I] := MakePixel(230, 40, 40, A);
    end;
    RasterToBitmap(R, FFrz);
  finally
    R.Free;
  end;
end;

procedure TLiqDlg.BoxPaint(Sender: TObject; Canvas: TCanvas);
var
  A, B, P, Q: TPointF;
  I, J, St: Integer;
  DX, DY: Single;
begin
  Canvas.DrawBitmap(FChecker, RectF(0, 0, FChecker.Width, FChecker.Height), RectF(0, 0, BoxW, BoxH), 1, True);
  A := DocToScr(0, 0);
  B := DocToScr(FDocW, FDocH);
  Canvas.DrawBitmap(FPrev, RectF(0, 0, FPrev.Width, FPrev.Height), RectF(A.X, A.Y, B.X, B.Y), 1, False);
  if FShowFrz.IsChecked then
  begin
    A := DocToScr(FMesh.OrgX, FMesh.OrgY);
    B := DocToScr(FMesh.OrgX + FMesh.GW * FMesh.Cell, FMesh.OrgY + FMesh.GH * FMesh.Cell);
    Canvas.DrawBitmap(FFrz, RectF(0, 0, FFrz.Width, FFrz.Height), RectF(A.X, A.Y, B.X, B.Y), 1, False);
  end;
  Canvas.Stroke.Kind := TBrushKind.Solid;
  Canvas.Stroke.Dash := TStrokeDash.Solid;
  if FShowMesh.IsChecked then
  begin
    (* every St-th line of the mesh, displaced: about 24 px apart on screen *)
    St := Max(1, Round(24 / Max(0.01, FMesh.Cell * FViewS)));
    Canvas.Stroke.Color := TAlphaColor($A0303030);
    Canvas.Stroke.Thickness := 1;
    J := 0;
    while J < FMesh.GH do
    begin
      for I := 0 to FMesh.GW - 2 do
      begin
        (* the backward map: the line drawn where the picture's line went *)
        DX := FMesh.DX[J * FMesh.GW + I];
        DY := FMesh.DY[J * FMesh.GW + I];
        P := DocToScr(FMesh.PointX(I) - DX, FMesh.PointY(J) - DY);
        DX := FMesh.DX[J * FMesh.GW + I + 1];
        DY := FMesh.DY[J * FMesh.GW + I + 1];
        Q := DocToScr(FMesh.PointX(I + 1) - DX, FMesh.PointY(J) - DY);
        Canvas.DrawLine(P, Q, 1);
      end;
      Inc(J, St);
    end;
    I := 0;
    while I < FMesh.GW do
    begin
      for J := 0 to FMesh.GH - 2 do
      begin
        DX := FMesh.DX[J * FMesh.GW + I];
        DY := FMesh.DY[J * FMesh.GW + I];
        P := DocToScr(FMesh.PointX(I) - DX, FMesh.PointY(J) - DY);
        DX := FMesh.DX[(J + 1) * FMesh.GW + I];
        DY := FMesh.DY[(J + 1) * FMesh.GW + I];
        Q := DocToScr(FMesh.PointX(I) - DX, FMesh.PointY(J + 1) - DY);
        Canvas.DrawLine(P, Q, 1);
      end;
      Inc(I, St);
    end;
  end;
  if FMouseIn then
  begin
    (* the brush *)
    DX := FSize.Value / 2 * FViewS;
    Canvas.Stroke.Thickness := 1.5;
    Canvas.Stroke.Color := TAlphaColor($FF000000);
    Canvas.DrawEllipse(RectF(FMouse.X - DX, FMouse.Y - DX, FMouse.X + DX, FMouse.Y + DX), 1);
    Canvas.Stroke.Thickness := 1;
    Canvas.Stroke.Color := TAlphaColor($FFFFFFFF);
    Canvas.DrawEllipse(RectF(FMouse.X - DX + 1.5, FMouse.Y - DX + 1.5, FMouse.X + DX - 1.5, FMouse.Y + DX - 1.5), 1);
  end;
  Canvas.Stroke.Color := TAlphaColor($FF808080);
  Canvas.DrawRect(RectF(0.5, 0.5, BoxW - 0.5, BoxH - 0.5), 0, 0, AllCorners, 1);
end;

procedure TLiqDlg.BoxDown(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Single);
var
  P: TPointF;
begin
  if Button <> TMouseButton.mbLeft then Exit;
  P := ScrToDoc(X, Y);
  FMouse := PointF(X, Y);
  FDown := True;
  FPts := nil;
  AddPoint(P);
  LiqStrokeBegin(FMesh, FStroke, Tool, Brush, P.X, P.Y);
  if Tool in [ltFreeze, ltThaw] then FFrzDirty := True;
  FDirty := True;
end;

procedure TLiqDlg.BoxMove(Sender: TObject; Shift: TShiftState; X, Y: Single);
var
  P: TPointF;
begin
  FMouse := PointF(X, Y);
  FMouseIn := True;
  if FDown then
  begin
    P := ScrToDoc(X, Y);
    if (P.X <> FPts[High(FPts) - 1]) or (P.Y <> FPts[High(FPts)]) then
    begin
      AddPoint(P);
      LiqStrokeTo(FMesh, FStroke, P.X, P.Y);
      if FStroke.Tool in [ltFreeze, ltThaw] then FFrzDirty := True;
      FDirty := True;
    end;
  end;
  FBox.Repaint;
end;

procedure TLiqDlg.BoxUp(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Single);
begin
  EndStroke;
  Render;
end;

procedure TLiqDlg.BoxLeave(Sender: TObject);
begin
  FMouseIn := False;
  FBox.Repaint;
end;

procedure TLiqDlg.TimerTick(Sender: TObject);
var
  N: Integer;
begin
  (* the in-place tools act while the mouse is held still *)
  if FDown and not (FStroke.Tool in [ltForward, ltPushLeft]) then
  begin
    N := Length(FPts);
    AddPoint(PointF(FPts[N - 2], FPts[N - 1]));
    LiqStrokeTo(FMesh, FStroke, FPts[N - 2], FPts[N - 1]);
    if FStroke.Tool in [ltFreeze, ltThaw] then FFrzDirty := True;
    FDirty := True;
  end;
  if FDirty or FFrzDirty then Render;
end;

procedure TLiqDlg.TrackChange(Sender: TObject);
begin
  FSizeL.Text := IntToStr(Round(FSize.Value));
  FDensityL.Text := IntToStr(Round(FDensity.Value));
  FPressureL.Text := IntToStr(Round(FPressure.Value));
  FRateL.Text := IntToStr(Round(FRate.Value));
end;

procedure TLiqDlg.ViewChange(Sender: TObject);
begin
  FBox.Repaint;
end;

procedure TLiqDlg.ResetClick(Sender: TObject);
begin
  EndStroke;
  FMesh.Reset;
  if FStrokes <> '' then FStrokes := FStrokes + ';';
  FStrokes := FStrokes + 'reset';
  Inc(FCount);
  FFrzDirty := True;
  Render;
end;

(* a whole stroke as if drawn with the mouse (document coordinates) *)
procedure TLiqDlg.Stroke(const Pts: array of Single);
var
  I: Integer;
begin
  if Length(Pts) < 2 then Exit;
  FDown := True;
  FPts := nil;
  AddPoint(PointF(Pts[0], Pts[1]));
  LiqStrokeBegin(FMesh, FStroke, Tool, Brush, Pts[0], Pts[1]);
  I := 2;
  while I + 1 <= High(Pts) do
  begin
    AddPoint(PointF(Pts[I], Pts[I + 1]));
    LiqStrokeTo(FMesh, FStroke, Pts[I], Pts[I + 1]);
    Inc(I, 2);
  end;
  EndStroke;
  FFrzDirty := True;
  Render;
end;

procedure LiquifyTestStroke(const Pts: array of Single);
begin
  if OpenDlg <> nil then OpenDlg.Stroke(Pts);
end;

{ ---- running ---- }

function RunDlg(Host: TFPHost; const ACaption: string; Src: TRaster; L, T: Integer; M: TLiquifyMesh;
  out Strokes: string): Boolean;
var
  D: TLiqDlg;
begin
  Strokes := '';
  D := TLiqDlg.CreateFor(Host, ACaption, Src, L, T, M);
  try
    OpenDlg := D;
    Result := (D.ShowModal = mrOk) and (D.StrokeCount > 0);
    if Result then Strokes := D.Strokes;
  finally
    OpenDlg := nil;
    D.Free;
  end;
end;

procedure ShowLiquifyLayer(Host: TFPHost);
var
  D: TImgDocument;
  O: TImgObject;
  M: TLiquifyMesh;
  St: string;
  P: TMacroParams;
begin
  D := Host.Doc;
  if (D = nil) or (D.ActiveIndex < 0) or (D.ActiveIndex >= D.Count) then Exit;
  O := D[D.ActiveIndex];
  if O is TSmartObject then
  begin
    (* a smart object: its Liquify smart filter *)
    ShowLiquifySmart(Host, SmartLiquifyIndex(TSmartObject(O)));
    Exit;
  end;
  if O.IsGroup or O.IsAdjustment or (O.Raster.Width = 0) then
  begin
    Host.SetStatus('Liquify: the active object has no pixels');
    Exit;
  end;
  M := TLiquifyMesh.CreateFor(D.Width, D.Height, 4);
  try
    if not RunDlg(Host, 'Liquify - ' + O.Name, O.Raster, O.Left, O.Top, M, St) then Exit;
  finally
    M.Free;
  end;
  P := TMacroParams.Create;
  try
    P.SetStr('strokes', St);
    try
      Host.RunCommand(LiquifyLayerId, P, 'Liquify');
    except
      on E: Exception do Host.SetStatus(E.Message);
    end;
  finally
    P.Free;
  end;
end;

function ShowLiquifySmart(Host: TFPHost; K: Integer): Boolean;
var
  D: TImgDocument;
  S: TSmartObject;
  M: TLiquifyMesh;
  Src: TRaster;
  L, T, I: Integer;
  Was: array of Boolean;
  St: string;
  P: TMacroParams;
begin
  Result := False;
  D := Host.Doc;
  if (D = nil) or (D.ActiveIndex < 0) or not (D[D.ActiveIndex] is TSmartObject) then Exit;
  S := TSmartObject(D[D.ActiveIndex]);
  if K >= 0 then M := SmartLiquifyMesh(D, S, K)
  else M := TLiquifyMesh.CreateFor(D.Width, D.Height, 4);
  if M = nil then
  begin
    Host.SetStatus('The smart object has no Liquify filter (add one in Object > Smart Object > Smart Filters)');
    Exit;
  end;
  try
    (* the picture the filter gets: the filters above it only *)
    SetLength(Was, Length(S.Filters));
    for I := 0 to High(S.Filters) do
    begin
      Was[I] := S.Filters[I].Enabled;
      if (K >= 0) and (I >= K) then S.Filters[I].Enabled := False;
    end;
    try
      Src := S.RenderRaster(L, T);
    finally
      for I := 0 to High(S.Filters) do S.Filters[I].Enabled := Was[I];
    end;
    if Src = nil then
    begin
      Src := S.Raster.Clone;
      L := S.Left;
      T := S.Top;
    end;
    try
      if not RunDlg(Host, 'Liquify (Smart Filter) - ' + S.Name, Src, L, T, M, St) then Exit;
    finally
      Src.Free;
    end;
  finally
    M.Free;
  end;
  P := TMacroParams.Create;
  try
    P.SetStr('strokes', St);
    if K < 0 then P.SetBool('add', True) else P.SetInt('index', K);
    try
      Result := Host.RunCommand(LiquifySmartId, P, 'Liquify Smart Filter');
    except
      on E: Exception do Host.SetStatus(E.Message);
    end;
  finally
    P.Free;
  end;
end;

procedure CmdLiquify(Host: TFPHost);
begin
  if Host.Doc = nil then Exit;
  ShowLiquifyLayer(Host);
end;

initialization
  (* FMXPaint's filter menu is Effects *)
  RegisterCommand('Effects', '', 'Liquify...', 0, fnDoc, CmdLiquify);

end.
