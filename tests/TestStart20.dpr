program TestStart20;

(*
  FMXPaint - start-up work moved to first use (start20).

  The engine tables that used to be built in unit initialization are now
  built the first time they are needed, under a lock:
  - ImgBlend: the 8-bit tables of the separable extended blend modes
    (BlendRGB8);
  - ImgComp15: the calibrated 8-bit kernels (PsKernel8, PsBlendRGB8);
  - ImgLinear32: the 16-bit decode and the encode tables (Lin32Dec16,
    Lin32Decode, Lin32Encode, Lin32Show16);
  - ImgPsdLayers: the linear -> sRGB table of 32-bit PSD planes
    (PsdLinearPlaneToSrgb).
  Checks:
  - the first use happens on eight threads at once (a barrier releases
    them together), and every thread gets the same results;
  - those results equal the formulas the tables were built from
    (BlendSepF with the Hard Mix integer rule, Lin32DecodeExact, the
    exact sRGB encode), and a second, single-threaded pass gives the same
    again;
  - ImgStartLog is off without FMXPAINT_STARTLOG=1 and then costs nothing
    (StartMark records nothing, StartLogMs is 0).
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math,
  ImgCore, ImgBlend, ImgComp15, ImgLinear32, ImgPsdLayers, ImgStartLog;

const
  NThreads = 8;

var
  Passed, Failed: Integer;
  GGo: Integer = 0; (* barrier: threads spin until it is 1 *)

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then Inc(Passed)
  else
  begin
    Inc(Failed);
    WriteLn('FAIL: ', Msg);
  end;
end;

(* everything the lazily built tables feed, folded into a checksum *)
function TableChecksum: Int64;
var
  M: TBlendMode;
  D, S, R, G, B: Integer;
  H: Int64;
  P: TBytes;
  I: Integer;
begin
  H := 17;
  for M := Low(TBlendMode) to High(TBlendMode) do
  begin
    if (M = bmPassThrough) or not BlendIsSeparable(M) then Continue;
    D := 0;
    while D <= 255 do
    begin
      S := 0;
      while S <= 255 do
      begin
        BlendRGB8(M, D, S, 255 - D, S, D, 255 - S, R, G, B);
        H := (H * 31 + R * 65536 + G * 256 + B) and $FFFFFFFFFFFF;
        H := (H * 31 + PsKernel8(M, D, S)) and $FFFFFFFFFFFF;
        PsBlendRGB8(M, D, S, D xor S, S, D, 255 - D, R, G, B);
        H := (H * 31 + R * 65536 + G * 256 + B) and $FFFFFFFFFFFF;
        Inc(S, 3);
      end;
      Inc(D, 5);
    end;
  end;
  I := 0;
  while I <= 65535 do
  begin
    H := (H * 31 + Round(Lin32Dec16(I) * 1e9)) and $FFFFFFFFFFFF;
    H := (H * 31 + Round(Lin32Encode(I / 65535 * 0.999) * 1e9)) and $FFFFFFFFFFFF;
    H := (H * 31 + Lin32Show16(I, 2.5)) and $FFFFFFFFFFFF;
    Inc(I, 7);
  end;
  SetLength(P, 2 * 4096);
  for I := 0 to 4095 do
  begin
    P[I * 2] := (I * 16) shr 8;
    P[I * 2 + 1] := (I * 16 + I) and $FF;
  end;
  PsdLinearPlaneToSrgb(P, 4096);
  for I := 0 to Length(P) - 1 do H := (H * 31 + P[I]) and $FFFFFFFFFFFF;
  Result := H;
end;

type
  TFirstUse = class(TThread)
  public
    Sum: Int64;
    Err: string;
  protected
    procedure Execute; override;
  end;

procedure TFirstUse.Execute;
begin
  try
    while GGo = 0 do ; (* start all threads together *)
    Sum := TableChecksum;
  except
    on E: Exception do Err := E.Message;
  end;
end;

function SrgbEncodeExact(V: Double): Double;
begin
  if V <= 0.0031308 then Result := V * 12.92
  else Result := 1.055 * Power(V, 1 / 2.4) - 0.055;
end;

procedure TestRaceAndValues;
var
  T: array[0..NThreads - 1] of TFirstUse;
  I, D, S, R, G, B, Want, Bad: Integer;
  M: TBlendMode;
  Sum0: Int64;
  P: TBytes;
  V: Double;
begin
  for I := 0 to NThreads - 1 do
  begin
    T[I] := TFirstUse.Create(True);
    T[I].FreeOnTerminate := False;
    T[I].Start;
  end;
  Sleep(20);
  GGo := 1;
  for I := 0 to NThreads - 1 do T[I].WaitFor;
  for I := 0 to NThreads - 1 do
    Check(T[I].Err = '', 'thread ' + IntToStr(I) + ': ' + T[I].Err);
  for I := 1 to NThreads - 1 do
    Check(T[I].Sum = T[0].Sum, Format('thread %d checksum %d = thread 0 %d', [I, T[I].Sum, T[0].Sum]));
  Sum0 := TableChecksum;
  Check(Sum0 = T[0].Sum, 'single-threaded second pass = the threads');
  for I := 0 to NThreads - 1 do T[I].Free;

  (* ImgBlend: the tables hold the formula *)
  Bad := 0;
  for M := Low(TBlendMode) to High(TBlendMode) do
  begin
    if not (BlendIsExtended(M) and BlendIsSeparable(M)) then Continue;
    for D := 0 to 255 do
      for S := 0 to 255 do
      begin
        if M = bmHardMix then
        begin
          if (D + S > 255) or ((D + S = 255) and (D >= 128)) then Want := 255 else Want := 0;
        end
        else
          Want := Trunc(BlendSepF(M, D / 255, S / 255) * 255 + 0.5);
        BlendRGB8(M, D, D, D, S, S, S, R, G, B);
        if (R <> Want) or (G <> Want) or (B <> Want) then Inc(Bad);
      end;
  end;
  Check(Bad = 0, Format('BlendRGB8 tables = formula (%d differ)', [Bad]));

  (* ImgLinear32 *)
  Bad := 0;
  for I := 0 to 65535 do
    if Lin32Dec16(I) <> Lin32DecodeExact(I / 65535) then Inc(Bad);
  Check(Bad = 0, Format('Lin32Dec16 = Lin32DecodeExact (%d differ)', [Bad]));
  Bad := 0;
  for I := 1 to 9999 do
  begin
    V := I / 10000;
    if Abs(Lin32Encode(V) - Lin32EncodeExact(V)) > 1e-6 then Inc(Bad);
  end;
  Check(Bad = 0, Format('Lin32Encode within 1e-6 of exact (%d differ)', [Bad]));
  Check(Lin32Decode(0.5) = Lin32DecodeExact(0.5), 'Lin32Decode off-table value exact');
  Check(Lin32Decode(128 / 255) = Lin32DecodeExact(128 / 255), 'Lin32Decode 8-bit value from the table');

  (* ImgPsdLayers: every 16-bit value *)
  SetLength(P, 2 * 65536);
  for I := 0 to 65535 do
  begin
    P[I * 2] := I shr 8;
    P[I * 2 + 1] := I and $FF;
  end;
  PsdLinearPlaneToSrgb(P, 65536);
  Bad := 0;
  for I := 0 to 65535 do
  begin
    Want := Round(SrgbEncodeExact(I / 65535) * 65535);
    if (P[I * 2] shl 8 or P[I * 2 + 1]) <> Want then Inc(Bad);
  end;
  Check(Bad = 0, Format('PsdLinearPlaneToSrgb = exact sRGB encode (%d differ)', [Bad]));
end;

procedure TestStartLogOff;
begin
  if GetEnvironmentVariable('FMXPAINT_STARTLOG') = '1' then
  begin
    WriteLn('FMXPAINT_STARTLOG=1 is set: the "off" checks are skipped');
    Exit;
  end;
  Check(not StartLogOn, 'start log off by default');
  StartMark('nothing');
  StartLogFlush;
  Check(StartLogMs = 0, 'StartLogMs is 0 when off');
end;

begin
  Passed := 0;
  Failed := 0;
  TestRaceAndValues;
  TestStartLogOff;
  WriteLn(Format('TestStart20: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
