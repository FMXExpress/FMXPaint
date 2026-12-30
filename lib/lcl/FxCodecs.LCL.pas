unit FxCodecs.LCL;

(*
  FxCodecs for the Lazarus LCL: TGraphic classes registered with TPicture,
  so TImage.Picture.LoadFromFile('x.avif') and the picture dialogs know
  FMXPaint's formats. The classes are TFPImageBitmap descendants using the
  FPImage reader / writers of FxCodecs.FPImage.

  Registered: AVIF, WebP, PSD, PSB, TGA, PCX, QOI, DDS, SGI, Sun Raster,
  XBM, WBMP and Farbfeld (the formats the LCL has no class for).
  Licence: MIT.
*)

{$MODE DELPHI}{$H+}

interface

uses
  SysUtils, Classes, Graphics, GraphType, IntfGraphics, FPImage, FxCodecs, FxCodecs.FPImage;

type
  (* the FPImage reader, telling the LCL which pixel layout it delivers
     (32-bit BGRA with alpha) *)
  TFxLazReader = class(TFxFPReader, ILazImageReader)
  private
    FUpdateDescription: Boolean;
  protected
    procedure InternalRead(Stream: TStream; Img: TFPCustomImage); override;
    function InternalCheck(Stream: TStream): Boolean; override;
  public
    function GetUpdateDescription: Boolean;
    procedure SetUpdateDescription(AValue: Boolean);
    function QueryInterface(constref IID: TGuid; out Obj): LongInt; {$IFDEF WINDOWS}stdcall{$ELSE}cdecl{$ENDIF};
    function _AddRef: LongInt; {$IFDEF WINDOWS}stdcall{$ELSE}cdecl{$ENDIF};
    function _Release: LongInt; {$IFDEF WINDOWS}stdcall{$ELSE}cdecl{$ENDIF};
    property UpdateDescription: Boolean read GetUpdateDescription write SetUpdateDescription;
  end;

  (* TGA and WBMP data have no signature *)
  TFxLazTgaReader = class(TFxLazReader)
  public
    constructor Create; override;
  end;
  TFxLazWbmpReader = class(TFxLazReader)
  public
    constructor Create; override;
  end;

  TFxTgaFPWriter = class(TFxFPWriter)
  public
    class function FormatExt: string; override;
  end;
  TFxPcxFPWriter = class(TFxFPWriter)
  public
    class function FormatExt: string; override;
  end;
  TFxXbmFPWriter = class(TFxFPWriter)
  public
    class function FormatExt: string; override;
  end;
  TFxWbmpFPWriter = class(TFxFPWriter)
  public
    class function FormatExt: string; override;
  end;

  TFxLclImage = class(TFPImageBitmap)
  protected
    class function GetReaderClass: TFPCustomImageReaderClass; override;
    class function GetWriterClass: TFPCustomImageWriterClass; override;
  public
    class function GetFileExtensions: string; override;
  end;

  TAvifImage = class(TFxLclImage)
  protected
    class function GetWriterClass: TFPCustomImageWriterClass; override;
  public
    class function GetFileExtensions: string; override;
  end;

  TWebPImage = class(TFxLclImage)
  protected
    class function GetWriterClass: TFPCustomImageWriterClass; override;
  public
    class function GetFileExtensions: string; override;
  end;

  TPsbImage = class(TFxLclImage)
  protected
    class function GetWriterClass: TFPCustomImageWriterClass; override;
  public
    class function GetFileExtensions: string; override;
  end;

  TQoiImage = class(TFxLclImage)
  protected
    class function GetWriterClass: TFPCustomImageWriterClass; override;
  public
    class function GetFileExtensions: string; override;
  end;

  TDdsImage = class(TFxLclImage)
  protected
    class function GetWriterClass: TFPCustomImageWriterClass; override;
  public
    class function GetFileExtensions: string; override;
  end;

  TSgiImage = class(TFxLclImage)
  protected
    class function GetWriterClass: TFPCustomImageWriterClass; override;
  public
    class function GetFileExtensions: string; override;
  end;

  TRasImage = class(TFxLclImage)
  protected
    class function GetWriterClass: TFPCustomImageWriterClass; override;
  public
    class function GetFileExtensions: string; override;
  end;

  TFarbfeldImage = class(TFxLclImage)
  protected
    class function GetWriterClass: TFPCustomImageWriterClass; override;
  public
    class function GetFileExtensions: string; override;
  end;

  TPsdImage = class(TFxLclImage)
  protected
    class function GetWriterClass: TFPCustomImageWriterClass; override;
  public
    class function GetFileExtensions: string; override;
  end;
  TTgaImage = class(TFxLclImage)
  protected
    class function GetReaderClass: TFPCustomImageReaderClass; override;
    class function GetWriterClass: TFPCustomImageWriterClass; override;
  public
    class function GetFileExtensions: string; override;
  end;
  TPcxImage = class(TFxLclImage)
  protected
    class function GetWriterClass: TFPCustomImageWriterClass; override;
  public
    class function GetFileExtensions: string; override;
  end;
  TXbmImage = class(TFxLclImage)
  protected
    class function GetWriterClass: TFPCustomImageWriterClass; override;
  public
    class function GetFileExtensions: string; override;
  end;
  TWbmpImage = class(TFxLclImage)
  protected
    class function GetReaderClass: TFPCustomImageReaderClass; override;
    class function GetWriterClass: TFPCustomImageWriterClass; override;
  public
    class function GetFileExtensions: string; override;
  end;

