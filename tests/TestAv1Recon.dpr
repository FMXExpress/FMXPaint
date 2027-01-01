program TestAv1Recon;

(* Tests for ImgAv1Recon: every fast routine is cross-checked against a
   straightforward transcription of the AV1 spec text written independently
   here (Int64 arithmetic, literal loops), on random inputs for every size,
   type and bit depth; plus hand-computed cases, float-transform sanity
   checks of the butterfly networks, a lossless WHT round trip, a
   quantizer-matrix derivation check, and timing. *)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Math, ImgAv1Image, ImgAv1Recon;

var
  Fails, Checks: Integer;
  RngState: Cardinal = 2463534242;

procedure Check(Cond: Boolean; const Msg: string);
begin
  Inc(Checks);
  if not Cond then
  begin
    Inc(Fails);
    if Fails < 40 then
      WriteLn('FAIL: ', Msg);
  end;
end;

function Rnd: Cardinal;
begin
  RngState := RngState xor (RngState shl 13);
  RngState := RngState xor (RngState shr 17);
  RngState := RngState xor (RngState shl 5);
  Result := RngState;
end;

function RndInt(N: Integer): Integer; (* 0..N-1 *)
begin
  Result := Integer(Rnd mod Cardinal(N));
end;

function RndRange(Lo, Hi: Integer): Integer;
begin
  Result := Lo + RndInt(Hi - Lo + 1);
end;

(* ---------------- reference arithmetic (Int64, floor shifts) ---------------- *)

function FloorShr(X: Int64; N: Integer): Int64;
begin
  if X >= 0 then
    Result := X shr N
  else
    Result := -((-X + (Int64(1) shl N) - 1) shr N);
end;

function RRound2(X: Int64; N: Integer): Int64;
begin
  if N = 0 then
    Result := X
  else
    Result := FloorShr(X + (Int64(1) shl (N - 1)), N);
end;

function RRound2Signed(X: Int64; N: Integer): Int64;
begin
  if X >= 0 then Result := RRound2(X, N) else Result := -RRound2(-X, N);
end;

function RClip3(Lo, Hi, X: Int64): Int64;
begin
  if X < Lo then Result := Lo else if X > Hi then Result := Hi else Result := X;
end;

(* ---------------- reference 1D transforms (7.13.2) ---------------- *)

const
  RCos128_Lookup: array[0..64] of Integer = (
    4096, 4095, 4091, 4085, 4076, 4065, 4052, 4036,
    4017, 3996, 3973, 3948, 3920, 3889, 3857, 3822,
    3784, 3745, 3703, 3659, 3612, 3564, 3513, 3461,
    3406, 3349, 3290, 3229, 3166, 3102, 3035, 2967,
    2896, 2824, 2751, 2675, 2598, 2520, 2440, 2359,
    2276, 2191, 2106, 2019, 1931, 1842, 1751, 1660,
    1567, 1474, 1380, 1285, 1189, 1092, 995, 897,
    799, 700, 601, 501, 401, 301, 201, 101, 0);

  TxW2: array[0..18] of Integer = (2, 3, 4, 5, 6, 2, 3, 3, 4, 4, 5, 5, 6, 2, 4, 3, 5, 4, 6);
  TxH2: array[0..18] of Integer = (2, 3, 4, 5, 6, 3, 2, 4, 3, 5, 4, 6, 5, 4, 2, 5, 3, 6, 4);
  RTransform_Row_Shift: array[0..18] of Integer =
    (0, 1, 2, 2, 2, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1, 2, 2, 2, 2);

var
  RT: array[0..63] of Int64;
  RViol: Boolean; (* a conformance requirement was violated: skip comparison *)

function RBrev(NumBits, X: Integer): Integer;
var
  I, Bit: Integer;
begin
  Result := 0;
  for I := 0 to NumBits - 1 do
  begin
    Bit := (X shr I) and 1;
    Result := Result + (Bit shl (NumBits - 1 - I));
  end;
end;

function RCos128(Angle: Integer): Int64;
var
  A2: Integer;
begin
  A2 := Angle and 255;
  if (A2 >= 0) and (A2 <= 64) then Result := RCos128_Lookup[A2]
  else if (A2 > 64) and (A2 <= 128) then Result := RCos128_Lookup[128 - A2] * -1
  else if (A2 > 128) and (A2 <= 192) then Result := RCos128_Lookup[A2 - 128] * -1
  else Result := RCos128_Lookup[256 - A2];
end;

function RSin128(Angle: Integer): Int64;
begin
  Result := RCos128(Angle - 64);
end;

procedure RCheckRange(V: Int64; R: Integer);
begin
  if (V < -(Int64(1) shl (R - 1))) or (V > (Int64(1) shl (R - 1)) - 1) then
    RViol := True;
end;

procedure B(A, Bb, Angle, Flip, R: Integer);
var
  X, Y, Tmp: Int64;
begin
  X := RT[A] * RCos128(Angle) - RT[Bb] * RSin128(Angle);
  Y := RT[A] * RSin128(Angle) + RT[Bb] * RCos128(Angle);
  (* the fast code uses 32-bit products *)
  if (X > High(Integer) - 2048) or (X < Low(Integer)) or (Y > High(Integer) - 2048) or
     (Y < Low(Integer)) then RViol := True;
  RT[A] := RRound2(X, 12);
  RT[Bb] := RRound2(Y, 12);
  RCheckRange(RT[A], R);
  RCheckRange(RT[Bb], R);
  if Flip = 1 then
  begin
    Tmp := RT[A]; RT[A] := RT[Bb]; RT[Bb] := Tmp;
  end;
end;

procedure H(A, Bb, Flip, R: Integer);
var
  X, Y: Int64;
begin
  if Flip = 1 then
  begin
    H(Bb, A, 0, R);
    Exit;
  end;
  X := RT[A];
  Y := RT[Bb];
  RT[A] := RClip3(-(Int64(1) shl (R - 1)), (Int64(1) shl (R - 1)) - 1, X + Y);
  RT[Bb] := RClip3(-(Int64(1) shl (R - 1)), (Int64(1) shl (R - 1)) - 1, X - Y);
end;

procedure RefDctPermutation(N: Integer);
var
  CopyT: array[0..63] of Int64;
  I: Integer;
begin
  for I := 0 to 63 do CopyT[I] := RT[I];
  for I := 0 to (1 shl N) - 1 do RT[I] := CopyT[RBrev(N, I)];
end;

procedure RefDct(N, R: Integer);
var
  I, J: Integer;
begin
  (* 1 *) RefDctPermutation(N);
  (* 2 *) if N = 6 then for I := 0 to 15 do B(32 + I, 63 - I, 63 - 4 * RBrev(4, I), 0, R);
  (* 3 *) if N >= 5 then for I := 0 to 7 do B(16 + I, 31 - I, 6 + (RBrev(3, 7 - I) shl 3), 0, R);
  (* 4 *) if N = 6 then for I := 0 to 15 do H(32 + I * 2, 33 + I * 2, I and 1, R);
  (* 5 *) if N >= 4 then for I := 0 to 3 do B(8 + I, 15 - I, 12 + (RBrev(2, 3 - I) shl 4), 0, R);
  (* 6 *) if N >= 5 then for I := 0 to 7 do H(16 + 2 * I, 17 + 2 * I, I and 1, R);
  (* 7 *) if N = 6 then for I := 0 to 3 do for J := 0 to 1 do
            B(62 - I * 4 - J, 33 + I * 4 + J, 60 - 16 * RBrev(2, I) + 64 * J, 1, R);
  (* 8 *) if N >= 3 then for I := 0 to 1 do B(4 + I, 7 - I, 56 - 32 * I, 0, R);
  (* 9 *) if N >= 4 then for I := 0 to 3 do H(8 + 2 * I, 9 + 2 * I, I and 1, R);
  (* 10 *) if N >= 5 then for I := 0 to 1 do for J := 0 to 1 do
            B(30 - 4 * I - J, 17 + 4 * I + J, 24 + (J shl 6) + ((1 - I) shl 5), 1, R);
  (* 11 *) if N = 6 then for I := 0 to 7 do for J := 0 to 1 do
            H(32 + I * 4 + J, 35 + I * 4 - J, I and 1, R);
  (* 12 *) for I := 0 to 1 do B(2 * I, 2 * I + 1, 32 + 16 * I, 1 - I, R);
  (* 13 *) if N >= 3 then for I := 0 to 1 do H(4 + 2 * I, 5 + 2 * I, I, R);
  (* 14 *) if N >= 4 then for I := 0 to 1 do B(14 - I, 9 + I, 48 + 64 * I, 1, R);
  (* 15 *) if N >= 5 then for I := 0 to 3 do for J := 0 to 1 do
            H(16 + 4 * I + J, 19 + 4 * I - J, I and 1, R);
  (* 16 *) if N = 6 then for I := 0 to 1 do for J := 0 to 3 do
            B(61 - I * 8 - J, 34 + I * 8 + J, 56 - I * 32 + (J shr 1) * 64, 1, R);
  (* 17 *) for I := 0 to 1 do H(I, 3 - I, 0, R);
  (* 18 *) if N >= 3 then B(6, 5, 32, 1, R);
  (* 19 *) if N >= 4 then for I := 0 to 1 do for J := 0 to 1 do H(8 + 4 * I + J, 11 + 4 * I - J, I, R);
  (* 20 *) if N >= 5 then for I := 0 to 3 do B(29 - I, 18 + I, 48 + (I shr 1) * 64, 1, R);
  (* 21 *) if N = 6 then for I := 0 to 3 do for J := 0 to 3 do H(32 + 8 * I + J, 39 + 8 * I - J, I and 1, R);
  (* 22 *) if N >= 3 then for I := 0 to 3 do H(I, 7 - I, 0, R);
  (* 23 *) if N >= 4 then for I := 0 to 1 do B(13 - I, 10 + I, 32, 1, R);
  (* 24 *) if N >= 5 then for I := 0 to 1 do for J := 0 to 3 do H(16 + I * 8 + J, 23 + I * 8 - J, I, R);
  (* 25 *) if N = 6 then for I := 0 to 7 do
           begin
             if I < 4 then B(59 - I, 36 + I, 48, 1, R) else B(59 - I, 36 + I, 112, 1, R);
           end;
  (* 26 *) if N >= 4 then for I := 0 to 7 do H(I, 15 - I, 0, R);
  (* 27 *) if N >= 5 then for I := 0 to 3 do B(27 - I, 20 + I, 32, 1, R);
  (* 28 *) if N = 6 then for I := 0 to 7 do
           begin
             H(32 + I, 47 - I, 0, R);
             H(48 + I, 63 - I, 1, R);
           end;
  (* 29 *) if N >= 5 then for I := 0 to 15 do H(I, 31 - I, 0, R);
  (* 30 *) if N = 6 then for I := 0 to 7 do B(55 - I, 40 + I, 32, 1, R);
  (* 31 *) if N = 6 then for I := 0 to 31 do H(I, 63 - I, 0, R);
end;

procedure RefAdstInPerm(N: Integer);
var
  CopyT: array[0..63] of Int64;
  I, N0, Idx: Integer;
