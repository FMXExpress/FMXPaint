unit FPShapeProps;

(*
  FMXPaint - Object > Shape Properties... (shapeedit).

  The fill and stroke of the active shape layer (or the fill of a fill
  layer, which a stroke gives the canvas as its path - shapemask): fill
  none / colour / gradient / pattern; stroke on / off, width,
  alignment (inside / centre / outside), caps, joins, miter limit, dashes,
  opacity and its content (colour / gradient / pattern). Gradients use the
  stop editor of FPGradEdit; a pattern is taken from the picture inside
  the selection.

  The preview draws the object again from its path with the edited style
  (ImgShapeEdit.RenderShapeStyle) and shows those pixels in its place;
  OK puts the object's pixels back and runs object.shape-set with the
  style as JSON through the host, so the change is one undo step and is
  recorded into a macro. Cancel puts the pixels back.
*)

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.StdCtrls, FMX.SpinBox, FMX.EditBox,
  FMX.ListBox, FMX.Edit, FMX.Objects,
  ImgCore, ImgMacro, ImgLayerFx, ImgPsdVector, ImgShapeEdit, FPPlugins, FPDialogs, FPGradEdit;

(* the dialog for the active object; False when it is not a shape or fill
   layer or the dialog is cancelled *)
function ShapePropertiesDialog(Host: TFPHost): Boolean;
(* the active object can be edited by the dialog *)
function ShapePropertiesAvailable(Host: TFPHost): Boolean;
(* runs object.shape-set with St on the active object *)
function ShapeStyleApply(Host: TFPHost; St: TShapeStyle): Boolean;

implementation

uses
  FPBridge;

