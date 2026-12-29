unit FP8bf;

(*
  FMXPaint - host for third-party filter plug-ins (.8bf).

  Late-90s editors could run the filter plug-ins written for the common
  "8BF" binary interface: a DLL with a property-list resource (PiPL) that
  names the filter, its category and its entry point, and a single entry
  function called with a selector (about, parameters, prepare, start,
  continue, finish) and a filter record full of image information and
  callback suites. This unit implements that host side for FMXPaint.

  Discovery (at startup, from initialization, so the commands exist before
  the menu is built):
  - folders come from <settings>\plugins.ini, section [Folders]; with no
    file the default is <exe dir>\Plugins. Sub-folders are searched too.
  - every *.8bf is checked for the right CPU (32-bit plug-ins only in the
    Win32 build, 64-bit only in Win64), loaded as a data file, and its
    PiPL resources are read (kind, name, catg, wx86 / 8664, flly). Older
    plug-ins without a PiPL but with a PiMI resource are listed under
    "Older Plug-ins" with the ENTRYPOINT<n> / ENTRYPOINT convention.
  - the scan log is kept in <settings>\plugins.log and shown in the
    Plug-in Folders dialog.

  Commands (Effects > Plug-in Filters):
    <Category>: <Name>      one per filter (the host menu has one submenu
                            level, so the category is part of the caption)
    Repeat Last Plug-in     re-runs the last filter with its last
                            parameters, without its dialog
    About Plug-in...        pick a filter and show its own about box
    Plug-in Folders...      edit the folder list (takes effect on restart)
    Rescan                  scans again and reports (restart to update menu)

  Running a filter works on the active object's raster: RGB, 8 bits, plus
  the object's transparency as a fourth plane when the plug-in says it can
  filter layers with editable transparency (otherwise only RGB is passed
  and alpha is kept). The result is blended with the selection mask unless
  the plug-in turns automatic masking off. In a 16-bit image, a plug-in
  whose PiPL lists 16-bit RGB (the 'mode' flags or the 'enbl' expression)
  gets 16-bit data (image mode RGB48, depth 16, samples 0..32768, see
  Img8bfHi) and its result is written into the 16-bit pixels; any other
  plug-in gets (and returns) the 8-bit proxy, as before, and the status
  line says so: the pixels it changes lose their extra precision.
  Parameters are kept per filter
  for the session and in <settings>\PlugInParams\*.bin between sessions.

  Windows only: on other platforms this unit registers nothing.
*)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  System.IniFiles,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.StdCtrls, FMX.Memo, FMX.Layouts,
  FMX.ListBox, FMX.Colors, FMX.Dialogs,
  {$IFDEF MSWINDOWS}Winapi.Windows, FMX.Platform.Win,{$ENDIF}
  ImgCore, ImgUndo, FPPlugins,
  ImgHiBit, Img8bfHi; (* hiperf: 16-bit plug-in data *)

(* number of filters found at startup *)
function PlugInFilterCount: Integer;
(* "<Category>: <Name>" of filter Index *)
function PlugInFilterCaption(Index: Integer): string;
function PlugInFilterFile(Index: Integer): string;
(* text of the startup scan log *)
function PlugInScanLog: string;
(* folder holding plugins.ini when no host is available yet *)
function DefaultPlugInSettingsDir: string;

implementation

{$IFDEF MSWINDOWS}

{$I FP8bfApi.inc}

const
  MaxSlots = 200;
  SubMenuName = 'Plug-in Filters';
  LegacyCategory = 'Older Plug-ins';
  HandleMagic = $484E444C;
  MaxBufferBytes = 512 * 1024 * 1024;
{$IFDEF CPUX64}
  WantMachine = $8664;
  ArchText = '64-bit';
{$ELSE}
  WantMachine = $014C;
  ArchText = '32-bit';
{$ENDIF}

type
  TCaseTable = array[1..7] of TPsColor4;

  TPlugIn = class
  public
    FileName: string;
    Category: string;
    Name: string;
    EntryName: string;
    AltEntryName: string;
    HasCases: Boolean;
    Cases: TCaseTable;
    Supports16: Boolean;   (* hiperf: the PiPL lists 16-bit RGB *)
    Legacy: Boolean;
    (* run-time state *)
    Lib: HMODULE;
    Entry: TPsEntryFn;
    Data: NativeInt;
    Params: PsHandle;
    ParamsLoaded: Boolean;
    function Caption: string;
    function CanDo(FilterCase: Integer): Boolean;
  end;

  THostHandle = record
    Data: Pointer;   (* first field, so that "handle^" is the data pointer *)
    Size: Integer;
    Magic: Cardinal;
  end;
  PHostHandle = ^THostHandle;

  TByteBuf = array of Byte;
  TCardBuf = array of Cardinal;

  TFilterSession = class
  public
    Host: TFPHost;
    Doc: TImgDocument;
    Obj: TImgObject;
    PlugIn: TPlugIn;
    W, H: Integer;
    NPlanes: Integer;
    Src, Dst: TRaster;
    (* ---- hiperf: 16-bit data for plug-ins that take it ---- *)
    Is16: Boolean;
    Src16, Dst16: TRaster16;
    InBuf16, OutBuf16: TWordBuf;
    (* ---- end hiperf ---- *)
    MaskBytes: TByteBuf;
    HasMask: Boolean;
    Rec: TPsFilterRec;
    Platform: TPsPlatform;
    ErrText: array[0..255] of Byte;
    InBuf, OutBuf, MaskBuf: TByteBuf;
    OutR: TPsRect16;
    OutLo, OutHi: Integer;
    OutRow: Integer;
    LastTick: Cardinal;
    constructor Create(AHost: TFPHost; APlugIn: TPlugIn);
    destructor Destroy; override;
    function Setup(out Msg: string): Boolean;
    function Advance: PsOSErr;
    procedure FlushOut;
    procedure FillPlanes(const R: TPsRect16; Lo, Hi: Integer; Source: TRaster;
      Pad: Integer; var Buf: TByteBuf);
    procedure FillMask(const R: TPsRect16; Pad: Integer; var Buf: TByteBuf);
    procedure Commit;
  end;

var
  GPlugIns: TList;      (* of TPlugIn, in registration order *)
  GLog: TStringList;
  GHandles: TList;      (* live host handles *)
  GBuffers: TList;      (* live host buffers *)
  GCur: TFilterSession; (* the running filter, for the callbacks *)
  GLastIndex: Integer = -1;
  GBufferSuite: TPsBufferSuite;
  GHandleSuite: TPsHandleSuite;
  GResourceSuite: TPsResourceSuite;
  GPropertySuite: TPsPropertySuite;
  GBasicSuite: TSpBasicSuite;
  GProbeFile: string;
  GProbeIndex: Integer;
  GProbeFound: Integer;

procedure Log(const S: string);
begin
  GLog.Add(S);
end;

function PlugInAt(Index: Integer): TPlugIn;
begin
  Result := TPlugIn(GPlugIns[Index]);
end;

{ TPlugIn }

function TPlugIn.Caption: string;
begin
  Result := Category + ': ' + Name;
end;

function TPlugIn.CanDo(FilterCase: Integer): Boolean;
begin
  if not HasCases then
    (* plug-ins that do not say: flat images only *)
    Result := FilterCase in [psCaseFlatNoSel, psCaseFlatSel]
  else
    Result := (FilterCase >= 1) and (FilterCase <= 7) and
      (Cases[FilterCase][0] <> psHandleCantFilter) and
      (Cases[FilterCase][1] <> psHandleCantFilter);
end;

(* ---------------------------------------------------------------------- *)
(* settings                                                               *)
(* ---------------------------------------------------------------------- *)

function DefaultPlugInSettingsDir: string;
var
  Base: string;
begin
  Base := GetEnvironmentVariable('APPDATA');
  if Base = '' then Base := GetEnvironmentVariable('HOME');
  if Base = '' then Base := GetCurrentDir;
  Result := IncludeTrailingPathDelimiter(Base) + 'FMXPaint';
end;

function DefaultPlugInFolder: string;
begin
  Result := ExtractFilePath(ParamStr(0)) + 'Plugins';
end;

procedure ReadFolders(const SettingsDir: string; List: TStrings);
var
  Ini: TIniFile;
  Values: TStringList;
  I: Integer;
  Path, V: string;
begin
  List.Clear;
  Path := IncludeTrailingPathDelimiter(SettingsDir) + 'plugins.ini';
  if FileExists(Path) then
  begin
    Ini := TIniFile.Create(Path);
    Values := TStringList.Create;
    try
      Ini.ReadSectionValues('Folders', Values);
      for I := 0 to Values.Count - 1 do
      begin
        V := Trim(Values.ValueFromIndex[I]);
        if V <> '' then List.Add(V);
      end;
    finally
      Values.Free;
      Ini.Free;
    end;
  end;
  if List.Count = 0 then List.Add(DefaultPlugInFolder);
end;

procedure WriteFolders(const SettingsDir: string; List: TStrings);
var
  Ini: TIniFile;
  I, N: Integer;
begin
  ForceDirectories(SettingsDir);
  Ini := TIniFile.Create(IncludeTrailingPathDelimiter(SettingsDir) + 'plugins.ini');
  try
    Ini.EraseSection('Folders');
    N := 0;
    for I := 0 to List.Count - 1 do
      if Trim(List[I]) <> '' then
      begin
        Inc(N);
        Ini.WriteString('Folders', IntToStr(N), Trim(List[I]));
      end;
    Ini.UpdateFile;
  finally
    Ini.Free;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* discovery                                                              *)
(* ---------------------------------------------------------------------- *)

(* the Machine field of a PE file, 0 when not a PE file *)
function PEMachine(const FileName: string): Word;
var
  FS: TFileStream;
  Off: Cardinal;
  Sig: Cardinal;
begin
  Result := 0;
  try
    FS := TFileStream.Create(FileName, fmOpenRead or fmShareDenyNone);
    try
      if FS.Size < $40 then Exit;
      FS.Position := $3C;
      FS.ReadBuffer(Off, 4);
      if Int64(Off) + 6 > FS.Size then Exit;
      FS.Position := Off;
      FS.ReadBuffer(Sig, 4);
      if Sig <> $00004550 then Exit;
      FS.ReadBuffer(Result, 2);
    finally
      FS.Free;
    end;
  except
    Result := 0;
  end;
end;

function AnsiBytesToStr(P: PByte; Len: Integer): string;
var
  A: AnsiString;
begin
  if Len <= 0 then Exit('');
  SetString(A, PAnsiChar(P), Len);
  Result := Trim(string(A));
end;

function ReadI32(P: PByte; Off: Integer): Integer; inline;
begin
  Result := PInteger(NativeInt(P) + Off)^;
end;

function PascalStr(P: PByte; Len: Integer): string;
var
  N: Integer;
begin
  Result := '';
  if Len < 1 then Exit;
  N := P^;
  if N > Len - 1 then N := Len - 1;
  Result := AnsiBytesToStr(PByte(NativeInt(P) + 1), N);
end;

function CStr(P: PByte; Len: Integer): string;
var
  N: Integer;
begin
  N := 0;
  while (N < Len) and (PByte(NativeInt(P) + N)^ <> 0) do Inc(N);
  Result := AnsiBytesToStr(P, N);
end;

function UniqueCaption(PI: TPlugIn): Boolean;
var
  I: Integer;
begin
  for I := 0 to GPlugIns.Count - 1 do
    if SameText(PlugInAt(I).Caption, PI.Caption) then Exit(False);
  Result := True;
end;

procedure AddPlugIn(PI: TPlugIn);
var
  Base: string;
  N: Integer;
begin
  if PI.Category = '' then PI.Category := 'Other';
  Base := PI.Name;
  N := 1;
  while not UniqueCaption(PI) do
  begin
    Inc(N);
    PI.Name := Format('%s (%d)', [Base, N]);
  end;
  GPlugIns.Add(PI);
  Inc(GProbeFound);
  Log(Format('  + %s  [entry %s]', [PI.Caption, PI.EntryName]));
