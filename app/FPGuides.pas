unit FPGuides;

(*
  FMXPaint - rulers, guides and grid: user interface pieces.
  - settings.ini persistence of ImgGuides.GuidePrefs and MarqueeOpts
  - View > Guides > New Guide... dialog
  - Rulers, Guides & Grid settings dialog (units, colours, grid spacing)
  - the ruler right-click unit menu
  - the Style / Width / Height options of the rectangle and ellipse mask
    tools and the crop tool (property bar)
  The engine side (guide lists, units, snapping, marquee maths) lives in
  src/ImgGuides.pas.
*)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  System.IniFiles, System.TypInfo,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.StdCtrls, FMX.ListBox,
  FMX.SpinBox, FMX.EditBox, FMX.Objects, FMX.Menus,
  ImgCore, ImgGuides, FPBridge, FPDialogs;

procedure LoadGuidePrefs(const IniFileName: string);
procedure SaveGuidePrefs(const IniFileName: string);

(* New Guide: orientation and position in the current ruler units, from the
   ruler origin. P comes in with defaults and goes out with the answer. *)
function DlgNewGuide(Doc: TImgDocument; var P: TNewGuideParams): Boolean;
(* units, guide / grid colours, grid spacing and subdivisions *)
function DlgGuideSettings(Doc: TImgDocument; var P: TGuidePrefs): Boolean;

(* the ruler right-click menu: picks GuidePrefs.Units, then calls OnChanged *)
procedure PopupRulerUnits(Owner: TComponent; const ScreenPt: TPointF; OnChanged: TNotifyEvent);

(* Adds the marquee options (Style, W, H, swap) to a property bar at X and
   returns the next free X. DPI is the active document's, for showing a
   fixed size in the current ruler units. OnChanged runs after an edit. *)
function AddMarqueeOptions(Bar: TControl; X: Single; DPI: Integer; OnChanged: TNotifyEvent): Single;

implementation

(* ---------- settings.ini ---------- *)

function InvFloat(V: Double): string;
begin
  Result := FloatToStr(V, TFormatSettings.Invariant);
end;

function ReadFloatInv(Ini: TMemIniFile; const Sec, Key: string; Def: Double): Double;
var
  S: string;
begin
  S := Ini.ReadString(Sec, Key, '');
  if (S = '') or not TryStrToFloat(S, Result, TFormatSettings.Invariant) or IsNan(Result) then
    Result := Def;
end;

function ReadUnit(Ini: TMemIniFile; const Sec, Key: string; Def: TRulerUnit): TRulerUnit;
begin
  Result := RulerUnitFromName(Ini.ReadString(Sec, Key, ''), Def);
end;

procedure LoadGuidePrefs(const IniFileName: string);
var
  Ini: TMemIniFile;
  P: TGuidePrefs;
  O: TMarqueeOptions;
  K: Integer;
begin
  try
    if not FileExists(IniFileName) then Exit;
    Ini := TMemIniFile.Create(IniFileName);
    try
      P := GuidePrefs;
      P.Units := ReadUnit(Ini, 'Guides', 'Units', P.Units);
      P.ShowRulers := Ini.ReadBool('Guides', 'ShowRulers', P.ShowRulers);
      P.ShowGuides := Ini.ReadBool('Guides', 'ShowGuides', P.ShowGuides);
      P.LockGuides := Ini.ReadBool('Guides', 'LockGuides', P.LockGuides);
      P.SnapToGuides := Ini.ReadBool('Guides', 'SnapToGuides', P.SnapToGuides);
      P.SnapToGrid := Ini.ReadBool('Guides', 'SnapToGrid', P.SnapToGrid);
      P.ShowGrid := Ini.ReadBool('Guides', 'ShowGrid', P.ShowGrid);
      P.GuideColor := Cardinal(StrToInt64Def('$' + Ini.ReadString('Guides', 'GuideColor', ''), P.GuideColor));
      P.GridColor := Cardinal(StrToInt64Def('$' + Ini.ReadString('Guides', 'GridColor', ''), P.GridColor));
      P.GridSpacing := ReadFloatInv(Ini, 'Guides', 'GridSpacing', P.GridSpacing);
      if not (P.GridSpacing > 0) then P.GridSpacing := 50;
      P.GridUnits := ReadUnit(Ini, 'Guides', 'GridUnits', P.GridUnits);
      P.GridSubdiv := EnsureRange(Ini.ReadInteger('Guides', 'GridSubdivisions', P.GridSubdiv), 1, 100);
      GuidePrefs := P;
      O := MarqueeOpts;
      K := Ini.ReadInteger('Marquee', 'Style', Ord(O.Style));
      if (K >= Ord(Low(TMarqueeStyle))) and (K <= Ord(High(TMarqueeStyle))) then
        O.Style := TMarqueeStyle(K);
      O.RatioW := ReadFloatInv(Ini, 'Marquee', 'RatioW', O.RatioW);
      O.RatioH := ReadFloatInv(Ini, 'Marquee', 'RatioH', O.RatioH);
      O.SizeW := ReadFloatInv(Ini, 'Marquee', 'Width', O.SizeW);
      O.SizeH := ReadFloatInv(Ini, 'Marquee', 'Height', O.SizeH);
      O.SizeUnits := ReadUnit(Ini, 'Marquee', 'Units', O.SizeUnits);
      if not (O.RatioW > 0) then O.RatioW := 1;
      if not (O.RatioH > 0) then O.RatioH := 1;
      if not (O.SizeW > 0) then O.SizeW := 1;
      if not (O.SizeH > 0) then O.SizeH := 1;
      MarqueeOpts := O;
    finally
      Ini.Free;
    end;
  except
    (* defaults *)
  end;
