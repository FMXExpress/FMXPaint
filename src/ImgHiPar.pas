unit ImgHiPar;

(*
  FMXPaint - optional multi-threading for the 16-bit compositor and the
  other row-band loops of the engine.

  The engine never creates threads by itself: it calls HiRunBands, which
  runs the bands one after the other unless an application installed a
  runner in HiParallel. HiParallelInstall installs the TThread runner of
  this unit (FPC programs on Unix must use the cthreads unit first, as
  for ImgHeal / ImgAv1Enc threads). The bands must be independent, so the
  result does not depend on the number of threads.

  CPU count (HiCpuCount): Delphi and FPC on Windows ask the RTL
  (TThread.ProcessorCount). FPC 3.2 on Unix returns 1 there, so on Linux
  this unit reads the count itself, with plain file reads (no extra
  units): the CPUs of the process affinity mask (Cpus_allowed_list in
  /proc/self/status, the same set sched_getaffinity gives), else the
  online CPUs (/sys/devices/system/cpu/online), else the "processor"
  lines of /proc/cpuinfo, else 1; then capped by a cgroup CPU quota
  (cpu.max of cgroup v2, cpu.cfs_quota_us / cpu.cfs_period_us of v1),
  rounded up, as containers set it. On macOS and FreeBSD it calls libc
  sysconf(_SC_NPROCESSORS_ONLN) (those FPC targets link libc anyway); on
  other Unix FPC targets it stays 1. The result is clamped to 1..1024.
  An FPC Unix program without a thread manager (no cthreads) gets 1, and
  the runner then runs the bands inline instead of failing with "This
  binary has no thread support compiled in".

  FMXPAINT_THREADS: when this environment variable holds a number at
  start-up, the unit installs its runner with that many workers
  (0 = one per CPU); it lets whole test suites run threaded.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}

interface

uses
  SysUtils, Classes;

