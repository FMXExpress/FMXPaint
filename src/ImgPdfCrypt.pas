unit ImgPdfCrypt;

(*
  FMXPaint - the small set of cryptographic primitives the PDF standard
  security handler needs, in pure Pascal: MD5 (RFC 1321), RC4, AES-128/256
  (FIPS 197) in CBC mode, SHA-256 and SHA-384/512 (FIPS 180-4).

  Used only to open PDFs that are encrypted with an empty user password
  (the common "may not be edited / printed" restriction). Not hardened
  against side channels; not meant for anything secret.

  Compiles with Free Pascal ({$MODE DELPHI}) and Delphi 11+.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$Q-}{$R-}

interface

uses
  SysUtils;

function MD5Bytes(const Data: TBytes): TBytes;
function SHA256Bytes(const Data: TBytes): TBytes;
function SHA384Bytes(const Data: TBytes): TBytes;
function SHA512Bytes(const Data: TBytes): TBytes;
function RC4Crypt(const Key, Data: TBytes): TBytes;
(* Data starts with the 16-byte IV; padding is removed when Unpad *)
function AesCbcDecrypt(const Key, Data: TBytes; Unpad: Boolean): TBytes;
(* CBC decrypt with an explicit IV (no IV prefix in Data), no padding removal *)
function AesCbcDecryptIV(const Key, IV, Data: TBytes): TBytes;
(* CBC encrypt, no padding (Data length must be a multiple of 16) *)
function AesCbcEncryptNoPad(const Key, IV, Data: TBytes): TBytes;
function ConcatBytes(const A, B: TBytes): TBytes;
function CopyBytes(const A: TBytes; Ofs, Count: Integer): TBytes;

implementation

function ConcatBytes(const A, B: TBytes): TBytes;
begin
  Result := nil;
  SetLength(Result, Length(A) + Length(B));
  if Length(A) > 0 then Move(A[0], Result[0], Length(A));
  if Length(B) > 0 then Move(B[0], Result[Length(A)], Length(B));
end;

function CopyBytes(const A: TBytes; Ofs, Count: Integer): TBytes;
begin
  Result := nil;
  if Ofs < 0 then Ofs := 0;
  if Ofs > Length(A) then Ofs := Length(A);
  if Count > Length(A) - Ofs then Count := Length(A) - Ofs;
  if Count < 0 then Count := 0;
  SetLength(Result, Count);
  if Count > 0 then Move(A[Ofs], Result[0], Count);
end;

(* ---------------------------------------------------------------- MD5 *)

function ROL32(X: Cardinal; N: Integer): Cardinal; inline;
begin
  Result := (X shl N) or (X shr (32 - N));
end;

function ROR32(X: Cardinal; N: Integer): Cardinal; inline;
begin
  Result := (X shr N) or (X shl (32 - N));
end;

function ROR64(X: UInt64; N: Integer): UInt64; inline;
begin
  Result := (X shr N) or (X shl (64 - N));
end;

const
  MD5S: array[0..63] of Byte = (
    7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
    5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
    4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
    6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21);

var
  MD5K: array[0..63] of Cardinal;
  MD5Ready: Boolean = False;

function MD5Bytes(const Data: TBytes): TBytes;
var
  Msg: TBytes;
  N, I, J, G: Integer;
  A0, B0, C0, D0, A, B, C, D, F, T: Cardinal;
  M: array[0..15] of Cardinal;
  BitLen: UInt64;
