unit FPWarp;

(*
  FMXPaint - distortion and photo retouch dialogs (UI for ImgWarp).

  Commands (registered from initialization through FPPlugins):
    Object > Distort > Perspective...       4 corner handles, opposite edges move symmetrically
    Object > Distort > Free Distort...      4 corner handles, each moves freely
    Object > Distort > Skew...              horizontal / vertical angle
    Object > Distort > Mesh Warp...         draggable N x N grid
    Object > Distort > Lens Correction...   barrel / pincushion, edge term, scale; grid overlay
    Image > Straighten...                   angle (slider, spin or drag a level line), auto-crop
    Effects > Photo > Red-Eye Removal...    on the selection, or on rectangles drawn in the preview

  Every dialog shows a live preview over a checkerboard (computed on a
  downscaled copy); OK applies at full resolution with one undo step.
*)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math, System.TypInfo,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.StdCtrls, FMX.Objects,
  FMX.ListBox, FMX.SpinBox, FMX.EditBox,
  ImgCore, ImgTransform, ImgWarp, FPBridge, FPPlugins;

procedure CmdPerspective(Host: TFPHost);
procedure CmdFreeDistort(Host: TFPHost);
procedure CmdSkew(Host: TFPHost);
procedure CmdMeshWarp(Host: TFPHost);
procedure CmdLens(Host: TFPHost);
procedure CmdStraighten(Host: TFPHost);
procedure CmdRedEye(Host: TFPHost);

implementation

uses
  ImgHiBit, ImgHiFx; (* hifx: 16-bit objects are warped at 16 bits *)

const
  BoxW = 580;
  BoxH = 460;
  PanelX = 605;
  PanelW = 205;
  HandleR = 5;
  clHandle = TAlphaColor($FFFFFFFF);
  clHandleEdge = TAlphaColor($FF202020);
  clOutline = TAlphaColor($FF1E78D6);
  clHot = TAlphaColor($FFFF8C1E);
  clGrid = TAlphaColor($B0FFFFFF);
  clGridDark = TAlphaColor($90000000);

type
  (* ---------- base dialog: preview box + side panel ---------- *)

  TWarpDlg = class(TForm)
  protected
    FHost: TFPHost;
    FBox: TPaintBox;
    FChecker: TBitmap;
    FPrev: TBitmap;
    FPrevRect: TRectF;          (* document coords of the preview bitmap *)
    FHasPrev: Boolean;
    FViewL, FViewT, FViewS, FOffX, FOffY: Single;
    FPanelY: Single;
    FQuality: TComboBox;
    FOkBtn, FCancelBtn: TButton;
    FInfo: TLabel;
    function AddLabel(const AText: string; W: Single = PanelW): TLabel;
    function AddTrack(const ACaption: string; AMin, AMax, AValue: Single;
      out ValLbl: TLabel): TTrackBar;
    function AddButton(const AText: string; X, Y, W: Single; AResult: TModalResult = mrNone): TButton;
    function AddCheck(const AText: string; Checked: Boolean): TCheckBox;
    procedure AddQuality;
    procedure SetView(L, T, R, B: Single);
    function DocToScr(X, Y: Single): TPointF;
    function ScrToDoc(X, Y: Single): TPointF;
    function ViewMaxSide(W, H: Integer): Integer;
    procedure ShowRaster(R: TRaster; DocL, DocT, DocW, DocH: Single);
    procedure BoxPaint(Sender: TObject; Canvas: TCanvas);
    procedure BoxDown(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Single);
    procedure BoxMove(Sender: TObject; Shift: TShiftState; X, Y: Single);
    procedure BoxUp(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Single);
    procedure ParamChange(Sender: TObject);
    procedure Overlay(C: TCanvas); virtual;
    procedure MouseDn(P: TPointF); virtual;
    procedure MouseMv(P: TPointF; Down: Boolean); virtual;
    procedure MouseUpAt(P: TPointF); virtual;
    procedure UpdatePreview; virtual; abstract;
    procedure DrawHandle(C: TCanvas; const P: TPointF; Hot: Boolean);
    procedure DrawLine(C: TCanvas; const A, B: TPointF; Color: TAlphaColor; Thick: Single = 1);
    function Quality: TResampleQuality;
  public
    constructor CreateWarp(AHost: TFPHost; const ACaption: string); virtual;
    destructor Destroy; override;
    procedure Refresh;
  end;

  (* ---------- object dialogs: share a downscaled copy of the object ---------- *)

  TObjWarpDlg = class(TWarpDlg)
  protected
    FObj: TImgObject;
    FSmall: TRaster;
    FK: Single;                  (* FSmall.Width / object width *)
    procedure InitObject(Pad: Single);
  public
    destructor Destroy; override;
  end;

  TPerspDlg = class(TObjWarpDlg)
  private
    FCorners, FStart: TWarpQuad;
    FDrag, FHot: Integer;
    FDown: TPointF;
    FMode: TComboBox;
    procedure ResetClick(Sender: TObject);
    function HitCorner(const P: TPointF): Integer;
  protected
    procedure Overlay(C: TCanvas); override;
    procedure MouseDn(P: TPointF); override;
    procedure MouseMv(P: TPointF; Down: Boolean); override;
    procedure MouseUpAt(P: TPointF); override;
    procedure UpdatePreview; override;
  public
    constructor CreatePersp(AHost: TFPHost; Free: Boolean);
    function Corners: TWarpQuad;
  end;

  TSkewDlg = class(TObjWarpDlg)
  private
    FH, FV: TTrackBar;
    FHL, FVL: TLabel;
  protected
    procedure Overlay(C: TCanvas); override;
    procedure UpdatePreview; override;
  public
    constructor CreateSkew(AHost: TFPHost);
  end;

  TMeshDlg = class(TObjWarpDlg)
  private
    FMesh: TWarpMesh;            (* object-local coords *)
    FSize: TSpinBox;
    FDragI, FDragJ, FHotI, FHotJ: Integer;
    FGrab: TPointF;
    FBuilding: Boolean;
    procedure SizeChange(Sender: TObject);
    procedure ResetClick(Sender: TObject);
    function Hit(const P: TPointF; out I, J: Integer): Boolean;
  protected
    procedure Overlay(C: TCanvas); override;
    procedure MouseDn(P: TPointF); override;
    procedure MouseMv(P: TPointF; Down: Boolean); override;
    procedure MouseUpAt(P: TPointF); override;
    procedure UpdatePreview; override;
  public
    constructor CreateMesh(AHost: TFPHost);
    property Mesh: TWarpMesh read FMesh;
  end;

  TLensDlg = class(TObjWarpDlg)
  private
    FK1, FK2, FScale: TTrackBar;
    FK1L, FK2L, FScaleL: TLabel;
    FShowGrid: TCheckBox;
  protected
    procedure Overlay(C: TCanvas); override;
    procedure UpdatePreview; override;
  public
    constructor CreateLens(AHost: TFPHost);
    procedure Values(out K1, K2, S: Single);
  end;

  TStraightenDlg = class(TWarpDlg)
  private
    FSmall: TRaster;
    FAngle: TTrackBar;
    FSpin: TSpinBox;
    FCrop: TCheckBox;
    FSyncing: Boolean;
    FLineA, FLineB: TPointF;
    FDrawing: Boolean;
    procedure AngleTrack(Sender: TObject);
    procedure AngleSpin(Sender: TObject);
    procedure ResetClick(Sender: TObject);
  protected
    procedure Overlay(C: TCanvas); override;
    procedure MouseDn(P: TPointF); override;
    procedure MouseMv(P: TPointF; Down: Boolean); override;
    procedure MouseUpAt(P: TPointF); override;
    procedure UpdatePreview; override;
  public
    constructor CreateStraighten(AHost: TFPHost);
    destructor Destroy; override;
    function Angle: Single;
    function AutoCrop: Boolean;
  end;

  TIntRectArray = array of TIntRect;

  TRedEyeDlg = class(TWarpDlg)
  private
    FObj: TImgObject;
    FHasSel: Boolean;
    FSrcRect: TIntRect;          (* doc coords of the previewed part of the object *)
    FSmall: TRaster;
    FSmallMask: TMask;
    FK: Single;
    FRects: TIntRectArray;       (* doc coords *)
    FDragA, FDragB: TPointF;
    FDragging: Boolean;
    FStrength, FThreshold: TTrackBar;
    FStrL, FThrL: TLabel;
    FOriginal: TCheckBox;
    FClearBtn: TButton;
    procedure ClearClick(Sender: TObject);
    procedure UpdateOk;
  protected
    procedure Overlay(C: TCanvas); override;
    procedure MouseDn(P: TPointF); override;
    procedure MouseMv(P: TPointF; Down: Boolean); override;
    procedure MouseUpAt(P: TPointF); override;
    procedure UpdatePreview; override;
  public
    constructor CreateRedEye(AHost: TFPHost);
    destructor Destroy; override;
    procedure Apply;
  end;

