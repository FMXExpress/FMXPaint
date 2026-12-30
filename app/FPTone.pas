unit FPTone;

(*
  FMXPaint - colour and tone commands (UI for ImgTone).

  Image > Adjust > Curves...      Ctrl+M   interactive curve editor
  Image > Adjust > Levels...      Ctrl+L   histogram with draggable handles
  Image > Adjust > Auto Enhance            auto colour with 0.5 % clip
  Image > Mode > Grayscale / Black & White... / Indexed Color... / Sepia
  Panel 'Histogram'                        live histogram and statistics

  Curves and Levels preview live on the document: the active object is
  restored from a backup before every preview and on Cancel, so the undo
  stack only ever sees one step (pushed on OK). The adjustments respect the
  selection mask. The mode commands change every object of the image.
*)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.StdCtrls, FMX.ListBox,
  FMX.Layouts, FMX.SpinBox, FMX.Objects, FMX.Dialogs, FMX.Edit, FMX.EditBox,
  System.TypInfo, System.Math.Vectors,
  ImgCore, ImgGif, ImgTone, ImgMacro, FPBridge, FPPlugins,
  ImgHiBit; (* hibit *)

(* entry points (also registered as commands) *)
procedure CmdCurves(Host: TFPHost);
procedure CmdLevels(Host: TFPHost);
procedure CmdAutoEnhance(Host: TFPHost);
procedure CmdGrayscale(Host: TFPHost);
procedure CmdBlackWhite(Host: TFPHost);
procedure CmdIndexed(Host: TFPHost);
procedure CmdSepia(Host: TFPHost);
procedure CmdModeRGB(Host: TFPHost); (* greyadj *)

(* ---- adjustment layers (FPAdjust): the Curves and Levels editors without
   touching pixels. Hist is drawn behind the graph, S is edited in place and
   Live is called (throttled) with the values to preview; with Preview off it
   gets the identity. True on OK. ---- *)
type
  TCurvesLiveProc = procedure(const S: TCurveSet) of object;
  TLevelsLiveProc = procedure(const S: TLevelsSet) of object;

function EditCurvesLive(Host: TFPHost; const ACaption: string; const Hist: TToneHistograms;
  var S: TCurveSet; Live: TCurvesLiveProc): Boolean;
function EditLevelsLive(Host: TFPHost; const ACaption: string; const Hist: TToneHistograms;
  var S: TLevelsSet; Live: TLevelsLiveProc): Boolean;
(* ---- end adjustment layers ---- *)

implementation

const
  ColBack: TAlphaColor = $FFFFFFFF;
  ColFrame: TAlphaColor = $FF808080;
  ColGrid: TAlphaColor = $FFE0E0E0;
  ColHist: TAlphaColor = $FFC4C4C4;
  ColCurve: TAlphaColor = $FF202020;
  ColPoint: TAlphaColor = $FF202020;
  ColSel: TAlphaColor = $FF1060E0;

(* ====================================================================== *)
(* drawing helpers                                                         *)
(* ====================================================================== *)

function ChannelColor(C: TToneChannel): TAlphaColor;
begin
  case C of
    tcRed: Result := $FFD03030;
    tcGreen: Result := $FF20A040;
    tcBlue: Result := $FF3050D0;
    tcAlpha: Result := $FF707070;
  else
    Result := ColCurve;
  end;
end;

function HistForChannel(const H: TToneHistograms; C: TToneChannel): THistogram;
begin
  case C of
    tcRed: Result := H.R;
    tcGreen: Result := H.G;
    tcBlue: Result := H.B;
    tcAlpha: Result := H.A;
  else
    Result := H.Lum;
  end;
end;

(* vertical scale that clips one dominant spike (e.g. a flat background) *)
function HistScale(const Bins: THistogram): Double;
var
  I: Integer;
  M1, M2: Int64;
begin
  M1 := 0;
  M2 := 0;
  for I := 0 to 255 do
    if Bins[I] > M1 then
    begin
      M2 := M1;
      M1 := Bins[I];
    end
    else if Bins[I] > M2 then M2 := Bins[I];
  if M1 = 0 then Exit(1);
  Result := Min(M1, Max(1, M2) * 1.5);
end;

procedure FillR(Canvas: TCanvas; const R: TRectF; Color: TAlphaColor);
begin
  Canvas.Fill.Kind := TBrushKind.Solid;
  Canvas.Fill.Color := Color;
  Canvas.FillRect(R, 0, 0, [], 1);
end;

procedure Line(Canvas: TCanvas; X1, Y1, X2, Y2: Single; Color: TAlphaColor;
  Thick: Single = 1);
begin
  Canvas.Stroke.Kind := TBrushKind.Solid;
  Canvas.Stroke.Color := Color;
  Canvas.Stroke.Thickness := Thick;
  Canvas.DrawLine(PointF(X1, Y1), PointF(X2, Y2), 1);
end;

procedure Frame(Canvas: TCanvas; const R: TRectF; Color: TAlphaColor);
begin
  Canvas.Stroke.Kind := TBrushKind.Solid;
  Canvas.Stroke.Color := Color;
  Canvas.Stroke.Thickness := 1;
  Canvas.DrawRect(RectF(R.Left + 0.5, R.Top + 0.5, R.Right - 0.5, R.Bottom - 0.5), 0, 0, [], 1);
end;

procedure DrawBins(Canvas: TCanvas; const R: TRectF; const Bins: THistogram;
  Color: TAlphaColor; Opacity: Single = 1);
var
  I: Integer;
  S, BW, H: Double;
begin
  S := HistScale(Bins);
  BW := R.Width / 256;
  Canvas.Fill.Kind := TBrushKind.Solid;
  Canvas.Fill.Color := Color;
  for I := 0 to 255 do
    if Bins[I] > 0 then
    begin
      H := Min(1, Bins[I] / S) * R.Height;
      if H < 1 then H := 1;
      Canvas.FillRect(RectF(R.Left + I * BW, R.Bottom - H, R.Left + (I + 1) * BW + 0.4, R.Bottom),
        0, 0, [], Opacity);
    end;
end;

(* horizontal (or vertical, bottom = dark) ramp from black to Color *)
procedure DrawRamp(Canvas: TCanvas; const R: TRectF; Color: TAlphaColor; Vertical: Boolean;
  Reverse: Boolean = False);
const
  Steps = 64;
var
  I: Integer;
  T: Single;
  C: TAlphaColorRec;
  Base: TAlphaColorRec;
  F: Single;
begin
  Base.Color := Color;
  if Color = ColCurve then
  begin
    Base.R := 255; Base.G := 255; Base.B := 255;
  end;
  Canvas.Fill.Kind := TBrushKind.Solid;
  for I := 0 to Steps - 1 do
  begin
    T := (I + 0.5) / Steps;
    if Reverse then F := 1 - T else F := T;
    C.A := 255;
    C.R := Round(Base.R * F);
    C.G := Round(Base.G * F);
    C.B := Round(Base.B * F);
    Canvas.Fill.Color := C.Color;
    if Vertical then
      Canvas.FillRect(RectF(R.Left, R.Bottom - (I + 1) * R.Height / Steps - 0.5, R.Right,
        R.Bottom - I * R.Height / Steps), 0, 0, [], 1)
    else
      Canvas.FillRect(RectF(R.Left + I * R.Width / Steps, R.Top,
        R.Left + (I + 1) * R.Width / Steps + 0.5, R.Bottom), 0, 0, [], 1);
  end;
  Frame(Canvas, R, ColFrame);
end;

(* up-pointing triangle with its tip at (X, Y) *)
procedure DrawHandle(Canvas: TCanvas; X, Y: Single; Fill, Outline: TAlphaColor);
var
  P: TPolygon;
begin
  SetLength(P, 4);
  P[0] := PointF(X, Y);
  P[1] := PointF(X + 6, Y + 11);
  P[2] := PointF(X - 6, Y + 11);
  P[3] := P[0];
  Canvas.Fill.Kind := TBrushKind.Solid;
  Canvas.Fill.Color := Fill;
  Canvas.FillPolygon(P, 1);
  Canvas.Stroke.Kind := TBrushKind.Solid;
  Canvas.Stroke.Color := Outline;
  Canvas.Stroke.Thickness := 1;
  Canvas.DrawPolygon(P, 1);
end;

function ActiveEditable(Host: TFPHost): Boolean;
begin
  Result := False;
  if (Host.Doc = nil) or (Host.Doc.Active = nil) then Exit;
  if Host.Doc.Active.Locked then
  begin
    Host.SetStatus('The active object is locked');
    Exit;
  end;
  Result := True;
end;

(* ====================================================================== *)
(* live preview on the active object                                      *)
(* ====================================================================== *)