begin
  N0 := 1 shl N;
  for I := 0 to 63 do CopyT[I] := RT[I];
  for I := 0 to N0 - 1 do
  begin
    if (I and 1) <> 0 then Idx := I - 1 else Idx := N0 - I - 1;
    RT[I] := CopyT[Idx];
  end;
end;

procedure RefAdstOutPerm(N: Integer);
var
  CopyT: array[0..63] of Int64;
  I, N0, A, Bb, C, D, Idx: Integer;
begin
  N0 := 1 shl N;
  for I := 0 to 63 do CopyT[I] := RT[I];
  for I := 0 to N0 - 1 do
  begin
    A := (I shr 3) and 1;
    Bb := ((I shr 2) and 1) xor ((I shr 3) and 1);
    C := ((I shr 1) and 1) xor ((I shr 2) and 1);
    D := (I and 1) xor ((I shr 1) and 1);
    Idx := ((D shl 3) or (C shl 2) or (Bb shl 1) or A) shr (4 - N);
    if (I and 1) <> 0 then RT[I] := -CopyT[Idx] else RT[I] := CopyT[Idx];
  end;
end;

procedure RefAdst4(R: Integer);
const
  SINPI_1_9 = 1321; SINPI_2_9 = 2482; SINPI_3_9 = 3344; SINPI_4_9 = 3803;
var
  S: array[0..6] of Int64;
  X: array[0..3] of Int64;
  A7, B7: Int64;
  I: Integer;
begin
  S[0] := SINPI_1_9 * RT[0];
  S[1] := SINPI_2_9 * RT[0];
  S[2] := SINPI_3_9 * RT[1];
  S[3] := SINPI_4_9 * RT[2];
  S[4] := SINPI_1_9 * RT[2];
  S[5] := SINPI_2_9 * RT[3];
  S[6] := SINPI_4_9 * RT[3];
  A7 := RT[0] - RT[2];
  B7 := A7 + RT[3];
  S[0] := S[0] + S[3];
  S[1] := S[1] - S[4];
  S[3] := S[2];
  S[2] := SINPI_3_9 * B7;
  S[0] := S[0] + S[5];
  S[1] := S[1] - S[6];
  X[0] := S[0] + S[3];
  X[1] := S[1] + S[3];
  X[2] := S[2];
  X[3] := S[0] + S[1];
  X[3] := X[3] - S[3];
  for I := 0 to 6 do
    if Abs(S[I]) > High(Integer) - 2048 then RViol := True;
  for I := 0 to 3 do
    if Abs(X[I]) > High(Integer) - 2048 then RViol := True;
  for I := 0 to 3 do
    RT[I] := RRound2(X[I], 12);
end;

procedure RefAdst8(R: Integer);
var
  I, J: Integer;
begin
  RefAdstInPerm(3);
  for I := 0 to 3 do B(2 * I, 2 * I + 1, 60 - 16 * I, 1, R);
  for I := 0 to 3 do H(I, 4 + I, 0, R);
  for I := 0 to 1 do B(4 + 3 * I, 5 + I, 48 - 32 * I, 1, R);
  for I := 0 to 1 do for J := 0 to 1 do H(4 * J + I, 2 + 4 * J + I, 0, R);
  for I := 0 to 1 do B(2 + 4 * I, 3 + 4 * I, 32, 1, R);
  RefAdstOutPerm(3);
end;

procedure RefAdst16(R: Integer);
var
  I, J: Integer;
begin
  RefAdstInPerm(4);
  for I := 0 to 7 do B(2 * I, 2 * I + 1, 62 - 8 * I, 1, R);
  for I := 0 to 7 do H(I, 8 + I, 0, R);
  for I := 0 to 1 do
  begin
    B(8 + 2 * I, 9 + 2 * I, 56 - 32 * I, 1, R);
    B(13 + 2 * I, 12 + 2 * I, 8 + 32 * I, 1, R);
  end;
  for I := 0 to 3 do for J := 0 to 1 do H(8 * J + I, 4 + 8 * J + I, 0, R);
  for I := 0 to 1 do for J := 0 to 1 do B(4 + 8 * J + 3 * I, 5 + 8 * J + I, 48 - 32 * I, 1, R);
  for I := 0 to 1 do for J := 0 to 3 do H(4 * J + I, 2 + 4 * J + I, 0, R);
  for I := 0 to 3 do B(2 + 4 * I, 3 + 4 * I, 32, 1, R);
  RefAdstOutPerm(4);
end;

procedure RefAdst(N, R: Integer);
begin
  if N = 2 then RefAdst4(R)
  else if N = 3 then RefAdst8(R)
  else RefAdst16(R);
end;

procedure RefWht(Shift: Integer);
var
  A, Bb, C, D, E: Int64;
begin
  A := FloorShr(RT[0], Shift);
  C := FloorShr(RT[1], Shift);
  D := FloorShr(RT[2], Shift);
  Bb := FloorShr(RT[3], Shift);
  A := A + C;
  D := D - Bb;
  E := FloorShr(A - D, 1);
  Bb := E - Bb;
  C := E - C;
  A := A - Bb;
  D := D + C;
  RT[0] := A; RT[1] := Bb; RT[2] := C; RT[3] := D;
end;

procedure RefIdentity(N: Integer);
var
  I: Integer;
begin
  if N = 2 then for I := 0 to 3 do RT[I] := RRound2(RT[I] * 5793, 12)
  else if N = 3 then for I := 0 to 7 do RT[I] := RT[I] * 2
  else if N = 4 then for I := 0 to 15 do RT[I] := RRound2(RT[I] * 11586, 12)
  else for I := 0 to 31 do RT[I] := RT[I] * 4;
end;

function IsOneOf(V: Integer; const S: array of Integer): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to High(S) do
    if S[I] = V then Result := True;
end;

type
  TRef2D = array[0..63, 0..63] of Int64;

(* 7.13.3 literal. Dequant[i][j] for i,j < 32 *)
procedure Ref2D(TxSz, PlaneTxType: Integer; Lossless: Boolean; BitDepth: Integer;
  const Dequant: TRef2D; var Residual: TRef2D);
var
  Log2W, Log2H, W, H, RowShift, ColShift, RowClampRange, ColClampRange, I, J: Integer;
begin
  Log2W := TxW2[TxSz];
  Log2H := TxH2[TxSz];
  W := 1 shl Log2W;
  H := 1 shl Log2H;
  if Lossless then RowShift := 0 else RowShift := RTransform_Row_Shift[TxSz];
  if Lossless then ColShift := 0 else ColShift := 4;
  RowClampRange := BitDepth + 8;
  ColClampRange := Max(BitDepth + 6, 16);
  for I := 0 to H - 1 do
  begin
    for J := 0 to W - 1 do
      if (I < 32) and (J < 32) then RT[J] := Dequant[I][J] else RT[J] := 0;
    if Abs(Log2W - Log2H) = 1 then
      for J := 0 to W - 1 do RT[J] := RRound2(RT[J] * 2896, 12);
    if Lossless then RefWht(2)
    else if IsOneOf(PlaneTxType, [0, 1, 4, 11]) then RefDct(Log2W, RowClampRange)
    else if IsOneOf(PlaneTxType, [2, 3, 5, 6, 7, 8, 13, 15]) then RefAdst(Log2W, RowClampRange)
    else RefIdentity(Log2W);
    for J := 0 to W - 1 do
    begin
      Residual[I][J] := RRound2(RT[J], RowShift);
      (* identity / ADST4 outputs feed 32-bit code downstream *)
      if Abs(Residual[I][J]) > High(Integer) div 2 then RViol := True;
    end;
  end;
  for I := 0 to H - 1 do
    for J := 0 to W - 1 do
      Residual[I][J] := RClip3(-(Int64(1) shl (ColClampRange - 1)),
        (Int64(1) shl (ColClampRange - 1)) - 1, Residual[I][J]);
  for J := 0 to W - 1 do
  begin
    for I := 0 to H - 1 do RT[I] := Residual[I][J];
    if Lossless then RefWht(0)
    else if IsOneOf(PlaneTxType, [0, 2, 5, 10]) then RefDct(Log2H, ColClampRange)
    else if IsOneOf(PlaneTxType, [1, 3, 4, 6, 7, 8, 12, 14]) then RefAdst(Log2H, ColClampRange)
    else RefIdentity(Log2H);
    for I := 0 to H - 1 do Residual[I][J] := RRound2(RT[I], ColShift);
  end;
end;

(* which tx types are legal per size (7.13 restrictions): 64-length -> DCT only;
   identity only up to 32; ADST only up to 16 *)
function TxTypeAllowed(TxSz, TxType: Integer): Boolean;
var
  W2, H2, RowK, ColK: Integer;
begin
  W2 := TxW2[TxSz];
  H2 := TxH2[TxSz];
  if IsOneOf(TxType, [0, 1, 4, 11]) then RowK := 0
  else if IsOneOf(TxType, [2, 3, 5, 6, 7, 8, 13, 15]) then RowK := 1 else RowK := 2;
  if IsOneOf(TxType, [0, 2, 5, 10]) then ColK := 0
  else if IsOneOf(TxType, [1, 3, 4, 6, 7, 8, 12, 14]) then ColK := 1 else ColK := 2;
  Result := True;
  if (RowK = 1) and (W2 > 4) then Result := False;
  if (ColK = 1) and (H2 > 4) then Result := False;
  if (RowK = 2) and (W2 > 5) then Result := False;
  if (ColK = 2) and (H2 > 5) then Result := False;
end;

(* ---------------- transform tests ---------------- *)

var
  Ctx: TAv1ReconCtx;

procedure FillCoeffs(var D: TRef2D; TW, TH, BitDepth, Pattern: Integer);
var
  I, J, Bits, Lim, Cnt, K: Integer;
begin
  for I := 0 to 63 do for J := 0 to 63 do D[I][J] := 0;
  Lim := 1 shl (7 + BitDepth);
  Bits := RndRange(0, 7 + BitDepth);
  case Pattern of
    0: D[0][0] := RndRange(-(1 shl Bits), (1 shl Bits)); (* DC only *)
    1: (* few low-frequency *)
      begin
        Cnt := RndRange(1, 6);
        for K := 1 to Cnt do
          D[RndInt(Min(TH, 4))][RndInt(Min(TW, 4))] := RndRange(-(1 shl Bits), 1 shl Bits);
      end;
    2: (* first row only *)
      for J := 0 to TW - 1 do
        if RndInt(3) = 0 then D[0][J] := RndRange(-(1 shl Bits), 1 shl Bits);
    3: (* dense, shrinking with frequency *)
      for I := 0 to TH - 1 do
        for J := 0 to TW - 1 do
          D[I][J] := RndRange(-(1 shl Bits), 1 shl Bits) div (1 + I + J);
    4: (* sparse anywhere, full range *)
      for K := 0 to RndRange(1, 8) do
        D[RndInt(TH)][RndInt(TW)] := RndRange(-Lim, Lim - 1);
  else (* dense uniform *)
    for I := 0 to TH - 1 do
      for J := 0 to TW - 1 do
        D[I][J] := RndRange(-(1 shl Bits), 1 shl Bits);
  end;
  for I := 0 to TH - 1 do
    for J := 0 to TW - 1 do
      D[I][J] := RClip3(-Lim, Lim - 1, D[I][J]);
end;