(* ---------- helpers ---------- *)

function QualityIndexDefault: Integer;
begin
  Result := Ord(rqBicubic);
end;

function ActiveEditable(Host: TFPHost): TImgObject;
begin
  Result := nil;
  if (Host.Doc = nil) or (Host.Doc.Active = nil) then Exit;
  if Host.Doc.Active.Locked then
  begin
    Host.SetStatus('The active object is locked');
    Exit;
  end;
  if (Host.Doc.Active.Raster.Width = 0) or (Host.Doc.Active.Raster.Height = 0) then Exit;
  Result := Host.Doc.Active;
end;

procedure ReplaceObjectRaster(Host: TFPHost; Obj: TImgObject; R: TRaster; NewLeft, NewTop: Integer;
  const UndoName: string);
begin
  if (R = nil) or (R.Width = 0) or (R.Height = 0) then
  begin
    R.Free;
    Host.SetStatus(UndoName + ': the shape is degenerate, nothing changed');
    Exit;
  end;
  Host.Undo.Push(UndoName);
  Obj.Raster.Free;
  Obj.Raster := R;
  Obj.Left := NewLeft;
  Obj.Top := NewTop;
  Host.Doc.Changed;
  Host.DocChanged;
  Host.SetStatus(Format('%s: %d x %d', [UndoName, R.Width, R.Height]));
end;

(* ---------- hifx: warping at 16 bits ---------- *)

(* True when Obj keeps 16-bit data (Host.Doc is synchronised first) *)
function HiWarpReady(Host: TFPHost; Obj: TImgObject): Boolean;
begin
  Result := HiDocIs16(Host.Doc);
  if not Result then Exit;
  Host.Doc.SyncHi;
  Result := ObjHi(Obj) <> nil;
end;

(* ReplaceObjectRaster for a 16-bit result: the proxy is its rounding *)
procedure ReplaceObjectHi(Host: TFPHost; Obj: TImgObject; R: TRaster16; NewLeft, NewTop: Integer;
  const UndoName: string);
begin
  if (R = nil) or (R.Width = 0) or (R.Height = 0) then
  begin
    R.Free;
    Host.SetStatus(UndoName + ': the shape is degenerate, nothing changed');
    Exit;
  end;
  Host.Undo.Push(UndoName);
  HiFxReplaceObject(Obj, R, NewLeft, NewTop);
  Host.Doc.Changed;
  Host.DocChanged;
  Host.SetStatus(Format('%s: %d x %d', [UndoName, Obj.Raster.Width, Obj.Raster.Height]));
end;

(* ---------- TWarpDlg ---------- *)

constructor TWarpDlg.CreateWarp(AHost: TFPHost; const ACaption: string);
var
  T: TRaster;
begin
  inherited CreateNew(nil);
  FHost := AHost;
  Caption := ACaption;
  BorderStyle := TFmxFormBorderStyle.Single;
  BorderIcons := [TBorderIcon.biSystemMenu];
  Position := TFormPosition.MainFormCenter;
  ClientWidth := PanelX + PanelW + 15;
  ClientHeight := BoxH + 20;
  FBox := TPaintBox.Create(Self);
  FBox.Parent := Self;
  FBox.SetBounds(10, 10, BoxW, BoxH);
  FBox.AutoCapture := True;
  FBox.HitTest := True;
  FBox.OnPaint := BoxPaint;
  FBox.OnMouseDown := BoxDown;
  FBox.OnMouseMove := BoxMove;
  FBox.OnMouseUp := BoxUp;
  FChecker := TBitmap.Create;
  T := TRaster.Create(BoxW, BoxH);
  try
    RasterToBitmapChecker(T, FChecker);
  finally
    T.Free;
  end;
  FPrev := TBitmap.Create;
  FPanelY := 10;
  FViewS := 1;
  FOkBtn := AddButton('OK', PanelX, ClientHeight - 40, 98, mrOk);
  FOkBtn.Default := True;
  FCancelBtn := AddButton('Cancel', PanelX + PanelW - 98, ClientHeight - 40, 98, mrCancel);
  FCancelBtn.Cancel := True;
  FInfo := TLabel.Create(Self);
  FInfo.Parent := Self;
  FInfo.SetBounds(PanelX, ClientHeight - 112, PanelW, 64);
  FInfo.WordWrap := True;
  FInfo.TextSettings.VertAlign := TTextAlign.Leading;
  FInfo.StyledSettings := FInfo.StyledSettings - [TStyledSetting.FontColor];
  FInfo.TextSettings.FontColor := TAlphaColor($FF505050);
end;

destructor TWarpDlg.Destroy;
begin
  FChecker.Free;
  FPrev.Free;
  inherited;
end;

function TWarpDlg.AddLabel(const AText: string; W: Single): TLabel;
begin
  Result := TLabel.Create(Self);
  Result.Parent := Self;
  Result.SetBounds(PanelX, FPanelY, W, 20);
  Result.Text := AText;
  FPanelY := FPanelY + 22;
end;

function TWarpDlg.AddTrack(const ACaption: string; AMin, AMax, AValue: Single;
  out ValLbl: TLabel): TTrackBar;
var
  L: TLabel;
begin
  L := AddLabel(ACaption, PanelW - 50);
  ValLbl := TLabel.Create(Self);
  ValLbl.Parent := Self;
  ValLbl.SetBounds(PanelX + PanelW - 50, L.Position.Y, 50, 20);
  ValLbl.TextSettings.HorzAlign := TTextAlign.Trailing;
  Result := TTrackBar.Create(Self);
  Result.Parent := Self;
  Result.SetBounds(PanelX, FPanelY, PanelW, 20);
  Result.Min := AMin;
  Result.Max := AMax;
  Result.Value := AValue;
  Result.OnChange := ParamChange;
  FPanelY := FPanelY + 30;