begin
  if not MD5Ready then
  begin
    for I := 0 to 63 do
      MD5K[I] := Cardinal(Trunc(Abs(Sin(I + 1.0)) * 4294967296.0));
    MD5Ready := True;
  end;
  N := Length(Data);
  SetLength(Msg, ((N + 8) div 64 + 1) * 64);
  FillChar(Msg[0], Length(Msg), 0);
  if N > 0 then Move(Data[0], Msg[0], N);
  Msg[N] := $80;
  BitLen := UInt64(N) * 8;
  for I := 0 to 7 do Msg[Length(Msg) - 8 + I] := Byte(BitLen shr (8 * I));
  A0 := $67452301; B0 := $EFCDAB89; C0 := $98BADCFE; D0 := $10325476;
  J := 0;
  while J < Length(Msg) do
  begin
    for I := 0 to 15 do
      M[I] := Cardinal(Msg[J + I * 4]) or (Cardinal(Msg[J + I * 4 + 1]) shl 8) or
        (Cardinal(Msg[J + I * 4 + 2]) shl 16) or (Cardinal(Msg[J + I * 4 + 3]) shl 24);
    A := A0; B := B0; C := C0; D := D0;
    for I := 0 to 63 do
    begin
      if I < 16 then
      begin
        F := (B and C) or ((not B) and D); G := I;
      end
      else if I < 32 then
      begin
        F := (D and B) or ((not D) and C); G := (5 * I + 1) and 15;
      end
      else if I < 48 then
      begin
        F := B xor C xor D; G := (3 * I + 5) and 15;
      end
      else
      begin
        F := C xor (B or (not D)); G := (7 * I) and 15;
      end;
      T := D;
      D := C;
      C := B;
      B := B + ROL32(A + F + MD5K[I] + M[G], MD5S[I]);
      A := T;
    end;
    A0 := A0 + A; B0 := B0 + B; C0 := C0 + C; D0 := D0 + D;
    Inc(J, 64);
  end;
  SetLength(Result, 16);
  for I := 0 to 3 do
  begin
    Result[I] := Byte(A0 shr (8 * I));
    Result[4 + I] := Byte(B0 shr (8 * I));
    Result[8 + I] := Byte(C0 shr (8 * I));
    Result[12 + I] := Byte(D0 shr (8 * I));
  end;
end;

(* ---------------------------------------------------------------- SHA-2 *)

const
  K256: array[0..63] of Cardinal = (
    $428a2f98, $71374491, $b5c0fbcf, $e9b5dba5, $3956c25b, $59f111f1, $923f82a4, $ab1c5ed5,
    $d807aa98, $12835b01, $243185be, $550c7dc3, $72be5d74, $80deb1fe, $9bdc06a7, $c19bf174,
    $e49b69c1, $efbe4786, $0fc19dc6, $240ca1cc, $2de92c6f, $4a7484aa, $5cb0a9dc, $76f988da,
    $983e5152, $a831c66d, $b00327c8, $bf597fc7, $c6e00bf3, $d5a79147, $06ca6351, $14292967,
    $27b70a85, $2e1b2138, $4d2c6dfc, $53380d13, $650a7354, $766a0abb, $81c2c92e, $92722c85,
    $a2bfe8a1, $a81a664b, $c24b8b70, $c76c51a3, $d192e819, $d6990624, $f40e3585, $106aa070,
    $19a4c116, $1e376c08, $2748774c, $34b0bcb5, $391c0cb3, $4ed8aa4a, $5b9cca4f, $682e6ff3,
    $748f82ee, $78a5636f, $84c87814, $8cc70208, $90befffa, $a4506ceb, $bef9a3f7, $c67178f2);

function SHA256Bytes(const Data: TBytes): TBytes;
var
  Msg: TBytes;
  N, I, J: Integer;
  H: array[0..7] of Cardinal;
  W: array[0..63] of Cardinal;
  A, B, C, D, E, F, G, HH, S0, S1, T1, T2, Ch, Maj: Cardinal;
  BitLen: UInt64;
