unit FxCodecs.FMX;

(*
  FxCodecs for FireMonkey: adds FMXPaint's codecs to FMX's
  TBitmapCodecManager, so that in any FMX application

    Image1.Bitmap.LoadFromFile('photo.avif');
    Image1.Bitmap.SaveToFile('copy.webp');

  work after adding this unit to a uses clause. TOpenDialog filters built
  from TBitmapCodecManager.GetFilterString list the new formats too.

  Registered by default: the formats FMX does not decode itself on any
  platform: AVIF, WebP, PSD, PSB, QOI, DDS, TGA, PCX, PNM (PPM / PGM /
  PBM), SGI, Sun Raster, XPM, XBM, WBMP, Farbfeld and SVG / SVGZ. FMX keeps its own BMP, JPEG, PNG, GIF, TIFF and ICO codecs.
  To use FMXPaint's for those as well (16-bit PNG / TIFF, ICC profiles,
  CMYK JPEG, the same result on every platform), call for example

    FxRegisterFmxFormats('.png;.tif;.tiff;.jpg;.jpeg');

  Quality (TBitmapCodecSaveParams.Quality, 1..100) is used for AVIF, WebP
  (lossy) and JPEG. FxFmxSaveOptions holds the other options.

  FMX bitmaps hold 8 bits per channel: 16-bit files are reduced, and
  colour-managed files keep their own colours (FMX does not manage colour;
  set FxFmxConvertToSRGB to convert them to sRGB on load).

  Delphi only. Licence: MIT.
*)

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes,
  FMX.Types, FMX.Graphics, FMX.Surfaces,
  FxCodecs;

type
  { TFxBitmapCodec }

  TFxBitmapCodec = class(TCustomBitmapCodec)
  protected
    (* the format of data without a signature (TGA, WBMP); '' = detect *)
    class function DefaultFormat: string; virtual;
    function LoadImg(const AStream: TStream; const Bitmap: TBitmapSurface;
      const MaxSizeLimit: Cardinal; const FormatHint: string): Boolean;
  public
    class function GetImageSize(const AFileName: string): TPointF; override;
    class function IsValid(const AStream: TStream): Boolean; override;
    function LoadFromFile(const AFileName: string; const Bitmap: TBitmapSurface;
      const MaxSizeLimit: Cardinal = 0): Boolean; override;
    function SaveToFile(const AFileName: string; const Bitmap: TBitmapSurface;
      const SaveParams: PBitmapCodecSaveParams = nil): Boolean; override;
    function LoadThumbnailFromFile(const AFileName: string; const AFitWidth, AFitHeight: Single;
      const UseEmbedded: Boolean; const Bitmap: TBitmapSurface): Boolean; override;
    function LoadFromStream(const AStream: TStream; const Bitmap: TBitmapSurface;
      const MaxSizeLimit: Cardinal = 0): Boolean; override;
    function SaveToStream(const AStream: TStream; const Bitmap: TBitmapSurface; const Extension: string;
      const SaveParams: PBitmapCodecSaveParams = nil): Boolean; override;
  end;

  TFxTgaBitmapCodec = class(TFxBitmapCodec)
  protected
    class function DefaultFormat: string; override;
  end;

  TFxWbmpBitmapCodec = class(TFxBitmapCodec)
  protected
    class function DefaultFormat: string; override;
  end;

var
  (* options for saving (Quality comes from the save parameters when given) *)
  FxFmxSaveOptions: TFxSaveOptions;
  (* options for loading (Force8Bit is implied) *)
  FxFmxLoadOptions: TFxLoadOptions;
  (* convert colour-managed files to sRGB when loading *)
  FxFmxConvertToSRGB: Boolean = False;

(* registers FMXPaint's codec for these extensions ('.png;.tif'), replacing
   FMX's own codec for an extension it already handles *)
procedure FxRegisterFmxFormats(const Exts: string);
(* removes FMXPaint's codecs (FMX's own ones are not restored) *)
procedure FxUnregisterFmxFormats;
(* the extensions registered by this unit, ';' separated *)
function FxFmxFormats: string;

(* TFxImage <-> FMX bitmaps and surfaces (8 bits, premultiplied in FMX) *)
procedure FxImageToSurface(Img: TFxImage; Surf: TBitmapSurface);
function FxSurfaceToImage(Surf: TBitmapSurface): TFxImage;
procedure FxImageToBitmap(Img: TFxImage; Bmp: TBitmap);
function FxBitmapToImage(Bmp: TBitmap): TFxImage;

implementation

uses
  System.Math;

var
  GRegistered: TStringList = nil;

const
  (* formats FMX has codecs for on Windows and macOS / iOS *)
  FmxNative = '.bmp;.jpg;.jpeg;.jpe;.jfif;.png;.gif;.tif;.tiff;.ico;.cur;.dib;';

{ conversions }

procedure FxImageToSurface(Img: TFxImage; Surf: TBitmapSurface);
begin
  Surf.SetSize(Img.Width, Img.Height, TPixelFormat.BGRA);
  if not Img.Empty then Img.CopyToPremultiplied(Surf.Bits, Surf.Pitch);