end;

function TWarpDlg.AddButton(const AText: string; X, Y, W: Single; AResult: TModalResult): TButton;
begin
  Result := TButton.Create(Self);
  Result.Parent := Self;
  Result.SetBounds(X, Y, W, 28);
  Result.Text := AText;
  Result.ModalResult := AResult;
end;

function TWarpDlg.AddCheck(const AText: string; Checked: Boolean): TCheckBox;
begin
  Result := TCheckBox.Create(Self);
  Result.Parent := Self;
  Result.SetBounds(PanelX, FPanelY, PanelW, 22);
  Result.Text := AText;
  Result.IsChecked := Checked;
  Result.OnChange := ParamChange;
  FPanelY := FPanelY + 28;
end;

procedure TWarpDlg.AddQuality;
begin
  AddLabel('Resampling');
  FQuality := TComboBox.Create(Self);
  FQuality.Parent := Self;
  FQuality.SetBounds(PanelX, FPanelY, PanelW, 24);
  FQuality.Items.Add('Nearest neighbour');
  FQuality.Items.Add('Bilinear');
  FQuality.Items.Add('Bicubic (smooth)');
  FQuality.ItemIndex := QualityIndexDefault;
  FPanelY := FPanelY + 34;
end;

function TWarpDlg.Quality: TResampleQuality;
begin
  if (FQuality = nil) or (FQuality.ItemIndex < 0) then Result := rqBicubic
  else Result := TResampleQuality(FQuality.ItemIndex);
end;

procedure TWarpDlg.SetView(L, T, R, B: Single);
var
  W, H: Single;
begin
  W := Max(1, R - L);
  H := Max(1, B - T);
  FViewS := Min((BoxW - 20) / W, (BoxH - 20) / H);
  FViewL := L;
  FViewT := T;
  FOffX := (BoxW - W * FViewS) / 2;
  FOffY := (BoxH - H * FViewS) / 2;
end;

function TWarpDlg.DocToScr(X, Y: Single): TPointF;
begin
  Result := PointF(FOffX + (X - FViewL) * FViewS, FOffY + (Y - FViewT) * FViewS);
end;

function TWarpDlg.ScrToDoc(X, Y: Single): TPointF;
begin
  Result := PointF(FViewL + (X - FOffX) / FViewS, FViewT + (Y - FOffY) / FViewS);
end;

function TWarpDlg.ViewMaxSide(W, H: Integer): Integer;
begin
  Result := Max(16, Ceil(Max(W, H) * Min(1, FViewS)));
end;

procedure TWarpDlg.ShowRaster(R: TRaster; DocL, DocT, DocW, DocH: Single);
begin
  FHasPrev := (R <> nil) and (R.Width > 0) and (R.Height > 0);
  if FHasPrev then
  begin
    RasterToBitmap(R, FPrev);
    FPrevRect := RectF(DocL, DocT, DocL + DocW, DocT + DocH);
  end;
end;

procedure TWarpDlg.Refresh;
begin
  UpdatePreview;
  FBox.Repaint;
end;

procedure TWarpDlg.ParamChange(Sender: TObject);
begin
  Refresh;
end;

procedure TWarpDlg.BoxPaint(Sender: TObject; Canvas: TCanvas);
var
  A, B: TPointF;
begin
  Canvas.DrawBitmap(FChecker, RectF(0, 0, FChecker.Width, FChecker.Height),
    RectF(0, 0, BoxW, BoxH), 1, True);
  if FHasPrev then
  begin
    A := DocToScr(FPrevRect.Left, FPrevRect.Top);
    B := DocToScr(FPrevRect.Right, FPrevRect.Bottom);
    Canvas.DrawBitmap(FPrev, RectF(0, 0, FPrev.Width, FPrev.Height), RectF(A.X, A.Y, B.X, B.Y), 1, False);
  end;
  Overlay(Canvas);
  Canvas.Stroke.Kind := TBrushKind.Solid;
  Canvas.Stroke.Color := TAlphaColor($FF808080);
  Canvas.Stroke.Thickness := 1;
  Canvas.Stroke.Dash := TStrokeDash.Solid;
  Canvas.DrawRect(RectF(0.5, 0.5, BoxW - 0.5, BoxH - 0.5), 0, 0, AllCorners, 1);
end;

procedure TWarpDlg.DrawLine(C: TCanvas; const A, B: TPointF; Color: TAlphaColor; Thick: Single);
begin
  C.Stroke.Kind := TBrushKind.Solid;
  C.Stroke.Color := Color;
  C.Stroke.Thickness := Thick;
  C.DrawLine(A, B, 1);
end;

procedure TWarpDlg.DrawHandle(C: TCanvas; const P: TPointF; Hot: Boolean);
var
  R: TRectF;
begin
  R := RectF(P.X - HandleR, P.Y - HandleR, P.X + HandleR, P.Y + HandleR);
  C.Fill.Kind := TBrushKind.Solid;
  if Hot then C.Fill.Color := clHot else C.Fill.Color := clHandle;
  C.FillRect(R, 0, 0, AllCorners, 1);
  C.Stroke.Kind := TBrushKind.Solid;
  C.Stroke.Color := clHandleEdge;
  C.Stroke.Dash := TStrokeDash.Solid;
  C.Stroke.Thickness := 1;
  C.DrawRect(R, 0, 0, AllCorners, 1);
end;

procedure TWarpDlg.Overlay(C: TCanvas);
begin
end;

procedure TWarpDlg.MouseDn(P: TPointF);
begin
end;

procedure TWarpDlg.MouseMv(P: TPointF; Down: Boolean);
begin
end;

procedure TWarpDlg.MouseUpAt(P: TPointF);
begin
end;

procedure TWarpDlg.BoxDown(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Single);
begin
  if Button = TMouseButton.mbLeft then MouseDn(PointF(X, Y));
end;

procedure TWarpDlg.BoxMove(Sender: TObject; Shift: TShiftState; X, Y: Single);
begin
  MouseMv(PointF(X, Y), ssLeft in Shift);
end;

procedure TWarpDlg.BoxUp(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Single);
begin
  if Button = TMouseButton.mbLeft then MouseUpAt(PointF(X, Y));
end;

(* ---------- TObjWarpDlg ---------- *)

procedure TObjWarpDlg.InitObject(Pad: Single);
var
  W, H: Integer;
begin
  FObj := FHost.Doc.Active;
  W := FObj.Raster.Width;
  H := FObj.Raster.Height;
  SetView(FObj.Left - W * Pad, FObj.Top - H * Pad, FObj.Left + W * (1 + Pad), FObj.Top + H * (1 + Pad));
  FSmall := DownscaleRaster(FObj.Raster, ViewMaxSide(W, H));
  FK := FSmall.Width / W;
end;

destructor TObjWarpDlg.Destroy;
begin
  FSmall.Free;
  inherited;
end;

(* ---------- perspective / free distort ---------- *)

constructor TPerspDlg.CreatePersp(AHost: TFPHost; Free: Boolean);
var
  B: TButton;
