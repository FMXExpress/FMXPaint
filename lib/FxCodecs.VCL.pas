unit FxCodecs.VCL;

(*
  FxCodecs for the VCL: TGraphic classes for FMXPaint's formats, registered
  with TPicture, so TImage, TPicture.LoadFromFile / SaveToFile and the
  filters of TOpenPictureDialog know them after adding this unit to a uses
  clause:

    Image1.Picture.LoadFromFile('photo.avif');
    Image1.Picture.SaveToFile('copy.webp');      // through TWebPImage

  The classes descend from TBitmap (a 32-bit bitmap with alpha), so they
  draw, stretch and Assign like any bitmap. LoadFromStream detects the
  format from the data; SaveToStream writes the class's format with the
  options in SaveOptions (or the defaults in FxVclSaveOptions).

  Registered: AVIF (TAvifImage), WebP (TWebPImage), PSD (TPsdImage), PSB
  (TPsbImage), QOI (TQoiImage), TGA (TTgaImage), DDS (TDdsImage), PCX
  (TPcxImage), PNM (TPnmImage), SGI (TSgiImage), Sun Raster (TRasImage),
  XPM (TXpmImage), XBM (TXbmImage), WBMP (TWbmpImage), Farbfeld
  (TFarbfeldImage) and SVG (TFxSvgImage). THeifAv1Image (HEIF with AV1)
  is available but not registered, so Windows' HEIF codec keeps .heic.
  The VCL keeps its own BMP, JPEG, PNG, GIF, TIFF and ICO classes;
  FxRegisterVclFormat registers TFxVclImage for any other extension.

  Delphi only (Windows). Licence: MIT.
*)

interface

uses
  System.SysUtils, System.Classes, Vcl.Graphics,
  FxCodecs;

type
  { TFxVclImage }

  TFxVclImage = class(TBitmap)
  private
    FSourceBits: Integer;
    FIcc: TBytes;
  public
    SaveOptions: TFxSaveOptions;
    LoadOptions: TFxLoadOptions;
    constructor Create; override;
    (* the format SaveToStream writes *)
    class function FormatExt: string; virtual;
    class function CanLoadFromStream(Stream: TStream): Boolean; override;
    procedure LoadFromStream(Stream: TStream); override;
    procedure SaveToStream(Stream: TStream); override;
    procedure Assign(Source: TPersistent); override;
    (* the picture as a TFxImage (straight alpha); caller frees *)
    function ToFxImage: TFxImage;
    procedure FromFxImage(Img: TFxImage);
    (* the bits per channel of the file (the bitmap holds 8) *)
    property SourceBits: Integer read FSourceBits;
    (* the ICC profile of the file (kept when saving) *)
    property IccProfile: TBytes read FIcc write FIcc;
  end;
  TFxVclImageClass = class of TFxVclImage;

  TAvifImage = class(TFxVclImage)
  public
    class function FormatExt: string; override;
  end;
  TWebPImage = class(TFxVclImage)
  public
    class function FormatExt: string; override;
  end;
  TPsdImage = class(TFxVclImage)
  public
    class function FormatExt: string; override;
  end;
  TPsbImage = class(TFxVclImage)
  public
    class function FormatExt: string; override;
  end;
  TQoiImage = class(TFxVclImage)
  public
    class function FormatExt: string; override;
  end;
  TTgaImage = class(TFxVclImage)
  public
    class function FormatExt: string; override;
  end;
  TDdsImage = class(TFxVclImage)
  public
    class function FormatExt: string; override;
  end;
  TPcxImage = class(TFxVclImage)
  public
    class function FormatExt: string; override;
  end;
  TPnmImage = class(TFxVclImage)
  public
    class function FormatExt: string; override;
  end;
  TSgiImage = class(TFxVclImage)
  public
    class function FormatExt: string; override;
  end;
  TRasImage = class(TFxVclImage)
  public
    class function FormatExt: string; override;
  end;
  TXpmImage = class(TFxVclImage)
  public
    class function FormatExt: string; override;
  end;
  TXbmImage = class(TFxVclImage)
  public
    class function FormatExt: string; override;
  end;
  TWbmpImage = class(TFxVclImage)
  public
    class function FormatExt: string; override;
  end;
  TFarbfeldImage = class(TFxVclImage)
  public
    class function FormatExt: string; override;
  end;
  TFxSvgImage = class(TFxVclImage)
  public
    class function FormatExt: string; override;
  end;
  THeifAv1Image = class(TFxVclImage)
  public
    class function FormatExt: string; override;
  end;

