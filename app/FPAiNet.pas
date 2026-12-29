unit FPAiNet;

(*
  FMXPaint - platform services for the AI feature (FPAi):
  - THttpAiTransport: ImgAiReplicate's transport on System.Net.HttpClient
    (WinHTTP on Windows). A transfer is aborted as soon as the job is
    cancelled. HTTPS_PROXY / HTTP_PROXY from the environment are honoured.
  - the Replicate API token, stored encrypted for the current Windows user
    with DPAPI (CryptProtectData) in <settings>\AI\replicate.token; never in
    plain text, never logged. REPLICATE_API_TOKEN in the environment wins.
  - the ONNX Runtime loader for ImgOnnx (LoadLibrary + OrtGetApiBase).
  - a decoder for image types the engine cannot read (JPEG...), through FMX.
*)

interface

uses
  System.SysUtils, System.Classes, System.Net.HttpClient, System.Net.URLClient, System.NetConsts,
  ImgCore, ImgAi, ImgAiReplicate;

type
  THttpAiTransport = class(TAiTransport)
  public
    function Send(Req: TAiHttpRequest; Job: TAiJob): TAiHttpResponse; override;
  end;

(* HTTPS_PROXY / HTTP_PROXY from the environment, when set (never for
   localhost) *)
procedure AiApplyProxy(C: THTTPClient; const Url: string);

(* <settings>\AI\ (created on demand) *)
function AiDir: string;
function AiModelsDir: string;

(* token: the environment variable, else the DPAPI file; '' = none *)
function AiLoadToken(out FromEnv: Boolean): string;
(* stores (or, for '', removes) the encrypted token; raises on failure *)
procedure AiSaveToken(const Token: string);
function AiTokenFile: string;
(* the same for any secret: EnvVar (may be '') wins over the DPAPI file *)
function AiLoadSecret(const FileName, EnvVar: string; out FromEnv: Boolean): string;
procedure AiSaveSecret(const FileName, Secret, Description: string);

(* ImgOnnx loader: explicit path, <settings>\AI, the program folder, then
   the normal DLL search *)
function AiOnnxLoader(const LibPath: string; out Err: string): Pointer;
function AiOnnxLibName: string;

implementation

uses
{$IFDEF MSWINDOWS}
  Winapi.Windows,
{$ENDIF}
  System.IOUtils, FMX.Graphics, FPBridge;

function AiDir: string;
begin
  Result := IncludeTrailingPathDelimiter(TPath.Combine(TPath.Combine(TPath.GetHomePath, 'FMXPaint'), 'AI'));
  ForceDirectories(Result);
end;

function AiModelsDir: string;
begin
  Result := IncludeTrailingPathDelimiter(AiDir + 'Models');
  ForceDirectories(Result);
end;

{ transport }

type
  TAbortWatch = class
  public
    Job: TAiJob;
    procedure OnData(const Sender: TObject; AContentLength, AReadCount: Int64; var AAbort: Boolean);
  end;

procedure TAbortWatch.OnData(const Sender: TObject; AContentLength, AReadCount: Int64;
  var AAbort: Boolean);
begin
  if (Job <> nil) and Job.Cancelled then AAbort := True;
end;

function ProxyFromEnv: string;
begin
  Result := GetEnvironmentVariable('HTTPS_PROXY');
  if Result = '' then Result := GetEnvironmentVariable('https_proxy');
  if Result = '' then Result := GetEnvironmentVariable('HTTP_PROXY');
end;

procedure AiApplyProxy(C: THTTPClient; const Url: string);
var
  Px, H: string;
begin
  H := LowerCase(TURI.Create(Url).Host);
  if (H = 'localhost') or (H = '127.0.0.1') then Exit;
  Px := ProxyFromEnv;
  if Px <> '' then C.ProxySettings := TProxySettings.Create(Px);
end;

function THttpAiTransport.Send(Req: TAiHttpRequest; Job: TAiJob): TAiHttpResponse;
var
  C: THTTPClient;
  Body, Content: TMemoryStream;
  H: TNetHeaders;
  I, P, N: Integer;
  R: IHTTPResponse;
  HR: IHTTPRequest;
  W: TAbortWatch;
  Name, Value: string;