begin
  inherited CreateWarp(AHost, 'Distort Object');
  InitObject(0.3);
  FCorners := RectQuad(FObj.Left, FObj.Top, FObj.Left + FObj.Raster.Width, FObj.Top + FObj.Raster.Height);
  FDrag := -1;
  FHot := -1;
  AddLabel('Mode');
  FMode := TComboBox.Create(Self);
  FMode.Parent := Self;
  FMode.SetBounds(PanelX, FPanelY, PanelW, 24);
  FMode.Items.Add('Perspective (symmetric)');
  FMode.Items.Add('Free distort');
  if Free then FMode.ItemIndex := 1 else FMode.ItemIndex := 0;
  FPanelY := FPanelY + 34;
  AddQuality;
  B := AddButton('Reset corners', PanelX, FPanelY, PanelW);
  B.OnClick := ResetClick;
  FPanelY := FPanelY + 38;
  FInfo.Text := 'Drag the corner handles. Perspective mode moves the opposite corner of the same edge the other way.';
  UpdatePreview;
end;

function TPerspDlg.Corners: TWarpQuad;
begin
  Result := FCorners;
end;

procedure TPerspDlg.ResetClick(Sender: TObject);
begin
  FCorners := RectQuad(FObj.Left, FObj.Top, FObj.Left + FObj.Raster.Width, FObj.Top + FObj.Raster.Height);
  Refresh;
end;

procedure TPerspDlg.UpdatePreview;
var
  Q: TWarpQuad;
  I, NL, NT: Integer;
  R: TRaster;
begin
  for I := 0 to 3 do
  begin
    Q[I].X := (FCorners[I].X - FObj.Left) * FK;
    Q[I].Y := (FCorners[I].Y - FObj.Top) * FK;
  end;
  R := PerspectiveWarp(FSmall, 0, 0, Q, rqBilinear, NL, NT);
  try
    ShowRaster(R, FObj.Left + NL / FK, FObj.Top + NT / FK, R.Width / FK, R.Height / FK);
  finally
    R.Free;
  end;
  FOkBtn.Enabled := QuadIsConvex(FCorners);
  if not FOkBtn.Enabled then
    FInfo.Text := 'The shape folds over itself; move a corner back to make it convex.'
  else
    FInfo.Text := 'Drag the corner handles. Perspective mode moves the opposite corner of the same edge the other way.';
end;

procedure TPerspDlg.Overlay(C: TCanvas);
var
  I: Integer;
begin
  C.Stroke.Dash := TStrokeDash.Solid;
  for I := 0 to 3 do
    DrawLine(C, DocToScr(FCorners[I].X, FCorners[I].Y),
      DocToScr(FCorners[(I + 1) and 3].X, FCorners[(I + 1) and 3].Y), clOutline, 1.5);
  for I := 0 to 3 do
    DrawHandle(C, DocToScr(FCorners[I].X, FCorners[I].Y), (I = FHot) or (I = FDrag));
end;

function TPerspDlg.HitCorner(const P: TPointF): Integer;
var
  I: Integer;
  S: TPointF;
  Best, D: Single;
begin
  Result := -1;
  Best := HandleR + 5;
  for I := 0 to 3 do
  begin
    S := DocToScr(FCorners[I].X, FCorners[I].Y);
    D := Max(Abs(S.X - P.X), Abs(S.Y - P.Y));
    if D <= Best then
    begin
      Best := D;
      Result := I;
    end;
  end;
end;

procedure TPerspDlg.MouseDn(P: TPointF);
begin
  FDrag := HitCorner(P);
  FStart := FCorners;
  FDown := ScrToDoc(P.X, P.Y);
  FBox.Repaint;
end;

procedure TPerspDlg.MouseMv(P: TPointF; Down: Boolean);
const
  (* partner on the same horizontal edge / same vertical edge *)
  HPart: array[0..3] of Integer = (1, 0, 3, 2);
  VPart: array[0..3] of Integer = (3, 2, 1, 0);
var
  D: TPointF;
  DX, DY: Single;
  H: Integer;
begin
  if (FDrag < 0) or not Down then
  begin
    H := HitCorner(P);
    if H <> FHot then
    begin
      FHot := H;
      FBox.Repaint;
    end;
    Exit;
  end;
  D := ScrToDoc(P.X, P.Y);
  DX := D.X - FDown.X;
  DY := D.Y - FDown.Y;
  FCorners := FStart;
  if FMode.ItemIndex = 0 then
  begin
    (* symmetric: the dominant direction decides which edge narrows/widens *)
    if Abs(DX) >= Abs(DY) then
    begin
      FCorners[FDrag].X := FStart[FDrag].X + DX;
      FCorners[HPart[FDrag]].X := FStart[HPart[FDrag]].X - DX;
    end
    else
    begin
      FCorners[FDrag].Y := FStart[FDrag].Y + DY;
      FCorners[VPart[FDrag]].Y := FStart[VPart[FDrag]].Y - DY;
    end;
  end
  else
  begin
    FCorners[FDrag].X := FStart[FDrag].X + DX;
    FCorners[FDrag].Y := FStart[FDrag].Y + DY;
  end;
  Refresh;
end;

procedure TPerspDlg.MouseUpAt(P: TPointF);
begin
  FDrag := -1;
  FBox.Repaint;
end;

(* ---------- skew ---------- *)

constructor TSkewDlg.CreateSkew(AHost: TFPHost);
begin
  inherited CreateWarp(AHost, 'Skew Object');
  InitObject(0.45);
  FH := AddTrack('Horizontal angle', -70, 70, 0, FHL);
  FV := AddTrack('Vertical angle', -70, 70, 0, FVL);
  AddQuality;
  FInfo.Text := 'Positive horizontal angles slant the object to the right at the bottom.';
  UpdatePreview;
end;

procedure TSkewDlg.UpdatePreview;
var
  R: TRaster;
  NL, NT: Integer;
