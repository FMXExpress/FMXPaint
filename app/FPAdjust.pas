unit FPAdjust;

(*
  FMXPaint - adjustment layers (UI for ImgAdjust).

  Object > New Adjustment Layer > Levels... Curves... ... Filter Layer...
      adds an adjustment object above the active object (its mask is the
      selection when there is one, else white) and opens its dialog; Cancel
      removes it again.
  Object > Adjustment Layer > Edit Adjustment...   (or double-click the row
      in the Objects palette) re-opens the dialog of the active adjustment.
  Object > Adjustment Layer > Mask from Selection / Mask to Selection /
      Invert Mask / Reset Mask (maskcmd: the object.mask-* commands of
      ImgMaskCmd, through the host: undoable, recorded, batchable).

  Every dialog previews live on the document: the adjustment's parameters
  change and only the view is refreshed (ImgAdjust's caches keep the
  composite below), so a slider re-renders just the adjustment and what
  lies above it. One undo step is pushed on OK, with the parameters from
  before the dialog; Cancel restores them.

  adjmacro: OK runs the macro commands of ImgAdjustCmd through the host
  (adjust.add for a new layer, adjust.set for an edit), so the change is
  one undo step, is recorded into a macro being recorded and can be
  replayed or batched. A new layer previews on a temporary layer that is
  taken out again before the command runs.

  The mask is the adjustment object's own pixels: paint, fill, gradient or
  erase on it with the normal tools while the adjustment is the active
  object (white = full effect, black or erased = none).

  Commands take their settings in a TAdjustParams record (ImgAdjust), apart
  from the dialogs, so they can be recorded and replayed.
*)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  System.TypInfo,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.StdCtrls, FMX.ListBox,
  FMX.Layouts, FMX.SpinBox, FMX.EditBox, FMX.Objects, FMX.Menus, FMX.Dialogs,
  ImgCore, ImgTone, ImgFilters, ImgAdjust, FPBridge, FPPlugins, FPDialogs, FPTone,
  ImgMacro, ImgAdjustCmd, (* adjmacro *)
  ImgMaskCmd, (* maskcmd *)
  FPAdjustMore, (* smartadj *)
  ImgAdjustPs, (* curvesbc *)
  FPHueSat, (* huesat *)
  ImgShadowHigh, FPGradMap, FPShadowHigh; (* adjmore *)

(* the plain commands (no dialog): for macros and scripts *)
procedure AdjustNewLayer(Host: TFPHost; const P: TAdjustParams);
procedure AdjustSetParams(Host: TFPHost; Obj: TAdjustmentObject; const P: TAdjustParams);

(* New adjustment layer of a type with its dialog; False when cancelled *)
function NewAdjustmentWithDialog(Host: TFPHost; const P: TAdjustParams): Boolean;
(* the dialog for the active adjustment object; False if it is none or cancelled *)
function EditActiveAdjustment(Host: TFPHost): Boolean;
(* the 'New Adjustment Layer' choices as a popup under Control (palette button) *)
procedure PopupNewAdjustmentMenu(Host: TFPHost; Control: TControl);
(* status text shown when an adjustment object becomes active *)
function AdjustActiveHint: string;

implementation

type
  TNewKind = (nkLevels, nkCurves, nkBrightContrast, nkHueSat, nkColorBalance, nkExposure,
    nkInvert, nkThreshold, nkPosterize, nkGradientMap, nkBlackWhite, nkChannelMixer,
    nkPhotoFilter,
    nkSelectiveColor, nkVibrance, nkColorLookup, (* smartadj *)
    nkFilter);

const
  NewCaptions: array[TNewKind] of string = ('Levels...', 'Curves...',
    'Brightness/Contrast...', 'Hue/Saturation...', 'Color Balance...', 'Exposure...',
    'Invert', 'Threshold...', 'Posterize...', 'Gradient Map...', 'Black && White...',
    'Channel Mixer...', 'Photo Filter...',
    'Selective Color...', 'Vibrance...', 'Color Lookup...', (* smartadj *)
    'Filter Layer...');

function NewParams(K: TNewKind): TAdjustParams;
begin
  case K of
    nkLevels: Result := AdjustDefaults(akLevels);
    nkCurves: Result := AdjustDefaults(akCurves);
    nkBrightContrast: Result := AdjustDefaults(akBrightContrast);
    nkHueSat: Result := AdjustDefaults(akHueSat);
    nkColorBalance: Result := AdjustDefaults(akColorBalance);
    nkExposure: Result := AdjustDefaults(akExposure);
    nkInvert: Result := AdjustDefaults(akInvert);
    nkThreshold: Result := AdjustDefaults(akThreshold);
    nkPosterize: Result := AdjustDefaults(akPosterize);
    nkGradientMap: Result := AdjustDefaults(akGradientMap);
    nkBlackWhite: Result := AdjustDefaults(akBlackWhite); (* smartadj: was a mono Channel Mixer *)
    (* ---- smartadj ---- *)
    nkSelectiveColor: Result := AdjustDefaults(akSelectiveColor);
    nkVibrance: Result := AdjustDefaults(akVibrance);
    nkColorLookup: Result := AdjustDefaults(akColorLookup);
    (* ---- end smartadj ---- *)
    nkChannelMixer: Result := AdjustDefaults(akChannelMixer);
    nkPhotoFilter: Result := AdjustDefaults(akPhotoFilter);
  else
    Result := AdjustFilterDefaults('Gaussian Blur');
  end;
