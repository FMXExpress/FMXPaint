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

  A .heif/.heic file whose pictures are AV1-coded (AVIF in a HEIF
  container) is passed to the native AVIF loader when one is registered.

  Registered through ImgFile.RegisterImageFormat (open only). On platforms
  other than Windows nothing is registered.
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
(* Decodes the first frame of S with WIC into straight-alpha BGRA, with the
   EXIF/HEIF orientation applied. Raises EImgFormat. *)
function WicDecodeRaster(S: TStream; const What: string): TRaster;
{$ENDIF}

implementation

uses
  {$IFDEF MSWINDOWS}
  Winapi.Windows, Winapi.ActiveX, Winapi.Wincodec,
  {$ENDIF}
  ImgGif, ImgFile;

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

function WicDecodeRaster(S: TStream; const What: string): TRaster;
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
      ApplyOrientation(R, ReadOrientation(Frame));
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
  Result := RasterToDoc(WicDecodeRaster(S, 'HEIC'));
end;

function LoadOsRawDoc(S: TStream): TImgDocument;
begin
  Result := RasterToDoc(WicDecodeRaster(S, 'camera RAW / JPEG XL'));
end;

initialization
  RegisterImageFormat(HeifExts, 'HEIC / HEIF (Windows codec)', LoadHeifDoc, nil, IsHevcHeifHeader);
  RegisterImageFormat(OsRawExts, 'Camera RAW / JPEG XL (Windows codecs)', LoadOsRawDoc, nil, nil);

{$ENDIF}

end.