var
  (* defaults for new TFxVclImage objects *)
  FxVclSaveOptions: TFxSaveOptions;
  FxVclLoadOptions: TFxLoadOptions;

(* registers AClass with TPicture for every extension of Exts ('.png;.tif') *)
procedure FxRegisterVclFormat(const Exts, Description: string; AClass: TGraphicClass);

implementation

uses
  System.Math;

{ TFxVclImage }

constructor TFxVclImage.Create;
begin
  inherited Create;
  SaveOptions := FxVclSaveOptions;
  LoadOptions := FxVclLoadOptions;
  FSourceBits := 8;
end;

class function TFxVclImage.FormatExt: string;
begin
  Result := '.png';
end;

class function TFxVclImage.CanLoadFromStream(Stream: TStream): Boolean;
var
  E: string;
  Info: TFxFormatInfo;
begin
  E := FxDetectFormat(Stream);
  Result := (E <> '') and FxFindFormat(E, Info) and FxFindFormat(FormatExt, Info) and
    (Pos(E + ';', Info.Extensions + ';') > 0);
end;

procedure TFxVclImage.FromFxImage(Img: TFxImage);
var
  Y: Integer;
  Tmp: TFxImage;
  Alpha: Boolean;
begin
  Tmp := Img.Clone;
  try
    Tmp.ConvertToBits(8);
    Alpha := Tmp.HasAlpha;
    AlphaFormat := afIgnored;
    PixelFormat := pf32bit;
    SetSize(Tmp.Width, Tmp.Height);
    for Y := 0 to Tmp.Height - 1 do
      Move(Tmp.Scanline8(Y)^, ScanLine[Y]^, Tmp.Width * SizeOf(TFxPixel8));
    (* afDefined: the VCL premultiplies the pixels and draws with alpha *)
    if Alpha then AlphaFormat := afDefined;
    FIcc := Copy(Img.IccProfile, 0, Length(Img.IccProfile));
  finally
    Tmp.Free;
  end;
  Changed(Self);
end;

function TFxVclImage.ToFxImage: TFxImage;
var
  B: TBitmap;
  X, Y: Integer;
  P: PFxPixel8Array;
begin
  Result := TFxImage.Create;
  try
    if (PixelFormat = pf32bit) and (AlphaFormat <> afIgnored) then
    begin
      (* afDefined / afPremultiplied: the bits are premultiplied *)
      Result.SetSize(Width, Height, 8);
      for Y := 0 to Height - 1 do
      begin
        P := Result.Scanline8(Y);
        Move(ScanLine[Y]^, P^, Width * SizeOf(TFxPixel8));
        for X := 0 to Width - 1 do
          if (P^[X].A <> 0) and (P^[X].A <> 255) then
          begin
            P^[X].B := Min(255, (P^[X].B * 255 + P^[X].A div 2) div P^[X].A);
            P^[X].G := Min(255, (P^[X].G * 255 + P^[X].A div 2) div P^[X].A);
            P^[X].R := Min(255, (P^[X].R * 255 + P^[X].A div 2) div P^[X].A);
          end;
      end;
    end
    else
    begin
      B := TBitmap.Create;
      try
        B.Assign(Self);
        B.AlphaFormat := afIgnored;
        B.PixelFormat := pf32bit;
        Result.SetSize(B.Width, B.Height, 8);
        for Y := 0 to B.Height - 1 do
        begin
          P := Result.Scanline8(Y);
          Move(B.ScanLine[Y]^, P^, B.Width * SizeOf(TFxPixel8));
          for X := 0 to B.Width - 1 do P^[X].A := 255;
        end;
      finally
        B.Free;
      end;
    end;
    Result.IccProfile := Copy(FIcc, 0, Length(FIcc));
  except
    Result.Free;
    raise;
  end;
end;

procedure TFxVclImage.LoadFromStream(Stream: TStream);
var
  Img: TFxImage;
  O: TFxLoadOptions;
