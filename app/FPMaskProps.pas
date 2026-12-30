unit FPMaskProps;

(*
  FMXPaint - Object > Layer Mask > Mask Properties... (maskfeather).

  Density (0..100 %) and Feather (0..1000 px) of the active object's
  raster layer mask, with sliders and number boxes and a live preview on
  the document: while the dialog is open the mask's settings change and
  the view is re-rendered (ImgMaskFx builds the effective mask); OK puts
  the settings from before back and runs the object.mask-set command
  (ImgMaskCmd) through the host with density= and feather=, so the change
  is one undo step, is recorded into a macro being recorded and can be
  replayed or batched. Cancel puts them back.

  The parameters travel in a plain record (TMaskProps), apart from the
  dialog.

  ---- shapemask ---- an adjustment layer's mask (its own raster) has the
  same two settings (TAdjustmentObject.MaskDensity / MaskFeather).
*)

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  System.TypInfo,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.StdCtrls, FMX.SpinBox, FMX.EditBox,
  ImgCore, ImgMacro, ImgMaskFx, ImgMaskCmd, FPPlugins, FPDialogs,
  ImgAdjust; (* shapemask: adjustment layers' masks *)

type
  (* the command's parameters *)
  TMaskProps = record
    Density: Double;  (* percent, 0..100 *)
    Feather: Double;  (* pixels, 0..1000 *)
  end;

(* the settings of a mask as the record *)
function MaskPropsOf(M: TLayerMask): TMaskProps;
(* runs object.mask-set with the record on the active object *)
function MaskPropsApply(Host: TFPHost; const P: TMaskProps): Boolean;
(* the dialog for the active object's layer mask; False when there is
   none or it is cancelled *)
function MaskPropertiesDialog(Host: TFPHost): Boolean;

implementation

function MaskPropsOf(M: TLayerMask): TMaskProps;
begin
  Result.Density := DensityPercent(M.Density);
  Result.Feather := M.Feather;
end;

function MaskPropsApply(Host: TFPHost; const P: TMaskProps): Boolean;
var
  MP: TMacroParams;
begin
  Result := False;
  if Host.Doc = nil then Exit;
  MP := TMacroParams.Create;
  try
    MP.SetFloat('density', RoundTo(P.Density, -2));
    MP.SetFloat('feather', RoundTo(P.Feather, -2));
    Result := Host.RunCommand(MaskSetId, MP, 'Mask Properties');
  finally
    MP.Free;
  end;
end;

(* ====================================================================== *)
(* the dialog                                                              *)
(* ====================================================================== *)

type
  TMaskPropsDlg = class(TFPDialog)
  private
    FHost: TFPHost;
    FMask: TLayerMask;
    FAdj: TAdjustmentObject; (* shapemask: or an adjustment layer's mask *)
    FBase: TMaskProps;
    FP: TMaskProps;
    FUpdating: Boolean;
    FDensTrack, FFeaTrack: TTrackBar;
    FDensSpin, FFeaSpin: TSpinBox;
    FPreview: TCheckBox;
    FInfo: TLabel;
    FTimer: TTimer;
    procedure Changed;
    procedure Show(const P: TMaskProps);
    procedure TrackChange(Sender: TObject);
    procedure SpinChange(Sender: TObject);
    procedure PreviewChange(Sender: TObject);
    procedure ResetClick(Sender: TObject);
    procedure TimerTick(Sender: TObject);
    procedure LoadControls;
  public
    constructor CreateFor(AHost: TFPHost; AMask: TLayerMask; AAdj: TAdjustmentObject);
    property Params: TMaskProps read FP;
  end;

function FloatSpin(S: TSpinBox; Digits: Integer): TSpinBox;
begin
  (* set by name: the enum type's unit differs between Delphi versions *)
  try
    SetEnumProp(S, 'ValueType', 'Float');
  except
    on E: Exception do ;
  end;
  S.DecimalDigits := Digits;
  if Digits > 0 then S.Increment := 0.1 else S.Increment := 1;
  Result := S;
end;

constructor TMaskPropsDlg.CreateFor(AHost: TFPHost; AMask: TLayerMask; AAdj: TAdjustmentObject);
var
  B: TButton;
begin
  inherited CreateDlg('Mask Properties', 470, 200);
  FHost := AHost;
  FMask := AMask;
  FAdj := AAdj;
  if AAdj <> nil then
  begin
    FBase.Density := DensityPercent(AAdj.MaskDensity);
    FBase.Feather := AAdj.MaskFeather;
  end
  else
    FBase := MaskPropsOf(AMask);
  FP := FBase;
  AddLabel('Density (%):', 16, 19, 110);
  FDensTrack := AddTrack(130, 18, 220, 0, 100, 100);
  FDensTrack.OnChange := TrackChange;
  FDensSpin := FloatSpin(AddSpin(362, 16, 90, 0, 100, 100), 1);
  FDensSpin.OnChange := SpinChange;
  AddLabel('Feather (px):', 16, 57, 110);
  (* the slider runs to 250 px; the number box takes up to 1000 *)
  FFeaTrack := AddTrack(130, 56, 220, 0, 250, 0);
  FFeaTrack.OnChange := TrackChange;
  FFeaSpin := FloatSpin(AddSpin(362, 54, 90, 0, MaxMaskFeather, 0), 1);
  FFeaSpin.OnChange := SpinChange;
  FInfo := AddLabel('Density lets the hidden part show through; feather softens the edges.',
    16, 94, 440);
  FPreview := AddCheck('Preview', 16, ClientHeight - 36, True, 90);
  FPreview.OnChange := PreviewChange;
  B := AddButton('Reset', 110, ClientHeight - 40, 80);
  B.OnClick := ResetClick;
  AddOkCancel;
  FTimer := TTimer.Create(Self);
  FTimer.Interval := 40;
  FTimer.Enabled := False;
  FTimer.OnTimer := TimerTick;
  LoadControls;
end;

procedure TMaskPropsDlg.LoadControls;
begin
  FUpdating := True;
  try
    FDensTrack.Value := FP.Density;
    FDensSpin.Value := FP.Density;
    FFeaTrack.Value := Min(FP.Feather, FFeaTrack.Max);
    FFeaSpin.Value := FP.Feather;
  finally
    FUpdating := False;
  end;
end;

procedure TMaskPropsDlg.Show(const P: TMaskProps);
begin
  if FAdj <> nil then
  begin
    FAdj.MaskDensity := DensityFromPercent(P.Density);
    FAdj.MaskFeather := EnsureRange(P.Feather, 0, MaxMaskFeather);
  end
  else
  begin
    FMask.Density := DensityFromPercent(P.Density);
    FMask.Feather := EnsureRange(P.Feather, 0, MaxMaskFeather);
  end;
  (* what adjustment layers above have kept of the picture below *)
  FHost.Doc.InvalidateAdjustCaches;
  FHost.RefreshView;
end;

procedure TMaskPropsDlg.Changed;
begin
  FTimer.Enabled := False;
  FTimer.Enabled := True;
end;

procedure TMaskPropsDlg.TimerTick(Sender: TObject);
begin
  FTimer.Enabled := False;
  if FPreview.IsChecked then Show(FP) else Show(FBase);
end;

procedure TMaskPropsDlg.TrackChange(Sender: TObject);
begin
  if FUpdating then Exit;
  if Sender = FDensTrack then FP.Density := FDensTrack.Value
  else FP.Feather := FFeaTrack.Value;
  FUpdating := True;
  try
    if Sender = FDensTrack then FDensSpin.Value := FP.Density
    else FFeaSpin.Value := FP.Feather;
  finally
    FUpdating := False;
  end;
  Changed;
end;

procedure TMaskPropsDlg.SpinChange(Sender: TObject);
begin
  if FUpdating then Exit;
  if Sender = FDensSpin then FP.Density := FDensSpin.Value
  else FP.Feather := FFeaSpin.Value;
  FUpdating := True;
  try
    if Sender = FDensSpin then FDensTrack.Value := FP.Density
    else FFeaTrack.Value := Min(FP.Feather, FFeaTrack.Max);
  finally
    FUpdating := False;
  end;
  Changed;
end;

procedure TMaskPropsDlg.PreviewChange(Sender: TObject);
begin
  Changed;
end;

procedure TMaskPropsDlg.ResetClick(Sender: TObject);
begin
  FP.Density := 100;
  FP.Feather := 0;
  LoadControls;
  Changed;
end;

function MaskPropertiesDialog(Host: TFPHost): Boolean;
var
  D: TImgDocument;
  O: TImgObject;
  M: TLayerMask;
  Dlg: TMaskPropsDlg;
  P: TMaskProps;
  OldD: Byte;
  OldF: Double;
  A: TAdjustmentObject; (* shapemask *)
begin
  Result := False;
  D := Host.Doc;
  if D = nil then Exit;
  O := D.ActiveLayer;
  (* ---- shapemask ---- an adjustment layer's own mask *)
  A := nil;
  if O is TAdjustmentObject then A := TAdjustmentObject(O);
  if (O = nil) or ((A = nil) and (O.IsAdjustment or (O.LayerMask = nil))) then
  begin
    Host.SetStatus('The active object has no layer mask (Object > Layer Mask > Reveal All adds one)');
    Exit;
  end;
  M := O.LayerMask;
  if A <> nil then
  begin
    OldD := A.MaskDensity;
    OldF := A.MaskFeather;
  end
  else
  begin
    OldD := M.Density;
    OldF := M.Feather;
  end;
  (* ---- end shapemask ---- *)
  Dlg := TMaskPropsDlg.CreateFor(Host, M, A);
  try
    Result := Dlg.Execute;
    Dlg.FTimer.Enabled := False;
    P := Dlg.Params;
  finally
    Dlg.Free;
    (* back to the settings from before; the command applies the result *)
    if A <> nil then
    begin
      A.MaskDensity := OldD;
      A.MaskFeather := OldF;
    end
    else
    begin
      M.Density := OldD;
      M.Feather := OldF;
    end;
    D.InvalidateAdjustCaches;
    Host.RefreshView;
  end;
  if not Result then Exit;
  if (DensityFromPercent(P.Density) = OldD) and (Abs(P.Feather - OldF) < 1e-9) then
  begin
    Result := False;
    Exit;
  end;
  Result := MaskPropsApply(Host, P);
end;

end.