type
  TToneSession = class
  private
    FHost: TFPHost;
    FObj: TImgObject;
    FBackup: TRaster;
    FMask: TMask;
    FDirty: Boolean;
    (* hibit: tables used instead of the 8-bit ones in a 16-bit document *)
    FHiLuts: THiLuts;
    FHasHi: Boolean;
  public
    constructor Create(AHost: TFPHost);
    destructor Destroy; override;
    procedure Preview(const L: TToneLuts);
    procedure Revert;
    procedure Commit(const L: TToneLuts; const UndoName: string);
    (* macro-recordable commit: restores the original pixels and runs the
       ImgMacro command Id with P (which applies the same tables) *)
    procedure CommitCmd(const L: TToneLuts; const Id: string; P: TMacroParams;
      const UndoName: string);
    procedure SetHiLuts(const H: THiLuts); (* hibit: call before Commit *)
    property Backup: TRaster read FBackup;
    property Mask: TMask read FMask;
    property Obj: TImgObject read FObj;
  end;

constructor TToneSession.Create(AHost: TFPHost);
begin
  inherited Create;
  FHost := AHost;
  FObj := FHost.Doc.Active;
  FBackup := FObj.Raster.Clone;
  if FHost.Doc.HasSelection then FMask := FHost.Doc.Mask else FMask := nil;
  Inc(HiSyncHold); (* hibit: the preview is not an 8-bit edit *)
end;

destructor TToneSession.Destroy;
begin
  Dec(HiSyncHold); (* hibit *)
  FBackup.Free;
  inherited;
end;

(* hibit *)
procedure TToneSession.SetHiLuts(const H: THiLuts);
begin
  FHiLuts := H;
  FHasHi := True;
end;

procedure TToneSession.Preview(const L: TToneLuts);
begin
  FObj.Raster.Assign(FBackup);
  ApplyToneLuts(FObj.Raster, FMask, FObj.Left, FObj.Top, L);
  FDirty := True;
  FHost.DocChanged;
end;

procedure TToneSession.Revert;
begin
  if not FDirty then Exit;
  FObj.Raster.Assign(FBackup);
  FDirty := False;
  FHost.DocChanged;
end;

procedure TToneSession.Commit(const L: TToneLuts; const UndoName: string);
begin
  FObj.Raster.Assign(FBackup);
  FDirty := False;
  if LutsAreIdentity(L) then
  begin
    FHost.DocChanged;
    Exit;
  end;
  FHost.Undo.Push(UndoName);
  if FHasHi and HiDocIs16(FHost.Doc) then
    HiApplyLutsToObject(FHost.Doc, FObj, FHiLuts) (* hibit: 16 bits *)
  else
    ApplyToneLuts(FObj.Raster, FMask, FObj.Left, FObj.Top, L);
  FHost.Doc.Changed;
  FHost.DocChanged;
end;

procedure TToneSession.CommitCmd(const L: TToneLuts; const Id: string; P: TMacroParams;
  const UndoName: string);
begin
  FObj.Raster.Assign(FBackup);
  FDirty := False;
  if LutsAreIdentity(L) then
  begin
    FHost.DocChanged;
    Exit;
  end;
  FHost.RunCommand(Id, P, UndoName);
end;

(* ====================================================================== *)
(* shared dialog base                                                      *)
(* ====================================================================== *)

type
  TToneDlg = class(TForm)
  protected
    FHost: TFPHost;
    FUpdating: Boolean;
    function AddLabel(const AText: string; X, Y, W: Single): TLabel;
    function AddButton(const AText: string; X, Y, W: Single; AResult: TModalResult): TButton;
    function AddSpin(X, Y, W: Single; AMin, AMax, AValue: Double; Digits: Integer): TSpinBox;
    function AddCombo(X, Y, W: Single; const Items: array of string; Index: Integer): TComboBox;
    function AddCheck(const AText: string; X, Y, W: Single; Checked: Boolean): TCheckBox;
  public
    constructor CreateTone(AHost: TFPHost; const ACaption: string; W, H: Integer);
  end;

constructor TToneDlg.CreateTone(AHost: TFPHost; const ACaption: string; W, H: Integer);
begin
  inherited CreateNew(nil);
  FHost := AHost;
  Caption := ACaption;
  BorderStyle := TFmxFormBorderStyle.Single;
  BorderIcons := [TBorderIcon.biSystemMenu];
  Position := TFormPosition.MainFormCenter;
  ClientWidth := W;
  ClientHeight := H;
end;

function TToneDlg.AddLabel(const AText: string; X, Y, W: Single): TLabel;
begin
  Result := TLabel.Create(Self);
  Result.Parent := Self;
  Result.SetBounds(X, Y, W, 22);
  Result.Text := AText;
end;

function TToneDlg.AddButton(const AText: string; X, Y, W: Single; AResult: TModalResult): TButton;
begin
  Result := TButton.Create(Self);
  Result.Parent := Self;
  Result.SetBounds(X, Y, W, 28);
  Result.Text := AText;
  Result.ModalResult := AResult;
end;