procedure TestTransforms;
var
  D, RefRes: TRef2D;
  Deq, Res: TAv1Coeffs;
  TxSz, TxType, BdI, BitDepth, Iter, I, J, W, H, TW, TH, Skipped, Compared, Pattern: Integer;
  Ok: Boolean;
  Lossless: Boolean;
begin
  SetLength(Deq, 32 * 32);
  SetLength(Res, 64 * 64);
  Skipped := 0;
  Compared := 0;
  for BdI := 0 to 2 do
  begin
    BitDepth := 8 + 2 * BdI;
    for TxSz := 0 to 18 do
      for TxType := 0 to 16 do
      begin
        Lossless := TxType = 16;
        if Lossless and (TxSz <> 0) then Continue;
        if (not Lossless) and not TxTypeAllowed(TxSz, TxType) then Continue;
        W := 1 shl TxW2[TxSz];
        H := 1 shl TxH2[TxSz];
        TW := Min(W, 32);
        TH := Min(H, 32);
        for Iter := 0 to 59 do
        begin
          Pattern := Iter mod 6;
          FillCoeffs(D, TW, TH, BitDepth, Pattern);
          if Lossless then
            for I := 0 to 3 do for J := 0 to 3 do
              D[I][J] := RndRange(-(1 shl (BitDepth + 1)), 1 shl (BitDepth + 1));
          for I := 0 to TH - 1 do
            for J := 0 to TW - 1 do
              Deq[I * TW + J] := D[I][J];
          RViol := False;
          Ref2D(TxSz, TxType and 15, Lossless, BitDepth, D, RefRes);
          if RViol then
          begin
            Inc(Skipped);
            Continue;
          end;
          Av1InverseTransformBlock(Ctx, TxSz, TxType and 15, Lossless, BitDepth, Deq, Res);
          Ok := True;
          for I := 0 to H - 1 do
            for J := 0 to W - 1 do
              if Res[I * W + J] <> RefRes[I][J] then Ok := False;
          Inc(Compared);
          Check(Ok, Format('inverse transform txSz=%d type=%d bd=%d pattern=%d', [TxSz, TxType, BitDepth, Pattern]));
        end;
      end;
  end;
  WriteLn(Format('  transforms: %d compared, %d skipped (conformance range violated)', [Compared, Skipped]));
end;

(* float sanity check of the butterfly networks: impulse responses of the
   integer 1D transforms must be scaled DCT-II / DST basis functions *)
procedure TestFloatBasis;
var
  Deq, Res: TAv1Coeffs;
  N, K, I, TxSz: Integer;
  Scale, MaxErr, F, Expect: Double;
  Amp: Integer;
const
  SqTx: array[2..6] of Integer = (0, 1, 2, 3, 4);
begin
  SetLength(Deq, 32 * 32);
  SetLength(Res, 64 * 64);
  Amp := 4096;
  (* use a 2D DCT_DCT with an impulse in row 0 (column transform sees a DC):
     compare the first row of the result (DCT along rows) *)
  for N := 2 to 6 do
  begin
    TxSz := SqTx[N];
    for K := 0 to Min(1 shl N, 32) - 1 do
    begin
      FillChar(Deq[0], Length(Deq) * SizeOf(Integer), 0);
      Deq[K] := Amp;
      (* type IDTX columns would be nicer, but 64 has no identity: use DCT_DCT *)
      Av1InverseTransformBlock(Ctx, TxSz, 0, False, 10, Deq, Res);
      MaxErr := 0;
      (* expected: rows: y_n = Amp * c_k * cos(pi (2n+1) k / 2N), c_0 = 1/sqrt2,
         then >> rowShift, column DC * (1/sqrt2) >> 4 *)
      Scale := 1 / Sqrt(2) / (1 shl RTransform_Row_Shift[TxSz]) / 16;
      for I := 0 to (1 shl N) - 1 do
      begin
        if K = 0 then F := 1 / Sqrt(2) else F := Cos(Pi * (2 * I + 1) * K / (2 shl N));
        Expect := Amp * F * Scale;
        MaxErr := Max(MaxErr, Abs(Res[I] - Expect));
      end;
      Check(MaxErr < 2.0, Format('DCT%d basis k=%d max err %.2f', [1 shl N, K, MaxErr]));
    end;
  end;
  (* ADST: rows ADST (DCT_ADST = 2), sizes 4/8/16; compare with sin basis:
     ADST4: sin(pi (n+1)(2k+1)/9) * 2 sqrt2 / 3; ADST8/16: sin(pi (2n+1)(2k+1)/(4N)) *)
  for N := 2 to 4 do
  begin
    TxSz := SqTx[N];
    for K := 0 to (1 shl N) - 1 do
    begin
      FillChar(Deq[0], Length(Deq) * SizeOf(Integer), 0);
      Deq[K] := Amp;
      Av1InverseTransformBlock(Ctx, TxSz, 2, False, 10, Deq, Res);
      MaxErr := 0;
      Scale := 1 / Sqrt(2) / (1 shl RTransform_Row_Shift[TxSz]) / 16;
      for I := 0 to (1 shl N) - 1 do
      begin
        if N = 2 then
          F := Sin(Pi * (I + 1) * (2 * K + 1) / 9) * 2 * Sqrt(2) / 3
        else
          F := Sin(Pi * (2 * I + 1) * (2 * K + 1) / (4 shl N));
        Expect := Amp * F * Scale;
        MaxErr := Max(MaxErr, Abs(Res[I] - Expect));
      end;
      Check(MaxErr < 2.5, Format('ADST%d basis k=%d max err %.2f', [1 shl N, K, MaxErr]));
    end;
  end;
end;

(* ---------------- lossless WHT round trip ---------------- *)

procedure Fwd1D(var A0, A1, A2, A3: Integer);
var
  B2, C2, AA, DD, E, T0, T1, T2, T3: Integer;
begin
  (* exact inverse of the lifting steps of the inverse WHT *)
  B2 := A1; C2 := A2;
  AA := A0 + A1;
  DD := A3 - A2;
  E := (AA - DD) div 2;
  if ((AA - DD) < 0) and (((AA - DD) and 1) <> 0) then Dec(E); (* floor *)
  T3 := E - B2;
  T1 := E - C2;
  T0 := AA - T1;
  T2 := DD + T3;
  A0 := T0; A1 := T1; A2 := T2; A3 := T3;
end;

procedure TestWhtRoundTrip;
var
  Res: array[0..3, 0..3] of Integer;
  X: array[0..3, 0..3] of Integer;
  Quant: TAv1Coeffs;
  Plane: TAv1Plane;
  R: TAv1ReconParams;
  It, I, J, BitDepth, Base, MaxV: Integer;
  Ok: Boolean;
begin
  SetLength(Quant, 16);
  Av1InitPlane(Plane, 8, 8);
  for It := 0 to 2999 do
  begin
    BitDepth := 8 + 2 * (It mod 3);
    MaxV := (1 shl BitDepth) - 1;
    Base := RndInt(MaxV + 1);
    for I := 0 to 3 do
      for J := 0 to 3 do
      begin
        Plane.Data[(2 + I) * 8 + 2 + J] := RndInt(MaxV + 1);
        if It mod 2 = 0 then
          X[I][J] := RndInt(MaxV + 1) (* target *)
        else
          X[I][J] := Max(0, Min(MaxV, Base + RndRange(-8, 8)));
        Res[I][J] := X[I][J] - Plane.Data[(2 + I) * 8 + 2 + J];
      end;
    (* forward: undo columns then rows *)
    for J := 0 to 3 do
      Fwd1D(Res[0][J], Res[1][J], Res[2][J], Res[3][J]);
    for I := 0 to 3 do
      Fwd1D(Res[I][0], Res[I][1], Res[I][2], Res[I][3]);
    (* inverse rows do >> 2 after dequant * 4: Quant = coefficient *)
    for I := 0 to 3 do
      for J := 0 to 3 do
        Quant[I * 4 + J] := Res[I][J];
    R.TxSz := 0; R.TxType := 0; R.Lossless := True; R.BitDepth := BitDepth;
    R.DcQuant := 4; R.AcQuant := 4; R.QmLevel := 15; R.IsChroma := False;
    Av1Reconstruct(Ctx, Plane, 2, 2, Quant, R);
    Ok := True;
    for I := 0 to 3 do
      for J := 0 to 3 do
        if Plane.Data[(2 + I) * 8 + 2 + J] <> X[I][J] then Ok := False;
    Check(Ok, 'WHT lossless round trip');
  end;
end;

(* ---------------- dequant + reconstruct ---------------- *)

{$I ..\src\ImgAv1QMatrix.inc}

const
  RQm_Offset: array[0..18] of Integer = (0, 16, 80, 336, 336, 1360, 1392, 1424, 1552, 1680, 2192,
                              336, 336, 2704, 2768, 2832, 3088, 1680, 2192);

procedure TestQmDerivation;
var
  Lvl, Pl, TxSz, W, H, FW, FH, RatioW, RatioH, PhaseW, PhaseH, I, J, FOfs: Integer;
  Ok: Boolean;
begin
  (* 9.5.2 (informative): every size is subsampled from 32x32 / 32x16 / 16x32.
     Table sizes are min(32,w) x min(32,h); fundamental offsets: 32x32 = 336,
     32x16 = 2192 (TX_32X16), 16x32 = 1680 (TX_16X32) *)
  for Lvl := 0 to 14 do
    for Pl := 0 to 1 do
      for TxSz := 0 to 18 do
      begin
        W := Min(32, 1 shl TxW2[TxSz]);
        H := Min(32, 1 shl TxH2[TxSz]);
        if (1 shl TxW2[TxSz]) = (1 shl TxH2[TxSz]) then
        begin FW := 32; FH := 32; FOfs := 336; end
        else if TxW2[TxSz] > TxH2[TxSz] then
        begin FW := 32; FH := 16; FOfs := 2192; end
        else
        begin FW := 16; FH := 32; FOfs := 1680; end;
        if (W = 32) and (H = 32) then begin FW := 32; FH := 32; FOfs := 336; end;
        if (TxSz = 17) then begin FW := 16; FH := 32; FOfs := 1680; end;
        if (TxSz = 18) then begin FW := 32; FH := 16; FOfs := 2192; end;
        RatioW := FW div W;
        RatioH := FH div H;
        PhaseW := (RatioW + 1) div 2 - 1;
        PhaseH := (RatioH + 1) div 2 - 1;
        Ok := True;
        for I := 0 to H - 1 do
          for J := 0 to W - 1 do
            if Quantizer_Matrix[Lvl, Pl, RQm_Offset[TxSz] + I * W + J] <>
               Quantizer_Matrix[Lvl, Pl, FOfs + (RatioH * I + PhaseH) * FW + RatioW * J + PhaseW] then
              Ok := False;
        Check(Ok, Format('quantizer matrix derivation lvl=%d plane=%d txSz=%d', [Lvl, Pl, TxSz]));
      end;
  Check(Quantizer_Matrix[0, 0, 0] = 32, 'QM first value');
  Check(Quantizer_Matrix[0, 0, 15] = 200, 'QM 4x4 last value');
end;

function RefDqDenom(TxSz: Integer): Integer;
begin
  if IsOneOf(TxSz, [3, 9, 10, 17, 18]) then Result := 2
  else if IsOneOf(TxSz, [4, 11, 12]) then Result := 4
  else Result := 1;
