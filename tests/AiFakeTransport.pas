unit AiFakeTransport;

(*
  FMXPaint - scripted HTTP transport for the AI tests.

  Rules match a method and a URL substring and answer with a status,
  headers and a body; a rule can be limited to N uses (then the next
  matching rule answers). Every request is recorded. Wait advances a fake
  clock instead of sleeping; OnWait lets a test act during a wait (set
  Job.Cancelled ...).
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}

interface

uses
  SysUtils, Classes, Contnrs, ImgJson, ImgAi, ImgAiReplicate;

type
  TFakeRule = class
  public
    Method, UrlPart: string;
    Status: Integer;
    Headers: string;      (* 'Name: value' lines separated by #10 *)
    Body: TBytes;
    Uses_: Integer;       (* 0 = unlimited *)
    Used: Integer;
  end;

  TFakeRecord = class
  public
    Method, Url: string;
    Headers: string;
    Body: TBytes;
    function BodyText: string;
  end;

  TFakeWaitEvent = procedure(Ms: Integer; Job: TAiJob) of object;

  TFakeTransport = class(TAiTransport)
  private
    FRules: TObjectList;
    FLog: TObjectList;
    function GetRec(I: Integer): TFakeRecord;
  public
    Clock: Int64;
    Waited: Int64;
    OnWait: TFakeWaitEvent;
    constructor Create;
    destructor Destroy; override;
    function AddText(const Method, UrlPart: string; Status: Integer; const Body: string;
      Times: Integer = 0; const Headers: string = ''): TFakeRule;
    function AddBytes(const Method, UrlPart: string; Status: Integer; const Body: TBytes;
      Times: Integer = 0; const Headers: string = ''): TFakeRule;
    procedure ClearRules;
    procedure ClearLog;
    function Send(Req: TAiHttpRequest; Job: TAiJob): TAiHttpResponse; override;
    procedure Wait(Ms: Integer; Job: TAiJob); override;
    function NowMs: Int64; override;
    function Count: Integer;
    function CountOf(const Method, UrlPart: string): Integer;
    function Find(const Method, UrlPart: string): TFakeRecord;   (* first; nil *)
    property Records[I: Integer]: TFakeRecord read GetRec; default;
  end;

implementation

function TFakeRecord.BodyText: string;
begin
  Result := Utf8String(Body);
end;

constructor TFakeTransport.Create;
begin
  inherited Create;
  FRules := TObjectList.Create(True);
  FLog := TObjectList.Create(True);
  Clock := 1000000;
end;

destructor TFakeTransport.Destroy;
begin
  FRules.Free;
  FLog.Free;
  inherited;
end;

function TFakeTransport.AddBytes(const Method, UrlPart: string; Status: Integer;
  const Body: TBytes; Times: Integer; const Headers: string): TFakeRule;
begin
  Result := TFakeRule.Create;
  Result.Method := Method;
  Result.UrlPart := UrlPart;
  Result.Status := Status;
  Result.Body := Body;
  Result.Uses_ := Times;
  Result.Headers := Headers;
  FRules.Add(Result);
end;

function TFakeTransport.AddText(const Method, UrlPart: string; Status: Integer;
  const Body: string; Times: Integer; const Headers: string): TFakeRule;
begin
  Result := AddBytes(Method, UrlPart, Status, Utf8Bytes(Body), Times, Headers);
end;

procedure TFakeTransport.ClearRules;
begin
  FRules.Clear;
end;

procedure TFakeTransport.ClearLog;
begin
  FLog.Clear;
end;

function TFakeTransport.Send(Req: TAiHttpRequest; Job: TAiJob): TAiHttpResponse;
var
  I: Integer;
  R: TFakeRule;
  Rec: TFakeRecord;
  L: TStringList;
begin
  Rec := TFakeRecord.Create;
  Rec.Method := Req.Method;
  Rec.Url := Req.Url;
  Rec.Headers := Req.Headers.Text;
  Rec.Body := Copy(Req.Body);
  FLog.Add(Rec);
  Inc(Clock, 10);
  Result := TAiHttpResponse.Create;
  for I := 0 to FRules.Count - 1 do
  begin
    R := TFakeRule(FRules[I]);
    if not SameText(R.Method, Req.Method) then Continue;
    if Pos(R.UrlPart, Req.Url) = 0 then Continue;
    if (R.Uses_ > 0) and (R.Used >= R.Uses_) then Continue;
    Inc(R.Used);
    Result.Status := R.Status;
    Result.Body := Copy(R.Body);
    if R.Headers <> '' then
    begin
      L := TStringList.Create;
      try
        L.Text := StringReplace(R.Headers, #10, sLineBreak, [rfReplaceAll]);
        Result.Headers.Assign(L);
      finally
        L.Free;
      end;
    end;
    if R.Status = 0 then Result.Error := 'fake network error';
    Exit;
  end;
  Result.Status := 404;
  Result.Body := Utf8Bytes('{"detail":"fake: no rule for ' + Req.Method + ' ' + Req.Url + '"}');
end;

procedure TFakeTransport.Wait(Ms: Integer; Job: TAiJob);
begin
  Inc(Clock, Ms);
  Inc(Waited, Ms);
  if Assigned(OnWait) then OnWait(Ms, Job);
end;

function TFakeTransport.NowMs: Int64;
begin
  Result := Clock;
end;

function TFakeTransport.Count: Integer;
begin
  Result := FLog.Count;
end;

function TFakeTransport.GetRec(I: Integer): TFakeRecord;
begin
  Result := TFakeRecord(FLog[I]);
end;

function TFakeTransport.CountOf(const Method, UrlPart: string): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to FLog.Count - 1 do
    if SameText(GetRec(I).Method, Method) and (Pos(UrlPart, GetRec(I).Url) > 0) then Inc(Result);
end;

function TFakeTransport.Find(const Method, UrlPart: string): TFakeRecord;
var
  I: Integer;
begin
  for I := 0 to FLog.Count - 1 do
    if SameText(GetRec(I).Method, Method) and (Pos(UrlPart, GetRec(I).Url) > 0) then
      Exit(GetRec(I));
  Result := nil;
end;

end.
