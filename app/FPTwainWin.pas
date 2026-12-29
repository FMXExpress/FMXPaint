unit FPTwainWin;

(*
  FMXPaint - TWAIN on Windows: loading the source manager, global memory,
  and the message pump that feeds the protocol code in ImgTwain.

  Source manager: TWAINDSM.dll (the TWAIN 2.x DSM, installed by scanner
  drivers in 32- and 64-bit builds); a 32-bit FMXPaint falls back to the
  legacy twain_32.dll from the Windows folder. Neither is shipped with
  FMXPaint.

  While a source is enabled the pump runs its own GetMessage loop on the
  main thread: every message is offered to the source (MSG_PROCESSEVENT)
  and the rest are translated and dispatched as usual, so the FMX window
  keeps painting. The main window is disabled meanwhile, so no menu
  command can run in the middle of a scan. A 250 ms thread timer keeps the
  loop awake for the "no response" timeout and for TWAIN 2 callbacks,
  which also post a WM_NULL to wake it.

  On other platforms the unit compiles to the "not available" answers.
*)

interface

uses
  System.SysUtils, System.Classes,
  ImgCore, ImgAcquire, ImgTwain;

(* True when a TWAIN source manager can be loaded; otherwise Reason says why *)
function TwainAvailable(out Reason: string): Boolean;
(* the installed TWAIN sources; empty with Reason when none or no DSM *)
function TwainSourcesWin(ParentWnd: NativeUInt; out Reason: string): TTwainSourceArray;
(* a whole TWAIN acquisition into Pages. Raises EAcquireError. *)
function TwainAcquireWin(ParentWnd: NativeUInt; const S: TAcquireSettings; ShowUI: Boolean;
  Pages: TAcquiredPages; out Msg: string): TAcquireOutcome;

implementation

{$IFDEF MSWINDOWS}

uses
  Winapi.Windows, Winapi.Messages;

var
  GDsmLib: HMODULE = 0;
  GDsmEntry: TDSMEntryProc = nil;
  GDsmName: string = '';

function GlobalAllocStd(Size: TW_UINT32): TW_HANDLE; stdcall;
begin
  Result := TW_HANDLE(GlobalAlloc(GHND, Size));
end;

procedure GlobalFreeStd(H: TW_HANDLE); stdcall;
begin
  if H <> nil then GlobalFree(HGLOBAL(H));
end;

function GlobalLockStd(H: TW_HANDLE): TW_MEMREF; stdcall;
begin
  Result := GlobalLock(HGLOBAL(H));
end;

procedure GlobalUnlockStd(H: TW_HANDLE); stdcall;
begin
  GlobalUnlock(HGLOBAL(H));
end;

function WinMemFuncs: TTwainMemFuncs;
begin
  Result.Alloc := GlobalAllocStd;
  Result.Free := GlobalFreeStd;
  Result.Lock := GlobalLockStd;
  Result.Unlock := GlobalUnlockStd;
end;

function LoadDsm(out Reason: string): Boolean;
const
  Names: array[0..1] of string = ('TWAINDSM.dll', 'twain_32.dll');
var
  I, Last: Integer;
  H: HMODULE;
  P: Pointer;
  OldMode: UINT;
begin
  Reason := '';
  if Assigned(GDsmEntry) then Exit(True);
  {$IFDEF CPUX64}
  Last := 0;   (* twain_32.dll is 32-bit only *)
  {$ELSE}
  Last := 1;
  {$ENDIF}
  OldMode := SetErrorMode(SEM_FAILCRITICALERRORS or SEM_NOOPENFILEERRORBOX);
  try
    for I := 0 to Last do
    begin
      H := LoadLibrary(PChar(Names[I]));
      if H = 0 then Continue;
      P := GetProcAddress(H, 'DSM_Entry');
      if P = nil then
      begin
        FreeLibrary(H);
        Continue;
      end;
      GDsmLib := H;
      GDsmEntry := TDSMEntryProc(P);
      GDsmName := Names[I];
      Exit(True);
    end;
  finally
    SetErrorMode(OldMode);
  end;
  {$IFDEF CPUX64}
  Reason := 'No 64-bit TWAIN source manager (TWAINDSM.dll) is installed. It comes with ' +
    'TWAIN scanner drivers, or from twain.org.';
  {$ELSE}
  Reason := 'No TWAIN source manager (TWAINDSM.dll or twain_32.dll) is installed.';
  {$ENDIF}
  Result := False;
