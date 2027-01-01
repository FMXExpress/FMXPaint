unit ImgStartLog;

(*
  FMXPaint - an optional start-up timing log.

  Off by default. When the environment variable FMXPAINT_STARTLOG is 1 at
  start-up, StartMark records a named time stamp (milliseconds since the
  first mark, and on Windows also since the process was created) and
  StartLogFlush appends them to fmxpaint-start.log in %TEMP% (or $TMPDIR,
  /tmp). With the variable unset, StartMark only tests a Boolean.

  Timer: QueryPerformanceCounter on Windows (declared here, so the unit
  needs no Windows unit), else GetTickCount64 (TThread's in Delphi).

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}

interface

uses
  SysUtils, Classes;

var
  StartLogOn: Boolean = False;

(* records Name with the current time (only when the log is on) *)
procedure StartMark(const Name: string);
(* milliseconds since the first mark, 0 when the log is off *)
function StartLogMs: Double;
(* writes the marks recorded so far to the log file and clears them *)
procedure StartLogFlush;
(* the log file's path *)
function StartLogFileName: string;

implementation

{$IFDEF MSWINDOWS}
type
  TStartFileTime = record
    Lo, Hi: Cardinal;
  end;

function QueryPerformanceCounter(var C: Int64): LongBool; stdcall;
  external 'kernel32.dll' name 'QueryPerformanceCounter';
function QueryPerformanceFrequency(var F: Int64): LongBool; stdcall;
  external 'kernel32.dll' name 'QueryPerformanceFrequency';
function GetCurrentProcess: THandle; stdcall;
  external 'kernel32.dll' name 'GetCurrentProcess';
function GetProcessTimes(P: THandle; var CreationTime, ExitTime, KernelTime,
  UserTime: TStartFileTime): LongBool; stdcall;
  external 'kernel32.dll' name 'GetProcessTimes';
procedure GetSystemTimeAsFileTime(var T: TStartFileTime); stdcall;
  external 'kernel32.dll' name 'GetSystemTimeAsFileTime';
{$ENDIF}

var
  GLines: TStringList = nil;
  GT0: Int64 = 0;
  GFreq: Int64 = 1000;
  GProcAgeMs: Double = -1; (* process age at the first mark *)
  GLock: TMultiReadExclusiveWriteSynchronizer = nil;

function NowTicks: Int64;
begin
{$IFDEF MSWINDOWS}
  QueryPerformanceCounter(Result);
{$ELSE}
  {$IFDEF FPC}
  Result := Int64(GetTickCount64);
  {$ELSE}
  Result := Int64(TThread.GetTickCount64);
  {$ENDIF}
{$ENDIF}
end;

function StartLogMs: Double;
begin
  if not StartLogOn then
  begin
    Result := 0;
    Exit;
  end;
  Result := (NowTicks - GT0) * 1000.0 / GFreq;
end;

procedure StartMark(const Name: string);
var
  Ms: Double;
  S: string;
begin
  if not StartLogOn then Exit;
  Ms := StartLogMs;
  if GProcAgeMs >= 0 then
    S := Format('%9.1f ms  %9.1f ms  %s', [Ms, Ms + GProcAgeMs, Name])
  else
    S := Format('%9.1f ms  %s', [Ms, Name]);
  GLock.BeginWrite;
  try
    GLines.Add(S);
  finally
    GLock.EndWrite;
  end;
end;

function StartLogFileName: string;
var
  D: string;
begin
  D := GetEnvironmentVariable('TEMP');
  if D = '' then D := GetEnvironmentVariable('TMPDIR');
  if D = '' then D := '/tmp';
  Result := IncludeTrailingPathDelimiter(D) + 'fmxpaint-start.log';
end;

procedure StartLogFlush;
var
  F: TextFile;
  I: Integer;
begin
  if not StartLogOn then Exit;
  GLock.BeginWrite;
  try
    if GLines.Count = 0 then Exit;
    try
      AssignFile(F, StartLogFileName);
      if FileExists(StartLogFileName) then Append(F) else Rewrite(F);
      try
        for I := 0 to GLines.Count - 1 do WriteLn(F, GLines[I]);
      finally
        CloseFile(F);
      end;
    except
      (* a log that cannot be written is not worth failing for *)
    end;
    GLines.Clear;
  finally
    GLock.EndWrite;
  end;
end;

procedure InitLog;
{$IFDEF MSWINDOWS}
var
  C, E, K, U, N: TStartFileTime;
{$ENDIF}
begin
  StartLogOn := GetEnvironmentVariable('FMXPAINT_STARTLOG') = '1';
  if not StartLogOn then Exit;
  GLock := TMultiReadExclusiveWriteSynchronizer.Create;
  GLines := TStringList.Create;
{$IFDEF MSWINDOWS}
  QueryPerformanceFrequency(GFreq);
  if GFreq <= 0 then GFreq := 1;
  if GetProcessTimes(GetCurrentProcess, C, E, K, U) then
  begin
    GetSystemTimeAsFileTime(N);
    (* FILETIME counts 100 ns steps *)
    GProcAgeMs := ((Int64(N.Hi) shl 32 or N.Lo) - (Int64(C.Hi) shl 32 or C.Lo)) / 10000.0;
  end;
{$ENDIF}
  GT0 := NowTicks;
  GLines.Add('---- FMXPaint start-up ' + FormatDateTime('yyyy-mm-dd hh:nn:ss', Now) +
    ' (columns: since first mark, since process creation)');
  StartMark('start log on');
end;

initialization
  InitLog;

finalization
  if StartLogOn then
  begin
    StartLogFlush;
    FreeAndNil(GLines);
    FreeAndNil(GLock);
  end;

end.
