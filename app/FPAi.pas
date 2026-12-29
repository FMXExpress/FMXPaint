unit FPAi;

(*
  FMXPaint - Effects > AI: runs image models (Replicate in the cloud, ONNX
  Runtime on this computer).

  The engine is ImgAi (descriptors, placement, the ai.run macro command),
  ImgAiReplicate (the Replicate protocol) and ImgOnnx (local models). This
  unit adds
  - the Effects > AI menu (one item per curated preset, All Models...,
    Run Any Replicate Model..., AI Settings...)
  - the run dialog, built from the model's parameters (and so from any
    Replicate model's OpenAPI schema), with the output size and price
    estimate
  - the progress window: the model runs in a worker thread, the UI stays
    live and Cancel also cancels the prediction on Replicate
  - the first-use notice for cloud models, AI Settings (token, local
    runtime and models, presets file)
  - the synchronous runner used by macro playback and batch jobs.

  An interactive run computes the result first and then goes through the
  host's command runner (ai.run, with the result handed over by
  AiSetPendingResult), so it is one undo step and records into macros.
*)

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  System.IniFiles, System.SyncObjs, System.StrUtils,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.StdCtrls, FMX.Edit,
  FMX.ListBox, FMX.Layouts, FMX.Memo, FMX.Memo.Types, FMX.Objects, FMX.Dialogs,
  FMX.ScrollBox,
  ImgCore, ImgMacro, ImgJson, ImgAi, ImgAiReplicate, ImgOnnx,
  FPDialogs, FPPlugins, FPAiNet;

