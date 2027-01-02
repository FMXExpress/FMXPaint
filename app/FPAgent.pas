unit FPAgent;

(*
  FMXPaint - the Agent panel: type what you want done ("make the sky bluer
  and remove the background") and a language model does it with
  FMXPaint's own commands.

  The engine is ImgAgent (tools from the macro registry, the loop, the
  confirmation policy). The model is reached through the user's PasClaw
  gateway (POST <gateway>/v1/responses with client-supplied tools), never
  a model vendor directly. This unit adds
  - the dockable "Agent" panel (View > Panels > Agent, View > Agent): the
    transcript with one row per tool call, the input box, Send, Stop,
    Undo agent changes (everything since the turn started) and New;
    the model's answers are drawn as Markdown (FPMarkdown: headings, lists,
    code, tables, links that open in the browser); right-click a row to
    copy it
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

implementation

const
  PanelCaption = 'Agent';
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
(* the panel and the controller                                           *)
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
  end;

  TAgentPanel = class(TLayout)
  private
    FHost: TFPHost;
    FScroll: TVertScrollBox;
    FRowList: TObjectList<TAgentRow>;
    FMenu: TPopupMenu;
    FMenuRow: TAgentRow;
    FMenuCode: string;
    FMiCopy, FMiCopyText, FMiCopyCode: TMenuItem;
  private
    procedure RowResize(Sender: TObject);
    procedure MeasureRow(Row: TAgentRow; W: Single);
    procedure RowMouseUp(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Single);
    procedure MdContext(Sender: TObject; const X, Y: Single);
    procedure ShowRowMenu(Row: TAgentRow; Ctl: TControl; X, Y: Single; const Code: string);
    procedure MenuCopy(Sender: TObject);
    procedure MenuCopyText(Sender: TObject);
    procedure MenuCopyCode(Sender: TObject);
  private
    FInput: TMemo;
    FSend, FStop, FUndo, FNew, FSettings: TButton;
    FStatus: TLabel;
    FRows: Integer;
    procedure SendClick(Sender: TObject);
    procedure StopClick(Sender: TObject);
    procedure UndoClick(Sender: TObject);
    procedure NewClick(Sender: TObject);
    procedure SettingsClick(Sender: TObject);
    procedure InputKeyDown(Sender: TObject; var Key: Word; var KeyChar: Char; Shift: TShiftState);
  public
    constructor CreatePanel(AOwner: TComponent; AHost: TFPHost);
    destructor Destroy; override;
    procedure AddRow(Kind: TRowKind; const Text: string; Status: TAgentToolStatus = tsOk);
    procedure ClearRows;
    procedure SetStatus(const S: string);
    procedure UpdateButtons;
  end;

  TAgentController = class;

  TAgentWorker = class(TThread)
  protected
    procedure Execute; override;
  public
    Owner: TAgentController;
    Text: string;
    Outcome: TAgentOutcome;
    Info: string;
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
  end;

var
  GPanel: TAgentPanel = nil;
  GAgent: TAgentController = nil;

function Agent(Host: TFPHost): TAgentController;
begin
  if GAgent = nil then GAgent := TAgentController.Create(Host);
  Result := GAgent;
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
      Info := E.Message;
    end;
  end;
end;

{ TAgentController }

constructor TAgentController.Create(AHost: TFPHost);
begin
  inherited Create;
  Host := AHost;
  FAgentHost := TAppAgentHost.Create;
  FAgentHost.Host := AHost;
  FSession := TAgentSession.Create(THttpAiTransport.Create);
  FSession.OnEvent := SessionEvent;
  FSession.OnDispatch := SessionDispatch;
end;

destructor TAgentController.Destroy;
begin
  FSession.Free;
  FAgentHost.Free;
  FJob.Free;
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

procedure TAgentController.SessionEvent(Sender: TAgentSession; Kind: TAgentEventKind;
  const Text: string; Status: TAgentToolStatus);
var
  K: TAgentEventKind;
  T: string;
  St: TAgentToolStatus;
begin
  K := Kind;
  T := Text;
  St := Status;
  TThread.Queue(nil,
    procedure
    begin
      if GPanel = nil then Exit;
      case K of
        aeRequest: GPanel.SetStatus('Thinking (' + T + ')...');
        aeAssistant: GPanel.AddRow(rkAssistant, T);
        aeToolStart: GPanel.SetStatus('Running ' + T + '...');
        aeToolDone: GPanel.AddRow(rkTool, T, St);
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
  if GPanel = nil then Exit;
  case W.Outcome of
    aoDone: if W.Info = '' then GPanel.AddRow(rkInfo, '(no answer)');
    aoCancelled: GPanel.AddRow(rkInfo, 'Stopped.');
    aoStepCap: GPanel.AddRow(rkError, W.Info);
    aoError: GPanel.AddRow(rkError, W.Info);
  end;
  if FTurnApplied > 0 then
    GPanel.SetStatus(Format('%d undo step(s) in the last request', [FTurnApplied]))
  else
    GPanel.SetStatus('');
  GPanel.UpdateButtons;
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
  Top, Bottom, Btns: TLayout;
begin
  inherited Create(AOwner);
  FHost := AHost;
  FRowList := TObjectList<TAgentRow>.Create(True);
  FMenu := TPopupMenu.Create(Self);
  FMenu.Parent := Self;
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
  Top.Height := 28;
  FSettings := MakeButton(Top, 'Settings', 64, TAlignLayout.Client, SettingsClick);
  FUndo := MakeButton(Top, 'Undo agent changes', 128, TAlignLayout.Left, UndoClick);
  FNew := MakeButton(Top, 'New', 46, TAlignLayout.Left, NewClick);
  FNew.Hint := 'New conversation';

  FStatus := TLabel.Create(Self);
  FStatus.Parent := Self;
  FStatus.Align := TAlignLayout.Top;
  FStatus.Height := 18;
  FStatus.Position.Y := 40;
  FStatus.Margins.Rect := RectF(4, 0, 4, 0);
  FStatus.StyledSettings := FStatus.StyledSettings - [TStyledSetting.Size, TStyledSetting.FontColor];
  FStatus.TextSettings.Font.Size := 11;
  FStatus.TextSettings.FontColor := $FF606060;

  Bottom := TLayout.Create(Self);
  Bottom.Parent := Self;
  Bottom.Align := TAlignLayout.Bottom;
  Bottom.Height := 60;
  Btns := TLayout.Create(Bottom);
  Btns.Parent := Bottom;
  Btns.Align := TAlignLayout.Right;
  Btns.Width := 56;
  FSend := MakeButton(Btns, 'Send', 56, TAlignLayout.Top, SendClick);
  FSend.Height := 29;
  FStop := MakeButton(Btns, 'Stop', 56, TAlignLayout.Bottom, StopClick);
  FStop.Height := 29;
  FInput := TMemo.Create(Bottom);
  FInput.Parent := Bottom;
  FInput.Align := TAlignLayout.Client;
  FInput.Margins.Rect := RectF(2, 1, 2, 1);
  FInput.WordWrap := True;
  FInput.TextPrompt := 'What should the agent do?';
  FInput.OnKeyDown := InputKeyDown;

  FScroll := TVertScrollBox.Create(Self);
  FScroll.Parent := Self;
  FScroll.Align := TAlignLayout.Client;
  FScroll.Margins.Rect := RectF(2, 2, 2, 2);
  GPanel := Self;
  AddRow(rkInfo, 'Ask for a change to the open image, e.g. "brighten the midtones and add a ' +
    'soft vignette". Each command the agent runs is one undo step.');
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
  FStatus.Text := S;
end;

procedure TAgentPanel.UpdateButtons;
var
  A: TAgentController;
begin
  A := Agent(FHost);
  FSend.Enabled := not A.Running;
  FStop.Enabled := A.Running;
  FNew.Enabled := not A.Running;
  FUndo.Enabled := A.CanRevert;
end;

procedure TAgentPanel.ClearRows;
begin
  FMenuRow := nil;
  FScroll.Content.DeleteChildren;
  FRowList.Clear;
  FRows := 0;
end;

procedure TAgentPanel.AddRow(Kind: TRowKind; const Text: string; Status: TAgentToolStatus);
var
  R: TRectangle;
  L: TLabel;
  S: string;
  C: TAlphaColor;
  Row: TAgentRow;
begin
  Inc(FRows);
  Row := TAgentRow.Create;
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
  if Kind = rkAssistant then
  begin
    (* the model's answer, drawn as Markdown *)
    R.Fill.Color := $FFFFFFFF;
    Row.Text := Text;
    Row.Md := TMdView.Create(R);
    Row.Md.Parent := R;
    Row.Md.Align := TAlignLayout.Client;
    Row.Md.Margins.Rect := RectF(6, 5, 6, 4);
    Row.Md.SetMarkdown(Text);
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
    rkUser:
      begin
        R.Fill.Color := $FFD8E6FA;
        L.TextSettings.Font.Style := [TFontStyle.fsBold];
        C := $FF123A6E;
      end;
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
  FScroll.ViewportPosition := PointF(0, 1E7);
  FScroll.RealignContent;
  FScroll.ViewportPosition := PointF(0, Max(0, FScroll.ContentBounds.Height - FScroll.Height));
end;

(* ---- ui20 ---- rows: measured at their box's width, right-click Copy *)

(* W: the row box's width *)
procedure TAgentPanel.MeasureRow(Row: TAgentRow; W: Single);
var
  TL: TTextLayout;
  H: Single;
begin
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
  FMiCopyText.Visible := Row.Md <> nil;
  FMiCopyCode.Visible := Code <> '';
  if Row.Md <> nil then FMiCopy.Text := 'Copy (Markdown)' else FMiCopy.Text := 'Copy';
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

procedure TAgentPanel.SendClick(Sender: TObject);
var
  T: string;
begin
  T := Trim(FInput.Text);
  if T = '' then Exit;
  if Agent(FHost).Running then Exit;
  FInput.Text := '';
  AddRow(rkUser, T);
  SetStatus('Thinking...');
  Agent(FHost).Send(T);
  UpdateButtons;
end;

procedure TAgentPanel.StopClick(Sender: TObject);
begin
  Agent(FHost).Stop;
  SetStatus('Stopping (after the current step)...');
end;

procedure TAgentPanel.UndoClick(Sender: TObject);
begin
  Agent(FHost).RevertTurn;
  AddRow(rkInfo, 'The agent''s changes from the last request were undone.');
  SetStatus('');
  UpdateButtons;
end;

procedure TAgentPanel.NewClick(Sender: TObject);
begin
  Agent(FHost).NewConversation;
  ClearRows;
  AddRow(rkInfo, 'New conversation.');
  SetStatus('');
  UpdateButtons;
end;

procedure TAgentPanel.SettingsClick(Sender: TObject);
begin
  CmdAgentSettings(FHost);
end;

procedure TAgentPanel.InputKeyDown(Sender: TObject; var Key: Word; var KeyChar: Char;
  Shift: TShiftState);
begin
  (* Enter sends, Shift+Enter is a new line *)
  if (Key = vkReturn) and not (ssShift in Shift) then
  begin
    Key := 0;
    KeyChar := #0;
    SendClick(Sender);
  end;
end;

function PanelFactory(Host: TFPHost; Parent: TFmxObject): TControl;
var
  P: TAgentPanel;
begin
  P := TAgentPanel.CreatePanel(Parent, Host);
  P.Parent := Parent;
  P.Align := TAlignLayout.Client;
  Result := P;
end;

procedure PanelDocChanged(Host: TFPHost; Panel: TControl);
begin
  if GPanel <> nil then GPanel.UpdateButtons;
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
    procedure TestClick(Sender: TObject);
    procedure RemoveTokenClick(Sender: TObject);
    procedure UpdateInfo;
  public
    constructor CreateIt;
    procedure Save;
  end;

constructor TAgentSettingsDlg.CreateIt;
var
  Y: Single;
  B: TButton;
begin
  inherited CreateDlg('Agent Settings', 560, 350);
  Y := 12;
  WrapLabel(Self, 'The Agent panel talks to your PasClaw gateway (pasclaw gateway), which ' +
    'passes FMXPaint''s commands to the model it is configured with. Nothing is sent to a model ' +
    'vendor directly.', 16, Y, 528, 40);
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
    FInfo.Text := 'No token: fine for a gateway on this computer without gateway.token.';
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

procedure CmdAgentSettings(Host: TFPHost);
var
  D: TAgentSettingsDlg;
begin
  D := TAgentSettingsDlg.CreateIt;
  try
    if D.Execute then
    try
      D.Save;
    except
      on E: Exception do AskUser('Agent Settings', 'The settings could not be saved: ' + E.Message, ['OK']);
    end;
  finally
    D.Free;
  end;
end;

procedure CmdNothing(Host: TFPHost);
begin
end;

procedure CmdAgentPanel(Host: TFPHost);
begin
  Host.ShowPanel(PanelCaption);
  if GPanel <> nil then
  begin
    GPanel.UpdateButtons;
    if GPanel.FInput.CanFocus then GPanel.FInput.SetFocus;
  end;
end;

initialization
  RegisterPanel(PanelCaption, PanelFactory, PanelDocChanged);
  RegisterCommand('View', '', 'Agent', 0, fnNone, CmdAgentPanel);
  RegisterCommand('Effects', 'AI', '-', 0, fnNone, CmdNothing);
  RegisterCommand('Effects', 'AI', 'Agent...', 0, fnNone, CmdAgentPanel);
  RegisterCommand('Effects', 'AI', 'Agent Settings...', 0, fnNone, CmdAgentSettings);

finalization
  (* a turn still running owns the controller's session: leave it *)
  if (GAgent <> nil) and not GAgent.Running then FreeAndNil(GAgent);

end.
