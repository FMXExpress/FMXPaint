unit ImgIco;

(*
  FMXPaint - Windows icon (.ico) and cursor (.cur) reader/writer.

  Read:  every image of the file: BMP-in-ICO (1/4/8/16/24/32 bpp with AND
         mask; 32 bpp uses its alpha unless it is all zero) and PNG-in-ICO
         (via ImgPng). The document gets one object per image, largest
         first (index 0, the only visible one), each named like
         '48x48 32bpp'; the canvas is the size of the largest image.
         Cursor objects carry their hotspot in the name:
         '32x32 32bpp hotspot 5,7'.
  Write: from the flattened document, square images of 16/24/32/48/64/128/256
         pixels that fit within the image (aspect kept, centred, box-filter
         downscaling); a document smaller than 16 pixels is written as a
         single image of its own size. 256-pixel images are stored as PNG,
         the rest as 32 bpp BMP with AND mask. .cur files take the hotspot
         from the first object whose name contains 'hotspot X,Y' (document
         coordinates), else 0,0, scaled to each size.

  Corrupt input raises EImgFormat.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgFile, ImgPng;

function LoadIconFromStream(S: TStream): TImgDocument;
procedure SaveIcoToStream(Doc: TImgDocument; S: TStream);
procedure SaveCurToStream(Doc: TImgDocument; S: TStream);
(* writes Src as icon/cursor with the standard sizes described above *)
procedure WriteIconFile(Src: TRaster; S: TStream; IsCursor: Boolean; HotX, HotY: Integer);
(* writes exactly the given images (each at most 256x256) *)
procedure WriteIconImages(const Images: array of TRaster; S: TStream; IsCursor: Boolean;
  HotX, HotY: Integer);
function IsIcoSignature(const Header: TBytes): Boolean;
function IsCurSignature(const Header: TBytes): Boolean;
(* area-averaging downscale (premultiplied alpha); result NW x NH *)
function DownscaleBox(Src: TRaster; NW, NH: Integer): TRaster;
(* 'hotspot X,Y' in an object name; False if none *)
function FindHotspot(Doc: TImgDocument; out X, Y: Integer): Boolean;

const
  IconSizes: array[0..6] of Integer = (16, 24, 32, 48, 64, 128, 256);

implementation

type
  TRasterArray = array of TRaster;
  TIntArray = array of Integer;

procedure Fail(const Msg: string);
begin
  raise EImgFormat.Create(Msg);
end;

function LE16(const D: TBytes; P: Integer): Integer;
begin
  Result := D[P] or (Integer(D[P + 1]) shl 8);
end;

function LE32(const D: TBytes; P: Integer): Cardinal;
begin
  Result := Cardinal(D[P]) or (Cardinal(D[P + 1]) shl 8) or (Cardinal(D[P + 2]) shl 16) or
    (Cardinal(D[P + 3]) shl 24);
end;

function CheckHeader(const H: TBytes; IconType: Integer): Boolean;
var
  Count, Bpp: Integer;
  Ofs: Cardinal;
begin
  Result := False;
  if Length(H) < 22 then Exit;
  if (H[0] <> 0) or (H[1] <> 0) or (LE16(H, 2) <> IconType) then Exit;
  Count := LE16(H, 4);
  if (Count < 1) or (Count > 1024) then Exit;
  if H[9] <> 0 then Exit; (* reserved byte of the first entry *)
  if IconType = 1 then
  begin
    if LE16(H, 10) > 1 then Exit;
    Bpp := LE16(H, 12);
    if not ((Bpp = 0) or (Bpp = 1) or (Bpp = 4) or (Bpp = 8) or (Bpp = 16) or (Bpp = 24) or
      (Bpp = 32)) then Exit;
  end;
  if LE32(H, 14) = 0 then Exit;
  Ofs := LE32(H, 18);
  Result := Ofs >= Cardinal(6 + 16 * Count);
end;

function IsIcoSignature(const Header: TBytes): Boolean;
begin
  Result := CheckHeader(Header, 1);
end;

function IsCurSignature(const Header: TBytes): Boolean;
begin
  Result := CheckHeader(Header, 2);
end;

(* ====================================================================== *)
(* reading                                                                *)
(* ====================================================================== *)

(* BMP-in-ICO at Data[Ofs..Ofs+Len-1]; Bpp returns the bit count *)
function DecodeIconBmp(const Data: TBytes; Ofs, Len: Integer; out Bpp: Integer): TRaster;
var
  HdrSize, W, H, Planes, Comp, NCol, XStride, AStride, XorOfs, AndOfs, X, Y, V, I: Integer;
  ClrUsed: Cardinal;
  Pal: array[0..255] of TPixel;
  Row, ARow: Integer;
  P: PPixel;
  HasAnd, AnyAlpha: Boolean;
  Stop: Integer;
begin
  Stop := Ofs + Len;
  if Len < 40 then Fail('ICO: image header truncated');
  HdrSize := Integer(LE32(Data, Ofs));
  if (HdrSize < 40) or (HdrSize > Len) then Fail('ICO: bad image header');
  W := Integer(LE32(Data, Ofs + 4));
  H := Integer(LE32(Data, Ofs + 8));
  Planes := LE16(Data, Ofs + 12);
  Bpp := LE16(Data, Ofs + 14);
  Comp := Integer(LE32(Data, Ofs + 16));
  ClrUsed := LE32(Data, Ofs + 32);
  if Planes > 1 then Fail('ICO: bad plane count');
  if (H < 0) then H := -H;
  H := H div 2; (* XOR + AND *)
  if (W <= 0) or (H <= 0) or (W > 4096) or (H > 4096) then Fail('ICO: bad image size');
  if not ((Bpp = 1) or (Bpp = 4) or (Bpp = 8) or (Bpp = 16) or (Bpp = 24) or (Bpp = 32)) then
    Fail('ICO: unsupported bit depth');
  if not ((Comp = 0) or ((Comp = 3) and (Bpp >= 16))) then Fail('ICO: compressed images are not supported');
  NCol := 0;
  if Bpp <= 8 then
  begin
    if (ClrUsed = 0) or (ClrUsed > Cardinal(1 shl Bpp)) then NCol := 1 shl Bpp else NCol := ClrUsed;
  end;
  I := Ofs + HdrSize;
  if Comp = 3 then Inc(I, 12); (* bit field masks (standard layout assumed) *)
  if I + NCol * 4 > Stop then Fail('ICO: palette truncated');
  FillChar(Pal, SizeOf(Pal), 0);
  for V := 0 to NCol - 1 do
    Pal[V] := MakePixel(Data[I + V * 4 + 2], Data[I + V * 4 + 1], Data[I + V * 4], 255);
  XorOfs := I + NCol * 4;
  XStride := ((W * Bpp + 31) div 32) * 4;
  AStride := ((W + 31) div 32) * 4;
  if Int64(XorOfs) + Int64(XStride) * H > Stop then Fail('ICO: image data truncated');
  AndOfs := XorOfs + XStride * H;
  HasAnd := Int64(AndOfs) + Int64(AStride) * H <= Stop;
  Result := TRaster.Create(W, H);
  try
    AnyAlpha := False;
    for Y := 0 to H - 1 do
    begin
      Row := XorOfs + (H - 1 - Y) * XStride;
      ARow := AndOfs + (H - 1 - Y) * AStride;
      P := Result.PixelPtr(0, Y);
      for X := 0 to W - 1 do
      begin
        case Bpp of
          1: P^ := Pal[(Data[Row + X shr 3] shr (7 - (X and 7))) and 1];
          4: P^ := Pal[(Data[Row + X shr 1] shr (4 * (1 - (X and 1)))) and 15];
          8: P^ := Pal[Data[Row + X]];
          16:
            begin
              V := LE16(Data, Row + X * 2);
              P^ := MakePixel(((V shr 10) and 31) * 255 div 31, ((V shr 5) and 31) * 255 div 31,
                (V and 31) * 255 div 31, 255);
            end;
          24: P^ := MakePixel(Data[Row + X * 3 + 2], Data[Row + X * 3 + 1], Data[Row + X * 3], 255);
        else
          begin
            P^ := MakePixel(Data[Row + X * 4 + 2], Data[Row + X * 4 + 1], Data[Row + X * 4],
              Data[Row + X * 4 + 3]);
            if P^.A <> 0 then AnyAlpha := True;
          end;
        end;
        if HasAnd and ((Bpp <> 32) or not AnyAlpha) then
        begin
          if ((Data[ARow + X shr 3] shr (7 - (X and 7))) and 1) <> 0 then P^.A := 0
          else if Bpp = 32 then P^.A := 255;
        end;
        Inc(P);
      end;
    end;
    (* 32 bpp: alpha wins when any pixel has it; else the AND mask decided *)
    if (Bpp = 32) and AnyAlpha then
      for Y := 0 to H - 1 do
      begin
        Row := XorOfs + (H - 1 - Y) * XStride;
        P := Result.PixelPtr(0, Y);
        for X := 0 to W - 1 do
        begin
          P^.A := Data[Row + X * 4 + 3];
          Inc(P);
        end;
      end
    else if (Bpp = 32) and not HasAnd then
      for I := 0 to W * H - 1 do Result.Data[I].A := 255;
  except
    Result.Free;
    raise;
  end;
end;

function LoadIconBytes(const Data: TBytes): TImgDocument;
var
  IconType, Count, I, J, Ofs, Len, Bpp, BestW, BestH, DPI, HX, HY: Integer;
  Imgs: TRasterArray;
  Bpps, HotX, HotY, Order: TIntArray;
  Obj: TImgObject;
  Doc: TImgDocument;
  Name: string;
  Swap: Integer;
  function Better(A, B: Integer): Boolean;
  var
    AA, AB: Int64;
  begin
    AA := Int64(Imgs[A].Width) * Imgs[A].Height;
    AB := Int64(Imgs[B].Width) * Imgs[B].Height;
    if AA <> AB then Result := AA > AB else Result := Bpps[A] > Bpps[B];
  end;
begin
  if Length(Data) < 6 then Fail('ICO: file too short');
  if (Data[0] <> 0) or (Data[1] <> 0) then Fail('Not an icon file');
  IconType := LE16(Data, 2);
  if (IconType <> 1) and (IconType <> 2) then Fail('Not an icon file');
  Count := LE16(Data, 4);
  if Count < 1 then Fail('ICO: no images');
  if 6 + 16 * Count > Length(Data) then Fail('ICO: directory truncated');
  SetLength(Imgs, Count);
  SetLength(Bpps, Count);
  SetLength(HotX, Count);
  SetLength(HotY, Count);
  SetLength(Order, Count);
  Doc := nil;
  try
    for I := 0 to Count - 1 do
    begin
      J := 6 + 16 * I;
      HotX[I] := LE16(Data, J + 4);
      HotY[I] := LE16(Data, J + 6);
      Len := Integer(LE32(Data, J + 8));
      Ofs := Integer(LE32(Data, J + 12));
      if (Len <= 0) or (Ofs < 6 + 16 * Count) or (Int64(Ofs) > Length(Data)) then
        Fail('ICO: bad directory entry');
      if Int64(Ofs) + Len > Length(Data) then Len := Length(Data) - Ofs; (* lenient on size *)
      if (Len >= 8) and (Data[Ofs] = 137) and (Data[Ofs + 1] = 80) and (Data[Ofs + 2] = 78) and
        (Data[Ofs + 3] = 71) then
      begin
        Imgs[I] := DecodePNG(Data, Ofs, Len, DPI);
        Bpps[I] := 32;
      end
      else
      begin
        Imgs[I] := DecodeIconBmp(Data, Ofs, Len, Bpp);
        Bpps[I] := Bpp;
      end;
      Order[I] := I;
    end;
    (* largest (then deepest) first *)
    for I := 1 to Count - 1 do
    begin
      J := I;
      while (J > 0) and Better(Order[J], Order[J - 1]) do
      begin
        Swap := Order[J];
        Order[J] := Order[J - 1];
        Order[J - 1] := Swap;
        Dec(J);
      end;
    end;
    BestW := Imgs[Order[0]].Width;
    BestH := Imgs[Order[0]].Height;
    Doc := TImgDocument.Create(BestW, BestH, clTransparentPx);
    for I := 0 to Count - 1 do
    begin
      J := Order[I];
      Name := IntToStr(Imgs[J].Width) + 'x' + IntToStr(Imgs[J].Height) + ' ' +
        IntToStr(Bpps[J]) + 'bpp';
      if IconType = 2 then
      begin
        HX := Min(HotX[J], Imgs[J].Width - 1);
        HY := Min(HotY[J], Imgs[J].Height - 1);
        Name := Name + ' hotspot ' + IntToStr(HX) + ',' + IntToStr(HY);
      end;
      if I = 0 then
      begin
        Obj := Doc[0];
        Obj.Name := Name;
        Obj.Raster.Assign(Imgs[J]);
      end
      else
      begin
        Obj := TImgObject.Create(Name, 0, 0);
        Obj.Raster.Assign(Imgs[J]);
        Obj.Visible := False;
        Doc.ActiveIndex := Doc.Count - 1;
        Doc.AddObject(Obj);
      end;
      FreeAndNil(Imgs[J]);
    end;
    Doc.ActiveIndex := 0;
    Doc.Modified := False;
    Result := Doc;
  except
    for I := 0 to High(Imgs) do Imgs[I].Free;
    Doc.Free;
    raise;
  end;
end;

function LoadIconFromStream(S: TStream): TImgDocument;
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
    Result := LoadIconBytes(Data);
  except
    on E: EImgFormat do raise;
    on E: EOutOfMemory do raise EImgFormat.Create('ICO: image too large');
    on E: Exception do raise EImgFormat.Create('Corrupt icon: ' + E.Message);
  end;
end;

(* ====================================================================== *)
(* writing                                                                *)
(* ====================================================================== *)

function DownscaleBox(Src: TRaster; NW, NH: Integer): TRaster;
var
  X, Y, SX, SY, SX0, SX1, SY0, SY1: Integer;
  FX0, FX1, FY0, FY1, WX, WY, Wt, A, SR, SG, SB, SA, TotW: Double;
  P: TPixel;
  ScX, ScY: Double;
begin
  Result := TRaster.Create(NW, NH);
  if (NW <= 0) or (NH <= 0) or (Src.Width <= 0) or (Src.Height <= 0) then Exit;
  ScX := Src.Width / NW;
  ScY := Src.Height / NH;
  for Y := 0 to NH - 1 do
  begin
    FY0 := Y * ScY;
    FY1 := (Y + 1) * ScY;
    SY0 := Trunc(FY0);
    SY1 := Min(Src.Height - 1, Ceil(FY1) - 1);
    for X := 0 to NW - 1 do
    begin
      FX0 := X * ScX;
      FX1 := (X + 1) * ScX;
      SX0 := Trunc(FX0);
      SX1 := Min(Src.Width - 1, Ceil(FX1) - 1);
      SR := 0; SG := 0; SB := 0; SA := 0; TotW := 0;
      for SY := SY0 to SY1 do
      begin
        WY := Min(FY1, SY + 1) - Max(FY0, SY);
        if WY <= 0 then Continue;
        for SX := SX0 to SX1 do
        begin
          WX := Min(FX1, SX + 1) - Max(FX0, SX);
          if WX <= 0 then Continue;
          Wt := WX * WY;
          P := Src.Pixels[SX, SY];
          A := P.A * Wt;
          SR := SR + P.R * A;
          SG := SG + P.G * A;
          SB := SB + P.B * A;
          SA := SA + A;
          TotW := TotW + Wt;
        end;
      end;
      if (SA > 0) and (TotW > 0) then
        Result[X, Y] := MakePixel(ClampF255(SR / SA), ClampF255(SG / SA), ClampF255(SB / SA),
          ClampF255(SA / TotW))
      else
        Result[X, Y] := clTransparentPx;
    end;
  end;
end;

(* Src fitted into an N x N square (aspect kept, centred) *)
function FitSquare(Src: TRaster; N: Integer): TRaster;
var
  W, H: Integer;
  Scaled: TRaster;
begin
  if (Src.Width = N) and (Src.Height = N) then Exit(Src.Clone);
  if Src.Width >= Src.Height then
  begin
    W := N;
    H := Max(1, Round(Src.Height * N / Src.Width));
  end
  else
  begin
    H := N;
    W := Max(1, Round(Src.Width * N / Src.Height));
  end;
  if (W = Src.Width) and (H = Src.Height) then
    Scaled := Src.Clone
  else
    Scaled := DownscaleBox(Src, W, H);
  try
    Result := TRaster.Create(N, N);
    Result.CopyRect(Scaled, Scaled.BoundsRect, (N - W) div 2, (N - H) div 2);
  finally
    Scaled.Free;
  end;
end;

procedure W8(S: TStream; V: Integer);
var
  B: Byte;
begin
  B := V and $FF;
  S.WriteBuffer(B, 1);
end;

procedure W16(S: TStream; V: Integer);
begin
  W8(S, V);
  W8(S, V shr 8);
end;

procedure W32(S: TStream; V: Cardinal);
begin
  W16(S, Integer(V and $FFFF));
  W16(S, Integer(V shr 16));
end;

function EncodeIconBmp(R: TRaster): TBytes;
var
  M: TMemoryStream;
  X, Y, AStride, Bits, K: Integer;
  P: TPixel;
  Row: TBytes;
begin
  M := TMemoryStream.Create;
  try
    AStride := ((R.Width + 31) div 32) * 4;
    W32(M, 40);
    W32(M, R.Width);
    W32(M, R.Height * 2);
    W16(M, 1);
    W16(M, 32);
    W32(M, 0);
    W32(M, R.Width * R.Height * 4 + AStride * R.Height);
    W32(M, 0); W32(M, 0); W32(M, 0); W32(M, 0);
    for Y := R.Height - 1 downto 0 do
      for X := 0 to R.Width - 1 do
      begin
        P := R[X, Y];
        W8(M, P.B); W8(M, P.G); W8(M, P.R); W8(M, P.A);
      end;
    SetLength(Row, AStride);
    for Y := R.Height - 1 downto 0 do
    begin
      FillChar(Row[0], AStride, 0);
      for X := 0 to R.Width - 1 do
        if R[X, Y].A = 0 then
        begin
          Bits := Row[X shr 3] or (1 shl (7 - (X and 7)));
          Row[X shr 3] := Bits;
        end;
      M.WriteBuffer(Row[0], AStride);
    end;
    Result := nil;
    SetLength(Result, M.Size);
    K := M.Size;
    if K > 0 then Move(M.Memory^, Result[0], K);
  finally
    M.Free;
  end;
end;

procedure WriteIconImages(const Images: array of TRaster; S: TStream; IsCursor: Boolean;
  HotX, HotY: Integer);
type
  TBlobs = array of TBytes;
var
  Blobs: TBlobs;
  I, N, Ofs, HX, HY, MaxD: Integer;
  R: TRaster;
begin
  N := Length(Images);
  if N < 1 then Fail('ICO: nothing to write');
  SetLength(Blobs, N);
  MaxD := 1;
  for I := 0 to N - 1 do
    MaxD := Max(MaxD, Max(Images[I].Width, Images[I].Height));
  for I := 0 to N - 1 do
  begin
    R := Images[I];
    if (R.Width < 1) or (R.Height < 1) or (R.Width > 256) or (R.Height > 256) then
      Fail('ICO: images must be 1..256 pixels');
    if (R.Width >= 256) or (R.Height >= 256) then
      Blobs[I] := EncodePNG(R, 0, 9)
    else
      Blobs[I] := EncodeIconBmp(R);
  end;
  W16(S, 0);
  if IsCursor then W16(S, 2) else W16(S, 1);
  W16(S, N);
  Ofs := 6 + 16 * N;
  for I := 0 to N - 1 do
  begin
    R := Images[I];
    W8(S, R.Width and $FF);   (* 256 -> 0 *)
    W8(S, R.Height and $FF);
    W8(S, 0);
    W8(S, 0);
    if IsCursor then
    begin
      (* hotspot is given for the largest image; scale it *)
      HX := Min(R.Width - 1, Max(0, Round(HotX * R.Width / MaxD)));
      HY := Min(R.Height - 1, Max(0, Round(HotY * R.Height / MaxD)));
      W16(S, HX);
      W16(S, HY);
    end
    else
    begin
      W16(S, 1);
      W16(S, 32);
    end;
    W32(S, Length(Blobs[I]));
    W32(S, Ofs);
    Inc(Ofs, Length(Blobs[I]));
  end;
  for I := 0 to N - 1 do
    S.WriteBuffer(Blobs[I][0], Length(Blobs[I]));
end;

procedure WriteIconFile(Src: TRaster; S: TStream; IsCursor: Boolean; HotX, HotY: Integer);
var
  Imgs: TRasterArray;
  I, N, MinD, MaxD, W, H: Integer;
  Scale: Double;
begin
  if (Src.Width < 1) or (Src.Height < 1) then Fail('ICO: cannot save an empty image');
  MinD := Min(Src.Width, Src.Height);
  MaxD := Max(Src.Width, Src.Height);
  N := 0;
  try
    for I := 0 to High(IconSizes) do
      if IconSizes[I] <= MinD then
      begin
        SetLength(Imgs, N + 1);
        Imgs[N] := FitSquare(Src, IconSizes[I]);
        Inc(N);
      end;
    if N > 0 then
    begin
      (* hotspot in the coordinates of the largest (square) image *)
      Scale := Imgs[N - 1].Width / MaxD;
      HotX := Round(HotX * Scale + (Imgs[N - 1].Width - Src.Width * Scale) / 2);
      HotY := Round(HotY * Scale + (Imgs[N - 1].Height - Src.Height * Scale) / 2);
    end
    else
    begin
      (* smaller than 16: one image of its own size (at most 256) *)
      W := Src.Width;
      H := Src.Height;
      if MaxD > 256 then
      begin
        W := Max(1, Round(Src.Width * 256 / MaxD));
        H := Max(1, Round(Src.Height * 256 / MaxD));
        HotX := Round(HotX * 256 / MaxD);
        HotY := Round(HotY * 256 / MaxD);
      end;
      SetLength(Imgs, 1);
      if (W = Src.Width) and (H = Src.Height) then
        Imgs[0] := Src.Clone
      else
        Imgs[0] := DownscaleBox(Src, W, H);
    end;
    WriteIconImages(Imgs, S, IsCursor, HotX, HotY);
  finally
    for I := 0 to High(Imgs) do Imgs[I].Free;
  end;
end;

function FindHotspot(Doc: TImgDocument; out X, Y: Integer): Boolean;
var
  I, P, C: Integer;
  T, A, B: string;
begin
  X := 0;
  Y := 0;
  for I := 0 to Doc.Count - 1 do
  begin
    T := LowerCase(Doc[I].Name);
    P := Pos('hotspot ', T);
    if P = 0 then Continue;
    T := Trim(Copy(T, P + 8, MaxInt));
    C := Pos(',', T);
    if C = 0 then Continue;
    A := Trim(Copy(T, 1, C - 1));
    B := Trim(Copy(T, C + 1, MaxInt));
    P := 1;
    while (P <= Length(B)) and CharInSet(B[P], ['0'..'9', '-']) do Inc(P);
    B := Copy(B, 1, P - 1);
    if TryStrToInt(A, X) and TryStrToInt(B, Y) then
    begin
      X := X + Doc[I].Left;
      Y := Y + Doc[I].Top;
      Exit(True);
    end;
  end;
  X := 0;
  Y := 0;
  Result := False;
end;

procedure SaveIconDoc(Doc: TImgDocument; S: TStream; IsCursor: Boolean);
var
  R: TRaster;
  HX, HY: Integer;
begin
  HX := 0;
  HY := 0;
  if IsCursor then FindHotspot(Doc, HX, HY);
  R := FlattenDocument(Doc);
  try
    WriteIconFile(R, S, IsCursor, HX, HY);
  finally
    R.Free;
  end;
end;

procedure SaveIcoToStream(Doc: TImgDocument; S: TStream);
begin
  SaveIconDoc(Doc, S, False);
end;

procedure SaveCurToStream(Doc: TImgDocument; S: TStream);
begin
  SaveIconDoc(Doc, S, True);
end;

initialization
  RegisterImageFormat('.ico', 'Windows Icon', LoadIconFromStream, SaveIcoToStream, IsIcoSignature);
  RegisterImageFormat('.cur', 'Windows Cursor', LoadIconFromStream, SaveCurToStream, IsCurSignature);
end.