end;

procedure TestReconstruct;
var
  Quant: TAv1Coeffs;
  D, RefRes: TRef2D;
  Plane, RefPlane: TAv1Plane;
  R: TAv1ReconParams;
  TxSz, TxType, BitDepth, It, I, J, W, H, TW, TH, Q, Q2, Sign, X0, Y0, XX, YY, MaxV: Integer;
  Dq, Dq2: Int64;
  FlipUD, FlipLR, Ok: Boolean;
  Compared, Skipped: Integer;
begin
  SetLength(Quant, 1024);
  Av1InitPlane(Plane, 80, 80);
  Av1InitPlane(RefPlane, 80, 80);
  Compared := 0;
  Skipped := 0;
  for It := 0 to 7999 do
  begin
    BitDepth := 8 + 2 * RndInt(3);
    MaxV := (1 shl BitDepth) - 1;
    TxSz := RndInt(19);
    repeat
      TxType := RndInt(16);
    until TxTypeAllowed(TxSz, TxType);
    W := 1 shl TxW2[TxSz];
    H := 1 shl TxH2[TxSz];
    TW := Min(32, W);
    TH := Min(32, H);
    R.TxSz := TxSz;
    R.TxType := TxType;
    R.Lossless := False;
    R.BitDepth := BitDepth;
    R.DcQuant := RndRange(4, 1336 shl (BitDepth - 8));
    R.AcQuant := RndRange(4, 1828 shl (BitDepth - 8));
    if RndInt(2) = 0 then R.QmLevel := RndInt(16) else R.QmLevel := 15;
    R.IsChroma := RndInt(2) = 0;
    for I := 0 to 1023 do Quant[I] := 0;
    case RndInt(4) of
      0: Quant[0] := RndRange(-200, 200);
      1: for I := 0 to RndRange(1, 10) do Quant[RndInt(TW * TH)] := RndRange(-40, 40);
      2: for I := 0 to TW * TH - 1 do if RndInt(4) = 0 then Quant[I] := RndRange(-8, 8);
    else
      for I := 0 to RndRange(0, 3) do Quant[RndInt(TW * TH)] := RndRange(-300000, 300000);
    end;
    (* reference dequant (7.12.3 step 1) *)
    for I := 0 to 63 do for J := 0 to 63 do D[I][J] := 0;
    for I := 0 to TH - 1 do
      for J := 0 to TW - 1 do
      begin
        if (I = 0) and (J = 0) then Q := R.DcQuant else Q := R.AcQuant;
        if (R.QmLevel < 15) and (TxType < 9) then
          Q2 := RRound2(Int64(Q) * Quantizer_Matrix[R.QmLevel, Ord(R.IsChroma), RQm_Offset[TxSz] + I * TW + J], 5)
        else
          Q2 := Q;
        Dq := Int64(Quant[I * TW + J]) * Q2;
        if Dq < 0 then Sign := -1 else Sign := 1;
        Dq2 := Sign * ((Abs(Dq) and $FFFFFF) div RefDqDenom(TxSz));
        D[I][J] := RClip3(-(Int64(1) shl (7 + BitDepth)), (Int64(1) shl (7 + BitDepth)) - 1, Dq2);
      end;
    RViol := False;
    Ref2D(TxSz, TxType, False, BitDepth, D, RefRes);
    if RViol then
    begin
      Inc(Skipped);
      Continue;
    end;
    X0 := RndInt(80 - W + 1);
    Y0 := RndInt(80 - H + 1);
    for I := 0 to 80 * 80 - 1 do
    begin
      Plane.Data[I] := RndInt(MaxV + 1);
      RefPlane.Data[I] := Plane.Data[I];
    end;
    FlipUD := IsOneOf(TxType, [4, 8, 14, 6]);
    FlipLR := IsOneOf(TxType, [5, 7, 15, 6]);
    for I := 0 to H - 1 do
      for J := 0 to W - 1 do
      begin
        if FlipLR then XX := W - J - 1 else XX := J;
        if FlipUD then YY := H - I - 1 else YY := I;
        RefPlane.Data[(Y0 + YY) * 80 + X0 + XX] :=
          RClip3(0, MaxV, RefPlane.Data[(Y0 + YY) * 80 + X0 + XX] + RefRes[I][J]);
      end;
    Av1Reconstruct(Ctx, Plane, X0, Y0, Quant, R);
    Ok := True;
    for I := 0 to 80 * 80 - 1 do
      if Plane.Data[I] <> RefPlane.Data[I] then Ok := False;
    Inc(Compared);
    Check(Ok, Format('reconstruct txSz=%d type=%d bd=%d qm=%d', [TxSz, TxType, BitDepth, R.QmLevel]));
  end;
  WriteLn(Format('  reconstruct: %d compared, %d skipped', [Compared, Skipped]));
end;

(* ---------------- reference intra prediction (7.11.2) ---------------- *)

const
  RMode_To_Angle: array[0..12] of Integer = (0, 90, 180, 45, 135, 113, 157, 203, 67, 0, 0, 0, 0);
  RDr_Intra_Derivative: array[0..89] of Integer = (
    0, 0, 0, 1023, 0, 0, 547, 0, 0, 372, 0, 0, 0, 0,
    273, 0, 0, 215, 0, 0, 178, 0, 0, 151, 0, 0, 132, 0, 0,
    116, 0, 0, 102, 0, 0, 0, 90, 0, 0, 80, 0, 0, 71, 0, 0,
    64, 0, 0, 57, 0, 0, 51, 0, 0, 45, 0, 0, 0, 40, 0, 0,
    35, 0, 0, 31, 0, 0, 27, 0, 0, 23, 0, 0, 19, 0, 0,
    15, 0, 0, 0, 0, 11, 0, 0, 7, 0, 0, 3, 0, 0);
  RSm4: array[0..3] of Integer = (255, 149, 85, 64);
  RSm8: array[0..7] of Integer = (255, 197, 146, 105, 73, 50, 37, 32);
  RSm16: array[0..15] of Integer = (255, 225, 196, 170, 145, 123, 102, 84, 68, 54, 43, 33, 26, 20, 17, 16);
  RSm32: array[0..31] of Integer = (255, 240, 225, 210, 196, 182, 169, 157, 145, 133, 122, 111, 101, 92, 83, 74,
                              66, 59, 52, 45, 39, 34, 29, 25, 21, 17, 14, 12, 10, 9, 8, 8);
  RSm64: array[0..63] of Integer = (255, 248, 240, 233, 225, 218, 210, 203, 196, 189, 182, 176, 169, 163, 156,
                              150, 144, 138, 133, 127, 121, 116, 111, 106, 101, 96, 91, 86, 82, 77, 73, 69,
                              65, 61, 57, 54, 50, 47, 44, 41, 38, 35, 32, 29, 27, 25, 22, 20, 18, 16, 15,
                              13, 12, 10, 9, 8, 7, 6, 6, 5, 5, 4, 4, 4);
  RIntra_Edge_Kernel: array[0..2, 0..4] of Integer = ((0, 4, 8, 4, 0), (0, 5, 6, 5, 0), (2, 4, 4, 4, 2));
  RIntra_Filter_Taps: array[0..4, 0..7, 0..6] of Integer = (
    ((-6, 10, 0, 0, 0, 12, 0), (-5, 2, 10, 0, 0, 9, 0), (-3, 1, 1, 10, 0, 7, 0),
     (-3, 1, 1, 2, 10, 5, 0), (-4, 6, 0, 0, 0, 2, 12), (-3, 2, 6, 0, 0, 2, 9),
     (-3, 2, 2, 6, 0, 2, 7), (-3, 1, 2, 2, 6, 3, 5)),
    ((-10, 16, 0, 0, 0, 10, 0), (-6, 0, 16, 0, 0, 6, 0), (-4, 0, 0, 16, 0, 4, 0),
     (-2, 0, 0, 0, 16, 2, 0), (-10, 16, 0, 0, 0, 0, 10), (-6, 0, 16, 0, 0, 0, 6),
     (-4, 0, 0, 16, 0, 0, 4), (-2, 0, 0, 0, 16, 0, 2)),
    ((-8, 8, 0, 0, 0, 16, 0), (-8, 0, 8, 0, 0, 16, 0), (-8, 0, 0, 8, 0, 16, 0),
     (-8, 0, 0, 0, 8, 16, 0), (-4, 4, 0, 0, 0, 0, 16), (-4, 0, 4, 0, 0, 0, 16),
     (-4, 0, 0, 4, 0, 0, 16), (-4, 0, 0, 0, 4, 0, 16)),
    ((-2, 8, 0, 0, 0, 10, 0), (-1, 3, 8, 0, 0, 6, 0), (-1, 2, 3, 8, 0, 4, 0),
     (0, 1, 2, 3, 8, 2, 0), (-1, 4, 0, 0, 0, 3, 10), (-1, 3, 4, 0, 0, 4, 6),
     (-1, 2, 3, 4, 0, 4, 4), (-1, 2, 2, 3, 4, 3, 3)),
    ((-12, 14, 0, 0, 0, 14, 0), (-10, 0, 14, 0, 0, 12, 0), (-9, 0, 0, 14, 0, 11, 0),
     (-8, 0, 0, 0, 14, 10, 0), (-10, 12, 0, 0, 0, 0, 14), (-9, 1, 12, 0, 0, 0, 12),
     (-8, 0, 0, 12, 0, 1, 11), (-7, 0, 0, 1, 12, 1, 9)));

type
  TRefEdge = array[-32..320] of Int64;
  TRefPred = array[0..63, 0..63] of Int64;

var
  RAbove, RLeft: TRefEdge; (* AboveRow, LeftCol *)
  RCur: TAv1Plane;         (* CurrFrame[ plane ] *)
  RBitDepth: Integer;

function RCF(Y, X: Integer): Int64;
begin
  Result := RCur.Data[Y * RCur.Stride + X];
end;

function RClip1(X: Int64): Int64;
begin
  Result := RClip3(0, (1 shl RBitDepth) - 1, X);
end;

function RSmW(Log2: Integer; I: Integer): Integer;
begin
  case Log2 of
    2: Result := RSm4[I];
    3: Result := RSm8[I];
    4: Result := RSm16[I];
    5: Result := RSm32[I];
  else
    Result := RSm64[I];
  end;
end;

procedure RIntraEdgeFilter(Sz, Strength, Left: Integer);
var
  Edge: array[0..200] of Int64;
  I, J, K: Integer;
  S: Int64;
begin
  if Strength = 0 then Exit;
  for I := 0 to Sz - 1 do
    if Left = 1 then Edge[I] := RLeft[I - 1] else Edge[I] := RAbove[I - 1];
  for I := 1 to Sz - 1 do
  begin
    S := 0;
    for J := 0 to 4 do
    begin
      K := Integer(RClip3(0, Sz - 1, I - 2 + J));
      S := S + RIntra_Edge_Kernel[Strength - 1][J] * Edge[K];
    end;
    if Left = 1 then RLeft[I - 1] := (S + 8) shr 4;
    if Left = 0 then RAbove[I - 1] := (S + 8) shr 4;
  end;
end;