begin
  Result := TAiHttpResponse.Create;
  C := THTTPClient.Create;
  Body := nil;
  Content := TMemoryStream.Create;
  W := TAbortWatch.Create;
  try
    W.Job := Job;
    C.OnReceiveData := W.OnData;
    C.ConnectionTimeout := 30000;
    if Req.TimeoutMs > 0 then C.ResponseTimeout := Req.TimeoutMs else C.ResponseTimeout := 120000;
    C.HandleRedirects := True;
    AiApplyProxy(C, Req.Url);
    N := 0;
    SetLength(H, Req.Headers.Count);
    for I := 0 to Req.Headers.Count - 1 do
    begin
      P := Pos(':', Req.Headers[I]);
      if P = 0 then Continue;
      Name := Trim(Copy(Req.Headers[I], 1, P - 1));
      Value := Trim(Copy(Req.Headers[I], P + 1, MaxInt));
      if SameText(Name, 'User-Agent') then
      begin
        C.UserAgent := Value;
        Continue;
      end;
      if SameText(Name, 'Content-Type') then C.ContentType := Value;
      H[N] := TNameValuePair.Create(Name, Value);
      Inc(N);
    end;
    SetLength(H, N);
    if Length(Req.Body) > 0 then
    begin
      Body := TMemoryStream.Create;
      Body.WriteBuffer(Req.Body[0], Length(Req.Body));
      Body.Position := 0;
    end;
    try
      HR := C.GetRequest(Req.Method, TURI.Create(Req.Url));
      if Body <> nil then HR.SourceStream := Body;
      R := C.Execute(HR, Content, H);
      Result.Status := R.StatusCode;
      for I := 0 to High(R.Headers) do
        Result.Headers.Add(R.Headers[I].Name + ': ' + R.Headers[I].Value);
      SetLength(Result.Body, Content.Size);
      if Content.Size > 0 then Move(Content.Memory^, Result.Body[0], Content.Size);
    except
      on E: Exception do
      begin
        Result.Status := 0;
        if (Job <> nil) and Job.Cancelled then
          Result.Error := 'Cancelled'
        else
          Result.Error := 'Network error: ' + E.Message;
        Result.TimedOut := Pos('time', LowerCase(E.Message)) > 0;
      end;
    end;
  finally
    W.Free;
    Content.Free;
    Body.Free;
    C.Free;
  end;
end;

{ token (DPAPI) }

{$IFDEF MSWINDOWS}
type
  TDataBlob = record
    cbData: DWORD;
    pbData: PByte;
  end;
  PDataBlob = ^TDataBlob;

function DpapiProtect(pDataIn: PDataBlob; szDataDescr: PWideChar; pOptionalEntropy: PDataBlob;
  pvReserved: Pointer; pPromptStruct: Pointer; dwFlags: DWORD; pDataOut: PDataBlob): BOOL; stdcall;
  external 'crypt32.dll' name 'CryptProtectData';
function DpapiUnprotect(pDataIn: PDataBlob; ppszDataDescr: Pointer; pOptionalEntropy: PDataBlob;
  pvReserved: Pointer; pPromptStruct: Pointer; dwFlags: DWORD; pDataOut: PDataBlob): BOOL; stdcall;
  external 'crypt32.dll' name 'CryptUnprotectData';

const
  CRYPTPROTECT_UI_FORBIDDEN = 1;
  EntropyText: AnsiString = 'FMXPaint AI token v1';
{$ENDIF}

function AiTokenFile: string;
begin
  Result := AiDir + 'replicate.token';
end;

function AiLoadSecret(const FileName, EnvVar: string; out FromEnv: Boolean): string;
{$IFDEF MSWINDOWS}
var
  Enc: TBytes;
  InB, OutB, Ent: TDataBlob;
{$ENDIF}
begin
  Result := '';
  if EnvVar <> '' then Result := Trim(GetEnvironmentVariable(EnvVar));
  FromEnv := Result <> '';
  if FromEnv then Exit;
{$IFDEF MSWINDOWS}
  if not FileExists(FileName) then Exit;
  try
    Enc := TFile.ReadAllBytes(FileName);
  except
    Exit;
  end;
  if Length(Enc) = 0 then Exit;
  InB.cbData := Length(Enc);
  InB.pbData := @Enc[0];
  Ent.cbData := Length(EntropyText);
  Ent.pbData := PByte(PAnsiChar(EntropyText));
  FillChar(OutB, SizeOf(OutB), 0);
  if DpapiUnprotect(@InB, nil, @Ent, nil, nil, CRYPTPROTECT_UI_FORBIDDEN, @OutB) then
  try
    Result := TEncoding.UTF8.GetString(BytesOf(OutB.pbData, OutB.cbData));
  finally
    FillChar(OutB.pbData^, OutB.cbData, 0);
    LocalFree(HLOCAL(OutB.pbData));
  end;
{$ENDIF}
end;