end;

function AdjustActiveHint: string;
begin
  Result := 'Adjustment layer: double-click its row to edit. Painting and effects change ' +
    'its mask (white = full effect, black or erased = none)';
end;

function ActiveAdjustment(Host: TFPHost): TAdjustmentObject;
begin
  Result := nil;
  if (Host.Doc = nil) or (Host.Doc.Active = nil) then Exit;
  if Host.Doc.Active is TAdjustmentObject then Result := TAdjustmentObject(Host.Doc.Active);
end;

(* ====================================================================== *)
(* plain commands                                                          *)
(* ====================================================================== *)

(* ---- adjmacro: through the macro commands (undo, recording) ---- *)
procedure AdjustNewLayer(Host: TFPHost; const P: TAdjustParams);
var
  MP: TMacroParams;
begin
  if Host.Doc = nil then Exit;
  MP := TMacroParams.Create;
  try
    AdjustAddToParams(P, MP);
    Host.RunCommand(AdjustAddId, MP, 'New Adjustment Layer: ' + AdjustParamsCaption(P));
  finally
    MP.Free;
  end;
end;

procedure AdjustSetParams(Host: TFPHost; Obj: TAdjustmentObject; const P: TAdjustParams);
var
  MP: TMacroParams;
  I: Integer;
begin
  if (Host.Doc = nil) or (Obj = nil) then Exit;
  MP := TMacroParams.Create;
  try
    AdjustSetToParams(P, MP);
    (* the active layer is recorded without an index, so a replay works on
       whatever adjustment layer is active then *)
    if Host.Doc.Active <> Obj then
      for I := 0 to Host.Doc.Count - 1 do
        if Host.Doc[I] = Obj then MP.SetInt('index', I);
    Host.RunCommand(AdjustSetId, MP, 'Edit Adjustment: ' + AdjustParamsCaption(P));
  finally
    MP.Free;
  end;
end;
(* ---- end adjmacro ---- *)

(* ====================================================================== *)
(* live preview session                                                    *)
(* ====================================================================== *)

type
  TAdjSession = class
  public
    Host: TFPHost;
    Obj: TAdjustmentObject;
    Base: TAdjustParams;
    procedure Preview(const P: TAdjustParams);
    procedure CurvesLive(const S: TCurveSet);
    procedure LevelsLive(const S: TLevelsSet);
  end;

procedure TAdjSession.Preview(const P: TAdjustParams);
begin
  Obj.Params := P;
  Host.RefreshView;
end;

procedure TAdjSession.CurvesLive(const S: TCurveSet);
var
  P: TAdjustParams;
begin
  P := AdjustParamsCopy(Base);
  P.Curves := S;
  Preview(P);
end;

procedure TAdjSession.LevelsLive(const S: TLevelsSet);
var
  P: TAdjustParams;
begin
  P := AdjustParamsCopy(Base);
  P.Levels := S;
  Preview(P);
end;

type
  TAdjPreviewProc = procedure(const P: TAdjustParams) of object;

(* ====================================================================== *)
(* generic parameter dialog                                                *)
(* ====================================================================== *)

const
  MaxRows = 4;

type
  TAdjParamDlg = class(TFPDialog)
  private
    FP: TAdjustParams;
    FLive: TAdjPreviewProc;
    FUpdating: Boolean;
    FLbl: array[0..MaxRows - 1] of TLabel;
    FTrack: array[0..MaxRows - 1] of TTrackBar;
    FSpin: array[0..MaxRows - 1] of TSpinBox;
    FRows: Integer;
    FSel: TComboBox;      (* tone range / output channel / filter *)
    FSelLbl: TLabel;
    FCheck: TCheckBox;    (* preserve luminosity / monochrome / reverse *)
    FColor1, FColor2: TRectangle;
    FColLbl1, FColLbl2: TLabel;
    FPreview: TCheckBox;
    FTimer: TTimer;
    FFilterIdx: TIntegerDynArray;
    procedure BuildRows;
    procedure LoadValues;
    function RowValue(I: Integer): Single;
    procedure SetRowValue(I: Integer; V: Single);
    procedure Changed;
    procedure TrackChange(Sender: TObject);
    procedure SpinChange(Sender: TObject);
    procedure SelChange(Sender: TObject);
    procedure CheckChange(Sender: TObject);
    procedure ColorClick(Sender: TObject);
    procedure PreviewChange(Sender: TObject);
    procedure ResetClick(Sender: TObject);
    procedure TimerTick(Sender: TObject);
    procedure ShowColors;
  public
    constructor CreateFor(const P: TAdjustParams; ALive: TAdjPreviewProc);
    property Params: TAdjustParams read FP;
  end;

