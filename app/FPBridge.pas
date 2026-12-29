unit FPBridge;

(*
  FMXPaint - bridge between the pure engine (ImgCore) and FMX.
  - TRaster (straight-alpha BGRA) <-> FMX TBitmap (premultiplied in memory)
  - Loading / saving through FMX codecs (PNG, JPEG, TIFF ...) and dispatch
    to ImgFile for the native and classic formats.
  - Text rendering into a raster via the FMX canvas.
*)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  FMX.Types, FMX.Graphics, FMX.Surfaces,
  ImgCore, ImgFile;

type
  TTextParams = record
    Text: string;
    FontFamily: string;
    FontSize: Single;
    Bold, Italic: Boolean;
    Color: TPixel;
  end;

function PixelToAlphaColor(const P: TPixel): TAlphaColor; inline;
function AlphaColorToPx(C: TAlphaColor): TPixel; inline;

(* Resizes Bmp to the raster size and copies all pixels (premultiplying). *)
procedure RasterToBitmap(Src: TRaster; Bmp: TBitmap);
(* Copies only R of Src into Bmp; Bmp must already have the raster's size. *)
procedure RasterRectToBitmap(Src: TRaster; Bmp: TBitmap; const R: TIntRect);
(* Reads a bitmap into a new straight-alpha raster. *)
function BitmapToRaster(Bmp: TBitmap): TRaster;
(* Composites Src over a checkerboard and puts it into Bmp (display use). *)
procedure RasterToBitmapChecker(Src: TRaster; Bmp: TBitmap);
(* Downscaled preview on a checkerboard, fits MaxW x MaxH, never upscales. *)
function MakeThumbnail(Src: TRaster; MaxW, MaxH: Integer): TRaster;
(* Nearest/box downscale of a raster (keeps alpha) to fit MaxSide. *)
function DownscaleRaster(Src: TRaster; MaxSide: Integer): TRaster;

(* Layer-palette thumbnails, framed in DOCUMENT space: the box has the
   document's aspect ratio and fits MaxSide x MaxSide (1px border included).
   The object is drawn at its Left/Top position and scale over a small
   checkerboard, so a small object shows where it sits. The active object
   gets a highlighted border, a hidden one is dimmed. *)
function MakeObjectThumb(Obj: TImgObject; DocW, DocH, MaxSide: Integer;
  Active: Boolean): TRaster;
(* Grayscale picture of the selection mask in the same frame. *)
function MakeMaskThumb(Mask: TMask; DocW, DocH, MaxSide: Integer): TRaster;
(* Cheap FNV-1a digest of all pixels and the size (used to skip unchanged
   thumbnails). *)
function RasterHash(R: TRaster): Cardinal;

function IsFmxImageExt(const Ext: string): Boolean;
function OpenFilter: string;
function SaveFilter: string;
(* '.png' etc. for the 1-based filter index of a dialog filter string *)
function ExtFromFilter(const Filter: string; Index: Integer): string;
function LoadDocument(const FileName: string): TImgDocument;
procedure SaveDocument(Doc: TImgDocument; const FileName: string; Quality: Integer = 90);
(* Encodes a raster with an FMX codec (ext like '.png' or '.jpg'). *)
function EncodeRasterToStream(R: TRaster; Stream: TStream; const Ext: string;
  Quality: Integer): Boolean;
function SaveRasterFmx(R: TRaster; const FileName: string; Quality: Integer): Boolean;
function DecodeRasterFromStream(Stream: TStream): TRaster;
(* nil unless FileName is a CMYK / YCCK JPEG; then the image converted to
   sRGB through its CMYK profile (ImgJpegCmyk); raises if it cannot be decoded *)
function LoadCmykJpegRaster(const FileName: string): TRaster; overload;
function LoadCmykJpegRaster(const FileName: string; out Note: string): TRaster; overload;
(* Flattens Src over a solid colour (for formats without alpha). *)
function FlattenOver(Src: TRaster; const Bg: TPixel): TRaster;

function RenderTextToRaster(const P: TTextParams): TRaster;

(* ---- layers: Objects-palette thumbnails for groups and layer masks ---- *)
(* a folder picture for a group row *)
function MakeGroupThumb(DocW, DocH, MaxSide: Integer; Active, Visible: Boolean): TRaster;
(* the layer mask's values (white shows, black hides) over the document *)
function MakeLayerMaskThumb(M: TLayerMask; DocW, DocH, MaxSide: Integer; Target: Boolean): TRaster;
(* a corner badge: 'T' for text, a nested square for smart objects
   (layers that show Photoshop's last rendering) *)
procedure DrawPsdKindBadge(Thumb: TRaster; Kind: Byte);
(* ---- end layers ---- *)

implementation

uses
  ImgAdjust, (* adjustment layers: palette badge *)
  ImgIccIO, (* colour management *)
  ImgJpegCmyk; (* CMYK / YCCK JPEG *)

function PixelToAlphaColor(const P: TPixel): TAlphaColor;
begin
  Result := (TAlphaColor(P.A) shl 24) or (TAlphaColor(P.R) shl 16) or
    (TAlphaColor(P.G) shl 8) or TAlphaColor(P.B);
end;

function AlphaColorToPx(C: TAlphaColor): TPixel;
begin
  Result.A := (C shr 24) and $FF;
  Result.R := (C shr 16) and $FF;
  Result.G := (C shr 8) and $FF;
  Result.B := C and $FF;
end;

function Premul(const P: TPixel): TAlphaColor; inline;
var
  A: Cardinal;
begin
  A := P.A;
  if A = 255 then
    Result := PixelToAlphaColor(P)
  else if A = 0 then
    Result := 0
  else
    Result := (A shl 24) or (((P.R * A + 127) div 255) shl 16) or
      (((P.G * A + 127) div 255) shl 8) or ((P.B * A + 127) div 255);
end;

function Unpremul(C: TAlphaColor): TPixel; inline;
var
  A: Cardinal;
begin
  A := (C shr 24) and $FF;
  Result.A := A;
  if A = 255 then
  begin
    Result.R := (C shr 16) and $FF;
    Result.G := (C shr 8) and $FF;
    Result.B := C and $FF;
  end
  else if A = 0 then
  begin
    Result.R := 0; Result.G := 0; Result.B := 0;
  end
  else
  begin
    Result.R := Min(255, (((C shr 16) and $FF) * 255 + A div 2) div A);
    Result.G := Min(255, (((C shr 8) and $FF) * 255 + A div 2) div A);
    Result.B := Min(255, ((C and $FF) * 255 + A div 2) div A);
  end;
end;

procedure CopyRows(Src: TRaster; const Data: TBitmapData; const R: TIntRect);
var
  X, Y: Integer;
  S: PPixel;
  D: PCardinal;
begin
  if Data.PixelFormat = TPixelFormat.BGRA then
  begin
    for Y := R.Top to R.Bottom - 1 do
    begin
      S := Src.PixelPtr(R.Left, Y);
      D := PCardinal(PByte(Data.Data) + NativeInt(Y) * Data.Pitch + R.Left * 4);
      for X := R.Left to R.Right - 1 do
      begin
        D^ := Premul(S^);
        Inc(S); Inc(D);
      end;
    end;
  end
  else
  begin
    for Y := R.Top to R.Bottom - 1 do
      for X := R.Left to R.Right - 1 do
        Data.SetPixel(X, Y, Premul(Src.PixelPtr(X, Y)^));
  end;
end;

procedure RasterToBitmap(Src: TRaster; Bmp: TBitmap);
var
  Data: TBitmapData;
begin
  if (Src.Width < 1) or (Src.Height < 1) then
  begin
    Bmp.SetSize(1, 1);
    Bmp.Clear(0);
    Exit;
  end;
  if (Bmp.Width <> Src.Width) or (Bmp.Height <> Src.Height) then
    Bmp.SetSize(Src.Width, Src.Height);
  if Bmp.Map(TMapAccess.Write, Data) then
  try
    CopyRows(Src, Data, Src.BoundsRect);
  finally
    Bmp.Unmap(Data);
  end;
end;

procedure RasterRectToBitmap(Src: TRaster; Bmp: TBitmap; const R: TIntRect);
var
  Data: TBitmapData;
  CR: TIntRect;
begin
  if (Bmp.Width <> Src.Width) or (Bmp.Height <> Src.Height) then
  begin
    RasterToBitmap(Src, Bmp);
    Exit;
  end;
  CR := IntersectIntRect(R, Src.BoundsRect);
  if RectIsEmpty(CR) then Exit;
  if Bmp.Map(TMapAccess.ReadWrite, Data) then
  try
    CopyRows(Src, Data, CR);
  finally
    Bmp.Unmap(Data);
  end;
end;

function BitmapToRaster(Bmp: TBitmap): TRaster;
var
  Data: TBitmapData;
  X, Y: Integer;
  S: PCardinal;
  D: PPixel;
begin
  Result := TRaster.Create(Bmp.Width, Bmp.Height);
  if (Bmp.Width < 1) or (Bmp.Height < 1) then Exit;
  if Bmp.Map(TMapAccess.Read, Data) then
  try
    if Data.PixelFormat = TPixelFormat.BGRA then
    begin
      for Y := 0 to Result.Height - 1 do
      begin
        S := PCardinal(PByte(Data.Data) + NativeInt(Y) * Data.Pitch);
        D := Result.PixelPtr(0, Y);
        for X := 0 to Result.Width - 1 do
        begin
          D^ := Unpremul(S^);
          Inc(S); Inc(D);
        end;
      end;
    end
    else
      for Y := 0 to Result.Height - 1 do
        for X := 0 to Result.Width - 1 do
          Result.PixelPtr(X, Y)^ := Unpremul(Data.GetPixel(X, Y));
  finally
    Bmp.Unmap(Data);
  end;
end;

procedure CheckerFill(R: TRaster);
var
  X, Y: Integer;
  C: Byte;
  P: PPixel;
begin
  for Y := 0 to R.Height - 1 do
  begin
    P := R.PixelPtr(0, Y);
    for X := 0 to R.Width - 1 do
    begin
      if ((X shr 3) xor (Y shr 3)) and 1 = 0 then C := 255 else C := 204;
      P^ := MakePixel(C, C, C);
      Inc(P);
    end;
  end;
end;

procedure RasterToBitmapChecker(Src: TRaster; Bmp: TBitmap);
var
  Tmp: TRaster;
begin
  Tmp := TRaster.Create(Src.Width, Src.Height);
  try
    CheckerFill(Tmp);
    Tmp.Draw(Src, 0, 0);
    RasterToBitmap(Tmp, Bmp);
  finally
    Tmp.Free;
  end;
end;

function DownscaleRaster(Src: TRaster; MaxSide: Integer): TRaster;
var
  S: Single;
  W, H, X, Y: Integer;
  SX, SY: Single;
begin
  if (Src.Width <= MaxSide) and (Src.Height <= MaxSide) then
    Exit(Src.Clone);
  S := MaxSide / Max(Src.Width, Src.Height);
  W := Max(1, Round(Src.Width * S));
  H := Max(1, Round(Src.Height * S));
  Result := TRaster.Create(W, H);
  SX := Src.Width / W;
  SY := Src.Height / H;
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      Result.PixelPtr(X, Y)^ := Src.SampleBilinear((X + 0.5) * SX - 0.5, (Y + 0.5) * SY - 0.5);
end;

function MakeThumbnail(Src: TRaster; MaxW, MaxH: Integer): TRaster;
var
  S: Single;
  W, H, X, Y, SXi, SYi: Integer;
  C: Byte;
  P: TPixel;
begin
  if (Src.Width < 1) or (Src.Height < 1) then
    Exit(TRaster.Create(1, 1, clWhitePx));
  S := Min(MaxW / Src.Width, MaxH / Src.Height);
  if S > 1 then S := 1;
  W := Max(1, Round(Src.Width * S));
  H := Max(1, Round(Src.Height * S));
  Result := TRaster.Create(W, H);
  for Y := 0 to H - 1 do
  begin
    SYi := Min(Src.Height - 1, Trunc((Y + 0.5) / S));
    for X := 0 to W - 1 do
    begin
      SXi := Min(Src.Width - 1, Trunc((X + 0.5) / S));
      if ((X shr 2) xor (Y shr 2)) and 1 = 0 then C := 255 else C := 204;
      P := MakePixel(C, C, C);
      BlendPixel(P, Src.PixelPtr(SXi, SYi)^, bmNormal, 255);
      Result.PixelPtr(X, Y)^ := P;
    end;
  end;
end;

(* ---------- layer thumbnails ---------- *)

const
  ThumbBorder: TPixel = (B: 150; G: 150; R: 150; A: 255);
  ThumbActiveBorder: TPixel = (B: 214; G: 120; R: 30; A: 255);
  ThumbDimTo: TPixel = (B: 234; G: 230; R: 228; A: 255);

procedure ThumbBox(DocW, DocH, MaxSide: Integer; out IW, IH: Integer; out Scale: Single);
begin
  DocW := Max(1, DocW);
  DocH := Max(1, DocH);
  Scale := Max(1, MaxSide - 2) / Max(DocW, DocH);
  IW := Max(1, Round(DocW * Scale));
  IH := Max(1, Round(DocH * Scale));
end;

(* doc coordinate of each 2x2 sub-sample along one axis *)
procedure SubSamples(N: Integer; Scale: Single; Offset, Limit: Integer; out Idx: TArray<Integer>);
var
  I, V: Integer;
begin
  SetLength(Idx, N * 2);
  for I := 0 to N * 2 - 1 do
  begin
    V := Floor(((I + 0.5) / 2) / Scale) - Offset;
    if (V < 0) or (V >= Limit) then V := -1;
    Idx[I] := V;
  end;
end;

procedure FrameThumb(R: TRaster; const C: TPixel; Thick: Integer);
var
  X, Y, T: Integer;
begin
  for T := 0 to Thick - 1 do
  begin
    for X := 0 to R.Width - 1 do
    begin
      R.PixelPtr(X, T)^ := C;
      R.PixelPtr(X, R.Height - 1 - T)^ := C;
    end;
    for Y := 0 to R.Height - 1 do
    begin
      R.PixelPtr(T, Y)^ := C;
      R.PixelPtr(R.Width - 1 - T, Y)^ := C;
    end;
  end;
end;

function MakeObjectThumb(Obj: TImgObject; DocW, DocH, MaxSide: Integer;
  Active: Boolean): TRaster;
var
  IW, IH, X, Y, SX, SY, OX, OY: Integer;
  Scale: Single;
  XS, YS: TArray<Integer>;
  SR, SG, SB, SA: Cardinal;
  P: TPixel;
  Q: PPixel;
  C: Byte;
  Src: TRaster;
begin
  ThumbBox(DocW, DocH, MaxSide, IW, IH, Scale);
  Result := TRaster.Create(IW + 2, IH + 2);
  Src := Obj.Raster;
  SubSamples(IW, Scale, Obj.Left, Src.Width, XS);
  SubSamples(IH, Scale, Obj.Top, Src.Height, YS);
  for Y := 0 to IH - 1 do
    for X := 0 to IW - 1 do
    begin
      SR := 0; SG := 0; SB := 0; SA := 0;
      for SY := 0 to 1 do
      begin
        OY := YS[Y * 2 + SY];
        if OY < 0 then Continue;
        for SX := 0 to 1 do
        begin
          OX := XS[X * 2 + SX];
          if OX < 0 then Continue;
          Q := Src.PixelPtr(OX, OY);
          Inc(SR, Q^.R * Q^.A); Inc(SG, Q^.G * Q^.A); Inc(SB, Q^.B * Q^.A);
          Inc(SA, Q^.A);
        end;
      end;
      if ((X shr 2) xor (Y shr 2)) and 1 = 0 then C := 255 else C := 214;
      P := MakePixel(C, C, C);
      if SA > 0 then
        BlendPixel(P, MakePixel(SR div SA, SG div SA, SB div SA, SA div 4), bmNormal, 255);
      if not Obj.Visible then P := LerpPixel(P, ThumbDimTo, 160);
      Result.PixelPtr(X + 1, Y + 1)^ := P;
    end;
  if Active then
  begin
    FrameThumb(Result, ThumbActiveBorder, 1);
    (* second, inner line so the highlight reads at small sizes *)
    if (Result.Width > 6) and (Result.Height > 6) then
      for X := 1 to Result.Width - 2 do
      begin
        Result.PixelPtr(X, 1)^ := LerpPixel(Result.PixelPtr(X, 1)^, ThumbActiveBorder, 150);
        Result.PixelPtr(X, Result.Height - 2)^ := LerpPixel(Result.PixelPtr(X, Result.Height - 2)^, ThumbActiveBorder, 150);
      end;
    if (Result.Width > 6) and (Result.Height > 6) then
      for Y := 2 to Result.Height - 3 do
      begin
        Result.PixelPtr(1, Y)^ := LerpPixel(Result.PixelPtr(1, Y)^, ThumbActiveBorder, 150);
        Result.PixelPtr(Result.Width - 2, Y)^ := LerpPixel(Result.PixelPtr(Result.Width - 2, Y)^, ThumbActiveBorder, 150);
      end;
  end
  else
    FrameThumb(Result, ThumbBorder, 1);
  if Obj.IsAdjustment then DrawAdjustBadge(Result); (* adjustment layers *)
end;

function MakeMaskThumb(Mask: TMask; DocW, DocH, MaxSide: Integer): TRaster;
var
  IW, IH, X, Y, SX, SY, OX, OY: Integer;
  Scale: Single;
  XS, YS: TArray<Integer>;
  S: Cardinal;
  V: Byte;
begin
  ThumbBox(DocW, DocH, MaxSide, IW, IH, Scale);
  Result := TRaster.Create(IW + 2, IH + 2);
  SubSamples(IW, Scale, 0, Mask.Width, XS);
  SubSamples(IH, Scale, 0, Mask.Height, YS);
  for Y := 0 to IH - 1 do
    for X := 0 to IW - 1 do
    begin
      S := 0;
      for SY := 0 to 1 do
      begin
        OY := YS[Y * 2 + SY];
        if OY < 0 then Continue;
        for SX := 0 to 1 do
        begin
          OX := XS[X * 2 + SX];
          if OX >= 0 then Inc(S, Mask.RowPtr(OY)[OX]);
        end;
      end;
      V := S div 4;
      Result.PixelPtr(X + 1, Y + 1)^ := MakePixel(V, V, V);
    end;
  FrameThumb(Result, ThumbBorder, 1);
end;

function RasterHash(R: TRaster): Cardinal;
var
  I: Integer;
  P: PByte;
begin
  Result := 2166136261;
  Result := (Result xor Cardinal(R.Width)) * 16777619;
  Result := (Result xor Cardinal(R.Height)) * 16777619;
  if (R.Width < 1) or (R.Height < 1) then Exit;
  P := PByte(R.PixelPtr(0, 0));
  for I := 0 to R.Width * R.Height * 4 - 1 do
  begin
    Result := (Result xor P^) * 16777619;
    Inc(P);
  end;
end;

function IsFmxImageExt(const Ext: string): Boolean;
var
  E: string;
begin
  E := LowerCase(Ext);
  Result := (E = '.png') or (E = '.jpg') or (E = '.jpeg') or (E = '.tif') or
    (E = '.tiff') or (E = '.jpe') or (E = '.wdp') or (E = '.jxr') or (E = '.ico');
end;

(* FMX codecs cover what no engine codec registered; the engine's own PNG,
   TIFF and ICO readers win when their units are linked in *)
function FmxOnlyMask(Load: Boolean): string;
const
  Exts: array[0..5] of string = ('.png', '.jpg', '.jpeg', '.tif', '.tiff', '.ico');
var
  I: Integer;
  Have: Boolean;
begin
  Result := '';
  for I := 0 to High(Exts) do
  begin
    if Load then Have := CanLoadExt(Exts[I]) else Have := CanSaveExt(Exts[I]);
    if not Have then Result := Result + ';*' + Exts[I];
  end;
end;

function OpenFilter: string;
begin
  Result := 'All images|' + AllLoadMask + FmxOnlyMask(True) + '|' + LoadFilterString;
  if not CanLoadExt('.png') then Result := Result + '|PNG (*.png)|*.png';
  if not CanLoadExt('.jpg') then Result := Result + '|JPEG (*.jpg;*.jpeg)|*.jpg;*.jpeg';
  if not CanLoadExt('.tif') then Result := Result + '|TIFF (*.tif;*.tiff)|*.tif;*.tiff';
  Result := Result + '|All files (*.*)|*.*';
end;

function SaveFilter: string;
begin
  Result := SaveFilterString;
  if not CanSaveExt('.png') then Result := Result + '|PNG (*.png)|*.png';
  if not CanSaveExt('.jpg') then Result := Result + '|JPEG (*.jpg)|*.jpg';
  if not CanSaveExt('.tif') then Result := Result + '|TIFF (*.tif)|*.tif';
end;

function ExtFromFilter(const Filter: string; Index: Integer): string;
var
  Parts: TStringList;
  S: string;
  P: Integer;
begin
  Result := '';
  Parts := TStringList.Create;
  try
    Parts.StrictDelimiter := True;
    Parts.Delimiter := '|';
    Parts.DelimitedText := Filter;
    if (Index >= 1) and (Index * 2 - 1 < Parts.Count) then
    begin
      S := Parts[Index * 2 - 1];
      P := Pos(';', S);
      if P > 0 then S := Copy(S, 1, P - 1);
      P := Pos('.', S);
      if P > 0 then Result := LowerCase(Copy(S, P, MaxInt));
      if Pos('*', Result) > 0 then Result := '';
    end;
  finally
    Parts.Free;
  end;
end;

(* --- CMYK / YCCK JPEG --- *)
function LoadCmykJpegRaster(const FileName: string): TRaster;
var
  Note: string;
begin
  Result := LoadCmykJpegRaster(FileName, Note);
end;

function LoadCmykJpegRaster(const FileName: string; out Note: string): TRaster;
begin
  Note := '';
  Result := nil;
  if not IsJpegExt(ExtractFileExt(FileName)) then Exit;
  Result := JpegCmykLoadFile(FileName, Note);
end;
(* --- end CMYK JPEG --- *)

function LoadDocument(const FileName: string): TImgDocument;
var
  Note: string;
  Ext: string;
  Bmp: TBitmap;
  R: TRaster;
begin
  Ext := LowerCase(ExtractFileExt(FileName));
  IccLastSource := ''; (* colour management: what this load found *)
  (* --- CMYK / YCCK JPEG: decoded here and converted through the file's
     CMYK profile; the OS decoder would convert it naively --- *)
  R := LoadCmykJpegRaster(FileName, Note);
  if R <> nil then
  begin
    IccLastSource := Note;
    try
      Result := TImgDocument.Create(R.Width, R.Height, clTransparentPx);
      Result[0].Raster.Assign(R);
    finally
      R.Free;
    end;
  end
  (* --- end CMYK JPEG --- *)
  else if CanLoadExt(Ext) then
    Result := LoadImageFile(FileName)
  else
  begin
    Bmp := TBitmap.Create;
    try
      Bmp.LoadFromFile(FileName);
      R := BitmapToRaster(Bmp);
      try
        Result := TImgDocument.Create(R.Width, R.Height, clTransparentPx);
        Result[0].Raster.Assign(R);
      finally
        R.Free;
      end;
    finally
      Bmp.Free;
    end;
    (* --- colour management: FMX ignores embedded profiles (except on macOS,
       where ImageIO already matches the colours) --- *)
    {$IFNDEF MACOS}
    IccAttachFromFileName(Result, FileName);
    {$ENDIF}
    (* --- end colour management --- *)
  end;
  Result.FileName := FileName;
  Result.Modified := False;
end;

function FlattenOver(Src: TRaster; const Bg: TPixel): TRaster;
begin
  Result := TRaster.Create(Src.Width, Src.Height, Bg);
  Result.Draw(Src, 0, 0);
end;

function EncodeRasterToStream(R: TRaster; Stream: TStream; const Ext: string;
  Quality: Integer): Boolean;
var
  Bmp: TBitmap;
  Surf: TBitmapSurface;
  Params: TBitmapCodecSaveParams;
  Flat: TRaster;
  E: string;
begin
  E := LowerCase(Ext);
  if (E = '.jpg') or (E = '.jpeg') or (E = '.jpe') then
    Flat := FlattenOver(R, clWhitePx)
  else
    Flat := R.Clone;
  Bmp := TBitmap.Create;
  Surf := TBitmapSurface.Create;
  try
    RasterToBitmap(Flat, Bmp);
    Surf.Assign(Bmp);
    Params.Quality := EnsureRange(Quality, 1, 100);
    Result := TBitmapCodecManager.SaveToStream(Stream, Surf, E, @Params);
  finally
    Surf.Free;
    Bmp.Free;
    Flat.Free;
  end;
end;

function SaveRasterFmx(R: TRaster; const FileName: string; Quality: Integer): Boolean;
var
  FS: TFileStream;
begin
  FS := TFileStream.Create(FileName, fmCreate);
  try
    Result := EncodeRasterToStream(R, FS, ExtractFileExt(FileName), Quality);
  finally
    FS.Free;
  end;
end;

function DecodeRasterFromStream(Stream: TStream): TRaster;
var
  Bmp: TBitmap;
begin
  Bmp := TBitmap.Create;
  try
    Stream.Position := 0;
    Bmp.LoadFromStream(Stream);
    Result := BitmapToRaster(Bmp);
  finally
    Bmp.Free;
  end;
end;

procedure SaveDocument(Doc: TImgDocument; const FileName: string; Quality: Integer);
var
  Ext: string;
  Flat: TRaster;
begin
  Ext := LowerCase(ExtractFileExt(FileName));
  if CanSaveExt(Ext) then
    SaveImageFile(Doc, FileName)
  else if IsFmxImageExt(Ext) then
  begin
    Flat := TRaster.Create(Doc.Width, Doc.Height);
    try
      Doc.Composite(Flat, False);
      if not SaveRasterFmx(Flat, FileName, Quality) then
        raise EImgFormat.Create('Could not encode ' + Ext + ' file');
      IccEmbedInFile(Doc, FileName); (* colour management: JPEG APP2 etc. *)
    finally
      Flat.Free;
    end;
  end
  else
    raise EImgFormat.Create('Unsupported file type: ' + Ext);
  Doc.FileName := FileName;
  Doc.Modified := False;
end;

function RenderTextToRaster(const P: TTextParams): TRaster;
var
  Bmp: TBitmap;
  Lines: TStringList;
  I: Integer;
  LineH, W, H, Y: Single;
  Style: TFontStyles;
  Pad, X0, Y0: Integer;

  procedure SetupFont(C: TCanvas);
  begin
    C.Font.Family := P.FontFamily;
    C.Font.Size := P.FontSize;
    C.Font.Style := Style;
  end;

begin
  Style := [];
  if P.Bold then Include(Style, TFontStyle.fsBold);
  if P.Italic then Include(Style, TFontStyle.fsItalic);
  Lines := TStringList.Create;
  Bmp := TBitmap.Create(1, 1);
  try
    Lines.Text := P.Text;
    if Lines.Count = 0 then Lines.Add(' ');
    SetupFont(Bmp.Canvas);
    LineH := Max(1, Bmp.Canvas.TextHeight('Ag'));
    W := 1;
    for I := 0 to Lines.Count - 1 do
      W := Max(W, Bmp.Canvas.TextWidth(Lines[I]));
    H := LineH * Lines.Count;
    Pad := Max(2, Round(P.FontSize / 6));
    Bmp.SetSize(Ceil(W) + Pad * 2, Ceil(H) + Pad * 2);
    if Bmp.Canvas.BeginScene then
    try
      Bmp.Canvas.Clear(0);
      SetupFont(Bmp.Canvas);
      Bmp.Canvas.Fill.Kind := TBrushKind.Solid;
      Bmp.Canvas.Fill.Color := PixelToAlphaColor(MakePixel(P.Color.R, P.Color.G, P.Color.B, 255));
      Y := Pad;
      for I := 0 to Lines.Count - 1 do
      begin
        Bmp.Canvas.FillText(RectF(Pad, Y, Pad + W + Pad, Y + LineH), Lines[I], False,
          1, [], TTextAlign.Leading, TTextAlign.Leading);
        Y := Y + LineH;
      end;
    finally
      Bmp.Canvas.EndScene;
    end;
    Result := BitmapToRaster(Bmp);
  finally
    Bmp.Free;
    Lines.Free;
  end;
  (* apply the colour's own alpha as opacity *)
  if P.Color.A < 255 then
    for Y0 := 0 to Result.Height - 1 do
      for X0 := 0 to Result.Width - 1 do
        Result.PixelPtr(X0, Y0)^.A := (Result.PixelPtr(X0, Y0)^.A * P.Color.A) div 255;
end;

(* ---- layers: Objects-palette thumbnails for groups and layer masks ---- *)

procedure ActiveFrame(R: TRaster);
var
  X, Y: Integer;
begin
  FrameThumb(R, ThumbActiveBorder, 1);
  if (R.Width <= 6) or (R.Height <= 6) then Exit;
  for X := 1 to R.Width - 2 do
  begin
    R.PixelPtr(X, 1)^ := LerpPixel(R.PixelPtr(X, 1)^, ThumbActiveBorder, 150);
    R.PixelPtr(X, R.Height - 2)^ := LerpPixel(R.PixelPtr(X, R.Height - 2)^, ThumbActiveBorder, 150);
  end;
  for Y := 2 to R.Height - 3 do
  begin
    R.PixelPtr(1, Y)^ := LerpPixel(R.PixelPtr(1, Y)^, ThumbActiveBorder, 150);
    R.PixelPtr(R.Width - 2, Y)^ := LerpPixel(R.PixelPtr(R.Width - 2, Y)^, ThumbActiveBorder, 150);
  end;
end;

function MakeGroupThumb(DocW, DocH, MaxSide: Integer; Active, Visible: Boolean): TRaster;
var
  IW, IH, X, Y, L, T, W, H, TabW: Integer;
  Scale: Single;
  P: TPixel;
  Body, Tab, Edge: TPixel;
begin
  ThumbBox(DocW, DocH, MaxSide, IW, IH, Scale);
  Result := TRaster.Create(IW + 2, IH + 2);
  Result.Clear(MakePixel(246, 246, 246));
  W := Max(6, IW * 3 div 4);
  H := Max(5, IH * 3 div 5);
  L := 1 + (IW - W) div 2;
  T := 1 + (IH - H) div 2 + 1;
  TabW := Max(3, W * 2 div 5);
  Body := MakePixel(232, 190, 92);
  Tab := MakePixel(214, 168, 70);
  Edge := MakePixel(150, 110, 40);
  for Y := T - 2 to T + H - 1 do
    for X := L to L + W - 1 do
    begin
      if not Result.InBounds(X, Y) then Continue;
      if Y < T then
      begin
        if X >= L + TabW then Continue;
        P := Tab;
      end
      else P := Body;
      if (X = L) or (X = L + W - 1) or (Y = T + H - 1) or (Y = T - 2) or
        ((Y = T) and (X >= L + TabW)) then P := Edge;
      if not Visible then P := LerpPixel(P, ThumbDimTo, 160);
      Result.PixelPtr(X, Y)^ := P;
    end;
  if Active then ActiveFrame(Result) else FrameThumb(Result, ThumbBorder, 1);
end;

function MakeLayerMaskThumb(M: TLayerMask; DocW, DocH, MaxSide: Integer; Target: Boolean): TRaster;
var
  IW, IH, X, Y: Integer;
  Scale: Single;
  V: Byte;
begin
  ThumbBox(DocW, DocH, MaxSide, IW, IH, Scale);
  Result := TRaster.Create(IW + 2, IH + 2);
  if Scale <= 0 then Scale := 1;
  for Y := 0 to IH - 1 do
    for X := 0 to IW - 1 do
    begin
      V := M.ValueAt(Trunc((X + 0.5) / Scale), Trunc((Y + 0.5) / Scale));
      if not M.Enabled then V := 128 + V div 4; (* a disabled mask reads as faded *)
      Result.PixelPtr(X + 1, Y + 1)^ := MakePixel(V, V, V);
    end;
  if not M.Enabled then
    for X := 0 to Min(IW, IH) - 1 do
    begin
      (* a red cross marks a disabled mask *)
      Result.PixelPtr(1 + X * IW div Max(1, Min(IW, IH)), 1 + X * IH div Max(1, Min(IW, IH)))^ := MakePixel(220, 30, 30);
      Result.PixelPtr(IW - X * IW div Max(1, Min(IW, IH)), 1 + X * IH div Max(1, Min(IW, IH)))^ := MakePixel(220, 30, 30);
    end;
  if Target then ActiveFrame(Result) else FrameThumb(Result, ThumbBorder, 1);
end;

procedure DrawPsdKindBadge(Thumb: TRaster; Kind: Byte);
const
  (* 5 x 5 glyphs, one row per byte, bit 4 = left *)
  GlyphT: array[0..4] of Byte = ($1F, $04, $04, $04, $04);
  GlyphS: array[0..4] of Byte = ($1F, $11, $15, $11, $1F);
var
  X, Y, S, L, T, Px, Py: Integer;
  Bits: Byte;
begin
  if (Kind <> 1) and (Kind <> 2) then Exit;
  S := Max(1, Min(Thumb.Width, Thumb.Height) div 12);
  L := Thumb.Width - 5 * S - 4;
  T := Thumb.Height - 5 * S - 4;
  for Y := T - 1 to T + 5 * S do
    for X := L - 1 to L + 5 * S do
      if Thumb.InBounds(X, Y) then Thumb.PixelPtr(X, Y)^ := MakePixel(250, 250, 250);
  for Y := 0 to 4 do
  begin
    if Kind = 1 then Bits := GlyphT[Y] else Bits := GlyphS[Y];
    for X := 0 to 4 do
      if (Bits and ($10 shr X)) <> 0 then
        for Py := 0 to S - 1 do
          for Px := 0 to S - 1 do
            if Thumb.InBounds(L + X * S + Px, T + Y * S + Py) then
              Thumb.PixelPtr(L + X * S + Px, T + Y * S + Py)^ := MakePixel(30, 30, 30);
  end;
end;
(* ---- end layers ---- *)

end.