begin
  N := Length(Data);
  SetLength(Msg, ((N + 8) div 64 + 1) * 64);
  FillChar(Msg[0], Length(Msg), 0);
  if N > 0 then Move(Data[0], Msg[0], N);
  Msg[N] := $80;
  BitLen := UInt64(N) * 8;
  for I := 0 to 7 do Msg[Length(Msg) - 1 - I] := Byte(BitLen shr (8 * I));
  H[0] := $6a09e667; H[1] := $bb67ae85; H[2] := $3c6ef372; H[3] := $a54ff53a;
  H[4] := $510e527f; H[5] := $9b05688c; H[6] := $1f83d9ab; H[7] := $5be0cd19;
  J := 0;
  while J < Length(Msg) do
  begin
    for I := 0 to 15 do
      W[I] := (Cardinal(Msg[J + I * 4]) shl 24) or (Cardinal(Msg[J + I * 4 + 1]) shl 16) or
        (Cardinal(Msg[J + I * 4 + 2]) shl 8) or Cardinal(Msg[J + I * 4 + 3]);
    for I := 16 to 63 do
    begin
      S0 := ROR32(W[I - 15], 7) xor ROR32(W[I - 15], 18) xor (W[I - 15] shr 3);
      S1 := ROR32(W[I - 2], 17) xor ROR32(W[I - 2], 19) xor (W[I - 2] shr 10);
      W[I] := W[I - 16] + S0 + W[I - 7] + S1;
    end;
    A := H[0]; B := H[1]; C := H[2]; D := H[3]; E := H[4]; F := H[5]; G := H[6]; HH := H[7];
    for I := 0 to 63 do
    begin
      S1 := ROR32(E, 6) xor ROR32(E, 11) xor ROR32(E, 25);
      Ch := (E and F) xor ((not E) and G);
      T1 := HH + S1 + Ch + K256[I] + W[I];
      S0 := ROR32(A, 2) xor ROR32(A, 13) xor ROR32(A, 22);
      Maj := (A and B) xor (A and C) xor (B and C);
      T2 := S0 + Maj;
      HH := G; G := F; F := E; E := D + T1; D := C; C := B; B := A; A := T1 + T2;
    end;
    H[0] := H[0] + A; H[1] := H[1] + B; H[2] := H[2] + C; H[3] := H[3] + D;
    H[4] := H[4] + E; H[5] := H[5] + F; H[6] := H[6] + G; H[7] := H[7] + HH;
    Inc(J, 64);
  end;
  SetLength(Result, 32);
  for I := 0 to 7 do
  begin
    Result[I * 4] := Byte(H[I] shr 24);
    Result[I * 4 + 1] := Byte(H[I] shr 16);
    Result[I * 4 + 2] := Byte(H[I] shr 8);
    Result[I * 4 + 3] := Byte(H[I]);
  end;
end;

