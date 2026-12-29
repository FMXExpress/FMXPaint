program TestAv1Enc;

(*
  FMXPaint - AV1 still picture encoder tests (console).
  Build:
    fpc -Mdelphi -O2 -Cr -Fu../src TestAv1Enc.dpr
  Exit code 1 when any check fails.

  1. Symbol encoder vs a spec-faithful symbol decoder (8.2): random symbols,
     bools and literals, CDF adaptation on both sides, exit_symbol padding
     conformance.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgGif, ImgAv1Image, ImgAv1Tables, ImgAv1Recon, ImgAv1Enc, ImgAv1Dec;

var
  Passed, Failed: Integer;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then
    Inc(Passed)
  else
  begin
    Inc(Failed);
    WriteLn('FAIL: ', Msg);
  end;
end;

(* ---------------- spec symbol decoder (8.2) ---------------- *)

type
  TSpecSymDec = record
    Data: TBytes;
    BitPos: Integer;   (* get_position() *)
    EndPos: Integer;   (* bit position of the end of the tile data *)
    SymbolValue, SymbolRange, SymbolMaxBits: Integer;
    DisableUpdate: Boolean;
  end;

function SpecF(var D: TSpecSymDec; N: Integer): Integer;
var
  I, B: Integer;
begin
  Result := 0;
  for I := 0 to N - 1 do
  begin
    if (D.BitPos shr 3) < Length(D.Data) then
      B := (D.Data[D.BitPos shr 3] shr (7 - (D.BitPos and 7))) and 1
    else
      B := 0;
    Result := Result * 2 + B;
    Inc(D.BitPos);
  end;
end;

function FloorLog2(X: Integer): Integer;
begin
  Result := -1;
  while X > 0 do
  begin
    Inc(Result);
    X := X shr 1;
  end;
end;

procedure SpecInit(var D: TSpecSymDec; const Data: TBytes; Sz: Integer);
var
  NumBits, Buf, Padded: Integer;
begin
  D.Data := Data;
  D.BitPos := 0;
  D.EndPos := Sz * 8;
  NumBits := Min(Sz * 8, 15);
  Buf := SpecF(D, NumBits);
  Padded := Buf shl (15 - NumBits);
  D.SymbolValue := ((1 shl 15) - 1) xor Padded;
  D.SymbolRange := 1 shl 15;
  D.SymbolMaxBits := 8 * Sz - 15;
end;

function SpecReadSymbol(var D: TSpecSymDec; Cdf: PAv1Cdf; N: Integer): Integer;
var
  Cur, Prev, F, Sym, Bits, NumBits, NewData, Padded, Rate, Tmp, I: Integer;
begin
  Cur := D.SymbolRange;
  Sym := -1;
  repeat
    Inc(Sym);
    Prev := Cur;
    F := (1 shl 15) - Cdf^[Sym];
    Cur := ((D.SymbolRange shr 8) * (F shr EC_PROB_SHIFT)) shr (7 - EC_PROB_SHIFT);
    Cur := Cur + EC_MIN_PROB * (N - Sym - 1);
  until D.SymbolValue >= Cur;
  D.SymbolRange := Prev - Cur;
  D.SymbolValue := D.SymbolValue - Cur;
  Bits := 15 - FloorLog2(D.SymbolRange);
  D.SymbolRange := D.SymbolRange shl Bits;
  NumBits := Min(Bits, Max(0, D.SymbolMaxBits));
  NewData := SpecF(D, NumBits);
  Padded := NewData shl (Bits - NumBits);
  D.SymbolValue := Padded xor (((D.SymbolValue + 1) shl Bits) - 1);
  D.SymbolMaxBits := D.SymbolMaxBits - Bits;
  if not D.DisableUpdate then
  begin
    Rate := 3 + Ord(Cdf^[N] > 15) + Ord(Cdf^[N] > 31) + Min(FloorLog2(N), 2);
    Tmp := 0;
    for I := 0 to N - 2 do
    begin
      if I = Sym then
        Tmp := 1 shl 15;
      if Tmp < Cdf^[I] then
        Cdf^[I] := Cdf^[I] - ((Cdf^[I] - Tmp) shr Rate)
      else
        Cdf^[I] := Cdf^[I] + ((Tmp - Cdf^[I]) shr Rate);
    end;
    if Cdf^[N] < 32 then
      Cdf^[N] := Cdf^[N] + 1;
  end;
  Result := Sym;
end;

function SpecReadBool(var D: TSpecSymDec): Integer;
var
  C: TAv1Cdf;
  Save: Boolean;
begin
  C[0] := 1 shl 14;
  C[1] := 1 shl 15;
  C[2] := 0;
  Save := D.DisableUpdate;
  D.DisableUpdate := True;
  Result := SpecReadSymbol(D, @C, 2);
  D.DisableUpdate := Save;
end;

function SpecReadLiteral(var D: TSpecSymDec; N: Integer): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to N - 1 do
    Result := 2 * Result + SpecReadBool(D);
end;

(* exit_symbol conformance: returns '' if fine *)
function SpecExit(var D: TSpecSymDec): string;
var
  TrailingBitPosition, PaddingEnd, X, B: Integer;
begin
  Result := '';
  if D.SymbolMaxBits < -14 then
  begin
    Result := 'SymbolMaxBits < -14';
    Exit;
  end;
  TrailingBitPosition := D.BitPos - Min(15, D.SymbolMaxBits + 15);
  D.BitPos := D.BitPos + Max(0, D.SymbolMaxBits);
  PaddingEnd := D.BitPos;
  if PaddingEnd <> D.EndPos then
    Result := 'padding end mismatch';
  if (TrailingBitPosition shr 3) >= Length(D.Data) then
  begin
    Result := 'trailing bit outside data';
    Exit;
  end;
  B := (D.Data[TrailingBitPosition shr 3] shr (7 - (TrailingBitPosition and 7))) and 1;
  if B <> 1 then
    Result := 'trailing bit is 0';
  for X := TrailingBitPosition + 1 to PaddingEnd - 1 do
  begin
    B := (D.Data[X shr 3] shr (7 - (X and 7))) and 1;
    if B <> 0 then
    begin
      Result := 'nonzero padding bit';
      Exit;
    end;
  end;
end;

(* ---------------- symbol coder test ---------------- *)

type
  TEvent = record
    Kind: Integer;   (* 0 symbol, 1 bool, 2 literal *)
    CdfIdx, N, Value, NBits: Integer;
  end;

procedure RandomCdf(var C: TAv1Cdf; N: Integer);
var
  P: array[0..15] of Double;
  I, Acc, V, Prev: Integer;
  S: Double;
begin
  S := 0;
  for I := 0 to N - 1 do
  begin
    P[I] := Random * Random + 0.001;
    if Random(4) = 0 then P[I] := P[I] * 30;
    S := S + P[I];
  end;
  Acc := 0;
  Prev := 0;
  for I := 0 to N - 2 do
  begin
    Acc := Acc + Round(P[I] / S * 32768);
    V := Acc;
    if V <= Prev then V := Prev + 1;
    if V > 32768 - (N - 1 - I) then V := 32768 - (N - 1 - I);
    C[I] := V;
    Prev := V;
  end;
  C[N - 1] := 32768;
  C[N] := 0;
end;

procedure TestSymbolCoder;
const
  NCdfs = 20;
var
  EncCdf, DecCdf: array[0..NCdfs - 1] of TAv1Cdf;
  CdfN: array[0..NCdfs - 1] of Integer;
  Ev: array of TEvent;
  W: TAv1SymWriter;
  D: TSpecSymDec;
  Data: TBytes;
  Round_, I, NEv, V, Bad: Integer;
  Msg: string;
begin
  RandSeed := 12345;
  for Round_ := 0 to 399 do
  begin
    for I := 0 to NCdfs - 1 do
    begin
      CdfN[I] := 2 + Random(15);
      RandomCdf(EncCdf[I], CdfN[I]);
      DecCdf[I] := EncCdf[I];
    end;
    case Round_ mod 4 of
      0: NEv := Random(4);
      1: NEv := Random(40);
    else
      NEv := Random(5000);
    end;
    SetLength(Ev, NEv);
    for I := 0 to NEv - 1 do
    begin
      Ev[I].Kind := Random(10);
      if Ev[I].Kind < 7 then Ev[I].Kind := 0 else if Ev[I].Kind < 9 then Ev[I].Kind := 1 else Ev[I].Kind := 2;
      Ev[I].CdfIdx := Random(NCdfs);
      Ev[I].N := CdfN[Ev[I].CdfIdx];
      if Ev[I].Kind = 0 then
      begin
        (* skewed choice: mostly symbol 0 or a favourite *)
        if Random(3) = 0 then Ev[I].Value := Random(Ev[I].N)
        else Ev[I].Value := (Ev[I].CdfIdx * 7) mod Ev[I].N;
      end
      else if Ev[I].Kind = 1 then
        Ev[I].Value := Random(2)
      else
      begin
        Ev[I].NBits := 1 + Random(16);
        Ev[I].Value := Random(1 shl Ev[I].NBits);
      end;
    end;
    Av1SymInit(W);
    for I := 0 to NEv - 1 do
      case Ev[I].Kind of
        0: Av1SymEncode(W, @EncCdf[Ev[I].CdfIdx], Ev[I].N, Ev[I].Value);
        1: Av1SymBool(W, Ev[I].Value);
        2: Av1SymLiteral(W, Ev[I].NBits, Ev[I].Value);
      end;
    Data := Av1SymFinish(W);
    SpecInit(D, Data, Length(Data));
    D.DisableUpdate := False;
    Bad := -1;
    for I := 0 to NEv - 1 do
    begin
      case Ev[I].Kind of
        0: V := SpecReadSymbol(D, @DecCdf[Ev[I].CdfIdx], Ev[I].N);
        1: V := SpecReadBool(D);
      else
        V := SpecReadLiteral(D, Ev[I].NBits);
      end;
      if V <> Ev[I].Value then
      begin
        Bad := I;
        Break;
      end;
    end;
    Check(Bad < 0, Format('symbol round %d: mismatch at event %d of %d', [Round_, Bad, NEv]));
    if Bad < 0 then
    begin
      Msg := SpecExit(D);
      Check(Msg = '', Format('symbol round %d (%d events, %d bytes): exit: %s', [Round_, NEv, Length(Data), Msg]));
      for I := 0 to NCdfs - 1 do
        if not CompareMem(@EncCdf[I], @DecCdf[I], SizeOf(TAv1Cdf)) then
        begin
          Check(False, Format('symbol round %d: cdf %d differs after adaptation', [Round_, I]));
          Break;
        end;
    end;
  end;
end;

(* ---------------- forward transforms vs the decoder's inverse ---------------- *)

function TxTypeAllowed(TxSz, TxType: Integer): Boolean;
var
  W, H: Integer;
begin
  W := Tx_Width[TxSz];
  H := Tx_Height[TxSz];
  Result := True;
  if Max(W, H) >= 64 then
    Result := TxType = DCT_DCT
  else if Max(W, H) = 32 then
    Result := (TxType = DCT_DCT) or (TxType = IDTX)
  else if (TxType <> DCT_DCT) and (TxType <> IDTX) and (Min(W, H) >= 32) then
    Result := False;
  if Result and (Max(W, H) = 32) and (TxType = IDTX) and (Max(W, H) > 32) then
    Result := False;
end;

procedure TestTransforms;
var
  Ctx: TAv1ReconCtx;
  TxSz, TxType, W, H, TW, TH, I, J, N, MaxErr, E: Integer;
  Res, Dq, Back: TAv1IntArray;
  Coef: array of Single;
  Q: array[0..3] of Integer;
  Rec4: TAv1IntArray;
  WRes: TAv1IntArray;
begin
  Av1ReconInit(Ctx);
  SetLength(Res, 64 * 64);
  SetLength(Back, 64 * 64);
  SetLength(Dq, 32 * 32);
  SetLength(Coef, 64 * 64);
  RandSeed := 777;
  for TxSz := 0 to 18 do
    for TxType := 0 to 15 do
    begin
      if not TxTypeAllowed(TxSz, TxType) then
        Continue;
      W := Tx_Width[TxSz];
      H := Tx_Height[TxSz];
      TW := Min(32, W);
      TH := Min(32, H);
      N := 3;
      while N > 0 do
      begin
        Dec(N);
        (* smooth-ish residual so 64-point truncation loses little *)
        for I := 0 to H - 1 do
          for J := 0 to W - 1 do
            if (W = 64) or (H = 64) then
              Res[I * W + J] := Round(100 * Sin(I * 0.07 + N) * Cos(J * 0.05))
            else
              Res[I * W + J] := Random(511) - 255;
        Av1FwdTransform(TxSz, TxType, Res, 0, W, Coef);
        for I := 0 to TW * TH - 1 do
          Dq[I] := Round(Coef[I]);
        Av1InverseTransformBlock(Ctx, TxSz, TxType, False, 8, Dq, Back);
        (* undo the reconstruct flips *)
        MaxErr := 0;
        for I := 0 to H - 1 do
          for J := 0 to W - 1 do
          begin
            case TxType of
              FLIPADST_DCT, FLIPADST_ADST, V_FLIPADST:
                E := Back[(H - 1 - I) * W + J];
              DCT_FLIPADST, ADST_FLIPADST, H_FLIPADST:
                E := Back[I * W + (W - 1 - J)];
              FLIPADST_FLIPADST:
                E := Back[(H - 1 - I) * W + (W - 1 - J)];
            else
              E := Back[I * W + J];
            end;
            MaxErr := Max(MaxErr, Abs(E - Res[I * W + J]));
          end;
        Check(MaxErr <= 3, Format('fwd/inv tx size %d type %d: max err %d', [TxSz, TxType, MaxErr]));
      end;
    end;
  (* WHT: exact *)
  SetLength(WRes, 16);
  SetLength(Rec4, 16);
  for N := 0 to 999 do
  begin
    for I := 0 to 15 do
      WRes[I] := Random(8191) - 4095;
    Av1FwdWht(WRes, 0, 4, Rec4);
    for I := 0 to 15 do
      Dq[I] := Rec4[I] * 4;
    Av1InverseTransformBlock(Ctx, TX_4X4, DCT_DCT, True, 12, Dq, Back);
    E := 0;
    for I := 0 to 15 do
      if Back[I] <> WRes[I] then
        Inc(E);
    Check(E = 0, Format('WHT round trip %d: %d mismatches', [N, E]));
  end;
  if Q[0] = 0 then ;
end;

(* ---------------- end to end with dav1d ---------------- *)

var
  TmpDir: string;
  HaveDav1d: Boolean;

procedure SaveBytes(const FileName: string; const B: TBytes);
var
  F: TFileStream;
begin
  F := TFileStream.Create(FileName, fmCreate);
  try
    if Length(B) > 0 then
      F.WriteBuffer(B[0], Length(B));
  finally
    F.Free;
  end;
end;

function LoadBytes(const FileName: string): TBytes;
var
  F: TFileStream;
begin
  SetLength(Result, 0);
  if not FileExists(FileName) then
    Exit;
  F := TFileStream.Create(FileName, fmOpenRead);
  try
    SetLength(Result, F.Size);
    if F.Size > 0 then
      F.ReadBuffer(Result[0], F.Size);
  finally
    F.Free;
  end;
end;

function RunShell(const Cmd: string): Integer;
begin
  Result := ExecuteProcess('/bin/sh', ['-c', Cmd]);
end;

(* Decodes an OBU stream with dav1d into Img (allocated like the source).
   Returns '' or an error text. *)
function Dav1dDecode(const Obus: TBytes; const Name: string; var Img: TAv1Image;
  W, H, BitDepth: Integer; Mono: Boolean; SubX, SubY: Integer): string;
var
  Stream, Y4m: TBytes;
  P, Pos, I, X, Y, PW, PH, BPS: Integer;
  ObuFile, Y4mFile, LogFile: string;
begin
  Result := '';
  SetLength(Stream, 2);
  Stream[0] := $12;  (* temporal delimiter *)
  Stream[1] := 0;
  SetLength(Stream, 2 + Length(Obus));
  Move(Obus[0], Stream[2], Length(Obus));
  ObuFile := TmpDir + Name + '.obu';
  Y4mFile := TmpDir + Name + '.y4m';
  LogFile := TmpDir + Name + '.log';
  SaveBytes(ObuFile, Stream);
  DeleteFile(Y4mFile);
  if RunShell('dav1d --demuxer section5 -q -i ' + ObuFile + ' -o ' + Y4mFile + ' > ' + LogFile + ' 2>&1') <> 0 then
  begin
    Result := 'dav1d failed: ' + Trim(string(StringOf(LoadBytes(LogFile))));
    Exit;
  end;
  Y4m := LoadBytes(Y4mFile);
  Pos := 0;
  for I := 0 to 1 do
  begin
    while (Pos < Length(Y4m)) and (Y4m[Pos] <> 10) do
      Inc(Pos);
    Inc(Pos);
  end;
  if BitDepth > 8 then BPS := 2 else BPS := 1;
  Av1InitImage(Img, W, H, BitDepth, Mono, SubX, SubY);
  for P := 0 to 2 do
  begin
    if Mono and (P > 0) then
      Break;
    PW := Img.Planes[P].Width;
    PH := Img.Planes[P].Height;
    if Pos + PW * PH * BPS > Length(Y4m) then
    begin
      Result := 'y4m too short';
      Exit;
    end;
    for Y := 0 to PH - 1 do
      for X := 0 to PW - 1 do
      begin
        if BPS = 1 then
          Img.Planes[P].Data[Y * Img.Planes[P].Stride + X] := Y4m[Pos]
        else
          Img.Planes[P].Data[Y * Img.Planes[P].Stride + X] := Y4m[Pos] or (Y4m[Pos + 1] shl 8);
        Inc(Pos, BPS);
      end;
  end;
end;

(* Kind: 0 photo-like (smooth + texture + noise), 1 graphics (flat areas,
   hard edges, text-like strokes), 2 pure noise *)
procedure MakeImage(var Img: TAv1Image; W, H, BitDepth: Integer; Mono: Boolean;
  SubX, SubY, Kind, Seed: Integer);
var
  P, X, Y, V, MaxV, PW, PH: Integer;
  FX, FY: Double;
begin
  Av1InitImage(Img, W, H, BitDepth, Mono, SubX, SubY);
  RandSeed := Seed;
  MaxV := (1 shl BitDepth) - 1;
  for P := 0 to 2 do
  begin
    if Mono and (P > 0) then
      Break;
    PW := Img.Planes[P].Width;
    PH := Img.Planes[P].Height;
    for Y := 0 to PH - 1 do
      for X := 0 to PW - 1 do
      begin
        FX := X / Max(1, PW);
        FY := Y / Max(1, PH);
        case Kind of
          0: V := Round(MaxV * (0.5 + 0.3 * Sin(FX * 6.1 + P) * Cos(FY * 4.3) +
               0.1 * Sin((X + Y * 0.5) * 0.4)) + (Random(9) - 4) * (MaxV div 255));
          1: begin
               if ((X div 13) + (Y div 9)) mod 3 = 0 then V := MaxV div 5 else V := (MaxV * 4) div 5;
               if (X mod 23 < 2) or ((Y mod 17) = 3) then V := MaxV * P div 3;
               if (X > PW div 2) and (Y > PH div 3) then V := (X * 7 + Y * 3 + P * 50) mod (MaxV + 1);
             end;
        else
          V := Random(MaxV + 1);
        end;
        if V < 0 then V := 0;
        if V > MaxV then V := MaxV;
        Img.Planes[P].Data[Y * Img.Planes[P].Stride + X] := V;
      end;
  end;
end;

function ImgDiff(const A, B: TAv1Image; out Sse: Double; out Count: Int64): Integer;
var
  P, X, Y, D: Integer;
begin
  Result := 0;
  Sse := 0;
  Count := 0;
  for P := 0 to 2 do
  begin
    if A.Mono and (P > 0) then
      Break;
    for Y := 0 to A.Planes[P].Height - 1 do
      for X := 0 to A.Planes[P].Width - 1 do
      begin
        D := Integer(A.Planes[P].Data[Y * A.Planes[P].Stride + X]) -
          Integer(B.Planes[P].Data[Y * B.Planes[P].Stride + X]);
        if D <> 0 then
          Inc(Result);
        Sse := Sse + D * D;
        Inc(Count);
      end;
  end;
end;

function Psnr(Sse: Double; Count: Int64; BitDepth: Integer): Double;
var
  M: Double;
begin
  M := (1 shl BitDepth) - 1;
  if Sse <= 0 then
    Result := 99
  else
    Result := 10 * Log10(M * M * Count / Sse);
end;

procedure EncodeCase(const Name: string; W, H, BitDepth: Integer; Mono: Boolean;
  SubX, SubY, Kind, Quality, Speed: Integer);
var
  Img, Dec: TAv1Image;
  Opts: TAv1EncodeOptions;
  Info: TAv1StreamInfo;
  Obus: TBytes;
  Msg: string;
  Diff: Integer;
  Info2: TAv1StreamInfo;
  Nat: TAv1Image;
  DOpts: TAv1DecodeOptions;
  Stats: TAv1DecodeStats;
  NatOk: Boolean;
  Sse: Double;
  Cnt: Int64;
  T0: QWord;
begin
  MakeImage(Img, W, H, BitDepth, Mono, SubX, SubY, Kind, W * 31 + H);
  Opts.Quality := Quality;
  Opts.Speed := Speed;
  T0 := GetTickCount64;
  try
    Obus := Av1EncodeStill(Img, Opts, Info);
  except
    on E: Exception do
    begin
      Check(False, Name + ': encoder raised ' + E.ClassName + ': ' + E.Message);
      Exit;
    end;
  end;
  T0 := GetTickCount64 - T0;
  Check(Info.BitDepth = BitDepth, Name + ': info bitdepth');
  Check((Info.Mono = Mono) and (Mono or ((Info.SubX = SubX) and (Info.SubY = SubY))), Name + ': info format');
  Check((Length(Info.SeqHeaderObu) > 2) and (Info.SeqHeaderObu[0] = $0A) and
    CompareMem(@Info.SeqHeaderObu[0], @Obus[0], Length(Info.SeqHeaderObu)), Name + ': info seq header');
  Check(Av1ParseSequenceHeader(Obus, 0, Length(Obus), Info2) and (Info2.SeqProfile = Info.SeqProfile) and
    (Info2.SeqLevelIdx = Info.SeqLevelIdx) and (Info2.BitDepth = BitDepth), Name + ': seq header parse');
  (* the native decoder (strict padding: exit_symbol conformance of every tile) *)
  NatOk := False;
  FillChar(DOpts, SizeOf(DOpts), 0);
  DOpts.StrictPadding := True;
  try
    Av1DecodeStillEx(Obus, 0, Length(Obus), DOpts, Nat, Stats);
    NatOk := True;
  except
    on E: Exception do
      Check(False, Name + ': ImgAv1Dec raised ' + E.Message);
  end;
  if NatOk then
    Check(Stats.PaddingErrors = 0, Name + ': padding errors');
  if not HaveDav1d then
  begin
    if NatOk and (Quality >= 100) then
      Check(ImgDiff(Img, Nat, Sse, Cnt) = 0, Name + ': lossless mismatch (ImgAv1Dec)');
    Exit;
  end;
  Msg := Dav1dDecode(Obus, Name, Dec, W, H, BitDepth, Mono, SubX, SubY);
  Check(Msg = '', Name + ': ' + Msg);
  if Msg <> '' then
    Exit;
  if NatOk then
    Check(ImgDiff(Dec, Nat, Sse, Cnt) = 0, Name + ': ImgAv1Dec differs from dav1d');
  Diff := ImgDiff(Img, Dec, Sse, Cnt);
  if Quality >= 100 then
    Check(Diff = 0, Format('%s: lossless mismatch in %d samples', [Name, Diff]));
  WriteLn(Format('  %-28s %6d bytes %7.3f bpp  PSNR %6.2f  %5d ms', [Name, Length(Obus),
    Length(Obus) * 8.0 / (W * H), Psnr(Sse, Cnt, BitDepth), T0]));
end;

procedure TestEndToEnd;
var
  Sp, Q: Integer;
begin
  TmpDir := IncludeTrailingPathDelimiter(GetTempDir) + 'av1enc_test' + PathDelim;
  ForceDirectories(TmpDir);
  HaveDav1d := RunShell('dav1d --version > /dev/null 2>&1') = 0;
  if not HaveDav1d then
    WriteLn('dav1d not found: decode checks skipped');
  EncodeCase('ll_64_420_8', 64, 64, 8, False, 1, 1, 0, 100, 6);
  EncodeCase('ll_1x1', 1, 1, 8, False, 1, 1, 0, 100, 6);
  EncodeCase('ll_3x5', 3, 5, 8, False, 1, 1, 0, 100, 6);
  EncodeCase('ll_65x33', 65, 33, 8, False, 1, 1, 1, 100, 6);
  EncodeCase('ll_1000x1', 1000, 1, 8, False, 1, 1, 0, 100, 6);
  EncodeCase('ll_200_444_10', 200, 120, 10, False, 0, 0, 0, 100, 6);
  EncodeCase('ll_130_422_12', 130, 70, 12, False, 1, 0, 1, 100, 6);
  EncodeCase('ll_77_mono_8', 77, 50, 8, True, 1, 1, 2, 100, 6);
  EncodeCase('ll_96_420_12', 96, 96, 12, False, 1, 1, 0, 100, 6);
  EncodeCase('q50_photo_420_8', 256, 192, 8, False, 1, 1, 0, 50, 6);
  EncodeCase('q80_photo_420_8', 256, 192, 8, False, 1, 1, 0, 80, 6);
  EncodeCase('q30_gfx_444_8', 256, 192, 8, False, 0, 0, 1, 30, 6);
  EncodeCase('q60_photo_422_10', 130, 70, 10, False, 1, 0, 0, 60, 6);
  EncodeCase('q60_mono_12', 99, 77, 12, True, 1, 1, 0, 60, 6);
  EncodeCase('q50_1x1', 1, 1, 8, False, 1, 1, 0, 50, 6);
  EncodeCase('q50_3x5', 3, 5, 8, False, 1, 1, 0, 50, 6);
  EncodeCase('q50_65x33', 65, 33, 8, False, 1, 1, 1, 50, 6);
  EncodeCase('q50_1000x1', 1000, 1, 8, False, 1, 1, 0, 50, 6);
  (* graphics: palette mode (screen content tools) *)
  EncodeCase('ll_gfx_420_8', 200, 136, 8, False, 1, 1, 1, 100, 6);
  EncodeCase('ll_gfx_444_10', 136, 100, 10, False, 0, 0, 1, 100, 4);
  EncodeCase('ll_gfx_422_12', 99, 70, 12, False, 1, 0, 1, 100, 6);
  EncodeCase('ll_gfx_mono_8', 120, 64, 8, True, 1, 1, 1, 100, 6);
  EncodeCase('q60_gfx_420_8', 200, 136, 8, False, 1, 1, 1, 60, 6);
  EncodeCase('q40_gfx_444_10', 136, 100, 10, False, 0, 0, 1, 40, 2);
  EncodeCase('q70_gfx_422_12', 99, 70, 12, False, 1, 0, 1, 70, 6);
  EncodeCase('q80_gfx_mono_8', 120, 64, 8, True, 1, 1, 1, 80, 6);
  (* wide pictures: several tile columns (MAX_TILE_WIDTH 4096) *)
  EncodeCase('ll_tiles_4200x40', 4200, 40, 8, False, 1, 1, 0, 100, 9);
  EncodeCase('q50_tiles_4200x40', 4200, 40, 8, False, 1, 1, 1, 50, 9);
  EncodeCase('q50_tiles_8300x20_444_10', 8300, 20, 10, False, 0, 0, 0, 50, 10);
  (* every speed *)
  for Sp := 0 to 10 do
  begin
    EncodeCase('speed' + IntToStr(Sp) + '_photo', 96, 80, 8, False, 1, 1, 0, 55, Sp);
    EncodeCase('speed' + IntToStr(Sp) + '_gfx', 96, 80, 8, False, 1, 1, 1, 55, Sp);
  end;
  (* every quality on a small picture *)
  for Q := 0 to 100 do
    if (Q mod 7 = 0) or (Q >= 95) then
      EncodeCase('quality' + IntToStr(Q), 40, 24, 8, False, 1, 1, 0, Q, 8);
end;

(* ---------------- y4m bench mode: TestAv1Enc --y4m file quality speed [out.obu] ---------------- *)

function LoadY4m(const FileName: string; var Img: TAv1Image): Boolean;
var
  B: TBytes;
  Ofs, I, W, H, BD, SX, SY, P, X, Y, BPS: Integer;
  Hdr, Tok: string;
  Mono: Boolean;
  L: TStringList;
begin
  Result := False;
  B := LoadBytes(FileName);
  Ofs := 0;
  while (Ofs < Length(B)) and (B[Ofs] <> 10) do
    Inc(Ofs);
  SetLength(Hdr, Ofs);
  for I := 0 to Ofs - 1 do
    Hdr[I + 1] := Char(B[I]);
  Inc(Ofs);
  while (Ofs < Length(B)) and (B[Ofs] <> 10) do
    Inc(Ofs);
  Inc(Ofs);
  W := 0; H := 0; BD := 8; SX := 1; SY := 1; Mono := False;
  L := TStringList.Create;
  try
    L.Delimiter := ' ';
    L.StrictDelimiter := True;
    L.DelimitedText := Hdr;
    for I := 0 to L.Count - 1 do
    begin
      Tok := L[I];
      if Tok = '' then Continue;
      if Tok[1] = 'W' then W := StrToInt(Copy(Tok, 2, 10));
      if Tok[1] = 'H' then H := StrToInt(Copy(Tok, 2, 10));
      if (Tok[1] = 'C') then
      begin
        if Pos('444', Tok) = 2 then begin SX := 0; SY := 0; end;
        if Pos('422', Tok) = 2 then begin SX := 1; SY := 0; end;
        if Pos('mono', Tok) = 2 then Mono := True;
        if Pos('p10', Tok) > 0 then BD := 10;
        if Pos('p12', Tok) > 0 then BD := 12;
      end;
    end;
  finally
    L.Free;
  end;
  if (W = 0) or (H = 0) then
    Exit;
  Av1InitImage(Img, W, H, BD, Mono, SX, SY);
  if BD > 8 then BPS := 2 else BPS := 1;
  for P := 0 to 2 do
  begin
    if Mono and (P > 0) then Break;
    for Y := 0 to Img.Planes[P].Height - 1 do
      for X := 0 to Img.Planes[P].Width - 1 do
      begin
        if BPS = 1 then
          Img.Planes[P].Data[Y * Img.Planes[P].Stride + X] := B[Ofs]
        else
          Img.Planes[P].Data[Y * Img.Planes[P].Stride + X] := B[Ofs] or (B[Ofs + 1] shl 8);
        Inc(Ofs, BPS);
      end;
  end;
  Result := True;
end;

procedure PlanePsnr(const A, B: TAv1Image; P: Integer; out V: Double);
var
  X, Y, D: Integer;
  Sse: Double;
  M: Double;
begin
  Sse := 0;
  for Y := 0 to A.Planes[P].Height - 1 do
    for X := 0 to A.Planes[P].Width - 1 do
    begin
      D := Integer(A.Planes[P].Data[Y * A.Planes[P].Stride + X]) -
        Integer(B.Planes[P].Data[Y * B.Planes[P].Stride + X]);
      Sse := Sse + D * D;
    end;
  M := (1 shl A.BitDepth) - 1;
  if Sse = 0 then V := 99 else
    V := 10 * Log10(M * M * A.Planes[P].Width * A.Planes[P].Height / Sse);
end;

procedure BenchY4m;
var
  Img, Dec: TAv1Image;
  Opts: TAv1EncodeOptions;
  Info: TAv1StreamInfo;
  Obus: TBytes;
  T0: QWord;
  Msg: string;
  PY, PU, PV: Double;
begin
  if not LoadY4m(ParamStr(2), Img) then
  begin
    WriteLn('cannot read ', ParamStr(2));
    Halt(2);
  end;
  Opts.Quality := StrToInt(ParamStr(3));
  Opts.Speed := StrToInt(ParamStr(4));
  T0 := GetTickCount64;
  Obus := Av1EncodeStill(Img, Opts, Info);
  T0 := GetTickCount64 - T0;
  if ParamCount >= 5 then
    SaveBytes(ParamStr(5), Obus);
  TmpDir := IncludeTrailingPathDelimiter(GetTempDir) + 'av1enc_test' + PathDelim;
  ForceDirectories(TmpDir);
  Msg := Dav1dDecode(Obus, 'bench', Dec, Img.Width, Img.Height, Img.BitDepth, Img.Mono, Img.SubX, Img.SubY);
  if Msg <> '' then
  begin
    WriteLn('DECODE FAILED: ', Msg);
    Halt(1);
  end;
  PlanePsnr(Img, Dec, 0, PY);
  PU := 0; PV := 0;
  if not Img.Mono then
  begin
    PlanePsnr(Img, Dec, 1, PU);
    PlanePsnr(Img, Dec, 2, PV);
  end;
  WriteLn(Format('%s q%d s%d: %d bytes %.4f bpp PSNR Y %.2f U %.2f V %.2f  %d ms',
    [ExtractFileName(ParamStr(2)), Opts.Quality, Opts.Speed, Length(Obus),
     Length(Obus) * 8.0 / (Img.Width * Img.Height), PY, PU, PV, T0]));
end;

(* ---------------- bad input ---------------- *)

procedure ExpectFail(const Img: TAv1Image; const Name: string);
var
  Opts: TAv1EncodeOptions;
  Info: TAv1StreamInfo;
  Raised: Boolean;
begin
  Opts.Quality := 50;
  Opts.Speed := 8;
  Raised := False;
  try
    Av1EncodeStill(Img, Opts, Info);
  except
    on E: EImgFormat do
      Raised := True;
    on E: Exception do
      Check(False, Name + ': wrong exception ' + E.ClassName);
  end;
  Check(Raised, Name + ': no EImgFormat');
end;

(* Threaded tile coding must give exactly the bytes of the one-thread
   encoder. Tiny tiles (Av1EncodeTileSb = 1) make many tiles on small
   pictures; the results are also decoded (strict padding, lossless exact)
   and, when dav1d is present, checked against it by EncodeCase. *)
procedure TestThreads;
type
  TCase = record
    W, H, Bd: Integer; Mono: Boolean; SX, SY, Kind, Q, Sp: Integer;
  end;
const
  Cases: array[0..7] of TCase = (
    (W: 520; H: 300; Bd: 8; Mono: False; SX: 1; SY: 1; Kind: 0; Q: 50; Sp: 6),
    (W: 520; H: 300; Bd: 8; Mono: False; SX: 1; SY: 1; Kind: 0; Q: 100; Sp: 6),
    (W: 400; H: 260; Bd: 10; Mono: False; SX: 0; SY: 0; Kind: 1; Q: 60; Sp: 4),
    (W: 333; H: 199; Bd: 12; Mono: False; SX: 1; SY: 0; Kind: 0; Q: 40; Sp: 8),
    (W: 300; H: 300; Bd: 8; Mono: True; SX: 1; SY: 1; Kind: 2; Q: 70; Sp: 6),
    (W: 640; H: 130; Bd: 8; Mono: False; SX: 1; SY: 1; Kind: 1; Q: 100; Sp: 6),
    (W: 700; H: 520; Bd: 8; Mono: False; SX: 1; SY: 1; Kind: 0; Q: 85; Sp: 10),
    (W: 257; H: 513; Bd: 8; Mono: False; SX: 1; SY: 1; Kind: 1; Q: 30; Sp: 2));
  ThreadCounts: array[0..2] of Integer = (2, 4, 7);
var
  I, K, SaveThreads, SaveTileSb: Integer;
  Img, Nat: TAv1Image;
  Opts: TAv1EncodeOptions;
  Info: TAv1StreamInfo;
  Ref, B: TBytes;
  DOpts: TAv1DecodeOptions;
  Stats: TAv1DecodeStats;
  Sse: Double;
  Cnt: Int64;
  Name: string;
begin
  SaveThreads := Av1EncodeThreads;
  SaveTileSb := Av1EncodeTileSb;
  try
    Av1EncodeTileSb := 1;
    for I := 0 to High(Cases) do
    begin
      Name := Format('threads %dx%d bd%d q%d s%d', [Cases[I].W, Cases[I].H, Cases[I].Bd, Cases[I].Q, Cases[I].Sp]);
      MakeImage(Img, Cases[I].W, Cases[I].H, Cases[I].Bd, Cases[I].Mono, Cases[I].SX, Cases[I].SY,
        Cases[I].Kind, I * 7 + 3);
      Opts.Quality := Cases[I].Q;
      Opts.Speed := Cases[I].Sp;
      Av1EncodeThreads := 1;
      Ref := Av1EncodeStill(Img, Opts, Info);
      for K := 0 to High(ThreadCounts) do
      begin
        Av1EncodeThreads := ThreadCounts[K];
        B := Av1EncodeStill(Img, Opts, Info);
        Check((Length(B) = Length(Ref)) and CompareMem(@B[0], @Ref[0], Length(B)),
          Format('%s: %d threads give other bytes (%d vs %d)', [Name, ThreadCounts[K], Length(B), Length(Ref)]));
      end;
      FillChar(DOpts, SizeOf(DOpts), 0);
      DOpts.StrictPadding := True;
      try
        Av1DecodeStillEx(Ref, 0, Length(Ref), DOpts, Nat, Stats);
        Check(Stats.PaddingErrors = 0, Name + ': padding errors');
        Check(Stats.Tiles > 1, Name + ': expected several tiles, got ' + IntToStr(Stats.Tiles));
        if Cases[I].Q >= 100 then
          Check(ImgDiff(Img, Nat, Sse, Cnt) = 0, Name + ': lossless mismatch');
      except
        on E: Exception do
          Check(False, Name + ': decode raised ' + E.Message);
      end;
      WriteLn(Format('  %-40s %7d bytes, %d tiles', [Name, Length(Ref), Stats.Tiles]));
    end;
    (* dav1d on many-tile streams *)
    Av1EncodeThreads := 4;
    EncodeCase('mt_photo_420_8', 520, 300, 8, False, 1, 1, 0, 50, 6);
    EncodeCase('mt_gfx_444_10', 400, 260, 10, False, 0, 0, 1, 60, 4);
    EncodeCase('mt_ll_420_8', 520, 300, 8, False, 1, 1, 0, 100, 6);
  finally
    Av1EncodeThreads := SaveThreads;
    Av1EncodeTileSb := SaveTileSb;
  end;
end;

procedure TestBadInput;
var
  Img: TAv1Image;
  Opts: TAv1EncodeOptions;
  Info: TAv1StreamInfo;
  B: TBytes;
begin
  MakeImage(Img, 16, 16, 8, False, 1, 1, 0, 1);
  Img.BitDepth := 9;
  ExpectFail(Img, 'bitdepth 9');
  MakeImage(Img, 16, 16, 8, False, 1, 1, 0, 1);
  Img.SubX := 0;
  Img.SubY := 1;
  ExpectFail(Img, 'subsampling 0/1');
  MakeImage(Img, 16, 16, 8, False, 1, 1, 0, 1);
  SetLength(Img.Planes[1].Data, 3);
  ExpectFail(Img, 'short chroma plane');
  MakeImage(Img, 16, 16, 8, False, 1, 1, 0, 1);
  Img.Width := 0;
  ExpectFail(Img, 'width 0');
  (* out of range options are clamped *)
  MakeImage(Img, 16, 16, 8, False, 1, 1, 0, 1);
  Opts.Quality := 1000;
  Opts.Speed := -5;
  B := Av1EncodeStill(Img, Opts, Info);
  Check(Length(B) > 0, 'clamped options');
  Opts.Quality := -1000;
  Opts.Speed := 99;
  B := Av1EncodeStill(Img, Opts, Info);
  Check(Length(B) > 0, 'clamped options 2');
  (* samples above the bit depth are clamped, not a range error *)
  MakeImage(Img, 16, 16, 8, False, 1, 1, 0, 1);
  Img.Planes[0].Data[5] := 4000;
  Opts.Quality := 100;
  Opts.Speed := 8;
  B := Av1EncodeStill(Img, Opts, Info);
  Check(Length(B) > 0, 'out of range sample');
end;

begin
  (* AV1_THREADS / AV1_TILE_SB: encoder threads and tile size for the bench *)
  if GetEnvironmentVariable('AV1_THREADS') <> '' then
    Av1EncodeThreads := StrToIntDef(GetEnvironmentVariable('AV1_THREADS'), 1);
  if GetEnvironmentVariable('AV1_TILE_SB') <> '' then
    Av1EncodeTileSb := StrToIntDef(GetEnvironmentVariable('AV1_TILE_SB'), 96);
  if ParamStr(1) = '--y4m' then
  begin
    BenchY4m;
    Exit;
  end;
  Passed := 0;
  Failed := 0;
  TestSymbolCoder;
  TestTransforms;
  TestEndToEnd;
  TestThreads;
  TestBadInput;
  WriteLn(Format('TestAv1Enc: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then
    Halt(1);
end.
