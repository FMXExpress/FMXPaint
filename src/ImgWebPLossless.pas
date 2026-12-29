unit ImgWebPLossless;

(*
  FMXPaint - WebP lossless (VP8L) bitstream codec.

  Written from the public "WebP Lossless Bitstream" specification
  (RFC 9649, section 3). Pure Object Pascal, no external libraries.

  Decoder: all four transforms (predictor, cross-colour, subtract-green,
  colour indexing with pixel bundling), colour cache, meta prefix codes
  (entropy image), LZ77 backward references with the 120-entry distance
  map, simple and normal code length codes.

  Encoder: colour indexing when the image has 256 colours or fewer,
  otherwise subtract-green + predictor transform (mode chosen per tile),
  LZ77 with hash chains, colour cache (size picked by an entropy
  estimate), length-limited Huffman codes.

  Pixels are handled as ARGB packed into a Cardinal:
    (A shl 24) or (R shl 16) or (G shl 8) or B
  Every read is bounds-checked; corrupt data raises EImgFormat.

  Compiles with Free Pascal ({$MODE DELPHI}) and Delphi 11+.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}

interface

uses
  SysUtils, Classes, Math, ImgGif;

type
  TWebPArgbArray = array of Cardinal;

const
  VP8LMaxDim = 16384;

(* Reads the 5-byte VP8L header. Returns False if it is not a VP8L stream. *)
function VP8LGetInfo(const Data: TBytes; Ofs, Len: Integer; out W, H: Integer;
  out HasAlpha: Boolean): Boolean;
(* Decodes a VP8L chunk payload (starting with the $2F signature byte). *)
procedure VP8LDecode(const Data: TBytes; Ofs, Len: Integer; out W, H: Integer;
  out Argb: TWebPArgbArray);
(* Decodes a header-less image-stream of known size (used by ALPH chunks). *)
procedure VP8LDecodeStream(const Data: TBytes; Ofs, Len, W, H: Integer;
  out Argb: TWebPArgbArray);

(* Encodes ARGB pixels as a VP8L chunk payload (with header). *)
function VP8LEncode(const Argb: TWebPArgbArray; W, H: Integer): TBytes;
(* Encodes a header-less image-stream (for ALPH: put alpha in green). *)
function VP8LEncodeStream(const Argb: TWebPArgbArray; W, H: Integer): TBytes;

implementation

type
  TIntArray = array of Integer;

procedure Fail(const Msg: string);
begin
  raise EImgFormat.Create('WebP: ' + Msg);
end;

function DivRoundUp(N, D: Integer): Integer; inline;
begin
  Result := (N + D - 1) div D;
end;

(* arithmetic shift right that also works for negative values *)
function Asr(V, N: Integer): Integer; inline;
begin
  if V >= 0 then Result := V shr N
  else Result := not ((not V) shr N);
end;

const
  (* (xi, yi) pairs of the distance map, RFC 9649 figure 20 *)
  DistMap: array[0..239] of ShortInt = (
    0, 1, 1, 0, 1, 1, -1, 1, 0, 2, 2, 0, 1, 2,
    -1, 2, 2, 1, -2, 1, 2, 2, -2, 2, 0, 3, 3, 0,
    1, 3, -1, 3, 3, 1, -3, 1, 2, 3, -2, 3, 3, 2,
    -3, 2, 0, 4, 4, 0, 1, 4, -1, 4, 4, 1, -4, 1,
    3, 3, -3, 3, 2, 4, -2, 4, 4, 2, -4, 2, 0, 5,
    3, 4, -3, 4, 4, 3, -4, 3, 5, 0, 1, 5, -1, 5,
    5, 1, -5, 1, 2, 5, -2, 5, 5, 2, -5, 2, 4, 4,
    -4, 4, 3, 5, -3, 5, 5, 3, -5, 3, 0, 6, 6, 0,
    1, 6, -1, 6, 6, 1, -6, 1, 2, 6, -2, 6, 6, 2,
    -6, 2, 4, 5, -4, 5, 5, 4, -5, 4, 3, 6, -3, 6,
    6, 3, -6, 3, 0, 7, 7, 0, 1, 7, -1, 7, 5, 5,
    -5, 5, 7, 1, -7, 1, 4, 6, -4, 6, 6, 4, -6, 4,
    2, 7, -2, 7, 7, 2, -7, 2, 3, 7, -3, 7, 7, 3,
    -7, 3, 5, 6, -5, 6, 6, 5, -6, 5, 8, 0, 4, 7,
    -4, 7, 7, 4, -7, 4, 8, 1, 8, 2, 6, 6, -6, 6,
    8, 3, 5, 7, -5, 7, 7, 5, -7, 5, 8, 4, 6, 7,
    -6, 7, 7, 6, -7, 6, 8, 5, 7, 7, -7, 7, 8, 6,
    8, 7);

  CodeLengthOrder: array[0..18] of Byte =
    (17, 18, 0, 1, 2, 3, 4, 5, 16, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15);

  NumLengthCodes = 24;
  NumDistCodes = 40;
  MaxCacheBits = 11;
  HashMul = $1E35A7BD;

(* ====================================================================== *)
(* pixel helpers                                                          *)
(* ====================================================================== *)

function AddPixels(A, B: Cardinal): Cardinal; inline;
begin
  Result := (((((A shr 8) and $FF00FF) + ((B shr 8) and $FF00FF)) and $FF00FF) shl 8) or
    (((A and $FF00FF) + (B and $FF00FF)) and $FF00FF);
end;

function SubPixels(A, B: Cardinal): Cardinal; inline;
begin
  Result := (((((A shr 8) and $FF00FF) or $01000100) - ((B shr 8) and $FF00FF)) and $FF00FF) shl 8 or
    ((((A and $FF00FF) or $01000100) - (B and $FF00FF)) and $FF00FF);
end;

function Average2(A, B: Cardinal): Cardinal; inline;
begin
  Result := (((A xor B) and $FEFEFEFE) shr 1) + (A and B);
end;

function ClampByte(V: Integer): Cardinal; inline;
begin
  if V < 0 then Result := 0
  else if V > 255 then Result := 255
  else Result := V;
end;

function Select(L, T, TL: Cardinal): Cardinal;
var
  PL, PT, I, CL, CT, CTL: Integer;
begin
  PL := 0;
  PT := 0;
  for I := 0 to 3 do
  begin
    CL := (L shr (I * 8)) and $FF;
    CT := (T shr (I * 8)) and $FF;
    CTL := (TL shr (I * 8)) and $FF;
    Inc(PL, Abs(CT - CTL));
    Inc(PT, Abs(CL - CTL));
  end;
  if PL < PT then Result := L else Result := T;
end;

function ClampAddSubFull(A, B, C: Cardinal): Cardinal;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to 3 do
    Result := Result or (ClampByte(Integer((A shr (I * 8)) and $FF) +
      Integer((B shr (I * 8)) and $FF) - Integer((C shr (I * 8)) and $FF)) shl (I * 8));
end;

function ClampAddSubHalf(A, B: Cardinal): Cardinal;
var
  I, CA, CB: Integer;
begin
  Result := 0;
  for I := 0 to 3 do
  begin
    CA := (A shr (I * 8)) and $FF;
    CB := (B shr (I * 8)) and $FF;
    Result := Result or (ClampByte(CA + (CA - CB) div 2) shl (I * 8));
  end;
end;

(* the 14 spatial predictors (14 and 15 behave like 0) *)
function Predict(Mode: Integer; L, T, TL, TR: Cardinal): Cardinal;
begin
  case Mode of
    1: Result := L;
    2: Result := T;
    3: Result := TR;
    4: Result := TL;
    5: Result := Average2(Average2(L, TR), T);
    6: Result := Average2(L, TL);
    7: Result := Average2(L, T);
    8: Result := Average2(TL, T);
    9: Result := Average2(T, TR);
    10: Result := Average2(Average2(L, TL), Average2(T, TR));
    11: Result := Select(L, T, TL);
    12: Result := ClampAddSubFull(L, T, TL);
    13: Result := ClampAddSubHalf(Average2(L, T), TL);
  else
    Result := $FF000000;
  end;
end;

function ColorDelta(T, C: Integer): Integer; inline;
begin
  Result := Asr(T * C, 5);
