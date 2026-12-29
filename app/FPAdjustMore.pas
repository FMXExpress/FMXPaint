unit FPAdjustMore;

(*
  FMXPaint - the settings dialog of the adjustment layers in ImgAdjustMore:
  Black & White, Selective Color, Vibrance and Color Lookup.

  EditMoreAdjustment works on a copy of the parameters and calls Live with
  every change (after a short pause) so the canvas shows the result; the
  caller resets the layer afterwards and applies the returned parameters.
*)

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  System.TypInfo,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.StdCtrls, FMX.ListBox,
  FMX.Layouts, FMX.SpinBox, FMX.EditBox, FMX.Objects, FMX.Dialogs,
  ImgCore, ImgAdjust, ImgAdjustMore, FPBridge, FPDialogs;

type
  TMorePreviewProc = procedure(const P: TAdjustParams) of object;

(* True for the kinds this unit edits *)
function IsMoreAdjustment(K: TAdjustKind): Boolean;
(* the dialog; False when cancelled *)
function EditMoreAdjustment(var P: TAdjustParams; Live: TMorePreviewProc): Boolean;

implementation

const
  MaxRows = 6;
  BWNames: array[0..5] of string = ('Reds:', 'Yellows:', 'Greens:', 'Cyans:', 'Blues:', 'Magentas:');
  SelRanges: array[0..8] of string = ('Reds', 'Yellows', 'Greens', 'Cyans', 'Blues',
    'Magentas', 'Whites', 'Neutrals', 'Blacks');
  SelInks: array[0..3] of string = ('Cyan:', 'Magenta:', 'Yellow:', 'Black:');

type
  TMoreDlg = class(TFPDialog)
  private
    FP: TAdjustParams;
    FLive: TMorePreviewProc;
    FUpdating: Boolean;
    FLbl: array[0..MaxRows - 1] of TLabel;
    FTrack: array[0..MaxRows - 1] of TTrackBar;
    FSpin: array[0..MaxRows - 1] of TSpinBox;
    FRows: Integer;
    FSel: TComboBox;
    FCheck: TCheckBox;
    FColor: TRectangle;
    FInfo: TLabel;
    FLoad: TButton;
    FPreview: TCheckBox;
    FTimer: TTimer;
    procedure BuildRows;
    function RowValue(I: Integer): Single;
    procedure SetRowValue(I: Integer; V: Single);
    procedure Changed;
    procedure TrackChange(Sender: TObject);
    procedure SpinChange(Sender: TObject);
    procedure SelChange(Sender: TObject);
    procedure CheckChange(Sender: TObject);
    procedure ColorClick(Sender: TObject);
    procedure LoadClick(Sender: TObject);
    procedure PreviewChange(Sender: TObject);
    procedure ResetClick(Sender: TObject);
    procedure TimerTick(Sender: TObject);
    procedure ShowInfo;
  public
    constructor CreateFor(const P: TAdjustParams; ALive: TMorePreviewProc);
    property Params: TAdjustParams read FP;
  end;

function IsMoreAdjustment(K: TAdjustKind): Boolean;
var
  MK: TMoreKind;
begin
  Result := AdjustMoreKindOf(K, MK);
end;

constructor TMoreDlg.CreateFor(const P: TAdjustParams; ALive: TMorePreviewProc);
var
  I: Integer;
  Y: Single;
  B: TButton;
