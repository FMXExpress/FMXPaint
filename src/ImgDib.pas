unit ImgDib;

(*
  FMXPaint - device-independent bitmaps and raw scan lines to TRaster.

  Scanner and camera drivers hand pictures over in two raw forms:

  1. A packed DIB (TWAIN native transfer, the Windows clipboard): a
     BITMAPINFOHEADER (or BITMAPCOREHEADER / V4 / V5 header), the colour
     table or channel masks, then the pixel rows. Rows are padded to 4
     bytes and stored bottom-up unless the height is negative.
     DibToRaster reads 1, 2, 4, 8, 16, 24 and 32 bits per pixel, BI_RGB,
     BI_BITFIELDS and BI_ALPHABITFIELDS; RLE4/RLE8 go through ImgFile's BMP
     reader. 32-bit BI_RGB pixels are opaque (the fourth byte is reserved);
     a mask-defined alpha channel is used unless it is zero everywhere.
     The DPI comes from biXPelsPerMeter / biYPelsPerMeter.

  2. Strips of raw samples (TWAIN buffered memory transfer): rows of
     BytesPerRow bytes at (XOffset, YOffset), in the layout given by
     TRawLayout: black-and-white, grey or palette indices at 1-8 bits, grey
     or RGB at 8 or 16 bits per sample, chunky, in R,G,B order. Samples
     wider than 8 bits keep their top 8 bits. TRasterStripWriter places the
     strips; when the image length is unknown (-1 in TWAIN) the raster grows
     as rows arrive and is cut to the rows received.

  Pure Object Pascal (FPC and Delphi).
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}

interface

uses
  SysUtils, Classes, Math, ImgCore;

type
  EDibError = class(Exception);

  TRawPixelKind = (rpBW, rpGray, rpRGB, rpBGR, rpPalette);

  TRawLayout = record
    Kind: TRawPixelKind;
    BitsPerSample: Integer;   (* 1, 2, 4, 8 or 16 (rpRGB/rpBGR: 8 or 16) *)
    Vanilla: Boolean;         (* True: sample value 0 is white (TWPF_VANILLA) *)
    LsbFirst: Boolean;        (* bit order of packed samples below 8 bits *)
    BigEndian: Boolean;       (* byte order of 16-bit samples *)
    PaletteCount: Integer;
    Palette: array[0..255] of TPixel;
  end;

  TRasterStripWriter = class
  private
    FRaster: TRaster;
    FLayout: TRawLayout;
    FWidth: Integer;
    FKnownHeight: Boolean;
    FRowsSeen: Integer;       (* 1 + lowest row written *)
    FPixelsWritten: Int64;
    FRowBuf: TPixelDynArray;
    procedure EnsureRows(N: Integer);
  public
    (* AHeight <= 0: length unknown, grows as strips arrive *)
    constructor Create(AWidth, AHeight: Integer; const ALayout: TRawLayout);
    destructor Destroy; override;
    (* one buffer of a memory transfer; DataSize = bytes valid at Data *)
    procedure PutStrip(Data: PByte; DataSize: NativeInt; BytesPerRow, Columns, Rows,
      XOffset, YOffset: Integer);
    (* the assembled raster (caller owns it); the writer is empty afterwards *)
    function Finish: TRaster;
    property RowsSeen: Integer read FRowsSeen;
    property PixelsWritten: Int64 read FPixelsWritten;
  end;

const
  MaxDibPixels = Int64(1) shl 28;   (* 268 M pixels, 1 GiB of BGRA *)
  MaxDibSide = 131072;

procedure DefaultRawLayout(out L: TRawLayout; AKind: TRawPixelKind; ABitsPerSample: Integer);
(* bytes needed for Count pixels of L *)
function RawRowBytes(const L: TRawLayout; Count: Integer): Int64;
(* decodes Count pixels starting at Src into Dst *)
procedure DecodeRawRow(Src: PByte; const L: TRawLayout; Count: Integer; Dst: PPixel);

