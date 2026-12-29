unit AgentHttpTransport;

(*
  FMXPaint - a real HTTP transport for the agent tests (Free Pascal only,
  fphttpclient; plain http). TestAgent --gateway URL drives the agent loop
  through it against a running PasClaw gateway.
*)

{$MODE DELPHI}{$H+}

interface

uses
  SysUtils, Classes, fphttpclient, ImgAi, ImgAiReplicate;

type
  TFpHttpTransport = class(TAiTransport)
  public
    Log: TStringList;     (* one line per exchange *)
    constructor Create;
    destructor Destroy; override;
    function Send(Req: TAiHttpRequest; Job: TAiJob): TAiHttpResponse; override;
  end;

implementation

constructor TFpHttpTransport.Create;
begin
  inherited Create;
  Log := TStringList.Create;
end;

destructor TFpHttpTransport.Destroy;
begin
  Log.Free;
  inherited;
end;

function TFpHttpTransport.Send(Req: TAiHttpRequest; Job: TAiJob): TAiHttpResponse;
var
  C: TFPHTTPClient;
  Body, Outp: TMemoryStream;
  I, P: Integer;
  L: string;
begin
  Result := TAiHttpResponse.Create;
  C := TFPHTTPClient.Create(nil);
  Body := TMemoryStream.Create;
  Outp := TMemoryStream.Create;
  try
    for I := 0 to Req.Headers.Count - 1 do
    begin
      L := Req.Headers[I];
      P := Pos(':', L);
      if P > 0 then C.AddHeader(Trim(Copy(L, 1, P - 1)), Trim(Copy(L, P + 1, MaxInt)));
    end;
    if Length(Req.Body) > 0 then
    begin
      Body.WriteBuffer(Req.Body[0], Length(Req.Body));
      Body.Position := 0;
      C.RequestBody := Body;
    end;
    if Req.TimeoutMs > 0 then C.IOTimeout := Req.TimeoutMs;
    try
      C.HTTPMethod(Req.Method, Req.Url, Outp, []);
      Result.Status := C.ResponseStatusCode;
      SetLength(Result.Body, Outp.Size);
      if Outp.Size > 0 then Move(Outp.Memory^, Result.Body[0], Outp.Size);
      for I := 0 to C.ResponseHeaders.Count - 1 do
        Result.Headers.Add(C.ResponseHeaders[I]);
    except
      on E: Exception do
      begin
        Result.Status := 0;
        Result.Error := E.Message;
      end;
    end;
    Log.Add(Format('%s %s -> %d (%d bytes out, %d in)',
      [Req.Method, Req.Url, Result.Status, Length(Req.Body), Length(Result.Body)]));
  finally
    C.RequestBody := nil;
    Outp.Free;
    Body.Free;
    C.Free;
  end;
end;

end.