end;

procedure SaveGuidePrefs(const IniFileName: string);
var
  Ini: TMemIniFile;
  P: TGuidePrefs;
  O: TMarqueeOptions;
begin
  try
    ForceDirectories(ExtractFilePath(IniFileName));
    Ini := TMemIniFile.Create(IniFileName);
    try
      P := GuidePrefs;
      Ini.WriteString('Guides', 'Units', RulerUnitNames[P.Units]);
      Ini.WriteBool('Guides', 'ShowRulers', P.ShowRulers);
      Ini.WriteBool('Guides', 'ShowGuides', P.ShowGuides);
      Ini.WriteBool('Guides', 'LockGuides', P.LockGuides);
      Ini.WriteBool('Guides', 'SnapToGuides', P.SnapToGuides);
      Ini.WriteBool('Guides', 'SnapToGrid', P.SnapToGrid);
      Ini.WriteBool('Guides', 'ShowGrid', P.ShowGrid);
      Ini.WriteString('Guides', 'GuideColor', IntToHex(P.GuideColor, 8));
      Ini.WriteString('Guides', 'GridColor', IntToHex(P.GridColor, 8));
      Ini.WriteString('Guides', 'GridSpacing', InvFloat(P.GridSpacing));
      Ini.WriteString('Guides', 'GridUnits', RulerUnitNames[P.GridUnits]);
      Ini.WriteInteger('Guides', 'GridSubdivisions', P.GridSubdiv);
      O := MarqueeOpts;
      Ini.WriteInteger('Marquee', 'Style', Ord(O.Style));
      Ini.WriteString('Marquee', 'RatioW', InvFloat(O.RatioW));
      Ini.WriteString('Marquee', 'RatioH', InvFloat(O.RatioH));
      Ini.WriteString('Marquee', 'Width', InvFloat(O.SizeW));
      Ini.WriteString('Marquee', 'Height', InvFloat(O.SizeH));
      Ini.WriteString('Marquee', 'Units', RulerUnitNames[O.SizeUnits]);
      Ini.UpdateFile;
    finally
      Ini.Free;
    end;
  except
    (* not fatal *)
  end;
end;

(* the value-type enum lives in different units across Delphi versions *)
procedure SetFloatSpin(S: TSpinBox);
begin
  try
    SetEnumProp(S, 'ValueType', 'Float');
  except
    on E: Exception do ;
  end;
end;

function DocDPI(Doc: TImgDocument): Integer;
begin
  if (Doc <> nil) and (Doc.DPI > 0) then Result := Doc.DPI else Result := 96;
end;

(* value in unit A shown in unit B (through pixels at DPI) *)
function ConvertUnits(V: Double; A, B: TRulerUnit; DPI: Double): Double;
begin
  if A = B then Result := V
  else Result := PixelsToUnits(UnitsToPixels(V, A, DPI), B, DPI);
end;

function UnitDecimals(U: TRulerUnit): Integer;
begin
  case U of
    ruPixels, ruPoints: Result := 2;
  else
    Result := 3;
  end;
end;

(* ---------- New Guide ---------- *)

type
  TGuideDlg = class(TFPDialog)
  end;

function DlgNewGuide(Doc: TImgDocument; var P: TNewGuideParams): Boolean;
var
  D: TGuideDlg;
  Orient: TComboBox;
  Pos: TSpinBox;