end;

(* ====================================================================== *)
(* bit reader                                                             *)
(* ====================================================================== *)

type
  TLBitReader = record
    Buf: TBytes;
    Pos, Limit: Integer;
    Val: UInt64;
    NBits: Integer;
  end;

procedure BRFill(var R: TLBitReader);
begin
  while (R.NBits <= 56) and (R.Pos < R.Limit) do
  begin
    R.Val := R.Val or (UInt64(R.Buf[R.Pos]) shl R.NBits);
    Inc(R.Pos);
    Inc(R.NBits, 8);
  end;
end;

procedure BRInit(var R: TLBitReader; const Data: TBytes; Ofs, Len: Integer);
begin
  if (Ofs < 0) or (Len < 0) or (Int64(Ofs) + Len > Length(Data)) then Fail('bad chunk bounds');
  R.Buf := Data;
  R.Pos := Ofs;
  R.Limit := Ofs + Len;
  R.Val := 0;
  R.NBits := 0;
  BRFill(R);
end;

function BRRead(var R: TLBitReader; N: Integer): Cardinal;
begin
  if R.NBits < N then
  begin
    BRFill(R);
    if R.NBits < N then Fail('unexpected end of lossless data');
  end;
  Result := Cardinal(R.Val and ((UInt64(1) shl N) - 1));
  R.Val := R.Val shr N;
  Dec(R.NBits, N);
end;

(* ====================================================================== *)
(* prefix (Huffman) decoding tables                                       *)
(* ====================================================================== *)

type
  (* Root table of 256 entries indexed by the next 8 bits, followed by
     second-level tables. Entry: symbol (bits 0..15), length (16..23);
     bit 24 set = link: bits 0..15 sub-table offset, 16..23 sub-table bits. *)
  THuff = record
    T: TWebPArgbArray;
    Single: Integer; (* >= 0: one-symbol code that uses no bits *)
  end;
  THuffGroup = array[0..4] of THuff;
  THuffGroups = array of THuffGroup;

function ReverseBits(C, L: Integer): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to L - 1 do
  begin
    Result := (Result shl 1) or (C and 1);
    C := C shr 1;
  end;
end;

(* Canonical codes for Lens; Codes receives the bit-reversed codes.
   Returns False if the code is over-subscribed or incomplete
   (one used symbol is accepted). *)
function CanonicalCodes(const Lens: TBytes; N: Integer; var Codes: TIntArray;
  out Used, LastSym: Integer): Boolean;
var
  Cnt: array[0..15] of Integer;
  NextCode: array[0..15] of Integer;
  I, L, Left, Code: Integer;
begin
  FillChar(Cnt, SizeOf(Cnt), 0);
  Used := 0;
  LastSym := 0;
  for I := 0 to N - 1 do
    if Lens[I] > 0 then
    begin
      if Lens[I] > 15 then Exit(False);
      Inc(Cnt[Lens[I]]);
      Inc(Used);
      LastSym := I;
    end;
  SetLength(Codes, N);
  if Used <= 1 then Exit(Used = 1);
  Left := 1;
  for L := 1 to 15 do
  begin
    Left := Left * 2 - Cnt[L];
    if Left < 0 then Exit(False);
  end;
  if Left <> 0 then Exit(False);
  Code := 0;
  Cnt[0] := 0;
  NextCode[0] := 0;
  for L := 1 to 15 do
  begin
    Code := (Code + Cnt[L - 1]) shl 1;
    NextCode[L] := Code;
  end;
  for I := 0 to N - 1 do
  begin
    L := Lens[I];
    if L > 0 then
    begin
      Codes[I] := ReverseBits(NextCode[L], L);
      Inc(NextCode[L]);
    end;
  end;
  Result := True;
end;

function BuildHuff(const Lens: TBytes; N: Integer; var H: THuff): Boolean;
var
  Codes: TIntArray;
  MaxSub: array[0..255] of Integer;
  SubOfs: array[0..255] of Integer;
  I, L, Lo, K, Size, Step, Used, Last, Rev: Integer;
begin
  H.Single := -1;
  SetLength(H.T, 0);
  if not CanonicalCodes(Lens, N, Codes, Used, Last) then Exit(False);
  if Used = 1 then
  begin
    H.Single := Last;
    Exit(True);
  end;
  FillChar(MaxSub, SizeOf(MaxSub), 0);
  for I := 0 to N - 1 do
  begin
    L := Lens[I];
    if L > 8 then
    begin
      Lo := Codes[I] and 255;
      if L - 8 > MaxSub[Lo] then MaxSub[Lo] := L - 8;
    end;
  end;
  Size := 256;
  for Lo := 0 to 255 do
    if MaxSub[Lo] > 0 then
    begin
      SubOfs[Lo] := Size;
      Inc(Size, 1 shl MaxSub[Lo]);
    end;
  SetLength(H.T, Size);
  for Lo := 0 to 255 do
    if MaxSub[Lo] > 0 then
      H.T[Lo] := Cardinal(SubOfs[Lo]) or (Cardinal(MaxSub[Lo]) shl 16) or $1000000;
  for I := 0 to N - 1 do
  begin
    L := Lens[I];
    if L = 0 then Continue;
    Rev := Codes[I];
    if L <= 8 then
    begin
      K := Rev;
      Step := 1 shl L;
      while K < 256 do
      begin
        H.T[K] := Cardinal(I) or (Cardinal(L) shl 16);
        Inc(K, Step);
      end;
    end
    else
    begin
      Lo := Rev and 255;
      K := Rev shr 8;
      Step := 1 shl (L - 8);
      while K < (1 shl MaxSub[Lo]) do
      begin
        H.T[SubOfs[Lo] + K] := Cardinal(I) or (Cardinal(L - 8) shl 16);
        Inc(K, Step);
      end;
    end;
  end;
  Result := True;
end;

function ReadSym(var R: TLBitReader; const H: THuff): Integer;
var
  E: Cardinal;
  L: Integer;
begin
  if H.Single >= 0 then Exit(H.Single);
  if R.NBits < 15 then BRFill(R);
  E := H.T[R.Val and $FF];
  if E and $1000000 <> 0 then
  begin
    if R.NBits < 8 then Fail('unexpected end of lossless data');
    R.Val := R.Val shr 8;
    Dec(R.NBits, 8);
    E := H.T[Integer(E and $FFFF) + Integer(R.Val and ((UInt64(1) shl ((E shr 16) and $FF)) - 1))];
  end;
  L := (E shr 16) and $FF;
  if R.NBits < L then Fail('unexpected end of lossless data');
  R.Val := R.Val shr L;
  Dec(R.NBits, L);
  Result := E and $FFFF;
end;

procedure ReadHuffmanCode(var R: TLBitReader; Alphabet: Integer; var H: THuff);
var
  Lens, CLLens: TBytes;
  CLH: THuff;
  I, NumSym, S0, S1, NumCL, MaxSym, Prev, Sym, C, Rep, V, LenBits: Integer;
begin
  SetLength(Lens, Alphabet);
  FillChar(Lens[0], Alphabet, 0);
  if BRRead(R, 1) = 1 then
  begin
    NumSym := BRRead(R, 1) + 1;
    if BRRead(R, 1) = 1 then S0 := BRRead(R, 8) else S0 := BRRead(R, 1);
    if S0 >= Alphabet then Fail('bad simple code');
    Lens[S0] := 1;
    if NumSym = 2 then
    begin
      S1 := BRRead(R, 8);
      if S1 >= Alphabet then Fail('bad simple code');
      Lens[S1] := 1;
    end;
  end
  else
  begin
    SetLength(CLLens, 19);
    FillChar(CLLens[0], 19, 0);
    NumCL := BRRead(R, 4) + 4;
    for I := 0 to NumCL - 1 do
      CLLens[CodeLengthOrder[I]] := BRRead(R, 3);
    if not BuildHuff(CLLens, 19, CLH) then Fail('bad code length code');
    if BRRead(R, 1) = 1 then
    begin
      LenBits := 2 + 2 * Integer(BRRead(R, 3));
      MaxSym := 2 + Integer(BRRead(R, LenBits));
      if MaxSym > Alphabet then Fail('bad max symbol');
    end
    else
      MaxSym := Alphabet;
    Prev := 8;
    Sym := 0;
    while Sym < Alphabet do
    begin
      if MaxSym = 0 then Break;
      Dec(MaxSym);
      C := ReadSym(R, CLH);
      if C < 16 then
      begin
        Lens[Sym] := C;
        Inc(Sym);
        if C <> 0 then Prev := C;
      end
      else
      begin
        case C of
          16: Rep := 3 + Integer(BRRead(R, 2));
          17: Rep := 3 + Integer(BRRead(R, 3));
        else
          Rep := 11 + Integer(BRRead(R, 7));
        end;
        if Sym + Rep > Alphabet then Fail('code lengths overflow');
        if C = 16 then V := Prev else V := 0;
        for I := 0 to Rep - 1 do
          Lens[Sym + I] := V;
        Inc(Sym, Rep);
      end;
    end;
  end;
  if not BuildHuff(Lens, Alphabet, H) then Fail('invalid prefix code');