begin
  FHL.Text := Format('%d'#$00B0, [Round(FH.Value)]);
  FVL.Text := Format('%d'#$00B0, [Round(FV.Value)]);
  R := SkewRaster(FSmall, 0, 0, FH.Value, FV.Value, rqBilinear, NL, NT);
  try
    ShowRaster(R, FObj.Left + NL / FK, FObj.Top + NT / FK, R.Width / FK, R.Height / FK);
  finally
    R.Free;
  end;
end;

procedure TSkewDlg.Overlay(C: TCanvas);
var
  A, B: TPointF;
begin
  A := DocToScr(FObj.Left, FObj.Top);
  B := DocToScr(FObj.Left + FObj.Raster.Width, FObj.Top + FObj.Raster.Height);
  C.Stroke.Kind := TBrushKind.Solid;
  C.Stroke.Color := clOutline;
  C.Stroke.Dash := TStrokeDash.Dash;
  C.Stroke.Thickness := 1;
  C.DrawRect(RectF(A.X, A.Y, B.X, B.Y), 0, 0, AllCorners, 0.8);
  C.Stroke.Dash := TStrokeDash.Solid;
end;

(* ---------- mesh warp ---------- *)

constructor TMeshDlg.CreateMesh(AHost: TFPHost);
var
  B: TButton;
begin
  inherited CreateWarp(AHost, 'Mesh Warp');
  InitObject(0.25);
  FDragI := -1;
  FHotI := -1;
  AddLabel('Grid size (cells per side)');
  FSize := TSpinBox.Create(Self);
  FSize.Parent := Self;
  FSize.SetBounds(PanelX, FPanelY, 90, 24);
  FSize.Min := 1;
  FSize.Max := 12;
  FSize.Value := 4;
  FSize.OnChange := SizeChange;
  FPanelY := FPanelY + 34;
  AddQuality;
  B := AddButton('Reset grid', PanelX, FPanelY, PanelW);
  B.OnClick := ResetClick;
  FPanelY := FPanelY + 38;
  FMesh := MakeMesh(FObj.Raster.Width, FObj.Raster.Height, 4, 4);
  FInfo.Text := 'Drag grid points to bend the object. Changing the grid size resets the grid.';
  UpdatePreview;
end;

procedure TMeshDlg.SizeChange(Sender: TObject);
var
  N: Integer;
begin
  if FBuilding then Exit;
  N := Round(FSize.Value);
  if N < 1 then N := 1;
  FMesh := MakeMesh(FObj.Raster.Width, FObj.Raster.Height, N, N);
  Refresh;
end;

procedure TMeshDlg.ResetClick(Sender: TObject);
begin
  FMesh := MakeMesh(FObj.Raster.Width, FObj.Raster.Height, FMesh.Cols, FMesh.Rows);
  Refresh;
end;

procedure TMeshDlg.UpdatePreview;
var
  M: TWarpMesh;
  R: TRaster;
  OX, OY: Integer;
begin
  M := ScaleMesh(FMesh, FK, FSmall.Width, FSmall.Height);
  R := MeshWarp(FSmall, M, rqBilinear, OX, OY);
  try
    ShowRaster(R, FObj.Left + OX / FK, FObj.Top + OY / FK, R.Width / FK, R.Height / FK);
  finally
    R.Free;
  end;
end;

procedure TMeshDlg.Overlay(C: TCanvas);
var
  I, J: Integer;
  P, Q: TFPoint;
  function S(const F: TFPoint): TPointF;
  begin
    Result := DocToScr(FObj.Left + F.X, FObj.Top + F.Y);
  end;
begin
  C.Stroke.Dash := TStrokeDash.Solid;
  for J := 0 to FMesh.Rows do
    for I := 0 to FMesh.Cols do
    begin
      P := MeshPoint(FMesh, I, J);
      if I < FMesh.Cols then
      begin
        Q := MeshPoint(FMesh, I + 1, J);
        DrawLine(C, S(P), S(Q), clGridDark, 3);
        DrawLine(C, S(P), S(Q), clOutline, 1.2);
      end;
      if J < FMesh.Rows then
      begin
        Q := MeshPoint(FMesh, I, J + 1);
        DrawLine(C, S(P), S(Q), clGridDark, 3);
        DrawLine(C, S(P), S(Q), clOutline, 1.2);
      end;
    end;
  for J := 0 to FMesh.Rows do
    for I := 0 to FMesh.Cols do
      DrawHandle(C, S(MeshPoint(FMesh, I, J)),
        ((I = FDragI) and (J = FDragJ)) or ((I = FHotI) and (J = FHotJ)));
end;

function TMeshDlg.Hit(const P: TPointF; out I, J: Integer): Boolean;
var
  A, B: Integer;
  S: TPointF;
  F: TFPoint;
  Best, D: Single;
begin
  Result := False;
  I := -1; J := -1;
  Best := HandleR + 5;
  for B := 0 to FMesh.Rows do
    for A := 0 to FMesh.Cols do
    begin
      F := MeshPoint(FMesh, A, B);
      S := DocToScr(FObj.Left + F.X, FObj.Top + F.Y);
      D := Max(Abs(S.X - P.X), Abs(S.Y - P.Y));
      if D <= Best then
      begin
        Best := D;
        I := A; J := B;
        Result := True;
      end;
    end;
end;

procedure TMeshDlg.MouseDn(P: TPointF);
var
  F: TFPoint;
  D: TPointF;
begin
  if Hit(P, FDragI, FDragJ) then
  begin
    F := MeshPoint(FMesh, FDragI, FDragJ);
    D := ScrToDoc(P.X, P.Y);
    FGrab := PointF(F.X - (D.X - FObj.Left), F.Y - (D.Y - FObj.Top));
  end;
  FBox.Repaint;
end;

procedure TMeshDlg.MouseMv(P: TPointF; Down: Boolean);
var
  D: TPointF;
  HI, HJ: Integer;
begin
  if (FDragI < 0) or not Down then
  begin
    if not Hit(P, HI, HJ) then begin HI := -1; HJ := -1; end;
    if (HI <> FHotI) or (HJ <> FHotJ) then
    begin
      FHotI := HI; FHotJ := HJ;
      FBox.Repaint;
    end;
    Exit;
  end;
  D := ScrToDoc(P.X, P.Y);
  SetMeshPoint(FMesh, FDragI, FDragJ, FPoint(D.X - FObj.Left + FGrab.X, D.Y - FObj.Top + FGrab.Y));
  Refresh;
end;

procedure TMeshDlg.MouseUpAt(P: TPointF);
begin
  FDragI := -1;
  FDragJ := -1;
  FBox.Repaint;
end;

(* ---------- lens correction ---------- *)

constructor TLensDlg.CreateLens(AHost: TFPHost);
begin
  inherited CreateWarp(AHost, 'Lens Correction');
  InitObject(0.02);
  FK1 := AddTrack('Fix barrel (-) / pincushion (+)', -100, 100, 0, FK1L);
  FK2 := AddTrack('Edge correction', -100, 100, 0, FK2L);
  FScale := AddTrack('Scale', 50, 150, 100, FScaleL);
  FShowGrid := AddCheck('Show grid', True);
  AddQuality;
  FInfo.Text := 'Move the slider until lines that should be straight follow the grid.';
  UpdatePreview;
end;

procedure TLensDlg.Values(out K1, K2, S: Single);
begin
  (* slider -: picture bulges out (barrel) -> correct by pushing edges out (K1 < 0) *)
  K1 := FK1.Value / 250;
  K2 := FK2.Value / 500;
  S := FScale.Value / 100;
end;

procedure TLensDlg.UpdatePreview;
var
  K1, K2, S: Single;
  R: TRaster;
begin
  FK1L.Text := Format('%d', [Round(FK1.Value)]);
  FK2L.Text := Format('%d', [Round(FK2.Value)]);
  FScaleL.Text := Format('%d%%', [Round(FScale.Value)]);
  Values(K1, K2, S);
  R := LensCorrect(FSmall, K1, K2, S, rqBilinear);
  try
    ShowRaster(R, FObj.Left, FObj.Top, FObj.Raster.Width, FObj.Raster.Height);
  finally
    R.Free;
  end;
end;

procedure TLensDlg.Overlay(C: TCanvas);
var
  A, B: TPointF;
  I, N: Integer;
  X, Y: Single;
begin
  if not FShowGrid.IsChecked then Exit;
  A := DocToScr(FObj.Left, FObj.Top);
  B := DocToScr(FObj.Left + FObj.Raster.Width, FObj.Top + FObj.Raster.Height);
  N := 10;
  for I := 0 to N do
  begin
    X := A.X + (B.X - A.X) * I / N;
    Y := A.Y + (B.Y - A.Y) * I / N;
    DrawLine(C, PointF(X, A.Y), PointF(X, B.Y), clGridDark, 1);
    DrawLine(C, PointF(X + 1, A.Y), PointF(X + 1, B.Y), clGrid, 1);
    DrawLine(C, PointF(A.X, Y), PointF(B.X, Y), clGridDark, 1);
    DrawLine(C, PointF(A.X, Y + 1), PointF(B.X, Y + 1), clGrid, 1);
  end;
end;

(* ---------- straighten ---------- *)

constructor TStraightenDlg.CreateStraighten(AHost: TFPHost);
var
  Comp: TRaster;
  B: TButton;
begin
  inherited CreateWarp(AHost, 'Straighten Image');
  SetView(0, 0, FHost.Doc.Width, FHost.Doc.Height);
  Comp := TRaster.Create(1, 1);
  try
    FHost.Doc.Composite(Comp, False);
    FSmall := DownscaleRaster(Comp, ViewMaxSide(Comp.Width, Comp.Height));
  finally
    Comp.Free;
  end;
  AddLabel('Angle (degrees, clockwise)');
  FAngle := TTrackBar.Create(Self);
  FAngle.Parent := Self;
  FAngle.SetBounds(PanelX, FPanelY, PanelW, 20);
  FAngle.Min := -45;
  FAngle.Max := 45;
  FAngle.Frequency := 0.1;
  FAngle.Value := 0;
  FAngle.OnChange := AngleTrack;
  FPanelY := FPanelY + 28;
  FSpin := TSpinBox.Create(Self);
  FSpin.Parent := Self;
  FSpin.SetBounds(PanelX, FPanelY, 100, 24);
  FSpin.Min := -45;
  FSpin.Max := 45;
  try
    SetEnumProp(FSpin, 'ValueType', 'Float');  (* the enum type moved between Delphi versions *)
  except
  end;
  FSpin.DecimalDigits := 1;
  FSpin.Increment := 0.1;
  FSpin.Value := 0;
  FSpin.OnChange := AngleSpin;
  B := AddButton('Zero', PanelX + 110, FPanelY - 2, PanelW - 110);
  B.OnClick := ResetClick;
  FPanelY := FPanelY + 36;
  FCrop := AddCheck('Auto-crop to fill the canvas', True);
  AddQuality;
  FInfo.Text := 'Drag a line along something that should be level (or upright) to set the angle.';
  UpdatePreview;
end;

destructor TStraightenDlg.Destroy;
begin
  FSmall.Free;
  inherited;
end;

function TStraightenDlg.Angle: Single;
begin
  Result := FAngle.Value;
end;

function TStraightenDlg.AutoCrop: Boolean;
begin
  Result := FCrop.IsChecked;
end;

procedure TStraightenDlg.AngleTrack(Sender: TObject);
begin
  if FSyncing then Exit;
  FSyncing := True;
  try
    FSpin.Value := Round(FAngle.Value * 10) / 10;
  finally
    FSyncing := False;
  end;
  Refresh;
end;

procedure TStraightenDlg.AngleSpin(Sender: TObject);
begin
  if FSyncing then Exit;
  FSyncing := True;
  try
    FAngle.Value := FSpin.Value;
  finally
    FSyncing := False;
  end;
  Refresh;
end;

procedure TStraightenDlg.ResetClick(Sender: TObject);
begin
  FAngle.Value := 0;
end;

procedure TStraightenDlg.UpdatePreview;
var
  R: TRaster;
begin
  R := StraightenRaster(FSmall, FAngle.Value, False, rqBilinear);
  try
    ShowRaster(R, 0, 0, FHost.Doc.Width, FHost.Doc.Height);
  finally
    R.Free;
  end;
end;

procedure TStraightenDlg.Overlay(C: TCanvas);
var
  A, B, CA, CB: TPointF;
  CR: TIntRect;
  X, Y: Single;
begin
  A := DocToScr(0, 0);
  B := DocToScr(FHost.Doc.Width, FHost.Doc.Height);
  if FCrop.IsChecked and (Abs(FAngle.Value) > 1E-3) then
  begin
    CR := StraightenCropRect(FHost.Doc.Width, FHost.Doc.Height, FAngle.Value);
    CA := DocToScr(CR.Left, CR.Top);
    CB := DocToScr(CR.Right, CR.Bottom);
    C.Fill.Kind := TBrushKind.Solid;
    C.Fill.Color := TAlphaColor($80000000);
    C.FillRect(RectF(A.X, A.Y, B.X, CA.Y), 0, 0, AllCorners, 1);
    C.FillRect(RectF(A.X, CB.Y, B.X, B.Y), 0, 0, AllCorners, 1);
    C.FillRect(RectF(A.X, CA.Y, CA.X, CB.Y), 0, 0, AllCorners, 1);
    C.FillRect(RectF(CB.X, CA.Y, B.X, CB.Y), 0, 0, AllCorners, 1);
    C.Stroke.Kind := TBrushKind.Solid;
    C.Stroke.Color := TAlphaColors.White;
    C.Stroke.Dash := TStrokeDash.Solid;
    C.Stroke.Thickness := 1;
    C.DrawRect(RectF(CA.X, CA.Y, CB.X, CB.Y), 0, 0, AllCorners, 1);
  end;
  (* fixed level grid, about every 40 px *)
  X := A.X + 40;
  while X < B.X - 4 do
  begin
    DrawLine(C, PointF(X, A.Y), PointF(X, B.Y), clGridDark, 1);
    DrawLine(C, PointF(X + 1, A.Y), PointF(X + 1, B.Y), clGrid, 1);
    X := X + 40;
  end;
  Y := A.Y + 40;
  while Y < B.Y - 4 do
  begin
    DrawLine(C, PointF(A.X, Y), PointF(B.X, Y), clGridDark, 1);
    DrawLine(C, PointF(A.X, Y + 1), PointF(B.X, Y + 1), clGrid, 1);
    Y := Y + 40;
  end;
  if FDrawing then
  begin
    DrawLine(C, FLineA, FLineB, clGridDark, 3);
    DrawLine(C, FLineA, FLineB, clHot, 1.5);
  end;
end;

procedure TStraightenDlg.MouseDn(P: TPointF);
begin
  FDrawing := True;
  FLineA := P;
  FLineB := P;
end;

procedure TStraightenDlg.MouseMv(P: TPointF; Down: Boolean);
begin
  if not FDrawing then Exit;
  FLineB := P;
  FBox.Repaint;
end;

procedure TStraightenDlg.MouseUpAt(P: TPointF);
var
  A: Single;
begin
  if not FDrawing then Exit;
  FDrawing := False;
  FLineB := P;
  if Max(Abs(FLineB.X - FLineA.X), Abs(FLineB.Y - FLineA.Y)) >= 10 then
  begin
    (* the line is drawn on the current preview: correct on top of it *)
    A := ArcTan2(FLineB.Y - FLineA.Y, FLineB.X - FLineA.X) * 180 / Pi;
    while A > 90 do A := A - 180;
    while A < -90 do A := A + 180;
    if A > 45 then A := A - 90
    else if A < -45 then A := A + 90;
    FAngle.Value := EnsureRange(FAngle.Value - A, -45, 45);
  end;
  FBox.Repaint;
end;

(* ---------- red-eye ---------- *)

constructor TRedEyeDlg.CreateRedEye(AHost: TFPHost);
var
  D: TImgDocument;
  SB, OR_: TIntRect;
  Crop: TRaster;
  PadX, PadY, X, Y, DX, DY: Integer;
begin
  inherited CreateWarp(AHost, 'Red-Eye Removal');
  D := FHost.Doc;
  FObj := D.Active;
  OR_ := FObj.DocRect;
  FHasSel := D.HasSelection;
  if FHasSel then
  begin
    SB := IntersectIntRect(D.Mask.Bounds, OR_);
    if RectIsEmpty(SB) then FHasSel := False;
  end;
  if FHasSel then
  begin
    (* zoom in on the selection with some context around it *)
    PadX := Max(16, RectWidth(SB) div 2);
    PadY := Max(16, RectHeight(SB) div 2);
    FSrcRect := IntersectIntRect(IntRect(SB.Left - PadX, SB.Top - PadY, SB.Right + PadX, SB.Bottom + PadY), OR_);
    SetLength(FRects, 1);
    FRects[0] := SB;
  end
  else
    FSrcRect := OR_;
  SetView(FSrcRect.Left, FSrcRect.Top, FSrcRect.Right, FSrcRect.Bottom);
  Crop := TRaster.Create(RectWidth(FSrcRect), RectHeight(FSrcRect));
  try
    Crop.CopyRect(FObj.Raster, IntRect(FSrcRect.Left - FObj.Left, FSrcRect.Top - FObj.Top,
      FSrcRect.Right - FObj.Left, FSrcRect.Bottom - FObj.Top), 0, 0);
    FSmall := DownscaleRaster(Crop, ViewMaxSide(Crop.Width, Crop.Height));
  finally
    Crop.Free;
  end;
  FK := FSmall.Width / Max(1, RectWidth(FSrcRect));
  if FHasSel then
  begin
    FSmallMask := TMask.Create(FSmall.Width, FSmall.Height);
    for Y := 0 to FSmall.Height - 1 do
      for X := 0 to FSmall.Width - 1 do
      begin
        DX := FSrcRect.Left + Trunc((X + 0.5) / FK);
        DY := FSrcRect.Top + Trunc((Y + 0.5) / FK);
        if (DX < D.Width) and (DY < D.Height) and (DX >= 0) and (DY >= 0) then
          FSmallMask[X, Y] := D.Mask[DX, DY];
      end;
  end;
  FStrength := AddTrack('Strength', 0, 100, 85, FStrL);
  FThreshold := AddTrack('Red threshold', 0, 200, 60, FThrL);
  FOriginal := AddCheck('Show original', False);
  FClearBtn := AddButton('Clear rectangles', PanelX, FPanelY, PanelW);
  FClearBtn.OnClick := ClearClick;
  FClearBtn.Visible := not FHasSel;
  FPanelY := FPanelY + 38;
  if FHasSel then
    FInfo.Text := 'Working on the selection. Raise the threshold if skin turns grey.'
  else
    FInfo.Text := 'Drag a rectangle around each red eye in the preview.';
  UpdateOk;
  UpdatePreview;
end;

destructor TRedEyeDlg.Destroy;
begin
  FSmall.Free;
  FSmallMask.Free;
  inherited;
end;

procedure TRedEyeDlg.UpdateOk;
begin
  FOkBtn.Enabled := Length(FRects) > 0;
end;

procedure TRedEyeDlg.ClearClick(Sender: TObject);
begin
  SetLength(FRects, 0);
  UpdateOk;
  Refresh;
end;

procedure TRedEyeDlg.UpdatePreview;
var
  W: TRaster;
  I: Integer;
  R: TIntRect;
begin
  FStrL.Text := Format('%d%%', [Round(FStrength.Value)]);
  FThrL.Text := Format('%d', [Round(FThreshold.Value)]);
  W := FSmall.Clone;
  try
    if not FOriginal.IsChecked then
      for I := 0 to High(FRects) do
      begin
        R.Left := Floor((FRects[I].Left - FSrcRect.Left) * FK);
        R.Top := Floor((FRects[I].Top - FSrcRect.Top) * FK);
        R.Right := Ceil((FRects[I].Right - FSrcRect.Left) * FK);
        R.Bottom := Ceil((FRects[I].Bottom - FSrcRect.Top) * FK);
        RemoveRedEye(W, R, FSmallMask, 0, 0, FStrength.Value / 100, FThreshold.Value);
      end;
    ShowRaster(W, FSrcRect.Left, FSrcRect.Top, RectWidth(FSrcRect), RectHeight(FSrcRect));
  finally
    W.Free;
  end;
end;

procedure TRedEyeDlg.Overlay(C: TCanvas);
var
  I: Integer;
  A, B: TPointF;
begin
  C.Stroke.Kind := TBrushKind.Solid;
  C.Stroke.Thickness := 1;
  if not FHasSel then
    for I := 0 to High(FRects) do
    begin
      A := DocToScr(FRects[I].Left, FRects[I].Top);
      B := DocToScr(FRects[I].Right, FRects[I].Bottom);
      C.Stroke.Color := clOutline;
      C.Stroke.Dash := TStrokeDash.Dash;
      C.DrawEllipse(RectF(A.X, A.Y, B.X, B.Y), 0.9);
      C.Stroke.Dash := TStrokeDash.Solid;
      C.DrawRect(RectF(A.X, A.Y, B.X, B.Y), 0, 0, AllCorners, 0.5);
    end;
  if FDragging then
  begin
    C.Stroke.Color := clHot;
    C.Stroke.Dash := TStrokeDash.Dash;
    C.DrawRect(RectF(Min(FDragA.X, FDragB.X), Min(FDragA.Y, FDragB.Y),
      Max(FDragA.X, FDragB.X), Max(FDragA.Y, FDragB.Y)), 0, 0, AllCorners, 1);
    C.Stroke.Dash := TStrokeDash.Solid;
  end;
end;

procedure TRedEyeDlg.MouseDn(P: TPointF);
begin
  if FHasSel then Exit;
  FDragging := True;
  FDragA := P;
  FDragB := P;
end;

procedure TRedEyeDlg.MouseMv(P: TPointF; Down: Boolean);
begin
  if not FDragging then Exit;
  FDragB := P;
  FBox.Repaint;
end;

procedure TRedEyeDlg.MouseUpAt(P: TPointF);
var
  A, B: TPointF;
  R: TIntRect;
  N: Integer;
begin
  if not FDragging then Exit;
  FDragging := False;
  A := ScrToDoc(Min(FDragA.X, P.X), Min(FDragA.Y, P.Y));
  B := ScrToDoc(Max(FDragA.X, P.X), Max(FDragA.Y, P.Y));
  R := IntersectIntRect(IntRect(Floor(A.X), Floor(A.Y), Ceil(B.X), Ceil(B.Y)), FSrcRect);
  if (RectWidth(R) >= 3) and (RectHeight(R) >= 3) then
  begin
    N := Length(FRects);
    SetLength(FRects, N + 1);
    FRects[N] := R;
    UpdateOk;
  end;
  Refresh;
end;

procedure TRedEyeDlg.Apply;
var
  I, N: Integer;
  R: TIntRect;
  M: TMask;
begin
  FHost.Undo.Push('Red-Eye Removal');
  N := 0;
  if FHasSel then M := FHost.Doc.Mask else M := nil;
  for I := 0 to High(FRects) do
  begin
    R := FRects[I];
    R := IntRect(R.Left - FObj.Left, R.Top - FObj.Top, R.Right - FObj.Left, R.Bottom - FObj.Top);
    Inc(N, RemoveRedEye(FObj.Raster, R, M, FObj.Left, FObj.Top, FStrength.Value / 100, FThreshold.Value));
  end;
  FHost.Doc.Changed;
  FHost.DocChanged;
  FHost.SetStatus(Format('Red-eye removal changed %d pixels', [N]));
end;

(* ---------- commands ---------- *)

procedure RunPersp(Host: TFPHost; Free: Boolean);
var
  Dlg: TPerspDlg;
  Obj: TImgObject;
  R: TRaster;
  NL, NT: Integer;
  UndoName: string;
  R16: TRaster16;
begin
  Obj := ActiveEditable(Host);
  if Obj = nil then Exit;
  Dlg := TPerspDlg.CreatePersp(Host, Free);
  try
    if Dlg.ShowModal = mrOk then
    begin
      if Free then UndoName := 'Free Distort' else UndoName := 'Perspective';
      if HiWarpReady(Host, Obj) then (* hifx *)
      begin
        R16 := PerspectiveWarp16(ObjHi(Obj), Obj.Left, Obj.Top, Dlg.Corners, Dlg.Quality, NL, NT);
        ReplaceObjectHi(Host, Obj, R16, NL, NT, UndoName);
      end
      else
      begin
        R := PerspectiveWarp(Obj.Raster, Obj.Left, Obj.Top, Dlg.Corners, Dlg.Quality, NL, NT);
        ReplaceObjectRaster(Host, Obj, R, NL, NT, UndoName);
      end;
    end;
  finally
    Dlg.Free;
  end;
end;

procedure CmdPerspective(Host: TFPHost);
begin
  RunPersp(Host, False);
end;

procedure CmdFreeDistort(Host: TFPHost);
begin
  RunPersp(Host, True);
end;

procedure CmdSkew(Host: TFPHost);
var
  Dlg: TSkewDlg;
  Obj: TImgObject;
  R: TRaster;
  NL, NT: Integer;
  R16: TRaster16;
begin
  Obj := ActiveEditable(Host);
  if Obj = nil then Exit;
  Dlg := TSkewDlg.CreateSkew(Host);
  try
    if Dlg.ShowModal = mrOk then
    begin
      if HiWarpReady(Host, Obj) then (* hifx *)
      begin
        R16 := PerspectiveWarp16(ObjHi(Obj), Obj.Left, Obj.Top,
          SkewQuad(Obj.Left, Obj.Top, Obj.Left + Obj.Raster.Width, Obj.Top + Obj.Raster.Height,
          Dlg.FH.Value, Dlg.FV.Value), Dlg.Quality, NL, NT);
        ReplaceObjectHi(Host, Obj, R16, NL, NT, 'Skew');
      end
      else
      begin
        R := SkewRaster(Obj.Raster, Obj.Left, Obj.Top, Dlg.FH.Value, Dlg.FV.Value, Dlg.Quality, NL, NT);
        ReplaceObjectRaster(Host, Obj, R, NL, NT, 'Skew');
      end;
    end;
  finally
    Dlg.Free;
  end;
end;

procedure CmdMeshWarp(Host: TFPHost);
var
  Dlg: TMeshDlg;
  Obj: TImgObject;
  R: TRaster;
  OX, OY: Integer;
  R16: TRaster16;
begin
  Obj := ActiveEditable(Host);
  if Obj = nil then Exit;
  Dlg := TMeshDlg.CreateMesh(Host);
  try
    if Dlg.ShowModal = mrOk then
    begin
      if HiWarpReady(Host, Obj) then (* hifx *)
      begin
        R16 := MeshWarp16(ObjHi(Obj), Dlg.Mesh, Dlg.Quality, OX, OY);
        ReplaceObjectHi(Host, Obj, R16, Obj.Left + OX, Obj.Top + OY, 'Mesh Warp');
      end
      else
      begin
        R := MeshWarp(Obj.Raster, Dlg.Mesh, Dlg.Quality, OX, OY);
        ReplaceObjectRaster(Host, Obj, R, Obj.Left + OX, Obj.Top + OY, 'Mesh Warp');
      end;
    end;
  finally
    Dlg.Free;
  end;
end;

procedure CmdLens(Host: TFPHost);
var
  Dlg: TLensDlg;
  Obj: TImgObject;
  K1, K2, S: Single;
begin
  Obj := ActiveEditable(Host);
  if Obj = nil then Exit;
  Dlg := TLensDlg.CreateLens(Host);
  try
    if Dlg.ShowModal = mrOk then
    begin
      Dlg.Values(K1, K2, S);
      if HiWarpReady(Host, Obj) then (* hifx *)
        ReplaceObjectHi(Host, Obj, LensCorrect16(ObjHi(Obj), K1, K2, S, Dlg.Quality),
          Obj.Left, Obj.Top, 'Lens Correction')
      else
        ReplaceObjectRaster(Host, Obj, LensCorrect(Obj.Raster, K1, K2, S, Dlg.Quality),
          Obj.Left, Obj.Top, 'Lens Correction');
    end;
  finally
    Dlg.Free;
  end;
end;

procedure CmdStraighten(Host: TFPHost);
var
  Dlg: TStraightenDlg;
begin
  if Host.Doc = nil then Exit;
  Dlg := TStraightenDlg.CreateStraighten(Host);
  try
    if (Dlg.ShowModal = mrOk) and (Abs(Dlg.Angle) > 1E-3) then
    begin
      Host.Undo.Push('Straighten');
      StraightenDocument(Host.Doc, Dlg.Angle, Dlg.AutoCrop, Dlg.Quality);
      Host.Doc.Changed;
      Host.DocChanged;
      Host.SetStatus(Format('Straightened by %.1f degrees', [Dlg.Angle]));
    end;
  finally
    Dlg.Free;
  end;
end;

procedure CmdRedEye(Host: TFPHost);
var
  Dlg: TRedEyeDlg;
begin
  if ActiveEditable(Host) = nil then Exit;
  Dlg := TRedEyeDlg.CreateRedEye(Host);
  try
    if Dlg.ShowModal = mrOk then Dlg.Apply;
  finally
    Dlg.Free;
  end;
end;

initialization
  RegisterCommand('Object', 'Distort', 'Perspective...', 0, fnDoc, CmdPerspective);
  RegisterCommand('Object', 'Distort', 'Free Distort...', 0, fnDoc, CmdFreeDistort);
  RegisterCommand('Object', 'Distort', 'Skew...', 0, fnDoc, CmdSkew);
  RegisterCommand('Object', 'Distort', 'Mesh Warp...', 0, fnDoc, CmdMeshWarp);
  RegisterCommand('Object', 'Distort', 'Lens Correction...', 0, fnDoc, CmdLens);
  RegisterCommand('Image', '', 'Straighten...', 0, fnDoc, CmdStraighten);
  RegisterCommand('Effects', 'Photo', 'Red-Eye Removal...', 0, fnDoc, CmdRedEye);
end.