begin
  D := TGuideDlg.CreateDlg('New Guide', 320, 150);
  try
    D.AddLabel('Orientation', 14, 16, 100);
    Orient := D.AddCombo(120, 14, 180, ['Horizontal', 'Vertical'], Ord(P.Orientation));
    D.AddLabel('Position', 14, 52, 100);
    Pos := D.AddSpin(120, 50, 130, -1E6, 1E6, 0);
    SetFloatSpin(Pos);
    Pos.DecimalDigits := UnitDecimals(P.Units);
    Pos.Value := P.Position;
    D.AddLabel(RulerUnitAbbrev[P.Units], 258, 52, 40);
    D.AddOkCancel;
    D.ActiveControl := Pos;
    Result := D.Execute;
    if Result then
    begin
      if Orient.ItemIndex = 1 then P.Orientation := goVertical else P.Orientation := goHorizontal;
      P.Position := Pos.Value;
    end;
  finally
    D.Free;
  end;
end;

(* ---------- settings dialog ---------- *)

type
  TGuideSettingsDlg = class(TFPDialog)
  private
    FUnits: TComboBox;
    FGuideSw, FGridSw: TRectangle;
    FSpacing: TSpinBox;
    FSub: TSpinBox;
    FUnitLbl: TLabel;
    FPrevUnit: TRulerUnit;
    FDPI: Integer;
    procedure SwatchClick(Sender: TObject);
    procedure UnitsChange(Sender: TObject);
    function Swatch(X, Y: Single; C: Cardinal): TRectangle;
  public
    constructor Create(Doc: TImgDocument; const P: TGuidePrefs); reintroduce;
    procedure GetPrefs(var P: TGuidePrefs);
  end;

function TGuideSettingsDlg.Swatch(X, Y: Single; C: Cardinal): TRectangle;
begin
  Result := TRectangle.Create(Self);
  Result.Parent := Self;
  Result.SetBounds(X, Y, 60, 22);
  Result.Fill.Color := C;
  Result.Stroke.Color := TAlphaColors.Black;
  Result.HitTest := True;
  Result.Cursor := crHandPoint;
  Result.OnClick := SwatchClick;
end;

constructor TGuideSettingsDlg.Create(Doc: TImgDocument; const P: TGuidePrefs);
var
  Names: array of string;
  U: TRulerUnit;
begin
  inherited CreateDlg('Rulers, Guides && Grid', 360, 250);
  Caption := 'Rulers, Guides & Grid';
  FDPI := DocDPI(Doc);
  SetLength(Names, Ord(High(TRulerUnit)) + 1);
  for U := Low(TRulerUnit) to High(TRulerUnit) do Names[Ord(U)] := RulerUnitNames[U];
  AddLabel('Units', 14, 16, 120);
  FUnits := AddCombo(150, 14, 190, Names, Ord(P.Units));
  FUnits.OnChange := UnitsChange;
  FPrevUnit := P.Units;
  AddLabel('Guide colour', 14, 52, 120);
  FGuideSw := Swatch(150, 52, P.GuideColor);
  AddLabel('Grid colour', 14, 84, 120);
  FGridSw := Swatch(150, 84, P.GridColor);
  AddLabel('Grid line every', 14, 118, 130);
  FSpacing := AddSpin(150, 116, 120, 0.001, 1E6, 1);
  SetFloatSpin(FSpacing);
  FSpacing.DecimalDigits := UnitDecimals(P.Units);
  FSpacing.Value := ConvertUnits(P.GridSpacing, P.GridUnits, P.Units, FDPI);
  FUnitLbl := AddLabel(RulerUnitAbbrev[P.Units], 278, 118, 60);
  AddLabel('Subdivisions', 14, 152, 130);
  FSub := AddSpin(150, 150, 120, 1, 100, P.GridSubdiv);
  AddOkCancel;
end;

procedure TGuideSettingsDlg.UnitsChange(Sender: TObject);
var
  U: TRulerUnit;
begin
  if FUnits.ItemIndex < 0 then Exit;
  U := TRulerUnit(FUnits.ItemIndex);
  (* keep the same physical spacing in the new unit *)
  FSpacing.DecimalDigits := UnitDecimals(U);
  FSpacing.Value := ConvertUnits(FSpacing.Value, FPrevUnit, U, FDPI);
  FUnitLbl.Text := RulerUnitAbbrev[U];
  FPrevUnit := U;
end;

procedure TGuideSettingsDlg.SwatchClick(Sender: TObject);
var
  R: TRectangle;
  C: TAlphaColor;
  P: TPixel;