type
  TShapePropsDlg = class(TFPDialog)
  private
    FHost: TFPHost;
    FDoc: TImgDocument;
    FObj: TImgObject;
    FSt: TShapeStyle;
    FIsShape: Boolean;
    FNoPath: Boolean; (* shapemask: a fill layer without a path *)
    (* the object's own pixels while the preview shows others *)
    FOrigRaster: TRaster;
    FOrigHi: TRasterHi;
    FOrigL, FOrigT: Integer;
    FSwapped: Boolean;
    FFilling: Boolean;
    FTimer: TTimer;
    FPreview: TCheckBox;
    (* fill *)
    FFillType: TComboBox;
    FFillColor: TRectangle;
    FFillGrad: TFPGradientEdit;
    FFillStyle: TComboBox;
    FFillAngle, FFillScale: TSpinBox;
    FFillPat: TButton;
    FFillPatLbl: TLabel;
    (* stroke *)
    FStrokeOn: TCheckBox;
    FWidth, FMiter, FOpac: TSpinBox;
    FAlign, FCap, FJoin, FContent: TComboBox;
    FDashes: TEdit;
    FStrokeColor: TRectangle;
    FStrokeGrad: TFPGradientEdit;
    FStrokePat: TButton;
    procedure Changed(Sender: TObject);
    procedure TimerTick(Sender: TObject);
    procedure PreviewClick(Sender: TObject);
    procedure FillColorClick(Sender: TObject);
    procedure StrokeColorClick(Sender: TObject);
    procedure FillPatClick(Sender: TObject);
    procedure StrokePatClick(Sender: TObject);
    procedure ReadControls;
    procedure SyncVisible;
    procedure ShowPreview;
    function PatternFromSelection(out P: TRaster): Boolean;
  public
    constructor CreateFor(Host: TFPHost);
    destructor Destroy; override;
    procedure RestorePixels;
    property Style: TShapeStyle read FSt;
  end;

const
  FillNames: array[0..3] of string = ('None', 'Colour', 'Gradient', 'Pattern');
  ContentNames: array[0..2] of string = ('Colour', 'Gradient', 'Pattern');
  GradStyleNames: array[0..4] of string = ('Linear', 'Radial', 'Angle', 'Reflected', 'Diamond');

function ContentIndex(E: TLayerEffect): Integer;
begin
  case E.Kind of
    fxGradientOverlay: Result := 1;
    fxPatternOverlay: Result := 2;
  else
    Result := 0;
  end;
end;

function ContentKind(I: Integer): TFxKind;
begin
  case I of
    1: Result := fxGradientOverlay;
    2: Result := fxPatternOverlay;
  else
    Result := fxColorOverlay;
  end;
end;

function DashText(const D: TFxSingleArray): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(D) do
  begin
    if I > 0 then Result := Result + ' ';
    Result := Result + FloatToStr(RoundTo(D[I], -3), FormatSettings);
  end;
end;

function TextDashes(const S: string): TFxSingleArray;
var
  L: TStringList;
  I: Integer;
  V: Double;
begin
  SetLength(Result, 0);
  L := TStringList.Create;
  try
    L.Delimiter := ' ';
    L.StrictDelimiter := False;
    L.DelimitedText := StringReplace(S, ',', ' ', [rfReplaceAll]);
    for I := 0 to L.Count - 1 do
      if TryStrToFloat(Trim(L[I]), V, FormatSettings) and (V >= 0) then
      begin
        SetLength(Result, Length(Result) + 1);
        Result[High(Result)] := V;
      end;
  finally
    L.Free;
  end;
end;

function ShapePropertiesAvailable(Host: TFPHost): Boolean;
begin
  Result := (Host.Doc <> nil) and (Host.Doc.ActiveLayer <> nil) and ShapeEditable(Host.Doc.ActiveLayer);
end;

function ShapeStyleApply(Host: TFPHost; St: TShapeStyle): Boolean;
var
  MP: TMacroParams;
begin
  Result := False;
  if Host.Doc = nil then Exit;
  MP := TMacroParams.Create;
  try
    MP.SetStr('style', ShapeStyleToJson(St));
    Result := Host.RunCommand('object.shape-set', MP, 'Shape Properties');
  finally
    MP.Free;
  end;
end;

{ TShapePropsDlg }

constructor TShapePropsDlg.CreateFor(Host: TFPHost);
var
  Y: Single;
  L: TLabel;
begin
  inherited CreateDlg('Shape Properties', 700, 470);
  FHost := Host;
  FDoc := Host.Doc;
  FObj := FDoc.ActiveLayer;
  FSt := ShapeStyleOf(FDoc, FObj);
  (* ---- shapemask ---- a fill layer takes a stroke too: object.shape-set
     gives it the canvas as its path (ImgShapeEdit) *)
  FIsShape := True;
  FNoPath := ObjVecShape(FObj) = nil;
  (* ---- end shapemask ---- *)
  FOrigRaster := FObj.Raster;
  FOrigHi := FObj.Hi;
  FOrigL := FObj.Left;
  FOrigT := FObj.Top;
  FFilling := True;
  try
    (* ---- fill (left column) ---- *)
    L := AddLabel('Fill', 16, 12, 200);
    L.Font.Style := [TFontStyle.fsBold];
    L.StyledSettings := L.StyledSettings - [TStyledSetting.Style];
    Y := 40;
    AddLabel('Type', 16, Y + 2, 70);
    FFillType := AddCombo(90, Y, 150, FillNames, Ord(FSt.FillType));
    FFillType.OnChange := Changed;
    Y := Y + 34;
    AddLabel('Colour', 16, Y + 2, 70);
    FFillColor := TRectangle.Create(Self);
    FFillColor.Parent := Self;
    FFillColor.SetBounds(90, Y, 60, 24);
    FFillColor.Stroke.Color := TAlphaColors.Gray;
    FFillColor.Fill.Color := PixelToAlphaColor(FSt.Fill.Color) or $FF000000;
    FFillColor.HitTest := True;
    FFillColor.Cursor := crHandPoint;
    FFillColor.OnClick := FillColorClick;
    Y := Y + 34;
    FFillGrad := TFPGradientEdit.Create(Self);
    FFillGrad.Parent := Self;
    FFillGrad.Position.X := 16;
    FFillGrad.Position.Y := Y;
    FFillGrad.Method := FSt.Fill.Method;
    FFillGrad.Gradient := FSt.Fill.Gradient;
    FFillGrad.OnChange := Changed;
    Y := Y + FFillGrad.Height + 6;
    AddLabel('Style', 16, Y + 2, 70);
    FFillStyle := AddCombo(90, Y, 110, GradStyleNames, EnsureRange(FSt.Fill.GradStyle, 0, 4));
    FFillStyle.OnChange := Changed;
    AddLabel('Angle', 210, Y + 2, 40);
    FFillAngle := AddSpin(252, Y, 74, -180, 180, FSt.Fill.Angle);
    FFillAngle.OnChange := Changed;
    Y := Y + 34;
    AddLabel('Scale (%)', 16, Y + 2, 70);
    FFillScale := AddSpin(90, Y, 74, 1, 1000, FSt.Fill.Scale);
    FFillScale.OnChange := Changed;
    Y := Y + 34;
    FFillPat := AddButton('Pattern from Selection', 16, Y, 170);
    FFillPat.OnClick := FillPatClick;
    FFillPatLbl := AddLabel('', 194, Y + 2, 140);
    if FSt.Fill.Pattern <> nil then
      FFillPatLbl.Text := Format('%d x %d', [FSt.Fill.Pattern.Width, FSt.Fill.Pattern.Height]);

    (* ---- stroke (right column) ---- *)
    L := AddLabel('Stroke', 360, 12, 200);
    L.Font.Style := [TFontStyle.fsBold];
    L.StyledSettings := L.StyledSettings - [TStyledSetting.Style];
    Y := 40;
    FStrokeOn := AddCheck('Stroke', 360, Y, FSt.StrokeOn, 120);
    FStrokeOn.OnChange := Changed;
    FStrokeOn.Enabled := FIsShape;
    Y := Y + 32;
    AddLabel('Width (px)', 360, Y + 2, 80);
    FWidth := AddSpin(444, Y, 80, 0, 288, FSt.Width);
    FWidth.DecimalDigits := 1;
    FWidth.OnChange := Changed;
    AddLabel('Opacity', 534, Y + 2, 50);
    FOpac := AddSpin(590, Y, 74, 0, 100, FSt.Opacity);
    FOpac.OnChange := Changed;
    Y := Y + 32;
    AddLabel('Align', 360, Y + 2, 80);
    FAlign := AddCombo(444, Y, 120, ['Inside', 'Centre', 'Outside'], EnsureRange(FSt.Align, 0, 2));
    FAlign.OnChange := Changed;
    Y := Y + 32;
    AddLabel('Caps', 360, Y + 2, 80);
    FCap := AddCombo(444, Y, 120, ['Butt', 'Round', 'Square'], EnsureRange(FSt.Cap, 0, 2));
    FCap.OnChange := Changed;
    Y := Y + 32;
    AddLabel('Joins', 360, Y + 2, 80);
    FJoin := AddCombo(444, Y, 120, ['Miter', 'Round', 'Bevel'], EnsureRange(FSt.Join, 0, 2));
    FJoin.OnChange := Changed;
    AddLabel('Miter', 572, Y + 2, 40);
    FMiter := AddSpin(612, Y, 64, 1, 100, FSt.MiterLimit);
    FMiter.OnChange := Changed;
    Y := Y + 32;
    AddLabel('Dashes', 360, Y + 2, 80);
    FDashes := AddEdit(444, Y, 120, DashText(FSt.Dashes));
    FDashes.OnChange := Changed;
    FDashes.TextPrompt := 'e.g. 4 2';
    AddLabel('(widths)', 572, Y + 2, 80);
    Y := Y + 32;
    AddLabel('Content', 360, Y + 2, 80);
    FContent := AddCombo(444, Y, 120, ContentNames, ContentIndex(FSt.Stroke));
    FContent.OnChange := Changed;
    FStrokeColor := TRectangle.Create(Self);
    FStrokeColor.Parent := Self;
    FStrokeColor.SetBounds(572, Y, 60, 24);
    FStrokeColor.Stroke.Color := TAlphaColors.Gray;
    FStrokeColor.Fill.Color := PixelToAlphaColor(FSt.Stroke.Color) or $FF000000;
    FStrokeColor.HitTest := True;
    FStrokeColor.Cursor := crHandPoint;
    FStrokeColor.OnClick := StrokeColorClick;
    FStrokePat := AddButton('From Selection', 572, Y, 110);
    FStrokePat.OnClick := StrokePatClick;
    Y := Y + 34;
    FStrokeGrad := TFPGradientEdit.Create(Self);
    FStrokeGrad.Parent := Self;
    FStrokeGrad.Position.X := 360;
    FStrokeGrad.Position.Y := Y;
    FStrokeGrad.Method := FSt.Stroke.Method;
    FStrokeGrad.Gradient := FSt.Stroke.Gradient;
    FStrokeGrad.OnChange := Changed;
    if FNoPath then (* shapemask *)
      AddLabel('No path: a stroke goes round the canvas', 360, Y + 100, 320);

    FPreview := AddCheck('Preview', 16, ClientHeight - 36, True, 100);
    FPreview.OnChange := PreviewClick;
  finally
    FFilling := False;
  end;
  FTimer := TTimer.Create(Self);
  FTimer.Enabled := False;
  FTimer.Interval := 120;
  FTimer.OnTimer := TimerTick;
  AddOkCancel;
  SyncVisible;
end;

destructor TShapePropsDlg.Destroy;
begin
  RestorePixels;
  FSt.Free;
  inherited;
end;

procedure TShapePropsDlg.SyncVisible;
var
  F: Integer;
  S: Boolean;
begin
  F := FFillType.ItemIndex;
  FFillColor.Enabled := F = 1;
  FFillGrad.Enabled := F = 2;
  FFillStyle.Enabled := F = 2;
  FFillAngle.Enabled := F = 2;
  FFillScale.Enabled := F in [2, 3];
  FFillPat.Enabled := F = 3;
  S := FIsShape and FStrokeOn.IsChecked;
  FWidth.Enabled := S;
  FOpac.Enabled := S;
  FAlign.Enabled := S;
  FCap.Enabled := S;
  FJoin.Enabled := S;
  FMiter.Enabled := S and (FJoin.ItemIndex = 0);
  FDashes.Enabled := S;
  FContent.Enabled := S;
  FStrokeColor.Visible := FContent.ItemIndex = 0;
  FStrokeColor.Enabled := S;
  FStrokePat.Visible := FContent.ItemIndex = 2;
  FStrokePat.Enabled := S;
  FStrokeGrad.Visible := FIsShape;
  FStrokeGrad.Enabled := S and (FContent.ItemIndex = 1);
end;

procedure TShapePropsDlg.ReadControls;
begin
  case FFillType.ItemIndex of
    1: FSt.SetFillKind(fxColorOverlay);
    2: FSt.SetFillKind(fxGradientOverlay);
    3: FSt.SetFillKind(fxPatternOverlay);
  end;
  FSt.FillType := TShapeFillType(EnsureRange(FFillType.ItemIndex, 0, 3));
  if FSt.Fill.Kind = fxGradientOverlay then
  begin
    FSt.Fill.Gradient := CopyGradient(FFillGrad.Gradient);
    FSt.Fill.GradStyle := EnsureRange(FFillStyle.ItemIndex, 0, 4);
    FSt.Fill.Angle := FFillAngle.Value;
  end;
  if FSt.Fill.Kind in [fxGradientOverlay, fxPatternOverlay] then FSt.Fill.Scale := FFillScale.Value;
  if FIsShape then
  begin
    FSt.StrokeOn := FStrokeOn.IsChecked;
    FSt.Width := FWidth.Value;
    FSt.Opacity := FOpac.Value;
    FSt.Align := EnsureRange(FAlign.ItemIndex, 0, 2);
    FSt.Cap := EnsureRange(FCap.ItemIndex, 0, 2);
    FSt.Join := EnsureRange(FJoin.ItemIndex, 0, 2);
    FSt.MiterLimit := FMiter.Value;
    FSt.Dashes := TextDashes(FDashes.Text);
    FSt.SetStrokeKind(ContentKind(FContent.ItemIndex));
    if FSt.Stroke.Kind = fxGradientOverlay then FSt.Stroke.Gradient := CopyGradient(FStrokeGrad.Gradient);
  end;
end;

procedure TShapePropsDlg.Changed(Sender: TObject);
begin
  if FFilling then Exit;
  ReadControls;
  SyncVisible;
  FTimer.Enabled := False;
  FTimer.Enabled := True;
end;

procedure TShapePropsDlg.TimerTick(Sender: TObject);
begin
  FTimer.Enabled := False;
  if FPreview.IsChecked then ShowPreview else
  begin
    RestorePixels;
    FHost.DocChanged;
  end;
end;

procedure TShapePropsDlg.PreviewClick(Sender: TObject);
begin
  TimerTick(nil);
end;

(* the object shows the pixels drawn with the edited style *)
procedure TShapePropsDlg.ShowPreview;
var
  P: TImgObject;
  Fx: TLayerFx;
begin
  RestorePixels;
  P := nil;
  try
    try
      P := RenderShapeStyle(FDoc, FObj, FSt);
    except
      on E: Exception do FHost.SetStatus(E.Message);
    end;
    if P = nil then Exit;
    FObj.Raster := P.Raster;
    FObj.Hi := P.Hi;
    FObj.Left := P.Left;
    FObj.Top := P.Top;
    P.Raster := nil;
    P.Hi := nil;
    FSwapped := True;
  finally
    P.Free;
  end;
  Fx := ObjFx(FObj);
  if Fx <> nil then Fx.DropCache;
  FDoc.InvalidateAdjustCaches;
  FHost.DocChanged;
end;

procedure TShapePropsDlg.RestorePixels;
var
  Fx: TLayerFx;
begin
  if not FSwapped then Exit;
  FSwapped := False;
  if FObj.Raster <> FOrigRaster then FObj.Raster.Free;
  if FObj.Hi <> FOrigHi then FObj.Hi.Free;
  FObj.Raster := FOrigRaster;
  FObj.Hi := FOrigHi;
  FObj.Left := FOrigL;
  FObj.Top := FOrigT;
  Fx := ObjFx(FObj);
  if Fx <> nil then Fx.DropCache;
  FDoc.InvalidateAdjustCaches;
end;

procedure TShapePropsDlg.FillColorClick(Sender: TObject);
var
  C: TPixel;
begin
  C := FSt.Fill.Color;
  if not DlgPickColor(C, 'Fill Colour') then Exit;
  C.A := 255;
  FSt.Fill.Color := C;
  FFillColor.Fill.Color := PixelToAlphaColor(C) or $FF000000;
  if FFillType.ItemIndex <> 1 then FFillType.ItemIndex := 1 else Changed(nil);
end;

procedure TShapePropsDlg.StrokeColorClick(Sender: TObject);
var
  C: TPixel;
begin
  C := FSt.Stroke.Color;
  if not DlgPickColor(C, 'Stroke Colour') then Exit;
  C.A := 255;
  FSt.Stroke.Color := C;
  FStrokeColor.Fill.Color := PixelToAlphaColor(C) or $FF000000;
  Changed(nil);
end;

(* the visible picture inside the selection's bounds (at most 512 pixels a
   side), the object's own pixels and not the preview's *)
