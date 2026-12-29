library TestFilter;

(*
  FMXPaint - tiny filter plug-in used to prove the .8bf host (app/FP8bf.pas).

  Build as a DLL and rename to TestFilter.8bf. It inverts the RGB planes
  (alpha is left alone) with an optional 50% strength chosen in a message
  box during the parameters step, and exercises:
  - the handle suite (parameters are kept in a host handle),
  - advanceState tile requests (top half of the image, from Start),
  - the classic Start/Continue protocol (bottom half, one tile per call),
  - the progress and abort callbacks, and the about selector;
  - 16-bit images (hiperf): its PiPL lists RGB48, so in a 16-bit document
    the host passes depth 16 / image mode RGB48 with samples 0..32768; the
    parameters box says which depth it got and the inversion works on
    words then.
  A second filter, "Test Crash", faults on purpose to test error handling.
  The PiPL resources come from TestFilter.rc (raw bytes, type PIPL, ids
  16000 and 16001).
*)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}

{$R 'TestFilter.res' 'TestFilter.rc'}

uses
  Winapi.Windows;

{$I '..\..\app\FP8bfApi.inc'}

const
  ParamMagic = $54465846; (* our own tag *)
  TileRows = 32;

type
  TTestParams = record
    Magic: Cardinal;
    Strength: Integer;  (* 0..100 *)
  end;
  PTestParams = ^TTestParams;

var
  GNextRow: Integer;     (* next row for the Continue protocol *)
  GStrength: Integer;

function HostWnd(P: PPsPlatform): HWND;
begin
  if P <> nil then Result := HWND(P^.Wnd) else Result := 0;
end;

procedure EnsureParams(FR: PPsFilterRec);
var
  P: PTestParams;
begin
  if (FR^.Parameters = nil) and (FR^.HandleProcs <> nil) then
  begin
    FR^.Parameters := FR^.HandleProcs^.NewH(SizeOf(TTestParams));
    if FR^.Parameters <> nil then
    begin
      P := FR^.HandleProcs^.LockH(FR^.Parameters, 0);
      P^.Magic := ParamMagic;
      P^.Strength := 100;
      FR^.HandleProcs^.UnlockH(FR^.Parameters);
    end;
  end;
end;

function ReadStrength(FR: PPsFilterRec): Integer;
var
  P: PTestParams;
begin
  Result := 100;
  if (FR^.Parameters = nil) or (FR^.HandleProcs = nil) then Exit;
  P := FR^.HandleProcs^.LockH(FR^.Parameters, 0);
  if (P <> nil) and (P^.Magic = ParamMagic) then Result := P^.Strength;
  FR^.HandleProcs^.UnlockH(FR^.Parameters);
end;

function DoParameters(FR: PPsFilterRec): SmallInt;
var
  P: PTestParams;
  R: Integer;
begin
  EnsureParams(FR);
  if FR^.Depth = 16 then
    R := MessageBox(HostWnd(FR^.PlatformData),
      'Invert the colours fully?' + #13#10#13#10 +
      'Yes = full inversion, No = 50% strength.' + #13#10#13#10 +
      'Image data: 16 bits per channel (RGB48, 0..32768).',
      'Test Invert', MB_YESNOCANCEL or MB_ICONQUESTION)
  else
    R := MessageBox(HostWnd(FR^.PlatformData),
      'Invert the colours fully?' + #13#10#13#10 +
      'Yes = full inversion, No = 50% strength.' + #13#10#13#10 +
      'Image data: 8 bits per channel.',
      'Test Invert', MB_YESNOCANCEL or MB_ICONQUESTION);
  if R = IDCANCEL then Exit(psUserCanceled);
  P := FR^.HandleProcs^.LockH(FR^.Parameters, 0);
  if R = IDYES then P^.Strength := 100 else P^.Strength := 50;
  FR^.HandleProcs^.UnlockH(FR^.Parameters);
  Result := psNoErr;
end;

(* request the planes 0..2 of rows [Y0,Y1) of the filter rectangle *)
procedure RequestRows(FR: PPsFilterRec; Y0, Y1: Integer);
var
  Hi: SmallInt;
begin
  Hi := 2;
  if FR^.Planes < 3 then Hi := FR^.Planes - 1;
  FR^.InRect.Top := Y0;
  FR^.InRect.Bottom := Y1;
  FR^.InRect.Left := FR^.FilterRect.Left;
  FR^.InRect.Right := FR^.FilterRect.Right;
  FR^.OutRect := FR^.InRect;
  FR^.InLoPlane := 0;
  FR^.InHiPlane := Hi;
  FR^.OutLoPlane := 0;
  FR^.OutHiPlane := Hi;
  FillChar(FR^.MaskRect, SizeOf(FR^.MaskRect), 0);
end;

procedure ClearRequest(FR: PPsFilterRec);
begin
  FillChar(FR^.InRect, SizeOf(FR^.InRect), 0);
  FillChar(FR^.OutRect, SizeOf(FR^.OutRect), 0);
  FillChar(FR^.MaskRect, SizeOf(FR^.MaskRect), 0);
end;

(* invert the buffers of the current request *)
procedure ProcessCurrent(FR: PPsFilterRec);
var
  X, Y, W, H, N, P, V: Integer;
  Src, Dst: PByte;
  S16, D16: PWord;