function TToneDlg.AddSpin(X, Y, W: Single; AMin, AMax, AValue: Double; Digits: Integer): TSpinBox;
begin
  Result := TSpinBox.Create(Self);
  Result.Parent := Self;
  Result.SetBounds(X, Y, W, 24);
  if Digits > 0 then
  begin
    (* set by name: the enum type's unit differs between Delphi versions *)
    try
      SetEnumProp(Result, 'ValueType', 'Float');
    except
      on E: Exception do ;
    end;
    Result.DecimalDigits := Digits;
    Result.Increment := 0.05;
  end;
  Result.Min := AMin;
  Result.Max := AMax;
  Result.Value := AValue;
end;

function TToneDlg.AddCombo(X, Y, W: Single; const Items: array of string; Index: Integer): TComboBox;
var
  I: Integer;
begin
  Result := TComboBox.Create(Self);
  Result.Parent := Self;
  Result.SetBounds(X, Y, W, 24);
  for I := 0 to High(Items) do Result.Items.Add(Items[I]);
  Result.ItemIndex := Index;
end;

function TToneDlg.AddCheck(const AText: string; X, Y, W: Single; Checked: Boolean): TCheckBox;
begin
  Result := TCheckBox.Create(Self);
  Result.Parent := Self;
  Result.SetBounds(X, Y, W, 22);
  Result.Text := AText;
  Result.IsChecked := Checked;
end;

(* ====================================================================== *)
(* Curves                                                                  *)
(* ====================================================================== *)

type
  TCurvesDlg = class(TToneDlg)
  private
    FSession: TToneSession;
    FHist: TToneHistograms;
    FSet: TCurveSet;
    FChan: TToneChannel;
    FSel: Integer;
    FDragging, FDragOff: Boolean;
    FBox: TPaintBox;
    FChanCombo: TComboBox;
    FInSpin, FOutSpin: TSpinBox;
    FReadout: TLabel;
    FPreview: TCheckBox;
    FTimer: TTimer;
    function PlotRect: TRectF;
    function ToScreenX(V: Single): Single;
    function ToScreenY(V: Single): Single;
    function FromScreenX(X: Single): Integer;
    function FromScreenY(Y: Single): Integer;
    function ShownPoints(C: TToneChannel): TCurvePoints;
    procedure CurrentLuts(out L: TToneLuts);
    function CurrentHiLuts: THiLuts; (* hibit *)
    procedure Changed;
    procedure SyncSpins;
    procedure BoxPaint(Sender: TObject; Canvas: TCanvas);
    procedure BoxDown(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Single);
    procedure BoxMove(Sender: TObject; Shift: TShiftState; X, Y: Single);
    procedure BoxUp(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Single);
    procedure BoxLeave(Sender: TObject);
    procedure ChanChange(Sender: TObject);
    procedure SpinChange(Sender: TObject);
    procedure ResetClick(Sender: TObject);
    procedure LoadClick(Sender: TObject);
    procedure SaveClick(Sender: TObject);
    procedure PreviewClick(Sender: TObject);
    procedure TimerTick(Sender: TObject);
    procedure DlgKeyDown(Sender: TObject; var Key: Word; var KeyChar: Char; Shift: TShiftState);
  private
    FLive: TCurvesLiveProc; (* adjustment layers: preview through a callback *)
  public
    constructor CreateCurves(AHost: TFPHost; ALive: TCurvesLiveProc = nil);
    procedure InitLive(const ACaption: string; const Hist: TToneHistograms; const S: TCurveSet);
    destructor Destroy; override;
    procedure Finish(Ok: Boolean);
  end;

const
  CurveBoxSize = 344;
  CurvePlotL = 18;
  CurvePlotT = 4;
  CurvePlotSize = 320;

constructor TCurvesDlg.CreateCurves(AHost: TFPHost; ALive: TCurvesLiveProc);
var
  B: TButton;
  X: Single;
begin
  CreateTone(AHost, 'Curves', 560, 470);
  FLive := ALive;
  HistogramClear(FHist);
  if not Assigned(FLive) then
  begin
    FSession := TToneSession.Create(AHost);
    HistogramAdd(FHist, FSession.Backup, FSession.Mask, FSession.Obj.Left, FSession.Obj.Top);
  end;
  CurveSetReset(FSet);
  FChan := tcMaster;
  FSel := -1;

  AddLabel('Channel:', 16, 12, 60);
  FChanCombo := AddCombo(80, 10, 150, ToneChannelNames, 0);
  FChanCombo.OnChange := ChanChange;

  FBox := TPaintBox.Create(Self);
  FBox.Parent := Self;
  FBox.SetBounds(16, 42, CurveBoxSize, CurveBoxSize);
  FBox.AutoCapture := True;
  FBox.HitTest := True;
  FBox.OnPaint := BoxPaint;
  FBox.OnMouseDown := BoxDown;
  FBox.OnMouseMove := BoxMove;
  FBox.OnMouseUp := BoxUp;
  FBox.OnMouseLeave := BoxLeave;

  AddLabel('Input:', 16, 396, 44);
  FInSpin := AddSpin(60, 394, 80, 0, 255, 0, 0);
  FInSpin.OnChange := SpinChange;
  AddLabel('Output:', 156, 396, 50);
  FOutSpin := AddSpin(206, 394, 80, 0, 255, 0, 0);
  FOutSpin.OnChange := SpinChange;
  FReadout := AddLabel('', 16, 426, 344);
  FReadout.Text := 'Click to add a point; drag a point off the graph to remove it.';

  X := 384;
  B := AddButton('OK', X, 42, 156, mrOk);
  B.Default := True;
  B := AddButton('Cancel', X, 76, 156, mrCancel);
  B.Cancel := True;
  B := AddButton('Reset', X, 124, 156, mrNone);
  B.OnClick := ResetClick;
  B := AddButton('Load...', X, 158, 156, mrNone);
  B.OnClick := LoadClick;
  B := AddButton('Save...', X, 192, 156, mrNone);
  B.OnClick := SaveClick;
  FPreview := AddCheck('Preview', X, 236, 156, True);
  FPreview.OnChange := PreviewClick;
  if (FSession <> nil) and (FSession.Mask <> nil) then
    AddLabel('Applies to the selection', X, 266, 170);

  FTimer := TTimer.Create(Self);
  FTimer.Interval := 40;
  FTimer.Enabled := False;
  FTimer.OnTimer := TimerTick;
  OnKeyDown := DlgKeyDown;
  SyncSpins;
end;

destructor TCurvesDlg.Destroy;
begin
  FSession.Free;
  inherited;
end;

function TCurvesDlg.PlotRect: TRectF;
begin
  Result := RectF(CurvePlotL, CurvePlotT, CurvePlotL + CurvePlotSize, CurvePlotT + CurvePlotSize);
end;

function TCurvesDlg.ToScreenX(V: Single): Single;
begin
  Result := CurvePlotL + V / 255 * CurvePlotSize;
end;

function TCurvesDlg.ToScreenY(V: Single): Single;
begin
  Result := CurvePlotT + CurvePlotSize - V / 255 * CurvePlotSize;
end;

function TCurvesDlg.FromScreenX(X: Single): Integer;
begin
  Result := EnsureRange(Round((X - CurvePlotL) / CurvePlotSize * 255), 0, 255);
end;

function TCurvesDlg.FromScreenY(Y: Single): Integer;
begin
  Result := EnsureRange(Round((CurvePlotT + CurvePlotSize - Y) / CurvePlotSize * 255), 0, 255);
end;

function TCurvesDlg.ShownPoints(C: TToneChannel): TCurvePoints;
begin
  Result := Copy(FSet.Points[C]);
  if (C = FChan) and FDragOff and (FSel >= 0) then CurveDeletePoint(Result, FSel);
end;

procedure TCurvesDlg.CurrentLuts(out L: TToneLuts);
var
  S: TCurveSet;
  C: TToneChannel;
begin
  for C := Low(TToneChannel) to High(TToneChannel) do S.Points[C] := ShownPoints(C);
  CurveSetToLuts(S, L);
end;

(* hibit *)
function TCurvesDlg.CurrentHiLuts: THiLuts;
var
  S: TCurveSet;
  C: TToneChannel;
begin
  for C := Low(TToneChannel) to High(TToneChannel) do S.Points[C] := ShownPoints(C);
  HiCurveSetToLuts(S, Result);
end;

procedure TCurvesDlg.Changed;
begin
  FBox.Repaint;
  FTimer.Enabled := False;
  FTimer.Enabled := True;
end;

procedure TCurvesDlg.InitLive(const ACaption: string; const Hist: TToneHistograms;
  const S: TCurveSet);
var
  C: TToneChannel;
begin
  Caption := ACaption;
  FHist := Hist;
  for C := Low(TToneChannel) to High(TToneChannel) do FSet.Points[C] := Copy(S.Points[C]);
  FSel := -1;
  SyncSpins;
  FBox.Repaint;
end;

procedure TCurvesDlg.TimerTick(Sender: TObject);
var
  L: TToneLuts;
  S: TCurveSet;
  C: TToneChannel;
begin
  FTimer.Enabled := False;
  if Assigned(FLive) then
  begin
    if FPreview.IsChecked then
      for C := Low(TToneChannel) to High(TToneChannel) do S.Points[C] := ShownPoints(C)
    else
      CurveSetReset(S);
    FLive(S);
    Exit;
  end;
  if FPreview.IsChecked then
  begin
    CurrentLuts(L);
    FSession.Preview(L);
  end
  else
    FSession.Revert;
end;

procedure TCurvesDlg.SyncSpins;
var
  P: TCurvePoints;
begin
  FUpdating := True;
  try
    P := FSet.Points[FChan];
    FInSpin.Enabled := (FSel >= 0) and (FSel <= High(P));
    FOutSpin.Enabled := FInSpin.Enabled;
    if FInSpin.Enabled then
    begin
      FInSpin.Value := P[FSel].X;
      FOutSpin.Value := P[FSel].Y;
    end;
  finally
    FUpdating := False;
  end;
end;

procedure TCurvesDlg.BoxPaint(Sender: TObject; Canvas: TCanvas);
var
  R: TRectF;
  I: Integer;
  C: TToneChannel;
  P: TCurvePoints;
  Path: TPathData;
  X: Single;
  Sz: Single;
  Col: TAlphaColor;

  procedure DrawCurve(Ch: TToneChannel; Color: TAlphaColor; Thick: Single);
  var
    K: Integer;
    Pts: TCurvePoints;
    V: Single;
  begin
    Pts := ShownPoints(Ch);
    Path := TPathData.Create;
    try
      for K := 0 to CurvePlotSize do
      begin
        V := EnsureRange(EvalCurve(Pts, K / CurvePlotSize * 255), 0, 255);
        if K = 0 then Path.MoveTo(PointF(CurvePlotL + K, ToScreenY(V)))
        else Path.LineTo(PointF(CurvePlotL + K, ToScreenY(V)));
      end;
      Canvas.Stroke.Kind := TBrushKind.Solid;
      Canvas.Stroke.Color := Color;
      Canvas.Stroke.Thickness := Thick;
      Canvas.DrawPath(Path, 1);
    finally
      Path.Free;
    end;
  end;

begin
  R := PlotRect;
  FillR(Canvas, RectF(0, 0, FBox.Width, FBox.Height), $FFF0F0F0);
  FillR(Canvas, R, ColBack);
  Col := ChannelColor(FChan);
  if FChan = tcMaster then DrawBins(Canvas, R, FHist.Lum, ColHist)
  else DrawBins(Canvas, R, HistForChannel(FHist, FChan), Col, 0.28);
  (* quarter grid *)
  for I := 1 to 3 do
  begin
    X := Round(CurvePlotL + I * CurvePlotSize / 4) + 0.5;
    Line(Canvas, X, R.Top, X, R.Bottom, ColGrid);
    X := Round(CurvePlotT + I * CurvePlotSize / 4) + 0.5;
    Line(Canvas, R.Left, X, R.Right, X, ColGrid);
  end;
  Line(Canvas, R.Left, R.Bottom, R.Right, R.Top, ColGrid);
  Frame(Canvas, R, ColFrame);
  (* ramps along the axes *)
  DrawRamp(Canvas, RectF(4, R.Top, 12, R.Bottom), Col, True);
  DrawRamp(Canvas, RectF(R.Left, R.Bottom + 6, R.Right, R.Bottom + 14), Col, False);
  (* the other colour curves faintly, when changed *)
  if FChan = tcMaster then
    for C := tcRed to tcBlue do
      if not CurveIsIdentity(FSet.Points[C]) then DrawCurve(C, ChannelColor(C), 1);
  DrawCurve(FChan, Col, 2);
  P := ShownPoints(FChan);
  for I := 0 to High(P) do
  begin
    if (I = FSel) and not FDragOff then Sz := 5 else Sz := 3.5;
    if (I = FSel) and not FDragOff then
      FillR(Canvas, RectF(ToScreenX(P[I].X) - Sz, ToScreenY(P[I].Y) - Sz,
        ToScreenX(P[I].X) + Sz, ToScreenY(P[I].Y) + Sz), ColSel)
    else
    begin
      FillR(Canvas, RectF(ToScreenX(P[I].X) - Sz, ToScreenY(P[I].Y) - Sz,
        ToScreenX(P[I].X) + Sz, ToScreenY(P[I].Y) + Sz), ColBack);
      Frame(Canvas, RectF(ToScreenX(P[I].X) - Sz, ToScreenY(P[I].Y) - Sz,
        ToScreenX(P[I].X) + Sz + 1, ToScreenY(P[I].Y) + Sz + 1), ColPoint);
    end;
  end;
end;

procedure TCurvesDlg.BoxDown(Sender: TObject; Button: TMouseButton; Shift: TShiftState;
  X, Y: Single);
var
  P: TCurvePoints;
  I, Best: Integer;
  D, BestD: Single;
  VX: Integer;
begin
  if Button <> TMouseButton.mbLeft then Exit;
  P := FSet.Points[FChan];
  Best := -1;
  BestD := 9;
  for I := 0 to High(P) do
  begin
    D := Sqrt(Sqr(ToScreenX(P[I].X) - X) + Sqr(ToScreenY(P[I].Y) - Y));
    if D < BestD then
    begin
      BestD := D;
      Best := I;
    end;
  end;
  if Best < 0 then
  begin
    if not PlotRect.Contains(PointF(X, Y)) then Exit;
    VX := FromScreenX(X);
    (* a click near the curve snaps onto it, otherwise the point goes where clicked *)
    if Abs(ToScreenY(EvalCurve(P, VX)) - Y) <= 6 then
      Best := CurveAddPoint(FSet.Points[FChan], VX, Round(EvalCurve(P, VX)))
    else
      Best := CurveAddPoint(FSet.Points[FChan], VX, FromScreenY(Y));
  end;
  FSel := Best;
  FDragging := True;
  FDragOff := False;
  SyncSpins;
  Changed;
end;

procedure TCurvesDlg.BoxMove(Sender: TObject; Shift: TShiftState; X, Y: Single);
var
  P: TCurvePoints;
  VX, VY, Lo, Hi: Integer;
  R: TRectF;
  Off: Boolean;
begin
  VX := FromScreenX(X);
  if not FDragging then
  begin
    if PlotRect.Contains(PointF(X, Y)) then
      FReadout.Text := Format('Input: %d   Output: %d',
        [VX, EnsureRange(Round(EvalCurve(ShownPoints(FChan), VX)), 0, 255)]);
    Exit;
  end;
  P := FSet.Points[FChan];
  if (FSel < 0) or (FSel > High(P)) then Exit;
  R := PlotRect;
  InflateRect(R, 24, 24);
  Off := (not R.Contains(PointF(X, Y))) and (Length(P) > 2);
  if Off <> FDragOff then
  begin
    FDragOff := Off;
    if Off then FReadout.Text := 'Release to remove the point';
  end;
  if not FDragOff then
  begin
    if FSel > 0 then Lo := P[FSel - 1].X + 1 else Lo := 0;
    if FSel < High(P) then Hi := P[FSel + 1].X - 1 else Hi := 255;
    VX := EnsureRange(VX, Lo, Hi);
    VY := FromScreenY(Y);
    FSet.Points[FChan][FSel].X := VX;
    FSet.Points[FChan][FSel].Y := VY;
    FReadout.Text := Format('Input: %d   Output: %d', [VX, VY]);
    SyncSpins;
  end;
  Changed;
end;

procedure TCurvesDlg.BoxUp(Sender: TObject; Button: TMouseButton; Shift: TShiftState;
  X, Y: Single);
begin
  if not FDragging then Exit;
  FDragging := False;
  if FDragOff then
  begin
    CurveDeletePoint(FSet.Points[FChan], FSel);
    FSel := -1;
    FDragOff := False;
    FReadout.Text := 'Point removed';
  end;
  SyncSpins;
  Changed;
end;

procedure TCurvesDlg.BoxLeave(Sender: TObject);
begin
  if not FDragging then
    FReadout.Text := 'Click to add a point; drag a point off the graph to remove it.';
end;

procedure TCurvesDlg.ChanChange(Sender: TObject);
begin
  if FChanCombo.ItemIndex < 0 then Exit;
  FChan := TToneChannel(FChanCombo.ItemIndex);
  FSel := -1;
  SyncSpins;
  FBox.Repaint;
end;

procedure TCurvesDlg.SpinChange(Sender: TObject);
var
  P: TCurvePoints;
  Lo, Hi: Integer;
begin
  if FUpdating then Exit;
  P := FSet.Points[FChan];
  if (FSel < 0) or (FSel > High(P)) then Exit;
  if FSel > 0 then Lo := P[FSel - 1].X + 1 else Lo := 0;
  if FSel < High(P) then Hi := P[FSel + 1].X - 1 else Hi := 255;
  FSet.Points[FChan][FSel].X := EnsureRange(Round(FInSpin.Value), Lo, Hi);
  FSet.Points[FChan][FSel].Y := EnsureRange(Round(FOutSpin.Value), 0, 255);
  Changed;
end;

procedure TCurvesDlg.ResetClick(Sender: TObject);
begin
  CurveSetReset(FSet);
  FSel := -1;
  SyncSpins;
  Changed;
end;

procedure TCurvesDlg.LoadClick(Sender: TObject);
var
  D: TOpenDialog;
  S: TCurveSet;
begin
  D := TOpenDialog.Create(nil);
  try
    D.Filter := 'Curves preset (*.crv)|*.crv|All files (*.*)|*.*';
    D.InitialDir := FHost.SettingsDir;
    if not D.Execute then Exit;
    try
      if not CurveSetLoadFromFile(S, D.FileName) then
      begin
        ShowMessage('Not a curves preset: ' + ExtractFileName(D.FileName));
        Exit;
      end;
    except
      on E: Exception do
      begin
        ShowMessage(E.Message);
        Exit;
      end;
    end;
    FSet := S;
    FSel := -1;
    SyncSpins;
    Changed;
  finally
    D.Free;
  end;
end;

procedure TCurvesDlg.SaveClick(Sender: TObject);
var
  D: TSaveDialog;
  FN: string;
begin
  D := TSaveDialog.Create(nil);
  try
    D.Filter := 'Curves preset (*.crv)|*.crv';
    D.DefaultExt := 'crv';
    D.InitialDir := FHost.SettingsDir;
    if not D.Execute then Exit;
    FN := D.FileName;
    if ExtractFileExt(FN) = '' then FN := FN + '.crv';
    try
      CurveSetSaveToFile(FSet, FN);
    except
      on E: Exception do ShowMessage(E.Message);
    end;
  finally
    D.Free;
  end;
end;

procedure TCurvesDlg.PreviewClick(Sender: TObject);
begin
  Changed;
end;

procedure TCurvesDlg.DlgKeyDown(Sender: TObject; var Key: Word; var KeyChar: Char;
  Shift: TShiftState);
begin
  if (Key = vkDelete) and (FSel >= 0) and (Length(FSet.Points[FChan]) > 2) and
    not FDragging and not (FInSpin.IsFocused or FOutSpin.IsFocused) then
  begin
    CurveDeletePoint(FSet.Points[FChan], FSel);
    FSel := -1;
    SyncSpins;
    Changed;
    Key := 0;
  end;
end;

procedure TCurvesDlg.Finish(Ok: Boolean);
var
  L: TToneLuts;
  P: TMacroParams;
begin
  FTimer.Enabled := False;
  FDragOff := False;
  if Ok then
  begin
    CurrentLuts(L);
    P := TMacroParams.Create;
    try
      CurveSetToParams(FSet, P);
      FSession.CommitCmd(L, 'tone.curves', P, 'Curves');
    finally
      P.Free;
    end;
  end
  else
    FSession.Revert;
end;

procedure CmdCurves(Host: TFPHost);
var
  Dlg: TCurvesDlg;
begin
  if not ActiveEditable(Host) then Exit;
  Dlg := TCurvesDlg.CreateCurves(Host);
  try
    Dlg.Finish(Dlg.ShowModal = mrOk);
  finally
    Dlg.Free;
  end;
end;

(* ====================================================================== *)
(* Levels                                                                  *)
(* ====================================================================== *)

type
  TLevelsDrag = (ldNone, ldInBlack, ldGamma, ldInWhite, ldOutBlack, ldOutWhite);

  TLevelsDlg = class(TToneDlg)
  private
    FSession: TToneSession;
    FHist: TToneHistograms;
    FSet: TLevelsSet;
    FChan: TToneChannel;
    FDrag: TLevelsDrag;
    FInBox, FOutBox: TPaintBox;
    FChanCombo, FAutoCombo: TComboBox;
    FInB, FGam, FInW, FOutB, FOutW, FClip: TSpinBox;
    FPreview: TCheckBox;
    FInfo: TLabel;
    FTimer: TTimer;
    function SX(V: Single): Single;
    function VFromX(X: Single): Single;
    procedure Changed;
    procedure SyncSpins;
    procedure InPaint(Sender: TObject; Canvas: TCanvas);
    procedure OutPaint(Sender: TObject; Canvas: TCanvas);
    procedure InDown(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Single);
    procedure OutDown(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Single);
    procedure BoxMove(Sender: TObject; Shift: TShiftState; X, Y: Single);
    procedure BoxUp(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Single);
    procedure ChanChange(Sender: TObject);
    procedure SpinChange(Sender: TObject);
    procedure ResetClick(Sender: TObject);
    procedure AutoClick(Sender: TObject);
    procedure PreviewClick(Sender: TObject);
    procedure TimerTick(Sender: TObject);
  private
    FLive: TLevelsLiveProc; (* adjustment layers: preview through a callback *)
  public
    constructor CreateLevels(AHost: TFPHost; ALive: TLevelsLiveProc = nil);
    procedure InitLive(const ACaption: string; const Hist: TToneHistograms; const S: TLevelsSet);
    destructor Destroy; override;
    procedure Finish(Ok: Boolean);
  end;

const
  LvW = 420;          (* paint box width *)
  LvPad = 10;         (* plot inset left/right so handles fit *)
  LvHistH = 150;
  LvInH = 194;
  LvOutH = 40;

constructor TLevelsDlg.CreateLevels(AHost: TFPHost; ALive: TLevelsLiveProc);
var
  B: TButton;
  X, Y: Single;
begin
  CreateTone(AHost, 'Levels', 640, 432);
  FLive := ALive;
  HistogramClear(FHist);
  if not Assigned(FLive) then
  begin
    FSession := TToneSession.Create(AHost);
    HistogramAdd(FHist, FSession.Backup, FSession.Mask, FSession.Obj.Left, FSession.Obj.Top);
  end;
  LevelsSetReset(FSet);
  FChan := tcMaster;

  AddLabel('Channel:', 16, 12, 60);
  FChanCombo := AddCombo(80, 10, 150, ToneChannelNames, 0);
  FChanCombo.OnChange := ChanChange;
  FInfo := AddLabel('', 250, 12, 300);

  AddLabel('Input levels', 16, 40, 200);
  FInBox := TPaintBox.Create(Self);
  FInBox.Parent := Self;
  FInBox.SetBounds(16, 62, LvW, LvInH);
  FInBox.AutoCapture := True;
  FInBox.HitTest := True;
  FInBox.OnPaint := InPaint;
  FInBox.OnMouseDown := InDown;
  FInBox.OnMouseMove := BoxMove;
  FInBox.OnMouseUp := BoxUp;

  Y := 62 + LvInH + 6;
  FInB := AddSpin(16, Y, 76, 0, 254, 0, 0);
  FGam := AddSpin(16 + LvW / 2 - 40, Y, 80, MinGamma, MaxGamma, 1, 2);
  FInW := AddSpin(16 + LvW - 76, Y, 76, 1, 255, 255, 0);

  AddLabel('Output levels', 16, Y + 36, 200);
  FOutBox := TPaintBox.Create(Self);
  FOutBox.Parent := Self;
  FOutBox.SetBounds(16, Y + 58, LvW, LvOutH);
  FOutBox.AutoCapture := True;
  FOutBox.HitTest := True;
  FOutBox.OnPaint := OutPaint;
  FOutBox.OnMouseDown := OutDown;
  FOutBox.OnMouseMove := BoxMove;
  FOutBox.OnMouseUp := BoxUp;
  FOutB := AddSpin(16, Y + 58 + LvOutH + 6, 76, 0, 255, 0, 0);
  FOutW := AddSpin(16 + LvW - 76, Y + 58 + LvOutH + 6, 76, 0, 255, 255, 0);

  FInB.OnChange := SpinChange;
  FGam.OnChange := SpinChange;
  FInW.OnChange := SpinChange;
  FOutB.OnChange := SpinChange;
  FOutW.OnChange := SpinChange;

  X := 460;
  B := AddButton('OK', X, 62, 164, mrOk);
  B.Default := True;
  B := AddButton('Cancel', X, 96, 164, mrCancel);
  B.Cancel := True;
  B := AddButton('Reset', X, 144, 164, mrNone);
  B.OnClick := ResetClick;
  B := AddButton('Auto', X, 192, 164, mrNone);
  B.OnClick := AutoClick;
  FAutoCombo := AddCombo(X, 226, 164, ['Per channel', 'Contrast only', 'Color balance'], 2);
  AddLabel('Clip %', X, 258, 50);
  FClip := AddSpin(X + 56, 256, 108, 0, 10, DefaultAutoClip, 2);
  FPreview := AddCheck('Preview', X, 300, 164, True);
  FPreview.OnChange := PreviewClick;
  if (FSession <> nil) and (FSession.Mask <> nil) then
    AddLabel('Applies to the selection', X, 330, 170);

  FTimer := TTimer.Create(Self);
  FTimer.Interval := 40;
  FTimer.Enabled := False;
  FTimer.OnTimer := TimerTick;
  SyncSpins;
end;

destructor TLevelsDlg.Destroy;
begin
  FSession.Free;
  inherited;
end;

function TLevelsDlg.SX(V: Single): Single;
begin
  Result := LvPad + V / 255 * (LvW - 2 * LvPad);
end;

function TLevelsDlg.VFromX(X: Single): Single;
begin
  Result := EnsureRange((X - LvPad) / (LvW - 2 * LvPad) * 255, 0, 255);
end;

procedure TLevelsDlg.Changed;
begin
  FInBox.Repaint;
  FOutBox.Repaint;
  FTimer.Enabled := False;
  FTimer.Enabled := True;
end;

procedure TLevelsDlg.InitLive(const ACaption: string; const Hist: TToneHistograms;
  const S: TLevelsSet);
begin
  Caption := ACaption;
  FHist := Hist;
  FSet := S;
  SyncSpins;
  FInBox.Repaint;
  FOutBox.Repaint;
end;

procedure TLevelsDlg.TimerTick(Sender: TObject);
var
  L: TToneLuts;
  S: TLevelsSet;
begin
  FTimer.Enabled := False;
  if Assigned(FLive) then
  begin
    if FPreview.IsChecked then S := FSet else LevelsSetReset(S);
    FLive(S);
    Exit;
  end;
  if FPreview.IsChecked then
  begin
    LevelsSetToLuts(FSet, L);
    FSession.Preview(L);
  end
  else
    FSession.Revert;
end;

procedure TLevelsDlg.SyncSpins;
var
  P: TLevelsParams;
  Cnt: Int64;
  Mean, Med, Sd: Double;
begin
  FUpdating := True;
  try
    P := FSet[FChan];
    FInB.Value := P.InBlack;
    FGam.Value := P.Gamma;
    FInW.Value := P.InWhite;
    FOutB.Value := P.OutBlack;
    FOutW.Value := P.OutWhite;
  finally
    FUpdating := False;
  end;
  HistogramStats(HistForChannel(FHist, FChan), Cnt, Mean, Med, Sd);
  FInfo.Text := Format('Mean %.1f   Median %.0f', [Mean, Med]);
end;

procedure TLevelsDlg.InPaint(Sender: TObject; Canvas: TCanvas);
var
  R: TRectF;
  P: TLevelsParams;
  Col: TAlphaColor;
  Y: Single;
begin
  P := FSet[FChan];
  FillR(Canvas, RectF(0, 0, FInBox.Width, FInBox.Height), $FFF0F0F0);
  R := RectF(LvPad, 2, LvW - LvPad, 2 + LvHistH);
  FillR(Canvas, R, ColBack);
  Col := ChannelColor(FChan);
  if FChan = tcMaster then DrawBins(Canvas, R, FHist.Lum, $FF404040)
  else DrawBins(Canvas, R, HistForChannel(FHist, FChan), Col, 0.85);
  (* shade the clipped ends *)
  Canvas.Fill.Color := $FF000000;
  if P.InBlack > 0 then
    Canvas.FillRect(RectF(R.Left, R.Top, SX(P.InBlack), R.Bottom), 0, 0, [], 0.10);
  if P.InWhite < 255 then
    Canvas.FillRect(RectF(SX(P.InWhite), R.Top, R.Right, R.Bottom), 0, 0, [], 0.10);
  Frame(Canvas, R, ColFrame);
  Y := R.Bottom + 6;
  DrawRamp(Canvas, RectF(LvPad, Y, LvW - LvPad, Y + 10), Col, False);
  Y := Y + 14;
  DrawHandle(Canvas, SX(P.InBlack), Y, $FF000000, $FF000000);
  DrawHandle(Canvas, SX(LevelsGammaPos(P)), Y, $FF909090, $FF303030);
  DrawHandle(Canvas, SX(P.InWhite), Y, $FFFFFFFF, $FF303030);
end;

procedure TLevelsDlg.OutPaint(Sender: TObject; Canvas: TCanvas);
var
  P: TLevelsParams;
begin
  P := FSet[FChan];
  FillR(Canvas, RectF(0, 0, FOutBox.Width, FOutBox.Height), $FFF0F0F0);
  DrawRamp(Canvas, RectF(LvPad, 4, LvW - LvPad, 18), ChannelColor(FChan), False);
  DrawHandle(Canvas, SX(P.OutBlack), 22, $FF000000, $FF000000);
  DrawHandle(Canvas, SX(P.OutWhite), 22, $FFFFFFFF, $FF303030);
end;

procedure TLevelsDlg.InDown(Sender: TObject; Button: TMouseButton; Shift: TShiftState;
  X, Y: Single);
var
  P: TLevelsParams;
  DB, DG, DW: Single;
begin
  if Button <> TMouseButton.mbLeft then Exit;
  P := FSet[FChan];
  DB := Abs(SX(P.InBlack) - X);
  DG := Abs(SX(LevelsGammaPos(P)) - X);
  DW := Abs(SX(P.InWhite) - X);
  (* nearest handle; ties (black and white together) go by side *)
  if (DG <= DB) and (DG <= DW) and (DG < 12) then FDrag := ldGamma
  else if (DB < DW) or ((DB = DW) and (X < SX(P.InBlack))) then FDrag := ldInBlack
  else FDrag := ldInWhite;
  BoxMove(Sender, Shift, X, Y);
end;

procedure TLevelsDlg.OutDown(Sender: TObject; Button: TMouseButton; Shift: TShiftState;
  X, Y: Single);
var
  P: TLevelsParams;
begin
  if Button <> TMouseButton.mbLeft then Exit;
  P := FSet[FChan];
  if Abs(SX(P.OutBlack) - X) <= Abs(SX(P.OutWhite) - X) then FDrag := ldOutBlack
  else FDrag := ldOutWhite;
  BoxMove(Sender, Shift, X, Y);
end;

procedure TLevelsDlg.BoxMove(Sender: TObject; Shift: TShiftState; X, Y: Single);
var
  V: Single;
  P: TLevelsParams;
begin
  if FDrag = ldNone then Exit;
  V := VFromX(X);
  P := FSet[FChan];
  case FDrag of
    ldInBlack: P.InBlack := EnsureRange(Round(V), 0, P.InWhite - 2);
    ldInWhite: P.InWhite := EnsureRange(Round(V), P.InBlack + 2, 255);
    ldGamma: P.Gamma := LevelsGammaFromPos(P, V);
    ldOutBlack: P.OutBlack := EnsureRange(Round(V), 0, 255);
    ldOutWhite: P.OutWhite := EnsureRange(Round(V), 0, 255);
  end;
  FSet[FChan] := P;
  SyncSpins;
  Changed;
end;

procedure TLevelsDlg.BoxUp(Sender: TObject; Button: TMouseButton; Shift: TShiftState;
  X, Y: Single);
begin
  FDrag := ldNone;
end;

procedure TLevelsDlg.ChanChange(Sender: TObject);
begin
  if FChanCombo.ItemIndex < 0 then Exit;
  FChan := TToneChannel(FChanCombo.ItemIndex);
  SyncSpins;
  FInBox.Repaint;
  FOutBox.Repaint;
end;

procedure TLevelsDlg.SpinChange(Sender: TObject);
var
  P: TLevelsParams;
begin
  if FUpdating then Exit;
  P := FSet[FChan];
  P.InBlack := Round(FInB.Value);
  P.InWhite := Round(FInW.Value);
  if P.InWhite < P.InBlack + 2 then
  begin
    if Sender = FInB then P.InBlack := Max(0, P.InWhite - 2)
    else P.InWhite := Min(255, P.InBlack + 2);
  end;
  P.Gamma := EnsureRange(FGam.Value, MinGamma, MaxGamma);
  P.OutBlack := Round(FOutB.Value);
  P.OutWhite := Round(FOutW.Value);
  FSet[FChan] := P;
  Changed;
end;

procedure TLevelsDlg.ResetClick(Sender: TObject);
begin
  LevelsSetReset(FSet);
  SyncSpins;
  Changed;
end;

procedure TLevelsDlg.AutoClick(Sender: TObject);
var
  K: TAutoTone;
begin
  case FAutoCombo.ItemIndex of
    0: K := atLevels;
    1: K := atContrast;
  else
    K := atColor;
  end;
  AutoToneLevels(FHist, K, FClip.Value, FSet);
  SyncSpins;
  if K <> atContrast then FInfo.Text := 'Auto: set in the Red, Green, Blue channels';
  Changed;
end;

procedure TLevelsDlg.PreviewClick(Sender: TObject);
begin
  Changed;
end;

procedure TLevelsDlg.Finish(Ok: Boolean);
var
  L: TToneLuts;
  P: TMacroParams;
begin
  FTimer.Enabled := False;
  if Ok then
  begin
    LevelsSetToLuts(FSet, L);
    P := TMacroParams.Create;
    try
      LevelsSetToParams(FSet, P);
      FSession.CommitCmd(L, 'tone.levels', P, 'Levels');
    finally
      P.Free;
    end;
  end
  else
    FSession.Revert;
end;

procedure CmdLevels(Host: TFPHost);
var
  Dlg: TLevelsDlg;
begin
  if not ActiveEditable(Host) then Exit;
  Dlg := TLevelsDlg.CreateLevels(Host);
  try
    Dlg.Finish(Dlg.ShowModal = mrOk);
  finally
    Dlg.Free;
  end;
end;

(* ---- adjustment layers ---- *)

function EditCurvesLive(Host: TFPHost; const ACaption: string; const Hist: TToneHistograms;
  var S: TCurveSet; Live: TCurvesLiveProc): Boolean;
var
  Dlg: TCurvesDlg;
  C: TToneChannel;
begin
  Dlg := TCurvesDlg.CreateCurves(Host, Live);
  try
    Dlg.InitLive(ACaption, Hist, S);
    Result := Dlg.ShowModal = mrOk;
    Dlg.FTimer.Enabled := False;
    if Result then
      for C := Low(TToneChannel) to High(TToneChannel) do S.Points[C] := Copy(Dlg.FSet.Points[C]);
  finally
    Dlg.Free;
  end;
end;

function EditLevelsLive(Host: TFPHost; const ACaption: string; const Hist: TToneHistograms;
  var S: TLevelsSet; Live: TLevelsLiveProc): Boolean;
var
  Dlg: TLevelsDlg;
begin
  Dlg := TLevelsDlg.CreateLevels(Host, Live);
  try
    Dlg.InitLive(ACaption, Hist, S);
    Result := Dlg.ShowModal = mrOk;
    Dlg.FTimer.Enabled := False;
    if Result then S := Dlg.FSet;
  finally
    Dlg.Free;
  end;
end;
(* ---- end adjustment layers ---- *)

(* ====================================================================== *)
(* Auto Enhance and the simple modes                                       *)
(* ====================================================================== *)

(* runs an ImgMacro command through the host (undo + macro recording) *)
function RunTone(Host: TFPHost; const Id: string; const NV: array of string;
  const UndoName: string): Boolean;
var
  P: TMacroParams;
  I: Integer;
begin
  P := TMacroParams.Create;
  try
    I := 0;
    while I < High(NV) do
    begin
      P.SetStr(NV[I], NV[I + 1]);
      Inc(I, 2);
    end;
    Result := Host.RunCommand(Id, P, UndoName);
  finally
    P.Free;
  end;
end;

procedure CmdAutoEnhance(Host: TFPHost);
var
  H: TToneHistograms;
  S: TLevelsSet;
  L: TToneLuts;
begin
  if not ActiveEditable(Host) then Exit;
  (* the same decision AutoToneObject makes, without touching the image *)
  ObjectHistogram(Host.Doc, Host.Doc.ActiveIndex, True, H);
  AutoToneLevels(H, atColor, DefaultAutoClip, S);
  LevelsSetToLuts(S, L);
  if LutsAreIdentity(L) then
  begin
    Host.SetStatus('Auto Enhance: the image already uses the full tonal range');
    Exit;
  end;
  if RunTone(Host, 'tone.auto', ['kind', 'color', 'clip', MacroFloatStr(DefaultAutoClip)],
    'Auto Enhance') then
    Host.SetStatus('Auto Enhance applied');
end;

procedure CmdGrayscale(Host: TFPHost);
begin
  if Host.Doc = nil then Exit;
  RunTone(Host, 'mode.grayscale', [], 'Grayscale');
end;

procedure CmdSepia(Host: TFPHost);
begin
  if Host.Doc = nil then Exit;
  RunTone(Host, 'mode.sepia', [], 'Sepia');
end;

(* ---- greyadj: back to an RGB document (the pixels stay as they are) ---- *)
procedure CmdModeRGB(Host: TFPHost);
begin
  if Host.Doc = nil then Exit;
  if not Host.Doc.GreyMode then
  begin
    Host.SetStatus('The image is already an RGB image');
    Exit;
  end;
  if RunTone(Host, 'mode.rgb', [], 'RGB Color') then
    Host.SetStatus('RGB Color: the image is saved in colour from now on');
end;
(* ---- end greyadj ---- *)

(* ---------- Black & White / Indexed Color dialog with a small preview ---------- *)

type
  TModeKind = (mkBlackWhite, mkIndexed);

  TModeDlg = class(TToneDlg)
  private
    FKind: TModeKind;
    FSource: TRaster;
    FImg: TImage;
    FTrack: TTrackBar;
    FValue: TSpinBox;
    FMethod: TComboBox;
    FInfo: TLabel;
    FTimer: TTimer;
    procedure Render;
    procedure TrackChange(Sender: TObject);
    procedure ValueChange(Sender: TObject);
    procedure OtherChange(Sender: TObject);
    procedure TimerTick(Sender: TObject);
  public
    constructor CreateMode(AHost: TFPHost; AKind: TModeKind);
    destructor Destroy; override;
    function Threshold: Byte;
    function Colors: Integer;
    function BWMethod: TBWMethod;
    function Dither: TGifDither;
  end;

var
  GLastThreshold: Integer = 128;
  GLastBWMethod: Integer = 2;
  GLastColors: Integer = 64;
  GLastDither: Integer = 2;

constructor TModeDlg.CreateMode(AHost: TFPHost; AKind: TModeKind);
var
  C: TRaster;
  B: TButton;
  Y: Single;
begin
  if AKind = mkBlackWhite then CreateTone(AHost, 'Black & White', 520, 360)
  else CreateTone(AHost, 'Indexed Color', 520, 360);
  FKind := AKind;
  C := TRaster.Create(0, 0);
  try
    AHost.Doc.Composite(C, False);
    FSource := DownscaleRaster(C, 300);
  finally
    C.Free;
  end;

  FImg := TImage.Create(Self);
  FImg.Parent := Self;
  FImg.SetBounds(16, 16, 300, 300);
  FImg.WrapMode := TImageWrapMode.Fit;

  Y := 16;
  if FKind = mkBlackWhite then
  begin
    AddLabel('Threshold', 332, Y, 170);
    FTrack := TTrackBar.Create(Self);
    FTrack.Parent := Self;
    FTrack.SetBounds(332, Y + 26, 92, 20);
    FTrack.Min := 0;
    FTrack.Max := 255;
    FTrack.Value := GLastThreshold;
    FTrack.OnChange := TrackChange;
    FValue := AddSpin(430, Y + 22, 76, 0, 255, GLastThreshold, 0);
    FValue.OnChange := ValueChange;
    AddLabel('Method', 332, Y + 62, 170);
    FMethod := AddCombo(332, Y + 86, 174, ['50% threshold', 'Pattern dither', 'Diffusion dither'],
      GLastBWMethod);
  end
  else
  begin
    AddLabel('Colors (2-256)', 332, Y, 170);
    FValue := AddSpin(332, Y + 24, 100, 2, 256, GLastColors, 0);
    FValue.OnChange := ValueChange;
    AddLabel('Dither', 332, Y + 62, 170);
    FMethod := AddCombo(332, Y + 86, 174, ['None', 'Pattern', 'Diffusion'], GLastDither);
  end;
  FMethod.OnChange := OtherChange;
  FInfo := AddLabel('', 332, Y + 124, 180);
  AddLabel('Applies to every object', 332, Y + 150, 180);

  B := AddButton('OK', ClientWidth - 190, ClientHeight - 40, 85, mrOk);
  B.Default := True;
  B := AddButton('Cancel', ClientWidth - 98, ClientHeight - 40, 85, mrCancel);
  B.Cancel := True;

  FTimer := TTimer.Create(Self);
  FTimer.Interval := 60;
  FTimer.Enabled := False;
  FTimer.OnTimer := TimerTick;
  Render;
end;

destructor TModeDlg.Destroy;
begin
  FSource.Free;
  inherited;
end;

function TModeDlg.Threshold: Byte;
begin
  Result := EnsureRange(Round(FValue.Value), 0, 255);
end;

function TModeDlg.Colors: Integer;
begin
  Result := EnsureRange(Round(FValue.Value), 2, 256);
end;

function TModeDlg.BWMethod: TBWMethod;
begin
  case FMethod.ItemIndex of
    0: Result := bwThreshold;
    1: Result := bwOrdered;
  else
    Result := bwFloydSteinberg;
  end;
end;

function TModeDlg.Dither: TGifDither;
begin
  case FMethod.ItemIndex of
    0: Result := gdNone;
    1: Result := gdOrdered;
  else
    Result := gdFloydSteinberg;
  end;
end;

procedure TModeDlg.Render;
var
  R: TRaster;
  N: Integer;
begin
  R := FSource.Clone;
  try
    if FKind = mkBlackWhite then
    begin
      RasterToBlackWhite(R, Threshold, BWMethod);
      FInfo.Text := Format('Threshold %d', [Threshold]);
    end
    else
    begin
      N := RasterToIndexed(R, Colors, Dither);
      FInfo.Text := Format('Preview palette: %d colors', [N]);
    end;
    RasterToBitmapChecker(R, FImg.Bitmap);
  finally
    R.Free;
  end;
end;

procedure TModeDlg.TrackChange(Sender: TObject);
begin
  if FUpdating then Exit;
  FUpdating := True;
  try
    FValue.Value := Round(FTrack.Value);
  finally
    FUpdating := False;
  end;
  OtherChange(nil);
end;

procedure TModeDlg.ValueChange(Sender: TObject);
begin
  if FUpdating then Exit;
  if FTrack <> nil then
  begin
    FUpdating := True;
    try
      FTrack.Value := FValue.Value;
    finally
      FUpdating := False;
    end;
  end;
  OtherChange(nil);
end;

procedure TModeDlg.OtherChange(Sender: TObject);
begin
  FTimer.Enabled := False;
  FTimer.Enabled := True;
end;

procedure TModeDlg.TimerTick(Sender: TObject);
begin
  FTimer.Enabled := False;
  Render;
end;

const
  BWMethodNames: array[TBWMethod] of string = ('threshold', 'pattern', 'diffusion');
  DitherNames: array[TGifDither] of string = ('none', 'pattern', 'diffusion');

procedure CmdBlackWhite(Host: TFPHost);
var
  Dlg: TModeDlg;
begin
  if Host.Doc = nil then Exit;
  Dlg := TModeDlg.CreateMode(Host, mkBlackWhite);
  try
    if Dlg.ShowModal <> mrOk then Exit;
    GLastThreshold := Dlg.Threshold;
    GLastBWMethod := Dlg.FMethod.ItemIndex;
    RunTone(Host, 'mode.black-white', ['threshold', IntToStr(Dlg.Threshold),
      'method', BWMethodNames[Dlg.BWMethod]], 'Black & White');
  finally
    Dlg.Free;
  end;
end;

procedure CmdIndexed(Host: TFPHost);
var
  Dlg: TModeDlg;
  N: Integer;
  Comp: TRaster;
begin
  if Host.Doc = nil then Exit;
  Dlg := TModeDlg.CreateMode(Host, mkIndexed);
  try
    if Dlg.ShowModal <> mrOk then Exit;
    GLastColors := Dlg.Colors;
    GLastDither := Dlg.FMethod.ItemIndex;
    if RunTone(Host, 'mode.indexed', ['colors', IntToStr(Dlg.Colors),
      'dither', DitherNames[Dlg.Dither]], 'Indexed Color') then
    begin
      (* colours actually in the result (the palette size is at most Colors) *)
      Comp := TRaster.Create(1, 1);
      try
        Host.Doc.Composite(Comp);
        N := CountColors(Comp);
      finally
        Comp.Free;
      end;
      Host.SetStatus(Format('Indexed Color: %d colors', [N]));
    end;
  finally
    Dlg.Free;
  end;
end;

(* ====================================================================== *)
(* Histogram panel                                                         *)
(* ====================================================================== *)

type
  THistPanel = class(TLayout)
  private
    FHost: TFPHost;
    FSource, FChannel: TComboBox;
    FBox: TPaintBox;
    FStats: array[0..4] of TLabel;
    FHover: TLabel;
    FTimer: TTimer;
    FHist: TToneHistograms;
    FValid: Boolean;
    FHoverBin: Integer;
    procedure Recompute;
    procedure UpdateStats;
    procedure BoxPaint(Sender: TObject; Canvas: TCanvas);
    procedure BoxMove(Sender: TObject; Shift: TShiftState; X, Y: Single);
    procedure BoxLeave(Sender: TObject);
    procedure SettingChange(Sender: TObject);
    procedure TimerTick(Sender: TObject);
    function CurBins: THistogram;
  public
    constructor CreatePanel(AOwner: TComponent; AHost: TFPHost);
    procedure Schedule;
  end;

const
  HistPanelChannels: array[0..5] of string =
    ('Luminance', 'Red', 'Green', 'Blue', 'Alpha', 'RGB overlay');

constructor THistPanel.CreatePanel(AOwner: TComponent; AHost: TFPHost);
var
  L: TLabel;
  I: Integer;
  Y: Single;

  function Combo(X, YY, W: Single): TComboBox;
  begin
    Result := TComboBox.Create(Self);
    Result.Parent := Self;
    Result.SetBounds(X, YY, W, 24);
  end;

begin
  inherited Create(AOwner);
  FHost := AHost;
  FHoverBin := -1;

  L := TLabel.Create(Self);
  L.Parent := Self;
  L.SetBounds(8, 8, 60, 22);
  L.Text := 'Source:';
  FSource := Combo(70, 6, 190);
  FSource.Items.Add('Active object');
  FSource.Items.Add('Whole image');
  FSource.ItemIndex := 0;
  FSource.OnChange := SettingChange;

  L := TLabel.Create(Self);
  L.Parent := Self;
  L.SetBounds(8, 38, 60, 22);
  L.Text := 'Channel:';
  FChannel := Combo(70, 36, 190);
  for I := 0 to High(HistPanelChannels) do FChannel.Items.Add(HistPanelChannels[I]);
  FChannel.ItemIndex := 0;
  FChannel.OnChange := SettingChange;

  FBox := TPaintBox.Create(Self);
  FBox.Parent := Self;
  FBox.SetBounds(8, 70, 300, 150);
  FBox.HitTest := True;
  FBox.OnPaint := BoxPaint;
  FBox.OnMouseMove := BoxMove;
  FBox.OnMouseLeave := BoxLeave;

  FHover := TLabel.Create(Self);
  FHover.Parent := Self;
  FHover.SetBounds(8, 224, 300, 22);

  Y := 252;
  for I := 0 to High(FStats) do
  begin
    FStats[I] := TLabel.Create(Self);
    FStats[I].Parent := Self;
    FStats[I].SetBounds(8, Y + I * 22, 300, 22);
  end;

  FTimer := TTimer.Create(Self);
  FTimer.Interval := 120;
  FTimer.Enabled := False;
  FTimer.OnTimer := TimerTick;
end;

procedure THistPanel.Schedule;
begin
  FTimer.Enabled := False;
  FTimer.Enabled := True;
end;

procedure THistPanel.TimerTick(Sender: TObject);
begin
  FTimer.Enabled := False;
  Recompute;
end;

procedure THistPanel.SettingChange(Sender: TObject);
begin
  Recompute;
end;

procedure THistPanel.Recompute;
var
  D: TImgDocument;
begin
  D := FHost.Doc;
  FValid := D <> nil;
  if D = nil then HistogramClear(FHist)
  else if FSource.ItemIndex = 1 then CompositeHistogram(D, True, FHist)
  else ObjectHistogram(D, D.ActiveIndex, True, FHist);
  UpdateStats;
  FBox.Repaint;
end;

function THistPanel.CurBins: THistogram;
begin
  case FChannel.ItemIndex of
    1: Result := FHist.R;
    2: Result := FHist.G;
    3: Result := FHist.B;
    4: Result := FHist.A;
  else
    Result := FHist.Lum;
  end;
end;

procedure THistPanel.UpdateStats;
var
  Cnt: Int64;
  Mean, Med, Sd: Double;
  Sel: string;
begin
  if not FValid then
  begin
    FStats[0].Text := 'No image';
    FStats[1].Text := '';
    FStats[2].Text := '';
    FStats[3].Text := '';
    FStats[4].Text := '';
    Exit;
  end;
  HistogramStats(CurBins, Cnt, Mean, Med, Sd);
  FStats[0].Text := Format('Mean: %.2f', [Mean]);
  FStats[1].Text := Format('Median: %.0f', [Med]);
  FStats[2].Text := Format('Std dev: %.2f', [Sd]);
  FStats[3].Text := Format('Pixels: %.0n', [Cnt * 1.0]);
  if FHost.Doc.HasSelection then Sel := 'Selection only' else Sel := 'No selection: all pixels';
  if FSource.ItemIndex = 0 then
    Sel := Sel + ' of "' + FHost.Doc.Active.Name + '"';
  FStats[4].Text := Sel;
end;

procedure THistPanel.BoxPaint(Sender: TObject; Canvas: TCanvas);
var
  R: TRectF;
  X: Single;
begin
  R := RectF(0, 0, FBox.Width, FBox.Height - 12);
  FillR(Canvas, RectF(0, 0, FBox.Width, FBox.Height), $FFF0F0F0);
  FillR(Canvas, R, ColBack);
  if FValid then
    case FChannel.ItemIndex of
      1: DrawBins(Canvas, R, FHist.R, ChannelColor(tcRed), 0.9);
      2: DrawBins(Canvas, R, FHist.G, ChannelColor(tcGreen), 0.9);
      3: DrawBins(Canvas, R, FHist.B, ChannelColor(tcBlue), 0.9);
      4: DrawBins(Canvas, R, FHist.A, $FF606060);
      5:
        begin
          DrawBins(Canvas, R, FHist.R, ChannelColor(tcRed), 0.45);
          DrawBins(Canvas, R, FHist.G, ChannelColor(tcGreen), 0.45);
          DrawBins(Canvas, R, FHist.B, ChannelColor(tcBlue), 0.45);
        end;
    else
      DrawBins(Canvas, R, FHist.Lum, $FF404040);
    end;
  if FHoverBin >= 0 then
  begin
    X := Round(R.Left + (FHoverBin + 0.5) * R.Width / 256) + 0.5;
    Line(Canvas, X, R.Top, X, R.Bottom, ColSel);
  end;
  Frame(Canvas, R, ColFrame);
  case FChannel.ItemIndex of
    1: DrawRamp(Canvas, RectF(0, R.Bottom + 3, FBox.Width, FBox.Height), ChannelColor(tcRed), False);
    2: DrawRamp(Canvas, RectF(0, R.Bottom + 3, FBox.Width, FBox.Height), ChannelColor(tcGreen), False);
    3: DrawRamp(Canvas, RectF(0, R.Bottom + 3, FBox.Width, FBox.Height), ChannelColor(tcBlue), False);
  else
    DrawRamp(Canvas, RectF(0, R.Bottom + 3, FBox.Width, FBox.Height), ColCurve, False);
  end;
end;

procedure THistPanel.BoxMove(Sender: TObject; Shift: TShiftState; X, Y: Single);
var
  B: THistogram;
  Bin: Integer;
begin
  Bin := EnsureRange(Trunc(X / FBox.Width * 256), 0, 255);
  if Bin <> FHoverBin then
  begin
    FHoverBin := Bin;
    if FChannel.ItemIndex = 5 then
      FHover.Text := Format('Level %d:  R %d  G %d  B %d', [Bin, FHist.R[Bin], FHist.G[Bin], FHist.B[Bin]])
    else
    begin
      B := CurBins;
      FHover.Text := Format('Level %d:  %d pixels', [Bin, B[Bin]]);
    end;
    FBox.Repaint;
  end;
end;

procedure THistPanel.BoxLeave(Sender: TObject);
begin
  FHoverBin := -1;
  FHover.Text := '';
  FBox.Repaint;
end;

function MakeHistPanel(Host: TFPHost; Parent: TFmxObject): TControl;
var
  P: THistPanel;
begin
  P := THistPanel.CreatePanel(Parent, Host);
  P.Parent := Parent;
  P.Align := TAlignLayout.Client;
  P.Recompute;
  Result := P;
end;

procedure HistPanelChanged(Host: TFPHost; Panel: TControl);
begin
  if Panel is THistPanel then THistPanel(Panel).Schedule;
end;

initialization
  RegisterCommand('Image', 'Adjust', 'Curves...', scCtrl or Ord('M'), fnDoc, CmdCurves);
  RegisterCommand('Image', 'Adjust', 'Levels...', scCtrl or Ord('L'), fnDoc, CmdLevels);
  RegisterCommand('Image', 'Adjust', 'Auto Enhance', 0, fnDoc, CmdAutoEnhance);
  RegisterCommand('Image', 'Mode', 'RGB Color', 0, fnDoc, CmdModeRGB); (* greyadj *)
  RegisterCommand('Image', 'Mode', 'Grayscale', 0, fnDoc, CmdGrayscale);
  RegisterCommand('Image', 'Mode', 'Black && White...', 0, fnDoc, CmdBlackWhite);
  RegisterCommand('Image', 'Mode', 'Indexed Color...', 0, fnDoc, CmdIndexed);
  RegisterCommand('Image', 'Mode', 'Sepia', 0, fnDoc, CmdSepia);
  RegisterPanel('Histogram', MakeHistPanel, HistPanelChanged);
end.
