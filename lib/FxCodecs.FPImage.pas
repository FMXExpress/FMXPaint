unit FxCodecs.FPImage;

(*
  FxCodecs for Free Pascal's FCL-image (FPImage) and so for Lazarus.

  Adding this unit to a uses clause registers readers and writers with
  FPImage's ImageHandlers for the formats FCL-image does not have itself:
  AVIF, WebP, PSB, QOI, DDS, SGI, Sun Raster, Farbfeld and HEIF (AV1).
  Any TFPCustomImage (TFPMemoryImage, Lazarus' TLazIntfImage) can then
  LoadFromFile('x.avif') / SaveToFile('x.webp').

  TFxFPReader reads every format FxCodecs knows (it detects it from the
  data); the TFxXxxFPWriter classes write one format each, with the
  options in their Options field. Call FxRegisterFPImageFormat to register
  other formats (for example to replace FCL-image's own PSD reader).

  FPC only. Licence: MIT.
*)

{$MODE DELPHI}{$H+}

interface

uses
  SysUtils, Classes, FPImage, FxCodecs;

type
  { TFxFPReader }

  TFxFPReader = class(TFPCustomImageReader)
  protected
    procedure InternalRead(Stream: TStream; Img: TFPCustomImage); override;
    function InternalCheck(Stream: TStream): Boolean; override;
  public
    LoadOptions: TFxLoadOptions;
    constructor Create; override;
  end;

  { TFxFPWriter: writes FormatExt }

  TFxFPWriter = class(TFPCustomImageWriter)
  protected
    procedure InternalWrite(Stream: TStream; Img: TFPCustomImage); override;
  public
    Options: TFxSaveOptions;
    constructor Create; override;
    class function FormatExt: string; virtual;
  end;
  TFxFPWriterClass = class of TFxFPWriter;

  TFxAvifFPWriter = class(TFxFPWriter)
  public
    class function FormatExt: string; override;
  end;
  TFxWebPFPWriter = class(TFxFPWriter)
  public
    class function FormatExt: string; override;
  end;
  TFxPsdFPWriter = class(TFxFPWriter)
  public
    class function FormatExt: string; override;
  end;
  TFxPsbFPWriter = class(TFxFPWriter)
  public
    class function FormatExt: string; override;
  end;
  TFxQoiFPWriter = class(TFxFPWriter)
  public
    class function FormatExt: string; override;
  end;
  TFxDdsFPWriter = class(TFxFPWriter)
  public
    class function FormatExt: string; override;
  end;
  TFxSgiFPWriter = class(TFxFPWriter)
  public
    class function FormatExt: string; override;
  end;
  TFxRasFPWriter = class(TFxFPWriter)
  public
    class function FormatExt: string; override;
  end;
  TFxFarbfeldFPWriter = class(TFxFPWriter)
  public
    class function FormatExt: string; override;
  end;

(* TFxImage <-> FPImage (16 bits per channel there) *)
procedure FxImageToFP(Src: TFxImage; Dest: TFPCustomImage);
function FxImageFromFP(Src: TFPCustomImage): TFxImage;

(* registers a reader (TFxFPReader) and, when Writer is not nil, a writer
   under TypeName for the extensions Exts ('avif' or 'tif;tiff') *)
procedure FxRegisterFPImageFormat(const TypeName, Exts: string; Writer: TFxFPWriterClass);

implementation

{ TFxFPReader }

constructor TFxFPReader.Create;
begin
  inherited Create;
  LoadOptions := FxDefaultLoadOptions;
end;

function TFxFPReader.InternalCheck(Stream: TStream): Boolean;
begin
  Result := FxCanLoad(FxDetectFormat(Stream));
end;

procedure TFxFPReader.InternalRead(Stream: TStream; Img: TFPCustomImage);
var
  Fx: TFxImage;
begin
  Fx := FxLoadImage(Stream, LoadOptions);
  try
    FxImageToFP(Fx, Img);
  finally
    Fx.Free;
  end;
end;

{ TFxFPWriter }

constructor TFxFPWriter.Create;
begin
  inherited Create;
  Options := FxDefaultSaveOptions;
end;

class function TFxFPWriter.FormatExt: string;
begin
  Result := '.png';
end;

procedure TFxFPWriter.InternalWrite(Stream: TStream; Img: TFPCustomImage);
var
  Fx: TFxImage;
begin
  Fx := FxImageFromFP(Img);
  try
    FxSaveImage(Fx, Stream, FormatExt, Options);
  finally
    Fx.Free;
  end;
end;

class function TFxAvifFPWriter.FormatExt: string; begin Result := '.avif'; end;
class function TFxWebPFPWriter.FormatExt: string; begin Result := '.webp'; end;
class function TFxPsdFPWriter.FormatExt: string; begin Result := '.psd'; end;
class function TFxPsbFPWriter.FormatExt: string; begin Result := '.psb'; end;
class function TFxQoiFPWriter.FormatExt: string; begin Result := '.qoi'; end;
class function TFxDdsFPWriter.FormatExt: string; begin Result := '.dds'; end;
class function TFxSgiFPWriter.FormatExt: string; begin Result := '.sgi'; end;
class function TFxRasFPWriter.FormatExt: string; begin Result := '.ras'; end;
class function TFxFarbfeldFPWriter.FormatExt: string; begin Result := '.ff'; end;

{ conversions }

procedure FxImageToFP(Src: TFxImage; Dest: TFPCustomImage);
var
  X, Y: Integer;
  C: TFPColor;
  P16: TFxPixel16;
begin
  Dest.SetSize(Src.Width, Src.Height);
  for Y := 0 to Src.Height - 1 do
    for X := 0 to Src.Width - 1 do
    begin
      P16 := Src.GetPixel16(X, Y);
      C.Red := P16.R;
      C.Green := P16.G;
      C.Blue := P16.B;
      C.Alpha := P16.A;
      Dest.Colors[X, Y] := C;
    end;
end;

function FxImageFromFP(Src: TFPCustomImage): TFxImage;
var
  X, Y: Integer;
  C: TFPColor;
  P: TFxPixel16;
  Deep: Boolean;
begin
  (* 16 bits only when some channel uses them (FPImage widens 8-bit data
     by v * 257) *)
  Deep := False;
  for Y := 0 to Src.Height - 1 do
  begin
    for X := 0 to Src.Width - 1 do
    begin
      C := Src.Colors[X, Y];
      if (C.Red mod 257 <> 0) or (C.Green mod 257 <> 0) or (C.Blue mod 257 <> 0) or
        (C.Alpha mod 257 <> 0) then
      begin
        Deep := True;
        Break;
      end;
    end;
    if Deep then Break;
  end;
  if Deep then Result := TFxImage.Create(Src.Width, Src.Height, 16)
  else Result := TFxImage.Create(Src.Width, Src.Height, 8);
  for Y := 0 to Src.Height - 1 do
    for X := 0 to Src.Width - 1 do
    begin
      C := Src.Colors[X, Y];
      P.R := C.Red;
      P.G := C.Green;
      P.B := C.Blue;
      P.A := C.Alpha;
      Result.SetPixel16(X, Y, P);
    end;
end;

procedure FxRegisterFPImageFormat(const TypeName, Exts: string; Writer: TFxFPWriterClass);
begin
  if ImageHandlers.ImageReader[TypeName] = nil then
    ImageHandlers.RegisterImageReader(TypeName, Exts, TFxFPReader);
  if (Writer <> nil) and (ImageHandlers.ImageWriter[TypeName] = nil) then
    ImageHandlers.RegisterImageWriter(TypeName, Exts, Writer);
end;

initialization
  FxRegisterFPImageFormat('AVIF image', 'avif', TFxAvifFPWriter);
  FxRegisterFPImageFormat('WebP image', 'webp', TFxWebPFPWriter);
  FxRegisterFPImageFormat('Photoshop large document', 'psb', TFxPsbFPWriter);
  FxRegisterFPImageFormat('QOI image', 'qoi', TFxQoiFPWriter);
  FxRegisterFPImageFormat('DirectDraw Surface', 'dds', TFxDdsFPWriter);
  FxRegisterFPImageFormat('SGI image', 'sgi;rgb;rgba;bw', TFxSgiFPWriter);
  FxRegisterFPImageFormat('Sun Raster', 'ras', TFxRasFPWriter);
  FxRegisterFPImageFormat('Farbfeld', 'ff', TFxFarbfeldFPWriter);
  FxRegisterFPImageFormat('HEIF image (AV1)', 'heif;heic', nil);
end.