begin
  R := TRectangle(Sender);
  C := R.Fill.Color;
  P := MakePixel(TAlphaColorRec(C).R, TAlphaColorRec(C).G, TAlphaColorRec(C).B, 255);
  if DlgPickColor(P, 'Choose Colour') then
    R.Fill.Color := PixelToAlphaColor(MakePixel(P.R, P.G, P.B, TAlphaColorRec(C).A));
end;

procedure TGuideSettingsDlg.GetPrefs(var P: TGuidePrefs);
begin
  if FUnits.ItemIndex >= 0 then P.Units := TRulerUnit(FUnits.ItemIndex);
  P.GuideColor := FGuideSw.Fill.Color;
  P.GridColor := FGridSw.Fill.Color;
  P.GridSpacing := Max(0.001, FSpacing.Value);
  P.GridUnits := P.Units;
  P.GridSubdiv := EnsureRange(Round(FSub.Value), 1, 100);
end;

function DlgGuideSettings(Doc: TImgDocument; var P: TGuidePrefs): Boolean;
var
  D: TGuideSettingsDlg;
begin
  D := TGuideSettingsDlg.Create(Doc, P);
  try
    Result := D.Execute;
    if Result then D.GetPrefs(P);
  finally
    D.Free;
  end;
end;

(* ---------- ruler menu ---------- *)

type
  TRulerMenu = class(TComponent)
  private
    FMenu: TPopupMenu;
    FItems: array[TRulerUnit] of TMenuItem;
    FOnChanged: TNotifyEvent;
    procedure ItemClick(Sender: TObject);
  public
    constructor Create(AOwner: TComponent); override;
    procedure Show(const ScreenPt: TPointF);
  end;

var
  GRulerMenu: TRulerMenu = nil;

constructor TRulerMenu.Create(AOwner: TComponent);
var
  U: TRulerUnit;
begin
  inherited Create(AOwner);
  FMenu := TPopupMenu.Create(Self);
  if AOwner is TFmxObject then FMenu.Parent := TFmxObject(AOwner);
  for U := Low(TRulerUnit) to High(TRulerUnit) do
  begin
    FItems[U] := TMenuItem.Create(Self);
    FItems[U].Text := RulerUnitNames[U];
    FItems[U].Tag := Ord(U);
    FItems[U].OnClick := ItemClick;
    FItems[U].Parent := FMenu;
  end;
end;

procedure TRulerMenu.ItemClick(Sender: TObject);
begin
  GuidePrefs.Units := TRulerUnit(TMenuItem(Sender).Tag);
  if Assigned(FOnChanged) then FOnChanged(Self);
end;

procedure TRulerMenu.Show(const ScreenPt: TPointF);
var
  U: TRulerUnit;
begin
  for U := Low(TRulerUnit) to High(TRulerUnit) do
    FItems[U].IsChecked := U = GuidePrefs.Units;
  FMenu.Popup(ScreenPt.X, ScreenPt.Y);
end;

procedure PopupRulerUnits(Owner: TComponent; const ScreenPt: TPointF; OnChanged: TNotifyEvent);
begin
  if GRulerMenu = nil then GRulerMenu := TRulerMenu.Create(Owner);
  GRulerMenu.FOnChanged := OnChanged;
  GRulerMenu.Show(ScreenPt);
end;

(* ---------- marquee options on the property bar ---------- *)

type
  TMarqueeBar = class(TComponent)
  private
    FStyle: TComboBox;
    FW, FH: TSpinBox;
    FWLbl, FHLbl, FUnitLbl: TLabel;
    FSwap: TButton;
    FDPI: Integer;
    FFilling: Boolean;
    FOnChanged: TNotifyEvent;
    procedure StyleChange(Sender: TObject);
    procedure ValueChange(Sender: TObject);
    procedure SwapClick(Sender: TObject);
    procedure ShowValues;
    procedure Changed;
  end;

var
  GMarqueeBar: TMarqueeBar = nil;

procedure TMarqueeBar.Changed;
begin
  if Assigned(FOnChanged) then FOnChanged(Self);
end;

procedure TMarqueeBar.ShowValues;
var
  O: TMarqueeOptions;
  U: TRulerUnit;
  Vis: Boolean;
