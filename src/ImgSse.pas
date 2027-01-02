unit ImgSse;

(*
  FMXPaint - server-sent events for the agent's streamed answers (chat21).

  - TSseParser: the text/event-stream format (the WHATWG HTML "Server-sent
    events" section): lines end with CR LF, LF or CR; "field: value"
    (one space after the colon dropped), "data" lines joined with LF, a
    blank line dispatches the event, ":" lines are comments; a leading
    UTF-8 BOM is skipped. Bytes are fed in chunks of any size: a chunk
    may end anywhere, inside a line, between CR and LF, or inside a UTF-8
    sequence (a line is decoded only once it is complete).
  - TResponsesStream: assembles an OpenAI Responses API stream
    (POST /v1/responses with "stream": true, as OpenAI-compatible gateways such as PasClaw's send
    it) into the reply object the non-streamed route would have returned,
    and hands each piece of answer text to OnTextDelta as it comes:
      response.output_text.delta            text (OnTextDelta)
      response.output_item.added / .done    the output items by index
      response.function_call_arguments.delta / .done
      response.completed / .incomplete      the final response object
      response.failed, error                the error text
    Reply builds the result: the final response object when it came with
    its output, else the items (or the text) gathered from the events.
  - TAiStreamRequest: a TAiHttpRequest whose transport passes the body to
    OnData as it arrives (on the transport's thread) besides keeping it.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, ImgJson, ImgAiReplicate;

type
  TSseEventProc = procedure(const EventName, Data: string) of object;

  TSseParser = class
  private
    FLine: TBytes;          (* the line being read, not yet complete *)
    FLineLen: Integer;
    FAfterCR: Boolean;      (* the last byte seen was a CR: a LF next is its pair *)
    FStarted: Boolean;      (* past a possible BOM *)
    FEvent: string;
    FData: string;
    FHasData: Boolean;
    FCount: Integer;
    procedure AddByte(B: Byte);
    procedure EndLine;
    procedure DispatchEvent;
  public
    OnEvent: TSseEventProc;
    LastId: string;
    Retry: Integer;          (* the last "retry" field, -1 = none *)
    constructor Create;
    procedure Feed(const Buf; Len: Integer);
    procedure FeedBytes(const B: TBytes; Ofs, Len: Integer);
    procedure FeedText(const S: string);    (* tests: S as UTF-8 *)
    (* end of the stream: a last event without its blank line is dispatched *)
    procedure Finish;
    property EventCount: Integer read FCount;
  end;

  TTextDeltaProc = procedure(const Delta: string) of object;

  TResponsesStream = class
  private
    FParser: TSseParser;
    FItems: TJsonNode;        (* array, by output_index (null where none yet) *)
    FFinal: TJsonNode;        (* the response of response.completed *)
    FText: string;
    FError: string;
    FEvents: Integer;
    FDone: Boolean;
    FJsonBody: Boolean;       (* the body is plain JSON, not an event stream *)
    FSniffed: Boolean;
    procedure ParserEvent(const EventName, Data: string);
    function ItemAt(Index: Integer): TJsonNode;
    procedure SetItem(Index: Integer; Item: TJsonNode);
  public
    OnTextDelta: TTextDeltaProc;
    constructor Create;
    destructor Destroy; override;
    procedure Feed(const Buf; Len: Integer);
    procedure FeedText(const S: string);
    procedure Finish;
    (* the Responses object (the caller frees it); nil when no event came *)
    function Reply: TJsonNode;
    property Text: string read FText;           (* the answer text so far *)
    property ErrorText: string read FError;
    property EventCount: Integer read FEvents;  (* events understood *)
    property Completed: Boolean read FDone;     (* a terminal event came *)
    property IsJsonBody: Boolean read FJsonBody;
  end;

  TAiDataProc = procedure(const Buf; Len: Integer) of object;

  TAiStreamRequest = class(TAiHttpRequest)
  public
    OnData: TAiDataProc;     (* called on the transport's thread *)
  end;

implementation

{ TSseParser }

constructor TSseParser.Create;
begin
  inherited Create;
  SetLength(FLine, 256);
  Retry := -1;
end;

procedure TSseParser.AddByte(B: Byte);
begin
  if FLineLen >= Length(FLine) then SetLength(FLine, Length(FLine) * 2);
  FLine[FLineLen] := B;
  Inc(FLineLen);
end;

procedure TSseParser.DispatchEvent;
var
  D, E: string;
begin
  if FHasData then
  begin
    D := FData;
    (* the data buffer's last LF goes *)
    if (D <> '') and (D[Length(D)] = #10) then Delete(D, Length(D), 1);
    E := FEvent;
    if E = '' then E := 'message';
    Inc(FCount);
    if Assigned(OnEvent) then OnEvent(E, D);
  end;
  FData := '';
  FHasData := False;
  FEvent := '';
end;

procedure TSseParser.EndLine;
var
  S, Name, Value: string;
  P: Integer;
begin
  (* the stream's first line may start with a UTF-8 byte order mark *)
  if (not FStarted) and (FLineLen >= 3) and (FLine[0] = $EF) and (FLine[1] = $BB) and
    (FLine[2] = $BF) then
    S := Utf8String(FLine, 3, FLineLen - 3)
  else
    S := Utf8String(FLine, 0, FLineLen);
  FStarted := True;
  FLineLen := 0;
  if S = '' then
  begin
    DispatchEvent;
    Exit;
  end;
  if S[1] = ':' then Exit;   (* a comment (keep-alive) *)
  P := Pos(':', S);
  if P = 0 then
  begin
    Name := S;
    Value := '';
  end
  else
  begin
    Name := Copy(S, 1, P - 1);
    Value := Copy(S, P + 1, MaxInt);
    if (Value <> '') and (Value[1] = ' ') then Delete(Value, 1, 1);
  end;
  if Name = 'data' then
  begin
    FData := FData + Value + #10;
    FHasData := True;
  end
  else if Name = 'event' then
    FEvent := Value
  else if Name = 'id' then
  begin
    if Pos(#0, Value) = 0 then LastId := Value;
  end
  else if Name = 'retry' then
    Retry := StrToIntDef(Value, Retry);
  (* other fields are ignored *)
end;

procedure TSseParser.Feed(const Buf; Len: Integer);
var
  P: PByte;
  I: Integer;
  B: Byte;
begin
  P := @Buf;
  I := 0;
  while I < Len do
  begin
    B := P[I];
    Inc(I);
    if FAfterCR then
    begin
      FAfterCR := False;
      if B = 10 then Continue;   (* the LF of a CR LF *)
    end;
    if B = 13 then
    begin
      EndLine;
      FAfterCR := True;
    end
    else if B = 10 then
      EndLine
    else
      AddByte(B);
  end;
end;

procedure TSseParser.FeedBytes(const B: TBytes; Ofs, Len: Integer);
begin
  if Len > 0 then Feed(B[Ofs], Len);
end;

procedure TSseParser.FeedText(const S: string);
var
  B: TBytes;
begin
  B := Utf8Bytes(S);
  if Length(B) > 0 then Feed(B[0], Length(B));
end;

procedure TSseParser.Finish;
begin
  if FLineLen > 0 then EndLine;
  DispatchEvent;
end;

{ TResponsesStream }

constructor TResponsesStream.Create;
begin
  inherited Create;
  FParser := TSseParser.Create;
  FParser.OnEvent := ParserEvent;
  FItems := TJsonNode.NewArray;
end;

destructor TResponsesStream.Destroy;
begin
  FParser.Free;
  FItems.Free;
  FFinal.Free;
  inherited;
end;

function TResponsesStream.ItemAt(Index: Integer): TJsonNode;
begin
  Result := nil;
  if (Index >= 0) and (Index < FItems.Count) and (FItems[Index].Kind = jkObject) then
    Result := FItems[Index];
end;

procedure TResponsesStream.SetItem(Index: Integer; Item: TJsonNode);
var
  Old: TJsonNode;
  I: Integer;
  Rebuilt: TJsonNode;
begin
  if (Index < 0) or (Index > 1000) then
  begin
    Item.Free;
    Exit;
  end;
  while FItems.Count <= Index do FItems.Add(TJsonNode.Create(jkNull));
  (* no setter by index: the array is rebuilt with the new item in place *)
  Rebuilt := TJsonNode.NewArray;
  for I := 0 to FItems.Count - 1 do
    if I = Index then Rebuilt.Add(Item)
    else Rebuilt.Add(FItems[I].Clone);
  Old := FItems;
  FItems := Rebuilt;
  Old.Free;
end;

procedure TResponsesStream.ParserEvent(const EventName, Data: string);
var
  N, It, R, E, C, P: TJsonNode;
  T, S: string;
  Idx: Integer;
begin
  if (Data = '') or (Data = '[DONE]') then Exit;
  N := JsonTryParse(Data);
  if N = nil then Exit;
  try
    if N.Kind <> jkObject then Exit;
    T := N.GetStr('type', EventName);
    Idx := N.GetInt('output_index', -1);
    if T = 'response.output_text.delta' then
    begin
      S := N.GetStr('delta', '');
      FText := FText + S;
      if (S <> '') and Assigned(OnTextDelta) then OnTextDelta(S);
    end
    else if T = 'response.output_item.added' then
    begin
      It := N.Find('item');
      if (It <> nil) and (It.Kind = jkObject) then SetItem(Idx, It.Clone);
    end
    else if T = 'response.output_item.done' then
    begin
      It := N.Find('item');
      if (It <> nil) and (It.Kind = jkObject) then SetItem(Idx, It.Clone);
    end
    else if (T = 'response.function_call_arguments.delta') or
      (T = 'response.function_call_arguments.done') then
    begin
      It := ItemAt(Idx);
      if It <> nil then
      begin
        if T = 'response.function_call_arguments.delta' then
          S := It.GetStr('arguments', '') + N.GetStr('delta', '')
        else
          S := N.GetStr('arguments', It.GetStr('arguments', ''));
        It.AddStr('arguments', S);
      end;
    end
    else if T = 'response.output_text.done' then
    begin
      (* the whole text of the part: the message item gets it when its
         output_item.done is missing *)
      It := ItemAt(Idx);
      if (It <> nil) and (It.GetStr('type', '') = 'message') then
      begin
        C := It.Find('content');
        if (C = nil) or (C.Kind <> jkArray) or (C.Count = 0) then
        begin
          C := It.AddArray('content');
          P := C.Add(TJsonNode.NewObject);
          P.AddStr('type', 'output_text');
          P.AddStr('text', N.GetStr('text', ''));
        end;
      end;
    end
    else if (T = 'response.completed') or (T = 'response.incomplete') then
    begin
      R := N.Find('response');
      if (R <> nil) and (R.Kind = jkObject) then
      begin
        FFinal.Free;
        FFinal := R.Clone;
      end;
      FDone := True;
    end
    else if T = 'response.failed' then
    begin
      R := N.Find('response');
      FError := 'the response failed';
      if (R <> nil) and (R.Kind = jkObject) then
      begin
        E := R.Find('error');
        if (E <> nil) and (E.Kind = jkObject) then FError := E.GetStr('message', FError)
        else if (E <> nil) and (E.Kind = jkString) then FError := E.Str;
      end;
      FDone := True;
    end
    else if T = 'error' then
    begin
      E := N.Find('error');
      if (E <> nil) and (E.Kind = jkObject) then FError := E.GetStr('message', 'error')
      else FError := N.GetStr('message', 'the gateway reported an error');
      FDone := True;
    end
    else if Pos('response.', T) <> 1 then
      Exit;   (* not a Responses event: not counted *)
    Inc(FEvents);
  finally
    N.Free;
  end;
end;

procedure TResponsesStream.Feed(const Buf; Len: Integer);
var
  P: PByte;
  I: Integer;
begin
  if Len <= 0 then Exit;
  if not FSniffed then
  begin
    (* a plain JSON body (a gateway that does not stream) starts with "{" *)
    P := @Buf;
    I := 0;
    while (I < Len) and (P[I] in [9, 10, 13, 32]) do Inc(I);
    if I < Len then
    begin
      FSniffed := True;
      FJsonBody := P[I] = Ord('{');
    end;
  end;
  if FJsonBody then Exit;
  FParser.Feed(Buf, Len);
end;

procedure TResponsesStream.FeedText(const S: string);
var
  B: TBytes;
begin
  B := Utf8Bytes(S);
  if Length(B) > 0 then Feed(B[0], Length(B));
end;

procedure TResponsesStream.Finish;
begin
  if not FJsonBody then FParser.Finish;
end;

function TResponsesStream.Reply: TJsonNode;
var
  Outp, It, C, P, E: TJsonNode;
  I: Integer;
begin
  Result := nil;
  if FEvents = 0 then Exit;
  if FError <> '' then
  begin
    Result := TJsonNode.NewObject;
    E := Result.AddObject('error');
    E.AddStr('message', FError);
    Exit;
  end;
  if FFinal <> nil then
  begin
    Outp := FFinal.Find('output');
    if (Outp <> nil) and (Outp.Kind = jkArray) and (Outp.Count > 0) then
    begin
      Result := FFinal.Clone;
      Exit;
    end;
  end;
  (* the pieces: the items that came, else the text *)
  if FFinal <> nil then
  begin
    Result := FFinal.Clone;
    Result.Remove('output');
  end
  else
  begin
    Result := TJsonNode.NewObject;
    Result.AddStr('status', 'completed');
  end;
  Outp := Result.AddArray('output');
  for I := 0 to FItems.Count - 1 do
    if FItems[I].Kind = jkObject then Outp.Add(FItems[I].Clone);
  if (Outp.Count = 0) and (FText <> '') then
  begin
    It := Outp.Add(TJsonNode.NewObject);
    It.AddStr('type', 'message');
    It.AddStr('role', 'assistant');
    C := It.AddArray('content');
    P := C.Add(TJsonNode.NewObject);
    P.AddStr('type', 'output_text');
    P.AddStr('text', FText);
  end
  else
    (* a message item that never got its text: the streamed text *)
    for I := 0 to Outp.Count - 1 do
    begin
      It := Outp[I];
      if It.GetStr('type', '') <> 'message' then Continue;
      C := It.Find('content');
      if (C <> nil) and (C.Kind = jkArray) and (C.Count > 0) then Continue;
      It.Remove('content');
      C := It.AddArray('content');
      P := C.Add(TJsonNode.NewObject);
      P.AddStr('type', 'output_text');
      P.AddStr('text', FText);
    end;
end;

end.