end;

(* ====================================================================== *)
(* image stream decoder                                                   *)
(* ====================================================================== *)

type
  TTransform = record
    Kind: Integer;
    Bits: Integer;
    XSize: Integer; (* width of the image this transform outputs *)
    Data: TWebPArgbArray;
  end;

function PrefixValue(var R: TLBitReader; Sym: Integer): Integer;
var
  Extra: Integer;
begin
  if Sym < 4 then Exit(Sym + 1);
  Extra := (Sym - 2) shr 1;
  Result := ((2 + (Sym and 1)) shl Extra) + Integer(BRRead(R, Extra)) + 1;
end;

function PlaneToDist(XSize, Code: Integer): Integer; inline;
begin
  if Code > 120 then Exit(Code - 120);
  Result := DistMap[(Code - 1) * 2] + DistMap[(Code - 1) * 2 + 1] * XSize;
  if Result < 1 then Result := 1;
end;

procedure DecodeStream(var R: TLBitReader; XSize, YSize: Integer; IsLevel0: Boolean;
  out Pix: TWebPArgbArray); forward;

procedure DecodeData(var R: TLBitReader; W, H: Integer; const Groups: THuffGroups;
  const GroupMap: TIntArray; GroupBits, GroupW, CacheBits: Integer; var Pix: TWebPArgbArray);
var
  Total, Pos, X, Y, Code, Len, Dist, K, G, CShift, Mask: Integer;
  C: Cardinal;
  Cache: TWebPArgbArray;
  UseCache, UseMeta: Boolean;
begin
  Total := W * H;
  SetLength(Pix, Total);
  UseCache := CacheBits > 0;
  CShift := 32 - CacheBits;
  if UseCache then
  begin
    SetLength(Cache, 1 shl CacheBits);
    FillChar(Cache[0], SizeOf(Cardinal) shl CacheBits, 0);
  end;
  UseMeta := Length(GroupMap) > 0;
  Mask := (1 shl GroupBits) - 1;
  Pos := 0;
  X := 0;
  Y := 0;
  G := 0;
  if UseMeta then G := GroupMap[0];
  while Pos < Total do
  begin
    if UseMeta and ((X and Mask) = 0) then
      G := GroupMap[(Y shr GroupBits) * GroupW + (X shr GroupBits)];
    Code := ReadSym(R, Groups[G][0]);
    if Code < 256 then
    begin
      C := (Cardinal(ReadSym(R, Groups[G][1])) shl 16) or (Cardinal(Code) shl 8);
      C := C or Cardinal(ReadSym(R, Groups[G][2]));
      C := C or (Cardinal(ReadSym(R, Groups[G][3])) shl 24);
      Pix[Pos] := C;
      if UseCache then
        Cache[Cardinal((UInt64(C) * HashMul) and $FFFFFFFF) shr CShift] := C;
      Inc(Pos);
      Inc(X);
      if X >= W then
      begin
        X := 0;
        Inc(Y);
      end;
    end
    else if Code < 256 + NumLengthCodes then
    begin
      Len := PrefixValue(R, Code - 256);
      Dist := PlaneToDist(W, PrefixValue(R, ReadSym(R, Groups[G][4])));
      if (Dist > Pos) or (Len > Total - Pos) then Fail('bad backward reference');
      for K := 0 to Len - 1 do
      begin
        C := Pix[Pos - Dist];
        Pix[Pos] := C;
        if UseCache then
          Cache[Cardinal((UInt64(C) * HashMul) and $FFFFFFFF) shr CShift] := C;
        Inc(Pos);
      end;
      Inc(X, Len);
      if X >= W then
      begin
        Inc(Y, X div W);
        X := X mod W;
      end;
      if UseMeta and (Pos < Total) then
        G := GroupMap[(Y shr GroupBits) * GroupW + (X shr GroupBits)];
    end
    else
    begin
      K := Code - (256 + NumLengthCodes);
      if (not UseCache) or (K >= Length(Cache)) then Fail('bad colour cache index');
      Pix[Pos] := Cache[K];
      Inc(Pos);
      Inc(X);
      if X >= W then
      begin
        X := 0;
        Inc(Y);
      end;
    end;
  end;
end;

procedure InversePredictor(const T: TTransform; W, H: Integer; var Pix: TWebPArgbArray);
var
  X, Y, P, Row, TW, Mode, XEnd, BS: Integer;
  ModeRow: Integer;
begin
  if (W = 0) or (H = 0) then Exit;
  Pix[0] := AddPixels(Pix[0], $FF000000);
  for X := 1 to W - 1 do
    Pix[X] := AddPixels(Pix[X], Pix[X - 1]);
  TW := DivRoundUp(W, 1 shl T.Bits);
  BS := 1 shl T.Bits;
  for Y := 1 to H - 1 do
  begin
    Row := Y * W;
    Pix[Row] := AddPixels(Pix[Row], Pix[Row - W]);
    ModeRow := (Y shr T.Bits) * TW;
    X := 1;
    while X < W do
    begin
      Mode := (T.Data[ModeRow + (X shr T.Bits)] shr 8) and $F;
      XEnd := Min(W, ((X shr T.Bits) + 1) * BS);
      P := Row + X;
      case Mode of
        1:
          while X < XEnd do
          begin
            Pix[P] := AddPixels(Pix[P], Pix[P - 1]);
            Inc(P); Inc(X);
          end;
        2:
          while X < XEnd do
          begin
            Pix[P] := AddPixels(Pix[P], Pix[P - W]);
            Inc(P); Inc(X);
          end;
        11:
          while X < XEnd do
          begin
            Pix[P] := AddPixels(Pix[P], Select(Pix[P - 1], Pix[P - W], Pix[P - W - 1]));
            Inc(P); Inc(X);
          end;
      else
        while X < XEnd do
        begin
          Pix[P] := AddPixels(Pix[P], Predict(Mode, Pix[P - 1], Pix[P - W],
            Pix[P - W - 1], Pix[P - W + 1]));
          Inc(P); Inc(X);
        end;
      end;
    end;
  end;
end;

procedure InverseCrossColor(const T: TTransform; W, H: Integer; var Pix: TWebPArgbArray);
var
  X, Y, P, TW, G2R, G2B, R2B, G, NR, NB: Integer;
  M, C: Cardinal;
begin
  TW := DivRoundUp(W, 1 shl T.Bits);
  P := 0;
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
    begin
      M := T.Data[(Y shr T.Bits) * TW + (X shr T.Bits)];
      G2R := ShortInt(Byte(M and $FF));
      G2B := ShortInt(Byte((M shr 8) and $FF));
      R2B := ShortInt(Byte((M shr 16) and $FF));
      C := Pix[P];
      G := ShortInt(Byte((C shr 8) and $FF));
      NR := (Integer((C shr 16) and $FF) + ColorDelta(G2R, G)) and $FF;
      NB := (Integer(C and $FF) + ColorDelta(G2B, G) + ColorDelta(R2B, ShortInt(Byte(NR)))) and $FF;
      Pix[P] := (C and $FF00FF00) or (Cardinal(NR) shl 16) or Cardinal(NB);
      Inc(P);
    end;
end;

procedure InverseSubtractGreen(var Pix: TWebPArgbArray; N: Integer);
var
  I: Integer;
  C, G: Cardinal;
