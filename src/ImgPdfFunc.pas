unit ImgPdfFunc;

(*
  FMXPaint - pdf14: PDF functions (ISO 32000-1, 7.10), pure Pascal.

  - Type 0 (sampled): 1..32 bits per sample, any number of inputs
    (multilinear interpolation between the 2^m surrounding samples, up to
    m = 8 inputs), /Encode, /Decode, /Range clipping;
  - Type 2 (exponential interpolation): /C0, /C1, /N;
  - Type 3 (stitching): /Functions, /Bounds, /Encode;
  - Type 4 (PostScript calculator): the whole operator set of 7.10.5
    (arithmetic, relational, boolean and bitwise operators, if / ifelse,
    the stack operators copy dup exch index pop roll), compiled once into
    a flat program with jumps, run on a fixed-size stack;
  - an array of 1-output functions acts as one n-output function (as
    shadings and tint transforms allow).

  Every function clips its inputs to /Domain and its outputs to /Range.
  Bad input never raises: a function that cannot be read is nil
  (PdfLoadFunction), a broken calculator program gives zeros.

  Compiles with Free Pascal ({$MODE DELPHI}) and Delphi 11+.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, Contnrs, ImgGif, ImgPdfParser;

const
  PdfFnMaxIO = 32;

type
  TPdfFnValues = array[0..PdfFnMaxIO - 1] of Double;
  TFnDoubleArray = array of Double;

  TPdfFunction = class
  protected
    FDomain: TFnDoubleArray;   (* 2 * NIn *)
    FRange: TFnDoubleArray;    (* 2 * NOut, empty = no clipping *)
    FNIn, FNOut: Integer;
    procedure DoEval(const Inp: TPdfFnValues; var Outp: TPdfFnValues); virtual; abstract;
  public
    (* Inp[0..NIn-1] -> Outp[0..NOut-1] *)
    procedure Eval(const Inp: TPdfFnValues; var Outp: TPdfFnValues);
    (* the common one-input case *)
    procedure Eval1(T: Double; var Outp: TPdfFnValues);
    property NIn: Integer read FNIn;
    property NOut: Integer read FNOut;
  end;

  (* a reference-counted holder, so records can carry a function *)
  IPdfFunctionRef = interface
    ['{6A3F2C41-1D7B-4E59-9C0A-5B8E2F7D1A93}']
    function Fn: TPdfFunction;
  end;

  TPdfFunctionRef = class(TInterfacedObject, IPdfFunctionRef)
  private
    FFn: TPdfFunction;
  public
    constructor Create(AFn: TPdfFunction);
    destructor Destroy; override;
    function Fn: TPdfFunction;
  end;

(* the function (or array of functions) Obj; nil when it cannot be read.
   The caller owns the result. *)
function PdfLoadFunction(F: TPdfFile; Obj: TPdfObj): TPdfFunction;

(* a Type 4 program on its own (exposed for tests) *)
function PdfCalcFunction(const Prog: string; NIn, NOut: Integer): TPdfFunction;

implementation

type
  TSampledFn = class(TPdfFunction)
  private
    FSize: array of Integer;
    FEncode, FDecode: TFnDoubleArray;
    FSamples: TFnDoubleArray;    (* normalised 0..1 *)
  protected
    procedure DoEval(const Inp: TPdfFnValues; var Outp: TPdfFnValues); override;
  end;

  TExpFn = class(TPdfFunction)
  private
    FC0, FC1: TFnDoubleArray;
    FN: Double;
  protected
    procedure DoEval(const Inp: TPdfFnValues; var Outp: TPdfFnValues); override;
  end;

  TStitchFn = class(TPdfFunction)
  private
    FFns: TObjectList;
    FBounds, FEncode: TFnDoubleArray;
  protected
    procedure DoEval(const Inp: TPdfFnValues; var Outp: TPdfFnValues); override;
  public
    destructor Destroy; override;
  end;

  TArrayFn = class(TPdfFunction)
  private
    FFns: TObjectList;
  protected
    procedure DoEval(const Inp: TPdfFnValues; var Outp: TPdfFnValues); override;
  public
    destructor Destroy; override;
  end;

  (* calculator ops *)
  TCalcOp = (coPush, coAbs, coAdd, coAtan, coCeiling, coCos, coCvi, coCvr, coDiv,
    coExp, coFloor, coIdiv, coLn, coLog, coMod, coMul, coNeg, coRound, coSin,
    coSqrt, coSub, coTruncate, coAnd, coBitshift, coEq, coFalse, coGe, coGt,
    coLe, coLt, coNe, coNot, coOr, coTrue, coXor, coCopy, coDup, coExch,
    coIndex, coPop, coRoll, coJmp, coJz);

  TCalcInstr = record
    Op: TCalcOp;
    Val: Double;      (* coPush *)
    Target: Integer;  (* coJmp / coJz *)
  end;
  TCalcProg = array of TCalcInstr;

  TCalcFn = class(TPdfFunction)
  private
    FProg: TCalcProg;
    FCount: Integer;
    FOk: Boolean;
    procedure Emit(Op: TCalcOp; V: Double; T: Integer);
    function Compile(const S: string; var P: Integer; Depth: Integer): Boolean;
  protected
    procedure DoEval(const Inp: TPdfFnValues; var Outp: TPdfFnValues); override;
  end;

function NumArray(F: TPdfFile; O: TPdfObj): TFnDoubleArray;
var
  I: Integer;
begin
  Result := nil;
  O := F.Resolve(O);
  if (O = nil) or (O.Kind <> pkArray) then Exit;
  SetLength(Result, O.Count);
  for I := 0 to O.Count - 1 do Result[I] := F.Resolve(O.Item(I)).AsNum;
end;

{ TPdfFunctionRef }

constructor TPdfFunctionRef.Create(AFn: TPdfFunction);
begin
  inherited Create;
  FFn := AFn;
end;

destructor TPdfFunctionRef.Destroy;
begin
  FFn.Free;
  inherited;
end;

function TPdfFunctionRef.Fn: TPdfFunction;
begin
  Result := FFn;
end;

{ TPdfFunction }

procedure TPdfFunction.Eval(const Inp: TPdfFnValues; var Outp: TPdfFnValues);
var
  X: TPdfFnValues;
  I: Integer;
begin
  for I := 0 to FNIn - 1 do
  begin
    X[I] := Inp[I];
    if IsNan(X[I]) then X[I] := 0;
    if 2 * I + 1 < Length(FDomain) then
    begin
      if X[I] < FDomain[2 * I] then X[I] := FDomain[2 * I];
      if X[I] > FDomain[2 * I + 1] then X[I] := FDomain[2 * I + 1];
    end;
  end;
  for I := 0 to FNOut - 1 do Outp[I] := 0;
  DoEval(X, Outp);
  if Length(FRange) >= 2 * FNOut then
    for I := 0 to FNOut - 1 do
    begin
      if IsNan(Outp[I]) then Outp[I] := FRange[2 * I];
      if Outp[I] < FRange[2 * I] then Outp[I] := FRange[2 * I];
      if Outp[I] > FRange[2 * I + 1] then Outp[I] := FRange[2 * I + 1];
    end;
end;

procedure TPdfFunction.Eval1(T: Double; var Outp: TPdfFnValues);
var
  X: TPdfFnValues;
begin
  X[0] := T;
  Eval(X, Outp);
end;

{ TSampledFn }

procedure TSampledFn.DoEval(const Inp: TPdfFnValues; var Outp: TPdfFnValues);
var
  I0: array[0..7] of Integer;
  Fr: array[0..7] of Double;
  M, I, J, K, Idx, Stride, Corner: Integer;
  W, V, D0, D1: Double;
begin
  M := FNIn;
  if M > 8 then M := 8;
  for I := 0 to M - 1 do
  begin
    D0 := FDomain[2 * I];
    D1 := FDomain[2 * I + 1];
    if D1 = D0 then V := FEncode[2 * I]
    else V := FEncode[2 * I] + (Inp[I] - D0) * (FEncode[2 * I + 1] - FEncode[2 * I]) / (D1 - D0);
    if V < 0 then V := 0;
    if V > FSize[I] - 1 then V := FSize[I] - 1;
    I0[I] := Floor(V);
    if I0[I] >= FSize[I] - 1 then I0[I] := Max(0, FSize[I] - 2);
    Fr[I] := V - I0[I];
    if FSize[I] = 1 then
    begin
      I0[I] := 0;
      Fr[I] := 0;
    end;
  end;
  for J := 0 to FNOut - 1 do
  begin
    V := 0;
    for Corner := 0 to (1 shl M) - 1 do
    begin
      W := 1;
      Idx := 0;
      Stride := 1;
      for I := 0 to M - 1 do
      begin
        if (Corner shr I) and 1 <> 0 then
        begin
          W := W * Fr[I];
          K := I0[I] + 1;
          if K > FSize[I] - 1 then K := FSize[I] - 1;
        end
        else
        begin
          W := W * (1 - Fr[I]);
          K := I0[I];
        end;
        Idx := Idx + K * Stride;
        Stride := Stride * FSize[I];
      end;
      if W = 0 then Continue;
      K := Idx * FNOut + J;
      if (K >= 0) and (K < Length(FSamples)) then V := V + W * FSamples[K];
    end;
    Outp[J] := FDecode[2 * J] + V * (FDecode[2 * J + 1] - FDecode[2 * J]);
  end;
end;

{ TExpFn }

procedure TExpFn.DoEval(const Inp: TPdfFnValues; var Outp: TPdfFnValues);
var
  X, P: Double;
  J: Integer;
begin
  X := Inp[0];
  if FN = 1 then P := X
  else if (X < 0) and (Frac(FN) <> 0) then P := 0
  else if (X = 0) and (FN < 0) then P := 0
  else P := Power(X, FN);
  for J := 0 to FNOut - 1 do
    Outp[J] := FC0[J] + P * (FC1[J] - FC0[J]);
end;

{ TStitchFn }

destructor TStitchFn.Destroy;
begin
  FFns.Free;
  inherited;
end;

procedure TStitchFn.DoEval(const Inp: TPdfFnValues; var Outp: TPdfFnValues);
var
  X, Lo, Hi, E0, E1: Double;
  K, N: Integer;
  Sub: TPdfFunction;
  Y: TPdfFnValues;
begin
  X := Inp[0];
  N := FFns.Count;
  if N = 0 then Exit;
  K := 0;
  while (K < N - 1) and (K < Length(FBounds)) and (X >= FBounds[K]) do Inc(K);
  if K = 0 then Lo := FDomain[0] else Lo := FBounds[K - 1];
  if K >= N - 1 then Hi := FDomain[1] else Hi := FBounds[K];
  if 2 * K + 1 < Length(FEncode) then
  begin
    E0 := FEncode[2 * K];
    E1 := FEncode[2 * K + 1];
  end
  else
  begin
    E0 := 0;
    E1 := 1;
  end;
  if Hi = Lo then Y[0] := E0
  else Y[0] := E0 + (X - Lo) * (E1 - E0) / (Hi - Lo);
  Sub := TPdfFunction(FFns[K]);
  Sub.Eval(Y, Outp);
end;

{ TArrayFn }

destructor TArrayFn.Destroy;
begin
  FFns.Free;
  inherited;
end;

procedure TArrayFn.DoEval(const Inp: TPdfFnValues; var Outp: TPdfFnValues);
var
  I: Integer;
  Y: TPdfFnValues;
begin
  for I := 0 to FFns.Count - 1 do
  begin
    TPdfFunction(FFns[I]).Eval(Inp, Y);
    if I < PdfFnMaxIO then Outp[I] := Y[0];
  end;
end;

{ TCalcFn }

procedure TCalcFn.Emit(Op: TCalcOp; V: Double; T: Integer);
begin
  if FCount >= Length(FProg) then SetLength(FProg, FCount * 2 + 16);
  FProg[FCount].Op := Op;
  FProg[FCount].Val := V;
  FProg[FCount].Target := T;
  Inc(FCount);
end;

const
  CalcNames: array[coAbs..coRoll] of string = ('abs', 'add', 'atan', 'ceiling', 'cos',
    'cvi', 'cvr', 'div', 'exp', 'floor', 'idiv', 'ln', 'log', 'mod', 'mul', 'neg',
    'round', 'sin', 'sqrt', 'sub', 'truncate', 'and', 'bitshift', 'eq', 'false',
    'ge', 'gt', 'le', 'lt', 'ne', 'not', 'or', 'true', 'xor', 'copy', 'dup', 'exch',
    'index', 'pop', 'roll');

function IsCalcWhite(C: Char): Boolean;
begin
  Result := (C = #0) or (C = #9) or (C = #10) or (C = #12) or (C = #13) or (C = ' ');
end;

(* compiles the body of a { } procedure starting after '{'; P ends after '}' *)
function TCalcFn.Compile(const S: string; var P: Integer; Depth: Integer): Boolean;
var
  Tok: string;
  Q, N, JzAt, JmpAt, Blocks, I: Integer;
  V: Double;
  Op: TCalcOp;
  Found: Boolean;
  BlockStart: array[0..1] of Integer;
  BlockEnd: array[0..1] of Integer;
  FS: TFormatSettings;
  (* the code of the pending { } blocks is compiled into a temporary area:
     we compile in place and patch jumps instead *)
begin
  Result := False;
  if Depth > 32 then Exit;
  FS := FormatSettings;
  FS.DecimalSeparator := '.';
  Blocks := 0;
  N := Length(S);
  while P <= N do
  begin
    while (P <= N) and IsCalcWhite(S[P]) do Inc(P);
    if P > N then Exit;
    if S[P] = '}' then
    begin
      Inc(P);
      Result := Blocks = 0;
      Exit;
    end;
    if S[P] = '{' then
    begin
      (* a nested procedure, used by if / ifelse: compiled as
         jz <after> ... ; for the second block of ifelse a jmp is added *)
      Inc(P);
      if Blocks >= 2 then Exit;
      (* placeholder jump, patched when the operator is known *)
      BlockStart[Blocks] := FCount;
      Emit(coJmp, 0, -1);
      if not Compile(S, P, Depth + 1) then Exit;
      BlockEnd[Blocks] := FCount;
      Inc(Blocks);
      Continue;
    end;
    Q := P;
    while (P <= N) and not IsCalcWhite(S[P]) and (S[P] <> '{') and (S[P] <> '}') do Inc(P);
    Tok := Copy(S, Q, P - Q);
    if Tok = '' then
    begin
      Inc(P);
      Continue;
    end;
    if (Tok = 'if') or (Tok = 'ifelse') then
    begin
      (* layout so far: [cond...] B0: jmp(placeholder) body0 [B1: jmp body1]
         rewrite: the placeholder of body0 becomes "jz end0"; for ifelse
         body0 ends with a jmp over body1 (that is B1's placeholder) *)
      if (Tok = 'if') and (Blocks = 1) then
      begin
        FProg[BlockStart[0]].Op := coJz;
        FProg[BlockStart[0]].Target := BlockEnd[0];
      end
      else if (Tok = 'ifelse') and (Blocks = 2) then
      begin
        JzAt := BlockStart[0];
        JmpAt := BlockStart[1];
        FProg[JzAt].Op := coJz;
        FProg[JzAt].Target := JmpAt + 1;
        FProg[JmpAt].Op := coJmp;
        FProg[JmpAt].Target := BlockEnd[1];
      end
      else
        Exit;
      Blocks := 0;
      Continue;
    end;
    if Blocks > 0 then Exit; (* a procedure must be followed by if / ifelse *)
    Found := False;
    for Op := coAbs to coRoll do
      if CalcNames[Op] = Tok then
      begin
        Emit(Op, 0, 0);
        Found := True;
        Break;
      end;
    if Found then Continue;
    if TryStrToFloat(Tok, V, FS) then
      Emit(coPush, V, 0)
    else
    begin
      (* radix numbers like 16#FF *)
      I := Pos('#', Tok);
      if I > 0 then
      begin
        V := StrToIntDef('$' + Copy(Tok, I + 1, MaxInt), 0);
        Emit(coPush, V, 0);
      end
      else
        Exit;
    end;
  end;
end;

procedure TCalcFn.DoEval(const Inp: TPdfFnValues; var Outp: TPdfFnValues);
const
  MaxStack = 100;
var
  St: array[0..MaxStack - 1] of Double;
  SP, PC, I, N, J, Steps: Integer;
  A, B: Double;
  IA, IB: Int64;
  Tmp: array[0..MaxStack - 1] of Double;
  function Pop: Double;
  begin
    if SP > 0 then
    begin
      Dec(SP);
      Pop := St[SP];
    end
    else
      Pop := 0;
  end;
  procedure Push(V: Double);
  begin
    if SP < MaxStack then
    begin
      St[SP] := V;
      Inc(SP);
    end;
  end;
begin
  if not FOk then Exit;
  SP := 0;
  for I := 0 to FNIn - 1 do Push(Inp[I]);
  PC := 0;
  Steps := 0;
  while (PC < FCount) and (Steps < 100000) do
  begin
    Inc(Steps);
    case FProg[PC].Op of
      coPush: Push(FProg[PC].Val);
      coAbs: Push(Abs(Pop));
      coAdd: begin B := Pop; A := Pop; Push(A + B); end;
      coAtan:
        begin
          B := Pop; A := Pop;
          if (A = 0) and (B = 0) then Push(0)
          else
          begin
            A := RadToDeg(ArcTan2(A, B));
            if A < 0 then A := A + 360;
            Push(A);
          end;
        end;
      coCeiling: Push(Ceil(Pop));
      coCos: Push(Cos(DegToRad(Pop)));
      coCvi: Push(Trunc(Pop));
      coCvr: ;
      coDiv: begin B := Pop; A := Pop; if B = 0 then Push(0) else Push(A / B); end;
      coExp:
        begin
          B := Pop; A := Pop;
          if (A < 0) and (Frac(B) <> 0) then Push(0)
          else if (A = 0) and (B < 0) then Push(0)
          else Push(Power(A, B));
        end;
      coFloor: Push(Floor(Pop));
      coIdiv:
        begin
          IB := Trunc(Pop); IA := Trunc(Pop);
          if IB = 0 then Push(0) else Push(IA div IB);
        end;
      coLn: begin A := Pop; if A > 0 then Push(Ln(A)) else Push(0); end;
      coLog: begin A := Pop; if A > 0 then Push(Log10(A)) else Push(0); end;
      coMod:
        begin
          IB := Trunc(Pop); IA := Trunc(Pop);
          if IB = 0 then Push(0) else Push(IA mod IB);
        end;
      coMul: begin B := Pop; A := Pop; Push(A * B); end;
      coNeg: Push(-Pop);
      coRound: Push(Floor(Pop + 0.5));
      coSin: Push(Sin(DegToRad(Pop)));
      coSqrt: begin A := Pop; if A >= 0 then Push(Sqrt(A)) else Push(0); end;
      coSub: begin B := Pop; A := Pop; Push(A - B); end;
      coTruncate: Push(Trunc(Pop));
      coAnd: begin IB := Trunc(Pop); IA := Trunc(Pop); Push(IA and IB); end;
      coOr: begin IB := Trunc(Pop); IA := Trunc(Pop); Push(IA or IB); end;
      coXor: begin IB := Trunc(Pop); IA := Trunc(Pop); Push(IA xor IB); end;
      coNot:
        begin
          (* booleans are 0 / 1 here: not of a boolean flips it, of an
             integer is the bitwise complement *)
          IA := Trunc(Pop);
          if (IA = 0) or (IA = 1) then Push(1 - IA) else Push(not IA);
        end;
      coBitshift:
        begin
          IB := Trunc(Pop); IA := Trunc(Pop);
          if IB >= 0 then Push((IA shl IB) and $FFFFFFFF) else Push(IA shr (-IB));
        end;
      coEq: begin B := Pop; A := Pop; Push(Ord(A = B)); end;
      coNe: begin B := Pop; A := Pop; Push(Ord(A <> B)); end;
      coGe: begin B := Pop; A := Pop; Push(Ord(A >= B)); end;
      coGt: begin B := Pop; A := Pop; Push(Ord(A > B)); end;
      coLe: begin B := Pop; A := Pop; Push(Ord(A <= B)); end;
      coLt: begin B := Pop; A := Pop; Push(Ord(A < B)); end;
      coTrue: Push(1);
      coFalse: Push(0);
      coCopy:
        begin
          N := Trunc(Pop);
          if (N > 0) and (N <= SP) and (SP + N <= MaxStack) then
          begin
            for J := 0 to N - 1 do St[SP + J] := St[SP - N + J];
            SP := SP + N;
          end;
        end;
      coDup: if SP > 0 then Push(St[SP - 1]);
      coExch:
        if SP >= 2 then
        begin
          A := St[SP - 1]; St[SP - 1] := St[SP - 2]; St[SP - 2] := A;
        end;
      coIndex:
        begin
          N := Trunc(Pop);
          if (N >= 0) and (N < SP) then Push(St[SP - 1 - N]) else Push(0);
        end;
      coPop: Pop;
      coRoll:
        begin
          J := Trunc(Pop);
          N := Trunc(Pop);
          if (N > 0) and (N <= SP) then
          begin
            J := J mod N;
            if J < 0 then J := J + N;
            for I := 0 to N - 1 do Tmp[(I + J) mod N] := St[SP - N + I];
            for I := 0 to N - 1 do St[SP - N + I] := Tmp[I];
          end;
        end;
      coJmp:
        begin
          PC := FProg[PC].Target;
          Continue;
        end;
      coJz:
        begin
          if Pop = 0 then
          begin
            PC := FProg[PC].Target;
            Continue;
          end;
        end;
    end;
    Inc(PC);
  end;
  (* the outputs are the top NOut values *)
  for I := 0 to FNOut - 1 do
  begin
    J := SP - FNOut + I;
    if J >= 0 then Outp[I] := St[J] else Outp[I] := 0;
  end;
end;

function PdfCalcFunction(const Prog: string; NIn, NOut: Integer): TPdfFunction;
var
  C: TCalcFn;
  P, I: Integer;
begin
  C := TCalcFn.Create;
  C.FNIn := Max(0, Min(PdfFnMaxIO, NIn));
  C.FNOut := Max(1, Min(PdfFnMaxIO, NOut));
  SetLength(C.FDomain, 2 * C.FNIn);
  for I := 0 to C.FNIn - 1 do
  begin
    C.FDomain[2 * I] := -1E30;
    C.FDomain[2 * I + 1] := 1E30;
  end;
  P := Pos('{', Prog);
  C.FOk := False;
  if P > 0 then
  begin
    Inc(P);
    C.FOk := C.Compile(Prog, P, 0);
  end;
  Result := C;
end;

function LoadFn(F: TPdfFile; Obj: TPdfObj; Depth: Integer): TPdfFunction;
var
  FT, I, J, NIn, NOut, Bps, Total, K: Integer;
  Dom, Rng, Arr: TFnDoubleArray;
  S: TSampledFn;
  E: TExpFn;
  St: TStitchFn;
  Af: TArrayFn;
  Sub: TPdfFunction;
  FnsObj: TPdfObj;
  Sd: TPdfStreamData;
  Bit: Int64;
  V, MaxV: Double;
  B, Bi: Integer;
  Prog: string;
begin
  Result := nil;
  if Depth > 8 then Exit;
  Obj := F.Resolve(Obj);
  if Obj = nil then Exit;
  if Obj.Kind = pkArray then
  begin
    Af := TArrayFn.Create;
    Af.FFns := TObjectList.Create(True);
    Af.FNIn := 1;
    for I := 0 to Obj.Count - 1 do
    begin
      Sub := LoadFn(F, Obj.Item(I), Depth + 1);
      if Sub = nil then
      begin
        Af.Free;
        Exit;
      end;
      Af.FFns.Add(Sub);
      Af.FNIn := Sub.NIn;
    end;
    if (Af.FFns.Count = 0) or (Af.FFns.Count > PdfFnMaxIO) then
    begin
      Af.Free;
      Exit;
    end;
    Af.FNOut := Af.FFns.Count;
    Af.FDomain := Copy(TPdfFunction(Af.FFns[0]).FDomain);
    Result := Af;
    Exit;
  end;
  if not (Obj.Kind in [pkDict, pkStream]) then Exit;
  FT := F.DictInt(Obj, 'FunctionType', -1);
  Dom := NumArray(F, F.DictGet(Obj, 'Domain'));
  Rng := NumArray(F, F.DictGet(Obj, 'Range'));
  NIn := Length(Dom) div 2;
  if (NIn < 1) or (NIn > PdfFnMaxIO) then Exit;
  try
    case FT of
      0:
        begin
          if Obj.Kind <> pkStream then Exit;
          NOut := Length(Rng) div 2;
          if (NOut < 1) or (NOut > PdfFnMaxIO) or (NIn > 8) then Exit;
          S := TSampledFn.Create;
          Result := S;
          S.FNIn := NIn;
          S.FNOut := NOut;
          S.FDomain := Dom;
          S.FRange := Rng;
          Arr := NumArray(F, F.DictGet(Obj, 'Size'));
          if Length(Arr) < NIn then begin FreeAndNil(Result); Exit; end;
          SetLength(S.FSize, NIn);
          Total := 1;
          for I := 0 to NIn - 1 do
          begin
            S.FSize[I] := Max(1, Round(Arr[I]));
            if Total > 16 * 1000 * 1000 div S.FSize[I] then begin FreeAndNil(Result); Exit; end;
            Total := Total * S.FSize[I];
          end;
          S.FEncode := NumArray(F, F.DictGet(Obj, 'Encode'));
          if Length(S.FEncode) < 2 * NIn then
          begin
            SetLength(S.FEncode, 2 * NIn);
            for I := 0 to NIn - 1 do
            begin
              S.FEncode[2 * I] := 0;
              S.FEncode[2 * I + 1] := S.FSize[I] - 1;
            end;
          end;
          S.FDecode := NumArray(F, F.DictGet(Obj, 'Decode'));
          if Length(S.FDecode) < 2 * NOut then S.FDecode := Copy(Rng);
          Bps := F.DictInt(Obj, 'BitsPerSample', 8);
          if not (Bps in [1, 2, 4, 8, 12, 16, 24, 32]) then Bps := 8;
          Sd := F.DecodeStream(Obj);
          SetLength(S.FSamples, Total * NOut);
          MaxV := Power(2, Bps) - 1;
          Bit := 0;
          for K := 0 to Total * NOut - 1 do
          begin
            V := 0;
            for Bi := 0 to Bps - 1 do
            begin
              J := Integer(Bit shr 3);
              if J < Length(Sd.Data) then B := (Sd.Data[J] shr (7 - (Bit and 7))) and 1 else B := 0;
              V := V * 2 + B;
              Inc(Bit);
            end;
            S.FSamples[K] := V / MaxV;
          end;
        end;
      2:
        begin
          E := TExpFn.Create;
          Result := E;
          E.FNIn := 1;
          E.FDomain := Dom;
          E.FRange := Rng;
          E.FC0 := NumArray(F, F.DictGet(Obj, 'C0'));
          E.FC1 := NumArray(F, F.DictGet(Obj, 'C1'));
          if Length(E.FC0) = 0 then begin SetLength(E.FC0, 1); E.FC0[0] := 0; end;
          if Length(E.FC1) = 0 then begin SetLength(E.FC1, 1); E.FC1[0] := 1; end;
          NOut := Min(Length(E.FC0), Length(E.FC1));
          if (NOut < 1) or (NOut > PdfFnMaxIO) then begin FreeAndNil(Result); Exit; end;
          E.FNOut := NOut;
          E.FN := F.DictNum(Obj, 'N', 1);
        end;
      3:
        begin
          St := TStitchFn.Create;
          Result := St;
          St.FNIn := 1;
          St.FDomain := Dom;
          St.FRange := Rng;
          St.FFns := TObjectList.Create(True);
          FnsObj := F.DictGet(Obj, 'Functions');
          if (FnsObj = nil) or (FnsObj.Kind <> pkArray) or (FnsObj.Count = 0) then
          begin
            FreeAndNil(Result);
            Exit;
          end;
          St.FNOut := PdfFnMaxIO;
          for I := 0 to FnsObj.Count - 1 do
          begin
            Sub := LoadFn(F, FnsObj.Item(I), Depth + 1);
            if Sub = nil then begin FreeAndNil(Result); Exit; end;
            St.FFns.Add(Sub);
            St.FNOut := Min(St.FNOut, Sub.NOut);
          end;
          St.FBounds := NumArray(F, F.DictGet(Obj, 'Bounds'));
          St.FEncode := NumArray(F, F.DictGet(Obj, 'Encode'));
        end;
      4:
        begin
          if Obj.Kind <> pkStream then Exit;
          NOut := Length(Rng) div 2;
          if (NOut < 1) or (NOut > PdfFnMaxIO) then Exit;
          Sd := F.DecodeStream(Obj);
          Prog := PdfBytesToStr(Sd.Data);
          Result := PdfCalcFunction(Prog, NIn, NOut);
          Result.FDomain := Dom;
          Result.FRange := Rng;
        end;
    end;
  except
    on Ex: EImgFormat do FreeAndNil(Result);
  end;
end;

function PdfLoadFunction(F: TPdfFile; Obj: TPdfObj): TPdfFunction;
begin
  Result := LoadFn(F, Obj, 0);
end;

end.
