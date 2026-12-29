unit FPOsCodecs;

(*
  FMXPaint - image formats decoded by the operating system.

  HEIC/HEIF photos use HEVC compression, which is covered by patent pools.
  FMXPaint therefore ships no HEVC decoder: on Windows the pictures are
  decoded by the Windows Imaging Component (WIC), using Microsoft's
  "HEIF Image Extensions" and "HEVC Video Extensions" from the Microsoft
  Store (preinstalled on many PCs). Microsoft holds the HEVC licence for
  those extensions.

  The same WIC path also opens camera RAW and JPEG XL files when the
  matching Windows codec extensions are installed.

  On macOS the same formats are decoded by Apple's ImageIO framework
  (HEIC since macOS 10.13, part of the system), asked for an upright
  picture so rotation and mirroring are already applied.

  Orientation of HEIF on Windows: the file's own irot/imir properties are
  authoritative (ImgHeifOrient reads them); EXIF orientation inside HEIF is
  ignored. Whether WIC has already applied them is decided from the picture
  size whenever the file turns it by 90/270 degrees (portrait/landscape
  swap); the answer is remembered for the 180-degree and mirror-only cases,
  which cannot be told from the size. Until then FMXPaint assumes WIC
  reports orientation without applying it, as it does for JPEG.

  A .heif/.heic file whose pictures are AV1-coded (AVIF in a HEIF
  container) is passed to the native AVIF loader when one is registered.

  Registered through ImgFile.RegisterImageFormat (open only). On other
  platforms nothing is registered.
*)

interface

uses
  System.SysUtils, System.Classes,
  ImgCore;

const
  (* extensions opened through Windows codecs *)
  HeifExts = '.heic;.heif;.hif';
  OsRawExts = '.jxl;.dng;.cr2;.cr3;.nef;.nrw;.arw;.orf;.rw2;.raf;.pef;.srw';

(* True when the ftyp brands say HEVC-coded HEIF (and not AVIF) *)
function IsHevcHeifHeader(const Header: TBytes): Boolean;

{$IFDEF MSWINDOWS}
(* Decodes the first frame of S with WIC into straight-alpha BGRA. With
   UseExifOrientation the orientation WIC reports (EXIF) is applied.
   Raises EImgFormat. *)
function WicDecodeRaster(S: TStream; const What: string; UseExifOrientation: Boolean = True): TRaster;

