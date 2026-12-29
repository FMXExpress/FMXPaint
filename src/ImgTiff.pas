unit ImgTiff;

(*
  FMXPaint - native TIFF reader/writer (no external libraries).

  Read:
    - Intel (II) and Motorola (MM) byte order, classic TIFF (not BigTIFF)
    - strips and tiles, chunky and planar sample layout
    - compression: none, PackBits, LZW and Deflate (ImgZlib), with the
      horizontal predictor 2 for 8 and 16 bit samples
    - photometric: min-is-white / min-is-black 1/2/4/8/16 bit, RGB 8/16 bit,
      palette 1/2/4/8 bit, CMYK 8/16 bit (naive conversion), extra alpha
      sample (associated alpha is un-premultiplied, unassociated used as is)
    - every page becomes one object named 'Page N'; pages after the first
      are hidden (like GIF frames). Reduced-resolution pages (thumbnails)
      are skipped. Resolution tags set the document DPI.
    - 16-bit and 32-bit floating point samples (float: 0..1, clipped;
      predictor 3 too) keep 16 bits per channel through LoadTiffDoc (the
      registered loader): the document opens at 16 bits per channel
      (ImgHiBit). LoadTiff itself returns an 8-bit document (high byte).
  Write:
    - 8 bit RGB, or RGBA with unassociated alpha when the image has any
      transparency (16 bits per channel for a 16-bit document unless
      TiffSave8 is set); uncompressed, LZW or Deflate (+ horizontal predictor),
      or PackBits
    - one flattened page (default), or one page per object raster

  All parsing works on an in-memory copy with bounds-checked reads; corrupt
  input raises EImgFormat only.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgFile, ImgHiBit;

const
  TiffCompNone = 1;
  TiffCompLZW = 5;
  TiffCompDeflate = 8;
  TiffCompPackBits = 32773;

(* Reads a whole TIFF (all pages) from the current position of S. *)
function LoadTiff(S: TStream): TImgDocument;
(* hibit: the same, but pages with more than 8 bits per sample keep 16 bits
   (the document is 16-bit when any page has them) *)
function LoadTiff16(S: TStream): TImgDocument;

var
  (* True: SaveTiff writes 8 bits per channel even for a 16-bit document *)
  TiffSave8: Boolean = False;

(* MultiPage = False: one flattened page (the composite).
   MultiPage = True: every object's own raster becomes a page, bottom object
   first; with FlattenedFirstPage the composite is written as page 1 first.
   Compression: TiffCompNone, TiffCompLZW or TiffCompDeflate (both with the
   horizontal predictor) or TiffCompPackBits. *)
procedure SaveTiff(Doc: TImgDocument; S: TStream; MultiPage: Boolean;
  Compression: Integer; FlattenedFirstPage: Boolean = False);

(* registry entry points: single flattened page, LZW *)
function LoadTiffDoc(S: TStream): TImgDocument;
procedure SaveTiffDoc(Doc: TImgDocument; S: TStream);
function IsTiffHeader(const Header: TBytes): Boolean;

(* --- colour management: the 8-bit C,M,Y,K samples (0 = no ink) of the
   first CMYK page read by the last LoadTiff on this thread, so ImgIccIO can
   convert them with the file's CMYK profile instead of the naive formula.
   The consumer clears it. --- *)
threadvar
  TiffLastCmyk: TBytes;

(* True when the Deflate codec (ImgZlib) is compiled in (always, currently) *)
function TiffDeflateSupported: Boolean;

(* TIFF-flavour LZW (MSB first, early change), exposed for tests.
   Decode always returns exactly ExpectedSize bytes (zero padded). *)
function TiffLZWEncode(const Src: TBytes; Count: Integer): TBytes;
function TiffLZWDecode(const Src: TBytes; SrcPos, SrcLen, ExpectedSize: Integer): TBytes;

implementation

uses
  ImgZlib, ImgAdjust, (* ImgAdjust: adjustment layers *)
  ImgLayers; (* layers: groups, masks, clipping on multi-page TIFF *)

type
  TInt64Array = array of Int64;
  TByteBufs = array of TBytes;

const
  MaxPages = 4096;
  MaxTileDim = 65536;

procedure Fail(const Msg: string);
begin
  raise EImgFormat.Create('TIFF: ' + Msg);
end;

function TiffDeflateSupported: Boolean;
begin
  Result := True;
end;

(* ====================================================================== *)
(* LZW                                                                    *)
(* ====================================================================== *)

function TiffLZWDecode(const Src: TBytes; SrcPos, SrcLen, ExpectedSize: Integer): TBytes;
var
  Prefix: array[0..4095] of Integer;
  Suffix: array[0..4095] of Byte;
  First: array[0..4095] of Byte;
  Lens: array[0..4095] of Integer;
  BitBuf: Cardinal;
  BitCnt, P, PEnd, Width, Next, Code, Old, OutPos, I, C, WPos: Integer;
  Outb: TBytes;

  function ReadCode: Integer;
  begin
    while BitCnt < Width do
    begin
      if P >= PEnd then Exit(257); (* out of data: behave as end of information *)
      BitBuf := ((BitBuf shl 8) or Src[P]) and $FFFFFF;
      Inc(P);
      Inc(BitCnt, 8);
    end;
    Result := (BitBuf shr (BitCnt - Width)) and ((1 shl Width) - 1);
    Dec(BitCnt, Width);
  end;

  procedure OutputCode(Cd: Integer);
  begin
    WPos := OutPos + Lens[Cd] - 1;
    C := Cd;
    while C >= 0 do
    begin
      if WPos < ExpectedSize then Outb[WPos] := Suffix[C];
      Dec(WPos);
      C := Prefix[C];
    end;
    Inc(OutPos, Lens[Cd]);
  end;

  procedure AddEntry(PrefixCode: Integer; Ch: Byte);
  begin
    if Next >= 4096 then Exit;
    Prefix[Next] := PrefixCode;
    Suffix[Next] := Ch;
    First[Next] := First[PrefixCode];
    Lens[Next] := Lens[PrefixCode] + 1;
    Inc(Next);
    if (Next >= (1 shl Width) - 1) and (Width < 12) then Inc(Width);
  end;

begin
  Outb := nil;
  if ExpectedSize < 0 then ExpectedSize := 0;
  SetLength(Outb, ExpectedSize);
  if ExpectedSize > 0 then FillChar(Outb[0], ExpectedSize, 0);
  Result := Outb;
  if (SrcPos < 0) or (SrcLen <= 0) or (SrcPos >= Length(Src)) then Exit;
  PEnd := Min(Int64(SrcPos) + SrcLen, Length(Src));
  P := SrcPos;
  if (PEnd - P >= 2) and (Src[P] = 0) and ((Src[P + 1] and 1) = 1) then
    Fail('old-style (pre-6.0) LZW compression is not supported');
  for I := 0 to 255 do
  begin
    Prefix[I] := -1;
    Suffix[I] := I;
    First[I] := I;
    Lens[I] := 1;
  end;
  for I := 256 to 4095 do
  begin
    Prefix[I] := -1;
    Suffix[I] := 0;
    First[I] := 0;
    Lens[I] := 1;
  end;
  BitBuf := 0;
  BitCnt := 0;
  Width := 9;
  Next := 258;
  Old := -1;
  OutPos := 0;
  while OutPos < ExpectedSize do
  begin
    Code := ReadCode;
    if Code = 257 then Break;
    if Code = 256 then
    begin
      Width := 9;
      Next := 258;
      Code := ReadCode;
      if Code = 257 then Break;
      if Code > 255 then Fail('corrupt LZW data');
      OutputCode(Code);
      Old := Code;
      Continue;
    end;
    if Old < 0 then
    begin
      if Code > 255 then Fail('corrupt LZW data');
      OutputCode(Code);
      Old := Code;
      Continue;
    end;
    if Code < Next then
    begin
      OutputCode(Code);
      AddEntry(Old, First[Code]);
    end
    else if Code = Next then
    begin
      AddEntry(Old, First[Old]);
      OutputCode(Code);
    end
    else
      Fail('corrupt LZW data');
    Old := Code;
  end;
end;

function TiffLZWEncode(const Src: TBytes; Count: Integer): TBytes;
const
  HashSize = 8192;
var
  HKey: array[0..HashSize - 1] of Integer;
  HVal: array[0..HashSize - 1] of Integer;
  OutLen, Width, Next, W, I, C, Key, H: Integer;
  BitBuf: Cardinal;
  BitCnt: Integer;
  Found: Boolean;
  Outb: TBytes;

  procedure PutByte(B: Byte);
  begin
    if OutLen >= Length(Outb) then SetLength(Outb, Length(Outb) * 2 + 64);
    Outb[OutLen] := B;
    Inc(OutLen);
  end;

  procedure Emit(Code: Integer);
  begin
    BitBuf := (BitBuf shl Width) or Cardinal(Code);
    Inc(BitCnt, Width);
    while BitCnt >= 8 do
    begin
      PutByte((BitBuf shr (BitCnt - 8)) and $FF);
      Dec(BitCnt, 8);
    end;
    BitBuf := BitBuf and ((Cardinal(1) shl BitCnt) - 1);
  end;

  procedure ResetTable;
  var
    J: Integer;
  begin
    for J := 0 to HashSize - 1 do HKey[J] := -1;
    Width := 9;
    Next := 258;
  end;

begin
  Outb := nil;
  SetLength(Outb, Count div 2 + 64);
  for I := 0 to HashSize - 1 do HVal[I] := 0;
  OutLen := 0;
  BitBuf := 0;
  BitCnt := 0;
  Width := 9;
  ResetTable;
  Emit(256);
  if Count > 0 then
  begin
    W := Src[0];
    for I := 1 to Count - 1 do
    begin
      C := Src[I];
      Key := (W shl 8) or C;
      H := ((C shl 4) xor W) and (HashSize - 1);
      Found := False;
      while HKey[H] >= 0 do
      begin
        if HKey[H] = Key then
        begin
          Found := True;
          Break;
        end;
        H := (H + 1) and (HashSize - 1);
      end;
      if Found then
        W := HVal[H]
      else
      begin
        Emit(W);
        HKey[H] := Key;
        HVal[H] := Next;
        Inc(Next);
        if Next = 4094 then
        begin
          Emit(256);
          ResetTable;
        end
        else if (Next > (1 shl Width) - 1) and (Width < 12) then
          Inc(Width);
        W := C;
      end;
    end;
    Emit(W);
    Inc(Next);
    if (Next > (1 shl Width) - 1) and (Width < 12) then Inc(Width);
  end;
  Emit(257);
  if BitCnt > 0 then PutByte((BitBuf shl (8 - BitCnt)) and $FF);
  SetLength(Outb, OutLen);
  Result := Outb;
end;

(* ====================================================================== *)
(* PackBits                                                               *)
(* ====================================================================== *)

procedure PackBitsDec(const Src: TBytes; SrcPos, SrcEnd: Integer; var Dest: TBytes; Expected: Integer);
var
  P, OutPos, N, Cnt: Integer;
  V: Byte;
begin
  P := SrcPos;
  OutPos := 0;
  while (OutPos < Expected) and (P < SrcEnd) do
  begin
    N := Src[P];
    Inc(P);
    if N < 128 then
    begin
      Cnt := Min(N + 1, Min(SrcEnd - P, Expected - OutPos));
      if Cnt > 0 then Move(Src[P], Dest[OutPos], Cnt);
      Inc(P, N + 1);
      Inc(OutPos, Cnt);
    end
    else if N > 128 then
    begin
      if P >= SrcEnd then Break;
      V := Src[P];
      Inc(P);
      Cnt := Min(257 - N, Expected - OutPos);
      FillChar(Dest[OutPos], Cnt, V);
      Inc(OutPos, Cnt);
    end;
  end;
end;

procedure PackBitsEncRow(const Src: TBytes; Start, Count: Integer; Dst: TStream);
var
  I, J, Run, Lit: Integer;
  B: Byte;
begin
  I := Start;
  while I < Start + Count do
  begin
    Run := 1;
    while (I + Run < Start + Count) and (Run < 128) and (Src[I + Run] = Src[I]) do Inc(Run);
    if Run >= 3 then
    begin
      B := 257 - Run;
      Dst.WriteBuffer(B, 1);
      Dst.WriteBuffer(Src[I], 1);
      Inc(I, Run);
    end
    else
    begin
      Lit := 0;
      J := I;
      while (J < Start + Count) and (Lit < 128) do
      begin
        if (J + 2 < Start + Count) and (Src[J] = Src[J + 1]) and (Src[J] = Src[J + 2]) then Break;
        Inc(J);
        Inc(Lit);
      end;
      B := Lit - 1;
      Dst.WriteBuffer(B, 1);
      Dst.WriteBuffer(Src[I], Lit);
      Inc(I, Lit);
    end;
  end;
end;

(* ====================================================================== *)
(* reader                                                                 *)
(* ====================================================================== *)

type
  TTiffFile = record
    D: TBytes;
    Len: Int64;
    BE: Boolean;
  end;

  TTiffEntry = record
    Tag, Typ: Cardinal;
    Count: Int64;
    ValOfs: Int64;
    Valid: Boolean;
  end;

  TTiffPage = record
    W, H, BPS, SPP, Comp, Photo, Planar, Predictor, FillOrder: Integer;
    RowsPerStrip: Integer;
    TileW, TileH: Integer;
    Tiled: Boolean;
    Offsets, Counts, ExtraSamples, ColorMap: TInt64Array;
    HasExtra: Boolean;
    SampleFormat: Integer;
    XRes: Double;
    ResUnit: Integer;
    SubfileType: Int64;
  end;
  TTiffPageArray = array of TTiffPage;

function RdU8(const F: TTiffFile; Ofs: Int64): Cardinal;
begin
  if (Ofs < 0) or (Ofs + 1 > F.Len) then Fail('unexpected end of file');
  Result := F.D[Ofs];
end;

function RdU16(const F: TTiffFile; Ofs: Int64): Cardinal;
begin
  if (Ofs < 0) or (Ofs + 2 > F.Len) then Fail('unexpected end of file');
  if F.BE then
    Result := (Cardinal(F.D[Ofs]) shl 8) or F.D[Ofs + 1]
  else
    Result := F.D[Ofs] or (Cardinal(F.D[Ofs + 1]) shl 8);
end;

function RdU32(const F: TTiffFile; Ofs: Int64): Cardinal;
begin
  if (Ofs < 0) or (Ofs + 4 > F.Len) then Fail('unexpected end of file');
  if F.BE then
    Result := (Cardinal(F.D[Ofs]) shl 24) or (Cardinal(F.D[Ofs + 1]) shl 16) or
      (Cardinal(F.D[Ofs + 2]) shl 8) or F.D[Ofs + 3]
  else
    Result := F.D[Ofs] or (Cardinal(F.D[Ofs + 1]) shl 8) or
      (Cardinal(F.D[Ofs + 2]) shl 16) or (Cardinal(F.D[Ofs + 3]) shl 24);
end;

function TypeSize(Typ: Cardinal): Integer;
begin
  case Typ of
    1, 2, 6, 7: Result := 1;
    3, 8: Result := 2;
    4, 9, 11, 13: Result := 4;
    5, 10, 12: Result := 8;
  else
    Result := 0;
  end;
end;

function ReadEntry(const F: TTiffFile; Ofs: Int64): TTiffEntry;
var
  Total: Int64;
begin
  Result.Tag := RdU16(F, Ofs);
  Result.Typ := RdU16(F, Ofs + 2);
  Result.Count := RdU32(F, Ofs + 4);
  Total := Result.Count * TypeSize(Result.Typ);
  if Total <= 4 then
    Result.ValOfs := Ofs + 8
  else
    Result.ValOfs := RdU32(F, Ofs + 8);
  Result.Valid := (TypeSize(Result.Typ) > 0) and (Result.ValOfs + Total <= F.Len);
end;

function EntryInts(const F: TTiffFile; const E: TTiffEntry): TInt64Array;
var
  I: Integer;
  V: Cardinal;
begin
  if not E.Valid then Fail(Format('tag %d has an invalid value', [E.Tag]));
  if not ((E.Typ = 1) or (E.Typ = 3) or (E.Typ = 4) or (E.Typ = 6) or (E.Typ = 8) or
    (E.Typ = 9) or (E.Typ = 13)) then
    Fail(Format('tag %d has an unexpected type', [E.Tag]));
  Result := nil;
  SetLength(Result, E.Count);
  for I := 0 to E.Count - 1 do
    case E.Typ of
      1: Result[I] := RdU8(F, E.ValOfs + I);
      6: Result[I] := ShortInt(RdU8(F, E.ValOfs + I));
      3: Result[I] := RdU16(F, E.ValOfs + I * 2);
      8: Result[I] := SmallInt(RdU16(F, E.ValOfs + I * 2));
      9:
        begin
          V := RdU32(F, E.ValOfs + I * 4);
          Result[I] := Integer(V);
        end;
    else
      Result[I] := RdU32(F, E.ValOfs + I * 4);
    end;
end;

function EntryInt(const F: TTiffFile; const E: TTiffEntry): Int64;
var
  A: TInt64Array;
begin
  A := EntryInts(F, E);
  if Length(A) = 0 then Fail(Format('tag %d has no value', [E.Tag]));
  Result := A[0];
end;

(* clamps a tag value into Integer range *)
function EntryI(const F: TTiffFile; const E: TTiffEntry): Integer;
var
  V: Int64;
begin
  V := EntryInt(F, E);
  if V > MaxInt then Result := MaxInt
  else if V < -MaxInt then Result := -MaxInt
  else Result := V;
end;

function EntryReal(const F: TTiffFile; const E: TTiffEntry): Double;
var
  N, D: Cardinal;
begin
  Result := 0;
  if (not E.Valid) or (E.Count < 1) then Exit;
  case E.Typ of
    5, 10:
      begin
        N := RdU32(F, E.ValOfs);
        D := RdU32(F, E.ValOfs + 4);
        if E.Typ = 10 then
        begin
          if Integer(D) <> 0 then Result := Integer(N) / Integer(D);
        end
        else if D <> 0 then
          Result := N / D;
      end;
    3, 4: Result := EntryInt(F, E);
  end;
end;

procedure DefaultPage(var P: TTiffPage);
begin
  P.W := 0; P.H := 0; P.BPS := 1; P.SPP := 1; P.Comp := 1; P.Photo := -1;
  P.Planar := 1; P.Predictor := 1; P.FillOrder := 1; P.RowsPerStrip := High(Integer);
  P.TileW := 0; P.TileH := 0; P.Tiled := False;
  P.Offsets := nil; P.Counts := nil; P.ExtraSamples := nil; P.ColorMap := nil;
  P.HasExtra := False;
  P.SampleFormat := 1; P.XRes := 0; P.ResUnit := 2; P.SubfileType := 0;
end;

(* parses one IFD, returns the offset of the next one *)
function ParseIFD(const F: TTiffFile; Ofs: Int64; var P: TTiffPage): Int64;
var
  N, I, J: Integer;
  E: TTiffEntry;
  A: TInt64Array;
  TileOffs, TileCounts: TInt64Array;
begin
  DefaultPage(P);
  TileOffs := nil;
  TileCounts := nil;
  N := RdU16(F, Ofs);
  if N = 0 then Fail('empty directory');
  for I := 0 to N - 1 do
  begin
    E := ReadEntry(F, Ofs + 2 + Int64(I) * 12);
    case E.Tag of
      254: P.SubfileType := EntryInt(F, E);
      256: P.W := EntryI(F, E);
      257: P.H := EntryI(F, E);
      258:
        begin
          A := EntryInts(F, E);
          if Length(A) = 0 then Fail('missing bits per sample');
          if (A[0] < 0) or (A[0] > 64) then Fail('invalid bits per sample');
          P.BPS := A[0];
          for J := 1 to High(A) do
            if A[J] <> A[0] then Fail('mixed bits per sample are not supported');
        end;
      259: P.Comp := EntryI(F, E);
      262: P.Photo := EntryI(F, E);
      266: P.FillOrder := EntryI(F, E);
      273: P.Offsets := EntryInts(F, E);
      277: P.SPP := EntryI(F, E);
      278: P.RowsPerStrip := EntryI(F, E);
      279: P.Counts := EntryInts(F, E);
      282: P.XRes := EntryReal(F, E);
      284: P.Planar := EntryI(F, E);
      296: P.ResUnit := EntryI(F, E);
      317: P.Predictor := EntryI(F, E);
      320: P.ColorMap := EntryInts(F, E);
      322: P.TileW := EntryI(F, E);
      323: P.TileH := EntryI(F, E);
      324: TileOffs := EntryInts(F, E);
      325: TileCounts := EntryInts(F, E);
      338:
        begin
          P.ExtraSamples := EntryInts(F, E);
          P.HasExtra := True;
        end;
      339:
        begin
          A := EntryInts(F, E);
          if Length(A) > 0 then P.SampleFormat := Min(Max(A[0], 0), 1000);
        end;
    end;
  end;
  if (TileOffs <> nil) or (P.TileW > 0) then
  begin
    P.Tiled := True;
    P.Offsets := TileOffs;
    P.Counts := TileCounts;
  end;
  Result := RdU32(F, Ofs + 2 + Int64(N) * 12);
end;

procedure ReverseBits(var B: TBytes);
var
  I: Integer;
  V, R: Byte;
  K: Integer;
begin
  for I := 0 to High(B) do
  begin
    V := B[I];
    R := 0;
    for K := 0 to 7 do
      if (V and (1 shl K)) <> 0 then R := R or (1 shl (7 - K));
    B[I] := R;
  end;
end;

function DecodeChunk(const F: TTiffFile; const P: TTiffPage; Index: Integer; Expected: Integer): TBytes;
var
  Ofs, Cnt: Int64;
  Raw: TBytes;
begin
  Result := nil;
  SetLength(Result, Expected);
  if Expected > 0 then FillChar(Result[0], Expected, 0);
  if Index >= Length(P.Offsets) then Exit;
  Ofs := P.Offsets[Index];
  if (Ofs < 0) or (Ofs >= F.Len) then Exit;
  if Index < Length(P.Counts) then
    Cnt := P.Counts[Index]
  else
    Cnt := F.Len - Ofs;
  if Cnt <= 0 then Exit;
  if Cnt > F.Len - Ofs then Cnt := F.Len - Ofs;
  if P.FillOrder = 2 then
  begin
    SetLength(Raw, Cnt);
    Move(F.D[Ofs], Raw[0], Cnt);
    ReverseBits(Raw);
    Ofs := 0;
  end
  else
    Raw := F.D;
  case P.Comp of
    1: Move(Raw[Ofs], Result[0], Min(Cnt, Int64(Expected)));
    32773: PackBitsDec(Raw, Ofs, Ofs + Cnt, Result, Expected);
    5: Result := TiffLZWDecode(Raw, Ofs, Cnt, Expected);
    8, 32946:
      begin
        Result := ZDecompressBuf(Raw, Ofs, Cnt, Expected, False);
        if Length(Result) <> Expected then SetLength(Result, Expected);
      end;
  else
    Fail('unsupported compression');
  end;
end;

procedure ApplyPredictor(var B: TBytes; const P: TTiffPage; RowBytes, Rows, SamplesPerRow,
  Stride: Integer; FileBE: Boolean);
var
  R, I, Base, V, Prev, Bps, K: Integer;
  Tmp: TBytes;
begin
  if P.Predictor = 3 then
  begin
    (* hibit: floating point predictor: byte-wise horizontal differencing
       over the row, then the bytes of each sample come from Bps planes
       (most significant first); rebuilt in the file's byte order *)
    Bps := P.BPS div 8;
    SetLength(Tmp, SamplesPerRow * Bps);
    for R := 0 to Rows - 1 do
    begin
      Base := R * RowBytes;
      for I := Stride to SamplesPerRow * Bps - 1 do
        B[Base + I] := (B[Base + I] + B[Base + I - Stride]) and $FF;
      Move(B[Base], Tmp[0], SamplesPerRow * Bps);
      for I := 0 to SamplesPerRow - 1 do
        for K := 0 to Bps - 1 do
          if FileBE then B[Base + I * Bps + K] := Tmp[K * SamplesPerRow + I]
          else B[Base + I * Bps + K] := Tmp[(Bps - 1 - K) * SamplesPerRow + I];
    end;
    Exit;
  end;
  for R := 0 to Rows - 1 do
  begin
    Base := R * RowBytes;
    if P.BPS = 8 then
    begin
      for I := Stride to SamplesPerRow - 1 do
        B[Base + I] := (B[Base + I] + B[Base + I - Stride]) and $FF;
    end
    else (* 16 bit *)
    begin
      for I := Stride to SamplesPerRow - 1 do
      begin
        if FileBE then
        begin
          V := (B[Base + I * 2] shl 8) or B[Base + I * 2 + 1];
          Prev := (B[Base + (I - Stride) * 2] shl 8) or B[Base + (I - Stride) * 2 + 1];
          V := (V + Prev) and $FFFF;
          B[Base + I * 2] := V shr 8;
          B[Base + I * 2 + 1] := V and $FF;
        end
        else
        begin
          V := B[Base + I * 2] or (B[Base + I * 2 + 1] shl 8);
          Prev := B[Base + (I - Stride) * 2] or (B[Base + (I - Stride) * 2 + 1] shl 8);
          V := (V + Prev) and $FFFF;
          B[Base + I * 2] := V and $FF;
          B[Base + I * 2 + 1] := V shr 8;
        end;
      end;
    end;
  end;
end;

function DecodePageEx(const F: TTiffFile; const P: TTiffPage; Want16: Boolean;
  out Hi: TRaster16): TRaster; forward;

function DecodePage(const F: TTiffFile; const P: TTiffPage): TRaster;
var
  Hi: TRaster16;
begin
  Result := DecodePageEx(F, P, False, Hi);
end;

(* Hi: the 16-bit page when Want16 and the page has 16-bit or float
   samples (and is not a palette image), else nil *)
function DecodePageEx(const F: TTiffFile; const P: TTiffPage; Want16: Boolean;
  out Hi: TRaster16): TRaster;
var
  Planes, SppPl, BaseSamples, AlphaIdx: Integer;
  RowBytes, Total, Factor: Int64;
  Bufs: TByteBufs;
  Pl, Idx, ChunkW, ChunkRows, ChunkRowBytes, Expected, Y, X, S, R0, RowsHere: Integer;
  Across, Down, DestOfs, CopyLen: Int64;
  TX, TY: Integer;
  PerPlane: Int64;
  Chunk: TBytes;
  Smp: array[0..15] of Integer;
  Assoc, HasAlpha: Boolean;
  NColors: Integer;
  Px: TPixel;
  C, M, Ye, K, G, A: Integer;
  Line: PPixelArray;
  Cmyk: TBytes; (* colour management *)
  IsFloat: Boolean;
  S16: array[0..15] of Integer;
  A16, G16, C16, M16, Y16, K16: Integer;
  Line16: PPixel16Array;

  function RawSample(Plane, Row, SampleIdx: Integer): Integer;
  var
    BitPos: Int64;
    Bt: Integer;
  begin
    case P.BPS of
      8: Result := Bufs[Plane][Int64(Row) * RowBytes + SampleIdx];
      32:
        begin
          BitPos := Int64(Row) * RowBytes + SampleIdx * 4;
          if F.BE then
            Result := Integer((Cardinal(Bufs[Plane][BitPos]) shl 24) or (Cardinal(Bufs[Plane][BitPos + 1]) shl 16) or
              (Cardinal(Bufs[Plane][BitPos + 2]) shl 8) or Cardinal(Bufs[Plane][BitPos + 3]))
          else
            Result := Integer(Cardinal(Bufs[Plane][BitPos]) or (Cardinal(Bufs[Plane][BitPos + 1]) shl 8) or
              (Cardinal(Bufs[Plane][BitPos + 2]) shl 16) or (Cardinal(Bufs[Plane][BitPos + 3]) shl 24));
        end;
      16:
        begin
          BitPos := Int64(Row) * RowBytes + SampleIdx * 2;
          if F.BE then
            Result := (Bufs[Plane][BitPos] shl 8) or Bufs[Plane][BitPos + 1]
          else
            Result := Bufs[Plane][BitPos] or (Bufs[Plane][BitPos + 1] shl 8);
        end;
    else
      begin
        BitPos := Int64(SampleIdx) * P.BPS;
        Bt := Bufs[Plane][Int64(Row) * RowBytes + BitPos div 8];
        Result := (Bt shr (8 - P.BPS - (BitPos mod 8))) and ((1 shl P.BPS) - 1);
      end;
    end;
  end;

  (* hibit: any sample to 16 bits; 32-bit samples are IEEE floats 0..1 *)
  function Scale16(V: Integer): Integer;
  var
    Bits: Cardinal;
    Fl: Single;
  begin
    case P.BPS of
      1: Scale16 := V * 65535;
      2: Scale16 := V * 21845;
      4: Scale16 := V * 4369;
      8: Scale16 := V * 257;
      32:
        begin
          Bits := Cardinal(V);
          Move(Bits, Fl, 4);
          if not (Fl > 0) then Scale16 := 0 (* also NaN *)
          else if Fl >= 1 then Scale16 := 65535
          else Scale16 := Trunc(Fl * 65535 + 0.5);
        end;
    else
      Scale16 := V;
    end;
  end;

  function Unmul16(Cc, Aa: Integer): Integer;
  begin
    if Aa = 0 then Unmul16 := 0
    else Unmul16 := Min(65535, (Int64(Cc) * 65535 + Aa div 2) div Aa);
  end;

  function Scale8(V: Integer): Integer;
  begin
    if P.BPS = 32 then
    begin
      Scale8 := To8(Scale16(V));
      Exit;
    end;
    case P.BPS of
      1: Result := V * 255;
      2: Result := V * 85;
      4: Result := V * 17;
      16: Result := V shr 8;
    else
      Result := V;
    end;
  end;

  function Unmul(Cc, Aa: Integer): Byte;
  begin
    if Aa = 0 then Result := 0
    else Result := Min(255, (Cc * 255 + Aa div 2) div Aa);
  end;

begin
  if (P.W <= 0) or (P.H <= 0) then Fail('invalid image size');
  if (P.W > MaxImageDim) or (P.H > MaxImageDim) then
    Fail(Format('image too large (%d x %d)', [P.W, P.H]));
  Hi := nil;
  IsFloat := P.SampleFormat = 3;
  if IsFloat and (P.BPS <> 32) then Fail('only 32-bit floating point samples are supported');
  if (not IsFloat) and (P.BPS = 32) then Fail('32-bit integer samples are not supported');
  if not ((P.BPS = 1) or (P.BPS = 2) or (P.BPS = 4) or (P.BPS = 8) or (P.BPS = 16) or (P.BPS = 32)) then Fail(Format('%d bits per sample is not supported', [P.BPS]));
  if (P.SPP < 1) or (P.SPP > 16) then Fail('invalid samples per pixel');
  if (P.SampleFormat <> 1) and (P.SampleFormat <> 4) and not IsFloat then
    Fail('only unsigned integer and floating point samples are supported');
  case P.Comp of
    1, 5, 8, 32773, 32946: ;
    6, 7: Fail('JPEG-compressed TIFF is not supported');
    2, 3, 4: Fail('CCITT fax compression is not supported');
  else
    Fail(Format('compression %d is not supported', [P.Comp]));
  end;
  if (P.Predictor <> 1) and (P.Predictor <> 2) and not ((P.Predictor = 3) and IsFloat) then
    Fail('only the horizontal predictor is supported');
  if (P.Predictor = 2) and (P.BPS <> 8) and (P.BPS <> 16) then Fail('predictor needs 8 or 16 bit samples');
  if (P.Planar <> 1) and (P.Planar <> 2) then Fail('invalid planar configuration');

  case P.Photo of
    0, 1: BaseSamples := 1;
    2: BaseSamples := 3;
    3: BaseSamples := 1;
    5: BaseSamples := 4;
    6: Fail('YCbCr TIFF is not supported');
  else
    Fail(Format('photometric interpretation %d is not supported', [P.Photo]));
  end;
  if P.SPP < BaseSamples then Fail('too few samples per pixel');
  if (P.Photo = 2) and (P.BPS < 8) then Fail('RGB needs 8 or 16 bits per sample');
  NColors := 0;
  if P.Photo = 3 then
  begin
    if P.BPS > 8 then Fail('palette images need at most 8 bits per sample');
    NColors := 1 shl P.BPS;
    if Length(P.ColorMap) < 3 * NColors then Fail('missing or short colour map');
  end;
  HasAlpha := False;
  Assoc := False;
  AlphaIdx := BaseSamples;
  if P.SPP > BaseSamples then
  begin
    if not P.HasExtra then
      HasAlpha := True
    else if Length(P.ExtraSamples) > 0 then
    begin
      HasAlpha := (P.ExtraSamples[0] = 1) or (P.ExtraSamples[0] = 2);
      Assoc := P.ExtraSamples[0] = 1;
    end;
  end;

  if P.Planar = 2 then
  begin
    Planes := P.SPP;
    SppPl := 1;
  end
  else
  begin
    Planes := 1;
    SppPl := P.SPP;
  end;
  RowBytes := (P.W * SppPl * P.BPS + 7) div 8;
  Total := RowBytes * P.H * Planes;
  if Total > MaxInt - 64 then Fail('image data too large');
  case P.Comp of
    1: Factor := 2;
    32773: Factor := 130;
  else
    Factor := 1100;
  end;
  if (Total > 64 * 1024 * 1024) and (Total > (F.Len + 64) * Factor) then
    Fail('image size is implausible for the amount of data');
  if Length(P.Offsets) = 0 then Fail('missing image data offsets');

  SetLength(Bufs, Planes);
  for Pl := 0 to Planes - 1 do
  begin
    SetLength(Bufs[Pl], RowBytes * P.H);
    if RowBytes * P.H > 0 then FillChar(Bufs[Pl][0], RowBytes * P.H, 0);
  end;

  if P.Tiled then
  begin
    if (P.TileW <= 0) or (P.TileH <= 0) or (P.TileW > MaxTileDim) or (P.TileH > MaxTileDim) then
      Fail('invalid tile size');
    if (P.TileW * SppPl * P.BPS) mod 8 <> 0 then Fail('tile width is not byte aligned');
    ChunkRowBytes := (P.TileW * SppPl * P.BPS) div 8;
    if Int64(ChunkRowBytes) * P.TileH > 256 * 1024 * 1024 then Fail('tiles too large');
    Across := (P.W + P.TileW - 1) div P.TileW;
    Down := (P.H + P.TileH - 1) div P.TileH;
    PerPlane := Across * Down;
    if PerPlane * Planes > 16 * 1024 * 1024 then Fail('too many tiles');
    ChunkW := P.TileW;
    ChunkRows := P.TileH;
    Expected := ChunkRowBytes * ChunkRows;
    for Pl := 0 to Planes - 1 do
      for TY := 0 to Down - 1 do
        for TX := 0 to Across - 1 do
        begin
          Idx := Pl * PerPlane + TY * Across + TX;
          if Idx >= Length(P.Offsets) then Continue;
          Chunk := DecodeChunk(F, P, Idx, Expected);
          if P.Predictor >= 2 then
            ApplyPredictor(Chunk, P, ChunkRowBytes, ChunkRows, ChunkW * SppPl, SppPl, F.BE);
          DestOfs := (TX * P.TileW * SppPl * P.BPS) div 8;
          CopyLen := Min(Int64(ChunkRowBytes), RowBytes - DestOfs);
          if CopyLen <= 0 then Continue;
          for R0 := 0 to ChunkRows - 1 do
          begin
            Y := TY * P.TileH + R0;
            if Y >= P.H then Break;
            Move(Chunk[Int64(R0) * ChunkRowBytes], Bufs[Pl][Int64(Y) * RowBytes + DestOfs], CopyLen);
          end;
        end;
  end
  else
  begin
    ChunkRows := P.RowsPerStrip;
    if (P.RowsPerStrip <= 0) or (P.RowsPerStrip > P.H) then ChunkRows := P.H;
    PerPlane := (P.H + ChunkRows - 1) div ChunkRows;
    for Pl := 0 to Planes - 1 do
      for Idx := 0 to PerPlane - 1 do
      begin
        if Pl * PerPlane + Idx >= Length(P.Offsets) then Break;
        RowsHere := Min(ChunkRows, P.H - Idx * ChunkRows);
        Expected := RowBytes * RowsHere;
        Chunk := DecodeChunk(F, P, Pl * PerPlane + Idx, Expected);
        if P.Predictor >= 2 then
          ApplyPredictor(Chunk, P, RowBytes, RowsHere, P.W * SppPl, SppPl, F.BE);
        Move(Chunk[0], Bufs[Pl][Int64(Idx) * ChunkRows * RowBytes], Expected);
      end;
  end;

  (* colour management: keep the raw CMYK of the first CMYK page *)
  Cmyk := nil;
  if (P.Photo = 5) and (Length(TiffLastCmyk) = 0) then SetLength(Cmyk, Int64(P.W) * P.H * 4);
  Result := TRaster.Create(P.W, P.H);
  try
    if Want16 and (P.BPS >= 16) and (P.Photo <> 3) then Hi := TRaster16.Create(P.W, P.H);
    for Y := 0 to P.H - 1 do
    begin
      Line := Result.Scanline(Y);
      if Hi <> nil then Line16 := Hi.Scanline(Y) else Line16 := nil;
      for X := 0 to P.W - 1 do
      begin
        for S := 0 to Min(P.SPP, 16) - 1 do
          if Planes > 1 then
            Smp[S] := RawSample(S, Y, X)
          else
            Smp[S] := RawSample(0, Y, X * P.SPP + S);
        if HasAlpha then A := Scale8(Smp[AlphaIdx]) else A := 255;
        case P.Photo of
          0, 1:
            begin
              G := Scale8(Smp[0]);
              if P.Photo = 0 then G := 255 - G;
              if Assoc then G := Unmul(G, A);
              Px := MakePixel(G, G, G, A);
            end;
          2:
            if Assoc then
              Px := MakePixel(Unmul(Scale8(Smp[0]), A), Unmul(Scale8(Smp[1]), A),
                Unmul(Scale8(Smp[2]), A), A)
            else
              Px := MakePixel(Scale8(Smp[0]), Scale8(Smp[1]), Scale8(Smp[2]), A);
          3:
            Px := MakePixel(P.ColorMap[Smp[0]] shr 8 and $FF,
              P.ColorMap[NColors + Smp[0]] shr 8 and $FF,
              P.ColorMap[2 * NColors + Smp[0]] shr 8 and $FF, A);
        else (* 5: CMYK *)
          begin
            C := Scale8(Smp[0]); M := Scale8(Smp[1]); Ye := Scale8(Smp[2]); K := Scale8(Smp[3]);
            if Cmyk <> nil then
            begin
              Cmyk[(Int64(Y) * P.W + X) * 4] := C; Cmyk[(Int64(Y) * P.W + X) * 4 + 1] := M;
              Cmyk[(Int64(Y) * P.W + X) * 4 + 2] := Ye; Cmyk[(Int64(Y) * P.W + X) * 4 + 3] := K;
            end;
            Px := MakePixel(((255 - C) * (255 - K) + 127) div 255,
              ((255 - M) * (255 - K) + 127) div 255,
              ((255 - Ye) * (255 - K) + 127) div 255, A);
          end;
        end;
        Line^[X] := Px;
        (* ---- hibit: the same pixel at 16 bits ---- *)
        if Line16 <> nil then
        begin
          for S := 0 to Min(P.SPP, 16) - 1 do S16[S] := Scale16(Smp[S]);
          if HasAlpha then A16 := S16[AlphaIdx] else A16 := 65535;
          case P.Photo of
            0, 1:
              begin
                G16 := S16[0];
                if P.Photo = 0 then G16 := 65535 - G16;
                if Assoc then G16 := Unmul16(G16, A16);
                Line16^[X] := MakePixel16(G16, G16, G16, A16);
              end;
            2:
              if Assoc then
                Line16^[X] := MakePixel16(Unmul16(S16[0], A16), Unmul16(S16[1], A16),
                  Unmul16(S16[2], A16), A16)
              else
                Line16^[X] := MakePixel16(S16[0], S16[1], S16[2], A16);
          else (* 5: CMYK *)
            begin
              C16 := S16[0]; M16 := S16[1]; Y16 := S16[2]; K16 := S16[3];
              Line16^[X] := MakePixel16(
                (Int64(65535 - C16) * (65535 - K16) + 32767) div 65535,
                (Int64(65535 - M16) * (65535 - K16) + 32767) div 65535,
                (Int64(65535 - Y16) * (65535 - K16) + 32767) div 65535, A16);
            end;
          end;
        end;
      end;
    end;
    if Cmyk <> nil then TiffLastCmyk := Cmyk;
  except
    Result.Free;
    FreeAndNil(Hi);
    raise;
  end;
end;

function IsTiffHeader(const Header: TBytes): Boolean;
begin
  Result := (Length(Header) >= 4) and
    (((Header[0] = Ord('I')) and (Header[1] = Ord('I')) and (Header[2] = 42) and (Header[3] = 0)) or
     ((Header[0] = Ord('M')) and (Header[1] = Ord('M')) and (Header[2] = 0) and (Header[3] = 42)));
end;

function LoadTiffImpl(S: TStream; Want16: Boolean): TImgDocument; forward;

function LoadTiff(S: TStream): TImgDocument;
begin
  Result := LoadTiffImpl(S, False);
end;

function LoadTiff16(S: TStream): TImgDocument;
begin
  Result := LoadTiffImpl(S, True);
end;

function LoadTiffImpl(S: TStream; Want16: Boolean): TImgDocument;
var
  F: TTiffFile;
  N: Int64;
  Ofs: Int64;
  Pages: TTiffPageArray;
  Visited: TInt64Array;
  I, J, Cnt, Full, PageNo: Integer;
  Seen: Boolean;
  R: TRaster;
  Obj: TImgObject;
  DPI: Double;
  Hi: TRaster16;
  His: array of TRaster16;  (* hibit: per object, nil = 8-bit page *)
  Any16: Boolean;
begin
  TiffLastCmyk := nil; (* colour management *)
  His := nil;
  Hi := nil;
  N := S.Size - S.Position;
  if N < 8 then Fail('file too short');
  if N > MaxInt - 16 then Fail('file too large');
  SetLength(F.D, N);
  S.ReadBuffer(F.D[0], N);
  F.Len := N;
  if (F.D[0] = Ord('I')) and (F.D[1] = Ord('I')) then F.BE := False
  else if (F.D[0] = Ord('M')) and (F.D[1] = Ord('M')) then F.BE := True
  else Fail('not a TIFF file');
  if RdU16(F, 2) = 43 then Fail('BigTIFF is not supported');
  if RdU16(F, 2) <> 42 then Fail('not a TIFF file');
  Ofs := RdU32(F, 4);
  Cnt := 0;
  SetLength(Pages, 0);
  SetLength(Visited, 0);
  while (Ofs <> 0) and (Cnt < MaxPages) do
  begin
    Seen := False;
    for J := 0 to High(Visited) do
      if Visited[J] = Ofs then Seen := True;
    if Seen then Break;
    SetLength(Visited, Length(Visited) + 1);
    Visited[High(Visited)] := Ofs;
    SetLength(Pages, Cnt + 1);
    if Cnt = 0 then
      Ofs := ParseIFD(F, Ofs, Pages[Cnt])
    else
    begin
      (* a damaged later directory ends the page list *)
      try
        Ofs := ParseIFD(F, Ofs, Pages[Cnt]);
      except
        on EImgFormat do
        begin
          SetLength(Pages, Cnt);
          Break;
        end;
      end;
    end;
    Inc(Cnt);
  end;
  if Length(Pages) = 0 then Fail('no image directory');
  Full := 0;
  for I := 0 to High(Pages) do
    if (Pages[I].SubfileType and 1) = 0 then Inc(Full);

  Result := nil;
  PageNo := 0;
  try
    for I := 0 to High(Pages) do
    begin
      if (Full > 0) and ((Pages[I].SubfileType and 1) <> 0) then Continue;
      if Result = nil then
        R := DecodePageEx(F, Pages[I], Want16, Hi)
      else
      begin
        try
          R := DecodePageEx(F, Pages[I], Want16, Hi);
        except
          on EImgFormat do Break; (* keep the pages read so far *)
        end;
      end;
      Inc(PageNo);
      SetLength(His, Length(His) + 1);
      His[High(His)] := Hi;
      Hi := nil;
      try
        if Result = nil then
        begin
          Result := TImgDocument.Create(R.Width, R.Height, clTransparentPx);
          Result[0].Raster.Assign(R);
          Result[0].Name := 'Page 1';
          DPI := Pages[I].XRes;
          if Pages[I].ResUnit = 3 then DPI := DPI * 2.54;
          if (Pages[I].ResUnit <> 1) and (DPI >= 1) and (DPI <= 100000) then
            Result.DPI := Round(DPI);
        end
        else
        begin
          Obj := TImgObject.Create('Page ' + IntToStr(PageNo), 0, 0);
          Obj.Raster.Assign(R);
          Obj.Visible := False;
          Result.ActiveIndex := Result.Count - 1;
          Result.AddObject(Obj);
        end;
      finally
        R.Free;
      end;
    end;
    if Result = nil then Fail('no readable page');
    (* ---- hibit: any 16-bit page makes a 16-bit document ---- *)
    Any16 := False;
    for I := 0 to High(His) do
      if His[I] <> nil then Any16 := True;
    if Any16 then
    begin
      Result.BitDepth := 16;
      for I := 0 to Min(High(His), Result.Count - 1) do
        if His[I] <> nil then
        begin
          Result[I].Hi := His[I];
          His[I] := nil;
          HiUpdateProxy(Result[I]);
        end;
      Result.SyncHi; (* widens the 8-bit pages *)
    end;
    for I := 0 to High(His) do FreeAndNil(His[I]);
    Result.ActiveIndex := 0;
    Result.Modified := False;
  except
    for I := 0 to High(His) do FreeAndNil(His[I]);
    Result.Free;
    raise;
  end;
end;

function LoadTiffDoc(S: TStream): TImgDocument;
begin
  try
    Result := LoadTiff16(S);
  except
    on E: EOutOfMemory do raise EImgFormat.Create('TIFF: image too large for memory');
  end;
end;

(* ====================================================================== *)
(* writer                                                                 *)
(* ====================================================================== *)

type
  TTagOut = record
    Tag, Typ: Word;
    Count: Cardinal;
    Value: Cardinal; (* inline value or offset *)
  end;
  TTagOutArray = array of TTagOut;

procedure MW16(M: TStream; V: Cardinal);
var
  A: array[0..1] of Byte;
begin
  A[0] := V and $FF;
  A[1] := (V shr 8) and $FF;
  M.WriteBuffer(A, 2);
end;

procedure MW32(M: TStream; V: Cardinal);
var
  A: array[0..3] of Byte;
begin
  A[0] := V and $FF;
  A[1] := (V shr 8) and $FF;
  A[2] := (V shr 16) and $FF;
  A[3] := (V shr 24) and $FF;
  M.WriteBuffer(A, 4);
end;

procedure Align2(M: TStream);
var
  Z: Byte;
begin
  Z := 0;
  if (M.Position and 1) <> 0 then M.WriteBuffer(Z, 1);
end;

procedure AddTag(var Tags: TTagOutArray; Tag, Typ: Word; Count, Value: Cardinal);
var
  N: Integer;
begin
  N := Length(Tags);
  SetLength(Tags, N + 1);
  Tags[N].Tag := Tag;
  Tags[N].Typ := Typ;
  Tags[N].Count := Count;
  Tags[N].Value := Value;
end;

function HasTransparency(R: TRaster): Boolean;
var
  I: Integer;
begin
  for I := 0 to R.Width * R.Height - 1 do
    if R.Data[I].A <> 255 then Exit(True);
  Result := False;
end;

(* R16 <> nil: write that 16-bit raster instead of R (hibit) *)
procedure WritePage(M: TMemoryStream; R: TRaster; Compression, DPI: Integer;
  const PageName: string; PageNo, PageTotal: Integer; var NextPtrPos: Int64;
  R16: TRaster16 = nil);
var
  SPP, RowBytes, RPS, NStrips, St, Y, X, Y0, Rows, I, Base: Integer;
  Buf, Enc: TBytes;
  Offs, Counts: array of Cardinal;
  Line: PPixelArray;
  Tags: TTagOutArray;
  BpsOfs, OffsOfs, CountsOfs, XResOfs, YResOfs, NameOfs, IfdOfs: Cardinal;
  NameBytes: TBytes;
  Save: Int64;
  J, K: Integer;
  T: TTagOut;
  Bits, PW, PH, V: Integer;
  Line16: PPixel16Array;
begin
  (* ---- hibit: 16-bit pages ---- *)
  if R16 <> nil then
  begin
    PW := R16.Width;
    PH := R16.Height;
    Bits := 16;
    SPP := 3;
    for I := 0 to PW * PH - 1 do
      if R16.Data[I].A <> 65535 then
      begin
        SPP := 4;
        Break;
      end;
  end
  else
  begin
    PW := R.Width;
    PH := R.Height;
    Bits := 8;
    if HasTransparency(R) then SPP := 4 else SPP := 3;
  end;
  if (PW <= 0) or (PH <= 0) then Fail('cannot save an empty image');
  RowBytes := PW * SPP * (Bits div 8);
  RPS := Max(1, Min(PH, 65536 div RowBytes));
  NStrips := (PH + RPS - 1) div RPS;
  SetLength(Offs, NStrips);
  SetLength(Counts, NStrips);
  for St := 0 to NStrips - 1 do
  begin
    Y0 := St * RPS;
    Rows := Min(RPS, PH - Y0);
    SetLength(Buf, Rows * RowBytes);
    for Y := 0 to Rows - 1 do
    begin
      Base := Y * RowBytes;
      if R16 <> nil then
      begin
        (* little-endian 16-bit samples, predictor on whole samples *)
        Line16 := R16.Scanline(Y0 + Y);
        for X := PW - 1 downto 0 do
          for J := 0 to SPP - 1 do
          begin
            case J of
              0: V := Line16^[X].R;
              1: V := Line16^[X].G;
              2: V := Line16^[X].B;
            else
              V := Line16^[X].A;
            end;
            if ((Compression = TiffCompLZW) or (Compression = TiffCompDeflate)) and (X > 0) then
              case J of
                0: V := (V - Line16^[X - 1].R) and $FFFF;
                1: V := (V - Line16^[X - 1].G) and $FFFF;
                2: V := (V - Line16^[X - 1].B) and $FFFF;
              else
                V := (V - Line16^[X - 1].A) and $FFFF;
              end;
            Buf[Base + (X * SPP + J) * 2] := V and $FF;
            Buf[Base + (X * SPP + J) * 2 + 1] := V shr 8;
          end;
        Continue;
      end;
      Line := R.Scanline(Y0 + Y);
      for X := 0 to R.Width - 1 do
      begin
        Buf[Base + X * SPP] := Line^[X].R;
        Buf[Base + X * SPP + 1] := Line^[X].G;
        Buf[Base + X * SPP + 2] := Line^[X].B;
        if SPP = 4 then Buf[Base + X * SPP + 3] := Line^[X].A;
      end;
      if (Compression = TiffCompLZW) or (Compression = TiffCompDeflate) then
        for I := RowBytes - 1 downto SPP do
          Buf[Base + I] := (Buf[Base + I] - Buf[Base + I - SPP]) and $FF;
    end;
    Align2(M);
    Offs[St] := M.Position;
    case Compression of
      TiffCompLZW:
        begin
          Enc := TiffLZWEncode(Buf, Length(Buf));
          if Length(Enc) > 0 then M.WriteBuffer(Enc[0], Length(Enc));
        end;
      TiffCompPackBits:
        for Y := 0 to Rows - 1 do PackBitsEncRow(Buf, Y * RowBytes, RowBytes, M);
      TiffCompDeflate:
        begin
          Enc := ZCompressBuf(Buf, 0, Length(Buf), 6, False);
          if Length(Enc) > 0 then M.WriteBuffer(Enc[0], Length(Enc));
        end;
    else
      M.WriteBuffer(Buf[0], Length(Buf));
    end;
    Counts[St] := M.Position - Offs[St];
  end;

  (* out-of-line tag data *)
  Align2(M);
  BpsOfs := M.Position;
  for I := 1 to SPP do MW16(M, Bits);
  OffsOfs := 0;
  CountsOfs := 0;
  if NStrips > 1 then
  begin
    OffsOfs := M.Position;
    for I := 0 to NStrips - 1 do MW32(M, Offs[I]);
    CountsOfs := M.Position;
    for I := 0 to NStrips - 1 do MW32(M, Counts[I]);
  end;
  if DPI <= 0 then DPI := 96;
  XResOfs := M.Position;
  MW32(M, DPI); MW32(M, 1);
  YResOfs := M.Position;
  MW32(M, DPI); MW32(M, 1);
  NameOfs := 0;
  SetLength(NameBytes, 0);
  if PageName <> '' then
  begin
    SetLength(NameBytes, Length(PageName) + 1);
    for I := 1 to Length(PageName) do
      if Ord(PageName[I]) < 128 then NameBytes[I - 1] := Ord(PageName[I]) else NameBytes[I - 1] := Ord('?');
    NameBytes[High(NameBytes)] := 0;
    if Length(NameBytes) > 4 then
    begin
      NameOfs := M.Position;
      M.WriteBuffer(NameBytes[0], Length(NameBytes));
    end;
  end;

  SetLength(Tags, 0);
  if PageTotal > 1 then AddTag(Tags, 254, 4, 1, 2) else AddTag(Tags, 254, 4, 1, 0);
  AddTag(Tags, 256, 4, 1, PW);
  AddTag(Tags, 257, 4, 1, PH);
  AddTag(Tags, 258, 3, SPP, BpsOfs);
  AddTag(Tags, 259, 3, 1, Compression);
  AddTag(Tags, 262, 3, 1, 2);
  if NStrips > 1 then AddTag(Tags, 273, 4, NStrips, OffsOfs) else AddTag(Tags, 273, 4, 1, Offs[0]);
  AddTag(Tags, 277, 3, 1, SPP);
  AddTag(Tags, 278, 4, 1, RPS);
  if NStrips > 1 then AddTag(Tags, 279, 4, NStrips, CountsOfs) else AddTag(Tags, 279, 4, 1, Counts[0]);
  AddTag(Tags, 282, 5, 1, XResOfs);
  AddTag(Tags, 283, 5, 1, YResOfs);
  AddTag(Tags, 284, 3, 1, 1);
  if Length(NameBytes) > 0 then
  begin
    if Length(NameBytes) > 4 then
      AddTag(Tags, 285, 2, Length(NameBytes), NameOfs)
    else
    begin
      K := 0;
      for J := 0 to High(NameBytes) do K := K or (NameBytes[J] shl (8 * J));
      AddTag(Tags, 285, 2, Length(NameBytes), Cardinal(K));
    end;
  end;
  AddTag(Tags, 296, 3, 1, 2);
  if PageTotal > 1 then AddTag(Tags, 297, 3, 2, Cardinal(PageNo) or (Cardinal(PageTotal) shl 16));
  if (Compression = TiffCompLZW) or (Compression = TiffCompDeflate) then AddTag(Tags, 317, 3, 1, 2);
  if SPP = 4 then AddTag(Tags, 338, 3, 1, 2);
  (* tags must be sorted (they are added in order, but keep it robust) *)
  for J := 1 to High(Tags) do
  begin
    T := Tags[J];
    K := J - 1;
    while (K >= 0) and (Tags[K].Tag > T.Tag) do
    begin
      Tags[K + 1] := Tags[K];
      Dec(K);
    end;
    Tags[K + 1] := T;
  end;

  Align2(M);
  IfdOfs := M.Position;
  MW16(M, Length(Tags));
  for J := 0 to High(Tags) do
  begin
    MW16(M, Tags[J].Tag);
    MW16(M, Tags[J].Typ);
    MW32(M, Tags[J].Count);
    if (Tags[J].Typ = 3) and (Tags[J].Count = 1) then
    begin
      MW16(M, Tags[J].Value);
      MW16(M, 0);
    end
    else
      MW32(M, Tags[J].Value);
  end;
  Save := M.Position;
  MW32(M, 0);
  (* link from the previous directory (or the header) *)
  M.Position := NextPtrPos;
  MW32(M, IfdOfs);
  M.Position := Save + 4;
  NextPtrPos := Save;
end;

(* ---- adjustment layers: pages per object get them merged into the page below ---- *)
procedure SaveTiffBaked(Doc: TImgDocument; S: TStream; Compression: Integer;
  FlattenedFirstPage: Boolean);
var
  Tmp: TImgDocument;
begin
  Tmp := Doc.Clone;
  try
    BakeLayerStructure(Tmp); (* layers: groups, masks and clipping become plain pages *)
    BakeAdjustments(Tmp);
    SaveTiff(Tmp, S, True, Compression, FlattenedFirstPage);
  finally
    Tmp.Free;
  end;
end;
(* ---- end adjustment layers ---- *)

procedure SaveTiff(Doc: TImgDocument; S: TStream; MultiPage: Boolean;
  Compression: Integer; FlattenedFirstPage: Boolean);
var
  M: TMemoryStream;
  NextPtr: Int64;
  Flat: TRaster;
  I, Total, PageNo: Integer;
  Flat16: TRaster16;
  Use16: Boolean;
begin
  if (Compression <> TiffCompNone) and (Compression <> TiffCompLZW) and
    (Compression <> TiffCompPackBits) and (Compression <> TiffCompDeflate) then
    Fail(Format('cannot write compression %d', [Compression]));
  if MultiPage and (DocHasAdjustmentObjects(Doc) or Doc.HasLayerStructure or (GroupCount(Doc) > 0)) then
  begin
    SaveTiffBaked(Doc, S, Compression, FlattenedFirstPage); (* adjustment layers *)
    Exit;
  end;
  M := TMemoryStream.Create;
  try
    MW16(M, $4949);
    MW16(M, 42);
    NextPtr := 4;
    MW32(M, 0);
    if (not MultiPage) and HiDocIs16(Doc) and not TiffSave8 then
    begin
      (* hibit: one flattened 16-bit page *)
      Flat16 := HiFlattenDocument(Doc);
      try
        WritePage(M, nil, Compression, Doc.DPI, '', 0, 1, NextPtr, Flat16);
      finally
        Flat16.Free;
      end;
    end
    else if not MultiPage then
    begin
      Flat := TRaster.Create(0, 0);
      try
        (* a single plain full-size object is written as is (keeps the colour
           of fully transparent pixels) *)
        if (Doc.Count = 1) and Doc[0].Visible and not Doc[0].IsAdjustment and (Doc[0].Opacity = 255) and (Doc[0].Left = 0) and
          (Doc[0].Top = 0) and (Doc[0].Raster.Width = Doc.Width) and (Doc[0].Raster.Height = Doc.Height) then
          Flat.Assign(Doc[0].Raster)
        else
          Doc.Composite(Flat, False);
        WritePage(M, Flat, Compression, Doc.DPI, '', 0, 1, NextPtr);
      finally
        Flat.Free;
      end;
    end
    else
    begin
      Total := Doc.Count;
      if FlattenedFirstPage then Inc(Total);
      PageNo := 0;
      Use16 := HiDocIs16(Doc) and not TiffSave8;
      if Use16 then Doc.SyncHi;
      if FlattenedFirstPage then
      begin
        if Use16 then
        begin
          Flat16 := TRaster16.Create(0, 0);
          try
            HiComposite(Doc, Flat16);
            WritePage(M, nil, Compression, Doc.DPI, 'Composite', PageNo, Total, NextPtr, Flat16);
          finally
            Flat16.Free;
          end;
        end
        else
        begin
          Flat := TRaster.Create(0, 0);
          try
            Doc.Composite(Flat, False);
            WritePage(M, Flat, Compression, Doc.DPI, 'Composite', PageNo, Total, NextPtr);
          finally
            Flat.Free;
          end;
        end;
        Inc(PageNo);
      end;
      for I := 0 to Doc.Count - 1 do
      begin
        if Use16 then
          WritePage(M, nil, Compression, Doc.DPI, Doc[I].Name, PageNo, Total, NextPtr, ObjHi(Doc[I]))
        else
          WritePage(M, Doc[I].Raster, Compression, Doc.DPI, Doc[I].Name, PageNo, Total, NextPtr);
        Inc(PageNo);
      end;
    end;
    M.Position := 0;
    S.CopyFrom(M, M.Size);
  finally
    M.Free;
  end;
end;

procedure SaveTiffDoc(Doc: TImgDocument; S: TStream);
begin
  SaveTiff(Doc, S, False, TiffCompLZW);
end;

initialization
  RegisterImageFormat('.tif;.tiff', 'TIFF (native)', LoadTiffDoc, SaveTiffDoc, IsTiffHeader);
end.