procedure RIntraEdgeUpsample(NumPx, Dir: Integer);
var
  Dup: array[0..100] of Int64;
  I: Integer;
  S: Int64;
  procedure SetBuf(Idx: Integer; V: Int64);
  begin
    if Dir = 0 then RAbove[Idx] := V else RLeft[Idx] := V;
  end;
  function GetBuf(Idx: Integer): Int64;
  begin
    if Dir = 0 then GetBuf := RAbove[Idx] else GetBuf := RLeft[Idx];
  end;
begin
  Dup[0] := GetBuf(-1);
  for I := -1 to NumPx - 1 do Dup[I + 2] := GetBuf(I);
  Dup[NumPx + 2] := GetBuf(NumPx - 1);
  SetBuf(-2, Dup[0]);
  for I := 0 to NumPx - 1 do
  begin
    S := -Dup[I] + (9 * Dup[I + 1]) + (9 * Dup[I + 2]) - Dup[I + 3];
    S := RClip1(RRound2(S, 4));
    SetBuf(2 * I - 1, S);
    SetBuf(2 * I, Dup[I + 2]);
  end;
end;

function RStrength(W, H, FilterType, Delta: Integer): Integer;
var
  D, BlkWh, Strength: Integer;
begin
  D := Abs(Delta);
  BlkWh := W + H;
  Strength := 0;
  if FilterType = 0 then
  begin
    if BlkWh <= 8 then begin if D >= 56 then Strength := 1; end
    else if BlkWh <= 12 then begin if D >= 40 then Strength := 1; end
    else if BlkWh <= 16 then begin if D >= 40 then Strength := 1; end
    else if BlkWh <= 24 then
    begin
      if D >= 8 then Strength := 1;
      if D >= 16 then Strength := 2;
      if D >= 32 then Strength := 3;
    end
    else if BlkWh <= 32 then
    begin
      Strength := 1;
      if D >= 4 then Strength := 2;
      if D >= 32 then Strength := 3;
    end
    else Strength := 3;
  end
  else
  begin
    if BlkWh <= 8 then
    begin
      if D >= 40 then Strength := 1;
      if D >= 64 then Strength := 2;
    end
    else if BlkWh <= 16 then
    begin
      if D >= 20 then Strength := 1;
      if D >= 48 then Strength := 2;
    end
    else if BlkWh <= 24 then begin if D >= 4 then Strength := 3; end
    else Strength := 3;
  end;
  Result := Strength;
end;

function RUpsample(W, H, FilterType, Delta: Integer): Integer;
var
  D, BlkWh: Integer;
begin
  D := Abs(Delta);
  BlkWh := W + H;
  if (D <= 0) or (D >= 40) then Result := 0
  else if FilterType = 0 then Result := Ord(BlkWh <= 16)
  else Result := Ord(BlkWh <= 8);
end;

(* literal 7.11.2; writes pred *)
procedure RefPredictIntra(const P: TAv1IntraParams; var Pred: TRefPred);
var
  W, H, MaxX, MaxY, I, J, X, Y, AboveLimit, LeftLimit, PAngle, UpsampleAbove, UpsampleLeft,
  FilterType, Strength, NumPx, Dx, Dy, Idx, Base, Shift, MaxBaseX, I2, J4, I1, J1, II: Integer;
  HaveLeft, HaveAbove: Boolean;
  S, Sum, Avg, PBase, PLeft, PTop, PTopLeft, Pr, SmoothPred: Int64;
  Pp: array[0..6] of Int64;
begin
  RBitDepth := P.BitDepth;
  W := 1 shl P.Log2W;
  H := 1 shl P.Log2H;
  X := P.X; Y := P.Y;
  HaveLeft := P.HaveLeft; HaveAbove := P.HaveAbove;
  MaxX := P.MaxX; MaxY := P.MaxY;
  for I := -32 to 320 do begin RAbove[I] := -999999; RLeft[I] := -999999; end;
  for I := 0 to W + H - 1 do
  begin
    if (not HaveAbove) and HaveLeft then RAbove[I] := RCF(Y, X - 1)
    else if (not HaveAbove) and (not HaveLeft) then RAbove[I] := (1 shl (RBitDepth - 1)) - 1
    else
    begin
      if P.HaveAboveRight then AboveLimit := Min(MaxX, X + 2 * W - 1)
      else AboveLimit := Min(MaxX, X + W - 1);
      RAbove[I] := RCF(Y - 1, Min(AboveLimit, X + I));
    end;
  end;
  for I := 0 to W + H - 1 do
  begin
    if (not HaveLeft) and HaveAbove then RLeft[I] := RCF(Y - 1, X)
    else if (not HaveLeft) and (not HaveAbove) then RLeft[I] := (1 shl (RBitDepth - 1)) + 1
    else
    begin
      if P.HaveBelowLeft then LeftLimit := Min(MaxY, Y + 2 * H - 1)
      else LeftLimit := Min(MaxY, Y + H - 1);
      RLeft[I] := RCF(Min(LeftLimit, Y + I), X - 1);
    end;
  end;
  if HaveAbove and HaveLeft then RAbove[-1] := RCF(Y - 1, X - 1)
  else if HaveAbove then RAbove[-1] := RCF(Y - 1, X)
  else if HaveLeft then RAbove[-1] := RCF(Y, X - 1)
  else RAbove[-1] := 1 shl (RBitDepth - 1);
  RLeft[-1] := RAbove[-1];

  if (P.Plane = 0) and P.UseFilterIntra then
  begin
    for I2 := 0 to (H shr 1) - 1 do
      for J4 := 0 to (W shr 2) - 1 do
      begin
        for II := 0 to 6 do
          if II < 5 then
          begin
            if I2 = 0 then Pp[II] := RAbove[(J4 shl 2) + II - 1]
            else if (J4 = 0) and (II = 0) then Pp[II] := RLeft[(I2 shl 1) - 1]
            else Pp[II] := Pred[(I2 shl 1) - 1][(J4 shl 2) + II - 1];
          end
          else
          begin
            if J4 = 0 then Pp[II] := RLeft[(I2 shl 1) + II - 5]
            else Pp[II] := Pred[(I2 shl 1) + II - 5][(J4 shl 2) - 1];
          end;
        for I1 := 0 to 1 do
          for J1 := 0 to 3 do
          begin
            Pr := 0;
            for II := 0 to 6 do
              Pr := Pr + RIntra_Filter_Taps[P.FilterIntraMode][(I1 shl 2) + J1][II] * Pp[II];
            Pred[(I2 shl 1) + I1][(J4 shl 2) + J1] := RClip1(RRound2Signed(Pr, 4));
          end;
      end;
  end
  else if (P.Mode >= 1) and (P.Mode <= 8) then
  begin
    PAngle := RMode_To_Angle[P.Mode] + P.AngleDelta * 3;
    UpsampleAbove := 0;
    UpsampleLeft := 0;
    if P.EnableIntraEdgeFilter then
    begin
      if (PAngle <> 90) and (PAngle <> 180) then
      begin
        if (PAngle > 90) and (PAngle < 180) and ((W + H) >= 24) then
        begin
          S := RLeft[0] * 5 + RAbove[-1] * 6 + RAbove[0] * 5;
          RLeft[-1] := RRound2(S, 4);
          RAbove[-1] := RRound2(S, 4);
        end;
        FilterType := P.FilterType;
        if HaveAbove then
        begin
          Strength := RStrength(W, H, FilterType, PAngle - 90);
          NumPx := Min(W, (MaxX - X + 1));
          if PAngle < 90 then NumPx := NumPx + H;
          NumPx := NumPx + 1;
          RIntraEdgeFilter(NumPx, Strength, 0);
        end;
        if HaveLeft then
        begin
          Strength := RStrength(W, H, FilterType, PAngle - 180);
          NumPx := Min(H, (MaxY - Y + 1));
          if PAngle > 180 then NumPx := NumPx + W;
          NumPx := NumPx + 1;
          RIntraEdgeFilter(NumPx, Strength, 1);
        end;
      end;
      UpsampleAbove := RUpsample(W, H, P.FilterType, PAngle - 90);
      NumPx := W; if PAngle < 90 then NumPx := NumPx + H;
      if UpsampleAbove = 1 then RIntraEdgeUpsample(NumPx, 0);
      UpsampleLeft := RUpsample(W, H, P.FilterType, PAngle - 180);
      NumPx := H; if PAngle > 180 then NumPx := NumPx + W;
      if UpsampleLeft = 1 then RIntraEdgeUpsample(NumPx, 1);
    end;
    Dx := -1; Dy := -1;
    if PAngle < 90 then Dx := RDr_Intra_Derivative[PAngle]
    else if (PAngle > 90) and (PAngle < 180) then Dx := RDr_Intra_Derivative[180 - PAngle];
    if (PAngle > 90) and (PAngle < 180) then Dy := RDr_Intra_Derivative[PAngle - 90]
    else if PAngle > 180 then Dy := RDr_Intra_Derivative[270 - PAngle];
    for I := 0 to H - 1 do
      for J := 0 to W - 1 do
      begin
        if PAngle < 90 then
        begin
          Idx := (I + 1) * Dx;
          Base := (Idx shr (6 - UpsampleAbove)) + (J shl UpsampleAbove);
          Shift := ((Idx shl UpsampleAbove) shr 1) and $1F;
          MaxBaseX := (W + H - 1) shl UpsampleAbove;
          if Base < MaxBaseX then
            Pred[I][J] := RRound2(RAbove[Base] * (32 - Shift) + RAbove[Base + 1] * Shift, 5)
          else
            Pred[I][J] := RAbove[MaxBaseX];
        end
        else if (PAngle > 90) and (PAngle < 180) then
        begin
          Idx := (J shl 6) - (I + 1) * Dx;
          Base := Integer(FloorShr(Idx, 6 - UpsampleAbove));
          if Base >= -(1 shl UpsampleAbove) then
          begin
            Shift := Integer(FloorShr(Int64(Idx) * (1 shl UpsampleAbove), 1)) and $1F;
            Pred[I][J] := RRound2(RAbove[Base] * (32 - Shift) + RAbove[Base + 1] * Shift, 5);
          end
          else
          begin
            Idx := (I shl 6) - (J + 1) * Dy;
            Base := Integer(FloorShr(Idx, 6 - UpsampleLeft));
            Shift := Integer(FloorShr(Int64(Idx) * (1 shl UpsampleLeft), 1)) and $1F;
            Pred[I][J] := RRound2(RLeft[Base] * (32 - Shift) + RLeft[Base + 1] * Shift, 5);
          end;
        end
        else if PAngle > 180 then
        begin
          Idx := (J + 1) * Dy;
          Base := (Idx shr (6 - UpsampleLeft)) + (I shl UpsampleLeft);
          Shift := ((Idx shl UpsampleLeft) shr 1) and $1F;
          Pred[I][J] := RRound2(RLeft[Base] * (32 - Shift) + RLeft[Base + 1] * Shift, 5);
        end
        else if PAngle = 90 then Pred[I][J] := RAbove[J]
        else Pred[I][J] := RLeft[I];
      end;
  end
  else if P.Mode = 9 then
  begin
    for I := 0 to H - 1 do
      for J := 0 to W - 1 do
      begin
        SmoothPred := RSmW(P.Log2H, I) * RAbove[J] + (256 - RSmW(P.Log2H, I)) * RLeft[H - 1] +
          RSmW(P.Log2W, J) * RLeft[I] + (256 - RSmW(P.Log2W, J)) * RAbove[W - 1];
        Pred[I][J] := RRound2(SmoothPred, 9);
      end;
  end
  else if P.Mode = 10 then
  begin
    for I := 0 to H - 1 do
      for J := 0 to W - 1 do
        Pred[I][J] := RRound2(RSmW(P.Log2H, I) * RAbove[J] + (256 - RSmW(P.Log2H, I)) * RLeft[H - 1], 8);
  end
  else if P.Mode = 11 then
  begin
    for I := 0 to H - 1 do
      for J := 0 to W - 1 do
        Pred[I][J] := RRound2(RSmW(P.Log2W, J) * RLeft[I] + (256 - RSmW(P.Log2W, J)) * RAbove[W - 1], 8);
  end
  else if P.Mode = 0 then
  begin
    if HaveLeft and HaveAbove then
    begin
      Sum := 0;
      for I := 0 to H - 1 do Sum := Sum + RLeft[I];
      for I := 0 to W - 1 do Sum := Sum + RAbove[I];
      Sum := Sum + ((W + H) shr 1);
      Avg := Sum div (W + H);
    end
    else if HaveLeft then
    begin
      Sum := 0;
      for I := 0 to H - 1 do Sum := Sum + RLeft[I];
      Avg := RClip1((Sum + (H shr 1)) shr P.Log2H);
    end
    else if HaveAbove then
    begin
      Sum := 0;
      for I := 0 to W - 1 do Sum := Sum + RAbove[I];
      Avg := RClip1((Sum + (W shr 1)) shr P.Log2W);
    end
    else Avg := 1 shl (RBitDepth - 1);
    for I := 0 to H - 1 do for J := 0 to W - 1 do Pred[I][J] := Avg;
  end
  else
  begin
    for I := 0 to H - 1 do
      for J := 0 to W - 1 do
      begin
        PBase := RAbove[J] + RLeft[I] - RAbove[-1];
        PLeft := Abs(PBase - RLeft[I]);
        PTop := Abs(PBase - RAbove[J]);
        PTopLeft := Abs(PBase - RAbove[-1]);
        if (PLeft <= PTop) and (PLeft <= PTopLeft) then Pred[I][J] := RLeft[I]
        else if PTop <= PTopLeft then Pred[I][J] := RAbove[J]
        else Pred[I][J] := RAbove[-1];
      end;
  end;