begin
  inherited CreateDlg(AdjustParamsCaption(P) + ' (adjustment layer)', 480, 380);
  FP := AdjustParamsCopy(P);
  FLive := ALive;
  Y := 14;
  AddLabel('Colors:', 16, Y + 1, 110).Visible := FP.Kind = akSelectiveColor;
  FSel := AddCombo(130, Y, 220, SelRanges, 0);
  FSel.Visible := FP.Kind = akSelectiveColor;
  FSel.OnChange := SelChange;
  if FP.Kind = akSelectiveColor then Y := 52;
  for I := 0 to MaxRows - 1 do
  begin
    FLbl[I] := AddLabel('', 16, Y + 1, 110);
    FTrack[I] := AddTrack(130, Y, 220, 0, 100, 0);
    FTrack[I].Tag := I;
    FTrack[I].OnChange := TrackChange;
    FSpin[I] := AddSpin(362, Y, 90, 0, 100, 0);
    FSpin[I].Tag := I;
    FSpin[I].OnChange := SpinChange;
    Y := Y + 34;
  end;
  FCheck := AddCheck('', 130, Y, False, 120);
  FCheck.OnChange := CheckChange;
  FColor := TRectangle.Create(Self);
  FColor.Parent := Self;
  FColor.SetBounds(262, Y, 60, 24);
  FColor.HitTest := True;
  FColor.Cursor := crHandPoint;
  FColor.OnClick := ColorClick;
  FInfo := AddLabel('', 16, 18, 440);
  FInfo.WordWrap := True;
  FInfo.Height := 60;
  FLoad := AddButton('Load 3D LUT...', 16, 86, 140);
  FLoad.OnClick := LoadClick;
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

procedure TMoreDlg.BuildRows;
var
  I: Integer;
  Lo, Hi: Single;
begin
  FUpdating := True;
  try
    case FP.Kind of
      akBlackWhite: FRows := 6;
      akSelectiveColor: FRows := 4;
      akVibrance: FRows := 2;
    else
      FRows := 0;
    end;
    for I := 0 to MaxRows - 1 do
    begin
      FLbl[I].Visible := I < FRows;
      FTrack[I].Visible := I < FRows;
      FSpin[I].Visible := I < FRows;
      if I >= FRows then Continue;
      Lo := -100;
      Hi := 100;
      case FP.Kind of
        akBlackWhite:
          begin
            FLbl[I].Text := BWNames[I];
            Lo := -200;
            Hi := 300;
          end;
        akSelectiveColor: FLbl[I].Text := SelInks[I];
        akVibrance:
          if I = 0 then FLbl[I].Text := 'Vibrance:' else FLbl[I].Text := 'Saturation:';
      end;
      FTrack[I].Min := Lo;
      FTrack[I].Max := Hi;
      FSpin[I].Min := Lo;
      FSpin[I].Max := Hi;
      FTrack[I].Value := RowValue(I);
      FSpin[I].Value := RowValue(I);
    end;
    FCheck.Visible := FP.Kind in [akBlackWhite, akSelectiveColor];
    case FP.Kind of
      akBlackWhite:
        begin
          FCheck.Text := 'Tint';
          FCheck.IsChecked := FP.More.BWTint;
        end;
      akSelectiveColor:
        begin
          FCheck.Text := 'Absolute';
          FCheck.IsChecked := FP.More.SelAbsolute;
        end;
    end;
    FColor.Visible := FP.Kind = akBlackWhite;
    FColor.Fill.Color := PixelToAlphaColor(FP.More.BWTintColor);
    if FP.More.BWTint then FColor.Opacity := 1 else FColor.Opacity := 0.4;
    FInfo.Visible := FP.Kind = akColorLookup;
    FLoad.Visible := FP.Kind = akColorLookup;
    ShowInfo;
  finally
    FUpdating := False;
  end;
end;

procedure TMoreDlg.ShowInfo;
var
  S: string;
begin
  if FP.Kind <> akColorLookup then Exit;
  if FP.More.LutName <> '' then S := 'Table: ' + FP.More.LutName else S := 'Table: (none)';
  if FP.More.LutFormat <> '' then S := S + '  (' + FP.More.LutFormat + ')';
  MoreCompileLut(FP.More);
  if not FP.More.LutOk then
    S := S + #13#10 + 'No colour table loaded: the layer changes nothing. Load a .cube or .3dl file.'
  else
    S := S + #13#10 + Format('%d x %d x %d grid', [FP.More.LGrid[0], FP.More.LGrid[1], FP.More.LGrid[2]]);
  FInfo.Text := S;
end;

