unit ImgOnnx;

(*
  FMXPaint - local ONNX Runtime provider for ImgAi (background removal).

  ONNX Runtime is used through its C API only (OrtGetApiBase -> OrtApi
  function table), loaded at run time: no import library, and the feature
  just reports "not available" when the library is missing. The engine
  does not load libraries itself (that needs platform units): the app (or
  a test) sets OnnxLibLoader, which returns the address of OrtGetApiBase.

  Models live in a folder (the app uses <settings>\AI\Models). Supported:
  salient-object / matting networks with one image input [1,3,S,S] and a
  first output [1,1,S,S]: U2-Net, IS-Net, BiRefNet (as distributed for
  rembg). Pre- and post-processing follow rembg exactly:
  - RGB resized to S x S with Pillow's Lanczos filter (reproduced here bit
    for bit: same coefficients, 22-bit fixed point, horizontal then
    vertical pass)
  - value / max(pixel), then (v - mean) / std per channel, NCHW float32
  - output plane: optional sigmoid, min-max to 0..1, optional clip,
    * 255 truncated to 8 bits, Lanczos back to the image size.

  OrtApi slot numbers below are those of onnxruntime_c_api.h; the table
  only ever grows, so they hold for every release that offers the API
  version we ask for.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgAi;

type
  EOnnxError = class(EAiError);

  (* returns the address of OrtGetApiBase in LibPath ('' = the default
     name), or nil with Err set *)
  TOnnxLibLoader = function(const LibPath: string; out Err: string): Pointer;

  TOnnxBytes = array of Byte;
  TOnnxSingles = array of Single;
  TOnnxInt64s = array of Int64;

  TOnnxSession = class
  private
    FSession: Pointer;
    FInputName, FOutputName: AnsiString;
    FInputDims: TOnnxInt64s;
    FFileName: string;
  public
    destructor Destroy; override;
    (* runs one float tensor in, the first output out *)
    function Run(const Input: TOnnxSingles; const Shape: TOnnxInt64s;
      out OutShape: TOnnxInt64s): TOnnxSingles;
    property InputDims: TOnnxInt64s read FInputDims;
    property InputName: AnsiString read FInputName;
    property OutputName: AnsiString read FOutputName;
    property FileName: string read FFileName;
  end;

  { TOnnxProvider }

  TOnnxProvider = class(TAiProvider)
  private
    FSession: TOnnxSession;
  public
    ModelsDir: string;
    LibPath: string;          (* '' = loader default (onnxruntime.dll / libonnxruntime.so) *)
    Threads: Integer;         (* intra-op threads; 0 = runtime default *)
    constructor Create;
    destructor Destroy; override;
    function Name: string; override;
    function Caption: string; override;
    function Available(out Why: string): Boolean; override;
    function Run(Req: TAiRequest; Job: TAiJob): TAiResult; override;
    function ModelPath(M: TAiModel): string;
    procedure Unload;         (* frees the cached session *)
  end;

(* loads the runtime; False with the reason *)
function OnnxLoad(const LibPath: string; out Why: string): Boolean;
function OnnxLoaded: Boolean;
function OnnxVersion: string;       (* '' when not loaded *)
function OnnxOpenSession(const FileName: string; Threads: Integer): TOnnxSession;

(* Pillow-compatible Lanczos resize of 8-bit channels (Count = 1 or 3/4
   interleaved bytes per pixel) *)
procedure PilResizeLanczos(const Src: TOnnxBytes; SW, SH, Channels: Integer;
  out Dst: TOnnxBytes; DW, DH: Integer);

(* the whole rembg-style matte computation (exposed for tests) *)
function OnnxMatte(Session: TOnnxSession; Img: TRaster; Size: Integer;
  const Mean, Std: TAiDouble3; const Post: string): TMask;

var
  OnnxLibLoader: TOnnxLibLoader = nil;

implementation

