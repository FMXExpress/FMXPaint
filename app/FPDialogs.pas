unit FPDialogs;

(*
  FMXPaint - dialogs. All forms are built in code with
  TForm.CreateNew, so no .fmx resources are needed.
*)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.StdCtrls, FMX.Edit,
  FMX.ListBox, FMX.Layouts, FMX.SpinBox, FMX.Colors, FMX.Objects, FMX.Memo,
  FMX.Dialogs,
  ImgCore, ImgFilters, ImgGif, ImgTransform, FPBridge,
  ImgBlend; (* layers: blend mode order *)

type
  TSingleArray = array of Single;

  (* base class with helpers for code-built dialogs *)
  TFPDialog = class(TForm)
  protected
    FOkBtn, FCancelBtn: TButton;
    function AddLabel(const AText: string; X, Y: Single; W: Single = 110): TLabel;
    function AddSpin(X, Y, W: Single; AMin, AMax, AValue: Double): TSpinBox;
    function AddTrack(X, Y, W: Single; AMin, AMax, AValue: Single): TTrackBar;
    function AddCheck(const AText: string; X, Y: Single; Checked: Boolean; W: Single = 160): TCheckBox;
    function AddCombo(X, Y, W: Single; const Items: array of string; Index: Integer): TComboBox;
    function AddEdit(X, Y, W: Single; const AText: string): TEdit;
    function AddButton(const AText: string; X, Y, W: Single; AResult: TModalResult = mrNone): TButton;
    procedure AddOkCancel(const OkText: string = 'OK');
  public
    constructor CreateDlg(const ACaption: string; AWidth, AHeight: Integer); virtual;
    function Execute: Boolean;
  end;

function DlgPickColor(var C: TPixel; const ACaption: string = 'Choose Colour'): Boolean;
function DlgNewImage(var W, H: Integer; var BgKind: Integer): Boolean; (* 0 white, 1 transparent, 2 primary *)
function DlgResize(Doc: TImgDocument; var W, H: Integer): Boolean;
(* Object > Transform: new size in pixels, angle in degrees (clockwise) *)
function DlgTransform(Obj: TImgObject; var NewW, NewH: Integer; var Angle: Single;
  var Quality: TResampleQuality): Boolean;
function DlgCanvasSize(Doc: TImgDocument; var W, H, OffX, OffY: Integer): Boolean;
function DlgNumber(const ACaption, APrompt: string; AMin, AMax: Integer; var Value: Integer): Boolean;
(* single-line text prompt; False on Cancel or an empty (trimmed) answer *)
function DlgString(const ACaption, APrompt: string; var Value: string): Boolean;
function DlgEffectsGallery(Doc: TImgDocument; var FilterIndex: Integer;
  var Params: TSingleArray; var Color: TPixel): Boolean;
(* macro playback: the gallery opens on FilterIndex with Params as the
   starting values (DlgEffectsGallery starts from the defaults) *)
function DlgEffectsGalleryWith(Doc: TImgDocument; var FilterIndex: Integer;
  var Params: TSingleArray; var Color: TPixel): Boolean;
function DlgObjectProps(Obj: TImgObject; var AName: string; var AOpacity: Byte;
  var ABlend: TBlendMode; var AVisible, ALocked: Boolean): Boolean;
function DlgText(var P: TTextParams): Boolean;
procedure DlgExportWeb(Doc: TImgDocument);
function DlgAnimGif(var Delay, Loop, Colors: Integer; var KeepBg: Boolean;
  var Dither: TGifDither): Boolean;
procedure DlgAbout;
procedure DlgImageInfo(Doc: TImgDocument; UndoBytes: Int64; UndoSteps: Integer);

function PixelHex(const P: TPixel): string;
function SizeText(Bytes: Int64): string;

(* text16: the Linux (Ubuntu) style lays a spin box's buttons out beside
   the text area and keeps a 21-pixel margin for them as well, so a box
   narrower than about 100 pixels shows its value cut or not at all;
   FixSpinBox gives the margins back when the box is drawn (Linux only) *)
procedure FixSpinBox(S: TSpinBox);

var
  (* anchor (0..8, row-major, 4 = centre) chosen in the last DlgCanvasSize *)
  DlgCanvasLastAnchor: Integer = 4;

implementation

(* ---- text16 ---- *)
{$IFDEF LINUX}
type
  TSpinBoxFix = class
  public
    class procedure Painting(Sender: TObject; Canvas: TCanvas; const ARect: TRectF);
  end;

function FindStyleObj(Obj: TFmxObject; const Name: string): TFmxObject;
var
  I: Integer;
begin
  Result := nil;
  if Obj = nil then Exit;
  if SameText(Obj.StyleName, Name) then Exit(Obj);
  for I := 0 to Obj.ChildrenCount - 1 do
  begin
    Result := FindStyleObj(Obj.Children[I], Name);
    if Result <> nil then Exit;
  end;
end;

class procedure TSpinBoxFix.Painting(Sender: TObject; Canvas: TCanvas; const ARect: TRectF);
var
  C, Mi, Pl: TFmxObject;
begin
  if not (Sender is TFmxObject) then Exit;
  C := FindStyleObj(TFmxObject(Sender), 'content');
  Mi := FindStyleObj(TFmxObject(Sender), 'minusbutton');
  Pl := FindStyleObj(TFmxObject(Sender), 'plusbutton');
  if not (C is TControl) then Exit;
  if (Mi is TControl) and (TControl(Mi).Align = TAlignLayout.Left) and (TControl(C).Margins.Left > 2) then
    TControl(C).Margins.Left := 2;
  if (Pl is TControl) and (TControl(Pl).Align = TAlignLayout.Right) and (TControl(C).Margins.Right > 2) then
    TControl(C).Margins.Right := 2;
end;
{$ENDIF}

procedure FixSpinBox(S: TSpinBox);
begin
{$IFDEF LINUX}
  if (S <> nil) and not Assigned(S.OnPainting) then S.OnPainting := TSpinBoxFix.Painting;
{$ENDIF}
end;
(* ---- end text16 ---- *)

var
  GEffectsInit: TSingleArray;      (* DlgEffectsGalleryWith: starting values *)
  GEffectsInitIndex: Integer = -1;

function PixelHex(const P: TPixel): string;
begin
  Result := Format('#%.2X%.2X%.2X', [P.R, P.G, P.B]);
end;

function SizeText(Bytes: Int64): string;
begin
  if Bytes < 1024 then Result := Format('%d bytes', [Bytes])
  else if Bytes < 1024 * 1024 then Result := Format('%.1f KB', [Bytes / 1024])
  else Result := Format('%.1f MB', [Bytes / (1024 * 1024)]);
end;

(* ---------- TFPDialog ---------- *)

constructor TFPDialog.CreateDlg(const ACaption: string; AWidth, AHeight: Integer);
begin
  inherited CreateNew(nil);
  Caption := ACaption;
  BorderStyle := TFmxFormBorderStyle.Single;
  BorderIcons := [TBorderIcon.biSystemMenu];
  Position := TFormPosition.MainFormCenter;
  ClientWidth := AWidth;
  ClientHeight := AHeight;
end;

function TFPDialog.Execute: Boolean;
begin
  Result := ShowModal = mrOk;
end;

function TFPDialog.AddLabel(const AText: string; X, Y: Single; W: Single): TLabel;
begin
  Result := TLabel.Create(Self);
  Result.Parent := Self;
  Result.SetBounds(X, Y, W, 22);
  Result.Text := AText;
end;

function TFPDialog.AddSpin(X, Y, W: Single; AMin, AMax, AValue: Double): TSpinBox;
begin
  Result := TSpinBox.Create(Self);
  Result.Parent := Self;
  Result.SetBounds(X, Y, W, 24);
  Result.Min := AMin;
  Result.Max := AMax;
  Result.Value := AValue;
  FixSpinBox(Result); (* text16 *)