end;

(* parses one property list; adds a filter when it describes one *)
procedure ParsePiPL(P: PByte; Size: Integer);
var
  Off, Count, I, Key, Len, DataOff: Integer;
  IsFilter: Boolean;
  PI: TPlugIn;
  EntryX86, EntryX64: string;
  D: PByte;
begin
  if Size < 10 then Exit;
  if PWord(P)^ = 1 then
  begin
    Count := ReadI32(P, 6);
    Off := 10;
  end
  else
  begin
    (* tolerate lists without the leading 16-bit marker *)
    Count := ReadI32(P, 4);
    Off := 8;
  end;
  if (Count <= 0) or (Count > 4096) then Exit;
  IsFilter := False;
  PI := TPlugIn.Create;
  try
    PI.FileName := GProbeFile;
    for I := 1 to Count do
    begin
      if Off + 16 > Size then Break;
      Key := ReadI32(P, Off + 4);
      Len := ReadI32(P, Off + 12);
      DataOff := Off + 16;
      if (Len < 0) or (DataOff + Len > Size) then Break;
      D := PByte(NativeInt(P) + DataOff);
      case Key of
        ps4cKind:
          if Len >= 4 then IsFilter := ReadI32(D, 0) = ps4cKindFilter;
        ps4cName:
          PI.Name := PascalStr(D, Len);
        ps4cCategory:
          PI.Category := PascalStr(D, Len);
        ps4cEntryX86:
          EntryX86 := CStr(D, Len);
        ps4cEntryX64:
          EntryX64 := CStr(D, Len);
        ps4cCaseInfo:
          if Len >= SizeOf(TCaseTable) then
          begin
            Move(D^, PI.Cases, SizeOf(TCaseTable));
            PI.HasCases := True;
          end;
        (* ---- hiperf: 16-bit RGB ---- *)
        Ps4cModes:
          if PiplModeSupports(D, Len, PsModeRGB48) then PI.Supports16 := True;
        Ps4cEnable:
          if PiplEnableSupportsRGB48(CStr(D, Len)) then PI.Supports16 := True;
        (* ---- end hiperf ---- *)
      end;
      Off := DataOff + ((Len + 3) and not 3);
    end;
    if not IsFilter then
    begin
      Log('  (property list is not a filter, skipped)');
      Exit;
    end;
{$IFDEF CPUX64}
    PI.EntryName := EntryX64;
{$ELSE}
    PI.EntryName := EntryX86;
{$ENDIF}
    if PI.EntryName = '' then
    begin
      Log(Format('  - "%s": no %s entry point in its property list', [PI.Name, ArchText]));
      Exit;
    end;
    if PI.Name = '' then PI.Name := ChangeFileExt(ExtractFileName(GProbeFile), '');
    if Copy(PI.Category, 1, 2) = '**' then
    begin
      Log(Format('  - "%s": hidden category %s, skipped', [PI.Name, PI.Category]));
      Exit;
    end;
    AddPlugIn(PI);
    PI := nil;
  finally
    PI.Free;
  end;
end;

function EnumPiPLProc(Module: HMODULE; ResType, ResName: PChar; Param: NativeInt): BOOL; stdcall;
var
  R: HRSRC;
  G: HGLOBAL;
  P: Pointer;
  Size: Integer;
begin
  Result := True;
  try
    R := FindResource(Module, ResName, ResType);
    if R = 0 then Exit;
    Size := SizeofResource(Module, R);
    G := LoadResource(Module, R);
    if G = 0 then Exit;
    P := LockResource(G);
    if P <> nil then ParsePiPL(P, Size);
  except
    on E: Exception do Log('  ! bad property list: ' + E.Message);
  end;
end;

function EnumPiMIProc(Module: HMODULE; ResType, ResName: PChar; Param: NativeInt): BOOL; stdcall;
var
  R: HRSRC;
  G: HGLOBAL;
  P: PByte;
  Size: Integer;
  PI: TPlugIn;
begin
  Result := True;
  try
    Inc(GProbeIndex);
    PI := TPlugIn.Create;
    PI.FileName := GProbeFile;
    PI.Category := LegacyCategory;
    PI.Legacy := True;
    PI.EntryName := 'ENTRYPOINT' + IntToStr(GProbeIndex);
    PI.AltEntryName := 'ENTRYPOINT';
    (* the menu text of these plug-ins lives in a "_8BFM" resource with the
       same id: a 16-bit header followed by a C string *)
    R := FindResource(Module, ResName, '_8BFM');
    if R <> 0 then
    begin
      Size := SizeofResource(Module, R);
      G := LoadResource(Module, R);
      if G <> 0 then
      begin
        P := LockResource(G);
        if (P <> nil) and (Size > 2) then
          PI.Name := CStr(PByte(NativeInt(P) + 2), Size - 2);
      end;
    end;
    if PI.Name = '' then
    begin
      PI.Name := ChangeFileExt(ExtractFileName(GProbeFile), '');
      if GProbeIndex > 1 then PI.Name := PI.Name + ' ' + IntToStr(GProbeIndex);
    end;
    AddPlugIn(PI);
  except
    on E: Exception do Log('  ! bad old-style resource: ' + E.Message);
  end;
end;

procedure ProbeFile(const FileName: string);
var
  M: Word;
  Lib: HMODULE;
begin
  Log(FileName);
  M := PEMachine(FileName);
  if M = 0 then
  begin
    Log('  - not a Windows DLL, skipped');
    Exit;
  end;
  if M <> WantMachine then
  begin
    if M = $014C then
      Log('  - 32-bit plug-in: skipped, it needs the 32-bit (Win32) build of FMXPaint')
    else if M = $8664 then
      Log('  - 64-bit plug-in: skipped, it needs the 64-bit (Win64) build of FMXPaint')
    else
      Log(Format('  - CPU type $%.4x is not supported, skipped', [M]));
    Exit;
  end;
  Lib := LoadLibraryEx(PChar(FileName), 0, LOAD_LIBRARY_AS_DATAFILE);
  if Lib = 0 then
  begin
    Log(Format('  - cannot open (error %d), skipped', [GetLastError]));
    Exit;
  end;
  try
    GProbeFile := FileName;
    GProbeFound := 0;
    GProbeIndex := 0;
    EnumResourceNames(Lib, 'PIPL', @EnumPiPLProc, 0);
    if GProbeFound = 0 then
      EnumResourceNames(Lib, 'PIMI', @EnumPiMIProc, 0);
    if GProbeFound = 0 then Log('  - no filter found in its resources');
  finally
    FreeLibrary(Lib);
  end;
end;

procedure ScanFolder(const Dir: string; Depth: Integer);
var
  SR: TSearchRec;
  Base: string;
  Files: TStringList;
  I: Integer;
begin
  Base := IncludeTrailingPathDelimiter(Dir);
  Files := TStringList.Create;
  try
    if FindFirst(Base + '*', faAnyFile, SR) = 0 then
    begin
      repeat
        if (SR.Name = '.') or (SR.Name = '..') then Continue;
        if (SR.Attr and faDirectory) <> 0 then
        begin
          if Depth < 4 then Files.Add('D' + Base + SR.Name);
        end
        else if SameText(ExtractFileExt(SR.Name), '.8bf') then
          Files.Add('F' + Base + SR.Name);
      until FindNext(SR) <> 0;
      System.SysUtils.FindClose(SR);
    end;
    Files.Sort;
    for I := 0 to Files.Count - 1 do
      if Files[I][1] = 'F' then ProbeFile(Copy(Files[I], 2, MaxInt));
    for I := 0 to Files.Count - 1 do
      if Files[I][1] = 'D' then ScanFolder(Copy(Files[I], 2, MaxInt), Depth + 1);
  finally
    Files.Free;
  end;
end;

procedure ScanAll(const SettingsDir: string);
var
  Folders: TStringList;
  I: Integer;
begin
  Folders := TStringList.Create;
  try
    ReadFolders(SettingsDir, Folders);
    Log(Format('FMXPaint %s plug-in scan, %s', [ArchText, DateTimeToStr(Now)]));
    for I := 0 to Folders.Count - 1 do
    begin
      if not DirectoryExists(Folders[I]) then
      begin
        Log('Folder not found: ' + Folders[I]);
        Continue;
      end;
      Log('Folder: ' + Folders[I]);
      ScanFolder(Folders[I], 0);
    end;
    Log(Format('%d filter(s) found.', [GPlugIns.Count]));
  finally
    Folders.Free;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* handle and buffer suites                                               *)
(* ---------------------------------------------------------------------- *)

function IsHostHandle(H: PsHandle): Boolean;
begin
  Result := (H <> nil) and (GHandles.IndexOf(H) >= 0);
end;

function NewHostHandle(Size: Integer): PsHandle;
var
  R: PHostHandle;
begin
  Result := nil;
  if Size < 0 then Exit;
  New(R);
  R^.Data := AllocMem(Max(Size, 1));
  R^.Size := Size;
  R^.Magic := HandleMagic;
  GHandles.Add(R);
  Result := R;
end;

procedure FreeHostHandle(H: PsHandle);
var
  R: PHostHandle;
begin
  if not IsHostHandle(H) then Exit;
  R := H;
  GHandles.Remove(R);
  FreeMem(R^.Data);
  R^.Magic := 0;
  Dispose(R);
end;

function HostHandleSize(H: PsHandle): Integer;
begin
  if IsHostHandle(H) then Result := PHostHandle(H)^.Size
  else if H <> nil then Result := Integer(GlobalSize(HGLOBAL(H)))
  else Result := 0;
end;

function HostHandleLock(H: PsHandle): Pointer;
begin
  if IsHostHandle(H) then Result := PHostHandle(H)^.Data
  else if H <> nil then Result := GlobalLock(HGLOBAL(H))
  else Result := nil;
end;

procedure HostHandleUnlock(H: PsHandle);
begin
  if (H <> nil) and not IsHostHandle(H) then GlobalUnlock(HGLOBAL(H));
end;

function cbHNew(Size: Integer): PsHandle; cdecl;
begin
  try
    Result := NewHostHandle(Size);
  except
    Result := nil;
  end;
end;

procedure cbHDispose(H: PsHandle); cdecl;
begin
  try
    if (GCur <> nil) and (H = GCur.PlugIn.Params) then GCur.PlugIn.Params := nil;
    FreeHostHandle(H);
  except
  end;
end;

function cbHGetSize(H: PsHandle): Integer; cdecl;
begin
  try
    Result := HostHandleSize(H);
  except
    Result := 0;
  end;
end;

function cbHSetSize(H: PsHandle; NewSize: Integer): PsOSErr; cdecl;
var
  R: PHostHandle;
begin
  Result := psNoErr;
  try
    if not IsHostHandle(H) or (NewSize < 0) then Exit(psParamErr);
    R := H;
    ReallocMem(R^.Data, Max(NewSize, 1));
    if NewSize > R^.Size then
      FillChar(PByte(NativeInt(R^.Data) + R^.Size)^, NewSize - R^.Size, 0);
    R^.Size := NewSize;
  except
    Result := psMemFullErr;
  end;
end;

function cbHLock(H: PsHandle; MoveHigh: PsBool): Pointer; cdecl;
begin
  try
    Result := HostHandleLock(H);
  except
    Result := nil;
  end;
end;

procedure cbHUnlock(H: PsHandle); cdecl;
begin
  try
    HostHandleUnlock(H);
  except
  end;
end;

procedure cbHRecover(Size: Integer); cdecl;
begin
end;

function cbBufAlloc(Size: Integer; BufferID: PPointer): PsOSErr; cdecl;
var
  P: Pointer;
begin
  Result := psNoErr;
  try
    if BufferID = nil then Exit(psParamErr);
    BufferID^ := nil;
    if (Size < 0) or (Size > MaxBufferBytes) then Exit(psMemFullErr);
    P := AllocMem(Max(Size, 1));
    GBuffers.Add(P);
    BufferID^ := P;
  except
    Result := psMemFullErr;
  end;
end;