end;

procedure RandomIntraParams(var P: TAv1IntraParams; PW, PH: Integer);
var
  TxSz, W, H: Integer;
begin
  P.BitDepth := 8 + 2 * RndInt(3);
  P.Plane := RndInt(3);
  TxSz := RndInt(19);
  P.Log2W := TxW2[TxSz];
  P.Log2H := TxH2[TxSz];
  W := 1 shl P.Log2W;
  H := 1 shl P.Log2H;
  P.UseFilterIntra := (P.Plane = 0) and (W <= 32) and (H <= 32) and (RndInt(4) = 0);
  P.FilterIntraMode := RndInt(5);
  P.Mode := RndInt(13);
  if Av1IsDirectionalMode(P.Mode) then P.AngleDelta := RndRange(-3, 3) else P.AngleDelta := 0;
  P.EnableIntraEdgeFilter := RndInt(4) <> 0;
  P.FilterType := RndInt(2);
  (* place the block on a 4-aligned grid inside the plane *)
  P.X := 4 * RndInt((PW - W) div 4 + 1);
  P.Y := 4 * RndInt((PH - H) div 4 + 1);
  P.HaveLeft := (P.X > 0) and (RndInt(5) <> 0);
  P.HaveAbove := (P.Y > 0) and (RndInt(5) <> 0);
  P.HaveAboveRight := P.HaveAbove and (RndInt(2) = 0);
  P.HaveBelowLeft := P.HaveLeft and (RndInt(2) = 0);
  (* frame edge (maxX/maxY) somewhere to the right/below of the block start *)
  P.MaxX := Min(PW - 1, P.X + RndRange(0, 2 * W + 8));
  P.MaxY := Min(PH - 1, P.Y + RndRange(0, 2 * H + 8));
  if RndInt(2) = 0 then P.MaxX := PW - 1;
  if RndInt(2) = 0 then P.MaxY := PH - 1;
end;

procedure TestIntraRandom;
var
  P: TAv1IntraParams;
  Plane, Orig: TAv1Plane;
  Pred: TRefPred;
  Buf: TAv1Samples;
  It, I, J, W, H, MaxV, Kind: Integer;
  Ok, Ok2: Boolean;
begin
  Av1InitPlane(Plane, 200, 200);
  Av1InitPlane(Orig, 200, 200);
  SetLength(Buf, 64 * 64);
  for It := 0 to 39999 do
  begin
    RandomIntraParams(P, 200, 200);
    MaxV := (1 shl P.BitDepth) - 1;
    Kind := RndInt(3);
    for I := 0 to 200 * 200 - 1 do
    begin
      case Kind of
        0: Plane.Data[I] := RndInt(MaxV + 1);
        1: Plane.Data[I] := Min(MaxV, ((I mod 200) * 3 + (I div 200) * 5) mod (MaxV + 1));
      else
        if RndInt(8) = 0 then Plane.Data[I] := RndInt(MaxV + 1)
        else if I > 0 then Plane.Data[I] := Plane.Data[I - 1]
        else Plane.Data[I] := 0;
      end;
      Orig.Data[I] := Plane.Data[I];
    end;
    W := 1 shl P.Log2W;
    H := 1 shl P.Log2H;
    RCur := Orig;
    RefPredictIntra(P, Pred);
    (* into a separate buffer *)
    Av1PredictIntraTo(Orig, P, Buf, 0, W);
    Ok2 := True;
    for I := 0 to H - 1 do
      for J := 0 to W - 1 do
        if Buf[I * W + J] <> Pred[I][J] then Ok2 := False;
    (* in place *)
    Av1PredictIntra(Plane, P);
    Ok := True;
    for I := 0 to 199 do
      for J := 0 to 199 do
        if (I >= P.Y) and (I < P.Y + H) and (J >= P.X) and (J < P.X + W) then
        begin
          if Plane.Data[I * 200 + J] <> Pred[I - P.Y][J - P.X] then Ok := False;
        end
        else if Plane.Data[I * 200 + J] <> Orig.Data[I * 200 + J] then
          Ok := False;
    Check(Ok and Ok2, Format('intra pred mode=%d delta=%d fi=%d/%d w=%d h=%d bd=%d edge=%d ft=%d L%dA%dAR%dBL%d',
      [P.Mode, P.AngleDelta, Ord(P.UseFilterIntra), P.FilterIntraMode, W, H, P.BitDepth,
       Ord(P.EnableIntraEdgeFilter), P.FilterType, Ord(P.HaveLeft), Ord(P.HaveAbove),
       Ord(P.HaveAboveRight), Ord(P.HaveBelowLeft)]));
  end;
end;

(* hand-computed cases *)
procedure TestIntraHand;
var
  P: TAv1IntraParams;
  Plane: TAv1Plane;
  I, J: Integer;
  Ok: Boolean;
begin
  Av1InitPlane(Plane, 64, 64);
  FillChar(P, SizeOf(P), 0);
  P.BitDepth := 8;
  P.Log2W := 2; P.Log2H := 2;
  P.X := 8; P.Y := 8;
  P.MaxX := 63; P.MaxY := 63;
  (* no neighbours: DC = 128, V = 127 (AboveRow default), H = 129 *)
  P.Mode := 0;
  Av1PredictIntra(Plane, P);
  Check(Plane.Data[8 * 64 + 8] = 128, 'DC no edges = 128');
  P.Mode := 1;
  Av1PredictIntra(Plane, P);
  Check(Plane.Data[9 * 64 + 9] = 127, 'V no edges = 127');
  P.Mode := 2;
  Av1PredictIntra(Plane, P);
  Check(Plane.Data[9 * 64 + 9] = 129, 'H no edges = 129');
  (* above row 10,20,30,40 (+ more), left col 1,2,3,4 *)
  for I := 0 to 63 do for J := 0 to 63 do Plane.Data[I * 64 + J] := 0;
  for J := 0 to 15 do Plane.Data[7 * 64 + 8 + J] := 10 * (J + 1);
  Plane.Data[7 * 64 + 7] := 5;
  for I := 0 to 15 do Plane.Data[(8 + I) * 64 + 7] := I + 1;
  P.HaveLeft := True; P.HaveAbove := True;
  P.Mode := 0;
  Av1PredictIntra(Plane, P);
  (* (1+2+3+4 + 10+20+30+40 + 4) / 8 = 114 / 8 = 14 *)
  Check(Plane.Data[10 * 64 + 10] = 14, 'DC both edges');
  P.Mode := 1;
  Av1PredictIntra(Plane, P);
  Ok := True;
  for I := 0 to 3 do for J := 0 to 3 do
    if Plane.Data[(8 + I) * 64 + 8 + J] <> 10 * (J + 1) then Ok := False;
  Check(Ok, 'V_PRED copies above row');
  P.Mode := 2;
  Av1PredictIntra(Plane, P);
  Ok := True;
  for I := 0 to 3 do for J := 0 to 3 do
    if Plane.Data[(8 + I) * 64 + 8 + J] <> I + 1 then Ok := False;
  Check(Ok, 'H_PRED copies left col');
  (* D45 without edge filter / above-right: pred[i][j] = AboveRow[i+j+1] (clamped to w-1 = 40) *)
  P.Mode := 3;
  P.HaveAboveRight := True;
  Av1PredictIntra(Plane, P);
  (* dx = 64 -> base = i + 1 + j, shift = 0 *)
  Ok := True;
  for I := 0 to 3 do for J := 0 to 3 do
    if Plane.Data[(8 + I) * 64 + 8 + J] <> 10 * Min(I + J + 2, 8) then Ok := False;
  Check(Ok, 'D45 = above row shifted');
  (* Paeth: base = above + left - topleft; *)
  P.Mode := 12;
  P.HaveAboveRight := False;
  Av1PredictIntra(Plane, P);
  (* i=0,j=0: base = 10+1-5 = 6: pLeft=5 pTop=4 pTL=1 -> topleft 5 *)
  Check(Plane.Data[8 * 64 + 8] = 5, 'Paeth top-left pick');
  (* SMOOTH with constant edges gives constant *)
  for J := 0 to 15 do Plane.Data[7 * 64 + 8 + J] := 77;
  Plane.Data[7 * 64 + 7] := 77;
  for I := 0 to 15 do Plane.Data[(8 + I) * 64 + 7] := 77;
  for I := 9 to 11 do
  begin
    P.Mode := I;
    Av1PredictIntra(Plane, P);
    Ok := True;
    for J := 0 to 15 do
      if Plane.Data[(8 + J div 4) * 64 + 8 + J mod 4] <> 77 then Ok := False;
    Check(Ok, 'smooth constant edges');
  end;
end;

(* ---------------- CfL ---------------- *)