end;

function TFPDialog.AddTrack(X, Y, W: Single; AMin, AMax, AValue: Single): TTrackBar;
begin
  Result := TTrackBar.Create(Self);
  Result.Parent := Self;
  Result.SetBounds(X, Y + 2, W, 20);
  Result.Min := AMin;
  Result.Max := AMax;
  Result.Value := AValue;
end;

function TFPDialog.AddCheck(const AText: string; X, Y: Single; Checked: Boolean; W: Single): TCheckBox;
begin
  Result := TCheckBox.Create(Self);
  Result.Parent := Self;
  Result.SetBounds(X, Y, W, 22);
  Result.Text := AText;
  Result.IsChecked := Checked;
end;

function TFPDialog.AddCombo(X, Y, W: Single; const Items: array of string; Index: Integer): TComboBox;
var
  I: Integer;
begin
  Result := TComboBox.Create(Self);
  Result.Parent := Self;
  Result.SetBounds(X, Y, W, 24);
  for I := 0 to High(Items) do Result.Items.Add(Items[I]);
  if (Index >= 0) and (Index < Result.Items.Count) then Result.ItemIndex := Index;
end;

function TFPDialog.AddEdit(X, Y, W: Single; const AText: string): TEdit;
begin
  Result := TEdit.Create(Self);
  Result.Parent := Self;
  Result.SetBounds(X, Y, W, 24);
  Result.Text := AText;
end;

function TFPDialog.AddButton(const AText: string; X, Y, W: Single; AResult: TModalResult): TButton;
begin
  Result := TButton.Create(Self);
  Result.Parent := Self;
  Result.SetBounds(X, Y, W, 28);
  Result.Text := AText;
  Result.ModalResult := AResult;
end;

procedure TFPDialog.AddOkCancel(const OkText: string);
begin
  FOkBtn := AddButton(OkText, ClientWidth - 190, ClientHeight - 40, 85, mrOk);
  FOkBtn.Default := True;
  FCancelBtn := AddButton('Cancel', ClientWidth - 98, ClientHeight - 40, 85, mrCancel);
  FCancelBtn.Cancel := True;
end;

(* ---------- colour picker ---------- *)

type
  TColorDlg = class(TFPDialog)
  private
    FPanel: TColorPanel;
    FHex: TEdit;
    FSwatch: TRectangle;
    FUpdating: Boolean;
    procedure PanelChange(Sender: TObject);
    procedure HexChange(Sender: TObject);
  public
    constructor Create(const C: TPixel; const ACaption: string); reintroduce;
    function GetColor: TPixel;
  end;

constructor TColorDlg.Create(const C: TPixel; const ACaption: string);
begin
  inherited CreateDlg(ACaption, 330, 330);
  FPanel := TColorPanel.Create(Self);
  FPanel.Parent := Self;
  FPanel.SetBounds(10, 10, 220, 260);
  FPanel.UseAlpha := False;
  FPanel.Color := PixelToAlphaColor(MakePixel(C.R, C.G, C.B, 255));
  FPanel.OnChange := PanelChange;
  FSwatch := TRectangle.Create(Self);
  FSwatch.Parent := Self;
  FSwatch.SetBounds(245, 10, 72, 60);
  FSwatch.Fill.Color := FPanel.Color;
  AddLabel('Hex', 245, 80, 70);
  FHex := AddEdit(245, 102, 72, PixelHex(C));
  FHex.OnChange := HexChange;
  AddOkCancel;
end;

procedure TColorDlg.PanelChange(Sender: TObject);
begin
  if FUpdating then Exit;
  FUpdating := True;
  try
    FSwatch.Fill.Color := FPanel.Color;
    FHex.Text := PixelHex(AlphaColorToPx(FPanel.Color));
  finally
    FUpdating := False;
  end;
end;

procedure TColorDlg.HexChange(Sender: TObject);
var
  S: string;
  V: Integer;
begin
  if FUpdating then Exit;
  S := Trim(FHex.Text);
  if (S <> '') and (S[1] = '#') then Delete(S, 1, 1);
  if (Length(S) = 6) and TryStrToInt('$' + S, V) then
  begin
    FUpdating := True;
    try
      FPanel.Color := $FF000000 or TAlphaColor(V);
      FSwatch.Fill.Color := FPanel.Color;
    finally
      FUpdating := False;
    end;
  end;
end;

function TColorDlg.GetColor: TPixel;
begin
  Result := AlphaColorToPx(FPanel.Color);
  Result.A := 255;
end;

function DlgPickColor(var C: TPixel; const ACaption: string): Boolean;
var
  D: TColorDlg;
begin
  D := TColorDlg.Create(C, ACaption);
  try
    Result := D.Execute;
    if Result then C := D.GetColor;
  finally
    D.Free;
  end;
end;

(* ---------- New image ---------- *)

type
  TNewImageDlg = class(TFPDialog)
  private
    FPreset: TComboBox;
    FW, FH: TSpinBox;
    FBg: array[0..2] of TRadioButton;
    procedure PresetChange(Sender: TObject);
  public
    constructor Create(W, H, Bg: Integer); reintroduce;
  end;

const
  PresetNames: array[0..8] of string = ('Custom', 'Web banner 468 x 60', '640 x 480',
    '800 x 600', '1024 x 768', '1280 x 720 (HD)', '1920 x 1080 (Full HD)',
    'A4 portrait @150 dpi (1240 x 1754)', 'A4 landscape @150 dpi (1754 x 1240)');
  PresetW: array[0..8] of Integer = (0, 468, 640, 800, 1024, 1280, 1920, 1240, 1754);
  PresetH: array[0..8] of Integer = (0, 60, 480, 600, 768, 720, 1080, 1754, 1240);

constructor TNewImageDlg.Create(W, H, Bg: Integer);
const
  BgNames: array[0..2] of string = ('White', 'Transparent', 'Primary colour');
var
  I: Integer;
begin
  inherited CreateDlg('New Image', 380, 260);
  AddLabel('Preset', 12, 14);
  FPreset := AddCombo(120, 12, 245, PresetNames, 0);
  FPreset.OnChange := PresetChange;
  AddLabel('Width (px)', 12, 50);
  FW := AddSpin(120, 48, 110, 1, 30000, W);
  AddLabel('Height (px)', 12, 84);
  FH := AddSpin(120, 82, 110, 1, 30000, H);
  AddLabel('Background', 12, 120);
  for I := 0 to 2 do
  begin
    FBg[I] := TRadioButton.Create(Self);
    FBg[I].Parent := Self;
    FBg[I].GroupName := 'newbg';
    FBg[I].SetBounds(120, 120 + I * 24, 200, 22);
    FBg[I].Text := BgNames[I];
    FBg[I].IsChecked := I = Bg;
  end;
  AddOkCancel;
end;

procedure TNewImageDlg.PresetChange(Sender: TObject);
var
  I: Integer;
begin
  I := FPreset.ItemIndex;
  if (I > 0) and (I <= High(PresetW)) then
  begin
    FW.Value := PresetW[I];
    FH.Value := PresetH[I];
  end;
end;

function DlgNewImage(var W, H: Integer; var BgKind: Integer): Boolean;
var
  D: TNewImageDlg;
  I: Integer;
begin
  D := TNewImageDlg.Create(W, H, BgKind);
  try
    Result := D.Execute;
    if Result then
    begin
      W := Round(D.FW.Value);
      H := Round(D.FH.Value);
      for I := 0 to 2 do
        if D.FBg[I].IsChecked then BgKind := I;
    end;
  finally
    D.Free;
  end;
end;