begin
  for I := 0 to N - 1 do
  begin
    C := Pix[I];
    G := (C shr 8) and $FF;
    Pix[I] := (C and $FF00FF00) or ((((C and $FF00FF) + ((G shl 16) or G))) and $FF00FF);
  end;
end;

procedure InverseColorIndexing(const T: TTransform; H: Integer; var Pix: TWebPArgbArray);
var
  W, PW, X, Y, BPP, PerMask, IdxMask, I: Integer;
  Src: TWebPArgbArray;
begin
  W := T.XSize;
  if T.Bits = 0 then
  begin
    for I := 0 to W * H - 1 do
      Pix[I] := T.Data[(Pix[I] shr 8) and $FF];
    Exit;
  end;
  PW := DivRoundUp(W, 1 shl T.Bits);
  Src := Pix;
  Pix := nil;
  SetLength(Pix, W * H);
  BPP := 8 shr T.Bits;
  PerMask := (1 shl T.Bits) - 1;
  IdxMask := (1 shl BPP) - 1;
  I := 0;
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
    begin
      Pix[I] := T.Data[((Src[Y * PW + (X shr T.Bits)] shr 8) shr ((X and PerMask) * BPP)) and IdxMask];
      Inc(I);
    end;
end;

procedure DecodeStream(var R: TLBitReader; XSize, YSize: Integer; IsLevel0: Boolean;
  out Pix: TWebPArgbArray);
var
  Trans: array[0..3] of TTransform;
  NT, CurW, Kind, I, J, CacheBits, GroupBits, GroupW, GroupH, NumGroups, Size, G: Integer;
  Seen: array[0..3] of Boolean;
  Meta: TWebPArgbArray;
  RawMap, GroupMap, Dense: TIntArray;
  Groups: THuffGroups;
  Tmp: THuffGroup;
  Alpha: array[0..4] of Integer;
  Pal: TWebPArgbArray;
begin
  NT := 0;
  CurW := XSize;
  FillChar(Seen, SizeOf(Seen), 0);
  if IsLevel0 then
    while BRRead(R, 1) = 1 do
    begin
      Kind := BRRead(R, 2);
      if Seen[Kind] then Fail('duplicate transform');
      Seen[Kind] := True;
      Trans[NT].Kind := Kind;
      Trans[NT].XSize := CurW;
      Trans[NT].Bits := 0;
      case Kind of
        0, 1:
          begin
            Trans[NT].Bits := BRRead(R, 3) + 2;
            DecodeStream(R, DivRoundUp(CurW, 1 shl Trans[NT].Bits),
              DivRoundUp(YSize, 1 shl Trans[NT].Bits), False, Trans[NT].Data);
          end;
        3:
          begin
            Size := BRRead(R, 8) + 1;
            DecodeStream(R, Size, 1, False, Pal);
            for I := 1 to Size - 1 do
              Pal[I] := AddPixels(Pal[I], Pal[I - 1]);
            SetLength(Pal, 256);
            for I := Size to 255 do
              Pal[I] := 0;
            Trans[NT].Data := Pal;
            Pal := nil;
            if Size <= 2 then Trans[NT].Bits := 3
            else if Size <= 4 then Trans[NT].Bits := 2
            else if Size <= 16 then Trans[NT].Bits := 1
            else Trans[NT].Bits := 0;
            CurW := DivRoundUp(CurW, 1 shl Trans[NT].Bits);
          end;
      end;
      Inc(NT);
    end;

  CacheBits := 0;
  if BRRead(R, 1) = 1 then
  begin
    CacheBits := BRRead(R, 4);
    if (CacheBits < 1) or (CacheBits > MaxCacheBits) then Fail('bad colour cache size');
  end;

  GroupBits := 0;
  GroupW := 0;
  NumGroups := 1;
  GroupMap := nil;
  Dense := nil;
  if IsLevel0 and (BRRead(R, 1) = 1) then
  begin
    GroupBits := BRRead(R, 3) + 2;
    GroupW := DivRoundUp(CurW, 1 shl GroupBits);
    GroupH := DivRoundUp(YSize, 1 shl GroupBits);
    DecodeStream(R, GroupW, GroupH, False, Meta);
    SetLength(RawMap, GroupW * GroupH);
    NumGroups := 0;
    for I := 0 to High(RawMap) do
    begin
      RawMap[I] := (Meta[I] shr 8) and $FFFF;
      if RawMap[I] + 1 > NumGroups then NumGroups := RawMap[I] + 1;
    end;
    Meta := nil;
    (* groups that no block refers to are read but not kept *)
    SetLength(Dense, NumGroups);
    for I := 0 to NumGroups - 1 do Dense[I] := -1;
    J := 0;
    for I := 0 to High(RawMap) do
      if Dense[RawMap[I]] < 0 then
      begin
        Dense[RawMap[I]] := J;
        Inc(J);
      end;
    SetLength(GroupMap, Length(RawMap));
    for I := 0 to High(RawMap) do GroupMap[I] := Dense[RawMap[I]];
    RawMap := nil;
    SetLength(Groups, J);
  end
  else
    SetLength(Groups, 1);

  Alpha[0] := 256 + NumLengthCodes;
  if CacheBits > 0 then Inc(Alpha[0], 1 shl CacheBits);
  Alpha[1] := 256;
  Alpha[2] := 256;
  Alpha[3] := 256;
  Alpha[4] := NumDistCodes;
  for G := 0 to NumGroups - 1 do
  begin
    for J := 0 to 4 do
      ReadHuffmanCode(R, Alpha[J], Tmp[J]);
    if Dense = nil then Groups[0] := Tmp
    else if Dense[G] >= 0 then Groups[Dense[G]] := Tmp;
  end;

  DecodeData(R, CurW, YSize, Groups, GroupMap, GroupBits, GroupW, CacheBits, Pix);
  Groups := nil;

  for I := NT - 1 downto 0 do
    case Trans[I].Kind of
      0: InversePredictor(Trans[I], Trans[I].XSize, YSize, Pix);
      1: InverseCrossColor(Trans[I], Trans[I].XSize, YSize, Pix);
      2: InverseSubtractGreen(Pix, Trans[I].XSize * YSize);
      3: InverseColorIndexing(Trans[I], YSize, Pix);
    end;
end;

function VP8LGetInfo(const Data: TBytes; Ofs, Len: Integer; out W, H: Integer;
  out HasAlpha: Boolean): Boolean;
var
  V: Cardinal;
begin
  Result := False;
  W := 0;
  H := 0;
  HasAlpha := False;
  if (Ofs < 0) or (Len < 5) or (Int64(Ofs) + Len > Length(Data)) then Exit;
  if Data[Ofs] <> $2F then Exit;
  V := Cardinal(Data[Ofs + 1]) or (Cardinal(Data[Ofs + 2]) shl 8) or
    (Cardinal(Data[Ofs + 3]) shl 16) or (Cardinal(Data[Ofs + 4]) shl 24);
  if (V shr 29) <> 0 then Exit; (* version must be 0 *)
  W := (V and $3FFF) + 1;
  H := ((V shr 14) and $3FFF) + 1;
  HasAlpha := ((V shr 28) and 1) <> 0;
  Result := True;
end;

procedure VP8LDecode(const Data: TBytes; Ofs, Len: Integer; out W, H: Integer;
  out Argb: TWebPArgbArray);
var
  R: TLBitReader;
  HasAlpha: Boolean;
begin
  if not VP8LGetInfo(Data, Ofs, Len, W, H, HasAlpha) then Fail('not a lossless bitstream');
  BRInit(R, Data, Ofs + 5, Len - 5);
  DecodeStream(R, W, H, True, Argb);
end;

procedure VP8LDecodeStream(const Data: TBytes; Ofs, Len, W, H: Integer;
  out Argb: TWebPArgbArray);
var
  R: TLBitReader;
begin
  if (W < 1) or (H < 1) or (W > VP8LMaxDim) or (H > VP8LMaxDim) then Fail('bad size');
  BRInit(R, Data, Ofs, Len);
  DecodeStream(R, W, H, True, Argb);
end;

(* ====================================================================== *)
(* encoder                                                                *)
(* ====================================================================== *)

