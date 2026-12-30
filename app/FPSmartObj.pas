unit FPSmartObj;

(*
  FMXPaint - Object > Smart Object: Convert to Smart Object, Smart
  Filters..., filter mask from the selection, Convert to Pixels.

  Every change runs as a macro command (ImgSmartObj registers them)
  through Host.RunCommand, so it is one undo step and is recorded. The
  Smart Filters dialog applies list changes (add, show / hide, move,
  delete, all on / off) at once; settings edits show live on the canvas
  and are committed as one 'object.smart-filter-params' step when another
  filter is picked, a list change is made or the dialog closes.
*)

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  System.TypInfo,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.StdCtrls, FMX.ListBox,
  FMX.Layouts, FMX.SpinBox, FMX.EditBox, FMX.Dialogs,
  ImgCore, ImgMacro, ImgSmartObj, FPPlugins, FPDialogs,
  FPTools, (* smartplus: the painting tools' prompt for smart objects *)
  ImgSmartFx2, (* smartfx2: why a filter is kept *)
  FPLiquify; (* smartui: the Liquify editor *)

(* the dialog for the active smart object *)
procedure ShowSmartFilters(Host: TFPHost);

implementation

const
  RowCount = 14; (* smartfx2: up to fourteen settings (ImgSmartFx.SmartFxMaxParams) *)
  RowStep = 26;

type
  TSmartDlg = class(TFPDialog)
  private
    FHost: TFPHost;
    FInfo: TLabel;
    FList: TListBox;
    FAddCombo: TComboBox;
    FAllOn: TCheckBox;
    FLbl: array[0..RowCount - 1] of TLabel;
    FTrack: array[0..RowCount - 1] of TTrackBar;
    FSpin: array[0..RowCount - 1] of TSpinBox;
    FOpacity: TSpinBox;
    FBlend: TComboBox;
    FBlendModes: array of TBlendMode;
    FUpdating: Boolean;
    (* settings edited but not committed yet *)
    FPending: Boolean;
    FPendIndex: Integer;
    FPendOld: TSmartFilter;
    function Smart: TSmartObject;
    procedure Run(const Id: string; P: TMacroParams; const UndoName: string);
    procedure Commit;
    procedure FillList(Select: Integer);
    procedure ShowSettings;
    procedure EditChanged;
    procedure ListChange(Sender: TObject);
    procedure AddClick(Sender: TObject);
    procedure ToggleClick(Sender: TObject);
    procedure UpClick(Sender: TObject);
    procedure DownClick(Sender: TObject);
    procedure DeleteClick(Sender: TObject);
    procedure AllOnChange(Sender: TObject);
    procedure TrackChange(Sender: TObject);
    procedure SpinChange(Sender: TObject);
    procedure OpacityChange(Sender: TObject);
    procedure BlendChange(Sender: TObject);
    procedure EditMeshClick(Sender: TObject); (* smartui *)
  public
    constructor CreateFor(AHost: TFPHost);
  end;

function ActiveSmartObject(Host: TFPHost): TSmartObject;
var
  D: TImgDocument;
begin
  Result := nil;
  D := Host.Doc;
  if (D = nil) or (D.ActiveIndex < 0) or (D.ActiveIndex >= D.Count) then Exit;
  if D[D.ActiveIndex] is TSmartObject then Result := TSmartObject(D[D.ActiveIndex]);
end;

constructor TSmartDlg.CreateFor(AHost: TFPHost);
var
  I: Integer;
  Y: Single;
  B: TButton;
  M: TBlendMode;
begin
  inherited CreateDlg('Smart Filters', 600, 374 + RowCount * RowStep);
  FHost := AHost;
  FInfo := AddLabel('', 16, 8, 568);
  FInfo.WordWrap := True;
  FInfo.Height := 40;
  AddLabel('Filters, applied from the top down:', 16, 50, 300);
  FList := TListBox.Create(Self);
  FList.Parent := Self;
  FList.SetBounds(16, 74, 360, 170);
  FList.OnChange := ListChange;
  B := AddButton('Show / Hide', 392, 74, 190);
  B.OnClick := ToggleClick;
  B := AddButton('Move Up', 392, 108, 190);
  B.OnClick := UpClick;
  B := AddButton('Move Down', 392, 142, 190);
  B.OnClick := DownClick;
  B := AddButton('Delete', 392, 176, 190);
  B.OnClick := DeleteClick;
  FAllOn := AddCheck('Smart filters on', 392, 214, True, 190);
  FAllOn.OnChange := AllOnChange;
  AddLabel('Add:', 16, 257, 40);
  FAddCombo := AddCombo(60, 254, 230, [], 0);
  for I := 0 to SmartFilterChoiceCount - 1 do FAddCombo.Items.Add(SmartFilterChoice(I));
  FAddCombo.ItemIndex := 0;
  B := AddButton('Add Filter', 300, 252, 110);
  B.OnClick := AddClick;
  B := AddButton('Edit Mesh...', 420, 252, 110); (* smartui: the Liquify editor *)
  B.OnClick := EditMeshClick;
  Y := 296;
  for I := 0 to RowCount - 1 do
  begin
    FLbl[I] := AddLabel('', 16, Y + 1, 140);
    FTrack[I] := AddTrack(160, Y, 280, 0, 100, 0);
    FTrack[I].Tag := I;
    FTrack[I].OnChange := TrackChange;
    FSpin[I] := AddSpin(452, Y, 110, 0, 100, 0);
    try
      SetEnumProp(FSpin[I], 'ValueType', 'Float');
    except
      on E: Exception do ;
    end;
    FSpin[I].DecimalDigits := 2;
    FSpin[I].Tag := I;
    FSpin[I].OnChange := SpinChange;
    Y := Y + RowStep;
  end;
  AddLabel('Opacity %:', 16, Y + 1, 140);
  FOpacity := AddSpin(160, Y, 90, 0, 100, 100);
  FOpacity.OnChange := OpacityChange;
  AddLabel('Mode:', 270, Y + 1, 50);
  FBlend := AddCombo(320, Y, 242, [], 0);
  for M := Low(TBlendMode) to High(TBlendMode) do
    if (M <> bmPassThrough) and (M <> bmDissolve) then
    begin
      FBlend.Items.Add(BlendModeName(M));
      SetLength(FBlendModes, Length(FBlendModes) + 1);
      FBlendModes[High(FBlendModes)] := M;
    end;
  FBlend.OnChange := BlendChange;
  FOkBtn := AddButton('Close', ClientWidth - 101, ClientHeight - 40, 85, mrOk);
  FOkBtn.Default := True;
  FillList(0);
end;

function TSmartDlg.Smart: TSmartObject;
begin
  Result := ActiveSmartObject(FHost);
end;

procedure TSmartDlg.Run(const Id: string; P: TMacroParams; const UndoName: string);
begin
  try
    FHost.RunCommand(Id, P, UndoName);
  except
    on E: Exception do FHost.SetStatus(E.Message);
  end;
end;

procedure TSmartDlg.Commit;
var
  S: TSmartObject;
  P: TMacroParams;
  F: TSmartFilter;
  I: Integer;
begin
  if not FPending then Exit;
  FPending := False;
  S := Smart;
  if (S = nil) or (FPendIndex >= Length(S.Filters)) then Exit;
  F := S.Filters[FPendIndex];
  (* back to the values from before, then the change as one step *)
  S.Filters[FPendIndex] := FPendOld;
  S.Render;
  P := TMacroParams.Create;
  try
    P.SetInt('index', FPendIndex);
    for I := 0 to Min(RowCount, SmartFilterParamCount(F)) - 1 do
      P.SetFloat('p' + IntToStr(I), SmartFilterValue(F, I));
    P.SetInt('opacity', F.Opacity);
    P.SetStr('blend', BlendModeName(F.Blend));
    Run('object.smart-filter-params', P, 'Smart Filter Settings');
  finally
    P.Free;
  end;
end;

procedure TSmartDlg.FillList(Select: Integer);
var
  S: TSmartObject;
  I: Integer;
  T: string;
begin
  S := Smart;
  FUpdating := True;
  try
    FList.Clear;
    if S = nil then
    begin
      FInfo.Text := 'The active object is not a smart object.';
      Exit;
    end;
    for I := 0 to High(S.Filters) do
    begin
      if S.Filters[I].Enabled then T := '[on]  ' else T := '[off] ';
      T := T + S.Filters[I].Name;
      if S.Filters[I].FilterName = '' then T := T + '  (Photoshop only, not drawn here)'
      else T := T + Format('  (%d%%, %s)', [Round(S.Filters[I].Opacity * 100 / 255),
        BlendModeName(S.Filters[I].Blend)]);
      FList.Items.Add(T);
    end;
    if FList.Count > 0 then FList.ItemIndex := EnsureRange(Select, 0, FList.Count - 1);
    FAllOn.IsChecked := S.FiltersEnabled;
    if not S.CanRender then
      FInfo.Text := 'This smart object cannot be redrawn here (' + S.NoRenderWhy +
        '); its pixels stay as they are.'
    else if not S.Live then
      FInfo.Text := 'Showing the pixels the file was saved with; any change redraws the object from its ' +
        'embedded file (' + S.Source.FileName + ').'
    else
      FInfo.Text := 'Embedded file: ' + S.Source.FileName + Format('  (%d x %d)',
        [S.Source.Picture.Width, S.Source.Picture.Height]);
  finally
    FUpdating := False;
  end;
  ShowSettings;
end;

procedure TSmartDlg.ShowSettings;
var
  S: TSmartObject;
  Why: string; (* smartfx2 *)
  I, K, N: Integer;
  F: TSmartFilter;
  Lo, Hi: Single;
begin
  S := Smart;
  K := FList.ItemIndex;
  FUpdating := True;
  try
    if (S = nil) or (K < 0) or (K >= Length(S.Filters)) then
    begin
      for I := 0 to RowCount - 1 do
      begin
        FLbl[I].Visible := False;
        FTrack[I].Visible := False;
        FSpin[I].Visible := False;
      end;
      FOpacity.Enabled := False;
      FBlend.Enabled := False;
      Exit;
    end;
    F := S.Filters[K];
    N := SmartFilterParamCount(F);
    (* ---- smartfx2: what the selected filter is ---- *)
    Why := SmartFx2KeptWhy(F.PsClass, F.PsDesc);
    if (F.FilterName = '') and (Why <> '') then
      FInfo.Text := F.Name + ' is not drawn here: ' + Why + '. Photoshop''s pixels stay.'
    else if (F.FilterName = 'PS:Camera Raw Filter') or (F.FilterName = 'PS:Lens Correction') or
      (F.FilterName = 'PS:Liquify') then
      FInfo.Text := F.Name + ': an approximation of Photoshop''s filter (Adobe''s formulas are not ' +
        'published). Settings without a slider are kept from the file.';
    (* ---- end smartfx2 ---- *)
    for I := 0 to RowCount - 1 do
    begin
      FLbl[I].Visible := I < N;
      FTrack[I].Visible := I < N;
      FSpin[I].Visible := I < N;
      if I >= N then Continue;
      SmartFilterParamRange(F, I, Lo, Hi);
      FLbl[I].Text := SmartFilterParamName(F, I) + ':';
      FTrack[I].Min := Lo;
      FTrack[I].Max := Hi;
      FSpin[I].Min := Lo;
      FSpin[I].Max := Hi;
      FTrack[I].Value := SmartFilterValue(F, I);
      FSpin[I].Value := SmartFilterValue(F, I);
    end;
    FOpacity.Enabled := F.FilterName <> '';
    FBlend.Enabled := F.FilterName <> '';
    FOpacity.Value := Round(F.Opacity * 100 / 255);
    for I := 0 to High(FBlendModes) do
      if FBlendModes[I] = F.Blend then FBlend.ItemIndex := I;
  finally
    FUpdating := False;
  end;
end;

(* a settings control changed: preview on the canvas, commit later *)
procedure TSmartDlg.EditChanged;
var
  S: TSmartObject;
  K, I: Integer;
begin
  S := Smart;
  K := FList.ItemIndex;
  if (S = nil) or (K < 0) or (K >= Length(S.Filters)) then Exit;
  if not FPending then
  begin
    FPending := True;
    FPendIndex := K;
    FPendOld := S.Filters[K];
  end;
  for I := 0 to RowCount - 1 do
    if FSpin[I].Visible then SmartFilterSetValue(S.Filters[K], I, FSpin[I].Value);
  S.Filters[K].Opacity := EnsureRange(Round(FOpacity.Value * 2.55), 0, 255);
  if FBlend.ItemIndex >= 0 then S.Filters[K].Blend := FBlendModes[FBlend.ItemIndex];
  if S.Render then
  begin
    FHost.Doc.Changed;
    FHost.RefreshView;
  end;
end;

procedure TSmartDlg.ListChange(Sender: TObject);
var
  K: Integer;
begin
  if FUpdating then Exit;
  K := FList.ItemIndex;
  if FPending then
  begin
    Commit;
    FillList(K);
  end
  else
    ShowSettings;
end;

procedure TSmartDlg.AddClick(Sender: TObject);
var
  P: TMacroParams;
  S: TSmartObject;
begin
  Commit;
  (* ---- smartui: Liquify is added from its editor, with its mesh ---- *)
  if (FAddCombo.ItemIndex >= 0) and SameText(FAddCombo.Items[FAddCombo.ItemIndex], 'Liquify') then
  begin
    ShowLiquifySmart(FHost, -1);
    S := Smart;
    if S <> nil then FillList(High(S.Filters)) else FillList(0);
    Exit;
  end;
  (* ---- end smartui ---- *)
  P := TMacroParams.Create;
  try
    if FAddCombo.ItemIndex < 0 then Exit;
    P.SetStr('filter', FAddCombo.Items[FAddCombo.ItemIndex]);
    Run('object.smart-filter-add', P, 'Add Smart Filter');
  finally
    P.Free;
  end;
  S := Smart;
  if S <> nil then FillList(High(S.Filters)) else FillList(0);
end;

procedure TSmartDlg.ToggleClick(Sender: TObject);
var
  P: TMacroParams;
  K: Integer;
begin
  Commit;
  K := FList.ItemIndex;
  if K < 0 then Exit;
  P := TMacroParams.Create;
  try
    P.SetInt('index', K);
    Run('object.smart-filter-toggle', P, 'Show / Hide Smart Filter');
  finally
    P.Free;
  end;
  FillList(K);
end;

procedure TSmartDlg.UpClick(Sender: TObject);
var
  P: TMacroParams;
  K: Integer;
begin
  Commit;
  K := FList.ItemIndex;
  if K <= 0 then Exit;
  P := TMacroParams.Create;
  try
    P.SetInt('index', K);
    P.SetInt('to', K - 1);
    Run('object.smart-filter-move', P, 'Move Smart Filter');
  finally
    P.Free;
  end;
  FillList(K - 1);
end;

procedure TSmartDlg.DownClick(Sender: TObject);
var
  P: TMacroParams;
  K: Integer;
begin
  Commit;
  K := FList.ItemIndex;
  if (K < 0) or (K >= FList.Count - 1) then Exit;
  P := TMacroParams.Create;
  try
    P.SetInt('index', K);
    P.SetInt('to', K + 1);
    Run('object.smart-filter-move', P, 'Move Smart Filter');
  finally
    P.Free;
  end;
  FillList(K + 1);
end;

procedure TSmartDlg.DeleteClick(Sender: TObject);
var
  P: TMacroParams;
  K: Integer;
begin
  Commit;
  K := FList.ItemIndex;
  if K < 0 then Exit;
  P := TMacroParams.Create;
  try
    P.SetInt('index', K);
    Run('object.smart-filter-delete', P, 'Delete Smart Filter');
  finally
    P.Free;
  end;
  FillList(K);
end;

procedure TSmartDlg.AllOnChange(Sender: TObject);
var
  P: TMacroParams;
begin
  if FUpdating then Exit;
  Commit;
  P := TMacroParams.Create;
  try
    P.SetBool('enabled', FAllOn.IsChecked);
    Run('object.smart-filters-enable', P, 'Enable Smart Filters');
  finally
    P.Free;
  end;
  FillList(FList.ItemIndex);
end;

procedure TSmartDlg.TrackChange(Sender: TObject);
var
  I: Integer;
begin
  if FUpdating then Exit;
  I := TTrackBar(Sender).Tag;
  FUpdating := True;
  try
    FSpin[I].Value := TTrackBar(Sender).Value;
  finally
    FUpdating := False;
  end;
  EditChanged;
end;

procedure TSmartDlg.SpinChange(Sender: TObject);
var
  I: Integer;
begin
  if FUpdating then Exit;
  I := TSpinBox(Sender).Tag;
  FUpdating := True;
  try
    FTrack[I].Value := TSpinBox(Sender).Value;
  finally
    FUpdating := False;
  end;
  EditChanged;
end;

procedure TSmartDlg.OpacityChange(Sender: TObject);
begin
  if FUpdating then Exit;
  EditChanged;
end;

procedure TSmartDlg.BlendChange(Sender: TObject);
begin
  if FUpdating then Exit;
  EditChanged;
end;

(* ---- smartui: the selected Liquify filter in the Liquify editor ---- *)
procedure TSmartDlg.EditMeshClick(Sender: TObject);
var
  S: TSmartObject;
  K: Integer;
begin
  Commit;
  S := Smart;
  K := FList.ItemIndex;
  if (S = nil) or (K < 0) or (K >= Length(S.Filters)) or (S.Filters[K].FilterName <> 'PS:Liquify') then
  begin
    FHost.SetStatus('Edit Mesh: pick a Liquify filter in the list');
    Exit;
  end;
  ShowLiquifySmart(FHost, K);
  FillList(K);
end;
(* ---- end smartui ---- *)

procedure ShowSmartFilters(Host: TFPHost);
var
  D: TSmartDlg;
begin
  if ActiveSmartObject(Host) = nil then
  begin
    Host.SetStatus('The active object is not a smart object (Object > Smart Object > Convert to Smart Object)');
    Exit;
  end;
  D := TSmartDlg.CreateFor(Host);
  try
    D.Execute;
    D.Commit;
  finally
    D.Free;
  end;
  Host.DocChanged;
end;

(* ====================================================================== *)
(* commands                                                                *)
(* ====================================================================== *)

procedure RunPlain(Host: TFPHost; const Id, UndoName: string);
begin
  try
    Host.RunCommand(Id, nil, UndoName);
  except
    on E: Exception do Host.SetStatus(E.Message);
  end;
end;

procedure CmdToSmart(Host: TFPHost);
begin
  if Host.Doc = nil then Exit;
  if ActiveSmartObject(Host) <> nil then
  begin
    Host.SetStatus('The active object is a smart object already');
    Exit;
  end;
  RunPlain(Host, 'object.to-smart', 'Convert to Smart Object');
end;

procedure CmdFilters(Host: TFPHost);
begin
  if Host.Doc = nil then Exit;
  ShowSmartFilters(Host);
end;

procedure CmdToPixels(Host: TFPHost);
begin
  if Host.Doc = nil then Exit;
  RunPlain(Host, 'object.smart-to-pixels', 'Convert to Pixels');
end;

procedure CmdMaskFromSel(Host: TFPHost);
begin
  if Host.Doc = nil then Exit;
  RunPlain(Host, 'object.smart-filter-mask-from-selection', 'Smart Filter Mask from Selection');
end;

procedure CmdMaskDelete(Host: TFPHost);
begin
  if Host.Doc = nil then Exit;
  RunPlain(Host, 'object.smart-filter-mask-delete', 'Delete Smart Filter Mask');
end;

(* ---- smartplus: painting on a smart object ----
   Policy: painting tools refuse a smart object, because every re-render
   (a filter change, a move of a corner, opening the PSD again) redraws it
   from the embedded file and would drop the paint. The prompt offers
   Convert to Pixels (object.smart-to-pixels) or a new empty object right
   above it (object.new), which keeps the smart object live. *)

const
  mrRasterize = 101;
  mrNewLayer = 102;

type
  TPaintPromptDlg = class(TFPDialog)
  public
    constructor CreatePrompt(const Msg: string);
  end;

constructor TPaintPromptDlg.CreatePrompt(const Msg: string);
var
  L: TLabel;
  B: TButton;
begin
  inherited CreateDlg('Smart Object', 470, 170);
  L := AddLabel(Msg, 16, 12, 438);
  L.WordWrap := True;
  L.Height := 72;
  B := AddButton('Convert to Pixels', 16, 120, 150, mrRasterize);
  B.Default := True;
  AddButton('Paint on New Layer Above', 176, 120, 190, mrNewLayer);
  B := AddButton('Cancel', 376, 120, 78, mrCancel);
  B.Cancel := True;
end;

var
  PaintPromptOpen: Boolean = False;

procedure ShowPaintPrompt(const Msg: string);
var
  D: TPaintPromptDlg;
  R: TModalResult;
  Host: TFPHost;
begin
  Host := FirstHost;
  if (Host = nil) or (Host.Doc = nil) or PaintPromptOpen then Exit;
  PaintPromptOpen := True;
  try
    D := TPaintPromptDlg.CreatePrompt(Msg);
    try
      R := D.ShowModal;
    finally
      D.Free;
    end;
    if Host.Doc = nil then Exit;
    if R = mrRasterize then RunPlain(Host, 'object.smart-to-pixels', 'Convert to Pixels')
    else if R = mrNewLayer then RunPlain(Host, 'object.new', 'New Object');
    Host.DocChanged;
  finally
    PaintPromptOpen := False;
  end;
end;

procedure PaintRefused(const Msg: string);
var
  M: string;
begin
  M := Msg;
  (* after the mouse event that asked *)
  TThread.ForceQueue(nil,
    procedure
    begin
      ShowPaintPrompt(M);
    end);
end;

(* ---- end smartplus ---- *)

initialization
  SmartPaintRefusedHook := PaintRefused; (* smartplus *)
  RegisterCommand('Object', 'Smart Object', 'Convert to Smart Object', 0, fnDoc, CmdToSmart);
  RegisterCommand('Object', 'Smart Object', 'Smart Filters...', 0, fnDoc, CmdFilters);
  RegisterCommand('Object', 'Smart Object', 'Filter Mask from Selection', 0, fnSelection, CmdMaskFromSel);
  RegisterCommand('Object', 'Smart Object', 'Delete Filter Mask', 0, fnDoc, CmdMaskDelete);
  RegisterCommand('Object', 'Smart Object', 'Convert to Pixels', 0, fnDoc, CmdToPixels);

end.
