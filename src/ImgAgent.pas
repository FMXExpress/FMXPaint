unit ImgAgent;

(*
  FMXPaint - the agent: a language model edits the open image by calling
  FMXPaint's own commands.

  The model is reached through any server speaking the OpenAI Responses
  API (a PasClaw gateway, for example) at POST <base>/v1/responses, with the tools
  supplied by this client. With client tools the gateway does not run its
  own tool loop: it calls the model once and hands back "function_call"
  output items, which we run and answer with "function_call_output" items
  on the next request. The route is stateless (it ignores
  previous_response_id and the "instructions" field), so every request
  carries the whole conversation, the system prompt as a "system" message
  first.

  Pieces
  - TAgentToolList: one function tool per registered macro command (the
    JSON Schema comes from its TMacroParamDefs), plus read-only inspection
    tools (get_document, list_objects, get_selection) and select_object.
    Tool names are the command ids made safe for ^[a-zA-Z0-9_-]{1,64}$
    ('effect.gaussian-blur' -> 'effect_gaussian-blur'); the list keeps
    the way back. A plug-in that registers macro commands gets tools
    without doing anything else.
  - AgentExecuteTool: runs one call against a TAgentHost (the app: its
    document, its undo-and-record command runner and a confirmation
    prompt). Bad names or arguments come back to the model as a tool
    error, never as an exception. Destructive or paid commands ask the
    user first; a refusal goes back as "the user declined".
  - TAgentSession: the loop. Builds the request, sends it through a
    TAiTransport (ImgAiReplicate: the app's HTTP client on a worker thread,
    a fake in tests), parses the output items, dispatches each call
    through OnDispatch (the app runs it on the UI thread), appends the
    results and repeats until a reply has no calls, the step cap is
    reached or the job is cancelled (checked between steps and calls).

  No snapshot tool: the gateway's /v1/responses route keeps only the text
  parts of an input message (input_image parts are dropped) and a
  function_call_output is a string, so the model cannot be shown pixels
  through it.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Contnrs, ImgCore, ImgJson, ImgMacro, ImgIcc, ImgAi,
  ImgAiReplicate, ImgSse;

type
  EAgentError = class(Exception);

  TAgentToolKind = (atCommand, atGetDocument, atListObjects, atGetSelection,
    atSelectObject, atEffect,
    atQuery); (* adjmacro: a read-only macro query (RegisterMacroQuery) *)

  TAgentToolStatus = (tsOk, tsError, tsDeclined);

  { TAgentTool }

  TAgentTool = class
  public
    Name: string;          (* what the model calls *)
    CommandId: string;     (* atCommand: the macro command; atQuery: the query *)
    Kind: TAgentToolKind;
    Description: string;
    Schema: TJsonNode;     (* JSON Schema of the arguments (owned) *)
    destructor Destroy; override;
    (* {"type":"function","name":...,"description":...,"parameters":...} *)
    function ToJson: TJsonNode;
  end;

  { TAgentToolList }

  TAgentToolList = class
  private
    FItems: TObjectList;
    FNames: TStringList;     (* sorted name -> tool, for the way back *)
    function GetItem(I: Integer): TAgentTool;
    function UniqueName(const Base: string): string;
    function AddTool(const AName: string; AKind: TAgentToolKind; const ADesc: string;
      ASchema: TJsonNode; const ACmd: string = ''): TAgentTool;
  public
    (* more tools than this: the effect commands fold into one 'effect'
       tool (some providers refuse long tool lists) *)
    ToolLimit: Integer;
    constructor Create;
    destructor Destroy; override;
    procedure Clear;
    (* the inspection tools and every registered command *)
    procedure Build;
    function Count: Integer;
    function Find(const AName: string): TAgentTool;    (* nil when unknown *)
    function FindCommand(const CommandId: string): TAgentTool;
    (* the "tools" array of a request *)
    function ToJson: TJsonNode;
    property Items[I: Integer]: TAgentTool read GetItem; default;
  end;

  { TAgentHost - what the agent needs from the application }

  TAgentHost = class
  public
    (* the document the agent works on; nil = no image open *)
    function Doc: TImgDocument; virtual; abstract;
    (* runs the command as one undo step and records it (macro). P is
       validated and complete. Raises on failure, after restoring the
       document. *)
    procedure RunCommand(const Id: string; P: TMacroParams; const UndoName: string); virtual; abstract;
    (* asks the user; True = go ahead *)
    function Confirm(const Title, Question: string): Boolean; virtual; abstract;
  end;

  TAgentToolCall = record
    CallId: string;
    Name: string;
    Arguments: string;     (* JSON text *)
  end;
  TAgentToolCallArray = array of TAgentToolCall;

  TAgentOutcome = (aoDone, aoCancelled, aoStepCap, aoError);

  TAgentEventKind = (
    aeRequest,      (* a request is going out (Text = 'step N') *)
    aeAssistant,    (* text from the model *)
    aeToolStart,    (* Text = tool name *)
    aeToolDone,     (* Text = summary, Status *)
    aeError);       (* Text = message *)

  TAgentUsage = record
    InputTokens, OutputTokens: Int64;
  end;

  TAgentSession = class;
  (* chat21: a piece of the answer as it streams in (on the turn's thread) *)
  TAgentDeltaEvent = procedure(Sender: TAgentSession; const Delta: string) of object;
  TAgentEvent = procedure(Sender: TAgentSession; Kind: TAgentEventKind; const Text: string;
    Status: TAgentToolStatus) of object;
  (* runs one call; returns the output for the model *)
  TAgentDispatch = function(Sender: TAgentSession; const Call: TAgentToolCall;
    out Status: TAgentToolStatus; out Summary: string): string of object;

  { TAgentSession }

  TAgentSession = class
  private
    FTransport: TAiTransport;
    FOwnsTransport: Boolean;
    FHistory: TJsonNode;        (* input items after the system message *)
    FTools: TAgentToolList;
    FSteps: Integer;
    FStreamed: Boolean;          (* chat21: the last reply came as an event stream *)
    FNoStreamUrl: string;        (* chat21: a gateway found not to stream *)
    FTryPlain: Boolean;          (* chat21: this request again, without "stream" *)
    FLastStatus: Integer;        (* chat21 *)
    function Streaming: Boolean;
    procedure StreamDelta(const Delta: string);   (* chat21 *)
    procedure Event(Kind: TAgentEventKind; const Text: string; Status: TAgentToolStatus = tsOk);
    function DoDispatch(const Call: TAgentToolCall; out Status: TAgentToolStatus;
      out Summary: string): string;
  public
    BaseUrl: string;            (* 'http://127.0.0.1:8088' (a trailing /v1 is fine) *)
    Token: string;              (* gateway token; '' = none *)
    Model: string;              (* '' = the gateway's default model *)
    MaxSteps: Integer;          (* requests per turn *)
    TimeoutMs: Integer;         (* per request *)
    SystemPrompt: string;
    OnEvent: TAgentEvent;
    OnDispatch: TAgentDispatch;
    Usage: TAgentUsage;            (* tokens the gateway reported *)
    (* ---- chat21: "stream": true; the answer text arrives through
       OnDelta while it is written (ImgSse); a gateway that answers with
       plain JSON is read as before ---- *)
    Stream: Boolean;
    OnDelta: TAgentDeltaEvent;
    constructor Create(ATransport: TAiTransport; OwnsTransport: Boolean = True);
    destructor Destroy; override;
    (* forgets the conversation *)
    procedure Reset;
    function Endpoint: string;
    (* the JSON body of the next request *)
    function BuildRequest: TJsonNode;
    (* one user turn. Info: the final text (aoDone), or why it stopped. *)
    function RunTurn(const UserText: string; Job: TAiJob; out Info: string): TAgentOutcome;
    property History: TJsonNode read FHistory;
    property Tools: TAgentToolList read FTools;      (* rebuild with Tools.Build *)
    property Steps: Integer read FSteps;             (* requests in the last turn *)
    property Transport: TAiTransport read FTransport;
    property LastStreamed: Boolean read FStreamed;   (* chat21 *)
    (* chat21: the gateway at BaseUrl refused "stream": true (an HTTP error
       the same request without it did not get): requests to it are no
       longer streamed in this session *)
    property StreamRefusedBy: string read FNoStreamUrl;
    (* chat21: the HTTP status that ended the last turn with aoError (0 = the
       gateway was not reached or did not answer); -1 = no HTTP error *)
    property LastHttpStatus: Integer read FLastStatus;
  end;

(* 'effect.gaussian-blur' -> 'effect_gaussian-blur' (^[a-zA-Z0-9_-]{1,64}$) *)
function AgentToolName(const CommandId: string): string;
(* the JSON Schema of a command's parameters *)
function AgentCommandSchema(Cmd: TMacroCommand): TJsonNode;
function AgentCommandDescription(Cmd: TMacroCommand): string;

(* JSON arguments -> macro parameters (text form); False with Err set *)
function AgentArgsToParams(Cmd: TMacroCommand; Args: TJsonNode; P: TMacroParams;
  out Err: string): Boolean;

(* True when Cmd with P (resolved) must be confirmed; Question says what
   will happen (and the price for paid AI models) *)
function AgentNeedsConfirm(Doc: TImgDocument; Cmd: TMacroCommand; P: TMacroParams;
  out Question: string): Boolean;

(* runs one tool call; never raises *)
function AgentExecuteTool(Host: TAgentHost; Tools: TAgentToolList; const Name, Args: string;
  out Status: TAgentToolStatus; out Summary: string): string;

(* function_call items of a Responses reply; False when Reply is not one *)
function AgentParseReply(Reply: TJsonNode; out Text: string; var Calls: TAgentToolCallArray;
  out Err: string): Boolean;
(* an HTTP failure as a sentence, with the gateway's own message *)
function AgentHttpErrorText(const Url: string; Resp: TAiHttpResponse): string;

(* inspection results (JSON text), used by AgentExecuteTool *)
function AgentDocumentInfo(Doc: TImgDocument): string;
function AgentObjectList(Doc: TImgDocument): string;
function AgentSelectionInfo(Doc: TImgDocument): string;

function AgentDefaultSystemPrompt: string;

const
  AgentDefaultUrl = 'http://127.0.0.1:8088';
  AgentDefaultMaxSteps = 20;
  AgentDeclinedText = 'The user declined this action, so it was not run. Do not try it ' +
    'again unless the user asks for it; tell them what you would have done.';

implementation

var
  GFS: TFormatSettings;

{ helpers }

function RectJson(const R: TIntRect): TJsonNode;
begin
  Result := TJsonNode.NewObject;
  Result.AddInt('x', R.Left);
  Result.AddInt('y', R.Top);
  Result.AddInt('w', R.Right - R.Left);
  Result.AddInt('h', R.Bottom - R.Top);
end;

function ToolError(const S: string): string;
var
  N: TJsonNode;
begin
  N := TJsonNode.NewObject;
  try
    N.AddBool('ok', False);
    N.AddStr('error', S);
    Result := N.ToJson;
  finally
    N.Free;
  end;
end;

function SimpleHash(const S: string): Cardinal;
var
  I: Integer;
begin
  Result := 2166136261;
  for I := 1 to Length(S) do
    Result := (Result xor Ord(S[I])) * 16777619;
end;

function AgentToolName(const CommandId: string): string;
var
  I: Integer;
  C: Char;
begin
  Result := CommandId;
  for I := 1 to Length(Result) do
  begin
    C := Result[I];
    if not (((C >= 'a') and (C <= 'z')) or ((C >= 'A') and (C <= 'Z')) or
      ((C >= '0') and (C <= '9')) or (C = '_') or (C = '-')) then
      Result[I] := '_';
  end;
  if Result = '' then Result := 'command';
  if Length(Result) > 64 then
    Result := Copy(Result, 1, 55) + '-' + LowerCase(IntToHex(SimpleHash(CommandId), 8));
end;

(* ====================================================================== *)
(* schemas                                                                *)
(* ====================================================================== *)

function SplitChoices(const S: string): TStringList;
begin
  Result := TStringList.Create;
  Result.Delimiter := '|';
  Result.StrictDelimiter := True;
  Result.DelimitedText := S;
end;

(* command-specific notes the param defs cannot say *)
function ParamHint(const CmdId, PName: string): string;
begin
  Result := '';
  if (CmdId = 'tone.curves') then
    Result := 'Points "input,output" (0..255) separated by spaces, e.g. "0,0 128,160 255,255" ' +
      'brightens the midtones. Leave out to keep the channel unchanged.'
  else if (CmdId = 'tone.levels') then
    Result := '"black,white,gamma,outBlack,outWhite", e.g. "10,245,1.2,0,255". ' +
      'Leave out to keep the channel unchanged.'
  else if (CmdId = 'object.select') and (PName = 'index') then
    Result := 'Used when which = index. 0 = the bottom object.'
  else if (PName = 'opacity') and (Pos('object.', CmdId) = 1) then
    Result := '0 = transparent, 255 = opaque.'
  else if (CmdId = 'image.size') and (PName = 'units') then
    Result := 'percent: width and height are percentages.'
  else if (CmdId = 'image.canvas-size') and (PName = 'relative') then
    Result := 'True: width and height are added to the current size.';
end;

function ParamSchema(const CmdId: string; const D: TMacroParamDef): TJsonNode;
var
  L: TStringList;
  E, R: TJsonNode;
  I: Integer;
  Desc, H: string;
  V: Double;
begin
  Result := TJsonNode.NewObject;
  Desc := D.Caption;
  case D.Kind of
    mtInt:
      begin
        Result.AddStr('type', 'integer');
        if D.HasRange then
        begin
          Result.AddNum('minimum', D.MinValue);
          Result.AddNum('maximum', D.MaxValue);
        end;
        if (D.Default <> '') and TryStrToFloat(D.Default, V, GFS) then
          Result.AddNum('default', V);
      end;
    mtFloat:
      begin
        Result.AddStr('type', 'number');
        if D.HasRange then
        begin
          Result.AddNum('minimum', D.MinValue);
          Result.AddNum('maximum', D.MaxValue);
        end;
        if (D.Default <> '') and TryStrToFloat(D.Default, V, GFS) then
          Result.AddNum('default', V);
      end;
    mtBool:
      begin
        Result.AddStr('type', 'boolean');
        if D.Default <> '' then Result.AddBool('default', SameText(D.Default, 'true'));
      end;
    mtString:
      begin
        Result.AddStr('type', 'string');
        if D.Choices <> '' then
        begin
          E := Result.AddArray('enum');
          L := SplitChoices(D.Choices);
          try
            for I := 0 to L.Count - 1 do E.Add(TJsonNode.NewString(L[I]));
          finally
            L.Free;
          end;
        end;
        if (D.Default <> '') and not D.Optional then Result.AddStr('default', D.Default);
      end;
    mtColor:
      begin
        Result.AddStr('type', 'string');
        Result.AddStr('pattern', '^#[0-9A-Fa-f]{6}([0-9A-Fa-f]{2})?$');
        Desc := Desc + ', a colour "#RRGGBB"';
        if D.Default <> '' then Result.AddStr('default', D.Default);
      end;
    mtRect:
      begin
        Result.AddStr('type', 'object');
        Desc := Desc + ', in document pixels';
        R := Result.AddObject('properties');
        R.AddObject('x').AddStr('type', 'integer');
        R.AddObject('y').AddStr('type', 'integer');
        E := R.AddObject('w');
        E.AddStr('type', 'integer');
        E.AddNum('minimum', 1);
        E := R.AddObject('h');
        E.AddStr('type', 'integer');
        E.AddNum('minimum', 1);
        E := Result.AddArray('required');
        E.Add(TJsonNode.NewString('x'));
        E.Add(TJsonNode.NewString('y'));
        E.Add(TJsonNode.NewString('w'));
        E.Add(TJsonNode.NewString('h'));
        Result.AddBool('additionalProperties', False);
      end;
  end;
  H := ParamHint(CmdId, D.Name);
  if H <> '' then Desc := Desc + '. ' + H;
  Result.AddStr('description', Desc);
end;

function AiRunDescription: string;
var
  I, K: Integer;
  M: TAiModel;
  S, Ps: string;
begin
  Result := 'Runs an AI image model on the active object (the selection is its mask when the ' +
    'model uses one). Cloud models upload the pixels to Replicate and cost money: the user is ' +
    'asked first. Models:';
  for I := 0 to AiModels.Count - 1 do
  begin
    M := AiModels[I];
    Ps := '';
    for K := 0 to High(M.Params) do
    begin
      if M.Params[K].Hidden or (M.Params[K].Kind in [akImage, akImageList]) then Continue;
      if Ps <> '' then Ps := Ps + ', ';
      Ps := Ps + M.Params[K].Name;
      if M.Params[K].Kind = akEnum then Ps := Ps + ' (' + M.Params[K].Choices + ')';
    end;
    if M.Provider = 'onnx' then S := 'local, free' else S := 'cloud, paid';
    Result := Result + ' ' + M.Id + ' = ' + M.Name + ' [' + S + ']';
    if Ps <> '' then Result := Result + ' params: ' + Ps;
    Result := Result + ';';
  end;
end;

function AgentCommandSchema(Cmd: TMacroCommand): TJsonNode;
var
  Props, Req, E, N: TJsonNode;
  I: Integer;
begin
  Result := TJsonNode.NewObject;
  Result.AddStr('type', 'object');
  Props := Result.AddObject('properties');
  Req := TJsonNode.NewArray;
  try
    if Cmd.Id = AiRunCommandId then
    begin
      N := Props.AddObject('model');
      N.AddStr('type', 'string');
      E := N.AddArray('enum');
      for I := 0 to AiModels.Count - 1 do E.Add(TJsonNode.NewString(AiModels[I].Id));
      N.AddStr('description', 'The model id');
      N := Props.AddObject('params');
      N.AddStr('type', 'object');
      N.AddStr('description', 'The model''s parameters by name (e.g. {"prompt": "a red barn"}); ' +
        'leave out to use the defaults');
      N := Props.AddObject('placement');
      N.AddStr('type', 'string');
      E := N.AddArray('enum');
      E.Add(TJsonNode.NewString('new-object'));
      E.Add(TJsonNode.NewString('replace'));
      E.Add(TJsonNode.NewString('mask'));
      N.AddStr('description', 'Where the result goes; leave out for the model''s default');
      Req.Add(TJsonNode.NewString('model'));
    end
    else
      for I := 0 to High(Cmd.Params) do
      begin
        Props.Add(Cmd.Params[I].Name, ParamSchema(Cmd.Id, Cmd.Params[I]));
        if (Cmd.Params[I].Kind = mtRect) and not Cmd.Params[I].Optional then
          Req.Add(TJsonNode.NewString(Cmd.Params[I].Name));
      end;
    if Req.Count > 0 then
    begin
      Result.Add('required', Req);
      Req := nil;
    end;
  finally
    Req.Free;
  end;
  Result.AddBool('additionalProperties', False);
end;

function AgentCommandDescription(Cmd: TMacroCommand): string;
var
  Cat: string;
begin
  if Cmd.Id = AiRunCommandId then Exit(AiRunDescription);
  Cat := StringReplace(Cmd.Category, '/', ' > ', [rfReplaceAll]);
  Result := Cmd.Caption + ' (' + Cat + ' menu, command ' + Cmd.Id + ').';
  if (Pos('effect.', Cmd.Id) = 1) or (Pos('tone.', Cmd.Id) = 1) then
    Result := Result + ' Changes the active object, inside the selection when there is one.'
  else if Pos('mode.', Cmd.Id) = 1 then
    Result := Result + ' Converts every object of the image.'
  else if Pos('mask.', Cmd.Id) = 1 then
    Result := Result + ' Changes the selection (mask).';
  (* ---- adjmacro ---- *)
  if Assigned(Cmd.Query) then
    Result := Cmd.Caption + ' (read-only, changes nothing; query ' + Cmd.Id + ').';
  if Cmd.Help <> '' then Result := Result + ' ' + Cmd.Help;
  (* ---- end adjmacro ---- *)
end;

{ TAgentTool }

destructor TAgentTool.Destroy;
begin
  Schema.Free;
  inherited;
end;

function TAgentTool.ToJson: TJsonNode;
begin
  Result := TJsonNode.NewObject;
  Result.AddStr('type', 'function');
  Result.AddStr('name', Name);
  Result.AddStr('description', Description);
  Result.Add('parameters', Schema.Clone);
end;

{ TAgentToolList }

constructor TAgentToolList.Create;
begin
  inherited Create;
  FItems := TObjectList.Create(True);
  FNames := TStringList.Create;
  FNames.Sorted := True;
  FNames.CaseSensitive := True;
  ToolLimit := 128;
end;

destructor TAgentToolList.Destroy;
begin
  FNames.Free;
  FItems.Free;
  inherited;
end;

procedure TAgentToolList.Clear;
begin
  FNames.Clear;
  FItems.Clear;
end;

function TAgentToolList.GetItem(I: Integer): TAgentTool;
begin
  Result := TAgentTool(FItems[I]);
end;

function TAgentToolList.Count: Integer;
begin
  Result := FItems.Count;
end;

function TAgentToolList.UniqueName(const Base: string): string;
var
  K: Integer;
  Sfx: string;
begin
  Result := Base;
  K := 2;
  while FNames.IndexOf(Result) >= 0 do
  begin
    Sfx := '_' + IntToStr(K);
    Result := Copy(Base, 1, 64 - Length(Sfx)) + Sfx;
    Inc(K);
  end;
end;

function TAgentToolList.AddTool(const AName: string; AKind: TAgentToolKind;
  const ADesc: string; ASchema: TJsonNode; const ACmd: string): TAgentTool;
begin
  Result := TAgentTool.Create;
  Result.Name := UniqueName(AName);
  Result.Kind := AKind;
  Result.Description := ADesc;
  Result.Schema := ASchema;
  Result.CommandId := ACmd;
  FItems.Add(Result);
  FNames.AddObject(Result.Name, Result);
end;

function NoArgsSchema: TJsonNode;
begin
  Result := TJsonNode.NewObject;
  Result.AddStr('type', 'object');
  Result.AddObject('properties');
  Result.AddBool('additionalProperties', False);
end;

function EffectFoldSchema(Names: TStrings): TJsonNode;
var
  P, N, E: TJsonNode;
  I: Integer;
begin
  Result := TJsonNode.NewObject;
  Result.AddStr('type', 'object');
  P := Result.AddObject('properties');
  N := P.AddObject('name');
  N.AddStr('type', 'string');
  E := N.AddArray('enum');
  for I := 0 to Names.Count - 1 do E.Add(TJsonNode.NewString(Names[I]));
  N.AddStr('description', 'The effect');
  N := P.AddObject('params');
  N.AddStr('type', 'object');
  N.AddStr('description', 'The effect''s parameters by name; leave out for the defaults');
  E := Result.AddArray('required');
  E.Add(TJsonNode.NewString('name'));
  Result.AddBool('additionalProperties', False);
end;

procedure TAgentToolList.Build;
var
  I, K, NCmd: Integer;
  Cmd: TMacroCommand;
  S, Props, N: TJsonNode;
  Fold: Boolean;
  EffNames: TStringList;
  Desc, Ps: string;
begin
  Clear;
  (* inspection tools first: their names win over any command's *)
  AddTool('get_document', atGetDocument,
    'Size, bit depth, colour mode, resolution and colour profile of the open image, the ' +
    'number of objects, the active object and whether there is a selection.', NoArgsSchema);
  AddTool('list_objects', atListObjects,
    'The objects (layers), bottom (index 0) to top: name, kind, visibility, opacity (0..255), ' +
    'blend mode, group / clipping / layer-mask state, bounds and which one is active.',
    NoArgsSchema);
  AddTool('get_selection', atGetSelection,
    'The selection (mask): whether there is one and its bounding box.', NoArgsSchema);
  S := TJsonNode.NewObject;
  S.AddStr('type', 'object');
  Props := S.AddObject('properties');
  N := Props.AddObject('index');
  N.AddStr('type', 'integer');
  N.AddNum('minimum', 0);
  N.AddStr('description', 'Object index from list_objects (0 = bottom)');
  N := Props.AddObject('name');
  N.AddStr('type', 'string');
  N.AddStr('description', 'Object name (used when index is left out)');
  S.AddBool('additionalProperties', False);
  AddTool('select_object', atSelectObject,
    'Makes an object the active one, by index or by name. Most commands work on the active object.', S);

  NCmd := MacroCommandCount;
  Fold := Count + NCmd > ToolLimit;
  EffNames := TStringList.Create;
  try
    Desc := '';
    for I := 0 to NCmd - 1 do
    begin
      Cmd := MacroCommandAt(I);
      if Fold and (Pos('effect.', Cmd.Id) = 1) then
      begin
        EffNames.Add(Copy(Cmd.Id, 8, MaxInt));
        Ps := '';
        for K := 0 to High(Cmd.Params) do
        begin
          if Ps <> '' then Ps := Ps + ', ';
          Ps := Ps + Cmd.Params[K].Name;
          if Cmd.Params[K].HasRange then
            Ps := Ps + Format(' %s..%s', [MacroFloatStr(Cmd.Params[K].MinValue),
              MacroFloatStr(Cmd.Params[K].MaxValue)]);
        end;
        Desc := Desc + ' ' + Copy(Cmd.Id, 8, MaxInt);
        if Ps <> '' then Desc := Desc + ' (' + Ps + ')';
        Desc := Desc + ';';
        Continue;
      end;
      AddTool(AgentToolName(Cmd.Id), atCommand, AgentCommandDescription(Cmd),
        AgentCommandSchema(Cmd), Cmd.Id);
    end;
    (* ---- adjmacro: read-only queries ---- *)
    for I := 0 to MacroQueryCount - 1 do
    begin
      Cmd := MacroQueryAt(I);
      AddTool(AgentToolName(Cmd.Id), atQuery, AgentCommandDescription(Cmd),
        AgentCommandSchema(Cmd), Cmd.Id);
    end;
    (* ---- end adjmacro ---- *)
    if EffNames.Count > 0 then
      AddTool('effect', atEffect, 'Applies an effect (Effects menu) to the active object, ' +
        'inside the selection when there is one. Effects and parameters:' + Desc,
        EffectFoldSchema(EffNames));
  finally
    EffNames.Free;
  end;
end;

function TAgentToolList.Find(const AName: string): TAgentTool;
var
  I: Integer;
begin
  I := FNames.IndexOf(AName);
  if I < 0 then Result := nil else Result := TAgentTool(FNames.Objects[I]);
end;

function TAgentToolList.FindCommand(const CommandId: string): TAgentTool;
var
  I: Integer;
begin
  for I := 0 to Count - 1 do
    if (Items[I].Kind = atCommand) and (Items[I].CommandId = CommandId) then Exit(Items[I]);
  Result := nil;
end;

function TAgentToolList.ToJson: TJsonNode;
var
  I: Integer;
begin
  Result := TJsonNode.NewArray;
  for I := 0 to Count - 1 do Result.Add(Items[I].ToJson);
end;

(* ====================================================================== *)
(* arguments                                                              *)
(* ====================================================================== *)

function NodeInt(N: TJsonNode; out V: Integer): Boolean;
var
  D: Double;
begin
  Result := False;
  if N.Kind = jkNumber then D := N.Num
  else if N.Kind = jkString then
  begin
    if not TryStrToFloat(Trim(N.Str), D, GFS) then Exit;
  end
  else Exit;
  if (Frac(D) <> 0) or (Abs(D) > MaxInt) then Exit;
  V := Round(D);
  Result := True;
end;

function RectArg(N: TJsonNode; out S: string): Boolean;
var
  X, Y, W, H: Integer;

  function Part(const A, B: string; out V: Integer): Boolean;
  var
    C: TJsonNode;
  begin
    C := N.Find(A);
    if (C = nil) and (B <> '') then C := N.Find(B);
    Part := (C <> nil) and NodeInt(C, V);
  end;

begin
  Result := False;
  S := '';
  case N.Kind of
    jkObject:
      begin
        if not (Part('x', 'left', X) and Part('y', 'top', Y) and Part('w', 'width', W) and
          Part('h', 'height', H)) then Exit;
      end;
    jkArray:
      begin
        if N.Count <> 4 then Exit;
        if not (NodeInt(N[0], X) and NodeInt(N[1], Y) and NodeInt(N[2], W) and NodeInt(N[3], H)) then Exit;
      end;
    jkString:
      begin
        S := Trim(N.Str);
        Exit(S <> '');
      end;
  else
    Exit;
  end;
  S := Format('%d,%d,%d,%d', [X, Y, W, H]);
  Result := True;
end;

function ParamNames(Cmd: TMacroCommand): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(Cmd.Params) do
  begin
    if Result <> '' then Result := Result + ', ';
    Result := Result + Cmd.Params[I].Name;
  end;
  if Result = '' then Result := '(none)';
end;

(* a JSON object of model parameters -> the 'a=1 b="x y"' form of ai.run *)
function ObjectToParamText(N: TJsonNode): string;
var
  P: TMacroParams;
  I: Integer;
begin
  P := TMacroParams.Create;
  try
    for I := 0 to N.Count - 1 do
      if not N[I].IsNull then P.SetStr(N.Keys[I], N[I].AsText);
    Result := P.Encode;
  finally
    P.Free;
  end;
end;

function AgentArgsToParams(Cmd: TMacroCommand; Args: TJsonNode; P: TMacroParams;
  out Err: string): Boolean;
var
  I, K, V: Integer;
  N: TJsonNode;
  D: TMacroParamDef;
  S, Key: string;
  F: Double;
begin
  Result := False;
  Err := '';
  if (Args = nil) or (Args.Kind = jkNull) then Exit(True);
  if Args.Kind <> jkObject then
  begin
    Err := 'the arguments must be a JSON object';
    Exit;
  end;
  for I := 0 to Args.Count - 1 do
  begin
    Key := Args.Keys[I];
    N := Args[I];
    K := Cmd.ParamIndex(Key);
    if K < 0 then
    begin
      Err := Format('unknown parameter "%s"; the parameters are: %s', [Key, ParamNames(Cmd)]);
      Exit;
    end;
    if N.IsNull then Continue;
    D := Cmd.Params[K];
    case D.Kind of
      mtInt:
        begin
          if not NodeInt(N, V) then
          begin
            Err := Format('"%s" must be a whole number', [Key]);
            Exit;
          end;
          S := IntToStr(V);
        end;
      mtFloat:
        begin
          if N.Kind = jkNumber then F := N.Num
          else if not ((N.Kind = jkString) and TryStrToFloat(Trim(N.Str), F, GFS)) then
          begin
            Err := Format('"%s" must be a number', [Key]);
            Exit;
          end;
          S := MacroFloatStr(F);
        end;
      mtBool:
        begin
          if N.Kind = jkBool then
          begin
            if N.Bool then S := 'true' else S := 'false';
          end
          else if (N.Kind = jkString) and (SameText(N.Str, 'true') or SameText(N.Str, 'false')) then
            S := LowerCase(N.Str)
          else
          begin
            Err := Format('"%s" must be true or false', [Key]);
            Exit;
          end;
        end;
      mtString:
        begin
          if (Cmd.Id = AiRunCommandId) and (Key = 'params') and (N.Kind = jkObject) then
            S := ObjectToParamText(N)
          else if N.Kind in [jkString, jkNumber, jkBool] then
            S := N.AsText
          (* ---- adjmacro: a JSON parameter (settings, fx) given as an object ---- *)
          else if N.Kind in [jkObject, jkArray] then
            S := N.ToJson
          else
          begin
            Err := Format('"%s" must be a string', [Key]);
            Exit;
          end;
        end;
      mtColor:
        begin
          if N.Kind <> jkString then
          begin
            Err := Format('"%s" must be a colour string "#RRGGBB"', [Key]);
            Exit;
          end;
          S := Trim(N.Str);
          if (S <> '') and (S[1] <> '#') then S := '#' + S;
        end;
      mtRect:
        if not RectArg(N, S) then
        begin
          Err := Format('"%s" must be a rectangle {"x":..,"y":..,"w":..,"h":..}', [Key]);
          Exit;
        end;
    end;
    P.SetStr(D.Name, S);
  end;
  Result := True;
end;

(* ====================================================================== *)
(* confirmation policy                                                    *)
(* ====================================================================== *)

function RelWord(B: Boolean): string;
begin
  if B then Result := 'add' else Result := 'to';
end;

function AgentNeedsConfirm(Doc: TImgDocument; Cmd: TMacroCommand; P: TMacroParams;
  out Question: string): Boolean;
var
  Id, Obj, Est: string;
  M: TAiModel;
  Pr: TAiProvider;
  Values: TStringList;
  W, H: Integer;
  Remote: Boolean;
begin
  Question := '';
  Id := Cmd.Id;
  Obj := '';
  if (Doc <> nil) and (Doc.Count > 0) then Obj := '"' + Doc.ActiveLayer.Name + '"';
  if (Id = 'object.delete') then
    Question := 'Delete the object ' + Obj + '?'
  else if (Id = 'object.delete-group') then
  begin
    if P.Bool('contents', True) then Question := 'Delete the group ' + Obj + ' and everything in it?'
    else Question := 'Delete the group ' + Obj + ' (its objects stay)?';
  end
  else if (Id = 'object.merge-down') then
    Question := 'Merge ' + Obj + ' into the object below it?'
  else if (Id = 'object.merge-group') then
    Question := 'Merge the group ' + Obj + ' into one object?'
  else if (Id = 'image.flatten') then
    Question := 'Flatten the image into one object?'
  else if (Id = 'image.size') then
  begin
    if P.Str('units') = 'percent' then
      Question := Format('Resize the image to %d%% x %d%%?', [P.Int('width'), P.Int('height')])
    else
      Question := Format('Resize the image to %d x %d pixels?', [P.Int('width'), P.Int('height')]);
  end
  else if (Id = 'image.canvas-size') then
    Question := Format('Change the canvas size (%s %d x %d, anchor %s)?',
      [RelWord(P.Bool('relative')), P.Int('width'), P.Int('height'), P.Str('anchor')])
  else if (Id = 'image.crop') then
    Question := 'Crop the image to ' + P.Str('rect') + ' (x,y,width,height)?'
  else if (Id = 'image.crop-to-mask') then
    Question := 'Crop the image to the selection?'
  else if (Id = 'image.bit-depth') then
    Question := 'Convert the image to ' + P.Str('bits') + ' bits per channel?'
  else if Pos('mode.', Id) = 1 then
    Question := 'Convert every object of the image: ' + Cmd.Describe(P) + '?'
  else if (Id = 'file.export') then
    Question := 'Write a file: ' + Cmd.Describe(P) + '?'
  else if Id = AiRunCommandId then
  begin
    M := AiModels.Find(P.Str('model'));
    if M <> nil then
    begin
      Pr := AiFindProvider(M.Provider);
      if Pr <> nil then Remote := Pr.IsRemote else Remote := M.Provider <> 'onnx';
      if Remote then
      begin
        W := 0;
        H := 0;
        if (Doc <> nil) and (Doc.Count > 0) and (Doc.ActiveLayer.Raster <> nil) then
        begin
          W := Doc.ActiveLayer.Raster.Width;
          H := Doc.ActiveLayer.Raster.Height;
        end;
        Values := TStringList.Create;
        try
          AiDecodeValues(M, P.Str('params', ''), Values);
          Est := AiEstimateText(M, Values, W, H);
        finally
          Values.Free;
        end;
        Question := 'Run the cloud AI model "' + M.Name + '" on ' + Obj + '? The pixels are ' +
          'uploaded to Replicate and the run is billed to your Replicate account. ' + Est + '.';
      end;
    end;
  end;
  Result := Question <> '';
end;

(* ====================================================================== *)
(* inspection                                                             *)
(* ====================================================================== *)

function ObjKind(O: TImgObject): string;
begin
  if O.IsGroup then Result := 'group'
  else if O.IsAdjustment then Result := 'adjustment'
  else
    case O.PsdKind of
      1: Result := 'text';
      2: Result := 'smart-object';
      3: Result := 'shape';
    else
      Result := 'pixels';
    end;
end;

function AgentDocumentInfo(Doc: TImgDocument): string;
var
  N: TJsonNode;
  Prof: string;
begin
  N := TJsonNode.NewObject;
  try
    N.AddBool('ok', True);
    N.AddInt('width', Doc.Width);
    N.AddInt('height', Doc.Height);
    N.AddInt('bits_per_channel', Doc.BitDepth);
    N.AddStr('colour_mode', 'RGB');
    N.AddInt('dpi', Doc.DPI);
    if Length(Doc.IccProfile) = 0 then Prof := 'sRGB (no embedded profile)'
    else
    begin
      Prof := IccDescription(Doc.IccProfile);
      if Prof = '' then Prof := 'embedded profile (no description)';
    end;
    N.AddStr('colour_profile', Prof);
    N.AddStr('file_name', ExtractFileName(Doc.FileName));
    N.AddInt('object_count', Doc.Count);
    N.AddInt('active_index', Doc.ActiveIndex);
    if Doc.Count > 0 then N.AddStr('active_name', Doc.ActiveLayer.Name);
    N.AddBool('editing_layer_mask', Doc.MaskTarget);
    N.AddBool('has_selection', Doc.HasSelection);
    Result := N.ToJson;
  finally
    N.Free;
  end;
end;

function AgentObjectList(Doc: TImgDocument): string;
const
  MaxList = 200;
var
  N, A, O: TJsonNode;
  I, First: Integer;
  Ob: TImgObject;
begin
  N := TJsonNode.NewObject;
  try
    N.AddBool('ok', True);
    N.AddInt('count', Doc.Count);
    First := 0;
    if Doc.Count > MaxList then
    begin
      (* the top of the stack is what people usually mean *)
      First := Doc.Count - MaxList;
      N.AddStr('note', Format('only the top %d objects are listed', [MaxList]));
    end;
    A := N.AddArray('objects');
    for I := First to Doc.Count - 1 do
    begin
      Ob := Doc[I];
      O := A.Add(TJsonNode.NewObject);
      O.AddInt('index', I);
      O.AddStr('name', Ob.Name);
      O.AddStr('kind', ObjKind(Ob));
      O.AddBool('visible', Ob.Visible);
      O.AddInt('opacity', Ob.Opacity);
      O.AddStr('blend', MacroSlug(BlendModeName(Ob.BlendMode)));
      O.AddInt('depth', Ob.Depth);
      O.AddBool('clipped', Ob.Clipped);
      if Ob.LayerMask = nil then O.AddStr('layer_mask', 'none')
      else if Ob.LayerMask.Enabled then O.AddStr('layer_mask', 'enabled')
      else O.AddStr('layer_mask', 'disabled');
      O.AddBool('locked', Ob.Locked);
      if (Ob.Raster <> nil) and not Ob.IsGroup then O.Add('bounds', RectJson(Ob.DocRect));
      O.AddBool('active', I = Doc.ActiveIndex);
    end;
    Result := N.ToJson;
  finally
    N.Free;
  end;
end;

function AgentSelectionInfo(Doc: TImgDocument): string;
var
  N: TJsonNode;
  B: TIntRect;
begin
  N := TJsonNode.NewObject;
  try
    N.AddBool('ok', True);
    if Doc.HasSelection then
    begin
      B := Doc.Mask.Bounds;
      if (B.Right <= B.Left) or (B.Bottom <= B.Top) then
        N.AddBool('has_selection', False)
      else
      begin
        N.AddBool('has_selection', True);
        N.Add('bounds', RectJson(B));
      end;
    end
    else
    begin
      N.AddBool('has_selection', False);
      N.AddStr('note', 'no selection: commands work on the whole active object');
    end;
    Result := N.ToJson;
  finally
    N.Free;
  end;
end;

(* ====================================================================== *)
(* running a call                                                         *)
(* ====================================================================== *)

function OkResult(Doc: TImgDocument; const Done: string): string;
var
  N: TJsonNode;
begin
  N := TJsonNode.NewObject;
  try
    N.AddBool('ok', True);
    N.AddStr('done', Done);
    if Doc <> nil then
    begin
      N.AddInt('width', Doc.Width);
      N.AddInt('height', Doc.Height);
      N.AddInt('object_count', Doc.Count);
      N.AddInt('active_index', Doc.ActiveIndex);
      if Doc.Count > 0 then N.AddStr('active_name', Doc.ActiveLayer.Name);
    end;
    Result := N.ToJson;
  finally
    N.Free;
  end;
end;

function RunMacroTool(Host: TAgentHost; Cmd: TMacroCommand; Args: TJsonNode;
  out Status: TAgentToolStatus; out Summary: string): string;
var
  P, R: TMacroParams;
  Err, Q: string;
begin
  Status := tsError;
  Summary := Cmd.Caption;
  P := TMacroParams.Create;
  R := nil;
  try
    if not AgentArgsToParams(Cmd, Args, P, Err) then
    begin
      Summary := Cmd.Caption + ': ' + Err;
      Exit(ToolError(Cmd.Id + ': ' + Err));
    end;
    try
      R := ResolveMacroParams(Cmd, P);
    except
      on E: Exception do
      begin
        Summary := Cmd.Caption + ': ' + E.Message;
        Exit(ToolError(E.Message));
      end;
    end;
    Summary := Cmd.Describe(R);
    if AgentNeedsConfirm(Host.Doc, Cmd, R, Q) then
      if not Host.Confirm(Cmd.Caption, Q) then
      begin
        Status := tsDeclined;
        Summary := Summary + ': declined';
        Exit(ToolError(AgentDeclinedText));
      end;
    try
      Host.RunCommand(Cmd.Id, R, 'Agent: ' + Cmd.Caption);
    except
      on E: Exception do
      begin
        Summary := Cmd.Caption + ': ' + E.Message;
        Exit(ToolError(E.Message));
      end;
    end;
    Status := tsOk;
    Result := OkResult(Host.Doc, Cmd.Describe(R));
  finally
    R.Free;
    P.Free;
  end;
end;

(* ---- adjmacro: a read-only query; its JSON text goes back as is ---- *)
function RunQueryTool(Doc: TImgDocument; const Id: string; Args: TJsonNode;
  out Status: TAgentToolStatus; out Summary: string): string;
var
  Q: TMacroCommand;
  P: TMacroParams;
  Err: string;
begin
  Status := tsError;
  Q := FindMacroQuery(Id);
  if Q = nil then
  begin
    Summary := Id;
    Exit(ToolError('the query ' + Id + ' is no longer available'));
  end;
  Summary := Q.Caption;
  P := TMacroParams.Create;
  try
    if not AgentArgsToParams(Q, Args, P, Err) then
    begin
      Summary := Q.Caption + ': ' + Err;
      Exit(ToolError(Id + ': ' + Err));
    end;
    try
      Result := RunMacroQuery(Doc, Id, P);
    except
      on E: Exception do
      begin
        Summary := Q.Caption + ': ' + E.Message;
        Exit(ToolError(E.Message));
      end;
    end;
    Status := tsOk;
  finally
    P.Free;
  end;
end;
(* ---- end adjmacro ---- *)

function SelectObjectTool(Host: TAgentHost; Args: TJsonNode; out Status: TAgentToolStatus;
  out Summary: string): string;
var
  Doc: TImgDocument;
  Idx, I: Integer;
  N: TJsonNode;
  Nm: string;
  P: TMacroParams;
begin
  Status := tsError;
  Summary := 'Select object';
  Doc := Host.Doc;
  Idx := -1;
  N := nil;
  if (Args <> nil) and (Args.Kind = jkObject) then N := Args.Find('index');
  if (N <> nil) and not N.IsNull then
  begin
    if not NodeInt(N, Idx) then Exit(ToolError('"index" must be a whole number'));
  end
  else
  begin
    if (Args <> nil) and (Args.Kind = jkObject) then Nm := Args.GetStr('name', '') else Nm := '';
    if Nm = '' then Exit(ToolError('give "index" or "name"'));
    for I := Doc.Count - 1 downto 0 do
      if SameText(Doc[I].Name, Nm) then
      begin
        Idx := I;
        Break;
      end;
    if Idx < 0 then
      Exit(ToolError('no object is named "' + Nm + '"; call list_objects to see the names'));
  end;
  if (Idx < 0) or (Idx >= Doc.Count) then
    Exit(ToolError(Format('there is no object %d; the indexes go from 0 to %d', [Idx, Doc.Count - 1])));
  Summary := 'Select "' + Doc[Idx].Name + '"';
  if Idx <> Doc.ActiveIndex then
  begin
    P := TMacroParams.Create;
    try
      P.SetStr('which', 'index');
      P.SetInt('index', Idx);
      try
        Host.RunCommand('object.select', P, 'Agent: Select Object');
      except
        on E: Exception do
        begin
          Summary := Summary + ': ' + E.Message;
          Exit(ToolError(E.Message));
        end;
      end;
    finally
      P.Free;
    end;
  end;
  Status := tsOk;
  Result := OkResult(Doc, Summary);
end;

function AgentExecuteTool(Host: TAgentHost; Tools: TAgentToolList; const Name, Args: string;
  out Status: TAgentToolStatus; out Summary: string): string;
var
  T: TAgentTool;
  A, Sub: TJsonNode;
  Cmd: TMacroCommand;
  Doc: TImgDocument;
  En: string;
begin
  Status := tsError;
  Summary := Name;
  A := nil;
  try
    try
      T := Tools.Find(Name);
      if T = nil then
        Exit(ToolError('unknown tool "' + Name + '"'));
      if Trim(Args) = '' then A := TJsonNode.NewObject
      else
      begin
        A := JsonTryParse(Args);
        if A = nil then
        begin
          Summary := Name + ': unreadable arguments';
          Exit(ToolError('the arguments are not valid JSON'));
        end;
      end;
      Doc := Host.Doc;
      if Doc = nil then
      begin
        Summary := Name + ': no image open';
        Exit(ToolError('no image is open; ask the user to open or create one'));
      end;
      case T.Kind of
        atGetDocument:
          begin
            Summary := 'Looked at the image';
            Status := tsOk;
            Result := AgentDocumentInfo(Doc);
          end;
        atListObjects:
          begin
            Summary := 'Listed the objects';
            Status := tsOk;
            Result := AgentObjectList(Doc);
          end;
        atGetSelection:
          begin
            Summary := 'Looked at the selection';
            Status := tsOk;
            Result := AgentSelectionInfo(Doc);
          end;
        atSelectObject:
          Result := SelectObjectTool(Host, A, Status, Summary);
        atEffect:
          begin
            En := A.GetStr('name', '');
            Cmd := FindMacroCommand('effect.' + En);
            if (En = '') or (Cmd = nil) then
              Exit(ToolError('unknown effect "' + En + '"'));
            Sub := A.Find('params');
            if (Sub <> nil) and (Sub.Kind <> jkObject) then
              Exit(ToolError('"params" must be an object'));
            Result := RunMacroTool(Host, Cmd, Sub, Status, Summary);
          end;
        (* ---- adjmacro ---- *)
        atQuery:
          Result := RunQueryTool(Doc, T.CommandId, A, Status, Summary);
        (* ---- end adjmacro ---- *)
      else
        begin
          Cmd := FindMacroCommand(T.CommandId);
          if Cmd = nil then
            Exit(ToolError('the command ' + T.CommandId + ' is no longer available'));
          Result := RunMacroTool(Host, Cmd, A, Status, Summary);
        end;
      end;
    except
      on E: Exception do
      begin
        Status := tsError;
        Summary := Name + ': ' + E.Message;
        Result := ToolError(E.Message);
      end;
    end;
  finally
    A.Free;
  end;
end;

(* ====================================================================== *)
(* replies and errors                                                     *)
(* ====================================================================== *)

function AgentParseReply(Reply: TJsonNode; out Text: string; var Calls: TAgentToolCallArray;
  out Err: string): Boolean;
var
  Outp, It, C, E: TJsonNode;
  I, J, N: Integer;
  T, St: string;
begin
  Result := False;
  Text := '';
  Err := '';
  SetLength(Calls, 0);
  if (Reply = nil) or (Reply.Kind <> jkObject) then
  begin
    Err := 'the reply is not a JSON object';
    Exit;
  end;
  St := Reply.GetStr('status', '');
  E := Reply.Find('error');
  if (E <> nil) and not E.IsNull then
  begin
    if E.Kind = jkObject then Err := E.GetStr('message', E.ToJson) else Err := E.AsText;
    Exit;
  end;
  if (St = 'failed') or (St = 'cancelled') then
  begin
    Err := 'the response ' + St;
    Exit;
  end;
  Outp := Reply.Find('output');
  if (Outp = nil) or (Outp.Kind <> jkArray) then
  begin
    Err := 'the reply has no "output"';
    Exit;
  end;
  for I := 0 to Outp.Count - 1 do
  begin
    It := Outp[I];
    if It.Kind <> jkObject then Continue;
    T := It.GetStr('type', '');
    if T = 'message' then
    begin
      C := It.Find('content');
      if (C <> nil) and (C.Kind = jkArray) then
      begin
        for J := 0 to C.Count - 1 do
          if (C[J].Kind = jkObject) and ((C[J].GetStr('type', '') = 'output_text') or
            (C[J].GetStr('type', '') = 'text')) then
          begin
            if Text <> '' then Text := Text + #10;
            Text := Text + C[J].GetStr('text', '');
          end;
      end
      else if (C <> nil) and (C.Kind = jkString) then
        Text := Text + C.Str;
    end
    else if T = 'function_call' then
    begin
      N := Length(Calls);
      SetLength(Calls, N + 1);
      Calls[N].CallId := It.GetStr('call_id', It.GetStr('id', ''));
      Calls[N].Name := It.GetStr('name', '');
      C := It.Find('arguments');
      if C = nil then Calls[N].Arguments := '{}'
      else if C.Kind = jkString then Calls[N].Arguments := C.Str
      else Calls[N].Arguments := C.ToJson;
      if Calls[N].CallId = '' then Calls[N].CallId := 'call_' + IntToStr(N);
    end;
  end;
  Result := True;
end;

function AgentHttpErrorText(const Url: string; Resp: TAiHttpResponse): string;
var
  N, E: TJsonNode;
  Msg, Body: string;
begin
  if Resp.Status = 0 then
  begin
    if Resp.TimedOut then Result := 'The gateway at ' + Url + ' did not answer in time.'
    else Result := 'Could not reach the gateway at ' + Url + ': ' + Resp.Error;
    Exit;
  end;
  Msg := '';
  Body := Resp.BodyText;
  N := JsonTryParse(Body);
  try
    if (N <> nil) and (N.Kind = jkObject) then
    begin
      E := N.Find('error');
      if (E <> nil) and (E.Kind = jkObject) then
        Msg := E.GetStr('message', '')
      else if (E <> nil) and (E.Kind = jkString) then
      begin
        Msg := N.GetStr('message', '');
        if Msg = '' then Msg := E.Str;
      end;
      if Msg = '' then Msg := N.GetStr('message', N.GetStr('detail', ''));
    end;
  finally
    N.Free;
  end;
  if Msg = '' then
  begin
    Msg := Trim(Body);
    if Length(Msg) > 300 then Msg := Copy(Msg, 1, 300) + '...';
  end;
  Result := Format('The gateway answered %d', [Resp.Status]);
  if Msg <> '' then Result := Result + ': ' + Msg;
  if Resp.Status = 401 then
    Result := Result + ' (check the gateway token in Agent Settings)'
  else if Resp.Status = 404 then
    Result := Result + ' (is the gateway URL right? It should be the base address of an OpenAI-compatible gateway, e.g. http://127.0.0.1:8088 or .../v1)';
end;

function AgentDefaultSystemPrompt: string;
begin
  Result :=
    'You are the assistant inside FMXPaint, an image editor. You change the user''s open ' +
    'image only by calling the tools; each tool is one of FMXPaint''s commands.' + #10 +
    '- An image is a stack of objects (layers). Index 0 is the bottom. Most commands work on ' +
    'the active object, and only inside the selection when there is one.' + #10 +
    '- Inspect before you act: call get_document and list_objects first, select_object to ' +
    'pick the object to work on, and get_selection when the selection matters.' + #10 +
    '- Every command you run is one undo step; the user can undo all of your changes at ' +
    'once from the Agent panel, so prefer doing the job over asking.' + #10 +
    '- Some commands (deleting, merging, flattening, resizing or cropping the image, mode ' +
    'and bit-depth changes, paid AI models) ask the user first. If the user declines, do ' +
    'not retry it.' + #10 +
    '- You cannot see the pixels; reason from names, sizes and what the user tells you.' + #10 +
    '- Colours are "#RRGGBB"; rectangles are {"x","y","w","h"} in document pixels.' + #10 +
    '- When a tool fails, read the error and fix the call. When you are done, say in one ' +
    'or two sentences what you changed.';
  (* ---- adjmacro ---- *)
  if (FindMacroCommand('adjust.add') <> nil) and (FindMacroQuery('adjust.get') <> nil) then
    Result := Result + #10 + '- For tone and colour changes that stay editable, add an ' +
      'adjustment layer (adjust_add); read its settings with adjust_get and change them with ' +
      'adjust_set.';
  (* ---- end adjmacro ---- *)
  (* ---- maskcmd ---- *)
  if FindMacroQuery('object.mask-get') <> nil then
    Result := Result + #10 + '- The mask_* tools change the selection. A layer mask (it hides ' +
      'parts of one object, group or adjustment layer) is changed with the object_mask-* ' +
      'tools, e.g. object_mask-from-selection then object_mask-invert; read it with ' +
      'object_mask-get.';
  (* ---- end maskcmd ---- *)
end;

{ TAgentSession }

constructor TAgentSession.Create(ATransport: TAiTransport; OwnsTransport: Boolean);
begin
  inherited Create;
  FTransport := ATransport;
  FOwnsTransport := OwnsTransport;
  FHistory := TJsonNode.NewArray;
  FTools := TAgentToolList.Create;
  BaseUrl := AgentDefaultUrl;
  MaxSteps := AgentDefaultMaxSteps;
  TimeoutMs := 300000;
  SystemPrompt := AgentDefaultSystemPrompt;
end;

destructor TAgentSession.Destroy;
begin
  FTools.Free;
  FHistory.Free;
  if FOwnsTransport then FTransport.Free;
  inherited;
end;

procedure TAgentSession.Reset;
begin
  FHistory.Clear;
  FSteps := 0;
  Usage.InputTokens := 0;
  Usage.OutputTokens := 0;
end;

function TAgentSession.Endpoint: string;
var
  B: string;
begin
  B := Trim(BaseUrl);
  if B = '' then B := AgentDefaultUrl;
  while (B <> '') and (B[Length(B)] = '/') do Delete(B, Length(B), 1);
  if SameText(Copy(B, Length(B) - 2, 3), '/v1') then Delete(B, Length(B) - 2, 3);
  Result := B + '/v1/responses';
end;

function MessageItem(const Role, PartType, Text: string): TJsonNode;
var
  C, P: TJsonNode;
begin
  Result := TJsonNode.NewObject;
  Result.AddStr('type', 'message');
  Result.AddStr('role', Role);
  C := Result.AddArray('content');
  P := C.Add(TJsonNode.NewObject);
  P.AddStr('type', PartType);
  P.AddStr('text', Text);
end;

function TAgentSession.BuildRequest: TJsonNode;
var
  Inp: TJsonNode;
  I: Integer;
begin
  Result := TJsonNode.NewObject;
  (* no "model" = the gateway's default model *)
  if Trim(Model) <> '' then Result.AddStr('model', Trim(Model));
  Inp := Result.AddArray('input');
  (* the gateway ignores "instructions": the system prompt is a message *)
  if SystemPrompt <> '' then Inp.Add(MessageItem('system', 'input_text', SystemPrompt));
  for I := 0 to FHistory.Count - 1 do Inp.Add(FHistory[I].Clone);
  if FTools.Count = 0 then FTools.Build;
  Result.Add('tools', FTools.ToJson);
  Result.AddStr('tool_choice', 'auto');
  Result.AddBool('store', False);
  Result.AddBool('stream', Streaming); (* chat21 *)
end;

(* ---- chat21 ---- *)
function TAgentSession.Streaming: Boolean;
begin
  Result := Stream and not FTryPlain and not SameText(FNoStreamUrl, Endpoint);
end;

(* an HTTP error that may mean "no streaming here": the request is worth
   one more try without "stream" (not for auth, rate limits, time-outs or
   server faults, which the plain request would meet as well) *)
function StreamRefusal(Resp: TAiHttpResponse): Boolean;
var
  B: string;
begin
  case Resp.Status of
    400, 404, 405, 406, 415, 422, 501: Result := True;
    401, 403, 408, 429: Result := False;
  else
    begin
      B := LowerCase(Resp.BodyText);
      Result := (Resp.Status >= 400) and (Resp.Status < 500) and (Pos('stream', B) > 0);
    end;
  end;
end;
(* ---- end chat21 ---- *)

procedure TAgentSession.StreamDelta(const Delta: string);
begin
  if Assigned(OnDelta) then OnDelta(Self, Delta);
end;

procedure TAgentSession.Event(Kind: TAgentEventKind; const Text: string; Status: TAgentToolStatus);
begin
  if Assigned(OnEvent) then OnEvent(Self, Kind, Text, Status);
end;

function TAgentSession.DoDispatch(const Call: TAgentToolCall; out Status: TAgentToolStatus;
  out Summary: string): string;
begin
  Status := tsError;
  Summary := Call.Name;
  if not Assigned(OnDispatch) then Exit(ToolError('tools are not available'));
  try
    Result := OnDispatch(Self, Call, Status, Summary);
  except
    on E: Exception do
    begin
      Status := tsError;
      Summary := Call.Name + ': ' + E.Message;
      Result := ToolError(E.Message);
    end;
  end;
end;

function TAgentSession.RunTurn(const UserText: string; Job: TAiJob; out Info: string): TAgentOutcome;
var
  Body, Reply, It, Outp: TJsonNode;
  Req: TAiHttpRequest;
  Resp: TAiHttpResponse;
  Calls: TAgentToolCallArray;
  Text, Err, Output, Summary, Url: string;
  I, J: Integer;
  St: TAgentToolStatus;
  U: TJsonNode;
  Sse: TResponsesStream; (* chat21 *)
begin
  Info := '';
  FSteps := 0;
  Sse := nil;
  FTryPlain := False;
  FLastStatus := -1;
  FHistory.Add(MessageItem('user', 'input_text', UserText));
  if FTools.Count = 0 then FTools.Build;
  Url := Endpoint;
  while True do
  begin
    if (Job <> nil) and Job.Cancelled then
    begin
      Info := 'Stopped.';
      Exit(aoCancelled);
    end;
    if FSteps >= MaxSteps then
    begin
      Info := Format('Stopped after %d steps (the step limit in Agent Settings).', [FSteps]);
      Exit(aoStepCap);
    end;
    Inc(FSteps);
    Event(aeRequest, 'step ' + IntToStr(FSteps));
    Body := BuildRequest;
    (* ---- chat21: a streamed request feeds the event assembler ---- *)
    FreeAndNil(Sse);
    FStreamed := False;
    if Streaming then
    begin
      Sse := TResponsesStream.Create;
      Sse.OnTextDelta := StreamDelta;
      Req := TAiStreamRequest.Create('POST', Url);
      TAiStreamRequest(Req).OnData := Sse.Feed;
    end
    else
      Req := TAiHttpRequest.Create('POST', Url);
    (* ---- end chat21 ---- *)
    Resp := nil;
    Reply := nil;
    try
      Req.SetHeader('Content-Type', 'application/json');
      if Sse <> nil then Req.SetHeader('Accept', 'text/event-stream, application/json') (* chat21 *)
      else Req.SetHeader('Accept', 'application/json');
      if Token <> '' then Req.SetHeader('Authorization', 'Bearer ' + Token);
      Req.Body := JsonToBytes(Body);
      Req.TimeoutMs := TimeoutMs;
      FreeAndNil(Body);
      Resp := FTransport.Send(Req, Job);
      if (Job <> nil) and Job.Cancelled then
      begin
        Info := 'Stopped.';
        Exit(aoCancelled);
      end;
      (* ---- chat21: streaming refused: the same step once more without it ---- *)
      if (Sse <> nil) and ((Resp.Status < 200) or (Resp.Status > 299)) and StreamRefusal(Resp) then
      begin
        FTryPlain := True;
        Dec(FSteps);
        Continue;
      end;
      if FTryPlain then
      begin
        (* it worked without: this gateway does not stream *)
        if (Resp.Status >= 200) and (Resp.Status <= 299) then FNoStreamUrl := Endpoint;
        FTryPlain := False;
      end;
      (* ---- end chat21 ---- *)
      if (Resp.Status < 200) or (Resp.Status > 299) then
      begin
        FLastStatus := Resp.Status; (* chat21 *)
        Info := AgentHttpErrorText(Url, Resp);
        Event(aeError, Info);
        Exit(aoError);
      end;
      (* ---- chat21: the events assembled, else the body as JSON ---- *)
      if Sse <> nil then
      begin
        Sse.Finish;
        Reply := Sse.Reply;
        FStreamed := Reply <> nil;
      end;
      if Reply = nil then Reply := JsonTryParse(Resp.BodyText);
      (* ---- end chat21 ---- *)
      if not AgentParseReply(Reply, Text, Calls, Err) then
      begin
        Info := 'The gateway''s reply could not be used: ' + Err;
        Event(aeError, Info);
        Exit(aoError);
      end;
      U := Reply.Find('usage');
      if (U <> nil) and (U.Kind = jkObject) then
      begin
        Inc(Usage.InputTokens, U.GetInt('input_tokens', 0));
        Inc(Usage.OutputTokens, U.GetInt('output_tokens', 0));
      end;
      if Text <> '' then
      begin
        FHistory.Add(MessageItem('assistant', 'output_text', Text));
        Event(aeAssistant, Text);
      end;
      if Length(Calls) = 0 then
      begin
        Info := Text;
        Exit(aoDone);
      end;
      (* the calls go back exactly as they came (a provider signature the
         gateway added must survive), then one output per call *)
      Outp := Reply.Find('output');
      for I := 0 to Outp.Count - 1 do
      begin
        It := Outp[I];
        if (It.Kind = jkObject) and (It.GetStr('type', '') = 'function_call') then
        begin
          It := It.Clone;
          It.Remove('status');
          FHistory.Add(It);
        end;
      end;
      for J := 0 to High(Calls) do
      begin
        if (Job <> nil) and Job.Cancelled then
        begin
          Output := ToolError('cancelled by the user before it ran');
          St := tsError;
        end
        else
        begin
          Event(aeToolStart, Calls[J].Name);
          Output := DoDispatch(Calls[J], St, Summary);
          Event(aeToolDone, Summary, St);
        end;
        It := FHistory.Add(TJsonNode.NewObject);
        It.AddStr('type', 'function_call_output');
        It.AddStr('call_id', Calls[J].CallId);
        It.AddStr('output', Output);
      end;
    finally
      Body.Free;
      Reply.Free;
      Resp.Free;
      Req.Free;
      FreeAndNil(Sse); (* chat21 *)
    end;
  end;
end;

initialization
  GFS := FormatSettings;
  GFS.DecimalSeparator := '.';
  GFS.ThousandSeparator := ',';

end.