type
  TBitWriter = record
    Buf: TBytes;
    Len: Integer;
    Acc: UInt64;
    NBits: Integer;
  end;

procedure BWPut(var B: TBitWriter; V: Cardinal; N: Integer);
begin
  if N = 0 then Exit;
  B.Acc := B.Acc or (UInt64(V) shl B.NBits);
  Inc(B.NBits, N);
  while B.NBits >= 8 do
  begin
    if B.Len >= Length(B.Buf) then SetLength(B.Buf, Max(4096, Length(B.Buf) * 2));
    B.Buf[B.Len] := Byte(B.Acc and $FF);
    Inc(B.Len);
    B.Acc := B.Acc shr 8;
    Dec(B.NBits, 8);
  end;
end;

function BWFinish(var B: TBitWriter): TBytes;
begin
  if B.NBits > 0 then BWPut(B, 0, 8 - B.NBits);
  SetLength(B.Buf, B.Len);
  Result := B.Buf;
end;

(* value (>= 1) to prefix symbol + extra bits *)
procedure PrefixEncode(V: Integer; out Sym, ExtraBits, ExtraVal: Integer);
var
  N, HB: Integer;
begin
  N := V - 1;
  if N < 4 then
  begin
    Sym := N;
    ExtraBits := 0;
    ExtraVal := 0;
    Exit;
  end;
  HB := 0;
  while (N shr (HB + 1)) <> 0 do Inc(HB);
  Sym := 2 * HB + ((N shr (HB - 1)) and 1);
  ExtraBits := HB - 1;
  ExtraVal := N and ((1 shl ExtraBits) - 1);
end;

(* Length-limited Huffman code lengths from a histogram. *)
procedure HuffmanLengths(const Hist: TIntArray; N, Limit: Integer; var Lens: TBytes);
var
  Cnt: TIntArray;
  Order, Parent, Weight, Depth: TIntArray;
  I, J, Used, MinCnt, NLeaf, Q1, Q2, NInt, A, B, MaxD, Tmp: Integer;

  function TakeMin: Integer;
  begin
    if (Q1 < NLeaf) and ((Q2 >= NLeaf + NInt) or (Weight[Order[Q1]] <= Weight[Q2])) then
    begin
      Result := Order[Q1];
      Inc(Q1);
    end
    else
    begin
      Result := Q2;
      Inc(Q2);
    end;
  end;

  procedure SortLeaves(L, R: Integer);
  var
    I2, J2, P, T: Integer;
  begin
    while L < R do
    begin
      I2 := L; J2 := R;
      P := Order[(L + R) shr 1];
      repeat
        while (Weight[Order[I2]] < Weight[P]) or ((Weight[Order[I2]] = Weight[P]) and (Order[I2] < P)) do Inc(I2);
        while (Weight[Order[J2]] > Weight[P]) or ((Weight[Order[J2]] = Weight[P]) and (Order[J2] > P)) do Dec(J2);
        if I2 <= J2 then
        begin
          T := Order[I2]; Order[I2] := Order[J2]; Order[J2] := T;
          Inc(I2); Dec(J2);
        end;
      until I2 > J2;
      if J2 - L < R - I2 then
      begin
        SortLeaves(L, J2);
        L := I2;
      end
      else
      begin
        SortLeaves(I2, R);
        R := J2;
      end;
    end;
  end;

begin
  SetLength(Lens, N);
  if N > 0 then FillChar(Lens[0], N, 0);
  Used := 0;
  for I := 0 to N - 1 do
    if Hist[I] > 0 then Inc(Used);
  if Used = 0 then Exit;
  if Used = 1 then
  begin
    for I := 0 to N - 1 do
      if Hist[I] > 0 then Lens[I] := 1;
    Exit;
  end;
  SetLength(Cnt, N);
  for I := 0 to N - 1 do Cnt[I] := Hist[I];
  MinCnt := 1;
  repeat
    (* nodes 0..Used-1 are leaves (in Order), Used.. internal *)
    NLeaf := Used;
    SetLength(Order, NLeaf);
    SetLength(Weight, 2 * NLeaf);
    SetLength(Parent, 2 * NLeaf);
    SetLength(Depth, 2 * NLeaf);
    J := 0;
    for I := 0 to N - 1 do
      if Hist[I] > 0 then
      begin
        Order[J] := J;
        Weight[J] := Max(Cnt[I], MinCnt);
        Inc(J);
      end;
    SortLeaves(0, NLeaf - 1);
    Q1 := 0;
    Q2 := NLeaf;
    NInt := 0;
    while (NLeaf - Q1) + (NLeaf + NInt - Q2) > 1 do
    begin
      A := TakeMin;
      B := TakeMin;
      Tmp := NLeaf + NInt;
      Weight[Tmp] := Weight[A] + Weight[B];
      Parent[A] := Tmp;
      Parent[B] := Tmp;
      Inc(NInt);
    end;
    (* depths top-down: root is the last internal node *)
    Depth[NLeaf + NInt - 1] := 0;
    for I := NLeaf + NInt - 2 downto 0 do
      Depth[I] := Depth[Parent[I]] + 1;
    MaxD := 0;
    for I := 0 to NLeaf - 1 do
      if Depth[I] > MaxD then MaxD := Depth[I];
    if MaxD <= Limit then Break;
    MinCnt := MinCnt * 2;
  until False;
  J := 0;
  for I := 0 to N - 1 do
    if Hist[I] > 0 then
    begin
      Lens[I] := Depth[J];
      Inc(J);
    end;
end;

type
  TCodeW = record
    Lens: TBytes;  (* bits written per symbol (0 for single-symbol codes) *)
    Codes: TIntArray;
  end;

procedure WriteHuffmanCode(var BW: TBitWriter; const Hist: TIntArray; N: Integer; var Code: TCodeW);
var
  Lens, CLLens: TBytes;
  Toks, TokExtra, CLHist: TIntArray;
  NTok, I, K, Used, S0, S1, Run, V, NCL, Last: Integer;
  CLCode: TCodeW;
  Dummy1, Dummy2: Integer;

  procedure AddTok(T, E: Integer);
  begin
    if NTok >= Length(Toks) then
    begin
      SetLength(Toks, NTok * 2 + 64);
      SetLength(TokExtra, NTok * 2 + 64);
    end;
    Toks[NTok] := T;
    TokExtra[NTok] := E;
    Inc(NTok);
    Inc(CLHist[T]);
  end;