begin
  O := LoadOptions;
  (* the data decides; the class's format only for data without a signature *)
  if (O.Format = '') and (FxDetectFormat(Stream) = '') then O.Format := FormatExt;
  try
    Img := FxLoadImage(Stream, O);
  except
    on E: EFxImage do raise EInvalidGraphic.Create(E.Message);
  end;
  try
    FSourceBits := Img.BitsPerChannel;
    FromFxImage(Img);
  finally
    Img.Free;
  end;
end;

procedure TFxVclImage.SaveToStream(Stream: TStream);
var
  Img: TFxImage;
begin
  Img := ToFxImage;
  try
    try
      FxSaveImage(Img, Stream, FormatExt, SaveOptions);
    except
      on E: EFxImage do raise EInvalidGraphic.Create(E.Message);
    end;
  finally
    Img.Free;
  end;
end;

procedure TFxVclImage.Assign(Source: TPersistent);
begin
  inherited Assign(Source);
  if Source is TFxVclImage then
  begin
    FIcc := Copy(TFxVclImage(Source).FIcc, 0, Length(TFxVclImage(Source).FIcc));
    FSourceBits := TFxVclImage(Source).FSourceBits;
  end;
end;

class function TAvifImage.FormatExt: string; begin Result := '.avif'; end;
class function TWebPImage.FormatExt: string; begin Result := '.webp'; end;
class function TPsdImage.FormatExt: string; begin Result := '.psd'; end;
class function TPsbImage.FormatExt: string; begin Result := '.psb'; end;
class function TQoiImage.FormatExt: string; begin Result := '.qoi'; end;
class function TTgaImage.FormatExt: string; begin Result := '.tga'; end;
class function TDdsImage.FormatExt: string; begin Result := '.dds'; end;
class function TPcxImage.FormatExt: string; begin Result := '.pcx'; end;
class function TPnmImage.FormatExt: string; begin Result := '.ppm'; end;
class function TSgiImage.FormatExt: string; begin Result := '.sgi'; end;
class function TRasImage.FormatExt: string; begin Result := '.ras'; end;
class function TXpmImage.FormatExt: string; begin Result := '.xpm'; end;
class function TXbmImage.FormatExt: string; begin Result := '.xbm'; end;
class function TWbmpImage.FormatExt: string; begin Result := '.wbmp'; end;
class function TFarbfeldImage.FormatExt: string; begin Result := '.ff'; end;
class function TFxSvgImage.FormatExt: string; begin Result := '.svg'; end;
class function THeifAv1Image.FormatExt: string; begin Result := '.heif'; end;

{ registration }

procedure FxRegisterVclFormat(const Exts, Description: string; AClass: TGraphicClass);
var
  Rest, One: string;
  P: Integer;
begin
  Rest := Exts;
  while Rest <> '' do
  begin
    P := Pos(';', Rest);
    if P = 0 then P := Length(Rest) + 1;
    One := Trim(Copy(Rest, 1, P - 1));
    Delete(Rest, 1, P);
    if (One <> '') and (One[1] = '.') then Delete(One, 1, 1);
    if One <> '' then TPicture.RegisterFileFormat(One, Description, AClass);
  end;
end;

const
  (* THeifAv1Image is not registered by default: Windows' own HEIF codec
     (TWICImage) also opens HEVC-coded photos *)
  NClasses = 16;
  GClasses: array[0..NClasses - 1] of TFxVclImageClass = (TAvifImage, TWebPImage, TPsdImage,
    TPsbImage, TQoiImage, TTgaImage, TDdsImage, TPcxImage, TPnmImage, TSgiImage, TRasImage,
    TXpmImage, TXbmImage, TWbmpImage, TFarbfeldImage, TFxSvgImage);

procedure RegisterAll;
var
  I: Integer;
  Info: TFxFormatInfo;
begin
  for I := 0 to NClasses - 1 do
    if FxFindFormat(GClasses[I].FormatExt, Info) then
      FxRegisterVclFormat(Info.Extensions, Info.Description, GClasses[I]);
end;

procedure UnregisterAll;
var
  I: Integer;
begin
  for I := 0 to NClasses - 1 do
    TPicture.UnregisterGraphicClass(GClasses[I]);
end;

initialization
  FxVclSaveOptions := FxDefaultSaveOptions;
  FxVclLoadOptions := FxDefaultLoadOptions;
  RegisterAll;

finalization
  UnregisterAll;

end.