procedure TestCfl;
var
  Luma, Chroma, RefC: TAv1Plane;
  P: TAv1CflParams;
  It, I, J, W, H, MaxV, LumaY, LumaX, Dy, Dx, MaxLumaW, MaxLumaH: Integer;
  T, V, LumaAvg, Dc: Int64;
  L: array[0..31, 0..31] of Int64;
  Ok: Boolean;
  CflTx: array[0..8] of Integer;
const
  CflTx2: array[0..4] of Integer = (9, 10, 14, 15, 16);
begin
  (* CfL sizes: up to 32x32 *)
  CflTx[0] := 0; CflTx[1] := 1; CflTx[2] := 2; CflTx[3] := 3; CflTx[4] := 5;
  CflTx[5] := 6; CflTx[6] := 7; CflTx[7] := 8; CflTx[8] := 13;
  Av1InitPlane(Luma, 160, 160);
  Av1InitPlane(Chroma, 80, 80);
  Av1InitPlane(RefC, 80, 80);
  for It := 0 to 9999 do
  begin
    P.BitDepth := 8 + 2 * RndInt(3);
    MaxV := (1 shl P.BitDepth) - 1;
    case RndInt(3) of
      0: begin P.SubX := 1; P.SubY := 1; end;
      1: begin P.SubX := 1; P.SubY := 0; end;
    else begin P.SubX := 0; P.SubY := 0; end;
    end;
    case RndInt(10) of
      0..8: P.TxSz := CflTx[RndInt(9)];
    else P.TxSz := CflTx2[RndInt(5)];
    end;
    W := 1 shl TxW2[P.TxSz];
    H := 1 shl TxH2[P.TxSz];
    P.StartX := 4 * RndInt((80 - W) div 4 + 1);
    P.StartY := 4 * RndInt((80 - H) div 4 + 1);
    if (P.SubX = 0) and (P.StartX + W > 80) then P.StartX := 0;
    (* MaxLuma: end of the luma area that has been reconstructed *)
    MaxLumaW := Min(160, (P.StartX shl P.SubX) + RndRange(1, (W shl P.SubX) div 4 + 1) * 4);
    MaxLumaH := Min(160, (P.StartY shl P.SubY) + RndRange(1, (H shl P.SubY) div 4 + 1) * 4);
    if RndInt(2) = 0 then MaxLumaW := (P.StartX + W) shl P.SubX;
    if RndInt(2) = 0 then MaxLumaH := (P.StartY + H) shl P.SubY;
    P.MaxLumaW := Min(MaxLumaW, 160);
    P.MaxLumaH := Min(MaxLumaH, 160);
    P.Alpha := RndRange(-16, 16);
    for I := 0 to 160 * 160 - 1 do Luma.Data[I] := RndInt(MaxV + 1);
    Dc := RndInt(MaxV + 1);
    for I := 0 to 80 * 80 - 1 do begin Chroma.Data[I] := Dc; RefC.Data[I] := Dc; end;
    (* reference *)
    LumaAvg := 0;
    for I := 0 to H - 1 do
    begin
      LumaY := (P.StartY + I) shl P.SubY;
      LumaY := Min(LumaY, P.MaxLumaH - (1 shl P.SubY));
      for J := 0 to W - 1 do
      begin
        LumaX := (P.StartX + J) shl P.SubX;
        LumaX := Min(LumaX, P.MaxLumaW - (1 shl P.SubX));
        T := 0;
        for Dy := 0 to P.SubY do
          for Dx := 0 to P.SubX do
            T := T + Luma.Data[(LumaY + Dy) * 160 + LumaX + Dx];
        V := T shl (3 - P.SubX - P.SubY);
        L[I][J] := V;
        LumaAvg := LumaAvg + V;
      end;
    end;
    LumaAvg := RRound2(LumaAvg, TxW2[P.TxSz] + TxH2[P.TxSz]);
    for I := 0 to H - 1 do
      for J := 0 to W - 1 do
        RefC.Data[(P.StartY + I) * 80 + P.StartX + J] :=
          RClip3(0, MaxV, Dc + RRound2Signed(P.Alpha * (L[I][J] - LumaAvg), 6));
    Av1PredictChromaFromLuma(Chroma, Luma, P);
    Ok := True;
    for I := 0 to 80 * 80 - 1 do
      if Chroma.Data[I] <> RefC.Data[I] then Ok := False;
    Check(Ok, Format('CfL tx=%d sub=%d%d bd=%d alpha=%d', [P.TxSz, P.SubX, P.SubY, P.BitDepth, P.Alpha]));
  end;
end;

(* ---------------- intrabc ---------------- *)

const
  RBilinear: array[0..15, 0..7] of Integer = (
    (0, 0, 0, 128, 0, 0, 0, 0), (0, 0, 0, 120, 8, 0, 0, 0), (0, 0, 0, 112, 16, 0, 0, 0),
    (0, 0, 0, 104, 24, 0, 0, 0), (0, 0, 0, 96, 32, 0, 0, 0), (0, 0, 0, 88, 40, 0, 0, 0),
    (0, 0, 0, 80, 48, 0, 0, 0), (0, 0, 0, 72, 56, 0, 0, 0), (0, 0, 0, 64, 64, 0, 0, 0),
    (0, 0, 0, 56, 72, 0, 0, 0), (0, 0, 0, 48, 80, 0, 0, 0), (0, 0, 0, 40, 88, 0, 0, 0),
    (0, 0, 0, 32, 96, 0, 0, 0), (0, 0, 0, 24, 104, 0, 0, 0), (0, 0, 0, 16, 112, 0, 0, 0),
    (0, 0, 0, 8, 120, 0, 0, 0));

procedure TestIntraBC;
var
  Plane, RefPl: TAv1Plane;
  P: TAv1IntraBCParams;
  It, I, J, R, C, T, MaxV, FrameWidth, FrameHeight, XScale, YScale, HalfSample, OrigX, OrigY,
  StartX, StartY, StepX, StepY, LastX, LastY, InterH, Round0, Round1, Off, Pos: Integer;
  BaseX, BaseY: Int64;
  S: Int64;
  Inter: array of array of Int64;
  Ok: Boolean;
begin
  Av1InitPlane(Plane, 160, 160);
  Av1InitPlane(RefPl, 160, 160);
  SetLength(Inter, 140);
  for I := 0 to 139 do SetLength(Inter[I], 128);
  for It := 0 to 2999 do
  begin
    P.BitDepth := 8 + 2 * RndInt(3);
    MaxV := (1 shl P.BitDepth) - 1;
    P.Plane := RndInt(3);
    if P.Plane = 0 then begin P.SubX := 0; P.SubY := 0; end
    else begin P.SubX := RndInt(2); P.SubY := P.SubX * RndInt(2); end;
    P.W := 4 shl RndInt(5);
    P.H := 4 shl RndInt(5);
    if P.W > 128 then P.W := 128;
    P.MiColsPx := 160 - 4 * RndInt(10);
    P.MiRowsPx := 160 - 4 * RndInt(10);
    P.X := RndInt(160 - P.W + 1);
    P.Y := RndInt(160 - P.H + 1);
    (* integer luma MVs (multiples of 8) *)
    P.MvRow := 8 * RndRange(-80, 80);
    P.MvCol := 8 * RndRange(-80, 80);
    for I := 0 to 160 * 160 - 1 do begin Plane.Data[I] := RndInt(MaxV + 1); RefPl.Data[I] := Plane.Data[I]; end;
    (* reference: 7.11.3.3 + 7.11.3.4 literally, refIdx = -1 *)
    FrameWidth := P.MiColsPx - RndInt(4);
    FrameHeight := P.MiRowsPx - RndInt(4);
    XScale := ((FrameWidth shl 14) + (FrameWidth div 2)) div FrameWidth;
    YScale := ((FrameHeight shl 14) + (FrameHeight div 2)) div FrameHeight;
    HalfSample := 1 shl 3;
    OrigX := ((P.X shl 4) + Integer(FloorShr(2 * P.MvCol, P.SubX)) + HalfSample);
    OrigY := ((P.Y shl 4) + Integer(FloorShr(2 * P.MvRow, P.SubY)) + HalfSample);
    BaseX := (Int64(OrigX) * XScale - (HalfSample shl 14));
    BaseY := (Int64(OrigY) * YScale - (HalfSample shl 14));
    Off := ((1 shl (10 - 4)) div 2);
    StartX := Integer(RRound2Signed(BaseX, 14 + 4 - 10) + Off);
    StartY := Integer(RRound2Signed(BaseY, 14 + 4 - 10) + Off);
    StepX := Integer(RRound2Signed(XScale, 14 - 10));
    StepY := Integer(RRound2Signed(YScale, 14 - 10));
    LastX := ((P.MiColsPx + P.SubX) shr P.SubX) - 1;
    LastY := ((P.MiRowsPx + P.SubY) shr P.SubY) - 1;
    InterH := (((P.H - 1) * StepY + (1 shl 10) - 1) shr 10) + 8;
    Round0 := 3; Round1 := 11;
    if P.BitDepth = 12 then begin Round0 := 5; Round1 := 9; end;
    for R := 0 to InterH - 1 do
      for C := 0 to P.W - 1 do
      begin
        S := 0;
        Pos := StartX + StepX * C;
        for T := 0 to 7 do
          S := S + RBilinear[(Pos shr 6) and 15][T] *
            RefPl.Data[RClip3(0, LastY, Integer(FloorShr(StartY, 10)) + R - 3) * 160 +
              RClip3(0, LastX, Integer(FloorShr(Pos, 10)) + T - 3)];
        Inter[R][C] := RRound2(S, Round0);
      end;
    for R := 0 to P.H - 1 do
      for C := 0 to P.W - 1 do
      begin
        S := 0;
        Pos := (StartY and 1023) + StepY * R;
        for T := 0 to 7 do
          S := S + RBilinear[(Pos shr 6) and 15][T] * Inter[(Pos shr 10) + T][C];
        RefPl.Data[(P.Y + R) * 160 + P.X + C] := RClip3(0, MaxV, RRound2(S, Round1));
      end;
    Av1PredictIntraBC(Ctx, Plane, P);
    Ok := True;
    for I := 0 to 160 * 160 - 1 do
      if Plane.Data[I] <> RefPl.Data[I] then Ok := False;
    Check(Ok, Format('intrabc plane=%d sub=%d%d w=%d h=%d mv=%d,%d bd=%d',
      [P.Plane, P.SubX, P.SubY, P.W, P.H, P.MvRow, P.MvCol, P.BitDepth]));
  end;
  (* exact copy for luma integer MV *)
  for I := 0 to 160 * 160 - 1 do Plane.Data[I] := I mod 251;
  P.Plane := 0; P.SubX := 0; P.SubY := 0; P.W := 16; P.H := 8; P.X := 64; P.Y := 64;
  P.MvRow := -8 * 20; P.MvCol := -8 * 30; P.MiColsPx := 160; P.MiRowsPx := 160; P.BitDepth := 8;
  Av1PredictIntraBC(Ctx, Plane, P);
  Ok := True;
  for I := 0 to 7 do for J := 0 to 15 do
    if Plane.Data[(64 + I) * 160 + 64 + J] <> ((44 + I) * 160 + 34 + J) mod 251 then Ok := False;
  Check(Ok, 'intrabc integer copy');
end;

(* ---------------- robustness: garbage parameters must not crash ---------------- *)