(* Packed DIB at P. Size = bytes readable at P, or -1 when unknown (a
   global memory handle from a driver): then the header's own sizes are
   trusted. Raises EDibError. *)
function DibToRaster(P: PByte; Size: NativeInt; out DpiX, DpiY: Integer): TRaster;
(* total size in bytes of the packed DIB at P, from its header (header,
   tables and padded rows); -1 when the header is not understood *)
function DibTotalSize(P: PByte): NativeInt;

implementation

uses
  ImgFile;

(* ---------- little-endian reads ---------- *)

function U16At(P: PByte; Ofs: Integer): Cardinal;
begin
  Inc(P, Ofs);
  Result := Cardinal(P^);
  Inc(P);
  Result := Result or (Cardinal(P^) shl 8);
end;

function U32At(P: PByte; Ofs: Integer): Cardinal;
var
  Q: PByte;
begin
  Q := P;
  Inc(Q, Ofs);
  Result := Cardinal(Q^);
  Inc(Q);
  Result := Result or (Cardinal(Q^) shl 8);
  Inc(Q);
  Result := Result or (Cardinal(Q^) shl 16);
  Inc(Q);
  Result := Result or (Cardinal(Q^) shl 24);
end;

function I32At(P: PByte; Ofs: Integer): Integer;
begin
  Result := Integer(U32At(P, Ofs));
end;

function ByteAt(P: PByte; Ofs: NativeInt): Byte;
begin
  Inc(P, Ofs);
  Result := P^;
end;

procedure DibFail(const Msg: string);
begin
  raise EDibError.Create(Msg);
end;

(* ---------- raw rows ---------- *)

procedure DefaultRawLayout(out L: TRawLayout; AKind: TRawPixelKind; ABitsPerSample: Integer);
var
  I: Integer;
begin
  L.Kind := AKind;
  L.BitsPerSample := ABitsPerSample;
  L.Vanilla := False;
  L.LsbFirst := False;
  L.BigEndian := False;
  L.PaletteCount := 0;
  for I := 0 to 255 do L.Palette[I] := MakePixel(I, I, I);
end;

function SamplesOf(const L: TRawLayout): Integer;
begin
  if L.Kind in [rpRGB, rpBGR] then Result := 3 else Result := 1;
end;

function RawRowBytes(const L: TRawLayout; Count: Integer): Int64;
begin
  Result := (Int64(Count) * SamplesOf(L) * L.BitsPerSample + 7) div 8;
end;

(* sample number N of a row, scaled to 0..255 (palette: raw index) *)
function SampleAt(Src: PByte; const L: TRawLayout; N: Integer; Scale: Boolean): Integer;
var
  Bit, Shift, Max: Integer;
  B: Byte;
  Q: PByte;
begin
  case L.BitsPerSample of
    8:
      begin
        Q := Src;
        Inc(Q, N);
        Result := Q^;
      end;
    16:
      begin
        Q := Src;
        Inc(Q, N * 2);
        if L.BigEndian then Result := Q^
        else
        begin
          Inc(Q);
          Result := Q^;
        end;
      end;
  else
    (* 1, 2 or 4 bits, packed *)
    Bit := N * L.BitsPerSample;
    Q := Src;
    Inc(Q, Bit shr 3);
    B := Q^;
    if L.LsbFirst then
      Shift := Bit and 7
    else
      Shift := 8 - L.BitsPerSample - (Bit and 7);
    Max := (1 shl L.BitsPerSample) - 1;
    Result := (B shr Shift) and Max;
    if Scale then Result := (Result * 255) div Max;
  end;
end;

procedure DecodeRawRow(Src: PByte; const L: TRawLayout; Count: Integer; Dst: PPixel);
var
  X, V, R, G, B: Integer;
  Q: PByte;