(* HEIF through WIC with the file's irot/imir applied exactly once *)
function WicDecodeHeif(const Data: TBytes): TRaster;
{$ENDIF}
{$IF Defined(MACOS) and not Defined(IOS)}
(* Decodes the first image of Data with ImageIO, upright. Raises EImgFormat. *)
function MacDecodeRaster(const Data: TBytes; const What: string): TRaster;
{$IFEND}

implementation

uses
  {$IFDEF MSWINDOWS}
  Winapi.Windows, Winapi.ActiveX, Winapi.Wincodec,
  {$ENDIF}
  {$IF Defined(MACOS) and not Defined(IOS)}
  Macapi.CoreFoundation,
  {$IFEND}
  ImgGif, ImgFile, ImgHeifOrient;

(* ---------- ftyp sniffing ---------- *)

function BrandAt(const H: TBytes; Ofs: Integer): string;
begin
  if Ofs + 4 > Length(H) then Exit('');
  Result := Char(H[Ofs]) + Char(H[Ofs + 1]) + Char(H[Ofs + 2]) + Char(H[Ofs + 3]);
end;

(* major + compatible brands of the leading ftyp box (as far as H reaches) *)
function FtypBrands(const H: TBytes): string;
var
  BoxSize, Ofs: Integer;
begin
  Result := '';
  if (Length(H) < 16) or (BrandAt(H, 4) <> 'ftyp') then Exit;
  BoxSize := (H[0] shl 24) or (H[1] shl 16) or (H[2] shl 8) or H[3];
  if BoxSize < 16 then Exit;
  Result := BrandAt(H, 8);
  Ofs := 16;
  while (Ofs + 4 <= BoxSize) and (Ofs + 4 <= Length(H)) do
  begin
    Result := Result + ',' + BrandAt(H, Ofs);
    Inc(Ofs, 4);
  end;
end;

function HasBrand(const Brands, B: string): Boolean;
begin
  Result := Pos(',' + B + ',', ',' + Brands + ',') > 0;
end;

function IsAv1Brands(const Brands: string): Boolean;
begin
  Result := HasBrand(Brands, 'avif') or HasBrand(Brands, 'avis');
end;

function IsHevcHeifHeader(const Header: TBytes): Boolean;
var
  B: string;
begin
  B := FtypBrands(Header);
  Result := (B <> '') and not IsAv1Brands(B) and
    (HasBrand(B, 'heic') or HasBrand(B, 'heix') or HasBrand(B, 'heim') or
     HasBrand(B, 'heis') or HasBrand(B, 'hevc') or HasBrand(B, 'hevx'));
end;

function ReadHeader(S: TStream; Count: Integer): TBytes;
var
  P: Int64;
  N: Integer;
begin
  P := S.Position;
  SetLength(Result, Count);
  N := S.Read(Result[0], Count);
  SetLength(Result, N);
  S.Position := P;
end;

{$IFDEF MSWINDOWS}

(* ---------- WIC ---------- *)

const
  WINCODEC_ERR_COMPONENTNOTFOUND = HRESULT($88982F50);
  WINCODEC_ERR_UNKNOWNIMAGEFORMAT = HRESULT($88982F07);

procedure ApplyOrientation(R: TRaster; Orientation: Integer);
begin
  (* EXIF / System.Photo.Orientation numbering *)
  case Orientation of
    2: R.FlipHorizontal;
    3: R.Rotate180;
    4: R.FlipVertical;
    5: begin R.Rotate90CW; R.FlipHorizontal; end;  (* transpose *)
    6: R.Rotate90CW;
    7: begin R.Rotate90CCW; R.FlipHorizontal; end; (* transverse *)
    8: R.Rotate90CCW;
  end;
end;

function ReadOrientation(const Frame: IWICBitmapFrameDecode): Integer;
const
  (* the photo policy name works for JPEG, TIFF and HEIF in WIC; the raw
     EXIF paths are fallbacks for decoders without the policy *)
  Queries: array[0..2] of string = ('System.Photo.Orientation', '/app1/ifd/{ushort=274}',
    '/ifd/{ushort=274}');
var
  Q: IWICMetadataQueryReader;
  PV: TPropVariant;
  I: Integer;
begin
  Result := 1;
  if Failed(Frame.GetMetadataQueryReader(Q)) or (Q = nil) then Exit;
  for I := 0 to High(Queries) do
  begin
    PropVariantInit(PV);
    try
      if Succeeded(Q.GetMetadataByName(PWideChar(Queries[I]), PV)) then
      begin
        case PV.vt of
          VT_UI2: Result := PV.uiVal;
          VT_UI4: Result := Integer(PV.ulVal);
          VT_I2: Result := PV.iVal;
          VT_I4: Result := PV.lVal;
        end;
        if (Result >= 1) and (Result <= 8) then Exit;
        Result := 1;
      end;
    finally
      PropVariantClear(PV);
    end;
  end;
end;

function CodecHelp(const What: string; HR: HRESULT): string;
begin
  if SameText(What, 'HEIC') then
    Result := 'Windows could not decode this HEIC/HEIF image. Install "HEIF Image Extensions" ' +
      'and "HEVC Video Extensions" from the Microsoft Store, then try again.'
  else
    Result := 'Windows has no codec for this ' + What + ' file. Install the matching image ' +
      'extension from the Microsoft Store (for example "Raw Image Extension" or ' +
      '"JPEG XL Image Extension").';
  Result := Result + Format(' (error $%.8x)', [Cardinal(HR)]);
end;

procedure Check(HR: HRESULT; const What: string);
begin
  if Failed(HR) then raise EImgFormat.Create(CodecHelp(What, HR));
end;

function WicDecodeRaster(S: TStream; const What: string; UseExifOrientation: Boolean): TRaster;
var
  Mem: TMemoryStream;
  Factory: IWICImagingFactory;
  Decoder: IWICBitmapDecoder;
  Frame: IWICBitmapFrameDecode;
  Conv: IWICFormatConverter;
  W, H: UINT;
  Fmt: TGUID;
  NeedUninit: Boolean;
  HR: HRESULT;
  Adapter: IStream;
  R: TRaster;
begin
  HR := CoInitializeEx(nil, COINIT_APARTMENTTHREADED);
  NeedUninit := (HR = S_OK) or (HR = S_FALSE);
  Mem := TMemoryStream.Create;
  try
    Mem.CopyFrom(S, S.Size - S.Position);
    Mem.Position := 0;
    Adapter := TStreamAdapter.Create(Mem, soReference);
    Check(CoCreateInstance(CLSID_WICImagingFactory, nil, CLSCTX_INPROC_SERVER,
      IWICImagingFactory, Factory), What);
    HR := Factory.CreateDecoderFromStream(Adapter, PGUID(nil)^ (* no preferred vendor *),
      WICDecodeMetadataCacheOnDemand, Decoder);
    Check(HR, What);
    Check(Decoder.GetFrame(0, Frame), What);
    Check(Frame.GetSize(W, H), What);
    if (W = 0) or (H = 0) or (W > 65535) or (H > 65535) then
      raise EImgFormat.Create('Unsupported image size');
    Fmt := GUID_WICPixelFormat32bppBGRA;
    Check(Factory.CreateFormatConverter(Conv), What);
    Check(Conv.Initialize(Frame, Fmt, WICBitmapDitherTypeNone, nil, 0,
      WICBitmapPaletteTypeCustom), What);
    R := TRaster.Create(W, H);
    try
      (* TRaster rows are W contiguous BGRA pixels, straight alpha: the
         same layout as GUID_WICPixelFormat32bppBGRA *)
      Check(Conv.CopyPixels(nil, W * 4, W * H * 4, PByte(R.PixelPtr(0, 0))), What);
      if UseExifOrientation then ApplyOrientation(R, ReadOrientation(Frame));
    except
      R.Free;
      raise;
    end;
    Result := R;
  finally
    Conv := nil;
    Frame := nil;
    Decoder := nil;
    Factory := nil;
    Adapter := nil;
    Mem.Free;
    if NeedUninit then CoUninitialize;
  end;
end;

var
  (* learned this session: does WIC apply irot/imir itself? *)
  GWicAppliesHeif: THeifApplied = haUnknown;

function WicDecodeHeif(const Data: TBytes): TRaster;
var
  T: THeifTransform;
  BS: TBytesStream;
  Applied: THeifApplied;
begin
  BS := TBytesStream.Create(Data);
  try
    Result := WicDecodeRaster(BS, 'HEIC', False);
  finally
    BS.Free;
  end;
  if not ReadHeifTransform(Data, T) or (Length(T.Ops) = 0) then Exit;
  Applied := HeifTransformApplied(T, Result.Width, Result.Height);
  if Applied <> haUnknown then
    GWicAppliesHeif := Applied
  else
    Applied := GWicAppliesHeif;
  if Applied <> haApplied then ApplyHeifTransform(Result, T);
end;

{$ENDIF}

{$IF Defined(MACOS) and not Defined(IOS)}

(* ---------- macOS: ImageIO ---------- *)

const
  libImageIO = '/System/Library/Frameworks/ImageIO.framework/ImageIO';
  libCG = '/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics';
  kAlphaPremulFirst = 2;      (* kCGImageAlphaPremultipliedFirst *)
  kByteOrder32Little = 2 shl 12; (* kCGBitmapByteOrder32Little *)

type
  CGImageSourceRef = Pointer;
  CGImageRef = Pointer;
  CGColorSpaceRef = Pointer;
  CGContextRef = Pointer;
  TCGRect = record
    X, Y, W, H: Double;  (* CGFloat is Double on 64-bit macOS *)
  end;

function CGImageGetWidth(image: CGImageRef): NativeUInt; cdecl; external libCG;
function CGImageGetHeight(image: CGImageRef): NativeUInt; cdecl; external libCG;
procedure CGImageRelease(image: CGImageRef); cdecl; external libCG;
function CGColorSpaceCreateDeviceRGB: CGColorSpaceRef; cdecl; external libCG;
procedure CGColorSpaceRelease(space: CGColorSpaceRef); cdecl; external libCG;
function CGBitmapContextCreate(data: Pointer; width, height, bitsPerComponent, bytesPerRow: NativeUInt;
  space: CGColorSpaceRef; bitmapInfo: Cardinal): CGContextRef; cdecl; external libCG;
procedure CGContextRelease(c: CGContextRef); cdecl; external libCG;
procedure CGContextDrawImage(c: CGContextRef; rect: TCGRect; image: CGImageRef); cdecl; external libCG;

function CGImageSourceCreateWithData(data: CFDataRef; options: CFDictionaryRef): CGImageSourceRef;
  cdecl; external libImageIO;
function CGImageSourceGetCount(isrc: CGImageSourceRef): NativeUInt;
  cdecl; external libImageIO;
function CGImageSourceCreateImageAtIndex(isrc: CGImageSourceRef; index: NativeUInt;
  options: CFDictionaryRef): CGImageRef; cdecl; external libImageIO;
function CGImageSourceCreateThumbnailAtIndex(isrc: CGImageSourceRef; index: NativeUInt;
  options: CFDictionaryRef): CGImageRef; cdecl; external libImageIO;

(* ImageIO's option keys are exported CFStringRef variables; their string
   values equal their names, which is the fallback *)
function IIOKey(const Name: string): CFStringRef;
var
  Lib: HMODULE;
  P: Pointer;
begin
  Result := nil;
  Lib := LoadLibrary(PChar(libImageIO));
  if Lib <> 0 then
  begin
    P := GetProcAddress(Lib, PChar(Name));
    if P <> nil then Result := CFStringRef(P^);
  end;
  if Result = nil then Result := CFSTR(Name);
end;

function MacDecodeRaster(const Data: TBytes; const What: string): TRaster;
var
  CFD: CFDataRef;
  Src: CGImageSourceRef;
  Probe, Img: CGImageRef;
  Opts: CFMutableDictionaryRef;
  MaxSide: Integer;
  Num: CFNumberRef;
  W, H, X, Y: Integer;
  CS: CGColorSpaceRef;
  Ctx: CGContextRef;
  Buf: TBytes;
  P: PByte;
  A: Integer;
  Px: PPixel;
  Rc: TCGRect;
begin
  if Length(Data) = 0 then raise EImgFormat.Create('Empty file');
  CFD := CFDataCreate(nil, @Data[0], Length(Data));
  Src := nil;
  Img := nil;
  Opts := nil;
  try
    Src := CGImageSourceCreateWithData(CFD, nil);
    if (Src = nil) or (CGImageSourceGetCount(Src) = 0) then
      raise EImgFormat.Create('macOS could not read this ' + What + ' file.');
    (* coded size, to ask for a full-size upright "thumbnail" *)
    Probe := CGImageSourceCreateImageAtIndex(Src, 0, nil);
    if Probe = nil then raise EImgFormat.Create('macOS could not decode this ' + What + ' file.');
    MaxSide := Integer(CGImageGetWidth(Probe));
    if Integer(CGImageGetHeight(Probe)) > MaxSide then MaxSide := Integer(CGImageGetHeight(Probe));
    CGImageRelease(Probe);
    Opts := CFDictionaryCreateMutable(nil, 0, @kCFTypeDictionaryKeyCallBacks, @kCFTypeDictionaryValueCallBacks);
    CFDictionarySetValue(Opts, IIOKey('kCGImageSourceCreateThumbnailWithTransform'), kCFBooleanTrue);
    CFDictionarySetValue(Opts, IIOKey('kCGImageSourceCreateThumbnailFromImageAlways'), kCFBooleanTrue);
    Num := CFNumberCreate(nil, kCFNumberIntType, @MaxSide);
    CFDictionarySetValue(Opts, IIOKey('kCGImageSourceThumbnailMaxPixelSize'), Num);
    CFRelease(Num);
    Img := CGImageSourceCreateThumbnailAtIndex(Src, 0, CFDictionaryRef(Opts));
    if Img = nil then raise EImgFormat.Create('macOS could not decode this ' + What + ' file.');
    W := Integer(CGImageGetWidth(Img));
    H := Integer(CGImageGetHeight(Img));
    if (W <= 0) or (H <= 0) or (W > 65535) or (H > 65535) then
      raise EImgFormat.Create('Unsupported image size');
    SetLength(Buf, W * H * 4);
    CS := CGColorSpaceCreateDeviceRGB;
    try
      (* premultiplied BGRA in memory, top row first *)
      Ctx := CGBitmapContextCreate(@Buf[0], W, H, 8, W * 4, CS,
        kAlphaPremulFirst or kByteOrder32Little);
      if Ctx = nil then raise EImgFormat.Create('Could not create a drawing context');
      try
        Rc.X := 0; Rc.Y := 0; Rc.W := W; Rc.H := H;
        CGContextDrawImage(Ctx, Rc, Img);
      finally
        CGContextRelease(Ctx);
      end;
    finally
      CGColorSpaceRelease(CS);
    end;
    Result := TRaster.Create(W, H);
    P := @Buf[0];
    for Y := 0 to H - 1 do
      for X := 0 to W - 1 do
      begin
        Px := Result.PixelPtr(X, Y);
        A := P[3];
        if (A = 0) or (A = 255) then
        begin
          Px.B := P[0]; Px.G := P[1]; Px.R := P[2];
        end
        else
        begin
          Px.B := (P[0] * 255 + A div 2) div A;
          Px.G := (P[1] * 255 + A div 2) div A;
          Px.R := (P[2] * 255 + A div 2) div A;
        end;
        Px.A := A;
        Inc(P, 4);
      end;
  finally
    if Img <> nil then CGImageRelease(Img);
    if Opts <> nil then CFRelease(Opts);
    if Src <> nil then CFRelease(Src);
    CFRelease(CFD);
  end;
end;

{$IFEND}

{$IF Defined(MSWINDOWS) or (Defined(MACOS) and not Defined(IOS))}

function StreamBytes(S: TStream): TBytes;
begin
  SetLength(Result, S.Size - S.Position);
  if Length(Result) > 0 then S.ReadBuffer(Result[0], Length(Result));
end;

function RasterToDoc(R: TRaster): TImgDocument;
begin
  try
    Result := TImgDocument.Create(R.Width, R.Height, clTransparentPx);
    Result[0].Raster.Assign(R);
  finally
    R.Free;
  end;
end;

function LoadHeifDoc(S: TStream): TImgDocument;
var
  B: string;
begin
  B := FtypBrands(ReadHeader(S, 64));
  (* AVIF stored as .heif / .heic: the native AV1 decoder handles it *)
  if IsAv1Brands(B) and CanLoadExt('.avif') then
    Exit(LoadImageFromStream(S, '.avif'));
  {$IFDEF MSWINDOWS}
  Result := RasterToDoc(WicDecodeHeif(StreamBytes(S)));
  {$ELSE}
  Result := RasterToDoc(MacDecodeRaster(StreamBytes(S), 'HEIC'));
  {$ENDIF}
end;

function LoadOsRawDoc(S: TStream): TImgDocument;
begin
  {$IFDEF MSWINDOWS}
  Result := RasterToDoc(WicDecodeRaster(S, 'camera RAW / JPEG XL'));
  {$ELSE}
  Result := RasterToDoc(MacDecodeRaster(StreamBytes(S), 'camera RAW / JPEG XL'));
  {$ENDIF}
end;

initialization
  RegisterImageFormat(HeifExts, 'HEIC / HEIF (system codec)', LoadHeifDoc, nil, IsHevcHeifHeader);
  RegisterImageFormat(OsRawExts, 'Camera RAW / JPEG XL (system codecs)', LoadOsRawDoc, nil, nil);

{$IFEND}

end.