type
  (* one band of a job: Ctx is the job's own data *)
  THiBandProc = procedure(Ctx: Pointer; Band: Integer);
  (* runs Proc(Ctx, I) for I = 0..Count-1, in any order, possibly at once *)
  THiParallelProc = procedure(Proc: THiBandProc; Ctx: Pointer; Count: Integer);

var
  (* nil: the bands run one after the other on the calling thread *)
  HiParallel: THiParallelProc = nil;
  (* worker count of the runner of this unit (0 = one per CPU) *)
  HiParallelThreads: Integer = 0;
  (* jobs smaller than this run as one band (tests set it lower) *)
  HiBandMinPixels: Integer = 65536;

(* Proc(Ctx, 0..Count-1) through HiParallel *)
procedure HiRunBands(Proc: THiBandProc; Ctx: Pointer; Count: Integer);
(* the number of bands worth splitting a job of Rows rows into *)
function HiBandCount(Rows: Integer; Pixels: Int64): Integer;
(* installs the TThread runner with Threads workers (0 = one per CPU);
   1 removes it (no threads) *)
procedure HiParallelInstall(Threads: Integer);
(* the TThread runner *)
procedure HiThreadRunner(Proc: THiBandProc; Ctx: Pointer; Count: Integer);
(* the number of CPUs this process may use (see the unit header), >= 1 *)
function HiCpuCount: Integer;
(* False in an FPC Unix program without a thread manager (no cthreads) *)
function HiThreadSupport: Boolean;

implementation

{$IFDEF FPC}
{$IF Defined(DARWIN) or Defined(FREEBSD)}
function fmx_sysconf(Name: LongInt): PtrInt; cdecl; external 'c' name 'sysconf';
{$IFEND}
{$ENDIF}

var
  CpuCountCache: Integer = 0;

{$IFDEF FPC}{$IFDEF LINUX}
(* the whole of a small text file ('' when it can't be read); /proc files
   report size 0, so read until the end *)
function ReadSmallFile(const FileName: string): AnsiString;
var
  FS: TFileStream;
  Buf: array[0..4095] of AnsiChar;
  N, L: Integer;
begin
  Result := '';
  if not FileExists(FileName) then Exit;
  try
    FS := TFileStream.Create(FileName, fmOpenRead or fmShareDenyNone);
    try
      repeat
        N := FS.Read(Buf[0], SizeOf(Buf));
        if N > 0 then
        begin
          L := Length(Result);
          SetLength(Result, L + N);
          Move(Buf[0], Result[L + 1], N);
        end;
      until (N <= 0) or (Length(Result) > 4 * 1024 * 1024);
    finally
      FS.Free;
    end;
  except
    Result := '';
  end;
end;

(* CPUs in a range list such as "0-3,8,10-11" (0 when it doesn't parse) *)
function CountRangeList(const S: AnsiString): Integer;
var
  I, A, B, N: Integer;
  HaveA, HaveB, InB: Boolean;
begin
  Result := 0;
  I := 1;
  N := 0;
  while I <= Length(S) do
  begin
    while (I <= Length(S)) and (S[I] in [' ', #9]) do Inc(I);
    if (I > Length(S)) or (S[I] in [#10, #13]) then Break;
    A := 0; B := 0; HaveA := False; HaveB := False; InB := False;
    while (I <= Length(S)) and (S[I] in ['0'..'9', '-']) do
    begin
      if S[I] = '-' then
      begin
        if InB then Exit;
        InB := True;
      end
      else if InB then
      begin
        if B < 100000 then B := B * 10 + Ord(S[I]) - 48;
        HaveB := True;
      end
      else
      begin
        if A < 100000 then A := A * 10 + Ord(S[I]) - 48;
        HaveA := True;
      end;
      Inc(I);
    end;
    if not HaveA then Exit;
    if InB then
    begin
      if not HaveB or (B < A) then Exit;
      Inc(N, B - A + 1);
    end
    else Inc(N);
    if (I <= Length(S)) and (S[I] = ',') then Inc(I)
    else if (I <= Length(S)) and not (S[I] in [#10, #13, ' ', #9]) then Exit;
  end;
  Result := N;
end;

(* the value after "Key:" on its line of S ('' when absent) *)
function LineValue(const S, Key: AnsiString): AnsiString;
var
  P, E: Integer;
begin
  Result := '';
  P := Pos(#10 + Key, #10 + S);
  if P = 0 then Exit;
  P := P + Length(Key);
  while (P <= Length(S)) and (S[P] in [' ', #9, ':']) do Inc(P);
  E := P;
  while (E <= Length(S)) and not (S[E] in [#10, #13]) do Inc(E);
  Result := Copy(S, P, E - P);
end;

(* CPUs allowed by a cgroup quota (0 = no quota) *)
function CgroupCpuLimit: Integer;
var
  S: AnsiString;
  P: Integer;
  Quota, Period: Int64;
begin
  Result := 0;
  Quota := -1;
  Period := 0;
  S := Trim(ReadSmallFile('/sys/fs/cgroup/cpu.max'));
  if S <> '' then
  begin
    P := Pos(' ', S);
    if (P > 0) and (Copy(S, 1, P - 1) <> 'max') then
    begin
      Quota := StrToInt64Def(string(Copy(S, 1, P - 1)), -1);
      Period := StrToInt64Def(string(Trim(Copy(S, P + 1, MaxInt))), 0);
    end;
  end
  else
  begin
    S := Trim(ReadSmallFile('/sys/fs/cgroup/cpu/cpu.cfs_quota_us'));
    if S <> '' then
    begin
      Quota := StrToInt64Def(string(S), -1);
      Period := StrToInt64Def(string(Trim(ReadSmallFile('/sys/fs/cgroup/cpu/cpu.cfs_period_us'))), 0);
    end;
  end;
  if (Quota > 0) and (Period > 0) then
  begin
    Quota := (Quota + Period - 1) div Period;
    if Quota > 1024 then Quota := 1024;
    Result := Quota;
  end;
end;

function LinuxCpuCount: Integer;
var
  S: AnsiString;
  N, P, Lim: Integer;
begin
  Result := CountRangeList(LineValue(ReadSmallFile('/proc/self/status'), 'Cpus_allowed_list'));
  N := CountRangeList(Trim(ReadSmallFile('/sys/devices/system/cpu/online')));
  if (N > 0) and ((Result <= 0) or (N < Result)) then Result := N;
  if Result <= 0 then
  begin
    S := ReadSmallFile('/proc/cpuinfo');
    N := 0;
    P := Pos(#10'processor', #10 + S);
    while P > 0 do
    begin
      Inc(N);
      S := Copy(S, P + 9, MaxInt);
      P := Pos(#10'processor', S);
    end;
    Result := N;
  end;
  Lim := CgroupCpuLimit;
  if (Lim > 0) and (Lim < Result) then Result := Lim;
end;
{$ENDIF}{$ENDIF}

function HiThreadSupport: Boolean;
{$IFDEF FPC}{$IFDEF UNIX}
var
  TM: TThreadManager;
{$ENDIF}{$ENDIF}
begin
  Result := True;
  {$IFDEF FPC}{$IFDEF UNIX}
  (* cthreads installs a manager with an InitManager; the built-in
     "no threads" manager has none *)
  FillChar(TM, SizeOf(TM), 0);
  if not GetThreadManager(TM) or not Assigned(TM.InitManager) then Result := False;
  {$ENDIF}{$ENDIF}
end;

function HiCpuCount: Integer;
begin
  Result := CpuCountCache;
  if Result > 0 then Exit;
  {$IFDEF FPC}
  {$IFDEF UNIX}
  Result := 1;
  {$IFDEF LINUX}
  Result := LinuxCpuCount;
  {$ENDIF}
  {$IF Defined(DARWIN) or Defined(FREEBSD)}
  Result := fmx_sysconf(58); (* _SC_NPROCESSORS_ONLN on both *)
  {$IFEND}
  if not HiThreadSupport then Result := 1;
  {$ELSE}
  Result := TThread.ProcessorCount;
  {$ENDIF}
  {$ELSE}
  Result := TThread.ProcessorCount;
  {$ENDIF}
  if Result < 1 then Result := 1;
  if Result > 1024 then Result := 1024;
  CpuCountCache := Result;
end;

type
  THiBandThread = class(TThread)
  public
    Proc: THiBandProc;
    Ctx: Pointer;
    First, Step, Count: Integer;
    Err: string;
    ErrClass: ExceptClass;
  protected
    procedure Execute; override;
  end;

procedure THiBandThread.Execute;
var
  I: Integer;
begin
  try
    I := First;
    while I < Count do
    begin
      Proc(Ctx, I);
      Inc(I, Step);
    end;
  except
    on E: Exception do
    begin
      Err := E.Message;
      ErrClass := ExceptClass(E.ClassType);
    end;
  end;
end;

function WorkerCount: Integer;
begin
  Result := HiParallelThreads;
  if Result <= 0 then Result := HiCpuCount;
  if Result > 32 then Result := 32;
  if Result < 1 then Result := 1;
end;

procedure HiRunBands(Proc: THiBandProc; Ctx: Pointer; Count: Integer);
var
  I: Integer;
begin
  if Count <= 0 then Exit;
  if Assigned(HiParallel) and (Count > 1) then
  begin
    HiParallel(Proc, Ctx, Count);
    Exit;
  end;
  for I := 0 to Count - 1 do Proc(Ctx, I);
end;

function HiBandCount(Rows: Integer; Pixels: Int64): Integer;
begin
  if not Assigned(HiParallel) or (Pixels < HiBandMinPixels) or (Rows < 16) then
  begin
    Result := 1;
    Exit;
  end;
  (* a few bands per worker, so uneven bands even out; at least 8 rows *)
  Result := WorkerCount * 4;
  if Result > Rows div 8 then Result := Rows div 8;
  if Result < 1 then Result := 1;
end;

procedure HiParallelInstall(Threads: Integer);
begin
  HiParallelThreads := Threads;
  if (Threads = 1) or ((Threads <= 0) and (HiCpuCount <= 1)) then HiParallel := nil
  else HiParallel := HiThreadRunner;
end;

procedure HiThreadRunner(Proc: THiBandProc; Ctx: Pointer; Count: Integer);
var
  N, I, J: Integer;
  Th: array of THiBandThread;
  Err: string;
  EC: ExceptClass;
begin
  if Count <= 0 then Exit;
  N := WorkerCount;
  if N > Count then N := Count;
  if (N > 1) and not HiThreadSupport then N := 1;
  if N <= 1 then
  begin
    for I := 0 to Count - 1 do Proc(Ctx, I);
    Exit;
  end;
  SetLength(Th, N);
  for I := 1 to N - 1 do
  begin
    Th[I] := THiBandThread.Create(True);
    Th[I].Proc := Proc;
    Th[I].Ctx := Ctx;
    Th[I].First := I;
    Th[I].Step := N;
    Th[I].Count := Count;
    Th[I].FreeOnTerminate := False;
    Th[I].Start;
  end;
  Err := '';
  EC := nil;
  try
    J := 0;
    while J < Count do
    begin
      Proc(Ctx, J);
      Inc(J, N);
    end;
  except
    on E: Exception do
    begin
      Err := E.Message;
      EC := ExceptClass(E.ClassType);
    end;
  end;
  (* wait on Finished rather than WaitFor: FPC's WaitFor on the main
     thread polls CheckSynchronize in 100 ms steps *)
  for I := 1 to N - 1 do
  begin
    J := 0;
    while not Th[I].Finished do
    begin
      if J < 2000 then Sleep(0) else Sleep(1);
      Inc(J);
    end;
    if (EC = nil) and (Th[I].ErrClass <> nil) then
    begin
      Err := Th[I].Err;
      EC := Th[I].ErrClass;
    end;
    Th[I].Free;
  end;
  if EC <> nil then
  begin
    if EC.InheritsFrom(EOutOfMemory) then raise EOutOfMemory.Create(Err);
    raise Exception.Create(Err);
  end;
end;

procedure InstallFromEnvironment;
var
  S: string;
  N: Integer;
begin
  S := Trim(GetEnvironmentVariable('FMXPAINT_THREADS'));
  if S = '' then Exit;
  N := StrToIntDef(S, -1);
  if N >= 0 then HiParallelInstall(N);
end;

initialization
  InstallFromEnvironment;
end.