implementation

{ TFxLazReader }

function TFxLazReader.GetUpdateDescription: Boolean;
begin
  Result := FUpdateDescription;
end;

procedure TFxLazReader.SetUpdateDescription(AValue: Boolean);
begin
  FUpdateDescription := AValue;
end;

function TFxLazReader.QueryInterface(constref IID: TGuid; out Obj): LongInt;
begin
  if GetInterface(IID, Obj) then Result := S_OK else Result := E_NOINTERFACE;
end;

function TFxLazReader._AddRef: LongInt;
begin
  Result := -1;
end;

function TFxLazReader._Release: LongInt;
begin
  Result := -1;
end;

function TFxLazReader.InternalCheck(Stream: TStream): Boolean;
begin
  (* a reader for one format without a signature (TGA, WBMP) takes the data *)
  Result := (LoadOptions.Format <> '') or inherited InternalCheck(Stream);
end;

procedure TFxLazReader.InternalRead(Stream: TStream; Img: TFPCustomImage);
var
  Fx: TFxImage;
  Desc: TRawImageDescription;
begin
  Fx := FxLoadImage(Stream, LoadOptions);
  try
    if FUpdateDescription and (Img is TLazIntfImage) then
    begin
      Desc.Init_BPP32_B8G8R8A8_BIO_TTB(Fx.Width, Fx.Height);
      TLazIntfImage(Img).DataDescription := Desc;
    end;
    FxImageToFP(Fx, Img);
  finally
    Fx.Free;
  end;
end;

constructor TFxLazTgaReader.Create;
begin
  inherited Create;
  LoadOptions.Format := '.tga';
end;

constructor TFxLazWbmpReader.Create;
begin
  inherited Create;
  LoadOptions.Format := '.wbmp';
end;

class function TFxTgaFPWriter.FormatExt: string; begin Result := '.tga'; end;
class function TFxPcxFPWriter.FormatExt: string; begin Result := '.pcx'; end;
class function TFxXbmFPWriter.FormatExt: string; begin Result := '.xbm'; end;
class function TFxWbmpFPWriter.FormatExt: string; begin Result := '.wbmp'; end;

{ TFxLclImage }

class function TFxLclImage.GetReaderClass: TFPCustomImageReaderClass;
begin
  Result := TFxLazReader;
end;

class function TFxLclImage.GetWriterClass: TFPCustomImageWriterClass;
begin
  Result := TFxFPWriter;
end;

class function TFxLclImage.GetFileExtensions: string;
begin
  Result := 'png';
end;