begin
  HuffmanLengths(Hist, N, 15, Lens);
  Used := 0;
  S0 := -1;
  S1 := -1;
  for I := 0 to N - 1 do
    if Lens[I] > 0 then
    begin
      Inc(Used);
      if S0 < 0 then S0 := I else if S1 < 0 then S1 := I;
    end;
  SetLength(Code.Lens, N);
  if N > 0 then FillChar(Code.Lens[0], N, 0);
  SetLength(Code.Codes, N);
  if Used = 0 then
  begin
    (* empty code: one symbol 0, no bits *)
    BWPut(BW, 1, 1);
    BWPut(BW, 0, 1);
    BWPut(BW, 0, 1);
    BWPut(BW, 0, 1);
    Exit;
  end;
  if (Used <= 2) and (S0 < 256) and ((S1 < 0) or (S1 < 256)) then
  begin
    BWPut(BW, 1, 1);
    BWPut(BW, Used - 1, 1);
    if S0 < 2 then
    begin
      BWPut(BW, 0, 1);
      BWPut(BW, S0, 1);
    end
    else
    begin
      BWPut(BW, 1, 1);
      BWPut(BW, S0, 8);
    end;
    if Used = 2 then
    begin
      BWPut(BW, S1, 8);
      Code.Lens[S0] := 1;
      Code.Lens[S1] := 1;
      Code.Codes[S0] := 0;
      Code.Codes[S1] := 1;
    end;
    Exit;
  end;
  (* normal code *)
  if Used > 1 then
  begin
    CanonicalCodes(Lens, N, Code.Codes, Dummy1, Dummy2);
    Move(Lens[0], Code.Lens[0], N);
  end;
  SetLength(CLHist, 19);
  NTok := 0;
  I := 0;
  while I < N do
  begin
    V := Lens[I];
    Run := 1;
    while (I + Run < N) and (Lens[I + Run] = V) do Inc(Run);
    Inc(I, Run);
    if V = 0 then
    begin
      while Run >= 11 do
      begin
        K := Min(Run, 138);
        AddTok(18, K - 11);
        Dec(Run, K);
      end;
      if Run >= 3 then
      begin
        AddTok(17, Run - 3);
        Run := 0;
      end;
      while Run > 0 do
      begin
        AddTok(0, 0);
        Dec(Run);
      end;
    end
    else
    begin
      AddTok(V, 0);
      Dec(Run);
      while Run >= 3 do
      begin
        K := Min(Run, 6);
        AddTok(16, K - 3);
        Dec(Run, K);
      end;
      while Run > 0 do
      begin
        AddTok(V, 0);
        Dec(Run);
      end;
    end;
  end;
  HuffmanLengths(CLHist, 19, 7, CLLens);
  K := 0;
  for I := 0 to 18 do
    if CLLens[I] > 0 then Inc(K);
  SetLength(CLCode.Lens, 19);
  FillChar(CLCode.Lens[0], 19, 0);
  SetLength(CLCode.Codes, 19);
  if K > 1 then
  begin
    CanonicalCodes(CLLens, 19, CLCode.Codes, Dummy1, Dummy2);
    Move(CLLens[0], CLCode.Lens[0], 19);
  end;
  Last := 0;
  for I := 0 to 18 do
    if CLLens[CodeLengthOrder[I]] > 0 then Last := I;
  NCL := Max(4, Last + 1);
  BWPut(BW, 0, 1);
  BWPut(BW, NCL - 4, 4);
  for I := 0 to NCL - 1 do
    BWPut(BW, CLLens[CodeLengthOrder[I]], 3);
  BWPut(BW, 0, 1); (* max_symbol = alphabet size *)
  for I := 0 to NTok - 1 do
  begin
    BWPut(BW, CLCode.Codes[Toks[I]], CLCode.Lens[Toks[I]]);
    case Toks[I] of
      16: BWPut(BW, TokExtra[I], 2);
      17: BWPut(BW, TokExtra[I], 3);
      18: BWPut(BW, TokExtra[I], 7);
    end;
  end;
end;

type
  TLzTok = record
    Val: Cardinal;   (* literal ARGB / cache index *)
    Len: Integer;    (* 0 literal, > 0 copy, -1 cache hit *)
    Dist: Integer;   (* distance code for copies *)
  end;
  TLzToks = array of TLzTok;

const
  LzHashBits = 18;
  LzMaxChain = 24;
  LzMaxLen = 4096;
  LzMinLen = 3;
  LzWindow = 1048576 - 120;

function LzHash(A, B: Cardinal): Integer; inline;
begin
  Result := Integer(Cardinal(((UInt64(A) * HashMul) xor (UInt64(B) * $9E3779B1)) and $FFFFFFFF) shr (32 - LzHashBits));
end;

function DistToCode(const Lut: TIntArray; Dist: Integer): Integer; inline;
begin
  if (Dist < Length(Lut)) and (Lut[Dist] > 0) then Result := Lut[Dist]
  else Result := Dist + 120;
end;

procedure LZ77(const P: TWebPArgbArray; W, H: Integer; var Toks: TLzToks; out NTok: Integer);
var
  Head, Prev, Lut: TIntArray;
  N, I, J, K, D, Chain, BestLen, BestDist, MaxLen, L, Hh: Integer;

  procedure Insert(Pos: Integer);
  var
    Hx: Integer;
  begin
    if Pos + 1 < N then
    begin
      Hx := LzHash(P[Pos], P[Pos + 1]);
      Prev[Pos] := Head[Hx];
      Head[Hx] := Pos;
    end;
  end;

  function MatchLen(A, B, Lim: Integer): Integer;
  begin
    Result := 0;
    while (Result < Lim) and (P[A + Result] = P[B + Result]) do Inc(Result);
  end;

  procedure TryDist(Dd: Integer);
  var
    Ll: Integer;
  begin
    if (Dd <= I) and (Dd > 0) then
    begin
      Ll := MatchLen(I - Dd, I, MaxLen);
      if Ll > BestLen then
      begin
        BestLen := Ll;
        BestDist := Dd;
      end;
    end;
  end;

  procedure Emit(V: Cardinal; Ln, Ds: Integer);
  begin
    if NTok >= Length(Toks) then SetLength(Toks, NTok * 2 + 1024);
    Toks[NTok].Val := V;
    Toks[NTok].Len := Ln;
    Toks[NTok].Dist := Ds;
    Inc(NTok);
  end;

begin
  N := W * H;
  NTok := 0;
  SetLength(Toks, N div 4 + 1024);
  SetLength(Head, 1 shl LzHashBits);
  for I := 0 to High(Head) do Head[I] := -1;
  SetLength(Prev, N);
  SetLength(Lut, 8 * W + 9);
  for K := 120 downto 1 do
  begin
    D := DistMap[(K - 1) * 2] + DistMap[(K - 1) * 2 + 1] * W;
    if (D >= 1) and (D < Length(Lut)) then Lut[D] := K;
  end;
  I := 0;
  while I < N do
  begin
    BestLen := 0;
    BestDist := 0;
    MaxLen := Min(LzMaxLen, N - I);
    if MaxLen >= LzMinLen then
    begin
      TryDist(1);
      if W > 1 then TryDist(W);
      if (BestLen < MaxLen) and (I + 1 < N) then
      begin
        Hh := LzHash(P[I], P[I + 1]);
        J := Head[Hh];
        Chain := 0;
        while (J >= 0) and (Chain < LzMaxChain) and (I - J <= LzWindow) do
        begin
          if (P[J + BestLen] = P[I + BestLen]) and (P[J] = P[I]) then
          begin
            L := MatchLen(J, I, MaxLen);
            if (L > BestLen) or ((L = BestLen) and (I - J < BestDist)) then
            begin
              BestLen := L;
              BestDist := I - J;
              if L >= MaxLen then Break;
            end;
          end;
          J := Prev[J];
          Inc(Chain);
        end;
      end;
    end;
    if BestLen >= LzMinLen then
    begin
      Emit(0, BestLen, DistToCode(Lut, BestDist));
      for K := 0 to BestLen - 1 do Insert(I + K);
      Inc(I, BestLen);
    end
    else
    begin
      Emit(P[I], 0, 0);
      Insert(I);
      Inc(I);
    end;
  end;
end;

(* Applies a colour cache of CacheBits to a copy of the token stream
   (literals that hit the cache become cache tokens). *)
procedure ApplyCache(const P: TWebPArgbArray; const Src: TLzToks; NTok, CacheBits: Integer;
  var Dst: TLzToks);
var
  Cache: TWebPArgbArray;
  I, K, Pos, Shift, Idx: Integer;
  C: Cardinal;
begin
  SetLength(Dst, NTok);
  if CacheBits = 0 then
  begin
    for I := 0 to NTok - 1 do Dst[I] := Src[I];
    Exit;
  end;
  SetLength(Cache, 1 shl CacheBits);
  FillChar(Cache[0], SizeOf(Cardinal) shl CacheBits, 0);
  Shift := 32 - CacheBits;
  Pos := 0;
  for I := 0 to NTok - 1 do
  begin
    Dst[I] := Src[I];
    if Src[I].Len = 0 then
    begin
      C := Src[I].Val;
      Idx := Cardinal((UInt64(C) * HashMul) and $FFFFFFFF) shr Shift;
      if Cache[Idx] = C then
      begin
        Dst[I].Len := -1;
        Dst[I].Val := Idx;
      end
      else
        Cache[Idx] := C;
      Inc(Pos);
    end
    else
    begin
      for K := 0 to Src[I].Len - 1 do
      begin
        C := P[Pos + K];
        Cache[Cardinal((UInt64(C) * HashMul) and $FFFFFFFF) shr Shift] := C;
      end;
      Inc(Pos, Src[I].Len);
    end;
  end;
end;

type
  THistos = array[0..4] of TIntArray;

procedure BuildHistos(const Toks: TLzToks; NTok, CacheBits: Integer; var Hs: THistos;
  out ExtraBits: Int64);
var
  I, S, EB, EV: Integer;