type
  POrtStatus = Pointer;
  TOrtGetApi = function(Version: Cardinal): Pointer; {$IFDEF CPUX86}stdcall;{$ELSE}cdecl;{$ENDIF}
  TOrtGetVersionString = function: PAnsiChar; {$IFDEF CPUX86}stdcall;{$ELSE}cdecl;{$ENDIF}
  TOrtApiBase = record
    GetApi: TOrtGetApi;
    GetVersionString: TOrtGetVersionString;
  end;
  POrtApiBase = ^TOrtApiBase;
  TOrtGetApiBase = function: POrtApiBase; {$IFDEF CPUX86}stdcall;{$ELSE}cdecl;{$ENDIF}

  TFnGetErrorMessage = function(Status: POrtStatus): PAnsiChar; {$IFDEF CPUX86}stdcall;{$ELSE}cdecl;{$ENDIF}
  TFnCreateEnv = function(Level: Integer; LogId: PAnsiChar; out Env: Pointer): POrtStatus; {$IFDEF CPUX86}stdcall;{$ELSE}cdecl;{$ENDIF}
  TFnCreateSessionFromArray = function(Env: Pointer; Data: Pointer; Len: NativeUInt;
    Options: Pointer; out Session: Pointer): POrtStatus; {$IFDEF CPUX86}stdcall;{$ELSE}cdecl;{$ENDIF}
  TFnRun = function(Session: Pointer; RunOptions: Pointer; InputNames: Pointer; Inputs: Pointer;
    InputLen: NativeUInt; OutputNames: Pointer; OutputLen: NativeUInt; Outputs: Pointer): POrtStatus; {$IFDEF CPUX86}stdcall;{$ELSE}cdecl;{$ENDIF}
  TFnCreateSessionOptions = function(out Options: Pointer): POrtStatus; {$IFDEF CPUX86}stdcall;{$ELSE}cdecl;{$ENDIF}
  TFnSetOptLevel = function(Options: Pointer; Level: Integer): POrtStatus; {$IFDEF CPUX86}stdcall;{$ELSE}cdecl;{$ENDIF}
  TFnSetThreads = function(Options: Pointer; N: Integer): POrtStatus; {$IFDEF CPUX86}stdcall;{$ELSE}cdecl;{$ENDIF}
  TFnSessionGetCount = function(Session: Pointer; out N: NativeUInt): POrtStatus; {$IFDEF CPUX86}stdcall;{$ELSE}cdecl;{$ENDIF}
  TFnSessionGetName = function(Session: Pointer; Index: NativeUInt; Allocator: Pointer;
    out Name: PAnsiChar): POrtStatus; {$IFDEF CPUX86}stdcall;{$ELSE}cdecl;{$ENDIF}
  TFnSessionGetTypeInfo = function(Session: Pointer; Index: NativeUInt; out Info: Pointer): POrtStatus; {$IFDEF CPUX86}stdcall;{$ELSE}cdecl;{$ENDIF}
  TFnCastTypeInfo = function(Info: Pointer; out TensorInfo: Pointer): POrtStatus; {$IFDEF CPUX86}stdcall;{$ELSE}cdecl;{$ENDIF}
  TFnGetDimCount = function(Info: Pointer; out N: NativeUInt): POrtStatus; {$IFDEF CPUX86}stdcall;{$ELSE}cdecl;{$ENDIF}
  TFnGetDims = function(Info: Pointer; Dims: PInt64; N: NativeUInt): POrtStatus; {$IFDEF CPUX86}stdcall;{$ELSE}cdecl;{$ENDIF}
  TFnCreateTensor = function(MemInfo: Pointer; Data: Pointer; DataLen: NativeUInt; Shape: PInt64;
    ShapeLen: NativeUInt; ElemType: Integer; out Value: Pointer): POrtStatus; {$IFDEF CPUX86}stdcall;{$ELSE}cdecl;{$ENDIF}
  TFnGetTensorData = function(Value: Pointer; out Data: Pointer): POrtStatus; {$IFDEF CPUX86}stdcall;{$ELSE}cdecl;{$ENDIF}
  TFnCreateCpuMemInfo = function(AllocType: Integer; MemType: Integer; out Info: Pointer): POrtStatus; {$IFDEF CPUX86}stdcall;{$ELSE}cdecl;{$ENDIF}
  TFnGetTensorShape = function(Value: Pointer; out Info: Pointer): POrtStatus; {$IFDEF CPUX86}stdcall;{$ELSE}cdecl;{$ENDIF}
  TFnGetElemType = function(Info: Pointer; out ElemType: Integer): POrtStatus; {$IFDEF CPUX86}stdcall;{$ELSE}cdecl;{$ENDIF}
  TFnGetAllocator = function(out Allocator: Pointer): POrtStatus; {$IFDEF CPUX86}stdcall;{$ELSE}cdecl;{$ENDIF}
  TFnAllocatorFree = function(Allocator: Pointer; P: Pointer): POrtStatus; {$IFDEF CPUX86}stdcall;{$ELSE}cdecl;{$ENDIF}
  TFnRelease = procedure(P: Pointer); {$IFDEF CPUX86}stdcall;{$ELSE}cdecl;{$ENDIF}

  TPtrArr = array[0..1023] of Pointer;
  PPtrArr = ^TPtrArr;