function cbBufLock(BufferID: Pointer; MoveHigh: PsBool): Pointer; cdecl;
begin
  Result := BufferID;
end;

procedure cbBufUnlock(BufferID: Pointer); cdecl;
begin
end;

procedure cbBufFree(BufferID: Pointer); cdecl;
begin
  try
    if (BufferID <> nil) and (GBuffers.Remove(BufferID) >= 0) then FreeMem(BufferID);
  except
  end;
end;

function cbBufSpace: Integer; cdecl;
begin
  Result := 256 * 1024 * 1024;
end;

procedure FreeAllBuffers;
var
  I: Integer;
begin
  for I := 0 to GBuffers.Count - 1 do FreeMem(GBuffers[I]);
  GBuffers.Clear;
end;

(* pseudo-resources: none are kept *)
function cbResCount(ResType: Integer): SmallInt; cdecl;
begin
  Result := 0;
end;

function cbResGet(ResType: Integer; Index: SmallInt): PsHandle; cdecl;
begin
  Result := nil;
end;

procedure cbResDelete(ResType: Integer; Index: SmallInt); cdecl;
begin
end;

function cbResAdd(ResType: Integer; Data: PsHandle): PsOSErr; cdecl;
begin
  Result := psNoErr;
end;

function cbGetProp(Signature, Key: Integer; Index: Integer;
  SimpleValue: PNativeInt; ComplexValue: PPsHandle): PsOSErr; cdecl;
begin
  Result := psErrPropertyUndefined;
  try
    if ComplexValue <> nil then ComplexValue^ := nil;
    if (Key = ps4cChannels) and (SimpleValue <> nil) and (GCur <> nil) then
    begin
      SimpleValue^ := GCur.NPlanes;
      Result := psNoErr;
    end;
  except
    Result := psErrPropertyUndefined;
  end;
end;

function cbSetProp(Signature, Key: Integer; Index: Integer;
  SimpleValue: NativeInt; ComplexValue: PsHandle): PsOSErr; cdecl;
begin
  Result := psErrPropertyUndefined;
end;

(* basic suite: no suites are offered, memory blocks work *)
function cbSpAcquire(Name: PAnsiChar; Version: Integer; Suite: PPointer): Integer; cdecl;
begin
  if Suite <> nil then Suite^ := nil;
  Result := ps4cSuiteNotFound;
end;

function cbSpRelease(Name: PAnsiChar; Version: Integer): Integer; cdecl;
begin
  Result := 0;
end;

