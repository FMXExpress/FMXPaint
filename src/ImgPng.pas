unit ImgPng;

(*
  FMXPaint - native PNG reader/writer (no FMX codecs needed).

  Read:  every colour type (grey, RGB, palette, grey+alpha, RGBA) and bit
         depth (1/2/4/8/16), PLTE + tRNS, Adam7 interlacing, pHYs -> DPI.
         16-bit samples are reduced to 8 bits (high byte) by ReadPNG /
         DecodePNG; DecodePNG16 and the registered loader keep them (the
         document opens at 16 bits per channel, see ImgHiBit). gAMA, iCCP,
         text and other ancillary chunks are ignored. CRCs are checked;
         a bad CRC in a critical chunk raises EImgFormat, a bad ancillary
         chunk is skipped. All other corruption also raises EImgFormat.
  Write: palette PNG (1/2/4/8 bits, with tRNS) when the image has at most
         256 distinct colours, otherwise RGB8 when fully opaque and RGBA8
         otherwise. RGB/RGBA rows use adaptive filter selection (minimum
         sum of absolute differences). pHYs carries the DPI.
         EncodePNG16: 16-bit grey, grey+alpha, RGB or RGBA (the smallest
         that holds the image); used for 16-bit documents unless
         PngSave8 is set.

  Registered with ImgFile as '.png' ('PNG (native)'). The UI may still
  route .png files to FMX codecs; see the format registry order.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgFile, ImgZlib, ImgHiBit;

(* S is read from its current position to the end *)
function ReadPNG(S: TStream; out DPI: Integer): TRaster;
(* decodes a PNG held in Data[Ofs..Ofs+Len-1] *)
function DecodePNG(const Data: TBytes; Ofs, Len: Integer; out DPI: Integer): TRaster;
procedure WritePNG(R: TRaster; S: TStream; DPI: Integer = 96; Level: Integer = 9);
function EncodePNG(R: TRaster; DPI: Integer = 96; Level: Integer = 9): TBytes;
function IsPNGSignature(const Header: TBytes): Boolean;

(* ---- hibit: 16 bits per channel ---- *)
(* As DecodePNG; Hi receives the 16-bit samples of a 16-bit PNG, or is nil
   for 1/2/4/8-bit files. The result is the 8-bit decode either way. *)
function DecodePNG16(const Data: TBytes; Ofs, Len: Integer; out DPI: Integer;
  out Hi: TRaster16): TRaster;
function EncodePNG16(R: TRaster16; DPI: Integer = 96; Level: Integer = 9): TBytes;
procedure WritePNG16(R: TRaster16; S: TStream; DPI: Integer = 96; Level: Integer = 9);

var
  (* True: SavePngDoc writes 8 bits per channel even for a 16-bit document *)
  PngSave8: Boolean = False;

(* registry callbacks *)
function LoadPngDoc(S: TStream): TImgDocument;
procedure SavePngDoc(Doc: TImgDocument; S: TStream);

(* Flattened copy of a document. A document that is a single plain object
   covering the canvas is copied exactly (keeps colours of transparent
   pixels); otherwise it is composited. Caller frees. *)
function FlattenDocument(Doc: TImgDocument): TRaster;

(* CRC-32 (PNG/zip polynomial) *)
function Crc32Update(Crc: Cardinal; const Data: TBytes; Ofs, Count: Integer): Cardinal;

implementation

const
  PngSig: array[0..7] of Byte = (137, 80, 78, 71, 13, 10, 26, 10);

var
  CrcTable: array[0..255] of Cardinal;
  CrcReady: Boolean = False;

procedure Fail(const Msg: string);
begin
  raise EImgFormat.Create(Msg);
end;

procedure InitCrc;
var
  N, K: Integer;
  C: Cardinal;
begin
  for N := 0 to 255 do
  begin
    C := N;
    for K := 0 to 7 do
      if (C and 1) <> 0 then C := $EDB88320 xor (C shr 1) else C := C shr 1;
    CrcTable[N] := C;
  end;
  CrcReady := True;
end;

function Crc32Update(Crc: Cardinal; const Data: TBytes; Ofs, Count: Integer): Cardinal;
var
  I: Integer;
begin
  if not CrcReady then InitCrc;
  Result := Crc;
  for I := Ofs to Ofs + Count - 1 do
    Result := CrcTable[(Result xor Data[I]) and $FF] xor (Result shr 8);
end;

function BE32(const D: TBytes; P: Integer): Cardinal;
begin
  Result := (Cardinal(D[P]) shl 24) or (Cardinal(D[P + 1]) shl 16) or
    (Cardinal(D[P + 2]) shl 8) or Cardinal(D[P + 3]);
end;

function IsPNGSignature(const Header: TBytes): Boolean;
var
  I: Integer;
begin
  Result := Length(Header) >= 8;
  if Result then
    for I := 0 to 7 do
      if Header[I] <> PngSig[I] then Exit(False);
end;

(* ====================================================================== *)
(* decoder                                                                *)
(* ====================================================================== *)

function PaethPred(A, B, C: Integer): Integer; inline;
var
  P, PA, PB, PC: Integer;
begin
  P := A + B - C;
  PA := Abs(P - A);
  PB := Abs(P - B);
  PC := Abs(P - C);
  if (PA <= PB) and (PA <= PC) then Result := A
  else if PB <= PC then Result := B
  else Result := C;
end;

(* reverses the filter of one row in place. Row at Raw[RowOfs] (after the
   filter byte), previous row at PrevOfs (-1 = none). *)
procedure Unfilter(var Raw: TBytes; FT, RowOfs, PrevOfs, RowBytes, Bpp: Integer);
var
  I, A, B, C: Integer;
begin
  case FT of
    0: ;
    1:
      for I := Bpp to RowBytes - 1 do
        Raw[RowOfs + I] := Byte(Raw[RowOfs + I] + Raw[RowOfs + I - Bpp]);
    2:
      if PrevOfs >= 0 then
        for I := 0 to RowBytes - 1 do
          Raw[RowOfs + I] := Byte(Raw[RowOfs + I] + Raw[PrevOfs + I]);
    3:
      for I := 0 to RowBytes - 1 do
      begin
        if I >= Bpp then A := Raw[RowOfs + I - Bpp] else A := 0;
        if PrevOfs >= 0 then B := Raw[PrevOfs + I] else B := 0;
        Raw[RowOfs + I] := Byte(Raw[RowOfs + I] + ((A + B) shr 1));
      end;
    4:
      for I := 0 to RowBytes - 1 do
      begin
        if I >= Bpp then A := Raw[RowOfs + I - Bpp] else A := 0;
        if PrevOfs >= 0 then
        begin
          B := Raw[PrevOfs + I];
          if I >= Bpp then C := Raw[PrevOfs + I - Bpp] else C := 0;
        end
        else
        begin
          B := 0;
          C := 0;
        end;
        Raw[RowOfs + I] := Byte(Raw[RowOfs + I] + PaethPred(A, B, C));
      end;
  else
    Fail('PNG: invalid filter type ' + IntToStr(FT));
  end;
end;

const
  A7XStart: array[0..6] of Integer = (0, 4, 0, 2, 0, 1, 0);
  A7YStart: array[0..6] of Integer = (0, 0, 4, 0, 2, 0, 1);
  A7XStep: array[0..6] of Integer = (8, 8, 4, 4, 2, 2, 1);
  A7YStep: array[0..6] of Integer = (8, 8, 8, 4, 4, 2, 2);

type
  TPngInfo = record
    W, H, Depth, CT, Interlace: Integer;
    Channels, BitsPP, Bpp: Integer;
    Pal: array[0..255] of TPixel;
    PalCount: Integer;
    HasKey: Boolean;
    KeyR, KeyG, KeyB: Integer; (* raw sample values; grey uses KeyR *)
  end;

function RowBytesOf(const Info: TPngInfo; W: Integer): Integer;
begin
  Result := Integer((Int64(W) * Info.BitsPP + 7) div 8);
end;

function ScaleSample(V, Depth: Integer): Byte;
begin
  case Depth of
    1: Result := V * 255;
    2: Result := V * 85;
    4: Result := V * 17;
    16: Result := V shr 8;
  else
    Result := V;
  end;
end;

(* sample number Index (0-based, counting channels) of a row *)
function GetSample(const Raw: TBytes; RowOfs, Index, Depth: Integer): Integer; inline;
var
  BitPos: Integer;
begin
  case Depth of
    8: Result := Raw[RowOfs + Index];
    16: Result := (Integer(Raw[RowOfs + Index * 2]) shl 8) or Raw[RowOfs + Index * 2 + 1];
  else
    BitPos := Index * Depth;
    Result := (Raw[RowOfs + BitPos shr 3] shr (8 - Depth - (BitPos and 7))) and ((1 shl Depth) - 1);
  end;
end;

procedure ConvertRow(const Info: TPngInfo; const Raw: TBytes; RowOfs, PW: Integer;
  Dest: TRaster; Y, XStart, XStep: Integer);
var
  X, V, G, A, R, GG, B: Integer;
  P: TPixel;
  D: PPixel;
begin
  for X := 0 to PW - 1 do
  begin
    case Info.CT of
      0:
        begin
          V := GetSample(Raw, RowOfs, X, Info.Depth);
          G := ScaleSample(V, Info.Depth);
          if Info.HasKey and (V = Info.KeyR) then A := 0 else A := 255;
          P := MakePixel(G, G, G, A);
        end;
      2:
        begin
          R := GetSample(Raw, RowOfs, X * 3, Info.Depth);
          GG := GetSample(Raw, RowOfs, X * 3 + 1, Info.Depth);
          B := GetSample(Raw, RowOfs, X * 3 + 2, Info.Depth);
          if Info.HasKey and (R = Info.KeyR) and (GG = Info.KeyG) and (B = Info.KeyB) then
            A := 0
          else
            A := 255;
          P := MakePixel(ScaleSample(R, Info.Depth), ScaleSample(GG, Info.Depth),
            ScaleSample(B, Info.Depth), A);
        end;
      3:
        begin
          V := GetSample(Raw, RowOfs, X, Info.Depth);
          if V < Info.PalCount then P := Info.Pal[V] else P := clBlackPx;
        end;
      4:
        begin
          G := ScaleSample(GetSample(Raw, RowOfs, X * 2, Info.Depth), Info.Depth);
          A := ScaleSample(GetSample(Raw, RowOfs, X * 2 + 1, Info.Depth), Info.Depth);
          P := MakePixel(G, G, G, A);
        end;
    else (* 6 *)
      P := MakePixel(ScaleSample(GetSample(Raw, RowOfs, X * 4, Info.Depth), Info.Depth),
        ScaleSample(GetSample(Raw, RowOfs, X * 4 + 1, Info.Depth), Info.Depth),
        ScaleSample(GetSample(Raw, RowOfs, X * 4 + 2, Info.Depth), Info.Depth),
        ScaleSample(GetSample(Raw, RowOfs, X * 4 + 3, Info.Depth), Info.Depth));
    end;
    D := Dest.PixelPtr(XStart + X * XStep, Y);
    D^ := P;
  end;
end;

(* hibit: 16-bit samples of one row into Hi *)
procedure ConvertRow16(const Info: TPngInfo; const Raw: TBytes; RowOfs, PW: Integer;
  Dest: TRaster16; Y, XStart, XStep: Integer);
var
  X, V, A, R, G, B: Integer;
  D: PPixel16;
begin
  for X := 0 to PW - 1 do
  begin
    D := Dest.PixelPtr(XStart + X * XStep, Y);
    case Info.CT of
      0:
        begin
          V := GetSample(Raw, RowOfs, X, 16);
          if Info.HasKey and (V = Info.KeyR) then A := 0 else A := 65535;
          D^ := MakePixel16(V, V, V, A);
        end;
      2:
        begin
          R := GetSample(Raw, RowOfs, X * 3, 16);
          G := GetSample(Raw, RowOfs, X * 3 + 1, 16);
          B := GetSample(Raw, RowOfs, X * 3 + 2, 16);
          if Info.HasKey and (R = Info.KeyR) and (G = Info.KeyG) and (B = Info.KeyB) then
            A := 0
          else
            A := 65535;
          D^ := MakePixel16(R, G, B, A);
        end;
      4:
        begin
          V := GetSample(Raw, RowOfs, X * 2, 16);
          D^ := MakePixel16(V, V, V, GetSample(Raw, RowOfs, X * 2 + 1, 16));
        end;
    else (* 6 *)
      D^ := MakePixel16(GetSample(Raw, RowOfs, X * 4, 16), GetSample(Raw, RowOfs, X * 4 + 1, 16),
        GetSample(Raw, RowOfs, X * 4 + 2, 16), GetSample(Raw, RowOfs, X * 4 + 3, 16));
    end;
  end;
end;

function DecodePNGImpl(const Data: TBytes; Ofs, Len: Integer; out DPI: Integer;
  Want16: Boolean; out Hi: TRaster16): TRaster; forward;

function DecodePNG(const Data: TBytes; Ofs, Len: Integer; out DPI: Integer): TRaster;
var
  Hi: TRaster16;
begin
  Result := DecodePNGImpl(Data, Ofs, Len, DPI, False, Hi);
end;

function DecodePNG16(const Data: TBytes; Ofs, Len: Integer; out DPI: Integer;
  out Hi: TRaster16): TRaster;
begin
  Result := DecodePNGImpl(Data, Ofs, Len, DPI, True, Hi);
end;

function DecodePNGImpl(const Data: TBytes; Ofs, Len: Integer; out DPI: Integer;
  Want16: Boolean; out Hi: TRaster16): TRaster;
var
  Info: TPngInfo;
  P, Stop, CLen, I, N, Pass, PW, PH, RB, Y, RowOfs, PrevOfs, FT: Integer;
  CType: string;
  Crc: Cardinal;
  Idat, Raw: TBytes;
  IdatLen: Integer;
  GotHdr, GotEnd, Critical: Boolean;
  Expected: Int64;
  PPM: Cardinal;
  Passes: Integer;
  PassW, PassH: array[0..6] of Integer;
begin
  Result := nil;
  Hi := nil;
  DPI := 0;
  if (Ofs < 0) or (Len < 0) or (Int64(Ofs) + Len > Length(Data)) then Fail('PNG: bad buffer');
  if Len < 8 then Fail('PNG: file too short');
  for I := 0 to 7 do
    if Data[Ofs + I] <> PngSig[I] then Fail('Not a PNG file');
  FillChar(Info, SizeOf(Info), 0);
  P := Ofs + 8;
  Stop := Ofs + Len;
  GotHdr := False;
  GotEnd := False;
  IdatLen := 0;
  SetLength(Idat, 0);
  while (P + 12 <= Stop) and not GotEnd do
  begin
    CLen := Integer(BE32(Data, P));
    if (CLen < 0) or (Int64(P) + 12 + CLen > Stop) then Fail('PNG: chunk extends past end of file');
    CType := Chr(Data[P + 4]) + Chr(Data[P + 5]) + Chr(Data[P + 6]) + Chr(Data[P + 7]);
    Critical := (Data[P + 4] and $20) = 0;
    Crc := Crc32Update($FFFFFFFF, Data, P + 4, CLen + 4) xor $FFFFFFFF;
    if Crc <> BE32(Data, P + 8 + CLen) then
    begin
      if Critical then Fail('PNG: CRC error in chunk ' + CType);
      Inc(P, 12 + CLen);
      Continue;
    end;
    I := P + 8; (* chunk data *)
    if CType = 'IHDR' then
    begin
      if CLen < 13 then Fail('PNG: bad IHDR');
      Info.W := Integer(BE32(Data, I));
      Info.H := Integer(BE32(Data, I + 4));
      Info.Depth := Data[I + 8];
      Info.CT := Data[I + 9];
      if (Data[I + 10] <> 0) or (Data[I + 11] <> 0) then Fail('PNG: unknown compression/filter method');
      Info.Interlace := Data[I + 12];
      if Info.Interlace > 1 then Fail('PNG: unknown interlace method');
      if (Info.W <= 0) or (Info.H <= 0) or (Info.W > MaxImageDim) or (Info.H > MaxImageDim) then
        Fail('PNG: unsupported image size');
      case Info.CT of
        0: begin Info.Channels := 1; if not (Info.Depth in [1, 2, 4, 8, 16]) then Fail('PNG: bad bit depth'); end;
        2: begin Info.Channels := 3; if not (Info.Depth in [8, 16]) then Fail('PNG: bad bit depth'); end;
        3: begin Info.Channels := 1; if not (Info.Depth in [1, 2, 4, 8]) then Fail('PNG: bad bit depth'); end;
        4: begin Info.Channels := 2; if not (Info.Depth in [8, 16]) then Fail('PNG: bad bit depth'); end;
        6: begin Info.Channels := 4; if not (Info.Depth in [8, 16]) then Fail('PNG: bad bit depth'); end;
      else
        Fail('PNG: unknown colour type');
      end;
      Info.BitsPP := Info.Channels * Info.Depth;
      Info.Bpp := Max(1, Info.BitsPP div 8);
      GotHdr := True;
    end
    else if not GotHdr then
      Fail('PNG: IHDR missing')
    else if CType = 'PLTE' then
    begin
      if (CLen mod 3 <> 0) or (CLen > 768) then Fail('PNG: bad palette');
      Info.PalCount := CLen div 3;
      for N := 0 to Info.PalCount - 1 do
        Info.Pal[N] := MakePixel(Data[I + N * 3], Data[I + N * 3 + 1], Data[I + N * 3 + 2], 255);
    end
    else if CType = 'tRNS' then
    begin
      case Info.CT of
        0: if CLen >= 2 then
          begin
            Info.HasKey := True;
            Info.KeyR := (Integer(Data[I]) shl 8) or Data[I + 1];
          end;
        2: if CLen >= 6 then
          begin
            Info.HasKey := True;
            Info.KeyR := (Integer(Data[I]) shl 8) or Data[I + 1];
            Info.KeyG := (Integer(Data[I + 2]) shl 8) or Data[I + 3];
            Info.KeyB := (Integer(Data[I + 4]) shl 8) or Data[I + 5];
          end;
        3: for N := 0 to Min(CLen, 256) - 1 do
            Info.Pal[N].A := Data[I + N];
      end;
    end
    else if CType = 'pHYs' then
    begin
      if (CLen >= 9) and (Data[I + 8] = 1) then
      begin
        PPM := BE32(Data, I);
        if (PPM > 0) and (PPM < 4000000) then DPI := Round(PPM * 0.0254);
      end;
    end
    else if CType = 'IDAT' then
    begin
      if IdatLen + CLen > Length(Idat) then
        SetLength(Idat, Max(IdatLen + CLen, Length(Idat) * 2));
      if CLen > 0 then Move(Data[I], Idat[IdatLen], CLen);
      Inc(IdatLen, CLen);
    end
    else if CType = 'IEND' then
      GotEnd := True
    else if Critical then
      Fail('PNG: unsupported critical chunk ' + CType);
    Inc(P, 12 + CLen);
  end;
  if not GotHdr then Fail('PNG: IHDR missing');
  if IdatLen = 0 then Fail('PNG: no image data');
  if (Info.CT = 3) and (Info.PalCount = 0) then Fail('PNG: palette missing');

  (* pass geometry and expected inflated size *)
  if Info.Interlace = 1 then Passes := 7 else Passes := 1;
  Expected := 0;
  for Pass := 0 to Passes - 1 do
  begin
    if Passes = 1 then
    begin
      PassW[Pass] := Info.W;
      PassH[Pass] := Info.H;
    end
    else
    begin
      PassW[Pass] := (Info.W - A7XStart[Pass] + A7XStep[Pass] - 1) div A7XStep[Pass];
      PassH[Pass] := (Info.H - A7YStart[Pass] + A7YStep[Pass] - 1) div A7YStep[Pass];
      if PassW[Pass] < 0 then PassW[Pass] := 0;
      if PassH[Pass] < 0 then PassH[Pass] := 0;
    end;
    if (PassW[Pass] > 0) and (PassH[Pass] > 0) then
      Expected := Expected + Int64(PassH[Pass]) * (1 + RowBytesOf(Info, PassW[Pass]));
  end;
  (* deflate cannot expand more than ~1032:1 *)
  if (Expected > MaxInt - 16) or (Expected > Int64(IdatLen) * 1040 + 4096) then
    Fail('PNG: image data too short for the image size');
  Raw := ZDecompressBuf(Idat, 0, IdatLen, Integer(Expected), False);
  SetLength(Idat, 0);

  Result := TRaster.Create(Info.W, Info.H);
  try
    if Want16 and (Info.Depth = 16) then Hi := TRaster16.Create(Info.W, Info.H);
    RowOfs := 0;
    for Pass := 0 to Passes - 1 do
    begin
      PW := PassW[Pass];
      PH := PassH[Pass];
      if (PW = 0) or (PH = 0) then Continue;
      RB := RowBytesOf(Info, PW);
      PrevOfs := -1;
      for Y := 0 to PH - 1 do
      begin
        FT := Raw[RowOfs];
        Unfilter(Raw, FT, RowOfs + 1, PrevOfs, RB, Info.Bpp);
        if Passes = 1 then
          ConvertRow(Info, Raw, RowOfs + 1, PW, Result, Y, 0, 1)
        else
          ConvertRow(Info, Raw, RowOfs + 1, PW, Result,
            A7YStart[Pass] + Y * A7YStep[Pass], A7XStart[Pass], A7XStep[Pass]);
        if Hi <> nil then
        begin
          if Passes = 1 then
            ConvertRow16(Info, Raw, RowOfs + 1, PW, Hi, Y, 0, 1)
          else
            ConvertRow16(Info, Raw, RowOfs + 1, PW, Hi,
              A7YStart[Pass] + Y * A7YStep[Pass], A7XStart[Pass], A7XStep[Pass]);
        end;
        PrevOfs := RowOfs + 1;
        Inc(RowOfs, RB + 1);
      end;
    end;
  except
    FreeAndNil(Result);
    FreeAndNil(Hi);
    raise;
  end;
end;

function ReadPNG(S: TStream; out DPI: Integer): TRaster;
var
  N: Int64;
  Data: TBytes;
begin
  N := S.Size - S.Position;
  if N < 0 then N := 0;
  if N > MaxInt - 16 then Fail('File too large');
  SetLength(Data, N);
  if N > 0 then S.ReadBuffer(Data[0], N);
  try
    Result := DecodePNG(Data, 0, N, DPI);
  except
    on E: EImgFormat do raise;
    on E: EOutOfMemory do raise EImgFormat.Create('PNG: image too large');
    on E: Exception do raise EImgFormat.Create('Corrupt PNG: ' + E.Message);
  end;
end;

(* ====================================================================== *)
(* encoder                                                                *)
(* ====================================================================== *)

procedure PutBE32(var B: TBytes; P: Integer; V: Cardinal);
begin
  B[P] := (V shr 24) and $FF;
  B[P + 1] := (V shr 16) and $FF;
  B[P + 2] := (V shr 8) and $FF;
  B[P + 3] := V and $FF;
end;

procedure AppendChunk(var Out_: TBytes; var OutLen: Integer; const CType: string;
  const Data: TBytes; DOfs, DLen: Integer);
var
  Need, P, I: Integer;
  Crc: Cardinal;
begin
  Need := OutLen + 12 + DLen;
  if Need > Length(Out_) then SetLength(Out_, Max(Need, Length(Out_) * 2));
  P := OutLen;
  PutBE32(Out_, P, Cardinal(DLen));
  for I := 1 to 4 do Out_[P + 3 + I] := Ord(CType[I]);
  if DLen > 0 then Move(Data[DOfs], Out_[P + 8], DLen);
  Crc := Crc32Update($FFFFFFFF, Out_, P + 4, DLen + 4) xor $FFFFFFFF;
  PutBE32(Out_, P + 8 + DLen, Crc);
  OutLen := Need;
end;

(* filters row Cur (Raw[CurOfs..], RB bytes) with type FT into Dst[DOfs..] *)
procedure FilterRow(const Raw: TBytes; CurOfs, PrevOfs, RB, Bpp, FT: Integer;
  var Dst: TBytes; DOfs: Integer);
var
  I, A, B, C: Integer;
begin
  for I := 0 to RB - 1 do
  begin
    if I >= Bpp then A := Raw[CurOfs + I - Bpp] else A := 0;
    if PrevOfs >= 0 then B := Raw[PrevOfs + I] else B := 0;
    if (PrevOfs >= 0) and (I >= Bpp) then C := Raw[PrevOfs + I - Bpp] else C := 0;
    case FT of
      1: Dst[DOfs + I] := Byte(Raw[CurOfs + I] - A);
      2: Dst[DOfs + I] := Byte(Raw[CurOfs + I] - B);
      3: Dst[DOfs + I] := Byte(Raw[CurOfs + I] - ((A + B) shr 1));
      4: Dst[DOfs + I] := Byte(Raw[CurOfs + I] - PaethPred(A, B, C));
    else
      Dst[DOfs + I] := Raw[CurOfs + I];
    end;
  end;
end;

function RowCost(const B: TBytes; Ofs, N: Integer): Int64;
var
  I: Integer;
begin
  Result := 0;
  for I := Ofs to Ofs + N - 1 do
    if B[I] < 128 then Inc(Result, B[I]) else Inc(Result, 256 - B[I]);
end;

(* up to 256 distinct colours: returns count and fills Pal/Index; 257 when more *)
function CollectColours(R: TRaster; var Pal: array of Cardinal; var Idx: TBytes): Integer;
const
  HSize = 1024;
var
  Keys: array[0..HSize - 1] of Cardinal;
  Vals: array[0..HSize - 1] of Integer;
  Used: array[0..HSize - 1] of Boolean;
  I, N, H: Integer;
  C: Cardinal;
  P: TPixel;
begin
  FillChar(Used, SizeOf(Used), 0);
  FillChar(Keys, SizeOf(Keys), 0);
  FillChar(Vals, SizeOf(Vals), 0);
  N := R.Width * R.Height;
  SetLength(Idx, N);
  Result := 0;
  for I := 0 to N - 1 do
  begin
    P := R.Data[I];
    C := (Cardinal(P.A) shl 24) or (Cardinal(P.R) shl 16) or (Cardinal(P.G) shl 8) or P.B;
    H := Integer((C xor (C shr 10) xor (C shr 19) xor (C shr 27)) and (HSize - 1));
    while Used[H] and (Keys[H] <> C) do H := (H + 1) and (HSize - 1);
    if not Used[H] then
    begin
      if Result >= 256 then
      begin
        SetLength(Idx, 0);
        Exit(257);
      end;
      Used[H] := True;
      Keys[H] := C;
      Vals[H] := Result;
      Pal[Result] := C;
      Inc(Result);
    end;
    Idx[I] := Vals[H];
  end;
end;

function EncodePNG(R: TRaster; DPI: Integer; Level: Integer): TBytes;
var
  W, H, X, Y, I, NCol, Depth, CT, Bpp, RB, NT, Chan: Integer;
  Pal: array[0..255] of Cardinal;
  Remap: array[0..255] of Integer;
  Order: array[0..255] of Integer;
  Idx, Raw, Filt, Tmp, Hdr, Z, PalB, TrnB: TBytes;
  OutLen, FT, BestFT, FOfs, RowOfs, PrevOfs, ZPos, Part: Integer;
  Best, Cost: Int64;
  Opaque: Boolean;
  Px: TPixel;
begin
  W := R.Width;
  H := R.Height;
  if (W <= 0) or (H <= 0) then Fail('PNG: cannot save an empty image');
  if (W > MaxImageDim) or (H > MaxImageDim) then Fail('PNG: image too large');
  Opaque := True;
  for I := 0 to W * H - 1 do
    if R.Data[I].A <> 255 then
    begin
      Opaque := False;
      Break;
    end;
  NCol := CollectColours(R, Pal, Idx);
  NT := 0;
  if NCol <= 256 then
  begin
    CT := 3;
    if NCol <= 2 then Depth := 1
    else if NCol <= 4 then Depth := 2
    else if NCol <= 16 then Depth := 4
    else Depth := 8;
    (* translucent entries first so tRNS stays short *)
    for I := 0 to NCol - 1 do
      if (Pal[I] shr 24) <> 255 then
      begin
        Order[NT] := I;
        Inc(NT);
      end;
    X := NT;
    for I := 0 to NCol - 1 do
      if (Pal[I] shr 24) = 255 then
      begin
        Order[X] := I;
        Inc(X);
      end;
    for I := 0 to NCol - 1 do Remap[Order[I]] := I;
    Bpp := 1;
    RB := (W * Depth + 7) div 8;
    SetLength(Raw, Int64(RB) * H);
    FillChar(Raw[0], Length(Raw), 0);
    for Y := 0 to H - 1 do
      for X := 0 to W - 1 do
      begin
        I := Remap[Idx[Y * W + X]];
        case Depth of
          8: Raw[Y * RB + X] := I;
        else
          Raw[Y * RB + (X * Depth) shr 3] := Raw[Y * RB + (X * Depth) shr 3] or
            (I shl (8 - Depth - ((X * Depth) and 7)));
        end;
      end;
    SetLength(Idx, 0);
  end
  else
  begin
    Depth := 8;
    if Opaque then
    begin
      CT := 2;
      Chan := 3;
    end
    else
    begin
      CT := 6;
      Chan := 4;
    end;
    Bpp := Chan;
    RB := W * Chan;
    SetLength(Raw, Int64(RB) * H);
    I := 0;
    for Y := 0 to H - 1 do
      for X := 0 to W - 1 do
      begin
        Px := R.Data[Y * W + X];
        Raw[I] := Px.R;
        Raw[I + 1] := Px.G;
        Raw[I + 2] := Px.B;
        if Chan = 4 then Raw[I + 3] := Px.A;
        Inc(I, Chan);
      end;
  end;

  (* filtering *)
  SetLength(Filt, Int64(RB + 1) * H);
  SetLength(Tmp, RB);
  for Y := 0 to H - 1 do
  begin
    RowOfs := Y * RB;
    if Y > 0 then PrevOfs := RowOfs - RB else PrevOfs := -1;
    FOfs := Y * (RB + 1);
    if CT = 3 then
      BestFT := 0
    else
    begin
      BestFT := 0;
      Best := High(Int64);
      for FT := 0 to 4 do
      begin
        FilterRow(Raw, RowOfs, PrevOfs, RB, Bpp, FT, Tmp, 0);
        Cost := RowCost(Tmp, 0, RB);
        if Cost < Best then
        begin
          Best := Cost;
          BestFT := FT;
        end;
      end;
    end;
    Filt[FOfs] := BestFT;
    FilterRow(Raw, RowOfs, PrevOfs, RB, Bpp, BestFT, Filt, FOfs + 1);
  end;
  SetLength(Raw, 0);
  Z := ZCompress(Filt, Level);
  SetLength(Filt, 0);

  Result := nil;
  SetLength(Result, Length(Z) + 1024);
  Move(PngSig[0], Result[0], 8);
  OutLen := 8;
  SetLength(Hdr, 13);
  PutBE32(Hdr, 0, Cardinal(W));
  PutBE32(Hdr, 4, Cardinal(H));
  Hdr[8] := Depth;
  Hdr[9] := CT;
  Hdr[10] := 0;
  Hdr[11] := 0;
  Hdr[12] := 0;
  AppendChunk(Result, OutLen, 'IHDR', Hdr, 0, 13);
  if DPI > 0 then
  begin
    SetLength(Hdr, 9);
    PutBE32(Hdr, 0, Cardinal(Round(DPI / 0.0254)));
    PutBE32(Hdr, 4, Cardinal(Round(DPI / 0.0254)));
    Hdr[8] := 1;
    AppendChunk(Result, OutLen, 'pHYs', Hdr, 0, 9);
  end;
  if CT = 3 then
  begin
    SetLength(PalB, NCol * 3);
    SetLength(TrnB, Max(NT, 1));
    for I := 0 to NCol - 1 do
    begin
      PalB[I * 3] := (Pal[Order[I]] shr 16) and $FF;
      PalB[I * 3 + 1] := (Pal[Order[I]] shr 8) and $FF;
      PalB[I * 3 + 2] := Pal[Order[I]] and $FF;
      if I < NT then TrnB[I] := Pal[Order[I]] shr 24;
    end;
    AppendChunk(Result, OutLen, 'PLTE', PalB, 0, NCol * 3);
    if NT > 0 then AppendChunk(Result, OutLen, 'tRNS', TrnB, 0, NT);
  end;
  ZPos := 0;
  repeat
    Part := Min(Length(Z) - ZPos, 1 shl 20);
    AppendChunk(Result, OutLen, 'IDAT', Z, ZPos, Part);
    Inc(ZPos, Part);
  until ZPos >= Length(Z);
  AppendChunk(Result, OutLen, 'IEND', nil, 0, 0);
  SetLength(Result, OutLen);
end;

(* ---- hibit: 16-bit encoder ---- *)
function EncodePNG16(R: TRaster16; DPI: Integer; Level: Integer): TBytes;
var
  W, H, X, Y, I, CT, Chan, Bpp, RB, FT, BestFT, FOfs, RowOfs, PrevOfs, OutLen, ZPos, Part: Integer;
  Opaque, Grey: Boolean;
  Raw, Filt, Tmp, Hdr, Z: TBytes;
  Best, Cost: Int64;
  Px: TPixel16;

  procedure Put(V: Word);
  begin
    Raw[I] := V shr 8;
    Raw[I + 1] := V and $FF;
    Inc(I, 2);
  end;

begin
  W := R.Width;
  H := R.Height;
  if (W <= 0) or (H <= 0) then Fail('PNG: cannot save an empty image');
  if (W > MaxImageDim) or (H > MaxImageDim) then Fail('PNG: image too large');
  Opaque := True;
  Grey := True;
  for I := 0 to W * H - 1 do
  begin
    Px := R.Data[I];
    if Px.A <> 65535 then Opaque := False;
    if (Px.R <> Px.G) or (Px.G <> Px.B) then Grey := False;
  end;
  if Grey then
  begin
    if Opaque then begin CT := 0; Chan := 1; end else begin CT := 4; Chan := 2; end;
  end
  else if Opaque then
  begin
    CT := 2;
    Chan := 3;
  end
  else
  begin
    CT := 6;
    Chan := 4;
  end;
  Bpp := Chan * 2;
  RB := W * Bpp;
  SetLength(Raw, Int64(RB) * H);
  I := 0;
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
    begin
      Px := R.Data[Y * W + X];
      if Grey then Put(Px.G)
      else
      begin
        Put(Px.R);
        Put(Px.G);
        Put(Px.B);
      end;
      if not Opaque then Put(Px.A);
    end;
  SetLength(Filt, Int64(RB + 1) * H);
  SetLength(Tmp, RB);
  for Y := 0 to H - 1 do
  begin
    RowOfs := Y * RB;
    if Y > 0 then PrevOfs := RowOfs - RB else PrevOfs := -1;
    FOfs := Y * (RB + 1);
    BestFT := 0;
    Best := High(Int64);
    for FT := 0 to 4 do
    begin
      FilterRow(Raw, RowOfs, PrevOfs, RB, Bpp, FT, Tmp, 0);
      Cost := RowCost(Tmp, 0, RB);
      if Cost < Best then
      begin
        Best := Cost;
        BestFT := FT;
      end;
    end;
    Filt[FOfs] := BestFT;
    FilterRow(Raw, RowOfs, PrevOfs, RB, Bpp, BestFT, Filt, FOfs + 1);
  end;
  SetLength(Raw, 0);
  Z := ZCompress(Filt, Level);
  SetLength(Filt, 0);
  Result := nil;
  SetLength(Result, Length(Z) + 1024);
  Move(PngSig[0], Result[0], 8);
  OutLen := 8;
  SetLength(Hdr, 13);
  PutBE32(Hdr, 0, Cardinal(W));
  PutBE32(Hdr, 4, Cardinal(H));
  Hdr[8] := 16;
  Hdr[9] := CT;
  Hdr[10] := 0;
  Hdr[11] := 0;
  Hdr[12] := 0;
  AppendChunk(Result, OutLen, 'IHDR', Hdr, 0, 13);
  if DPI > 0 then
  begin
    SetLength(Hdr, 9);
    PutBE32(Hdr, 0, Cardinal(Round(DPI / 0.0254)));
    PutBE32(Hdr, 4, Cardinal(Round(DPI / 0.0254)));
    Hdr[8] := 1;
    AppendChunk(Result, OutLen, 'pHYs', Hdr, 0, 9);
  end;
  ZPos := 0;
  repeat
    Part := Min(Length(Z) - ZPos, 1 shl 20);
    AppendChunk(Result, OutLen, 'IDAT', Z, ZPos, Part);
    Inc(ZPos, Part);
  until ZPos >= Length(Z);
  AppendChunk(Result, OutLen, 'IEND', nil, 0, 0);
  SetLength(Result, OutLen);
end;

procedure WritePNG16(R: TRaster16; S: TStream; DPI: Integer; Level: Integer);
var
  B: TBytes;
begin
  B := EncodePNG16(R, DPI, Level);
  S.WriteBuffer(B[0], Length(B));
end;

procedure WritePNG(R: TRaster; S: TStream; DPI: Integer; Level: Integer);
var
  B: TBytes;
begin
  B := EncodePNG(R, DPI, Level);
  S.WriteBuffer(B[0], Length(B));
end;

(* ====================================================================== *)
(* registry glue                                                          *)
(* ====================================================================== *)

function FlattenDocument(Doc: TImgDocument): TRaster;
var
  O: TImgObject;
begin
  Result := TRaster.Create(0, 0);
  try
    if Doc.Count = 1 then
    begin
      O := Doc[0];
      if (O.Left = 0) and (O.Top = 0) and (O.Raster.Width = Doc.Width) and
        (O.Raster.Height = Doc.Height) and (O.Opacity = 255) and O.Visible then
      begin
        Result.Assign(O.Raster);
        Exit;
      end;
    end;
    Doc.Composite(Result, False);
  except
    Result.Free;
    raise;
  end;
end;

function LoadPngDoc(S: TStream): TImgDocument;
var
  R: TRaster;
  DPI: Integer;
  N: Int64;
  Data: TBytes;
  Hi: TRaster16;
begin
  (* hibit: a 16-bit PNG opens as a 16-bit document *)
  N := S.Size - S.Position;
  if N < 0 then N := 0;
  if N > MaxInt - 16 then Fail('File too large');
  SetLength(Data, N);
  if N > 0 then S.ReadBuffer(Data[0], N);
  Hi := nil;
  try
    R := DecodePNG16(Data, 0, N, DPI, Hi);
  except
    on E: EImgFormat do raise;
    on E: EOutOfMemory do raise EImgFormat.Create('PNG: image too large for memory');
    on E: Exception do raise EImgFormat.Create('Corrupt PNG: ' + E.Message);
  end;
  try
    if Hi <> nil then
    begin
      Result := HiNewDocument(Hi, DPI);
      Hi := nil;
      Exit;
    end;
    Result := TImgDocument.Create(R.Width, R.Height, clTransparentPx);
    Result[0].Raster.Assign(R);
    if DPI > 0 then Result.DPI := DPI;
    Result.Modified := False;
  finally
    R.Free;
    Hi.Free;
  end;
end;

procedure SavePngDoc(Doc: TImgDocument; S: TStream);
var
  R: TRaster;
  Hi: TRaster16;
begin
  (* hibit *)
  if HiDocIs16(Doc) and not PngSave8 then
  begin
    Hi := HiFlattenDocument(Doc);
    try
      WritePNG16(Hi, S, Doc.DPI, 6);
    finally
      Hi.Free;
    end;
    Exit;
  end;
  R := FlattenDocument(Doc);
  try
    WritePNG(R, S, Doc.DPI, 6);
  finally
    R.Free;
  end;
end;

initialization
  RegisterImageFormat('.png', 'PNG (native)', LoadPngDoc, SavePngDoc, IsPNGSignature);
end.
