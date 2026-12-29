unit ImgAiReplicate;

(*
  FMXPaint - Replicate (replicate.com) provider for ImgAi.

  The protocol lives here, the networking does not: every HTTP exchange
  goes through a TAiTransport, which the app implements with
  System.Net.HttpClient (FPAiNet) and tests replace with a fake that
  replays recorded responses.

  A run
  1. Inputs: each image becomes a PNG; small ones are sent inline as data:
     URLs, larger ones are uploaded through the Files API (POST /v1/files)
     and deleted again when the run ends.
  2. Create the prediction: POST /v1/models/{owner}/{name}/predictions for
     official models (no version), POST /v1/predictions with "version"
     otherwise. "Prefer: wait=N" lets fast models finish in that one call.
  3. Poll urls.get until succeeded / failed / canceled, with a growing
     interval and an overall timeout.
  4. Download the outputs at once (Replicate deletes them after a while).
  - 429 and 5xx answers are retried (Retry-After honoured); other errors
    are reported with Replicate's own "detail" text.
  - Cancel (Job.Cancelled) stops polling and cancels the prediction on the
    server (POST urls.cancel); a timeout does the same.
  - The token only ever goes to api.replicate.com, and is never logged.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, Contnrs, ImgCore, ImgJson, ImgAi;

type
  TAiHttpRequest = class
  public
    Method: string;          (* GET POST DELETE *)
    Url: string;
    Headers: TStringList;    (* 'Name: value' lines *)
    Body: TBytes;
    TimeoutMs: Integer;      (* whole exchange; 0 = transport default *)
    constructor Create(const AMethod, AUrl: string);
    destructor Destroy; override;
    procedure SetHeader(const Name, Value: string);
    function Header(const Name: string): string;
  end;

  TAiHttpResponse = class
  public
    Status: Integer;         (* 0 = no HTTP answer (network error, timeout, cancelled) *)
    Headers: TStringList;    (* 'Name: value' lines *)
    Body: TBytes;
    Error: string;           (* network error text when Status = 0 *)
    TimedOut: Boolean;
    constructor Create;
    destructor Destroy; override;
    function Header(const Name: string): string;
    function BodyText: string;
  end;

  (* HTTP request/response plus cancel. Send must not raise for HTTP errors
     (return the status) and should abort a transfer once Job.Cancelled is
     set (Status 0). Called from a worker thread. *)
  TAiTransport = class
  public
    function Send(Req: TAiHttpRequest; Job: TAiJob): TAiHttpResponse; virtual; abstract;
    (* sleeps, waking early when the job is cancelled *)
    procedure Wait(Ms: Integer; Job: TAiJob); virtual;
    function NowMs: Int64; virtual;
  end;

  { TReplicateProvider }

  TReplicateProvider = class(TAiProvider)
  private
    FTransport: TAiTransport;
    FUploads: TStringList;    (* file ids to delete after the run *)
    function AuthHost(const Url: string): Boolean;
    function NewRequest(const Method, Url: string): TAiHttpRequest;
    (* sends with 429 / 5xx retries; the caller frees the response *)
    function Call(Req: TAiHttpRequest; Job: TAiJob): TAiHttpResponse;
    function CallJson(const Method, Url: string; Body: TJsonNode; Job: TAiJob;
      out Status: Integer; const Prefer: string = ''): TJsonNode;
    function ImageUrl(R: TRaster; Job: TAiJob): string;
    function BuildInput(Req: TAiRequest; Job: TAiJob): TJsonNode;
    procedure CollectOutputs(M: TAiModel; Output: TJsonNode; Urls: TStrings);
    function Download(const Url: string; Job: TAiJob): TBytes;
    procedure CancelRemote(const CancelUrl: string);
    procedure DeleteUploads;
  public
    Token: string;
    BaseUrl: string;          (* 'https://api.replicate.com/v1' *)
    AllowNoToken: Boolean;    (* a proxy adds the token (tests) *)
    PreferWaitSec: Integer;   (* 'Prefer: wait=N' on create; 0 = none *)
    PollMs: Integer;          (* first poll interval *)
    MaxPollMs: Integer;
    TimeoutSec: Integer;      (* whole run *)
    HttpTimeoutMs: Integer;
    DataUrlLimit: Integer;    (* PNG bytes up to this go inline *)
    MaxRetries: Integer;
    constructor Create(ATransport: TAiTransport);   (* takes ownership *)
    destructor Destroy; override;
    function Name: string; override;
    function Caption: string; override;
    function Available(out Why: string): Boolean; override;
    function IsRemote: Boolean; override;
    function Run(Req: TAiRequest; Job: TAiJob): TAiResult; override;
    (* GET the model (Version = '': latest), the caller frees it; raises EAiError *)
    function FetchModel(const Ref, Version: string; Job: TAiJob): TJsonNode;
    (* GET /account (checks the token); the caller frees it *)
    function FetchAccount(Job: TAiJob): TJsonNode;
    (* AiModelFromReplicate over FetchModel *)
    function ModelFromApi(const RefWithVersion: string; Job: TAiJob): TAiModel;
    property Transport: TAiTransport read FTransport;
  end;

(* 'owner/name[:version]' -> parts; False when malformed *)
function ParseReplicateRef(const S: string; out Ref, Version: string): Boolean;
(* Replicate's error text from a response ('detail', 'title' or the status) *)
function ReplicateErrorText(Resp: TAiHttpResponse): string;
(* removes Authorization values from a header list (for logs) *)
function RedactHeaders(H: TStrings): string;

implementation

var
  GFS: TFormatSettings;

{ helpers }

function IfStr(C: Boolean; const A, B: string): string;
begin
  if C then Result := A else Result := B;
end;

function NowTicks: Int64;
begin
{$IFDEF FPC}
  Result := GetTickCount64;
{$ELSE}
  Result := TThread.GetTickCount64;
{$ENDIF}
end;

function HeaderValue(H: TStrings; const Name: string): string;
var
  I, P: Integer;
begin
  for I := 0 to H.Count - 1 do
  begin
    P := Pos(':', H[I]);
    if (P > 0) and SameText(Trim(Copy(H[I], 1, P - 1)), Name) then
      Exit(Trim(Copy(H[I], P + 1, MaxInt)));
  end;
  Result := '';
end;

function RedactHeaders(H: TStrings): string;
var
  I, P: Integer;
  N: string;
begin
  Result := '';
  for I := 0 to H.Count - 1 do
  begin
    P := Pos(':', H[I]);
    if P > 0 then N := Trim(Copy(H[I], 1, P - 1)) else N := H[I];
    if SameText(N, 'Authorization') then
      Result := Result + N + ': (hidden)' + '; '
    else
      Result := Result + H[I] + '; ';
  end;
end;

function ParseReplicateRef(const S: string; out Ref, Version: string): Boolean;
var
  T: string;
  P, I: Integer;
begin
  T := Trim(S);
  (* accept a pasted model page URL *)
  if SameText(Copy(T, 1, 22), 'https://replicate.com/') then System.Delete(T, 1, 22);
  P := Pos('?', T);
  if P > 0 then T := Copy(T, 1, P - 1);
  P := Pos(':', T);
  if P > 0 then
  begin
    Version := Trim(Copy(T, P + 1, MaxInt));
    Ref := Trim(Copy(T, 1, P - 1));
  end
  else
  begin
    Version := '';
    Ref := T;
  end;
  (* owner/name/versions/<id> *)
  P := Pos('/versions/', Ref);
  if P > 0 then
  begin
    Version := Copy(Ref, P + 10, MaxInt);
    Ref := Copy(Ref, 1, P - 1);
  end;
  while (Ref <> '') and (Ref[Length(Ref)] = '/') do System.Delete(Ref, Length(Ref), 1);
  Result := False;
  P := Pos('/', Ref);
  if (P <= 1) or (P = Length(Ref)) or (Pos('/', Copy(Ref, P + 1, MaxInt)) > 0) then Exit;
  for I := 1 to Length(Ref) do
    if not CharInSet(Ref[I], ['a'..'z', 'A'..'Z', '0'..'9', '-', '_', '.', '/']) then Exit;
  for I := 1 to Length(Version) do
    if not CharInSet(Version[I], ['a'..'z', 'A'..'Z', '0'..'9']) then Exit;
  Result := True;
end;

function ReplicateErrorText(Resp: TAiHttpResponse): string;
var
  J: TJsonNode;
  D: TJsonNode;
  I: Integer;
begin
  Result := '';
  if Resp.Status = 0 then
  begin
    if Resp.Error <> '' then Result := Resp.Error else Result := 'No answer from the server';
    Exit;
  end;
  J := JsonTryParse(Resp.BodyText);
  if J <> nil then
  try
    D := J.Find('detail');
    if (D <> nil) and (D.Kind = jkString) then Result := D.Str
    else if (D <> nil) and (D.Kind = jkArray) then
    begin
      (* 422 validation: [{loc:[...], msg:...}] *)
      for I := 0 to D.Count - 1 do
      begin
        if Result <> '' then Result := Result + '; ';
        Result := Result + D[I].GetStr('msg', D[I].ToJson);
        if (D[I].Find('loc') <> nil) and (D[I].Find('loc').Count > 0) then
          Result := Result + ' (' + D[I].Find('loc')[D[I].Find('loc').Count - 1].AsText + ')';
      end;
    end;
    if Result = '' then Result := J.GetStr('title');
    if Result = '' then Result := J.GetStr('error');
  finally
    J.Free;
  end;
  case Resp.Status of
    401: Result := 'Replicate did not accept the API token (401). Check it in AI Settings.' +
      IfStr(Result <> '', ' ' + Result, '');
    402: Result := 'Replicate needs billing set up on the account (402). ' + Result;
    404: if Result = '' then Result := 'Not found on Replicate (404)';
  end;
  if Result = '' then Result := Format('Replicate answered HTTP %d', [Resp.Status]);
end;

{ TAiHttpRequest }

constructor TAiHttpRequest.Create(const AMethod, AUrl: string);
begin
  inherited Create;
  Method := AMethod;
  Url := AUrl;
  Headers := TStringList.Create;
end;

destructor TAiHttpRequest.Destroy;
begin
  Headers.Free;
  inherited;
end;

procedure TAiHttpRequest.SetHeader(const Name, Value: string);
var
  I, P: Integer;
begin
  for I := Headers.Count - 1 downto 0 do
  begin
    P := Pos(':', Headers[I]);
    if (P > 0) and SameText(Trim(Copy(Headers[I], 1, P - 1)), Name) then Headers.Delete(I);
  end;
  Headers.Add(Name + ': ' + Value);
end;

function TAiHttpRequest.Header(const Name: string): string;
begin
  Result := HeaderValue(Headers, Name);
end;

{ TAiHttpResponse }

constructor TAiHttpResponse.Create;
begin
  inherited Create;
  Headers := TStringList.Create;
end;

destructor TAiHttpResponse.Destroy;
begin
  Headers.Free;
  inherited;
end;

function TAiHttpResponse.Header(const Name: string): string;
begin
  Result := HeaderValue(Headers, Name);
end;

function TAiHttpResponse.BodyText: string;
begin
  Result := Utf8String(Body);
end;

{ TAiTransport }

procedure TAiTransport.Wait(Ms: Integer; Job: TAiJob);
var
  T0: Int64;
begin
  T0 := NowTicks;
  while NowTicks - T0 < Ms do
  begin
    if (Job <> nil) and Job.Cancelled then Exit;
    Sleep(Min(50, Max(1, Ms - Integer(NowTicks - T0))));
  end;
end;

function TAiTransport.NowMs: Int64;
begin
  Result := NowTicks;
end;

{ TReplicateProvider }

constructor TReplicateProvider.Create(ATransport: TAiTransport);
begin
  inherited Create;
  FTransport := ATransport;
  FUploads := TStringList.Create;
  BaseUrl := 'https://api.replicate.com/v1';
  PreferWaitSec := 5;
  PollMs := 1000;
  MaxPollMs := 5000;
  TimeoutSec := 600;
  HttpTimeoutMs := 120000;
  DataUrlLimit := 256 * 1024;
  MaxRetries := 5;
end;

destructor TReplicateProvider.Destroy;
begin
  FUploads.Free;
  FTransport.Free;
  inherited;
end;

function TReplicateProvider.Name: string;
begin
  Result := 'replicate';
end;

function TReplicateProvider.Caption: string;
begin
  Result := 'Replicate';
end;

function TReplicateProvider.IsRemote: Boolean;
begin
  Result := True;
end;

function TReplicateProvider.Available(out Why: string): Boolean;
begin
  Why := '';
  Result := (Token <> '') or AllowNoToken;
  if not Result then
    Why := 'No Replicate API token. Enter one in Effects > AI > AI Settings ' +
      '(or set REPLICATE_API_TOKEN).';
  if FTransport = nil then
  begin
    Result := False;
    Why := 'No network transport in this build';
  end;
end;

function TReplicateProvider.AuthHost(const Url: string): Boolean;
var
  Base: string;
  P: Integer;
begin
  (* the scheme + host of BaseUrl *)
  Base := BaseUrl;
  P := Pos('://', Base);
  if P > 0 then
  begin
    P := P + 3;
    while (P <= Length(Base)) and (Base[P] <> '/') do Inc(P);
    Base := Copy(Base, 1, P - 1);
  end;
  Result := SameText(Copy(Url, 1, Length(Base)), Base) and
    ((Length(Url) = Length(Base)) or (Url[Length(Base) + 1] = '/'));
end;

function TReplicateProvider.NewRequest(const Method, Url: string): TAiHttpRequest;
begin
  Result := TAiHttpRequest.Create(Method, Url);
  Result.TimeoutMs := HttpTimeoutMs;
  if AuthHost(Url) then
  begin
    if Token <> '' then Result.SetHeader('Authorization', 'Bearer ' + Token)
    else if AllowNoToken then Result.SetHeader('Authorization', 'Bearer proxy-supplied');
  end;
  Result.SetHeader('User-Agent', 'FMXPaint');
end;

function TReplicateProvider.Call(Req: TAiHttpRequest; Job: TAiJob): TAiHttpResponse;
var
  Attempt, WaitMs: Integer;
  RA: string;
  D: Double;
begin
  Attempt := 0;
  while True do
  begin
    Job.CheckCancel;
    Result := FTransport.Send(Req, Job);
    if Job.Cancelled then
    begin
      Result.Free;
      raise EAiCancelled.Create('Cancelled');
    end;
    Job.AddLog(Format('%s %s -> %d', [Req.Method, Req.Url, Result.Status]));
    if (Result.Status = 429) or (Result.Status = 0) or
      ((Result.Status >= 500) and (Result.Status <= 599)) then
    begin
      if Attempt >= MaxRetries then Exit;
      (* Retry-After: seconds; otherwise back off 1, 2, 4 ... s *)
      RA := Result.Header('Retry-After');
      if TryStrToFloat(RA, D, GFS) and (D >= 0) then WaitMs := Round(D * 1000)
      else WaitMs := 1000 shl Min(Attempt, 5);
      if Result.Status = 0 then WaitMs := Max(WaitMs, 2000);
      WaitMs := Min(WaitMs, 60000);
      if Result.Status = 429 then
        Job.Status(Format('Rate limited by Replicate, retrying in %d s...', [(WaitMs + 999) div 1000]))
      else
        Job.Status('Retrying...');
      Result.Free;
      FTransport.Wait(WaitMs, Job);
      Inc(Attempt);
      Continue;
    end;
    Exit;
  end;
end;

function TReplicateProvider.CallJson(const Method, Url: string; Body: TJsonNode; Job: TAiJob;
  out Status: Integer; const Prefer: string): TJsonNode;
var
  Req: TAiHttpRequest;
  Resp: TAiHttpResponse;
begin
  Status := 0;
  Req := NewRequest(Method, Url);
  try
    if Body <> nil then
    begin
      Req.Body := JsonToBytes(Body);
      Req.SetHeader('Content-Type', 'application/json');
    end;
    if Prefer <> '' then Req.SetHeader('Prefer', Prefer);
    Resp := Call(Req, Job);
    try
      Status := Resp.Status;
      if (Resp.Status < 200) or (Resp.Status > 299) then
        raise EAiError.Create(ReplicateErrorText(Resp));
      try
        Result := JsonParseBytes(Resp.Body);
      except
        on E: EJsonError do
          raise EAiError.Create('Replicate sent an unreadable answer: ' + E.Message);
      end;
    finally
      Resp.Free;
    end;
  finally
    Req.Free;
  end;
end;

function TReplicateProvider.ImageUrl(R: TRaster; Job: TAiJob): string;
const
  Boundary = '----FMXPaintBoundary7MA4YWxkTrZu0gW';
var
  Png, Head, Tail, Body: TBytes;
  Req: TAiHttpRequest;
  Resp: TAiHttpResponse;
  J: TJsonNode;
  Id: string;
begin
  Png := AiEncodePng(R);
  if Length(Png) <= DataUrlLimit then
    Exit(AiDataUrl(Png, 'image/png'));
  Job.Status(Format('Uploading the image (%d KB)...', [Length(Png) div 1024]));
  Head := Utf8Bytes('--' + Boundary + #13#10 +
    'Content-Disposition: form-data; name="content"; filename="image.png"' + #13#10 +
    'Content-Type: image/png' + #13#10#13#10);
  Tail := Utf8Bytes(#13#10 + '--' + Boundary + '--' + #13#10);
  SetLength(Body, Length(Head) + Length(Png) + Length(Tail));
  Move(Head[0], Body[0], Length(Head));
  Move(Png[0], Body[Length(Head)], Length(Png));
  Move(Tail[0], Body[Length(Head) + Length(Png)], Length(Tail));
  Req := NewRequest('POST', BaseUrl + '/files');
  try
    Req.Body := Body;
    Req.SetHeader('Content-Type', 'multipart/form-data; boundary=' + Boundary);
    Resp := Call(Req, Job);
    try
      if (Resp.Status < 200) or (Resp.Status > 299) then
        raise EAiError.Create('Upload failed: ' + ReplicateErrorText(Resp));
      J := JsonTryParse(Resp.BodyText);
      if J = nil then raise EAiError.Create('Upload failed: unreadable answer');
      try
        Id := J.GetStr('id');
        Result := J.FindPath('urls.get').AsText;
        if Result = '' then raise EAiError.Create('Upload failed: no file URL in the answer');
        if Id <> '' then FUploads.Add(Id);
      finally
        J.Free;
      end;
    finally
      Resp.Free;
    end;
  finally
    Req.Free;
  end;
end;

function TReplicateProvider.BuildInput(Req: TAiRequest; Job: TAiJob): TJsonNode;
var
  I: Integer;
  P: TAiParam;
  V: string;
  Src: TRaster;
  D: Double;
  N: Integer;
  A: TJsonNode;
  Kind: TAiParamKind;
  ImgUrl, MaskUrl, CompUrl: string;
begin
  Result := TJsonNode.NewObject;
  try
    ImgUrl := '';
    MaskUrl := '';
    CompUrl := '';
    for I := 0 to High(Req.Model.Params) do
    begin
      P := Req.Model.Params[I];
      if P.Kind in [akImage, akImageList] then
      begin
        Src := nil;
        case P.Source of
          isImage: Src := Req.Image;
          isComposite: Src := Req.Composite;
          isSelection, isSelectionInverted: Src := Req.Mask;
        end;
        if Src = nil then
        begin
          if P.Required then
            raise EAiError.CreateFmt('The model needs an image for "%s"', [P.Caption]);
          Continue;
        end;
        (* each distinct raster is encoded / uploaded once *)
        if Src = Req.Image then
        begin
          if ImgUrl = '' then ImgUrl := ImageUrl(Src, Job);
          V := ImgUrl;
        end
        else if Src = Req.Mask then
        begin
          if MaskUrl = '' then MaskUrl := ImageUrl(Src, Job);
          V := MaskUrl;
        end
        else
        begin
          if CompUrl = '' then CompUrl := ImageUrl(Src, Job);
          V := CompUrl;
        end;
        if P.Kind = akImageList then
        begin
          A := Result.AddArray(P.Name);
          A.Add(TJsonNode.NewString(V));
        end
        else
          Result.AddStr(P.Name, V);
        Continue;
      end;
      V := AiParamValue(P, Req.Values);
      if V = '' then
      begin
        if P.Kind in [akString, akText] then
          if P.Required then raise EAiError.CreateFmt('"%s" is required', [P.Caption]);
        Continue;
      end;
      Kind := P.Kind;
      if Kind = akEnum then Kind := P.ValueType;
      case Kind of
        akInteger:
          if TryStrToInt(Trim(V), N) then Result.AddInt(P.Name, N)
          else if TryStrToFloat(Trim(V), D, GFS) then Result.AddInt(P.Name, Round(D))
          else raise EAiError.CreateFmt('"%s": whole number expected', [P.Caption]);
        akNumber:
          if TryStrToFloat(Trim(V), D, GFS) then Result.AddNum(P.Name, D)
          else raise EAiError.CreateFmt('"%s": number expected', [P.Caption]);
        akBool:
          Result.AddBool(P.Name, SameText(V, 'true') or (V = '1'));
      else
        Result.AddStr(P.Name, V);
      end;
    end;
  except
    Result.Free;
    raise;
  end;
end;

procedure TReplicateProvider.CollectOutputs(M: TAiModel; Output: TJsonNode; Urls: TStrings);
var
  O: TJsonNode;
  I: Integer;
begin
  if Output = nil then Exit;
  O := Output;
  if (O.Kind = jkObject) then
  begin
    if M.OutputKey <> '' then O := O.Find(M.OutputKey)
    else
    begin
      (* first string value *)
      for I := 0 to O.Count - 1 do
        if O[I].Kind = jkString then
        begin
          Urls.Add(O[I].Str);
          Exit;
        end;
      Exit;
    end;
    if O = nil then Exit;
  end;
  case O.Kind of
    jkString: Urls.Add(O.Str);
    jkArray:
      if M.Output = aoImages then
      begin
        for I := 0 to O.Count - 1 do
          if O[I].Kind = jkString then Urls.Add(O[I].Str);
      end
      else if O.Count > 0 then
      begin
        I := Min(Max(M.OutputIndex, 0), O.Count - 1);
        if O[I].Kind = jkString then Urls.Add(O[I].Str);
      end;
  end;
end;

function TReplicateProvider.Download(const Url: string; Job: TAiJob): TBytes;
var
  Req: TAiHttpRequest;
  Resp: TAiHttpResponse;
begin
  if AiParseDataUrl(Url, Result) then Exit;
  Req := NewRequest('GET', Url);
  try
    Resp := Call(Req, Job);
    try
      case Resp.Status of
        200..299: Result := Copy(Resp.Body);
        403, 404, 410:
          raise EAiError.CreateFmt('The result is no longer available on Replicate ' +
            '(HTTP %d; outputs expire soon after a run). Run the model again.', [Resp.Status]);
      else
        raise EAiError.Create('Download failed: ' + ReplicateErrorText(Resp));
      end;
    finally
      Resp.Free;
    end;
  finally
    Req.Free;
  end;
end;

procedure TReplicateProvider.CancelRemote(const CancelUrl: string);
var
  Req: TAiHttpRequest;
  Resp: TAiHttpResponse;
  Quiet: TAiJob;
begin
  if CancelUrl = '' then Exit;
  Quiet := TAiJob.Create;   (* not the cancelled job: this call must go out *)
  try
    Req := NewRequest('POST', CancelUrl);
    try
      Req.TimeoutMs := 15000;
      Resp := FTransport.Send(Req, Quiet);
      Resp.Free;
    finally
      Req.Free;
    end;
  except
    (* best effort *)
  end;
  Quiet.Free;
end;

procedure TReplicateProvider.DeleteUploads;
var
  I: Integer;
  Req: TAiHttpRequest;
  Resp: TAiHttpResponse;
  Quiet: TAiJob;
begin
  if FUploads.Count = 0 then Exit;
  Quiet := TAiJob.Create;
  try
    for I := 0 to FUploads.Count - 1 do
    begin
      Req := NewRequest('DELETE', BaseUrl + '/files/' + FUploads[I]);
      try
        Req.TimeoutMs := 15000;
        try
          Resp := FTransport.Send(Req, Quiet);
          Resp.Free;
        except
          (* best effort *)
        end;
      finally
        Req.Free;
      end;
    end;
  finally
    Quiet.Free;
    FUploads.Clear;
  end;
end;

function ProgressFromLogs(const Logs: string): Integer;
var
  I, J, V: Integer;
begin
  (* the last 'NN%' in the logs (tqdm style progress bars) *)
  Result := -1;
  I := Length(Logs);
  while I > 1 do
  begin
    if Logs[I] = '%' then
    begin
      J := I - 1;
      while (J >= 1) and CharInSet(Logs[J], ['0'..'9']) do Dec(J);
      if (I - 1 - J >= 1) and (I - 1 - J <= 3) then
      begin
        V := StrToIntDef(Copy(Logs, J + 1, I - 1 - J), -1);
        if (V >= 0) and (V <= 100) then Exit(V);
      end;
    end;
    Dec(I);
  end;
end;

function TReplicateProvider.Run(Req: TAiRequest; Job: TAiJob): TAiResult;
var
  M: TAiModel;
  Input, Body, Pred, Created: TJsonNode;
  Status, I, Interval, Pct: Integer;
  Url, GetUrl, CancelUrl, St, Prefer: string;
  T0: Int64;
  Urls: TStringList;
  Data: TBytes;
  Done: Boolean;
  Metrics: TJsonNode;
begin
  M := Req.Model;
  Result := nil;
  Pred := nil;
  CancelUrl := '';
  Done := False;
  Urls := TStringList.Create;
  FUploads.Clear;
  try
    try
      Job.Status('Preparing the image...', 0);
      Input := BuildInput(Req, Job);
      Body := TJsonNode.NewObject;
      try
        Body.Add('input', Input);
        if (M.Version <> '') and not M.Official then
        begin
          Body.AddStr('version', M.Version);
          Url := BaseUrl + '/predictions';
        end
        else
          Url := BaseUrl + '/models/' + M.RefOwner + '/' + M.RefName + '/predictions';
        if PreferWaitSec > 0 then Prefer := 'wait=' + IntToStr(PreferWaitSec) else Prefer := '';
        Job.Status('Starting ' + M.ModelRef + '...', 2);
        try
          Created := CallJson('POST', Url, Body, Job, Status, Prefer);
        except
          on E: EAiCancelled do raise;
          on E: EAiError do
          begin
            (* a model endpoint that is not official: retry with its version *)
            if (Pos('/models/', Url) > 0) and (M.Version <> '') and
              ((Status = 400) or (Status = 403) or (Status = 404) or (Status = 405) or
               (Status = 422)) then
            begin
              Body.AddStr('version', M.Version);
              Created := CallJson('POST', BaseUrl + '/predictions', Body, Job, Status, Prefer);
            end
            else
              raise;
          end;
        end;
      finally
        Body.Free;
      end;
      Pred := Created;
      Job.PredictionId := Pred.GetStr('id');
      GetUrl := Pred.FindPath('urls.get').AsText;
      CancelUrl := Pred.FindPath('urls.cancel').AsText;
      if (GetUrl = '') and (Job.PredictionId <> '') then
        GetUrl := BaseUrl + '/predictions/' + Job.PredictionId;
      if (CancelUrl = '') and (Job.PredictionId <> '') then
        CancelUrl := BaseUrl + '/predictions/' + Job.PredictionId + '/cancel';
      T0 := FTransport.NowMs;
      Interval := PollMs;
      while True do
      begin
        St := LowerCase(Pred.GetStr('status'));
        if St = 'succeeded' then Break;
        if St = 'failed' then
        begin
          Done := True;
          if Pred.GetStr('error') <> '' then
            raise EAiError.Create('The model failed: ' + Pred.GetStr('error'))
          else
            raise EAiError.Create('The model failed');
        end;
        if (St = 'canceled') or (St = 'cancelled') or (St = 'aborted') then
        begin
          Done := True;
          if Job.Cancelled then raise EAiCancelled.Create('Cancelled');
          raise EAiError.Create('The prediction was cancelled on Replicate');
        end;
        if (TimeoutSec > 0) and (FTransport.NowMs - T0 > Int64(TimeoutSec) * 1000) then
          raise EAiError.CreateFmt('The model did not finish within %d s (cancelled)', [TimeoutSec]);
        Pct := ProgressFromLogs(Pred.GetStr('logs'));
        if St = 'starting' then
          Job.Status(Format('Waiting for the model to start (%d s)...',
            [(FTransport.NowMs - T0) div 1000]), 5)
        else if Pct >= 0 then
          Job.Status(Format('Running (%d%%)...', [Pct]), 5 + Pct * 85 div 100)
        else
          Job.Status(Format('Running (%d s)...', [(FTransport.NowMs - T0) div 1000]), -1);
        FTransport.Wait(Interval, Job);
        Job.CheckCancel;
        Interval := Min(MaxPollMs, Interval + Interval div 2);
        FreeAndNil(Pred);
        Pred := CallJson('GET', GetUrl, nil, Job, Status);
      end;
      Done := True;
      Metrics := Pred.Find('metrics');
      if Metrics <> nil then Job.Seconds := Metrics.GetNum('predict_time', 0);
      CollectOutputs(M, Pred.Find('output'), Urls);
      if Urls.Count = 0 then raise EAiError.Create('The model finished without an image');
      Result := TAiResult.Create;
      for I := 0 to Urls.Count - 1 do
      begin
        Job.Status(Format('Downloading the result (%d of %d)...', [I + 1, Urls.Count]), 92);
        Data := Download(Urls[I], Job);
        Result.AddImage(AiDecodeImage(Data));
      end;
      Job.Status('Done', 100);
    except
      FreeAndNil(Result);
      (* stop the server side as well (cancel, timeout, local error) *)
      if not Done then CancelRemote(CancelUrl);
      raise;
    end;
  finally
    Pred.Free;
    Urls.Free;
    DeleteUploads;
  end;
end;

function TReplicateProvider.FetchModel(const Ref, Version: string; Job: TAiJob): TJsonNode;
var
  Url: string;
  Status: Integer;
  OwnJob: Boolean;
begin
  OwnJob := Job = nil;
  if OwnJob then Job := TAiJob.Create;
  try
    Url := BaseUrl + '/models/' + Ref;
    Status := 0;
    if Version <> '' then Url := Url + '/versions/' + Version;
    try
      Result := CallJson('GET', Url, nil, Job, Status);
    except
      on E: EAiError do
        if Status = 404 then
          raise EAiError.CreateFmt('Replicate has no model "%s"%s', [Ref,
            IfStr(Version <> '', ' with version ' + Version, '')])
        else
          raise;
    end;
  finally
    if OwnJob then Job.Free;
  end;
end;

function TReplicateProvider.FetchAccount(Job: TAiJob): TJsonNode;
var
  Status: Integer;
begin
  Status := 0;
  Result := CallJson('GET', BaseUrl + '/account', nil, Job, Status);
end;

function TReplicateProvider.ModelFromApi(const RefWithVersion: string; Job: TAiJob): TAiModel;
var
  Ref, Ver: string;
  J, MJ: TJsonNode;
begin
  if not ParseReplicateRef(RefWithVersion, Ref, Ver) then
    raise EAiError.Create('Enter a model as owner/name or owner/name:version');
  J := FetchModel(Ref, Ver, Job);
  try
    if Ver <> '' then
    begin
      (* a version object: id + openapi_schema; owner/name from Ref *)
      MJ := J;
      Result := AiModelFromReplicate(Ref, Ver, MJ);
    end
    else
      Result := AiModelFromReplicate(Ref, '', J);
    (* no pinned version: run through the model's own endpoint first (works
       for official models); Run falls back to Version when it is refused *)
    if Ver = '' then Result.Official := True;
  finally
    J.Free;
  end;
end;

initialization
  GFS := FormatSettings;
  GFS.DecimalSeparator := '.';
  GFS.ThousandSeparator := ',';

end.
