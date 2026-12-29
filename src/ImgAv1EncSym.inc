(* ImgAv1EncSym.inc - part of ImgAv1Enc.pas.
   Symbol (range) encoder: the exact inverse of the symbol decoder of spec
   section 8.2 (init_symbol / read_symbol / read_bool / exit_symbol), with the
   same CDF adaptation, plus a plain MSB-first bit writer for headers. *)

function EncFloorLog2(X: Integer): Integer;
begin
  Result := -1;
  while X > 0 do
  begin
    Inc(Result);
    X := X shr 1;
  end;
end;

procedure Av1SymInit(var W: TAv1SymWriter);
begin
  W.Low := 0;
  W.Rng := $8000;
  W.Cnt := -9;
  W.Offs := 0;
  if Length(W.Pre) < 1024 then
    SetLength(W.Pre, 1024);
  W.DisableUpdate := False;
  W.CountOnly := False;
end;

(* od_ec_enc_normalize: flushes whole bytes (pre-carry) out of Low. *)
procedure SymNormalize(var W: TAv1SymWriter; Low: Int64; Rng: Integer);
var
  D, C, S: Integer;
  M: Int64;
begin
  C := W.Cnt;
  D := 15 - EncFloorLog2(Rng);
  S := C + D;
  if S >= 0 then
  begin
    if W.Offs + 2 > Length(W.Pre) then
      SetLength(W.Pre, Length(W.Pre) * 2 + 16);
    C := C + 16;
    M := (Int64(1) shl C) - 1;
    if S >= 8 then
    begin
      W.Pre[W.Offs] := Integer(Low shr C);
      Inc(W.Offs);
      Low := Low and M;
      C := C - 8;
      M := M shr 8;
    end;
    W.Pre[W.Offs] := Integer(Low shr C);
    Inc(W.Offs);
    S := C + D - 24;
    Low := Low and M;
  end;
  W.Low := Low shl D;
  W.Rng := Rng shl D;
  W.Cnt := S;
end;

