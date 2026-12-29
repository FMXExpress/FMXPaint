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

implementation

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
  if Result <= 0 then Result := TThread.ProcessorCount;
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
  if (Threads = 1) or ((Threads <= 0) and (TThread.ProcessorCount <= 1)) then HiParallel := nil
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

end.