function cbSpIsEqual(A, B: PAnsiChar): PsBool; cdecl;
begin
  Result := 0;
  if (A = nil) or (B = nil) then Exit;
  while (A^ <> #0) and (A^ = B^) do
  begin
    Inc(A);
    Inc(B);
  end;
  if A^ = B^ then Result := 1;
end;

function cbSpAlloc(Size: NativeUInt; Block: PPointer): Integer; cdecl;
begin
  Result := 0;
  try
    Block^ := AllocMem(Max(Size, 1));
  except
    Result := ps4cSuiteNotFound;
  end;
end;

function cbSpFree(Block: Pointer): Integer; cdecl;
begin
  Result := 0;
  try
    if Block <> nil then FreeMem(Block);
  except
  end;
end;

function cbSpRealloc(Block: Pointer; NewSize: NativeUInt; NewBlock: PPointer): Integer; cdecl;
begin
  Result := 0;
  try
    ReallocMem(Block, Max(NewSize, 1));
    NewBlock^ := Block;
  except
    Result := ps4cSuiteNotFound;
  end;
end;

function cbSpUndefined: Integer; cdecl;
begin
  Result := 0;
end;

(* ---------------------------------------------------------------------- *)
(* other callbacks                                                        *)
(* ---------------------------------------------------------------------- *)

function cbAbort: PsBool; cdecl;
begin
  if (GetAsyncKeyState(VK_ESCAPE) and $8000) <> 0 then Result := 1 else Result := 0;
end;

procedure cbProgress(Done, Total: Integer); cdecl;
var
  T: Cardinal;
begin
  try
    if (GCur = nil) or (Total <= 0) then Exit;
    T := GetTickCount;
    if (T - GCur.LastTick < 150) and (Done < Total) then Exit;
    GCur.LastTick := T;
    GCur.Host.SetStatus(Format('%s: %d%%  (Esc cancels)',
      [GCur.PlugIn.Name, Round(100 * Min(Done, Total) / Total)]));
  except
  end;
end;

procedure cbHostProc(Selector: SmallInt; Data: PNativeInt); cdecl;
begin
end;

procedure cbProcessEvent(Event: Pointer); cdecl;
begin
end;

function cbAdvance: PsOSErr; cdecl;
begin
  try
    if GCur = nil then Exit(psParamErr);
    Result := GCur.Advance;
  except
    Result := psMemFullErr;
  end;
end;

(* draws a plug-in's preview pixels into its own window (an HDC) *)
function cbDisplayPixels(Source: PPsPixelMap; SrcRect: PPsRect32;
  DstRow, DstCol: Integer; PlatformContext: Pointer): PsOSErr; cdecl;
var
  W, H, X, Y, SX, SY: Integer;
  Bits: TCardBuf;
  BI: TBitmapInfo;
  P: PByte;
  R, G, B: Byte;
begin
  Result := psNoErr;
  try
    if (Source = nil) or (SrcRect = nil) or (PlatformContext = nil) or
      (Source^.BaseAddr = nil) then Exit(psParamErr);
    if not (Source^.ImageMode in [psModeGray, psModeRGB]) then Exit(psErrBadMode);
    W := SrcRect^.Right - SrcRect^.Left;
    H := SrcRect^.Bottom - SrcRect^.Top;
    if (W <= 0) or (H <= 0) then Exit;
    if Int64(W) * H > 64 * 1024 * 1024 then Exit(psMemFullErr);
    SetLength(Bits, W * H);
    for Y := 0 to H - 1 do
    begin
      SY := SrcRect^.Top + Y - Source^.Bounds.Top;
      for X := 0 to W - 1 do
      begin
        SX := SrcRect^.Left + X - Source^.Bounds.Left;
        P := PByte(NativeInt(Source^.BaseAddr) + NativeInt(SY) * Source^.RowBytes +
          NativeInt(SX) * Source^.ColBytes);
        R := P^;
        if Source^.ImageMode = psModeRGB then
        begin
          G := PByte(NativeInt(P) + Source^.PlaneBytes)^;
          B := PByte(NativeInt(P) + 2 * Source^.PlaneBytes)^;
        end
        else
        begin
          G := R;
          B := R;
        end;
        Bits[Y * W + X] := (Cardinal(R) shl 16) or (Cardinal(G) shl 8) or B;
      end;
    end;
    FillChar(BI, SizeOf(BI), 0);
    BI.bmiHeader.biSize := SizeOf(BI.bmiHeader);
    BI.bmiHeader.biWidth := W;
    BI.bmiHeader.biHeight := -H;
    BI.bmiHeader.biPlanes := 1;
    BI.bmiHeader.biBitCount := 32;
    BI.bmiHeader.biCompression := BI_RGB;
    SetDIBitsToDevice(HDC(PlatformContext), DstCol, DstRow, W, H, 0, 0, 0, H,
      @Bits[0], BI, DIB_RGB_COLORS);
  except
    Result := psParamErr;
  end;
end;

(* a small colour chooser for the colour-services "choose colour" request *)
function PickColour(var C: TPixel; const Prompt: string): Boolean;
var
  F: TForm;
  Panel: TColorPanel;
  L: TLabel;
  Ok, Cancel: TButton;
begin
  F := TForm.CreateNew(nil);
  try
    F.Caption := 'Plug-in Colour';
    F.BorderStyle := TFmxFormBorderStyle.Single;
    F.Position := TFormPosition.MainFormCenter;
    F.ClientWidth := 300;
    F.ClientHeight := 300;
    L := TLabel.Create(F);
    L.Parent := F;
    L.SetBounds(12, 8, 276, 22);
    if Prompt <> '' then L.Text := Prompt else L.Text := 'Choose a colour:';
    Panel := TColorPanel.Create(F);
    Panel.Parent := F;
    Panel.SetBounds(12, 34, 276, 210);
    Panel.Color := TAlphaColor($FF000000 or (Cardinal(C.R) shl 16) or (Cardinal(C.G) shl 8) or C.B);
    Ok := TButton.Create(F);
    Ok.Parent := F;
    Ok.SetBounds(110, 260, 85, 28);
    Ok.Text := 'OK';
    Ok.ModalResult := mrOk;
    Ok.Default := True;
    Cancel := TButton.Create(F);
    Cancel.Parent := F;
    Cancel.SetBounds(203, 260, 85, 28);
    Cancel.Text := 'Cancel';
    Cancel.ModalResult := mrCancel;
    Cancel.Cancel := True;
    Result := F.ShowModal = mrOk;
    if Result then
    begin
      C.R := (Panel.Color shr 16) and $FF;
      C.G := (Panel.Color shr 8) and $FF;
      C.B := Panel.Color and $FF;
      C.A := 255;
    end;
  finally
    F.Free;
  end;
end;

procedure PutColour(Info: PPsColorInfo; const C: TPixel);
begin
  if Info^.ResultSpace = psSpaceChosen then Info^.ResultSpace := psSpaceRGB;
  FillChar(Info^.Components, SizeOf(Info^.Components), 0);
  if Info^.ResultSpace = psSpaceGray then
    Info^.Components[0] := Luminance(C)
  else
  begin
    Info^.Components[0] := C.R;
    Info^.Components[1] := C.G;
    Info^.Components[2] := C.B;
  end;
  Info^.GamutValid := 1;
  Info^.InGamut := 1;
end;

function GetColour(Info: PPsColorInfo; out C: TPixel): Boolean;
begin
  Result := True;
  case Info^.SourceSpace of
    psSpaceRGB, psSpaceChosen:
      C := MakePixel(Clamp255(Info^.Components[0]), Clamp255(Info^.Components[1]),
        Clamp255(Info^.Components[2]));
    psSpaceGray:
      C := MakePixel(Clamp255(Info^.Components[0]), Clamp255(Info^.Components[0]),
        Clamp255(Info^.Components[0]));
  else
    Result := False;
  end;
end;

function SpaceOk(Space: Integer): Boolean;
begin
  Result := (Space = psSpaceChosen) or (Space = psSpaceRGB) or (Space = psSpaceGray);
end;

function cbColorServices(Info: PPsColorInfo): PsOSErr; cdecl;
var
  C: TPixel;
  Prompt: string;
  PS: PByte;
  Pt: ^TPsPoint16;
begin
  Result := psNoErr;
  try
    if (Info = nil) or (GCur = nil) then Exit(psParamErr);
    case Info^.Selector of
      psCsChooseColor:
        begin
          if not SpaceOk(Info^.ResultSpace) then Exit(psParamErr);
          if not GetColour(Info, C) then C := GCur.Host.PrimaryColor;
          Prompt := '';
          PS := Info^.SelectorParam;
          if PS <> nil then Prompt := PascalStr(PS, 256);
          if not PickColour(C, Prompt) then Exit(psUserCanceled);
          (* the picked colour also becomes FMXPaint's primary colour *)
          GCur.Host.SetPrimaryColor(C);
          PutColour(Info, C);
        end;
      psCsConvertColor:
        begin
          if Info^.SourceSpace = Info^.ResultSpace then Exit(psNoErr);
          if not SpaceOk(Info^.ResultSpace) then Exit(psParamErr);
          if not GetColour(Info, C) then Exit(psParamErr);
          PutColour(Info, C);
        end;
      psCsSamplePoint:
        begin
          Pt := Info^.SelectorParam;
          if Pt = nil then Exit(psParamErr);
          if not GCur.Src.InBounds(Pt^.H, Pt^.V) then Exit(psParamErr);
          if not SpaceOk(Info^.ResultSpace) then Exit(psParamErr);
          PutColour(Info, GCur.Src[Pt^.H, Pt^.V]);
        end;
      psCsGetSpecialColor:
        begin
          if not SpaceOk(Info^.ResultSpace) then Exit(psParamErr);
          if Integer(NativeInt(Info^.SelectorParam)) = psSpecialBackground then
            PutColour(Info, GCur.Host.SecondaryColor)
          else
            PutColour(Info, GCur.Host.PrimaryColor);
        end;
    else
      Result := psParamErr;
    end;
  except
    Result := psParamErr;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* filter session                                                         *)
(* ---------------------------------------------------------------------- *)

function RectEmpty16(const R: TPsRect16): Boolean;
begin
  Result := (R.Right <= R.Left) or (R.Bottom <= R.Top);
end;

function Rect16(L, T, R, B: Integer): TPsRect16;
begin
  Result.Left := L;
  Result.Top := T;
  Result.Right := R;
  Result.Bottom := B;
end;

function Fixed16(V: Double): PsFixed;
begin
  Result := Round(V * 65536);
end;

constructor TFilterSession.Create(AHost: TFPHost; APlugIn: TPlugIn);
begin
  inherited Create;
  Host := AHost;
  PlugIn := APlugIn;
end;

destructor TFilterSession.Destroy;
begin
  Src.Free;
  Dst.Free;
  Src16.Free; (* hiperf *)
  Dst16.Free;
  inherited;
end;

function TFilterSession.Setup(out Msg: string): Boolean;
var
  X, Y, FC: Integer;
  Opaque: Boolean;
  P: PPixel;
  B: TIntRect;
  Fg, Bg: TPixel;
  Mn, Mx: TPoint;
begin
  Result := False;
  Msg := '';
  Doc := Host.Doc;
  Obj := Doc.Active;
  if Obj = nil then
  begin
    Msg := 'There is no active object.';
    Exit;
  end;
  if Obj.Locked then
  begin
    Msg := 'The active object is locked.';
    Exit;
  end;
  W := Obj.Raster.Width;
  H := Obj.Raster.Height;
  if (W < 1) or (H < 1) or (W > 30000) or (H > 30000) then
  begin
    Msg := 'Plug-in filters work on objects up to 30000 x 30000 pixels.';
    Exit;
  end;
  (* selection, in object coordinates *)
  HasMask := Doc.HasSelection;
  Mn := Point(W, H);
  Mx := Point(-1, -1);
  if HasMask then
  begin
    SetLength(MaskBytes, W * H);
    for Y := 0 to H - 1 do
      for X := 0 to W - 1 do
      begin
        MaskBytes[Y * W + X] := Doc.Mask[X + Obj.Left, Y + Obj.Top];
        if MaskBytes[Y * W + X] <> 0 then
        begin
          if X < Mn.X then Mn.X := X;
          if Y < Mn.Y then Mn.Y := Y;
          if X > Mx.X then Mx.X := X;
          if Y > Mx.Y then Mx.Y := Y;
        end;
      end;
    if Mx.X < 0 then
    begin
      Msg := 'The selection does not cover the active object.';
      Exit;
    end;
    B := IntRect(Mn.X, Mn.Y, Mx.X + 1, Mx.Y + 1);
  end
  else
    B := IntRect(0, 0, W, H);
  (* choose the filter case: layers with transparency when the plug-in can *)
  Opaque := True;
  for Y := 0 to H - 1 do
  begin
    P := Obj.Raster.PixelPtr(0, Y);
    for X := 0 to W - 1 do
    begin
      if P^.A <> 255 then
      begin
        Opaque := False;
        Break;
      end;
      Inc(P);
    end;
    if not Opaque then Break;
  end;
  FC := psCaseUnsupported;
  NPlanes := 3;
  if not Opaque then
  begin
    if HasMask then FC := psCaseEditTranspSel else FC := psCaseEditTranspNoSel;
    if PlugIn.CanDo(FC) then NPlanes := 4 else FC := psCaseUnsupported;
  end;
  if FC = psCaseUnsupported then
  begin
    if HasMask then FC := psCaseFlatSel else FC := psCaseFlatNoSel;
    if not PlugIn.CanDo(FC) then
    begin
      Msg := Format('"%s" cannot filter this kind of image.', [PlugIn.Name]);
      Exit;
    end;
  end;
  Src := Obj.Raster.Clone;
  Dst := Obj.Raster.Clone;
  (* ---- hiperf: 16-bit data when the plug-in takes it ---- *)
  Is16 := False;
  if HiDocIs16(Doc) and PlugIn.Supports16 then
  begin
    Doc.SyncHi;
    if (ObjHi(Obj) <> nil) and (ObjHi(Obj).Width = W) and (ObjHi(Obj).Height = H) then
    begin
      Is16 := True;
      Src16 := ObjHi(Obj).Clone;
      Dst16 := ObjHi(Obj).Clone;
    end;
  end;
  (* ---- end hiperf ---- *)

  FillChar(Rec, SizeOf(Rec), 0);
  FillChar(ErrText, SizeOf(ErrText), 0);
  {$IFDEF MSWINDOWS}
  Platform.Wnd := 0;
  try
    if (Host.MainForm <> nil) and (Host.MainForm.Handle <> nil) then
      Platform.Wnd := NativeInt(WindowHandleToPlatform(Host.MainForm.Handle).Wnd);
  except
    Platform.Wnd := 0;
  end;
  {$ENDIF}
  Fg := Host.PrimaryColor;
  Bg := Host.SecondaryColor;
  Rec.TestAbort := cbAbort;
  Rec.UpdateProgress := cbProgress;
  Rec.Parameters := PlugIn.Params;
  Rec.ImageSize.V := H;
  Rec.ImageSize.H := W;
  Rec.Planes := NPlanes;
  Rec.FilterRect := Rect16(B.Left, B.Top, B.Right, B.Bottom);
  Rec.Background.Red := Bg.R * 257;
  Rec.Background.Green := Bg.G * 257;
  Rec.Background.Blue := Bg.B * 257;
  Rec.Foreground.Red := Fg.R * 257;
  Rec.Foreground.Green := Fg.G * 257;
  Rec.Foreground.Blue := Fg.B * 257;
  Rec.MaxSpace := 512 * 1024 * 1024;
  Rec.BufferSpace := 0;
  Rec.IsFloating := 0;
  if HasMask then Rec.HaveMask := 1;
  Rec.AutoMask := 1;
  Rec.BackColor[0] := Bg.R;
  Rec.BackColor[1] := Bg.G;
  Rec.BackColor[2] := Bg.B;
  Rec.ForeColor[0] := Fg.R;
  Rec.ForeColor[1] := Fg.G;
  Rec.ForeColor[2] := Fg.B;
  Rec.HostSig := ps4cHostSig;
  Rec.HostProc := cbHostProc;
  Rec.ImageMode := psModeRGB;
  if Doc.DPI > 0 then X := Doc.DPI else X := 72;
  Rec.ImageHRes := X shl 16;
  Rec.ImageVRes := X shl 16;
  Rec.WholeSize := Rec.ImageSize;
  (* a plain sRGB-like monitor description *)
  Rec.Monitor.Gamma := Fixed16(2.2);
  Rec.Monitor.RedX := Fixed16(0.64);
  Rec.Monitor.RedY := Fixed16(0.33);
  Rec.Monitor.GreenX := Fixed16(0.30);
  Rec.Monitor.GreenY := Fixed16(0.60);
  Rec.Monitor.BlueX := Fixed16(0.15);
  Rec.Monitor.BlueY := Fixed16(0.06);
  Rec.Monitor.WhiteX := Fixed16(0.3127);
  Rec.Monitor.WhiteY := Fixed16(0.3290);
  Rec.Monitor.Ambient := Fixed16(0.5);
  Rec.PlatformData := @Platform;
  Rec.BufferProcs := @GBufferSuite;
  Rec.ResourceProcs := @GResourceSuite;
  Rec.ProcessEvent := cbProcessEvent;
  Rec.DisplayPixels := cbDisplayPixels;
  Rec.HandleProcs := @GHandleSuite;
  Rec.FilterCase := FC;
  Rec.DummyPlaneValue := -1;
  Rec.AdvanceState := cbAdvance;
  Rec.GetPropertyOld := cbGetProp;
  Rec.SupportsPadding := 1;
  Rec.InputPadding := psPadReplicateEdge;
  Rec.OutputPadding := psPadReplicateEdge;
  Rec.MaskPadding := psPadReplicateEdge;
  Rec.InputRate := $10000;
  Rec.MaskRate := $10000;
  Rec.ColorServices := cbColorServices;
  if NPlanes = 4 then
  begin
    Rec.InLayerPlanes := 3;
    Rec.InTransparencyMask := 1;
    Rec.OutLayerPlanes := 3;
    Rec.OutTransparencyMask := 1;
    Rec.AbsLayerPlanes := 3;
    Rec.AbsTransparencyMask := 1;
  end
  else
  begin
    Rec.InNonLayerPlanes := 3;
    Rec.OutNonLayerPlanes := 3;
    Rec.AbsNonLayerPlanes := 3;
  end;
  Rec.PropertyProcs := @GPropertySuite;
  Rec.InTileHeight := Min(H, 256);
  Rec.InTileWidth := Min(W, 256);
  Rec.OutTileHeight := Rec.InTileHeight;
  Rec.OutTileWidth := Rec.InTileWidth;
  Rec.AbsTileHeight := Rec.InTileHeight;
  Rec.AbsTileWidth := Rec.InTileWidth;
  Rec.MaskTileHeight := Rec.InTileHeight;
  Rec.MaskTileWidth := Rec.InTileWidth;
  Rec.ErrorString := @ErrText[0];
  Rec.BasicSuite := @GBasicSuite;
  Rec.Depth := 8;
  if Is16 then (* hiperf *)
  begin
    Rec.ImageMode := PsModeRGB48;
    Rec.Depth := 16;
  end;
  Result := True;
end;

(* plane index -> byte offset inside TPixel (BGRA) *)
function PlaneOffset(Plane: Integer): Integer; inline;
begin
  case Plane of
    0: Result := 2;  (* red *)
    1: Result := 1;  (* green *)
    2: Result := 0;  (* blue *)
  else
    Result := 3;     (* transparency *)
  end;
end;

procedure TFilterSession.FillPlanes(const R: TPsRect16; Lo, Hi: Integer;
  Source: TRaster; Pad: Integer; var Buf: TByteBuf);
var
  RW, RH, N, X, Y, SX, SY, P, I: Integer;
  Inside: Boolean;
  Px: PByte;
begin
  RW := R.Right - R.Left;
  RH := R.Bottom - R.Top;
  N := Hi - Lo + 1;
  if Int64(RW) * RH * N > MaxBufferBytes then raise EOutOfMemory.Create('tile too large');
  SetLength(Buf, RW * RH * N);
  I := 0;
  for Y := 0 to RH - 1 do
    for X := 0 to RW - 1 do
    begin
      SX := R.Left + X;
      SY := R.Top + Y;
      Inside := (SX >= 0) and (SY >= 0) and (SX < W) and (SY < H);
      if not Inside and (Pad = psPadReplicateEdge) then
      begin
        SX := EnsureRange(SX, 0, W - 1);
        SY := EnsureRange(SY, 0, H - 1);
        Inside := True;
      end;
      if Inside then
      begin
        Px := PByte(Source.PixelPtr(SX, SY));
        for P := Lo to Hi do
        begin
          Buf[I] := PByte(NativeInt(Px) + PlaneOffset(P))^;
          Inc(I);
        end;
      end
      else
        for P := Lo to Hi do
        begin
          if (Pad >= 0) and (Pad <= 255) then Buf[I] := Pad else Buf[I] := 0;
          Inc(I);
        end;
    end;
end;

procedure TFilterSession.FillMask(const R: TPsRect16; Pad: Integer; var Buf: TByteBuf);
var
  RW, RH, X, Y, SX, SY: Integer;
begin
  RW := R.Right - R.Left;
  RH := R.Bottom - R.Top;
  if Int64(RW) * RH > MaxBufferBytes then raise EOutOfMemory.Create('tile too large');
  SetLength(Buf, RW * RH);
  for Y := 0 to RH - 1 do
    for X := 0 to RW - 1 do
    begin
      SX := R.Left + X;
      SY := R.Top + Y;
      if Pad = psPadReplicateEdge then
      begin
        SX := EnsureRange(SX, 0, W - 1);
        SY := EnsureRange(SY, 0, H - 1);
      end;
      if (SX >= 0) and (SY >= 0) and (SX < W) and (SY < H) then
        Buf[Y * RW + X] := MaskBytes[SY * W + SX]
      else if (Pad >= 0) and (Pad <= 255) then
        Buf[Y * RW + X] := Pad
      else
        Buf[Y * RW + X] := 0;
    end;
end;

(* copies the current output tile back into the working raster *)
procedure TFilterSession.FlushOut;
var
  RW, RH, N, X, Y, SX, SY, P: Integer;
  Px, B: PByte;
begin
  if Is16 then (* hiperf *)
  begin
    PsFlush16(Dst16, Src16, OutR.Left, OutR.Top, OutR.Right, OutR.Bottom, OutLo, OutHi, OutBuf16,
      OutRow div 2);
    SetLength(OutBuf16, 0);
    Exit;
  end;
  if Length(OutBuf) = 0 then Exit;
  RW := OutR.Right - OutR.Left;
  RH := OutR.Bottom - OutR.Top;
  N := OutHi - OutLo + 1;
  for Y := 0 to RH - 1 do
  begin
    SY := OutR.Top + Y;
    if (SY < 0) or (SY >= H) then Continue;
    for X := 0 to RW - 1 do
    begin
      SX := OutR.Left + X;
      if (SX < 0) or (SX >= W) then Continue;
      Px := PByte(Dst.PixelPtr(SX, SY));
      B := @OutBuf[Y * OutRow + X * N];
      for P := OutLo to OutHi do
      begin
        PByte(NativeInt(Px) + PlaneOffset(P))^ := B^;
        Inc(B);
      end;
    end;
  end;
  SetLength(OutBuf, 0);
end;

function ClampPlanes(var Lo, Hi: Integer; NPlanes: Integer): Boolean;
begin
  if Lo < 0 then Lo := 0;
  if Hi > NPlanes - 1 then Hi := NPlanes - 1;
  Result := Lo <= Hi;
end;

(* the advance-state step: store the last output tile, then fill the
   buffers the plug-in asks for now *)
function TFilterSession.Advance: PsOSErr;
var
  Lo, Hi: Integer;
begin
  Result := psNoErr;
  FlushOut;
  SetLength(InBuf, 0);
  SetLength(MaskBuf, 0);
  Rec.InData := nil;
  Rec.OutData := nil;
  Rec.MaskData := nil;
  (* input *)
  Lo := Rec.InLoPlane;
  Hi := Rec.InHiPlane;
  SetLength(InBuf16, 0); (* hiperf *)
  if Is16 and not RectEmpty16(Rec.InRect) and ClampPlanes(Lo, Hi, NPlanes) then
  begin
    (* hiperf: 16-bit samples, two bytes each *)
    PsFill16(Src16, Rec.InRect.Left, Rec.InRect.Top, Rec.InRect.Right, Rec.InRect.Bottom, Lo, Hi,
      Rec.InputPadding = psPadReplicateEdge, Rec.InputPadding, InBuf16);
    if Length(InBuf16) = 0 then SetLength(InBuf16, 1);
    Rec.InData := @InBuf16[0];
    Rec.InRowBytes := (Rec.InRect.Right - Rec.InRect.Left) * (Hi - Lo + 1) * 2;
    Rec.InColumnBytes := (Hi - Lo + 1) * 2;
    Rec.InPlaneBytes := 2;
  end
  else if not RectEmpty16(Rec.InRect) and ClampPlanes(Lo, Hi, NPlanes) then
  begin
    FillPlanes(Rec.InRect, Lo, Hi, Src, Rec.InputPadding, InBuf);
    Rec.InData := @InBuf[0];
    Rec.InRowBytes := (Rec.InRect.Right - Rec.InRect.Left) * (Hi - Lo + 1);
    Rec.InColumnBytes := Hi - Lo + 1;
    Rec.InPlaneBytes := 1;
  end;
  (* output, starting from the current working pixels *)
  Lo := Rec.OutLoPlane;
  Hi := Rec.OutHiPlane;
  if Is16 and not RectEmpty16(Rec.OutRect) and ClampPlanes(Lo, Hi, NPlanes) then
  begin
    (* hiperf: 16-bit samples; OutRow counts bytes *)
    PsFill16(Dst16, Rec.OutRect.Left, Rec.OutRect.Top, Rec.OutRect.Right, Rec.OutRect.Bottom, Lo, Hi,
      Rec.OutputPadding = psPadReplicateEdge, Rec.OutputPadding, OutBuf16);
    if Length(OutBuf16) = 0 then SetLength(OutBuf16, 1);
    OutR := Rec.OutRect;
    OutLo := Lo;
    OutHi := Hi;
    OutRow := (OutR.Right - OutR.Left) * (Hi - Lo + 1) * 2;
    Rec.OutData := @OutBuf16[0];
    Rec.OutRowBytes := OutRow;
    Rec.OutColumnBytes := (Hi - Lo + 1) * 2;
    Rec.OutPlaneBytes := 2;
  end
  else if not RectEmpty16(Rec.OutRect) and ClampPlanes(Lo, Hi, NPlanes) then
  begin
    FillPlanes(Rec.OutRect, Lo, Hi, Dst, Rec.OutputPadding, OutBuf);
    OutR := Rec.OutRect;
    OutLo := Lo;
    OutHi := Hi;
    OutRow := (OutR.Right - OutR.Left) * (Hi - Lo + 1);
    Rec.OutData := @OutBuf[0];
    Rec.OutRowBytes := OutRow;
    Rec.OutColumnBytes := Hi - Lo + 1;
    Rec.OutPlaneBytes := 1;
  end;
  (* selection mask *)
  if HasMask and not RectEmpty16(Rec.MaskRect) then
  begin
    FillMask(Rec.MaskRect, Rec.MaskPadding, MaskBuf);
    Rec.MaskData := @MaskBuf[0];
    Rec.MaskRowBytes := Rec.MaskRect.Right - Rec.MaskRect.Left;
  end;
end;

(* writes the result into the document, blended with the selection *)
procedure TFilterSession.Commit;
var
  X, Y: Integer;
  M: Byte;
  S, D, T: PPixel;
  UseMask: Boolean;
begin
  UseMask := HasMask and (Rec.AutoMask <> 0);
  Host.Undo.Push(PlugIn.Name);
  if Is16 then (* hiperf: into the 16-bit pixels, proxy rounded from them *)
  begin
    PsCommit16(Obj, Src16, Dst16, TMaskBytes(MaskBytes), UseMask);
    Host.Doc.Changed;
    Host.DocChanged;
    Exit;
  end;
  for Y := 0 to H - 1 do
  begin
    S := Src.PixelPtr(0, Y);
    D := Dst.PixelPtr(0, Y);
    T := Obj.Raster.PixelPtr(0, Y);
    for X := 0 to W - 1 do
    begin
      if UseMask then M := MaskBytes[Y * W + X] else M := 255;
      if M = 255 then T^ := D^
      else if M = 0 then T^ := S^
      else T^ := LerpPixel(S^, D^, M);
      Inc(S);
      Inc(D);
      Inc(T);
    end;
  end;
  Host.Doc.Changed;
  Host.DocChanged;
end;

(* ---------------------------------------------------------------------- *)
(* running plug-ins                                                       *)
(* ---------------------------------------------------------------------- *)

function SafeFileName(const S: string): string;
var
  I: Integer;
begin
  Result := S;
  for I := 1 to Length(Result) do
    if not CharInSet(Result[I], ['A'..'Z', 'a'..'z', '0'..'9', '-', '_', ' ', '.']) then
      Result[I] := '_';
end;

function ParamsFile(Host: TFPHost; PI: TPlugIn): string;
begin
  Result := IncludeTrailingPathDelimiter(Host.SettingsDir) + 'PlugInParams' + PathDelim +
    SafeFileName(ChangeFileExt(ExtractFileName(PI.FileName), '') + ' - ' + PI.Name) + '.bin';
end;

procedure LoadSavedParams(Host: TFPHost; PI: TPlugIn);
var
  FN: string;
  FS: TFileStream;
  N: Integer;
begin
  if PI.ParamsLoaded then Exit;
  PI.ParamsLoaded := True;
  try
    FN := ParamsFile(Host, PI);
    if not FileExists(FN) then Exit;
    FS := TFileStream.Create(FN, fmOpenRead or fmShareDenyWrite);
    try
      N := FS.Size;
      if (N <= 0) or (N > 16 * 1024 * 1024) then Exit;
      PI.Params := NewHostHandle(N);
      FS.ReadBuffer(PHostHandle(PI.Params)^.Data^, N);
    finally
      FS.Free;
    end;
  except
    PI.Params := nil;
  end;
end;

procedure StoreParams(Host: TFPHost; PI: TPlugIn);
var
  FN: string;
  FS: TFileStream;
  N: Integer;
  P: Pointer;
begin
  if PI.Params = nil then Exit;
  try
    N := HostHandleSize(PI.Params);
    P := HostHandleLock(PI.Params);
    try
      if (N <= 0) or (P = nil) then Exit;
      FN := ParamsFile(Host, PI);
      ForceDirectories(ExtractFilePath(FN));
      FS := TFileStream.Create(FN, fmCreate);
      try
        FS.WriteBuffer(P^, N);
      finally
        FS.Free;
      end;
    finally
      HostHandleUnlock(PI.Params);
    end;
  except
    (* parameters are a convenience; ignore disk errors *)
  end;
end;

function LoadPlugIn(PI: TPlugIn; out Msg: string): Boolean;
var
  E: Cardinal;
  P: Pointer;
begin
  Result := Assigned(PI.Entry);
  if Result then Exit;
  if PI.Lib = 0 then
  begin
    (* altered search path: DLLs the plug-in needs may sit next to it *)
    PI.Lib := LoadLibraryEx(PChar(PI.FileName), 0, LOAD_WITH_ALTERED_SEARCH_PATH);
    if PI.Lib = 0 then
    begin
      E := GetLastError;
      if E = ERROR_MOD_NOT_FOUND then
        Msg := Format('"%s" could not be loaded: a DLL it depends on is missing (error %d).' +
          #13#10'Old plug-ins often need their own runtime DLLs, e.g. an old C runtime,' +
          ' next to the .8bf or in the program folder.', [PI.FileName, E])
      else if E = ERROR_BAD_EXE_FORMAT then
        Msg := Format('"%s" is not a %s plug-in.', [PI.FileName, ArchText])
      else
        Msg := Format('"%s" could not be loaded (error %d: %s).',
          [PI.FileName, E, SysErrorMessage(E)]);
      Exit(False);
    end;
  end;
  P := GetProcAddress(PI.Lib, PAnsiChar(AnsiString(PI.EntryName)));
  if (P = nil) and (PI.AltEntryName <> '') then
    P := GetProcAddress(PI.Lib, PAnsiChar(AnsiString(PI.AltEntryName)));
  if P = nil then
  begin
    Msg := Format('"%s" has no entry point "%s".', [PI.FileName, PI.EntryName]);
    Exit(False);
  end;
  PI.Entry := TPsEntryFn(P);
  Result := True;
end;

function ErrorMeaning(Code: Integer): string;
begin
  case Code of
    psParamErr: Result := 'bad parameter';
    psMemFullErr: Result := 'not enough memory';
    psErrBadParameters: Result := 'bad filter parameters';
    psErrBadMode: Result := 'the plug-in does not support this image mode';
    psErrHostInsufficient: Result := 'the plug-in needs host features FMXPaint does not have';
  else
    Result := 'error ' + IntToStr(Code);
  end;
end;

type
  TArithMasks = record
    Fpu: TArithmeticExceptionMask;
{$IFDEF CPUX86}
    Sse: TArithmeticExceptionMask;
{$ENDIF}
  end;

(* C-compiled plug-ins expect all floating-point exceptions masked *)
{$WARN SYMBOL_PLATFORM OFF}
function MaskFloat: TArithMasks;
begin
  Result.Fpu := GetExceptionMask;
  SetExceptionMask(exAllArithmeticExceptions);
{$IFDEF CPUX86}
  Result.Sse := GetSSEExceptionMask;
  SetSSEExceptionMask(exAllArithmeticExceptions);
{$ENDIF}
end;

procedure RestoreFloat(const M: TArithMasks);
begin
  ClearExceptions(False);
  SetExceptionMask(M.Fpu);
{$IFDEF CPUX86}
  SetSSEExceptionMask(M.Sse);
{$ENDIF}
end;
{$WARN SYMBOL_PLATFORM ON}

(* calls one selector; False (and a message) when the plug-in failed *)
function CallSelector(S: TFilterSession; Selector: SmallInt; var Msg: string): Boolean;
var
  Res: SmallInt;
begin
  Res := psNoErr;
  S.PlugIn.Entry(Selector, @S.Rec, @S.PlugIn.Data, Res);
  (* the plug-in may have replaced its parameter handle *)
  S.PlugIn.Params := S.Rec.Parameters;
  Result := Res = psNoErr;
  if Result then Exit;
  if Res = psUserCanceled then
    Msg := ''
  else if Res > 0 then
    Msg := ''  (* the plug-in already told the user *)
  else if (Res = psErrReportString) and (S.ErrText[0] > 0) then
    Msg := Format('%s: %s', [S.PlugIn.Name, PascalStr(@S.ErrText[0], 256)])
  else
    Msg := Format('%s failed: %s.', [S.PlugIn.Name, ErrorMeaning(Res)]);
  if Res = psUserCanceled then S.Host.SetStatus(S.PlugIn.Name + ': cancelled');
end;

procedure RunPlugIn(Host: TFPHost; Index: Integer; WithDialog: Boolean);
var
  PI: TPlugIn;
  S: TFilterSession;
  Msg: string;
  FM: TArithMasks;
  Ok: Boolean;
  Guard: Integer;
begin
  if (Index < 0) or (Index >= GPlugIns.Count) then Exit;
  if Host.Doc = nil then Exit;
  if GCur <> nil then Exit;  (* no nesting *)
  PI := PlugInAt(Index);
  if not LoadPlugIn(PI, Msg) then
  begin
    ShowMessage(Msg);
    Exit;
  end;
  LoadSavedParams(Host, PI);
  S := TFilterSession.Create(Host, PI);
  try
    if not S.Setup(Msg) then
    begin
      ShowMessage(Msg);
      Exit;
    end;
    GLastIndex := Index;
    Msg := '';
    Ok := False;
    GCur := S;
    FM := MaskFloat;
    try
      try
        Host.SetStatus(PI.Name + '...');
        if WithDialog or (PI.Params = nil) then
          Ok := CallSelector(S, psSelParameters, Msg)
        else
          Ok := True;
        if Ok then Ok := CallSelector(S, psSelPrepare, Msg);
        if Ok then
        begin
          Ok := CallSelector(S, psSelStart, Msg);
          if Ok then
          begin
            S.Advance;
            Guard := 0;
            while Ok and not (RectEmpty16(S.Rec.InRect) and RectEmpty16(S.Rec.OutRect) and
              RectEmpty16(S.Rec.MaskRect)) do
            begin
              Inc(Guard);
              if (cbAbort <> 0) or (Guard > 10000000) then
              begin
                Ok := False;
                Host.SetStatus(PI.Name + ': cancelled');
                Break;
              end;
              Ok := CallSelector(S, psSelContinue, Msg);
              if Ok then S.Advance;
            end;
            (* finish is always called once start succeeded *)
            if Ok then
              Ok := CallSelector(S, psSelFinish, Msg)
            else
              CallSelector(S, psSelFinish, Msg);
          end;
        end;
      except
        on E: Exception do
        begin
          Ok := False;
          Msg := Format('%s crashed (%s: %s). The image was not changed.' + #13#10 +
            'Save your work: the plug-in may have left FMXPaint unstable.',
            [PI.Name, E.ClassName, E.Message]);
        end;
      end;
    finally
      RestoreFloat(FM);
      GCur := nil;
      FreeAllBuffers;
      SetLength(S.InBuf, 0);
      SetLength(S.OutBuf, 0);
      SetLength(S.MaskBuf, 0);
    end;
    if Ok then
    begin
      S.Commit;
      StoreParams(Host, PI);
      (* ---- hiperf ---- *)
      if S.Is16 then Host.SetStatus(PI.Name + ' applied at 16 bits per channel')
      else if HiDocIs16(Host.Doc) then
        Host.SetStatus(PI.Name + ' applied at 8 bits: this plug-in does not take 16-bit images, ' +
          'so the pixels it changed lost their extra precision')
      else
      (* ---- end hiperf ---- *)
      Host.SetStatus(PI.Name + ' applied');
    end
    else if Msg <> '' then
      ShowMessage(Msg);
  finally
    S.Free;
  end;
end;

procedure ShowPlugInAbout(Host: TFPHost; Index: Integer);
var
  PI: TPlugIn;
  Msg: string;
  About: TPsAboutRec;
  Plat: TPsPlatform;
  Res: SmallInt;
  FM: TArithMasks;
begin
  PI := PlugInAt(Index);
  if not LoadPlugIn(PI, Msg) then
  begin
    ShowMessage(Msg);
    Exit;
  end;
  FillChar(About, SizeOf(About), 0);
  Plat.Wnd := 0;
  try
    if (Host.MainForm <> nil) and (Host.MainForm.Handle <> nil) then
      Plat.Wnd := NativeInt(WindowHandleToPlatform(Host.MainForm.Handle).Wnd);
  except
  end;
  About.PlatformData := @Plat;
  About.BasicSuite := @GBasicSuite;
  Res := psNoErr;
  FM := MaskFloat;
  try
    try
      PI.Entry(psSelAbout, @About, @PI.Data, Res);
    except
      on E: Exception do
        Msg := Format('%s crashed while showing its about box (%s).', [PI.Name, E.Message]);
    end;
  finally
    RestoreFloat(FM);
  end;
  if Msg <> '' then ShowMessage(Msg)
  else if (Res <> psNoErr) and (Res <> psUserCanceled) and (Res < 0) then
    ShowMessage(Format('%s has no about box (%s).', [PI.Name, ErrorMeaning(Res)]));
end;

procedure RunSlot(Host: TFPHost; Slot: Integer);
begin
  RunPlugIn(Host, Slot, True);
end;

(* one command procedure per filter: the command record carries no data *)
procedure Slot0(H: TFPHost); begin RunSlot(H, 0); end;
procedure Slot1(H: TFPHost); begin RunSlot(H, 1); end;
procedure Slot2(H: TFPHost); begin RunSlot(H, 2); end;
procedure Slot3(H: TFPHost); begin RunSlot(H, 3); end;
procedure Slot4(H: TFPHost); begin RunSlot(H, 4); end;
procedure Slot5(H: TFPHost); begin RunSlot(H, 5); end;
procedure Slot6(H: TFPHost); begin RunSlot(H, 6); end;
procedure Slot7(H: TFPHost); begin RunSlot(H, 7); end;
procedure Slot8(H: TFPHost); begin RunSlot(H, 8); end;
procedure Slot9(H: TFPHost); begin RunSlot(H, 9); end;
procedure Slot10(H: TFPHost); begin RunSlot(H, 10); end;
procedure Slot11(H: TFPHost); begin RunSlot(H, 11); end;
procedure Slot12(H: TFPHost); begin RunSlot(H, 12); end;
procedure Slot13(H: TFPHost); begin RunSlot(H, 13); end;
procedure Slot14(H: TFPHost); begin RunSlot(H, 14); end;
procedure Slot15(H: TFPHost); begin RunSlot(H, 15); end;
procedure Slot16(H: TFPHost); begin RunSlot(H, 16); end;
procedure Slot17(H: TFPHost); begin RunSlot(H, 17); end;
procedure Slot18(H: TFPHost); begin RunSlot(H, 18); end;
procedure Slot19(H: TFPHost); begin RunSlot(H, 19); end;
procedure Slot20(H: TFPHost); begin RunSlot(H, 20); end;
procedure Slot21(H: TFPHost); begin RunSlot(H, 21); end;
procedure Slot22(H: TFPHost); begin RunSlot(H, 22); end;
procedure Slot23(H: TFPHost); begin RunSlot(H, 23); end;
procedure Slot24(H: TFPHost); begin RunSlot(H, 24); end;
procedure Slot25(H: TFPHost); begin RunSlot(H, 25); end;
procedure Slot26(H: TFPHost); begin RunSlot(H, 26); end;
procedure Slot27(H: TFPHost); begin RunSlot(H, 27); end;
procedure Slot28(H: TFPHost); begin RunSlot(H, 28); end;
procedure Slot29(H: TFPHost); begin RunSlot(H, 29); end;
procedure Slot30(H: TFPHost); begin RunSlot(H, 30); end;
procedure Slot31(H: TFPHost); begin RunSlot(H, 31); end;
procedure Slot32(H: TFPHost); begin RunSlot(H, 32); end;
procedure Slot33(H: TFPHost); begin RunSlot(H, 33); end;
procedure Slot34(H: TFPHost); begin RunSlot(H, 34); end;
procedure Slot35(H: TFPHost); begin RunSlot(H, 35); end;
procedure Slot36(H: TFPHost); begin RunSlot(H, 36); end;
procedure Slot37(H: TFPHost); begin RunSlot(H, 37); end;
procedure Slot38(H: TFPHost); begin RunSlot(H, 38); end;
procedure Slot39(H: TFPHost); begin RunSlot(H, 39); end;
procedure Slot40(H: TFPHost); begin RunSlot(H, 40); end;
procedure Slot41(H: TFPHost); begin RunSlot(H, 41); end;
procedure Slot42(H: TFPHost); begin RunSlot(H, 42); end;
procedure Slot43(H: TFPHost); begin RunSlot(H, 43); end;
procedure Slot44(H: TFPHost); begin RunSlot(H, 44); end;
procedure Slot45(H: TFPHost); begin RunSlot(H, 45); end;
procedure Slot46(H: TFPHost); begin RunSlot(H, 46); end;
procedure Slot47(H: TFPHost); begin RunSlot(H, 47); end;
procedure Slot48(H: TFPHost); begin RunSlot(H, 48); end;
procedure Slot49(H: TFPHost); begin RunSlot(H, 49); end;
procedure Slot50(H: TFPHost); begin RunSlot(H, 50); end;
procedure Slot51(H: TFPHost); begin RunSlot(H, 51); end;
procedure Slot52(H: TFPHost); begin RunSlot(H, 52); end;
procedure Slot53(H: TFPHost); begin RunSlot(H, 53); end;
procedure Slot54(H: TFPHost); begin RunSlot(H, 54); end;
procedure Slot55(H: TFPHost); begin RunSlot(H, 55); end;
procedure Slot56(H: TFPHost); begin RunSlot(H, 56); end;
procedure Slot57(H: TFPHost); begin RunSlot(H, 57); end;
procedure Slot58(H: TFPHost); begin RunSlot(H, 58); end;
procedure Slot59(H: TFPHost); begin RunSlot(H, 59); end;
procedure Slot60(H: TFPHost); begin RunSlot(H, 60); end;
procedure Slot61(H: TFPHost); begin RunSlot(H, 61); end;
procedure Slot62(H: TFPHost); begin RunSlot(H, 62); end;
procedure Slot63(H: TFPHost); begin RunSlot(H, 63); end;
procedure Slot64(H: TFPHost); begin RunSlot(H, 64); end;
procedure Slot65(H: TFPHost); begin RunSlot(H, 65); end;
procedure Slot66(H: TFPHost); begin RunSlot(H, 66); end;
procedure Slot67(H: TFPHost); begin RunSlot(H, 67); end;
procedure Slot68(H: TFPHost); begin RunSlot(H, 68); end;
procedure Slot69(H: TFPHost); begin RunSlot(H, 69); end;
procedure Slot70(H: TFPHost); begin RunSlot(H, 70); end;
procedure Slot71(H: TFPHost); begin RunSlot(H, 71); end;
procedure Slot72(H: TFPHost); begin RunSlot(H, 72); end;
procedure Slot73(H: TFPHost); begin RunSlot(H, 73); end;
procedure Slot74(H: TFPHost); begin RunSlot(H, 74); end;
procedure Slot75(H: TFPHost); begin RunSlot(H, 75); end;
procedure Slot76(H: TFPHost); begin RunSlot(H, 76); end;
procedure Slot77(H: TFPHost); begin RunSlot(H, 77); end;
procedure Slot78(H: TFPHost); begin RunSlot(H, 78); end;
procedure Slot79(H: TFPHost); begin RunSlot(H, 79); end;
procedure Slot80(H: TFPHost); begin RunSlot(H, 80); end;
procedure Slot81(H: TFPHost); begin RunSlot(H, 81); end;
procedure Slot82(H: TFPHost); begin RunSlot(H, 82); end;
procedure Slot83(H: TFPHost); begin RunSlot(H, 83); end;
procedure Slot84(H: TFPHost); begin RunSlot(H, 84); end;
procedure Slot85(H: TFPHost); begin RunSlot(H, 85); end;
procedure Slot86(H: TFPHost); begin RunSlot(H, 86); end;
procedure Slot87(H: TFPHost); begin RunSlot(H, 87); end;
procedure Slot88(H: TFPHost); begin RunSlot(H, 88); end;
procedure Slot89(H: TFPHost); begin RunSlot(H, 89); end;
procedure Slot90(H: TFPHost); begin RunSlot(H, 90); end;
procedure Slot91(H: TFPHost); begin RunSlot(H, 91); end;
procedure Slot92(H: TFPHost); begin RunSlot(H, 92); end;
procedure Slot93(H: TFPHost); begin RunSlot(H, 93); end;
procedure Slot94(H: TFPHost); begin RunSlot(H, 94); end;
procedure Slot95(H: TFPHost); begin RunSlot(H, 95); end;
procedure Slot96(H: TFPHost); begin RunSlot(H, 96); end;
procedure Slot97(H: TFPHost); begin RunSlot(H, 97); end;
procedure Slot98(H: TFPHost); begin RunSlot(H, 98); end;
procedure Slot99(H: TFPHost); begin RunSlot(H, 99); end;
procedure Slot100(H: TFPHost); begin RunSlot(H, 100); end;
procedure Slot101(H: TFPHost); begin RunSlot(H, 101); end;
procedure Slot102(H: TFPHost); begin RunSlot(H, 102); end;
procedure Slot103(H: TFPHost); begin RunSlot(H, 103); end;
procedure Slot104(H: TFPHost); begin RunSlot(H, 104); end;
procedure Slot105(H: TFPHost); begin RunSlot(H, 105); end;
procedure Slot106(H: TFPHost); begin RunSlot(H, 106); end;
procedure Slot107(H: TFPHost); begin RunSlot(H, 107); end;
procedure Slot108(H: TFPHost); begin RunSlot(H, 108); end;
procedure Slot109(H: TFPHost); begin RunSlot(H, 109); end;
procedure Slot110(H: TFPHost); begin RunSlot(H, 110); end;
procedure Slot111(H: TFPHost); begin RunSlot(H, 111); end;
procedure Slot112(H: TFPHost); begin RunSlot(H, 112); end;
procedure Slot113(H: TFPHost); begin RunSlot(H, 113); end;
procedure Slot114(H: TFPHost); begin RunSlot(H, 114); end;
procedure Slot115(H: TFPHost); begin RunSlot(H, 115); end;
procedure Slot116(H: TFPHost); begin RunSlot(H, 116); end;
procedure Slot117(H: TFPHost); begin RunSlot(H, 117); end;
procedure Slot118(H: TFPHost); begin RunSlot(H, 118); end;
procedure Slot119(H: TFPHost); begin RunSlot(H, 119); end;
procedure Slot120(H: TFPHost); begin RunSlot(H, 120); end;
procedure Slot121(H: TFPHost); begin RunSlot(H, 121); end;
procedure Slot122(H: TFPHost); begin RunSlot(H, 122); end;
procedure Slot123(H: TFPHost); begin RunSlot(H, 123); end;
procedure Slot124(H: TFPHost); begin RunSlot(H, 124); end;
procedure Slot125(H: TFPHost); begin RunSlot(H, 125); end;
procedure Slot126(H: TFPHost); begin RunSlot(H, 126); end;
procedure Slot127(H: TFPHost); begin RunSlot(H, 127); end;
procedure Slot128(H: TFPHost); begin RunSlot(H, 128); end;
procedure Slot129(H: TFPHost); begin RunSlot(H, 129); end;
procedure Slot130(H: TFPHost); begin RunSlot(H, 130); end;
procedure Slot131(H: TFPHost); begin RunSlot(H, 131); end;
procedure Slot132(H: TFPHost); begin RunSlot(H, 132); end;
procedure Slot133(H: TFPHost); begin RunSlot(H, 133); end;
procedure Slot134(H: TFPHost); begin RunSlot(H, 134); end;
procedure Slot135(H: TFPHost); begin RunSlot(H, 135); end;
procedure Slot136(H: TFPHost); begin RunSlot(H, 136); end;
procedure Slot137(H: TFPHost); begin RunSlot(H, 137); end;
procedure Slot138(H: TFPHost); begin RunSlot(H, 138); end;
procedure Slot139(H: TFPHost); begin RunSlot(H, 139); end;
procedure Slot140(H: TFPHost); begin RunSlot(H, 140); end;
procedure Slot141(H: TFPHost); begin RunSlot(H, 141); end;
procedure Slot142(H: TFPHost); begin RunSlot(H, 142); end;
procedure Slot143(H: TFPHost); begin RunSlot(H, 143); end;
procedure Slot144(H: TFPHost); begin RunSlot(H, 144); end;
procedure Slot145(H: TFPHost); begin RunSlot(H, 145); end;
procedure Slot146(H: TFPHost); begin RunSlot(H, 146); end;
procedure Slot147(H: TFPHost); begin RunSlot(H, 147); end;
procedure Slot148(H: TFPHost); begin RunSlot(H, 148); end;
procedure Slot149(H: TFPHost); begin RunSlot(H, 149); end;
procedure Slot150(H: TFPHost); begin RunSlot(H, 150); end;
procedure Slot151(H: TFPHost); begin RunSlot(H, 151); end;
procedure Slot152(H: TFPHost); begin RunSlot(H, 152); end;
procedure Slot153(H: TFPHost); begin RunSlot(H, 153); end;
procedure Slot154(H: TFPHost); begin RunSlot(H, 154); end;
procedure Slot155(H: TFPHost); begin RunSlot(H, 155); end;
procedure Slot156(H: TFPHost); begin RunSlot(H, 156); end;
procedure Slot157(H: TFPHost); begin RunSlot(H, 157); end;
procedure Slot158(H: TFPHost); begin RunSlot(H, 158); end;
procedure Slot159(H: TFPHost); begin RunSlot(H, 159); end;
procedure Slot160(H: TFPHost); begin RunSlot(H, 160); end;
procedure Slot161(H: TFPHost); begin RunSlot(H, 161); end;
procedure Slot162(H: TFPHost); begin RunSlot(H, 162); end;
procedure Slot163(H: TFPHost); begin RunSlot(H, 163); end;
procedure Slot164(H: TFPHost); begin RunSlot(H, 164); end;
procedure Slot165(H: TFPHost); begin RunSlot(H, 165); end;
procedure Slot166(H: TFPHost); begin RunSlot(H, 166); end;
procedure Slot167(H: TFPHost); begin RunSlot(H, 167); end;
procedure Slot168(H: TFPHost); begin RunSlot(H, 168); end;
procedure Slot169(H: TFPHost); begin RunSlot(H, 169); end;
procedure Slot170(H: TFPHost); begin RunSlot(H, 170); end;
procedure Slot171(H: TFPHost); begin RunSlot(H, 171); end;
procedure Slot172(H: TFPHost); begin RunSlot(H, 172); end;
procedure Slot173(H: TFPHost); begin RunSlot(H, 173); end;
procedure Slot174(H: TFPHost); begin RunSlot(H, 174); end;
procedure Slot175(H: TFPHost); begin RunSlot(H, 175); end;
procedure Slot176(H: TFPHost); begin RunSlot(H, 176); end;
procedure Slot177(H: TFPHost); begin RunSlot(H, 177); end;
procedure Slot178(H: TFPHost); begin RunSlot(H, 178); end;
procedure Slot179(H: TFPHost); begin RunSlot(H, 179); end;
procedure Slot180(H: TFPHost); begin RunSlot(H, 180); end;
procedure Slot181(H: TFPHost); begin RunSlot(H, 181); end;
procedure Slot182(H: TFPHost); begin RunSlot(H, 182); end;
procedure Slot183(H: TFPHost); begin RunSlot(H, 183); end;
procedure Slot184(H: TFPHost); begin RunSlot(H, 184); end;
procedure Slot185(H: TFPHost); begin RunSlot(H, 185); end;
procedure Slot186(H: TFPHost); begin RunSlot(H, 186); end;
procedure Slot187(H: TFPHost); begin RunSlot(H, 187); end;
procedure Slot188(H: TFPHost); begin RunSlot(H, 188); end;
procedure Slot189(H: TFPHost); begin RunSlot(H, 189); end;
procedure Slot190(H: TFPHost); begin RunSlot(H, 190); end;
procedure Slot191(H: TFPHost); begin RunSlot(H, 191); end;
procedure Slot192(H: TFPHost); begin RunSlot(H, 192); end;
procedure Slot193(H: TFPHost); begin RunSlot(H, 193); end;
procedure Slot194(H: TFPHost); begin RunSlot(H, 194); end;
procedure Slot195(H: TFPHost); begin RunSlot(H, 195); end;
procedure Slot196(H: TFPHost); begin RunSlot(H, 196); end;
procedure Slot197(H: TFPHost); begin RunSlot(H, 197); end;
procedure Slot198(H: TFPHost); begin RunSlot(H, 198); end;
procedure Slot199(H: TFPHost); begin RunSlot(H, 199); end;

const
  SlotProcs: array[0..MaxSlots - 1] of TFPCommandProc = (
    Slot0, Slot1, Slot2, Slot3, Slot4, Slot5, Slot6, Slot7, Slot8, Slot9,
    Slot10, Slot11, Slot12, Slot13, Slot14, Slot15, Slot16, Slot17, Slot18, Slot19,
    Slot20, Slot21, Slot22, Slot23, Slot24, Slot25, Slot26, Slot27, Slot28, Slot29,
    Slot30, Slot31, Slot32, Slot33, Slot34, Slot35, Slot36, Slot37, Slot38, Slot39,
    Slot40, Slot41, Slot42, Slot43, Slot44, Slot45, Slot46, Slot47, Slot48, Slot49,
    Slot50, Slot51, Slot52, Slot53, Slot54, Slot55, Slot56, Slot57, Slot58, Slot59,
    Slot60, Slot61, Slot62, Slot63, Slot64, Slot65, Slot66, Slot67, Slot68, Slot69,
    Slot70, Slot71, Slot72, Slot73, Slot74, Slot75, Slot76, Slot77, Slot78, Slot79,
    Slot80, Slot81, Slot82, Slot83, Slot84, Slot85, Slot86, Slot87, Slot88, Slot89,
    Slot90, Slot91, Slot92, Slot93, Slot94, Slot95, Slot96, Slot97, Slot98, Slot99,
    Slot100, Slot101, Slot102, Slot103, Slot104, Slot105, Slot106, Slot107, Slot108, Slot109,
    Slot110, Slot111, Slot112, Slot113, Slot114, Slot115, Slot116, Slot117, Slot118, Slot119,
    Slot120, Slot121, Slot122, Slot123, Slot124, Slot125, Slot126, Slot127, Slot128, Slot129,
    Slot130, Slot131, Slot132, Slot133, Slot134, Slot135, Slot136, Slot137, Slot138, Slot139,
    Slot140, Slot141, Slot142, Slot143, Slot144, Slot145, Slot146, Slot147, Slot148, Slot149,
    Slot150, Slot151, Slot152, Slot153, Slot154, Slot155, Slot156, Slot157, Slot158, Slot159,
    Slot160, Slot161, Slot162, Slot163, Slot164, Slot165, Slot166, Slot167, Slot168, Slot169,
    Slot170, Slot171, Slot172, Slot173, Slot174, Slot175, Slot176, Slot177, Slot178, Slot179,
    Slot180, Slot181, Slot182, Slot183, Slot184, Slot185, Slot186, Slot187, Slot188, Slot189,
    Slot190, Slot191, Slot192, Slot193, Slot194, Slot195, Slot196, Slot197, Slot198, Slot199);

(* ---------------------------------------------------------------------- *)
(* dialogs and commands                                                   *)
(* ---------------------------------------------------------------------- *)

type
  TFolderDlg = class(TForm)
  public
    Folders: TMemo;
    procedure AddClick(Sender: TObject);
  end;

procedure TFolderDlg.AddClick(Sender: TObject);
var
  Dir: string;
begin
  Dir := '';
  if SelectDirectory('Plug-in folder', '', Dir) and (Dir <> '') then
    Folders.Lines.Add(Dir);
end;

function AddLabel(F: TForm; const S: string; X, Y, W: Single): TLabel;
begin
  Result := TLabel.Create(F);
  Result.Parent := F;
  Result.SetBounds(X, Y, W, 22);
  Result.Text := S;
end;

function AddBtn(F: TForm; const S: string; X, Y, W: Single; MR: TModalResult): TButton;
begin
  Result := TButton.Create(F);
  Result.Parent := F;
  Result.SetBounds(X, Y, W, 28);
  Result.Text := S;
  Result.ModalResult := MR;
end;

procedure CmdFolders(Host: TFPHost);
var
  F: TFolderDlg;
  LogMemo: TMemo;
  List: TStringList;
  B: TButton;
begin
  F := TFolderDlg.CreateNew(nil);
  List := TStringList.Create;
  try
    F.Caption := 'Plug-in Folders';
    F.BorderStyle := TFmxFormBorderStyle.Single;
    F.Position := TFormPosition.MainFormCenter;
    F.ClientWidth := 620;
    F.ClientHeight := 480;
    AddLabel(F, Format('Folders searched for %s filter plug-ins (*.8bf), one per line;' +
      ' sub-folders are searched too:', [ArchText]), 12, 8, 596);
    F.Folders := TMemo.Create(F);
    F.Folders.Parent := F;
    F.Folders.SetBounds(12, 34, 490, 110);
    ReadFolders(Host.SettingsDir, List);
    F.Folders.Lines.Assign(List);
    B := AddBtn(F, 'Add Folder...', 512, 34, 96, mrNone);
    B.OnClick := F.AddClick;
    AddLabel(F, 'Result of the scan at startup:', 12, 154, 596);
    LogMemo := TMemo.Create(F);
    LogMemo.Parent := F;
    LogMemo.SetBounds(12, 178, 596, 220);
    LogMemo.ReadOnly := True;
    LogMemo.Lines.Assign(GLog);
    AddLabel(F, 'Changes take effect the next time FMXPaint starts.', 12, 406, 596);
    B := AddBtn(F, 'OK', 430, 440, 85, mrOk);
    B.Default := True;
    B := AddBtn(F, 'Cancel', 523, 440, 85, mrCancel);
    B.Cancel := True;
    if F.ShowModal = mrOk then
    begin
      WriteFolders(Host.SettingsDir, F.Folders.Lines);
      Host.SetStatus('Plug-in folders saved; restart FMXPaint to load them');
    end;
  finally
    List.Free;
    F.Free;
  end;
end;

procedure CmdRescan(Host: TFPHost);
var
  Saved: TList;
  SavedLog: TStringList;
  Found, I: Integer;
  Report: string;
begin
  (* scan into fresh lists, keep the registered ones untouched *)
  Saved := GPlugIns;
  SavedLog := GLog;
  GPlugIns := TList.Create;
  GLog := TStringList.Create;
  try
    ScanAll(Host.SettingsDir);
    Found := GPlugIns.Count;
    Report := GLog.Text;
  finally
    for I := 0 to GPlugIns.Count - 1 do TObject(GPlugIns[I]).Free;
    GPlugIns.Free;
    GLog.Free;
    GPlugIns := Saved;
    GLog := SavedLog;
  end;
  GLog.Text := Report;
  ShowMessage(Format('Found %d filter plug-in(s); %d are in the menu now.' + #13#10 +
    'Restart FMXPaint to update the Plug-in Filters menu.' + #13#10 +
    'Effects > Plug-in Filters > Plug-in Folders... shows the scan log.',
    [Found, Min(GPlugIns.Count, MaxSlots)]));
end;

procedure CmdRepeat(Host: TFPHost);
begin
  if GLastIndex < 0 then
  begin
    Host.SetStatus('No plug-in filter has been run yet');
    Exit;
  end;
  RunPlugIn(Host, GLastIndex, False);
end;

procedure CmdAbout(Host: TFPHost);
var
  F: TForm;
  LB: TListBox;
  I: Integer;
  B: TButton;
begin
  if GPlugIns.Count = 0 then
  begin
    ShowMessage('No filter plug-ins were found.' + #13#10 +
      'Use Effects > Plug-in Filters > Plug-in Folders... to add folders.');
    Exit;
  end;
  F := TForm.CreateNew(nil);
  try
    F.Caption := 'About Plug-in';
    F.BorderStyle := TFmxFormBorderStyle.Single;
    F.Position := TFormPosition.MainFormCenter;
    F.ClientWidth := 420;
    F.ClientHeight := 360;
    AddLabel(F, 'Choose a plug-in:', 12, 8, 396);
    LB := TListBox.Create(F);
    LB.Parent := F;
    LB.SetBounds(12, 34, 396, 272);
    for I := 0 to Min(GPlugIns.Count, MaxSlots) - 1 do
      LB.Items.Add(PlugInAt(I).Caption);
    LB.ItemIndex := 0;
    B := AddBtn(F, 'About', 230, 320, 85, mrOk);
    B.Default := True;
    B := AddBtn(F, 'Close', 323, 320, 85, mrCancel);
    B.Cancel := True;
    if (F.ShowModal = mrOk) and (LB.ItemIndex >= 0) then
    begin
      I := LB.ItemIndex;
      F.Free;
      F := nil;
      ShowPlugInAbout(Host, I);
    end;
  finally
    F.Free;
  end;
end;

(* ---------------------------------------------------------------------- *)

function PlugInFilterCount: Integer;
begin
  Result := GPlugIns.Count;
end;

function PlugInFilterCaption(Index: Integer): string;
begin
  Result := PlugInAt(Index).Caption;
end;

function PlugInFilterFile(Index: Integer): string;
begin
  Result := PlugInAt(Index).FileName;
end;

function PlugInScanLog: string;
begin
  Result := GLog.Text;
end;

procedure InitSuites;
begin
  GBufferSuite.Version := 2;
  GBufferSuite.Count := 5;
  GBufferSuite.Allocate := cbBufAlloc;
  GBufferSuite.Lock := cbBufLock;
  GBufferSuite.Unlock := cbBufUnlock;
  GBufferSuite.Free := cbBufFree;
  GBufferSuite.Space := cbBufSpace;

  GHandleSuite.Version := 1;
  GHandleSuite.Count := 8;
  GHandleSuite.NewH := cbHNew;
  GHandleSuite.DisposeH := cbHDispose;
  GHandleSuite.GetSize := cbHGetSize;
  GHandleSuite.SetSize := cbHSetSize;
  GHandleSuite.LockH := cbHLock;
  GHandleSuite.UnlockH := cbHUnlock;
  GHandleSuite.RecoverSpace := cbHRecover;
  GHandleSuite.DisposeRegular := cbHDispose;

  GResourceSuite.Version := 3;
  GResourceSuite.Count := 4;
  GResourceSuite.CountRes := cbResCount;
  GResourceSuite.GetRes := cbResGet;
  GResourceSuite.DeleteRes := cbResDelete;
  GResourceSuite.AddRes := cbResAdd;

  GPropertySuite.Version := 1;
  GPropertySuite.Count := 2;
  GPropertySuite.GetProp := cbGetProp;
  GPropertySuite.SetProp := cbSetProp;

  GBasicSuite.Acquire := cbSpAcquire;
  GBasicSuite.Release := cbSpRelease;
  GBasicSuite.IsEqual := cbSpIsEqual;
  GBasicSuite.AllocBlock := cbSpAlloc;
  GBasicSuite.FreeBlock := cbSpFree;
  GBasicSuite.ReallocBlock := cbSpRealloc;
  GBasicSuite.Undefined := cbSpUndefined;
end;

procedure Startup;
var
  I: Integer;
  Dir: string;
begin
  InitSuites;
  try
    Dir := DefaultPlugInSettingsDir;
    ScanAll(Dir);
    try
      ForceDirectories(Dir);
      GLog.SaveToFile(IncludeTrailingPathDelimiter(Dir) + 'plugins.log');
    except
    end;
  except
    on E: Exception do Log('Plug-in scan stopped: ' + E.Message);
  end;
  for I := 0 to Min(GPlugIns.Count, MaxSlots) - 1 do
    RegisterCommand('Effects', SubMenuName, PlugInAt(I).Caption, 0, fnDoc, SlotProcs[I]);
  if GPlugIns.Count > MaxSlots then
    Log(Format('Only the first %d filters are in the menu.', [MaxSlots]));
  RegisterCommand('Effects', SubMenuName, 'Repeat Last Plug-in', 0, fnDoc, CmdRepeat);
  RegisterCommand('Effects', SubMenuName, 'About Plug-in...', 0, fnNone, CmdAbout);
  RegisterCommand('Effects', SubMenuName, 'Plug-in Folders...', 0, fnNone, CmdFolders);
  RegisterCommand('Effects', SubMenuName, 'Rescan', 0, fnNone, CmdRescan);
end;

procedure Shutdown;
var
  I: Integer;
  PI: TPlugIn;
begin
  for I := 0 to GPlugIns.Count - 1 do
  begin
    PI := PlugInAt(I);
    (* plug-in libraries stay loaded until the process ends: unloading
       old plug-ins during shutdown is a common source of crashes *)
    PI.Free;
  end;
  GPlugIns.Free;
  for I := 0 to GHandles.Count - 1 do
  begin
    FreeMem(PHostHandle(GHandles[I])^.Data);
    Dispose(PHostHandle(GHandles[I]));
  end;
  GHandles.Free;
  FreeAllBuffers;
  GBuffers.Free;
  GLog.Free;
end;

{$ELSE}

(* not Windows: no plug-in support *)

function PlugInFilterCount: Integer;
begin
  Result := 0;
end;

function PlugInFilterCaption(Index: Integer): string;
begin
  Result := '';
end;

function PlugInFilterFile(Index: Integer): string;
begin
  Result := '';
end;

function PlugInScanLog: string;
begin
  Result := '';
end;

function DefaultPlugInSettingsDir: string;
begin
  Result := '';
end;

{$ENDIF}

initialization
{$IFDEF MSWINDOWS}
  GPlugIns := TList.Create;
  GLog := TStringList.Create;
  GHandles := TList.Create;
  GBuffers := TList.Create;
  Startup;
{$ENDIF}

finalization
{$IFDEF MSWINDOWS}
  Shutdown;
{$ENDIF}

end.