end;

function TwainAvailable(out Reason: string): Boolean;
begin
  Result := LoadDsm(Reason);
end;

type
  TWinPump = class(TTwainPump)
  private
    FMsg: TMsg;
    FStart: Cardinal;
    FTimer: UINT_PTR;
    FQuit: Boolean;
  public
    constructor Create;
    destructor Destroy; override;
    function WaitMessage(out Msg: Pointer): Boolean; override;
    procedure DispatchMessage(Msg: Pointer); override;
    function ElapsedMs: Cardinal; override;
    procedure Wake;
  end;

constructor TWinPump.Create;
begin
  inherited Create;
  FStart := GetTickCount;
  FTimer := SetTimer(0, 0, 250, nil);
end;

destructor TWinPump.Destroy;
begin
  if FTimer <> 0 then KillTimer(0, FTimer);
  (* hand a WM_QUIT seen inside the loop back to the application *)
  if FQuit then PostQuitMessage(Integer(FMsg.wParam));
  inherited;
end;

function TWinPump.WaitMessage(out Msg: Pointer): Boolean;
var
  R: Integer;
begin
  Msg := nil;
  R := Integer(GetMessage(FMsg, 0, 0, 0));
  if R = 0 then
  begin
    FQuit := True;
    Exit(False);
  end;
  if R = -1 then Exit(False);
  Msg := @FMsg;
  Result := True;
end;

procedure TWinPump.DispatchMessage(Msg: Pointer);
begin
  TranslateMessage(PMsg(Msg)^);
  Winapi.Windows.DispatchMessage(PMsg(Msg)^);
end;

function TWinPump.ElapsedMs: Cardinal;
begin
  Result := GetTickCount - FStart;
end;

procedure TWinPump.Wake;
begin
  PostThreadMessage(MainThreadID, WM_NULL, 0, 0);
end;

function TwainSourcesWin(ParentWnd: NativeUInt; out Reason: string): TTwainSourceArray;
var
  Sess: TTwainSession;
begin
  Result := nil;
  if not LoadDsm(Reason) then Exit;
  Sess := TTwainSession.Create(GDsmEntry, WinMemFuncs);
  try
    try
      Result := TwainListSources(Sess, Pointer(ParentWnd));
      if Length(Result) = 0 then Reason := 'No TWAIN scanner or camera driver is installed.';
    except
      on E: EAcquireError do Reason := E.Message;
    end;
  finally
    Sess.Free;
  end;
end;

function TwainAcquireWin(ParentWnd: NativeUInt; const S: TAcquireSettings; ShowUI: Boolean;
  Pages: TAcquiredPages; out Msg: string): TAcquireOutcome;
var
  Sess: TTwainSession;
  Pump: TWinPump;
  Reason: string;
  WasEnabled: Boolean;
begin
  Msg := '';
  Result := aoFailed;
  if not LoadDsm(Reason) then
    raise EAcquireError.CreateKind(aeNotAvailable, Reason);
  WasEnabled := (ParentWnd <> 0) and IsWindowEnabled(HWND(ParentWnd));
  Pump := TWinPump.Create;
  Sess := TTwainSession.Create(GDsmEntry, WinMemFuncs);
  try
    Sess.OnWake := Pump.Wake;
    if WasEnabled then EnableWindow(HWND(ParentWnd), False);
    try
      Result := TwainAcquire(Sess, Pump, S, ShowUI, Pointer(ParentWnd), Pages, Msg);
    finally
      if WasEnabled then
      begin
        EnableWindow(HWND(ParentWnd), True);
        SetForegroundWindow(HWND(ParentWnd));
      end;
    end;
  finally
    Sess.Free;
    Pump.Free;
  end;
end;

{$ELSE}

function TwainAvailable(out Reason: string): Boolean;
begin
  Reason := 'TWAIN needs Windows.';
  Result := False;
end;

function TwainSourcesWin(ParentWnd: NativeUInt; out Reason: string): TTwainSourceArray;
begin
  Reason := 'TWAIN needs Windows.';
  Result := nil;
end;

function TwainAcquireWin(ParentWnd: NativeUInt; const S: TAcquireSettings; ShowUI: Boolean;
  Pages: TAcquiredPages; out Msg: string): TAcquireOutcome;
begin
  Msg := '';
  Result := aoFailed;
  raise EAcquireError.CreateKind(aeNotAvailable, 'TWAIN needs Windows.');
end;

{$ENDIF}

end.
