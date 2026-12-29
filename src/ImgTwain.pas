unit ImgTwain;

(*
  FMXPaint - TWAIN acquisition (application side of the TWAIN 2.x protocol).

  Written from the TWAIN specification and the published twain.h layout.
  The unit never calls the operating system: the caller hands it the
  DSM_Entry function of the loaded data source manager (TWAINDSM.dll or
  the legacy twain_32.dll), memory functions for the legacy case, and a
  message pump. That keeps the whole state machine testable against a
  fake data source manager (tests/FakeTwain.pas).

  States (TWAIN spec chapter 3):
    2 DSM loaded -> 3 DSM open -> 4 source open -> 5 source enabled
    -> 6 transfer ready -> 7 transferring
  TTwainSession tracks the state, raises EAcquireError on failures with a
  message built from the condition code, and Shutdown walks back down from
  any state (ENDXFER / RESET / DISABLEDS / CLOSEDS / CLOSEDSM).

  Structures use 2-byte packing like twain.h on Windows and Linux. Their
  sizes and field offsets are checked by tests/TestAcquire.dpr for 32-
  and 64-bit builds.

  Events: in state 5 every window message is offered to the source with
  DAT_EVENT / MSG_PROCESSEVENT; a TWAIN 2 source may instead call the
  callback registered with DAT_CALLBACK / MSG_REGISTER_CALLBACK. Both set
  the pending message (MSG_XFERREADY, MSG_CLOSEDSREQ, MSG_CLOSEDSOK); the
  loop in TwainAcquire acts on it outside the callback, as the spec asks.

  Transfers: native (a DIB in a global memory handle) or buffered memory
  (strips of raw rows), chosen by TAcquireXfer; axAuto prefers native and
  falls back to memory when the source refuses it. Every page becomes a
  TAcquiredPage; the feeder (CAP_FEEDERENABLED, CAP_XFERCOUNT = -1) gives
  any number of pages.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgDib, ImgAcquire;

{ ---------- TWAIN types, 2-byte packing as in twain.h ---------- }

{$IFDEF FPC}{$PACKRECORDS 2}{$ELSE}{$ALIGN 2}{$ENDIF}

type
  TW_UINT8 = Byte;
  TW_INT8 = ShortInt;
  TW_UINT16 = Word;
  TW_INT16 = SmallInt;
  TW_UINT32 = Cardinal;
  TW_INT32 = Integer;
  TW_BOOL = Word;
  TW_HANDLE = Pointer;
  TW_MEMREF = Pointer;
  TW_STR32 = array[0..33] of AnsiChar;
  TW_STR255 = array[0..255] of AnsiChar;

  TW_FIX32 = record
    Whole: TW_INT16;
    Frac: TW_UINT16;
  end;

  TW_FRAME = record
    Left, Top, Right, Bottom: TW_FIX32;
  end;

  TW_VERSION = record
    MajorNum, MinorNum, Language, Country: TW_UINT16;
    Info: TW_STR32;
  end;

  TW_IDENTITY = record
    Id: TW_UINT32;
    Version: TW_VERSION;
    ProtocolMajor, ProtocolMinor: TW_UINT16;
    SupportedGroups: TW_UINT32;
    Manufacturer, ProductFamily, ProductName: TW_STR32;
  end;
  pTW_IDENTITY = ^TW_IDENTITY;

  TW_CAPABILITY = record
    Cap, ConType: TW_UINT16;
    hContainer: TW_HANDLE;
  end;
  pTW_CAPABILITY = ^TW_CAPABILITY;

  TW_ONEVALUE = record
    ItemType: TW_UINT16;
    Item: TW_UINT32;
  end;
  pTW_ONEVALUE = ^TW_ONEVALUE;

  TW_ENUMERATION = record
    ItemType: TW_UINT16;
    NumItems, CurrentIndex, DefaultIndex: TW_UINT32;
    ItemList: array[0..0] of TW_UINT8;
  end;
  pTW_ENUMERATION = ^TW_ENUMERATION;

  TW_ARRAY = record
    ItemType: TW_UINT16;
    NumItems: TW_UINT32;
    ItemList: array[0..0] of TW_UINT8;
  end;
  pTW_ARRAY = ^TW_ARRAY;

  TW_RANGE = record
    ItemType: TW_UINT16;
    MinValue, MaxValue, StepSize, DefaultValue, CurrentValue: TW_UINT32;
  end;
  pTW_RANGE = ^TW_RANGE;

  TW_EVENT = record
    pEvent: TW_MEMREF;
    TWMessage: TW_UINT16;
  end;
  pTW_EVENT = ^TW_EVENT;

  TW_USERINTERFACE = record
    ShowUI, ModalUI: TW_BOOL;
    hParent: TW_HANDLE;
  end;
  pTW_USERINTERFACE = ^TW_USERINTERFACE;

  TW_PENDINGXFERS = record
    Count: TW_UINT16;
    EOJ: TW_UINT32;
  end;
  pTW_PENDINGXFERS = ^TW_PENDINGXFERS;

  TW_STATUS = record
    ConditionCode, Data: TW_UINT16;
  end;
  pTW_STATUS = ^TW_STATUS;

  TW_IMAGEINFO = record
    XResolution, YResolution: TW_FIX32;
    ImageWidth, ImageLength: TW_INT32;
    SamplesPerPixel: TW_INT16;
    BitsPerSample: array[0..7] of TW_INT16;
    BitsPerPixel: TW_INT16;
    Planar: TW_BOOL;
    PixelType: TW_INT16;
    Compression: TW_UINT16;
  end;
  pTW_IMAGEINFO = ^TW_IMAGEINFO;

  TW_IMAGELAYOUT = record
    Frame: TW_FRAME;
    DocumentNumber, PageNumber, FrameNumber: TW_UINT32;
  end;
  pTW_IMAGELAYOUT = ^TW_IMAGELAYOUT;

  TW_MEMORY = record
    Flags, Length: TW_UINT32;
    TheMem: TW_MEMREF;
  end;

  TW_IMAGEMEMXFER = record
    Compression: TW_UINT16;
    BytesPerRow, Columns, Rows, XOffset, YOffset, BytesWritten: TW_UINT32;
    Memory: TW_MEMORY;
  end;
  pTW_IMAGEMEMXFER = ^TW_IMAGEMEMXFER;

  TW_SETUPMEMXFER = record
    MinBufSize, MaxBufSize, Preferred: TW_UINT32;
  end;
  pTW_SETUPMEMXFER = ^TW_SETUPMEMXFER;

  TW_ELEMENT8 = record
    Index, Channel1, Channel2, Channel3: TW_UINT8;
  end;

  TW_PALETTE8 = record
    NumColors, PaletteType: TW_UINT16;
    Colors: array[0..255] of TW_ELEMENT8;
  end;
  pTW_PALETTE8 = ^TW_PALETTE8;

  TW_CALLBACK = record
    CallBackProc: TW_MEMREF;
    RefCon: TW_UINT32;
    Message: TW_INT16;
  end;
  pTW_CALLBACK = ^TW_CALLBACK;

  TW_ENTRYPOINT = record
    Size: TW_UINT32;
    DSM_Entry: Pointer;
    DSM_MemAllocate: Pointer;
    DSM_MemFree: Pointer;
    DSM_MemLock: Pointer;
    DSM_MemUnlock: Pointer;
  end;
  pTW_ENTRYPOINT = ^TW_ENTRYPOINT;

{$IFDEF FPC}{$PACKRECORDS DEFAULT}{$ELSE}{$ALIGN 8}{$ENDIF}

  TDSMEntryProc = function(pOrigin, pDest: pTW_IDENTITY; DG: TW_UINT32; DAT: TW_UINT16;
    MSG: TW_UINT16; pData: TW_MEMREF): TW_UINT16; stdcall;
  TDSMMemAllocate = function(Size: TW_UINT32): TW_HANDLE; stdcall;
  TDSMMemFree = procedure(H: TW_HANDLE); stdcall;
  TDSMMemLock = function(H: TW_HANDLE): TW_MEMREF; stdcall;
  TDSMMemUnlock = procedure(H: TW_HANDLE); stdcall;

  (* memory functions for TW_HANDLE containers and native DIBs *)
  TTwainMemFuncs = record
    Alloc: TDSMMemAllocate;
    Free: TDSMMemFree;
    Lock: TDSMMemLock;
    Unlock: TDSMMemUnlock;
  end;

const
  DG_CONTROL = $0001;
  DG_IMAGE = $0002;
  DF_DSM2 = $10000000;
  DF_APP2 = $20000000;
  DF_DS2 = $40000000;

  DAT_NULL = $0000;
  DAT_CAPABILITY = $0001;
  DAT_EVENT = $0002;
  DAT_IDENTITY = $0003;
  DAT_PARENT = $0004;
  DAT_PENDINGXFERS = $0005;
  DAT_SETUPMEMXFER = $0006;
  DAT_STATUS = $0008;
  DAT_USERINTERFACE = $0009;
  DAT_CALLBACK = $0010;
  DAT_IMAGEINFO = $0101;
  DAT_IMAGELAYOUT = $0102;
  DAT_IMAGEMEMXFER = $0103;
  DAT_IMAGENATIVEXFER = $0104;
  DAT_PALETTE8 = $010A;
  DAT_ENTRYPOINT = $0403;

  MSG_NULL = $0000;
  MSG_GET = $0001;
  MSG_GETCURRENT = $0002;
  MSG_GETDEFAULT = $0003;
  MSG_GETFIRST = $0004;
  MSG_GETNEXT = $0005;
  MSG_SET = $0006;
  MSG_RESET = $0007;
  MSG_XFERREADY = $0101;
  MSG_CLOSEDSREQ = $0102;
  MSG_CLOSEDSOK = $0103;
  MSG_DEVICEEVENT = $0104;
  MSG_OPENDSM = $0301;
  MSG_CLOSEDSM = $0302;
  MSG_OPENDS = $0401;
  MSG_CLOSEDS = $0402;
  MSG_USERSELECT = $0403;
  MSG_DISABLEDS = $0501;
  MSG_ENABLEDS = $0502;
  MSG_PROCESSEVENT = $0601;
  MSG_ENDXFER = $0701;
  MSG_REGISTER_CALLBACK = $0902;

  TWRC_SUCCESS = 0;
  TWRC_FAILURE = 1;
  TWRC_CHECKSTATUS = 2;
  TWRC_CANCEL = 3;
  TWRC_DSEVENT = 4;
  TWRC_NOTDSEVENT = 5;
  TWRC_XFERDONE = 6;
  TWRC_ENDOFLIST = 7;
  TWRC_INFONOTSUPPORTED = 8;
  TWRC_DATANOTAVAILABLE = 9;
  TWRC_BUSY = 10;
  TWRC_SCANNERLOCKED = 11;

  TWCC_SUCCESS = 0;
  TWCC_BUMMER = 1;
  TWCC_LOWMEMORY = 2;
  TWCC_NODS = 3;
  TWCC_MAXCONNECTIONS = 4;
  TWCC_OPERATIONERROR = 5;
  TWCC_BADCAP = 6;
  TWCC_BADPROTOCOL = 9;
  TWCC_BADVALUE = 10;
  TWCC_SEQERROR = 11;
  TWCC_BADDEST = 12;
  TWCC_CAPUNSUPPORTED = 13;
  TWCC_CAPBADOPERATION = 14;
  TWCC_CAPSEQERROR = 15;
  TWCC_DENIED = 16;
  TWCC_PAPERJAM = 20;
  TWCC_PAPERDOUBLEFEED = 21;
  TWCC_CHECKDEVICEONLINE = 23;
  TWCC_INTERLOCK = 24;
  TWCC_DAMAGEDCORNER = 25;
  TWCC_FOCUSERROR = 26;
  TWCC_DOCTOOLIGHT = 27;
  TWCC_DOCTOODARK = 28;
  TWCC_NOMEDIA = 29;

  TWON_ARRAY = 3;
  TWON_ENUMERATION = 4;
  TWON_ONEVALUE = 5;
  TWON_RANGE = 6;
  TWON_DONTCARE16 = $FFFF;
  TWON_DONTCARE32 = $FFFFFFFF;

  TWTY_INT8 = $0000;
  TWTY_INT16 = $0001;
  TWTY_INT32 = $0002;
  TWTY_UINT8 = $0003;
  TWTY_UINT16 = $0004;
  TWTY_UINT32 = $0005;
  TWTY_BOOL = $0006;
  TWTY_FIX32 = $0007;
  TWTY_FRAME = $0008;

  CAP_XFERCOUNT = $0001;
  ICAP_COMPRESSION = $0100;
  ICAP_PIXELTYPE = $0101;
  ICAP_UNITS = $0102;
  ICAP_XFERMECH = $0103;
  CAP_FEEDERENABLED = $1002;
  CAP_FEEDERLOADED = $1003;
  CAP_AUTOFEED = $1007;
  CAP_INDICATORS = $100B;
  CAP_UICONTROLLABLE = $100E;
  CAP_DEVICEONLINE = $100F;
  ICAP_XRESOLUTION = $1118;
  ICAP_YRESOLUTION = $1119;
  ICAP_BITORDER = $111C;
  ICAP_PIXELFLAVOR = $111F;
  ICAP_PLANARCHUNKY = $1120;
  ICAP_BITDEPTH = $112B;

  TWSX_NATIVE = 0;
  TWSX_FILE = 1;
  TWSX_MEMORY = 2;
  TWPT_BW = 0;
  TWPT_GRAY = 1;
  TWPT_RGB = 2;
  TWPT_PALETTE = 3;
  TWPT_BGR = 12;
  TWUN_INCHES = 0;
  TWCP_NONE = 0;
  TWPC_CHUNKY = 0;
  TWPF_CHOCOLATE = 0;
  TWPF_VANILLA = 1;
  TWBO_LSBFIRST = 0;
  TWBO_MSBFIRST = 1;
  TWPA_RGB = 0;
  TWPA_GRAY = 1;
  TWMF_APPOWNS = $0001;
  TWMF_POINTER = $0008;
  TWLG_USA = 13;
  TWCY_USA = 1;

  TwainDefaultNoUiTimeoutMs = 120000;
  TwainMaxPages = 2000;

type
  TTwainSource = record
    Identity: TW_IDENTITY;
    Name: string;          (* ProductName *)
    Manufacturer: string;
    Family: string;
  end;
  TTwainSourceArray = array of TTwainSource;

  (* waits for window messages while a source is enabled *)
  TTwainPump = class
  public
    (* next message for this thread; False = stop waiting (the application
       is closing). Msg points to an OS message record (MSG on Windows). *)
    function WaitMessage(out Msg: Pointer): Boolean; virtual; abstract;
    (* a message the source did not want goes to the application *)
    procedure DispatchMessage(Msg: Pointer); virtual; abstract;
    function ElapsedMs: Cardinal; virtual; abstract;
  end;

  TTwainSession = class;
  TTwainProgress = procedure(Sender: TTwainSession; PagesDone: Integer) of object;
  TTwainWake = procedure of object;

  TTwainSession = class
  private
    FEntry: TDSMEntryProc;
    FMem: TTwainMemFuncs;
    FFallbackMem: TTwainMemFuncs;
    FApp: TW_IDENTITY;
    FSource: TW_IDENTITY;
    FState: Integer;
    FParent: Pointer;
    FDsm2: Boolean;
    FCallbackOn: Boolean;
    FPending: Integer;            (* MSG_XFERREADY / MSG_CLOSEDSREQ / MSG_CLOSEDSOK / 0 *)
    FXferMech: Integer;
    FLastRC: Integer;
    FLastCC: Integer;
    FShowUI: Boolean;
    FOnProgress: TTwainProgress;
    FOnWake: TTwainWake;
    FLog: TStrings;
    FWarnings: string;
    function Call(Dest: pTW_IDENTITY; DG: TW_UINT32; DAT, MSG: TW_UINT16; Data: TW_MEMREF): Integer;
    function SourceCall(DG: TW_UINT32; DAT, MSG: TW_UINT16; Data: TW_MEMREF): Integer;
    function StatusCode(Dest: pTW_IDENTITY): Integer;
    procedure RaiseFailure(const What: string; Dest: pTW_IDENTITY; RC: Integer);
    function SetCapOne(Cap, ItemType: Word; Value: Cardinal): Boolean;
    procedure Warn(const S: string);
    function TransferNative(out R: TRaster; out DpiX, DpiY: Integer; out Msg: string): Integer;
    function TransferMemory(out R: TRaster; out DpiX, DpiY: Integer; out Msg: string): Integer;
    function ReadLayout(const Info: TW_IMAGEINFO; out L: TRawLayout; out Msg: string): Boolean;
    function EndXfer(out Count: Integer): Boolean;
    procedure ResetXfers;
  public
    constructor Create(AEntry: TDSMEntryProc; const AFallbackMem: TTwainMemFuncs);
    destructor Destroy; override;
    (* state 2 -> 3. Parent is the HWND on Windows. *)
    procedure OpenDSM(AParent: Pointer);
    procedure CloseDSM;
    function Sources: TTwainSourceArray;
    function DefaultSource(out Src: TTwainSource): Boolean;
    (* the DSM's own source chooser; False when cancelled *)
    function UserSelect(out Src: TTwainSource): Boolean;
    (* finds a source by product name (case-insensitive) *)
    function FindSource(const AName: string; out Src: TTwainSource): Boolean;
    (* state 3 -> 4 *)
    procedure OpenSource(const Src: TTwainSource);
    procedure CloseSource;
    (* capabilities, state 4 *)
    function SetCapUInt16(Cap: Word; Value: Word): Boolean;
    function SetCapInt16(Cap: Word; Value: SmallInt): Boolean;
    function SetCapBool(Cap: Word; Value: Boolean): Boolean;
    function SetCapFix32(Cap: Word; Value: Double): Boolean;
    (* current value of a capability (ONEVALUE, ENUMERATION or RANGE) *)
    function GetCapCurrent(Cap: Word; out Value: Cardinal): Boolean;
    function SetFrame(L, T, R, B: Double): Boolean;
    (* applies the transfer mechanism and, when ApplyImageParams, the
       resolution, colour mode, area and feeder of S *)
    procedure Negotiate(const S: TAcquireSettings; ApplyImageParams: Boolean);
    (* registers the TWAIN 2 callback when the DSM and source support it *)
    procedure RegisterCallback;
    (* state 4 -> 5 *)
    procedure Enable(ShowUI, ModalUI: Boolean);
    procedure Disable;
    (* offers a window message to the source in state 5..7; True when the
       source consumed it *)
    function ProcessEvent(Msg: Pointer): Boolean;
    (* sets the pending message (from ProcessEvent or the callback) *)
    procedure Notify(Msg: Word);
    (* transfers every pending image, state 6 -> 5 *)
    function TransferAll(Pages: TAcquiredPages; out Msg: string): TAcquireOutcome;
    (* back to state 2 from anywhere, ignoring errors *)
    procedure Shutdown;
    property State: Integer read FState;
    property Pending: Integer read FPending write FPending;
    property XferMech: Integer read FXferMech;
    property LastRC: Integer read FLastRC;
    property LastConditionCode: Integer read FLastCC;
    property Dsm2: Boolean read FDsm2;
    property CallbackRegistered: Boolean read FCallbackOn;
    property SourceIdentity: TW_IDENTITY read FSource;
    property AppIdentity: TW_IDENTITY read FApp;
    property OnProgress: TTwainProgress read FOnProgress write FOnProgress;
    (* called (maybe from another thread) when the callback set Pending *)
    property OnWake: TTwainWake read FOnWake write FOnWake;
    (* optional: every DSM call is appended as 'DG/DAT/MSG=RC' *)
    property Log: TStrings read FLog write FLog;
    (* capability settings the source refused (informational) *)
    property Warnings: string read FWarnings;
  end;

(* Whole acquisition: open DSM, choose the source (S.DeviceId = product
   name, '' = default), open, negotiate, enable with or without the
   source's UI, pump messages until the transfer or a close request, then
   shut everything down. Pages receives the images. Msg is a sentence for
   the user when the result is not aoDone (or warnings when it is).
   Raises EAcquireError for "no source", "busy" and setup failures. *)
function TwainAcquire(Session: TTwainSession; Pump: TTwainPump; const S: TAcquireSettings;
  ShowUI: Boolean; Parent: Pointer; Pages: TAcquiredPages; out Msg: string;
  NoUiTimeoutMs: Cardinal = TwainDefaultNoUiTimeoutMs): TAcquireOutcome;

(* lists the sources (opens and closes the DSM) *)
function TwainListSources(Session: TTwainSession; Parent: Pointer): TTwainSourceArray;

function TwainConditionText(CC: Integer): string;
function Fix32ToFloat(const F: TW_FIX32): Double;
function FloatToFix32(V: Double): TW_FIX32;
function Fix32ToCard(const F: TW_FIX32): Cardinal;
function CardToFix32(V: Cardinal): TW_FIX32;
function TwStr(const S: TW_STR32): string;
procedure SetTwStr(var D: TW_STR32; const S: string);

implementation

var
  GCallbackSession: TTwainSession = nil;

{ ---------- helpers ---------- }

function Fix32ToFloat(const F: TW_FIX32): Double;
begin
  Result := F.Whole + F.Frac / 65536.0;
end;

function FloatToFix32(V: Double): TW_FIX32;
var
  X: Int64;
begin
  X := Round(V * 65536.0);
  X := EnsureRange(X, -2147483647, 2147483647);
  Result.Whole := SmallInt(X shr 16);
  Result.Frac := Word(X and $FFFF);
end;

function Fix32ToCard(const F: TW_FIX32): Cardinal;
begin
  Result := Cardinal(Word(F.Whole)) or (Cardinal(F.Frac) shl 16);
end;

function CardToFix32(V: Cardinal): TW_FIX32;
begin
  Result.Whole := SmallInt(Word(V and $FFFF));
  Result.Frac := Word(V shr 16);
end;

function TwStr(const S: TW_STR32): string;
var
  I: Integer;
  A: AnsiString;
begin
  A := '';
  for I := 0 to High(S) do
  begin
    if S[I] = #0 then Break;
    A := A + S[I];
  end;
  Result := string(A);
end;

procedure SetTwStr(var D: TW_STR32; const S: string);
var
  A: AnsiString;
  I: Integer;
begin
  FillChar(D, SizeOf(D), 0);
  A := AnsiString(S);
  for I := 1 to Min(Length(A), High(D)) do D[I - 1] := A[I];
end;

function TwainConditionText(CC: Integer): string;
begin
  case CC of
    TWCC_SUCCESS: Result := 'no further details';
    TWCC_BUMMER: Result := 'the scanner driver reported a general failure';
    TWCC_LOWMEMORY: Result := 'there is not enough memory';
    TWCC_NODS: Result := 'the scanner driver could not be found';
    TWCC_MAXCONNECTIONS: Result := 'the scanner is in use by another program';
    TWCC_OPERATIONERROR: Result := 'the scanner driver reported an operation error';
    TWCC_BADCAP, TWCC_CAPUNSUPPORTED: Result := 'the scanner does not support a requested setting';
    TWCC_BADPROTOCOL: Result := 'the scanner driver does not support this request';
    TWCC_BADVALUE: Result := 'a setting is out of range for this scanner';
    TWCC_SEQERROR: Result := 'the scanner driver received a request out of order';
    TWCC_BADDEST: Result := 'the scanner driver is not open';
    TWCC_CAPBADOPERATION, TWCC_CAPSEQERROR: Result := 'a setting cannot be changed now';
    TWCC_DENIED: Result := 'access was denied';
    TWCC_PAPERJAM: Result := 'the paper is jammed';
    TWCC_PAPERDOUBLEFEED: Result := 'two sheets were fed at once';
    TWCC_CHECKDEVICEONLINE: Result := 'the scanner is switched off or not connected';
    TWCC_INTERLOCK: Result := 'a cover or door of the scanner is open';
    TWCC_DAMAGEDCORNER: Result := 'a page has a damaged corner';
    TWCC_FOCUSERROR: Result := 'the camera could not focus';
    TWCC_DOCTOOLIGHT: Result := 'the document is too light';
    TWCC_DOCTOODARK: Result := 'the document is too dark';
    TWCC_NOMEDIA: Result := 'there is no paper in the feeder';
  else
    Result := Format('condition code %d', [CC]);
  end;
end;

function TwainCallbackProc(pOrigin, pDest: pTW_IDENTITY; DG: TW_UINT32; DAT: TW_UINT16;
  MSG: TW_UINT16; pData: TW_MEMREF): TW_UINT16; stdcall;
begin
  if GCallbackSession <> nil then GCallbackSession.Notify(MSG);
  Result := TWRC_SUCCESS;
end;

function ItemSize(ItemType: Integer): Integer;
begin
  case ItemType of
    TWTY_INT8, TWTY_UINT8: Result := 1;
    TWTY_INT16, TWTY_UINT16, TWTY_BOOL: Result := 2;
    TWTY_INT32, TWTY_UINT32, TWTY_FIX32: Result := 4;
    TWTY_FRAME: Result := 16;
  else
    Result := 0;
  end;
end;

function ReadItem(P: PByte; ItemType: Integer): Cardinal;
begin
  case ItemSize(ItemType) of
    1: Result := P^;
    2: Result := PWord(P)^;
    4: Result := PCardinal(P)^;
  else
    Result := 0;
  end;
end;

{ ---------- TTwainSession ---------- }

constructor TTwainSession.Create(AEntry: TDSMEntryProc; const AFallbackMem: TTwainMemFuncs);
begin
  inherited Create;
  FEntry := AEntry;
  FFallbackMem := AFallbackMem;
  FMem := AFallbackMem;
  FState := 2;
  FXferMech := TWSX_NATIVE;
  FillChar(FApp, SizeOf(FApp), 0);
  FApp.Version.MajorNum := 1;
  FApp.Version.MinorNum := 0;
  FApp.Version.Language := TWLG_USA;
  FApp.Version.Country := TWCY_USA;
  SetTwStr(FApp.Version.Info, 'FMXPaint');
  FApp.ProtocolMajor := 2;
  FApp.ProtocolMinor := 4;
  FApp.SupportedGroups := DG_CONTROL or DG_IMAGE or DF_APP2;
  SetTwStr(FApp.Manufacturer, 'FMXPaint');
  SetTwStr(FApp.ProductFamily, 'Image editor');
  SetTwStr(FApp.ProductName, 'FMXPaint');
end;

destructor TTwainSession.Destroy;
begin
  Shutdown;
  if GCallbackSession = Self then GCallbackSession := nil;
  inherited;
end;

function TTwainSession.Call(Dest: pTW_IDENTITY; DG: TW_UINT32; DAT, MSG: TW_UINT16;
  Data: TW_MEMREF): Integer;
begin
  Result := FEntry(@FApp, Dest, DG, DAT, MSG, Data);
  FLastRC := Result;
  if FLog <> nil then
    FLog.Add(Format('%d/%x/%x=%d', [DG, DAT, MSG, Result]));
end;

function TTwainSession.SourceCall(DG: TW_UINT32; DAT, MSG: TW_UINT16; Data: TW_MEMREF): Integer;
begin
  Result := Call(@FSource, DG, DAT, MSG, Data);
end;

function TTwainSession.StatusCode(Dest: pTW_IDENTITY): Integer;
var
  St: TW_STATUS;
  RC: Integer;
begin
  St.ConditionCode := TWCC_BUMMER;
  St.Data := 0;
  RC := FEntry(@FApp, Dest, DG_CONTROL, DAT_STATUS, MSG_GET, @St);
  if RC = TWRC_SUCCESS then Result := St.ConditionCode else Result := TWCC_BUMMER;
  FLastCC := Result;
end;

procedure TTwainSession.RaiseFailure(const What: string; Dest: pTW_IDENTITY; RC: Integer);
var
  CC: Integer;
  Kind: TAcquireErrorKind;
begin
  if RC = TWRC_CANCEL then
    raise EAcquireError.CreateKind(aeCancelled, 'Cancelled.');
  if (RC = TWRC_BUSY) or (RC = TWRC_SCANNERLOCKED) then
  begin
    FLastCC := TWCC_MAXCONNECTIONS;
    raise EAcquireError.CreateKind(aeBusy, What + ': the scanner is busy or locked. ' +
      'Close other scanning programs and try again.', TWCC_MAXCONNECTIONS);
  end;
  CC := StatusCode(Dest);
  Kind := aeFailed;
  if CC = TWCC_MAXCONNECTIONS then Kind := aeBusy
  else if (CC = TWCC_NODS) or (CC = TWCC_CHECKDEVICEONLINE) then Kind := aeNoDevice;
  raise EAcquireError.CreateKind(Kind, What + ': ' + TwainConditionText(CC) + '.', CC);
end;

procedure TTwainSession.Warn(const S: string);
begin
  if FWarnings <> '' then FWarnings := FWarnings + ' ';
  FWarnings := FWarnings + S;
end;

procedure TTwainSession.OpenDSM(AParent: Pointer);
var
  RC: Integer;
  EP: TW_ENTRYPOINT;
begin
  if FState >= 3 then Exit;
  FParent := AParent;
  RC := Call(nil, DG_CONTROL, DAT_PARENT, MSG_OPENDSM, @FParent);
  if RC <> TWRC_SUCCESS then
    raise EAcquireError.CreateKind(aeNotAvailable,
      'The TWAIN source manager could not be opened.', TWCC_BUMMER);
  FState := 3;
  FDsm2 := (FApp.SupportedGroups and DF_DSM2) <> 0;
  FMem := FFallbackMem;
  if FDsm2 then
  begin
    FillChar(EP, SizeOf(EP), 0);
    EP.Size := SizeOf(EP);
    if (Call(nil, DG_CONTROL, DAT_ENTRYPOINT, MSG_GET, @EP) = TWRC_SUCCESS) and
      (EP.DSM_MemAllocate <> nil) and (EP.DSM_MemFree <> nil) and
      (EP.DSM_MemLock <> nil) and (EP.DSM_MemUnlock <> nil) then
    begin
      FMem.Alloc := TDSMMemAllocate(EP.DSM_MemAllocate);
      FMem.Free := TDSMMemFree(EP.DSM_MemFree);
      FMem.Lock := TDSMMemLock(EP.DSM_MemLock);
      FMem.Unlock := TDSMMemUnlock(EP.DSM_MemUnlock);
    end;
  end;
  if not Assigned(FMem.Alloc) or not Assigned(FMem.Free) or not Assigned(FMem.Lock) or
    not Assigned(FMem.Unlock) then
  begin
    CloseDSM;
    raise EAcquireError.CreateKind(aeNotAvailable,
      'The TWAIN source manager gave no memory functions.');
  end;
end;

procedure TTwainSession.CloseDSM;
begin
  if FState <> 3 then Exit;
  Call(nil, DG_CONTROL, DAT_PARENT, MSG_CLOSEDSM, @FParent);
  FState := 2;
end;

function MakeSource(const Id: TW_IDENTITY): TTwainSource;
begin
  Result.Identity := Id;
  Result.Name := TwStr(Id.ProductName);
  Result.Manufacturer := TwStr(Id.Manufacturer);
  Result.Family := TwStr(Id.ProductFamily);
end;

function TTwainSession.Sources: TTwainSourceArray;
var
  Id: TW_IDENTITY;
  RC, N: Integer;
begin
  Result := nil;
  if FState < 3 then Exit;
  N := 0;
  FillChar(Id, SizeOf(Id), 0);
  RC := Call(nil, DG_CONTROL, DAT_IDENTITY, MSG_GETFIRST, @Id);
  while (RC = TWRC_SUCCESS) and (N < 256) do
  begin
    SetLength(Result, N + 1);
    Result[N] := MakeSource(Id);
    Inc(N);
    FillChar(Id, SizeOf(Id), 0);
    RC := Call(nil, DG_CONTROL, DAT_IDENTITY, MSG_GETNEXT, @Id);
  end;
end;

function TTwainSession.DefaultSource(out Src: TTwainSource): Boolean;
var
  Id: TW_IDENTITY;
begin
  FillChar(Id, SizeOf(Id), 0);
  Result := (FState >= 3) and
    (Call(nil, DG_CONTROL, DAT_IDENTITY, MSG_GETDEFAULT, @Id) = TWRC_SUCCESS) and
    (TwStr(Id.ProductName) <> '');
  if Result then Src := MakeSource(Id);
end;

function TTwainSession.UserSelect(out Src: TTwainSource): Boolean;
var
  Id: TW_IDENTITY;
  RC: Integer;
begin
  Result := False;
  if FState < 3 then Exit;
  FillChar(Id, SizeOf(Id), 0);
  RC := Call(nil, DG_CONTROL, DAT_IDENTITY, MSG_USERSELECT, @Id);
  if RC = TWRC_SUCCESS then
  begin
    Src := MakeSource(Id);
    Result := True;
  end
  else if RC <> TWRC_CANCEL then
    RaiseFailure('Selecting a TWAIN source failed', nil, RC);
end;

function TTwainSession.FindSource(const AName: string; out Src: TTwainSource): Boolean;
var
  L: TTwainSourceArray;
  I: Integer;
begin
  Result := False;
  L := Sources;
  for I := 0 to High(L) do
    if SameText(L[I].Name, AName) then
    begin
      Src := L[I];
      Exit(True);
    end;
end;

procedure TTwainSession.OpenSource(const Src: TTwainSource);
var
  RC: Integer;
begin
  if FState <> 3 then
    raise EAcquireError.CreateKind(aeFailed, 'The TWAIN source manager is not open.');
  FSource := Src.Identity;
  RC := Call(nil, DG_CONTROL, DAT_IDENTITY, MSG_OPENDS, @FSource);
  if RC <> TWRC_SUCCESS then
    RaiseFailure('The scanner "' + Src.Name + '" could not be opened', nil, RC);
  FState := 4;
end;

procedure TTwainSession.CloseSource;
begin
  if FState <> 4 then Exit;
  if GCallbackSession = Self then GCallbackSession := nil;
  FCallbackOn := False;
  Call(nil, DG_CONTROL, DAT_IDENTITY, MSG_CLOSEDS, @FSource);
  FState := 3;
end;

function TTwainSession.SetCapOne(Cap, ItemType: Word; Value: Cardinal): Boolean;
var
  C: TW_CAPABILITY;
  H: TW_HANDLE;
  P: pTW_ONEVALUE;
begin
  Result := False;
  if FState <> 4 then Exit;
  H := FMem.Alloc(SizeOf(TW_ONEVALUE));
  if H = nil then Exit;
  try
    P := pTW_ONEVALUE(FMem.Lock(H));
    if P = nil then Exit;
    P^.ItemType := ItemType;
    P^.Item := Value;
    FMem.Unlock(H);
    C.Cap := Cap;
    C.ConType := TWON_ONEVALUE;
    C.hContainer := H;
    Result := SourceCall(DG_CONTROL, DAT_CAPABILITY, MSG_SET, @C) in [TWRC_SUCCESS, TWRC_CHECKSTATUS];
    if not Result then StatusCode(@FSource);
  finally
    FMem.Free(H);
  end;
end;

function TTwainSession.SetCapUInt16(Cap: Word; Value: Word): Boolean;
begin
  Result := SetCapOne(Cap, TWTY_UINT16, Value);
end;

function TTwainSession.SetCapInt16(Cap: Word; Value: SmallInt): Boolean;
begin
  Result := SetCapOne(Cap, TWTY_INT16, Cardinal(Word(Value)));
end;

function TTwainSession.SetCapBool(Cap: Word; Value: Boolean): Boolean;
begin
  Result := SetCapOne(Cap, TWTY_BOOL, Ord(Value));
end;

function TTwainSession.SetCapFix32(Cap: Word; Value: Double): Boolean;
begin
  Result := SetCapOne(Cap, TWTY_FIX32, Fix32ToCard(FloatToFix32(Value)));
end;

function TTwainSession.GetCapCurrent(Cap: Word; out Value: Cardinal): Boolean;
var
  C: TW_CAPABILITY;
  P, Q: PByte;
  E: pTW_ENUMERATION;
  Sz: Integer;
begin
  Result := False;
  Value := 0;
  if FState < 4 then Exit;
  C.Cap := Cap;
  C.ConType := TWON_DONTCARE16;
  C.hContainer := nil;
  if SourceCall(DG_CONTROL, DAT_CAPABILITY, MSG_GETCURRENT, @C) <> TWRC_SUCCESS then
  begin
    StatusCode(@FSource);
    Exit;
  end;
  if C.hContainer = nil then Exit;
  try
    P := PByte(FMem.Lock(C.hContainer));
    if P = nil then Exit;
    try
      case C.ConType of
        TWON_ONEVALUE:
          begin
            Value := pTW_ONEVALUE(P)^.Item;
            case ItemSize(pTW_ONEVALUE(P)^.ItemType) of
              1: Value := Value and $FF;
              2: Value := Value and $FFFF;
            end;
            Result := True;
          end;
        TWON_ENUMERATION:
          begin
            E := pTW_ENUMERATION(P);
            Sz := ItemSize(E^.ItemType);
            if (Sz > 0) and (E^.CurrentIndex < E^.NumItems) and (E^.NumItems < 65536) then
            begin
              Q := PByte(@E^.ItemList[0]);
              Inc(Q, NativeInt(E^.CurrentIndex) * Sz);
              Value := ReadItem(Q, E^.ItemType);
              Result := True;
            end;
          end;
        TWON_RANGE:
          begin
            Value := pTW_RANGE(P)^.CurrentValue;
            Result := True;
          end;
      end;
    finally
      FMem.Unlock(C.hContainer);
    end;
  finally
    FMem.Free(C.hContainer);
  end;
end;

function TTwainSession.SetFrame(L, T, R, B: Double): Boolean;
var
  Lay: TW_IMAGELAYOUT;
begin
  Result := False;
  if FState <> 4 then Exit;
  FillChar(Lay, SizeOf(Lay), 0);
  if SourceCall(DG_IMAGE, DAT_IMAGELAYOUT, MSG_GET, @Lay) <> TWRC_SUCCESS then
    FillChar(Lay, SizeOf(Lay), 0);
  Lay.Frame.Left := FloatToFix32(L);
  Lay.Frame.Top := FloatToFix32(T);
  Lay.Frame.Right := FloatToFix32(R);
  Lay.Frame.Bottom := FloatToFix32(B);
  Result := SourceCall(DG_IMAGE, DAT_IMAGELAYOUT, MSG_SET, @Lay) in [TWRC_SUCCESS, TWRC_CHECKSTATUS];
  if not Result then StatusCode(@FSource);
end;

procedure TTwainSession.Negotiate(const S: TAcquireSettings; ApplyImageParams: Boolean);
var
  PT: Word;
  V: Cardinal;
begin
  if FState <> 4 then
    raise EAcquireError.CreateKind(aeFailed, 'The scanner is not open.');
  FWarnings := '';
  (* transfer mechanism: native first unless memory was asked for *)
  FXferMech := -1;
  if S.Xfer = axMemory then
  begin
    if SetCapUInt16(ICAP_XFERMECH, TWSX_MEMORY) then FXferMech := TWSX_MEMORY
    else if SetCapUInt16(ICAP_XFERMECH, TWSX_NATIVE) then FXferMech := TWSX_NATIVE;
  end
  else if S.Xfer = axNative then
  begin
    if SetCapUInt16(ICAP_XFERMECH, TWSX_NATIVE) then FXferMech := TWSX_NATIVE
    else if SetCapUInt16(ICAP_XFERMECH, TWSX_MEMORY) then FXferMech := TWSX_MEMORY;
  end
  else
  begin
    if SetCapUInt16(ICAP_XFERMECH, TWSX_NATIVE) then FXferMech := TWSX_NATIVE
    else if SetCapUInt16(ICAP_XFERMECH, TWSX_MEMORY) then FXferMech := TWSX_MEMORY;
  end;
  if FXferMech < 0 then
  begin
    (* some sources refuse MSG_SET but report what they use *)
    if GetCapCurrent(ICAP_XFERMECH, V) and ((V = TWSX_NATIVE) or (V = TWSX_MEMORY)) then
      FXferMech := Integer(V)
    else
      FXferMech := TWSX_NATIVE;  (* native is mandatory for every source *)
  end;
  if FXferMech = TWSX_MEMORY then
  begin
    SetCapUInt16(ICAP_COMPRESSION, TWCP_NONE);
    SetCapUInt16(ICAP_PLANARCHUNKY, TWPC_CHUNKY);
  end;
  (* all pages: the user or the feeder decides how many *)
  if not SetCapInt16(CAP_XFERCOUNT, -1) then Warn('The scanner limits the number of pages.');

  if not ApplyImageParams then Exit;
  SetCapUInt16(ICAP_UNITS, TWUN_INCHES);
  case S.Color of
    acGray: PT := TWPT_GRAY;
    acBW: PT := TWPT_BW;
  else
    PT := TWPT_RGB;
  end;
  if not SetCapUInt16(ICAP_PIXELTYPE, PT) then Warn('The colour mode was not accepted.');
  if PT = TWPT_GRAY then SetCapUInt16(ICAP_BITDEPTH, 8)
  else if PT = TWPT_RGB then SetCapUInt16(ICAP_BITDEPTH, 8);
  if not SetCapFix32(ICAP_XRESOLUTION, S.DPI) then Warn('The resolution was not accepted.');
  SetCapFix32(ICAP_YRESOLUTION, S.DPI);
  if (S.AreaWidth > 0) and (S.AreaHeight > 0) then
    if not SetFrame(S.AreaLeft, S.AreaTop, S.AreaLeft + S.AreaWidth, S.AreaTop + S.AreaHeight) then
      Warn('The scan area was not accepted.');
  if S.UseFeeder then
  begin
    if not SetCapBool(CAP_FEEDERENABLED, True) then
      raise EAcquireError.CreateKind(aeFailed, 'This scanner has no document feeder.');
    SetCapBool(CAP_AUTOFEED, True);
    if GetCapCurrent(CAP_FEEDERLOADED, V) and (V = 0) then
      raise EAcquireError.CreateKind(aeFailed,
        'The document feeder is empty. Load the pages and try again.', TWCC_NOMEDIA);
  end
  else
    SetCapBool(CAP_FEEDERENABLED, False);
  SetCapBool(CAP_INDICATORS, True);
end;

procedure TTwainSession.RegisterCallback;
var
  CB: TW_CALLBACK;
begin
  FCallbackOn := False;
  if (FState <> 4) or not FDsm2 or ((FSource.SupportedGroups and DF_DS2) = 0) then Exit;
  FillChar(CB, SizeOf(CB), 0);
  CB.CallBackProc := @TwainCallbackProc;
  CB.RefCon := 0;
  GCallbackSession := Self;
  if SourceCall(DG_CONTROL, DAT_CALLBACK, MSG_REGISTER_CALLBACK, @CB) = TWRC_SUCCESS then
    FCallbackOn := True
  else
    GCallbackSession := nil;
end;

procedure TTwainSession.Enable(ShowUI, ModalUI: Boolean);
var
  UI: TW_USERINTERFACE;
  RC: Integer;
begin
  if FState <> 4 then
    raise EAcquireError.CreateKind(aeFailed, 'The scanner is not open.');
  FPending := 0;
  FShowUI := ShowUI;
  UI.ShowUI := Ord(ShowUI);
  UI.ModalUI := Ord(ModalUI);
  UI.hParent := FParent;
  RC := SourceCall(DG_CONTROL, DAT_USERINTERFACE, MSG_ENABLEDS, @UI);
  if (RC <> TWRC_SUCCESS) and (RC <> TWRC_CHECKSTATUS) then
    RaiseFailure('The scanner could not be started', @FSource, RC);
  if (RC = TWRC_CHECKSTATUS) and not ShowUI then
    FShowUI := True;  (* the source cannot scan without its own window *)
  FState := 5;
end;

procedure TTwainSession.Disable;
var
  UI: TW_USERINTERFACE;
begin
  if FState <> 5 then Exit;
  UI.ShowUI := Ord(FShowUI);
  UI.ModalUI := 0;
  UI.hParent := FParent;
  SourceCall(DG_CONTROL, DAT_USERINTERFACE, MSG_DISABLEDS, @UI);
  FState := 4;
end;

function TTwainSession.ProcessEvent(Msg: Pointer): Boolean;
var
  E: TW_EVENT;
  RC: Integer;
begin
  Result := False;
  if FState < 5 then Exit;
  E.pEvent := Msg;
  E.TWMessage := MSG_NULL;
  RC := FEntry(@FApp, @FSource, DG_CONTROL, DAT_EVENT, MSG_PROCESSEVENT, @E);
  Result := RC = TWRC_DSEVENT;
  if E.TWMessage <> MSG_NULL then Notify(E.TWMessage);
end;

procedure TTwainSession.Notify(Msg: Word);
begin
  if (Msg = MSG_XFERREADY) or (Msg = MSG_CLOSEDSREQ) or (Msg = MSG_CLOSEDSOK) then
  begin
    (* a close request never hides a transfer that is already waiting *)
    if not ((FPending = MSG_XFERREADY) and (Msg <> MSG_XFERREADY)) then FPending := Msg;
    if Assigned(FOnWake) then FOnWake;
  end;
end;

function TTwainSession.EndXfer(out Count: Integer): Boolean;
var
  PX: TW_PENDINGXFERS;
begin
  PX.Count := 0;
  PX.EOJ := 0;
  Result := SourceCall(DG_CONTROL, DAT_PENDINGXFERS, MSG_ENDXFER, @PX) = TWRC_SUCCESS;
  if Result then
  begin
    if PX.Count = $FFFF then Count := -1 else Count := PX.Count;
  end
  else
    Count := 0;
  if Result and (Count <> 0) then FState := 6 else FState := 5;
end;

procedure TTwainSession.ResetXfers;
var
  PX: TW_PENDINGXFERS;
begin
  PX.Count := 0;
  PX.EOJ := 0;
  SourceCall(DG_CONTROL, DAT_PENDINGXFERS, MSG_RESET, @PX);
  FState := 5;
end;

function TTwainSession.ReadLayout(const Info: TW_IMAGEINFO; out L: TRawLayout; out Msg: string): Boolean;
var
  Bits, I: Integer;
  V: Cardinal;
  Pal: TW_PALETTE8;
begin
  Result := False;
  Msg := '';
  if Info.Planar <> 0 then
  begin
    Msg := 'The scanner sent planar data, which is not supported.';
    Exit;
  end;
  if Info.Compression <> TWCP_NONE then
  begin
    Msg := 'The scanner sent compressed buffers, which are not supported.';
    Exit;
  end;
  Bits := Info.BitsPerSample[0];
  if Bits <= 0 then
  begin
    if Info.SamplesPerPixel > 0 then Bits := Info.BitsPerPixel div Info.SamplesPerPixel
    else Bits := Info.BitsPerPixel;
  end;
  case Info.PixelType of
    TWPT_BW:
      begin
        DefaultRawLayout(L, rpBW, 1);
        Bits := 1;
      end;
    TWPT_GRAY: DefaultRawLayout(L, rpGray, Bits);
    TWPT_RGB: DefaultRawLayout(L, rpRGB, Bits);
    TWPT_BGR: DefaultRawLayout(L, rpBGR, Bits);
    TWPT_PALETTE: DefaultRawLayout(L, rpPalette, Bits);
  else
    Msg := Format('The scanner''s colour mode (pixel type %d) is not supported. ' +
      'Choose colour, grey or black and white.', [Info.PixelType]);
    Exit;
  end;
  if not (Bits in [1, 2, 4, 8, 16]) or ((L.Kind in [rpRGB, rpBGR]) and (Bits < 8)) then
  begin
    Msg := Format('%d bits per sample are not supported.', [Bits]);
    Exit;
  end;
  L.BitsPerSample := Bits;
  if GetCapCurrent(ICAP_PIXELFLAVOR, V) then L.Vanilla := V = TWPF_VANILLA;
  if GetCapCurrent(ICAP_BITORDER, V) then L.LsbFirst := V = TWBO_LSBFIRST;
  if L.Kind = rpPalette then
  begin
    L.Vanilla := False;
    FillChar(Pal, SizeOf(Pal), 0);
    if SourceCall(DG_IMAGE, DAT_PALETTE8, MSG_GET, @Pal) <> TWRC_SUCCESS then
    begin
      StatusCode(@FSource);
      Msg := 'The scanner did not send its colour palette.';
      Exit;
    end;
    L.PaletteCount := Min(256, Integer(Pal.NumColors));
    for I := 0 to L.PaletteCount - 1 do
      if Pal.PaletteType = TWPA_GRAY then
        L.Palette[I] := MakePixel(Pal.Colors[I].Channel1, Pal.Colors[I].Channel1, Pal.Colors[I].Channel1)
      else
        L.Palette[I] := MakePixel(Pal.Colors[I].Channel1, Pal.Colors[I].Channel2, Pal.Colors[I].Channel3);
  end;
  Result := True;
end;

(* returns TWRC_XFERDONE (R set), TWRC_CANCEL or TWRC_FAILURE (Msg set) *)
function TTwainSession.TransferNative(out R: TRaster; out DpiX, DpiY: Integer; out Msg: string): Integer;
var
  H: TW_HANDLE;
  P: Pointer;
begin
  R := nil;
  Msg := '';
  DpiX := 0;
  DpiY := 0;
  H := nil;
  Result := SourceCall(DG_IMAGE, DAT_IMAGENATIVEXFER, MSG_GET, @H);
  case Result of
    TWRC_XFERDONE:
      begin
        FState := 7;
        if H = nil then
        begin
          Msg := 'The scanner sent no image.';
          Exit(TWRC_FAILURE);
        end;
        try
          P := FMem.Lock(H);
          if P = nil then
          begin
            Msg := 'The scanned image could not be read (locking failed).';
            Result := TWRC_FAILURE;
          end
          else
            try
              try
                R := DibToRaster(PByte(P), -1, DpiX, DpiY);
              except
                on E: EDibError do
                begin
                  Msg := 'The scanned image could not be read: ' + E.Message;
                  Result := TWRC_FAILURE;
                end;
                on E: EOutOfMemory do
                begin
                  Msg := 'There is not enough memory for the scanned image.';
                  Result := TWRC_FAILURE;
                end;
              end;
            finally
              FMem.Unlock(H);
            end;
        finally
          FMem.Free(H);
        end;
      end;
    TWRC_CANCEL:
      begin
        FState := 7;
        if H <> nil then FMem.Free(H);
      end;
  else
    (* failure: still state 6 *)
    Msg := 'The scan failed: ' + TwainConditionText(StatusCode(@FSource)) + '.';
    Result := TWRC_FAILURE;
  end;
end;

function TTwainSession.TransferMemory(out R: TRaster; out DpiX, DpiY: Integer; out Msg: string): Integer;
var
  Info: TW_IMAGEINFO;
  Setup: TW_SETUPMEMXFER;
  X: TW_IMAGEMEMXFER;
  Buf: Pointer;
  BufSize: Cardinal;
  L: TRawLayout;
  W: TRasterStripWriter;
  RC, Strips: Integer;
  Started: Boolean;
begin
  R := nil;
  Msg := '';
  DpiX := 0;
  DpiY := 0;
  FillChar(Info, SizeOf(Info), 0);
  if SourceCall(DG_IMAGE, DAT_IMAGEINFO, MSG_GET, @Info) <> TWRC_SUCCESS then
  begin
    Msg := 'The scanner did not describe the image: ' + TwainConditionText(StatusCode(@FSource)) + '.';
    Exit(TWRC_FAILURE);
  end;
  DpiX := Round(Fix32ToFloat(Info.XResolution));
  DpiY := Round(Fix32ToFloat(Info.YResolution));
  if not ReadLayout(Info, L, Msg) then Exit(TWRC_FAILURE);
  if (Info.ImageWidth <= 0) or (Info.ImageWidth > MaxDibSide) then
  begin
    Msg := Format('The scanner reported an invalid image width (%d).', [Info.ImageWidth]);
    Exit(TWRC_FAILURE);
  end;
  FillChar(Setup, SizeOf(Setup), 0);
  if SourceCall(DG_CONTROL, DAT_SETUPMEMXFER, MSG_GET, @Setup) <> TWRC_SUCCESS then
  begin
    StatusCode(@FSource);
    Setup.MinBufSize := 0;
    Setup.MaxBufSize := TWON_DONTCARE32;
    Setup.Preferred := TWON_DONTCARE32;
  end;
  BufSize := Setup.Preferred;
  if (BufSize = TWON_DONTCARE32) or (BufSize = 0) then BufSize := 256 * 1024;
  if (Setup.MinBufSize <> TWON_DONTCARE32) and (BufSize < Setup.MinBufSize) then BufSize := Setup.MinBufSize;
  if (Setup.MaxBufSize <> TWON_DONTCARE32) and (Setup.MaxBufSize > 0) and (BufSize > Setup.MaxBufSize) then
    BufSize := Setup.MaxBufSize;
  if BufSize > 64 * 1024 * 1024 then BufSize := 64 * 1024 * 1024;
  if BufSize < 64 then BufSize := 64;
  W := nil;
  Buf := nil;
  Started := False;
  try
    try
      W := TRasterStripWriter.Create(Info.ImageWidth, Info.ImageLength, L);
      GetMem(Buf, BufSize);
    except
      on E: Exception do
      begin
        if E is EDibError then Msg := E.Message
        else Msg := 'There is not enough memory for the scanned image.';
        Exit(TWRC_FAILURE);
      end;
    end;
    Strips := 0;
    repeat
      FillChar(X, SizeOf(X), $FF);
      X.Memory.Flags := TWMF_APPOWNS or TWMF_POINTER;
      X.Memory.Length := BufSize;
      X.Memory.TheMem := Buf;
      RC := SourceCall(DG_IMAGE, DAT_IMAGEMEMXFER, MSG_GET, @X);
      if (RC = TWRC_SUCCESS) or (RC = TWRC_XFERDONE) then
      begin
        Started := True;
        FState := 7;
        Inc(Strips);
        if X.Compression <> TWCP_NONE then
        begin
          Msg := 'The scanner sent compressed buffers, which are not supported.';
          Exit(TWRC_FAILURE);
        end;
        if (X.BytesWritten > BufSize) or (X.Rows > Cardinal(MaxDibSide)) or
          (X.Columns > Cardinal(MaxDibSide)) or (X.BytesPerRow > BufSize) or
          (X.XOffset > Cardinal(MaxDibSide)) or (X.YOffset > Cardinal(MaxDibSide)) then
        begin
          Msg := 'The scanner sent an invalid buffer.';
          Exit(TWRC_FAILURE);
        end;
        try
          W.PutStrip(PByte(Buf), X.BytesWritten, X.BytesPerRow, X.Columns, X.Rows,
            X.XOffset, X.YOffset);
        except
          on E: EDibError do
          begin
            Msg := 'The scanned image could not be read: ' + E.Message;
            Exit(TWRC_FAILURE);
          end;
        end;
        if Strips > 10000000 then
        begin
          Msg := 'The scanner sent too many buffers.';
          Exit(TWRC_FAILURE);
        end;
      end;
    until RC <> TWRC_SUCCESS;
    case RC of
      TWRC_XFERDONE:
        try
          R := W.Finish;
          Result := TWRC_XFERDONE;
        except
          on E: EDibError do
          begin
            Msg := 'The scanned image could not be read: ' + E.Message;
            Result := TWRC_FAILURE;
          end;
        end;
      TWRC_CANCEL:
        begin
          FState := 7;
          Result := TWRC_CANCEL;
        end;
    else
      Msg := 'The scan failed: ' + TwainConditionText(StatusCode(@FSource)) + '.';
      if not Started then FState := 6;
      Result := TWRC_FAILURE;
    end;
  finally
    if Buf <> nil then FreeMem(Buf);
    W.Free;
  end;
end;

function TTwainSession.TransferAll(Pages: TAcquiredPages; out Msg: string): TAcquireOutcome;
var
  R: TRaster;
  DpiX, DpiY, Count, RC, Done: Integer;
  Info: TW_IMAGEINFO;
  InfoDpi: Integer;
begin
  Msg := '';
  Result := aoDone;
  if FState = 5 then FState := 6;
  if FState <> 6 then
  begin
    Msg := 'No transfer is ready.';
    Exit(aoFailed);
  end;
  Done := 0;
  repeat
    InfoDpi := 0;
    if FXferMech = TWSX_NATIVE then
    begin
      FillChar(Info, SizeOf(Info), 0);
      if SourceCall(DG_IMAGE, DAT_IMAGEINFO, MSG_GET, @Info) = TWRC_SUCCESS then
        InfoDpi := Round(Fix32ToFloat(Info.XResolution));
      RC := TransferNative(R, DpiX, DpiY, Msg);
    end
    else
      RC := TransferMemory(R, DpiX, DpiY, Msg);
    if (RC = TWRC_XFERDONE) and (R <> nil) then
    begin
      if InfoDpi > 0 then DpiX := InfoDpi;
      Inc(Done);
      Pages.Add(R, DpiX, 'Page ' + IntToStr(Pages.Count + 1));
      if Assigned(FOnProgress) then FOnProgress(Self, Done);
      if not EndXfer(Count) then
      begin
        Msg := 'The scanner did not finish the transfer: ' +
          TwainConditionText(StatusCode(@FSource)) + '.';
        FState := 5;
        Exit(aoFailed);
      end;
      if (Count <> 0) and (Done >= TwainMaxPages) then
      begin
        ResetXfers;
        Msg := Format('Stopped after %d pages.', [Done]);
        Exit(aoDone);
      end;
    end
    else
    begin
      (* cancelled or failed: end this transfer and drop the rest *)
      if R <> nil then R.Free;
      if FState = 7 then
      begin
        if EndXfer(Count) and (Count <> 0) then ResetXfers;
      end
      else if FState = 6 then
        ResetXfers;
      FState := 5;
      if RC = TWRC_CANCEL then
      begin
        Msg := 'Scanning was cancelled.';
        Exit(aoCancelled);
      end;
      if Msg = '' then Msg := 'The scan failed.';
      Exit(aoFailed);
    end;
  until Count = 0;
end;

procedure TTwainSession.Shutdown;
var
  Count: Integer;
begin
  if FState = 7 then
  begin
    if not EndXfer(Count) then FState := 6;
  end;
  if FState = 6 then ResetXfers;
  if FState = 5 then Disable;
  if FState = 4 then CloseSource;
  if FState = 3 then CloseDSM;
  if FState > 2 then FState := 2;
  if GCallbackSession = Self then GCallbackSession := nil;
  FCallbackOn := False;
  FPending := 0;
end;

{ ---------- whole flows ---------- }

function TwainListSources(Session: TTwainSession; Parent: Pointer): TTwainSourceArray;
begin
  Session.OpenDSM(Parent);
  try
    Result := Session.Sources;
  finally
    Session.Shutdown;
  end;
end;

function TwainAcquire(Session: TTwainSession; Pump: TTwainPump; const S: TAcquireSettings;
  ShowUI: Boolean; Parent: Pointer; Pages: TAcquiredPages; out Msg: string;
  NoUiTimeoutMs: Cardinal): TAcquireOutcome;
var
  Src: TTwainSource;
  All: TTwainSourceArray;
  V: Cardinal;
  M: Pointer;
  UseUI: Boolean;
  Start: Cardinal;
  Note: string;
begin
  Msg := '';
  Note := '';
  Result := aoFailed;
  Session.OpenDSM(Parent);
  try
    if (S.Api = aaTwain) and (S.DeviceId <> '') then
    begin
      if not Session.FindSource(S.DeviceId, Src) then
        raise EAcquireError.CreateKind(aeNoDevice, 'The TWAIN scanner "' + S.DeviceId +
          '" was not found. Check that it is connected and its driver is installed, ' +
          'or choose another source with File > Acquire > Select Source.');
    end
    else if not Session.DefaultSource(Src) then
    begin
      All := Session.Sources;
      if Length(All) = 0 then
        raise EAcquireError.CreateKind(aeNoDevice,
          'No TWAIN scanner or camera driver is installed.');
      Src := All[0];
    end;
    Session.OpenSource(Src);

    UseUI := ShowUI;
    if not ShowUI then
      if Session.GetCapCurrent(CAP_UICONTROLLABLE, V) and (V = 0) then
      begin
        UseUI := True;
        Note := 'This scanner always shows its own window.';
      end;
    if Session.GetCapCurrent(CAP_DEVICEONLINE, V) and (V = 0) then
      raise EAcquireError.CreateKind(aeNoDevice, 'The scanner "' + Src.Name +
        '" is switched off or not connected.', TWCC_CHECKDEVICEONLINE);
    Session.Negotiate(S, not ShowUI);
    Session.RegisterCallback;
    Session.Enable(UseUI, True);
    if Session.FShowUI then UseUI := True;

    Start := Pump.ElapsedMs;
    while True do
    begin
      if Session.Pending = MSG_XFERREADY then
      begin
        Session.Pending := 0;
        Result := Session.TransferAll(Pages, Msg);
        Break;
      end;
      if (Session.Pending = MSG_CLOSEDSREQ) or (Session.Pending = MSG_CLOSEDSOK) then
      begin
        Session.Pending := 0;
        Result := aoCancelled;
        Msg := 'Scanning was cancelled.';
        Break;
      end;
      if not UseUI and (Pump.ElapsedMs - Start > NoUiTimeoutMs) then
      begin
        Result := aoFailed;
        Msg := 'The scanner did not start scanning. Check that it is switched on, ' +
          'or use File > Acquire > Acquire... to see its own window.';
        Break;
      end;
      if not Pump.WaitMessage(M) then
      begin
        Result := aoCancelled;
        Msg := 'Scanning was stopped because the program is closing.';
        Break;
      end;
      if M <> nil then
        if not Session.ProcessEvent(M) then Pump.DispatchMessage(M);
    end;
    if (Result = aoDone) and (Session.Warnings <> '') then Msg := Trim(Msg + ' ' + Session.Warnings);
    if Note <> '' then Msg := Trim(Msg + ' ' + Note);
  finally
    Session.Shutdown;
  end;
end;

end.