procedure TestRobustness;
var
  Plane, Luma: TAv1Plane;
  P: TAv1IntraParams;
  CP: TAv1CflParams;
  BP: TAv1IntraBCParams;
  R: TAv1ReconParams;
  Quant: TAv1Coeffs;
  Pal: array[0..7] of Integer;
  Map: TBytes;
  It, I, Crashes: Integer;
begin
  Av1InitPlane(Plane, 72, 40);
  Av1InitPlane(Luma, 144, 80);
  SetLength(Quant, 1024);
  SetLength(Map, 64 * 64);
  Crashes := 0;
  for It := 0 to 199999 do
  begin
    try
      case It mod 5 of
        0:
          begin
            P.Plane := RndRange(-1, 3);
            P.X := RndRange(-8, 80); P.Y := RndRange(-8, 48);
            P.HaveLeft := RndInt(2) = 0; P.HaveAbove := RndInt(2) = 0;
            P.HaveAboveRight := RndInt(2) = 0; P.HaveBelowLeft := RndInt(2) = 0;
            P.Mode := RndRange(-3, 16); P.Log2W := RndRange(0, 8); P.Log2H := RndRange(0, 8);
            P.AngleDelta := RndRange(-9, 9); P.UseFilterIntra := RndInt(2) = 0;
            P.FilterIntraMode := RndRange(-2, 8); P.EnableIntraEdgeFilter := RndInt(2) = 0;
            P.FilterType := RndRange(-1, 2); P.MaxX := RndRange(-4, 100); P.MaxY := RndRange(-4, 60);
            P.BitDepth := 8 + 2 * RndInt(3);
            Av1PredictIntra(Plane, P);
          end;
        1:
          begin
            CP.StartX := RndRange(-8, 80); CP.StartY := RndRange(-8, 48); CP.TxSz := RndRange(-2, 20);
            CP.SubX := RndInt(2); CP.SubY := RndInt(2); CP.MaxLumaW := RndRange(-8, 200);
            CP.MaxLumaH := RndRange(-8, 100); CP.Alpha := RndRange(-20, 20); CP.BitDepth := 8 + 2 * RndInt(3);
            Av1PredictChromaFromLuma(Plane, Luma, CP);
          end;
        2:
          begin
            BP.Plane := RndInt(3); BP.X := RndRange(-8, 80); BP.Y := RndRange(-8, 48);
            BP.W := RndRange(-4, 200); BP.H := RndRange(-4, 200);
            BP.MvRow := RndRange(-100000, 100000); BP.MvCol := RndRange(-100000, 100000);
            BP.SubX := RndInt(2); BP.SubY := RndInt(2);
            BP.MiColsPx := RndRange(0, 72); BP.MiRowsPx := RndRange(0, 40);
            BP.BitDepth := 8 + 2 * RndInt(3);
            Av1PredictIntraBC(Ctx, Plane, BP);
          end;
        3:
          begin
            R.TxSz := RndRange(-2, 20); R.TxType := RndRange(-3, 20); R.Lossless := RndInt(4) = 0;
            R.BitDepth := 8 + 2 * RndInt(3); R.DcQuant := RndRange(-5, 30000); R.AcQuant := RndRange(-5, 30000);
            R.QmLevel := RndRange(-3, 20); R.IsChroma := RndInt(2) = 0;
            for I := 0 to 1023 do
              if RndInt(8) = 0 then Quant[I] := Integer(Rnd) else Quant[I] := 0;
            Av1Reconstruct(Ctx, Plane, RndRange(-8, 80), RndRange(-8, 48), Quant, R);
          end;
      else
        begin
          for I := 0 to High(Map) do Map[I] := RndInt(256);
          for I := 0 to 7 do Pal[I] := RndInt(256);
          Av1PredictPalette(Plane, RndRange(-8, 80), RndRange(-8, 48), RndRange(-2, 20), Pal, Map,
            RndRange(-10, 4000), RndRange(-4, 70));
        end;
      end;
    except
      on E: Exception do
      begin
        Inc(Crashes);
        if Crashes < 5 then WriteLn('  robustness case ', It mod 5, ': ', E.ClassName, ' ', E.Message);
      end;
    end;
  end;
  Check(Crashes = 0, Format('robustness: %d exceptions', [Crashes]));
end;

(* ---------------- optional: libaom C inverse transform vectors ---------------- *)

(* File of records produced by a small C harness around libaom's
   av1_inv_txfm2d_add_*_c / av1_highbd_iwht4x4_16_add_c (not part of the
   build): int32 txSz, txType, bitDepth, lossless; int32 input[tw*th];
   uint16 pred[w*h]; uint16 out[w*h]. libaom's input is column-major:
   input[ j * th + i ] holds the spec's Dequant[ i ][ j ]. *)
procedure TestAomVectors(const FileName: string);
var
  F: File;
  Hdr: array[0..3] of Integer;
  Inp, Deq: TAv1Coeffs;
  Pred, Outp: array of Word;
  Res: TAv1Coeffs;
  D, RefRes: TRef2D;
  TxSz, TxType, BitDepth, W, H, TW, TH, I, J, XX, YY, V, N, Bad, NonConf, Got: Integer;
  Lossless, Ok: Boolean;
begin
  if not FileExists(FileName) then
  begin
    WriteLn('  libaom vectors: ', FileName, ' not found, skipped');
    Exit;
  end;
  AssignFile(F, FileName);
  Reset(F, 1);
  SetLength(Inp, 1024);
  SetLength(Deq, 1024);
  SetLength(Res, 4096);
  SetLength(Pred, 4096);
  SetLength(Outp, 4096);
  N := 0; Bad := 0; NonConf := 0;
  while not Eof(F) do
  begin
    BlockRead(F, Hdr, 16, Got);
    if Got < 16 then Break;
    TxSz := Hdr[0]; TxType := Hdr[1]; BitDepth := Hdr[2]; Lossless := Hdr[3] <> 0;
    W := 1 shl TxW2[TxSz]; H := 1 shl TxH2[TxSz];
    TW := Min(32, W); TH := Min(32, H);
    BlockRead(F, Inp[0], TW * TH * 4);
    BlockRead(F, Pred[0], W * H * 2);
    BlockRead(F, Outp[0], W * H * 2);
    for I := 0 to TH - 1 do
      for J := 0 to TW - 1 do
        Deq[I * TW + J] := Inp[J * TH + I];
    Av1InverseTransformBlock(Ctx, TxSz, TxType, Lossless, BitDepth, Deq, Res);
    Ok := True;
    for I := 0 to H - 1 do
      for J := 0 to W - 1 do
      begin
        XX := J; YY := I;
        if (not Lossless) and IsOneOf(TxType, [5, 7, 15, 6]) then XX := W - J - 1;
        if (not Lossless) and IsOneOf(TxType, [4, 8, 14, 6]) then YY := H - I - 1;
        V := Pred[YY * W + XX] + Res[I * W + J];
        if V < 0 then V := 0;
        if V > (1 shl BitDepth) - 1 then V := (1 shl BitDepth) - 1;
        if V <> Outp[YY * W + XX] then Ok := False;
      end;
    Inc(N);
    if not Ok then
    begin
      for I := 0 to 63 do for J := 0 to 63 do D[I][J] := 0;
      for I := 0 to TH - 1 do for J := 0 to TW - 1 do D[I][J] := Deq[I * TW + J];
      RViol := False;
      Ref2D(TxSz, TxType, Lossless, BitDepth, D, RefRes);
      if RViol then Inc(NonConf)
      else
      begin
        Inc(Bad);
        Check(False, Format('libaom vector %d txSz=%d type=%d bd=%d lossless=%d', [N, TxSz, TxType, BitDepth, Ord(Lossless)]));
      end;
    end
    else
      Check(True, '');
  end;
  CloseFile(F);
  WriteLn(Format('  libaom vectors: %d blocks, %d mismatches, %d differ only where the spec range rules are violated',
    [N, Bad, NonConf]));
end;

(* ---------------- benchmark ---------------- *)

procedure Bench;
var
  Deq, Res: TAv1Coeffs;
  Quant: TAv1Coeffs;
  Plane: TAv1Plane;
  R: TAv1ReconParams;
  P: TAv1IntraParams;
  T0: TDateTime;
  I, N, Samples, TxSz: Integer;
  Ms: Double;
begin
  SetLength(Deq, 32 * 32);
  SetLength(Res, 64 * 64);
  SetLength(Quant, 1024);
  Av1InitPlane(Plane, 256, 256);
  for TxSz := 0 to 4 do
  begin
    for I := 0 to 1023 do Quant[I] := 0;
    for I := 0 to 1023 do if RndInt(3) = 0 then Quant[I] := RndRange(-20, 20);
    R.TxSz := TxSz; R.TxType := 0; R.Lossless := False; R.BitDepth := 10;
    R.DcQuant := 100; R.AcQuant := 100; R.QmLevel := 15; R.IsChroma := False;
    N := 0; Samples := 0;
    T0 := Now;
    repeat
      for I := 0 to 99 do
        Av1Reconstruct(Ctx, Plane, 0, 0, Quant, R);
      Inc(N, 100);
      Inc(Samples, 100 * (1 shl (2 * TxW2[TxSz])));
      Ms := (Now - T0) * 86400000.0;
    until Ms > 300;
    WriteLn(Format('  bench reconstruct dense DCT %dx%d: %.1f Msamples/s', [4 shl TxSz, 4 shl TxSz, Samples / Ms / 1000]));
  end;
  FillChar(P, SizeOf(P), 0);
  P.BitDepth := 10; P.X := 64; P.Y := 64; P.MaxX := 255; P.MaxY := 255;
  P.HaveLeft := True; P.HaveAbove := True; P.HaveAboveRight := True;
  P.EnableIntraEdgeFilter := True; P.Log2W := 4; P.Log2H := 4;
  for I := 0 to 12 do
  begin
    P.Mode := I;
    if I in [5, 6] then P.AngleDelta := 2 else P.AngleDelta := 0;
    N := 0;
    T0 := Now;
    repeat
      Av1PredictIntra(Plane, P);
      Inc(N);
      Ms := (Now - T0) * 86400000.0;
    until Ms > 100;
    WriteLn(Format('  bench intra mode %d 16x16: %.1f Msamples/s', [I, N * 256.0 / Ms / 1000]));
  end;
end;

begin
  Av1ReconInit(Ctx);
  Fails := 0;
  Checks := 0;
  WriteLn('TestAv1Recon');
  TestQmDerivation;
  WriteLn('qm derivation done');
  TestFloatBasis;
  WriteLn('float basis done');
  TestTransforms;
  WriteLn('transforms done');
  TestWhtRoundTrip;
  WriteLn('wht done');
  TestReconstruct;
  WriteLn('reconstruct done');
  TestIntraHand;
  TestIntraRandom;
  WriteLn('intra done');
  TestCfl;
  WriteLn('cfl done');
  TestIntraBC;
  WriteLn('intrabc done');
  TestRobustness;
  WriteLn('robustness done');
  if ParamStr(1) = 'bench' then
    Bench;
  if ParamStr(1) = 'aomvec' then
    TestAomVectors(ParamStr(2));
  WriteLn(Format('%d checks, %d failures', [Checks, Fails]));
  if Fails > 0 then
    Halt(1);
end.