const
  (* OrtApi slots (onnxruntime_c_api.h) *)
  oaGetErrorMessage = 2;
  oaCreateEnv = 3;
  oaCreateSessionFromArray = 8;
  oaRun = 9;
  oaCreateSessionOptions = 10;
  oaSetSessionGraphOptimizationLevel = 23;
  oaSetIntraOpNumThreads = 24;
  oaSessionGetInputCount = 30;
  oaSessionGetOutputCount = 31;
  oaSessionGetInputTypeInfo = 33;
  oaSessionGetInputName = 36;
  oaSessionGetOutputName = 37;
  oaCreateTensorWithDataAsOrtValue = 49;
  oaGetTensorMutableData = 51;
  oaCastTypeInfoToTensorInfo = 55;
  oaGetTensorElementType = 60;
  oaGetDimensionsCount = 61;
  oaGetDimensions = 62;
  oaGetTensorTypeAndShape = 65;
  oaCreateCpuMemoryInfo = 69;
  oaAllocatorFree = 76;
  oaGetAllocatorWithDefaultOptions = 78;
  oaReleaseEnv = 92;
  oaReleaseStatus = 93;
  oaReleaseMemoryInfo = 94;
  oaReleaseSession = 95;
  oaReleaseValue = 96;
  oaReleaseTypeInfo = 98;
  oaReleaseTensorTypeAndShapeInfo = 99;
  oaReleaseSessionOptions = 100;
  (* API versions to ask for, newest first (1.16 ... 1.3) *)
  ApiVersions: array[0..3] of Cardinal = (16, 10, 7, 3);
  ElemFloat = 1;

var
  GApi: PPtrArr = nil;
  GEnv: Pointer = nil;
  GVersion: string = '';
  GLoadedPath: string = '';

function Fn(Slot: Integer): Pointer;
begin
  Result := GApi^[Slot];
end;

procedure Check(St: POrtStatus; const What: string);
var
  Msg: string;
begin
  if St = nil then Exit;
  Msg := string(AnsiString(TFnGetErrorMessage(Fn(oaGetErrorMessage))(St)));
  TFnRelease(Fn(oaReleaseStatus))(St);
  raise EOnnxError.Create('ONNX Runtime: ' + What + ': ' + Msg);
end;

function OnnxLoaded: Boolean;
begin
  Result := (GApi <> nil) and (GEnv <> nil);
end;

function OnnxVersion: string;
begin
  Result := GVersion;
end;

function OnnxLoad(const LibPath: string; out Why: string): Boolean;
var
  P: Pointer;
  Base: POrtApiBase;
  I: Integer;
  Api: Pointer;
  Env: Pointer;