const
  K512: array[0..79] of UInt64 = (
    UInt64($428a2f98d728ae22), UInt64($7137449123ef65cd), UInt64($b5c0fbcfec4d3b2f), UInt64($e9b5dba58189dbbc),
    UInt64($3956c25bf348b538), UInt64($59f111f1b605d019), UInt64($923f82a4af194f9b), UInt64($ab1c5ed5da6d8118),
    UInt64($d807aa98a3030242), UInt64($12835b0145706fbe), UInt64($243185be4ee4b28c), UInt64($550c7dc3d5ffb4e2),
    UInt64($72be5d74f27b896f), UInt64($80deb1fe3b1696b1), UInt64($9bdc06a725c71235), UInt64($c19bf174cf692694),
    UInt64($e49b69c19ef14ad2), UInt64($efbe4786384f25e3), UInt64($0fc19dc68b8cd5b5), UInt64($240ca1cc77ac9c65),
    UInt64($2de92c6f592b0275), UInt64($4a7484aa6ea6e483), UInt64($5cb0a9dcbd41fbd4), UInt64($76f988da831153b5),
    UInt64($983e5152ee66dfab), UInt64($a831c66d2db43210), UInt64($b00327c898fb213f), UInt64($bf597fc7beef0ee4),
    UInt64($c6e00bf33da88fc2), UInt64($d5a79147930aa725), UInt64($06ca6351e003826f), UInt64($142929670a0e6e70),
    UInt64($27b70a8546d22ffc), UInt64($2e1b21385c26c926), UInt64($4d2c6dfc5ac42aed), UInt64($53380d139d95b3df),
    UInt64($650a73548baf63de), UInt64($766a0abb3c77b2a8), UInt64($81c2c92e47edaee6), UInt64($92722c851482353b),
    UInt64($a2bfe8a14cf10364), UInt64($a81a664bbc423001), UInt64($c24b8b70d0f89791), UInt64($c76c51a30654be30),
    UInt64($d192e819d6ef5218), UInt64($d69906245565a910), UInt64($f40e35855771202a), UInt64($106aa07032bbd1b8),
    UInt64($19a4c116b8d2d0c8), UInt64($1e376c085141ab53), UInt64($2748774cdf8eeb99), UInt64($34b0bcb5e19b48a8),
    UInt64($391c0cb3c5c95a63), UInt64($4ed8aa4ae3418acb), UInt64($5b9cca4f7763e373), UInt64($682e6ff3d6b2b8a3),
    UInt64($748f82ee5defb2fc), UInt64($78a5636f43172f60), UInt64($84c87814a1f0ab72), UInt64($8cc702081a6439ec),
    UInt64($90befffa23631e28), UInt64($a4506cebde82bde9), UInt64($bef9a3f7b2c67915), UInt64($c67178f2e372532b),
    UInt64($ca273eceea26619c), UInt64($d186b8c721c0c207), UInt64($eada7dd6cde0eb1e), UInt64($f57d4f7fee6ed178),
    UInt64($06f067aa72176fba), UInt64($0a637dc5a2c898a6), UInt64($113f9804bef90dae), UInt64($1b710b35131c471b),
    UInt64($28db77f523047d84), UInt64($32caab7b40c72493), UInt64($3c9ebe0a15c9bebc), UInt64($431d67c49c100d4c),
    UInt64($4cc5d4becb3e42b6), UInt64($597f299cfc657e2a), UInt64($5fcb6fab3ad6faec), UInt64($6c44198c4a475817));

function SHA512Core(const Data: TBytes; Is384: Boolean): TBytes;
var
  Msg: TBytes;
  N, I, J, OutLen: Integer;
  H: array[0..7] of UInt64;
  W: array[0..79] of UInt64;
  A, B, C, D, E, F, G, HH, S0, S1, T1, T2: UInt64;
  BitLen: UInt64;