constructor TAdjParamDlg.CreateFor(const P: TAdjustParams; ALive: TAdjPreviewProc);
var
  I, N: Integer;
  Y: Single;
  B: TButton;
  Info: TFilterInfo;
begin
  inherited CreateDlg(AdjustParamsCaption(P), 470, 330);
  FP := AdjustParamsCopy(P);
  FLive := ALive;
  Y := 14;
  FSelLbl := AddLabel('', 16, Y + 1, 110);
  FSel := AddCombo(130, Y, 220, [], -1);
  FSel.OnChange := SelChange;
  case FP.Kind of
    akColorBalance:
      begin
        FSelLbl.Text := 'Tone range:';
        FSel.Items.Add('Shadows');
        FSel.Items.Add('Midtones');
        FSel.Items.Add('Highlights');
        FSel.ItemIndex := 1;
      end;
    akChannelMixer:
      begin
        FSelLbl.Text := 'Output channel:';
        FSel.Items.Add('Red');
        FSel.Items.Add('Green');
        FSel.Items.Add('Blue');
        FSel.ItemIndex := 0;
      end;
    akFilter:
      begin
        FSelLbl.Text := 'Effect:';
        N := 0;
        SetLength(FFilterIdx, FilterCount);
        for I := 0 to FilterCount - 1 do
        begin
          Info := FilterInfo(I);
          FSel.Items.Add(Info.Category + ': ' + Info.Name);
          FFilterIdx[N] := I;
          Inc(N);
          if SameText(Info.Name, FP.FilterName) then FSel.ItemIndex := N - 1;
        end;
      end;
  else
    FSelLbl.Visible := False;
    FSel.Visible := False;
  end;
  Y := 52;
  for I := 0 to MaxRows - 1 do
  begin
    FLbl[I] := AddLabel('', 16, Y + 1, 110);
    FTrack[I] := AddTrack(130, Y, 220, 0, 100, 0);
    FTrack[I].Tag := I;
    FTrack[I].OnChange := TrackChange;
    FSpin[I] := AddSpin(362, Y, 90, 0, 100, 0);
    (* set by name: the enum type's unit differs between Delphi versions *)
    try
      SetEnumProp(FSpin[I], 'ValueType', 'Float');
    except
      on E: Exception do ;
    end;
    FSpin[I].DecimalDigits := 2;
    FSpin[I].Tag := I;
    FSpin[I].OnChange := SpinChange;
    Y := Y + 34;
  end;
  FColLbl1 := AddLabel('', 16, Y + 1, 110);
  FColor1 := TRectangle.Create(Self);
  FColor1.Parent := Self;
  FColor1.SetBounds(130, Y, 60, 24);
  FColor1.HitTest := True;
  FColor1.Cursor := crHandPoint;
  FColor1.OnClick := ColorClick;
  FColLbl2 := AddLabel('', 210, Y + 1, 60);
  FColor2 := TRectangle.Create(Self);
  FColor2.Parent := Self;
  FColor2.SetBounds(270, Y, 60, 24);
  FColor2.HitTest := True;
  FColor2.Cursor := crHandPoint;
  FColor2.OnClick := ColorClick;
  Y := Y + 34;
  FCheck := AddCheck('', 130, Y, False, 260);
  FCheck.OnChange := CheckChange;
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

procedure TAdjParamDlg.ShowColors;
begin
  FColLbl1.Visible := False;
  FColor1.Visible := False;
  FColLbl2.Visible := False;
  FColor2.Visible := False;
  case FP.Kind of
    akGradientMap:
      begin
        FColLbl1.Text := 'Dark:';
        FColLbl2.Text := 'Light:';
        FColLbl1.Visible := True;
        FColor1.Visible := True;
        FColLbl2.Visible := True;
        FColor2.Visible := True;
        FColor1.Fill.Color := PixelToAlphaColor(FP.GradStart);
        FColor2.Fill.Color := PixelToAlphaColor(FP.GradEnd);
      end;
    akPhotoFilter:
      begin
        FColLbl1.Text := 'Filter colour:';
        FColLbl1.Visible := True;
        FColor1.Visible := True;
        FColor1.Fill.Color := PixelToAlphaColor(FP.PhotoColor);
      end;
    akFilter:
      if (FindFilter(FP.FilterName) >= 0) and FilterInfo(FindFilter(FP.FilterName)).UsesColor then
      begin
        FColLbl1.Text := 'Colour:';
        FColLbl1.Visible := True;
        FColor1.Visible := True;
        FColor1.Fill.Color := PixelToAlphaColor(FP.FilterColor);
      end;
  end;
end;

(* the rows: captions and ranges for the current type / selection *)
procedure TAdjParamDlg.BuildRows;

  procedure Row(I: Integer; const Cap: string; AMin, AMax: Single; Digits: Integer);
  begin
    FLbl[I].Text := Cap;
    FTrack[I].Min := AMin;
    FTrack[I].Max := AMax;
    FSpin[I].Min := AMin;
    FSpin[I].Max := AMax;
    FSpin[I].DecimalDigits := Digits;
    if Digits > 0 then FSpin[I].Increment := 0.01 else FSpin[I].Increment := 1;
    FTrack[I].Frequency := 0;
    FRows := Max(FRows, I + 1);
  end;

var
  I, Idx: Integer;
  Info: TFilterInfo;
  Ch: string;
begin
  FUpdating := True;
  try
    FRows := 0;
    FCheck.Visible := True;
    case FP.Kind of
      (* ---- curvesbc ---- Photoshop's two forms (ImgAdjustPs) *)
      akBrightContrast:
        begin
          if FP.BcModern then
          begin
            Row(0, 'Brightness', PsBrightMinModern, PsBrightMaxModern, 0);
            Row(1, 'Contrast', PsContrastMinModern, PsContrastMaxModern, 0);
          end
          else
          begin
            Row(0, 'Brightness', -100, 100, 0);
            Row(1, 'Contrast', -100, 100, 0);
          end;
          FCheck.Text := 'Use legacy (exact)';
        end;
      (* ---- end curvesbc ---- *)
      akHueSat:
        begin
          Row(0, 'Hue', -180, 180, 0);
          Row(1, 'Saturation', -100, 100, 0);
          Row(2, 'Lightness', -100, 100, 0);
          FCheck.Visible := False;
        end;
      akColorBalance:
        begin
          Row(0, 'Cyan - Red', -100, 100, 0);
          Row(1, 'Magenta - Green', -100, 100, 0);
          Row(2, 'Yellow - Blue', -100, 100, 0);
          FCheck.Text := 'Preserve luminosity';
        end;
      akExposure:
        begin
          Row(0, 'Exposure (stops)', -5, 5, 2);
          Row(1, 'Offset', -0.5, 0.5, 3);
          Row(2, 'Gamma', MinGamma, 5, 2);
          FCheck.Text := '32-bit (linear light)'; (* adjmore *)
        end;
      akThreshold:
        begin
          Row(0, 'Level', 0, 255, 0);
          FCheck.Visible := False;
        end;
      akPosterize:
        begin
          Row(0, 'Levels', 2, 64, 0);
          FCheck.Visible := False;
        end;
      akGradientMap:
        FCheck.Text := 'Reverse';
      akChannelMixer:
        begin
          if FP.Monochrome then
          begin
            FSel.Visible := False;
            FSelLbl.Visible := False;
            Ch := 'Grey';
          end
          else
          begin
            FSel.Visible := True;
            FSelLbl.Visible := True;
            Ch := FSel.Items[Max(0, FSel.ItemIndex)];
          end;
          Row(0, Ch + ' <- Red %', -200, 200, 0);
          Row(1, Ch + ' <- Green %', -200, 200, 0);
          Row(2, Ch + ' <- Blue %', -200, 200, 0);
          Row(3, 'Constant %', -200, 200, 0);
          FCheck.Text := 'Monochrome';
        end;
      akPhotoFilter:
        begin
          Row(0, 'Density %', 0, 100, 0);
          FCheck.Text := 'Preserve luminosity';
        end;
      akFilter:
        begin
          FCheck.Visible := False;
          Idx := FindFilter(FP.FilterName);
          if Idx >= 0 then
          begin
            Info := FilterInfo(Idx);
            for I := 0 to Info.ParamCount - 1 do
              Row(I, Info.Params[I].Name, Info.Params[I].MinValue, Info.Params[I].MaxValue, 2);
          end;
        end;
    else
      FCheck.Visible := False;
    end;
    for I := 0 to MaxRows - 1 do
    begin
      FLbl[I].Visible := I < FRows;
      FTrack[I].Visible := I < FRows;
      FSpin[I].Visible := I < FRows;
    end;
    ShowColors;
  finally
    FUpdating := False;
  end;
  LoadValues;
end;

function TAdjParamDlg.RowValue(I: Integer): Single;
var
  R: Integer;
begin
  Result := 0;
  case FP.Kind of
    akBrightContrast:
      if I = 0 then Result := FP.Brightness else Result := FP.Contrast;
    akHueSat:
      case I of
        0: Result := FP.Hue;
        1: Result := FP.Saturation;
      else
        Result := FP.Lightness;
      end;
    akColorBalance:
      Result := FP.Balance[Max(0, FSel.ItemIndex)][I];
    akExposure:
      case I of
        0: Result := FP.Exposure;
        1: Result := FP.ExpOffset;
      else
        Result := FP.ExpGamma;
      end;
    akThreshold: Result := FP.Threshold;
    akPosterize: Result := FP.PosterizeLevels;
    akChannelMixer:
      begin
        if FP.Monochrome then R := 0 else R := Max(0, FSel.ItemIndex);
        Result := FP.Mixer[R][I];
      end;
    akPhotoFilter: Result := FP.PhotoDensity;
    akFilter: if I <= 2 then Result := FP.FilterParams[I];
  end;
end;

procedure TAdjParamDlg.SetRowValue(I: Integer; V: Single);
var
  R, C: Integer;
begin
  case FP.Kind of
    akBrightContrast:
      if I = 0 then FP.Brightness := Round(V) else FP.Contrast := Round(V);
    akHueSat:
      case I of
        0: FP.Hue := Round(V);
        1: FP.Saturation := Round(V);
      else
        FP.Lightness := Round(V);
      end;
    akColorBalance:
      FP.Balance[Max(0, FSel.ItemIndex)][I] := Round(V);
    akExposure:
      case I of
        0: FP.Exposure := V;
        1: FP.ExpOffset := V;
      else
        FP.ExpGamma := V;
      end;
    akThreshold: FP.Threshold := Round(V);
    akPosterize: FP.PosterizeLevels := Round(V);
    akChannelMixer:
      begin
        if FP.Monochrome then
        begin
          for C := 0 to 2 do FP.Mixer[C][I] := Round(V);
        end
        else
        begin
          R := Max(0, FSel.ItemIndex);
          FP.Mixer[R][I] := Round(V);
        end;
      end;
    akPhotoFilter: FP.PhotoDensity := Round(V);
    akFilter: if I <= 2 then FP.FilterParams[I] := V;
  end;
end;

procedure TAdjParamDlg.LoadValues;
var
  I: Integer;
begin
  FUpdating := True;
  try
    for I := 0 to FRows - 1 do
    begin
      FTrack[I].Value := RowValue(I);
      FSpin[I].Value := RowValue(I);
    end;
    case FP.Kind of
      akColorBalance: FCheck.IsChecked := FP.BalancePreserveLum;
      akGradientMap: FCheck.IsChecked := FP.GradReverse;
      akChannelMixer: FCheck.IsChecked := FP.Monochrome;
      akPhotoFilter: FCheck.IsChecked := FP.PhotoPreserveLum;
      akBrightContrast: FCheck.IsChecked := not FP.BcModern; (* curvesbc *)
      akExposure: FCheck.IsChecked := FP.ExpLinear; (* adjmore *)
    end;
  finally
    FUpdating := False;
  end;
end;

procedure TAdjParamDlg.Changed;
begin
  FTimer.Enabled := False;
  FTimer.Enabled := True;
end;

procedure TAdjParamDlg.TimerTick(Sender: TObject);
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

procedure TAdjParamDlg.TrackChange(Sender: TObject);
var
  I: Integer;
begin
  if FUpdating then Exit;
  I := TTrackBar(Sender).Tag;
  SetRowValue(I, TTrackBar(Sender).Value);
  FUpdating := True;
  try
    FSpin[I].Value := RowValue(I);
  finally
    FUpdating := False;
  end;
  Changed;
end;

procedure TAdjParamDlg.SpinChange(Sender: TObject);
var
  I: Integer;
begin
  if FUpdating then Exit;
  I := TSpinBox(Sender).Tag;
  SetRowValue(I, TSpinBox(Sender).Value);
  FUpdating := True;
  try
    FTrack[I].Value := RowValue(I);
  finally
    FUpdating := False;
  end;
  Changed;
end;

procedure TAdjParamDlg.SelChange(Sender: TObject);
var
  I, Idx: Integer;
  D: TFilterParamArray;
begin
  if FUpdating then Exit;
  if (FP.Kind = akFilter) and (FSel.ItemIndex >= 0) then
  begin
    Idx := FFilterIdx[FSel.ItemIndex];
    FP.FilterName := FilterInfo(Idx).Name;
    D := FilterDefaults(Idx);
    for I := 0 to 2 do
      if I <= High(D) then FP.FilterParams[I] := D[I] else FP.FilterParams[I] := 0;
    Caption := AdjustParamsCaption(FP);
    BuildRows;
    Changed;
    Exit;
  end;
  BuildRows;
end;

procedure TAdjParamDlg.CheckChange(Sender: TObject);
var
  C, I: Integer;
begin
  if FUpdating then Exit;
  case FP.Kind of
    akColorBalance: FP.BalancePreserveLum := FCheck.IsChecked;
    akGradientMap: FP.GradReverse := FCheck.IsChecked;
    akChannelMixer:
      begin
        FP.Monochrome := FCheck.IsChecked;
        if FP.Monochrome then
          for C := 1 to 2 do
            for I := 0 to 3 do FP.Mixer[C][I] := FP.Mixer[0][I];
        Caption := AdjustParamsCaption(FP);
        BuildRows;
      end;
    akPhotoFilter: FP.PhotoPreserveLum := FCheck.IsChecked;
    akExposure: FP.ExpLinear := FCheck.IsChecked; (* adjmore *)
    (* ---- curvesbc ---- the legacy form's ranges are -100..100 *)
    akBrightContrast:
      begin
        FP.BcModern := not FCheck.IsChecked;
        if FP.BcModern then
          FP.Contrast := EnsureRange(FP.Contrast, PsContrastMinModern, PsContrastMaxModern)
        else
          FP.Brightness := EnsureRange(FP.Brightness, -100, 100);
        BuildRows;
      end;
    (* ---- end curvesbc ---- *)
  end;
  Changed;
end;

procedure TAdjParamDlg.ColorClick(Sender: TObject);
var
  C: TPixel;
begin
  case FP.Kind of
    akGradientMap:
      if Sender = FColor1 then C := FP.GradStart else C := FP.GradEnd;
    akPhotoFilter: C := FP.PhotoColor;
  else
    C := FP.FilterColor;
  end;
  if not DlgPickColor(C) then Exit;
  case FP.Kind of
    akGradientMap:
      if Sender = FColor1 then FP.GradStart := C else FP.GradEnd := C;
    akPhotoFilter: FP.PhotoColor := C;
  else
    FP.FilterColor := C;
  end;
  ShowColors;
  Changed;
end;

procedure TAdjParamDlg.PreviewChange(Sender: TObject);
begin
  Changed;
end;

procedure TAdjParamDlg.ResetClick(Sender: TObject);
var
  N: string;
  Mono: Boolean;
begin
  N := FP.FilterName;
  Mono := FP.Monochrome;
  if FP.Kind = akFilter then FP := AdjustFilterDefaults(N)
  else if (FP.Kind = akChannelMixer) and Mono then FP := AdjustBlackWhiteDefaults
  else FP := AdjustDefaults(FP.Kind);
  BuildRows;
  Changed;
end;

(* ====================================================================== *)
(* running the dialogs                                                     *)
(* ====================================================================== *)

(* shows the editor for Obj; on OK, P holds the new parameters. The object
   shows the preview while the dialog is open and is reset to its parameters
   from before afterwards. *)
function RunEditor(Host: TFPHost; Obj: TAdjustmentObject; out P: TAdjustParams): Boolean;
var
  Sess: TAdjSession;
  Hist: TToneHistograms;
  Below: TRaster;
  Idx: Integer;
  Dlg: TAdjParamDlg;
  CS: TCurveSet;
  LS: TLevelsSet;
begin
  Result := False;
  P := Obj.Params;
  Sess := TAdjSession.Create;
  try
    Sess.Host := Host;
    Sess.Obj := Obj;
    Sess.Base := Obj.Params;
    try
      case P.Kind of
        akInvert:
          begin
            Host.SetStatus('Invert has no settings; change the mask, opacity or blend mode instead');
            Exit;
          end;
        akLevels, akCurves:
          begin
            HistogramClear(Hist);
            Below := TRaster.Create(0, 0);
            try
              Idx := Host.Doc.ActiveIndex;
              CompositeBelow(Host.Doc, Idx, Below);
              HistogramAdd(Hist, Below, nil, 0, 0);
            finally
              Below.Free;
            end;
            if P.Kind = akLevels then
            begin
              LS := P.Levels;
              Result := EditLevelsLive(Host, 'Levels (adjustment layer)', Hist, LS, Sess.LevelsLive);
              if Result then P.Levels := LS;
            end
            else
            begin
              CS := P.Curves;
              Result := EditCurvesLive(Host, 'Curves (adjustment layer)', Hist, CS, Sess.CurvesLive);
              if Result then P.Curves := CS;
            end;
          end;
      (* ---- smartadj ---- *)
        akBlackWhite, akSelectiveColor, akVibrance, akColorLookup:
          Result := EditMoreAdjustment(P, Sess.Preview);
      (* ---- end smartadj ---- *)
      (* ---- huesat: master, colorize and the colour ranges ---- *)
        akHueSat:
          Result := EditHueSat(P, Sess.Preview);
      (* ---- end huesat ---- *)
      (* ---- adjmore: the gradient editor; Shadows/Highlights' ten settings ---- *)
        akGradientMap:
          Result := EditGradientMap(P, Sess.Preview);
        akFilter:
          if SameText(P.FilterName, ShFilterName) then
            Result := EditShadowHighLayer(P, Sess.Preview)
          else
          begin
            Dlg := TAdjParamDlg.CreateFor(P, Sess.Preview);
            try
              Result := Dlg.Execute;
              Dlg.FTimer.Enabled := False;
              if Result then P := Dlg.Params;
            finally
              Dlg.Free;
            end;
          end;
      (* ---- end adjmore ---- *)
      else
        Dlg := TAdjParamDlg.CreateFor(P, Sess.Preview);
        try
          Result := Dlg.Execute;
          Dlg.FTimer.Enabled := False;
          if Result then P := Dlg.Params;
        finally
          Dlg.Free;
        end;
      end;
    finally
      (* back to the parameters from before; the caller applies the result *)
      Obj.Params := Sess.Base;
      Host.RefreshView;
    end;
  finally
    Sess.Free;
  end;
end;

function NewAdjustmentWithDialog(Host: TFPHost; const P: TAdjustParams): Boolean;
var
  D: TImgDocument;
  A: TAdjustmentObject;
  OldActive, Idx: Integer;
  NP: TAdjustParams;
  MP: TMacroParams; (* adjmacro *)
begin
  Result := False;
  D := Host.Doc;
  if D = nil then Exit;
  (* ---- adjmacro: preview on a temporary layer (no undo step), then the
     recorded command adds the real one ---- *)
  if P.Kind = akInvert then
    NP := P
  else
  begin
    OldActive := D.ActiveIndex;
    A := AddAdjustmentLayer(D, P);
    Host.DocChanged;
    try
      Result := RunEditor(Host, A, NP);
    finally
      for Idx := D.Count - 1 downto 0 do
        if D[Idx] = A then D.DeleteObject(Idx);
      D.ActiveIndex := OldActive;
      D.Changed;
      Host.DocChanged;
    end;
    if not Result then Exit;
  end;
  MP := TMacroParams.Create;
  try
    AdjustAddToParams(NP, MP);
    Result := Host.RunCommand(AdjustAddId, MP, 'New Adjustment Layer: ' + AdjustParamsCaption(NP));
  finally
    MP.Free;
  end;
  if Result then Host.SetStatus(AdjustActiveHint);
  (* ---- end adjmacro ---- *)
end;

function EditActiveAdjustment(Host: TFPHost): Boolean;
var
  A: TAdjustmentObject;
  P: TAdjustParams;
begin
  Result := False;
  A := ActiveAdjustment(Host);
  if A = nil then
  begin
    Host.SetStatus('The active object is not an adjustment layer');
    Exit;
  end;
  if RunEditor(Host, A, P) then
  begin
    if AdjustParamsEqual(P, A.Params) then Exit;
    AdjustSetParams(Host, A, P);
    Result := True;
  end;
end;

(* ====================================================================== *)
(* commands                                                                *)
(* ====================================================================== *)

procedure CmdNew(Host: TFPHost; K: TNewKind);
begin
  if Host.Doc = nil then Exit;
  NewAdjustmentWithDialog(Host, NewParams(K));
end;

procedure CmdNewLevels(Host: TFPHost); begin CmdNew(Host, nkLevels); end;
procedure CmdNewCurves(Host: TFPHost); begin CmdNew(Host, nkCurves); end;
procedure CmdNewBC(Host: TFPHost); begin CmdNew(Host, nkBrightContrast); end;
procedure CmdNewHueSat(Host: TFPHost); begin CmdNew(Host, nkHueSat); end;
procedure CmdNewBalance(Host: TFPHost); begin CmdNew(Host, nkColorBalance); end;
procedure CmdNewExposure(Host: TFPHost); begin CmdNew(Host, nkExposure); end;
procedure CmdNewInvert(Host: TFPHost); begin CmdNew(Host, nkInvert); end;
procedure CmdNewThreshold(Host: TFPHost); begin CmdNew(Host, nkThreshold); end;
procedure CmdNewPosterize(Host: TFPHost); begin CmdNew(Host, nkPosterize); end;
procedure CmdNewGradient(Host: TFPHost); begin CmdNew(Host, nkGradientMap); end;
procedure CmdNewBW(Host: TFPHost); begin CmdNew(Host, nkBlackWhite); end;
procedure CmdNewMixer(Host: TFPHost); begin CmdNew(Host, nkChannelMixer); end;
procedure CmdNewPhoto(Host: TFPHost); begin CmdNew(Host, nkPhotoFilter); end;
procedure CmdNewFilter(Host: TFPHost); begin CmdNew(Host, nkFilter); end;
(* ---- smartadj ---- *)
procedure CmdNewSelColor(Host: TFPHost); begin CmdNew(Host, nkSelectiveColor); end;
procedure CmdNewVibrance(Host: TFPHost); begin CmdNew(Host, nkVibrance); end;
procedure CmdNewLookup(Host: TFPHost); begin CmdNew(Host, nkColorLookup); end;
(* ---- end smartadj ---- *)

const
  NewProcs: array[TNewKind] of TFPCommandProc = (CmdNewLevels, CmdNewCurves, CmdNewBC,
    CmdNewHueSat, CmdNewBalance, CmdNewExposure, CmdNewInvert, CmdNewThreshold,
    CmdNewPosterize, CmdNewGradient, CmdNewBW, CmdNewMixer, CmdNewPhoto,
    CmdNewSelColor, CmdNewVibrance, CmdNewLookup, (* smartadj *)
    CmdNewFilter);

procedure CmdEdit(Host: TFPHost);
begin
  EditActiveAdjustment(Host);
end;

function RequireAdjustment(Host: TFPHost): TAdjustmentObject;
begin
  Result := ActiveAdjustment(Host);
  if Result = nil then Host.SetStatus('The active object is not an adjustment layer');
end;

(* ---- maskcmd: the mask items run the object.mask-* commands (ImgMaskCmd)
   on the active adjustment layer, so they are undoable, recorded and
   batchable ---- *)
procedure RunMaskCmd(Host: TFPHost; const Id, UndoName: string);
begin
  if RequireAdjustment(Host) = nil then Exit;
  Host.RunCommand(Id, nil, UndoName);
end;

procedure CmdMaskFromSelection(Host: TFPHost);
begin
  if RequireAdjustment(Host) = nil then Exit;
  if not Host.Doc.HasSelection then
  begin
    Host.SetStatus('There is no selection; the mask would be all white (Reset Mask)');
    Exit;
  end;
  RunMaskCmd(Host, MaskFromSelectionId, 'Adjustment Mask from Selection');
end;

procedure CmdMaskToSelection(Host: TFPHost);
begin
  RunMaskCmd(Host, MaskToSelectionId, 'Selection from Adjustment Mask');
end;

procedure CmdMaskInvert(Host: TFPHost);
begin
  RunMaskCmd(Host, MaskInvertId, 'Invert Adjustment Mask');
end;

procedure CmdMaskReset(Host: TFPHost);
begin
  RunMaskCmd(Host, MaskResetId, 'Reset Adjustment Mask');
end;
(* ---- end maskcmd ---- *)

(* ====================================================================== *)
(* palette popup                                                           *)
(* ====================================================================== *)

type
  TPopupSink = class(TComponent)
  public
    Host: TFPHost;
    procedure ItemClick(Sender: TObject);
  end;

var
  GSink: TPopupSink;
  GPopup: TPopupMenu;

procedure TPopupSink.ItemClick(Sender: TObject);
var
  K: Integer;
begin
  K := TMenuItem(Sender).Tag;
  if (K >= Ord(Low(TNewKind))) and (K <= Ord(High(TNewKind))) then
    NewProcs[TNewKind(K)](Host);
end;

procedure PopupNewAdjustmentMenu(Host: TFPHost; Control: TControl);
var
  K: TNewKind;
  It: TMenuItem;
  P: TPointF;
begin
  if Host.Doc = nil then Exit;
  if GSink = nil then GSink := TPopupSink.Create(nil);
  GSink.Host := Host;
  if GPopup = nil then
  begin
    GPopup := TPopupMenu.Create(GSink);
    for K := Low(TNewKind) to High(TNewKind) do
    begin
      It := TMenuItem.Create(GPopup);
      It.Text := NewCaptions[K];
      It.Tag := Ord(K);
      It.OnClick := GSink.ItemClick;
      GPopup.AddObject(It);
    end;
  end;
  GPopup.Parent := Control.Root.GetObject;
  P := Control.LocalToScreen(PointF(0, Control.Height));
  GPopup.Popup(P.X, P.Y);
end;

var
  K0: TNewKind;

initialization
  for K0 := Low(TNewKind) to High(TNewKind) do
    RegisterCommand('Object', 'New Adjustment Layer', NewCaptions[K0], 0, fnDoc, NewProcs[K0]);
  RegisterCommand('Object', 'Adjustment Layer', 'Edit Adjustment...', 0, fnDoc, CmdEdit);
  RegisterCommand('Object', 'Adjustment Layer', 'Mask from Selection', 0, fnSelection, CmdMaskFromSelection);
  RegisterCommand('Object', 'Adjustment Layer', 'Mask to Selection', 0, fnDoc, CmdMaskToSelection);
  RegisterCommand('Object', 'Adjustment Layer', 'Invert Mask', 0, fnDoc, CmdMaskInvert);
  RegisterCommand('Object', 'Adjustment Layer', 'Reset Mask', 0, fnDoc, CmdMaskReset);

finalization
  GSink.Free;

end.