begin
  Why := '';
  if OnnxLoaded then Exit(True);
  Result := False;
  if not Assigned(OnnxLibLoader) then
  begin
    Why := 'This build cannot load ONNX Runtime';
    Exit;
  end;
  P := OnnxLibLoader(LibPath, Why);
  if P = nil then
  begin
    if Why = '' then Why := 'ONNX Runtime library not found';
    Exit;
  end;
  Base := TOrtGetApiBase(P)();
  if Base = nil then
  begin
    Why := 'OrtGetApiBase returned nothing';
    Exit;
  end;
  for I := 0 to High(ApiVersions) do
  begin
    Api := Base^.GetApi(ApiVersions[I]);
    if Api <> nil then Break;
  end;
  if Api = nil then
  begin
    Why := 'This ONNX Runtime is too old (needs 1.3 or later)';
    Exit;
  end;
  GApi := PPtrArr(Api);
  GVersion := string(AnsiString(Base^.GetVersionString()));
  try
    Env := nil;
    Check(TFnCreateEnv(Fn(oaCreateEnv))(3 (* ORT_LOGGING_LEVEL_ERROR *), 'fmxpaint', Env), 'CreateEnv');
    GEnv := Env;
  except
    on E: Exception do
    begin
      GApi := nil;
      Why := E.Message;
      Exit;
    end;
  end;
  GLoadedPath := LibPath;
  Result := True;
end;

function ReadAll(const FileName: string): TOnnxBytes;
var
  F: TFileStream;
begin
  F := TFileStream.Create(FileName, fmOpenRead or fmShareDenyWrite);
  try
    SetLength(Result, F.Size);
    if Length(Result) > 0 then F.ReadBuffer(Result[0], Length(Result));
  finally
    F.Free;
  end;
end;

function OnnxOpenSession(const FileName: string; Threads: Integer): TOnnxSession;
var
  Data: TOnnxBytes;
  Opt, Sess, Alloc, TI, TensorInfo: Pointer;
  N, NDims: NativeUInt;
  Nm: PAnsiChar;
begin
  if not OnnxLoaded then raise EOnnxError.Create('ONNX Runtime is not loaded');
  if not FileExists(FileName) then
    raise EOnnxError.CreateFmt('Model file not found: %s', [FileName]);
  Data := ReadAll(FileName);
  Opt := nil;
  Sess := nil;
  Check(TFnCreateSessionOptions(Fn(oaCreateSessionOptions))(Opt), 'CreateSessionOptions');
  try
    Check(TFnSetOptLevel(Fn(oaSetSessionGraphOptimizationLevel))(Opt, 99), 'SetGraphOptimizationLevel');
    if Threads > 0 then
      Check(TFnSetThreads(Fn(oaSetIntraOpNumThreads))(Opt, Threads), 'SetIntraOpNumThreads');
    Check(TFnCreateSessionFromArray(Fn(oaCreateSessionFromArray))(GEnv, @Data[0], Length(Data),
      Opt, Sess), 'loading ' + ExtractFileName(FileName));
  finally
    TFnRelease(Fn(oaReleaseSessionOptions))(Opt);
  end;
  SetLength(Data, 0);
  Result := TOnnxSession.Create;
  try
    Result.FSession := Sess;
    Result.FFileName := FileName;
    Check(TFnSessionGetCount(Fn(oaSessionGetInputCount))(Sess, N), 'SessionGetInputCount');
    if N < 1 then raise EOnnxError.Create('The model has no input');
    Alloc := nil;
    Check(TFnGetAllocator(Fn(oaGetAllocatorWithDefaultOptions))(Alloc), 'GetAllocator');
    Check(TFnSessionGetName(Fn(oaSessionGetInputName))(Sess, 0, Alloc, Nm), 'SessionGetInputName');
    Result.FInputName := AnsiString(Nm);
    TFnAllocatorFree(Fn(oaAllocatorFree))(Alloc, Nm);
    Check(TFnSessionGetCount(Fn(oaSessionGetOutputCount))(Sess, N), 'SessionGetOutputCount');
    if N < 1 then raise EOnnxError.Create('The model has no output');
    Check(TFnSessionGetName(Fn(oaSessionGetOutputName))(Sess, 0, Alloc, Nm), 'SessionGetOutputName');
    Result.FOutputName := AnsiString(Nm);
    TFnAllocatorFree(Fn(oaAllocatorFree))(Alloc, Nm);
    TI := nil;
    Check(TFnSessionGetTypeInfo(Fn(oaSessionGetInputTypeInfo))(Sess, 0, TI), 'SessionGetInputTypeInfo');
    try
      TensorInfo := nil;
      Check(TFnCastTypeInfo(Fn(oaCastTypeInfoToTensorInfo))(TI, TensorInfo), 'CastTypeInfoToTensorInfo');
      if TensorInfo <> nil then
      begin
        Check(TFnGetDimCount(Fn(oaGetDimensionsCount))(TensorInfo, NDims), 'GetDimensionsCount');
        SetLength(Result.FInputDims, NDims);
        if NDims > 0 then
          Check(TFnGetDims(Fn(oaGetDimensions))(TensorInfo, @Result.FInputDims[0], NDims), 'GetDimensions');
      end;
    finally
      TFnRelease(Fn(oaReleaseTypeInfo))(TI);
    end;
  except
    Result.Free;
    raise;
  end;