begin
  N := Length(Data);
  SetLength(Msg, ((N + 16) div 128 + 1) * 128);
  FillChar(Msg[0], Length(Msg), 0);
  if N > 0 then Move(Data[0], Msg[0], N);
  Msg[N] := $80;
  BitLen := UInt64(N) * 8;
  for I := 0 to 7 do Msg[Length(Msg) - 1 - I] := Byte(BitLen shr (8 * I));
  if Is384 then
  begin
    H[0] := UInt64($cbbb9d5dc1059ed8); H[1] := UInt64($629a292a367cd507);
    H[2] := UInt64($9159015a3070dd17); H[3] := UInt64($152fecd8f70e5939);
    H[4] := UInt64($67332667ffc00b31); H[5] := UInt64($8eb44a8768581511);
    H[6] := UInt64($db0c2e0d64f98fa7); H[7] := UInt64($47b5481dbefa4fa4);
    OutLen := 48;
  end
  else
  begin
    H[0] := UInt64($6a09e667f3bcc908); H[1] := UInt64($bb67ae8584caa73b);
    H[2] := UInt64($3c6ef372fe94f82b); H[3] := UInt64($a54ff53a5f1d36f1);
    H[4] := UInt64($510e527fade682d1); H[5] := UInt64($9b05688c2b3e6c1f);
    H[6] := UInt64($1f83d9abfb41bd6b); H[7] := UInt64($5be0cd19137e2179);
    OutLen := 64;
  end;
  J := 0;
  while J < Length(Msg) do
  begin
    for I := 0 to 15 do
    begin
      W[I] := 0;
      for N := 0 to 7 do W[I] := (W[I] shl 8) or Msg[J + I * 8 + N];
    end;
    for I := 16 to 79 do
    begin
      S0 := ROR64(W[I - 15], 1) xor ROR64(W[I - 15], 8) xor (W[I - 15] shr 7);
      S1 := ROR64(W[I - 2], 19) xor ROR64(W[I - 2], 61) xor (W[I - 2] shr 6);
      W[I] := W[I - 16] + S0 + W[I - 7] + S1;
    end;
    A := H[0]; B := H[1]; C := H[2]; D := H[3]; E := H[4]; F := H[5]; G := H[6]; HH := H[7];
    for I := 0 to 79 do
    begin
      S1 := ROR64(E, 14) xor ROR64(E, 18) xor ROR64(E, 41);
      T1 := HH + S1 + ((E and F) xor ((not E) and G)) + K512[I] + W[I];
      S0 := ROR64(A, 28) xor ROR64(A, 34) xor ROR64(A, 39);
      T2 := S0 + ((A and B) xor (A and C) xor (B and C));
      HH := G; G := F; F := E; E := D + T1; D := C; C := B; B := A; A := T1 + T2;
    end;
    H[0] := H[0] + A; H[1] := H[1] + B; H[2] := H[2] + C; H[3] := H[3] + D;
    H[4] := H[4] + E; H[5] := H[5] + F; H[6] := H[6] + G; H[7] := H[7] + HH;
    Inc(J, 128);
  end;
  SetLength(Result, OutLen);
  for I := 0 to OutLen - 1 do
    Result[I] := Byte(H[I div 8] shr (8 * (7 - (I mod 8))));
end;

function SHA384Bytes(const Data: TBytes): TBytes;
begin
  Result := SHA512Core(Data, True);
end;

function SHA512Bytes(const Data: TBytes): TBytes;
begin
  Result := SHA512Core(Data, False);
end;

(* ---------------------------------------------------------------- RC4 *)

function RC4Crypt(const Key, Data: TBytes): TBytes;
var
  S: array[0..255] of Byte;
  I, J, K: Integer;
  T: Byte;
begin
  Result := nil;
  SetLength(Result, Length(Data));
  if Length(Key) = 0 then
  begin
    if Length(Data) > 0 then Move(Data[0], Result[0], Length(Data));
    Exit;
  end;
  for I := 0 to 255 do S[I] := I;
  J := 0;
  for I := 0 to 255 do
  begin
    J := (J + S[I] + Key[I mod Length(Key)]) and 255;
    T := S[I]; S[I] := S[J]; S[J] := T;
  end;
  I := 0; J := 0;
  for K := 0 to Length(Data) - 1 do
  begin
    I := (I + 1) and 255;
    J := (J + S[I]) and 255;
    T := S[I]; S[I] := S[J]; S[J] := T;
    Result[K] := Data[K] xor S[(S[I] + S[J]) and 255];
  end;
end;

(* ---------------------------------------------------------------- AES *)

type
  TAesCtx = record
    Nr: Integer;
    RK: array[0..59] of Cardinal;
  end;
  TAesBlock = array[0..15] of Byte;

var
  SBox, InvSBox: array[0..255] of Byte;
  AesReady: Boolean = False;

function XTime(B: Byte): Byte; inline;
begin
  if B and $80 <> 0 then Result := Byte((B shl 1) xor $1B) else Result := Byte(B shl 1);
end;

function GMul(A, B: Byte): Byte;
var
  R: Byte;
begin
  R := 0;
  while B <> 0 do
  begin
    if B and 1 <> 0 then R := R xor A;
    A := XTime(A);
    B := B shr 1;
  end;
  Result := R;
end;

procedure InitAes;
var
  I, X: Integer;
  P, Q: Byte;
  Inv: array[0..255] of Byte;
