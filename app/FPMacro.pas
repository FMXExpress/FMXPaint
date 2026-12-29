unit FPMacro;

(*
  FMXPaint - macro recording and playback UI (Macro menu).

  The engine is ImgMacro. This unit adds
  - the Macro menu: Record..., Stop Recording, Play Current Macro,
    Play Macro..., Manage Macros...
  - the macro manager (list, rename, delete, import, export; edit steps:
    reorder, delete, toggle "show dialog" and "enabled", edit parameters)
  - a generic parameter editor built from a command's schema, used for
    "show dialog" steps of commands without a dialog of their own and in
    the manager
  - the effects gallery as the dialog of every effect.* command
  - helpers FPMain and FPBrowser use: MacroParams, MacroSaveRaster,
    MacroFolder, DlgPickMacro.

  Recording itself happens in the central command runner of the host
  (TMainForm.RunCmd / TFPHost.RunCommand), which appends every command it
  runs to ImgMacro.MacroRecorder while it is recording. Macros are kept as
  .fxmacro files in <settings>\Macros.
*)

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.StdCtrls, FMX.Edit,
  FMX.ListBox, FMX.Layouts, FMX.SpinBox, FMX.Colors, FMX.Objects, FMX.Dialogs,
  FMX.DialogService, FMX.EditBox,
  ImgCore, ImgFilters, ImgMacro, FPBridge, FPDialogs, FPPlugins;

(* a shared scratch parameter list filled from name/value pairs
   (['angle', '90']); valid until the next call, never freed by callers.
   For one-line RunCmd calls; RunCmd copies it before running. *)
function MacroParams(const NV: array of string): TMacroParams;
(* file.export / batch writer for formats ImgFile cannot write (FMX codecs) *)
function MacroSaveRaster(R: TRaster; const FileName: string; Quality: Integer): Boolean;
(* <settings>\Macros\ (created on demand) *)
function MacroFolder(Host: TFPHost): string;
(* lets the user choose a macro file (saved macros or a file on disk) *)
function DlgPickMacro(Host: TFPHost; var FileName: string): Boolean;
(* edits P with one control per parameter of Cmd; False on Cancel *)
function DlgMacroParams(Cmd: TMacroCommand; P: TMacroParams; const ACaption: string = ''): Boolean;

procedure CmdMacroRecord(Host: TFPHost);
procedure CmdMacroStop(Host: TFPHost);
procedure CmdMacroPlayCurrent(Host: TFPHost);
procedure CmdMacroPlayPick(Host: TFPHost);
procedure CmdMacroManage(Host: TFPHost);
(* plays a macro file on the active document as one undo step *)
function PlayMacroFile(Host: TFPHost; const FileName: string): Boolean;

implementation

var
  GScratch: TMacroParams;

(* ====================================================================== *)
(* helpers                                                                *)
(* ====================================================================== *)

function MacroParams(const NV: array of string): TMacroParams;
var
  I: Integer;
begin
  if GScratch = nil then GScratch := TMacroParams.Create;
  GScratch.Clear;
  I := 0;
  while I < High(NV) do
  begin
    GScratch.SetStr(NV[I], NV[I + 1]);
    Inc(I, 2);
  end;
  Result := GScratch;
end;

function MacroSaveRaster(R: TRaster; const FileName: string; Quality: Integer): Boolean;
begin
  Result := SaveRasterFmx(R, FileName, Quality);
end;

function MacroFolder(Host: TFPHost): string;
begin
  Result := IncludeTrailingPathDelimiter(Host.SettingsDir) + 'Macros' + PathDelim;
  ForceDirectories(Result);
end;

function StateFile(Host: TFPHost): string;
begin
  Result := MacroFolder(Host) + 'current.txt';
end;

function CurrentMacroFile(Host: TFPHost): string;
var
  L: TStringList;
begin
  Result := '';
  if not FileExists(StateFile(Host)) then Exit;
  L := TStringList.Create;
  try
    try
      L.LoadFromFile(StateFile(Host), TEncoding.UTF8);
      if L.Count > 0 then Result := Trim(L[0]);
    except
      Result := '';
    end;
  finally
    L.Free;
  end;
end;

procedure SetCurrentMacroFile(Host: TFPHost; const FN: string);
var
  L: TStringList;
begin
  L := TStringList.Create;
  try
    L.Add(FN);
    try
      L.SaveToFile(StateFile(Host), TEncoding.UTF8);
    except
      (* settings folder not writable: the current macro is just not kept *)
    end;
  finally
    L.Free;
  end;
end;

function SafeFileName(const S: string): string;
var
  I: Integer;