begin
  O := MarqueeOpts;
  U := GuidePrefs.Units;
  FFilling := True;
  try
    FStyle.ItemIndex := Ord(O.Style);
    Vis := O.Style <> msNormal;
    FW.Visible := Vis; FH.Visible := Vis;
    FWLbl.Visible := Vis; FHLbl.Visible := Vis;
    FSwap.Visible := Vis;
    FUnitLbl.Visible := O.Style = msFixedSize;
    if O.Style = msFixedRatio then
    begin
      FWLbl.Text := 'Ratio';
      FHLbl.Text := ':';
      FW.DecimalDigits := 3;
      FH.DecimalDigits := 3;
      FW.Value := O.RatioW;
      FH.Value := O.RatioH;
    end
    else
    begin
      FWLbl.Text := 'W';
      FHLbl.Text := 'H';
      FW.DecimalDigits := UnitDecimals(U);
      FH.DecimalDigits := UnitDecimals(U);
      FW.Value := ConvertUnits(O.SizeW, O.SizeUnits, U, FDPI);
      FH.Value := ConvertUnits(O.SizeH, O.SizeUnits, U, FDPI);
      FUnitLbl.Text := RulerUnitAbbrev[U];
    end;
  finally
    FFilling := False;
  end;
end;

procedure TMarqueeBar.StyleChange(Sender: TObject);
begin
  if FFilling or (FStyle.ItemIndex < 0) then Exit;
  MarqueeOpts.Style := TMarqueeStyle(FStyle.ItemIndex);
  ShowValues;
  Changed;
end;

procedure TMarqueeBar.ValueChange(Sender: TObject);
begin
  if FFilling then Exit;
  if MarqueeOpts.Style = msFixedRatio then
  begin
    MarqueeOpts.RatioW := Max(0.001, FW.Value);
    MarqueeOpts.RatioH := Max(0.001, FH.Value);
  end
  else
  begin
    (* the size is kept in the unit it was typed in *)
    MarqueeOpts.SizeUnits := GuidePrefs.Units;
    MarqueeOpts.SizeW := Max(0.001, FW.Value);
    MarqueeOpts.SizeH := Max(0.001, FH.Value);
  end;
  Changed;
end;

procedure TMarqueeBar.SwapClick(Sender: TObject);
var
  T: Double;
begin
  if MarqueeOpts.Style = msFixedRatio then
  begin
    T := MarqueeOpts.RatioW;
    MarqueeOpts.RatioW := MarqueeOpts.RatioH;
    MarqueeOpts.RatioH := T;
  end
  else
  begin
    T := MarqueeOpts.SizeW;
    MarqueeOpts.SizeW := MarqueeOpts.SizeH;
    MarqueeOpts.SizeH := T;
  end;
  ShowValues;
  Changed;
end;

function AddMarqueeOptions(Bar: TControl; X: Single; DPI: Integer; OnChanged: TNotifyEvent): Single;
var
  B: TMarqueeBar;
  S: TMarqueeStyle;

  function Lbl(const T: string; W: Single): TLabel;
  begin
    Result := TLabel.Create(Bar);
    Result.Parent := Bar;
    Result.SetBounds(X, 9, W, 22);
    Result.Text := T;
    X := X + W + 2;
  end;

  function Spin: TSpinBox;
  begin
    Result := TSpinBox.Create(Bar);
    Result.Parent := Bar;
    Result.SetBounds(X, 8, 92, 24);
    SetFloatSpin(Result);
    Result.Min := 0.001;
    Result.Max := 100000;
    Result.Increment := 1;
    Result.OnChange := B.ValueChange;
    FixSpinBox(Result); (* text16: the Linux style's margins *)
    X := X + 92 + 4;
  end;

begin
  if GMarqueeBar = nil then GMarqueeBar := TMarqueeBar.Create(Application);
  B := GMarqueeBar;
  B.FDPI := Max(1, DPI);
  B.FOnChanged := OnChanged;
  Lbl('Style', 34);
  B.FStyle := TComboBox.Create(Bar);
  B.FStyle.Parent := Bar;
  B.FStyle.SetBounds(X, 8, 100, 24);
  for S := Low(TMarqueeStyle) to High(TMarqueeStyle) do B.FStyle.Items.Add(MarqueeStyleNames[S]);
  B.FStyle.OnChange := B.StyleChange;
  X := X + 100 + 8;
  B.FWLbl := Lbl('W', 36);
  B.FWLbl.WordWrap := False;
  B.FW := Spin;
  B.FHLbl := Lbl('H', 14);
  B.FH := Spin;
  B.FUnitLbl := Lbl('px', 22);
  B.FSwap := TButton.Create(Bar);
  B.FSwap.Parent := Bar;
  B.FSwap.SetBounds(X, 6, 52, 28);
  B.FSwap.Text := 'Swap';
  B.FSwap.Hint := 'Swap width and height';
  B.FSwap.OnClick := B.SwapClick;
  X := X + 52 + 10;
  B.ShowValues;
  Result := X;
end;

end.
