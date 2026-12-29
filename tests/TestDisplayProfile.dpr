program TestDisplayProfile;

(*
  FMXPaint - tests for ImgDisplayProfile: following the monitor the window
  is on and its colour profile, with a fake monitor source (the real one,
  in app/FPColour.pas, asks Windows; multi-monitor setups cannot be
  simulated here).
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgIcc, ImgDisplayProfile;

var
  Passed, Failed: Integer;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then
  begin
    Inc(Passed);
    WriteLn('PASS ', Msg);
  end
  else
  begin
    Inc(Failed);
    WriteLn('FAIL ', Msg);
  end;
end;

type
  (* monitors: Id -> profile file; files: name -> bytes + stamp *)
  TFakeSource = class(TDisplayMonitorSource)
  public
    Current: string;
    Assign: TStringList;
    FileNames: TStringList;
    FileData: array of TBytes;
    FileStamp: array of Int64;
    Queries: Integer;
    constructor Create;
    destructor Destroy; override;
    procedure SetFile(const Name: string; const B: TBytes; Stamp: Int64);
    function CurrentMonitor(out Id: string): Boolean; override;
    function MonitorProfile(const Id: string; out FileName: string): Boolean; override;
    function ReadProfile(const FileName: string; out Data: TBytes): Boolean; override;
    function ProfileStamp(const FileName: string): Int64; override;
  end;

constructor TFakeSource.Create;
begin
  inherited;
  Assign := TStringList.Create;
  FileNames := TStringList.Create;
end;

destructor TFakeSource.Destroy;
begin
  Assign.Free;
  FileNames.Free;
  inherited;
end;

procedure TFakeSource.SetFile(const Name: string; const B: TBytes; Stamp: Int64);
var
  I: Integer;
begin
  I := FileNames.IndexOf(Name);
  if I < 0 then
  begin
    I := FileNames.Add(Name);
    SetLength(FileData, I + 1);
    SetLength(FileStamp, I + 1);
  end;
  FileData[I] := B;
  FileStamp[I] := Stamp;
end;

function TFakeSource.CurrentMonitor(out Id: string): Boolean;
begin
  Id := Current;
  Result := Id <> '';
end;

function TFakeSource.MonitorProfile(const Id: string; out FileName: string): Boolean;
begin
  Inc(Queries);
  FileName := Assign.Values[Id];
  Result := FileName <> '';
end;

function TFakeSource.ReadProfile(const FileName: string; out Data: TBytes): Boolean;
var
  I: Integer;
begin
  I := FileNames.IndexOf(FileName);
  Result := I >= 0;
  if Result then Data := FileData[I] else Data := nil;
end;

function TFakeSource.ProfileStamp(const FileName: string): Int64;
var
  I: Integer;
begin
  I := FileNames.IndexOf(FileName);
  if I >= 0 then Result := FileStamp[I] else Result := 0;
end;

function SameB(const A, B: TBytes): Boolean;
begin
  Result := (Length(A) = Length(B)) and ((Length(A) = 0) or CompareMem(@A[0], @B[0], Length(A)));
end;

procedure Run;
var
  S: TFakeSource;
  T: TDisplayProfileTracker;
  P3, Adobe, Srgb, Junk: TBytes;
  Q, R: Integer;
  Changed: Boolean;
begin
  P3 := IccBuiltinProfile(ibDisplayP3);
  Adobe := IccBuiltinProfile(ibAdobeRGB);
  Srgb := IccBuiltinProfile(ibSRGB);
  SetLength(Junk, 300);
  FillChar(Junk[0], 300, 7);
  S := TFakeSource.Create;
  T := TDisplayProfileTracker.Create(S, True);
  try
    S.SetFile('C:\color\wide.icm', P3, 1);
    S.SetFile('C:\color\plain.icm', Srgb, 1);
    S.SetFile('C:\color\junk.icm', Junk, 1);
    S.Assign.Values['\\.\DISPLAY1'] := 'C:\color\wide.icm';
    S.Assign.Values['\\.\DISPLAY2'] := 'C:\color\plain.icm';
    S.Assign.Values['\\.\DISPLAY4'] := 'C:\color\junk.icm';
    S.Current := '\\.\DISPLAY1';

    Changed := T.Poll(0);
    Check(Changed and SameB(T.Profile, P3), 'first poll: window on DISPLAY1 uses its Display P3 profile');
    Check(Pos('Display P3', T.ProfileName) = 1, 'name: ' + T.ProfileName);
    Check(Pos('(wide.icm)', T.ProfileName) > 0, 'name has the file name');
    Check(T.MonitorId = '\\.\DISPLAY1', 'monitor id');
    Q := S.Queries;
    R := T.FileReads;
    Check(not T.Poll(90) and not T.Poll(1000), 'polls on the same monitor: no change');
    Check(S.Queries = Q, 'same monitor within RecheckMs: the profile is not asked for again');

    S.Current := '\\.\DISPLAY2';
    Changed := T.Poll(1100);
    Check(Changed and (Length(T.Profile) = 0), 'moved to DISPLAY2 (sRGB profile): change, display treated as sRGB');
    Check(Pos('sRGB', T.ProfileName) > 0, 'sRGB monitor keeps its name: ' + T.ProfileName);

    S.Current := '\\.\DISPLAY3';
    Changed := T.Poll(1200);
    Check(not Changed and (Length(T.Profile) = 0) and (T.ProfileName = ''),
      'moved to DISPLAY3 (no profile): no redraw needed (sRGB -> none), no name');

    S.Current := '\\.\DISPLAY4';
    Changed := T.Poll(1300);
    Check(not Changed and (Length(T.Profile) = 0) and (T.ProfileName = ''), 'DISPLAY4 with a damaged profile file: ignored');

    S.Current := '\\.\DISPLAY1';
    Check(T.Poll(1400) and SameB(T.Profile, P3), 'back on DISPLAY1: P3 again');

    (* the user assigns another profile to DISPLAY1 in the system settings *)
    S.Assign.Values['\\.\DISPLAY1'] := 'C:\color\adobe.icm';
    S.SetFile('C:\color\adobe.icm', Adobe, 5);
    Check(not T.Poll(2000), 'reassigned: not seen before RecheckMs');
    Check(T.Poll(3500) and SameB(T.Profile, Adobe), 'reassigned: seen after RecheckMs (Adobe RGB)');

    (* same file name, new contents *)
    R := T.FileReads;
    Check(not T.Poll(6000) and (T.FileReads = R), 'unchanged file (same stamp): not read again');
    S.SetFile('C:\color\adobe.icm', P3, 6);
    Check(T.Poll(8000) and SameB(T.Profile, P3), 'file rewritten (new stamp): re-read, change');

    (* display or settings change: Invalidate asks again at once *)
    S.Assign.Values['\\.\DISPLAY1'] := 'C:\color\plain.icm';
    Q := S.Queries;
    T.Invalidate;
    Check(T.Poll(8010) and (Length(T.Profile) = 0) and (S.Queries = Q + 1), 'Invalidate (WM_DISPLAYCHANGE): asked again at once');

    (* a clock that goes backwards still rechecks *)
    S.Assign.Values['\\.\DISPLAY1'] := 'C:\color\wide.icm';
    Check(T.Poll(10) and SameB(T.Profile, P3), 'clock wrapped: rechecked');

    (* unknown monitor *)
    S.Current := '';
    Check(T.Poll(20000) and (Length(T.Profile) = 0), 'no monitor known: none');
  finally
    T.Free;
  end;
  Check(DisplayProfileLabel(IccBuiltinProfile(ibAdobeRGB), 'x\y\a.icc') = IccDescription(IccBuiltinProfile(ibAdobeRGB)) + ' (a.icc)', 'label: ' +
    DisplayProfileLabel(IccBuiltinProfile(ibAdobeRGB), 'x\y\a.icc'));
  Check(DisplayProfileLabel(Junk, 'j.icc') = '', 'label: junk is not a profile');
end;

begin
  Passed := 0;
  Failed := 0;
  try
    Run;
  except
    on E: Exception do
    begin
      Inc(Failed);
      WriteLn('FAIL exception: ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn(Format('TestDisplayProfile: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