begin
  if AesReady then Exit;
  (* multiplicative inverses by brute force (256x256, once) *)
  Inv[0] := 0;
  for I := 1 to 255 do
    for X := 1 to 255 do
      if GMul(I, X) = 1 then
      begin
        Inv[I] := X;
        Break;
      end;
  for I := 0 to 255 do
  begin
    P := Inv[I];
    Q := P xor ((P shl 1) or (P shr 7)) xor ((P shl 2) or (P shr 6)) xor
      ((P shl 3) or (P shr 5)) xor ((P shl 4) or (P shr 4)) xor $63;
    SBox[I] := Q;
    InvSBox[Q] := I;
  end;
  AesReady := True;
end;

procedure AesSetKey(var C: TAesCtx; const Key: TBytes);
var
  Nk, I: Integer;
  T: Cardinal;
  Rcon: Byte;
begin
  InitAes;
  Nk := Length(Key) div 4;
  if (Nk <> 4) and (Nk <> 6) and (Nk <> 8) then
    raise Exception.Create('AES: bad key length');
  C.Nr := Nk + 6;
  for I := 0 to Nk - 1 do
    C.RK[I] := (Cardinal(Key[4 * I]) shl 24) or (Cardinal(Key[4 * I + 1]) shl 16) or
      (Cardinal(Key[4 * I + 2]) shl 8) or Cardinal(Key[4 * I + 3]);
  Rcon := 1;
  for I := Nk to 4 * (C.Nr + 1) - 1 do
  begin
    T := C.RK[I - 1];
    if I mod Nk = 0 then
    begin
      T := (T shl 8) or (T shr 24);
      T := (Cardinal(SBox[T shr 24]) shl 24) or (Cardinal(SBox[(T shr 16) and $FF]) shl 16) or
        (Cardinal(SBox[(T shr 8) and $FF]) shl 8) or Cardinal(SBox[T and $FF]);
      T := T xor (Cardinal(Rcon) shl 24);
      Rcon := XTime(Rcon);
    end
    else if (Nk > 6) and (I mod Nk = 4) then
      T := (Cardinal(SBox[T shr 24]) shl 24) or (Cardinal(SBox[(T shr 16) and $FF]) shl 16) or
        (Cardinal(SBox[(T shr 8) and $FF]) shl 8) or Cardinal(SBox[T and $FF]);
    C.RK[I] := C.RK[I - Nk] xor T;
  end;
end;

procedure AddRoundKey(var S: TAesBlock; const C: TAesCtx; Round: Integer);
var
  I: Integer;
  K: Cardinal;
begin
  for I := 0 to 3 do
  begin
    K := C.RK[Round * 4 + I];
    S[I * 4] := S[I * 4] xor Byte(K shr 24);
    S[I * 4 + 1] := S[I * 4 + 1] xor Byte(K shr 16);
    S[I * 4 + 2] := S[I * 4 + 2] xor Byte(K shr 8);
    S[I * 4 + 3] := S[I * 4 + 3] xor Byte(K);
  end;
end;

(* state layout: S[col * 4 + row] *)
procedure AesEncryptBlock(const C: TAesCtx; var S: TAesBlock);
var
  R, I, Col: Integer;
  T: TAesBlock;
  A0, A1, A2, A3: Byte;
begin
  AddRoundKey(S, C, 0);
  for R := 1 to C.Nr do
  begin
    for I := 0 to 15 do S[I] := SBox[S[I]];
    (* shift rows *)
    for Col := 0 to 3 do
      for I := 0 to 3 do
        T[Col * 4 + I] := S[((Col + I) and 3) * 4 + I];
    S := T;
    if R <> C.Nr then
      for Col := 0 to 3 do
      begin
        A0 := S[Col * 4]; A1 := S[Col * 4 + 1]; A2 := S[Col * 4 + 2]; A3 := S[Col * 4 + 3];
        S[Col * 4] := XTime(A0) xor (XTime(A1) xor A1) xor A2 xor A3;
        S[Col * 4 + 1] := A0 xor XTime(A1) xor (XTime(A2) xor A2) xor A3;
        S[Col * 4 + 2] := A0 xor A1 xor XTime(A2) xor (XTime(A3) xor A3);
        S[Col * 4 + 3] := (XTime(A0) xor A0) xor A1 xor A2 xor XTime(A3);
      end;
    AddRoundKey(S, C, R);
  end;