begin
  case L.Kind of
    rpRGB, rpBGR:
      if L.BitsPerSample = 8 then
      begin
        Q := Src;
        for X := 0 to Count - 1 do
        begin
          if L.Kind = rpRGB then
          begin
            Dst^.R := Q^; Inc(Q);
            Dst^.G := Q^; Inc(Q);
            Dst^.B := Q^; Inc(Q);
          end
          else
          begin
            Dst^.B := Q^; Inc(Q);
            Dst^.G := Q^; Inc(Q);
            Dst^.R := Q^; Inc(Q);
          end;
          Dst^.A := 255;
          if L.Vanilla then
          begin
            Dst^.R := 255 - Dst^.R;
            Dst^.G := 255 - Dst^.G;
            Dst^.B := 255 - Dst^.B;
          end;
          Inc(Dst);
        end;
      end
      else
        for X := 0 to Count - 1 do
        begin
          R := SampleAt(Src, L, X * 3, True);
          G := SampleAt(Src, L, X * 3 + 1, True);
          B := SampleAt(Src, L, X * 3 + 2, True);
          if L.Kind = rpBGR then
          begin
            V := R; R := B; B := V;
          end;
          if L.Vanilla then
          begin
            R := 255 - R; G := 255 - G; B := 255 - B;
          end;
          Dst^ := MakePixel(R, G, B);
          Inc(Dst);
        end;
    rpPalette:
      for X := 0 to Count - 1 do
      begin
        V := SampleAt(Src, L, X, False);
        if V < L.PaletteCount then Dst^ := L.Palette[V]
        else Dst^ := MakePixel(0, 0, 0);
        Inc(Dst);
      end;
  else
    (* rpBW, rpGray *)
    for X := 0 to Count - 1 do
    begin
      V := SampleAt(Src, L, X, True);
      if L.Vanilla then V := 255 - V;
      Dst^ := MakePixel(V, V, V);
      Inc(Dst);
    end;
  end;
end;

{ TRasterStripWriter }

constructor TRasterStripWriter.Create(AWidth, AHeight: Integer; const ALayout: TRawLayout);
begin
  inherited Create;
  if (AWidth <= 0) or (AWidth > MaxDibSide) then
    DibFail(Format('Invalid image width %d from the device.', [AWidth]));
  if AHeight > MaxDibSide then
    DibFail(Format('Invalid image length %d from the device.', [AHeight]));
  if not (ALayout.BitsPerSample in [1, 2, 4, 8, 16]) then
    DibFail(Format('%d bits per sample are not supported.', [ALayout.BitsPerSample]));
  if (ALayout.Kind in [rpRGB, rpBGR]) and (ALayout.BitsPerSample < 8) then
    DibFail('Colour images need 8 or 16 bits per sample.');
  if (ALayout.Kind = rpPalette) and (ALayout.BitsPerSample > 8) then
    DibFail('Palette images need 8 bits per sample or fewer.');
  FLayout := ALayout;
  FWidth := AWidth;
  FKnownHeight := AHeight > 0;
  if FKnownHeight then
  begin
    if Int64(AWidth) * AHeight > MaxDibPixels then DibFail('The scanned image is too large.');
    FRaster := TRaster.Create(AWidth, AHeight, clWhitePx);
  end
  else
    FRaster := TRaster.Create(AWidth, Max(1, Min(1024, MaxDibPixels div AWidth)), clWhitePx);
  SetLength(FRowBuf, AWidth);
end;

destructor TRasterStripWriter.Destroy;
begin
  FRaster.Free;
  inherited;
end;

procedure TRasterStripWriter.EnsureRows(N: Integer);
var
  NewH: Int64;
begin
  if N <= FRaster.Height then Exit;
  if FKnownHeight then Exit;
  if (N > MaxDibSide) or (Int64(N) * FWidth > MaxDibPixels) then
    DibFail('The scanned image is too large.');
  NewH := Max(Int64(N), Int64(FRaster.Height) * 2);
  NewH := Min(NewH, Int64(MaxDibSide));
  NewH := Min(NewH, MaxDibPixels div FWidth);
  FRaster.ResizeCanvas(FWidth, Integer(NewH), 0, 0, clWhitePx);