class function TAvifImage.GetWriterClass: TFPCustomImageWriterClass; begin Result := TFxAvifFPWriter; end;
class function TAvifImage.GetFileExtensions: string; begin Result := 'avif'; end;
class function TWebPImage.GetWriterClass: TFPCustomImageWriterClass; begin Result := TFxWebPFPWriter; end;
class function TWebPImage.GetFileExtensions: string; begin Result := 'webp'; end;
class function TPsbImage.GetWriterClass: TFPCustomImageWriterClass; begin Result := TFxPsbFPWriter; end;
class function TPsbImage.GetFileExtensions: string; begin Result := 'psb'; end;
class function TQoiImage.GetWriterClass: TFPCustomImageWriterClass; begin Result := TFxQoiFPWriter; end;
class function TQoiImage.GetFileExtensions: string; begin Result := 'qoi'; end;
class function TDdsImage.GetWriterClass: TFPCustomImageWriterClass; begin Result := TFxDdsFPWriter; end;
class function TDdsImage.GetFileExtensions: string; begin Result := 'dds'; end;
class function TSgiImage.GetWriterClass: TFPCustomImageWriterClass; begin Result := TFxSgiFPWriter; end;
class function TSgiImage.GetFileExtensions: string; begin Result := 'sgi;rgb;rgba;bw'; end;
class function TRasImage.GetWriterClass: TFPCustomImageWriterClass; begin Result := TFxRasFPWriter; end;
class function TRasImage.GetFileExtensions: string; begin Result := 'ras'; end;
class function TFarbfeldImage.GetWriterClass: TFPCustomImageWriterClass; begin Result := TFxFarbfeldFPWriter; end;
class function TFarbfeldImage.GetFileExtensions: string; begin Result := 'ff'; end;
class function TPsdImage.GetWriterClass: TFPCustomImageWriterClass; begin Result := TFxPsdFPWriter; end;
class function TPsdImage.GetFileExtensions: string; begin Result := 'psd'; end;
class function TTgaImage.GetReaderClass: TFPCustomImageReaderClass; begin Result := TFxLazTgaReader; end;
class function TTgaImage.GetWriterClass: TFPCustomImageWriterClass; begin Result := TFxTgaFPWriter; end;
class function TTgaImage.GetFileExtensions: string; begin Result := 'tga'; end;
class function TPcxImage.GetWriterClass: TFPCustomImageWriterClass; begin Result := TFxPcxFPWriter; end;
class function TPcxImage.GetFileExtensions: string; begin Result := 'pcx'; end;
class function TXbmImage.GetWriterClass: TFPCustomImageWriterClass; begin Result := TFxXbmFPWriter; end;
class function TXbmImage.GetFileExtensions: string; begin Result := 'xbm'; end;
class function TWbmpImage.GetReaderClass: TFPCustomImageReaderClass; begin Result := TFxLazWbmpReader; end;
class function TWbmpImage.GetWriterClass: TFPCustomImageWriterClass; begin Result := TFxWbmpFPWriter; end;
class function TWbmpImage.GetFileExtensions: string; begin Result := 'wbmp'; end;

initialization
  TPicture.RegisterFileFormat('avif', 'AVIF image', TAvifImage);
  TPicture.RegisterFileFormat('webp', 'WebP image', TWebPImage);
  TPicture.RegisterFileFormat('psd', 'Photoshop document', TPsdImage);
  TPicture.RegisterFileFormat('psb', 'Photoshop large document', TPsbImage);
  TPicture.RegisterFileFormat('tga', 'Truevision Targa', TTgaImage);
  TPicture.RegisterFileFormat('pcx', 'ZSoft Paintbrush', TPcxImage);
  TPicture.RegisterFileFormat('xbm', 'X BitMap', TXbmImage);
  TPicture.RegisterFileFormat('wbmp', 'Wireless bitmap', TWbmpImage);
  TPicture.RegisterFileFormat('qoi', 'QOI image', TQoiImage);
  TPicture.RegisterFileFormat('dds', 'DirectDraw Surface', TDdsImage);
  TPicture.RegisterFileFormat('sgi;rgb;rgba;bw', 'SGI image', TSgiImage);
  TPicture.RegisterFileFormat('ras', 'Sun Raster', TRasImage);
  TPicture.RegisterFileFormat('ff', 'Farbfeld', TFarbfeldImage);

finalization
  TPicture.UnregisterGraphicClass(TAvifImage);
  TPicture.UnregisterGraphicClass(TWebPImage);
  TPicture.UnregisterGraphicClass(TPsdImage);
  TPicture.UnregisterGraphicClass(TPsbImage);
  TPicture.UnregisterGraphicClass(TTgaImage);
  TPicture.UnregisterGraphicClass(TPcxImage);
  TPicture.UnregisterGraphicClass(TXbmImage);
  TPicture.UnregisterGraphicClass(TWbmpImage);
  TPicture.UnregisterGraphicClass(TQoiImage);
  TPicture.UnregisterGraphicClass(TDdsImage);
  TPicture.UnregisterGraphicClass(TSgiImage);
  TPicture.UnregisterGraphicClass(TRasImage);
  TPicture.UnregisterGraphicClass(TFarbfeldImage);
end.