(* ---------- Resize ---------- *)

type
  TResizeDlg = class(TFPDialog)
  private
    FOrigW, FOrigH: Integer;
    FW, FH: TSpinBox;
    FUnits: TComboBox;
    FKeep: TCheckBox;
    FInfo: TLabel;
    FUpdating: Boolean;
    procedure WChange(Sender: TObject);
    procedure HChange(Sender: TObject);
    procedure UnitsChange(Sender: TObject);
    procedure UpdateInfo;
  public
    constructor Create(W, H: Integer); reintroduce;
    function PixW: Integer;
    function PixH: Integer;
  end;

constructor TResizeDlg.Create(W, H: Integer);
begin
  inherited CreateDlg('Image Size', 360, 220);
  FOrigW := W; FOrigH := H;
  AddLabel('Units', 12, 14);
  FUnits := AddCombo(120, 12, 120, ['Pixels', 'Percent'], 0);
  FUnits.OnChange := UnitsChange;
  AddLabel('Width', 12, 50);
  FW := AddSpin(120, 48, 120, 1, 30000, W);
  FW.OnChange := WChange;
  AddLabel('Height', 12, 84);
  FH := AddSpin(120, 82, 120, 1, 30000, H);
  FH.OnChange := HChange;
  FKeep := AddCheck('Keep aspect ratio', 120, 116, True);
  FInfo := AddLabel('', 12, 144, 330);
  AddOkCancel;
  UpdateInfo;
end;

function TResizeDlg.PixW: Integer;
begin
  if FUnits.ItemIndex = 1 then Result := Max(1, Round(FOrigW * FW.Value / 100))
  else Result := Max(1, Round(FW.Value));
end;

function TResizeDlg.PixH: Integer;
begin
  if FUnits.ItemIndex = 1 then Result := Max(1, Round(FOrigH * FH.Value / 100))
  else Result := Max(1, Round(FH.Value));
end;

procedure TResizeDlg.UpdateInfo;
begin
  FInfo.Text := Format('Original %d x %d  ->  new %d x %d', [FOrigW, FOrigH, PixW, PixH]);
end;

procedure TResizeDlg.WChange(Sender: TObject);
begin
  if FUpdating then Exit;
  FUpdating := True;
  try
    if FKeep.IsChecked then
    begin
      if FUnits.ItemIndex = 1 then FH.Value := FW.Value
      else FH.Value := Max(1, Round(FW.Value * FOrigH / FOrigW));
    end;
  finally
    FUpdating := False;
  end;
  UpdateInfo;
end;

procedure TResizeDlg.HChange(Sender: TObject);
begin
  if FUpdating then Exit;
  FUpdating := True;
  try
    if FKeep.IsChecked then
    begin
      if FUnits.ItemIndex = 1 then FW.Value := FH.Value
      else FW.Value := Max(1, Round(FH.Value * FOrigW / FOrigH));
    end;
  finally
    FUpdating := False;
  end;
  UpdateInfo;
end;

procedure TResizeDlg.UnitsChange(Sender: TObject);
begin
  FUpdating := True;
  try
    if FUnits.ItemIndex = 1 then
    begin
      FW.Max := 1000; FH.Max := 1000;
      FW.Value := 100; FH.Value := 100;
    end
    else
    begin
      FW.Max := 30000; FH.Max := 30000;
      FW.Value := FOrigW; FH.Value := FOrigH;
    end;
  finally
    FUpdating := False;
  end;
  UpdateInfo;
end;

function DlgResize(Doc: TImgDocument; var W, H: Integer): Boolean;
var
  D: TResizeDlg;
begin
  D := TResizeDlg.Create(Doc.Width, Doc.Height);
  try
    Result := D.Execute;
    if Result then
    begin
      W := D.PixW;
      H := D.PixH;
      Result := (W <> Doc.Width) or (H <> Doc.Height);
    end;
  finally
    D.Free;
  end;
end;

(* ---------- Object transform ---------- *)

type
  TTransformDlg = class(TResizeDlg)
  private
    FAngle: TEdit;
    FQuality: TComboBox;
  public
    constructor CreateT(W, H: Integer; Angle: Single; Q: TResampleQuality);
  end;