begin
  SetLength(Hs[0], 256 + NumLengthCodes + (1 shl CacheBits) * Ord(CacheBits > 0));
  SetLength(Hs[1], 256);
  SetLength(Hs[2], 256);
  SetLength(Hs[3], 256);
  SetLength(Hs[4], NumDistCodes);
  for I := 0 to 4 do
    if Length(Hs[I]) > 0 then FillChar(Hs[I][0], Length(Hs[I]) * SizeOf(Integer), 0);
  ExtraBits := 0;
  for I := 0 to NTok - 1 do
    case Toks[I].Len of
      0:
        begin
          Inc(Hs[0][(Toks[I].Val shr 8) and $FF]);
          Inc(Hs[1][(Toks[I].Val shr 16) and $FF]);
          Inc(Hs[2][Toks[I].Val and $FF]);
          Inc(Hs[3][Toks[I].Val shr 24]);
        end;
      -1:
        Inc(Hs[0][256 + NumLengthCodes + Integer(Toks[I].Val)]);
    else
      PrefixEncode(Toks[I].Len, S, EB, EV);
      Inc(Hs[0][256 + S]);
      Inc(ExtraBits, EB);
      PrefixEncode(Toks[I].Dist, S, EB, EV);
      Inc(Hs[4][S]);
      Inc(ExtraBits, EB);
    end;
end;

function HistCost(const H: TIntArray): Double;
var
  I: Integer;
  Total: Int64;
  Used: Integer;
begin
  Total := 0;
  Used := 0;
  for I := 0 to High(H) do
    if H[I] > 0 then
    begin
      Inc(Total, H[I]);
      Inc(Used);
    end;
  Result := 0;
  if Used <= 1 then Exit(8);
  for I := 0 to High(H) do
    if H[I] > 0 then
      Result := Result + H[I] * Log2(Total / H[I]);
  Result := Result + Used * 4.0; (* rough code-length header cost *)
end;

procedure EncodeImageData(var BW: TBitWriter; const P: TWebPArgbArray; W, H: Integer;
  IsLevel0: Boolean);
var
  Raw, Toks: TLzToks;
  NTok, CB, BestCB, I, S, EB, EV: Integer;
  Hs: THistos;
  Codes: array[0..4] of TCodeW;
  Cost, BestCost: Double;
  Extra: Int64;
  C: Cardinal;
begin
  LZ77(P, W, H, Raw, NTok);
  BestCB := 0;
  BestCost := 1E300;
  CB := 0;
  while CB <= 10 do
  begin
    ApplyCache(P, Raw, NTok, CB, Toks);
    BuildHistos(Toks, NTok, CB, Hs, Extra);
    Cost := Extra;
    for I := 0 to 4 do Cost := Cost + HistCost(Hs[I]);
    if CB > 0 then Cost := Cost + (1 shl CB) * 0.1;
    if Cost < BestCost then
    begin
      BestCost := Cost;
      BestCB := CB;
    end;
    if (CB = 0) and (W * H < 64) then Break;
    if CB = 0 then CB := 3 else Inc(CB);
  end;
  ApplyCache(P, Raw, NTok, BestCB, Toks);
  Raw := nil;
  BuildHistos(Toks, NTok, BestCB, Hs, Extra);
  if BestCB > 0 then
  begin
    BWPut(BW, 1, 1);
    BWPut(BW, BestCB, 4);
  end
  else
    BWPut(BW, 0, 1);
  if IsLevel0 then BWPut(BW, 0, 1); (* one prefix code group *)
  for I := 0 to 4 do
    WriteHuffmanCode(BW, Hs[I], Length(Hs[I]), Codes[I]);
  for I := 0 to NTok - 1 do
    case Toks[I].Len of
      0:
        begin
          C := Toks[I].Val;
          S := (C shr 8) and $FF;
          BWPut(BW, Codes[0].Codes[S], Codes[0].Lens[S]);
          S := (C shr 16) and $FF;
          BWPut(BW, Codes[1].Codes[S], Codes[1].Lens[S]);
          S := C and $FF;
          BWPut(BW, Codes[2].Codes[S], Codes[2].Lens[S]);
          S := C shr 24;
          BWPut(BW, Codes[3].Codes[S], Codes[3].Lens[S]);
        end;
      -1:
        begin
          S := 256 + NumLengthCodes + Integer(Toks[I].Val);
          BWPut(BW, Codes[0].Codes[S], Codes[0].Lens[S]);
        end;
    else
      PrefixEncode(Toks[I].Len, S, EB, EV);
      BWPut(BW, Codes[0].Codes[256 + S], Codes[0].Lens[256 + S]);
      BWPut(BW, EV, EB);
      PrefixEncode(Toks[I].Dist, S, EB, EV);
      BWPut(BW, Codes[4].Codes[S], Codes[4].Lens[S]);
      BWPut(BW, EV, EB);
    end;
end;

type
  (* cost in 1/16 bits of a residual byte value, per channel (B, G, R, A) *)
  TCostTable = array[0..3, 0..255] of Integer;

procedure AbsCostTable(var T: TCostTable);
var
  C, V: Integer;
begin
  for C := 0 to 3 do
    for V := 0 to 255 do
      if V >= 128 then T[C, V] := 256 - V else T[C, V] := V;
end;

function ResidualCost(const T: TCostTable; R: Cardinal): Integer; inline;
begin
  Result := T[0, R and $FF] + T[1, (R shr 8) and $FF] + T[2, (R shr 16) and $FF] + T[3, R shr 24];
end;

function PredictAt(const Src: TWebPArgbArray; W, X, Y, Mode: Integer): Cardinal; inline;
var
  Pos: Integer;
begin
  Pos := Y * W + X;
  if Y = 0 then
  begin
    if X = 0 then Result := $FF000000 else Result := Src[Pos - 1];
  end
  else if X = 0 then
    Result := Src[Pos - W]
  else
    Result := Predict(Mode, Src[Pos - 1], Src[Pos - W], Src[Pos - W - 1], Src[Pos - W + 1]);
end;

(* Chooses a predictor per tile (cost from table T, rows sampled with
   step RowStep). Returns the total estimated cost. *)
function ChooseModes(const Src: TWebPArgbArray; W, H, Bits, RowStep: Integer; const T: TCostTable;
  var Modes: TWebPArgbArray): Int64;
var
  TW, TH, TX, TY, X, Y, X0, X1, Y0, Y1, M, BestM, Pos: Integer;
  Cost, BestCost: Int64;
  L, Tp, TL, TR: Cardinal;
begin
  TW := DivRoundUp(W, 1 shl Bits);
  TH := DivRoundUp(H, 1 shl Bits);
  SetLength(Modes, TW * TH);
  Result := 0;
  for TY := 0 to TH - 1 do
    for TX := 0 to TW - 1 do
    begin
      X0 := Max(TX shl Bits, 1);
      Y0 := Max(TY shl Bits, 1);
      X1 := Min(W, (TX shl Bits) + (1 shl Bits));
      Y1 := Min(H, (TY shl Bits) + (1 shl Bits));
      BestM := 1;
      BestCost := High(Int64);
      for M := 0 to 13 do
      begin
        Cost := 0;
        Y := Y0;
        while Y < Y1 do
        begin
          Pos := Y * W + X0;
          for X := X0 to X1 - 1 do
          begin
            L := Src[Pos - 1];
            Tp := Src[Pos - W];
            TL := Src[Pos - W - 1];
            TR := Src[Pos - W + 1];
            Inc(Cost, ResidualCost(T, SubPixels(Src[Pos], Predict(M, L, Tp, TL, TR))));
            Inc(Pos);
          end;
          Inc(Y, RowStep);
        end;
        if Cost < BestCost then
        begin
          BestCost := Cost;
          BestM := M;
        end;
      end;
      Inc(Result, BestCost);
      Modes[TY * TW + TX] := $FF000000 or (Cardinal(BestM) shl 8);
    end;
end;

procedure Residuals(const Src: TWebPArgbArray; W, H, Bits: Integer; const Modes: TWebPArgbArray;
  var Res: TWebPArgbArray);
var
  X, Y, TW: Integer;