end;

procedure TRasterStripWriter.PutStrip(Data: PByte; DataSize: NativeInt; BytesPerRow, Columns,
  Rows, XOffset, YOffset: Integer);
var
  Need, RowBytes: Int64;
  Y, Cols, DY: Integer;
  Src: PByte;
begin
  if FRaster = nil then DibFail('Strip after the image was finished.');
  if (Rows <= 0) or (Columns <= 0) then Exit;
  if (XOffset < 0) or (YOffset < 0) or (Rows > MaxDibSide) or (Columns > MaxDibSide) then
    DibFail('Invalid strip position from the device.');
  RowBytes := RawRowBytes(FLayout, Columns);
  if BytesPerRow < RowBytes then
    DibFail(Format('Strip rows of %d bytes are too short for %d pixels.', [BytesPerRow, Columns]));
  Need := Int64(BytesPerRow) * (Rows - 1) + RowBytes;
  if (DataSize >= 0) and (DataSize < Need) then
    DibFail('The device sent a short buffer.');
  if XOffset >= FWidth then Exit;
  Cols := Min(Columns, FWidth - XOffset);
  if Int64(YOffset) + Rows > MaxDibSide then DibFail('The scanned image is too long.');
  EnsureRows(YOffset + Rows);
  for Y := 0 to Rows - 1 do
  begin
    DY := YOffset + Y;
    if DY >= FRaster.Height then Break;
    Src := Data;
    Inc(Src, NativeInt(BytesPerRow) * Y);
    DecodeRawRow(Src, FLayout, Cols, @FRowBuf[0]);
    Move(FRowBuf[0], FRaster.Scanline(DY)^[XOffset], Cols * SizeOf(TPixel));
    Inc(FPixelsWritten, Cols);
    if DY + 1 > FRowsSeen then FRowsSeen := DY + 1;
  end;
end;

function TRasterStripWriter.Finish: TRaster;
begin
  Result := FRaster;
  FRaster := nil;
  if Result = nil then Exit;
  if not FKnownHeight then
  begin
    if FRowsSeen <= 0 then
    begin
      Result.Free;
      DibFail('The device sent no image rows.');
    end;
    if FRowsSeen <> Result.Height then
      Result.ResizeCanvas(FWidth, FRowsSeen, 0, 0, clWhitePx);
  end;
end;

(* ---------- packed DIB ---------- *)

const
  BI_RGB = 0;
  BI_RLE8 = 1;
  BI_RLE4 = 2;
  BI_BITFIELDS = 3;
  BI_JPEG = 4;
  BI_PNG = 5;
  BI_ALPHABITFIELDS = 6;

type
  TDibHeader = record
    HdrSize: Cardinal;
    Width, Height: Integer;
    TopDown: Boolean;
    Bpp, Comp: Integer;
    SizeImage: Cardinal;
    XPPM, YPPM: Integer;
    TableCount: Integer;      (* entries stored in the colour table *)
    EntrySize: Integer;       (* 3 (core) or 4 *)
    MaskBytes: Integer;       (* masks stored after a 40-byte header *)
    Masks: array[0..3] of Cardinal;  (* R, G, B, A *)
    BitsOfs: Int64;
    Stride: Int64;
  end;

procedure ReadHeader(P: PByte; Size: NativeInt; out H: TDibHeader);
var
  Planes: Cardinal;
  ClrUsed: Cardinal;