function TShapePropsDlg.PatternFromSelection(out P: TRaster): Boolean;
var
  R: TIntRect;
  Full: TRaster;
  Was: Boolean;
begin
  P := nil;
  Result := False;
  if not FDoc.HasSelection then
  begin
    FHost.SetStatus('Select the area to use as the pattern first');
    Exit;
  end;
  R := IntersectIntRect(FDoc.Mask.Bounds, IntRect(0, 0, FDoc.Width, FDoc.Height));
  if RectIsEmpty(R) then Exit;
  if RectWidth(R) > 512 then R.Right := R.Left + 512;
  if RectHeight(R) > 512 then R.Bottom := R.Top + 512;
  Was := FSwapped;
  RestorePixels;
  Full := TRaster.Create(FDoc.Width, FDoc.Height);
  try
    FDoc.Composite(Full, False);
    P := TRaster.Create(RectWidth(R), RectHeight(R));
    P.CopyRect(Full, R, 0, 0);
  finally
    Full.Free;
  end;
  if Was then ShowPreview;
  Result := True;
end;

procedure TShapePropsDlg.FillPatClick(Sender: TObject);
var
  P: TRaster;
begin
  if not PatternFromSelection(P) then Exit;
  FSt.SetFillKind(fxPatternOverlay);
  FSt.Fill.Pattern.Free;
  FSt.Fill.Pattern := P;
  FSt.Fill.PatternId := NewPatternId;
  FSt.Fill.PatternName := 'From selection';
  FFillPatLbl.Text := Format('%d x %d', [P.Width, P.Height]);
  Changed(nil);