begin
  if (FR^.InData = nil) or (FR^.OutData = nil) then Exit;
  W := FR^.OutRect.Right - FR^.OutRect.Left;
  H := FR^.OutRect.Bottom - FR^.OutRect.Top;
  N := FR^.OutHiPlane - FR^.OutLoPlane + 1;
  if FR^.Depth = 16 then
  begin
    (* 16 bits: words, white = 32768 *)
    for Y := 0 to H - 1 do
    begin
      S16 := PWord(NativeInt(FR^.InData) + NativeInt(Y) * FR^.InRowBytes);
      D16 := PWord(NativeInt(FR^.OutData) + NativeInt(Y) * FR^.OutRowBytes);
      for X := 0 to W * N - 1 do
      begin
        P := S16^;
        V := P + ((32768 - 2 * P) * GStrength) div 100;
        if V < 0 then V := 0;
        if V > 32768 then V := 32768;
        D16^ := Word(V);
        Inc(S16);
        Inc(D16);
      end;
    end;
    Exit;
  end;
  for Y := 0 to H - 1 do
  begin
    Src := PByte(NativeInt(FR^.InData) + NativeInt(Y) * FR^.InRowBytes);
    Dst := PByte(NativeInt(FR^.OutData) + NativeInt(Y) * FR^.OutRowBytes);
    for X := 0 to W * N - 1 do
    begin
      P := Src^;
      V := P + ((255 - 2 * P) * GStrength) div 100;
      Dst^ := Byte(V);
      Inc(Src);
      Inc(Dst);
    end;
  end;
end;

function DoStart(FR: PPsFilterRec): SmallInt;
var
  Y, Top, Bottom, Mid, Y1: Integer;
begin
  if not Assigned(FR^.AdvanceState) then Exit(psErrHostInsufficient);
  GStrength := ReadStrength(FR);
  Top := FR^.FilterRect.Top;
  Bottom := FR^.FilterRect.Bottom;
  Mid := (Top + Bottom) div 2;
  (* top half: host-driven tiles through advanceState *)
  Y := Top;
  while Y < Mid do
  begin
    Y1 := Y + TileRows;
    if Y1 > Mid then Y1 := Mid;
    RequestRows(FR, Y, Y1);
    Result := FR^.AdvanceState();
    if Result <> psNoErr then Exit;
    ProcessCurrent(FR);
    if Assigned(FR^.UpdateProgress) then FR^.UpdateProgress(Y1 - Top, Bottom - Top);
    if Assigned(FR^.TestAbort) and (FR^.TestAbort() <> 0) then Exit(psUserCanceled);
    Y := Y1;
  end;
  (* bottom half: classic protocol, the host calls Continue per tile *)
  GNextRow := Mid;
  if GNextRow < Bottom then
  begin
    Y1 := GNextRow + TileRows;
    if Y1 > Bottom then Y1 := Bottom;
    RequestRows(FR, GNextRow, Y1);
    GNextRow := Y1;
  end
  else
    ClearRequest(FR);
  Result := psNoErr;
end;

function DoContinue(FR: PPsFilterRec): SmallInt;
var
  Y1, Top, Bottom: Integer;
begin
  ProcessCurrent(FR);
  Top := FR^.FilterRect.Top;
  Bottom := FR^.FilterRect.Bottom;
  if Assigned(FR^.UpdateProgress) then FR^.UpdateProgress(GNextRow - Top, Bottom - Top);
  if Assigned(FR^.TestAbort) and (FR^.TestAbort() <> 0) then Exit(psUserCanceled);
  if GNextRow < Bottom then
  begin
    Y1 := GNextRow + TileRows;
    if Y1 > Bottom then Y1 := Bottom;
    RequestRows(FR, GNextRow, Y1);
    GNextRow := Y1;
  end
  else
    ClearRequest(FR);
  Result := psNoErr;
end;

procedure PluginMain(Selector: SmallInt; FilterRec: Pointer; Data: PNativeInt;
  var Result: SmallInt); cdecl;
var
  FR: PPsFilterRec;
begin
  Result := psNoErr;
  if Selector = psSelAbout then
  begin
    MessageBox(HostWnd(PPsAboutRec(FilterRec)^.PlatformData),
      'Test Invert 1.0' + #13#10 + 'A tiny plug-in that proves the FMXPaint filter host.',
      'About Test Invert', MB_OK or MB_ICONINFORMATION);
    Exit;
  end;
  FR := FilterRec;
  if FR = nil then
  begin
    Result := psParamErr;
    Exit;
  end;
  (* remember that we ran: the host keeps Data between calls *)
  if Data <> nil then Data^ := Data^ + 1;
  case Selector of
    psSelParameters:
      Result := DoParameters(FR);
    psSelPrepare:
      begin
        if (FR^.ImageMode <> psModeRGB) and not ((FR^.ImageMode = psModeRGB48) and (FR^.Depth = 16)) then
          Result := psErrBadMode
        else
        begin
          EnsureParams(FR);
          FR^.BufferSpace := 0;
        end;
      end;
    psSelStart:
      Result := DoStart(FR);
    psSelContinue:
      Result := DoContinue(FR);
    psSelFinish:
      Result := psNoErr;
  else
    Result := psErrBadParameters;
  end;
end;

(* second filter in the same file: crashes on purpose in Start, so the
   host's error handling can be checked *)
procedure CrashMain(Selector: SmallInt; FilterRec: Pointer; Data: PNativeInt;
  var Result: SmallInt); cdecl;
begin
  Result := psNoErr;
  if Selector = psSelStart then
    PInteger(NativeInt(16))^ := 1;  (* access violation *)
end;

exports
  PluginMain,
  CrashMain;

begin
end.