begin
  FillChar(H, SizeOf(H), 0);
  if (Size >= 0) and (Size < 12) then DibFail('The bitmap header is missing.');
  H.HdrSize := U32At(P, 0);
  if H.HdrSize = 12 then
  begin
    H.Width := Integer(U16At(P, 4));
    H.Height := Integer(U16At(P, 6));
    Planes := U16At(P, 8);
    H.Bpp := Integer(U16At(P, 10));
    H.Comp := BI_RGB;
    H.EntrySize := 3;
    ClrUsed := 0;
  end
  else if (H.HdrSize >= 40) and (H.HdrSize <= 1024) then
  begin
    if (Size >= 0) and (Int64(Size) < Int64(H.HdrSize)) then DibFail('The bitmap header is truncated.');
    H.Width := I32At(P, 4);
    H.Height := I32At(P, 8);
    Planes := U16At(P, 12);
    H.Bpp := Integer(U16At(P, 14));
    H.Comp := Integer(U32At(P, 16));
    H.SizeImage := U32At(P, 20);
    H.XPPM := I32At(P, 24);
    H.YPPM := I32At(P, 28);
    ClrUsed := U32At(P, 32);
    H.EntrySize := 4;
  end
  else
  begin
    DibFail(Format('Unknown bitmap header size %d.', [H.HdrSize]));
    Exit;
  end;
  if Planes <> 1 then DibFail('Bitmaps with more than one plane are not supported.');
  if H.Height < 0 then
  begin
    if H.Height = Low(Integer) then DibFail('Invalid bitmap height.');
    H.TopDown := True;
    H.Height := -H.Height;
  end;
  if (H.Width <= 0) or (H.Height <= 0) or (H.Width > MaxDibSide) or (H.Height > MaxDibSide) then
    DibFail(Format('Invalid bitmap size %d x %d.', [H.Width, H.Height]));
  if Int64(H.Width) * H.Height > MaxDibPixels then DibFail('The bitmap is too large.');
  if not (H.Bpp in [1, 2, 4, 8, 16, 24, 32]) then
    DibFail(Format('%d bits per pixel are not supported.', [H.Bpp]));
  case H.Comp of
    BI_RGB: ;
    BI_RLE8: if H.Bpp <> 8 then DibFail('RLE8 needs 8 bits per pixel.');
    BI_RLE4: if H.Bpp <> 4 then DibFail('RLE4 needs 4 bits per pixel.');
    BI_BITFIELDS, BI_ALPHABITFIELDS:
      if not (H.Bpp in [16, 32]) then DibFail('Bit-field bitmaps need 16 or 32 bits per pixel.');
    BI_JPEG, BI_PNG: DibFail('JPEG or PNG compressed bitmaps are not supported.');
  else
    DibFail(Format('Bitmap compression %d is not supported.', [H.Comp]));
  end;
  if H.TopDown and (H.Comp in [BI_RLE8, BI_RLE4]) then DibFail('Top-down RLE bitmaps are invalid.');

  (* masks *)
  if H.Comp in [BI_BITFIELDS, BI_ALPHABITFIELDS] then
  begin
    if H.HdrSize = 40 then
    begin
      if H.Comp = BI_ALPHABITFIELDS then H.MaskBytes := 16 else H.MaskBytes := 12;
      if (Size >= 0) and (Size < 40 + H.MaskBytes) then DibFail('The bitmap masks are missing.');
      H.Masks[0] := U32At(P, 40);
      H.Masks[1] := U32At(P, 44);
      H.Masks[2] := U32At(P, 48);
      if H.MaskBytes = 16 then H.Masks[3] := U32At(P, 52);
    end
    else
    begin
      if H.HdrSize < 52 then DibFail('The bitmap masks are missing.');
      H.Masks[0] := U32At(P, 40);
      H.Masks[1] := U32At(P, 44);
      H.Masks[2] := U32At(P, 48);
      if H.HdrSize >= 56 then H.Masks[3] := U32At(P, 52);
    end;
  end
  else if H.Bpp = 16 then
  begin
    H.Masks[0] := $7C00;
    H.Masks[1] := $03E0;
    H.Masks[2] := $001F;
  end
  else if H.Bpp = 32 then
  begin
    H.Masks[0] := $00FF0000;
    H.Masks[1] := $0000FF00;
    H.Masks[2] := $000000FF;
    (* BI_RGB: the fourth byte is reserved, so no alpha *)
  end;

  (* colour table *)
  if H.Bpp <= 8 then
  begin
    if ClrUsed = 0 then H.TableCount := 1 shl H.Bpp
    else if ClrUsed > 256 then DibFail('Invalid colour table size.')
    else H.TableCount := Integer(ClrUsed);
  end
  else
  begin
    if ClrUsed > 65536 then DibFail('Invalid colour table size.');
    H.TableCount := Integer(ClrUsed);
  end;
  H.BitsOfs := Int64(H.HdrSize) + H.MaskBytes + Int64(H.TableCount) * H.EntrySize;
  H.Stride := ((Int64(H.Width) * H.Bpp + 31) div 32) * 4;
