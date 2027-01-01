program TestAgent;

(*
  FMXPaint - agent tests (console): the tool list built from the macro
  registry (a schema for every command, the name mapping and its way back,
  plug-in commands, folding effects past the tool limit), the request
  shape for the PasClaw gateway's /v1/responses route, reply parsing, a
  scripted conversation through a fake transport (inspect, apply, a
  declined confirmation, answer; undo), cancel, the step cap and the error
  paths (HTTP errors with the gateway's message, bad tool names and
  arguments).

  Build (from the repository root):
    fpc -Mdelphi -O2 -Fusrc -Fisrc -Futests -Fitests tests/TestAgent.dpr
  TestAgent --gateway http://127.0.0.1:PORT [token]
    drives one turn through a real gateway (see tests/agent_mock_llm.py)
    instead of the unit tests. Exit code 1 when any check fails.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgJson, ImgMacro, ImgUndo, ImgAi, ImgAiReplicate,
  ImgAgent, AiFakeTransport, AgentHttpTransport;

var
  Passed, Failed: Integer;

procedure Check(Cond: Boolean; const Name: string);
begin
  if Cond then
    Inc(Passed)
  else
  begin
    Inc(Failed);
    WriteLn('FAIL: ', Name);
  end;
end;

function Contains(const S, Part: string): Boolean;
begin
  Result := Pos(Part, S) > 0;
end;

(* ---------------------------------------------------------------- *)
(* a host over a document and an undo stack                          *)
(* ---------------------------------------------------------------- *)

type
  TTestHost = class(TAgentHost)
  public
    D: TImgDocument;
    U: TUndoStack;
    Answer: Boolean;
    Questions: TStringList;
    Ran: TStringList;
    constructor Create(ADoc: TImgDocument);
    destructor Destroy; override;
    function Doc: TImgDocument; override;
    procedure RunCommand(const Id: string; P: TMacroParams; const UndoName: string); override;
    function Confirm(const Title, Question: string): Boolean; override;
  end;

  TEvents = class
  public
    Log: TStringList;
    Host: TTestHost;
    Tools: TAgentToolList;
    CancelOnTool: Integer;   (* sets Job.Cancelled when this many tools ran; 0 = never *)
    Job: TAiJob;
    Count: Integer;
    constructor Create;
    destructor Destroy; override;
    procedure OnEvent(Sender: TAgentSession; Kind: TAgentEventKind; const Text: string;
      Status: TAgentToolStatus);
    function OnDispatch(Sender: TAgentSession; const Call: TAgentToolCall;
      out Status: TAgentToolStatus; out Summary: string): string;
  end;

constructor TTestHost.Create(ADoc: TImgDocument);
begin
  inherited Create;
  D := ADoc;
  U := TUndoStack.Create(D);
  Questions := TStringList.Create;
  Ran := TStringList.Create;
  Answer := True;
end;

destructor TTestHost.Destroy;
begin
  Ran.Free;
  Questions.Free;
  U.Free;
  inherited;
end;

function TTestHost.Doc: TImgDocument;
begin
  Result := D;
end;

procedure TTestHost.RunCommand(const Id: string; P: TMacroParams; const UndoName: string);
begin
  U.Push(UndoName);
  try
    ExecuteMacroCommand(D, Id, P);
  except
    U.Undo;
    raise;
  end;
  D.Changed;
  MacroRecorder.Add(Id, P);
  Ran.Add(Id);
end;

function TTestHost.Confirm(const Title, Question: string): Boolean;
begin
  Questions.Add(Question);
  Result := Answer;
end;

constructor TEvents.Create;
begin
  inherited Create;
  Log := TStringList.Create;
end;

destructor TEvents.Destroy;
begin
  Log.Free;
  inherited;
end;

procedure TEvents.OnEvent(Sender: TAgentSession; Kind: TAgentEventKind; const Text: string;
  Status: TAgentToolStatus);
const
  KN: array[TAgentEventKind] of string = ('request', 'assistant', 'tool', 'done', 'error');
  SN: array[TAgentToolStatus] of string = ('ok', 'error', 'declined');
begin
  if Kind = aeToolDone then Log.Add(KN[Kind] + ' ' + SN[Status] + ': ' + Text)
  else Log.Add(KN[Kind] + ': ' + Text);
end;

function TEvents.OnDispatch(Sender: TAgentSession; const Call: TAgentToolCall;
  out Status: TAgentToolStatus; out Summary: string): string;
begin
  Inc(Count);
  Result := AgentExecuteTool(Host, Tools, Call.Name, Call.Arguments, Status, Summary);
  if (CancelOnTool > 0) and (Count >= CancelOnTool) and (Job <> nil) then Job.Cancelled := True;
end;

function MakeDoc: TImgDocument;
var
  X, Y: Integer;
  O: TImgObject;
begin
  Result := TImgDocument.Create(40, 30, clWhitePx);
  Result[0].Name := 'Photo';
  for Y := 0 to 29 do
    for X := 0 to 39 do
      Result[0].Raster[X, Y] := MakePixel((X * 6) and 255, (Y * 8) and 255, 100);
  O := Result.AddObject('Sky');
  O.Raster[1, 1] := MakePixel(10, 20, 200);
  Result.ActiveIndex := 1;
end;

(* ---------------------------------------------------------------- *)
(* gateway replies, shaped like PasClaw's BuildResponsesObject        *)
(* ---------------------------------------------------------------- *)

function FC(const CallId, Name, Args: string): string;
begin
  Result := Format('{"id":"fc_%s","type":"function_call","status":"completed","call_id":%s,' +
    '"name":%s,"arguments":%s}', [CallId, JsonQuote(CallId), JsonQuote(Name), JsonQuote(Args)]);
end;

function Msg(const Text: string): string;
begin
  Result := '{"id":"msg_1","type":"message","status":"completed","role":"assistant",' +
    '"content":[{"type":"output_text","text":' + JsonQuote(Text) + ',"annotations":[]}]}';
end;

function Reply(const Items: array of string): string;
var
  I: Integer;
  S: string;
begin
  S := '';
  for I := 0 to High(Items) do
  begin
    if S <> '' then S := S + ',';
    S := S + Items[I];
  end;
  Result := '{"id":"resp_abc","object":"response","created_at":1,"model":"mock-model",' +
    '"status":"completed","parallel_tool_calls":false,"tool_choice":"auto","tools":[],' +
    '"error":null,"incomplete_details":null,"instructions":null,"previous_response_id":null,' +
    '"output":[' + S + '],"usage":{"input_tokens":120,"output_tokens":30,"total_tokens":150}}';
end;

function BodyOf(Fake: TFakeTransport; I: Integer): TJsonNode;
begin
  Result := JsonParse(Fake[I].BodyText);
end;

(* the function_call_output for CallId in a request body; '' = none *)
function OutputFor(Body: TJsonNode; const CallId: string): string;
var
  Inp: TJsonNode;
  I: Integer;
begin
  Result := '';
  Inp := Body.Find('input');
  for I := 0 to Inp.Count - 1 do
    if (Inp[I].GetStr('type', '') = 'function_call_output') and (Inp[I].GetStr('call_id', '') = CallId) then
      Exit(Inp[I].GetStr('output', ''));
end;

(* ---------------------------------------------------------------- *)
(* tools from the registry                                           *)
(* ---------------------------------------------------------------- *)

function ValidName(const S: string): Boolean;
var
  I: Integer;
begin
  Result := (Length(S) >= 1) and (Length(S) <= 64);
  for I := 1 to Length(S) do
    if not CharInSet(S[I], ['a'..'z', 'A'..'Z', '0'..'9', '_', '-']) then Result := False;
end;

procedure ExecNothing(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
begin
end;

procedure TestSchemas;
var
  L: TAgentToolList;
  I, K, Bad, BadName, BadBack: Integer;
  Cmd: TMacroCommand;
  T: TAgentTool;
  Props, N, Arr: TJsonNode;
  J: string;
  Names: TStringList;
begin
  L := TAgentToolList.Create;
  Names := TStringList.Create;
  try
    L.Build;
    Check(L.Find('get_document') <> nil, 'tools: get_document');
    Check(L.Find('list_objects') <> nil, 'tools: list_objects');
    Check(L.Find('get_selection') <> nil, 'tools: get_selection');
    Check(L.Find('select_object') <> nil, 'tools: select_object');
    Check(L.Find('get_snapshot') = nil, 'tools: no snapshot (the gateway drops images)');
    Check(L.Count = MacroCommandCount + MacroQueryCount + 4, Format('tools: one per command (%d tools, %d commands)',
      [L.Count, MacroCommandCount])); (* adjmacro: + queries *)
    Bad := 0;
    BadName := 0;
    BadBack := 0;
    for I := 0 to MacroCommandCount - 1 do
    begin
      Cmd := MacroCommandAt(I);
      T := L.FindCommand(Cmd.Id);
      if T = nil then
      begin
        Inc(Bad);
        WriteLn('  no tool for ', Cmd.Id);
        Continue;
      end;
      if not ValidName(T.Name) then Inc(BadName);
      if (L.Find(T.Name) <> T) or (L.Find(T.Name).CommandId <> Cmd.Id) then Inc(BadBack);
      if T.Schema.GetStr('type') <> 'object' then Inc(Bad);
      if T.Description = '' then Inc(Bad);
      Props := T.Schema.Find('properties');
      if Cmd.Id = AiRunCommandId then
      begin
        if (Props.Find('model') = nil) or (Props.Find('model').Find('enum') = nil) or
          (Props.Find('model').Find('enum').Count <> AiModels.Count) then Inc(Bad);
        Continue;
      end;
      if Props.Count <> Length(Cmd.Params) then
      begin
        Inc(Bad);
        WriteLn('  property count differs for ', Cmd.Id);
      end;
      for K := 0 to High(Cmd.Params) do
      begin
        N := Props.Find(Cmd.Params[K].Name);
        if N = nil then
        begin
          Inc(Bad);
          Continue;
        end;
        case Cmd.Params[K].Kind of
          mtInt: if N.GetStr('type') <> 'integer' then Inc(Bad);
          mtFloat: if N.GetStr('type') <> 'number' then Inc(Bad);
          mtBool: if N.GetStr('type') <> 'boolean' then Inc(Bad);
          mtString:
            begin
              if N.GetStr('type') <> 'string' then Inc(Bad);
              if (Cmd.Params[K].Choices <> '') and (N.Find('enum') = nil) then Inc(Bad);
            end;
          mtColor: if (N.GetStr('type') <> 'string') or (N.Find('pattern') = nil) then Inc(Bad);
          mtRect: if (N.GetStr('type') <> 'object') or (N.Find('properties').Find('w') = nil) then Inc(Bad);
        end;
        if Cmd.Params[K].HasRange then
          if (N.GetNum('minimum', -1e300) <> Cmd.Params[K].MinValue) or
            (N.GetNum('maximum', 1e300) <> Cmd.Params[K].MaxValue) then
          begin
            Inc(Bad);
            WriteLn('  range differs for ', Cmd.Id, '.', Cmd.Params[K].Name);
          end;
        if N.GetStr('description') = '' then Inc(Bad);
      end;
    end;
    Check(Bad = 0, Format('tools: schema of every command (%d problems)', [Bad]));
    Check(BadName = 0, 'tools: every name matches ^[a-zA-Z0-9_-]{1,64}$');
    Check(BadBack = 0, 'tools: every name maps back to its command');
    for I := 0 to L.Count - 1 do Names.Add(L[I].Name);
    Names.Sorted := True;
    Names.Duplicates := dupIgnore;
    Check(Names.Count = L.Count, 'tools: names are unique');

    (* a few exact schemas *)
    T := L.FindCommand('effect.gaussian-blur');
    Check((T <> nil) and (T.Name = 'effect_gaussian-blur'), 'tools: effect.gaussian-blur name');
    T := L.FindCommand('image.flip');
    N := T.Schema.Find('properties').Find('direction');
    Arr := N.Find('enum');
    Check((Arr <> nil) and (Arr.Count = 2) and (Arr[0].Str = 'horizontal') and
      (N.GetStr('default') = 'horizontal'), 'tools: string choices become an enum with the default');
    T := L.FindCommand('image.size');
    N := T.Schema.Find('properties').Find('width');
    Check((N.GetStr('type') = 'integer') and (N.GetNum('minimum') = 1) and (N.GetNum('default') = 800),
      'tools: int min and default');
    T := L.FindCommand('mask.rect');
    Arr := T.Schema.Find('required');
    Check((Arr <> nil) and (Arr.Count = 1) and (Arr[0].Str = 'rect'), 'tools: rect parameters are required');
    T := L.FindCommand('edit.fill');
    Check(T.Schema.Find('properties').Find('color').GetStr('default') = '#000000',
      'tools: colour default as #RRGGBB');
    T := L.FindCommand('tone.curves');
    Check(Contains(T.Schema.Find('properties').Find('rgb').GetStr('description'), '128,160'),
      'tools: curves explain the point format');
    Check(Contains(L.FindCommand('effect.gaussian-blur').Description, 'Gaussian Blur'),
      'tools: description from the caption');
    Check(Contains(L.FindCommand('effect.gaussian-blur').Description, 'Effects > Blur'),
      'tools: description from the category');

    (* the whole tools array is valid JSON with function entries *)
    N := L.ToJson;
    try
      J := N.ToJson;
    finally
      N.Free;
    end;
    N := JsonParse(J);
    try
      Check((N.Count = L.Count) and (N[0].GetStr('type') = 'function') and (N[0].Find('parameters') <> nil),
        'tools: JSON round trip');
    finally
      N.Free;
    end;
  finally
    Names.Free;
    L.Free;
  end;
end;

procedure TestNames;
var
  L: TAgentToolList;
  A, B, C: TAgentTool;
  Long: string;
begin
  Check(AgentToolName('effect.gaussian-blur') = 'effect_gaussian-blur', 'names: dots');
  Check(AgentToolName('a b/c') = 'a_b_c', 'names: other characters');
  Long := 'plugin.' + StringOfChar('x', 80);
  Check(Length(AgentToolName(Long)) = 64, 'names: long ids are shortened to 64');
  Check(AgentToolName(Long) <> AgentToolName(Long + 'y'), 'names: shortened ids stay distinct');
  (* a plug-in registering commands gets tools; colliding names stay apart *)
  RegisterMacroCommand('plugin.my-thing', 'My Thing', 'Plug-ins', [MPInt('amount', 'Amount', 5, 0, 10)], ExecNothing);
  RegisterMacroCommand('plugin_my-thing', 'My Other Thing', 'Plug-ins', [], ExecNothing);
  RegisterMacroCommand(Long, 'Long', 'Plug-ins', [], ExecNothing);
  L := TAgentToolList.Create;
  try
    L.Build;
    A := L.FindCommand('plugin.my-thing');
    B := L.FindCommand('plugin_my-thing');
    C := L.FindCommand(Long);
    Check((A <> nil) and (B <> nil) and (C <> nil), 'names: plug-in commands become tools');
    if (A <> nil) and (B <> nil) then
    begin
      Check(A.Name <> B.Name, 'names: a collision gets a different name');
      Check((L.Find(A.Name).CommandId = 'plugin.my-thing') and (L.Find(B.Name).CommandId = 'plugin_my-thing'),
        'names: both map back');
      Check(ValidName(A.Name) and ValidName(B.Name), 'names: collision names are valid');
    end;
    if C <> nil then Check(L.Find(C.Name).CommandId = Long, 'names: long id maps back');
  finally
    L.Free;
  end;
end;

procedure TestFold;
var
  L: TAgentToolList;
  H: TTestHost;
  Doc: TImgDocument;
  Out_, Sum: string;
  St: TAgentToolStatus;
  Px: TPixel;
begin
  L := TAgentToolList.Create;
  Doc := MakeDoc;
  H := TTestHost.Create(Doc);
  try
    L.ToolLimit := 60;
    L.Build;
    Check(L.Find('effect') <> nil, 'fold: one effect tool past the limit');
    Check(L.FindCommand('effect.gaussian-blur') = nil, 'fold: no per-effect tools');
    Check(L.FindCommand('tone.curves') <> nil, 'fold: other commands stay');
    Check(Contains(L.Find('effect').Description, 'gaussian-blur (radius'), 'fold: effect parameters listed');
    Doc.ActiveIndex := 0;
    Px := Doc[0].Raster[3, 3];
    Out_ := AgentExecuteTool(H, L, 'effect', '{"name":"invert"}', St, Sum);
    Check(St = tsOk, 'fold: effect runs (' + Out_ + ')');
    Check(Doc[0].Raster[3, 3].R = 255 - Px.R, 'fold: effect changed the pixels');
    Out_ := AgentExecuteTool(H, L, 'effect', '{"name":"no-such"}', St, Sum);
    Check((St = tsError) and Contains(Out_, 'unknown effect'), 'fold: unknown effect is a tool error');
    Out_ := AgentExecuteTool(H, L, 'effect', '{"name":"gaussian-blur","params":{"radius":2}}', St, Sum);
    Check(St = tsOk, 'fold: effect with params (' + Out_ + ')');
  finally
    H.Free;
    Doc.Free;
    L.Free;
  end;
end;

(* ---------------------------------------------------------------- *)
(* arguments, inspection, confirmation                               *)
(* ---------------------------------------------------------------- *)

procedure TestExecute;
var
  L: TAgentToolList;
  H: TTestHost;
  Doc: TImgDocument;
  Out_, Sum: string;
  St: TAgentToolStatus;
  N: TJsonNode;
  N0: Integer;
begin
  L := TAgentToolList.Create;
  Doc := MakeDoc;
  H := TTestHost.Create(Doc);
  try
    L.Build;
    Out_ := AgentExecuteTool(H, L, 'get_document', '', St, Sum);
    N := JsonParse(Out_);
    try
      Check((St = tsOk) and (N.GetInt('width') = 40) and (N.GetInt('height') = 30) and
        (N.GetInt('bits_per_channel') = 8) and (N.GetInt('object_count') = 2) and
        (N.GetStr('active_name') = 'Sky') and (N.GetStr('colour_mode') = 'RGB') and
        (N.Find('dpi') <> nil) and Contains(N.GetStr('colour_profile'), 'sRGB'), 'inspect: get_document');
    finally
      N.Free;
    end;
    Out_ := AgentExecuteTool(H, L, 'list_objects', '{}', St, Sum);
    N := JsonParse(Out_);
    try
      Check((N.Find('objects').Count = 2) and (N.Find('objects')[1].GetStr('name') = 'Sky') and
        N.Find('objects')[1].GetBool('active') and (N.Find('objects')[0].GetStr('blend') = 'normal') and
        (N.Find('objects')[0].Find('bounds').GetInt('w') = 40) and
        (N.Find('objects')[0].GetStr('layer_mask') = 'none') and
        (N.Find('objects')[0].GetStr('kind') = 'pixels'), 'inspect: list_objects');
    finally
      N.Free;
    end;
    Out_ := AgentExecuteTool(H, L, 'get_selection', '', St, Sum);
    Check(Contains(Out_, '"has_selection":false'), 'inspect: no selection');
    Out_ := AgentExecuteTool(H, L, 'mask_rect', '{"rect":{"x":2,"y":3,"w":10,"h":5}}', St, Sum);
    Check(St = tsOk, 'execute: mask.rect with a rect object (' + Out_ + ')');
    Out_ := AgentExecuteTool(H, L, 'get_selection', '', St, Sum);
    Check(Contains(Out_, '"bounds":{"x":2,"y":3,"w":10,"h":5}'), 'inspect: selection bounds (' + Out_ + ')');
    AgentExecuteTool(H, L, 'mask_none', '', St, Sum);

    (* select_object by name and index *)
    Out_ := AgentExecuteTool(H, L, 'select_object', '{"name":"photo"}', St, Sum);
    Check((St = tsOk) and (Doc.ActiveIndex = 0) and (H.Ran[H.Ran.Count - 1] = 'object.select'),
      'select_object: by name, through the command runner');
    Out_ := AgentExecuteTool(H, L, 'select_object', '{"index":1}', St, Sum);
    Check((St = tsOk) and (Doc.ActiveIndex = 1), 'select_object: by index');
    Out_ := AgentExecuteTool(H, L, 'select_object', '{"index":7}', St, Sum);
    Check((St = tsError) and Contains(Out_, 'there is no object 7'), 'select_object: bad index');
    Out_ := AgentExecuteTool(H, L, 'select_object', '{"name":"Nope"}', St, Sum);
    Check((St = tsError) and Contains(Out_, 'no object is named'), 'select_object: bad name');

    (* argument errors come back as tool errors *)
    Out_ := AgentExecuteTool(H, L, 'no_such_tool', '{}', St, Sum);
    Check((St = tsError) and Contains(Out_, 'unknown tool'), 'errors: unknown tool');
    Out_ := AgentExecuteTool(H, L, 'image_size', '{"width":"wide"}', St, Sum);
    Check((St = tsError) and Contains(Out_, 'whole number'), 'errors: wrong type');
    Out_ := AgentExecuteTool(H, L, 'image_size', '{"width":10.5}', St, Sum);
    Check((St = tsError) and Contains(Out_, 'whole number'), 'errors: fraction for an int');
    Out_ := AgentExecuteTool(H, L, 'image_flip', '{"direction":"sideways"}', St, Sum);
    Check((St = tsError) and (Out_ <> ''), 'errors: not among the choices (' + Out_ + ')');
    Out_ := AgentExecuteTool(H, L, 'effect_gaussian-blur', '{"radius":100000}', St, Sum);
    Check((St = tsError) and (Out_ <> ''), 'errors: out of range (' + Out_ + ')');
    Out_ := AgentExecuteTool(H, L, 'effect_gaussian-blur', '{"radios":3}', St, Sum);
    Check((St = tsError) and Contains(Out_, 'unknown parameter') and Contains(Out_, 'radius'),
      'errors: unknown parameter lists the right ones');
    Out_ := AgentExecuteTool(H, L, 'effect_gaussian-blur', '{radius: 3', St, Sum);
    Check((St = tsError) and Contains(Out_, 'not valid JSON'), 'errors: malformed arguments');
    Out_ := AgentExecuteTool(H, L, 'edit_fill', '{"color":"red"}', St, Sum);
    Check(St = tsError, 'errors: bad colour');
    N0 := H.U.Count;
    Out_ := AgentExecuteTool(H, L, 'edit_fill', '{"color":"#FF0000"}', St, Sum);
    Check((St = tsOk) and (Doc[1].Raster[5, 5].R = 255) and (H.U.Count = N0 + 1),
      'execute: fill with a colour, one undo step');
    Check(Contains(Sum, 'Fill'), 'execute: summary names the command (' + Sum + ')');
    Out_ := AgentExecuteTool(H, L, 'object_opacity', '{"opacity":128}', St, Sum);
    Check((St = tsOk) and (Doc[1].Opacity = 128) and Contains(Out_, '"ok":true'), 'execute: opacity');
    Out_ := AgentExecuteTool(H, L, 'tone_curves', '{"rgb":"0,0 128,160 255,255"}', St, Sum);
    Check(St = tsOk, 'execute: curves (' + Out_ + ')');

    (* confirmations *)
    H.Answer := False;
    N0 := Doc.Count;
    Out_ := AgentExecuteTool(H, L, 'object_delete', '{}', St, Sum);
    Check((St = tsDeclined) and (Doc.Count = N0) and Contains(Out_, 'declined'), 'confirm: declined delete is not run');
    Check(Contains(H.Questions[H.Questions.Count - 1], 'Sky'), 'confirm: the question names the object');
    Out_ := AgentExecuteTool(H, L, 'image_flatten', '{}', St, Sum);
    Check(St = tsDeclined, 'confirm: flatten asks');
    Out_ := AgentExecuteTool(H, L, 'image_size', '{"width":20,"height":15}', St, Sum);
    Check((St = tsDeclined) and (Doc.Width = 40) and Contains(H.Questions[H.Questions.Count - 1], '20 x 15'),
      'confirm: resize asks');
    Out_ := AgentExecuteTool(H, L, 'image_crop', '{"rect":{"x":0,"y":0,"w":5,"h":5}}', St, Sum);
    Check(St = tsDeclined, 'confirm: crop asks');
    Out_ := AgentExecuteTool(H, L, 'image_bit-depth', '{"bits":"16"}', St, Sum);
    Check(St = tsDeclined, 'confirm: bit depth asks');
    Out_ := AgentExecuteTool(H, L, 'mode_grayscale', '{}', St, Sum);
    Check(St = tsDeclined, 'confirm: mode change asks');
    Out_ := AgentExecuteTool(H, L, 'object_merge-down', '{}', St, Sum);
    Check(St = tsDeclined, 'confirm: merge asks');
    Out_ := AgentExecuteTool(H, L, 'ai_run', '{"model":"remove-bg-fast"}', St, Sum);
    Check((St = tsDeclined) and Contains(H.Questions[H.Questions.Count - 1], 'Replicate') and
      Contains(H.Questions[H.Questions.Count - 1], '$'), 'confirm: a paid AI model shows the price (' +
      H.Questions[H.Questions.Count - 1] + ')');
    N0 := H.Questions.Count;
    AgentExecuteTool(H, L, 'effect_invert', '{}', St, Sum);
    Check((St = tsOk) and (H.Questions.Count = N0), 'confirm: ordinary commands do not ask');
    H.Answer := True;
    N0 := Doc.Count;
    Out_ := AgentExecuteTool(H, L, 'object_delete', '{}', St, Sum);
    Check((St = tsOk) and (Doc.Count = N0 - 1), 'confirm: accepted delete runs');

    (* a failing command is a tool error and leaves no undo step *)
    N0 := H.U.CurrentIndex;
    Out_ := AgentExecuteTool(H, L, 'object_merge-down', '{}', St, Sum);
    Check((St = tsError) and (H.U.CurrentIndex = N0), 'errors: a failing command (' + Out_ + ')');
  finally
    H.Free;
    Doc.Free;
    L.Free;
  end;
end;

procedure TestNoDoc;
var
  L: TAgentToolList;
  H: TTestHost;
  Out_, Sum: string;
  St: TAgentToolStatus;
begin
  L := TAgentToolList.Create;
  H := TTestHost.Create(nil);
  try
    L.Build;
    Out_ := AgentExecuteTool(H, L, 'get_document', '', St, Sum);
    Check((St = tsError) and Contains(Out_, 'no image is open'), 'errors: no document');
  finally
    H.Free;
    L.Free;
  end;
end;

(* ---------------------------------------------------------------- *)
(* request and reply                                                 *)
(* ---------------------------------------------------------------- *)

procedure TestRequest;
var
  S: TAgentSession;
  B, Inp: TJsonNode;
  Fake: TFakeTransport;
begin
  Fake := TFakeTransport.Create;
  S := TAgentSession.Create(Fake);
  try
    Check(S.Endpoint = 'http://127.0.0.1:8088/v1/responses', 'request: default endpoint');
    S.BaseUrl := 'http://host:9/v1/';
    Check(S.Endpoint = 'http://host:9/v1/responses', 'request: base with /v1');
    S.BaseUrl := 'http://host:9';
    S.History.Add(JsonParse('{"type":"message","role":"user","content":[{"type":"input_text","text":"hi"}]}'));
    B := S.BuildRequest;
    try
      Check(B.Find('model') = nil, 'request: no model = the gateway default');
      Inp := B.Find('input');
      Check((Inp <> nil) and (Inp.Count = 2), 'request: system + history');
      Check((Inp[0].GetStr('role') = 'system') and (Inp[0].GetStr('type') = 'message') and
        (Inp[0].Find('content')[0].GetStr('type') = 'input_text') and
        Contains(Inp[0].Find('content')[0].GetStr('text'), 'FMXPaint'), 'request: system prompt as a system message');
      Check(B.Find('instructions') = nil, 'request: no instructions field (the gateway ignores it)');
      Check(B.Find('previous_response_id') = nil, 'request: stateless');
      Check((B.Find('tools') <> nil) and (B.Find('tools').Count = S.Tools.Count) and (S.Tools.Count > 50),
        'request: tools');
      Check(B.Find('tools')[0].GetStr('type') = 'function', 'request: function tools');
      Check(B.GetStr('tool_choice') = 'auto', 'request: tool_choice');
      Check(not B.GetBool('stream', True), 'request: not streamed');
    finally
      B.Free;
    end;
    S.Model := 'my-model';
    B := S.BuildRequest;
    try
      Check(B.GetStr('model') = 'my-model', 'request: model when set');
    finally
      B.Free;
    end;
  finally
    S.Free;
  end;
end;

procedure TestParse;
var
  R: TJsonNode;
  Text, Err: string;
  Calls: TAgentToolCallArray;
begin
  R := JsonParse(Reply([Msg('Let me look.'), FC('call_1', 'get_document', '{}'),
    FC('call_2', 'effect_gaussian-blur', '{"radius":3}')]));
  try
    Check(AgentParseReply(R, Text, Calls, Err), 'parse: ok');
    Check(Text = 'Let me look.', 'parse: text');
    Check(Length(Calls) = 2, 'parse: two calls');
    Check((Calls[0].CallId = 'call_1') and (Calls[0].Name = 'get_document') and (Calls[0].Arguments = '{}'),
      'parse: first call');
    Check((Calls[1].Name = 'effect_gaussian-blur') and (Calls[1].Arguments = '{"radius":3}'),
      'parse: arguments as text');
  finally
    R.Free;
  end;
  R := JsonParse(Reply([Msg('Done.')]));
  try
    Check(AgentParseReply(R, Text, Calls, Err) and (Length(Calls) = 0) and (Text = 'Done.'), 'parse: text only');
  finally
    R.Free;
  end;
  R := JsonParse('{"id":"x","status":"failed","output":[],"error":{"code":"server_error",' +
    '"message":"provider Chat() raised: boom"}}');
  try
    Check(not AgentParseReply(R, Text, Calls, Err) and Contains(Err, 'boom'), 'parse: failed response');
  finally
    R.Free;
  end;
  Check(not AgentParseReply(nil, Text, Calls, Err), 'parse: nil');
end;

(* ---------------------------------------------------------------- *)
(* the loop                                                          *)
(* ---------------------------------------------------------------- *)

procedure TestLoop;
var
  Fake: TFakeTransport;
  S: TAgentSession;
  Ev: TEvents;
  H: TTestHost;
  Doc: TImgDocument;
  Job: TAiJob;
  Info, O: string;
  Oc: TAgentOutcome;
  B, Inp: TJsonNode;
  Px: TPixel;
  Start, I, FcCount: Integer;
begin
  Fake := TFakeTransport.Create;
  S := TAgentSession.Create(Fake);
  Ev := TEvents.Create;
  Doc := MakeDoc;
  H := TTestHost.Create(Doc);
  Job := TAiJob.Create;
  try
    Ev.Host := H;
    Ev.Tools := S.Tools;
    S.OnEvent := Ev.OnEvent;
    S.OnDispatch := Ev.OnDispatch;
    S.Token := 'sk-pasclaw-test';
    S.Tools.Build;
    (* 1: inspect; 2: select + apply + delete (declined); 3: answer *)
    Fake.AddText('POST', '/v1/responses', 200, Reply([Msg('Let me look at the image first.'),
      FC('c1', 'get_document', '{}'), FC('c2', 'list_objects', '{}')]), 1);
    Fake.AddText('POST', '/v1/responses', 200, Reply([
      FC('c3', 'select_object', '{"name":"Photo"}'),
      FC('c4', 'effect_invert', '{}'),
      FC('c5', 'object_delete', '{}')]), 1);
    Fake.AddText('POST', '/v1/responses', 200, Reply([Msg('I inverted the photo. You declined deleting it.')]), 1);
    H.Answer := False;
    Px := Doc[0].Raster[5, 5];
    Start := H.U.CurrentIndex;
    Oc := S.RunTurn('Invert the photo and then delete it.', Job, Info);
    Check(Oc = aoDone, 'loop: done');
    Check(Info = 'I inverted the photo. You declined deleting it.', 'loop: final answer');
    Check(Fake.Count = 3, Format('loop: three requests (%d)', [Fake.Count]));
    Check(S.Steps = 3, 'loop: steps');
    Check(Contains(Fake[0].Headers, 'Authorization: Bearer sk-pasclaw-test'), 'loop: gateway token as a bearer header');
    Check(Contains(Fake[0].Url, '/v1/responses'), 'loop: the responses route');
    (* request 2 answers both inspection calls *)
    B := BodyOf(Fake, 1);
    try
      O := OutputFor(B, 'c1');
      Check(Contains(O, '"width":40'), 'loop: get_document output reaches the model');
      Check(Contains(OutputFor(B, 'c2'), '"name":"Sky"'), 'loop: list_objects output reaches the model');
      Inp := B.Find('input');
      FcCount := 0;
      for I := 0 to Inp.Count - 1 do
        if Inp[I].GetStr('type') = 'function_call' then Inc(FcCount);
      Check(FcCount = 2, 'loop: the calls go back with the history');
      Check((Inp[1].GetStr('role') = 'user') and (Inp[2].GetStr('role') = 'assistant'),
        'loop: user then assistant text in the history');
      Check(Inp[3].GetStr('call_id') = 'c1', 'loop: function_call after the assistant text');
      Check(Inp[3].Find('status') = nil, 'loop: status dropped from echoed calls');
    finally
      B.Free;
    end;
    B := BodyOf(Fake, 2);
    try
      Check(Contains(OutputFor(B, 'c4'), '"ok":true'), 'loop: the command result reaches the model');
      Check(Contains(OutputFor(B, 'c5'), 'declined'), 'loop: a declined confirmation reaches the model');
      Check(Contains(OutputFor(B, 'c1'), '"width":40'), 'loop: the full history is resent (stateless)');
    finally
      B.Free;
    end;
    Check(Doc[0].Raster[5, 5].R = 255 - Px.R, 'loop: the effect was applied');
    Check(Doc.Count = 2, 'loop: the declined delete did not run');
    Check(H.U.CurrentIndex - Start = 2, Format('loop: two undo steps (select, invert): %d',
      [H.U.CurrentIndex - Start]));
    Check(H.Questions.Count = 1, 'loop: one confirmation');
    Check(Ev.Log.IndexOf('done declined: Delete Object: declined') >= 0, 'loop: declined event (' + Ev.Log.Text + ')');
    Check(Ev.Log.IndexOf('assistant: Let me look at the image first.') >= 0, 'loop: assistant text event');
    Check(S.Usage.InputTokens = 360, 'loop: usage counted');
    (* undo the agent's changes of the turn *)
    H.U.RevertTo(Start);
    Check((Doc[0].Raster[5, 5].R = Px.R) and (Doc.ActiveIndex = 1), 'loop: reverting to the turn start undoes it all');

    (* a second turn continues the conversation *)
    Fake.ClearRules;
    Fake.ClearLog;
    Fake.AddText('POST', '/v1/responses', 200, Reply([Msg('Sure.')]), 1);
    Oc := S.RunTurn('Thanks', Job, Info);
    B := BodyOf(Fake, 0);
    try
      Inp := B.Find('input');
      Check((Oc = aoDone) and (Inp[Inp.Count - 1].GetStr('role') = 'user') and
        (Inp.Count > 8), 'loop: next turn carries the earlier one');
    finally
      B.Free;
    end;
    S.Reset;
    Check(S.History.Count = 0, 'loop: new conversation');
  finally
    Job.Free;
    H.Free;
    Doc.Free;
    Ev.Free;
    S.Free;
  end;
end;

procedure TestCancelCapErrors;
var
  Fake: TFakeTransport;
  S: TAgentSession;
  Ev: TEvents;
  H: TTestHost;
  Doc: TImgDocument;
  Job: TAiJob;
  Info: string;
  Oc: TAgentOutcome;
  B: TJsonNode;
begin
  Fake := TFakeTransport.Create;
  S := TAgentSession.Create(Fake);
  Ev := TEvents.Create;
  Doc := MakeDoc;
  H := TTestHost.Create(Doc);
  Job := TAiJob.Create;
  try
    Ev.Host := H;
    Ev.Tools := S.Tools;
    Ev.Job := Job;
    S.OnEvent := Ev.OnEvent;
    S.OnDispatch := Ev.OnDispatch;
    S.Tools.Build;

    (* cancel before the turn: no request *)
    Job.Cancelled := True;
    Oc := S.RunTurn('hello', Job, Info);
    Check((Oc = aoCancelled) and (Fake.Count = 0), 'cancel: before the first request');

    (* cancel during the first of two calls: the second is not run *)
    Job.Cancelled := False;
    S.Reset;
    Ev.CancelOnTool := 1;
    Fake.AddText('POST', '/v1/responses', 200, Reply([FC('k1', 'effect_invert', '{}'),
      FC('k2', 'effect_invert', '{}')]), 0);
    Oc := S.RunTurn('invert twice', Job, Info);
    Check(Oc = aoCancelled, 'cancel: between calls');
    Check(Fake.Count = 1, 'cancel: no further request');
    Check(Ev.Count = 1, 'cancel: the second call did not run');
    Check(Contains(S.History[S.History.Count - 1].GetStr('output'), 'cancelled'),
      'cancel: the skipped call still gets an output');

    (* the step cap *)
    Job.Cancelled := False;
    Ev.CancelOnTool := 0;
    S.Reset;
    Fake.ClearLog;
    S.MaxSteps := 3;
    Oc := S.RunTurn('loop forever', Job, Info);
    Check((Oc = aoStepCap) and (Fake.Count = 3) and Contains(Info, '3 steps'), 'step cap: stops after 3 requests');
    S.MaxSteps := AgentDefaultMaxSteps;

    (* HTTP errors carry the gateway's message *)
    Fake.ClearRules;
    Fake.ClearLog;
    S.Reset;
    Fake.AddText('POST', '/v1/responses', 401,
      '{"error":"unauthorized","message":"missing or invalid bearer token"}', 1);
    Oc := S.RunTurn('hi', Job, Info);
    Check((Oc = aoError) and Contains(Info, '401') and Contains(Info, 'missing or invalid bearer token') and
      Contains(Info, 'token'), 'errors: 401 (' + Info + ')');
    Fake.AddText('POST', '/v1/responses', 502, '{"id":"resp_x","status":"failed","output":[],' +
      '"error":{"code":"server_error","message":"provider Chat() raised: no key"}}', 1);
    Oc := S.RunTurn('hi', Job, Info);
    Check((Oc = aoError) and Contains(Info, '502') and Contains(Info, 'no key'), 'errors: 502 (' + Info + ')');
    Fake.AddText('POST', '/v1/responses', 503, '{"error":{"message":"no provider configured","type":"server_error"}}', 1);
    Oc := S.RunTurn('hi', Job, Info);
    Check((Oc = aoError) and Contains(Info, 'no provider configured'), 'errors: 503 (' + Info + ')');
    Fake.AddText('POST', '/v1/responses', 0, '', 1);
    Oc := S.RunTurn('hi', Job, Info);
    Check((Oc = aoError) and Contains(Info, 'Could not reach'), 'errors: network (' + Info + ')');
    Fake.AddText('POST', '/v1/responses', 200, 'not json', 1);
    Oc := S.RunTurn('hi', Job, Info);
    Check((Oc = aoError) and Contains(Info, 'could not be used'), 'errors: unreadable reply (' + Info + ')');

    (* a bad tool call goes back to the model, which recovers *)
    Fake.ClearRules;
    Fake.ClearLog;
    S.Reset;
    Fake.AddText('POST', '/v1/responses', 200, Reply([FC('b1', 'make_it_pretty', '{}'),
      FC('b2', 'effect_gaussian-blur', '{"radius":"big"}')]), 1);
    Fake.AddText('POST', '/v1/responses', 200, Reply([Msg('Sorry, fixed.')]), 1);
    Oc := S.RunTurn('blur', Job, Info);
    Check(Oc = aoDone, 'errors: the loop continues after bad calls');
    B := BodyOf(Fake, 1);
    try
      Check(Contains(OutputFor(B, 'b1'), 'unknown tool'), 'errors: unknown tool reaches the model');
      Check(Contains(OutputFor(B, 'b2'), 'must be a number'), 'errors: bad argument reaches the model');
    finally
      B.Free;
    end;
    (* no dispatcher: an error output, not an exception *)
    S.OnDispatch := nil;
    Fake.ClearRules;
    Fake.AddText('POST', '/v1/responses', 200, Reply([FC('n1', 'get_document', '{}')]), 1);
    Fake.AddText('POST', '/v1/responses', 200, Reply([Msg('ok')]), 1);
    Oc := S.RunTurn('x', Job, Info);
    Check(Oc = aoDone, 'errors: no dispatcher');
  finally
    Job.Free;
    H.Free;
    Doc.Free;
    Ev.Free;
    S.Free;
  end;
end;

(* ---------------------------------------------------------------- *)
(* a real gateway (TestAgent --gateway URL [token])                  *)
(* ---------------------------------------------------------------- *)

procedure RunGateway(const Url, Token: string);
var
  T: TFpHttpTransport;
  S: TAgentSession;
  Ev: TEvents;
  H: TTestHost;
  Doc: TImgDocument;
  Job: TAiJob;
  Info: string;
  Oc: TAgentOutcome;
  Px: TPixel;
  Start, I: Integer;
begin
  T := TFpHttpTransport.Create;
  S := TAgentSession.Create(T, False);
  Ev := TEvents.Create;
  Doc := MakeDoc;
  H := TTestHost.Create(Doc);
  Job := TAiJob.Create;
  try
    S.BaseUrl := Url;
    S.Token := Token;
    S.TimeoutMs := 60000;
    Ev.Host := H;
    Ev.Tools := S.Tools;
    S.OnEvent := Ev.OnEvent;
    S.OnDispatch := Ev.OnDispatch;
    S.Tools.Build;
    H.Answer := False;      (* decline the delete *)
    Px := Doc[0].Raster[5, 5];
    Start := H.U.CurrentIndex;
    Oc := S.RunTurn('Invert the photo, then delete the Sky object.', Job, Info);
    for I := 0 to Ev.Log.Count - 1 do WriteLn('  event ', Ev.Log[I]);
    for I := 0 to T.Log.Count - 1 do WriteLn('  http  ', T.Log[I]);
    WriteLn('  outcome ', Ord(Oc), ': ', Info);
    Check(Oc = aoDone, 'gateway: the turn finished (' + Info + ')');
    Check(S.Steps >= 3, Format('gateway: several round trips (%d)', [S.Steps]));
    Check(Doc[0].Raster[5, 5].R = 255 - Px.R, 'gateway: the photo was inverted');
    Check(Doc.Count = 2, 'gateway: the declined delete did not run');
    Check(H.Questions.Count = 1, 'gateway: one confirmation');
    Check(Contains(Info, 'declined'), 'gateway: the model heard about the refusal');
    Check(H.U.CurrentIndex > Start, 'gateway: undo steps');
  finally
    Job.Free;
    H.Free;
    Doc.Free;
    Ev.Free;
    S.Free;
    T.Free;
  end;
end;

begin
  Passed := 0;
  Failed := 0;
  try
    if (ParamCount >= 2) and (ParamStr(1) = '--gateway') then
    begin
      if ParamCount >= 3 then RunGateway(ParamStr(2), ParamStr(3)) else RunGateway(ParamStr(2), '');
    end
    else
    begin
      TestSchemas;
      TestNames;
      TestFold;
      TestExecute;
      TestNoDoc;
      TestRequest;
      TestParse;
      TestLoop;
      TestCancelCapErrors;
    end;
  except
    on E: Exception do
    begin
      Inc(Failed);
      WriteLn('FAIL: exception ', E.ClassName, ': ', E.Message);
      {$IFDEF FPC}DumpExceptionBacktrace(Output);{$ENDIF}
    end;
  end;
  WriteLn(Format('TestAgent: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