begin
  TW := DivRoundUp(W, 1 shl Bits);
  SetLength(Res, W * H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      Res[Y * W + X] := SubPixels(Src[Y * W + X],
        PredictAt(Src, W, X, Y, (Modes[(Y shr Bits) * TW + (X shr Bits)] shr 8) and $F));
end;

(* -log2 cost table (1/16 bits) from the histograms of the residuals *)
procedure EntropyCostTable(const Res: TWebPArgbArray; var T: TCostTable);
var
  Hist: array[0..3, 0..255] of Integer;
  I, C, V: Integer;
  Total: Double;
  R: Cardinal;
begin
  FillChar(Hist, SizeOf(Hist), 0);
  for I := 0 to High(Res) do
  begin
    R := Res[I];
    Inc(Hist[0, R and $FF]);
    Inc(Hist[1, (R shr 8) and $FF]);
    Inc(Hist[2, (R shr 16) and $FF]);
    Inc(Hist[3, R shr 24]);
  end;
  Total := Length(Res) + 256;
  for C := 0 to 3 do
    for V := 0 to 255 do
      T[C, V] := Round(16 * Log2(Total / (Hist[C, V] + 1)));
end;

function SubtractGreen(const Src: TWebPArgbArray): TWebPArgbArray;
var
  I: Integer;
  C, G: Cardinal;
begin
  Result := nil;
  SetLength(Result, Length(Src));
  for I := 0 to High(Src) do
  begin
    C := Src[I];
    G := (C shr 8) and $FF;
    Result[I] := (C and $FF00FF00) or ((((C and $FF00FF) or $01000100) - ((G shl 16) or G)) and $FF00FF);
  end;
end;

(* Collects up to 256 distinct colours; returns False if there are more. *)
function CollectPalette(const P: TWebPArgbArray; N: Integer; var Pal: TWebPArgbArray;
  out Count: Integer): Boolean;
const
  HB = 11;
var
  Keys: TWebPArgbArray;
  Used: array of Boolean;
  I, H, J: Integer;
  C, T: Cardinal;
begin
  SetLength(Keys, 1 shl HB);
  SetLength(Used, 1 shl HB);
  Count := 0;
  SetLength(Pal, 256);
  for I := 0 to N - 1 do
  begin
    C := P[I];
    if (I > 0) and (C = P[I - 1]) then Continue;
    H := Cardinal((UInt64(C) * HashMul) and $FFFFFFFF) shr (32 - HB);
    while Used[H] and (Keys[H] <> C) do H := (H + 1) and ((1 shl HB) - 1);
    if not Used[H] then
    begin
      if Count = 256 then Exit(False);
      Used[H] := True;
      Keys[H] := C;
      Pal[Count] := C;
      Inc(Count);
    end;
  end;
  (* sort the palette so the deltas are small *)
  for I := 1 to Count - 1 do
  begin
    T := Pal[I];
    J := I - 1;
    while (J >= 0) and (Pal[J] > T) do
    begin
      Pal[J + 1] := Pal[J];
      Dec(J);
    end;
    Pal[J + 1] := T;
  end;
  Result := True;
end;

function PaletteIndex(const Pal: TWebPArgbArray; Count: Integer; C: Cardinal): Integer;
var
  L, R, M: Integer;
begin
  L := 0;
  R := Count - 1;
  while L <= R do
  begin
    M := (L + R) shr 1;
    if Pal[M] = C then Exit(M);
    if Pal[M] < C then L := M + 1 else R := M - 1;
  end;
  Result := 0;
end;

procedure EncodeBody(var BW: TBitWriter; const Argb: TWebPArgbArray; W, H: Integer);
var
  N, Count, I, X, Y, WB, PW, BPP, Bits: Integer;
  Pal, Delta, PackedPix, Work, Modes, GModes, Green: TWebPArgbArray;
  Idx, Step: Integer;
  T: TCostTable;
  CostPlain, CostGreen: Int64;
begin
  N := W * H;
  if CollectPalette(Argb, N, Pal, Count) then
  begin
    BWPut(BW, 1, 1);
    BWPut(BW, 3, 2);
    BWPut(BW, Count - 1, 8);
    SetLength(Delta, Count);
    Delta[0] := Pal[0];
    for I := 1 to Count - 1 do Delta[I] := SubPixels(Pal[I], Pal[I - 1]);
    EncodeImageData(BW, Delta, Count, 1, False);
    if Count <= 2 then WB := 3
    else if Count <= 4 then WB := 2
    else if Count <= 16 then WB := 1
    else WB := 0;
    PW := DivRoundUp(W, 1 shl WB);
    BPP := 8 shr WB;
    SetLength(PackedPix, PW * H);
    for I := 0 to High(PackedPix) do PackedPix[I] := 0;
    for Y := 0 to H - 1 do
      for X := 0 to W - 1 do
      begin
        Idx := PaletteIndex(Pal, Count, Argb[Y * W + X]);
        I := Y * PW + (X shr WB);
        PackedPix[I] := PackedPix[I] or (Cardinal(Idx) shl ((X and ((1 shl WB) - 1)) * BPP));
      end;
    for I := 0 to High(PackedPix) do
      PackedPix[I] := $FF000000 or (PackedPix[I] shl 8);
    BWPut(BW, 0, 1);
    EncodeImageData(BW, PackedPix, PW, H, True);
  end
  else
  begin
    (* predictor modes chosen with a cheap cost, then refined with an
       entropy estimate; subtract-green only when it lowers the estimate *)
    if N >= 1 shl 20 then Bits := 5 else Bits := 4;
    if (W <= 16) and (H <= 16) then Bits := 2;
    if N >= 1 shl 18 then Step := 2 else Step := 1;
    AbsCostTable(T);
    ChooseModes(Argb, W, H, Bits, Step, T, Modes);
    Residuals(Argb, W, H, Bits, Modes, Work);
    EntropyCostTable(Work, T);
    CostPlain := ChooseModes(Argb, W, H, Bits, Step, T, Modes);
    Green := SubtractGreen(Argb);
    AbsCostTable(T);
    ChooseModes(Green, W, H, Bits, Step, T, GModes);
    Residuals(Green, W, H, Bits, GModes, Work);
    EntropyCostTable(Work, T);
    CostGreen := ChooseModes(Green, W, H, Bits, Step, T, GModes);
    if CostGreen < CostPlain then
    begin
      BWPut(BW, 1, 1);
      BWPut(BW, 2, 2);
      Modes := GModes;
    end
    else
      Green := Argb;
    GModes := nil;
    Residuals(Green, W, H, Bits, Modes, Work);
    Green := nil;
    BWPut(BW, 1, 1);
    BWPut(BW, 0, 2);
    BWPut(BW, Bits - 2, 3);
    EncodeImageData(BW, Modes, DivRoundUp(W, 1 shl Bits), DivRoundUp(H, 1 shl Bits), False);
    BWPut(BW, 0, 1);
    EncodeImageData(BW, Work, W, H, True);
  end;
end;

function VP8LEncode(const Argb: TWebPArgbArray; W, H: Integer): TBytes;
var
  BW: TBitWriter;
  I: Integer;
  HasAlpha: Boolean;
begin
  if (W < 1) or (H < 1) or (W > VP8LMaxDim) or (H > VP8LMaxDim) then
    Fail('image size not supported by WebP (max 16384 x 16384)');
  HasAlpha := False;
  for I := 0 to W * H - 1 do
    if Argb[I] shr 24 <> 255 then
    begin
      HasAlpha := True;
      Break;
    end;
  FillChar(BW, SizeOf(BW), 0);
  BWPut(BW, $2F, 8);
  BWPut(BW, W - 1, 14);
  BWPut(BW, H - 1, 14);
  BWPut(BW, Ord(HasAlpha), 1);
  BWPut(BW, 0, 3);
  EncodeBody(BW, Argb, W, H);
  Result := BWFinish(BW);
end;

function VP8LEncodeStream(const Argb: TWebPArgbArray; W, H: Integer): TBytes;
var
  BW: TBitWriter;
begin
  if (W < 1) or (H < 1) or (W > VP8LMaxDim) or (H > VP8LMaxDim) then
    Fail('image size not supported by WebP (max 16384 x 16384)');
  FillChar(BW, SizeOf(BW), 0);
  EncodeBody(BW, Argb, W, H);
  Result := BWFinish(BW);
end;

end.