end;

procedure TShapePropsDlg.StrokePatClick(Sender: TObject);
var
  P: TRaster;
begin
  if not PatternFromSelection(P) then Exit;
  FSt.SetStrokeKind(fxPatternOverlay);
  FSt.Stroke.Pattern.Free;
  FSt.Stroke.Pattern := P;
  FSt.Stroke.PatternId := NewPatternId;
  FSt.Stroke.PatternName := 'From selection';
  FStrokePat.Text := Format('%d x %d', [P.Width, P.Height]);
  Changed(nil);
end;

function ShapePropertiesDialog(Host: TFPHost): Boolean;
var
  Dlg: TShapePropsDlg;
  Ok: Boolean;
  St: TShapeStyle;
begin
  Result := False;
  if not ShapePropertiesAvailable(Host) then
  begin
    if Host.Doc <> nil then
      Host.SetStatus('The active object is not a shape or fill layer (or it was painted on)');
    Exit;
  end;
  St := nil;
  Dlg := TShapePropsDlg.CreateFor(Host);
  try
    Dlg.FTimer.Enabled := False;
    Ok := Dlg.Execute;
    Dlg.FTimer.Enabled := False;
    if Ok then
    begin
      Dlg.ReadControls;
      St := Dlg.Style.Clone;
    end;
    Dlg.RestorePixels;
  finally
    Dlg.Free;
  end;
  try
    if St <> nil then Result := ShapeStyleApply(Host, St)
    else Host.DocChanged;
  finally
    St.Free;
  end;
end;

end.