(* Adaptation exactly as the spec's symbol decoding process. *)
procedure Av1CdfUpdate(Cdf: PAv1Cdf; N, S: Integer);
var
  Rate, I, Tmp, V: Integer;
begin
  V := Cdf^[N];
  Rate := 3 + Ord(V > 15) + Ord(V > 31);
  if N >= 4 then Inc(Rate, 2) else if N >= 2 then Inc(Rate, 1);
  Tmp := 0;
  for I := 0 to N - 2 do
  begin
    if I = S then
      Tmp := 32768;
    if Tmp < Cdf^[I] then
      Cdf^[I] := Cdf^[I] - ((Cdf^[I] - Tmp) shr Rate)
    else
      Cdf^[I] := Cdf^[I] + ((Tmp - Cdf^[I]) shr Rate);
  end;
  if V < 32 then
    Cdf^[N] := V + 1;
end;

(* Encodes symbol S (0..N-1) with the spec CDF array Cdf (N values, the last
   being 32768, then the counter). *)
procedure Av1SymEncode(var W: TAv1SymWriter; Cdf: PAv1Cdf; N, S: Integer);
var
  Fl, Fh, U, V, R: Integer;
  L: Int64;
begin
  if not W.CountOnly then
  begin
    L := W.Low;
    R := W.Rng;
    Fh := 32768 - Cdf^[S];
    V := (((R shr 8) * (Fh shr EC_PROB_SHIFT)) shr (7 - EC_PROB_SHIFT)) + EC_MIN_PROB * (N - 1 - S);
    if S > 0 then
    begin
      Fl := 32768 - Cdf^[S - 1];
      U := (((R shr 8) * (Fl shr EC_PROB_SHIFT)) shr (7 - EC_PROB_SHIFT)) + EC_MIN_PROB * (N - S);
      L := L + (R - U);
      R := U - V;
    end
    else
      R := R - V;
    SymNormalize(W, L, R);
  end;
  if not W.DisableUpdate then
    Av1CdfUpdate(Cdf, N, S);
end;

(* read_bool: cdf {16384, 32768, 0}, never adapted. *)
procedure Av1SymBool(var W: TAv1SymWriter; Bit: Integer);
var
  U, R: Integer;
  L: Int64;
begin
  if W.CountOnly then
    Exit;
  L := W.Low;
  R := W.Rng;
  (* both symbols have f = 16384; symbol 0 is the upper part of the range *)
  U := (((R shr 8) * (16384 shr EC_PROB_SHIFT)) shr (7 - EC_PROB_SHIFT)) + EC_MIN_PROB;
  if Bit <> 0 then
  begin
    L := L + (R - U);
    R := U;
  end
  else
    R := R - U;
  SymNormalize(W, L, R);
end;

procedure Av1SymLiteral(var W: TAv1SymWriter; NBits, Value: Integer);
var
  I: Integer;
begin
  for I := NBits - 1 downto 0 do
    Av1SymBool(W, (Value shr I) and 1);
end;

(* od_ec_enc_done + carry propagation. The output ends with the padding that
   exit_symbol expects (a 1 bit at trailingBitPosition, then zeros). *)
function Av1SymFinish(var W: TAv1SymWriter): TBytes;
var
  L, M, E, N: Int64;
  C, S, I, Carry: Integer;
begin
  L := W.Low;
  C := W.Cnt;
  S := 10;
  M := $3FFF;
  E := ((L + M) and not M) or (M + 1);
  S := S + C;
  if S > 0 then
  begin
    if W.Offs + ((S + 7) shr 3) + 2 > Length(W.Pre) then
      SetLength(W.Pre, W.Offs + ((S + 7) shr 3) + 16);
    N := (Int64(1) shl (C + 16)) - 1;
    repeat
      W.Pre[W.Offs] := Integer(E shr (C + 16));
      Inc(W.Offs);
      E := E and N;
      S := S - 8;
      C := C - 8;
      N := N shr 8;
    until S <= 0;
  end;
  SetLength(Result, W.Offs);
  Carry := 0;
  for I := W.Offs - 1 downto 0 do
  begin
    Carry := W.Pre[I] + Carry;
    Result[I] := Byte(Carry and 255);
    Carry := Carry shr 8;
  end;
end;

(* ---- bit writer (f(n), leb128, su, ns) ---- *)

procedure BwInit(var B: TAv1BitWriter);
begin
  SetLength(B.Buf, 64);
  B.BitPos := 0;
end;

procedure BwPut(var B: TAv1BitWriter; NBits: Integer; Value: Cardinal);
var
  I, ByteIdx: Integer;
begin
  for I := NBits - 1 downto 0 do
  begin
    ByteIdx := B.BitPos shr 3;
    if ByteIdx >= Length(B.Buf) then
      SetLength(B.Buf, Length(B.Buf) * 2 + 16);
    if (B.BitPos and 7) = 0 then
      B.Buf[ByteIdx] := 0;
    if ((Value shr I) and 1) <> 0 then
      B.Buf[ByteIdx] := B.Buf[ByteIdx] or (Byte($80) shr (B.BitPos and 7));
    Inc(B.BitPos);
  end;
end;

procedure BwBool(var B: TAv1BitWriter; V: Boolean);
begin
  BwPut(B, 1, Ord(V));
end;

(* su(1+n) *)
procedure BwSu(var B: TAv1BitWriter; NBits: Integer; Value: Integer);
begin
  if Value < 0 then
    Value := Value + (1 shl NBits);
  BwPut(B, NBits, Cardinal(Value));
end;

procedure BwByteAlign(var B: TAv1BitWriter);
begin
  while (B.BitPos and 7) <> 0 do
    BwPut(B, 1, 0);
end;

procedure BwTrailingBits(var B: TAv1BitWriter);
begin
  BwPut(B, 1, 1);
  BwByteAlign(B);
end;

function BwBytes(var B: TAv1BitWriter): TBytes;
var
  N: Integer;
begin
  N := (B.BitPos + 7) shr 3;
  SetLength(Result, N);
  if N > 0 then
    Move(B.Buf[0], Result[0], N);
end;

procedure AppendBytes(var Dst: TBytes; const Src: TBytes);
var
  N: Integer;
begin
  N := Length(Dst);
  SetLength(Dst, N + Length(Src));
  if Length(Src) > 0 then
    Move(Src[0], Dst[N], Length(Src));
end;

function Leb128(Value: Int64): TBytes;
var
  N: Integer;
  B: Byte;
begin
  SetLength(Result, 0);
  N := 0;
  repeat
    B := Value and $7F;
    Value := Value shr 7;
    if Value <> 0 then
      B := B or $80;
    SetLength(Result, N + 1);
    Result[N] := B;
    Inc(N);
  until Value = 0;
end;

(* OBU with obu_has_size_field = 1, no extension. *)
function MakeObu(ObuType: Integer; const Payload: TBytes): TBytes;
begin
  SetLength(Result, 1);
  Result[0] := Byte((ObuType shl 3) or 2);
  AppendBytes(Result, Leb128(Length(Payload)));
  AppendBytes(Result, Payload);
end;