end;

function DibTotalSize(P: PByte): NativeInt;
var
  H: TDibHeader;
begin
  try
    ReadHeader(P, -1, H);
    if H.Comp in [BI_RLE8, BI_RLE4] then
      Result := NativeInt(H.BitsOfs + H.SizeImage)
    else
      Result := NativeInt(H.BitsOfs + H.Stride * H.Height);
  except
    on EDibError do Result := -1;
  end;
end;

procedure MaskInfo(M: Cardinal; out Shift, Bits: Integer);
begin
  Shift := 0;
  Bits := 0;
  if M = 0 then Exit;
  while (M and 1) = 0 do
  begin
    M := M shr 1;
    Inc(Shift);
  end;
  while (M and 1) = 1 do
  begin
    M := M shr 1;
    Inc(Bits);
  end;
end;

function MaskValue(V, Mask: Cardinal; Shift, Bits: Integer): Byte;
var
  X, Max: Cardinal;
begin
  if Bits = 0 then Exit(0);
  X := (V and Mask) shr Shift;
  if Bits >= 8 then
    Result := Byte(X shr (Bits - 8))
  else
  begin
    Max := (Cardinal(1) shl Bits) - 1;
    Result := Byte((X * 255 + Max div 2) div Max);
  end;
end;

function RleThroughBmp(P: PByte; Size: NativeInt; const H: TDibHeader; out Dpi: Integer): TRaster;
var
  M: TMemoryStream;
  Len: NativeInt;
  V: Cardinal;
begin
  if Size >= 0 then Len := Size
  else
  begin
    if H.SizeImage = 0 then DibFail('RLE bitmap without an image size.');
    Len := NativeInt(H.BitsOfs + H.SizeImage);
  end;
  M := TMemoryStream.Create;
  try
    M.WriteBuffer(AnsiString('BM')[1], 2);
    V := Cardinal(14 + Len);
    M.WriteBuffer(V, 4);
    V := 0;
    M.WriteBuffer(V, 4);
    V := Cardinal(14 + H.BitsOfs);
    M.WriteBuffer(V, 4);
    M.WriteBuffer(P^, Len);
    M.Position := 0;
    try
      Result := ReadBMP(M, Dpi);
    except
      on E: Exception do
      begin
        DibFail('Corrupt RLE bitmap: ' + E.Message);
        Result := nil;
      end;
    end;
  finally
    M.Free;
  end;
end;

function DibToRaster(P: PByte; Size: NativeInt; out DpiX, DpiY: Integer): TRaster;
var
  H: TDibHeader;
  Pal: array[0..255] of TPixel;
  I, X, Y, SrcY, Idx, Dpi: Integer;
  Shift, Bits: array[0..3] of Integer;
  Row, Q: PByte;
  Dst: PPixelArray;
  V: Cardinal;
  UseAlpha, AnyAlpha: Boolean;
  PalOfs: NativeInt;