end;

{ TOnnxSession }

destructor TOnnxSession.Destroy;
begin
  if (FSession <> nil) and (GApi <> nil) then TFnRelease(Fn(oaReleaseSession))(FSession);
  inherited;
end;

function TOnnxSession.Run(const Input: TOnnxSingles; const Shape: TOnnxInt64s;
  out OutShape: TOnnxInt64s): TOnnxSingles;
var
  Mem, InVal, OutVal, Info, Data: Pointer;
  InName, OutName: PAnsiChar;
  NDims: NativeUInt;
  Count: Int64;
  I, ET: Integer;
begin
  Mem := nil;
  InVal := nil;
  OutVal := nil;
  Check(TFnCreateCpuMemInfo(Fn(oaCreateCpuMemoryInfo))(1 (* arena *), 0 (* default *), Mem), 'CreateCpuMemoryInfo');
  try
    Check(TFnCreateTensor(Fn(oaCreateTensorWithDataAsOrtValue))(Mem, @Input[0],
      Length(Input) * SizeOf(Single), @Shape[0], Length(Shape), ElemFloat, InVal), 'CreateTensor');
    InName := PAnsiChar(FInputName);
    OutName := PAnsiChar(FOutputName);
    Check(TFnRun(Fn(oaRun))(FSession, nil, @InName, @InVal, 1, @OutName, 1, @OutVal), 'Run');
    Info := nil;
    Check(TFnGetTensorShape(Fn(oaGetTensorTypeAndShape))(OutVal, Info), 'GetTensorTypeAndShape');
    try
      Check(TFnGetElemType(Fn(oaGetTensorElementType))(Info, ET), 'GetTensorElementType');
      if ET <> ElemFloat then raise EOnnxError.Create('The model output is not float32');
      Check(TFnGetDimCount(Fn(oaGetDimensionsCount))(Info, NDims), 'GetDimensionsCount');
      SetLength(OutShape, NDims);
      if NDims > 0 then
        Check(TFnGetDims(Fn(oaGetDimensions))(Info, @OutShape[0], NDims), 'GetDimensions');
    finally
      TFnRelease(Fn(oaReleaseTensorTypeAndShapeInfo))(Info);
    end;
    Count := 1;
    for I := 0 to High(OutShape) do Count := Count * Max(OutShape[I], 0);
    Data := nil;
    Check(TFnGetTensorData(Fn(oaGetTensorMutableData))(OutVal, Data), 'GetTensorMutableData');
    SetLength(Result, Count);
    if Count > 0 then Move(Data^, Result[0], Count * SizeOf(Single));
  finally
    if OutVal <> nil then TFnRelease(Fn(oaReleaseValue))(OutVal);
    if InVal <> nil then TFnRelease(Fn(oaReleaseValue))(InVal);
    if Mem <> nil then TFnRelease(Fn(oaReleaseMemoryInfo))(Mem);
  end;
end;

{ Pillow Lanczos }

const
  PrecisionBits = 32 - 8 - 2;