end;

function FxSurfaceToImage(Surf: TBitmapSurface): TFxImage;
var
  X, Y: Integer;
  C: TAlphaColorRec;
  Row: array of TFxPixel8;
begin
  Result := TFxImage.Create;
  try
    if Surf.PixelFormat = TPixelFormat.BGRA then
      Result.CopyFromPremultiplied(Surf.Bits, Surf.Pitch, Surf.Width, Surf.Height)
    else
    begin
      (* other layouts: through TAlphaColor *)
      SetLength(Row, Max(1, Surf.Width));
      Result.SetSize(Surf.Width, Surf.Height, 8);
      for Y := 0 to Surf.Height - 1 do
        for X := 0 to Surf.Width - 1 do
        begin
          C.Color := Surf.Pixels[X, Y];
          Row[X].B := C.B;
          Row[X].G := C.G;
          Row[X].R := C.R;
          Row[X].A := C.A;
          if (C.A <> 0) and (C.A <> 255) then
          begin
            Row[X].B := Min(255, (C.B * 255 + C.A div 2) div C.A);
            Row[X].G := Min(255, (C.G * 255 + C.A div 2) div C.A);
            Row[X].R := Min(255, (C.R * 255 + C.A div 2) div C.A);
          end;
          Result.SetPixel8(X, Y, Row[X]);
        end;
    end;
  except
    Result.Free;
    raise;
  end;
end;

procedure FxImageToBitmap(Img: TFxImage; Bmp: TBitmap);
var
  S: TBitmapSurface;
begin
  S := TBitmapSurface.Create;
  try
    FxImageToSurface(Img, S);
    Bmp.Assign(S);
  finally
    S.Free;
  end;
end;

function FxBitmapToImage(Bmp: TBitmap): TFxImage;
var
  S: TBitmapSurface;
begin
  S := TBitmapSurface.Create;
  try
    S.Assign(Bmp);
    Result := FxSurfaceToImage(S);
  finally
    S.Free;
  end;
end;

{ TFxBitmapCodec }

class function TFxBitmapCodec.DefaultFormat: string;
begin
  Result := '';
end;

class function TFxBitmapCodec.GetImageSize(const AFileName: string): TPointF;
var
  W, H: Integer;
begin
  if FxImageSize(AFileName, W, H) then Result := TPointF.Create(W, H)
  else Result := TPointF.Create(0, 0);
end;

class function TFxBitmapCodec.IsValid(const AStream: TStream): Boolean;
var
  E: string;
begin
  E := FxDetectFormat(AStream);
  Result := (E <> '') and (GRegistered <> nil) and (GRegistered.IndexOf(E) >= 0);
end;

function TFxBitmapCodec.LoadImg(const AStream: TStream; const Bitmap: TBitmapSurface;
  const MaxSizeLimit: Cardinal; const FormatHint: string): Boolean;
var
  Img: TFxImage;
  O: TFxLoadOptions;
  F: Double;
begin
  Result := False;
  O := FxFmxLoadOptions;
  O.Force8Bit := True;
  if O.Format = '' then O.Format := FormatHint;
  if O.Format = '' then O.Format := DefaultFormat;
  try
    Img := FxLoadImage(AStream, O);
  except
    on EFxImage do Exit;
  end;
  try
    if FxFmxConvertToSRGB then Img.ConvertToSRGB;
    if (MaxSizeLimit > 0) and (Cardinal(Max(Img.Width, Img.Height)) > MaxSizeLimit) then
    begin
      F := MaxSizeLimit / Max(Img.Width, Img.Height);
      Img.Resize(Max(1, Round(Img.Width * F)), Max(1, Round(Img.Height * F)));
    end;
    FxImageToSurface(Img, Bitmap);
    Result := True;
  finally
    Img.Free;
  end;
end;

function TFxBitmapCodec.LoadFromStream(const AStream: TStream; const Bitmap: TBitmapSurface;
  const MaxSizeLimit: Cardinal): Boolean;
begin
  Result := LoadImg(AStream, Bitmap, MaxSizeLimit, '');
end;

function TFxBitmapCodec.LoadFromFile(const AFileName: string; const Bitmap: TBitmapSurface;
  const MaxSizeLimit: Cardinal): Boolean;
var
  FS: TFileStream;
begin
  FS := TFileStream.Create(AFileName, fmOpenRead or fmShareDenyWrite);
  try
    (* the extension names data without a signature *)
    Result := LoadImg(FS, Bitmap, MaxSizeLimit, ExtractFileExt(AFileName));
  finally
    FS.Free;
  end;
end;

function TFxBitmapCodec.LoadThumbnailFromFile(const AFileName: string; const AFitWidth,
  AFitHeight: Single; const UseEmbedded: Boolean; const Bitmap: TBitmapSurface): Boolean;
var
  Img: TFxImage;
  F: Double;
  O: TFxLoadOptions;