begin
  DpiX := 0;
  DpiY := 0;
  if P = nil then DibFail('No bitmap data.');
  ReadHeader(P, Size, H);
  if H.XPPM > 0 then DpiX := Round(H.XPPM * 0.0254);
  if H.YPPM > 0 then DpiY := Round(H.YPPM * 0.0254);

  (* colour table *)
  for I := 0 to 255 do Pal[I] := MakePixel(0, 0, 0);
  if H.Bpp <= 8 then
  begin
    PalOfs := NativeInt(H.HdrSize) + H.MaskBytes;
    if (Size >= 0) and (PalOfs + H.TableCount * H.EntrySize > Size) then
      DibFail('The colour table is truncated.');
    for I := 0 to H.TableCount - 1 do
    begin
      Pal[I].B := ByteAt(P, PalOfs + I * H.EntrySize);
      Pal[I].G := ByteAt(P, PalOfs + I * H.EntrySize + 1);
      Pal[I].R := ByteAt(P, PalOfs + I * H.EntrySize + 2);
      Pal[I].A := 255;
    end;
  end;

  if H.Comp in [BI_RLE8, BI_RLE4] then
  begin
    Result := RleThroughBmp(P, Size, H, Dpi);
    if (DpiX = 0) and (Dpi > 0) then DpiX := Dpi;
    if DpiY = 0 then DpiY := DpiX;
    Exit;
  end;

  if (Size >= 0) and (H.BitsOfs + H.Stride * H.Height > Size) then
    DibFail('The bitmap data is truncated.');

  for I := 0 to 3 do MaskInfo(H.Masks[I], Shift[I], Bits[I]);
  UseAlpha := H.Masks[3] <> 0;
  AnyAlpha := False;

  Result := TRaster.Create(H.Width, H.Height);
  try
    for Y := 0 to H.Height - 1 do
    begin
      if H.TopDown then SrcY := Y else SrcY := H.Height - 1 - Y;
      Row := P;
      Inc(Row, H.BitsOfs + H.Stride * SrcY);
      Dst := Result.Scanline(Y);
      case H.Bpp of
        1, 2, 4, 8:
          for X := 0 to H.Width - 1 do
          begin
            case H.Bpp of
              8: Idx := ByteAt(Row, X);
              4: Idx := (ByteAt(Row, X shr 1) shr (4 - (X and 1) * 4)) and $F;
              2: Idx := (ByteAt(Row, X shr 2) shr (6 - (X and 3) * 2)) and 3;
            else
              Idx := (ByteAt(Row, X shr 3) shr (7 - (X and 7))) and 1;
            end;
            Dst^[X] := Pal[Idx];
          end;
        24:
          begin
            Q := Row;
            for X := 0 to H.Width - 1 do
            begin
              Dst^[X].B := Q^; Inc(Q);
              Dst^[X].G := Q^; Inc(Q);
              Dst^[X].R := Q^; Inc(Q);
              Dst^[X].A := 255;
            end;
          end;
        16, 32:
          for X := 0 to H.Width - 1 do
          begin
            if H.Bpp = 16 then V := U16At(Row, X * 2) else V := U32At(Row, X * 4);
            Dst^[X].R := MaskValue(V, H.Masks[0], Shift[0], Bits[0]);
            Dst^[X].G := MaskValue(V, H.Masks[1], Shift[1], Bits[1]);
            Dst^[X].B := MaskValue(V, H.Masks[2], Shift[2], Bits[2]);
            if UseAlpha then
            begin
              Dst^[X].A := MaskValue(V, H.Masks[3], Shift[3], Bits[3]);
              if Dst^[X].A <> 0 then AnyAlpha := True;
            end
            else
              Dst^[X].A := 255;
          end;
      end;
    end;
    if UseAlpha and not AnyAlpha then
      for Y := 0 to H.Height - 1 do
      begin
        Dst := Result.Scanline(Y);
        for X := 0 to H.Width - 1 do Dst^[X].A := 255;
      end;
  except
    Result.Free;
    raise;
  end;
end;

end.
