program TestChat21;

(*
  FMXPaint - round 21 chat tests (console):
  - the SSE parser (ImgSse.TSseParser): events cut into chunks at every
    possible place (one byte at a time, every split point of the whole
    stream, fixed and irregular chunk sizes): CR, LF and CR LF line ends
    (a CR LF split between chunks), multi-line data, comments, a BOM,
    "event", "id", "retry", unknown fields, UTF-8 characters cut in two;
  - the Responses stream assembler (TResponsesStream): text deltas as they
    come, a function call built from its argument deltas, the final
    response.completed object, a stream without it, response.failed and
    error events, a plain JSON body (a gateway that does not stream);
  - the agent loop streaming (TAgentSession.Stream): "stream": true in the
    request, deltas through OnDelta, a streamed tool call run and
    answered, the answer; a non-streaming gateway still works;
  - undo: CanRedo only when there is something to redo (fresh, after a
    command, undo, redo, a new command).

  Build (from the repository root):
    fpc -Mdelphi -O2 -Fusrc -Fisrc -Futests -Fitests tests/TestChat21.dpr
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgJson, ImgMacro, ImgUndo, ImgAi, ImgAiReplicate,
  ImgSse, ImgAgent, AiFakeTransport;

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
(* SSE parser                                                        *)
(* ---------------------------------------------------------------- *)

type
  TSink = class
  public
    Log: TStringList;
    constructor Create;
    destructor Destroy; override;
    procedure OnEvent(const EventName, Data: string);
  end;

constructor TSink.Create;
begin
  inherited Create;
  Log := TStringList.Create;
end;

destructor TSink.Destroy;
begin
  Log.Free;
  inherited;
end;

procedure TSink.OnEvent(const EventName, Data: string);
begin
  Log.Add(EventName + '=' + StringReplace(Data, #10, '\n', [rfReplaceAll]));
end;

(* the stream in chunks: Cuts are byte offsets where a chunk ends *)
function ParseChunks(const B: TBytes; const Cuts: array of Integer; out LastId: string;
  out Retry: Integer): string;
var
  P: TSseParser;
  K: TSink;
  I, From, To_: Integer;
begin
  P := TSseParser.Create;
  K := TSink.Create;
  try
    P.OnEvent := K.OnEvent;
    From := 0;
    for I := 0 to High(Cuts) do
    begin
      To_ := Min(Cuts[I], Length(B));
      if To_ > From then P.FeedBytes(B, From, To_ - From);
      From := Max(From, To_);
    end;
    if From < Length(B) then P.FeedBytes(B, From, Length(B) - From);
    P.Finish;
    LastId := P.LastId;
    Retry := P.Retry;
    Result := StringReplace(Trim(K.Log.Text), sLineBreak, '|', [rfReplaceAll]);
  finally
    K.Free;
    P.Free;
  end;
end;

function ParseAll(const B: TBytes): string;
var
  Id: string;
  R: Integer;
begin
  Result := ParseChunks(B, [], Id, R);
end;

function ParseBytewise(const B: TBytes): string;
var
  Cuts: array of Integer;
  I, R: Integer;
  Id: string;
begin
  SetLength(Cuts, Length(B));
  for I := 0 to High(Cuts) do Cuts[I] := I + 1;
  Result := ParseChunks(B, Cuts, Id, R);
end;

procedure TestSse;
const
  (* "é" is C3 A9 and "€" E2 82 AC in UTF-8: cut in two at some splits *)
  Src = 'retry: 1500'#13#10 +
    ': keep-alive'#10 +
    'event: response.created'#13 +
    'data: {"a":1}'#13#10 +
    #13#10 +
    'data: first line'#10 +
    'data:second line'#10 +
    'data:  two spaces'#10 +
    'id: 42'#10 +
    'unknown: x'#10 +
    'data'#10 +
    #10 +
    'event: delta'#10 +
    'data: caf' + #$C3#$A9 + ' ' + #$E2#$82#$AC + '5'#13#10#13#10 +
    'event: empty'#10 +
    #10 +
    'data: tail without blank line';
  Want = 'response.created={"a":1}|message=first line\nsecond line\n two spaces\n|' +
    'delta=caf' + #$C3#$A9 + ' ' + #$E2#$82#$AC + '5|message=tail without blank line';
var
  B, Bom: TBytes;
  Cuts: array of Integer;
  I, J, R, Bad: Integer;
  Id, S: string;
begin
  SetLength(B, Length(Src));
  for I := 1 to Length(Src) do B[I - 1] := Ord(Src[I]);
  S := ParseAll(B);
  Check(S = Want, 'sse: whole stream -> ' + S);
  S := ParseChunks(B, [], Id, R);
  Check(Id = '42', 'sse: id field');
  Check(R = 1500, 'sse: retry field');
  Check(ParseBytewise(B) = Want, 'sse: one byte at a time');
  (* every single split point, then every pair of split points *)
  Bad := 0;
  for I := 1 to Length(B) - 1 do
    if ParseChunks(B, [I], Id, R) <> Want then Inc(Bad);
  Check(Bad = 0, Format('sse: every split point (%d wrong)', [Bad]));
  Bad := 0;
  for I := 1 to Length(B) - 1 do
    for J := I + 1 to Length(B) - 1 do
      if ParseChunks(B, [I, J], Id, R) <> Want then Inc(Bad);
  Check(Bad = 0, Format('sse: every pair of split points (%d wrong)', [Bad]));
  (* chunks of 2, 3, 5, 7 and 64 bytes *)
  for J := 0 to 4 do
  begin
    case J of
      0: R := 2;
      1: R := 3;
      2: R := 5;
      3: R := 7;
    else
      R := 64;
    end;
    SetLength(Cuts, 0);
    I := 0;
    while I < Length(B) do
    begin
      Inc(I, R);
      SetLength(Cuts, Length(Cuts) + 1);
      Cuts[High(Cuts)] := I;
    end;
    Check(ParseChunks(B, Cuts, Id, Bad) = Want, Format('sse: chunks of %d bytes', [R]));
  end;
  (* a byte order mark, itself cut in two *)
  SetLength(Bom, Length(B) + 3);
  Bom[0] := $EF; Bom[1] := $BB; Bom[2] := $BF;
  Move(B[0], Bom[3], Length(B));
  Check(ParseAll(Bom) = Want, 'sse: BOM skipped');
  Check(ParseChunks(Bom, [1], Id, R) = Want, 'sse: BOM cut after one byte');
  Check(ParseChunks(Bom, [2], Id, R) = Want, 'sse: BOM cut after two bytes');
  Check(ParseBytewise(Bom) = Want, 'sse: BOM, one byte at a time');
  (* only LF, only CR *)
  S := StringReplace(StringReplace(Src, #13#10, #10, [rfReplaceAll]), #13, #10, [rfReplaceAll]);
  SetLength(B, Length(S));
  for I := 1 to Length(S) do B[I - 1] := Ord(S[I]);
  Check(ParseBytewise(B) = Want, 'sse: LF line ends');
  S := StringReplace(S, #10, #13, [rfReplaceAll]);
  for I := 1 to Length(S) do B[I - 1] := Ord(S[I]);
  Check(ParseBytewise(B) = Want, 'sse: CR line ends');
end;

(* ---------------------------------------------------------------- *)
(* Responses stream                                                  *)
(* ---------------------------------------------------------------- *)

function Ev(const Name, Json: string): string;
begin
  Result := 'event: ' + Name + #10 + 'data: ' + Json + #10#10;
end;

function FcItem(const Args, Status: string): string;
begin
  Result := '{"id":"fc_1","type":"function_call","status":' + JsonQuote(Status) +
    ',"call_id":"call_7","name":"effect_invert","arguments":' + JsonQuote(Args) +
    ',"provider_signature":"sig"}';
end;

function MsgItem(const Text: string): string;
begin
  Result := '{"id":"msg_1","type":"message","status":"completed","role":"assistant",' +
    '"content":[{"type":"output_text","text":' + JsonQuote(Text) + '}]}';
end;

(* a stream like PasClaw's StreamResponsesViaProvider: text in pieces,
   then a function call, then response.completed with the whole output *)
function StreamText(const Pieces: array of string; WithCall, WithCompleted: Boolean): string;
var
  I: Integer;
  T, Out_: string;
begin
  Result := Ev('response.created', '{"type":"response.created","sequence_number":0,' +
    '"response":{"id":"resp_1","status":"in_progress","output":[]}}') +
    ': keepalive'#10#10 +
    Ev('response.output_item.added', '{"type":"response.output_item.added","output_index":0,' +
    '"item":{"id":"msg_1","type":"message","status":"in_progress","role":"assistant","content":[]}}');
  T := '';
  for I := 0 to High(Pieces) do
  begin
    Result := Result + Ev('response.output_text.delta', '{"type":"response.output_text.delta",' +
      '"item_id":"msg_1","output_index":0,"content_index":0,"delta":' + JsonQuote(Pieces[I]) + '}');
    T := T + Pieces[I];
  end;
  Result := Result + Ev('response.output_text.done', '{"type":"response.output_text.done",' +
    '"output_index":0,"text":' + JsonQuote(T) + '}') +
    Ev('response.output_item.done', '{"type":"response.output_item.done","output_index":0,"item":' +
    MsgItem(T) + '}');
  Out_ := MsgItem(T);
  if WithCall then
  begin
    Result := Result + Ev('response.output_item.added', '{"type":"response.output_item.added",' +
      '"output_index":1,"item":' + FcItem('', 'in_progress') + '}') +
      Ev('response.function_call_arguments.delta', '{"type":"response.function_call_arguments.delta",' +
      '"output_index":1,"item_id":"fc_1","delta":"{ "}') +
      Ev('response.function_call_arguments.delta', '{"type":"response.function_call_arguments.delta",' +
      '"output_index":1,"item_id":"fc_1","delta":" }"}');
    Out_ := Out_ + ',' + FcItem('{  }', 'completed');
  end;
  if WithCompleted then
    Result := Result + Ev('response.completed', '{"type":"response.completed","response":' +
      '{"id":"resp_1","status":"completed","output":[' + Out_ + '],' +
      '"usage":{"input_tokens":11,"output_tokens":7}}}') + 'data: [DONE]'#10#10;
end;

type
  TDeltas = class
  public
    S: string;
    N: Integer;
    procedure OnDelta(const Delta: string);
  end;

procedure TDeltas.OnDelta(const Delta: string);
begin
  S := S + Delta;
  Inc(N);
end;

procedure FeedSplit(R: TResponsesStream; const S: string; Chunk: Integer);
var
  B: TBytes;
  I: Integer;
begin
  B := Utf8Bytes(S);
  I := 0;
  while I < Length(B) do
  begin
    R.Feed(B[I], Min(Chunk, Length(B) - I));
    Inc(I, Chunk);
  end;
  R.Finish;
end;

procedure TestResponses;
var
  R: TResponsesStream;
  D: TDeltas;
  Rep, O: TJsonNode;
  Text, Err: string;
  Calls: TAgentToolCallArray;
  C: Integer;
begin
  for C := 1 to 4 do
  begin
    R := TResponsesStream.Create;
    D := TDeltas.Create;
    try
      R.OnTextDelta := D.OnDelta;
      case C of
        1: FeedSplit(R, StreamText(['Hel', 'lo ', 'w', 'orld'], True, True), 1);
        2: FeedSplit(R, StreamText(['Hel', 'lo ', 'w', 'orld'], True, True), 13);
        3: FeedSplit(R, StreamText(['Hel', 'lo ', 'w', 'orld'], True, False), 5);
      else
        FeedSplit(R, StreamText(['Hel', 'lo ', 'w', 'orld'], False, False), 4096);
      end;
      Check(D.S = 'Hello world', Format('responses %d: deltas joined (%s)', [C, D.S]));
      Check(D.N = 4, Format('responses %d: one callback per delta', [C]));
      Check(R.Text = 'Hello world', Format('responses %d: Text', [C]));
      Check(R.Completed = (C <= 2), Format('responses %d: completed flag', [C]));
      Rep := R.Reply;
      try
        Check(Rep <> nil, Format('responses %d: a reply', [C]));
        if Rep = nil then Continue;
        Check(AgentParseReply(Rep, Text, Calls, Err), Format('responses %d: parses (%s)', [C, Err]));
        Check(Text = 'Hello world', Format('responses %d: reply text', [C]));
        if C <= 3 then
        begin
          Check((Length(Calls) = 1) and (Calls[0].Name = 'effect_invert') and
            (Calls[0].CallId = 'call_7') and (Calls[0].Arguments = '{  }'),
            Format('responses %d: the function call assembled', [C]));
          O := Rep.Find('output');
          Check((O <> nil) and (O.Count = 2) and (O[1].GetStr('provider_signature', '') = 'sig'),
            Format('responses %d: the call item kept whole (signature)', [C]));
        end
        else
          Check(Length(Calls) = 0, 'responses 4: no call');
        if C <= 2 then
          Check((Rep.Find('usage') <> nil) and (Rep.Find('usage').GetInt('output_tokens', 0) = 7),
            Format('responses %d: usage from response.completed', [C]));
      finally
        Rep.Free;
      end;
    finally
      D.Free;
      R.Free;
    end;
  end;
  (* only deltas, nothing else *)
  R := TResponsesStream.Create;
  try
    FeedSplit(R, Ev('response.output_text.delta', '{"type":"response.output_text.delta","delta":"just text"}'), 3);
    Rep := R.Reply;
    try
      Check(AgentParseReply(Rep, Text, Calls, Err) and (Text = 'just text'), 'responses: text only');
    finally
      Rep.Free;
    end;
  finally
    R.Free;
  end;
  (* failures *)
  R := TResponsesStream.Create;
  try
    FeedSplit(R, StreamText(['par'], False, False) + Ev('response.failed', '{"type":"response.failed",' +
      '"response":{"status":"failed","error":{"message":"provider exploded"}}}'), 7);
    Rep := R.Reply;
    try
      Check(not AgentParseReply(Rep, Text, Calls, Err) and (Err = 'provider exploded'),
        'responses: response.failed -> error (' + Err + ')');
    finally
      Rep.Free;
    end;
  finally
    R.Free;
  end;
  R := TResponsesStream.Create;
  try
    FeedSplit(R, 'event: error'#10'data: {"type":"error","message":"rate limited"}'#10#10, 2);
    Rep := R.Reply;
    try
      Check(not AgentParseReply(Rep, Text, Calls, Err) and (Err = 'rate limited'),
        'responses: error event (' + Err + ')');
    finally
      Rep.Free;
    end;
  finally
    R.Free;
  end;
  (* a gateway that ignores "stream": a JSON body, no events *)
  R := TResponsesStream.Create;
  try
    FeedSplit(R, '  {"id":"r","status":"completed","output":[' + MsgItem('plain') + ']}', 3);
    Check(R.IsJsonBody, 'responses: JSON body recognised');
    Check(R.Reply = nil, 'responses: no reply from a JSON body (read as JSON instead)');
  finally
    R.Free;
  end;
end;

(* ---------------------------------------------------------------- *)
(* the agent loop, streamed                                          *)
(* ---------------------------------------------------------------- *)

type
  (* TFakeTransport, but a stream request gets its body in pieces *)
  TStreamFake = class(TFakeTransport)
  public
    Chunk: Integer;
    Pieces: Integer;
    function Send(Req: TAiHttpRequest; Job: TAiJob): TAiHttpResponse; override;
  end;

  TLoopHost = class(TAgentHost)
  public
    D: TImgDocument;
    U: TUndoStack;
    Ran: TStringList;
    constructor Create(ADoc: TImgDocument);
    destructor Destroy; override;
    function Doc: TImgDocument; override;
    procedure RunCommand(const Id: string; P: TMacroParams; const UndoName: string); override;
    function Confirm(const Title, Question: string): Boolean; override;
  end;

  TLoopEvents = class
  public
    Host: TLoopHost;
    Tools: TAgentToolList;
    Log: TStringList;
    Deltas: string;
    constructor Create;
    destructor Destroy; override;
    procedure OnEvent(Sender: TAgentSession; Kind: TAgentEventKind; const Text: string;
      Status: TAgentToolStatus);
    procedure OnDelta(Sender: TAgentSession; const Delta: string);
    function OnDispatch(Sender: TAgentSession; const Call: TAgentToolCall;
      out Status: TAgentToolStatus; out Summary: string): string;
  end;

function TStreamFake.Send(Req: TAiHttpRequest; Job: TAiJob): TAiHttpResponse;
var
  I, N: Integer;
begin
  Result := inherited Send(Req, Job);
  if (Req is TAiStreamRequest) and Assigned(TAiStreamRequest(Req).OnData) then
  begin
    I := 0;
    while I < Length(Result.Body) do
    begin
      N := Min(Max(1, Chunk), Length(Result.Body) - I);
      TAiStreamRequest(Req).OnData(Result.Body[I], N);
      Inc(Pieces);
      Inc(I, N);
    end;
  end;
end;

constructor TLoopHost.Create(ADoc: TImgDocument);
begin
  inherited Create;
  D := ADoc;
  U := TUndoStack.Create(D);
  Ran := TStringList.Create;
end;

destructor TLoopHost.Destroy;
begin
  Ran.Free;
  U.Free;
  D.Free;
  inherited;
end;

function TLoopHost.Doc: TImgDocument;
begin
  Result := D;
end;

procedure TLoopHost.RunCommand(const Id: string; P: TMacroParams; const UndoName: string);
begin
  U.Push(UndoName);
  ExecuteMacroCommand(D, Id, P);
  D.Changed;
  Ran.Add(Id);
end;

function TLoopHost.Confirm(const Title, Question: string): Boolean;
begin
  Result := True;
end;

constructor TLoopEvents.Create;
begin
  inherited Create;
  Log := TStringList.Create;
end;

destructor TLoopEvents.Destroy;
begin
  Log.Free;
  inherited;
end;

procedure TLoopEvents.OnEvent(Sender: TAgentSession; Kind: TAgentEventKind; const Text: string;
  Status: TAgentToolStatus);
begin
  Log.Add(IntToStr(Ord(Kind)) + ':' + Text);
end;

procedure TLoopEvents.OnDelta(Sender: TAgentSession; const Delta: string);
begin
  Deltas := Deltas + Delta;
  Log.Add('delta:' + Delta);
end;

function TLoopEvents.OnDispatch(Sender: TAgentSession; const Call: TAgentToolCall;
  out Status: TAgentToolStatus; out Summary: string): string;
begin
  Result := AgentExecuteTool(Host, Tools, Call.Name, Call.Arguments, Status, Summary);
end;

procedure TestLoop;
var
  Fake: TStreamFake;
  S: TAgentSession;
  E: TLoopEvents;
  Info: string;
  Outc: TAgentOutcome;
  B, Inp: TJsonNode;
  I, FcOut: Integer;
  Before: TPixel;
begin
  Fake := TStreamFake.Create;
  Fake.Chunk := 3;
  (* step 1: text + a streamed call of effect_invert; step 2: the answer *)
  Fake.AddText('POST', '/v1/responses', 200,
    StringReplace(StreamText(['Inverting ', 'now.'], True, True), 'effect_invert', 'effect_invert',
    [rfReplaceAll]), 1, 'Content-Type: text/event-stream');
  Fake.AddText('POST', '/v1/responses', 200, StreamText(['Done: ', 'the image ', 'is inverted.'],
    False, True), 1, 'Content-Type: text/event-stream');
  S := TAgentSession.Create(Fake);
  E := TLoopEvents.Create;
  E.Host := TLoopHost.Create(TImgDocument.Create(8, 6, MakePixel(10, 20, 30)));
  try
    S.Stream := True;
    S.OnEvent := E.OnEvent;
    S.OnDelta := E.OnDelta;
    S.OnDispatch := E.OnDispatch;
    E.Tools := S.Tools;
    Before := E.Host.D[0].Raster[2, 2];
    Outc := S.RunTurn('invert it', nil, Info);
    Check(Outc = aoDone, 'loop: done (' + Info + ')');
    Check(Info = 'Done: the image is inverted.', 'loop: the final answer');
    Check(E.Deltas = 'Inverting now.Done: the image is inverted.', 'loop: every delta through OnDelta');
    Check(Fake.Pieces > 20, 'loop: the bodies came in pieces');
    Check(S.LastStreamed, 'loop: the reply was read from the stream');
    Check((E.Host.Ran.Count = 1) and (E.Host.Ran[0] = 'effect.invert'), 'loop: the streamed call ran');
    Check(E.Host.D[0].Raster[2, 2].R = 255 - Before.R, 'loop: the image is inverted');
    Check(Fake.Count = 2, 'loop: two requests');
    B := JsonParse(Fake[0].BodyText);
    try
      Check(B.GetBool('stream', False), 'loop: "stream": true');
    finally
      B.Free;
    end;
    Check(Contains(Fake[0].Headers, 'text/event-stream'), 'loop: Accept names the event stream');
    B := JsonParse(Fake[1].BodyText);
    try
      Inp := B.Find('input');
      FcOut := -1;
      for I := 0 to Inp.Count - 1 do
        if Inp[I].GetStr('type', '') = 'function_call_output' then FcOut := I;
      Check((FcOut > 0) and (Inp[FcOut].GetStr('call_id', '') = 'call_7'), 'loop: the call answered');
      Check((FcOut > 0) and (Inp[FcOut - 1].GetStr('type', '') = 'function_call') and
        (Inp[FcOut - 1].GetStr('provider_signature', '') = 'sig') and
        (Inp[FcOut - 1].GetStr('arguments', '') = '{  }'),
        'loop: the call went back whole, arguments assembled');
      Check((Inp[FcOut - 2].GetStr('role', '') = 'assistant'), 'loop: the streamed text in the history');
    finally
      B.Free;
    end;
    Check(S.Usage.OutputTokens = 14, 'loop: usage from both completed events');
  finally
    E.Host.Free;
    E.Free;
    S.Free;
  end;
  (* a gateway that does not stream: JSON as before *)
  Fake := TStreamFake.Create;
  Fake.Chunk := 5;
  Fake.AddText('POST', '/v1/responses', 200, '{"id":"r","status":"completed","output":[' +
    MsgItem('plain answer') + ']}', 1, 'Content-Type: application/json');
  S := TAgentSession.Create(Fake);
  E := TLoopEvents.Create;
  try
    S.Stream := True;
    S.OnEvent := E.OnEvent;
    S.OnDelta := E.OnDelta;
    Outc := S.RunTurn('hello', nil, Info);
    Check((Outc = aoDone) and (Info = 'plain answer'), 'fallback: JSON answer read (' + Info + ')');
    Check(E.Deltas = '', 'fallback: no deltas');
    Check(not S.LastStreamed, 'fallback: not streamed');
  finally
    E.Free;
    S.Free;
  end;
end;


(* ---------------------------------------------------------------- *)
(* a gateway that refuses "stream": true                             *)
(* ---------------------------------------------------------------- *)

function StreamFlag(Fake: TFakeTransport; I: Integer): Boolean;
var
  B: TJsonNode;
begin
  B := JsonParse(Fake[I].BodyText);
  try
    Result := B.GetBool('stream', False);
  finally
    B.Free;
  end;
end;

procedure TestFallback;
const
  Plain = '{"id":"r","status":"completed","output":[{"type":"message","role":"assistant",' +
    '"content":[{"type":"output_text","text":"plain answer"}]}]}';
var
  Fake: TStreamFake;
  S: TAgentSession;
  E: TLoopEvents;
  Info: string;
  Outc: TAgentOutcome;
  C, St: Integer;
  Codes: array[0..6] of Integer;
begin
  (* each refusing status: one retry without "stream", then remembered *)
  Codes[0] := 400; Codes[1] := 404; Codes[2] := 405; Codes[3] := 415;
  Codes[4] := 422; Codes[5] := 501; Codes[6] := 409;
  for C := 0 to High(Codes) do
  begin
    St := Codes[C];
    Fake := TStreamFake.Create;
    Fake.Chunk := 7;
    if St = 409 then
      Fake.AddText('POST', '/v1/responses', St, '{"error":{"message":"Streaming is not supported"}}', 1)
    else
      Fake.AddText('POST', '/v1/responses', St, '{"error":{"message":"bad request"}}', 1);
    Fake.AddText('POST', '/v1/responses', 200, Plain, 2, 'Content-Type: application/json');
    S := TAgentSession.Create(Fake);
    E := TLoopEvents.Create;
    try
      S.Stream := True;
      S.OnEvent := E.OnEvent;
      S.OnDelta := E.OnDelta;
      Outc := S.RunTurn('hello', nil, Info);
      Check((Outc = aoDone) and (Info = 'plain answer'), Format('fallback %d: answered (%s)', [St, Info]));
      Check(Fake.Count = 2, Format('fallback %d: two requests', [St]));
      Check(StreamFlag(Fake, 0) and not StreamFlag(Fake, 1), Format('fallback %d: streamed, then not', [St]));
      Check(Contains(Fake[1].Headers, 'application/json') and not Contains(Fake[1].Headers, 'event-stream'),
        Format('fallback %d: the retry asks for JSON', [St]));
      Check(S.Steps = 1, Format('fallback %d: still one step', [St]));
      Check(S.LastHttpStatus = -1, Format('fallback %d: no HTTP error left', [St]));
      Check(S.StreamRefusedBy <> '', Format('fallback %d: remembered', [St]));
      Outc := S.RunTurn('again', nil, Info);
      Check((Outc = aoDone) and (Fake.Count = 3) and not StreamFlag(Fake, 2),
        Format('fallback %d: the next turn does not stream', [St]));
    finally
      E.Free;
      S.Free;
    end;
  end;
  (* auth, rate limit, server faults: no retry *)
  Codes[0] := 401; Codes[1] := 403; Codes[2] := 429; Codes[3] := 500; Codes[4] := 502;
  Codes[5] := 503; Codes[6] := 408;
  for C := 0 to High(Codes) do
  begin
    St := Codes[C];
    Fake := TStreamFake.Create;
    Fake.AddText('POST', '/v1/responses', St, '{"error":{"message":"no stream for you"}}', 1);
    Fake.AddText('POST', '/v1/responses', 200, Plain, 1, 'Content-Type: application/json');
    S := TAgentSession.Create(Fake);
    try
      S.Stream := True;
      Outc := S.RunTurn('hello', nil, Info);
      Check((Outc = aoError) and (Fake.Count = 1), Format('no fallback on %d', [St]));
      Check(S.LastHttpStatus = St, Format('no fallback on %d: LastHttpStatus', [St]));
      Check(S.StreamRefusedBy = '', Format('no fallback on %d: not remembered', [St]));
    finally
      S.Free;
    end;
  end;
  (* refused, and the plain request fails too: the error, nothing remembered *)
  Fake := TStreamFake.Create;
  Fake.AddText('POST', '/v1/responses', 400, '{"error":{"message":"unknown model"}}', 2);
  S := TAgentSession.Create(Fake);
  try
    S.Stream := True;
    Outc := S.RunTurn('hello', nil, Info);
    Check((Outc = aoError) and (Fake.Count = 2), 'fallback: both fail -> error after one retry');
    Check(Contains(Info, 'unknown model'), 'fallback: the gateway''s message shown (' + Info + ')');
    Check(S.StreamRefusedBy = '', 'fallback: both fail -> not remembered');
    Check(S.LastHttpStatus = 400, 'fallback: both fail -> LastHttpStatus 400');
  finally
    S.Free;
  end;
end;

(* ---------------------------------------------------------------- *)
(* undo: CanRedo                                                     *)
(* ---------------------------------------------------------------- *)

procedure TestRedo;
var
  D: TImgDocument;
  U: TUndoStack;
begin
  D := TImgDocument.Create(4, 4, clWhitePx);
  U := TUndoStack.Create(D);
  try
    Check(not U.CanUndo and not U.CanRedo, 'redo: fresh image: nothing to undo or redo');
    U.Push('Paint');
    D[0].Raster[1, 1] := MakePixel(1, 2, 3);
    Check(U.CanUndo and not U.CanRedo, 'redo: after a command: undo only');
    Check(U.RedoDescription = '', 'redo: no redo description');
    U.Undo;
    Check(not U.CanUndo and U.CanRedo, 'redo: after undo: redo only');
    Check(U.RedoDescription = 'Paint', 'redo: redo description');
    U.Redo;
    Check(U.CanUndo and not U.CanRedo, 'redo: after redo: undo only');
    U.Push('Fill');
    Check(U.CanUndo and not U.CanRedo, 'redo: two commands');
    U.Undo;
    U.Undo;
    Check(not U.CanUndo and U.CanRedo, 'redo: both undone');
    U.Redo;
    Check(U.CanUndo and U.CanRedo, 'redo: one redone, one left');
    U.Push('Blur');
    Check(U.CanUndo and not U.CanRedo, 'redo: a new command clears redo');
    U.Undo;
    U.Redo;
    Check(not U.CanRedo, 'redo: undo + redo of the new command');
  finally
    U.Free;
    D.Free;
  end;
end;

begin
  Passed := 0;
  Failed := 0;
  TestSse;
  TestResponses;
  TestLoop;
  TestFallback;
  TestRedo;
  WriteLn(Format('TestChat21: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