begin
  Result := False;
  O := FxFmxLoadOptions;
  O.Force8Bit := True;
  try
    Img := FxLoadImage(AFileName, O);
  except
    on EFxImage do Exit;
    on EFOpenError do Exit;
  end;
  try
    if (AFitWidth > 0) and (AFitHeight > 0) and not Img.Empty then
    begin
      F := Min(AFitWidth / Img.Width, AFitHeight / Img.Height);
      if F < 1 then Img.Resize(Max(1, Round(Img.Width * F)), Max(1, Round(Img.Height * F)));
    end;
    FxImageToSurface(Img, Bitmap);
    Result := True;
  finally
    Img.Free;
  end;
end;

function TFxBitmapCodec.SaveToStream(const AStream: TStream; const Bitmap: TBitmapSurface;
  const Extension: string; const SaveParams: PBitmapCodecSaveParams): Boolean;
var
  Img: TFxImage;
  O: TFxSaveOptions;
begin
  O := FxFmxSaveOptions;
  if SaveParams <> nil then
  begin
    O.Jpeg.Quality := EnsureRange(SaveParams^.Quality, 1, 100);
    O.WebP.Quality := EnsureRange(SaveParams^.Quality, 1, 100);
    O.Avif.Quality := EnsureRange(SaveParams^.Quality, 1, 100);
  end;
  Img := FxSurfaceToImage(Bitmap);
  try
    try
      FxSaveImage(Img, AStream, Extension, O);
      Result := True;
    except
      on EFxImage do Result := False;
    end;
  finally
    Img.Free;
  end;
end;

function TFxBitmapCodec.SaveToFile(const AFileName: string; const Bitmap: TBitmapSurface;
  const SaveParams: PBitmapCodecSaveParams): Boolean;
var
  M: TMemoryStream;
begin
  M := TMemoryStream.Create;
  try
    Result := SaveToStream(M, Bitmap, ExtractFileExt(AFileName), SaveParams);
    if Result then M.SaveToFile(AFileName);
  finally
    M.Free;
  end;
end;

class function TFxTgaBitmapCodec.DefaultFormat: string;
begin
  Result := '.tga';
end;

class function TFxWbmpBitmapCodec.DefaultFormat: string;
begin
  Result := '.wbmp';
end;

{ registration }

procedure RegisterOne(const Ext: string);
var
  Info: TFxFormatInfo;
  Cls: TCustomBitmapCodecClass;
begin
  if not FxFindFormat(Ext, Info) or not Info.CanLoad then Exit;
  if GRegistered.IndexOf(Ext) >= 0 then Exit;
  if Ext = '.tga' then Cls := TFxTgaBitmapCodec
  else if Ext = '.wbmp' then Cls := TFxWbmpBitmapCodec
  else Cls := TFxBitmapCodec;
  if Pos(Ext + ';', FmxNative) > 0 then
    TBitmapCodecManager.UnregisterBitmapCodecClass(Ext);
  TBitmapCodecManager.RegisterBitmapCodecClass(Ext, Info.Description, Info.CanSave, Cls);
  GRegistered.Add(Ext);
end;

procedure FxRegisterFmxFormats(const Exts: string);
var
  Rest, One: string;
  P: Integer;
begin
  Rest := Exts;
  while Rest <> '' do
  begin
    P := Pos(';', Rest);
    if P = 0 then P := Length(Rest) + 1;
    One := FxNormExt(Copy(Rest, 1, P - 1));
    Delete(Rest, 1, P);
    if One <> '' then RegisterOne(One);
  end;
end;

procedure FxUnregisterFmxFormats;
var
  I: Integer;
begin
  if GRegistered = nil then Exit;
  for I := 0 to GRegistered.Count - 1 do
    TBitmapCodecManager.UnregisterBitmapCodecClass(GRegistered[I]);
  GRegistered.Clear;
end;

function FxFmxFormats: string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to GRegistered.Count - 1 do
  begin
    if Result <> '' then Result := Result + ';';
    Result := Result + GRegistered[I];
  end;
end;

procedure RegisterDefaults;
var
  I: Integer;
  Info: TFxFormatInfo;
  Rest, One: string;
  P: Integer;
begin
  for I := 0 to FxFormatCount - 1 do
  begin
    Info := FxFormat(I);
    (* HEIF: the platform's codec may open HEVC photos (macOS, iOS) *)
    if not Info.CanLoad or (Info.Ext = '.fxp') or (Info.Ext = '.pdf') or (Info.Ext = '.heic') then
      Continue;
    Rest := Info.Extensions;
    while Rest <> '' do
    begin
      P := Pos(';', Rest);
      if P = 0 then P := Length(Rest) + 1;
      One := Copy(Rest, 1, P - 1);
      Delete(Rest, 1, P);
      if Pos(One + ';', FmxNative) = 0 then RegisterOne(One);
    end;
  end;
end;

initialization
  FxFmxSaveOptions := FxDefaultSaveOptions;
  FxFmxLoadOptions := FxDefaultLoadOptions;
  GRegistered := TStringList.Create;
  GRegistered.CaseSensitive := False;
  RegisterDefaults;

finalization
  FxUnregisterFmxFormats;
  FreeAndNil(GRegistered);

end.
