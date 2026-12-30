unit FPShadowHigh;

(*
  FMXPaint - the Shadows/Highlights dialog (adjmore): Photoshop's ten
  settings (Shadows: amount, tone, radius; Highlights: amount, tone,
  radius; Adjustments: colour, midtone, black clip, white clip). The engine
  is ImgShadowHigh (an approximation of Photoshop's result).

  DlgShadowHighEffect: Effects > Adjust > Shadows/Highlights on the active
  object; the dialog shows a before / after preview of it and fills the
  parameters of the effect.shadows-highlights command (the caller runs it,
  so it is undoable and recorded).
  EditShadowHighLayer: the same settings for a Filter adjustment layer
  running Shadows/Highlights; Live shows the change on the canvas.
*)

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  System.TypInfo,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.StdCtrls, FMX.ListBox,
  FMX.Layouts, FMX.SpinBox, FMX.EditBox, FMX.Objects,
  ImgCore, ImgAdjust, ImgShadowHigh, ImgMacro, ImgFilters, FPBridge, FPDialogs;

type
  TShLayerPreviewProc = procedure(const P: TAdjustParams) of object;

(* Effects > Adjust > Shadows/Highlights: False when cancelled; MP gets the
   command's parameters *)
function DlgShadowHighEffect(Doc: TImgDocument; MP: TMacroParams): Boolean;
(* a Filter adjustment layer running Shadows/Highlights *)
function EditShadowHighLayer(var P: TAdjustParams; Live: TShLayerPreviewProc): Boolean;

implementation

const
  RowCount = 10;
  RowNames: array[0..RowCount - 1] of string = ('Amount %', 'Tone %', 'Radius px',
    'Amount %', 'Tone %', 'Radius px', 'Colour', 'Midtone', 'Black clip %', 'White clip %');
  RowMin: array[0..RowCount - 1] of Single = (0, 0, 0, 0, 0, 0, -100, -100, 0, 0);
  RowMax: array[0..RowCount - 1] of Single = (100, 100, 500, 100, 100, 500, 100, 100, 10, 10);
  RowDigits: array[0..RowCount - 1] of Integer = (0, 0, 0, 0, 0, 0, 0, 0, 3, 3);
  ThumbW = 230;
  ThumbH = 170;

(* the stored values of the last run (the dialog opens with them) *)
var
  GLast: TShParams;
  GLastSet: Boolean = False;

type
  TShDlg = class(TFPDialog)
  private
    FS: TShParams;
    FLayer: TAdjustParams;
    FIsLayer: Boolean;
    FLive: TShLayerPreviewProc;
    FUpdating: Boolean;
    FTrack: array[0..RowCount - 1] of TTrackBar;
    FSpin: array[0..RowCount - 1] of TSpinBox;
    FSrc: TRaster;              (* the thumbnail of the source (owned) *)
    FScale: Double;             (* thumbnail / document *)
    FBefore, FAfter: TImage;
    FPreview: TCheckBox;
    FTimer: TTimer;
    function GetValue(I: Integer): Single;
    procedure SetValue(I: Integer; V: Single);
    procedure LoadValues;
    procedure Changed;
    procedure TimerTick(Sender: TObject);
    procedure TrackChange(Sender: TObject);
    procedure SpinChange(Sender: TObject);
    procedure PreviewChange(Sender: TObject);
    procedure ResetClick(Sender: TObject);
  public
    constructor CreateFor(const S: TShParams; Src: TRaster; IsLayer: Boolean;
      const Layer: TAdjustParams; ALive: TShLayerPreviewProc);
    destructor Destroy; override;
    property Settings: TShParams read FS;
  end;

function SectionLabel(Dlg: TShDlg; const S: string; Y: Single): TLabel;
begin
  Result := TLabel.Create(Dlg);
  Result.Parent := Dlg;
  Result.SetBounds(16, Y, 200, 20);
  Result.Text := S;
  Result.StyledSettings := Result.StyledSettings - [TStyledSetting.Style];
  Result.TextSettings.Font.Style := [TFontStyle.fsBold];
end;

constructor TShDlg.CreateFor(const S: TShParams; Src: TRaster; IsLayer: Boolean;
  const Layer: TAdjustParams; ALive: TShLayerPreviewProc);
var
  I: Integer;
  Y, W: Single;
  B: TButton;
  HasThumb: Boolean;
begin
  HasThumb := (Src <> nil) and (Src.Width > 0) and (Src.Height > 0);
  if HasThumb then W := 520 + ThumbW + 16 else W := 520;
  if IsLayer then
    inherited CreateDlg('Shadows/Highlights (adjustment layer)', Round(W), 520)
  else
    inherited CreateDlg('Shadows/Highlights', Round(W), 520);
  FS := ShClamp(S);
  FIsLayer := IsLayer;
  FLayer := AdjustParamsCopy(Layer);
  FLive := ALive;
  Y := 10;
  for I := 0 to RowCount - 1 do
  begin
    case I of
      0: begin SectionLabel(Self, 'Shadows', Y); Y := Y + 24; end;
      3: begin SectionLabel(Self, 'Highlights', Y); Y := Y + 24; end;
      6: begin SectionLabel(Self, 'Adjustments', Y); Y := Y + 24; end;
    end;
    AddLabel(RowNames[I], 28, Y + 1, 100);
    FTrack[I] := AddTrack(130, Y, 270, RowMin[I], RowMax[I], RowMin[I]);
    FTrack[I].Tag := I;
    FTrack[I].OnChange := TrackChange;
    FSpin[I] := AddSpin(410, Y - 2, 94, RowMin[I], RowMax[I], RowMin[I]);
    if I in [2, 5] then FSpin[I].Max := ShRadiusMax;
    if I in [8, 9] then FSpin[I].Max := ShClipMax;
    if RowDigits[I] > 0 then
    begin
      SetEnumProp(FSpin[I], 'ValueType', 'Float');
      FSpin[I].DecimalDigits := RowDigits[I];
      FSpin[I].Increment := 0.01;
    end;
    FSpin[I].Tag := I;
    FSpin[I].OnChange := SpinChange;
    Y := Y + 32;
  end;
  if HasThumb then
  begin
    FSrc := MakeThumbnail(Src, ThumbW, ThumbH);
    FScale := FSrc.Width / Src.Width;
    AddLabel('Before', 536, 10, 100);
    FBefore := TImage.Create(Self);
    FBefore.Parent := Self;
    FBefore.SetBounds(536, 30, ThumbW, ThumbH);
    FBefore.WrapMode := TImageWrapMode.Fit;
    FBefore.Bitmap.SetSize(FSrc.Width, FSrc.Height);
    RasterToBitmapChecker(FSrc, FBefore.Bitmap);
    AddLabel('After', 536, 40 + ThumbH, 100);
    FAfter := TImage.Create(Self);
    FAfter.Parent := Self;
    FAfter.SetBounds(536, 60 + ThumbH, ThumbW, ThumbH);
    FAfter.WrapMode := TImageWrapMode.Fit;
    FAfter.Bitmap.SetSize(FSrc.Width, FSrc.Height);
  end;
  FPreview := AddCheck('Preview', 16, ClientHeight - 36, True, 90);
  FPreview.OnChange := PreviewChange;
  B := AddButton('Reset', 110, ClientHeight - 40, 80);
  B.OnClick := ResetClick;
  AddOkCancel;
  FTimer := TTimer.Create(Self);
  FTimer.Interval := 60;
  FTimer.Enabled := False;
  FTimer.OnTimer := TimerTick;
  LoadValues;
  Changed;
end;

destructor TShDlg.Destroy;
begin
  FSrc.Free;
  inherited;
end;

function TShDlg.GetValue(I: Integer): Single;
begin
  case I of
    0: Result := FS.ShAmount;
    1: Result := FS.ShTone;
    2: Result := FS.ShRadius;
    3: Result := FS.HiAmount;
    4: Result := FS.HiTone;
    5: Result := FS.HiRadius;
    6: Result := FS.Color;
    7: Result := FS.Midtone;
    8: Result := FS.BlackClip;
  else
    Result := FS.WhiteClip;
  end;
end;

procedure TShDlg.SetValue(I: Integer; V: Single);
begin
  case I of
    0: FS.ShAmount := V;
    1: FS.ShTone := V;
    2: FS.ShRadius := V;
    3: FS.HiAmount := V;
    4: FS.HiTone := V;
    5: FS.HiRadius := V;
    6: FS.Color := V;
    7: FS.Midtone := V;
    8: FS.BlackClip := V;
  else
    FS.WhiteClip := V;
  end;
  FS := ShClamp(FS);
end;

procedure TShDlg.LoadValues;
var
  I: Integer;
begin
  FUpdating := True;
  try
    for I := 0 to RowCount - 1 do
    begin
      FTrack[I].Value := Min(GetValue(I), RowMax[I]);
      FSpin[I].Value := GetValue(I);
    end;
  finally
    FUpdating := False;
  end;
end;

procedure TShDlg.Changed;
begin
  FTimer.Enabled := False;
  FTimer.Enabled := True;
end;

procedure TShDlg.TimerTick(Sender: TObject);
var
  T: TRaster;
  S: TShParams;
  P: TAdjustParams;
begin
  FTimer.Enabled := False;
  if FSrc <> nil then
  begin
    T := FSrc.Clone;
    try
      if FPreview.IsChecked then
      begin
        (* the radii at the thumbnail's scale *)
        S := FS;
        S.ShRadius := S.ShRadius * FScale;
        S.HiRadius := S.HiRadius * FScale;
        ShApply8(T, S);
      end;
      RasterToBitmapChecker(T, FAfter.Bitmap);
      FAfter.Repaint;
    finally
      T.Free;
    end;
  end;
  if FIsLayer and Assigned(FLive) then
  begin
    P := AdjustParamsCopy(FLayer);
    if FPreview.IsChecked then
    begin
      P.ShX := FS;
      P.FilterParams[0] := FS.ShAmount;
      P.FilterParams[1] := FS.HiAmount;
      P.FilterParams[2] := FS.ShRadius;
    end
    else
    begin
      (* preview off: the picture without this adjustment *)
      P.Kind := akFilter;
      P.FilterName := '';
    end;
    FLive(P);
  end;
end;

procedure TShDlg.TrackChange(Sender: TObject);
var
  I: Integer;
begin
  if FUpdating then Exit;
  I := TTrackBar(Sender).Tag;
  if RowDigits[I] = 0 then SetValue(I, Round(TTrackBar(Sender).Value))
  else SetValue(I, RoundTo(TTrackBar(Sender).Value, -RowDigits[I]));
  FUpdating := True;
  try
    FSpin[I].Value := GetValue(I);
  finally
    FUpdating := False;
  end;
  Changed;
end;

procedure TShDlg.SpinChange(Sender: TObject);
var
  I: Integer;
begin
  if FUpdating then Exit;
  I := TSpinBox(Sender).Tag;
  SetValue(I, TSpinBox(Sender).Value);
  FUpdating := True;
  try
    FTrack[I].Value := Min(GetValue(I), RowMax[I]);
  finally
    FUpdating := False;
  end;
  Changed;
end;

procedure TShDlg.PreviewChange(Sender: TObject);
begin
  Changed;
end;

procedure TShDlg.ResetClick(Sender: TObject);
begin
  FS := ShDefaults;
  LoadValues;
  Changed;
end;

function DlgShadowHighEffect(Doc: TImgDocument; MP: TMacroParams): Boolean;
var
  Dlg: TShDlg;
  S: TShParams;
  Idx, I: Integer;
  Src: TRaster;
  Dummy: TAdjustParams;
begin
  Result := False;
  Idx := FindFilter(ShFilterName);
  if Idx < 0 then Exit;
  if GLastSet then S := GLast else S := ShDefaults;
  Src := nil;
  if (Doc <> nil) and (Doc.Active <> nil) then Src := Doc.Active.Raster;
  Dummy := AdjustDefaults(akFilter);
  Dlg := TShDlg.CreateFor(S, Src, False, Dummy, nil);
  try
    Result := Dlg.Execute;
    Dlg.FTimer.Enabled := False;
    if not Result then Exit;
    S := Dlg.Settings;
  finally
    Dlg.Free;
  end;
  GLast := S;
  GLastSet := True;
  EffectToParams(Idx, [S.ShAmount, S.HiAmount, S.ShRadius], clBlackPx, MP);
  for I := 0 to High(ShExtraKeys) do
    MP.SetFloat(ShExtraKeys[I], ShGetExtra(S, I));
end;

function EditShadowHighLayer(var P: TAdjustParams; Live: TShLayerPreviewProc): Boolean;
var
  Dlg: TShDlg;
  S: TShParams;
begin
  S := ShWithFilterParams(P.ShX, P.FilterParams[0], P.FilterParams[1], P.FilterParams[2]);
  Dlg := TShDlg.CreateFor(S, nil, True, P, Live);
  try
    Result := Dlg.Execute;
    Dlg.FTimer.Enabled := False;
    if Result then
    begin
      S := Dlg.Settings;
      P.ShX := S;
      P.FilterParams[0] := S.ShAmount;
      P.FilterParams[1] := S.HiAmount;
      P.FilterParams[2] := S.ShRadius;
    end;
  finally
    Dlg.Free;
  end;
end;

end.