function TMoreDlg.RowValue(I: Integer): Single;
begin
  Result := 0;
  case FP.Kind of
    akBlackWhite: Result := FP.More.BW[I];
    akSelectiveColor: Result := FP.More.Sel[Max(0, FSel.ItemIndex)][I];
    akVibrance:
      if I = 0 then Result := FP.More.Vibrance else Result := FP.More.VibSaturation;
  end;
end;

procedure TMoreDlg.SetRowValue(I: Integer; V: Single);
var
  N: Integer;
begin
  N := Round(V);
  case FP.Kind of
    akBlackWhite: FP.More.BW[I] := EnsureRange(N, -200, 300);
    akSelectiveColor: FP.More.Sel[Max(0, FSel.ItemIndex)][I] := EnsureRange(N, -100, 100);
    akVibrance:
      if I = 0 then FP.More.Vibrance := EnsureRange(N, -100, 100)
      else FP.More.VibSaturation := EnsureRange(N, -100, 100);
  end;
end;

procedure TMoreDlg.Changed;
begin
  FTimer.Enabled := False;
  FTimer.Enabled := True;
end;

procedure TMoreDlg.TimerTick(Sender: TObject);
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

procedure TMoreDlg.TrackChange(Sender: TObject);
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

procedure TMoreDlg.SpinChange(Sender: TObject);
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

procedure TMoreDlg.SelChange(Sender: TObject);
begin
  if FUpdating then Exit;
  BuildRows;
end;

procedure TMoreDlg.CheckChange(Sender: TObject);
begin
  if FUpdating then Exit;
  case FP.Kind of
    akBlackWhite: FP.More.BWTint := FCheck.IsChecked;
    akSelectiveColor: FP.More.SelAbsolute := FCheck.IsChecked;
  end;
  BuildRows;
  Changed;
end;

procedure TMoreDlg.ColorClick(Sender: TObject);
var
  C: TPixel;
begin
  C := FP.More.BWTintColor;
  if not DlgPickColor(C, 'Tint Colour') then Exit;
  FP.More.BWTintColor := C;
  FP.More.BWTint := True;
  BuildRows;
  Changed;
end;

procedure TMoreDlg.LoadClick(Sender: TObject);
var
  D: TOpenDialog;
  F: TFileStream;
  B: TBytes;
  M: TAdjustMore;
begin
  D := TOpenDialog.Create(nil);
  try
    D.Filter := '3D LUT (*.cube;*.3dl)|*.cube;*.3dl|All files (*.*)|*.*';
    if not D.Execute then Exit;
    F := TFileStream.Create(D.FileName, fmOpenRead or fmShareDenyWrite);
    try
      SetLength(B, F.Size);
      if Length(B) > 0 then F.ReadBuffer(B[0], Length(B));
    finally
      F.Free;
    end;
    M := FP.More;
    if not MoreLoadLutFile(M, B, D.FileName) then
    begin
      FInfo.Text := 'Could not read a colour table from ' + ExtractFileName(D.FileName) +
        ' (3D .cube and .3dl files are supported)';
      Exit;
    end;
    FP.More := M;
    BuildRows;
    Changed;
  finally
    D.Free;
  end;
end;

procedure TMoreDlg.PreviewChange(Sender: TObject);
begin
  Changed;
end;

procedure TMoreDlg.ResetClick(Sender: TObject);
var
  M: TAdjustMore;
begin
  M := FP.More;
  FP := AdjustDefaults(FP.Kind);
  if FP.Kind = akColorLookup then FP.More := M; (* keeps the table *)
  BuildRows;
  Changed;
end;

function EditMoreAdjustment(var P: TAdjustParams; Live: TMorePreviewProc): Boolean;
var
  Dlg: TMoreDlg;
begin
  Dlg := TMoreDlg.CreateFor(P, Live);
  try
    Result := Dlg.Execute;
    Dlg.FTimer.Enabled := False;
    if Result then P := Dlg.Params;
  finally
    Dlg.Free;
  end;
end;

end.
