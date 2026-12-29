unit ImgFormatsExtra;

(*
  FMXPaint - extra raster formats, all native Object Pascal:

    QOI          .qoi                read / write (lossless)
    DirectDraw   .dds                read: uncompressed (mask based), BC1/BC2/BC3
                                     (DXT1..DXT5, also via a DX10 header), first
                                     surface / first mip; write: uncompressed BGRA
    X PixMap     .xpm                read / write (XPM3, C strings)
    X BitMap     .xbm                read / write (X11 and X10 'short' style)
    SGI image    .sgi .rgb .rgba .bw read (verbatim + RLE, 8/16 bit) / write (RLE)
    Sun Raster   .ras                read (standard, RGB, RLE) / write (uncompressed)
    Wireless BMP .wbmp               read / write (type 0)
    Farbfeld     .ff                 read / write

  Every reader works on an in-memory copy with bounds-checked access; corrupt
  input raises EImgFormat only. Saving flattens the document.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgFile;

function LoadQOI(S: TStream): TImgDocument;
procedure SaveQOI(Doc: TImgDocument; S: TStream);
function IsQOI(const Header: TBytes): Boolean;

function LoadDDS(S: TStream): TImgDocument;
procedure SaveDDS(Doc: TImgDocument; S: TStream);
function IsDDS(const Header: TBytes): Boolean;

function LoadXPM(S: TStream): TImgDocument;
procedure SaveXPM(Doc: TImgDocument; S: TStream);
function IsXPM(const Header: TBytes): Boolean;

function LoadXBM(S: TStream): TImgDocument;
procedure SaveXBM(Doc: TImgDocument; S: TStream);
function IsXBM(const Header: TBytes): Boolean;

function LoadSGI(S: TStream): TImgDocument;
procedure SaveSGI(Doc: TImgDocument; S: TStream);
function IsSGI(const Header: TBytes): Boolean;

function LoadSunRaster(S: TStream): TImgDocument;
procedure SaveSunRaster(Doc: TImgDocument; S: TStream);
function IsSunRaster(const Header: TBytes): Boolean;

function LoadWBMP(S: TStream): TImgDocument;
procedure SaveWBMP(Doc: TImgDocument; S: TStream);

function LoadFarbfeld(S: TStream): TImgDocument;
procedure SaveFarbfeld(Doc: TImgDocument; S: TStream);
function IsFarbfeld(const Header: TBytes): Boolean;

(* Block decoders, exposed for tests. Block points at 8 (BC1) or 16 bytes;
   Out receives 16 pixels, row-major. *)
type
  TBlockPixels = array[0..15] of TPixel;
procedure DecodeBC1Block(const Data: TBytes; Ofs: Integer; out Px: TBlockPixels; ForceFourColor: Boolean = False);
procedure DecodeBC2Block(const Data: TBytes; Ofs: Integer; out Px: TBlockPixels);
procedure DecodeBC3Block(const Data: TBytes; Ofs: Integer; out Px: TBlockPixels);

(* Colour names known to the XPM reader ('red', '#rrggbb', 'gray50', ...) *)
function XPMParseColor(const Spec: string; out Px: TPixel): Boolean;

implementation

(* ====================================================================== *)
(* shared helpers                                                         *)
(* ====================================================================== *)

type
  TBuf = record
    D: TBytes;
    Len: Integer;
  end;

procedure Fail(const Fmt, Msg: string);
begin
  raise EImgFormat.Create(Fmt + ': ' + Msg);
end;

procedure ReadAll(S: TStream; out B: TBuf);
var
  N: Int64;
begin
  N := S.Size - S.Position;
  if N < 0 then N := 0;
  if N > MaxInt - 16 then raise EImgFormat.Create('File too large');
  SetLength(B.D, N);
  if N > 0 then S.ReadBuffer(B.D[0], N);
  B.Len := N;
end;

procedure NeedB(const B: TBuf; Ofs, N: Int64; const Fmt: string);
begin
  if (Ofs < 0) or (N < 0) or (Ofs + N > B.Len) then Fail(Fmt, 'unexpected end of file');
end;

function BE16(const B: TBuf; Ofs: Integer; const Fmt: string): Cardinal;
begin
  NeedB(B, Ofs, 2, Fmt);
  Result := (Cardinal(B.D[Ofs]) shl 8) or B.D[Ofs + 1];
end;

function BE32(const B: TBuf; Ofs: Integer; const Fmt: string): Cardinal;
begin
  NeedB(B, Ofs, 4, Fmt);
  Result := (Cardinal(B.D[Ofs]) shl 24) or (Cardinal(B.D[Ofs + 1]) shl 16) or
    (Cardinal(B.D[Ofs + 2]) shl 8) or B.D[Ofs + 3];
end;

function LE32(const B: TBuf; Ofs: Integer; const Fmt: string): Cardinal;
begin
  NeedB(B, Ofs, 4, Fmt);
  Result := B.D[Ofs] or (Cardinal(B.D[Ofs + 1]) shl 8) or
    (Cardinal(B.D[Ofs + 2]) shl 16) or (Cardinal(B.D[Ofs + 3]) shl 24);
end;

procedure CheckSize(W, H: Int64; const Fmt: string);
begin
  if (W <= 0) or (H <= 0) then Fail(Fmt, 'invalid image size');
  if (W > MaxImageDim) or (H > MaxImageDim) then
    Fail(Fmt, Format('image too large (%d x %d, limit %d)', [W, H, MaxImageDim]));
end;

function DocFromRaster(R: TRaster): TImgDocument;
begin
  try
    Result := TImgDocument.Create(R.Width, R.Height, clTransparentPx);
    Result[0].Raster.Assign(R);
    Result.Modified := False;
  finally
    R.Free;
  end;
end;

(* composite of the document; a single plain full-size object is copied
   as is, so colours under fully transparent pixels survive *)
function Flatten(Doc: TImgDocument): TRaster;
begin
  Result := TRaster.Create(0, 0);
  try
    if (Doc.Count = 1) and Doc[0].Visible and (Doc[0].Opacity = 255) and (Doc[0].Left = 0) and
      (Doc[0].Top = 0) and (Doc[0].Raster.Width = Doc.Width) and (Doc[0].Raster.Height = Doc.Height) then
      Result.Assign(Doc[0].Raster)
    else
      Doc.Composite(Result, False);
    if (Result.Width <= 0) or (Result.Height <= 0) then
      raise EImgFormat.Create('Cannot save an empty image');
  except
    Result.Free;
    raise;
  end;
end;

procedure SetPx(R: TRaster; I: Integer; const P: TPixel);
begin
  R.Scanline(0)^[I] := P;
end;

function HasAlpha(R: TRaster): Boolean;
var
  I: Integer;
begin
  for I := 0 to R.Width * R.Height - 1 do
    if R.Data[I].A <> 255 then Exit(True);
  Result := False;
end;

procedure W8(S: TStream; V: Int64);
var
  B: Byte;
begin
  B := V and $FF;
  S.WriteBuffer(B, 1);
end;

procedure WBE16(S: TStream; V: Cardinal);
begin
  W8(S, V shr 8);
  W8(S, V);
end;

procedure WBE32(S: TStream; V: Cardinal);
begin
  W8(S, V shr 24);
  W8(S, V shr 16);
  W8(S, V shr 8);
  W8(S, V);
end;

procedure WLE32(S: TStream; V: Cardinal);
begin
  W8(S, V);
  W8(S, V shr 8);
  W8(S, V shr 16);
  W8(S, V shr 24);
end;

procedure WStr(S: TStream; const T: string);
var
  B: TBytes;
  I: Integer;
begin
  if T = '' then Exit;
  SetLength(B, Length(T));
  for I := 1 to Length(T) do B[I - 1] := Byte(Ord(T[I]) and $FF);
  S.WriteBuffer(B[0], Length(B));
end;

function BufToStr(const B: TBuf): string;
var
  I: Integer;
begin
  SetLength(Result, B.Len);
  for I := 0 to B.Len - 1 do Result[I + 1] := Char(B.D[I]);
end;

function HeaderText(const Header: TBytes): string;
var
  I: Integer;
begin
  SetLength(Result, Length(Header));
  for I := 0 to High(Header) do Result[I + 1] := Char(Header[I]);
end;

(* ====================================================================== *)
(* QOI                                                                    *)
(* ====================================================================== *)

function QoiHash(const P: TPixel): Integer;
begin
  Result := (P.R * 3 + P.G * 5 + P.B * 7 + P.A * 11) mod 64;
end;

function IsQOI(const Header: TBytes): Boolean;
begin
  Result := (Length(Header) >= 4) and (Header[0] = Ord('q')) and (Header[1] = Ord('o')) and
    (Header[2] = Ord('i')) and (Header[3] = Ord('f'));
end;

function LoadQOI(S: TStream): TImgDocument;
var
  B: TBuf;
  W, H: Cardinal;
  Index: array[0..63] of TPixel;
  Px: TPixel;
  R: TRaster;
  I, NPx, P, Run, ChunksEnd: Integer;
  B1, B2, VG: Integer;
begin
  ReadAll(S, B);
  if (B.Len < 14) or not IsQOI(B.D) then Fail('QOI', 'not a QOI file');
  W := BE32(B, 4, 'QOI');
  H := BE32(B, 8, 'QOI');
  CheckSize(W, H, 'QOI');
  if not (B.D[12] in [3, 4]) then Fail('QOI', 'invalid channel count');
  if Int64(W) * H > Int64(B.Len) * 62 + 62 then Fail('QOI', 'image size is implausible for the amount of data');
  R := TRaster.Create(W, H);
  try
    FillChar(Index, SizeOf(Index), 0);
    Px := MakePixel(0, 0, 0, 255);
    Run := 0;
    P := 14;
    ChunksEnd := B.Len - 8;
    NPx := W * H;
    for I := 0 to NPx - 1 do
    begin
      if Run > 0 then
        Dec(Run)
      else if P < ChunksEnd then
      begin
        B1 := B.D[P];
        Inc(P);
        if B1 = $FE then
        begin
          if P + 3 > B.Len then Fail('QOI', 'truncated data');
          Px.R := B.D[P]; Px.G := B.D[P + 1]; Px.B := B.D[P + 2];
          Inc(P, 3);
        end
        else if B1 = $FF then
        begin
          if P + 4 > B.Len then Fail('QOI', 'truncated data');
          Px.R := B.D[P]; Px.G := B.D[P + 1]; Px.B := B.D[P + 2]; Px.A := B.D[P + 3];
          Inc(P, 4);
        end
        else
          case B1 and $C0 of
            $00: Px := Index[B1];
            $40:
              begin
                Px.R := (Px.R + ((B1 shr 4) and 3) - 2) and $FF;
                Px.G := (Px.G + ((B1 shr 2) and 3) - 2) and $FF;
                Px.B := (Px.B + (B1 and 3) - 2) and $FF;
              end;
            $80:
              begin
                if P >= B.Len then Fail('QOI', 'truncated data');
                B2 := B.D[P];
                Inc(P);
                VG := (B1 and $3F) - 32;
                Px.R := (Px.R + VG - 8 + ((B2 shr 4) and $0F)) and $FF;
                Px.G := (Px.G + VG) and $FF;
                Px.B := (Px.B + VG - 8 + (B2 and $0F)) and $FF;
              end;
          else
            Run := B1 and $3F;
          end;
        Index[QoiHash(Px)] := Px;
      end;
      SetPx(R, I, Px);
    end;
  except
    R.Free;
    raise;
  end;
  Result := DocFromRaster(R);
end;

function Wrap8(V: Integer): Integer;
begin
  Result := ((V + 128) and $FF) - 128;
end;

procedure SaveQOI(Doc: TImgDocument; S: TStream);
var
  R: TRaster;
  Index: array[0..63] of TPixel;
  Prev, Px: TPixel;
  M: TMemoryStream;
  I, N, Run, H, VR, VG, VB, VGR, VGB: Integer;
  Channels: Integer;
begin
  R := Flatten(Doc);
  M := TMemoryStream.Create;
  try
    if HasAlpha(R) then Channels := 4 else Channels := 3;
    WStr(M, 'qoif');
    WBE32(M, R.Width);
    WBE32(M, R.Height);
    W8(M, Channels);
    W8(M, 0);
    FillChar(Index, SizeOf(Index), 0);
    Prev := MakePixel(0, 0, 0, 255);
    Run := 0;
    N := R.Width * R.Height;
    for I := 0 to N - 1 do
    begin
      Px := R.Data[I];
      if Channels = 3 then Px.A := 255;
      if (Px.R = Prev.R) and (Px.G = Prev.G) and (Px.B = Prev.B) and (Px.A = Prev.A) then
      begin
        Inc(Run);
        if (Run = 62) or (I = N - 1) then
        begin
          W8(M, $C0 or (Run - 1));
          Run := 0;
        end;
      end
      else
      begin
        if Run > 0 then
        begin
          W8(M, $C0 or (Run - 1));
          Run := 0;
        end;
        H := QoiHash(Px);
        if (Index[H].R = Px.R) and (Index[H].G = Px.G) and (Index[H].B = Px.B) and (Index[H].A = Px.A) then
          W8(M, H)
        else
        begin
          Index[H] := Px;
          if Px.A = Prev.A then
          begin
            VR := Wrap8(Px.R - Prev.R);
            VG := Wrap8(Px.G - Prev.G);
            VB := Wrap8(Px.B - Prev.B);
            VGR := VR - VG;
            VGB := VB - VG;
            if (VR >= -2) and (VR <= 1) and (VG >= -2) and (VG <= 1) and (VB >= -2) and (VB <= 1) then
              W8(M, $40 or ((VR + 2) shl 4) or ((VG + 2) shl 2) or (VB + 2))
            else if (VGR >= -8) and (VGR <= 7) and (VG >= -32) and (VG <= 31) and (VGB >= -8) and (VGB <= 7) then
            begin
              W8(M, $80 or (VG + 32));
              W8(M, ((VGR + 8) shl 4) or (VGB + 8));
            end
            else
            begin
              W8(M, $FE); W8(M, Px.R); W8(M, Px.G); W8(M, Px.B);
            end;
          end
          else
          begin
            W8(M, $FF); W8(M, Px.R); W8(M, Px.G); W8(M, Px.B); W8(M, Px.A);
          end;
        end;
      end;
      Prev := Px;
    end;
    for I := 1 to 7 do W8(M, 0);
    W8(M, 1);
    M.Position := 0;
    S.CopyFrom(M, M.Size);
  finally
    M.Free;
    R.Free;
  end;
end;

(* ====================================================================== *)
(* DDS                                                                    *)
(* ====================================================================== *)

function IsDDS(const Header: TBytes): Boolean;
begin
  Result := (Length(Header) >= 4) and (Header[0] = Ord('D')) and (Header[1] = Ord('D')) and
    (Header[2] = Ord('S')) and (Header[3] = Ord(' '));
end;

procedure Expand565(C: Integer; out P: TPixel);
var
  R5, G6, B5: Integer;
begin
  R5 := (C shr 11) and 31;
  G6 := (C shr 5) and 63;
  B5 := C and 31;
  P.R := (R5 shl 3) or (R5 shr 2);
  P.G := (G6 shl 2) or (G6 shr 4);
  P.B := (B5 shl 3) or (B5 shr 2);
  P.A := 255;
end;

procedure DecodeBC1Block(const Data: TBytes; Ofs: Integer; out Px: TBlockPixels; ForceFourColor: Boolean);
var
  C0, C1, I: Integer;
  Pal: array[0..3] of TPixel;
  Bits: Cardinal;
begin
  C0 := Data[Ofs] or (Data[Ofs + 1] shl 8);
  C1 := Data[Ofs + 2] or (Data[Ofs + 3] shl 8);
  Expand565(C0, Pal[0]);
  Expand565(C1, Pal[1]);
  if (C0 > C1) or ForceFourColor then
  begin
    Pal[2] := MakePixel((2 * Pal[0].R + Pal[1].R) div 3, (2 * Pal[0].G + Pal[1].G) div 3,
      (2 * Pal[0].B + Pal[1].B) div 3);
    Pal[3] := MakePixel((Pal[0].R + 2 * Pal[1].R) div 3, (Pal[0].G + 2 * Pal[1].G) div 3,
      (Pal[0].B + 2 * Pal[1].B) div 3);
  end
  else
  begin
    Pal[2] := MakePixel((Pal[0].R + Pal[1].R) div 2, (Pal[0].G + Pal[1].G) div 2,
      (Pal[0].B + Pal[1].B) div 2);
    Pal[3] := MakePixel(0, 0, 0, 0);
  end;
  Bits := Data[Ofs + 4] or (Cardinal(Data[Ofs + 5]) shl 8) or (Cardinal(Data[Ofs + 6]) shl 16) or
    (Cardinal(Data[Ofs + 7]) shl 24);
  for I := 0 to 15 do
    Px[I] := Pal[(Bits shr (2 * I)) and 3];
end;

procedure DecodeBC2Block(const Data: TBytes; Ofs: Integer; out Px: TBlockPixels);
var
  I, A: Integer;
begin
  DecodeBC1Block(Data, Ofs + 8, Px, True);
  for I := 0 to 15 do
  begin
    A := (Data[Ofs + I div 2] shr (4 * (I mod 2))) and $0F;
    Px[I].A := A * 17;
  end;
end;

procedure DecodeBC3Block(const Data: TBytes; Ofs: Integer; out Px: TBlockPixels);
var
  A0, A1, I: Integer;
  Al: array[0..7] of Integer;
  Bits: Int64;
begin
  DecodeBC1Block(Data, Ofs + 8, Px, True);
  A0 := Data[Ofs];
  A1 := Data[Ofs + 1];
  Al[0] := A0;
  Al[1] := A1;
  if A0 > A1 then
  begin
    for I := 1 to 6 do Al[I + 1] := ((7 - I) * A0 + I * A1) div 7;
  end
  else
  begin
    for I := 1 to 4 do Al[I + 1] := ((5 - I) * A0 + I * A1) div 5;
    Al[6] := 0;
    Al[7] := 255;
  end;
  Bits := 0;
  for I := 5 downto 0 do Bits := (Bits shl 8) or Data[Ofs + 2 + I];
  for I := 0 to 15 do
    Px[I].A := Al[(Bits shr (3 * I)) and 7];
end;

function MaskShift(M: Cardinal): Integer;
begin
  Result := 0;
  if M = 0 then Exit;
  while (M and 1) = 0 do
  begin
    M := M shr 1;
    Inc(Result);
  end;
end;

function MaskMax(M: Cardinal): Cardinal;
begin
  if M = 0 then Exit(0);
  Result := M shr MaskShift(M);
end;

function MaskVal(V, M: Cardinal; Default: Integer): Integer;
var
  Mx: Cardinal;
  R: Int64;
begin
  if M = 0 then Exit(Default);
  Mx := MaskMax(M);
  R := (V and M) shr MaskShift(M);
  if Mx <> 255 then R := (R * 255 + Mx div 2) div Mx;
  if R > 255 then R := 255;
  Result := R;
end;

function LoadDDS(S: TStream): TImgDocument;
const
  F = 'DDS';
var
  B: TBuf;
  W, H, PfFlags, FourCC, BitCount, RM, GM, BM, AM, Dxgi: Cardinal;
  DataOfs, Kind, Bpp, X, Y, BX, BY, I, J, Pitch, PO: Integer;
  BlockBytes, BlocksX, BlocksY: Integer;
  Premul: Boolean;
  R: TRaster;
  Px: TBlockPixels;
  V: Cardinal;
  P: TPixel;
  FC: string;

  procedure Unpremul(var Q: TPixel);
  begin
    if Q.A = 0 then Exit;
    Q.R := Min(255, (Q.R * 255 + Q.A div 2) div Q.A);
    Q.G := Min(255, (Q.G * 255 + Q.A div 2) div Q.A);
    Q.B := Min(255, (Q.B * 255 + Q.A div 2) div Q.A);
  end;

begin
  ReadAll(S, B);
  if (B.Len < 128) or not IsDDS(B.D) then Fail(F, 'not a DDS file');
  if LE32(B, 4, F) <> 124 then Fail(F, 'invalid header size');
  H := LE32(B, 12, F);
  W := LE32(B, 16, F);
  CheckSize(W, H, F);
  PfFlags := LE32(B, 80, F);
  FourCC := LE32(B, 84, F);
  BitCount := LE32(B, 88, F);
  RM := LE32(B, 92, F);
  GM := LE32(B, 96, F);
  BM := LE32(B, 100, F);
  AM := LE32(B, 104, F);
  DataOfs := 128;
  Premul := False;
  (* Kind: 1..3 = BC1..BC3, 10 = RGBA8 bytes, 11 = BGRA8, 12 = BGRX8, 20 = mask based *)
  Kind := 0;
  if (PfFlags and 4) <> 0 then
  begin
    FC := Char(FourCC and $FF) + Char((FourCC shr 8) and $FF) + Char((FourCC shr 16) and $FF) +
      Char((FourCC shr 24) and $FF);
    if FC = 'DXT1' then Kind := 1
    else if FC = 'DXT2' then begin Kind := 2; Premul := True; end
    else if FC = 'DXT3' then Kind := 2
    else if FC = 'DXT4' then begin Kind := 3; Premul := True; end
    else if FC = 'DXT5' then Kind := 3
    else if FC = 'DX10' then
    begin
      Dxgi := LE32(B, 128, F);
      DataOfs := 148;
      case Dxgi of
        70, 71, 72: Kind := 1;
        73, 74, 75: Kind := 2;
        76, 77, 78: Kind := 3;
        27, 28, 29: Kind := 10;
        87, 90, 91: Kind := 11;
        88, 92, 93: Kind := 12;
      else
        Fail(F, Format('DXGI format %d is not supported', [Dxgi]));
      end;
    end
    else
      Fail(F, 'compression "' + FC + '" is not supported');
  end
  else
  begin
    if not ((BitCount = 8) or (BitCount = 16) or (BitCount = 24) or (BitCount = 32)) then
      Fail(F, 'unsupported bit count');
    if (PfFlags and $1) = 0 then AM := 0; (* no ALPHAPIXELS *)
    (* masks reaching past the pixel size are bogus (some writers put
       $FF000000 in every mask of an 8-bit luminance file) *)
    if BitCount < 32 then
    begin
      V := (Cardinal(1) shl BitCount) - 1;
      if (RM and not V) <> 0 then
        if (PfFlags and $20000) <> 0 then RM := $FF else RM := 0;
      if (GM and not V) <> 0 then GM := 0;
      if (BM and not V) <> 0 then BM := 0;
      if (AM and not V) <> 0 then AM := 0;
    end;
    if (PfFlags and ($40 or $20000 or $2 or $200)) = 0 then
      Fail(F, 'unsupported pixel format');
    Kind := 20;
  end;
  (* the pixel data must be present before anything large is allocated *)
  case Kind of
    1: NeedB(B, DataOfs, Int64((W + 3) div 4) * ((H + 3) div 4) * 8, F);
    2, 3: NeedB(B, DataOfs, Int64((W + 3) div 4) * ((H + 3) div 4) * 16, F);
    10, 11, 12: NeedB(B, DataOfs, Int64(W) * H * 4, F);
  else
    NeedB(B, DataOfs, Int64(W) * H * (BitCount div 8), F);
  end;

  R := TRaster.Create(W, H);
  try
    case Kind of
      1, 2, 3:
        begin
          if Kind = 1 then BlockBytes := 8 else BlockBytes := 16;
          BlocksX := (W + 3) div 4;
          BlocksY := (H + 3) div 4;
          NeedB(B, DataOfs, Int64(BlocksX) * BlocksY * BlockBytes, F);
          for BY := 0 to BlocksY - 1 do
            for BX := 0 to BlocksX - 1 do
            begin
              PO := DataOfs + (BY * BlocksX + BX) * BlockBytes;
              case Kind of
                1: DecodeBC1Block(B.D, PO, Px, False);
                2: DecodeBC2Block(B.D, PO, Px);
              else
                DecodeBC3Block(B.D, PO, Px);
              end;
              for J := 0 to 3 do
                for I := 0 to 3 do
                begin
                  X := BX * 4 + I;
                  Y := BY * 4 + J;
                  if (X < Integer(W)) and (Y < Integer(H)) then
                  begin
                    P := Px[J * 4 + I];
                    if Premul then Unpremul(P);
                    SetPx(R, Y * Integer(W) + X, P);
                  end;
                end;
            end;
        end;
      10, 11, 12:
        begin
          NeedB(B, DataOfs, Int64(W) * H * 4, F);
          for I := 0 to Integer(W * H) - 1 do
          begin
            PO := DataOfs + I * 4;
            if Kind = 10 then
              P := MakePixel(B.D[PO], B.D[PO + 1], B.D[PO + 2], B.D[PO + 3])
            else
              P := MakePixel(B.D[PO + 2], B.D[PO + 1], B.D[PO], B.D[PO + 3]);
            if Kind = 12 then P.A := 255;
            SetPx(R, I, P);
          end;
        end;
    else
      begin
        Bpp := BitCount div 8;
        Pitch := Integer(W) * Bpp;
        NeedB(B, DataOfs, Int64(Pitch) * H, F);
        for Y := 0 to Integer(H) - 1 do
          for X := 0 to Integer(W) - 1 do
          begin
            PO := DataOfs + Y * Pitch + X * Bpp;
            V := 0;
            for I := Bpp - 1 downto 0 do V := (V shl 8) or B.D[PO + I];
            if (PfFlags and $20000) <> 0 then
            begin
              (* luminance (+ alpha) *)
              J := MaskVal(V, RM, 0);
              P := MakePixel(J, J, J, MaskVal(V, AM, 255));
            end
            else if (PfFlags and ($40 or $200)) = 0 then
              P := MakePixel(0, 0, 0, MaskVal(V, AM, 255)) (* alpha only *)
            else
              P := MakePixel(MaskVal(V, RM, 0), MaskVal(V, GM, 0), MaskVal(V, BM, 0), MaskVal(V, AM, 255));
            SetPx(R, Y * Integer(W) + X, P);
          end;
      end;
    end;
  except
    R.Free;
    raise;
  end;
  Result := DocFromRaster(R);
end;

procedure SaveDDS(Doc: TImgDocument; S: TStream);
var
  R: TRaster;
  M: TMemoryStream;
  I: Integer;
begin
  R := Flatten(Doc);
  M := TMemoryStream.Create;
  try
    WStr(M, 'DDS ');
    WLE32(M, 124);
    WLE32(M, $1 or $2 or $4 or $8 or $1000); (* CAPS HEIGHT WIDTH PITCH PIXELFORMAT *)
    WLE32(M, R.Height);
    WLE32(M, R.Width);
    WLE32(M, R.Width * 4);
    WLE32(M, 0); (* depth *)
    WLE32(M, 0); (* mip count *)
    for I := 1 to 11 do WLE32(M, 0);
    WLE32(M, 32);           (* pixel format size *)
    WLE32(M, $40 or $1);    (* RGB | ALPHAPIXELS *)
    WLE32(M, 0);            (* fourcc *)
    WLE32(M, 32);
    WLE32(M, $00FF0000);
    WLE32(M, $0000FF00);
    WLE32(M, $000000FF);
    WLE32(M, $FF000000);
    WLE32(M, $1000);        (* DDSCAPS_TEXTURE *)
    WLE32(M, 0);
    WLE32(M, 0);
    WLE32(M, 0);
    WLE32(M, 0);
    (* TPixel is BGRA in memory, exactly the DDS layout *)
    M.WriteBuffer(R.Data[0], R.Width * R.Height * 4);
    M.Position := 0;
    S.CopyFrom(M, M.Size);
  finally
    M.Free;
    R.Free;
  end;
end;

(* ====================================================================== *)
(* XPM                                                                    *)
(* ====================================================================== *)

type
  TNamedColor = record
    N: string;
    C: Cardinal; (* $RRGGBB *)
  end;

const
  NamedColors: array[0..41] of TNamedColor = (
    (N: 'black'; C: $000000), (N: 'white'; C: $FFFFFF), (N: 'red'; C: $FF0000),
    (N: 'green'; C: $00FF00), (N: 'blue'; C: $0000FF), (N: 'yellow'; C: $FFFF00),
    (N: 'cyan'; C: $00FFFF), (N: 'magenta'; C: $FF00FF), (N: 'gray'; C: $BEBEBE),
    (N: 'grey'; C: $BEBEBE), (N: 'darkgray'; C: $A9A9A9), (N: 'darkgrey'; C: $A9A9A9),
    (N: 'lightgray'; C: $D3D3D3), (N: 'lightgrey'; C: $D3D3D3), (N: 'dimgray'; C: $696969),
    (N: 'dimgrey'; C: $696969), (N: 'orange'; C: $FFA500), (N: 'brown'; C: $A52A2A),
    (N: 'pink'; C: $FFC0CB), (N: 'purple'; C: $A020F0), (N: 'violet'; C: $EE82EE),
    (N: 'navy'; C: $000080), (N: 'navyblue'; C: $000080), (N: 'maroon'; C: $B03060),
    (N: 'gold'; C: $FFD700), (N: 'silver'; C: $C0C0C0), (N: 'darkred'; C: $8B0000),
    (N: 'darkgreen'; C: $006400), (N: 'darkblue'; C: $00008B), (N: 'lightblue'; C: $ADD8E6),
    (N: 'skyblue'; C: $87CEEB), (N: 'forestgreen'; C: $228B22), (N: 'tan'; C: $D2B48C),
    (N: 'beige'; C: $F5F5DC), (N: 'khaki'; C: $F0E68C), (N: 'salmon'; C: $FA8072),
    (N: 'turquoise'; C: $40E0D0), (N: 'steelblue'; C: $4682B4), (N: 'wheat'; C: $F5DEB3),
    (N: 'lightyellow'; C: $FFFFE0), (N: 'darkorange'; C: $FF8C00), (N: 'gainsboro'; C: $DCDCDC));

function HexVal(C: Char): Integer;
begin
  case C of
    '0'..'9': Result := Ord(C) - Ord('0');
    'a'..'f': Result := Ord(C) - Ord('a') + 10;
    'A'..'F': Result := Ord(C) - Ord('A') + 10;
  else
    Result := -1;
  end;
end;

function XPMParseColor(const Spec: string; out Px: TPixel): Boolean;
var
  T, Digits: string;
  I, N, K, V, D: Integer;
  Comp: array[0..2] of Integer;
begin
  Result := False;
  Px := MakePixel(0, 0, 0, 255);
  T := '';
  for I := 1 to Length(Spec) do
    if Spec[I] > ' ' then T := T + LowerCase(Spec[I]);
  if T = '' then Exit;
  if (T = 'none') or (T = 'transparent') then
  begin
    Px := MakePixel(0, 0, 0, 0);
    Exit(True);
  end;
  if T[1] = '#' then
  begin
    Digits := Copy(T, 2, MaxInt);
    N := Length(Digits);
    if (N = 0) or (N mod 3 <> 0) or (N > 12) then Exit;
    K := N div 3;
    for I := 0 to 2 do
    begin
      V := 0;
      for D := 1 to K do
      begin
        if HexVal(Digits[I * K + D]) < 0 then Exit;
        V := V * 16 + HexVal(Digits[I * K + D]);
      end;
      (* scale to 8 bits *)
      case K of
        1: Comp[I] := V * 17;
        2: Comp[I] := V;
        3: Comp[I] := V shr 4;
      else
        Comp[I] := V shr 8;
      end;
    end;
    Px := MakePixel(Comp[0], Comp[1], Comp[2]);
    Exit(True);
  end;
  for I := 0 to High(NamedColors) do
    if NamedColors[I].N = T then
    begin
      Px := MakePixel((NamedColors[I].C shr 16) and $FF, (NamedColors[I].C shr 8) and $FF,
        NamedColors[I].C and $FF);
      Exit(True);
    end;
  if ((Copy(T, 1, 4) = 'gray') or (Copy(T, 1, 4) = 'grey')) and (Length(T) > 4) and (Length(T) <= 7) then
  begin
    V := StrToIntDef(Copy(T, 5, 3), -1);
    if (V >= 0) and (V <= 100) then
    begin
      V := (V * 255 + 50) div 100;
      Px := MakePixel(V, V, V);
      Exit(True);
    end;
  end;
end;

function IsXPM(const Header: TBytes): Boolean;
begin
  Result := Pos('/* XPM */', HeaderText(Header)) > 0;
end;

(* collects the C string literals of the file, skipping comments *)
procedure CollectCStrings(const Txt: string; List: TStrings);
var
  I, N, Start: Integer;
  Cur: string;
begin
  I := 1;
  N := Length(Txt);
  while I <= N do
  begin
    if (Txt[I] = '/') and (I < N) and (Txt[I + 1] = '*') then
    begin
      Inc(I, 2);
      while (I < N) and not ((Txt[I] = '*') and (Txt[I + 1] = '/')) do Inc(I);
      Inc(I, 2);
    end
    else if (Txt[I] = '/') and (I < N) and (Txt[I + 1] = '/') then
    begin
      while (I <= N) and (Txt[I] <> #10) do Inc(I);
    end
    else if Txt[I] = '"' then
    begin
      Inc(I);
      Start := I;
      while (I <= N) and (Txt[I] <> '"') and (Txt[I] <> '\') do Inc(I);
      Cur := Copy(Txt, Start, I - Start);
      (* rare: escapes inside the string *)
      while (I <= N) and (Txt[I] <> '"') do
      begin
        if (Txt[I] = '\') and (I < N) then Inc(I);
        Cur := Cur + Txt[I];
        Inc(I);
      end;
      Inc(I);
      List.Add(Cur);
    end
    else
      Inc(I);
  end;
end;

procedure SplitWords(const S: string; L: TStrings);
var
  I: Integer;
  Cur: string;
begin
  L.Clear;
  Cur := '';
  for I := 1 to Length(S) do
    if S[I] <= ' ' then
    begin
      if Cur <> '' then L.Add(Cur);
      Cur := '';
    end
    else
      Cur := Cur + S[I];
  if Cur <> '' then L.Add(Cur);
end;

function LoadXPM(S: TStream): TImgDocument;
const
  F = 'XPM';
var
  B: TBuf;
  Strs, Words: TStringList;
  Keys: TStringList;
  W, H, NC, Cpp, I, J, K, X, Y, Best, Pri: Integer;
  Colors: array of TPixel;
  Map1: array of Integer;
  Key, Line, Val, Ctx, BestVal: string;
  R: TRaster;
  Px: TPixel;

  function Priority(const C: string): Integer;
  begin
    if C = 'c' then Result := 4
    else if C = 'g' then Result := 3
    else if C = 'g4' then Result := 2
    else if C = 'm' then Result := 1
    else Result := 0;
  end;

  function KeyIndex(const KS: string): Integer;
  var
    Idx: Integer;
  begin
    if Cpp = 1 then
      Result := Map1[Ord(KS[1]) and $FF]
    else if Cpp = 2 then
      Result := Map1[(Ord(KS[1]) and $FF) * 256 + (Ord(KS[2]) and $FF)]
    else if Keys.Find(KS, Idx) then
      Result := Integer(NativeInt(Keys.Objects[Idx]))
    else
      Result := -1;
  end;

begin
  ReadAll(S, B);
  Strs := TStringList.Create;
  Words := TStringList.Create;
  Keys := TStringList.Create;
  R := nil;
  try
    CollectCStrings(BufToStr(B), Strs);
    if Strs.Count < 2 then Fail(F, 'not an XPM file');
    SplitWords(Strs[0], Words);
    if Words.Count < 4 then Fail(F, 'invalid header');
    W := StrToIntDef(Words[0], -1);
    H := StrToIntDef(Words[1], -1);
    NC := StrToIntDef(Words[2], -1);
    Cpp := StrToIntDef(Words[3], -1);
    CheckSize(W, H, F);
    if (Cpp < 1) or (Cpp > 8) then Fail(F, 'invalid characters per pixel');
    if (NC < 1) or (NC > Strs.Count) then Fail(F, 'invalid colour count');
    if Strs.Count < 1 + NC + H then Fail(F, 'truncated file');
    SetLength(Colors, NC);
    if Cpp = 1 then SetLength(Map1, 256)
    else if Cpp = 2 then SetLength(Map1, 65536);
    for I := 0 to High(Map1) do Map1[I] := -1;
    Keys.Sorted := True;
    Keys.CaseSensitive := True;
    Keys.Duplicates := dupIgnore;
    for I := 0 to NC - 1 do
    begin
      Line := Strs[1 + I];
      if Length(Line) < Cpp then Fail(F, 'invalid colour line');
      Key := Copy(Line, 1, Cpp);
      SplitWords(Copy(Line, Cpp + 1, MaxInt), Words);
      Best := -1;
      BestVal := '';
      Ctx := '';
      Val := '';
      J := 0;
      while J <= Words.Count do
      begin
        if (J = Words.Count) or (Priority(Words[J]) > 0) or (Words[J] = 's') then
        begin
          if (Ctx <> '') and (Val <> '') then
          begin
            Pri := Priority(Ctx);
            if Pri > Best then
            begin
              Best := Pri;
              BestVal := Val;
            end;
          end;
          if J < Words.Count then Ctx := Words[J];
          Val := '';
        end
        else
        begin
          if Val <> '' then Val := Val + ' ';
          Val := Val + Words[J];
        end;
        Inc(J);
      end;
      if (Best <= 0) or not XPMParseColor(BestVal, Px) then
        Px := MakePixel(0, 0, 0, 255); (* unknown colour name: black *)
      Colors[I] := Px;
      if Cpp = 1 then Map1[Ord(Key[1]) and $FF] := I
      else if Cpp = 2 then Map1[(Ord(Key[1]) and $FF) * 256 + (Ord(Key[2]) and $FF)] := I
      else Keys.AddObject(Key, TObject(NativeInt(I)));
    end;
    for Y := 0 to H - 1 do
      if Length(Strs[1 + NC + Y]) < W * Cpp then Fail(F, 'short pixel row');
    R := TRaster.Create(W, H);
    for Y := 0 to H - 1 do
    begin
      Line := Strs[1 + NC + Y];
      if Length(Line) < W * Cpp then Fail(F, 'short pixel row');
      for X := 0 to W - 1 do
      begin
        if Cpp <= 2 then
        begin
          if Cpp = 1 then K := Map1[Ord(Line[X + 1]) and $FF]
          else K := Map1[(Ord(Line[X * 2 + 1]) and $FF) * 256 + (Ord(Line[X * 2 + 2]) and $FF)];
        end
        else
          K := KeyIndex(Copy(Line, X * Cpp + 1, Cpp));
        if K < 0 then Fail(F, 'undefined pixel key');
        SetPx(R, Y * W + X, Colors[K]);
      end;
    end;
  except
    R.Free;
    Strs.Free;
    Words.Free;
    Keys.Free;
    raise;
  end;
  Strs.Free;
  Words.Free;
  Keys.Free;
  Result := DocFromRaster(R);
end;

const
  XpmChars = '#$%&''()*+,-./0123456789:;<=>?@ABCDEFGHIJKLMNOPQRSTUVWXYZ[]^_`abcdefghijklmnopqrstuvwxyz{|}~';

type
  TCardArray = array of Cardinal;
  TIntArray = array of Integer;

procedure SaveXPM(Doc: TImgDocument; S: TStream);
var
  R: TRaster;
  N, I, J, Cpp, Base, HSize, H, NColors: Integer;
  HKey: TCardArray;
  HIdx: TIntArray;
  PixIdx: TIntArray;
  ColorKeys: TCardArray;
  K: Cardinal;
  P: TPixel;
  SB: TStringList;
  Line: string;

  function CodeFor(Index: Integer): string;
  var
    D, V: Integer;
  begin
    SetLength(Result, Cpp);
    V := Index;
    for D := Cpp downto 1 do
    begin
      Result[D] := XpmChars[V mod Base + 1];
      V := V div Base;
    end;
  end;

begin
  R := Flatten(Doc);
  SB := TStringList.Create;
  try
    N := R.Width * R.Height;
    HSize := 1024;
    while HSize < N * 2 do HSize := HSize * 2;
    if HSize > 1 shl 26 then HSize := 1 shl 26;
    SetLength(HKey, HSize);
    SetLength(HIdx, HSize);
    for I := 0 to HSize - 1 do HIdx[I] := -1;
    SetLength(PixIdx, N);
    SetLength(ColorKeys, 0);
    NColors := 0;
    for I := 0 to N - 1 do
    begin
      P := R.Data[I];
      if P.A < 128 then K := $FF000000
      else K := (Cardinal(P.R) shl 16) or (Cardinal(P.G) shl 8) or P.B;
      H := Integer(((K * 2654435761) shr 6) and Cardinal(HSize - 1));
      while (HIdx[H] >= 0) and (HKey[H] <> K) do H := (H + 1) and (HSize - 1);
      if HIdx[H] < 0 then
      begin
        HKey[H] := K;
        HIdx[H] := NColors;
        if NColors >= Length(ColorKeys) then SetLength(ColorKeys, NColors * 2 + 16);
        ColorKeys[NColors] := K;
        Inc(NColors);
      end;
      PixIdx[I] := HIdx[H];
    end;
    Base := Length(XpmChars);
    Cpp := 1;
    J := Base;
    while J < NColors do
    begin
      Inc(Cpp);
      J := J * Base;
    end;
    SB.Add('/* XPM */');
    SB.Add('static char *image[] = {');
    SB.Add('/* columns rows colors chars-per-pixel */');
    SB.Add(Format('"%d %d %d %d ",', [R.Width, R.Height, NColors, Cpp]));
    for I := 0 to NColors - 1 do
      if ColorKeys[I] = $FF000000 then
        SB.Add('"' + CodeFor(I) + ' c None",')
      else
        SB.Add('"' + CodeFor(I) + ' c #' + IntToHex(Integer(ColorKeys[I]), 6) + '",');
    SB.Add('/* pixels */');
    for J := 0 to R.Height - 1 do
    begin
      Line := '"';
      for I := 0 to R.Width - 1 do Line := Line + CodeFor(PixIdx[J * R.Width + I]);
      if J < R.Height - 1 then Line := Line + '",' else Line := Line + '"';
      SB.Add(Line);
    end;
    SB.Add('};');
    SB.LineBreak := #10;
    WStr(S, SB.Text);
  finally
    SB.Free;
    R.Free;
  end;
end;

(* ====================================================================== *)
(* XBM                                                                    *)
(* ====================================================================== *)

function IsXBM(const Header: TBytes): Boolean;
var
  T: string;
begin
  T := TrimLeft(HeaderText(Header));
  Result := (Copy(T, 1, 7) = '#define') and (Pos('_width', T) > 0);
end;

function LoadXBM(S: TStream): TImgDocument;
const
  F = 'XBM';
var
  B: TBuf;
  T, Tok, Name: string;
  I, N, W, H, Brace, X, Y, PerRow, Needed, Cnt, V, Unit_: Integer;
  Vals: TIntArray;
  Short: Boolean;
  R: TRaster;

  function NextToken: string;
  begin
    while (I <= N) and (T[I] <= ' ') do Inc(I);
    Result := '';
    while (I <= N) and (T[I] > ' ') do
    begin
      Result := Result + T[I];
      Inc(I);
    end;
  end;

begin
  ReadAll(S, B);
  T := BufToStr(B);
  N := Length(T);
  W := -1;
  H := -1;
  Brace := Pos('{', T);
  if Brace = 0 then Fail(F, 'not an XBM file');
  (* #define lines before the data *)
  I := 1;
  while I < Brace do
  begin
    Tok := NextToken;
    if Tok = '' then Break;
    if Tok = '#define' then
    begin
      Name := NextToken;
      Tok := NextToken;
      if (Length(Name) >= 6) and (Copy(Name, Length(Name) - 5, 6) = '_width') then
        W := StrToIntDef(Tok, -1)
      else if (Length(Name) >= 7) and (Copy(Name, Length(Name) - 6, 7) = '_height') then
        H := StrToIntDef(Tok, -1)
      else if Name = 'width' then W := StrToIntDef(Tok, -1)
      else if Name = 'height' then H := StrToIntDef(Tok, -1);
    end;
  end;
  CheckSize(W, H, F);
  Short := Pos('short', Copy(T, 1, Brace)) > 0;
  if Short then Unit_ := 16 else Unit_ := 8;
  PerRow := (W + Unit_ - 1) div Unit_;
  Needed := PerRow * H;
  if Int64(Needed) > Int64(N) then Fail(F, 'truncated data');
  SetLength(Vals, Needed);
  Cnt := 0;
  I := Brace + 1;
  while (I <= N) and (Cnt < Needed) do
  begin
    while (I <= N) and not (CharInSet(T[I], ['0'..'9', '}'])) do Inc(I);
    if (I > N) or (T[I] = '}') then Break;
    if (T[I] = '0') and (I < N) and ((T[I + 1] = 'x') or (T[I + 1] = 'X')) then
    begin
      Inc(I, 2);
      V := 0;
      while (I <= N) and (HexVal(T[I]) >= 0) do
      begin
        V := ((V shl 4) or HexVal(T[I])) and $FFFF;
        Inc(I);
      end;
    end
    else
    begin
      V := 0;
      while (I <= N) and CharInSet(T[I], ['0'..'9']) do
      begin
        V := (V * 10 + Ord(T[I]) - Ord('0')) and $FFFF;
        Inc(I);
      end;
    end;
    Vals[Cnt] := V;
    Inc(Cnt);
  end;
  if Cnt < Needed then Fail(F, 'truncated data');
  R := TRaster.Create(W, H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      if (Vals[Y * PerRow + X div Unit_] shr (X mod Unit_)) and 1 <> 0 then
        SetPx(R, Y * W + X, clBlackPx)
      else
        SetPx(R, Y * W + X, clWhitePx);
  Result := DocFromRaster(R);
end;

function IsInk(const P: TPixel): Boolean;
begin
  Result := (P.A >= 128) and (Luminance(P) < 128);
end;

procedure SaveXBM(Doc: TImgDocument; S: TStream);
var
  R: TRaster;
  SB: TStringList;
  Line: string;
  X, Y, BX, V, PerRow, Cnt, Total: Integer;
begin
  R := Flatten(Doc);
  SB := TStringList.Create;
  try
    SB.Add('#define image_width ' + IntToStr(R.Width));
    SB.Add('#define image_height ' + IntToStr(R.Height));
    SB.Add('static unsigned char image_bits[] = {');
    PerRow := (R.Width + 7) div 8;
    Total := PerRow * R.Height;
    Cnt := 0;
    Line := ' ';
    for Y := 0 to R.Height - 1 do
      for BX := 0 to PerRow - 1 do
      begin
        V := 0;
        for X := 0 to 7 do
          if (BX * 8 + X < R.Width) and IsInk(R.Data[Y * R.Width + BX * 8 + X]) then
            V := V or (1 shl X);
        Inc(Cnt);
        Line := Line + ' 0x' + LowerCase(IntToHex(V, 2));
        if Cnt < Total then Line := Line + ',';
        if (Cnt mod 12 = 0) or (Cnt = Total) then
        begin
          if Cnt = Total then Line := Line + ' };';
          SB.Add(Line);
          Line := ' ';
        end;
      end;
    SB.LineBreak := #10;
    WStr(S, SB.Text);
  finally
    SB.Free;
    R.Free;
  end;
end;

(* ====================================================================== *)
(* SGI                                                                    *)
(* ====================================================================== *)

function IsSGI(const Header: TBytes): Boolean;
begin
  Result := (Length(Header) >= 4) and (Header[0] = $01) and (Header[1] = $DA) and
    (Header[2] <= 1) and (Header[3] in [1, 2]);
end;

function LoadSGI(S: TStream): TImgDocument;
const
  F = 'SGI';
var
  B: TBuf;
  Storage, Bpc, Dim, XS, YS, ZS, Z, Y, X, Ch, UseZ: Integer;
  Planes: array[0..3] of TBytes;
  RowStart, RowLen, P, PEnd: Int64;
  OutX, Cnt, V, K: Integer;
  R: TRaster;
  G, A: Integer;

  function Unit_(Ofs: Int64): Integer;
  begin
    if Bpc = 1 then Result := B.D[Ofs]
    else Result := (B.D[Ofs] shl 8) or B.D[Ofs + 1];
  end;

  function To8(V8: Integer): Integer;
  begin
    if Bpc = 1 then Result := V8 else Result := V8 shr 8;
  end;

begin
  ReadAll(S, B);
  if (B.Len < 512) or not IsSGI(B.D) then Fail(F, 'not an SGI image');
  Storage := B.D[2];
  Bpc := B.D[3];
  Dim := BE16(B, 4, F);
  XS := BE16(B, 6, F);
  YS := BE16(B, 8, F);
  ZS := BE16(B, 10, F);
  if Dim = 1 then begin YS := 1; ZS := 1; end
  else if Dim = 2 then ZS := 1
  else if Dim <> 3 then Fail(F, 'invalid dimension');
  CheckSize(XS, YS, F);
  if ZS < 1 then Fail(F, 'invalid channel count');
  if BE32(B, 104, F) <> 0 then Fail(F, 'colour-mapped SGI images are not supported');
  if (Int64(XS) * YS > 16 * 1024 * 1024) and (Int64(XS) * YS > Int64(B.Len) * 256) then
    Fail(F, 'image size is implausible for the amount of data');
  UseZ := Min(ZS, 4);
  for Z := 0 to UseZ - 1 do
  begin
    SetLength(Planes[Z], XS * YS);
    FillChar(Planes[Z][0], XS * YS, 0);
  end;
  if Storage = 0 then
  begin
    NeedB(B, 512, Int64(XS) * YS * UseZ * Bpc, F);
    for Z := 0 to UseZ - 1 do
      for Y := 0 to YS - 1 do
        for X := 0 to XS - 1 do
          Planes[Z][Y * XS + X] := To8(Unit_(512 + ((Int64(Z) * YS + Y) * XS + X) * Bpc));
  end
  else
  begin
    NeedB(B, 512, Int64(YS) * ZS * 8, F);
    for Z := 0 to UseZ - 1 do
      for Y := 0 to YS - 1 do
      begin
        RowStart := BE32(B, 512 + (Z * YS + Y) * 4, F);
        RowLen := BE32(B, 512 + (Int64(ZS) * YS + Z * YS + Y) * 4, F);
        if RowStart >= B.Len then Continue;
        PEnd := Min(RowStart + RowLen, Int64(B.Len));
        PEnd := PEnd - ((PEnd - RowStart) mod Bpc);
        P := RowStart;
        OutX := 0;
        while (P + Bpc <= PEnd) and (OutX < XS) do
        begin
          V := Unit_(P);
          Inc(P, Bpc);
          Cnt := V and $7F;
          if Cnt = 0 then Break;
          if (V and $80) <> 0 then
          begin
            for K := 1 to Cnt do
            begin
              if (P + Bpc > PEnd) or (OutX >= XS) then Break;
              Planes[Z][Y * XS + OutX] := To8(Unit_(P));
              Inc(P, Bpc);
              Inc(OutX);
            end;
          end
          else
          begin
            if P + Bpc > PEnd then Break;
            V := To8(Unit_(P));
            Inc(P, Bpc);
            for K := 1 to Cnt do
            begin
              if OutX >= XS then Break;
              Planes[Z][Y * XS + OutX] := V;
              Inc(OutX);
            end;
          end;
        end;
      end;
  end;
  R := TRaster.Create(XS, YS);
  for Y := 0 to YS - 1 do
    for X := 0 to XS - 1 do
    begin
      Ch := Y * XS + X; (* file rows are bottom-up *)
      K := (YS - 1 - Y) * XS + X;
      case UseZ of
        1: begin G := Planes[0][Ch]; SetPx(R, K, MakePixel(G, G, G)); end;
        2:
          begin
            G := Planes[0][Ch];
            A := Planes[1][Ch];
            SetPx(R, K, MakePixel(G, G, G, A));
          end;
        3: SetPx(R, K, MakePixel(Planes[0][Ch], Planes[1][Ch], Planes[2][Ch]));
      else
        SetPx(R, K, MakePixel(Planes[0][Ch], Planes[1][Ch], Planes[2][Ch], Planes[3][Ch]));
      end;
    end;
  Result := DocFromRaster(R);
end;

procedure SgiRleRow(const Src: TBytes; N: Integer; Dst: TStream);
var
  I, Start: Integer;
  V: Byte;
begin
  I := 0;
  while I < N do
  begin
    Start := I;
    while (I < N) and (I - Start < 126) and
      not ((I + 2 < N) and (Src[I] = Src[I + 1]) and (Src[I] = Src[I + 2])) do Inc(I);
    if I > Start then
    begin
      W8(Dst, $80 or (I - Start));
      Dst.WriteBuffer(Src[Start], I - Start);
    end;
    if I < N then
    begin
      Start := I;
      V := Src[I];
      while (I < N) and (Src[I] = V) and (I - Start < 126) do Inc(I);
      W8(Dst, I - Start);
      W8(Dst, V);
    end;
  end;
  W8(Dst, 0);
end;

procedure SaveSGI(Doc: TImgDocument; S: TStream);
var
  R: TRaster;
  M: TMemoryStream;
  ZS, Z, Y, X, I: Integer;
  Row: TBytes;
  Starts, Lens: TCardArray;
  P: TPixel;
  Name: string;
begin
  R := Flatten(Doc);
  M := TMemoryStream.Create;
  try
    if (R.Width > 65535) or (R.Height > 65535) then raise EImgFormat.Create('SGI: image too large');
    if HasAlpha(R) then ZS := 4 else ZS := 3;
    WBE16(M, 474);
    W8(M, 1);     (* RLE *)
    W8(M, 1);     (* 1 byte per channel *)
    WBE16(M, 3);
    WBE16(M, R.Width);
    WBE16(M, R.Height);
    WBE16(M, ZS);
    WBE32(M, 0);
    WBE32(M, 255);
    WBE32(M, 0);
    Name := 'FMXPaint';
    WStr(M, Name);
    for I := Length(Name) to 79 do W8(M, 0);
    WBE32(M, 0);  (* normal colormap *)
    while M.Position < 512 do W8(M, 0);
    SetLength(Starts, R.Height * ZS);
    SetLength(Lens, R.Height * ZS);
    for I := 0 to 2 * R.Height * ZS - 1 do WBE32(M, 0);
    SetLength(Row, R.Width);
    for Z := 0 to ZS - 1 do
      for Y := 0 to R.Height - 1 do
      begin
        for X := 0 to R.Width - 1 do
        begin
          P := R.Data[(R.Height - 1 - Y) * R.Width + X];
          case Z of
            0: Row[X] := P.R;
            1: Row[X] := P.G;
            2: Row[X] := P.B;
          else
            Row[X] := P.A;
          end;
        end;
        Starts[Z * R.Height + Y] := M.Position;
        SgiRleRow(Row, R.Width, M);
        Lens[Z * R.Height + Y] := M.Position - Starts[Z * R.Height + Y];
      end;
    M.Position := 512;
    for I := 0 to High(Starts) do WBE32(M, Starts[I]);
    for I := 0 to High(Lens) do WBE32(M, Lens[I]);
    M.Position := 0;
    S.CopyFrom(M, M.Size);
  finally
    M.Free;
    R.Free;
  end;
end;

(* ====================================================================== *)
(* Sun Raster                                                             *)
(* ====================================================================== *)

function IsSunRaster(const Header: TBytes): Boolean;
begin
  Result := (Length(Header) >= 4) and (Header[0] = $59) and (Header[1] = $A6) and
    (Header[2] = $6A) and (Header[3] = $95);
end;

function LoadSunRaster(S: TStream): TImgDocument;
const
  F = 'Sun Raster';
var
  B: TBuf;
  W, H, Depth, Typ, MapType, MapLen, NMap, RowBytes, X, Y, I, Idx: Integer;
  DataOfs, Total, P, OutPos, Cnt: Int64;
  Pix: TBytes;
  Map: array[0..2, 0..255] of Byte;
  R: TRaster;
  Base: Int64;
  V: Byte;
  AllZeroAlpha: Boolean;
begin
  ReadAll(S, B);
  if (B.Len < 32) or not IsSunRaster(B.D) then Fail(F, 'not a Sun raster file');
  if BE32(B, 4, F) > Cardinal(MaxImageDim) then Fail(F, 'image too large');
  if BE32(B, 8, F) > Cardinal(MaxImageDim) then Fail(F, 'image too large');
  W := BE32(B, 4, F);
  H := BE32(B, 8, F);
  CheckSize(W, H, F);
  if BE32(B, 12, F) > 32 then Fail(F, 'unsupported depth');
  Depth := BE32(B, 12, F);
  if BE32(B, 20, F) > 5 then Fail(F, 'unsupported raster type');
  Typ := BE32(B, 20, F);
  if BE32(B, 24, F) > 2 then Fail(F, 'unsupported colour map type');
  MapType := BE32(B, 24, F);
  if BE32(B, 28, F) > Cardinal(B.Len) then Fail(F, 'truncated colour map');
  MapLen := BE32(B, 28, F);
  if not ((Depth = 1) or (Depth = 8) or (Depth = 24) or (Depth = 32)) then Fail(F, 'unsupported depth');
  if Typ > 3 then Fail(F, 'unsupported raster type');
  FillChar(Map, SizeOf(Map), 0);
  NMap := 0;
  NeedB(B, 32, MapLen, F);
  if (MapType = 1) and (MapLen > 0) then
  begin
    NMap := Min(MapLen div 3, 256);
    for I := 0 to NMap - 1 do
    begin
      Map[0, I] := B.D[32 + I];
      Map[1, I] := B.D[32 + MapLen div 3 + I];
      Map[2, I] := B.D[32 + 2 * (MapLen div 3) + I];
    end;
  end;
  DataOfs := 32 + MapLen;
  RowBytes := ((W * Depth + 15) div 16) * 2;
  Total := Int64(RowBytes) * H;
  if Typ = 2 then
  begin
    if Total > (Int64(B.Len) + 64) * 128 then Fail(F, 'image size is implausible for the amount of data');
    SetLength(Pix, Total);
    FillChar(Pix[0], Total, 0);
    P := DataOfs;
    OutPos := 0;
    while (OutPos < Total) and (P < B.Len) do
    begin
      V := B.D[P];
      Inc(P);
      if V <> $80 then
      begin
        Pix[OutPos] := V;
        Inc(OutPos);
      end
      else
      begin
        if P >= B.Len then Break;
        Cnt := B.D[P];
        Inc(P);
        if Cnt = 0 then
        begin
          Pix[OutPos] := $80;
          Inc(OutPos);
        end
        else
        begin
          if P >= B.Len then Break;
          V := B.D[P];
          Inc(P);
          Cnt := Min(Cnt + 1, Total - OutPos);
          FillChar(Pix[OutPos], Cnt, V);
          Inc(OutPos, Cnt);
        end;
      end;
    end;
    Base := 0;
  end
  else
  begin
    NeedB(B, DataOfs, Total, F);
    Pix := B.D;
    Base := DataOfs;
  end;
  R := TRaster.Create(W, H);
  AllZeroAlpha := True;
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
    begin
      I := Y * W + X;
      case Depth of
        1:
          begin
            Idx := (Pix[Base + Int64(Y) * RowBytes + X div 8] shr (7 - X mod 8)) and 1;
            if NMap >= 2 then
              SetPx(R, I, MakePixel(Map[0, Idx], Map[1, Idx], Map[2, Idx]))
            else if Idx = 1 then
              SetPx(R, I, clBlackPx)
            else
              SetPx(R, I, clWhitePx);
          end;
        8:
          begin
            Idx := Pix[Base + Int64(Y) * RowBytes + X];
            if NMap > 0 then
            begin
              if Idx >= NMap then Idx := NMap - 1;
              SetPx(R, I, MakePixel(Map[0, Idx], Map[1, Idx], Map[2, Idx]));
            end
            else
              SetPx(R, I, MakePixel(Idx, Idx, Idx));
          end;
        24:
          begin
            P := Base + Int64(Y) * RowBytes + X * 3;
            if Typ = 3 then SetPx(R, I, MakePixel(Pix[P], Pix[P + 1], Pix[P + 2]))
            else SetPx(R, I, MakePixel(Pix[P + 2], Pix[P + 1], Pix[P]));
          end;
      else
        begin
          (* 32 bit: alpha/pad byte first, then BGR (RGB for type 3) *)
          P := Base + Int64(Y) * RowBytes + X * 4;
          if Pix[P] <> 0 then AllZeroAlpha := False;
          if Typ = 3 then SetPx(R, I, MakePixel(Pix[P + 1], Pix[P + 2], Pix[P + 3], Pix[P]))
          else SetPx(R, I, MakePixel(Pix[P + 3], Pix[P + 2], Pix[P + 1], Pix[P]));
        end;
      end;
    end;
  (* many writers leave the pad byte at 0: then it is not alpha *)
  if (Depth = 32) and AllZeroAlpha then
    for I := 0 to W * H - 1 do R.Scanline(0)^[I].A := 255;
  Result := DocFromRaster(R);
end;

procedure SaveSunRaster(Doc: TImgDocument; S: TStream);
var
  R: TRaster;
  M: TMemoryStream;
  Depth, RowBytes, X, Y: Integer;
  Row: TBytes;
  P: TPixel;
begin
  R := Flatten(Doc);
  M := TMemoryStream.Create;
  try
    if HasAlpha(R) then Depth := 32 else Depth := 24;
    RowBytes := ((R.Width * Depth + 15) div 16) * 2;
    WBE32(M, $59A66A95);
    WBE32(M, R.Width);
    WBE32(M, R.Height);
    WBE32(M, Depth);
    WBE32(M, Cardinal(RowBytes) * Cardinal(R.Height));
    WBE32(M, 1); (* standard *)
    WBE32(M, 0);
    WBE32(M, 0);
    SetLength(Row, RowBytes);
    for Y := 0 to R.Height - 1 do
    begin
      FillChar(Row[0], RowBytes, 0);
      for X := 0 to R.Width - 1 do
      begin
        P := R.Data[Y * R.Width + X];
        if Depth = 24 then
        begin
          Row[X * 3] := P.B;
          Row[X * 3 + 1] := P.G;
          Row[X * 3 + 2] := P.R;
        end
        else
        begin
          Row[X * 4] := P.A;
          Row[X * 4 + 1] := P.B;
          Row[X * 4 + 2] := P.G;
          Row[X * 4 + 3] := P.R;
        end;
      end;
      M.WriteBuffer(Row[0], RowBytes);
    end;
    M.Position := 0;
    S.CopyFrom(M, M.Size);
  finally
    M.Free;
    R.Free;
  end;
end;

(* ====================================================================== *)
(* WBMP                                                                   *)
(* ====================================================================== *)

function LoadWBMP(S: TStream): TImgDocument;
const
  F = 'WBMP';
var
  B: TBuf;
  P, W, H, X, Y, RowBytes: Integer;
  R: TRaster;

  function MbInt: Integer;
  var
    V: Int64;
    Bt, N: Integer;
  begin
    V := 0;
    N := 0;
    repeat
      if P >= B.Len then Fail(F, 'unexpected end of file');
      Bt := B.D[P];
      Inc(P);
      V := (V shl 7) or (Bt and $7F);
      Inc(N);
      if (N > 5) or (V > MaxInt) then Fail(F, 'invalid header');
    until (Bt and $80) = 0;
    Result := V;
  end;

begin
  ReadAll(S, B);
  P := 0;
  if MbInt <> 0 then Fail(F, 'only type 0 WBMP is supported');
  NeedB(B, P, 1, F);
  if (B.D[P] and $9F) <> 0 then Fail(F, 'unsupported header'); (* no extension headers *)
  Inc(P);
  W := MbInt;
  H := MbInt;
  CheckSize(W, H, F);
  RowBytes := (W + 7) div 8;
  NeedB(B, P, Int64(RowBytes) * H, F);
  R := TRaster.Create(W, H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      if (B.D[P + Y * RowBytes + X div 8] shr (7 - X mod 8)) and 1 <> 0 then
        SetPx(R, Y * W + X, clWhitePx)
      else
        SetPx(R, Y * W + X, clBlackPx);
  Result := DocFromRaster(R);
end;

procedure WriteMbInt(S: TStream; V: Cardinal);
var
  Buf: array[0..4] of Byte;
  N, I: Integer;
begin
  N := 0;
  repeat
    Buf[N] := V and $7F;
    V := V shr 7;
    Inc(N);
  until V = 0;
  for I := N - 1 downto 0 do
    if I > 0 then W8(S, Buf[I] or $80) else W8(S, Buf[I]);
end;

procedure SaveWBMP(Doc: TImgDocument; S: TStream);
var
  R: TRaster;
  M: TMemoryStream;
  X, Y, V, RowBytes, BX: Integer;
begin
  R := Flatten(Doc);
  M := TMemoryStream.Create;
  try
    W8(M, 0);
    W8(M, 0);
    WriteMbInt(M, R.Width);
    WriteMbInt(M, R.Height);
    RowBytes := (R.Width + 7) div 8;
    for Y := 0 to R.Height - 1 do
      for BX := 0 to RowBytes - 1 do
      begin
        V := 0;
        for X := 0 to 7 do
          if (BX * 8 + X >= R.Width) or not IsInk(R.Data[Y * R.Width + BX * 8 + X]) then
            V := V or ($80 shr X);
        W8(M, V);
      end;
    M.Position := 0;
    S.CopyFrom(M, M.Size);
  finally
    M.Free;
    R.Free;
  end;
end;

(* ====================================================================== *)
(* Farbfeld                                                               *)
(* ====================================================================== *)

function IsFarbfeld(const Header: TBytes): Boolean;
begin
  Result := (Length(Header) >= 8) and (HeaderText(Copy(Header, 0, 8)) = 'farbfeld');
end;

function LoadFarbfeld(S: TStream): TImgDocument;
const
  F = 'Farbfeld';
var
  B: TBuf;
  W, H: Cardinal;
  I, P: Integer;
  R: TRaster;
begin
  ReadAll(S, B);
  if (B.Len < 16) or not IsFarbfeld(B.D) then Fail(F, 'not a farbfeld file');
  W := BE32(B, 8, F);
  H := BE32(B, 12, F);
  CheckSize(W, H, F);
  NeedB(B, 16, Int64(W) * H * 8, F);
  R := TRaster.Create(W, H);
  for I := 0 to Integer(W * H) - 1 do
  begin
    P := 16 + I * 8;
    SetPx(R, I, MakePixel(B.D[P], B.D[P + 2], B.D[P + 4], B.D[P + 6]));
  end;
  Result := DocFromRaster(R);
end;

procedure SaveFarbfeld(Doc: TImgDocument; S: TStream);
var
  R: TRaster;
  M: TMemoryStream;
  I: Integer;
  P: TPixel;
begin
  R := Flatten(Doc);
  M := TMemoryStream.Create;
  try
    WStr(M, 'farbfeld');
    WBE32(M, R.Width);
    WBE32(M, R.Height);
    for I := 0 to R.Width * R.Height - 1 do
    begin
      P := R.Data[I];
      WBE16(M, P.R * 257);
      WBE16(M, P.G * 257);
      WBE16(M, P.B * 257);
      WBE16(M, P.A * 257);
    end;
    M.Position := 0;
    S.CopyFrom(M, M.Size);
  finally
    M.Free;
    R.Free;
  end;
end;

initialization
  RegisterImageFormat('.qoi', 'Quite OK Image', LoadQOI, SaveQOI, IsQOI);
  RegisterImageFormat('.dds', 'DirectDraw Surface', LoadDDS, SaveDDS, IsDDS);
  RegisterImageFormat('.xpm', 'X PixMap', LoadXPM, SaveXPM, IsXPM);
  RegisterImageFormat('.xbm', 'X BitMap', LoadXBM, SaveXBM, IsXBM);
  RegisterImageFormat('.sgi;.rgb;.rgba;.bw', 'SGI Image', LoadSGI, SaveSGI, IsSGI);
  RegisterImageFormat('.ras', 'Sun Raster', LoadSunRaster, SaveSunRaster, IsSunRaster);
  RegisterImageFormat('.wbmp', 'Wireless Bitmap', LoadWBMP, SaveWBMP, nil);
  RegisterImageFormat('.ff', 'Farbfeld', LoadFarbfeld, SaveFarbfeld, IsFarbfeld);
end.
