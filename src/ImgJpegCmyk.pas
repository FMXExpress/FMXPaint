unit ImgJpegCmyk;

(*
  FMXPaint - colour-managed loading of CMYK and YCCK JPEGs.

  The operating system's JPEG decoders (WIC through FMX on Windows) turn
  four-component JPEGs into RGB with a naive formula and ignore the
  embedded print profile. For those files the app calls JpegCmykDecode
  first: the JPEG is decoded by ImgJpegDec into raw CMYK (YCCK converted to
  CMYK, Adobe inversion kept), then converted by ImgCmyk through the
  embedded CMYK profile (APP2 ICC_PROFILE), or the built-in generic CMYK
  profile when there is none, into sRGB. Ordinary RGB and gray JPEGs return
  nil and stay with the OS decoder.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgIcc, ImgIccIO, ImgCmyk, ImgJpegDec;

function IsJpegExt(const Ext: string): Boolean;

(* nil when Data is not a four-component JPEG; raises EJpegDec when it is
   one but cannot be decoded. Note says what was done, for the status bar. *)
function JpegCmykDecode(const Data: TBytes; out Note: string): TRaster;

(* the same for a file; nil (without reading the whole file) when the
   extension is not a JPEG one *)
function JpegCmykLoadFile(const FileName: string; out Note: string): TRaster;

(* any JPEG to a raster, nil on failure (an image decoder hook, e.g. for
   PDF / SVG): four-component JPEGs as JpegCmykDecode, others through the
   Pascal decoder (bit-exact with libjpeg-turbo's defaults) *)
function JpegDecodeManaged(const Data: TBytes): TRaster;

(* PDF DCTDecode images with four components: the samples are taken as
   stored (PDF readers ignore the Adobe inversion and apply the image's
   /Decode array instead; DecodeInverted = /Decode [1 0 1 0 1 0 1 0]) and
   converted as ink amounts through the JPEG's embedded CMYK profile or the
   generic one. nil when Data is not a four-component JPEG or on failure. *)
function JpegDecodePdfCmyk(const Data: TBytes; DecodeInverted: Boolean): TRaster;

implementation

function IsJpegExt(const Ext: string): Boolean;
var
  E: string;
begin
  E := LowerCase(Ext);
  Result := (E = '.jpg') or (E = '.jpeg') or (E = '.jpe') or (E = '.jfif') or (E = '.jif');
end;

function JpegCmykDecode(const Data: TBytes; out Note: string): TRaster;
var
  Info: TJpegInfo;
  S, Icc: TBytes;
  Kind: string;
begin
  Result := nil;
  Note := '';
  if not JpegReadInfo(Data, Info) or (Info.Components <> 4) then Exit;
  JpegDecode(Data, Info, S);
  if Info.Color = jcYCCK then Kind := 'YCCK' else Kind := 'CMYK';
  Icc := nil;
  if not IccExtractJpeg(Data, Icc) or not CmykProfileUsable(Icc) then
  begin
    Icc := nil;
    Note := Format('%s JPEG converted to sRGB through %s', [Kind, CmykDefaultProfileName]);
  end
  else
  begin
    Note := IccDescription(Icc);
    if Note = '' then Note := 'its embedded profile';
    Note := Format('%s JPEG converted to sRGB through %s', [Kind, Note]);
  end;
  Result := CmykToRaster(S, Info.Width, Info.Height, Icc, Info.Inverted);
  if Result = nil then raise EJpegDec.Create('JPEG: the CMYK colours could not be converted');
end;

function JpegDecodeManaged(const Data: TBytes): TRaster;
var
  Note: string;
begin
  Result := nil;
  try
    Result := JpegCmykDecode(Data, Note);
    if Result = nil then Result := JpegDecodeRaster(Data);
  except
    FreeAndNil(Result);
  end;
end;

function JpegDecodePdfCmyk(const Data: TBytes; DecodeInverted: Boolean): TRaster;
var
  Info: TJpegInfo;
  S, Icc: TBytes;
begin
  Result := nil;
  try
    if not JpegReadInfo(Data, Info) or (Info.Components <> 4) then Exit;
    JpegDecode(Data, Info, S);
    if not IccExtractJpeg(Data, Icc) or not CmykProfileUsable(Icc) then Icc := nil;
    (* Inverted for CmykToBGRA means 255 = no ink *)
    Result := CmykToRaster(S, Info.Width, Info.Height, Icc, DecodeInverted);
  except
    FreeAndNil(Result);
  end;
end;

function ReadFileBytes(const FileName: string): TBytes;
var
  FS: TFileStream;
begin
  Result := nil;
  FS := TFileStream.Create(FileName, fmOpenRead or fmShareDenyWrite);
  try
    if (FS.Size > 0) and (FS.Size < MaxInt) then
    begin
      SetLength(Result, FS.Size);
      FS.ReadBuffer(Result[0], FS.Size);
    end;
  finally
    FS.Free;
  end;
end;

function JpegCmykLoadFile(const FileName: string; out Note: string): TRaster;
begin
  Note := '';
  Result := nil;
  if not IsJpegExt(ExtractFileExt(FileName)) then Exit;
  Result := JpegCmykDecode(ReadFileBytes(FileName), Note);
end;

end.
