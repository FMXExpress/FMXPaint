unit FxCodecs;

(*
  FxCodecs - the public image codec API of FMXPaint.

  Read and write images in your own Delphi or Free Pascal / Lazarus
  programs with FMXPaint's pure Object Pascal codecs: AVIF (its own AV1
  encoder and decoder), WebP (lossy and lossless), PSD / PSB, PNG (to 16
  bits), TIFF (to 16 bits, LZW / Deflate / PackBits), JPEG (with CMYK), GIF,
  QOI, DDS, TGA, PCX, PNM, SGI, Sun Raster, XPM / XBM, Farbfeld, ICO / CUR,
  SVG, PDF and the native .fxp. ICC profiles are read and written.

    var Img: TFxImage;
    Img := FxLoadImage('photo.avif');          // format from the bytes
    try
      FxSaveImage(Img, 'photo.webp');          // format from the name
    finally
      Img.Free;
    end;

  A TFxImage is straight-alpha (not premultiplied) BGRA at 8 or 16 bits per
  channel, with the file's ICC profile (empty = sRGB) and resolution.
  Layered files (PSD, multi-page TIFF, animated GIF / WebP) load as their
  composite; FxPsd.TFxPsdDocument gives access to the layers.

  This unit and FxPsd are the stable API: everything in src/ (the Img*
  units) is FMXPaint's engine and may change between versions.

  Thread safety: every call is safe from any thread. The engine keeps some
  state in globals, so loads and saves are serialised by one lock; decode
  in parallel in separate processes if you need to. Free Pascal programs on
  Unix that call FxSetThreads with more than 1 must use cthreads first.

  Licence: MIT (see LICENSE). Compiles with Delphi 11+ and FPC 3.2+.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}

interface

uses
  SysUtils, Classes;

const
  FxCodecsVersion = '1.0.0';