end;

procedure AesDecryptBlock(const C: TAesCtx; var S: TAesBlock);
var
  R, I, Col: Integer;
  T: TAesBlock;
  A0, A1, A2, A3: Byte;
begin
  AddRoundKey(S, C, C.Nr);
  for R := C.Nr - 1 downto 0 do
  begin
    (* inverse shift rows *)
    for Col := 0 to 3 do
      for I := 0 to 3 do
        T[((Col + I) and 3) * 4 + I] := S[Col * 4 + I];
    S := T;
    for I := 0 to 15 do S[I] := InvSBox[S[I]];
    AddRoundKey(S, C, R);
    if R <> 0 then
      for Col := 0 to 3 do
      begin
        A0 := S[Col * 4]; A1 := S[Col * 4 + 1]; A2 := S[Col * 4 + 2]; A3 := S[Col * 4 + 3];
        S[Col * 4] := GMul(A0, 14) xor GMul(A1, 11) xor GMul(A2, 13) xor GMul(A3, 9);
        S[Col * 4 + 1] := GMul(A0, 9) xor GMul(A1, 14) xor GMul(A2, 11) xor GMul(A3, 13);
        S[Col * 4 + 2] := GMul(A0, 13) xor GMul(A1, 9) xor GMul(A2, 14) xor GMul(A3, 11);
        S[Col * 4 + 3] := GMul(A0, 11) xor GMul(A1, 13) xor GMul(A2, 9) xor GMul(A3, 14);
      end;
  end;
end;

function AesCbcDecryptIV(const Key, IV, Data: TBytes): TBytes;
var
  C: TAesCtx;
  Prev, Blk, Cur: TAesBlock;
  I, J, N: Integer;
begin
  Result := nil;
  AesSetKey(C, Key);
  N := Length(Data) div 16;
  SetLength(Result, N * 16);
  for J := 0 to 15 do
    if J < Length(IV) then Prev[J] := IV[J] else Prev[J] := 0;
  for I := 0 to N - 1 do
  begin
    Move(Data[I * 16], Cur[0], 16);
    Blk := Cur;
    AesDecryptBlock(C, Blk);
    for J := 0 to 15 do Result[I * 16 + J] := Blk[J] xor Prev[J];
    Prev := Cur;
  end;
end;

function AesCbcDecrypt(const Key, Data: TBytes; Unpad: Boolean): TBytes;
var
  P: Integer;
begin
  if Length(Data) < 16 then
  begin
    Result := nil;
    Exit;
  end;
  Result := AesCbcDecryptIV(Key, CopyBytes(Data, 0, 16), CopyBytes(Data, 16, Length(Data) - 16));
  if Unpad and (Length(Result) > 0) then
  begin
    P := Result[Length(Result) - 1];
    if (P >= 1) and (P <= 16) and (P <= Length(Result)) then
      SetLength(Result, Length(Result) - P);
  end;
end;

function AesCbcEncryptNoPad(const Key, IV, Data: TBytes): TBytes;
var
  C: TAesCtx;
  Prev, Blk: TAesBlock;
  I, J, N: Integer;
begin
  Result := nil;
  AesSetKey(C, Key);
  N := Length(Data) div 16;
  SetLength(Result, N * 16);
  for J := 0 to 15 do
    if J < Length(IV) then Prev[J] := IV[J] else Prev[J] := 0;
  for I := 0 to N - 1 do
  begin
    for J := 0 to 15 do Blk[J] := Data[I * 16 + J] xor Prev[J];
    AesEncryptBlock(C, Blk);
    Move(Blk[0], Result[I * 16], 16);
    Prev := Blk;
  end;
end;

end.