type
  TIntArr = array of Integer;

function SincF(X: Double): Double;
begin
  if X = 0.0 then Exit(1.0);
  X := X * Pi;
  Result := Sin(X) / X;
end;

function LanczosF(X: Double): Double;
begin
  if (-3.0 <= X) and (X < 3.0) then
    Result := SincF(X) * SincF(X / 3)
  else
    Result := 0.0;
end;

(* precompute_coeffs + normalize_coeffs_8bpc of Pillow's Resample.c *)
function PrecomputeCoeffs(InSize, OutSize: Integer; out Bounds: TIntArr;
  out KK: TIntArr): Integer;
var
  Scale, FilterScale, Support, Center, WW, SS, W: Double;
  KSize, XX, X, XMin, XMax: Integer;
  Pre: array of Double;
begin
  Scale := InSize / OutSize;
  FilterScale := Scale;
  if FilterScale < 1.0 then FilterScale := 1.0;
  Support := 3.0 * FilterScale;
  KSize := Ceil(Support) * 2 + 1;
  SetLength(Pre, OutSize * KSize);
  SetLength(Bounds, OutSize * 2);
  for XX := 0 to OutSize - 1 do
  begin
    Center := (XX + 0.5) * Scale;
    WW := 0.0;
    SS := 1.0 / FilterScale;
    XMin := Trunc(Center - Support + 0.5);
    if XMin < 0 then XMin := 0;
    XMax := Trunc(Center + Support + 0.5);
    if XMax > InSize then XMax := InSize;
    XMax := XMax - XMin;
    for X := 0 to XMax - 1 do
    begin
      W := LanczosF((X + XMin - Center + 0.5) * SS);
      Pre[XX * KSize + X] := W;
      WW := WW + W;
    end;
    for X := 0 to XMax - 1 do
      if WW <> 0.0 then Pre[XX * KSize + X] := Pre[XX * KSize + X] / WW;
    for X := XMax to KSize - 1 do Pre[XX * KSize + X] := 0;
    Bounds[XX * 2] := XMin;
    Bounds[XX * 2 + 1] := XMax;
  end;
  SetLength(KK, OutSize * KSize);
  for X := 0 to OutSize * KSize - 1 do
    if Pre[X] < 0 then
      KK[X] := Trunc(-0.5 + Pre[X] * (1 shl PrecisionBits))
    else
      KK[X] := Trunc(0.5 + Pre[X] * (1 shl PrecisionBits));
  Result := KSize;
end;

function Clip8(V: Int64): Byte;
begin
  if V < 0 then Exit(0);
  V := V shr PrecisionBits;
  if V > 255 then Result := 255 else Result := V;
end;

procedure HPass(const Src: TOnnxBytes; SW, SH, Channels: Integer; out Dst: TOnnxBytes; DW: Integer);
var
  Bounds, KK: TIntArr;
  KSize, X, Y, C, I, XMin, XMax: Integer;
  SS: Int64;
begin
  KSize := PrecomputeCoeffs(SW, DW, Bounds, KK);
  SetLength(Dst, DW * SH * Channels);
  for Y := 0 to SH - 1 do
    for X := 0 to DW - 1 do
    begin
      XMin := Bounds[X * 2];
      XMax := Bounds[X * 2 + 1];
      for C := 0 to Channels - 1 do
      begin
        SS := 1 shl (PrecisionBits - 1);
        for I := 0 to XMax - 1 do
          Inc(SS, Int64(Src[((Y * SW) + I + XMin) * Channels + C]) * KK[X * KSize + I]);
        Dst[(Y * DW + X) * Channels + C] := Clip8(SS);
      end;
    end;
end;

procedure VPass(const Src: TOnnxBytes; SW, SH, Channels: Integer; out Dst: TOnnxBytes; DH: Integer);
var
  Bounds, KK: TIntArr;
  KSize, X, Y, C, I, YMin, YMax: Integer;
  SS: Int64;
begin
  KSize := PrecomputeCoeffs(SH, DH, Bounds, KK);
  SetLength(Dst, SW * DH * Channels);
  for Y := 0 to DH - 1 do
  begin
    YMin := Bounds[Y * 2];
    YMax := Bounds[Y * 2 + 1];
    for X := 0 to SW - 1 do
      for C := 0 to Channels - 1 do
      begin
        SS := 1 shl (PrecisionBits - 1);
        for I := 0 to YMax - 1 do
          Inc(SS, Int64(Src[((I + YMin) * SW + X) * Channels + C]) * KK[Y * KSize + I]);
        Dst[(Y * SW + X) * Channels + C] := Clip8(SS);
      end;
  end;
end;

procedure PilResizeLanczos(const Src: TOnnxBytes; SW, SH, Channels: Integer;
  out Dst: TOnnxBytes; DW, DH: Integer);
var
  Tmp: TOnnxBytes;
  HorizFirst: Boolean;
begin
  (* Pillow: when the height shrinks more than twice as much as the width,
     the vertical pass runs first *)
  HorizFirst := not ((SH - DH > 0) and (SH - DH > (SW - DW) * 2));
  if (DW = SW) and (DH = SH) then
    Dst := Copy(Src)
  else if DW = SW then
    VPass(Src, SW, SH, Channels, Dst, DH)
  else if DH = SH then
    HPass(Src, SW, SH, Channels, Dst, DW)
  else if HorizFirst then
  begin
    HPass(Src, SW, SH, Channels, Tmp, DW);
    VPass(Tmp, DW, SH, Channels, Dst, DH);
  end
  else
  begin
    VPass(Src, SW, SH, Channels, Tmp, DH);
    HPass(Tmp, SW, DH, Channels, Dst, DW);
  end;
end;

{ matte }

function OnnxMatte(Session: TOnnxSession; Img: TRaster; Size: Integer;
  const Mean, Std: TAiDouble3; const Post: string): TMask;
var
  Rgb, Small, Big: TOnnxBytes;
  X, Y, C, W, H, PlaneW, PlaneH, I: Integer;
  P: PPixelArray;
  MaxV: Integer;
  Levels: array[0..255] of Double;
  Lut: array[0..2, 0..255] of Single;
  Tensor, Outp: TOnnxSingles;
  Shape, OutShape: TOnnxInt64s;
  Mi, Ma, V, Rng: Single;
  Row: PByte;
  Sig, ClipIt: Boolean;
begin
  W := Img.Width;
  H := Img.Height;
  SetLength(Rgb, W * H * 3);
  for Y := 0 to H - 1 do
  begin
    P := Img.Scanline(Y);
    for X := 0 to W - 1 do
    begin
      Rgb[(Y * W + X) * 3] := P^[X].R;
      Rgb[(Y * W + X) * 3 + 1] := P^[X].G;
      Rgb[(Y * W + X) * 3 + 2] := P^[X].B;
    end;
  end;
  PilResizeLanczos(Rgb, W, H, 3, Small, Size, Size);
  MaxV := 0;
  for I := 0 to High(Small) do
    if Small[I] > MaxV then MaxV := Small[I];
  for I := 0 to 255 do
    Levels[I] := I / Max(MaxV * 1.0, 1e-6);
  for C := 0 to 2 do
    for I := 0 to 255 do
      Lut[C, I] := (Levels[I] - Mean[C]) / Std[C];
  SetLength(Tensor, 3 * Size * Size);
  for C := 0 to 2 do
    for I := 0 to Size * Size - 1 do
      Tensor[C * Size * Size + I] := Lut[C, Small[I * 3 + C]];
  SetLength(Shape, 4);
  Shape[0] := 1;
  Shape[1] := 3;
  Shape[2] := Size;
  Shape[3] := Size;
  Outp := Session.Run(Tensor, Shape, OutShape);
  if Length(OutShape) < 2 then raise EOnnxError.Create('Unexpected model output shape');
  PlaneH := OutShape[High(OutShape) - 1];
  PlaneW := OutShape[High(OutShape)];
  if (PlaneW < 1) or (PlaneH < 1) or (Length(Outp) < PlaneW * PlaneH) then
    raise EOnnxError.Create('Unexpected model output size');
  Sig := Pos('sigmoid', Post) > 0;
  ClipIt := Pos('clip', Post) > 0;
  (* first plane: [0, 0, :, :] *)
  if Sig then
    for I := 0 to PlaneW * PlaneH - 1 do
      Outp[I] := 1 / (1 + Exp(-Outp[I]));
  Mi := Outp[0];
  Ma := Outp[0];
  for I := 1 to PlaneW * PlaneH - 1 do
  begin
    if Outp[I] < Mi then Mi := Outp[I];
    if Outp[I] > Ma then Ma := Outp[I];
  end;
  Rng := Ma - Mi;
  SetLength(Small, PlaneW * PlaneH);
  for I := 0 to PlaneW * PlaneH - 1 do
  begin
    if Rng > 0 then V := (Outp[I] - Mi) / Rng else V := 0;
    if ClipIt then
    begin
      if V < 0 then V := 0;
      if V > 1 then V := 1;
    end;
    V := V * 255;
    if V <= 0 then Small[I] := 0
    else if V >= 255 then Small[I] := 255
    else Small[I] := Trunc(V);
  end;
  PilResizeLanczos(Small, PlaneW, PlaneH, 1, Big, W, H);
  Result := TMask.Create(W, H);
  for Y := 0 to H - 1 do
  begin
    Row := Result.RowPtr(Y);
    Move(Big[Y * W], Row^, W);
  end;
end;

{ TOnnxProvider }

constructor TOnnxProvider.Create;
begin
  inherited Create;
end;

destructor TOnnxProvider.Destroy;
begin
  Unload;
  inherited;
end;

function TOnnxProvider.Name: string;
begin
  Result := 'onnx';
end;

function TOnnxProvider.Caption: string;
begin
  Result := 'Local (ONNX Runtime)';
end;

procedure TOnnxProvider.Unload;
begin
  FreeAndNil(FSession);
end;

function TOnnxProvider.ModelPath(M: TAiModel): string;
begin
  if (Pos(':', M.ModelRef) > 0) or ((M.ModelRef <> '') and (M.ModelRef[1] = PathDelim)) then
    Result := M.ModelRef
  else
    Result := IncludeTrailingPathDelimiter(ModelsDir) + M.ModelRef;
end;

function TOnnxProvider.Available(out Why: string): Boolean;
begin
  Result := OnnxLoad(LibPath, Why);
end;

function TOnnxProvider.Run(Req: TAiRequest; Job: TAiJob): TAiResult;
var
  M: TAiModel;
  Path, Why: string;
  Size: Integer;
  Matte: TMask;
begin
  M := Req.Model;
  if not OnnxLoad(LibPath, Why) then raise EOnnxError.Create(Why);
  Path := ModelPath(M);
  if not FileExists(Path) then
    raise EOnnxError.CreateFmt('The model file %s is not in %s. See Effects > AI > AI Settings ' +
      'for where to get it.', [ExtractFileName(Path), ExtractFilePath(Path)]);
  Job.CheckCancel;
  (* the app runs one AI job at a time; the session is cached between runs *)
  begin
    if (FSession = nil) or not SameText(FSession.FileName, Path) then
    begin
      FreeAndNil(FSession);
      Job.Status('Loading ' + ExtractFileName(Path) + '...', 5);
      FSession := OnnxOpenSession(Path, Threads);
    end;
    Job.CheckCancel;
    Size := M.OnnxSize;
    (* a model with a fixed input size knows best *)
    if (Length(FSession.InputDims) = 4) and (FSession.InputDims[3] > 0) then
      Size := FSession.InputDims[3];
    Job.Status('Running ' + M.Name + ' on this computer...', 30);
    Matte := OnnxMatte(FSession, Req.Image, Size, M.OnnxMean, M.OnnxStd, M.OnnxPost);
  end;
  Job.CheckCancel;
  Result := TAiResult.Create;
  Result.Matte := Matte;
  Job.Status('Done', 100);
end;

end.
