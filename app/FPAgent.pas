unit FPAgent;

(*
  FMXPaint - the Agent panel: type what you want done ("make the sky bluer
  and remove the background") and a language model does it with
  FMXPaint's own commands.

  The engine is ImgAgent (tools from the macro registry, the loop, the
  confirmation policy). The model is reached through any gateway that
  speaks the OpenAI Responses API (POST <gateway>/v1/responses with
  client-supplied tools), such as PasClaw's. This unit adds
  - chat21: the "Ask the agent" prompt bar along the bottom of the window
    (Ctrl+K; Enter sends, Shift+Enter adds a line, Esc back to the image;
    Send / Stop and the agent's status at its right) and the agent column
    at the far right (View > Agent shows or hides it; collapses to a thin
    strip; its width and state are kept in agent.ini): the transcript with
    one row per tool call, Undo agent changes (everything since the turn
    started), New and Settings; the model's answers stream in as they are
    written and are drawn as Markdown (FPMarkdown: headings, lists, code,
    tables, links that open in the browser); the text of a row can be
    selected and copied; right-click a row to copy it
  - the worker thread: network calls run there; every tool call runs on
    the UI thread (TThread.Synchronize) through the host's command
    runner, so it is one undo step and records into a macro being
    recorded; inspection tools read the document there too
  - the confirmation prompt (delete, merge, flatten, resize / crop, mode
    and bit-depth changes, paid AI models with their price)
  - Agent Settings: gateway URL, gateway token (stored encrypted with
    DPAPI like the Replicate token; PASCLAW_GATEWAY_TOKEN in the
    environment wins), model ('' = the gateway's default) and step cap.
*)

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  System.IniFiles,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.StdCtrls, FMX.Edit,
  FMX.Layouts, FMX.Memo, FMX.Memo.Types, FMX.Objects, FMX.ScrollBox, FMX.SpinBox,
  FMX.TextLayout, FMX.Menus, System.Generics.Collections,
  ImgCore, ImgMarkdown, FPMarkdown, ImgMacro, ImgUndo, ImgAi, ImgAiReplicate, ImgAgent,
  FPDialogs, FPPlugins, FPAiNet;

procedure CmdAgentPanel(Host: TFPHost);
procedure CmdAgentSettings(Host: TFPHost);
(* chat21: the prompt bar (bottom) and the agent column (far right), built
   into the main window once; the bar focused (Ctrl+K) *)
procedure AgentBuildUi(Host: TFPHost; Form: TCommonCustomForm);
procedure AgentFocusPrompt;

implementation

const
  (* in the common UI fonts (Tahoma, Segoe UI), unlike U+2713 / U+2717 *)
  CheckMark = #$221A;
  CrossMark = #$00D7;
  StopMark = #$00D7;

(* ====================================================================== *)
(* settings                                                               *)
(* ====================================================================== *)

function IniName: string;
begin
  Result := AiDir + 'agent.ini';
end;

function GatewayTokenFile: string;
begin
  Result := AiDir + 'gateway.token';
end;

function ReadSetting(const Key, Def: string): string;
var
  Ini: TMemIniFile;
begin
  Ini := TMemIniFile.Create(IniName);
  try
    Result := Ini.ReadString('Agent', Key, Def);
  finally
    Ini.Free;
  end;
end;

procedure WriteSetting(const Key, Value: string);
var
  Ini: TMemIniFile;
begin
  Ini := TMemIniFile.Create(IniName);
  try
    Ini.WriteString('Agent', Key, Value);
    Ini.UpdateFile;
  finally
    Ini.Free;
  end;
end;

function SettingUrl: string;
begin
  Result := ReadSetting('GatewayUrl', AgentDefaultUrl);
  if Trim(Result) = '' then Result := AgentDefaultUrl;
end;

function SettingSteps: Integer;
begin
  Result := EnsureRange(StrToIntDef(ReadSetting('MaxSteps', IntToStr(AgentDefaultMaxSteps)),
    AgentDefaultMaxSteps), 1, 200);
end;

function LoadGatewayToken(out FromEnv: Boolean): string;
begin
  Result := AiLoadSecret(GatewayTokenFile, 'PASCLAW_GATEWAY_TOKEN', FromEnv);
end;

(* ---- chat21: "set up" = Agent Settings was saved once, or a gateway
   token is there (stored, or PASCLAW_GATEWAY_TOKEN); before that the
   first message opens Agent Settings ---- *)
function AgentConfigured: Boolean;
var
  Ini: TMemIniFile;
  FromEnv: Boolean;
begin
  Ini := TMemIniFile.Create(IniName);
  try
    Result := Ini.ValueExists('Agent', 'GatewayUrl');
  finally
    Ini.Free;
  end;
  if not Result then Result := LoadGatewayToken(FromEnv) <> '';
end;

(* Agent Settings; True when saved. FirstUse: opened by the first message *)
function AgentSettingsDialog(FirstUse: Boolean): Boolean; forward;
(* ---- end chat21 ---- *)

(* ====================================================================== *)
(* small dialogs                                                          *)
(* ====================================================================== *)

type
  TAgentDlg = class(TFPDialog);

function WrapLabel(Parent: TFmxObject; const AText: string; X, Y, W, H: Single): TLabel;
begin
  Result := TLabel.Create(Parent);
  Result.Parent := Parent;
  Result.SetBounds(X, Y, W, H);
  Result.AutoSize := False;
  Result.WordWrap := True;
  Result.TextSettings.VertAlign := TTextAlign.Leading;
  Result.Text := AText;
end;

(* Buttons like ['Allow', 'Decline']; the index clicked, -1 = closed *)
function AskUser(const Title, Text: string; const Buttons: array of string): Integer;
var
  D: TAgentDlg;
  I, N: Integer;
  B: TButton;
  R: TModalResult;
begin
  N := Length(Buttons);
  D := TAgentDlg.CreateDlg(Title, 460, 150 + (Length(Text) div 64) * 18);
  try
    WrapLabel(D, Text, 16, 14, 428, D.ClientHeight - 66);
    for I := 0 to N - 1 do
    begin
      B := TButton.Create(D);
      B.Parent := D;
      B.SetBounds(D.ClientWidth - (N - I) * 104 - 6, D.ClientHeight - 42, 96, 28);
      B.Text := Buttons[I];
      B.ModalResult := 100 + I;
      if I = N - 1 then B.Cancel := True;
    end;
    R := D.ShowModal;
    if R >= 100 then Result := R - 100 else Result := -1;
  finally
    D.Free;
  end;
end;

(* ====================================================================== *)
(* the host the engine sees                                               *)
(* ====================================================================== *)

type
  TAppAgentHost = class(TAgentHost)
  public
    Host: TFPHost;
    Applied: Integer;      (* commands run in the current turn *)
    function Doc: TImgDocument; override;
    procedure RunCommand(const Id: string; P: TMacroParams; const UndoName: string); override;
    function Confirm(const Title, Question: string): Boolean; override;
  end;

function TAppAgentHost.Doc: TImgDocument;
begin
  Result := Host.Doc;
end;

procedure TAppAgentHost.RunCommand(const Id: string; P: TMacroParams; const UndoName: string);
var
  Ok: Boolean;
begin
  HostCommandErrorsRaise := True;
  try
    Ok := Host.RunCommand(Id, P, UndoName);
  finally
    HostCommandErrorsRaise := False;
  end;
  if not Ok then raise EAgentError.Create('no image is open');
  Inc(Applied);
end;

function TAppAgentHost.Confirm(const Title, Question: string): Boolean;
begin
  Result := AskUser('Agent: ' + Title, 'The agent wants to do this:' + sLineBreak + sLineBreak +
    Question, ['Allow', 'Decline']) = 0;
end;

(* ====================================================================== *)
(* the column, the prompt bar and the controller                          *)
(* ====================================================================== *)

type
  TRowKind = (rkUser, rkAssistant, rkTool, rkError, rkInfo);

  (* one transcript row: its box and either a label or a Markdown view *)
  TAgentRow = class
  public
    Kind: TRowKind;
    Text: string;       (* as shown (a tool row with its mark) *)
    Box: TRectangle;
    Lbl: TLabel;
    Md: TMdView;
    Btn: TButton;       (* chat21: "Settings..." in a connection error's row *)
  end;

  (* ---- chat21: the conversation, in the agent column ---- *)
  TAgentPanel = class(TLayout)
  private
    FHost: TFPHost;
    FScroll: TVertScrollBox;
    FRowList: TObjectList<TAgentRow>;
    FMenu: TPopupMenu;
    FMenuRow: TAgentRow;
    FMenuCode: string;
    FMiCopySel, FMiCopy, FMiCopyText, FMiCopyCode: TMenuItem;
    FStreamRow: TAgentRow;     (* the answer streaming in, nil = none *)
    FStreamSeq: Integer;       (* the request it belongs to, -1 = none *)
    FPull: TTimer;             (* takes the streamed text every 70 ms *)
  private
    procedure RowResize(Sender: TObject);
    procedure MeasureRow(Row: TAgentRow; W: Single);
    procedure RowMouseUp(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Single);
    procedure MdContext(Sender: TObject; const X, Y: Single);
    procedure ShowRowMenu(Row: TAgentRow; Ctl: TControl; X, Y: Single; const Code: string);
    procedure MenuCopySel(Sender: TObject);
    procedure MenuCopy(Sender: TObject);
    procedure MenuCopyText(Sender: TObject);
    procedure MenuCopyCode(Sender: TObject);
    function AtBottom: Boolean;
    procedure ScrollToEnd;
    procedure PullTick(Sender: TObject);
  private
    FUndo, FNew, FSettings, FCollapse: TButton;
    FRows: Integer;
    procedure UndoClick(Sender: TObject);
    procedure NewClick(Sender: TObject);
    procedure SettingsClick(Sender: TObject);
    procedure CollapseClick(Sender: TObject);
  public
    constructor CreatePanel(AOwner: TComponent; AHost: TFPHost);
    destructor Destroy; override;
    function AddRow(Kind: TRowKind; const Text: string; Status: TAgentToolStatus = tsOk): TAgentRow;
    (* chat21: an error row with a "Settings..." button *)
    procedure AddSettingsError(const Text: string);
    procedure ErrorSettingsClick(Sender: TObject);
    procedure ClearRows;
    procedure SetStatus(const S: string);
    procedure UpdateButtons;
    (* streaming: a request began (Seq), text came, the answer is final *)
    procedure StreamBegin(Seq: Integer);
    procedure StreamPull;
    procedure StreamFinal(Seq: Integer; const Text: string);
    procedure StreamEnd;
  end;

  (* the one-line "Ask the agent" bar along the bottom of the window *)
  TAgentPromptBar = class(TRectangle)
  private
    FHost: TFPHost;
    FInput: TMemo;
    FSend: TButton;
    FStatus: TLabel;
    FLineH: Single;
    FLast: string;        (* chat21: the last message sent *)
    FPrompt: TText;   (* layout21: own hint text where TMemo draws no TextPrompt *)
    procedure UpdatePrompt; (* layout21 *)
    procedure InputResize(Sender: TObject); (* layout21 *)
    procedure SendClick(Sender: TObject);
    procedure InputKeyDown(Sender: TObject; var Key: Word; var KeyChar: Char; Shift: TShiftState);
    procedure InputChange(Sender: TObject);
    procedure BarResize(Sender: TObject);
  public
    constructor CreateBar(AOwner: TComponent; AHost: TFPHost);
    procedure Fit;
    procedure SetStatus(const S: string);
    procedure UpdateButtons;
    procedure FocusInput;
    procedure RestoreLast;   (* chat21 *)
  end;

  TAgentColumn = class;

  (* chat21: the column's left edge, dragged to resize it (the column's own
     child, so no alignment order between siblings can put it elsewhere) *)
  TColumnGrip = class(TRectangle)
  private
    FColumn: TAgentColumn;
    FDragging: Boolean;
    FDownX, FStartW, FMaxW: Single;
  protected
    procedure MouseDown(Button: TMouseButton; Shift: TShiftState; X, Y: Single); override;
    procedure MouseMove(Shift: TShiftState; X, Y: Single); override;
    procedure MouseUp(Button: TMouseButton; Shift: TShiftState; X, Y: Single); override;
    procedure Paint; override;
  end;

  (* the column at the far right: the conversation, or a thin strip *)
  TAgentColumn = class(TRectangle)
  private
    FHost: TFPHost;
    FForm: TCommonCustomForm;
    FPanel: TAgentPanel;
    FStrip: TRectangle;
    FGrip: TColumnGrip;
    FOpen: Boolean;
    FAuto: Boolean;           (* collapsed because the window got too small *)
    FOpenWidth: Single;
    FSavedWidth: Single;
    FSavedOpen: Boolean;
    FTick: TTimer;            (* the buttons follow the document *)
    procedure TickTimer(Sender: TObject);
    procedure StripClick(Sender: TObject);
    procedure ColumnResize(Sender: TObject);
    procedure GripDone;
    function CanvasWidth: Single;
  public
    constructor CreateColumn(AForm: TCommonCustomForm; AHost: TFPHost);
    procedure SetOpen(AOpen: Boolean; Auto: Boolean = False);
    procedure CheckFit;
    procedure SaveState;
    property IsOpen: Boolean read FOpen;
  end;
  (* ---- end chat21 ---- *)

  TAgentController = class;

  TAgentWorker = class(TThread)
  protected
    procedure Execute; override;
  public
    Owner: TAgentController;
    Text: string;
    Outcome: TAgentOutcome;
    Info: string;
    Raised: Boolean;   (* chat21: the request raised (e.g. a malformed URL) *)
  end;

  TAgentController = class
  private
    FSession: TAgentSession;
    FAgentHost: TAppAgentHost;
    FJob: TAiJob;
    FWorker: TAgentWorker;
    FTurnDoc: TImgDocument;
    FTurnUndo: Integer;      (* Undo.CurrentIndex when the turn started *)
    FTurnApplied: Integer;
    FCanRevert: Boolean;
    (* ---- chat21: streamed text, from the worker to the UI ---- *)
    FLock: TObject;
    FBuf: string;            (* text not yet shown *)
    FBufSeq: Integer;        (* the request FBuf belongs to *)
    FWorkerSeq: Integer;     (* the worker's current request *)
    procedure SessionDelta(Sender: TAgentSession; const Delta: string);
    (* ---- end chat21 ---- *)
    procedure SessionEvent(Sender: TAgentSession; Kind: TAgentEventKind; const Text: string;
      Status: TAgentToolStatus);
    function SessionDispatch(Sender: TAgentSession; const Call: TAgentToolCall;
      out Status: TAgentToolStatus; out Summary: string): string;
    procedure WorkerDone(Sender: TObject);
  public
    Host: TFPHost;
    constructor Create(AHost: TFPHost);
    destructor Destroy; override;
    function Running: Boolean;
    function CanRevert: Boolean;
    procedure Send(const Text: string);
    procedure Stop;
    procedure NewConversation;
    procedure RevertTurn;
    (* the streamed text for request Seq so far (taken) *)
    function TakeText(Seq: Integer): string;
  end;

var
  GPanel: TAgentPanel = nil;
  GBar: TAgentPromptBar = nil;      (* chat21 *)
  GColumn: TAgentColumn = nil;      (* chat21 *)
  GAgent: TAgentController = nil;

function Agent(Host: TFPHost): TAgentController;
begin
  if GAgent = nil then GAgent := TAgentController.Create(Host);
  Result := GAgent;
end;

(* the status: in the prompt bar (chat21) *)
procedure ShowStatus(const S: string);
begin
  if GBar <> nil then GBar.SetStatus(S);
end;

procedure UpdateAllButtons;
begin
  if GPanel <> nil then GPanel.UpdateButtons;
  if GBar <> nil then GBar.UpdateButtons;
end;

{ TAgentWorker }

procedure TAgentWorker.Execute;
begin
  try
    Outcome := Owner.FSession.RunTurn(Text, Owner.FJob, Info);
  except
    on E: Exception do
    begin
      Outcome := aoError;
      Info := 'The request failed: ' + E.Message;
      Raised := True; (* chat21 *)
    end;
  end;
end;

{ TAgentController }

constructor TAgentController.Create(AHost: TFPHost);
begin
  inherited Create;
  Host := AHost;
  FLock := TObject.Create;
  FAgentHost := TAppAgentHost.Create;
  FAgentHost.Host := AHost;
  FSession := TAgentSession.Create(THttpAiTransport.Create);
  FSession.OnEvent := SessionEvent;
  FSession.OnDispatch := SessionDispatch;
  FSession.OnDelta := SessionDelta;   (* chat21 *)
  FSession.Stream := True;            (* chat21: answers stream in *)
end;

destructor TAgentController.Destroy;
begin
  FSession.Free;
  FAgentHost.Free;
  FJob.Free;
  FLock.Free;
  inherited;
end;

function TAgentController.Running: Boolean;
begin
  Result := FWorker <> nil;
end;

function TAgentController.CanRevert: Boolean;
begin
  Result := FCanRevert and not Running and (FTurnApplied > 0) and (Host.Doc <> nil) and
    (Host.Doc = FTurnDoc) and (Host.Undo <> nil) and (Host.Undo.CurrentIndex > FTurnUndo);
end;

procedure TAgentController.Send(const Text: string);
var
  FromEnv: Boolean;
begin
  if Running or (Trim(Text) = '') then Exit;
  FSession.BaseUrl := SettingUrl;
  FSession.Token := LoadGatewayToken(FromEnv);
  FSession.Model := Trim(ReadSetting('Model', ''));
  FSession.MaxSteps := SettingSteps;
  (* plug-ins and AI presets may have changed since the last turn *)
  FSession.Tools.Build;
  FTurnDoc := Host.Doc;
  if (FTurnDoc <> nil) and (Host.Undo <> nil) then FTurnUndo := Host.Undo.CurrentIndex
  else FTurnUndo := 0;
  FTurnApplied := 0;
  FAgentHost.Applied := 0;
  FCanRevert := True;
  FreeAndNil(FJob);
  FJob := TAiJob.Create;
  TMonitor.Enter(FLock);
  try
    FBuf := '';
    FBufSeq := -1;
  finally
    TMonitor.Exit(FLock);
  end;
  FWorker := TAgentWorker.Create(True);
  FWorker.FreeOnTerminate := True;
  FWorker.Owner := Self;
  FWorker.Text := Text;
  FWorker.OnTerminate := WorkerDone;
  FWorker.Start;
end;

procedure TAgentController.Stop;
begin
  if FJob <> nil then FJob.Cancelled := True;
  AiMacroCancel := True;   (* an AI model the agent started stops too *)
end;

procedure TAgentController.NewConversation;
begin
  if Running then Exit;
  FSession.Reset;
  FCanRevert := False;
end;

procedure TAgentController.RevertTurn;
begin
  if not CanRevert then Exit;
  (* everything since the turn started, the user's own edits made
     meanwhile included *)
  Host.Undo.RevertTo(FTurnUndo);
  Host.DocChanged;
  FCanRevert := False;
end;

(* ---- chat21: on the worker's thread; the UI takes it in StreamPull ---- *)
procedure TAgentController.SessionDelta(Sender: TAgentSession; const Delta: string);
begin
  TMonitor.Enter(FLock);
  try
    if FBufSeq <> FWorkerSeq then
    begin
      FBufSeq := FWorkerSeq;
      FBuf := '';
    end;
    FBuf := FBuf + Delta;
  finally
    TMonitor.Exit(FLock);
  end;
end;

function TAgentController.TakeText(Seq: Integer): string;
begin
  Result := '';
  TMonitor.Enter(FLock);
  try
    if FBufSeq = Seq then
    begin
      Result := FBuf;
      FBuf := '';
    end;
  finally
    TMonitor.Exit(FLock);
  end;
end;
(* ---- end chat21 ---- *)

procedure TAgentController.SessionEvent(Sender: TAgentSession; Kind: TAgentEventKind;
  const Text: string; Status: TAgentToolStatus);
var
  K: TAgentEventKind;
  T: string;
  St: TAgentToolStatus;
  Seq: Integer;
begin
  K := Kind;
  T := Text;
  St := Status;
  if K = aeRequest then Inc(FWorkerSeq); (* chat21: on the worker's thread *)
  Seq := FWorkerSeq;
  TThread.Queue(nil,
    procedure
    begin
      case K of
        aeRequest:
          begin
            ShowStatus('Thinking (' + T + ')...');
            if GPanel <> nil then GPanel.StreamBegin(Seq);
          end;
        aeAssistant: if GPanel <> nil then GPanel.StreamFinal(Seq, T);
        aeToolStart: ShowStatus('Running ' + T + '...');
        aeToolDone: if GPanel <> nil then GPanel.AddRow(rkTool, T, St);
        aeError: ;   (* shown when the turn ends *)
      end;
    end);
end;

function TAgentController.SessionDispatch(Sender: TAgentSession; const Call: TAgentToolCall;
  out Status: TAgentToolStatus; out Summary: string): string;
var
  R, S, N, A: string;
  St: TAgentToolStatus;
  Tools: TAgentToolList;
  AH: TAppAgentHost;
begin
  R := '';
  S := Call.Name;
  St := tsError;
  N := Call.Name;
  A := Call.Arguments;
  Tools := FSession.Tools;
  AH := FAgentHost;
  TThread.Synchronize(nil,
    procedure
    begin
      R := AgentExecuteTool(AH, Tools, N, A, St, S);
    end);
  Status := St;
  Summary := S;
  Result := R;
end;

procedure TAgentController.WorkerDone(Sender: TObject);
var
  W: TAgentWorker;
begin
  W := FWorker;
  FWorker := nil;
  FTurnApplied := FAgentHost.Applied;
  AiMacroCancel := False;
  if GPanel <> nil then
  begin
    GPanel.StreamEnd;
    case W.Outcome of
      aoDone: if W.Info = '' then GPanel.AddRow(rkInfo, '(no answer)');
      aoCancelled: GPanel.AddRow(rkInfo, 'Stopped.');
      aoStepCap: GPanel.AddRow(rkError, W.Info);
      (* chat21: not reached, or the token/URL refused: a way to fix it *)
      aoError:
        if W.Raised or (FSession.LastHttpStatus = 0) or (FSession.LastHttpStatus = 401) or
          (FSession.LastHttpStatus = 403) or (FSession.LastHttpStatus = 404) then GPanel.AddSettingsError(W.Info)
        else GPanel.AddRow(rkError, W.Info);
    end;
  end;
  if FTurnApplied > 0 then
    ShowStatus(Format('%d undo step(s) in the last request', [FTurnApplied]))
  else
    ShowStatus('');
  UpdateAllButtons;
end;

{ TAgentPanel }

function MakeButton(Parent: TFmxObject; const Text: string; W: Single; Align: TAlignLayout;
  Click: TNotifyEvent): TButton;
begin
  Result := TButton.Create(Parent);
  Result.Parent := Parent;
  Result.Align := Align;
  Result.Width := W;
  Result.Height := 26;
  Result.Text := Text;
  Result.Margins.Rect := RectF(1, 1, 1, 1);
  Result.OnClick := Click;
end;

constructor TAgentPanel.CreatePanel(AOwner: TComponent; AHost: TFPHost);
var
  Top: TLayout;
  L: TLabel;
begin
  inherited Create(AOwner);
  FHost := AHost;
  FStreamSeq := -1;
  FRowList := TObjectList<TAgentRow>.Create(True);
  FMenu := TPopupMenu.Create(Self);
  FMenu.Parent := Self;
  (* ---- chat21: the selection first, then the ui20 items ---- *)
  FMiCopySel := TMenuItem.Create(FMenu);
  FMiCopySel.Text := 'Copy';
  FMiCopySel.OnClick := MenuCopySel;
  FMenu.AddObject(FMiCopySel);
  FMiCopy := TMenuItem.Create(FMenu);
  FMiCopy.Text := 'Copy';
  FMiCopy.OnClick := MenuCopy;
  FMenu.AddObject(FMiCopy);
  FMiCopyText := TMenuItem.Create(FMenu);
  FMiCopyText.Text := 'Copy as plain text';
  FMiCopyText.OnClick := MenuCopyText;
  FMenu.AddObject(FMiCopyText);
  FMiCopyCode := TMenuItem.Create(FMenu);
  FMiCopyCode.Text := 'Copy code block';
  FMiCopyCode.OnClick := MenuCopyCode;
  FMenu.AddObject(FMiCopyCode);
  Top := TLayout.Create(Self);
  Top.Parent := Self;
  Top.Align := TAlignLayout.Top;
  Top.Height := 50;
  L := TLabel.Create(Top);
  L.Parent := Top;
  L.Align := TAlignLayout.Top;
  L.Height := 20;
  L.Text := '  Agent';
  L.Margins.Rect := RectF(0, 1, 0, 0);
  FCollapse := MakeButton(L, #$00BB, 24, TAlignLayout.Right, CollapseClick);
  FCollapse.Height := 20;
  FCollapse.Hint := 'Collapse the agent column';
  FCollapse.ShowHint := True;
  FNew := MakeButton(Top, 'New', 46, TAlignLayout.None, NewClick);
  FNew.SetBounds(2, 22, 46, 26);
  FUndo := MakeButton(Top, 'Undo agent changes', 128, TAlignLayout.None, UndoClick);
  FUndo.SetBounds(50, 22, 128, 26);
  FSettings := MakeButton(Top, 'Settings', 70, TAlignLayout.None, SettingsClick);
  FSettings.SetBounds(180, 22, 70, 26);
  FNew.Hint := 'New conversation';

  FScroll := TVertScrollBox.Create(Self);
  FScroll.Parent := Self;
  FScroll.Align := TAlignLayout.Client;
  FScroll.Margins.Rect := RectF(2, 2, 2, 2);
  FPull := TTimer.Create(Self);
  FPull.Interval := 70;
  FPull.Enabled := False;
  FPull.OnTimer := PullTick;
  GPanel := Self;
  AddRow(rkInfo, 'Ask for a change to the open image in the bar at the bottom (Ctrl+K), ' +
    'e.g. "brighten the midtones and add a soft vignette". Each command the agent runs is ' +
    'one undo step.');
  UpdateButtons;
end;

destructor TAgentPanel.Destroy;
begin
  if GPanel = Self then GPanel := nil;
  inherited;
  FRowList.Free;
end;

procedure TAgentPanel.SetStatus(const S: string);
begin
  ShowStatus(S);
end;

procedure TAgentPanel.UpdateButtons;
var
  A: TAgentController;
begin
  A := Agent(FHost);
  FNew.Enabled := not A.Running;
  FUndo.Enabled := A.CanRevert;
end;

procedure TAgentPanel.ClearRows;
begin
  FMenuRow := nil;
  FStreamRow := nil;
  FScroll.Content.DeleteChildren;
  FRowList.Clear;
  FRows := 0;
end;

function TAgentPanel.AddRow(Kind: TRowKind; const Text: string; Status: TAgentToolStatus): TAgentRow;
var
  R: TRectangle;
  L: TLabel;
  S: string;
  C: TAlphaColor;
  Row: TAgentRow;
begin
  Inc(FRows);
  Row := TAgentRow.Create;
  Result := Row;
  Row.Kind := Kind;
  FRowList.Add(Row);
  R := TRectangle.Create(FScroll);
  Row.Box := R;
  R.TagObject := Row;
  R.Parent := FScroll;
  R.Align := TAlignLayout.Top;
  R.Position.Y := 1E7 + FRows;   (* after every earlier row *)
  R.Margins.Rect := RectF(2, 2, 2, 1);
  R.Stroke.Kind := TBrushKind.None;
  R.XRadius := 3;
  R.YRadius := 3;
  (* ---- ui20 ---- takes the right click (Copy) *)
  R.HitTest := True;
  R.OnMouseUp := RowMouseUp;
  if Kind in [rkAssistant, rkUser] then
  begin
    (* the model's answer, drawn as Markdown; chat21: the user's words as
       plain text in the same view, so both can be selected *)
    Row.Text := Text;
    Row.Md := TMdView.Create(R);
    Row.Md.Parent := R;
    Row.Md.Align := TAlignLayout.Client;
    Row.Md.Margins.Rect := RectF(6, 5, 6, 4);
    if Kind = rkAssistant then
    begin
      R.Fill.Color := $FFFFFFFF;
      Row.Md.SetMarkdown(Text);
    end
    else
    begin
      R.Fill.Color := $FFD8E6FA;
      Row.Md.SetPlain(Text, $FF123A6E, True);
    end;
    Row.Md.OnContext := MdContext;
    Row.Md.TagObject := Row;
  end
  else
  begin
  (* ---- end ui20 ---- *)
  L := TLabel.Create(R);
  Row.Lbl := L;
  L.Parent := R;
  L.Align := TAlignLayout.Client;
  L.Margins.Rect := RectF(5, 3, 5, 3);
  L.WordWrap := True;
  L.HitTest := False;
  L.StyledSettings := L.StyledSettings - [TStyledSetting.FontColor, TStyledSetting.Style,
    TStyledSetting.Size];
  L.TextSettings.Font.Size := 12;
  L.TextSettings.VertAlign := TTextAlign.Leading;
  C := $FF202020;
  S := Text;
  case Kind of
    rkTool:
      begin
        R.Fill.Kind := TBrushKind.None;
        L.TextSettings.Font.Size := 11;
        case Status of
          tsOk:
            begin
              S := Text + ' ' + CheckMark;
              C := $FF2E6B2E;
            end;
          tsDeclined:
            begin
              S := StopMark + ' ' + Text;
              C := $FFB05A00;
            end;
        else
          begin
            S := CrossMark + ' ' + Text;
            C := $FFC01818;
          end;
        end;
      end;
    rkError:
      begin
        R.Fill.Color := $FFFBE3E3;
        C := $FFB00000;
      end;
  else
    begin
      R.Fill.Kind := TBrushKind.None;
      L.TextSettings.Font.Size := 11;
      C := $FF707070;
    end;
  end;
  L.TextSettings.FontColor := C;
  L.Text := S;
  Row.Text := S;
  end; (* ui20 *)
  (* height from the wrapped text; again whenever the panel's width changes *)
  MeasureRow(Row, Max(120, FScroll.Width - 34 + 10));
  R.OnResize := RowResize;
  ScrollToEnd;
end;

(* ---- chat21: streaming ---- *)

function TAgentPanel.AtBottom: Boolean;
begin
  Result := FScroll.ViewportPosition.Y + FScroll.Height >= FScroll.ContentBounds.Height - 12;
end;

procedure TAgentPanel.ScrollToEnd;
begin
  FScroll.RealignContent;
  FScroll.ViewportPosition := PointF(0, Max(0, FScroll.ContentBounds.Height - FScroll.Height));
end;

procedure TAgentPanel.StreamBegin(Seq: Integer);
begin
  StreamPull;
  FStreamRow := nil;
  FStreamSeq := Seq;
  FPull.Enabled := True;
end;

(* the text streamed in since the last look: one re-layout of the answer's
   row (the other rows stay as they are) *)
procedure TAgentPanel.StreamPull;
var
  T: string;
  Bottom: Boolean;
begin
  if FStreamSeq < 0 then Exit;
  T := Agent(FHost).TakeText(FStreamSeq);
  if T = '' then Exit;
  Bottom := AtBottom;
  if FStreamRow = nil then
    FStreamRow := AddRow(rkAssistant, T)   (* scrolls to the end itself *)
  else
  begin
    FStreamRow.Text := FStreamRow.Text + T;
    FStreamRow.Md.SetMarkdown(FStreamRow.Text);
    MeasureRow(FStreamRow, FStreamRow.Box.Width);
    (* only when the reader is at the end already *)
    if Bottom then ScrollToEnd;
  end;
end;

procedure TAgentPanel.StreamFinal(Seq: Integer; const Text: string);
var
  Bottom: Boolean;
begin
  if Seq = FStreamSeq then StreamPull;
  if (FStreamRow <> nil) and (Seq = FStreamSeq) then
  begin
    (* the whole answer as the gateway closed it *)
    if FStreamRow.Text <> Text then
    begin
      Bottom := AtBottom;
      FStreamRow.Text := Text;
      FStreamRow.Md.SetMarkdown(Text);
      MeasureRow(FStreamRow, FStreamRow.Box.Width);
      if Bottom then ScrollToEnd;
    end;
  end
  else
    AddRow(rkAssistant, Text);
  FStreamRow := nil;
  FStreamSeq := -1;
  FPull.Enabled := False;
end;

procedure TAgentPanel.StreamEnd;
begin
  StreamPull;
  FStreamRow := nil;
  FStreamSeq := -1;
  FPull.Enabled := False;
end;

procedure TAgentPanel.PullTick(Sender: TObject);
begin
  StreamPull;
end;
(* ---- end chat21 ---- *)

(* ---- ui20 ---- rows: measured at their box's width, right-click Copy *)

(* W: the row box's width *)
procedure TAgentPanel.MeasureRow(Row: TAgentRow; W: Single);
var
  TL: TTextLayout;
  H: Single;
begin
  if W < 60 then W := Max(120, FScroll.Width - 24);
  if Row.Md <> nil then
    H := Row.Md.NeededHeight(W - 12) + 9
  else
  begin
    TL := TTextLayoutManager.DefaultTextLayout.Create;
    try
      TL.BeginUpdate;
      TL.Font.Assign(Row.Lbl.TextSettings.Font);
      TL.WordWrap := True;
      TL.MaxSize := PointF(Max(110, W - 10), 100000);
      TL.Text := Row.Text;
      TL.EndUpdate;
      H := Ceil(TL.TextHeight) + 10;
    finally
      TL.Free;
    end;
  end;
  if Row.Btn <> nil then H := H + 30;   (* chat21 *)
  if Abs(Row.Box.Height - H) > 0.5 then Row.Box.Height := H;
end;

procedure TAgentPanel.RowResize(Sender: TObject);
var
  R: TRectangle;
begin
  R := Sender as TRectangle;
  if (R.TagObject is TAgentRow) and (R.Width > 60) then MeasureRow(TAgentRow(R.TagObject), R.Width);
end;

procedure TAgentPanel.ShowRowMenu(Row: TAgentRow; Ctl: TControl; X, Y: Single; const Code: string);
var
  P: TPointF;
begin
  FMenuRow := Row;
  FMenuCode := Code;
  FMiCopySel.Visible := (Row.Md <> nil) and Row.Md.HasSelection;
  FMiCopyText.Visible := (Row.Md <> nil) and (Row.Kind = rkAssistant);
  FMiCopyCode.Visible := Code <> '';
  if (Row.Md <> nil) and (Row.Kind = rkAssistant) then FMiCopy.Text := 'Copy (Markdown)'
  else if FMiCopySel.Visible then FMiCopy.Text := 'Copy all'
  else FMiCopy.Text := 'Copy';
  P := Ctl.LocalToScreen(PointF(X, Y));
  FMenu.Popup(P.X, P.Y);
end;

procedure TAgentPanel.RowMouseUp(Sender: TObject; Button: TMouseButton; Shift: TShiftState;
  X, Y: Single);
var
  R: TRectangle;
begin
  R := Sender as TRectangle;
  if (Button = TMouseButton.mbRight) and (R.TagObject is TAgentRow) then
    ShowRowMenu(TAgentRow(R.TagObject), R, X, Y, '');
end;

procedure TAgentPanel.MdContext(Sender: TObject; const X, Y: Single);
var
  V: TMdView;
begin
  V := Sender as TMdView;
  if V.TagObject is TAgentRow then ShowRowMenu(TAgentRow(V.TagObject), V, X, Y, V.CodeAt(X, Y));
end;

procedure TAgentPanel.MenuCopySel(Sender: TObject);
begin
  if (FMenuRow <> nil) and (FRowList.IndexOf(FMenuRow) >= 0) and (FMenuRow.Md <> nil) then
    FMenuRow.Md.CopySelection;
end;

procedure TAgentPanel.MenuCopy(Sender: TObject);
begin
  if (FMenuRow <> nil) and (FRowList.IndexOf(FMenuRow) >= 0) then MdCopyText(FMenuRow.Text);
end;

procedure TAgentPanel.MenuCopyText(Sender: TObject);
begin
  if (FMenuRow <> nil) and (FRowList.IndexOf(FMenuRow) >= 0) and (FMenuRow.Md <> nil) then
    MdCopyText(FMenuRow.Md.PlainText);
end;

procedure TAgentPanel.MenuCopyCode(Sender: TObject);
begin
  if FMenuCode <> '' then MdCopyText(FMenuCode);
end;

(* ---- end ui20 ---- *)

procedure TAgentPanel.UndoClick(Sender: TObject);
begin
  Agent(FHost).RevertTurn;
  AddRow(rkInfo, 'The agent''s changes from the last request were undone.');
  SetStatus('');
  UpdateAllButtons;
end;

procedure TAgentPanel.NewClick(Sender: TObject);
begin
  Agent(FHost).NewConversation;
  ClearRows;
  AddRow(rkInfo, 'New conversation.');
  SetStatus('');
  UpdateAllButtons;
end;

procedure TAgentPanel.SettingsClick(Sender: TObject);
begin
  CmdAgentSettings(FHost);
end;

(* ---- chat21 ---- *)
procedure TAgentPanel.AddSettingsError(const Text: string);
var
  Row: TAgentRow;
  B: TButton;
begin
  Row := AddRow(rkError, Text);
  B := TButton.Create(Row.Box);
  Row.Btn := B;
  B.Parent := Row.Box;
  B.Align := TAlignLayout.None;
  B.Anchors := [TAnchorKind.akLeft, TAnchorKind.akBottom];
  B.Text := 'Settings...';
  B.Hint := 'Check the gateway URL and token (Agent Settings)';
  B.ShowHint := True;
  B.OnClick := ErrorSettingsClick;
  Row.Lbl.Margins.Bottom := 33;
  MeasureRow(Row, Row.Box.Width);
  B.SetBounds(5, Row.Box.Height - 30, 92, 26);
  ScrollToEnd;
end;

(* saved: the message that failed goes back into an empty prompt bar *)
procedure TAgentPanel.ErrorSettingsClick(Sender: TObject);
begin
  if AgentSettingsDialog(False) then
  begin
    if GBar <> nil then GBar.RestoreLast;
    SetStatus('Settings saved. Enter sends the message again.');
  end;
end;
(* ---- end chat21 ---- *)

procedure TAgentPanel.CollapseClick(Sender: TObject);
begin
  if GColumn <> nil then GColumn.SetOpen(False);
end;

(* ====================================================================== *)
(* chat21: the prompt bar                                                 *)
(* ====================================================================== *)

const
  BarPad = 5;
  BarMaxLines = 4;
  AgentPromptHint = 'Ask the agent to change the image... (Ctrl+K; Enter sends, ' +
    'Shift+Enter adds a line)'; (* layout21: one place for the hint *)
  PromptInsetX = 4; PromptInsetY = 3; (* layout21: where the memo's text starts *)

constructor TAgentPromptBar.CreateBar(AOwner: TComponent; AHost: TFPHost);
begin
  inherited Create(AOwner);
  FHost := AHost;
  FLineH := 16;
  Fill.Color := $FFE9EBEF;
  Stroke.Kind := TBrushKind.None;
  FSend := TButton.Create(Self);
  FSend.Parent := Self;
  FSend.Align := TAlignLayout.Right;
  FSend.Width := 64;
  FSend.Margins.Rect := RectF(2, BarPad, BarPad, BarPad);
  FSend.Text := 'Send';
  FSend.OnClick := SendClick;
  FStatus := TLabel.Create(Self);
  FStatus.Parent := Self;
  FStatus.Align := TAlignLayout.Right;
  FStatus.Width := 0;
  FStatus.Margins.Rect := RectF(4, 0, 4, 0);
  FStatus.StyledSettings := FStatus.StyledSettings - [TStyledSetting.Size, TStyledSetting.FontColor];
  FStatus.TextSettings.Font.Size := 11;
  FStatus.TextSettings.FontColor := $FF505860;
  FStatus.TextSettings.HorzAlign := TTextAlign.Trailing;
  FStatus.WordWrap := False;
  FInput := TMemo.Create(Self);
  FInput.Parent := Self;
  FInput.Align := TAlignLayout.Client;
  FInput.Margins.Rect := RectF(BarPad, BarPad, 2, BarPad);
  FInput.WordWrap := True;
  (* ---- layout21: the hint. FMXLinux's TMemo does not draw TextPrompt,
     and on Windows TMemo stops drawing it for good once text has been
     typed and cleared (after Send), so the bar draws its own everywhere:
     a TText over the memo's text area, in the memo's font at the
     prompt's grey, shown while the memo is empty. *)
  FPrompt := TText.Create(Self);
  FPrompt.Parent := Self;   (* after the memo, so drawn over it *)
  FPrompt.HitTest := False;
  FPrompt.Locked := True;
  FPrompt.Stored := False;
  FPrompt.WordWrap := False;
  FPrompt.Trimming := TTextTrimming.Character;
  FPrompt.TextSettings.HorzAlign := TTextAlign.Leading;
  FPrompt.TextSettings.VertAlign := TTextAlign.Leading;
  FPrompt.Text := AgentPromptHint;
  FInput.OnResize := InputResize;
  (* ---- end layout21 ---- *)
  FInput.ShowScrollBars := False;
  FInput.OnKeyDown := InputKeyDown;
  FInput.OnChangeTracking := InputChange;
  OnResize := BarResize;
  Fit;
  UpdateButtons;
end;

(* as tall as the text, one line up to BarMaxLines *)
procedure TAgentPromptBar.Fit;
var
  TL: TTextLayout;
  H, W: Single;
  N: Integer;
begin
  UpdatePrompt; (* layout21 *)
  W := FInput.Width - 12;
  if W < 40 then W := Max(200, Width - 160);
  TL := TTextLayoutManager.DefaultTextLayout.Create;
  try
    TL.BeginUpdate;
    TL.Font.Assign(FInput.TextSettings.Font);
    TL.WordWrap := True;
    TL.MaxSize := PointF(W, 100000);
    if FInput.Text = '' then TL.Text := 'Ag' else TL.Text := FInput.Text + 'A';
    TL.EndUpdate;
    H := TL.TextHeight;
    if (H > 0) and (FInput.Text = '') then FLineH := Max(12, H);
    N := Max(1, Round(H / FLineH));
  finally
    TL.Free;
  end;
  FInput.ShowScrollBars := N > BarMaxLines;
  N := Min(N, BarMaxLines);
  H := N * FLineH + 10 + 2 * BarPad;
  if Abs(Height - H) > 0.5 then
  begin
    (* grows upwards: the bottom edge stays, so the bar stays above the
       status bar (bottom-aligned controls are ordered by position) *)
    Position.Y := Position.Y + Height - H;
    Height := H;
  end;
end;

(* ---- layout21: the drawn hint follows the memo's font and its text ---- *)
procedure TAgentPromptBar.UpdatePrompt;
begin
  if FPrompt = nil then Exit;
  FPrompt.Font.Assign(FInput.TextSettings.Font);
  (* TextPrompt's look: the text colour at half strength *)
  FPrompt.Color := (FInput.TextSettings.FontColor and $00FFFFFF) or $80000000;
  FPrompt.Visible := FInput.Text = '';
  (* over the memo's first line, where its text starts *)
  FPrompt.SetBounds(FInput.Position.X + PromptInsetX, FInput.Position.Y + PromptInsetY,
    Max(0, FInput.Width - 2 * PromptInsetX), Max(0, FInput.Height - 2 * PromptInsetY));
end;

procedure TAgentPromptBar.InputResize(Sender: TObject);
begin
  UpdatePrompt;
end;
(* ---- end layout21 ---- *)

procedure TAgentPromptBar.SetStatus(const S: string);
var
  W: Single;
begin
  FStatus.Text := S;
  if S = '' then W := 0
  else W := Min(Max(120, Length(S) * 6.2 + 16), Max(120, Width * 0.35));
  FStatus.Width := W;
  FStatus.Hint := S;
  FStatus.ShowHint := S <> '';
end;

procedure TAgentPromptBar.UpdateButtons;
begin
  if Agent(FHost).Running then
  begin
    FSend.Text := 'Stop';
    FSend.Hint := 'Stop the agent';
  end
  else
  begin
    FSend.Text := 'Send';
    FSend.Hint := 'Send to the agent (Enter)';
  end;
  FSend.ShowHint := True;
end;

procedure TAgentPromptBar.FocusInput;
begin
  if FInput.CanFocus then FInput.SetFocus;
end;

procedure TAgentPromptBar.RestoreLast;
begin
  if (Trim(FInput.Text) = '') and (FLast <> '') then
  begin
    FInput.Text := FLast;
    FInput.GoToTextEnd;
    Fit;
  end;
  FocusInput;
end;

procedure TAgentPromptBar.SendClick(Sender: TObject);
var
  T: string;
begin
  if Agent(FHost).Running then
  begin
    Agent(FHost).Stop;
    SetStatus('Stopping...');
    Exit;
  end;
  T := Trim(FInput.Text);
  if T = '' then Exit;
  (* ---- chat21: not set up yet: Agent Settings first; Cancel keeps the
     text in the bar ---- *)
  if not AgentConfigured then
  begin
    if not AgentSettingsDialog(True) then
    begin
      SetStatus('The agent is not set up yet (Agent Settings).');
      FocusInput;
      Exit;
    end;
    SetStatus('');
  end;
  FLast := T;
  (* ---- end chat21 ---- *)
  FInput.Text := '';
  Fit;
  if GColumn <> nil then GColumn.SetOpen(True);   (* sending opens the column *)
  if GPanel <> nil then GPanel.AddRow(rkUser, T);
  SetStatus('Thinking...');
  Agent(FHost).Send(T);
  UpdateAllButtons;
end;

procedure TAgentPromptBar.InputKeyDown(Sender: TObject; var Key: Word; var KeyChar: Char;
  Shift: TShiftState);
var
  F: TCommonCustomForm;
begin
  (* Enter sends, Shift+Enter is a new line, Esc back to the image *)
  if (Key = vkReturn) and not (ssShift in Shift) then
  begin
    Key := 0;
    KeyChar := #0;
    if not Agent(FHost).Running then SendClick(Sender);
  end
  else if Key = vkEscape then
  begin
    Key := 0;
    KeyChar := #0;
    if (Root <> nil) and (Root.GetObject is TCommonCustomForm) then
    begin
      F := TCommonCustomForm(Root.GetObject);
      F.Focused := nil;
    end;
  end;
end;

procedure TAgentPromptBar.InputChange(Sender: TObject);
begin
  Fit;
end;


procedure TAgentPromptBar.BarResize(Sender: TObject);
begin
  Fit;
  if GColumn <> nil then GColumn.CheckFit;
end;

(* ====================================================================== *)
(* chat21: the agent column                                               *)
(* ====================================================================== *)

const
  StripW = 22;
  GripW = 7;            (* the column's resize grip: its hit area *)
  MinCanvas = 360;      (* the image gets at least this much of the width *)
  MinColumn = 220;

constructor TAgentColumn.CreateColumn(AForm: TCommonCustomForm; AHost: TFPHost);
var
  L: TLabel;
  B: TLabel;
begin
  inherited Create(AForm);
  FForm := AForm;
  FHost := AHost;
  Fill.Color := $FFE4E6EA;
  Stroke.Kind := TBrushKind.None;
  FOpenWidth := EnsureRange(StrToIntDef(ReadSetting('ColumnWidth', '340'), 340), MinColumn, 1200);
  FSavedWidth := FOpenWidth;
  FOpen := ReadSetting('ColumnOpen', '1') <> '0';
  FSavedOpen := FOpen;
  FGrip := TColumnGrip.Create(Self);
  FGrip.FColumn := Self;
  FGrip.Parent := Self;
  FGrip.Align := TAlignLayout.Left;
  FGrip.Width := GripW;
  FPanel := TAgentPanel.CreatePanel(Self, AHost);
  FPanel.Parent := Self;
  FPanel.Align := TAlignLayout.Client;
  FStrip := TRectangle.Create(Self);
  FStrip.Parent := Self;
  FStrip.Align := TAlignLayout.Client;
  FStrip.Fill.Color := $FFDCDFE4;
  FStrip.Stroke.Kind := TBrushKind.None;
  FStrip.HitTest := True;
  FStrip.Cursor := crHandPoint;
  FStrip.Hint := 'Open the agent column';
  FStrip.ShowHint := True;
  FStrip.OnClick := StripClick;
  B := TLabel.Create(FStrip);
  B.Parent := FStrip;
  B.SetBounds(0, 4, StripW, 18);
  B.Text := #$00AB;
  B.TextSettings.HorzAlign := TTextAlign.Center;
  B.HitTest := False;
  L := TLabel.Create(FStrip);
  L.Parent := FStrip;
  L.AutoSize := False;
  L.WordWrap := False;
  L.SetBounds(-30, 60, 82, 20);
  L.RotationAngle := 90;
  L.Text := 'Agent';
  L.TextSettings.HorzAlign := TTextAlign.Center;
  L.HitTest := False;
  OnResize := ColumnResize;
  FGrip.Fill.Color := Fill.Color;
  FGrip.Stroke.Kind := TBrushKind.None;
  FGrip.HitTest := True;
  FGrip.Cursor := crSizeWE;
  FGrip.Hint := 'Drag to resize the agent column';
  FGrip.ShowHint := True;
  FTick := TTimer.Create(Self);
  FTick.Interval := 400;
  FTick.OnTimer := TickTimer;
end;

procedure TAgentColumn.TickTimer(Sender: TObject);
begin
  if FOpen and (GPanel <> nil) then GPanel.UpdateButtons;
end;

function TAgentColumn.CanvasWidth: Single;
var
  I: Integer;
  C: TControl;
begin
  Result := FForm.ClientWidth;
  for I := 0 to FForm.ChildrenCount - 1 do
    if FForm.Children[I] is TControl then
    begin
      C := TControl(FForm.Children[I]);
      if C.Visible and (C.Align in [TAlignLayout.Left, TAlignLayout.Right, TAlignLayout.MostLeft,
        TAlignLayout.MostRight]) then
        Result := Result - C.Width - C.Margins.Left - C.Margins.Right;
    end;
end;

procedure TAgentColumn.SetOpen(AOpen: Boolean; Auto: Boolean);
begin
  if not Auto then FAuto := False;
  FOpen := AOpen;
  FPanel.Visible := AOpen;
  FStrip.Visible := not AOpen;
  FGrip.Visible := AOpen;
  if AOpen then Width := FOpenWidth else Width := StripW;
  if not Auto then
  begin
    SaveState;
    (* opened by hand on a small window: the column takes what it needs *)
  end;
end;

procedure TAgentColumn.CheckFit;
var
  Cw: Single;
begin
  if FForm = nil then Exit;
  Cw := CanvasWidth;
  if FOpen and (Cw < MinCanvas) and not FAuto then
  begin
    (* too little room for the image: a strip, back when there is room *)
    if FForm.ClientWidth > 0 then
    begin
      FAuto := True;
      SetOpen(False, True);
    end;
  end
  else if FAuto and not FOpen and (Cw - (FOpenWidth - StripW) >= MinCanvas + 40) then
  begin
    SetOpen(True, True);
    FAuto := False;
  end;
end;

procedure TAgentColumn.StripClick(Sender: TObject);
begin
  SetOpen(True);
end;

procedure TAgentColumn.ColumnResize(Sender: TObject);
begin
  if FOpen and (Width >= MinColumn) then FOpenWidth := Width;
end;

(* a drag of the grip ended: the width kept (agent.ini ColumnWidth) *)
procedure TAgentColumn.GripDone;
begin
  if FOpen then
  begin
    if Width < MinColumn then Width := MinColumn;
    FOpenWidth := Width;
  end;
  FAuto := False;
  SaveState;
end;

{ TColumnGrip }

procedure TColumnGrip.MouseDown(Button: TMouseButton; Shift: TShiftState; X, Y: Single);
var
  Room: Single;
begin
  inherited;
  if Button <> TMouseButton.mbLeft then Exit;
  FDragging := True;
  FDownX := LocalToAbsolute(PointF(X, Y)).X;
  FStartW := FColumn.Width;
  (* the image keeps at least MinCanvas of the width *)
  Room := FColumn.CanvasWidth - MinCanvas;
  FMaxW := Max(FStartW, FStartW + Room);
  Capture;
end;

procedure TColumnGrip.MouseMove(Shift: TShiftState; X, Y: Single);
var
  W: Single;
begin
  inherited;
  if not FDragging then Exit;
  (* in form coordinates: the grip itself moves with the column's edge *)
  W := FStartW + FDownX - LocalToAbsolute(PointF(X, Y)).X;
  W := EnsureRange(W, MinColumn, Max(MinColumn, FMaxW));
  if Abs(W - FColumn.Width) >= 1 then FColumn.Width := Round(W);
end;

procedure TColumnGrip.MouseUp(Button: TMouseButton; Shift: TShiftState; X, Y: Single);
begin
  inherited;
  if not FDragging then Exit;
  FDragging := False;
  ReleaseCapture;
  FColumn.GripDone;
end;

(* a line along the edge and a dotted handle in the middle, like a splitter *)
procedure TColumnGrip.Paint;
var
  I: Integer;
  CX, CY: Single;
begin
  inherited;
  Canvas.Fill.Kind := TBrushKind.Solid;
  Canvas.Fill.Color := $FFC4C8CE;
  Canvas.FillRect(RectF(0, 0, 1, Height), 0, 0, AllCorners, AbsoluteOpacity);
  Canvas.Fill.Color := $FF7C828A;
  CX := Width / 2;
  CY := Height / 2;
  for I := -1 to 1 do
    Canvas.FillEllipse(RectF(CX - 1.5, CY + I * 5 - 1.5, CX + 1.5, CY + I * 5 + 1.5), AbsoluteOpacity);
end;

procedure TAgentColumn.SaveState;
var
  O: Boolean;
begin
  (* an automatic collapse is not the user's choice: not stored *)
  O := FOpen or FAuto;
  if (Round(FOpenWidth) = Round(FSavedWidth)) and (O = FSavedOpen) then Exit;
  try
    WriteSetting('ColumnWidth', IntToStr(Round(FOpenWidth)));
    WriteSetting('ColumnOpen', IntToStr(Ord(O)));
    FSavedWidth := FOpenWidth;
    FSavedOpen := O;
  except
    (* settings are a convenience *)
  end;
end;

(* ---- chat21: built into the main window (FPMain calls this once) ---- *)
procedure AgentBuildUi(Host: TFPHost; Form: TCommonCustomForm);
begin
  if GColumn <> nil then Exit;
  (* the bar first: along the bottom, the whole width, above the status bar *)
  GBar := TAgentPromptBar.CreateBar(Form, Host);
  GBar.Parent := Form;
  GBar.Align := TAlignLayout.Bottom;
  (* then the column: at the far right, between the toolbar and the bar *)
  GColumn := TAgentColumn.CreateColumn(Form, Host);
  GColumn.Parent := Form;
  GColumn.Align := TAlignLayout.Right;
  (* a strip until the window has its size: the image's first zoom to fit
     is worked out while the form still has its default size, and the
     column would leave it no room; CheckFit (the bar follows the window's
     width) opens it once there is room *)
  GColumn.FAuto := GColumn.FOpen;
  GColumn.SetOpen(False, True);
  TThread.ForceQueue(nil,
    procedure
    begin
      if GColumn <> nil then GColumn.CheckFit;
    end);
  UpdateAllButtons;
end;

(* ====================================================================== *)
(* settings dialog                                                        *)
(* ====================================================================== *)

type
  TAgentSettingsDlg = class(TFPDialog)
  private
    FUrl, FToken, FModel: TEdit;
    FSteps: TSpinBox;
    FInfo: TLabel;
    FFirst: TEdit;      (* chat21: the field that gets the focus *)
    procedure DlgShow(Sender: TObject);
    procedure TestClick(Sender: TObject);
    procedure RemoveTokenClick(Sender: TObject);
    procedure UpdateInfo;
  public
    constructor CreateIt(FirstUse: Boolean = False);
    procedure Save;
  end;

constructor TAgentSettingsDlg.CreateIt(FirstUse: Boolean);
var
  Y: Single;
  B: TButton;
  FromEnv: Boolean;
begin
  inherited CreateDlg('Agent Settings', 560, 350);
  Y := 12;
  if FirstUse then (* chat21 *)
    WrapLabel(Self, 'The agent is not set up yet. It talks to an OpenAI-compatible gateway ' +
      '(Responses API): enter its address and token. Your message is sent when you save.', 16, Y, 528, 40)
  else
  WrapLabel(Self, 'The agent talks to an OpenAI-compatible gateway (Responses API, ' +
    '/v1/responses), which passes FMXPaint''s commands to the model it is configured with, ' +
    'for example a local PasClaw gateway.', 16, Y, 528, 40);
  Y := Y + 48;
  AddLabel('Gateway URL', 16, Y + 2, 100);
  FUrl := AddEdit(120, Y, 424, SettingUrl);
  FUrl.TextPrompt := AgentDefaultUrl;
  Y := Y + 34;
  AddLabel('Gateway token', 16, Y + 2, 100);
  FToken := AddEdit(120, Y, 340, '');
  FToken.Password := True;
  FToken.TextPrompt := '(unchanged; empty = none)';
  B := AddButton('Remove', 468, Y - 2, 76);
  B.OnClick := RemoveTokenClick;
  Y := Y + 30;
  FInfo := WrapLabel(Self, '', 120, Y, 424, 36);
  Y := Y + 40;
  AddLabel('Model', 16, Y + 2, 100);
  FModel := AddEdit(120, Y, 424, ReadSetting('Model', ''));
  FModel.TextPrompt := '(blank = the gateway''s default model)';
  Y := Y + 34;
  AddLabel('Step limit', 16, Y + 2, 100);
  FSteps := AddSpin(120, Y, 90, 1, 200, SettingSteps);
  AddLabel('model requests per message', 218, Y + 2, 260);
  Y := Y + 40;
  B := AddButton('Test connection', 16, Y, 130);
  B.OnClick := TestClick;
  AddOkCancel('Save');
  UpdateInfo;
  (* chat21: the URL is filled in (the default, or the saved one); on first
     use the token is what is missing *)
  if FirstUse and (LoadGatewayToken(FromEnv) = '') then FFirst := FToken
  else FFirst := FUrl;
  (* not ActiveControl: under FMXLinux the dialog then crashes once closed *)
  OnShow := DlgShow;
end;

procedure TAgentSettingsDlg.DlgShow(Sender: TObject);
begin
  if (FFirst <> nil) and FFirst.CanFocus then FFirst.SetFocus;
end;

procedure TAgentSettingsDlg.UpdateInfo;
var
  FromEnv: Boolean;
  T: string;
begin
  T := LoadGatewayToken(FromEnv);
  if FromEnv then
    FInfo.Text := 'Using PASCLAW_GATEWAY_TOKEN from the environment.'
  else if T <> '' then
    FInfo.Text := 'A token is stored (encrypted for your Windows user). It is sent as ' +
      '"Authorization: Bearer".'
  else
    FInfo.Text := 'No token: fine for a local gateway that doesn''t need one; a hosted API needs its key.';
end;

procedure TAgentSettingsDlg.RemoveTokenClick(Sender: TObject);
begin
  AiSaveSecret(GatewayTokenFile, '', '');
  FToken.Text := '';
  UpdateInfo;
end;

procedure TAgentSettingsDlg.Save;
begin
  WriteSetting('GatewayUrl', Trim(FUrl.Text));
  WriteSetting('Model', Trim(FModel.Text));
  WriteSetting('MaxSteps', IntToStr(Round(FSteps.Value)));
  if FToken.Text <> '' then AiSaveSecret(GatewayTokenFile, Trim(FToken.Text), 'FMXPaint gateway token');
end;

procedure TAgentSettingsDlg.TestClick(Sender: TObject);
var
  T: THttpAiTransport;
  S: TAgentSession;
  Req: TAiHttpRequest;
  Resp: TAiHttpResponse;
  Tok, Url: string;
  FromEnv: Boolean;
begin
  T := THttpAiTransport.Create;
  S := TAgentSession.Create(T);
  Req := nil;
  Resp := nil;
  try
    S.BaseUrl := Trim(FUrl.Text);
    Url := StringReplace(S.Endpoint, '/v1/responses', '/v1/models', []);
    Tok := Trim(FToken.Text);
    if Tok = '' then Tok := LoadGatewayToken(FromEnv);
    Req := TAiHttpRequest.Create('GET', Url);
    Req.TimeoutMs := 8000;
    if Tok <> '' then Req.SetHeader('Authorization', 'Bearer ' + Tok);
    Resp := T.Send(Req, nil);
    if Resp.Status = 200 then
      AskUser('Agent Settings', 'The gateway at ' + S.BaseUrl + ' answered and accepted the token.', ['OK'])
    else
      AskUser('Agent Settings', AgentHttpErrorText(Url, Resp), ['OK']);
  finally
    Resp.Free;
    Req.Free;
    S.Free;
  end;
end;

function AgentSettingsDialog(FirstUse: Boolean): Boolean;
var
  D: TAgentSettingsDlg;
begin
  Result := False;
  D := TAgentSettingsDlg.CreateIt(FirstUse);
  try
    if D.Execute then
    try
      D.Save;
      Result := True;
    except
      on E: Exception do AskUser('Agent Settings', 'The settings could not be saved: ' + E.Message, ['OK']);
    end;
  finally
    D.Free;
  end;
end;

procedure CmdAgentSettings(Host: TFPHost);
begin
  AgentSettingsDialog(False); (* chat21 *)
end;

procedure CmdNothing(Host: TFPHost);
begin
end;

(* chat21: View > Agent shows or hides the column *)
procedure CmdAgentPanel(Host: TFPHost);
begin
  if GColumn = nil then Exit;
  GColumn.SetOpen(not GColumn.IsOpen);
  UpdateAllButtons;
end;

(* Effects > AI > Agent...: the column open, the prompt bar focused *)
procedure CmdAgentOpen(Host: TFPHost);
begin
  if GColumn <> nil then GColumn.SetOpen(True);
  if GBar <> nil then GBar.FocusInput;
  UpdateAllButtons;
end;

(* Ctrl+K *)
procedure CmdAskAgent(Host: TFPHost);
begin
  if GBar <> nil then GBar.FocusInput;
end;

procedure AgentFocusPrompt;
begin
  if GBar <> nil then GBar.FocusInput;
end;

initialization
  RegisterCommand('View', '', 'Agent', 0, fnNone, CmdAgentPanel);
  RegisterCommand('View', '', 'Ask the Agent', scCtrl or Ord('K'), fnNone, CmdAskAgent); (* chat21 *)
  RegisterCommand('Effects', 'AI', '-', 0, fnNone, CmdNothing);
  RegisterCommand('Effects', 'AI', 'Agent...', 0, fnNone, CmdAgentOpen);
  RegisterCommand('Effects', 'AI', 'Agent Settings...', 0, fnNone, CmdAgentSettings);

finalization
  (* a turn still running owns the controller's session: leave it *)
  if (GAgent <> nil) and not GAgent.Running then FreeAndNil(GAgent);

end.