(* runs the preset Id on the host's document, with its dialog *)
procedure AiRunPreset(Host: TFPHost; const Id: string);
procedure CmdAiSettings(Host: TFPHost);
procedure CmdAiRunAny(Host: TFPHost);
procedure CmdAiAllModels(Host: TFPHost);
(* the user's presets file (<settings>\AI\models.json) *)
function AiUserPresetsFile: string;

implementation

uses
{$IFDEF MSWINDOWS}
  Winapi.Windows, Winapi.ShellAPI,
{$ENDIF}
  System.IOUtils, System.Hash, System.Net.HttpClient, System.Net.URLClient;

var
  GRep: TReplicateProvider = nil;
  GOnnx: TOnnxProvider = nil;
  GTokenFromEnv: Boolean = False;
  GPresetError: string = '';
  GLastValues: TStringList = nil;   (* model id = encoded values of the last run *)

function AiUserPresetsFile: string;
begin
  Result := AiDir + 'models.json';
end;

function IniFile: string;
begin
  Result := AiDir + 'ai.ini';
end;

function IniBool(const Key: string; Def: Boolean): Boolean;
var
  Ini: TMemIniFile;
begin
  Ini := TMemIniFile.Create(IniFile);
  try
    Result := Ini.ReadBool('AI', Key, Def);
  finally
    Ini.Free;
  end;
end;

function IniStr(const Key, Def: string): string;
var
  Ini: TMemIniFile;
begin
  Ini := TMemIniFile.Create(IniFile);
  try
    Result := Ini.ReadString('AI', Key, Def);
  finally
    Ini.Free;
  end;
end;

procedure IniWrite(const Key, Value: string);
var
  Ini: TMemIniFile;
begin
  Ini := TMemIniFile.Create(IniFile);
  try
    Ini.WriteString('AI', Key, Value);
    Ini.UpdateFile;
  finally
    Ini.Free;
  end;
end;

procedure ReloadPresets;
begin
  GPresetError := '';
  try
    AiLoadModels(AiUserPresetsFile);
  except
    on E: Exception do
    begin
      GPresetError := 'Your AI presets file could not be read, the shipped presets are used:' +
        sLineBreak + AiUserPresetsFile + sLineBreak + E.Message;
      AiModels.LoadFromText(AiDefaultPresetsText, False, True);
    end;
  end;
end;

procedure ApplyToken;
begin
  GRep.Token := AiLoadToken(GTokenFromEnv);
end;

(* ====================================================================== *)
(* small modal helpers                                                    *)
(* ====================================================================== *)

type
  TMsgDlg = class(TFPDialog)
  end;
  TFPDialogAccess = class(TFPDialog);

function AddWrapLabel(Parent: TFmxObject; const AText: string; X, Y, W, H: Single): TLabel;
begin
  Result := TLabel.Create(Parent);
  Result.Parent := Parent;
  Result.SetBounds(X, Y, W, H);
  Result.AutoSize := False;
  Result.WordWrap := True;
  Result.TextSettings.VertAlign := TTextAlign.Leading;
  Result.Text := AText;
end;

(* modal message; Buttons like ['OK'] or ['Continue', 'Cancel']; returns the
   index of the button clicked (-1 = closed) *)
function AiMessage(const Title, Text: string; const Buttons: array of string;
  H: Integer = 0): Integer;
var
  D: TMsgDlg;
  I, N: Integer;
  B: TButton;
  R: TModalResult;
begin
  N := Length(Buttons);
  if H = 0 then H := 150 + (Length(Text) div 70) * 18;
  D := TMsgDlg.CreateDlg(Title, 520, Min(H, 560));
  try
    AddWrapLabel(D, Text, 16, 14, 488, D.ClientHeight - 70);
    for I := 0 to N - 1 do
    begin
      B := TButton.Create(D);
      B.Parent := D;
      B.SetBounds(D.ClientWidth - (N - I) * 112 - 4, D.ClientHeight - 42, 104, 28);
      B.Text := Buttons[I];
      B.ModalResult := 100 + I;
      if I = 0 then B.Default := True;
      if I = N - 1 then B.Cancel := True;
    end;
    R := D.ShowModal;
    if R >= 100 then Result := R - 100 else Result := -1;
  finally
    D.Free;
  end;
end;

procedure AiError(const Text: string);
begin
  AiMessage('AI', Text, ['OK']);
end;

procedure OpenPath(const Path: string);
begin
{$IFDEF MSWINDOWS}
  ShellExecute(0, 'open', PChar(Path), nil, nil, SW_SHOWNORMAL);
{$ENDIF}
end;

(* ====================================================================== *)
(* worker + progress window                                               *)
(* ====================================================================== *)

type
  TAiTaskProc = reference to procedure(Job: TAiJob);

  TAiWorker = class(TThread)
  protected
    procedure Execute; override;
  public
    Task: TAiTaskProc;
    Job: TAiJob;
    Error: string;
    WasCancelled: Boolean;
  end;

  TAiProgressDlg = class(TFPDialog)
  private
    FLock: TCriticalSection;
    FText: string;
    FPct: Integer;
    FLbl: TLabel;
    FBar: TProgressBar;
    FTimer: TTimer;
    FWorker: TAiWorker;
    FStart: TDateTime;
    procedure Tick(Sender: TObject);
    procedure CancelClick(Sender: TObject);
    procedure CloseAsk(Sender: TObject; var CanClose: Boolean);
  public
    Job: TAiJob;
    constructor CreateFor(const ATitle: string);
    destructor Destroy; override;
    procedure OnStatus(AJob: TAiJob; const Text: string; Percent: Integer);
  end;

procedure TAiWorker.Execute;
begin
  try
    Task(Job);
  except
    on E: EAiCancelled do WasCancelled := True;
    on E: Exception do
    begin
      if Job.Cancelled then WasCancelled := True
      else Error := E.Message;
    end;
  end;
end;

constructor TAiProgressDlg.CreateFor(const ATitle: string);
var
  B: TButton;
begin
  inherited CreateDlg(ATitle, 440, 130);
  FLock := TCriticalSection.Create;
  FPct := -1;
  FText := 'Starting...';
  FLbl := AddWrapLabel(Self, FText, 16, 12, 408, 40);
  FBar := TProgressBar.Create(Self);
  FBar.Parent := Self;
  FBar.SetBounds(16, 56, 408, 18);
  FBar.Max := 100;
  B := AddButton('Cancel', ClientWidth - 102, ClientHeight - 40, 88);
  B.Cancel := True;
  B.OnClick := CancelClick;
  FTimer := TTimer.Create(Self);
  FTimer.Interval := 100;
  FTimer.OnTimer := Tick;
  OnCloseQuery := CloseAsk;
  FStart := Now;
end;

destructor TAiProgressDlg.Destroy;
begin
  FLock.Free;
  inherited;
end;

procedure TAiProgressDlg.OnStatus(AJob: TAiJob; const Text: string; Percent: Integer);
begin
  FLock.Enter;
  try
    FText := Text;
    if Percent >= 0 then FPct := Percent;
  finally
    FLock.Leave;
  end;
end;

procedure TAiProgressDlg.Tick(Sender: TObject);
var
  T: string;
  P: Integer;
begin
  FLock.Enter;
  try
    T := FText;
    P := FPct;
  finally
    FLock.Leave;
  end;
  if Job.Cancelled then T := 'Cancelling...';
  FLbl.Text := T;
  if P >= 0 then FBar.Value := P
  else FBar.Value := Round(Frac((Now - FStart) * 86400 / 10) * 100);
  if (FWorker <> nil) and FWorker.Finished then
  begin
    FTimer.Enabled := False;
    ModalResult := mrOk;
  end;
end;

procedure TAiProgressDlg.CancelClick(Sender: TObject);
begin
  Job.Cancelled := True;
end;

procedure TAiProgressDlg.CloseAsk(Sender: TObject; var CanClose: Boolean);
begin
  (* the window stays until the worker has stopped *)
  CanClose := (FWorker = nil) or FWorker.Finished;
  if not CanClose then Job.Cancelled := True;
end;

(* runs Task in a worker thread behind a progress window; True = done,
   False = cancelled or failed (Error set, '' when cancelled) *)
function RunTask(const Title: string; Job: TAiJob; Task: TAiTaskProc; out Error: string): Boolean;
var
  D: TAiProgressDlg;
  W: TAiWorker;
begin
  D := TAiProgressDlg.CreateFor(Title);
  W := TAiWorker.Create(True);
  try
    D.Job := Job;
    Job.OnStatus := D.OnStatus;
    W.FreeOnTerminate := False;
    W.Task := Task;
    W.Job := Job;
    D.FWorker := W;
    W.Start;
    D.ShowModal;
    W.WaitFor;
    Job.OnStatus := nil;
    Error := W.Error;
    Result := (W.Error = '') and not W.WasCancelled;
  finally
    W.Free;
    D.Free;
  end;
end;

(* ImgAi.AiSyncRunner: macro playback and batch jobs on the UI thread get
   the same progress window *)
function AppSyncRunner(Provider: TAiProvider; Req: TAiRequest; Job: TAiJob): TAiResult;
var
  Res: TAiResult;
  Err: string;
  OwnJob: Boolean;
  StatusFwd: TAiStatusEvent;
begin
  if TThread.CurrentThread.ThreadID <> MainThreadID then
    Exit(Provider.Run(Req, Job));
  OwnJob := Job = nil;
  if OwnJob then Job := TAiJob.Create;
  StatusFwd := Job.OnStatus;
  Res := nil;
  try
    if not RunTask('AI: ' + Req.Model.Name, Job,
      procedure(J: TAiJob)
      begin
        Res := Provider.Run(Req, J);
      end, Err) then
    begin
      FreeAndNil(Res);
      if Err = '' then raise EAiCancelled.Create('Cancelled');
      raise EAiError.Create(Err);
    end;
    Result := Res;
  finally
    Job.OnStatus := StatusFwd;
    if OwnJob then Job.Free;
  end;
end;

(* ====================================================================== *)
(* first-use notice                                                       *)
(* ====================================================================== *)

function EnsureCloudNotice: Boolean;
var
  R: Integer;
begin
  if IniBool('CloudNoticeAccepted', False) then Exit(True);
  R := AiMessage('Before you use cloud AI models',
    'Cloud models run on Replicate (replicate.com), a third-party service. When you click Run, ' +
    'FMXPaint uploads the active object''s pixels (and the selection, for models that use a mask) ' +
    'to Replicate, which runs the model and sends the result back. Uploaded images and results ' +
    'are kept by Replicate for a limited time under its own terms and privacy policy.' + sLineBreak +
    ' ' + sLineBreak +
    'Runs cost money: they are billed to the Replicate account of your API token. The run dialog ' +
    'shows the estimated price when it is known; some models (the upscalers) are billed by the ' +
    'size of the result.' + sLineBreak + ' ' + sLineBreak +
    'Nothing is uploaded until you click Run. The local models (marked "local") never upload anything.',
    ['I understand', 'Cancel'], 330);
  Result := R = 0;
  if Result then IniWrite('CloudNoticeAccepted', '1');
end;

(* ====================================================================== *)
(* run dialog                                                             *)
(* ====================================================================== *)

type
  TAiRunDlg = class(TFPDialog)
  private
    FModel: TAiModel;
    FDoc: TImgDocument;
    FBox: TVertScrollBox;
    FCtl: array of TControl;
    FParamIdx: array of Integer;
    FEstimate: TLabel;
    FPlacement: TComboBox;
    FOutput: TComboBox;
    FCustom: Boolean;
    procedure Changed(Sender: TObject);
    procedure DoCloseQuery(Sender: TObject; var CanClose: Boolean);
    procedure SaveClick(Sender: TObject);
  public
    Saved: Boolean;
    constructor CreateFor(M: TAiModel; Doc: TImgDocument; Values: TStrings; Custom: Boolean);
    procedure GetValues(Values: TStrings);
    function Placement: TAiPlacement;
  end;

constructor TAiRunDlg.CreateFor(M: TAiModel; Doc: TImgDocument; Values: TStrings; Custom: Boolean);
var
  I, N: Integer;
  P: TAiParam;
  Y, H: Single;
  L: TLabel;
  E: TEdit;
  Mm: TMemo;
  C: TCheckBox;
  Cb: TComboBox;
  V, Info: string;
  Ch: TStringList;
  K: TAiPlacement;
  O: TAiOutputKind;
  Pr: TAiProvider;
  B: TButton;
begin
  inherited CreateDlg('AI: ' + M.Name, 560, 560);
  FModel := M;
  FDoc := Doc;
  FCustom := Custom;
  Y := 10;
  if M.Description <> '' then
  begin
    AddWrapLabel(Self, M.Description, 16, Y, 528, 36);
    Y := Y + 38;
  end;
  Pr := AiFindProvider(M.Provider);
  if (Pr <> nil) and Pr.IsRemote then
    Info := Format('Runs on %s (%s). The image is uploaded when you click Run.', [Pr.Caption, M.ModelRef])
  else
    Info := 'Runs on this computer (' + M.ModelRef + '). Nothing is uploaded.';
  L := AddWrapLabel(Self, Info, 16, Y, 528, 36);
  L.StyledSettings := L.StyledSettings - [TStyledSetting.FontColor];
  L.TextSettings.FontColor := $FF505050;
  if Length(Info) > 85 then Y := Y + 38 else Y := Y + 24;
  if M.Notice <> '' then
  begin
    L := AddWrapLabel(Self, M.Notice, 16, Y, 528, 36);
    L.StyledSettings := L.StyledSettings - [TStyledSetting.FontColor];
    L.TextSettings.FontColor := $FFB04000;
    Y := Y + 38;
  end;
  FBox := TVertScrollBox.Create(Self);
  FBox.Parent := Self;
  FBox.SetBounds(8, Y, 544, ClientHeight - Y - 150);
  H := 6;
  N := 0;
  Ch := TStringList.Create;
  try
    Ch.Delimiter := '|';
    Ch.StrictDelimiter := True;
    for I := 0 to High(M.Params) do
    begin
      P := M.Params[I];
      if P.Hidden or (P.Kind in [akImage, akImageList]) then Continue;
      V := AiParamValue(P, Values);
      L := TLabel.Create(FBox);
      L.Parent := FBox;
      L.SetBounds(8, H, 160, 22);
      L.Text := P.Caption + IfThen(P.Required, ' *', '');
      L.Hint := P.Description;
      L.ShowHint := P.Description <> '';
      L.HitTest := True;
      case P.Kind of
        akText:
          begin
            Mm := TMemo.Create(FBox);
            Mm.Parent := FBox;
            Mm.SetBounds(172, H, 340, 66);
            Mm.WordWrap := True;
            Mm.Text := V;
            Mm.OnChange := Changed;
            SetLength(FCtl, N + 1);
            FCtl[N] := Mm;
            H := H + 72;
          end;
        akBool:
          begin
            C := TCheckBox.Create(FBox);
            C.Parent := FBox;
            C.SetBounds(172, H, 300, 22);
            C.IsChecked := SameText(V, 'true');
            C.Text := '';
            C.OnChange := Changed;
            SetLength(FCtl, N + 1);
            FCtl[N] := C;
            H := H + 30;
          end;
        akEnum:
          begin
            Cb := TComboBox.Create(FBox);
            Cb.Parent := FBox;
            Cb.SetBounds(172, H, 240, 24);
            Ch.DelimitedText := P.Choices;
            Cb.Items.Assign(Ch);
            Cb.ItemIndex := Cb.Items.IndexOf(V);
            if Cb.ItemIndex < 0 then Cb.ItemIndex := 0;
            Cb.OnChange := Changed;
            SetLength(FCtl, N + 1);
            FCtl[N] := Cb;
            H := H + 30;
          end;
      else
        begin
          E := TEdit.Create(FBox);
          E.Parent := FBox;
          E.SetBounds(172, H, 240, 24);
          E.Text := V;
          E.OnChangeTracking := Changed;
          if (P.Kind in [akNumber, akInteger]) and (P.HasMin or P.HasMax) then
          begin
            L := TLabel.Create(FBox);
            L.Parent := FBox;
            L.SetBounds(418, H, 110, 22);
            L.Text := Format('%s .. %s', [IfThen(P.HasMin, JsonNumStr(P.MinValue), ''),
              IfThen(P.HasMax, JsonNumStr(P.MaxValue), '')]);
          end
          else if P.Default = '' then
            E.TextPrompt := '(optional)';
          SetLength(FCtl, N + 1);
          FCtl[N] := E;
          H := H + 30;
        end;
      end;
      SetLength(FParamIdx, N + 1);
      FParamIdx[N] := I;
      Inc(N);
    end;
  finally
    Ch.Free;
  end;
  if N = 0 then
  begin
    L := TLabel.Create(FBox);
    L.Parent := FBox;
    L.SetBounds(8, H, 400, 22);
    L.Text := 'This model has no settings.';
  end;
  Y := ClientHeight - 140;
  if Custom then
  begin
    AddLabel('Result', 16, Y + 2, 110);
    FOutput := TComboBox.Create(Self);
    FOutput.Parent := Self;
    FOutput.SetBounds(130, Y, 240, 24);
    for O := Low(TAiOutputKind) to High(TAiOutputKind) do FOutput.Items.Add(AiOutputCaption(O));
    FOutput.ItemIndex := Ord(M.Output);
    FOutput.OnChange := Changed;
    Y := Y + 30;
  end;
  AddLabel('Put the result', 16, Y + 2, 110);
  FPlacement := TComboBox.Create(Self);
  FPlacement.Parent := Self;
  FPlacement.SetBounds(130, Y, 300, 24);
  for K := Low(TAiPlacement) to High(TAiPlacement) do FPlacement.Items.Add(AiPlacementCaption(K));
  FPlacement.ItemIndex := Ord(M.Placement);
  Y := Y + 32;
  FEstimate := AddWrapLabel(Self, '', 16, Y, 528, 36);
  AddOkCancel('Run');
  if Custom then
  begin
    B := AddButton('Save as Preset...', 16, ClientHeight - 40, 130);
    B.OnClick := SaveClick;
  end;
  OnCloseQuery := DoCloseQuery;
  Changed(nil);
end;

procedure TAiRunDlg.GetValues(Values: TStrings);
var
  I: Integer;
  P: TAiParam;
  V: string;
begin
  for I := 0 to High(FCtl) do
  begin
    P := FModel.Params[FParamIdx[I]];
    if FCtl[I] is TMemo then V := Trim(TMemo(FCtl[I]).Text)
    else if FCtl[I] is TCheckBox then
    begin
      if TCheckBox(FCtl[I]).IsChecked then V := 'true' else V := 'false';
    end
    else if FCtl[I] is TComboBox then
    begin
      if TComboBox(FCtl[I]).ItemIndex >= 0 then
        V := TComboBox(FCtl[I]).Items[TComboBox(FCtl[I]).ItemIndex]
      else
        V := '';
    end
    else
      V := Trim(TEdit(FCtl[I]).Text);
    Values.Values[P.Name] := V;
    if V = '' then
    begin
      (* keep an explicit empty value (optional input left out) *)
      if Values.IndexOfName(P.Name) < 0 then Values.Add(P.Name + '=');
    end;
  end;
  if FOutput <> nil then FModel.Output := TAiOutputKind(FOutput.ItemIndex);
end;

function TAiRunDlg.Placement: TAiPlacement;
begin
  Result := TAiPlacement(Max(0, FPlacement.ItemIndex));
end;

procedure TAiRunDlg.Changed(Sender: TObject);
var
  V: TStringList;
  Obj: TImgObject;
  Err: string;
begin
  V := TStringList.Create;
  try
    GetValues(V);
    Obj := FDoc.Active;
    FEstimate.Text := AiEstimateText(FModel, V, Obj.Raster.Width, Obj.Raster.Height);
    Err := AiValidateValues(FModel, V);
    if Err <> '' then FEstimate.Text := FEstimate.Text + sLineBreak + Err;
    if FModel.HasSelectionInput and not FDoc.HasSelection then
      FEstimate.Text := FEstimate.Text + sLineBreak + 'No selection: the whole object is used as the mask.';
  finally
    V.Free;
  end;
end;

procedure TAiRunDlg.DoCloseQuery(Sender: TObject; var CanClose: Boolean);
var
  V: TStringList;
  Err: string;
begin
  if ModalResult <> mrOk then Exit;
  V := TStringList.Create;
  try
    GetValues(V);
    Err := AiValidateValues(FModel, V);
  finally
    V.Free;
  end;
  if Err <> '' then
  begin
    AiError(Err);
    CanClose := False;
  end;
end;

procedure TAiRunDlg.SaveClick(Sender: TObject);
var
  S: string;
  M: TAiModel;
  V: TStringList;
  I: Integer;
begin
  S := FModel.Name;
  if not DlgString('Save as Preset', 'Name in the AI menu (All Models...):', S) then Exit;
  S := Trim(S);
  if S = '' then Exit;
  M := FModel.Clone;
  V := TStringList.Create;
  try
    GetValues(V);
    (* the current values become the preset's defaults *)
    for I := 0 to High(M.Params) do
      if not (M.Params[I].Kind in [akImage, akImageList]) then
        M.Params[I].Default := AiParamValue(M.Params[I], V);
    M.Name := S;
    M.Id := 'my-' + MacroSlug(S);
    M.Placement := Placement;
    M.BuiltIn := False;
    AiModels.Add(M);
    try
      AiModels.SaveToFile(AiUserPresetsFile, True);
      Saved := True;
      AiMessage('Saved', Format('Saved "%s" to %s. It is listed under Effects > AI > All Models.',
        [S, AiUserPresetsFile]), ['OK']);
    except
      on E: Exception do AiError('Could not save the presets file: ' + E.Message);
    end;
  finally
    V.Free;
  end;
end;

(* ====================================================================== *)
(* running                                                                *)
(* ====================================================================== *)

function CheckProvider(Host: TFPHost; M: TAiModel): Boolean;
var
  Pr: TAiProvider;
  Why: string;
begin
  Result := False;
  Pr := AiFindProvider(M.Provider);
  if Pr = nil then
  begin
    AiError('This build has no "' + M.Provider + '" provider.');
    Exit;
  end;
  if not Pr.Available(Why) then
  begin
    if AiMessage('AI', Why + sLineBreak + sLineBreak + 'Open AI Settings now?',
      ['AI Settings...', 'Cancel'], 190) = 0 then
      CmdAiSettings(Host);
    if not Pr.Available(Why) then Exit;
  end;
  if (M.Provider = 'onnx') and not FileExists(GOnnx.ModelPath(M)) then
  begin
    if AiMessage('AI', Format('The model file %s is not in %s.' + sLineBreak + sLineBreak +
      'AI Settings can download it (about %d MB) or open the folder.',
      [ExtractFileName(GOnnx.ModelPath(M)), AiModelsDir, M.DownloadMB]),
      ['AI Settings...', 'Cancel'], 190) = 0 then
      CmdAiSettings(Host);
    if not FileExists(GOnnx.ModelPath(M)) then Exit;
  end;
  if Pr.IsRemote and not EnsureCloudNotice then Exit;
  Result := True;
end;

(* the dialog, then the run, then the result into the document *)
procedure RunModel(Host: TFPHost; M: TAiModel; Custom: Boolean);
var
  Doc, NewDoc: TImgDocument;
  D: TAiRunDlg;
  Values: TStringList;
  Pl: TAiPlacement;
  Req: TAiRequest;
  Res: TAiResult;
  Job: TAiJob;
  Err, PS, Title: string;
  P: TMacroParams;
  T0: TDateTime;
  Pr: TAiProvider;
begin
  Doc := Host.Doc;
  if Doc = nil then Exit;
  if GPresetError <> '' then
  begin
    AiError(GPresetError);
    GPresetError := '';
  end;
  if Doc.Active.IsAdjustment then
  begin
    AiError('The active object is an adjustment object. Choose a picture object first.');
    Exit;
  end;
  if not CheckProvider(Host, M) then Exit;
  Values := TStringList.Create;
  Req := nil;
  Res := nil;
  Job := TAiJob.Create;
  P := TMacroParams.Create;
  try
    if GLastValues.IndexOfName(M.Id) >= 0 then
      AiDecodeValues(M, GLastValues.Values[M.Id], Values);
    D := TAiRunDlg.CreateFor(M, Doc, Values, Custom);
    try
      if not D.Execute then Exit;
      D.GetValues(Values);
      Pl := D.Placement;
    finally
      D.Free;
    end;
    PS := AiEncodeValues(M, Values);
    GLastValues.Values[M.Id] := PS;
    if GLastValues.IndexOfName(M.Id) < 0 then GLastValues.Add(M.Id + '=');
    try
      Req := AiBuildRequest(Doc, M, Values);
    except
      on E: EAiError do
      begin
        AiError(E.Message);
        Exit;
      end;
    end;
    Pr := AiFindProvider(M.Provider);
    T0 := Now;
    if not RunTask('AI: ' + M.Name, Job,
      procedure(J: TAiJob)
      begin
        Res := Pr.Run(Req, J);
      end, Err) then
    begin
      FreeAndNil(Res);
      if Err <> '' then AiError(M.Name + ' did not finish:' + sLineBreak + Err)
      else Host.SetStatus(M.Name + ': cancelled');
      Exit;
    end;
    P.SetStr('model', M.Id);
    if PS <> '' then P.SetStr('params', PS);
    if Pl <> M.Placement then P.SetStr('placement', AiPlacementName(Pl));
    if (Pl = apNewDocument) and not (M.Output in [aoCutout, aoMatte]) then
    begin
      (* a new image tab: nothing changes in this document *)
      AiPlaceResult(Doc, Req, Res, Pl, True, NewDoc);
      if NewDoc <> nil then
      begin
        Title := ChangeFileExt(ExtractFileName(Doc.FileName), '');
        if Title = '' then Title := 'Untitled';
        Host.OpenDocument(NewDoc, Title + ' - ' + M.Name);
        MacroRecorder.Add(AiRunCommandId, P);
      end;
    end
    else
    begin
      AiSetPendingResult(AiResultKey(Doc, M.Id, PS), Res);
      Res := nil;     (* owned by the pending slot now *)
      try
        Host.RunCommand(AiRunCommandId, P, 'AI: ' + M.Name);
      finally
        AiClearPendingResult;
      end;
    end;
    Host.SetStatus(Format('%s done in %.1f s%s', [M.Name, (Now - T0) * 86400,
      IfThen(Job.PredictionId <> '', ' (Replicate prediction ' + Job.PredictionId + ')', '')]));
  finally
    P.Free;
    Job.Free;
    Res.Free;
    Req.Free;
    Values.Free;
  end;
end;

procedure AiRunPreset(Host: TFPHost; const Id: string);
var
  M: TAiModel;
begin
  M := AiModels.Find(Id);
  if M = nil then
  begin
    AiError(Format('The AI preset "%s" is missing from %s.', [Id, AiUserPresetsFile]));
    Exit;
  end;
  RunModel(Host, M, False);
end;

(* ai.run "show dialog" steps during interactive playback *)
function AiStepDialog(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams): Boolean;
var
  M: TAiModel;
  D: TAiRunDlg;
  V: TStringList;
begin
  Result := True;
  M := AiModels.Find(P.Str('model'));
  if (M = nil) or (Doc = nil) then Exit;
  V := TStringList.Create;
  try
    AiDecodeValues(M, P.Str('params'), V);
    D := TAiRunDlg.CreateFor(M, Doc, V, False);
    try
      Result := D.Execute;
      if not Result then Exit;
      D.GetValues(V);
      P.SetStr('params', AiEncodeValues(M, V));
      if D.Placement <> M.Placement then P.SetStr('placement', AiPlacementName(D.Placement))
      else P.Remove('placement');
    finally
      D.Free;
    end;
  finally
    V.Free;
  end;
end;

(* ====================================================================== *)
(* Run any Replicate model                                                *)
(* ====================================================================== *)

function AskModelRef(var S: string): Boolean;
var
  D: TFPDialog;
  E: TEdit;
begin
  D := TFPDialog.CreateDlg('Run Any Replicate Model', 520, 170);
  try
    AddWrapLabel(D, 'The model, as owner/name (latest version), owner/name:version, or its ' +
      'replicate.com page. Its inputs are read from Replicate and shown as a form; ' +
      'you can save the form as a preset.', 16, 12, 488, 54);
    E := TFPDialogAccess(D).AddEdit(16, 72, 488, S);
    TFPDialogAccess(D).AddOkCancel('Next');
    Result := D.ShowModal = mrOk;
    if Result then S := Trim(E.Text);
  finally
    D.Free;
  end;
end;

procedure CmdAiRunAny(Host: TFPHost);
var
  S, Err, Ref, Ver: string;
  Job: TAiJob;
  M: TAiModel;
  Existing: TAiModel;
begin
  if Host.Doc = nil then Exit;
  S := IniStr('LastAnyModel', '');
  if not AskModelRef(S) then Exit;
  S := Trim(S);
  if not ParseReplicateRef(S, Ref, Ver) then
  begin
    AiError('Enter the model as owner/name, for example philz1337x/crystal-upscaler.');
    Exit;
  end;
  IniWrite('LastAnyModel', S);
  if not GRep.Available(Err) then
  begin
    if AiMessage('AI', Err + sLineBreak + sLineBreak + 'Open AI Settings now?',
      ['AI Settings...', 'Cancel'], 190) = 0 then
      CmdAiSettings(Host);
    if not GRep.Available(Err) then Exit;
  end;
  M := nil;
  Job := TAiJob.Create;
  try
    if not RunTask('Reading ' + Ref + ' from Replicate', Job,
      procedure(J: TAiJob)
      begin
        J.Status('Reading the model''s input schema...', 30);
        M := GRep.ModelFromApi(S, J);
      end, Err) then
    begin
      FreeAndNil(M);
      if Err <> '' then AiError(Err);
      Exit;
    end;
  finally
    Job.Free;
  end;
  if M.FirstImageParam < 0 then
    AiMessage('AI', M.ModelRef + ' has no image input. It can still run; the result is placed ' +
      'as chosen in the dialog.', ['OK']);
  (* in the list for this session, so ai.run (and a macro) can name it *)
  M.Id := 'replicate-' + MacroSlug(M.ModelRef);
  M.BuiltIn := False;
  Existing := AiModels.Find(M.Id);
  if Existing <> nil then M.Placement := Existing.Placement;
  AiModels.Add(M);
  RunModel(Host, M, True);
end;

(* ====================================================================== *)
(* All models                                                             *)
(* ====================================================================== *)

procedure CmdAiAllModels(Host: TFPHost);
var
  D: TFPDialog;
  LB: TListBox;
  I: Integer;
  M: TAiModel;
  Tag: string;
  Ids: TStringList;
begin
  if Host.Doc = nil then Exit;
  D := TFPDialog.CreateDlg('AI Models', 560, 440);
  Ids := TStringList.Create;
  try
    LB := TListBox.Create(D);
    LB.Parent := D;
    LB.SetBounds(12, 12, 536, 370);
    for I := 0 to AiModels.Count - 1 do
    begin
      M := AiModels[I];
      if M.Provider = 'onnx' then Tag := 'local'
      else if M.BuiltIn then Tag := 'Replicate'
      else Tag := 'Replicate, yours';
      LB.Items.Add(Format('%s  -  %s  (%s)', [StringReplace(M.Name, '&&', '&', [rfReplaceAll]),
        IfThen(M.Category <> '', M.Category, 'Custom'), Tag]));
      Ids.Add(M.Id);
    end;
    if LB.Count > 0 then LB.ItemIndex := 0;
    TFPDialogAccess(D).AddOkCancel('Run...');
    if (D.ShowModal = mrOk) and (LB.ItemIndex >= 0) then
      AiRunPreset(Host, Ids[LB.ItemIndex]);
  finally
    Ids.Free;
    D.Free;
  end;
end;

(* ====================================================================== *)
(* AI Settings                                                            *)
(* ====================================================================== *)

type
  TAiSettingsDlg = class(TFPDialog)
  private
    FHost: TFPHost;
    FToken: TEdit;
    FTokenInfo, FOnnxInfo, FModelsInfo: TLabel;
    FLib: TEdit;
    FDownload: TComboBox;
    FDlIds: TStringList;
    procedure UpdateInfo;
    procedure SaveTokenClick(Sender: TObject);
    procedure RemoveTokenClick(Sender: TObject);
    procedure TestClick(Sender: TObject);
    procedure LibApplyClick(Sender: TObject);
    procedure OpenAiDirClick(Sender: TObject);
    procedure OpenModelsClick(Sender: TObject);
    procedure DownloadClick(Sender: TObject);
    procedure EditPresetsClick(Sender: TObject);
    procedure ReloadPresetsClick(Sender: TObject);
    procedure TokenPageClick(Sender: TObject);
  public
    constructor CreateFor(Host: TFPHost);
    destructor Destroy; override;
  end;

function AddHeading(Parent: TFmxObject; const S: string; Y: Single): TLabel;
begin
  Result := TLabel.Create(Parent);
  Result.Parent := Parent;
  Result.SetBounds(16, Y, 600, 22);
  Result.StyledSettings := Result.StyledSettings - [TStyledSetting.Style];
  Result.TextSettings.Font.Style := [TFontStyle.fsBold];
  Result.Text := S;
end;

constructor TAiSettingsDlg.CreateFor(Host: TFPHost);
var
  Y: Single;
  B: TButton;
  I: Integer;
  M: TAiModel;
begin
  inherited CreateDlg('AI Settings', 660, 660);
  FHost := Host;
  FDlIds := TStringList.Create;
  Y := 10;
  AddHeading(Self, 'Replicate (cloud models)', Y);
  Y := Y + 26;
  AddWrapLabel(Self, 'An API token from your Replicate account (replicate.com > Account > API tokens). ' +
    'It is stored encrypted for your Windows user (DPAPI), never in plain text. ' +
    'REPLICATE_API_TOKEN in the environment is used instead when set.', 16, Y, 628, 48);
  Y := Y + 52;
  AddLabel('API token', 16, Y + 2, 80);
  FToken := AddEdit(100, Y, 330, '');
  FToken.Password := True;
  FToken.TextPrompt := 'r8_...';
  B := AddButton('Save', 438, Y - 2, 64);
  B.OnClick := SaveTokenClick;
  B := AddButton('Remove', 508, Y - 2, 64);
  B.OnClick := RemoveTokenClick;
  B := AddButton('Test', 578, Y - 2, 64);
  B.OnClick := TestClick;
  Y := Y + 32;
  FTokenInfo := AddWrapLabel(Self, '', 16, Y, 512, 36);
  B := AddButton('Get a token...', 538, Y - 4, 106);
  B.OnClick := TokenPageClick;
  Y := Y + 40;

  AddHeading(Self, 'Local models (ONNX Runtime, nothing is uploaded)', Y);
  Y := Y + 26;
  AddWrapLabel(Self,
    'Local background removal needs ONNX Runtime (CPU, x64): download onnxruntime-win-x64-<version>.zip ' +
    'from github.com/microsoft/onnxruntime/releases (or the Microsoft.ML.OnnxRuntime NuGet package) and ' +
    'copy onnxruntime.dll (and onnxruntime_providers_shared.dll) into the AI folder or next to ' +
    'FMXPaint.exe. Recent releases have no 32-bit build: use the 64-bit FMXPaint.', 16, Y, 628, 74);
  Y := Y + 76;
  AddLabel('Library', 16, Y + 2, 80);
  FLib := AddEdit(100, Y, 400, IniStr('OnnxLib', ''));
  FLib.TextPrompt := '(default: ' + AiOnnxLibName + ' in the AI folder or the program folder)';
  B := AddButton('Apply', 508, Y - 2, 64);
  B.OnClick := LibApplyClick;
  B := AddButton('AI folder', 578, Y - 2, 66);
  B.OnClick := OpenAiDirClick;
  Y := Y + 32;
  FOnnxInfo := AddWrapLabel(Self, '', 16, Y, 628, 22);
  Y := Y + 26;
  AddWrapLabel(Self,
    'Models go in the Models folder: u2net.onnx, isnet-general-use.onnx and the BiRefNet lite model, ' +
    'as published for rembg (github.com/danielgatis/rembg/releases, tag v0.0.0).', 16, Y, 628, 38);
  Y := Y + 40;
  FModelsInfo := AddWrapLabel(Self, '', 16, Y, 628, 60);
  Y := Y + 62;
  FDownload := TComboBox.Create(Self);
  FDownload.Parent := Self;
  FDownload.SetBounds(16, Y, 380, 24);
  for I := 0 to AiModels.Count - 1 do
  begin
    M := AiModels[I];
    if (M.Provider = 'onnx') and (M.DownloadUrl <> '') then
    begin
      FDownload.Items.Add(Format('%s (%d MB)', [M.ModelRef, M.DownloadMB]));
      FDlIds.Add(M.Id);
    end;
  end;
  if FDownload.Items.Count > 0 then FDownload.ItemIndex := 0;
  B := AddButton('Download', 404, Y - 2, 90);
  B.OnClick := DownloadClick;
  B := AddButton('Models folder', 500, Y - 2, 110);
  B.OnClick := OpenModelsClick;
  Y := Y + 40;

  AddHeading(Self, 'Presets', Y);
  Y := Y + 26;
  AddWrapLabel(Self, 'The AI menu comes from the shipped presets plus your own file, ' +
    AiUserPresetsFile + ' (JSON; a model with the id of a shipped one replaces it).', 16, Y, 628, 38);
  Y := Y + 42;
  B := AddButton('Edit presets file...', 16, Y, 150);
  B.OnClick := EditPresetsClick;
  B := AddButton('Reload presets', 174, Y, 130);
  B.OnClick := ReloadPresetsClick;

  FOkBtn := AddButton('Close', ClientWidth - 98, ClientHeight - 40, 85, mrOk);
  FOkBtn.Default := True;
  FOkBtn.Cancel := True;
  UpdateInfo;
end;

destructor TAiSettingsDlg.Destroy;
begin
  FDlIds.Free;
  inherited;
end;

procedure TAiSettingsDlg.UpdateInfo;
var
  Why, S: string;
  I, Have: Integer;
  M: TAiModel;
begin
  if GTokenFromEnv then
    FTokenInfo.Text := 'Using REPLICATE_API_TOKEN from the environment.'
  else if GRep.Token <> '' then
    FTokenInfo.Text := 'A token is stored (encrypted) in ' + AiTokenFile + '.'
  else
    FTokenInfo.Text := 'No token yet: cloud models cannot run.';
  if GOnnx.Available(Why) then
    FOnnxInfo.Text := 'ONNX Runtime ' + OnnxVersion + ' is loaded.'
  else
    FOnnxInfo.Text := 'ONNX Runtime: ' + Why;
  S := '';
  Have := 0;
  for I := 0 to AiModels.Count - 1 do
  begin
    M := AiModels[I];
    if M.Provider <> 'onnx' then Continue;
    if FileExists(GOnnx.ModelPath(M)) then
    begin
      S := S + '  [present]  ' + M.ModelRef + sLineBreak;
      Inc(Have);
    end
    else
      S := S + '  [missing]  ' + M.ModelRef + sLineBreak;
  end;
  FModelsInfo.Text := Format('Models folder %s (%d present):', [AiModelsDir, Have]) + sLineBreak + S;
end;

procedure TAiSettingsDlg.SaveTokenClick(Sender: TObject);
var
  T: string;
begin
  T := Trim(FToken.Text);
  if T = '' then
  begin
    AiError('Paste the token into the box first.');
    Exit;
  end;
  try
    AiSaveToken(T);
  except
    on E: Exception do
    begin
      AiError('Could not store the token: ' + E.Message);
      Exit;
    end;
  end;
  FToken.Text := '';
  ApplyToken;
  UpdateInfo;
end;

procedure TAiSettingsDlg.RemoveTokenClick(Sender: TObject);
begin
  AiSaveToken('');
  ApplyToken;
  UpdateInfo;
end;

procedure TAiSettingsDlg.TokenPageClick(Sender: TObject);
begin
  OpenPath('https://replicate.com/account/api-tokens');
end;

procedure TAiSettingsDlg.TestClick(Sender: TObject);
var
  Job: TAiJob;
  Err, Who: string;
begin
  if (Trim(FToken.Text) <> '') and (GRep.Token = '') then SaveTokenClick(nil);
  if not GRep.Available(Err) then
  begin
    AiError(Err);
    Exit;
  end;
  Who := '';
  Job := TAiJob.Create;
  try
    if RunTask('Checking the Replicate token', Job,
      procedure(J: TAiJob)
      var
        Js: TJsonNode;
      begin
        J.Status('Asking Replicate who this token belongs to...', 40);
        Js := GRep.FetchAccount(J);
        try
          Who := Js.GetStr('username', '?');
        finally
          Js.Free;
        end;
      end, Err) then
      AiMessage('Replicate', 'The token works: account "' + Who + '".', ['OK'])
    else if Err <> '' then
      AiError(Err);
  finally
    Job.Free;
  end;
end;

procedure TAiSettingsDlg.LibApplyClick(Sender: TObject);
begin
  IniWrite('OnnxLib', Trim(FLib.Text));
  GOnnx.LibPath := Trim(FLib.Text);
  UpdateInfo;
  if OnnxLoaded and (Trim(FLib.Text) <> '') then
    AiMessage('AI', 'ONNX Runtime is already loaded; a different library is used after restarting FMXPaint.', ['OK']);
end;

procedure TAiSettingsDlg.OpenAiDirClick(Sender: TObject);
begin
  OpenPath(AiDir);
end;

procedure TAiSettingsDlg.OpenModelsClick(Sender: TObject);
begin
  OpenPath(AiModelsDir);
end;

type
  TDlWatch = class
  public
    Job: TAiJob;
    Total: Int64;
    procedure OnData(const Sender: TObject; AContentLength, AReadCount: Int64; var AAbort: Boolean);
  end;

procedure TDlWatch.OnData(const Sender: TObject; AContentLength, AReadCount: Int64;
  var AAbort: Boolean);
begin
  if AContentLength > 0 then Total := AContentLength;
  if Total > 0 then
    Job.Status(Format('%d of %d MB', [AReadCount div 1048576, Total div 1048576]),
      Min(99, AReadCount * 100 div Total));
  if Job.Cancelled then AAbort := True;
end;

procedure TAiSettingsDlg.DownloadClick(Sender: TObject);
var
  M: TAiModel;
  Job: TAiJob;
  Err, Dest: string;
begin
  if FDownload.ItemIndex < 0 then Exit;
  M := AiModels.Find(FDlIds[FDownload.ItemIndex]);
  if M = nil then Exit;
  Dest := GOnnx.ModelPath(M);
  if AiMessage('Download model', Format('Download %s (about %d MB) from' + sLineBreak + '%s' +
    sLineBreak + 'into' + sLineBreak + '%s ?', [M.ModelRef, M.DownloadMB, M.DownloadUrl, Dest]),
    ['Download', 'Cancel'], 220) <> 0 then Exit;
  Job := TAiJob.Create;
  try
    if not RunTask('Downloading ' + M.ModelRef, Job,
      procedure(J: TAiJob)
      var
        C: THTTPClient;
        F: TFileStream;
        R: IHTTPResponse;
        Tmp, Md5: string;
        Total: Int64;
        W: TDlWatch;
      begin
        Tmp := Dest + '.part';
        Total := Int64(M.DownloadMB) * 1024 * 1024;
        C := THTTPClient.Create;
        W := TDlWatch.Create;
        F := TFileStream.Create(Tmp, fmCreate);
        try
          C.HandleRedirects := True;
          AiApplyProxy(C, M.DownloadUrl);
          W.Job := J;
          W.Total := Total;
          C.OnReceiveData := W.OnData;
          R := C.Get(M.DownloadUrl, F);
          if R.StatusCode <> 200 then
            raise EAiError.CreateFmt('The download failed (HTTP %d)', [R.StatusCode]);
        finally
          F.Free;
          C.Free;
          W.Free;
        end;
        if J.Cancelled then
        begin
          System.SysUtils.DeleteFile(Tmp);
          raise EAiCancelled.Create('Cancelled');
        end;
        if M.DownloadMd5 <> '' then
        begin
          J.Status('Checking the file...', 99);
          Md5 := LowerCase(THashMD5.GetHashStringFromFile(Tmp));
          if Md5 <> M.DownloadMd5 then
          begin
            System.SysUtils.DeleteFile(Tmp);
            raise EAiError.Create('The downloaded file is damaged (checksum mismatch); try again.');
          end;
        end;
        if FileExists(Dest) then System.SysUtils.DeleteFile(Dest);
        if not RenameFile(Tmp, Dest) then raise EAiError.Create('Cannot write ' + Dest);
      end, Err) then
    begin
      if Err <> '' then AiError(Err);
      System.SysUtils.DeleteFile(Dest + '.part');
    end;
  finally
    Job.Free;
  end;
  UpdateInfo;
end;

procedure TAiSettingsDlg.EditPresetsClick(Sender: TObject);
var
  L: TAiModelList;
begin
  if not FileExists(AiUserPresetsFile) then
  begin
    (* start the user's file with one example to copy from *)
    L := TAiModelList.Create;
    try
      L.LoadFromText(AiDefaultPresetsText);
      while L.Count > 1 do L.Delete(L.Count - 1);
      L[0].Id := 'my-remove-bg';
      L[0].Name := 'My Background Removal';
      L.SaveToFile(AiUserPresetsFile);
    finally
      L.Free;
    end;
  end;
  OpenPath(AiUserPresetsFile);
end;

procedure TAiSettingsDlg.ReloadPresetsClick(Sender: TObject);
begin
  ReloadPresets;
  if GPresetError <> '' then
  begin
    AiError(GPresetError);
    GPresetError := '';
  end
  else
    AiMessage('AI', Format('%d models loaded. New ones are under Effects > AI > All Models.',
      [AiModels.Count]), ['OK']);
  UpdateInfo;
end;

procedure CmdAiSettings(Host: TFPHost);
var
  D: TAiSettingsDlg;
begin
  D := TAiSettingsDlg.CreateFor(Host);
  try
    D.ShowModal;
  finally
    D.Free;
  end;
end;

(* ====================================================================== *)
(* menu                                                                   *)
(* ====================================================================== *)

procedure CmdNothing(Host: TFPHost);
begin
end;

procedure CmdRemoveBgFast(Host: TFPHost);
begin
  AiRunPreset(Host, 'remove-bg-fast');
end;

procedure CmdRemoveBgHq(Host: TFPHost);
begin
  AiRunPreset(Host, 'remove-bg-hq');
end;

procedure CmdRemoveBgLocal(Host: TFPHost);
begin
  AiRunPreset(Host, 'local-remove-bg');
end;

procedure CmdUpscale(Host: TFPHost);
begin
  AiRunPreset(Host, 'upscale');
end;

procedure CmdEnhanceUpscale(Host: TFPHost);
begin
  AiRunPreset(Host, 'enhance-upscale');
end;

procedure CmdFaceRestore(Host: TFPHost);
begin
  AiRunPreset(Host, 'face-restore');
end;

procedure CmdColorize(Host: TFPHost);
begin
  AiRunPreset(Host, 'colorize');
end;

procedure CmdDepthMap(Host: TFPHost);
begin
  AiRunPreset(Host, 'depth-map');
end;

procedure CmdGenerativeFill(Host: TFPHost);
begin
  AiRunPreset(Host, 'generative-fill');
end;

procedure CmdEditPrompt(Host: TFPHost);
begin
  AiRunPreset(Host, 'edit-prompt');
end;

procedure InitAi;
begin
  OnnxLibLoader := AiOnnxLoader;
  GRep := TReplicateProvider.Create(THttpAiTransport.Create);
  GRep.PreferWaitSec := StrToIntDef(IniStr('PreferWait', '5'), 5);
  GRep.TimeoutSec := StrToIntDef(IniStr('TimeoutSec', '600'), 600);
  (* ai.ini [AI] BaseUrl= : another endpoint with the same API (a gateway
     or a local test server) *)
  if IniStr('BaseUrl', '') <> '' then GRep.BaseUrl := IniStr('BaseUrl', '');
  ApplyToken;
  AiRegisterProvider(GRep);
  GOnnx := TOnnxProvider.Create;
  GOnnx.ModelsDir := AiModelsDir;
  GOnnx.LibPath := IniStr('OnnxLib', '');
  AiRegisterProvider(GOnnx);
  ReloadPresets;
  AiSyncRunner := AppSyncRunner;
  SetMacroCommandDialog(AiRunCommandId, AiStepDialog);
  GLastValues := TStringList.Create;
end;

initialization
  InitAi;
  RegisterCommand('Effects', 'AI', 'Remove Background...', 0, fnDoc, CmdRemoveBgFast);
  RegisterCommand('Effects', 'AI', 'Remove Background (High Quality)...', 0, fnDoc, CmdRemoveBgHq);
  RegisterCommand('Effects', 'AI', 'Remove Background (Local)...', 0, fnDoc, CmdRemoveBgLocal);
  RegisterCommand('Effects', 'AI', '-', 0, fnNone, CmdNothing);
  RegisterCommand('Effects', 'AI', 'Upscale...', 0, fnDoc, CmdUpscale);
  RegisterCommand('Effects', 'AI', 'Enhance && Upscale...', 0, fnDoc, CmdEnhanceUpscale);
  RegisterCommand('Effects', 'AI', 'Restore Faces...', 0, fnDoc, CmdFaceRestore);
  RegisterCommand('Effects', 'AI', 'Colourise...', 0, fnDoc, CmdColorize);
  RegisterCommand('Effects', 'AI', 'Depth Map...', 0, fnDoc, CmdDepthMap);
  RegisterCommand('Effects', 'AI', '-', 0, fnNone, CmdNothing);
  RegisterCommand('Effects', 'AI', 'Generative Fill...', 0, fnDoc, CmdGenerativeFill);
  RegisterCommand('Effects', 'AI', 'Edit with a Prompt...', 0, fnDoc, CmdEditPrompt);
  RegisterCommand('Effects', 'AI', '-', 0, fnNone, CmdNothing);
  RegisterCommand('Effects', 'AI', 'All Models...', 0, fnDoc, CmdAiAllModels);
  RegisterCommand('Effects', 'AI', 'Run Any Replicate Model...', 0, fnDoc, CmdAiRunAny);
  RegisterCommand('Effects', 'AI', 'AI Settings...', 0, fnNone, CmdAiSettings);

finalization
  GLastValues.Free;

end.