constructor TTransformDlg.CreateT(W, H: Integer; Angle: Single; Q: TResampleQuality);
begin
  inherited Create(W, H);
  Caption := 'Transform Object';
  ClientHeight := 290;
  AddLabel('Angle ('#$B0')', 12, 146);
  (* an edit, so fractional degrees can be typed *)
  FAngle := AddEdit(120, 144, 120, FormatFloat('0.##', Angle));
  AddLabel('clockwise', 250, 146, 100);
  AddLabel('Quality', 12, 180);
  FQuality := AddCombo(120, 178, 120, ['Nearest', 'Bilinear', 'Bicubic'], Ord(Q));
  FInfo.Position.Y := 214;
  FOkBtn.Position.Y := ClientHeight - 40;
  FCancelBtn.Position.Y := ClientHeight - 40;
end;

function DlgTransform(Obj: TImgObject; var NewW, NewH: Integer; var Angle: Single;
  var Quality: TResampleQuality): Boolean;
var
  D: TTransformDlg;
begin
  D := TTransformDlg.CreateT(Obj.Raster.Width, Obj.Raster.Height, Angle, Quality);
  try
    Result := D.Execute;
    if Result then
    begin
      NewW := D.PixW;
      NewH := D.PixH;
      Angle := EnsureRange(StrToFloatDef(StringReplace(Trim(D.FAngle.Text), ',', '.', []), 0,
        TFormatSettings.Invariant), -360, 360);
      if D.FQuality.ItemIndex >= 0 then Quality := TResampleQuality(D.FQuality.ItemIndex);
    end;
  finally
    D.Free;
  end;
end;

(* ---------- Canvas size ---------- *)

type
  TCanvasDlg = class(TFPDialog)
  private
    FW, FH: TSpinBox;
    FAnchor: Integer;
    FBtns: array[0..8] of TSpeedButton;
    procedure AnchorClick(Sender: TObject);
  public
    constructor Create(W, H: Integer); reintroduce;
  end;

constructor TCanvasDlg.Create(W, H: Integer);
var
  I: Integer;
  Dot: TCircle;
begin
  inherited CreateDlg('Canvas Size', 360, 230);
  AddLabel('Width', 12, 14);
  FW := AddSpin(80, 12, 100, 1, 30000, W);
  AddLabel('Height', 12, 48);
  FH := AddSpin(80, 46, 100, 1, 30000, H);
  AddLabel('Anchor', 210, 14);
  FAnchor := 4;
  for I := 0 to 8 do
  begin
    FBtns[I] := TSpeedButton.Create(Self);
    FBtns[I].Parent := Self;
    FBtns[I].SetBounds(210 + (I mod 3) * 34, 40 + (I div 3) * 34, 32, 32);
    FBtns[I].StaysPressed := True;
    FBtns[I].GroupName := 'anchor';
    FBtns[I].Tag := I;
    FBtns[I].Text := '';
    (* a drawn dot: the U+25CF glyph is missing from Wine's fonts *)
    Dot := TCircle.Create(FBtns[I]);
    Dot.Parent := FBtns[I];
    Dot.HitTest := False;
    Dot.SetBounds(11, 11, 10, 10);
    Dot.Fill.Color := $FF37474F;
    Dot.Stroke.Kind := TBrushKind.None;
    FBtns[I].IsPressed := I = FAnchor;
    FBtns[I].OnClick := AnchorClick;
  end;
  AddOkCancel;
end;

procedure TCanvasDlg.AnchorClick(Sender: TObject);
begin
  FAnchor := TSpeedButton(Sender).Tag;
  TSpeedButton(Sender).IsPressed := True;
end;

function DlgCanvasSize(Doc: TImgDocument; var W, H, OffX, OffY: Integer): Boolean;
var
  D: TCanvasDlg;
  AX, AY: Integer;
begin
  D := TCanvasDlg.Create(Doc.Width, Doc.Height);
  try
    Result := D.Execute;
    if Result then
    begin
      W := Round(D.FW.Value);
      H := Round(D.FH.Value);
      AX := D.FAnchor mod 3;
      AY := D.FAnchor div 3;
      DlgCanvasLastAnchor := D.FAnchor;
      OffX := ((W - Doc.Width) * AX) div 2;
      OffY := ((H - Doc.Height) * AY) div 2;
      Result := (W <> Doc.Width) or (H <> Doc.Height);
    end;
  finally
    D.Free;
  end;
end;

(* ---------- numeric parameter ---------- *)

function DlgNumber(const ACaption, APrompt: string; AMin, AMax: Integer; var Value: Integer): Boolean;
var
  D: TFPDialog;
  S: TSpinBox;
begin
  D := TFPDialog.CreateDlg(ACaption, 300, 120);
  try
    D.AddLabel(APrompt, 12, 16, 150);
    S := D.AddSpin(170, 14, 110, AMin, AMax, Value);
    D.AddOkCancel;
    Result := D.Execute;
    if Result then Value := Round(S.Value);
  finally
    D.Free;
  end;
end;

function DlgString(const ACaption, APrompt: string; var Value: string): Boolean;
var
  D: TFPDialog;
  E: TEdit;
begin
  D := TFPDialog.CreateDlg(ACaption, 340, 120);
  try
    D.AddLabel(APrompt, 12, 16, 80);
    E := D.AddEdit(92, 14, 236, Value);
    E.SelectAll;
    D.AddOkCancel;
    D.ActiveControl := E;
    Result := D.Execute and (Trim(E.Text) <> '');
    if Result then Value := Trim(E.Text);
  finally
    D.Free;
  end;
end;

(* ---------- Effects gallery ---------- *)

type
  TEffectsDlg = class(TFPDialog)
  private
    FDoc: TImgDocument;
    FObj: TImgObject;
    FCats: TListBox;
    FEffects: TListBox;
    FBefore, FAfter: TImage;
    (* Fit mode: downscaled copy of the whole object *)
    FSrc: TRaster;
    FMaskP: TMask;
    FScale: Single;          (* preview width / object width *)
    (* 100% mode: full-resolution crop around FSpot (object coordinates) *)
    FFull: Boolean;
    FCrop: TRaster;
    FCropMask: TMask;
    FCropOrg: TPoint;
    FSpot: TPointF;
    FDragging: Boolean;
    FDragStart, FDragSpot: TPointF;
    FFitBtn, FFullBtn: TSpeedButton;
    FIndex: Integer;
    FSliders: array[0..2] of TTrackBar;
    FSliderLbl: array[0..2] of TLabel;
    FSliderVal: array[0..2] of TLabel;
    FSpatial: array[0..2] of Boolean;
    FColorLbl: TLabel;
    FColorBox: TRectangle;
    FColor: TPixel;
    FTimer: TTimer;
    FInfoLbl: TLabel;
    FFilling: Boolean;
    procedure BuildSource;
    procedure FillCategories;
    procedure FillEffects;
    procedure CatChange(Sender: TObject);
    procedure EffectChange(Sender: TObject);
    procedure SliderChange(Sender: TObject);
    procedure ColorClick(Sender: TObject);
    procedure TimerTick(Sender: TObject);
    procedure SetupParams;
    procedure Schedule;
    procedure BuildCrop;
    procedure ShowBefore;
    procedure UpdateModeInfo;
    procedure ModeClick(Sender: TObject);
    procedure ImgMouseDown(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Single);
    procedure ImgMouseMove(Sender: TObject; Shift: TShiftState; X, Y: Single);
    procedure ImgMouseUp(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Single);
    function ValueText(I: Integer): string;
    procedure SetupImage(Img: TImage);
  public
    constructor Create(ADoc: TImgDocument; AIndex: Integer; const AColor: TPixel); reintroduce;
    destructor Destroy; override;
    function Params: TSingleArray;
  end;

constructor TEffectsDlg.Create(ADoc: TImgDocument; AIndex: Integer; const AColor: TPixel);
var
  I: Integer;
  L: TLabel;
begin
  inherited CreateDlg('Effects Gallery', 1000, 560);
  FDoc := ADoc;
  FIndex := AIndex;
  FColor := AColor;
  AddLabel('Category', 10, 6);
  FCats := TListBox.Create(Self);
  FCats.Parent := Self;
  FCats.SetBounds(10, 28, 130, 370);
  FCats.OnChange := CatChange;
  AddLabel('Effect', 150, 6);
  FEffects := TListBox.Create(Self);
  FEffects.Parent := Self;
  FEffects.SetBounds(150, 28, 160, 370);
  FEffects.OnChange := EffectChange;
  L := AddLabel('Before', 325, 6);
  L.Width := 100;
  FBefore := TImage.Create(Self);
  FBefore.Parent := Self;
  FBefore.SetBounds(325, 28, 330, 370);
  SetupImage(FBefore);
  AddLabel('After', 665, 6, 60);
  FAfter := TImage.Create(Self);
  FAfter.Parent := Self;
  FAfter.SetBounds(665, 28, 330, 370);
  SetupImage(FAfter);
  AddLabel('Preview:', 815, 4, 60);
  FFitBtn := TSpeedButton.Create(Self);
  FFitBtn.Parent := Self;
  FFitBtn.SetBounds(875, 3, 56, 22);
  FFitBtn.Text := 'Fit';
  FFitBtn.StaysPressed := True;
  FFitBtn.GroupName := 'fxpreview';
  FFitBtn.IsPressed := True;
  FFitBtn.Hint := 'Preview the whole object, scaled down (px settings are scaled to match)';
  FFitBtn.ShowHint := True;
  FFitBtn.OnClick := ModeClick;
  FFullBtn := TSpeedButton.Create(Self);
  FFullBtn.Parent := Self;
  FFullBtn.SetBounds(935, 3, 56, 22);
  FFullBtn.Text := '100%';
  FFullBtn.StaysPressed := True;
  FFullBtn.GroupName := 'fxpreview';
  FFullBtn.Hint := 'Preview a full-resolution part of the object; drag the preview to move it';
  FFullBtn.ShowHint := True;
  FFullBtn.OnClick := ModeClick;
  for I := 0 to 2 do
  begin
    FSliderLbl[I] := AddLabel('', 10, 410 + I * 30, 140);
    FSliders[I] := AddTrack(150, 410 + I * 30, 380, 0, 100, 50);
    FSliders[I].Tag := I;
    FSliders[I].OnChange := SliderChange;
    FSliderVal[I] := AddLabel('', 540, 410 + I * 30, 70);
  end;
  FColorLbl := AddLabel('Colour', 640, 410, 60);
  FColorBox := TRectangle.Create(Self);
  FColorBox.Parent := Self;
  FColorBox.SetBounds(700, 408, 60, 24);
  FColorBox.Fill.Color := PixelToAlphaColor(FColor);
  FColorBox.Cursor := crHandPoint;
  FColorBox.OnClick := ColorClick;
  FInfoLbl := AddLabel('', 10, 520, 600);
  FTimer := TTimer.Create(Self);
  FTimer.Enabled := False;
  FTimer.Interval := 180;
  FTimer.OnTimer := TimerTick;
  AddOkCancel('Apply');
  BuildSource;
  FillCategories;
end;

destructor TEffectsDlg.Destroy;
begin
  FTimer.Enabled := False;
  FSrc.Free;
  FMaskP.Free;
  FCrop.Free;
  FCropMask.Free;
  inherited;
end;

procedure TEffectsDlg.SetupImage(Img: TImage);
begin
  Img.WrapMode := TImageWrapMode.Fit;
  Img.HitTest := True;
  Img.AutoCapture := True;
  Img.OnMouseDown := ImgMouseDown;
  Img.OnMouseMove := ImgMouseMove;
  Img.OnMouseUp := ImgMouseUp;
end;

procedure TEffectsDlg.BuildCrop;
var
  CW, CH, X0, Y0, X, Y: Integer;
begin
  CW := Max(1, Min(FObj.Raster.Width, Round(FBefore.Width)));
  CH := Max(1, Min(FObj.Raster.Height, Round(FBefore.Height)));
  X0 := EnsureRange(Round(FSpot.X - CW / 2), 0, Max(0, FObj.Raster.Width - CW));
  Y0 := EnsureRange(Round(FSpot.Y - CH / 2), 0, Max(0, FObj.Raster.Height - CH));
  (* keep the spot inside the reachable range so drags feel direct *)
  FSpot := PointF(X0 + CW / 2, Y0 + CH / 2);
  if (FCrop <> nil) and (FCropOrg.X = X0) and (FCropOrg.Y = Y0) and
    (FCrop.Width = CW) and (FCrop.Height = CH) then Exit;
  FCropOrg := Point(X0, Y0);
  FreeAndNil(FCrop);
  FreeAndNil(FCropMask);
  FCrop := TRaster.Create(CW, CH);
  FCrop.CopyRect(FObj.Raster, IntRect(X0, Y0, X0 + CW, Y0 + CH), 0, 0);
  if FDoc.HasSelection then
  begin
    FCropMask := TMask.Create(CW, CH);
    for Y := 0 to CH - 1 do
      for X := 0 to CW - 1 do
        FCropMask[X, Y] := FDoc.Mask[FObj.Left + X0 + X, FObj.Top + Y0 + Y];
  end;
end;

procedure TEffectsDlg.ShowBefore;
begin
  if FFull then
  begin
    BuildCrop;
    RasterToBitmapChecker(FCrop, FBefore.Bitmap);
  end
  else
    RasterToBitmapChecker(FSrc, FBefore.Bitmap);
  FBefore.Repaint;
end;

procedure TEffectsDlg.UpdateModeInfo;
var
  S: string;
begin
  if FIndex >= 0 then S := FilterInfo(FIndex).Category + ' / ' + FilterInfo(FIndex).Name + '   '
  else S := '';
  if FFull and (FCrop <> nil) then
    FInfoLbl.Text := S + Format('Preview 100%%: %d x %d at %d, %d - drag the preview to move it',
      [FCrop.Width, FCrop.Height, FCropOrg.X, FCropOrg.Y])
  else if FScale < 0.999 then
    FInfoLbl.Text := S + Format('Preview at %d%% - px settings are scaled to match', [Round(FScale * 100)])
  else
    FInfoLbl.Text := S + 'Preview at 100%';
end;

procedure TEffectsDlg.ModeClick(Sender: TObject);
var
  Full: Boolean;
begin
  Full := Sender = FFullBtn;
  TSpeedButton(Sender).IsPressed := True;
  if Full = FFull then Exit;
  FFull := Full;
  if FFull then
  begin
    FBefore.WrapMode := TImageWrapMode.Center;
    FAfter.WrapMode := TImageWrapMode.Center;
    FBefore.Cursor := crSizeAll;
    FAfter.Cursor := crSizeAll;
  end
  else
  begin
    FBefore.WrapMode := TImageWrapMode.Fit;
    FAfter.WrapMode := TImageWrapMode.Fit;
    FBefore.Cursor := crDefault;
    FAfter.Cursor := crDefault;
  end;
  ShowBefore;
  UpdateModeInfo;
  Schedule;
end;

procedure TEffectsDlg.ImgMouseDown(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Single);
begin
  if not FFull or (Button <> TMouseButton.mbLeft) then Exit;
  FDragging := True;
  FDragStart := PointF(X, Y);
  FDragSpot := FSpot;
end;

procedure TEffectsDlg.ImgMouseMove(Sender: TObject; Shift: TShiftState; X, Y: Single);
begin
  if not FDragging then Exit;
  (* the 100% preview is shown 1:1, so one screen pixel is one image pixel *)
  FSpot := PointF(FDragSpot.X - (X - FDragStart.X), FDragSpot.Y - (Y - FDragStart.Y));
  ShowBefore;
  UpdateModeInfo;
  Schedule;
end;

procedure TEffectsDlg.ImgMouseUp(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Single);
begin
  FDragging := False;
end;

procedure TEffectsDlg.BuildSource;
var
  Obj: TImgObject;
  X, Y: Integer;
  SX, SY: Single;
begin
  Obj := FDoc.Active;
  FObj := Obj;
  FSpot := PointF(Obj.Raster.Width / 2, Obj.Raster.Height / 2);
  FSrc := DownscaleRaster(Obj.Raster, 360);
  FScale := FSrc.Width / Max(1, Obj.Raster.Width);
  RasterToBitmapChecker(FSrc, FBefore.Bitmap);
  FMaskP := nil;
  if FDoc.HasSelection then
  begin
    FMaskP := TMask.Create(FSrc.Width, FSrc.Height);
    SX := Obj.Raster.Width / FSrc.Width;
    SY := Obj.Raster.Height / FSrc.Height;
    for Y := 0 to FSrc.Height - 1 do
      for X := 0 to FSrc.Width - 1 do
        FMaskP[X, Y] := FDoc.Mask[Obj.Left + Trunc((X + 0.5) * SX), Obj.Top + Trunc((Y + 0.5) * SY)];
    (* an empty preview mask (selection misses the object) skips the filter *)
  end;
end;

procedure TEffectsDlg.FillCategories;
var
  I, Sel: Integer;
  C, Want: string;
begin
  FFilling := True;
  try
    FCats.Clear;
    Want := '';
    if (FIndex >= 0) and (FIndex < FilterCount) then Want := FilterInfo(FIndex).Category;
    for I := 0 to FilterCount - 1 do
    begin
      C := FilterInfo(I).Category;
      if FCats.Items.IndexOf(C) < 0 then FCats.Items.Add(C);
    end;
    Sel := FCats.Items.IndexOf(Want);
    if Sel < 0 then Sel := 0;
  finally
    FFilling := False;
  end;
  if FCats.Count > 0 then FCats.ItemIndex := Sel;
  FillEffects;
end;

procedure TEffectsDlg.FillEffects;
var
  I, Sel: Integer;
  Cat: string;
  Item: TListBoxItem;
begin
  FFilling := True;
  try
    FEffects.Clear;
    if FCats.ItemIndex < 0 then Exit;
    Cat := FCats.Items[FCats.ItemIndex];
    Sel := -1;
    for I := 0 to FilterCount - 1 do
      if FilterInfo(I).Category = Cat then
      begin
        Item := TListBoxItem.Create(FEffects);
        Item.Text := FilterInfo(I).Name;
        Item.Tag := I;
        FEffects.AddObject(Item);
        if I = FIndex then Sel := FEffects.Count - 1;
      end;
    if Sel < 0 then Sel := 0;
  finally
    FFilling := False;
  end;
  if FEffects.Count > 0 then
  begin
    FEffects.ItemIndex := Sel;
    EffectChange(nil);
  end;
end;

procedure TEffectsDlg.CatChange(Sender: TObject);
begin
  if FFilling then Exit;
  FIndex := -1;
  FillEffects;
end;

procedure TEffectsDlg.EffectChange(Sender: TObject);
begin
  if FFilling then Exit;
  if FEffects.Selected = nil then Exit;
  FIndex := FEffects.Selected.Tag;
  SetupParams;
  Schedule;
end;

procedure TEffectsDlg.SetupParams;
var
  Info: TFilterInfo;
  I: Integer;
  Integral: Boolean;
begin
  Info := FilterInfo(FIndex);
  FFilling := True;
  try
    for I := 0 to 2 do
    begin
      FSliders[I].Visible := I < Info.ParamCount;
      FSliderLbl[I].Visible := I < Info.ParamCount;
      FSliderVal[I].Visible := I < Info.ParamCount;
      FSpatial[I] := (I < Info.ParamCount) and Info.Params[I].Spatial;
      if I < Info.ParamCount then
      begin
        if FSpatial[I] and (Pos('px', LowerCase(Info.Params[I].Name)) = 0) then
          FSliderLbl[I].Text := Info.Params[I].Name + ' (px)'
        else
          FSliderLbl[I].Text := Info.Params[I].Name;
        FSliders[I].Min := Info.Params[I].MinValue;
        FSliders[I].Max := Info.Params[I].MaxValue;
        Integral := (Frac(Info.Params[I].MinValue) = 0) and (Frac(Info.Params[I].MaxValue) = 0) and
          (Info.Params[I].MaxValue - Info.Params[I].MinValue >= 4);
        if Integral then FSliders[I].Frequency := 1 else FSliders[I].Frequency := 0;
        FSliders[I].Value := Info.Params[I].DefValue;
        if (FIndex = GEffectsInitIndex) and (I < Length(GEffectsInit)) then
          FSliders[I].Value := GEffectsInit[I];
        FSliderVal[I].Text := ValueText(I);
      end;
    end;
    FColorLbl.Visible := Info.UsesColor;
    FColorBox.Visible := Info.UsesColor;
  finally
    FFilling := False;
  end;
  UpdateModeInfo;
end;

function TEffectsDlg.ValueText(I: Integer): string;
begin
  Result := FormatFloat('0.##', FSliders[I].Value);
  if FSpatial[I] then Result := Result + ' px';
end;

function TEffectsDlg.Params: TSingleArray;
var
  I, N: Integer;
begin
  N := 0;
  if FIndex >= 0 then N := FilterInfo(FIndex).ParamCount;
  SetLength(Result, N);
  for I := 0 to N - 1 do Result[I] := FSliders[I].Value;
end;

procedure TEffectsDlg.SliderChange(Sender: TObject);
var
  I: Integer;
begin
  I := TTrackBar(Sender).Tag;
  FSliderVal[I].Text := ValueText(I);
  if FFilling then Exit;
  Schedule;
end;

procedure TEffectsDlg.ColorClick(Sender: TObject);
var
  C: TPixel;
begin
  C := FColor;
  if DlgPickColor(C, 'Effect Colour') then
  begin
    FColor := C;
    FColorBox.Fill.Color := PixelToAlphaColor(C);
    Schedule;
  end;
end;

procedure TEffectsDlg.Schedule;
begin
  FTimer.Enabled := False;
  FTimer.Enabled := True;
end;

procedure TEffectsDlg.TimerTick(Sender: TObject);
var
  Tmp: TRaster;
  M: TMask;
  P: TSingleArray;
  SP: TFilterParamArray;
begin
  FTimer.Enabled := False;
  if FIndex < 0 then Exit;
  if FFull then
  begin
    BuildCrop;
    Tmp := FCrop.Clone;
    M := FCropMask;
  end
  else
  begin
    Tmp := FSrc.Clone;
    M := FMaskP;
  end;
  try
    P := Params;
    try
      (* a mask that misses the previewed pixels means no visible change *)
      if (M = nil) or not M.IsEmpty then
      begin
        if FFull then
          ApplyFilter(FIndex, Tmp, M, 0, 0, P, FColor, nil)
        else
        begin
          (* radius-type settings are in object pixels: shrink them with the preview *)
          SP := ScaleSpatialParams(FIndex, P, FScale);
          ApplyFilter(FIndex, Tmp, M, 0, 0, SP, FColor, nil);
        end;
      end;
    except
      on E: Exception do FInfoLbl.Text := 'Preview failed: ' + E.Message;
    end;
    RasterToBitmapChecker(Tmp, FAfter.Bitmap);
    FAfter.Repaint;
  finally
    Tmp.Free;
  end;
end;

function DlgEffectsGallery(Doc: TImgDocument; var FilterIndex: Integer;
  var Params: TSingleArray; var Color: TPixel): Boolean;
var
  D: TEffectsDlg;
begin
  Result := False;
  if (Doc = nil) or (Doc.Active = nil) or (FilterCount = 0) then Exit;
  D := TEffectsDlg.Create(Doc, FilterIndex, Color);
  try
    Result := D.Execute and (D.FIndex >= 0);
    if Result then
    begin
      FilterIndex := D.FIndex;
      Params := D.Params;
      Color := D.FColor;
    end;
  finally
    D.Free;
  end;
end;

function DlgEffectsGalleryWith(Doc: TImgDocument; var FilterIndex: Integer;
  var Params: TSingleArray; var Color: TPixel): Boolean;
begin
  GEffectsInit := Copy(Params);
  GEffectsInitIndex := FilterIndex;
  try
    Result := DlgEffectsGallery(Doc, FilterIndex, Params, Color);
  finally
    GEffectsInitIndex := -1;
    GEffectsInit := nil;
  end;
end;

(* ---------- Object properties ---------- *)

type
  TObjPropsDlg = class(TFPDialog)
  public
    FMap: array of TBlendMode; (* layers: combo item -> mode *)
  private
    FName: TEdit;
    FOpacity: TTrackBar;
    FOpLbl: TLabel;
    FBlend: TComboBox;
    FVisible, FLocked: TCheckBox;
    procedure OpChange(Sender: TObject);
  public
    constructor Create(Obj: TImgObject); reintroduce;
  end;

constructor TObjPropsDlg.Create(Obj: TImgObject);
var
  M: TBlendMode;
  I: Integer;
begin
  inherited CreateDlg('Object Properties', 380, 250);
  AddLabel('Name', 12, 14);
  FName := AddEdit(110, 12, 255, Obj.Name);
  AddLabel('Opacity', 12, 50);
  FOpacity := AddTrack(110, 48, 200, 0, 100, Round(Obj.Opacity * 100 / 255));
  FOpacity.Frequency := 1;
  FOpacity.OnChange := OpChange;
  FOpLbl := AddLabel('', 320, 50, 50);
  AddLabel('Merge mode', 12, 86);
  FBlend := AddCombo(110, 84, 180, [], -1);
  (* layers: Photoshop's order; Pass Through for groups only *)
  SetLength(FMap, 0);
  for I := 0 to BlendMenuCount - 1 do
  begin
    M := BlendMenuOrder[I];
    if (M = bmPassThrough) and not Obj.IsGroup then Continue;
    SetLength(FMap, Length(FMap) + 1);
    FMap[High(FMap)] := M;
    FBlend.Items.Add(BlendModeName(M));
    if M = Obj.BlendMode then FBlend.ItemIndex := High(FMap);
  end;
  FVisible := AddCheck('Visible', 110, 120, Obj.Visible);
  FLocked := AddCheck('Locked (protect from editing)', 110, 146, Obj.Locked, 250);
  AddOkCancel;
  OpChange(nil);
end;

procedure TObjPropsDlg.OpChange(Sender: TObject);
begin
  FOpLbl.Text := Format('%d%%', [Round(FOpacity.Value)]);
end;

function DlgObjectProps(Obj: TImgObject; var AName: string; var AOpacity: Byte;
  var ABlend: TBlendMode; var AVisible, ALocked: Boolean): Boolean;
var
  D: TObjPropsDlg;
begin
  D := TObjPropsDlg.Create(Obj);
  try
    Result := D.Execute;
    if Result then
    begin
      AName := D.FName.Text;
      AOpacity := EnsureRange(Round(D.FOpacity.Value * 255 / 100), 0, 255);
      if (D.FBlend.ItemIndex >= 0) and (D.FBlend.ItemIndex <= High(D.FMap)) then
        ABlend := D.FMap[D.FBlend.ItemIndex];
      AVisible := D.FVisible.IsChecked;
      ALocked := D.FLocked.IsChecked;
    end;
  finally
    D.Free;
  end;
end;

(* ---------- Text ---------- *)

type
  TTextDlg = class(TFPDialog)
  private
    FMemo: TMemo;
    FFont: TComboBox;
    FSize: TSpinBox;
    FBold, FItalic: TCheckBox;
    FColorBox: TRectangle;
    FColor: TPixel;
    procedure ColorClick(Sender: TObject);
  public
    constructor Create(const P: TTextParams); reintroduce;
  end;

var
  LastText: TTextParams;
  LastTextSet: Boolean = False;

constructor TTextDlg.Create(const P: TTextParams);
const
  Fonts: array[0..9] of string = ('Arial', 'Segoe UI', 'Times New Roman', 'Georgia',
    'Verdana', 'Tahoma', 'Courier New', 'Trebuchet MS', 'Impact', 'Comic Sans MS');
var
  I: Integer;
begin
  inherited CreateDlg('Text', 440, 330);
  AddLabel('Text', 12, 8);
  FMemo := TMemo.Create(Self);
  FMemo.Parent := Self;
  FMemo.SetBounds(12, 30, 416, 120);
  FMemo.Text := P.Text;
  AddLabel('Font', 12, 162, 60);
  FFont := AddCombo(80, 160, 200, Fonts, 0);
  for I := 0 to FFont.Items.Count - 1 do
    if SameText(FFont.Items[I], P.FontFamily) then FFont.ItemIndex := I;
  AddLabel('Size', 300, 162, 40);
  FSize := AddSpin(340, 160, 88, 4, 800, P.FontSize);
  FBold := AddCheck('Bold', 80, 196, P.Bold, 80);
  FItalic := AddCheck('Italic', 170, 196, P.Italic, 80);
  AddLabel('Colour', 12, 230, 60);
  FColor := P.Color;
  FColorBox := TRectangle.Create(Self);
  FColorBox.Parent := Self;
  FColorBox.SetBounds(80, 228, 60, 24);
  FColorBox.Fill.Color := PixelToAlphaColor(MakePixel(FColor.R, FColor.G, FColor.B));
  FColorBox.Cursor := crHandPoint;
  FColorBox.OnClick := ColorClick;
  AddOkCancel;
end;

procedure TTextDlg.ColorClick(Sender: TObject);
var
  C: TPixel;
begin
  C := FColor;
  if DlgPickColor(C, 'Text Colour') then
  begin
    FColor := C;
    FColorBox.Fill.Color := PixelToAlphaColor(C);
  end;
end;

function DlgText(var P: TTextParams): Boolean;
var
  D: TTextDlg;
  Init: TTextParams;
begin
  if LastTextSet then
  begin
    Init := LastText;
    Init.Color := P.Color;
  end
  else
  begin
    Init := P;
    Init.Text := 'FMXPaint';
    Init.FontFamily := 'Arial';
    Init.FontSize := 36;
    Init.Bold := True;
    Init.Italic := False;
  end;
  D := TTextDlg.Create(Init);
  try
    Result := D.Execute;
    if Result then
    begin
      P.Text := D.FMemo.Text;
      if D.FFont.ItemIndex >= 0 then P.FontFamily := D.FFont.Items[D.FFont.ItemIndex]
      else P.FontFamily := 'Arial';
      P.FontSize := D.FSize.Value;
      P.Bold := D.FBold.IsChecked;
      P.Italic := D.FItalic.IsChecked;
      P.Color := D.FColor;
      LastText := P;
      LastTextSet := True;
    end;
  finally
    D.Free;
  end;
end;

(* ---------- Export for Web ---------- *)

type
  TWebDlg = class(TFPDialog)
  private
    FDoc: TImgDocument;
    FFlat: TRaster;
    FFormat: TComboBox;
    FQuality: TTrackBar;
    FQualLbl: TLabel;
    FColors: TSpinBox;
    FDither: TComboBox;
    FPreview: TImage;
    FSizeLbl: TLabel;
    FTimer: TTimer;
    FEncoded: TMemoryStream;
    procedure AnyChange(Sender: TObject);
    procedure TimerTick(Sender: TObject);
    procedure Encode;
    function Ext: string;
  public
    constructor Create(ADoc: TImgDocument); reintroduce;
    destructor Destroy; override;
  end;

constructor TWebDlg.Create(ADoc: TImgDocument);
begin
  inherited CreateDlg('Export for Web', 760, 500);
  FDoc := ADoc;
  FFlat := TRaster.Create(ADoc.Width, ADoc.Height);
  ADoc.Composite(FFlat, False);
  FEncoded := TMemoryStream.Create;
  AddLabel('Format', 12, 14, 80);
  FFormat := AddCombo(100, 12, 150, ['PNG (lossless)', 'JPEG', 'GIF (indexed)'], 1);
  FFormat.OnChange := AnyChange;
  AddLabel('JPEG quality', 12, 50, 90);
  FQuality := AddTrack(100, 48, 150, 1, 100, 80);
  FQuality.Frequency := 1;
  FQuality.OnChange := AnyChange;
  FQualLbl := AddLabel('', 12, 72, 240);
  AddLabel('GIF colours', 12, 100, 90);
  FColors := AddSpin(100, 98, 100, 2, 256, 128);
  FColors.OnChange := AnyChange;
  AddLabel('GIF dither', 12, 134, 90);
  FDither := AddCombo(100, 132, 150, ['None', 'Ordered', 'Floyd-Steinberg'], 2);
  FDither.OnChange := AnyChange;
  AddLabel('Estimated size', 12, 176, 120);
  FSizeLbl := AddLabel('', 12, 198, 240);
  FSizeLbl.StyledSettings := FSizeLbl.StyledSettings - [TStyledSetting.Style];
  FSizeLbl.TextSettings.Font.Style := [TFontStyle.fsBold];
  AddLabel(Format('Image: %d x %d pixels', [ADoc.Width, ADoc.Height]), 12, 230, 240);
  FPreview := TImage.Create(Self);
  FPreview.Parent := Self;
  FPreview.SetBounds(265, 12, 483, 430);
  FPreview.WrapMode := TImageWrapMode.Fit;
  FTimer := TTimer.Create(Self);
  FTimer.Enabled := False;
  FTimer.Interval := 250;
  FTimer.OnTimer := TimerTick;
  AddOkCancel('Save...');
  Encode;
end;

destructor TWebDlg.Destroy;
begin
  FTimer.Enabled := False;
  FFlat.Free;
  FEncoded.Free;
  inherited;
end;

function TWebDlg.Ext: string;
begin
  case FFormat.ItemIndex of
    0: Result := '.png';
    2: Result := '.gif';
  else
    Result := '.jpg';
  end;
end;

procedure TWebDlg.AnyChange(Sender: TObject);
begin
  FQualLbl.Text := Format('Quality %d', [Round(FQuality.Value)]);
  FTimer.Enabled := False;
  FTimer.Enabled := True;
end;

procedure TWebDlg.TimerTick(Sender: TObject);
begin
  FTimer.Enabled := False;
  Encode;
end;

procedure TWebDlg.Encode;
var
  Gif: TGifAnimation;
  R, Shown: TRaster;
begin
  FQualLbl.Text := Format('Quality %d', [Round(FQuality.Value)]);
  FEncoded.Clear;
  R := nil;
  try
    try
      if Ext = '.gif' then
      begin
        Gif := TGifAnimation.Create;
        try
          Gif.Width := FFlat.Width;
          Gif.Height := FFlat.Height;
          Gif.MaxColors := Round(FColors.Value);
          Gif.Dither := TGifDither(Max(0, FDither.ItemIndex));
          Gif.LoopCount := 0;
          Gif.Transparent := False;
          Gif.AddFrame(FFlat.Clone, 0);
          Gif.SaveToStream(FEncoded);
        finally
          Gif.Free;
        end;
        Gif := TGifAnimation.Create;
        try
          FEncoded.Position := 0;
          Gif.LoadFromStream(FEncoded);
          if Gif.FrameCount > 0 then R := Gif.Frame(0).Raster.Clone;
        finally
          Gif.Free;
        end;
      end
      else
      begin
        EncodeRasterToStream(FFlat, FEncoded, Ext, Round(FQuality.Value));
        R := DecodeRasterFromStream(FEncoded);
      end;
      FSizeLbl.Text := SizeText(FEncoded.Size);
    except
      on E: Exception do
        FSizeLbl.Text := 'Error: ' + E.Message;
    end;
    if R <> nil then Shown := R else Shown := FFlat;
    RasterToBitmapChecker(Shown, FPreview.Bitmap);
    FPreview.Repaint;
  finally
    R.Free;
  end;
end;

procedure DlgExportWeb(Doc: TImgDocument);
var
  D: TWebDlg;
  SD: TSaveDialog;
  FN: string;
begin
  D := TWebDlg.Create(Doc);
  try
    if not D.Execute then Exit;
    D.FTimer.Enabled := False;
    D.Encode;
    SD := TSaveDialog.Create(nil);
    try
      SD.Title := 'Export for Web';
      case D.FFormat.ItemIndex of
        0: SD.Filter := 'PNG image (*.png)|*.png';
        2: SD.Filter := 'GIF image (*.gif)|*.gif';
      else
        SD.Filter := 'JPEG image (*.jpg)|*.jpg';
      end;
      SD.DefaultExt := Copy(D.Ext, 2, 10);
      if Doc.FileName <> '' then
        SD.FileName := ChangeFileExt(ExtractFileName(Doc.FileName), D.Ext)
      else
        SD.FileName := 'image' + D.Ext;
      if not SD.Execute then Exit;
      FN := SD.FileName;
      if ExtractFileExt(FN) = '' then FN := FN + D.Ext;
      D.FEncoded.SaveToFile(FN);
    finally
      SD.Free;
    end;
  finally
    D.Free;
  end;
end;

(* ---------- Animated GIF ---------- *)

function DlgAnimGif(var Delay, Loop, Colors: Integer; var KeepBg: Boolean;
  var Dither: TGifDither): Boolean;
var
  D: TFPDialog;
  SDelay, SLoop, SColors: TSpinBox;
  CKeep: TCheckBox;
  CDither: TComboBox;
begin
  D := TFPDialog.CreateDlg('Export Animated GIF', 380, 260);
  try
    D.AddLabel('Each visible object becomes one frame, bottom to top.', 12, 8, 360);
    D.AddLabel('Frame delay (ms)', 12, 40, 130);
    SDelay := D.AddSpin(150, 38, 100, 10, 60000, Delay);
    D.AddLabel('Loop count (0 = forever)', 12, 74, 140);
    SLoop := D.AddSpin(150, 72, 100, 0, 65535, Loop);
    D.AddLabel('Colours', 12, 108, 130);
    SColors := D.AddSpin(150, 106, 100, 2, 256, Colors);
    D.AddLabel('Dither', 12, 142, 130);
    CDither := D.AddCombo(150, 140, 160, ['None', 'Ordered', 'Floyd-Steinberg'], Ord(Dither));
    CKeep := D.AddCheck('Keep background in every frame', 150, 174, KeepBg, 220);
    D.AddOkCancel('Export...');
    Result := D.Execute;
    if Result then
    begin
      Delay := Round(SDelay.Value);
      Loop := Round(SLoop.Value);
      Colors := Round(SColors.Value);
      KeepBg := CKeep.IsChecked;
      if CDither.ItemIndex >= 0 then Dither := TGifDither(CDither.ItemIndex);
    end;
  finally
    D.Free;
  end;
end;

(* ---------- About / info ---------- *)

procedure DlgAbout;
var
  D: TFPDialog;
  L: TLabel;
  B: TButton;
begin
  D := TFPDialog.CreateDlg('About FMXPaint', 400, 230);
  try
    L := D.AddLabel('FMXPaint', 20, 20, 360);
    L.StyledSettings := L.StyledSettings - [TStyledSetting.Size, TStyledSetting.Style];
    L.TextSettings.Font.Size := 20;
    L.TextSettings.Font.Style := [TFontStyle.fsBold];
    L.Height := 32;
    D.AddLabel('Version 1.0', 20, 60, 360);
    D.AddLabel('An object-and-mask image editor:', 20, 90, 360);
    D.AddLabel('objects, masks, brushes, effects, unlimited undo,', 20, 110, 360);
    D.AddLabel('web export and animated GIF.', 20, 130, 360);
    B := D.AddButton('Close', 300, 186, 85, mrOk);
    B.Default := True;
    B.Cancel := True;
    D.ShowModal;
  finally
    D.Free;
  end;
end;

procedure DlgImageInfo(Doc: TImgDocument; UndoBytes: Int64; UndoSteps: Integer);
var
  D: TFPDialog;
  M: TMemo;
  B: TButton;
  I: Integer;
  Bytes: Int64;
  S: TStringList;
begin
  D := TFPDialog.CreateDlg('Image Info', 420, 330);
  S := TStringList.Create;
  try
    Bytes := 0;
    for I := 0 to Doc.Count - 1 do
      Inc(Bytes, Int64(Doc[I].Raster.Width) * Doc[I].Raster.Height * 4);
    if Doc.FileName <> '' then S.Add('File: ' + Doc.FileName) else S.Add('File: (not saved)');
    S.Add(Format('Size: %d x %d pixels', [Doc.Width, Doc.Height]));
    S.Add(Format('Resolution: %d dpi  (%.2f x %.2f in)', [Doc.DPI, Doc.Width / Max(1, Doc.DPI), Doc.Height / Max(1, Doc.DPI)]));
    S.Add(Format('Objects: %d', [Doc.Count]));
    S.Add('Image memory: ' + SizeText(Bytes));
    S.Add(Format('Undo steps: %d (%s)', [UndoSteps, SizeText(UndoBytes)]));
    if Doc.HasSelection then
      S.Add(Format('Mask bounds: %d,%d - %d,%d', [Doc.Mask.Bounds.Left, Doc.Mask.Bounds.Top,
        Doc.Mask.Bounds.Right, Doc.Mask.Bounds.Bottom]))
    else
      S.Add('Mask: none');
    S.Add(Format('Modified: %s', [BoolToStr(Doc.Modified, True)]));
    for I := Doc.Count - 1 downto 0 do
      S.Add(Format('  [%d] %s  %d x %d at %d,%d', [I, Doc[I].Name, Doc[I].Raster.Width,
        Doc[I].Raster.Height, Doc[I].Left, Doc[I].Top]));
    M := TMemo.Create(D);
    M.Parent := D;
    M.SetBounds(10, 10, 400, 270);
    M.ReadOnly := True;
    M.Text := S.Text;
    B := D.AddButton('Close', 325, 290, 85, mrOk);
    B.Default := True;
    B.Cancel := True;
    D.ShowModal;
  finally
    S.Free;
    D.Free;
  end;
end;

end.