type
  EFxImage = class(Exception);

  (* one pixel; the same memory layout as Windows / FMX BGRA *)
  TFxPixel8 = packed record
    B, G, R, A: Byte;
  end;
  PFxPixel8 = ^TFxPixel8;
  TFxPixel8Array = array[0..(MaxInt div SizeOf(TFxPixel8)) - 1] of TFxPixel8;
  PFxPixel8Array = ^TFxPixel8Array;
  TFxPixel8DynArray = array of TFxPixel8;

  TFxPixel16 = packed record
    B, G, R, A: Word;
  end;
  PFxPixel16 = ^TFxPixel16;
  TFxPixel16Array = array[0..(MaxInt div SizeOf(TFxPixel16)) - 1] of TFxPixel16;
  PFxPixel16Array = ^TFxPixel16Array;
  TFxPixel16DynArray = array of TFxPixel16;

  { TFxImage }

  (* A picture: Width x Height pixels, rows top to bottom, BitsPerChannel 8
     or 16, straight alpha. Exactly one of the two buffers is in use. *)
  TFxImage = class
  private
    FWidth, FHeight, FBits: Integer;
    FData8: TFxPixel8DynArray;
    FData16: TFxPixel16DynArray;
  public
    (* the colour space of the pixels; empty = sRGB *)
    IccProfile: TBytes;
    (* pixels per inch (0 = unknown) *)
    DPI: Integer;
    (* the format it was read from ('.avif', '.psd', ...), '' for new images *)
    SourceFormat: string;
    constructor Create; overload;
    constructor Create(AWidth, AHeight: Integer; ABitsPerChannel: Integer = 8); overload;
    (* resizes and clears to transparent black *)
    procedure SetSize(AWidth, AHeight: Integer; ABitsPerChannel: Integer = 8);
    procedure Assign(Source: TFxImage);
    function Clone: TFxImage;
    function Empty: Boolean;
    (* direct access; Scanline8 needs BitsPerChannel = 8, Scanline16 = 16 *)
    function Scanline8(Y: Integer): PFxPixel8Array;
    function Scanline16(Y: Integer): PFxPixel16Array;
    (* any depth (16-bit values are rounded / widened) *)
    function GetPixel8(X, Y: Integer): TFxPixel8;
    procedure SetPixel8(X, Y: Integer; const P: TFxPixel8);
    function GetPixel16(X, Y: Integer): TFxPixel16;
    procedure SetPixel16(X, Y: Integer; const P: TFxPixel16);
    (* changes the depth (16 -> 8 rounds: v * 255 / 65535) *)
    procedure ConvertToBits(ABitsPerChannel: Integer);
    (* bilinear resample *)
    procedure Resize(NewWidth, NewHeight: Integer);
    (* some pixel is not fully opaque *)
    function HasAlpha: Boolean;
    (* the profile is empty or equivalent to sRGB *)
    function IsSRGB: Boolean;
    (* converts the pixels from IccProfile to sRGB and clears the profile;
       False when there is nothing to do or the profile cannot be used *)
    function ConvertToSRGB: Boolean;
    (* premultiplied BGRA rows at 8 bits (FMX TBitmap / VCL AlphaBlend);
       Pitch = bytes from one row to the next *)
    procedure CopyToPremultiplied(Dest: Pointer; Pitch: Integer);
    (* the reverse: sets the size (8 bits) and reads premultiplied rows *)
    procedure CopyFromPremultiplied(Src: Pointer; Pitch, AWidth, AHeight: Integer);
    property Width: Integer read FWidth;
    property Height: Integer read FHeight;
    property BitsPerChannel: Integer read FBits;
  end;

  { options }

  TFxPsdComposite = (
    pcAuto,       (* rendered, unless the file uses something FMXPaint cannot draw
                     (RenderNotes) and it has a stored composite *)
    pcRendered,   (* FMXPaint renders the layers, effects, masks and adjustments *)
    pcStored);    (* the composite stored in the file (blank if "maximize compatibility" was off) *)

  TFxLoadOptions = record
    (* '' = detect from the data (then from the file name); else e.g. '.tga' *)
    Format: string;
    (* return 8 bits per channel even for 16-bit files *)
    Force8Bit: Boolean;
    PsdComposite: TFxPsdComposite;
  end;

  TFxTiffCompression = (tcNone, tcLzw, tcDeflate, tcPackBits);
  TFxDither = (fdNone, fdOrdered, fdFloydSteinberg);

  TFxAvifOptions = record
    Quality: Integer;    (* 0..100, 100 = lossless; default 85 *)
    Speed: Integer;      (* 0 (smallest file) .. 10 (fastest); default 6 *)
    BitDepth: Integer;   (* 0 = 8 for 8-bit images, 10 for 16-bit ones; or 8, 10, 12 *)
    Chroma444: Boolean;  (* full-resolution colour (default 4:2:0) *)
    Threads: Integer;    (* encoder threads: -1 = engine default, 0 = one per CPU, 1 = none *)
  end;

  TFxWebPOptions = record
    Lossless: Boolean;   (* default False *)
    Quality: Integer;    (* lossy quality 0..100, default 85 *)
  end;

  TFxJpegOptions = record
    Quality: Integer;    (* 1..100, default 90 *)
    Subsample: Boolean;  (* 4:2:0 chroma, default True *)
    Grayscale: Boolean;  (* one channel *)
  end;

  TFxPngOptions = record
    BitDepth: Integer;   (* 0 = the image's, 8 or 16 *)
    Level: Integer;      (* zlib level 0..9, default 6 *)
  end;

  TFxTiffOptions = record
    Compression: TFxTiffCompression;  (* default LZW *)
    BitDepth: Integer;   (* 0 = the image's, 8 *)
  end;

  TFxPsdOptions = record
    BitDepth: Integer;   (* 0 = the image's, 8 *)
  end;

  TFxGifOptions = record
    MaxColors: Integer;  (* 2..256, default 256 *)
    Dither: TFxDither;   (* default Floyd-Steinberg *)
  end;

  TFxSaveOptions = record
    (* '' = from the file name; else e.g. '.avif' (needed for streams) *)
    Format: string;
    (* write IccProfile into formats that can carry one (PNG, JPEG, TIFF,
       WebP, PSD, AVIF); default True *)
    EmbedIcc: Boolean;
    Avif: TFxAvifOptions;
    WebP: TFxWebPOptions;
    Jpeg: TFxJpegOptions;
    Png: TFxPngOptions;
    Tiff: TFxTiffOptions;
    Psd: TFxPsdOptions;
    Gif: TFxGifOptions;
  end;

  { formats }

  TFxFormatInfo = record
    Ext: string;          (* main extension, '.avif' *)
    Extensions: string;   (* all of them, '.tif;.tiff' *)
    Description: string;
    CanLoad, CanSave: Boolean;
    LoadBits: Integer;    (* most bits per channel kept on load: 8 or 16 *)
    SaveBits: Integer;    (* most bits per channel written *)
    Layered: Boolean;     (* layers / pages / frames (see FxPsd) *)
    Icc: Boolean;         (* ICC profiles read and written *)
  end;

function FxDefaultLoadOptions: TFxLoadOptions;
function FxDefaultSaveOptions: TFxSaveOptions;

(* ---- one-call loading and saving ---- *)
function FxLoadImage(const FileName: string): TFxImage; overload;
function FxLoadImage(const FileName: string; const Options: TFxLoadOptions): TFxImage; overload;
(* reads from the stream's position to its end *)
function FxLoadImage(Stream: TStream): TFxImage; overload;
function FxLoadImage(Stream: TStream; const Options: TFxLoadOptions): TFxImage; overload;
function FxLoadImageFromBytes(const Data: TBytes; const Options: TFxLoadOptions): TFxImage;

procedure FxSaveImage(Img: TFxImage; const FileName: string); overload;
procedure FxSaveImage(Img: TFxImage; const FileName: string; const Options: TFxSaveOptions); overload;
(* Ext selects the format ('.png'); Options.Format wins when set *)
procedure FxSaveImage(Img: TFxImage; Stream: TStream; const Ext: string); overload;
procedure FxSaveImage(Img: TFxImage; Stream: TStream; const Ext: string;
  const Options: TFxSaveOptions); overload;
function FxSaveImageToBytes(Img: TFxImage; const Ext: string; const Options: TFxSaveOptions): TBytes;

(* ---- formats ---- *)
function FxFormatCount: Integer;
function FxFormat(Index: Integer): TFxFormatInfo;
(* Ext '.jpeg' or a file name; False when unknown *)
function FxFindFormat(const ExtOrFileName: string; out Info: TFxFormatInfo): Boolean;
function FxCanLoad(const ExtOrFileName: string): Boolean;
function FxCanSave(const ExtOrFileName: string): Boolean;
(* the main extension of the data's format ('.avif'), '' when unknown; the
   stream position is kept. TGA and WBMP have no signature. *)
function FxDetectFormat(Stream: TStream): string;
function FxDetectFormatBytes(const Data: TBytes): string;
(* dialog filters: 'All images|*.avif;...|AVIF (*.avif)|*.avif|...' *)
function FxLoadFilter: string;
function FxSaveFilter: string;
(* width and height without decoding the pixels when the format allows
   (else the image is decoded); False when unreadable *)
function FxImageSize(const FileName: string; out AWidth, AHeight: Integer): Boolean;

(* ---- settings ---- *)
(* worker threads for the AVIF encoder, colour conversion and the 16-bit
   compositor: 0 = one per CPU, 1 = no threads *)
procedure FxSetThreads(Count: Integer);

(* ---- for FxPsd and the framework units (not needed by applications) ---- *)
procedure FxLock;
procedure FxUnlock;
function FxNormExt(const ExtOrFileName: string): string;
(* reads Stream with the engine (Ext from FxDetectFormat) and returns its
   document (a TImgDocument); call between FxLock and FxUnlock *)
function FxEngineLoad(Stream: TStream; const Ext: string): TObject;

implementation

uses
  SyncObjs, Math,
  ImgCore, ImgFile, ImgGif, ImgHiBit, ImgPng, ImgTiff, ImgPsd, ImgPsdLayers, ImgPsdText,
  ImgLayers, ImgLayersHi, ImgHiPar, ImgAdjust, ImgLayerFx, ImgLayerFxPsd, ImgSmartObj,
  ImgBlendOpts, ImgWorkSpace, ImgAvif, ImgAv1Enc, ImgWebP, ImgIco, ImgFormatsExtra,
  ImgSvg, ImgPdf, ImgIcc, ImgIccIO, ImgCmyk, ImgJpegDec, ImgJpegEnc, ImgJpegCmyk;

var
  GLock: TCriticalSection = nil;

procedure FxLock;
begin
  GLock.Enter;
end;

procedure FxUnlock;
begin
  GLock.Leave;
end;

procedure FxFail(const Msg: string);
begin
  raise EFxImage.Create(Msg);
end;

(* ====================================================================== *)
(* JPEG through the engine's Pascal codec (the FMXPaint app uses FMX's)    *)
(* ====================================================================== *)

var
  GJpegQuality: Integer = 90;
  GJpegSubsample: Boolean = True;
  GJpegGray: Boolean = False;

function ReadAllBytes(S: TStream): TBytes;
var
  N: Int64;
begin
  N := S.Size - S.Position;
  if N < 0 then N := 0;
  if N > MaxInt - 16 then FxFail('File too large');
  Result := nil;
  SetLength(Result, N);
  if N > 0 then S.ReadBuffer(Result[0], N);
end;

function IsJpegHeader(const Header: TBytes): Boolean;
begin
  Result := (Length(Header) >= 3) and (Header[0] = $FF) and (Header[1] = $D8) and (Header[2] = $FF);
end;

function LoadJpegDoc(S: TStream): TImgDocument;
var
  Data: TBytes;
  R: TRaster;
begin
  Data := ReadAllBytes(S);
  R := JpegDecodeManaged(Data);
  if R = nil then raise EImgFormat.Create('JPEG: cannot decode the image');
  try
    Result := TImgDocument.Create(R.Width, R.Height, clTransparentPx);
    Result[0].Raster.Assign(R);
  finally
    R.Free;
  end;
  Result.Modified := False;
end;

function FlattenOverWhite(Doc: TImgDocument): TRaster;
var
  Flat: TRaster;
begin
  Flat := FlattenDocument(Doc);
  try
    Result := TRaster.Create(Flat.Width, Flat.Height, clWhitePx);
    Result.Draw(Flat, 0, 0);
  finally
    Flat.Free;
  end;
end;

procedure SaveJpegDoc(Doc: TImgDocument; S: TStream);
var
  R: TRaster;
  B: TBytes;
begin
  R := FlattenOverWhite(Doc);
  try
    B := EncodeJpeg(R, EnsureRange(GJpegQuality, 1, 100), GJpegSubsample, GJpegGray, Doc.DPI);
  finally
    R.Free;
  end;
  if Length(B) > 0 then S.WriteBuffer(B[0], Length(B));
end;

(* ====================================================================== *)
(* the format table                                                        *)
(* ====================================================================== *)

const
  FormatCountC = 27;

type
  TFmtRow = record
    Exts, Desc: string;
    Load, Save: Boolean;
    LBits, SBits: Integer;
    Layered, Icc: Boolean;
  end;

var
  GFmt: array[0..FormatCountC - 1] of TFmtRow;

procedure Row(I: Integer; const Exts, Desc: string; Load, Save: Boolean; LBits, SBits: Integer;
  Layered, Icc: Boolean);
begin
  GFmt[I].Exts := Exts;
  GFmt[I].Desc := Desc;
  GFmt[I].Load := Load;
  GFmt[I].Save := Save;
  GFmt[I].LBits := LBits;
  GFmt[I].SBits := SBits;
  GFmt[I].Layered := Layered;
  GFmt[I].Icc := Icc;
end;

procedure InitFormats;
begin
  Row(0, '.avif', 'AVIF image', True, True, 16, 16, False, True);
  Row(1, '.webp', 'WebP image', True, True, 8, 8, True, True);
  Row(2, '.psd', 'Photoshop document', True, True, 16, 16, True, True);
  Row(3, '.psb', 'Photoshop large document', True, True, 16, 16, True, True);
  Row(4, '.png', 'PNG image', True, True, 16, 16, False, True);
  Row(5, '.tif;.tiff', 'TIFF image', True, True, 16, 16, True, True);
  Row(6, '.jpg;.jpeg;.jpe;.jfif', 'JPEG image', True, True, 8, 8, False, True);
  Row(7, '.gif', 'GIF image', True, True, 8, 8, True, False);
  Row(8, '.bmp;.dib', 'Windows bitmap', True, True, 8, 8, False, False);
  Row(9, '.tga', 'Truevision Targa', True, True, 8, 8, False, False);
  Row(10, '.pcx', 'ZSoft Paintbrush', True, True, 8, 8, False, False);
  Row(11, '.ppm;.pgm;.pbm;.pnm', 'Portable anymap', True, True, 8, 8, False, False);
  Row(12, '.qoi', 'Quite OK Image', True, True, 8, 8, False, False);
  Row(13, '.dds', 'DirectDraw Surface', True, True, 8, 8, False, False);
  Row(14, '.xpm', 'X PixMap', True, True, 8, 8, False, False);
  Row(15, '.xbm', 'X BitMap', True, True, 8, 8, False, False);
  Row(16, '.sgi;.rgb;.rgba;.bw', 'SGI image', True, True, 8, 8, False, False);
  Row(17, '.ras', 'Sun Raster', True, True, 8, 8, False, False);
  Row(18, '.wbmp', 'Wireless bitmap', True, True, 8, 8, False, False);
  Row(19, '.ff', 'Farbfeld', True, True, 8, 8, False, False);
  Row(20, '.ico', 'Windows icon', True, True, 8, 8, True, False);
  Row(21, '.cur', 'Windows cursor', True, True, 8, 8, True, False);
  Row(22, '.svg', 'SVG drawing', True, True, 8, 8, False, False);
  Row(23, '.svgz', 'SVG drawing, compressed', True, True, 8, 8, False, False);
  Row(24, '.pdf', 'PDF document (first page)', True, True, 8, 8, False, False);
  Row(25, '.fxp', 'FMXPaint image', True, True, 16, 16, True, True);
  Row(26, '.heic;.heif', 'HEIF image (AV1-coded only)', True, False, 16, 0, False, True);
end;

function FxNormExt(const ExtOrFileName: string): string;
var
  S: string;
begin
  S := LowerCase(Trim(ExtOrFileName));
  if S = '' then
    Result := ''
  else if (Pos('.', S) = 0) and (Pos('/', S) = 0) and (Pos('\', S) = 0) then
    Result := '.' + S                              (* 'png' *)
  else if (S[1] = '.') and (LastDelimiter('.', S) = 1) and (Pos('/', S) = 0) and
    (Pos('\', S) = 0) then
    Result := S                                    (* '.png' *)
  else
    Result := LowerCase(ExtractFileExt(S));        (* a file name *)
  if Result = '.' then Result := '';
end;

function RowHas(I: Integer; const E: string): Boolean;
begin
  Result := (E <> '') and (Pos(E + ';', GFmt[I].Exts + ';') > 0);
end;

function FindRow(const E: string): Integer;
var
  I: Integer;
begin
  for I := 0 to FormatCountC - 1 do
    if RowHas(I, E) then Exit(I);
  Result := -1;
end;

function MainExt(I: Integer): string;
begin
  Result := GFmt[I].Exts;
  if Pos(';', Result) > 0 then Result := Copy(Result, 1, Pos(';', Result) - 1);
end;

function FxFormatCount: Integer;
begin
  Result := FormatCountC;
end;

function FxFormat(Index: Integer): TFxFormatInfo;
begin
  if (Index < 0) or (Index >= FormatCountC) then FxFail('FxFormat: index out of range');
  Result.Ext := MainExt(Index);
  Result.Extensions := GFmt[Index].Exts;
  Result.Description := GFmt[Index].Desc;
  Result.CanLoad := GFmt[Index].Load;
  Result.CanSave := GFmt[Index].Save;
  Result.LoadBits := GFmt[Index].LBits;
  Result.SaveBits := GFmt[Index].SBits;
  Result.Layered := GFmt[Index].Layered;
  Result.Icc := GFmt[Index].Icc;
end;

function FxFindFormat(const ExtOrFileName: string; out Info: TFxFormatInfo): Boolean;
var
  I: Integer;
begin
  I := FindRow(FxNormExt(ExtOrFileName));
  Result := I >= 0;
  if Result then Info := FxFormat(I);
end;

function FxCanLoad(const ExtOrFileName: string): Boolean;
var
  I: Integer;
begin
  I := FindRow(FxNormExt(ExtOrFileName));
  Result := (I >= 0) and GFmt[I].Load;
end;

function FxCanSave(const ExtOrFileName: string): Boolean;
var
  I: Integer;
begin
  I := FindRow(FxNormExt(ExtOrFileName));
  Result := (I >= 0) and GFmt[I].Save;
end;

function Masks(I: Integer): string;
var
  Rest, One: string;
  P: Integer;
begin
  Result := '';
  Rest := GFmt[I].Exts;
  while Rest <> '' do
  begin
    P := Pos(';', Rest);
    if P = 0 then P := Length(Rest) + 1;
    One := Copy(Rest, 1, P - 1);
    Delete(Rest, 1, P);
    if Result <> '' then Result := Result + ';';
    Result := Result + '*' + One;
  end;
end;

function FxLoadFilter: string;
var
  I: Integer;
  All: string;
begin
  All := '';
  Result := '';
  for I := 0 to FormatCountC - 1 do
    if GFmt[I].Load then
    begin
      if All <> '' then All := All + ';';
      All := All + Masks(I);
      Result := Result + '|' + GFmt[I].Desc + ' (' + Masks(I) + ')|' + Masks(I);
    end;
  Result := 'All supported images|' + All + Result;
end;

function FxSaveFilter: string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to FormatCountC - 1 do
    if GFmt[I].Save then
    begin
      if Result <> '' then Result := Result + '|';
      Result := Result + GFmt[I].Desc + ' (*' + MainExt(I) + ')|*' + MainExt(I);
    end;
end;

function FxDetectFormatBytes(const Data: TBytes): string;
var
  M: TMemoryStream;
begin
  M := TMemoryStream.Create;
  try
    if Length(Data) > 0 then M.WriteBuffer(Data[0], Min(Length(Data), 4096));
    M.Position := 0;
    Result := FxDetectFormat(M);
  finally
    M.Free;
  end;
end;

function FxDetectFormat(Stream: TStream): string;
var
  P0: Int64;
  H: TBytes;
  N: Integer;
begin
  P0 := Stream.Position;
  SetLength(H, 16);
  N := Stream.Read(H[0], 16);
  Stream.Position := P0;
  SetLength(H, N);
  if IsJpegHeader(H) then Exit('.jpg');
  if (N >= 3) and (H[0] = $1F) and (H[1] = $8B) and (H[2] = 8) then Exit('.svgz'); (* gzip *)
  if (N >= 12) and (H[4] = Ord('f')) and (H[5] = Ord('t')) and (H[6] = Ord('y')) and
    (H[7] = Ord('p')) and not IsAvifHeader(H) and IsHeifHeader(H) then
    Exit('.heic');
  Result := DetectImageFormat(Stream);
  Stream.Position := P0;
end;

(* ====================================================================== *)
(* TFxImage                                                                *)
(* ====================================================================== *)

constructor TFxImage.Create;
begin
  inherited Create;
  FBits := 8;
end;

constructor TFxImage.Create(AWidth, AHeight: Integer; ABitsPerChannel: Integer);
begin
  inherited Create;
  SetSize(AWidth, AHeight, ABitsPerChannel);
end;

procedure TFxImage.SetSize(AWidth, AHeight: Integer; ABitsPerChannel: Integer);
begin
  if (AWidth < 0) or (AHeight < 0) then FxFail('TFxImage: negative size');
  if (ABitsPerChannel <> 8) and (ABitsPerChannel <> 16) then
    FxFail('TFxImage: BitsPerChannel must be 8 or 16');
  FWidth := AWidth;
  FHeight := AHeight;
  FBits := ABitsPerChannel;
  FData8 := nil;
  FData16 := nil;
  if FBits = 8 then
  begin
    SetLength(FData8, Int64(AWidth) * AHeight);
    if Length(FData8) > 0 then FillChar(FData8[0], Length(FData8) * SizeOf(TFxPixel8), 0);
  end
  else
  begin
    SetLength(FData16, Int64(AWidth) * AHeight);
    if Length(FData16) > 0 then FillChar(FData16[0], Length(FData16) * SizeOf(TFxPixel16), 0);
  end;
end;

procedure TFxImage.Assign(Source: TFxImage);
begin
  if Source = Self then Exit;
  FWidth := Source.FWidth;
  FHeight := Source.FHeight;
  FBits := Source.FBits;
  FData8 := Copy(Source.FData8, 0, Length(Source.FData8));
  FData16 := Copy(Source.FData16, 0, Length(Source.FData16));
  IccProfile := Copy(Source.IccProfile, 0, Length(Source.IccProfile));
  DPI := Source.DPI;
  SourceFormat := Source.SourceFormat;
end;

function TFxImage.Clone: TFxImage;
begin
  Result := TFxImage.Create;
  Result.Assign(Self);
end;

function TFxImage.Empty: Boolean;
begin
  Result := (FWidth = 0) or (FHeight = 0);
end;

function TFxImage.Scanline8(Y: Integer): PFxPixel8Array;
begin
  if FBits <> 8 then FxFail('Scanline8: the image has 16 bits per channel');
  if (Y < 0) or (Y >= FHeight) then FxFail('Scanline8: row out of range');
  Result := @FData8[Y * FWidth];
end;

function TFxImage.Scanline16(Y: Integer): PFxPixel16Array;
begin
  if FBits <> 16 then FxFail('Scanline16: the image has 8 bits per channel');
  if (Y < 0) or (Y >= FHeight) then FxFail('Scanline16: row out of range');
  Result := @FData16[Y * FWidth];
end;

function W2B(V: Word): Byte; inline;
begin
  Result := (Cardinal(V) * 2 + 257) div 514;
end;

function TFxImage.GetPixel8(X, Y: Integer): TFxPixel8;
var
  Q: TFxPixel16;
begin
  if (X < 0) or (Y < 0) or (X >= FWidth) or (Y >= FHeight) then FxFail('GetPixel8: out of range');
  if FBits = 8 then
    Result := FData8[Y * FWidth + X]
  else
  begin
    Q := FData16[Y * FWidth + X];
    Result.B := W2B(Q.B); Result.G := W2B(Q.G); Result.R := W2B(Q.R); Result.A := W2B(Q.A);
  end;
end;

procedure TFxImage.SetPixel8(X, Y: Integer; const P: TFxPixel8);
var
  Q: TFxPixel16;
begin
  if (X < 0) or (Y < 0) or (X >= FWidth) or (Y >= FHeight) then FxFail('SetPixel8: out of range');
  if FBits = 8 then
    FData8[Y * FWidth + X] := P
  else
  begin
    Q.B := P.B * 257; Q.G := P.G * 257; Q.R := P.R * 257; Q.A := P.A * 257;
    FData16[Y * FWidth + X] := Q;
  end;
end;

function TFxImage.GetPixel16(X, Y: Integer): TFxPixel16;
var
  P: TFxPixel8;
begin
  if (X < 0) or (Y < 0) or (X >= FWidth) or (Y >= FHeight) then FxFail('GetPixel16: out of range');
  if FBits = 16 then
    Result := FData16[Y * FWidth + X]
  else
  begin
    P := FData8[Y * FWidth + X];
    Result.B := P.B * 257; Result.G := P.G * 257; Result.R := P.R * 257; Result.A := P.A * 257;
  end;
end;

procedure TFxImage.SetPixel16(X, Y: Integer; const P: TFxPixel16);
var
  Q: TFxPixel8;
begin
  if (X < 0) or (Y < 0) or (X >= FWidth) or (Y >= FHeight) then FxFail('SetPixel16: out of range');
  if FBits = 16 then
    FData16[Y * FWidth + X] := P
  else
  begin
    Q.B := W2B(P.B); Q.G := W2B(P.G); Q.R := W2B(P.R); Q.A := W2B(P.A);
    FData8[Y * FWidth + X] := Q;
  end;
end;

procedure TFxImage.ConvertToBits(ABitsPerChannel: Integer);
var
  I: Integer;
begin
  if ABitsPerChannel = FBits then Exit;
  if (ABitsPerChannel <> 8) and (ABitsPerChannel <> 16) then
    FxFail('TFxImage: BitsPerChannel must be 8 or 16');
  if ABitsPerChannel = 16 then
  begin
    SetLength(FData16, Length(FData8));
    for I := 0 to High(FData8) do
    begin
      FData16[I].B := FData8[I].B * 257; FData16[I].G := FData8[I].G * 257;
      FData16[I].R := FData8[I].R * 257; FData16[I].A := FData8[I].A * 257;
    end;
    FData8 := nil;
  end
  else
  begin
    SetLength(FData8, Length(FData16));
    for I := 0 to High(FData16) do
    begin
      FData8[I].B := W2B(FData16[I].B); FData8[I].G := W2B(FData16[I].G);
      FData8[I].R := W2B(FData16[I].R); FData8[I].A := W2B(FData16[I].A);
    end;
    FData16 := nil;
  end;
  FBits := ABitsPerChannel;
end;

(* engine rasters <-> TFxImage (same memory layout) *)

procedure ImageFromRaster(Img: TFxImage; R: TRaster);
var
  D: TPixelDynArray;
begin
  Img.SetSize(R.Width, R.Height, 8);
  D := R.Data;
  if Length(Img.FData8) > 0 then
    Move(D[0], Img.FData8[0], Length(Img.FData8) * SizeOf(TFxPixel8));
end;

procedure ImageFromRaster16(Img: TFxImage; R: TRaster16);
var
  D: TPixel16DynArray;
begin
  Img.SetSize(R.Width, R.Height, 16);
  D := R.Data;
  if Length(Img.FData16) > 0 then
    Move(D[0], Img.FData16[0], Length(Img.FData16) * SizeOf(TFxPixel16));
end;

function RasterOf(Img: TFxImage): TRaster;
var
  I: Integer;
  D: TPixelDynArray;
begin
  Result := TRaster.Create(Img.Width, Img.Height);
  if Img.Empty then Exit;
  D := Result.Data;
  if Img.BitsPerChannel = 8 then
    Move(Img.FData8[0], D[0], Length(Img.FData8) * SizeOf(TFxPixel8))
  else
    for I := 0 to High(Img.FData16) do
    begin
      D[I].B := W2B(Img.FData16[I].B);
      D[I].G := W2B(Img.FData16[I].G);
      D[I].R := W2B(Img.FData16[I].R);
      D[I].A := W2B(Img.FData16[I].A);
    end;
end;

function Raster16Of(Img: TFxImage): TRaster16;
var
  I: Integer;
  D: TPixel16DynArray;
begin
  Result := TRaster16.Create(Img.Width, Img.Height);
  if Img.Empty then Exit;
  D := Result.Data;
  if Img.BitsPerChannel = 16 then
    Move(Img.FData16[0], D[0], Length(Img.FData16) * SizeOf(TFxPixel16))
  else
    for I := 0 to High(Img.FData8) do
    begin
      D[I].B := Img.FData8[I].B * 257; D[I].G := Img.FData8[I].G * 257;
      D[I].R := Img.FData8[I].R * 257; D[I].A := Img.FData8[I].A * 257;
    end;
end;

procedure TFxImage.Resize(NewWidth, NewHeight: Integer);
var
  R: TRaster;
  R16: TRaster16;
  Icc: TBytes;
  D: Integer;
  F: string;
begin
  if (NewWidth <= 0) or (NewHeight <= 0) then FxFail('Resize: size must be positive');
  if (NewWidth = FWidth) and (NewHeight = FHeight) then Exit;
  Icc := IccProfile;
  D := DPI;
  F := SourceFormat;
  if Empty then
  begin
    SetSize(NewWidth, NewHeight, FBits);
    Exit;
  end;
  if FBits = 8 then
  begin
    R := RasterOf(Self);
    try
      R.Resample(NewWidth, NewHeight);
      ImageFromRaster(Self, R);
    finally
      R.Free;
    end;
  end
  else
  begin
    R16 := Raster16Of(Self);
    try
      R16.Resample(NewWidth, NewHeight);
      ImageFromRaster16(Self, R16);
    finally
      R16.Free;
    end;
  end;
  IccProfile := Icc;
  DPI := D;
  SourceFormat := F;
end;

function TFxImage.HasAlpha: Boolean;
var
  I: Integer;
begin
  Result := True;
  if FBits = 8 then
  begin
    for I := 0 to High(FData8) do
      if FData8[I].A <> 255 then Exit;
  end
  else
    for I := 0 to High(FData16) do
      if FData16[I].A <> 65535 then Exit;
  Result := False;
end;

function TFxImage.IsSRGB: Boolean;
begin
  Result := IccIsSRGB(IccProfile);
end;

function TFxImage.ConvertToSRGB: Boolean;
var
  R: TRaster;
  X: TIccTransform;
  Cs: Cardinal;
begin
  Result := False;
  if IsSRGB or Empty then Exit;
  Cs := IccColorSpaceOf(IccProfile);
  if (Cs <> IccSigRGB) and (Cs <> IccSigGray) then Exit;
  FxLock;
  try
    try
      if FBits = 8 then
      begin
        R := RasterOf(Self);
        try
          Result := IccConvertRaster(R, IccProfile, nil);
          if Result then ImageFromRaster(Self, R);
        finally
          R.Free;
        end;
      end
      else
      begin
        X := IccCachedTransform(IccProfile, IccBuiltinProfile(ibSRGB), iiRelative, False);
        if X <> nil then
        begin
          X.TransformRGB16(PWord(@FData16[0]), PWord(@FData16[0]), Length(FData16), 4, True);
          Result := True;
        end;
      end;
    except
      Result := False;
    end;
  finally
    FxUnlock;
  end;
  if Result then IccProfile := nil;
end;

procedure TFxImage.CopyToPremultiplied(Dest: Pointer; Pitch: Integer);
var
  X, Y: Integer;
  S: TFxPixel8;
  D: PFxPixel8;
  Row: PByte;
begin
  Row := Dest;
  for Y := 0 to FHeight - 1 do
  begin
    D := PFxPixel8(Row);
    for X := 0 to FWidth - 1 do
    begin
      if FBits = 8 then S := FData8[Y * FWidth + X] else S := GetPixel8(X, Y);
      if S.A = 255 then D^ := S
      else if S.A = 0 then
      begin
        D^.B := 0; D^.G := 0; D^.R := 0; D^.A := 0;
      end
      else
      begin
        D^.B := (S.B * S.A + 127) div 255;
        D^.G := (S.G * S.A + 127) div 255;
        D^.R := (S.R * S.A + 127) div 255;
        D^.A := S.A;
      end;
      Inc(D);
    end;
    Inc(Row, Pitch);
  end;
end;

procedure TFxImage.CopyFromPremultiplied(Src: Pointer; Pitch, AWidth, AHeight: Integer);
var
  X, Y: Integer;
  S: PFxPixel8;
  D: TFxPixel8;
  Row: PByte;
begin
  SetSize(AWidth, AHeight, 8);
  Row := Src;
  for Y := 0 to AHeight - 1 do
  begin
    S := PFxPixel8(Row);
    for X := 0 to AWidth - 1 do
    begin
      D := S^;
      if (D.A <> 255) and (D.A <> 0) then
      begin
        D.B := Min(255, (S^.B * 255 + S^.A div 2) div S^.A);
        D.G := Min(255, (S^.G * 255 + S^.A div 2) div S^.A);
        D.R := Min(255, (S^.R * 255 + S^.A div 2) div S^.A);
      end
      else if D.A = 0 then
      begin
        D.B := 0; D.G := 0; D.R := 0;
      end;
      FData8[Y * AWidth + X] := D;
      Inc(S);
    end;
    Inc(Row, Pitch);
  end;
end;

(* ====================================================================== *)
(* options                                                                 *)
(* ====================================================================== *)

function FxDefaultLoadOptions: TFxLoadOptions;
begin
  Result.Format := '';
  Result.Force8Bit := False;
  Result.PsdComposite := pcAuto;
end;

function FxDefaultSaveOptions: TFxSaveOptions;
begin
  Result.Format := '';
  Result.EmbedIcc := True;
  Result.Avif.Quality := 85;
  Result.Avif.Speed := 6;
  Result.Avif.BitDepth := 0;
  Result.Avif.Chroma444 := False;
  Result.Avif.Threads := -1;
  Result.WebP.Lossless := False;
  Result.WebP.Quality := 85;
  Result.Jpeg.Quality := 90;
  Result.Jpeg.Subsample := True;
  Result.Jpeg.Grayscale := False;
  Result.Png.BitDepth := 0;
  Result.Png.Level := 6;
  Result.Tiff.Compression := tcLzw;
  Result.Tiff.BitDepth := 0;
  Result.Psd.BitDepth := 0;
  Result.Gif.MaxColors := 256;
  Result.Gif.Dither := fdFloydSteinberg;
end;

procedure FxSetThreads(Count: Integer);
begin
  if Count < 0 then Count := 0;
  FxLock;
  try
    Av1EncodeThreads := Count;
    if Count = 0 then IccThreads := 4 else IccThreads := Count;
    HiParallelInstall(Count);
  finally
    FxUnlock;
  end;
end;

(* ====================================================================== *)
(* loading                                                                 *)
(* ====================================================================== *)

(* the document's composite as an image (caller holds the lock) *)
procedure DocToImage(Doc: TImgDocument; Force8: Boolean; Img: TFxImage);
var
  R: TRaster;
  R16: TRaster16;
begin
  if HiDocIs16(Doc) and not Force8 then
  begin
    R16 := HiFlattenDocument(Doc);
    try
      ImageFromRaster16(Img, R16);
    finally
      R16.Free;
    end;
  end
  else
  begin
    R := FlattenDocument(Doc);
    try
      ImageFromRaster(Img, R);
    finally
      R.Free;
    end;
  end;
  Img.IccProfile := Copy(Doc.IccProfile, 0, Length(Doc.IccProfile));
  Img.DPI := Doc.DPI;
end;

function FxEngineLoad(Stream: TStream; const Ext: string): TObject;
var
  Doc: TImgDocument;
  Hook: TPsdDocHook;
  Fx: array of TImgObjectExtra;
  I: Integer;
begin
  if (Ext = '.heic') or (Ext = '.heif') then
  begin
    Result := LoadHeif(Stream);
    Exit;
  end;
  Hook := PsdTextAfterReadHook;
  if ((Ext <> '.psd') and (Ext <> '.psb')) or not Assigned(Hook) then
  begin
    Result := LoadImageFromStream(Stream, Ext);
    Exit;
  end;
  (* PSD: the engine turns text layers into live text objects after reading
     the file, and the new objects do not take over the layer effects read
     with the layer. Run that step here, keeping each layer's effects. *)
  PsdTextAfterReadHook := nil;
  try
    Doc := LoadImageFromStream(Stream, Ext);
  finally
    PsdTextAfterReadHook := Hook;
  end;
  try
    SetLength(Fx, Doc.Count);
    for I := 0 to Doc.Count - 1 do
    begin
      Fx[I] := Doc[I].LayerFx;
      Doc[I].LayerFx := nil;
    end;
    try
      Hook(Doc);
    finally
      for I := 0 to Doc.Count - 1 do
        if I <= High(Fx) then
        begin
          if Doc[I].LayerFx = nil then Doc[I].LayerFx := Fx[I] else Fx[I].Free;
          Fx[I] := nil;
        end;
      for I := 0 to High(Fx) do Fx[I].Free;
    end;
  except
    Doc.Free;
    raise;
  end;
  Result := Doc;
end;

(* takes the PSD preview object the engine added (PsdForcePreview) and the
   group it wrapped the layers in out of Doc; returns the preview (caller
   frees) or nil *)
function TakePsdPreview(Doc: TImgDocument): TImgObject;
var
  I: Integer;
begin
  Result := nil;
  for I := Doc.Count - 1 downto 0 do
    if Doc[I].PsdKind = PsdKindPreview then
    begin
      Result := Doc.ExtractObjectAt(I);
      Break;
    end;
  if Result = nil then Exit;
  for I := Doc.Count - 1 downto 0 do
    if Doc[I].IsGroup and (Doc[I].PsdKind = PsdKindContainer) then
    begin
      Doc.ExtractObjectAt(I).Free;
      Break;
    end;
  for I := 0 to Doc.Count - 1 do
    if Doc[I].Depth > 0 then Doc[I].Depth := Doc[I].Depth - 1;
  Doc.NormalizeDepths;
end;

procedure ObjToImage(O: TImgObject; Force8: Boolean; Img: TFxImage);
begin
  if (O.Hi <> nil) and (O.Hi is TRaster16) and not Force8 then
    ImageFromRaster16(Img, TRaster16(O.Hi))
  else
    ImageFromRaster(Img, O.Raster);
end;

function FxLoadImageFromBytes(const Data: TBytes; const Options: TFxLoadOptions): TFxImage;
var
  M: TMemoryStream;
  E: string;
  Doc: TImgDocument;
  Pv: TImgObject;
  IsPsd, OldForce: Boolean;
begin
  M := TMemoryStream.Create;
  try
    if Length(Data) > 0 then M.WriteBuffer(Data[0], Length(Data));
    M.Position := 0;
    E := FxDetectFormat(M);
    if E = '' then E := FxNormExt(Options.Format);
    if E = '' then FxFail('Unsupported or unrecognised image format');
    if (FindRow(E) < 0) or not GFmt[FindRow(E)].Load then
      FxFail('Cannot read files of type "' + E + '"');
    IsPsd := (E = '.psd') or (E = '.psb');
    Result := TFxImage.Create;
    try
      FxLock;
      try
        OldForce := PsdForcePreview;
        PsdForcePreview := IsPsd and (Options.PsdComposite <> pcRendered);
        try
          try
            Doc := TImgDocument(FxEngineLoad(M, E));
          except
            on EFxImage do raise;
            on X: Exception do raise EFxImage.Create(X.Message);
          end;
        finally
          PsdForcePreview := OldForce;
        end;
        try
          Pv := nil;
          if IsPsd then Pv := TakePsdPreview(Doc);
          try
            if (Pv <> nil) and (Options.PsdComposite = pcAuto) and
              ((PsdLastReasons = '') or not PsdLastMergedValid) then FreeAndNil(Pv);
            if Pv <> nil then
            begin
              ObjToImage(Pv, Options.Force8Bit or not HiDocIs16(Doc), Result);
              Result.IccProfile := Copy(Doc.IccProfile, 0, Length(Doc.IccProfile));
              Result.DPI := Doc.DPI;
            end
            else
              DocToImage(Doc, Options.Force8Bit, Result);
          finally
            Pv.Free;
          end;
        finally
          Doc.Free;
        end;
      finally
        FxUnlock;
      end;
      Result.SourceFormat := E;
    except
      Result.Free;
      raise;
    end;
  finally
    M.Free;
  end;
end;

function FxLoadImage(Stream: TStream; const Options: TFxLoadOptions): TFxImage;
begin
  Result := FxLoadImageFromBytes(ReadAllBytes(Stream), Options);
end;

function FxLoadImage(Stream: TStream): TFxImage;
begin
  Result := FxLoadImage(Stream, FxDefaultLoadOptions);
end;

function ReadFileBytes(const FileName: string): TBytes;
var
  FS: TFileStream;
begin
  FS := TFileStream.Create(FileName, fmOpenRead or fmShareDenyWrite);
  try
    Result := ReadAllBytes(FS);
  finally
    FS.Free;
  end;
end;

function FxLoadImage(const FileName: string; const Options: TFxLoadOptions): TFxImage;
var
  O: TFxLoadOptions;
begin
  O := Options;
  if O.Format = '' then O.Format := ExtractFileExt(FileName);
  Result := FxLoadImageFromBytes(ReadFileBytes(FileName), O);
end;

function FxLoadImage(const FileName: string): TFxImage;
begin
  Result := FxLoadImage(FileName, FxDefaultLoadOptions);
end;

function FxImageSize(const FileName: string; out AWidth, AHeight: Integer): Boolean;
var
  Img: TFxImage;
  Data: TBytes;
  Info: TJpegInfo;
begin
  AWidth := 0;
  AHeight := 0;
  try
    Data := ReadFileBytes(FileName);
    if IsJpegHeader(Data) and JpegReadInfo(Data, Info) then
    begin
      AWidth := Info.Width;
      AHeight := Info.Height;
      Exit(True);
    end;
    Img := FxLoadImageFromBytes(Data, FxDefaultLoadOptions);
    try
      AWidth := Img.Width;
      AHeight := Img.Height;
      Result := True;
    finally
      Img.Free;
    end;
  except
    Result := False;
  end;
end;

(* ====================================================================== *)
(* saving                                                                  *)
(* ====================================================================== *)

(* a one-object document of Img at the depth Bits (caller frees) *)
function DocOfImage(Img: TFxImage; Bits: Integer): TImgDocument;
var
  R: TRaster;
begin
  if Bits = 16 then
    Result := HiNewDocument(Raster16Of(Img), Img.DPI)
  else
  begin
    Result := TImgDocument.Create(Img.Width, Img.Height, clTransparentPx);
    R := RasterOf(Img);
    try
      Result[0].Raster.Assign(R);
    finally
      R.Free;
    end;
    if Img.DPI > 0 then Result.DPI := Img.DPI;
  end;
  Result.IccProfile := Copy(Img.IccProfile, 0, Length(Img.IccProfile));
  Result.Modified := False;
end;

function StreamBytes(M: TMemoryStream): TBytes;
begin
  Result := nil;
  SetLength(Result, M.Size);
  if M.Size > 0 then Move(M.Memory^, Result[0], M.Size);
end;

function IccExtFor(const E: string): string;
begin
  if (E = '.tiff') then Result := '.tif'
  else if (E = '.jpeg') or (E = '.jpe') or (E = '.jfif') then Result := '.jpg'
  else Result := E;
end;

(* the encoded file of Doc; caller holds the lock *)
function EncodeDoc(Doc: TImgDocument; const E: string; const Options: TFxSaveOptions): TBytes;
var
  M: TMemoryStream;
  Icc, Res: TBytes;
  Anim: TGifAnimation;
  Flat: TRaster;
  R16: TRaster16;
  Comp: Integer;
  OldThreads, OldBits, OldQ, OldSpeed: Integer;
  Old444, OldTiff8, OldPsd8, OldBusy: Boolean;
begin
  if Options.EmbedIcc then Icc := IccProfileToEmbed(Doc) else Icc := nil;
  M := TMemoryStream.Create;
  OldBusy := ImgSaveHookBusy;
  ImgSaveHookBusy := True; (* the ICC hook: done below *)
  try
    if E = '.avif' then
    begin
      OldThreads := Av1EncodeThreads;
      OldBits := AvifSaveBitDepth;
      OldQ := AvifSaveQuality;
      OldSpeed := AvifSaveSpeed;
      Old444 := AvifSave444;
      try
        if Options.Avif.Threads >= 0 then Av1EncodeThreads := Options.Avif.Threads;
        if Options.Avif.BitDepth in [8, 10, 12] then AvifSaveBitDepth := Options.Avif.BitDepth
        else AvifSaveBitDepth := 10;
        AvifSaveIccProfile := Icc;
        SaveAvif(Doc, M, EnsureRange(Options.Avif.Quality, 0, 100),
          EnsureRange(Options.Avif.Speed, 0, 10), Options.Avif.Chroma444);
      finally
        AvifSaveIccProfile := nil;
        Av1EncodeThreads := OldThreads;
        AvifSaveBitDepth := OldBits;
        AvifSaveQuality := OldQ;
        AvifSaveSpeed := OldSpeed;
        AvifSave444 := Old444;
      end;
      Icc := nil; (* already inside *)
    end
    else if E = '.webp' then
      SaveWebP(Doc, M, Options.WebP.Lossless, EnsureRange(Options.WebP.Quality, 0, 100))
    else if (E = '.jpg') or (E = '.jpeg') or (E = '.jpe') or (E = '.jfif') then
    begin
      GJpegQuality := Options.Jpeg.Quality;
      GJpegSubsample := Options.Jpeg.Subsample;
      GJpegGray := Options.Jpeg.Grayscale;
      SaveJpegDoc(Doc, M);
    end
    else if E = '.png' then
    begin
      if HiDocIs16(Doc) then
      begin
        R16 := HiFlattenDocument(Doc);
        try
          WritePNG16(R16, M, Doc.DPI, EnsureRange(Options.Png.Level, 0, 9));
        finally
          R16.Free;
        end;
      end
      else
      begin
        Flat := FlattenDocument(Doc);
        try
          WritePNG(Flat, M, Doc.DPI, EnsureRange(Options.Png.Level, 0, 9));
        finally
          Flat.Free;
        end;
      end;
    end
    else if (E = '.tif') or (E = '.tiff') then
    begin
      case Options.Tiff.Compression of
        tcNone: Comp := TiffCompNone;
        tcDeflate: Comp := TiffCompDeflate;
        tcPackBits: Comp := TiffCompPackBits;
      else
        Comp := TiffCompLZW;
      end;
      OldTiff8 := TiffSave8;
      try
        TiffSave8 := False;
        SaveTiff(Doc, M, False, Comp);
      finally
        TiffSave8 := OldTiff8;
      end;
    end
    else if E = '.gif' then
    begin
      Flat := FlattenDocument(Doc);
      Anim := TGifAnimation.Create;
      try
        Anim.Width := Flat.Width;
        Anim.Height := Flat.Height;
        Anim.MaxColors := EnsureRange(Options.Gif.MaxColors, 2, 256);
        case Options.Gif.Dither of
          fdNone: Anim.Dither := gdNone;
          fdOrdered: Anim.Dither := gdOrdered;
        else
          Anim.Dither := gdFloydSteinberg;
        end;
        Anim.AddFrame(Flat, 0);
        Flat := nil;
        Anim.Transparent := Anim.HasTransparentPixels;
        Anim.SaveToStream(M);
      finally
        Anim.Free;
        Flat.Free;
      end;
    end
    else if (E = '.psd') or (E = '.psb') then
    begin
      OldPsd8 := PsdSave8;
      try
        PsdSave8 := False;
        if E = '.psb' then SavePsbToStream(Doc, M) else SavePsdToStream(Doc, M);
      finally
        PsdSave8 := OldPsd8;
      end;
    end
    else
      SaveImageToStream(Doc, M, E);
    Result := StreamBytes(M);
  finally
    ImgSaveHookBusy := OldBusy;
    M.Free;
  end;
  if (Length(Icc) > 0) and IccFormatCanEmbed(IccExtFor(E)) then
    if IccEmbed(Result, IccExtFor(E), Icc, Res) then Result := Res;
end;

(* the bit depth a save of Img in format E writes *)
function SaveBits(Img: TFxImage; const E: string; const Options: TFxSaveOptions): Integer;
var
  I: Integer;
begin
  Result := Img.BitsPerChannel;
  I := FindRow(E);
  if (I >= 0) and (GFmt[I].SBits < 16) then Exit(8);
  if E = '.avif' then
  begin
    if Options.Avif.BitDepth = 8 then Result := 8
    else if Options.Avif.BitDepth in [10, 12] then Result := 16;
  end
  else if E = '.png' then
  begin
    if Options.Png.BitDepth = 8 then Result := 8
    else if Options.Png.BitDepth = 16 then Result := 16;
  end
  else if (E = '.tif') or (E = '.tiff') then
  begin
    if Options.Tiff.BitDepth = 8 then Result := 8;
  end
  else if (E = '.psd') or (E = '.psb') then
  begin
    if Options.Psd.BitDepth = 8 then Result := 8;
  end;
end;

function FxSaveImageToBytes(Img: TFxImage; const Ext: string; const Options: TFxSaveOptions): TBytes;
var
  E: string;
  Doc: TImgDocument;
begin
  if (Img = nil) or Img.Empty then FxFail('FxSaveImage: the image is empty');
  E := FxNormExt(Options.Format);
  if E = '' then E := FxNormExt(Ext);
  if not FxCanSave(E) then FxFail('Cannot save files of type "' + E + '"');
  FxLock;
  try
    Doc := DocOfImage(Img, SaveBits(Img, E, Options));
    try
      try
        Result := EncodeDoc(Doc, E, Options);
      except
        on EFxImage do raise;
        on X: Exception do raise EFxImage.Create(X.Message);
      end;
    finally
      Doc.Free;
    end;
  finally
    FxUnlock;
  end;
end;

procedure FxSaveImage(Img: TFxImage; Stream: TStream; const Ext: string;
  const Options: TFxSaveOptions);
var
  B: TBytes;
begin
  B := FxSaveImageToBytes(Img, Ext, Options);
  if Length(B) > 0 then Stream.WriteBuffer(B[0], Length(B));
end;

procedure FxSaveImage(Img: TFxImage; Stream: TStream; const Ext: string);
begin
  FxSaveImage(Img, Stream, Ext, FxDefaultSaveOptions);
end;

procedure FxSaveImage(Img: TFxImage; const FileName: string; const Options: TFxSaveOptions);
var
  B: TBytes;
  FS: TFileStream;
begin
  B := FxSaveImageToBytes(Img, ExtractFileExt(FileName), Options);
  FS := TFileStream.Create(FileName, fmCreate);
  try
    if Length(B) > 0 then FS.WriteBuffer(B[0], Length(B));
  finally
    FS.Free;
  end;
end;

procedure FxSaveImage(Img: TFxImage; const FileName: string);
begin
  FxSaveImage(Img, FileName, FxDefaultSaveOptions);
end;

initialization
  GLock := TCriticalSection.Create;
  InitFormats;
  (* the engine's own JPEG codec (the FMXPaint application uses FMX's) *)
  RegisterImageFormat('.jpg;.jpeg;.jpe;.jfif', 'JPEG', LoadJpegDoc, SaveJpegDoc, IsJpegHeader);

finalization
  FreeAndNil(GLock);

end.