begin
  Result := Trim(S);
  for I := 1 to Length(Result) do
    if CharInSet(Result[I], ['\', '/', ':', '*', '?', '"', '<', '>', '|']) or (Result[I] < ' ') then
      Result[I] := '_';
  if Result = '' then Result := 'Macro';
end;

(* a file name in the macro folder for Name that is not taken (Except = a
   file that may be reused, e.g. the macro's own file when renaming) *)
function UniqueMacroFile(Host: TFPHost; const Name, KeepFile: string): string;
var
  Base: string;
  K: Integer;
begin
  Base := MacroFolder(Host) + SafeFileName(Name);
  Result := Base + MacroFileExt;
  K := 2;
  while FileExists(Result) and not SameText(Result, KeepFile) do
  begin
    Result := Base + ' (' + IntToStr(K) + ')' + MacroFileExt;
    Inc(K);
  end;
end;

procedure ListMacroFiles(Host: TFPHost; L: TStrings);
var
  SR: TSearchRec;
  Dir: string;
begin
  L.Clear;
  Dir := MacroFolder(Host);
  if FindFirst(Dir + '*' + MacroFileExt, faAnyFile, SR) = 0 then
  begin
    repeat
      if (SR.Attr and faDirectory) = 0 then L.Add(Dir + SR.Name);
    until FindNext(SR) <> 0;
    FindClose(SR);
  end;
  TStringList(L).Sort;
end;

function MacroNameOf(const FN: string): string;
var
  M: TMacro;
begin
  M := TMacro.Create;
  try
    try
      M.LoadFromFile(FN);
      Result := M.Name;
    except
      Result := ChangeFileExt(ExtractFileName(FN), '') + ' (unreadable)';
    end;
  finally
    M.Free;
  end;
end;

procedure Info(const S: string);
begin
  TDialogService.MessageDialog(S, TMsgDlgType.mtInformation, [TMsgDlgBtn.mbOK], TMsgDlgBtn.mbOK, 0,
    procedure(const AResult: TModalResult)
    begin
    end);
end;

procedure ShowErr(const S: string);
begin
  TDialogService.MessageDialog(S, TMsgDlgType.mtError, [TMsgDlgBtn.mbOK], TMsgDlgBtn.mbOK, 0,
    procedure(const AResult: TModalResult)
    begin
    end);
end;

function Confirm(const S: string): Boolean;
var
  R: TModalResult;
begin
  R := mrNo;
  TDialogService.MessageDialog(S, TMsgDlgType.mtConfirmation, [TMsgDlgBtn.mbYes, TMsgDlgBtn.mbNo],
    TMsgDlgBtn.mbNo, 0,
    procedure(const AResult: TModalResult)
    begin
      R := AResult;
    end);
  Result := R = mrYes;
end;

procedure BoldLabel(L: TLabel);
begin
  L.StyledSettings := L.StyledSettings - [TStyledSetting.Style, TStyledSetting.FontColor];
  L.TextSettings.Font.Style := [TFontStyle.fsBold];
  L.TextSettings.FontColor := $FF3C5A8C;
end;

(* ====================================================================== *)
(* generic parameter editor                                               *)
(* ====================================================================== *)

type
  TMacroParamsDlg = class(TFPDialog)
  private
    FCmd: TMacroCommand;
    FParams: TMacroParams;
    FCtl: array of TControl;
    FUse: array of TCheckBox;
    procedure OkClick(Sender: TObject);
    procedure UseChange(Sender: TObject);
    function ReadInto(P: TMacroParams): Boolean;
  public
    constructor Create(ACmd: TMacroCommand; AParams: TMacroParams; const ACaption: string); reintroduce;
  end;

constructor TMacroParamsDlg.Create(ACmd: TMacroCommand; AParams: TMacroParams; const ACaption: string);
var
  I, K, N: Integer;
  Y: Single;
  D: TMacroParamDef;
  V: string;
  Sp: TSpinBox;
  Cb: TComboBox;
  Ch: TStringList;
  CC: TComboColorBox;
  Ed: TEdit;
  Ck: TCheckBox;
  C: TPixel;
  Cap: string;
  L: TLabel;
  Tmp: TMacroParams;
begin
  N := Length(ACmd.Params);
  Cap := ACaption;
  if Cap = '' then Cap := ACmd.Caption;
  inherited CreateDlg(Cap, 470, Max(130, 70 + N * 32 + 30));
  FCmd := ACmd;
  FParams := AParams;
  SetLength(FCtl, N);
  SetLength(FUse, N);
  L := AddLabel(ACmd.Caption + '   (' + ACmd.Id + ')', 12, 10, 440);
  BoldLabel(L);
  if N = 0 then AddLabel('This command has no settings.', 12, 44, 300);
  Y := 44;
  for I := 0 to N - 1 do
  begin
    D := ACmd.Params[I];
    if AParams.Has(D.Name) then V := AParams.Str(D.Name) else V := D.Default;
    if D.Optional then
    begin
      FUse[I] := AddCheck(D.Caption, 12, Y + 1, AParams.Has(D.Name), 196);
      FUse[I].OnChange := UseChange;
    end
    else
      AddLabel(D.Caption, 12, Y + 1, 196);
    case D.Kind of
      mtInt, mtFloat:
        begin
          Sp := TSpinBox.Create(Self);
          Sp.Parent := Self;
          Sp.SetBounds(212, Y, 150, 24);
          if D.Kind = mtFloat then
          begin
            Sp.DecimalDigits := 3;
            Sp.Increment := 0.1;
          end
          else
          begin
            Sp.DecimalDigits := 0;
            Sp.Increment := 1;
          end;
          if D.HasRange then
          begin
            Sp.Min := D.MinValue;
            Sp.Max := D.MaxValue;
          end
          else
          begin
            Sp.Min := -1E9;
            Sp.Max := 1E9;
          end;
          Sp.Value := StrToFloatDef(V, 0, TFormatSettings.Invariant);
          if D.HasRange then
            AddLabel(Format('%s .. %s', [MacroFloatStr(D.MinValue), MacroFloatStr(D.MaxValue)]),
              370, Y + 1, 95);
          FCtl[I] := Sp;
        end;
      mtBool:
        begin
          Ck := AddCheck('', 212, Y + 1, SameText(V, 'true'), 40);
          FCtl[I] := Ck;
        end;
      mtColor:
        begin
          CC := TComboColorBox.Create(Self);
          CC.Parent := Self;
          CC.SetBounds(212, Y, 150, 24);
          Tmp := TMacroParams.Create;
          try
            Tmp.SetStr('c', V);
            try
              C := Tmp.Color('c');
            except
              C := clBlackPx;
            end;
          finally
            Tmp.Free;
          end;
          CC.Color := PixelToAlphaColor(C);
          FCtl[I] := CC;
        end;
    else
      if (D.Kind = mtString) and (D.Choices <> '') then
      begin
        Ch := TStringList.Create;
        try
          Ch.StrictDelimiter := True;
          Ch.Delimiter := '|';
          Ch.DelimitedText := D.Choices;
          Cb := AddCombo(212, Y, 200, [], -1);
          for K := 0 to Ch.Count - 1 do
          begin
            Cb.Items.Add(Ch[K]);
            if SameText(Ch[K], V) then Cb.ItemIndex := K;
          end;
          if Cb.ItemIndex < 0 then Cb.ItemIndex := 0;
          Cb.DropDownCount := Min(16, Ch.Count);
        finally
          Ch.Free;
        end;
        FCtl[I] := Cb;
      end
      else
      begin
        Ed := AddEdit(212, Y, 246, V);
        if D.Kind = mtRect then Ed.TextPrompt := 'x,y,width,height';
        FCtl[I] := Ed;
      end;
    end;
    if D.Optional then FCtl[I].Enabled := FUse[I].IsChecked;
    Y := Y + 32;
  end;
  AddOkCancel;
  FOkBtn.ModalResult := mrNone;
  FOkBtn.OnClick := OkClick;
end;

procedure TMacroParamsDlg.UseChange(Sender: TObject);
var
  I: Integer;
begin
  for I := 0 to High(FUse) do
    if (FUse[I] <> nil) and (FCtl[I] <> nil) then FCtl[I].Enabled := FUse[I].IsChecked;
end;

function TMacroParamsDlg.ReadInto(P: TMacroParams): Boolean;
var
  I: Integer;
  D: TMacroParamDef;
  R: TMacroParams;
begin
  P.Clear;
  for I := 0 to High(FCmd.Params) do
  begin
    D := FCmd.Params[I];
    if D.Optional and not FUse[I].IsChecked then Continue;
    if FCtl[I] is TSpinBox then
    begin
      if D.Kind = mtInt then P.SetInt(D.Name, Round(TSpinBox(FCtl[I]).Value))
      else P.SetFloat(D.Name, TSpinBox(FCtl[I]).Value);
    end
    else if FCtl[I] is TCheckBox then P.SetBool(D.Name, TCheckBox(FCtl[I]).IsChecked)
    else if FCtl[I] is TComboColorBox then
      P.SetColor(D.Name, AlphaColorToPx(TComboColorBox(FCtl[I]).Color))
    else if FCtl[I] is TComboBox then
    begin
      if TComboBox(FCtl[I]).ItemIndex >= 0 then
        P.SetStr(D.Name, TComboBox(FCtl[I]).Items[TComboBox(FCtl[I]).ItemIndex]);
    end
    else if FCtl[I] is TEdit then P.SetStr(D.Name, TEdit(FCtl[I]).Text);
  end;
  Result := True;
  try
    R := ResolveMacroParams(FCmd, P);
    R.Free;
  except
    on E: Exception do
    begin
      ShowErr(E.Message);
      Result := False;
    end;
  end;
end;

procedure TMacroParamsDlg.OkClick(Sender: TObject);
var
  P: TMacroParams;
begin
  P := TMacroParams.Create;
  try
    if not ReadInto(P) then Exit;
    FParams.Assign(P);
  finally
    P.Free;
  end;
  ModalResult := mrOk;
end;

function DlgMacroParams(Cmd: TMacroCommand; P: TMacroParams; const ACaption: string): Boolean;
var
  D: TMacroParamsDlg;
begin
  D := TMacroParamsDlg.Create(Cmd, P, ACaption);
  try
    Result := D.Execute;
  finally
    D.Free;
  end;
end;

(* "show dialog" during playback: the generic editor *)
function GenericStepDialog(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams): Boolean;
begin
  Result := DlgMacroParams(Cmd, P, 'Macro step: ' + Cmd.Caption);
end;

(* effects: the effects gallery with its preview, starting at the step's values *)
function EffectStepDialog(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams): Boolean;
var
  Idx, NewIdx, I: Integer;
  V: TFilterParamArray;
  SA: TSingleArray;
  C: TPixel;
begin
  Result := False;
  if not ParamsToEffect(Cmd, P, Idx, V, C) then Exit;
  SetLength(SA, Length(V));
  for I := 0 to High(V) do SA[I] := V[I];
  NewIdx := Idx;
  if not DlgEffectsGalleryWith(Doc, NewIdx, SA, C) then Exit;
  (* the step stays this effect; another effect picked in the gallery is ignored *)
  if NewIdx = Idx then EffectToParams(Idx, SA, C, P);
  Result := True;
end;

(* ====================================================================== *)
(* playing                                                                *)
(* ====================================================================== *)

type
  TPlayEvents = class
  public
    Host: TFPHost;
    procedure Step(Sender: TObject; Index, Count: Integer; const Caption: string);
  end;

procedure TPlayEvents.Step(Sender: TObject; Index, Count: Integer; const Caption: string);
begin
  Host.SetStatus(Format('Macro step %d of %d: %s', [Index + 1, Count, Caption]));
end;

function PlayMacroObject(Host: TFPHost; M: TMacro): Boolean;
var
  Ctx: TMacroContext;
  Ev: TPlayEvents;
  Doc: TImgDocument;
  Msg: string;
begin
  Result := False;
  Doc := Host.Doc;
  if (Doc = nil) or (Host.Undo = nil) then
  begin
    Host.SetStatus('Open an image to play a macro on');
    Exit;
  end;
  if M.Count = 0 then
  begin
    Host.SetStatus('The macro "' + M.Name + '" has no steps');
    Exit;
  end;
  Ctx := TMacroContext.Create;
  Ev := TPlayEvents.Create;
  try
    Ev.Host := Host;
    Ctx.Interactive := True;
    Ctx.SourceFile := Doc.FileName;
    Ctx.SaveRaster := MacroSaveRaster;
    Ctx.OnStep := Ev.Step;
    (* the whole macro is one undo step *)
    Host.Undo.Push('Macro: ' + M.Name);
    try
      PlayMacro(M, Doc, Ctx);
    except
      on E: Exception do
      begin
        (* stop and leave the image as it was *)
        Host.Undo.Undo;
        Host.DocChanged;
        if E is EMacroCancelled then
        begin
          Host.SetStatus('Macro "' + M.Name + '" cancelled; the image is unchanged');
          Exit;
        end;
        Msg := 'The macro "' + M.Name + '" stopped.' + sLineBreak + sLineBreak + E.Message +
          sLineBreak + sLineBreak + 'The image was left unchanged.';
        ShowErr(Msg);
        Host.SetStatus('Macro stopped: ' + E.Message);
        Exit;
      end;
    end;
    (* playing while recording adds the played steps to the recording *)
    MacroRecorder.AddMacro(M);
    Host.DocChanged;
    if Ctx.Exported.Count > 0 then
      Host.SetStatus(Format('Played macro "%s" (%d steps); wrote %s', [M.Name, M.Count,
        ExtractFileName(Ctx.Exported[Ctx.Exported.Count - 1])]))
    else
      Host.SetStatus(Format('Played macro "%s" (%d steps)', [M.Name, M.Count]));
    Result := True;
  finally
    Ev.Free;
    Ctx.Free;
  end;
end;

function PlayMacroFile(Host: TFPHost; const FileName: string): Boolean;
var
  M: TMacro;
begin
  Result := False;
  M := TMacro.Create;
  try
    try
      M.LoadFromFile(FileName);
    except
      on E: Exception do
      begin
        ShowErr('Cannot read the macro ' + ExtractFileName(FileName) + ':' + sLineBreak + E.Message);
        Exit;
      end;
    end;
    Result := PlayMacroObject(Host, M);
  finally
    M.Free;
  end;
end;

(* ====================================================================== *)
(* picking a macro                                                        *)
(* ====================================================================== *)

type
  TPickDlg = class(TFPDialog)
  private
    FHost: TFPHost;
    FList: TListBox;
    FFiles: TStringList;
    FChosen: string;
    procedure BrowseClick(Sender: TObject);
    procedure OkClick(Sender: TObject);
    procedure ListDblClick(Sender: TObject);
  public
    constructor Create(AHost: TFPHost; const Current, ACaption: string); reintroduce;
    destructor Destroy; override;
  end;

constructor TPickDlg.Create(AHost: TFPHost; const Current, ACaption: string);
var
  I: Integer;
  It: TListBoxItem;
begin
  inherited CreateDlg(ACaption, 420, 360);
  FHost := AHost;
  FFiles := TStringList.Create;
  ListMacroFiles(AHost, FFiles);
  AddLabel('Saved macros', 12, 8, 300);
  FList := TListBox.Create(Self);
  FList.Parent := Self;
  FList.SetBounds(12, 32, 396, 230);
  FList.OnDblClick := ListDblClick;
  for I := 0 to FFiles.Count - 1 do
  begin
    It := TListBoxItem.Create(FList);
    It.Text := MacroNameOf(FFiles[I]);
    FList.AddObject(It);
    if SameText(FFiles[I], Current) then FList.ItemIndex := I;
  end;
  if (FList.ItemIndex < 0) and (FList.Count > 0) then FList.ItemIndex := 0;
  if FFiles.Count = 0 then AddLabel('No macros yet: use Macro > Record...', 12, 268, 396);
  AddButton('Other File...', 12, ClientHeight - 40, 110).OnClick := BrowseClick;
  AddOkCancel;
  FOkBtn.ModalResult := mrNone;
  FOkBtn.OnClick := OkClick;
end;

destructor TPickDlg.Destroy;
begin
  FFiles.Free;
  inherited;
end;

procedure TPickDlg.OkClick(Sender: TObject);
begin
  if (FList.ItemIndex < 0) or (FList.ItemIndex >= FFiles.Count) then Exit;
  FChosen := FFiles[FList.ItemIndex];
  ModalResult := mrOk;
end;

procedure TPickDlg.ListDblClick(Sender: TObject);
begin
  OkClick(Sender);
end;

procedure TPickDlg.BrowseClick(Sender: TObject);
var
  D: TOpenDialog;
begin
  D := TOpenDialog.Create(nil);
  try
    D.Title := 'Choose a macro';
    D.Filter := 'FMXPaint macro (*' + MacroFileExt + ')|*' + MacroFileExt + '|All files (*.*)|*.*';
    if D.Execute then
    begin
      FChosen := D.FileName;
      ModalResult := mrOk;
    end;
  finally
    D.Free;
  end;
end;

function DlgPickMacro(Host: TFPHost; var FileName: string): Boolean;
var
  D: TPickDlg;
begin
  D := TPickDlg.Create(Host, FileName, 'Choose Macro');
  try
    Result := D.Execute and (D.FChosen <> '');
    if Result then FileName := D.FChosen;
  finally
    D.Free;
  end;
end;

(* ====================================================================== *)
(* manager                                                                *)
(* ====================================================================== *)

type
  TManagerDlg = class(TFPDialog)
  private
    FHost: TFPHost;
    FFiles: TStringList;
    FMacros: TListBox;
    FSteps: TListBox;
    FTitle: TLabel;
    FDesc: TEdit;
    FMacro: TMacro;
    FFile: string;
    FFilling: Boolean;
    FStepBtns: array of TButton;
    procedure FillMacros(const SelectFile: string);
    procedure LoadSelected;
    procedure FillSteps(SelectIndex: Integer);
    procedure SaveCurrent;
    function CurStep: Integer;
    procedure MacroSelect(Sender: TObject);
    procedure StepDblClick(Sender: TObject);
    procedure DescChange(Sender: TObject);
    procedure NewClick(Sender: TObject);
    procedure RenameClick(Sender: TObject);
    procedure DeleteClick(Sender: TObject);
    procedure ImportClick(Sender: TObject);
    procedure ExportClick(Sender: TObject);
    procedure UpClick(Sender: TObject);
    procedure DownClick(Sender: TObject);
    procedure DelStepClick(Sender: TObject);
    procedure DialogClick(Sender: TObject);
    procedure EnableClick(Sender: TObject);
    procedure EditClick(Sender: TObject);
    procedure AddStepClick(Sender: TObject);
    procedure PlayClick(Sender: TObject);
    procedure CurrentClick(Sender: TObject);
    function Btn(const AText: string; X, Y, W: Single; AClick: TNotifyEvent): TButton;
  public
    constructor Create(AHost: TFPHost); reintroduce;
    destructor Destroy; override;
  end;

function TManagerDlg.Btn(const AText: string; X, Y, W: Single; AClick: TNotifyEvent): TButton;
begin
  Result := AddButton(AText, X, Y, W);
  Result.OnClick := AClick;
end;

constructor TManagerDlg.Create(AHost: TFPHost);
var
  L: TLabel;
  N: Integer;
begin
  inherited CreateDlg('Manage Macros', 900, 520);
  FHost := AHost;
  FFiles := TStringList.Create;
  FMacro := TMacro.Create;

  L := AddLabel('Macros', 12, 8, 200);
  BoldLabel(L);
  FMacros := TListBox.Create(Self);
  FMacros.Parent := Self;
  FMacros.SetBounds(12, 32, 250, 380);
  FMacros.OnChange := MacroSelect;
  Btn('New', 12, 420, 80, NewClick);
  Btn('Rename...', 97, 420, 80, RenameClick);
  Btn('Delete', 182, 420, 80, DeleteClick);
  Btn('Import...', 12, 452, 122, ImportClick);
  Btn('Export...', 140, 452, 122, ExportClick);

  FTitle := AddLabel('Steps', 278, 8, 600);
  BoldLabel(FTitle);
  AddLabel('Description', 278, 34, 80);
  FDesc := AddEdit(360, 32, 528, '');
  FDesc.OnChange := DescChange;
  FSteps := TListBox.Create(Self);
  FSteps.Parent := Self;
  FSteps.SetBounds(278, 64, 500, 348);
  FSteps.OnDblClick := StepDblClick;
  N := 0;
  SetLength(FStepBtns, 7);
  FStepBtns[N] := Btn('Move Up', 788, 64, 100, UpClick); Inc(N);
  FStepBtns[N] := Btn('Move Down', 788, 96, 100, DownClick); Inc(N);
  FStepBtns[N] := Btn('Delete Step', 788, 128, 100, DelStepClick); Inc(N);
  FStepBtns[N] := Btn('Parameters...', 788, 176, 100, EditClick); Inc(N);
  FStepBtns[N] := Btn('Show Dialog', 788, 208, 100, DialogClick); Inc(N);
  FStepBtns[N] := Btn('On / Off', 788, 240, 100, EnableClick); Inc(N);
  FStepBtns[N] := Btn('Add Step...', 788, 288, 100, AddStepClick);
  AddLabel('Double-click a step to edit its parameters. "Show Dialog" steps ' +
    'open their dialog when the macro is played.', 278, 418, 610).Height := 34;
  Btn('Play on Image', 278, 478, 120, PlayClick);
  Btn('Set as Current', 404, 478, 120, CurrentClick);
  FCancelBtn := AddButton('Close', ClientWidth - 98, ClientHeight - 40, 85, mrCancel);
  FCancelBtn.Cancel := True;
  FillMacros(CurrentMacroFile(AHost));
end;

destructor TManagerDlg.Destroy;
begin
  FFiles.Free;
  FMacro.Free;
  inherited;
end;

procedure TManagerDlg.FillMacros(const SelectFile: string);
var
  I, Sel: Integer;
  It: TListBoxItem;
  Cur: string;
begin
  FFilling := True;
  try
    ListMacroFiles(FHost, FFiles);
    Cur := CurrentMacroFile(FHost);
    FMacros.Clear;
    Sel := -1;
    for I := 0 to FFiles.Count - 1 do
    begin
      It := TListBoxItem.Create(FMacros);
      It.Text := MacroNameOf(FFiles[I]);
      if SameText(FFiles[I], Cur) then It.Text := It.Text + '   (current)';
      FMacros.AddObject(It);
      if SameText(FFiles[I], SelectFile) then Sel := I;
    end;
    if (Sel < 0) and (FFiles.Count > 0) then Sel := 0;
    FMacros.ItemIndex := Sel;
  finally
    FFilling := False;
  end;
  LoadSelected;
end;

procedure TManagerDlg.LoadSelected;
var
  I: Integer;
begin
  FMacro.Clear;
  FFile := '';
  I := FMacros.ItemIndex;
  if (I >= 0) and (I < FFiles.Count) then
  begin
    FFile := FFiles[I];
    try
      FMacro.LoadFromFile(FFile);
    except
      on E: Exception do
      begin
        FMacro.Clear;
        FMacro.Name := ChangeFileExt(ExtractFileName(FFile), '');
        ShowErr('Cannot read ' + ExtractFileName(FFile) + ':' + sLineBreak + E.Message);
      end;
    end;
  end;
  FFilling := True;
  try
    FDesc.Text := FMacro.Description;
    FDesc.Enabled := FFile <> '';
  finally
    FFilling := False;
  end;
  FillSteps(0);
end;

procedure TManagerDlg.FillSteps(SelectIndex: Integer);
var
  I: Integer;
  It: TListBoxItem;
  Errs: TStringList;
begin
  FSteps.Clear;
  for I := 0 to FMacro.Count - 1 do
  begin
    It := TListBoxItem.Create(FSteps);
    It.Text := Format('%d. %s', [I + 1, FMacro[I].Describe]);
    FSteps.AddObject(It);
  end;
  if FMacro.Count > 0 then FSteps.ItemIndex := EnsureRange(SelectIndex, 0, FMacro.Count - 1);
  if FFile = '' then
    FTitle.Text := 'Steps'
  else
  begin
    Errs := TStringList.Create;
    try
      if FMacro.Validate(Errs) then
        FTitle.Text := Format('Steps of "%s" (%d)', [FMacro.Name, FMacro.Count])
      else
        FTitle.Text := Format('Steps of "%s" - %s', [FMacro.Name, Errs[0]]);
    finally
      Errs.Free;
    end;
  end;
  for I := 0 to High(FStepBtns) do FStepBtns[I].Enabled := FFile <> '';
end;

procedure TManagerDlg.SaveCurrent;
begin
  if FFile = '' then Exit;
  try
    FMacro.SaveToFile(FFile);
  except
    on E: Exception do ShowErr('Cannot save ' + FFile + ':' + sLineBreak + E.Message);
  end;
end;

function TManagerDlg.CurStep: Integer;
begin
  Result := FSteps.ItemIndex;
  if (Result < 0) or (Result >= FMacro.Count) then Result := -1;
end;

procedure TManagerDlg.MacroSelect(Sender: TObject);
begin
  if FFilling then Exit;
  LoadSelected;
end;

procedure TManagerDlg.DescChange(Sender: TObject);
begin
  if FFilling or (FFile = '') then Exit;
  FMacro.Description := FDesc.Text;
  SaveCurrent;
end;

procedure TManagerDlg.NewClick(Sender: TObject);
var
  N, FN: string;
  M: TMacro;
begin
  N := 'New Macro';
  if not DlgString('New Macro', 'Name', N) then Exit;
  M := TMacro.Create;
  try
    M.Name := N;
    FN := UniqueMacroFile(FHost, N, '');
    M.SaveToFile(FN);
  finally
    M.Free;
  end;
  FillMacros(FN);
end;

procedure TManagerDlg.RenameClick(Sender: TObject);
var
  N, FN: string;
begin
  if FFile = '' then Exit;
  N := FMacro.Name;
  if not DlgString('Rename Macro', 'Name', N) then Exit;
  FMacro.Name := N;
  FN := UniqueMacroFile(FHost, N, FFile);
  FMacro.SaveToFile(FN);
  if not SameText(FN, FFile) then
  begin
    if SameText(CurrentMacroFile(FHost), FFile) then SetCurrentMacroFile(FHost, FN);
    DeleteFile(FFile);
  end;
  FillMacros(FN);
end;

procedure TManagerDlg.DeleteClick(Sender: TObject);
begin
  if FFile = '' then Exit;
  if not Confirm('Delete the macro "' + FMacro.Name + '"?') then Exit;
  DeleteFile(FFile);
  if SameText(CurrentMacroFile(FHost), FFile) then SetCurrentMacroFile(FHost, '');
  FillMacros('');
end;

procedure TManagerDlg.ImportClick(Sender: TObject);
var
  D: TOpenDialog;
  M: TMacro;
  FN: string;
  I: Integer;
begin
  D := TOpenDialog.Create(nil);
  M := TMacro.Create;
  try
    D.Title := 'Import macros';
    D.Filter := 'FMXPaint macro (*' + MacroFileExt + ')|*' + MacroFileExt + '|All files (*.*)|*.*';
    D.Options := D.Options + [TOpenOption.ofAllowMultiSelect];
    if not D.Execute then Exit;
    FN := '';
    for I := 0 to D.Files.Count - 1 do
      try
        M.LoadFromFile(D.Files[I]);
        FN := UniqueMacroFile(FHost, M.Name, '');
        M.SaveToFile(FN);
      except
        on E: Exception do ShowErr('Cannot import ' + ExtractFileName(D.Files[I]) + ':' + sLineBreak + E.Message);
      end;
    if FN <> '' then FillMacros(FN);
  finally
    M.Free;
    D.Free;
  end;
end;

procedure TManagerDlg.ExportClick(Sender: TObject);
var
  D: TSaveDialog;
  FN: string;
begin
  if FFile = '' then Exit;
  D := TSaveDialog.Create(nil);
  try
    D.Title := 'Export macro';
    D.Filter := 'FMXPaint macro (*' + MacroFileExt + ')|*' + MacroFileExt;
    D.DefaultExt := Copy(MacroFileExt, 2, MaxInt);
    D.FileName := SafeFileName(FMacro.Name) + MacroFileExt;
    D.Options := D.Options + [TOpenOption.ofOverwritePrompt];
    if not D.Execute then Exit;
    FN := D.FileName;
    if ExtractFileExt(FN) = '' then FN := FN + MacroFileExt;
    try
      FMacro.SaveToFile(FN);
      FHost.SetStatus('Exported macro to ' + FN);
    except
      on E: Exception do ShowErr('Cannot write ' + FN + ':' + sLineBreak + E.Message);
    end;
  finally
    D.Free;
  end;
end;

procedure TManagerDlg.UpClick(Sender: TObject);
var
  I: Integer;
begin
  I := CurStep;
  if I <= 0 then Exit;
  FMacro.Move(I, I - 1);
  SaveCurrent;
  FillSteps(I - 1);
end;

procedure TManagerDlg.DownClick(Sender: TObject);
var
  I: Integer;
begin
  I := CurStep;
  if (I < 0) or (I >= FMacro.Count - 1) then Exit;
  FMacro.Move(I, I + 1);
  SaveCurrent;
  FillSteps(I + 1);
end;

procedure TManagerDlg.DelStepClick(Sender: TObject);
var
  I: Integer;
begin
  I := CurStep;
  if I < 0 then Exit;
  FMacro.Delete(I);
  SaveCurrent;
  FillSteps(I);
end;

procedure TManagerDlg.DialogClick(Sender: TObject);
var
  I: Integer;
begin
  I := CurStep;
  if I < 0 then Exit;
  FMacro[I].ShowDialog := not FMacro[I].ShowDialog;
  SaveCurrent;
  FillSteps(I);
end;

procedure TManagerDlg.EnableClick(Sender: TObject);
var
  I: Integer;
begin
  I := CurStep;
  if I < 0 then Exit;
  FMacro[I].Enabled := not FMacro[I].Enabled;
  SaveCurrent;
  FillSteps(I);
end;

procedure TManagerDlg.EditClick(Sender: TObject);
var
  I: Integer;
  Cmd: TMacroCommand;
  P: TMacroParams;
begin
  I := CurStep;
  if I < 0 then Exit;
  Cmd := FindMacroCommand(FMacro[I].CommandId);
  if Cmd = nil then
  begin
    ShowErr('"' + FMacro[I].CommandId + '" is not a command this version knows. ' +
      'Delete the step or edit the .fxmacro file in a text editor.');
    Exit;
  end;
  P := FMacro[I].Params.Clone;
  try
    if not DlgMacroParams(Cmd, P, Format('Step %d: %s', [I + 1, Cmd.Caption])) then Exit;
    FMacro[I].Params.Assign(P);
  finally
    P.Free;
  end;
  SaveCurrent;
  FillSteps(I);
end;

procedure TManagerDlg.StepDblClick(Sender: TObject);
begin
  EditClick(Sender);
end;

(* add a step by command: choose from every registered command *)
procedure TManagerDlg.AddStepClick(Sender: TObject);
var
  D: TFPDialog;
  Cb: TComboBox;
  I, At: Integer;
  Cmd: TMacroCommand;
  P: TMacroParams;
  St: TMacroStep;
begin
  if FFile = '' then Exit;
  D := TFPDialog.CreateDlg('Add Step', 420, 120);
  try
    Cb := TComboBox.Create(D);
    Cb.Parent := D;
    Cb.SetBounds(12, 16, 396, 24);
    Cb.DropDownCount := 20;
    for I := 0 to MacroCommandCount - 1 do
      Cb.Items.Add(MacroCommandAt(I).Category + ': ' + MacroCommandAt(I).Caption);
    Cb.ItemIndex := 0;
    with TButton.Create(D) do
    begin
      Parent := D;
      SetBounds(D.ClientWidth - 190, D.ClientHeight - 40, 85, 28);
      Text := 'OK';
      ModalResult := mrOk;
      Default := True;
    end;
    with TButton.Create(D) do
    begin
      Parent := D;
      SetBounds(D.ClientWidth - 98, D.ClientHeight - 40, 85, 28);
      Text := 'Cancel';
      ModalResult := mrCancel;
      Cancel := True;
    end;
    if not D.Execute or (Cb.ItemIndex < 0) then Exit;
    Cmd := MacroCommandAt(Cb.ItemIndex);
  finally
    D.Free;
  end;
  P := TMacroParams.Create;
  try
    if Length(Cmd.Params) > 0 then
      if not DlgMacroParams(Cmd, P, 'New step: ' + Cmd.Caption) then Exit;
    St := TMacroStep.Create(Cmd.Id);
    St.Params.Assign(P);
    At := CurStep + 1;
    if At <= 0 then At := FMacro.Count;
    FMacro.Insert(At, St);
  finally
    P.Free;
  end;
  SaveCurrent;
  FillSteps(At);
end;

procedure TManagerDlg.PlayClick(Sender: TObject);
begin
  if FFile = '' then Exit;
  if FHost.Doc = nil then
  begin
    Info('Open an image first.');
    Exit;
  end;
  if PlayMacroObject(FHost, FMacro) then SetCurrentMacroFile(FHost, FFile);
end;

procedure TManagerDlg.CurrentClick(Sender: TObject);
begin
  if FFile = '' then Exit;
  SetCurrentMacroFile(FHost, FFile);
  FillMacros(FFile);
  FHost.SetStatus('Current macro: ' + FMacro.Name);
end;

(* ====================================================================== *)
(* menu commands                                                          *)
(* ====================================================================== *)

procedure CmdMacroRecord(Host: TFPHost);
var
  N: string;
begin
  if MacroRecorder.Recording then
  begin
    Host.SetStatus('Already recording "' + MacroRecorder.Macro.Name + '": Macro > Stop Recording ends it');
    Exit;
  end;
  N := 'Macro ' + FormatDateTime('yyyy-mm-dd hh.nn', Now);
  if not DlgString('Record Macro', 'Name', N) then Exit;
  MacroRecorder.Start(N);
  Host.SetStatus('Recording "' + N + '": run commands from the menus, then Macro > Stop Recording');
end;

procedure CmdMacroStop(Host: TFPHost);
var
  M: TMacro;
  FN: string;
begin
  M := MacroRecorder.Stop;
  if M = nil then
  begin
    Host.SetStatus('No macro is being recorded');
    Exit;
  end;
  try
    if M.Count = 0 then
    begin
      Host.SetStatus('Nothing was recorded, so no macro was saved');
      Exit;
    end;
    FN := UniqueMacroFile(Host, M.Name, '');
    try
      M.SaveToFile(FN);
    except
      on E: Exception do
      begin
        ShowErr('Cannot save the macro to ' + FN + ':' + sLineBreak + E.Message);
        Exit;
      end;
    end;
    SetCurrentMacroFile(Host, FN);
    Host.SetStatus(Format('Saved macro "%s" (%d steps); Macro > Play Current Macro replays it',
      [M.Name, M.Count]));
  finally
    M.Free;
  end;
end;

procedure CmdMacroPlayCurrent(Host: TFPHost);
var
  FN: string;
begin
  FN := CurrentMacroFile(Host);
  if (FN = '') or not FileExists(FN) then
  begin
    CmdMacroPlayPick(Host);
    Exit;
  end;
  PlayMacroFile(Host, FN);
end;

procedure CmdMacroPlayPick(Host: TFPHost);
var
  FN: string;
begin
  if Host.Doc = nil then
  begin
    Host.SetStatus('Open an image to play a macro on');
    Exit;
  end;
  FN := CurrentMacroFile(Host);
  if not DlgPickMacro(Host, FN) then Exit;
  if PlayMacroFile(Host, FN) then SetCurrentMacroFile(Host, FN);
end;

procedure CmdMacroManage(Host: TFPHost);
var
  D: TManagerDlg;
begin
  D := TManagerDlg.Create(Host);
  try
    D.ShowModal;
  finally
    D.Free;
  end;
end;

procedure InstallDialogs;
var
  I: Integer;
begin
  for I := 0 to FilterCount - 1 do
    SetMacroCommandDialog(EffectCommandId(I), EffectStepDialog);
  DefaultMacroDialog := GenericStepDialog;
end;

initialization
  InstallDialogs;
  RegisterCommand('Macro', '', 'Record...', 0, fnNone, CmdMacroRecord);
  RegisterCommand('Macro', '', 'Stop Recording', 0, fnNone, CmdMacroStop);
  RegisterCommand('Macro', '', 'Play Current Macro', scCtrl or scShift or Ord('M'), fnDoc,
    CmdMacroPlayCurrent);
  RegisterCommand('Macro', '', 'Play Macro...', 0, fnDoc, CmdMacroPlayPick);
  RegisterCommand('Macro', '', 'Manage Macros...', 0, fnNone, CmdMacroManage);

finalization
  GScratch.Free;

end.