procedure AiSaveSecret(const FileName, Secret, Description: string);
{$IFDEF MSWINDOWS}
var
  Plain, Enc: TBytes;
  InB, OutB, Ent: TDataBlob;
{$ENDIF}
begin
  if Secret = '' then
  begin
    if FileExists(FileName) then System.SysUtils.DeleteFile(FileName);
    Exit;
  end;
{$IFDEF MSWINDOWS}
  Plain := TEncoding.UTF8.GetBytes(Secret);
  InB.cbData := Length(Plain);
  InB.pbData := @Plain[0];
  Ent.cbData := Length(EntropyText);
  Ent.pbData := PByte(PAnsiChar(EntropyText));
  FillChar(OutB, SizeOf(OutB), 0);
  try
    if not DpapiProtect(@InB, PWideChar(Description), @Ent, nil, nil,
      CRYPTPROTECT_UI_FORBIDDEN, @OutB) then
      RaiseLastOSError;
    try
      Enc := BytesOf(OutB.pbData, OutB.cbData);
    finally
      LocalFree(HLOCAL(OutB.pbData));
    end;
    TFile.WriteAllBytes(FileName, Enc);
  finally
    FillChar(Plain[0], Length(Plain), 0);
  end;
{$ELSE}
  raise Exception.Create('Storing a secret needs Windows (DPAPI)');
{$ENDIF}
end;

function AiLoadToken(out FromEnv: Boolean): string;
begin
  Result := AiLoadSecret(AiTokenFile, 'REPLICATE_API_TOKEN', FromEnv);
end;

procedure AiSaveToken(const Token: string);
begin
  AiSaveSecret(AiTokenFile, Token, 'FMXPaint Replicate token');
end;

{ ONNX Runtime }

function AiOnnxLibName: string;
begin
{$IFDEF MSWINDOWS}
  Result := 'onnxruntime.dll';
{$ELSE}
  Result := 'libonnxruntime.so';
{$ENDIF}
end;

function AiOnnxLoader(const LibPath: string; out Err: string): Pointer;
{$IFDEF MSWINDOWS}
const
  LOAD_WITH_ALTERED_SEARCH_PATH = $00000008;
var
  Tries: TStringList;
  I: Integer;
  H: HMODULE;
  OldMode: UINT;
{$ENDIF}
begin
  Result := nil;
  Err := '';
{$IFDEF MSWINDOWS}
  Tries := TStringList.Create;
  try
    if LibPath <> '' then Tries.Add(LibPath)
    else
    begin
      Tries.Add(AiDir + AiOnnxLibName);
      Tries.Add(ExtractFilePath(ParamStr(0)) + AiOnnxLibName);
    end;
    OldMode := SetErrorMode(SEM_FAILCRITICALERRORS or SEM_NOOPENFILEERRORBOX);
    try
      for I := 0 to Tries.Count - 1 do
        if FileExists(Tries[I]) then
        begin
          (* the folder of the DLL is searched for its own dependencies *)
          H := LoadLibraryEx(PChar(Tries[I]), 0, LOAD_WITH_ALTERED_SEARCH_PATH);
          if H = 0 then
          begin
            Err := Format('Cannot load %s (%s). Is it the %s build?', [Tries[I],
              SysErrorMessage(GetLastError), {$IFDEF CPUX64}'x64'{$ELSE}'x86'{$ENDIF}]);
            Continue;
          end;
          Result := GetProcAddress(H, 'OrtGetApiBase');
          if Result <> nil then
          begin
            Err := '';
            Exit;
          end;
          Err := Tries[I] + ' is not ONNX Runtime (no OrtGetApiBase)';
        end;
      if (LibPath = '') and (Err = '') then
        Err := Format('%s was not found. Put it in %s or next to FMXPaint.exe ' +
          '(see AI Settings).', [AiOnnxLibName, AiDir]);
      if (LibPath <> '') and (Err = '') then
        Err := LibPath + ' does not exist';
    finally
      SetErrorMode(OldMode);
    end;
  finally
    Tries.Free;
  end;
{$ELSE}
  Err := 'Local models need Windows in this build';
{$ENDIF}
end;

{ JPEG and other formats through FMX (on the UI thread) }

type
  TFmxDecodeJob = class
  public
    Data: TBytes;
    R: TRaster;
    procedure Run;
  end;

procedure TFmxDecodeJob.Run;
var
  S: TBytesStream;
begin
  S := TBytesStream.Create(Data);
  try
    try
      R := DecodeRasterFromStream(S);
    except
      R := nil;
    end;
  finally
    S.Free;
  end;
end;

function FmxDecode(const Data: TBytes): TRaster;
var
  J: TFmxDecodeJob;
begin
  J := TFmxDecodeJob.Create;
  try
    J.Data := Data;
    if TThread.CurrentThread.ThreadID = MainThreadID then J.Run
    else TThread.Synchronize(nil, J.Run);
    Result := J.R;
  finally
    J.Free;
  end;
end;

initialization
  AiImageDecoder := FmxDecode;

end.
