unit ImgPdf;

(*
  FMXPaint - PDF export and import (pure Pascal).

  Export (PDF 1.4, written from ISO 32000-1):
  - every page shows one raster image: the flattened document, one page per
    object, or one page per animation frame (ImgAnim frame model);
  - image data FlateDecode (lossless, ImgZlib) or DCTDecode (ImgJpegEnc);
    an all-grey image is written as DeviceGray;
  - transparency becomes a /SMask soft mask (always Flate);
  - an ICC profile (Opts.IccProfile, or the PdfIccProfileHook) is embedded
    as an /ICCBased colour space, otherwise DeviceRGB / DeviceGray;
  - paper: the image size at the document DPI, or A3/A4/A5/Letter/Legal/
    custom, portrait/landscape/auto, image fitted or centred, margins;
  - classic xref table, trailer with /ID.

  Import (ImgPdfParser does the object level):
  - page list with page sizes and an analysis of the content stream:
    placed images (XObjects, inline images, inside form XObjects), visible
    text and vector painting;
  - image XObjects are decoded at native resolution: Flate/LZW/RLE/ASCII
    filters with predictors, DeviceGray/RGB/CMYK, CalGray/CalRGB, Lab,
    ICCBased (by component count), Indexed, Separation (as a tint),
    1..16 bits per component, /Decode arrays, /ImageMask stencils,
    /SMask soft masks, /Mask stencil and colour-key masks. DCTDecode goes
    through the PdfJpegDecoder callback the app installs; pdf15:
    CCITTFaxDecode (ImgPdfCcitt: T.4 1-D / 2-D, T.6, every DecodeParms
    entry) and JBIG2Decode (ImgPdfJbig2: generic, refinement, text,
    pattern / halftone regions, JBIG2Globals) are decoded; pdf17:
    JPXDecode (ImgPdfJpx; /SMaskInData, no /ColorSpace; pdf18: the
    opacity channel of a cdef box, premultiplied colour divided), the
    PdfJpxDecoder callback only for data it cannot decode;
  - a page is put back together from its images at the native resolution
    of its largest image (scans come out pixel for pixel), or each image
    becomes an object at its position;
  - pdf14: pages with text or drawings are rendered whole by ImgPdfRender
    (pure Pascal: paths, text with embedded and substituted fonts,
    images, shadings, patterns, transparency, annotations), or by the
    system's renderer the app installs as PdfPageRenderer
    (Windows.Data.Pdf on Windows), chosen by TPdfImportOptions.Engine;
    the page's text can also become editable text layers (ImgPdfText).

  Compiles with Free Pascal ({$MODE DELPHI}) and Delphi 11+.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}

interface

uses
  SysUtils, Classes, Math, Contnrs, ImgCore, ImgGif, ImgZlib, ImgPdfParser,
  ImgJpegEnc, ImgAnim, ImgPdfFunc, ImgPdfCcitt, ImgPdfJbig2, ImgPdfJpx;   (* pdf17: ImgPdfJpx *)

type
  TPdfCompression = (pcFlate, pcJpeg);
  TPdfPaper = (ppImageSize, ppA4, ppLetter, ppLegal, ppA3, ppA5, ppCustom);
  TPdfOrientation = (poAuto, poPortrait, poLandscape);
  TPdfPlacement = (plFit, plCentre);
  TPdfPageSource = (psFlattened, psObjects, psFrames);

  TPdfExportOptions = record
    Compression: TPdfCompression;
    JpegQuality: Integer;       (* 1..100 *)
    Paper: TPdfPaper;
    CustomWmm, CustomHmm: Double;
    Orientation: TPdfOrientation;
    Placement: TPdfPlacement;   (* ignored for ppImageSize *)
    MarginMM: Double;
    Pages: TPdfPageSource;
    Title, Author: string;
    IccProfile: TBytes;         (* RGB (or grey) ICC profile to embed; empty = none *)
  end;

  TPdfIccHook = function(Doc: TImgDocument): TBytes;
  TPdfImageDecoder = function(const Data: TBytes): TRaster;
  (* renders page PageIndex (0-based) of the PDF in Data at DPI; nil = cannot *)
  TPdfPageRenderer = function(const Data: TBytes; PageIndex: Integer; DPI: Double): TRaster;

  TPdfMatrix = record
    A, B, C, D, E, F: Double;
  end;

  (* ---- pdf14: colour spaces, shared with the page renderer ---- *)
  TCsKind = (ckGray, ckRGB, ckCMYK, ckLab, ckIndexed, ckTint, ckUnknown);

  TColorSpace = record
    Kind: TCsKind;
    N: Integer;           (* components per sample in the image data *)
    BaseKind: TCsKind;    (* Indexed: base space *)
    BaseN: Integer;
    HiVal: Integer;
    Lookup: TBytes;
    WP: array[0..2] of Double;
    LabRange: array[0..3] of Double;
    (* pdf14: Separation / DeviceN: the tint transform (an IPdfFunctionRef
       of ImgPdfFunc, nil = show the tint as darkness), its alternate
       space; NoInk: a Separation of the colourant /None (paints nothing) *)
    Tint: IInterface;
    AltKind: TCsKind;
    AltN: Integer;
    NoInk: Boolean;
    (* pdf15: Separation / DeviceN colourant names, '|'-separated (for
       overprint) *)
    Colorants: string;
  end;
  (* ---- end pdf14 ---- *)

  TPdfPlacedImage = record
    Obj: TPdfObj;         (* image stream (cache- or file-owned) *)
    Res: TPdfObj;         (* resources in effect, for named colour spaces *)
    CTM: TPdfMatrix;      (* unit square -> page user space *)
    Fill: TPixel;         (* fill colour, for stencil masks *)
  end;
  TPdfPlacedArray = array of TPdfPlacedImage;

  TPdfPageInfo = record
    WidthPt, HeightPt: Double;  (* displayed size (crop box, after /Rotate) *)
    Rotate: Integer;            (* 0, 90, 180, 270 *)
    ImageCount: Integer;
    HasText: Boolean;           (* visible text (OCR layers with Tr 3 do not count) *)
    HasVector: Boolean;         (* filled or stroked paths *)
    ImageCoverage: Double;      (* 0..1 of the page covered by image bounding boxes *)
    IsImagePage: Boolean;       (* essentially a scan: images only *)
    NativeDPI: Double;          (* resolution of the largest image, 0 = none *)
    Unsupported: string;        (* e.g. 'CCITT fax' when images had to be skipped *)
  end;

  TPdfPageRec = record
    Dict: TPdfObj;
    Resources: TPdfObj;
    Box: array[0..3] of Double; (* crop box, normalised *)
    Rotate: Integer;
    Analysed: Boolean;
    Info: TPdfPageInfo;
    Images: TPdfPlacedArray;
  end;
  TPdfPageRecArray = array of TPdfPageRec;

  TPdfReader = class
  private
    FFile: TPdfFile;
    FPages: TPdfPageRecArray;
    FData: TBytes;
    procedure CollectPages;
    procedure Analyse(Index: Integer);
    function PageToDevice(Index: Integer; DPI: Double; out W, H: Integer): TPdfMatrix;
  public
    constructor Create(const AData: TBytes);
    destructor Destroy; override;
    function PageCount: Integer;
    function PageInfo(Index: Integer): TPdfPageInfo;
    (* the page rebuilt from its images; DPI <= 0 = native; Background is
       drawn first (white paper by default) *)
    function RenderPageImages(Index: Integer; DPI: Double; const Background: TPixel): TRaster;
    (* every image of the page as an object positioned on a page-size
       document at DPI (<= 0 = native); nil when the page has no images *)
    function PageImagesDocument(Index: Integer; DPI: Double): TImgDocument;
    (* image number ImgIndex of the page at its own resolution *)
    function DecodePageImage(Index, ImgIndex: Integer): TRaster;
    function ImageDPI(Index: Integer): Double;
    (* ---- pdf14 ---- *)
    function PageDict(Index: Integer): TPdfObj;
    function PageResources(Index: Integer): TPdfObj;
    (* page user space -> device pixels at DPI (crop box, /Rotate) *)
    function PageMatrix(Index: Integer; DPI: Double; out W, H: Integer): TPdfMatrix;
    (* ---- end pdf14 ---- *)
    property PdfFile: TPdfFile read FFile;
    property Data: TBytes read FData;
  end;

  TPdfImportMode = (pmAuto, pmImages, pmRender);

  (* ---- pdf14: which renderer draws whole pages: peAuto = the system's
     (PdfPageRenderer) when installed, else the built-in one
     (ImgPdfRender); a failing system renderer falls back to the built-in
     one ---- *)
  TPdfRenderEngine = (peAuto, peSystem, peBuiltin);
  (* ---- end pdf14 ---- *)

  TPdfImportOptions = record
    Mode: TPdfImportMode;     (* pmAuto: images for image pages, else render *)
    DPI: Double;              (* <= 0: native resolution of the images / 150 for rendering *)
    EachImage: Boolean;       (* pmImages: one object per image instead of one per page *)
    (* ---- pdf14 ---- *)
    Engine: TPdfRenderEngine;
    TextLayers: Boolean;      (* rendered pages: the page's text also as editable text layers *)
    KeepPageText: Boolean;    (* with TextLayers: the page raster keeps the text too *)
    Annotations: Boolean;     (* draw annotation appearances (built-in renderer) *)
    (* ---- end pdf14 ---- *)
    (* pdf15: simulate overprinting (built-in renderer; then used for the page) *)
    OverprintPreview: Boolean;
  end;

var
  PdfIccProfileHook: TPdfIccHook = nil;
  PdfJpegDecoder: TPdfImageDecoder = nil;
  (* optional: four-component (CMYK / YCCK) DCT images, given the raw
     samples' /Decode inversion; returns nil for other JPEGs (then
     PdfJpegDecoder is used). The app installs ImgJpegCmyk.JpegDecodePdfCmyk. *)
  PdfJpegCmykDecoder: function(const Data: TBytes; DecodeInverted: Boolean): TRaster = nil;
  PdfJpxDecoder: TPdfImageDecoder = nil;
  PdfPageRenderer: TPdfPageRenderer = nil;
  (* ---- pdf14: CMYK bytes (0 = no ink) -> opaque pixels for vector
     colours and uncompressed CMYK images; nil = the plain 1 - (c + k)
     formula. ImgPdfRender installs a fit to US Web Coated (SWOP); it is
     used while PdfCmykInRender is set (by ImgPdfRender while it draws a
     page), so extracting images keeps the plain formula. ---- *)
  PdfCmykConvert: procedure(Src: PByte; Dst: PPixel; Count: Integer) = nil;

threadvar
  PdfCmykInRender: Boolean;
  (* ---- end pdf14 ---- *)

function DefaultPdfExportOptions: TPdfExportOptions;
procedure SavePdf(Doc: TImgDocument; S: TStream; const Opts: TPdfExportOptions);
procedure SavePdfFile(Doc: TImgDocument; const FileName: string; const Opts: TPdfExportOptions);
(* Writes a PDF with one page per raster (each at DPI) *)
procedure WritePdfRasters(const Rasters: array of TRaster; DPI: Integer; S: TStream;
  const Opts: TPdfExportOptions);

function DefaultPdfImportOptions: TPdfImportOptions;
(* one page as a raster, following Opts *)
function PdfPageToRaster(R: TPdfReader; Index: Integer; const Opts: TPdfImportOptions;
  out DPIUsed: Double): TRaster;
(* one page as a document (several objects with EachImage) *)
function PdfPageToDocument(R: TPdfReader; Index: Integer; const Opts: TPdfImportOptions): TImgDocument;
(* several pages, one object per page *)
function PdfPagesToDocument(R: TPdfReader; const Pages: array of Integer;
  const Opts: TPdfImportOptions): TImgDocument;
function IsPdfHeader(const Header: TBytes): Boolean;
function LoadPdfDoc(S: TStream): TImgDocument;
procedure SavePdfDoc(Doc: TImgDocument; S: TStream);

(* matrix helpers (exposed for tests) *)
function PdfMatMul(const M1, M2: TPdfMatrix): TPdfMatrix;
function PdfMatIdentity: TPdfMatrix;

(* ---- pdf14: shared with ImgPdfRender ---- *)
function PdfMatInvert(const M: TPdfMatrix; out R: TPdfMatrix): Boolean;
procedure PdfMatApply(const M: TPdfMatrix; X, Y: Double; out OX, OY: Double);
function ResolveColorSpace(F: TPdfFile; CSObj, Res: TPdfObj; Depth: Integer;
  out CS: TColorSpace): Boolean;
(* component values (0..1; Lab in CIE L, a, b units) of a space kind -> colour *)
function ComponentsToPixel(const CS: TColorSpace; Kind: TCsKind; const V: array of Double): TPixel;
(* the colour of operands as a content stream gives them (Indexed: the
   index; Lab: CIE L, a, b) *)
function ColorSpaceToPixel(const CS: TColorSpace; const V: array of Double): TPixel;
function CmykToPixel(C, M, Y, K: Double): TPixel;
(* an image XObject or inline image at its own resolution (straight alpha;
   stencil masks painted with Fill) *)
function DecodeImageStream(F: TPdfFile; S, Res: TPdfObj; const Fill: TPixel; Depth: Integer): TRaster;
(* the page's content streams joined *)
function ContentsData(F: TPdfFile; Page: TPdfObj): TBytes;
(* ---- end pdf14 ---- *)
(* ---- pdf17: JPXDecode data (ImgPdfJpx) as 8-bit samples, N components
   a pixel (N = 0: 1, 3 or 4 by the data's components and colour space;
   returned in N); a component after them goes to Alpha (nil if none);
   Indexed keeps a JP2 palette's indices. False with Err on bad data.
   pdf18: the opacity is the channel a JP2 cdef box names, else the
   component after the N; SMaskInData = the image's /SMaskInData: with 2
   (or 1 and a cdef box saying so) the colour samples are premultiplied
   and are divided by the opacity here ---- *)
function PdfJpxSamples(const Data: TBytes; var N: Integer; Indexed: Boolean; out W, H: Integer;
  out Samples, Alpha: TBytes; out Err: string; SMaskInData: Integer = 0): Boolean;

implementation

uses
  ImgFile, ImgPdfRender, ImgPdfText;   (* pdf14: ImgPdfRender, ImgPdfText *)

const
  MmPerPt = 25.4 / 72;
  MaxPagePixels = 30000;

procedure PdfFail(const Msg: string);
begin
  raise EImgFormat.Create('PDF: ' + Msg);
end;

function FmtNum(V: Double): string;
var
  FS: TFormatSettings;
begin
  FS := FormatSettings;
  FS.DecimalSeparator := '.';
  if Abs(V - Round(V)) < 1E-6 then Result := IntToStr(Round(V))
  else Result := FormatFloat('0.####', V, FS);
end;

(* ====================================================================== *)
(* export                                                                 *)
(* ====================================================================== *)

function DefaultPdfExportOptions: TPdfExportOptions;
begin
  Result.Compression := pcFlate;
  Result.JpegQuality := 90;
  Result.Paper := ppImageSize;
  Result.CustomWmm := 210;
  Result.CustomHmm := 297;
  Result.Orientation := poAuto;
  Result.Placement := plFit;
  Result.MarginMM := 0;
  Result.Pages := psFlattened;
  Result.Title := '';
  Result.Author := '';
  Result.IccProfile := nil;
end;

type
  TPdfWriter = class
  private
    FS: TStream;
    FBase: Int64;
    FOffsets: array of Int64;
    FCount: Integer;
  public
    constructor Create(S: TStream);
    function NewObj: Integer;
    procedure Raw(const S: string);
    procedure BeginObj(Num: Integer);
    procedure EndObj;
    procedure StreamObj(Num: Integer; const Dict: string; const Data: TBytes);
    procedure Finish(Root, Info: Integer; const Id: TBytes);
  end;

constructor TPdfWriter.Create(S: TStream);
begin
  inherited Create;
  FS := S;
  FBase := S.Position;
  FCount := 0;
end;

function TPdfWriter.NewObj: Integer;
begin
  Inc(FCount);
  SetLength(FOffsets, FCount + 1);
  FOffsets[FCount] := -1;
  Result := FCount;
end;

procedure TPdfWriter.Raw(const S: string);
var
  B: TBytes;
begin
  B := PdfStrToBytes(S);
  if Length(B) > 0 then FS.WriteBuffer(B[0], Length(B));
end;

procedure TPdfWriter.BeginObj(Num: Integer);
begin
  FOffsets[Num] := FS.Position - FBase;
  Raw(IntToStr(Num) + ' 0 obj' + #10);
end;

procedure TPdfWriter.EndObj;
begin
  Raw(#10'endobj'#10);
end;

procedure TPdfWriter.StreamObj(Num: Integer; const Dict: string; const Data: TBytes);
begin
  BeginObj(Num);
  Raw('<<' + Dict + ' /Length ' + IntToStr(Length(Data)) + '>>'#10'stream'#10);
  if Length(Data) > 0 then FS.WriteBuffer(Data[0], Length(Data));
  Raw(#10'endstream');
  EndObj;
end;

function HexOf(const B: TBytes): string;
const
  Digits: string = '0123456789ABCDEF';
var
  I: Integer;
begin
  SetLength(Result, Length(B) * 2);
  for I := 0 to High(B) do
  begin
    Result[I * 2 + 1] := Digits[(B[I] shr 4) + 1];
    Result[I * 2 + 2] := Digits[(B[I] and 15) + 1];
  end;
end;

procedure TPdfWriter.Finish(Root, Info: Integer; const Id: TBytes);
var
  XrefPos: Int64;
  I: Integer;
  Line: string;
begin
  XrefPos := FS.Position - FBase;
  Raw('xref'#10'0 ' + IntToStr(FCount + 1) + #10);
  Raw('0000000000 65535 f'#13#10);
  for I := 1 to FCount do
  begin
    if FOffsets[I] < 0 then
      Line := '0000000000 00000 f'#13#10
    else
      Line := Format('%.10d 00000 n'#13#10, [FOffsets[I]]);
    Raw(Line);
  end;
  Raw('trailer'#10'<< /Size ' + IntToStr(FCount + 1) + ' /Root ' + IntToStr(Root) + ' 0 R');
  if Info > 0 then Raw(' /Info ' + IntToStr(Info) + ' 0 R');
  Raw(' /ID [<' + HexOf(Id) + '> <' + HexOf(Id) + '>] >>'#10);
  Raw('startxref'#10 + IntToStr(XrefPos) + #10'%%EOF'#10);
end;

(* PDF text string: literal for ASCII, UTF-16BE hex otherwise *)
function PdfTextString(const S: string): string;
var
  I: Integer;
  Ascii: Boolean;
  C: Integer;
begin
  Ascii := True;
  for I := 1 to Length(S) do
    if (Ord(S[I]) < 32) or (Ord(S[I]) > 126) then Ascii := False;
  if Ascii then
  begin
    Result := '(';
    for I := 1 to Length(S) do
    begin
      if (S[I] = '(') or (S[I] = ')') or (S[I] = '\') then Result := Result + '\';
      Result := Result + S[I];
    end;
    Result := Result + ')';
  end
  else
  begin
    Result := '<FEFF';
    for I := 1 to Length(S) do
    begin
      C := Ord(S[I]);
      Result := Result + IntToHex((C shr 8) and $FF, 2) + IntToHex(C and $FF, 2);
    end;
    Result := Result + '>';
  end;
end;

procedure PaperSizeMM(const Opts: TPdfExportOptions; out W, H: Double);
begin
  case Opts.Paper of
    ppA4: begin W := 210; H := 297; end;
    ppLetter: begin W := 215.9; H := 279.4; end;
    ppLegal: begin W := 215.9; H := 355.6; end;
    ppA3: begin W := 297; H := 420; end;
    ppA5: begin W := 148; H := 210; end;
  else
    W := Max(10, Opts.CustomWmm);
    H := Max(10, Opts.CustomHmm);
  end;
end;

function ImageHasAlpha(R: TRaster): Boolean;
var
  X, Y: Integer;
  P: PPixel;
begin
  Result := True;
  for Y := 0 to R.Height - 1 do
  begin
    P := R.PixelPtr(0, Y);
    for X := 0 to R.Width - 1 do
    begin
      if P^.A <> 255 then Exit;
      Inc(P);
    end;
  end;
  Result := False;
end;

function DateString: string;
begin
  Result := FormatDateTime('yyyymmddhhnnss', Now);
end;

procedure WritePdfRasters(const Rasters: array of TRaster; DPI: Integer; S: TStream;
  const Opts: TPdfExportOptions);
var
  W: TPdfWriter;
  CatalogNum, PagesNum, InfoNum, IccNum, I, PageNum, ContNum, ImgNum, MaskNum: Integer;
  PageNums: array of Integer;
  R: TRaster;
  Gray, HasAlpha: Boolean;
  Raw, Comp, Mask: TBytes;
  X, Y, K, N: Integer;
  P: PPixel;
  PW, PH, IW, IH, DX, DY, Avail, AvW, AvH, Scale, MarginPt: Double;
  CS, Kids, Content, Dict: string;
  Icc: TBytes;
  IccN: Integer;
  Id: TBytes;
  Flat: TRaster;
begin
  if Length(Rasters) = 0 then PdfFail('nothing to export');
  if DPI <= 0 then DPI := 72;
  W := TPdfWriter.Create(S);
  try
    W.Raw('%PDF-1.4'#10'%'#$E2#$E3#$CF#$D3#10);
    CatalogNum := W.NewObj;
    PagesNum := W.NewObj;
    InfoNum := W.NewObj;
    Icc := Opts.IccProfile;
    IccNum := 0;
    IccN := 3;
    if Length(Icc) >= 132 then
    begin
      (* colour space signature at offset 16 *)
      if (Icc[16] = Ord('G')) and (Icc[17] = Ord('R')) and (Icc[18] = Ord('A')) and (Icc[19] = Ord('Y')) then
        IccN := 1
      else if (Icc[16] = Ord('R')) and (Icc[17] = Ord('G')) and (Icc[18] = Ord('B')) then
        IccN := 3
      else
        IccN := 0; (* CMYK or other: not usable for RGB data *)
      if IccN > 0 then
      begin
        IccNum := W.NewObj;
        if IccN = 1 then CS := 'Gray' else CS := 'RGB';
        W.StreamObj(IccNum, ' /N ' + IntToStr(IccN) + ' /Alternate /Device' + CS +
          ' /Filter /FlateDecode', ZCompress(Icc, 9));
      end;
    end;
    SetLength(PageNums, Length(Rasters));
    MarginPt := Max(0, Opts.MarginMM) / MmPerPt;
    for I := 0 to High(Rasters) do
    begin
      R := Rasters[I];
      if (R = nil) or (R.Width < 1) or (R.Height < 1) then PdfFail('empty page image');
      PageNum := W.NewObj;
      PageNums[I] := PageNum;
      ContNum := W.NewObj;
      ImgNum := W.NewObj;
      HasAlpha := ImageHasAlpha(R);
      Gray := RasterIsGray(R) and ((IccNum = 0) or (IccN = 1));
      if (IccNum <> 0) and (IccN = 1) and not RasterIsGray(R) then Gray := False;
      (* the natural size of the image in points *)
      IW := R.Width * 72 / DPI;
      IH := R.Height * 72 / DPI;
      if Opts.Paper = ppImageSize then
      begin
        PW := IW + 2 * MarginPt;
        PH := IH + 2 * MarginPt;
        DX := MarginPt;
        DY := MarginPt;
      end
      else
      begin
        PaperSizeMM(Opts, PW, PH);
        PW := PW / MmPerPt;
        PH := PH / MmPerPt;
        if ((Opts.Orientation = poLandscape) and (PW < PH)) or
          ((Opts.Orientation = poPortrait) and (PW > PH)) or
          ((Opts.Orientation = poAuto) and ((PW < PH) <> (IW < IH)) and (Abs(IW - IH) > 0.5)) then
        begin
          Avail := PW; PW := PH; PH := Avail;
        end;
        AvW := Max(1, PW - 2 * MarginPt);
        AvH := Max(1, PH - 2 * MarginPt);
        if Opts.Placement = plFit then
          Scale := Min(AvW / IW, AvH / IH)
        else
          Scale := Min(1, Min(AvW / IW, AvH / IH)); (* centre: natural size, shrunk only if needed *)
        IW := IW * Scale;
        IH := IH * Scale;
        DX := (PW - IW) / 2;
        DY := (PH - IH) / 2;
        if Scale = 1 then
        begin
          (* keep the image on the pixel grid of its own resolution *)
          DX := Round(DX * DPI / 72) * 72 / DPI;
          DY := Round(DY * DPI / 72) * 72 / DPI;
        end;
      end;
      (* pixel data *)
      if Gray then N := 1 else N := 3;
      if Opts.Compression = pcJpeg then
      begin
        if HasAlpha then
        begin
          (* the colour under fully transparent pixels does not matter; keep
             it as is so edges do not darken *)
          Flat := R.Clone;
          try
            for Y := 0 to Flat.Height - 1 do
            begin
              P := Flat.PixelPtr(0, Y);
              for X := 0 to Flat.Width - 1 do
              begin
                P^.A := 255;
                Inc(P);
              end;
            end;
            Comp := EncodeJpeg(Flat, Opts.JpegQuality, Opts.JpegQuality < 90, Gray);
          finally
            Flat.Free;
          end;
        end
        else
          Comp := EncodeJpeg(R, Opts.JpegQuality, Opts.JpegQuality < 90, Gray);
      end
      else
      begin
        SetLength(Raw, R.Width * R.Height * N);
        K := 0;
        for Y := 0 to R.Height - 1 do
        begin
          P := R.PixelPtr(0, Y);
          for X := 0 to R.Width - 1 do
          begin
            if Gray then
              Raw[K] := P^.R
            else
            begin
              Raw[K] := P^.R;
              Raw[K + 1] := P^.G;
              Raw[K + 2] := P^.B;
            end;
            Inc(K, N);
            Inc(P);
          end;
        end;
        Comp := ZCompress(Raw, 6);
        Raw := nil;
      end;
      if IccNum <> 0 then CS := IntToStr(IccNum) + ' 0 R'
      else if Gray then CS := '/DeviceGray'
      else CS := '/DeviceRGB';
      MaskNum := 0;
      if HasAlpha then
      begin
        MaskNum := W.NewObj;
        SetLength(Mask, R.Width * R.Height);
        K := 0;
        for Y := 0 to R.Height - 1 do
        begin
          P := R.PixelPtr(0, Y);
          for X := 0 to R.Width - 1 do
          begin
            Mask[K] := P^.A;
            Inc(K);
            Inc(P);
          end;
        end;
        W.StreamObj(MaskNum, Format(' /Type /XObject /Subtype /Image /Width %d /Height %d' +
          ' /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /FlateDecode', [R.Width, R.Height]),
          ZCompress(Mask, 6));
        Mask := nil;
      end;
      Dict := Format(' /Type /XObject /Subtype /Image /Width %d /Height %d /ColorSpace %s' +
        ' /BitsPerComponent 8', [R.Width, R.Height, CS]);
      if Opts.Compression = pcJpeg then Dict := Dict + ' /Filter /DCTDecode'
      else Dict := Dict + ' /Filter /FlateDecode';
      if MaskNum <> 0 then Dict := Dict + ' /SMask ' + IntToStr(MaskNum) + ' 0 R';
      (* /Interpolate false keeps pixel art crisp in viewers *)
      W.StreamObj(ImgNum, Dict, Comp);
      Comp := nil;
      Content := 'q ' + FmtNum(IW) + ' 0 0 ' + FmtNum(IH) + ' ' + FmtNum(DX) + ' ' + FmtNum(DY) +
        ' cm /Im0 Do Q'#10;
      W.StreamObj(ContNum, '', PdfStrToBytes(Content));
      W.BeginObj(PageNum);
      W.Raw('<< /Type /Page /Parent ' + IntToStr(PagesNum) + ' 0 R /MediaBox [0 0 ' + FmtNum(PW) +
        ' ' + FmtNum(PH) + '] /Resources << /XObject << /Im0 ' + IntToStr(ImgNum) + ' 0 R >> ' +
        '/ProcSet [/PDF /ImageC /ImageB] >> /Contents ' + IntToStr(ContNum) + ' 0 R');
      if HasAlpha then
        W.Raw(' /Group << /Type /Group /S /Transparency /CS /DeviceRGB >>');
      W.Raw(' >>');
      W.EndObj;
    end;
    Kids := '';
    for I := 0 to High(PageNums) do
    begin
      if I > 0 then Kids := Kids + ' ';
      Kids := Kids + IntToStr(PageNums[I]) + ' 0 R';
    end;
    W.BeginObj(PagesNum);
    W.Raw('<< /Type /Pages /Kids [' + Kids + '] /Count ' + IntToStr(Length(PageNums)) + ' >>');
    W.EndObj;
    W.BeginObj(CatalogNum);
    W.Raw('<< /Type /Catalog /Pages ' + IntToStr(PagesNum) + ' 0 R >>');
    W.EndObj;
    W.BeginObj(InfoNum);
    W.Raw('<< /Producer (FMXPaint) /CreationDate (D:' + DateString + ')');
    if Opts.Title <> '' then W.Raw(' /Title ' + PdfTextString(Opts.Title));
    if Opts.Author <> '' then W.Raw(' /Author ' + PdfTextString(Opts.Author));
    W.Raw(' >>');
    W.EndObj;
    SetLength(Id, 16);
    Randomize;
    for I := 0 to 15 do Id[I] := Random(256);
    W.Finish(CatalogNum, InfoNum, Id);
  finally
    W.Free;
  end;
end;

procedure SavePdf(Doc: TImgDocument; S: TStream; const Opts: TPdfExportOptions);
var
  List: array of TRaster;
  I, N: Integer;
  O: TImgObject;
  R: TRaster;
  O2: TPdfExportOptions;
begin
  O2 := Opts;
  if (Length(O2.IccProfile) = 0) and Assigned(PdfIccProfileHook) then
    O2.IccProfile := PdfIccProfileHook(Doc);
  List := nil;
  try
    case Opts.Pages of
      psObjects:
        begin
          N := 0;
          SetLength(List, Doc.Count);
          for I := 0 to Doc.Count - 1 do
          begin
            O := Doc[I];
            if not O.Visible then Continue;
            R := TRaster.Create(Doc.Width, Doc.Height, clTransparentPx);
            R.Draw(O.Raster, O.Left, O.Top, O.Opacity, bmNormal);
            List[N] := R;
            Inc(N);
          end;
          SetLength(List, N);
          if N = 0 then PdfFail('there are no visible objects to export');
        end;
      psFrames:
        begin
          N := AnimFrameCount(Doc);
          SetLength(List, N);
          for I := 0 to N - 1 do
          begin
            List[I] := TRaster.Create(1, 1);
            AnimRenderFrame(Doc, I, List[I]);
          end;
        end;
    else
      SetLength(List, 1);
      List[0] := TRaster.Create(Doc.Width, Doc.Height);
      if (Doc.Count = 1) and (Doc[0].Left = 0) and (Doc[0].Top = 0) and Doc[0].Visible and
        (Doc[0].Opacity = 255) and (Doc[0].Raster.Width = Doc.Width) and
        (Doc[0].Raster.Height = Doc.Height) then
        List[0].Assign(Doc[0].Raster)
      else
        Doc.Composite(List[0], False);
    end;
    WritePdfRasters(List, Doc.DPI, S, O2);
  finally
    for I := 0 to High(List) do List[I].Free;
  end;
end;

procedure SavePdfFile(Doc: TImgDocument; const FileName: string; const Opts: TPdfExportOptions);
var
  FS: TFileStream;
begin
  FS := TFileStream.Create(FileName, fmCreate);
  try
    SavePdf(Doc, FS, Opts);
  finally
    FS.Free;
  end;
end;

(* ====================================================================== *)
(* matrices                                                               *)
(* ====================================================================== *)

function PdfMatIdentity: TPdfMatrix;
begin
  Result.A := 1; Result.B := 0; Result.C := 0; Result.D := 1; Result.E := 0; Result.F := 0;
end;

(* M1 applied first, then M2 *)
function PdfMatMul(const M1, M2: TPdfMatrix): TPdfMatrix;
begin
  Result.A := M1.A * M2.A + M1.B * M2.C;
  Result.B := M1.A * M2.B + M1.B * M2.D;
  Result.C := M1.C * M2.A + M1.D * M2.C;
  Result.D := M1.C * M2.B + M1.D * M2.D;
  Result.E := M1.E * M2.A + M1.F * M2.C + M2.E;
  Result.F := M1.E * M2.B + M1.F * M2.D + M2.F;
end;

function MatInvert(const M: TPdfMatrix; out R: TPdfMatrix): Boolean;
var
  Det: Double;
begin
  Det := M.A * M.D - M.B * M.C;
  Result := Abs(Det) > 1E-12;
  if not Result then Exit;
  R.A := M.D / Det;
  R.B := -M.B / Det;
  R.C := -M.C / Det;
  R.D := M.A / Det;
  R.E := -(M.E * R.A + M.F * R.C);
  R.F := -(M.E * R.B + M.F * R.D);
end;

procedure MatApply(const M: TPdfMatrix; X, Y: Double; out OX, OY: Double);
begin
  OX := M.A * X + M.C * Y + M.E;
  OY := M.B * X + M.D * Y + M.F;
end;

(* ---- pdf14 ---- *)
function PdfMatInvert(const M: TPdfMatrix; out R: TPdfMatrix): Boolean;
begin
  Result := MatInvert(M, R);
end;

procedure PdfMatApply(const M: TPdfMatrix; X, Y: Double; out OX, OY: Double);
begin
  MatApply(M, X, Y, OX, OY);
end;
(* ---- end pdf14 ---- *)

(* ====================================================================== *)
(* colour spaces and image decoding                                       *)
(* ====================================================================== *)

function DeviceKindN(K: TCsKind): Integer;
begin
  case K of
    ckGray, ckTint: Result := 1;
    ckRGB, ckLab: Result := 3;
    ckCMYK: Result := 4;
  else
    Result := 1;
  end;
end;

(* ---- pdf14 ---- *)
(* the tint transform and alternate space of a Separation / DeviceN array *)
function LoadTint(F: TPdfFile; CSObj, Res: TPdfObj; Depth: Integer; var CS: TColorSpace): Boolean;
var
  Alt: TColorSpace;
  Fn: TPdfFunction;
begin
  Result := False;
  if CSObj.Count < 4 then Exit;
  if not ResolveColorSpace(F, CSObj.Item(2), Res, Depth + 1, Alt) then Exit;
  if not (Alt.Kind in [ckGray, ckRGB, ckCMYK, ckLab]) then Exit;
  Fn := PdfLoadFunction(F, CSObj.Item(3));
  if Fn = nil then Exit;
  if Fn.NOut < Alt.N then
  begin
    Fn.Free;
    Exit;
  end;
  CS.Tint := TPdfFunctionRef.Create(Fn);
  CS.AltKind := Alt.Kind;
  CS.AltN := Alt.N;
  CS.WP[0] := Alt.WP[0]; CS.WP[1] := Alt.WP[1]; CS.WP[2] := Alt.WP[2];
  Result := True;
end;
(* ---- end pdf14 ---- *)

function ResolveColorSpace(F: TPdfFile; CSObj, Res: TPdfObj; Depth: Integer;
  out CS: TColorSpace): Boolean;
var
  Name: string;
  Named, BaseObj, LObj, Dict, WPObj, RangeObj: TPdfObj;
  Base: TColorSpace;
  Sd: TPdfStreamData;
  I, NComp: Integer;
begin
  Result := False;
  FillChar(CS, SizeOf(CS), 0);
  CS.Kind := ckUnknown;
  CS.N := 1;
  CS.Lookup := nil;
  CS.WP[0] := 0.9505; CS.WP[1] := 1; CS.WP[2] := 1.089;
  CS.LabRange[0] := -100; CS.LabRange[1] := 100; CS.LabRange[2] := -100; CS.LabRange[3] := 100;
  if Depth > 8 then Exit;
  CSObj := F.Resolve(CSObj);
  if CSObj = nil then Exit;
  if CSObj.Kind = pkName then
  begin
    Name := CSObj.Str;
    if (Name = 'DeviceGray') or (Name = 'G') or (Name = 'CalGray') then
    begin
      CS.Kind := ckGray; CS.N := 1; Result := True; Exit;
    end;
    if (Name = 'DeviceRGB') or (Name = 'RGB') or (Name = 'CalRGB') then
    begin
      CS.Kind := ckRGB; CS.N := 3; Result := True; Exit;
    end;
    if (Name = 'DeviceCMYK') or (Name = 'CMYK') then
    begin
      CS.Kind := ckCMYK; CS.N := 4; Result := True; Exit;
    end;
    (* named resource *)
    Named := F.DictGet(F.DictGet(Res, 'ColorSpace'), Name);
    if Named <> nil then
      Result := ResolveColorSpace(F, Named, Res, Depth + 1, CS);
    Exit;
  end;
  if (CSObj.Kind <> pkArray) or (CSObj.Count < 1) then Exit;
  Named := F.Resolve(CSObj.Item(0));
  if (Named = nil) or (Named.Kind <> pkName) then Exit;
  Name := Named.Str;
  if (Name = 'CalGray') then
  begin
    CS.Kind := ckGray; CS.N := 1; Result := True;
  end
  else if Name = 'CalRGB' then
  begin
    CS.Kind := ckRGB; CS.N := 3; Result := True;
  end
  else if Name = 'Lab' then
  begin
    CS.Kind := ckLab;
    CS.N := 3;
    Dict := F.Resolve(CSObj.Item(1));
    WPObj := F.DictGet(Dict, 'WhitePoint');
    if (WPObj <> nil) and (WPObj.Kind = pkArray) and (WPObj.Count >= 3) then
      for I := 0 to 2 do CS.WP[I] := F.Resolve(WPObj.Item(I)).AsNum;
    RangeObj := F.DictGet(Dict, 'Range');
    if (RangeObj <> nil) and (RangeObj.Kind = pkArray) and (RangeObj.Count >= 4) then
      for I := 0 to 3 do CS.LabRange[I] := F.Resolve(RangeObj.Item(I)).AsNum;
    Result := True;
  end
  else if Name = 'ICCBased' then
  begin
    Dict := F.Resolve(CSObj.Item(1));
    NComp := F.DictInt(Dict, 'N', 0);
    if (F.DictGet(Dict, 'Alternate') <> nil) then
    begin
      if ResolveColorSpace(F, F.DictGet(Dict, 'Alternate'), Res, Depth + 1, CS) and (CS.N = NComp) then
      begin
        Result := True;
        Exit;
      end;
    end;
    case NComp of
      1: begin CS.Kind := ckGray; CS.N := 1; Result := True; end;
      3: begin CS.Kind := ckRGB; CS.N := 3; Result := True; end;
      4: begin CS.Kind := ckCMYK; CS.N := 4; Result := True; end;
    end;
  end
  else if (Name = 'Indexed') or (Name = 'I') then
  begin
    if CSObj.Count < 4 then Exit;
    BaseObj := CSObj.Item(1);
    if not ResolveColorSpace(F, BaseObj, Res, Depth + 1, Base) then Exit;
    if not (Base.Kind in [ckGray, ckRGB, ckCMYK, ckLab]) then Exit;
    CS.Kind := ckIndexed;
    CS.N := 1;
    CS.BaseKind := Base.Kind;
    CS.BaseN := Base.N;
    CS.WP[0] := Base.WP[0]; CS.WP[1] := Base.WP[1]; CS.WP[2] := Base.WP[2];
    for I := 0 to 3 do CS.LabRange[I] := Base.LabRange[I];
    CS.HiVal := EnsureRange(F.Resolve(CSObj.Item(2)).AsInt, 0, 255);
    LObj := F.Resolve(CSObj.Item(3));
    if LObj = nil then Exit;
    if LObj.Kind = pkString then CS.Lookup := LObj.Bytes
    else if LObj.Kind = pkStream then
    begin
      Sd := F.DecodeStream(LObj);
      CS.Lookup := Sd.Data;
    end;
    I := (CS.HiVal + 1) * CS.BaseN;
    if Length(CS.Lookup) < I then
    begin
      NComp := Length(CS.Lookup);
      SetLength(CS.Lookup, I);
      if I > NComp then FillChar(CS.Lookup[NComp], I - NComp, 0);
    end;
    Result := True;
  end
  else if (Name = 'Separation') then
  begin
    (* a single ink: through its tint transform into the alternate space
       (pdf14); without one, the tint shows as darkness *)
    CS.Kind := ckTint;
    CS.N := 1;
    Named := F.Resolve(CSObj.Item(1));
    if (Named <> nil) and Named.IsName('None') then CS.NoInk := True;
    if (Named <> nil) and (Named.Kind = pkName) then CS.Colorants := Named.Str;   (* pdf15 *)
    LoadTint(F, CSObj, Res, Depth, CS);
    Result := True;
  end
  else if Name = 'DeviceN' then
  begin
    Named := F.Resolve(CSObj.Item(1));
    NComp := Named.Count;
    (* pdf15: the colourant names *)
    if Named.Kind = pkArray then
      for I := 0 to Named.Count - 1 do
      begin
        if I > 0 then CS.Colorants := CS.Colorants + '|';
        if (F.Resolve(Named.Item(I)) <> nil) and (F.Resolve(Named.Item(I)).Kind = pkName) then
          CS.Colorants := CS.Colorants + F.Resolve(Named.Item(I)).Str;
      end;
    if LoadTint(F, CSObj, Res, Depth, CS) and (NComp >= 1) and (NComp <= 32) then
    begin
      CS.Kind := ckTint; CS.N := NComp;
    end
    else if NComp = 4 then
    begin
      CS.Kind := ckCMYK; CS.N := 4;
    end
    else if NComp = 1 then
    begin
      CS.Kind := ckTint; CS.N := 1;
    end
    else if NComp = 3 then
    begin
      CS.Kind := ckRGB; CS.N := 3;
    end
    else
    begin
      CS.Kind := ckUnknown; CS.N := Max(1, NComp);
    end;
    Result := CS.Kind <> ckUnknown;
  end
  else if (Name = 'DeviceGray') or (Name = 'DeviceRGB') or (Name = 'DeviceCMYK') or
    (Name = 'G') or (Name = 'RGB') or (Name = 'CMYK') then
    Result := ResolveColorSpace(F, Named, Res, Depth + 1, CS);
end;

(* pdf16: Bradford chromatic adaptation of X, Y, Z from white (WX, WY,
   WZ) to D65 *)
procedure AdaptToD65(WX, WY, WZ: Double; var X, Y, Z: Double);
var
  SL, SM, SS, DL, DM, DS, L, M, S: Double;
begin
  SL := 0.8951 * WX + 0.2664 * WY - 0.1614 * WZ;
  SM := -0.7502 * WX + 1.7135 * WY + 0.0367 * WZ;
  SS := 0.0389 * WX - 0.0685 * WY + 1.0296 * WZ;
  DL := 0.8951 * 0.95047 + 0.2664 - 0.1614 * 1.08883;
  DM := -0.7502 * 0.95047 + 1.7135 + 0.0367 * 1.08883;
  DS := 0.0389 * 0.95047 - 0.0685 + 1.0296 * 1.08883;
  if (Abs(SL) < 1E-9) or (Abs(SM) < 1E-9) or (Abs(SS) < 1E-9) then Exit;
  L := (0.8951 * X + 0.2664 * Y - 0.1614 * Z) * DL / SL;
  M := (-0.7502 * X + 1.7135 * Y + 0.0367 * Z) * DM / SM;
  S := (0.0389 * X - 0.0685 * Y + 1.0296 * Z) * DS / SS;
  X := 0.9869929 * L - 0.1470543 * M + 0.1599627 * S;
  Y := 0.4323053 * L + 0.5183603 * M + 0.0492912 * S;
  Z := -0.0085287 * L + 0.0400428 * M + 0.9684867 * S;
end;

function LabToPixel(const CS: TColorSpace; L, A, B: Double): TPixel;
var
  FY, FX, FZ, X, Y, Z, R, G, Bl: Double;
  function FInv(T: Double): Double;
  begin
    if T > 6 / 29 then FInv := T * T * T else FInv := 3 * Sqr(6 / 29) * (T - 4 / 29);
  end;
  function Gam(V: Double): Byte;
  begin
    if V <= 0.0031308 then V := 12.92 * V else V := 1.055 * Power(V, 1 / 2.4) - 0.055;
    Gam := ClampF255(V * 255);
  end;
begin
  FY := (L + 16) / 116;
  FX := FY + A / 500;
  FZ := FY - B / 200;
  X := CS.WP[0] * FInv(FX);
  Y := CS.WP[1] * FInv(FY);
  Z := CS.WP[2] * FInv(FZ);
  (* pdf16: from the space's white point to D65 (Bradford), so that its
     white is white (as Poppler and PDFium) *)
  if (CS.WP[1] > 0) and ((Abs(CS.WP[0] - 0.95047) > 0.001) or (Abs(CS.WP[2] - 1.08883) > 0.001)) then
    AdaptToD65(CS.WP[0], CS.WP[1], CS.WP[2], X, Y, Z);
  (* XYZ -> linear sRGB *)
  R := 3.2406 * X - 1.5372 * Y - 0.4986 * Z;
  G := -0.9689 * X + 1.8758 * Y + 0.0415 * Z;
  Bl := 0.0557 * X - 0.2040 * Y + 1.0570 * Z;
  Result := MakePixel(Gam(R), Gam(G), Gam(Bl));
end;

(* ISO 32000-1 10.3.5: red = 1 - min(1, cyan + black) and so on *)
function CmykToPixel(C, M, Y, K: Double): TPixel;
(* ---- pdf14: the colour-managed conversion when one is installed ---- *)
var
  B: array[0..3] of Byte;
begin
  if Assigned(PdfCmykConvert) and PdfCmykInRender then
  begin
    B[0] := ClampF255(C * 255);
    B[1] := ClampF255(M * 255);
    B[2] := ClampF255(Y * 255);
    B[3] := ClampF255(K * 255);
    PdfCmykConvert(@B[0], @Result, 1);
    Result.A := 255;
    Exit;
  end;
  (* ---- end pdf14 ---- *)
  Result := MakePixel(ClampF255(255 * (1 - Min(1, C + K))), ClampF255(255 * (1 - Min(1, M + K))),
    ClampF255(255 * (1 - Min(1, Y + K))));
end;

(* ---- pdf14 ---- *)
function TintToPixel(const CS: TColorSpace; const V: array of Double): TPixel;
var
  Inp, Outp: TPdfFnValues;
  I: Integer;
  Fn: TPdfFunction;
begin
  Fn := (CS.Tint as IPdfFunctionRef).Fn;
  for I := 0 to Min(High(V), PdfFnMaxIO - 1) do Inp[I] := V[I];
  for I := High(V) + 1 to PdfFnMaxIO - 1 do Inp[I] := 0;
  Fn.Eval(Inp, Outp);
  case CS.AltKind of
    ckGray: Result := MakePixel(ClampF255(Outp[0] * 255), ClampF255(Outp[0] * 255), ClampF255(Outp[0] * 255));
    ckRGB: Result := MakePixel(ClampF255(Outp[0] * 255), ClampF255(Outp[1] * 255), ClampF255(Outp[2] * 255));
    ckCMYK: Result := CmykToPixel(Outp[0], Outp[1], Outp[2], Outp[3]);
    ckLab: Result := LabToPixel(CS, Outp[0], Outp[1], Outp[2]);
  else
    Result := clBlackPx;
  end;
end;
(* ---- end pdf14 ---- *)

(* component values 0..1 -> colour *)
function ComponentsToPixel(const CS: TColorSpace; Kind: TCsKind; const V: array of Double): TPixel;
begin
  case Kind of
    ckGray: Result := MakePixel(ClampF255(V[0] * 255), ClampF255(V[0] * 255), ClampF255(V[0] * 255));
    ckTint:
      if CS.Tint <> nil then
        Result := TintToPixel(CS, V)
      else
        Result := MakePixel(ClampF255((1 - V[0]) * 255), ClampF255((1 - V[0]) * 255),
          ClampF255((1 - V[0]) * 255));
    ckRGB: Result := MakePixel(ClampF255(V[0] * 255), ClampF255(V[1] * 255), ClampF255(V[2] * 255));
    ckCMYK: Result := CmykToPixel(V[0], V[1], V[2], V[3]);
    ckLab: Result := LabToPixel(CS, V[0], V[1], V[2]);
  else
    Result := MakePixel(ClampF255(V[0] * 255), ClampF255(V[0] * 255), ClampF255(V[0] * 255));
  end;
end;

(* ---- pdf14 ---- *)
function ColorSpaceToPixel(const CS: TColorSpace; const V: array of Double): TPixel;
var
  I, X: Integer;
  B: array[0..31] of Double;
begin
  case CS.Kind of
    ckIndexed:
      begin
        I := Round(V[0]);
        if I < 0 then I := 0;
        if I > CS.HiVal then I := CS.HiVal;
        for X := 0 to CS.BaseN - 1 do
          if I * CS.BaseN + X < Length(CS.Lookup) then B[X] := CS.Lookup[I * CS.BaseN + X] / 255
          else B[X] := 0;
        if CS.BaseKind = ckLab then
        begin
          B[0] := B[0] * 100;
          B[1] := CS.LabRange[0] + B[1] * (CS.LabRange[1] - CS.LabRange[0]);
          B[2] := CS.LabRange[2] + B[2] * (CS.LabRange[3] - CS.LabRange[2]);
        end;
        Result := ComponentsToPixel(CS, CS.BaseKind, B);
      end;
    ckUnknown: Result := clBlackPx;
  else
    Result := ComponentsToPixel(CS, CS.Kind, V);
  end;
end;
(* ---- end pdf14 ---- *)

type
  TSampleReader = record
    Data: TBytes;
    RowBytes: Integer;
    Bpc: Integer;
  end;

function GetSample(const SR: TSampleReader; Row, Index: Integer): Integer; inline;
var
  P, Bit: Integer;
begin
  case SR.Bpc of
    8:
      begin
        P := Row * SR.RowBytes + Index;
        if P < Length(SR.Data) then Result := SR.Data[P] else Result := 0;
      end;
    16:
      begin
        P := Row * SR.RowBytes + Index * 2;
        if P + 1 < Length(SR.Data) then Result := (SR.Data[P] shl 8) or SR.Data[P + 1] else Result := 0;
      end;
  else
    Bit := Index * SR.Bpc;
    P := Row * SR.RowBytes + (Bit shr 3);
    if P < Length(SR.Data) then
      Result := (SR.Data[P] shr (8 - SR.Bpc - (Bit and 7))) and ((1 shl SR.Bpc) - 1)
    else
      Result := 0;
  end;
end;

function DecodeArray(F: TPdfFile; Dict: TPdfObj; N, Bpc: Integer; Indexed: Boolean;
  out DMin, DMax: array of Double): Boolean;
var
  D: TPdfObj;
  I: Integer;
begin
  Result := False;
  for I := 0 to N - 1 do
  begin
    DMin[I] := 0;
    if Indexed then DMax[I] := (1 shl Bpc) - 1 else DMax[I] := 1;
  end;
  D := F.DictGet(Dict, 'Decode');
  if D = nil then D := F.DictGet(Dict, 'D');
  if (D <> nil) and (D.Kind = pkArray) and (D.Count >= 2 * N) then
  begin
    for I := 0 to N - 1 do
    begin
      DMin[I] := F.Resolve(D.Item(2 * I)).AsNum;
      DMax[I] := F.Resolve(D.Item(2 * I + 1)).AsNum;
    end;
    Result := True;
  end;
end;

function DictAlt(F: TPdfFile; D: TPdfObj; const Key, Abbrev: string): TPdfObj;
begin
  Result := F.DictGet(D, Key);
  if (Result = nil) and (Abbrev <> '') then Result := F.DictGet(D, Abbrev);
end;

function ImageMaskFlag(F: TPdfFile; D: TPdfObj): Boolean;
var
  O: TPdfObj;
begin
  O := DictAlt(F, D, 'ImageMask', 'IM');
  Result := (O <> nil) and (O.Kind = pkBool) and (O.Num <> 0);
end;

function CopyRasterFromDecoder(Dec: TPdfImageDecoder; const Data: TBytes; const What: string): TRaster;
begin
  if not Assigned(Dec) then
    PdfFail(What + ' images need the system image decoder, which is not available here');
  Result := Dec(Data);
  if Result = nil then PdfFail('could not decode a ' + What + ' image');
end;

(* pdf15: CCITTFaxDecode (ImgPdfCcitt) and JBIG2Decode (ImgPdfJbig2)
   image data as 1-bit samples, rows of (W + 7) div 8 bytes, 0 = black *)
function PdfDecodeBilevelImage(F: TPdfFile; const Filter: string; const Data: TBytes;
  Parms: TPdfObj; W, H: Integer): TBytes;
var
  P: TCcittParams;
  Raw, Glob: TBytes;
  GObj: TPdfObj;
  RB, SRB, JW, JH, Cols: Integer;

  function Flag(const Key: string; Def: Boolean): Boolean;
  var
    O: TPdfObj;
  begin
    Result := Def;
    if Parms = nil then Exit;
    O := F.DictGet(Parms, Key);
    if (O <> nil) and (O.Kind = pkBool) then Result := O.Num <> 0;
  end;

  (* rows of SW bits to rows of W bits *)
  procedure Repack(SW, SH: Integer; Invert: Boolean);
  var
    YY, XX, N: Integer;
    B: Byte;
  begin
    SRB := (SW + 7) div 8;
    SetLength(Result, RB * H);
    if RB * H > 0 then FillChar(Result[0], RB * H, $FF);
    for YY := 0 to Min(SH, H) - 1 do
      if (SW = W) and (Length(Raw) >= (YY + 1) * SRB) then
      begin
        Move(Raw[YY * SRB], Result[YY * RB], RB);
        if Invert then
          for XX := 0 to RB - 1 do Result[YY * RB + XX] := not Result[YY * RB + XX];
      end
      else
        for XX := 0 to Min(SW, W) - 1 do
        begin
          N := YY * SRB + XX shr 3;
          if N >= Length(Raw) then Break;
          B := (Raw[N] shr (7 - XX and 7)) and 1;
          if Invert then B := B xor 1;
          if B = 0 then
            Result[YY * RB + XX shr 3] := Result[YY * RB + XX shr 3] and not ($80 shr (XX and 7));
        end;
  end;

begin
  Result := nil;
  RB := (W + 7) div 8;
  if Filter = 'CCITTFaxDecode' then
  begin
    P := DefaultCcittParams;
    if Parms <> nil then
    begin
      P.K := F.DictInt(Parms, 'K', 0);
      P.Columns := F.DictInt(Parms, 'Columns', 1728);
      P.Rows := F.DictInt(Parms, 'Rows', 0);
    end;
    if P.Columns <= 0 then P.Columns := 1728;
    if P.Rows <= 0 then P.Rows := H;
    P.EndOfLine := Flag('EndOfLine', False);
    P.EncodedByteAlign := Flag('EncodedByteAlign', False);
    P.EndOfBlock := Flag('EndOfBlock', True);
    P.BlackIs1 := Flag('BlackIs1', False);
    Raw := PdfCcittDecode(Data, P);
    Cols := P.Columns;
    Repack(Cols, Length(Raw) div Max(1, (Cols + 7) div 8), False);
  end
  else
  begin
    Glob := nil;
    if Parms <> nil then
    begin
      GObj := F.DictGet(Parms, 'JBIG2Globals');
      if (GObj <> nil) and (GObj.Kind = pkStream) then Glob := F.DecodeStream(GObj).Data;
    end;
    JW := W;
    JH := H;
    try
      Raw := Jbig2DecodeEmbedded(Data, Glob, JW, JH);
    except
      on E: EJbig2 do PdfFail(E.Message);
    end;
    (* JBIG2 codes black as 1 *)
    Repack(JW, JH, True);
  end;
end;

(* ---- pdf17 ---- *)
(* ---- jpx20: the CIELab parameters of a JPX image (no /ColorSpace) ---- *)
type
  TPdfJpxLab = record
    IsLab: Boolean;
    LMin, LMax: array[0..2] of Double;
    Illum: Cardinal;
  end;

function PdfJpxSamplesEx(const Data: TBytes; var N: Integer; Indexed: Boolean; out W, H: Integer;
  out Samples, Alpha: TBytes; out Err: string; SMaskInData: Integer; out Lab: TPdfJpxLab): Boolean; forward;

function PdfJpxSamples(const Data: TBytes; var N: Integer; Indexed: Boolean; out W, H: Integer;
  out Samples, Alpha: TBytes; out Err: string; SMaskInData: Integer = 0): Boolean;
var
  Lab: TPdfJpxLab;
begin
  Result := PdfJpxSamplesEx(Data, N, Indexed, W, H, Samples, Alpha, Err, SMaskInData, Lab);
end;

(* jpx20: with no /ColorSpace (N <= 0) sYCC and e-sYCC samples are made
   RGB first (as pdf.js: not 4 components with /SMaskInData); a CIELab
   image says so in Lab *)
function PdfJpxSamplesEx(const Data: TBytes; var N: Integer; Indexed: Boolean; out W, H: Integer;
  out Samples, Alpha: TBytes; out Err: string; SMaskInData: Integer; out Lab: TPdfJpxLab): Boolean;
var
  Img: TJpxImage;
  I, K, NC, AC, A, V: Integer;
  PixN: Int64;
  NoCS: Boolean;
begin
  Result := False;
  Samples := nil;
  Alpha := nil;
  W := 0;
  H := 0;
  Err := '';
  Lab.IsLab := False;
  NoCS := N <= 0;
  try
    Img := JpxDecodeEx2(Data, not Indexed, not Indexed, NoCS and not Indexed, SMaskInData <> 0);
  except
    on E: Exception do
    begin
      Err := E.Message;
      Exit;
    end;
  end;
  try
    NC := Img.NComp;
    if N <= 0 then
    begin
      (* the JP2 colour space: 12 CMYK, 17 grey, 16 / 18 sRGB / sYCC *)
      (* ---- jpx19: and the other enumerated spaces of ISO 15444-2
         Table M.25 by their number of colour channels (the samples are
         used as they are) ---- *)
      if (Img.ColorSpace in [12, 13]) and (NC >= 4) then N := 4
      else if Img.ColorSpace in [15, 17] then N := 1
      else if Img.ColorSpace in [1, 3, 4, 9, 11, 14, 16, 18..24] then N := Min(3, NC)
      else if NC >= 4 then N := 4
      else if NC = 2 then N := 1
      else N := NC;
    end;
    if NC < N then
    begin
      Err := Format('JPEG 2000: %d components for a %d-component colour space', [NC, N]);
      Exit;
    end;
    if NoCS and (Img.ColorSpace = 14) and (N = 3) then
    begin
      Lab.IsLab := True;
      for K := 0 to 2 do
      begin
        Lab.LMin[K] := Img.LabMin[K];
        Lab.LMax[K] := Img.LabMax[K];
      end;
      Lab.Illum := Img.LabIllum;
    end;
    W := Img.Width;
    H := Img.Height;
    PixN := Int64(W) * H;
    (* pdf18: the opacity channel a cdef box names (after the colour
       channels), else component N *)
    AC := N;
    if (Img.AlphaChannel >= N) and (Img.AlphaChannel < NC) then AC := Img.AlphaChannel;
    if NC = N then
      Samples := Img.Data
    else
    begin
      SetLength(Samples, PixN * N);
      SetLength(Alpha, PixN);
      for I := 0 to PixN - 1 do
      begin
        for K := 0 to N - 1 do Samples[I * N + K] := Img.Data[I * NC + K];
        Alpha[I] := Img.Data[I * NC + AC];
      end;
      (* pdf18: premultiplied colour (ISO 32000-2 8.9.5.3 /SMaskInData 2,
         JP2 cdef type 2): C / A, not over 255 *)
      if not Indexed and ((SMaskInData = 2) or ((SMaskInData = 1) and Img.AlphaPremultiplied)) then
        for I := 0 to PixN - 1 do
        begin
          A := Alpha[I];
          if A = 255 then Continue;
          for K := 0 to N - 1 do
          begin
            if A = 0 then V := 0
            else V := Min(255, (Samples[I * N + K] * 255 + A div 2) div A);
            Samples[I * N + K] := V;
          end;
        end;
    end;
    Result := True;
  finally
    Img.Free;
  end;
end;
(* ---- end pdf17 ---- *)

(* Decodes the samples of an image stream as a single-channel 0..255 mask
   (soft mask or stencil): Stencil=True means 1-bit with "1 = masked"
   (inverted by /Decode [1 0]) *)
function DecodeGrayPlane(F: TPdfFile; S, Res: TPdfObj; W, H: Integer; Stencil: Boolean;
  out PW, PH: Integer): TBytes; forward;

function DecodeImageStream(F: TPdfFile; S, Res: TPdfObj; const Fill: TPixel; Depth: Integer): TRaster;
var
  W, H, Bpc, N, X, Y, I, Idx, MaxV, MW, MH, MX, MY: Integer;
  Sd: TPdfStreamData;
  CSObj, SMask, MaskObj: TPdfObj;
  CS: TColorSpace;
  SR: TSampleReader;
  DMin, DMax: array[0..31] of Double;
  V: array[0..31] of Double;
  Samples: array[0..31] of Integer;
  P: PPixel;
  Px: TPixel;
  Alpha: TBytes;
  HasDecode, Stencil, Inv, FastGray8, FastRGB8, ColorKey: Boolean;
  KeyMin, KeyMax: array[0..31] of Integer;
  Lut: array of TPixel;
  Filter: string;
  JpxNoCS: Boolean;      (* pdf17 *)
  JN, JW, JH, JSmi: Integer;   (* pdf17; JSmi pdf18 *)
  JSmp, JpxAlpha: TBytes;
  JErr: string;
  JLab: TPdfJpxLab;       (* jpx20 *)
  procedure ApplyDecodedJpeg;
  var
    XX, YY: Integer;
    Q: PPixel;
  begin
    (* CMYK JPEGs from Adobe tools are stored inverted; viewers apply the
       /Decode array on top of what the decoder gives *)
    if HasDecode and (CS.N >= 1) and (DMin[0] > DMax[0]) then
      for YY := 0 to Result.Height - 1 do
      begin
        Q := Result.PixelPtr(0, YY);
        for XX := 0 to Result.Width - 1 do
        begin
          Q^.R := 255 - Q^.R; Q^.G := 255 - Q^.G; Q^.B := 255 - Q^.B;
          Inc(Q);
        end;
      end;
  end;
begin
  Result := nil;
  if Depth > 2 then PdfFail('masks nested too deeply');
  W := DictAlt(F, S, 'Width', 'W').AsInt;
  H := DictAlt(F, S, 'Height', 'H').AsInt;
  if (W <= 0) or (H <= 0) or (W > MaxPagePixels) or (H > MaxPagePixels) then
    PdfFail(Format('invalid image size %d x %d', [W, H]));
  Stencil := ImageMaskFlag(F, S);
  Bpc := DictAlt(F, S, 'BitsPerComponent', 'BPC').AsInt;
  if Stencil then Bpc := 1;
  Sd := F.DecodeStream(S);
  Filter := Sd.ImageFilter;
  CSObj := DictAlt(F, S, 'ColorSpace', 'CS');
  JpxNoCS := False;
  JLab.IsLab := False;   (* jpx20 *)
  JpxAlpha := nil;
  if not Stencil then
  begin
    if not ResolveColorSpace(F, CSObj, Res, 0, CS) then
    begin
      if (Filter = 'DCTDecode') or (Filter = 'JPXDecode') then
      begin
        CS.Kind := ckRGB; CS.N := 3;
        JpxNoCS := Filter = 'JPXDecode';
      end
      else
        PdfFail('unsupported colour space');
    end;
  end
  else
  begin
    CS.Kind := ckGray;
    CS.N := 1;
  end;
  N := CS.N;
  if N > 32 then PdfFail('too many colour components');
  (* ---- pdf17: JPEG 2000 decoded here (ImgPdfJpx), then the raw
     samples' path; with no /ColorSpace the data's own (grey, RGB or
     CMYK) ---- *)
  if (Filter = 'JPXDecode') and not Stencil then
  begin
    if JpxNoCS then JN := 0 else JN := N;
    (* pdf18: /SMaskInData 2: premultiplied colour *)
    if F.DictGet(S, 'SMaskInData') <> nil then JSmi := F.Resolve(F.DictGet(S, 'SMaskInData')).AsInt
    else JSmi := 0;
    if PdfJpxSamplesEx(Sd.Data, JN, CS.Kind = ckIndexed, JW, JH, JSmp, JpxAlpha, JErr, JSmi, JLab) then
    begin
      if JpxNoCS then
      begin
        case JN of
          1: CS.Kind := ckGray;
          4: CS.Kind := ckCMYK;
        else
          CS.Kind := ckRGB;
        end;
        (* jpx20: CIELab samples, their ranges as a /Decode below; the
           illuminant D50 unless the box says D65 *)
        if JLab.IsLab then
        begin
          CS.Kind := ckLab;
          if JLab.Illum = $00443635 then
          begin
            CS.WP[0] := 0.95047; CS.WP[1] := 1; CS.WP[2] := 1.08883;
          end
          else
          begin
            CS.WP[0] := 0.9642; CS.WP[1] := 1; CS.WP[2] := 0.8249;
          end;
          CS.LabRange[0] := JLab.LMin[1];
          CS.LabRange[1] := JLab.LMax[1];
          CS.LabRange[2] := JLab.LMin[2];
          CS.LabRange[3] := JLab.LMax[2];
        end;
        CS.N := JN;
        N := JN;
      end;
      Sd.Data := JSmp;
      JSmp := nil;
      W := JW;
      H := JH;
      Bpc := 8;
      Filter := '';
    end
    else if not Assigned(PdfJpxDecoder) then
      PdfFail(JErr);
  end;
  (* ---- end pdf17 ---- *)
  (* pdf15: CCITT fax and JBIG2 decode to 1-bit samples (0 = black) *)
  if (Filter = 'CCITTFaxDecode') or (Filter = 'JBIG2Decode') then
  begin
    Sd.Data := PdfDecodeBilevelImage(F, Filter, Sd.Data, Sd.ImageParms, W, H);
    Filter := '';
    Bpc := 1;
  end;
  if Filter = 'DCTDecode' then
  begin
    HasDecode := DecodeArray(F, S, N, 8, False, DMin, DMax);
    (* --- CMYK JPEG: /Decode applies to the raw samples (ImgJpegCmyk) --- *)
    if Assigned(PdfJpegCmykDecoder) then
      Result := PdfJpegCmykDecoder(Sd.Data, HasDecode and (N >= 1) and (DMin[0] > DMax[0]));
    if Result = nil then
    begin
      Result := CopyRasterFromDecoder(PdfJpegDecoder, Sd.Data, 'JPEG');
      ApplyDecodedJpeg;
    end;
  end
  else if Filter = 'JPXDecode' then
    Result := CopyRasterFromDecoder(PdfJpxDecoder, Sd.Data, 'JPEG 2000')
  else
  begin
    if not (Bpc in [1, 2, 4, 8, 16]) then
    begin
      if Bpc = 0 then Bpc := 8 else PdfFail(Format('unsupported bits per component (%d)', [Bpc]));
    end;
    SR.Data := Sd.Data;
    SR.Bpc := Bpc;
    SR.RowBytes := (W * N * Bpc + 7) div 8;
    if Length(SR.Data) < SR.RowBytes then PdfFail('image data missing');
    HasDecode := DecodeArray(F, S, N, Bpc, CS.Kind = ckIndexed, DMin, DMax);
    (* jpx20: a JPX image's CIELab ranges *)
    if JLab.IsLab and not HasDecode and (N = 3) then
    begin
      for I := 0 to 2 do
      begin
        DMin[I] := JLab.LMin[I];
        DMax[I] := JLab.LMax[I];
      end;
      HasDecode := True;
    end;
    MaxV := (1 shl Bpc) - 1;
    Result := TRaster.Create(W, H);
    try
      if Stencil then
      begin
        (* sample 0 paints (default /Decode [0 1]) *)
        Inv := HasDecode and (DMin[0] > DMax[0]);
        for Y := 0 to H - 1 do
        begin
          P := Result.PixelPtr(0, Y);
          for X := 0 to W - 1 do
          begin
            I := GetSample(SR, Y, X);
            Px := Fill;
            if (I = 0) <> Inv then Px.A := Fill.A else Px.A := 0;
            P^ := Px;
            Inc(P);
          end;
        end;
      end
      else if CS.Kind = ckIndexed then
      begin
        SetLength(Lut, CS.HiVal + 1);
        for I := 0 to CS.HiVal do
        begin
          for X := 0 to CS.BaseN - 1 do
            V[X] := CS.Lookup[I * CS.BaseN + X] / 255;
          if CS.BaseKind = ckLab then
          begin
            V[0] := V[0] * 100;
            V[1] := CS.LabRange[0] + V[1] * (CS.LabRange[1] - CS.LabRange[0]);
            V[2] := CS.LabRange[2] + V[2] * (CS.LabRange[3] - CS.LabRange[2]);
          end;
          Lut[I] := ComponentsToPixel(CS, CS.BaseKind, V);
        end;
        for Y := 0 to H - 1 do
        begin
          P := Result.PixelPtr(0, Y);
          for X := 0 to W - 1 do
          begin
            I := GetSample(SR, Y, X);
            if HasDecode then I := Round(DMin[0] + I * (DMax[0] - DMin[0]) / Max(1, MaxV));
            if I < 0 then I := 0;
            if I > CS.HiVal then I := CS.HiVal;
            P^ := Lut[I];
            Inc(P);
          end;
        end;
      end
      else
      begin
        (* ---- pdf14: a one-ink Separation through its tint transform:
           one evaluation per sample value ---- *)
        if (CS.Kind = ckTint) and (N = 1) and (CS.Tint <> nil) and (Bpc <= 8) then
        begin
          SetLength(Lut, MaxV + 1);
          for I := 0 to MaxV do
          begin
            V[0] := DMin[0] + I * (DMax[0] - DMin[0]) / MaxV;
            Lut[I] := ComponentsToPixel(CS, CS.Kind, V);
          end;
          for Y := 0 to H - 1 do
          begin
            P := Result.PixelPtr(0, Y);
            for X := 0 to W - 1 do
            begin
              P^ := Lut[GetSample(SR, Y, X)];
              Inc(P);
            end;
          end;
        end
        else
        (* ---- end pdf14 ---- *)
        begin
        (* ---- pdf14: 8-bit CMYK through the colour-managed conversion ---- *)
        if (Bpc = 8) and not HasDecode and (CS.Kind = ckCMYK) and Assigned(PdfCmykConvert) and PdfCmykInRender then
        begin
          for Y := 0 to H - 1 do
          begin
            Idx := Y * SR.RowBytes;
            if Idx + W * 4 <= Length(SR.Data) then
              PdfCmykConvert(@SR.Data[Idx], Result.PixelPtr(0, Y), W);
          end;
        end
        else
        (* ---- end pdf14 ---- *)
        begin
        FastGray8 := (Bpc = 8) and not HasDecode and (CS.Kind = ckGray);
        FastRGB8 := (Bpc = 8) and not HasDecode and (CS.Kind = ckRGB);
        for Y := 0 to H - 1 do
        begin
          P := Result.PixelPtr(0, Y);
          if FastGray8 then
          begin
            for X := 0 to W - 1 do
            begin
              I := SR.Data[Min(Y * SR.RowBytes + X, High(SR.Data))];
              P^ := MakePixel(I, I, I);
              Inc(P);
            end;
            Continue;
          end;
          if FastRGB8 then
          begin
            for X := 0 to W - 1 do
            begin
              Idx := Y * SR.RowBytes + X * 3;
              if Idx + 2 < Length(SR.Data) then
                P^ := MakePixel(SR.Data[Idx], SR.Data[Idx + 1], SR.Data[Idx + 2])
              else
                P^ := clBlackPx;
              Inc(P);
            end;
            Continue;
          end;
          for X := 0 to W - 1 do
          begin
            for I := 0 to N - 1 do
            begin
              Samples[I] := GetSample(SR, Y, X * N + I);
              V[I] := DMin[I] + Samples[I] * (DMax[I] - DMin[I]) / MaxV;
            end;
            if CS.Kind = ckLab then
            begin
              if not HasDecode then
              begin
                V[0] := V[0] * 100;
                V[1] := CS.LabRange[0] + V[1] * (CS.LabRange[1] - CS.LabRange[0]);
                V[2] := CS.LabRange[2] + V[2] * (CS.LabRange[3] - CS.LabRange[2]);
              end;
            end;
            P^ := ComponentsToPixel(CS, CS.Kind, V);
            Inc(P);
          end;
        end;
        end;
        end;
      end;
    except
      Result.Free;
      raise;
    end;
  end;
  if Stencil then Exit;
  (* masks *)
  try
    SMask := F.DictGet(S, 'SMask');
    if (SMask <> nil) and (SMask.Kind = pkStream) then
    begin
      Alpha := DecodeGrayPlane(F, SMask, Res, W, H, False, MW, MH);
      for Y := 0 to Result.Height - 1 do
      begin
        P := Result.PixelPtr(0, Y);
        MY := Min(MH - 1, Int64(Y) * MH div Result.Height);
        for X := 0 to Result.Width - 1 do
        begin
          MX := Min(MW - 1, Int64(X) * MW div Result.Width);
          P^.A := Alpha[MY * MW + MX];
          Inc(P);
        end;
      end;
      Exit;
    end;
    (* ---- pdf17: /SMaskInData: the JPEG 2000 data's opacity ---- *)
    if (JpxAlpha <> nil) and (F.DictGet(S, 'SMaskInData') <> nil) and
      (F.Resolve(F.DictGet(S, 'SMaskInData')).AsInt > 0) and (Length(JpxAlpha) >= Int64(W) * H) then
    begin
      for Y := 0 to Result.Height - 1 do
      begin
        P := Result.PixelPtr(0, Y);
        for X := 0 to Result.Width - 1 do
        begin
          P^.A := JpxAlpha[Int64(Y) * W + X];
          Inc(P);
        end;
      end;
      Exit;
    end;
    (* ---- end pdf17 ---- *)
    MaskObj := F.DictGet(S, 'Mask');
    if (MaskObj <> nil) and (MaskObj.Kind = pkStream) then
    begin
      Alpha := DecodeGrayPlane(F, MaskObj, Res, W, H, True, MW, MH);
      for Y := 0 to Result.Height - 1 do
      begin
        P := Result.PixelPtr(0, Y);
        MY := Min(MH - 1, Int64(Y) * MH div Result.Height);
        for X := 0 to Result.Width - 1 do
        begin
          MX := Min(MW - 1, Int64(X) * MW div Result.Width);
          P^.A := Alpha[MY * MW + MX];
          Inc(P);
        end;
      end;
    end
    else if (MaskObj <> nil) and (MaskObj.Kind = pkArray) and (MaskObj.Count >= 2 * N) and
      (Filter = '') then
    begin
      (* colour-key masking on the raw samples *)
      for I := 0 to N - 1 do
      begin
        KeyMin[I] := F.Resolve(MaskObj.Item(2 * I)).AsInt;
        KeyMax[I] := F.Resolve(MaskObj.Item(2 * I + 1)).AsInt;
      end;
      for Y := 0 to H - 1 do
      begin
        P := Result.PixelPtr(0, Y);
        for X := 0 to W - 1 do
        begin
          ColorKey := True;
          for I := 0 to N - 1 do
          begin
            Samples[I] := GetSample(SR, Y, X * N + I);
            if (Samples[I] < KeyMin[I]) or (Samples[I] > KeyMax[I]) then ColorKey := False;
          end;
          if ColorKey then P^.A := 0;
          Inc(P);
        end;
      end;
    end;
  except
    on E: EImgFormat do
      F.Warn('image mask ignored: ' + E.Message);
  end;
end;

function DecodeGrayPlane(F: TPdfFile; S, Res: TPdfObj; W, H: Integer; Stencil: Boolean;
  out PW, PH: Integer): TBytes;
var
  R: TRaster;
  X, Y: Integer;
  P: PPixel;
  IsMask: Boolean;
  Fill: TPixel;
begin
  Result := nil;
  IsMask := ImageMaskFlag(F, S) or Stencil;
  Fill := clBlackPx;
  if IsMask then
  begin
    (* stencil masks used as /Mask: painted (0) samples are the visible part *)
    R := DecodeImageStream(F, S, Res, Fill, 2);
  end
  else
    R := DecodeImageStream(F, S, Res, Fill, 2);
  try
    PW := R.Width;
    PH := R.Height;
    SetLength(Result, PW * PH);
    for Y := 0 to PH - 1 do
    begin
      P := R.PixelPtr(0, Y);
      for X := 0 to PW - 1 do
      begin
        if IsMask then
        begin
          (* in a /Mask stencil, sample 1 masks out: the stencil decoding
             painted 0-samples, so painted = visible *)
          Result[Y * PW + X] := P^.A;
        end
        else
          Result[Y * PW + X] := P^.R;
        Inc(P);
      end;
    end;
  finally
    R.Free;
  end;
end;

(* ====================================================================== *)
(* TPdfReader                                                             *)
(* ====================================================================== *)

constructor TPdfReader.Create(const AData: TBytes);
begin
  inherited Create;
  FData := AData;
  FFile := TPdfFile.Create(AData);
  CollectPages;
  if Length(FPages) = 0 then PdfFail('the document has no pages');
end;

destructor TPdfReader.Destroy;
begin
  FFile.Free;
  inherited;
end;

function TPdfReader.PageCount: Integer;
begin
  Result := Length(FPages);
end;

procedure TPdfReader.CollectPages;
var
  Visited: TList;
  N: Integer;
  procedure ReadBox(Arr: TPdfObj; var B: array of Double; var Have: Boolean);
  var
    I: Integer;
    T: Double;
  begin
    Arr := FFile.Resolve(Arr);
    if (Arr = nil) or (Arr.Kind <> pkArray) or (Arr.Count < 4) then Exit;
    for I := 0 to 3 do B[I] := FFile.Resolve(Arr.Item(I)).AsNum;
    if B[0] > B[2] then begin T := B[0]; B[0] := B[2]; B[2] := T; end;
    if B[1] > B[3] then begin T := B[1]; B[1] := B[3]; B[3] := T; end;
    Have := (B[2] - B[0] > 0.01) and (B[3] - B[1] > 0.01);
  end;
  procedure Walk(Node: TPdfObj; Res, MediaBox, CropBox, Rot: TPdfObj; Depth: Integer);
  var
    Kids, Kid, Typ: TPdfObj;
    I: Integer;
    Box, Media: array[0..3] of Double;
    HaveMedia, HaveCrop: Boolean;
    Rec: TPdfPageRec;
  begin
    Node := FFile.Resolve(Node);
    if (Node = nil) or (Node.Kind <> pkDict) or (Depth > 64) then Exit;
    if Visited.IndexOf(Node) >= 0 then Exit;
    Visited.Add(Node);
    if Node.Get('Resources') <> nil then Res := Node.Get('Resources');
    if Node.Get('MediaBox') <> nil then MediaBox := Node.Get('MediaBox');
    if Node.Get('CropBox') <> nil then CropBox := Node.Get('CropBox');
    if Node.Get('Rotate') <> nil then Rot := Node.Get('Rotate');
    Typ := FFile.Resolve(Node.Get('Type'));
    Kids := FFile.Resolve(Node.Get('Kids'));
    if ((Typ <> nil) and Typ.IsName('Pages')) or ((Kids <> nil) and (Kids.Kind = pkArray) and
      not ((Typ <> nil) and Typ.IsName('Page'))) then
    begin
      if (Kids = nil) or (Kids.Kind <> pkArray) then Exit;
      for I := 0 to Kids.Count - 1 do
      begin
        Kid := Kids.Item(I);
        Walk(Kid, Res, MediaBox, CropBox, Rot, Depth + 1);
        if N > 100000 then Exit;
      end;
      Exit;
    end;
    (* a page *)
    FillChar(Rec, SizeOf(Rec), 0);
    Rec.Dict := Node;
    Rec.Resources := FFile.Resolve(Res);
    Media[0] := 0; Media[1] := 0; Media[2] := 612; Media[3] := 792;
    HaveMedia := False;
    ReadBox(MediaBox, Media, HaveMedia);
    if not HaveMedia then
    begin
      Media[0] := 0; Media[1] := 0; Media[2] := 612; Media[3] := 792;
    end;
    Box[0] := Media[0]; Box[1] := Media[1]; Box[2] := Media[2]; Box[3] := Media[3];
    HaveCrop := False;
    ReadBox(CropBox, Box, HaveCrop);
    if HaveCrop then
    begin
      (* the crop box is clipped to the media box *)
      Box[0] := Max(Box[0], Media[0]); Box[1] := Max(Box[1], Media[1]);
      Box[2] := Min(Box[2], Media[2]); Box[3] := Min(Box[3], Media[3]);
      if (Box[2] - Box[0] < 0.01) or (Box[3] - Box[1] < 0.01) then
      begin
        Box[0] := Media[0]; Box[1] := Media[1]; Box[2] := Media[2]; Box[3] := Media[3];
      end;
    end;
    for I := 0 to 3 do Rec.Box[I] := Box[I];
    Rec.Rotate := FFile.Resolve(Rot).AsInt;
    Rec.Rotate := ((Rec.Rotate mod 360) + 360) mod 360;
    Rec.Rotate := (Rec.Rotate div 90) * 90;
    SetLength(FPages, N + 1);
    FPages[N] := Rec;
    Inc(N);
  end;
var
  Pages: TPdfObj;
begin
  N := 0;
  Visited := TList.Create;
  try
    Pages := FFile.DictGet(FFile.Root, 'Pages');
    if Pages = nil then PdfFail('the document has no page tree');
    Walk(Pages, nil, nil, nil, nil, 0);
  finally
    Visited.Free;
  end;
end;

type
  TGState = record
    CTM: TPdfMatrix;
    Fill: TPixel;
    TextRender: Integer;
  end;

  TContentScan = record
    Images: TPdfPlacedArray;
    NImages: Integer;
    HasText, HasVector: Boolean;
    Unsupported: string;
    Ops: Integer;
  end;

function NumArg(Ops: TObjectList; FromEnd: Integer): Double;
var
  O: TPdfObj;
begin
  if Ops.Count - 1 - FromEnd < 0 then
  begin
    Result := 0;
    Exit;
  end;
  O := TPdfObj(Ops[Ops.Count - 1 - FromEnd]);
  if O.Kind = pkNumber then Result := O.Num else Result := 0;
end;

procedure ScanContent(F: TPdfFile; const Data: TBytes; Res: TPdfObj; const Base: TPdfMatrix;
  var Scan: TContentScan; Depth: Integer; const InitFill: TPixel);
var
  L: TPdfLexer;
  Ops: TObjectList;
  Stack: array of TGState;
  SP: Integer;
  G: TGState;
  Op, Nm: string;
  O, XObj, XRes, Sub, MatObj, Inl, V: TPdfObj;
  M: TPdfMatrix;
  I, P, EndP, N, Bpc, W, H: Integer;
  Sd: TPdfStreamData;
  CS: TColorSpace;
  Gray: Double;
  procedure AddImage(Img, ImgRes: TPdfObj);
  begin
    if Scan.NImages >= Length(Scan.Images) then
      SetLength(Scan.Images, Scan.NImages * 2 + 4);
    Scan.Images[Scan.NImages].Obj := Img;
    Scan.Images[Scan.NImages].Res := ImgRes;
    Scan.Images[Scan.NImages].CTM := G.CTM;
    Scan.Images[Scan.NImages].Fill := G.Fill;
    Inc(Scan.NImages);
  end;
  procedure SetFillFromOps(Kind: Integer);
  begin
    case Kind of
      1: begin Gray := NumArg(Ops, 0); G.Fill := MakePixel(ClampF255(Gray * 255),
           ClampF255(Gray * 255), ClampF255(Gray * 255)); end;
      3: G.Fill := MakePixel(ClampF255(NumArg(Ops, 2) * 255), ClampF255(NumArg(Ops, 1) * 255),
           ClampF255(NumArg(Ops, 0) * 255));
      4: G.Fill := CmykToPixel(NumArg(Ops, 3), NumArg(Ops, 2), NumArg(Ops, 1), NumArg(Ops, 0));
    end;
  end;
begin
  if Depth > 8 then Exit;
  Ops := TObjectList.Create(True);
  try
    SetLength(Stack, 0);
    SP := 0;
    G.CTM := Base;
    G.Fill := InitFill;
    G.TextRender := 0;
    LexInit(L, Data, 0, Length(Data));
    LexNext(L);
    while L.Tok <> ptEOF do
    begin
      Inc(Scan.Ops);
      if Scan.Ops > 20 * 1000 * 1000 then Break;
      if L.Tok <> ptKeyword then
      begin
        try
          O := ParseObj(L, 1);
        except
          on E: EImgFormat do Break;
        end;
        if Ops.Count > 64 then Ops.Delete(0);
        Ops.Add(O);
        Continue;
      end;
      Op := L.TokStr;
      LexNext(L);
      if Op = 'q' then
      begin
        if SP >= Length(Stack) then SetLength(Stack, SP * 2 + 8);
        if SP < 256 then
        begin
          Stack[SP] := G;
          Inc(SP);
        end;
      end
      else if Op = 'Q' then
      begin
        if SP > 0 then
        begin
          Dec(SP);
          G := Stack[SP];
        end;
      end
      else if Op = 'cm' then
      begin
        if Ops.Count >= 6 then
        begin
          M.A := NumArg(Ops, 5); M.B := NumArg(Ops, 4); M.C := NumArg(Ops, 3);
          M.D := NumArg(Ops, 2); M.E := NumArg(Ops, 1); M.F := NumArg(Ops, 0);
          G.CTM := PdfMatMul(M, G.CTM);
        end;
      end
      else if Op = 'g' then SetFillFromOps(1)
      else if Op = 'rg' then SetFillFromOps(3)
      else if Op = 'k' then SetFillFromOps(4)
      else if (Op = 'sc') or (Op = 'scn') then
      begin
        (* count trailing numbers *)
        N := 0;
        while (N < Ops.Count) and (TPdfObj(Ops[Ops.Count - 1 - N]).Kind = pkNumber) do Inc(N);
        if N = 1 then SetFillFromOps(1)
        else if N = 3 then SetFillFromOps(3)
        else if N = 4 then SetFillFromOps(4);
      end
      else if Op = 'Tr' then
        G.TextRender := Round(NumArg(Ops, 0))
      else if (Op = 'Tj') or (Op = 'TJ') or (Op = '''') or (Op = '"') then
      begin
        if (G.TextRender <> 3) and (G.TextRender <> 7) then Scan.HasText := True;
      end
      else if (Op = 'f') or (Op = 'F') or (Op = 'f*') or (Op = 'B') or (Op = 'B*') or
        (Op = 'b') or (Op = 'b*') or (Op = 'S') or (Op = 's') or (Op = 'sh') then
        Scan.HasVector := True
      else if Op = 'Do' then
      begin
        if (Ops.Count > 0) and (TPdfObj(Ops[Ops.Count - 1]).Kind = pkName) then
        begin
          Nm := TPdfObj(Ops[Ops.Count - 1]).Str;
          XObj := F.DictGet(F.DictGet(Res, 'XObject'), Nm);
          if (XObj <> nil) and (XObj.Kind = pkStream) then
          begin
            Sub := F.DictGet(XObj, 'Subtype');
            if (Sub <> nil) and Sub.IsName('Image') then
              AddImage(XObj, Res)
            else if (Sub <> nil) and Sub.IsName('Form') then
            begin
              M := PdfMatIdentity;
              MatObj := F.DictGet(XObj, 'Matrix');
              if (MatObj <> nil) and (MatObj.Kind = pkArray) and (MatObj.Count >= 6) then
              begin
                M.A := F.Resolve(MatObj.Item(0)).AsNum; M.B := F.Resolve(MatObj.Item(1)).AsNum;
                M.C := F.Resolve(MatObj.Item(2)).AsNum; M.D := F.Resolve(MatObj.Item(3)).AsNum;
                M.E := F.Resolve(MatObj.Item(4)).AsNum; M.F := F.Resolve(MatObj.Item(5)).AsNum;
              end;
              XRes := F.DictGet(XObj, 'Resources');
              if XRes = nil then XRes := Res;
              try
                Sd := F.DecodeStream(XObj);
                if Sd.ImageFilter = '' then
                  ScanContent(F, Sd.Data, XRes, PdfMatMul(M, G.CTM), Scan, Depth + 1, G.Fill);
              except
                on E: EImgFormat do F.Warn('form XObject skipped: ' + E.Message);
              end;
            end;
          end;
        end;
      end
      else if Op = 'BI' then
      begin
        (* inline image: key/value pairs up to ID *)
        Inl := TPdfObj.Create(pkStream);
        F.Adopt(Inl);
        while (L.Tok <> ptEOF) and not ((L.Tok = ptKeyword) and (L.TokStr = 'ID')) do
        begin
          if L.Tok = ptName then
          begin
            Nm := L.TokStr;
            LexNext(L);
            try
              V := ParseObj(L, 1);
            except
              on E: EImgFormat do Break;
            end;
            Inl.DictAdd(Nm, V);
          end
          else
            LexNext(L);
        end;
        if L.Tok = ptEOF then Break;
        (* data starts after one whitespace byte following ID *)
        P := L.Pos;
        if (P < Length(Data)) and IsPdfWhite(Data[P]) then Inc(P);
        EndP := -1;
        if (F.DictGet(Inl, 'Filter') = nil) and (F.DictGet(Inl, 'F') = nil) then
        begin
          W := DictAlt(F, Inl, 'Width', 'W').AsInt;
          H := DictAlt(F, Inl, 'Height', 'H').AsInt;
          Bpc := DictAlt(F, Inl, 'BitsPerComponent', 'BPC').AsInt;
          if ImageMaskFlag(F, Inl) then
          begin
            Bpc := 1;
            N := 1;
          end
          else if ResolveColorSpace(F, DictAlt(F, Inl, 'ColorSpace', 'CS'), Res, 0, CS) then
            N := CS.N
          else
            N := 1;
          if (W > 0) and (H > 0) and (Bpc > 0) and (Int64(W) * H * N * Bpc < Int64(MaxInt)) then
            EndP := P + ((W * N * Bpc + 7) div 8) * H;
          if EndP > Length(Data) then EndP := -1;
        end;
        if EndP < 0 then
        begin
          (* search for whitespace EI whitespace *)
          I := P;
          while I + 1 < Length(Data) do
          begin
            if (Data[I] = Ord('E')) and (Data[I + 1] = Ord('I')) and
              ((I = 0) or IsPdfWhite(Data[I - 1])) and
              ((I + 2 >= Length(Data)) or IsPdfWhite(Data[I + 2]) or IsPdfDelim(Data[I + 2])) then
              Break;
            Inc(I);
          end;
          EndP := I;
          if (EndP > P) and IsPdfWhite(Data[EndP - 1]) then Dec(EndP);
        end;
        if EndP < P then EndP := P;
        Inl.OwnData := Copy(Data, P, EndP - P);
        Inl.HasOwnData := True;
        AddImage(Inl, Res);
        (* continue after EI *)
        LexInit(L, Data, EndP, Length(Data));
        LexNext(L);
        while (L.Tok <> ptEOF) and not ((L.Tok = ptKeyword) and (L.TokStr = 'EI')) do
        begin
          LexNext(L);
          if L.Pos - EndP > 16 then Break;
        end;
        if (L.Tok = ptKeyword) and (L.TokStr = 'EI') then LexNext(L);
      end;
      Ops.Clear;
    end;
  finally
    Ops.Free;
  end;
end;

function ContentsData(F: TPdfFile; Page: TPdfObj): TBytes;
var
  C, S: TPdfObj;
  I, N: Integer;
  Sd: TPdfStreamData;
  procedure Append(const B: TBytes);
  begin
    if Length(B) = 0 then Exit;
    SetLength(Result, N + Length(B) + 1);
    Move(B[0], Result[N], Length(B));
    Result[N + Length(B)] := 10;
    N := N + Length(B) + 1;
  end;
begin
  Result := nil;
  N := 0;
  C := F.DictGet(Page, 'Contents');
  if C = nil then Exit;
  if C.Kind = pkStream then
  begin
    Sd := F.DecodeStream(C);
    Append(Sd.Data);
  end
  else if C.Kind = pkArray then
    for I := 0 to C.Count - 1 do
    begin
      S := F.Resolve(C.Item(I));
      if (S <> nil) and (S.Kind = pkStream) then
      begin
        try
          Sd := F.DecodeStream(S);
          Append(Sd.Data);
        except
          on E: EImgFormat do F.Warn('content stream skipped: ' + E.Message);
        end;
      end;
    end;
end;

procedure TPdfReader.Analyse(Index: Integer);
var
  Scan: TContentScan;
  Data: TBytes;
  PageArea, Cov, X0, Y0, X1, Y1, PX, PY, BestArea, A, DpiX, DpiY: Double;
  I, K, IW, IH: Integer;
  Pt: array[0..3, 0..1] of Double;
  Rec: ^TPdfPageRec;
begin
  Rec := @FPages[Index];
  if Rec^.Analysed then Exit;
  Rec^.Analysed := True;
  FillChar(Scan, SizeOf(Scan), 0);
  Scan.Images := nil;
  Scan.Unsupported := '';
  try
    Data := ContentsData(FFile, Rec^.Dict);
    ScanContent(FFile, Data, Rec^.Resources, PdfMatIdentity, Scan, 0, clBlackPx);
  except
    on E: EImgFormat do FFile.Warn('page content: ' + E.Message);
  end;
  SetLength(Scan.Images, Scan.NImages);
  Rec^.Images := Scan.Images;
  if Rec^.Rotate mod 180 = 0 then
  begin
    Rec^.Info.WidthPt := Rec^.Box[2] - Rec^.Box[0];
    Rec^.Info.HeightPt := Rec^.Box[3] - Rec^.Box[1];
  end
  else
  begin
    Rec^.Info.WidthPt := Rec^.Box[3] - Rec^.Box[1];
    Rec^.Info.HeightPt := Rec^.Box[2] - Rec^.Box[0];
  end;
  Rec^.Info.Rotate := Rec^.Rotate;
  Rec^.Info.ImageCount := Scan.NImages;
  Rec^.Info.HasText := Scan.HasText;
  Rec^.Info.HasVector := Scan.HasVector;
  PageArea := Max(1, (Rec^.Box[2] - Rec^.Box[0]) * (Rec^.Box[3] - Rec^.Box[1]));
  Cov := 0;
  BestArea := -1;
  Rec^.Info.NativeDPI := 0;
  for I := 0 to Scan.NImages - 1 do
  begin
    MatApply(Scan.Images[I].CTM, 0, 0, Pt[0, 0], Pt[0, 1]);
    MatApply(Scan.Images[I].CTM, 1, 0, Pt[1, 0], Pt[1, 1]);
    MatApply(Scan.Images[I].CTM, 0, 1, Pt[2, 0], Pt[2, 1]);
    MatApply(Scan.Images[I].CTM, 1, 1, Pt[3, 0], Pt[3, 1]);
    X0 := Pt[0, 0]; X1 := X0; Y0 := Pt[0, 1]; Y1 := Y0;
    for K := 1 to 3 do
    begin
      X0 := Min(X0, Pt[K, 0]); X1 := Max(X1, Pt[K, 0]);
      Y0 := Min(Y0, Pt[K, 1]); Y1 := Max(Y1, Pt[K, 1]);
    end;
    X0 := Max(X0, Rec^.Box[0]); X1 := Min(X1, Rec^.Box[2]);
    Y0 := Max(Y0, Rec^.Box[1]); Y1 := Min(Y1, Rec^.Box[3]);
    if (X1 > X0) and (Y1 > Y0) then Cov := Cov + (X1 - X0) * (Y1 - Y0);
    IW := DictAlt(FFile, Scan.Images[I].Obj, 'Width', 'W').AsInt;
    IH := DictAlt(FFile, Scan.Images[I].Obj, 'Height', 'H').AsInt;
    PX := Sqrt(Sqr(Scan.Images[I].CTM.A) + Sqr(Scan.Images[I].CTM.B));
    PY := Sqrt(Sqr(Scan.Images[I].CTM.C) + Sqr(Scan.Images[I].CTM.D));
    A := PX * PY;
    if (IW > 0) and (IH > 0) and (PX > 0.01) and (PY > 0.01) and (A > BestArea) then
    begin
      BestArea := A;
      DpiX := IW / PX * 72;
      DpiY := IH / PY * 72;
      Rec^.Info.NativeDPI := Max(DpiX, DpiY);
    end;
    (* pdf15 / pdf17: CCITT fax, JBIG2 and JPEG 2000 are decoded (ImgPdfCcitt,
       ImgPdfJbig2, ImgPdfJpx): no filter is reported as unsupported *)
  end;
  Rec^.Info.ImageCoverage := Min(1, Cov / PageArea);
  (* round a DPI within 1% of a whole number *)
  if Rec^.Info.NativeDPI > 0 then
  begin
    if Abs(Rec^.Info.NativeDPI - Round(Rec^.Info.NativeDPI)) < Rec^.Info.NativeDPI * 0.01 then
      Rec^.Info.NativeDPI := Round(Rec^.Info.NativeDPI);
  end;
  Rec^.Info.IsImagePage := (Scan.NImages > 0) and not Scan.HasText and not Scan.HasVector and
    (Rec^.Info.ImageCoverage >= 0.5);
end;

function TPdfReader.PageInfo(Index: Integer): TPdfPageInfo;
begin
  if (Index < 0) or (Index >= Length(FPages)) then PdfFail('page index out of range');
  Analyse(Index);
  Result := FPages[Index].Info;
end;

function TPdfReader.ImageDPI(Index: Integer): Double;
begin
  Result := PageInfo(Index).NativeDPI;
end;

(* user space -> device pixels for the page at DPI *)
(* ---- pdf14 ---- *)
function TPdfReader.PageDict(Index: Integer): TPdfObj;
begin
  Result := FPages[Index].Dict;
end;

function TPdfReader.PageResources(Index: Integer): TPdfObj;
begin
  Result := FPages[Index].Resources;
end;

function TPdfReader.PageMatrix(Index: Integer; DPI: Double; out W, H: Integer): TPdfMatrix;
begin
  Result := PageToDevice(Index, DPI, W, H);
end;
(* ---- end pdf14 ---- *)

function TPdfReader.PageToDevice(Index: Integer; DPI: Double; out W, H: Integer): TPdfMatrix;
var
  Rec: TPdfPageRec;
  S, BW, BH: Double;
  T, Rot: TPdfMatrix;
begin
  Rec := FPages[Index];
  S := DPI / 72;
  BW := Rec.Box[2] - Rec.Box[0];
  BH := Rec.Box[3] - Rec.Box[1];
  (* move the crop box to the origin *)
  T := PdfMatIdentity;
  T.E := -Rec.Box[0];
  T.F := -Rec.Box[1];
  (* rotate clockwise by /Rotate in display; then flip y *)
  Rot := PdfMatIdentity;
  case Rec.Rotate of
    90:
      begin
        (* (x,y) -> (y, BW - x) in a BH x BW box, y up *)
        Rot.A := 0; Rot.B := -1; Rot.C := 1; Rot.D := 0; Rot.E := 0; Rot.F := BW;
      end;
    180:
      begin
        Rot.A := -1; Rot.B := 0; Rot.C := 0; Rot.D := -1; Rot.E := BW; Rot.F := BH;
      end;
    270:
      begin
        Rot.A := 0; Rot.B := 1; Rot.C := -1; Rot.D := 0; Rot.E := BH; Rot.F := 0;
      end;
  end;
  Result := PdfMatMul(T, Rot);
  if Rec.Rotate mod 180 <> 0 then
  begin
    W := Max(1, Round(BH * S));
    H := Max(1, Round(BW * S));
  end
  else
  begin
    W := Max(1, Round(BW * S));
    H := Max(1, Round(BH * S));
  end;
  (* scale and flip: device y = H - y * S *)
  T := PdfMatIdentity;
  T.A := S;
  T.D := -S;
  T.F := H;
  Result := PdfMatMul(Result, T);
end;

function TPdfReader.DecodePageImage(Index, ImgIndex: Integer): TRaster;
var
  Pi: TPdfPlacedImage;
begin
  Analyse(Index);
  if (ImgIndex < 0) or (ImgIndex >= Length(FPages[Index].Images)) then PdfFail('image index out of range');
  Pi := FPages[Index].Images[ImgIndex];
  Result := DecodeImageStream(FFile, Pi.Obj, Pi.Res, Pi.Fill, 0);
end;

function ChooseDPI(const Info: TPdfPageInfo; DPI: Double): Double;
var
  MaxSide: Double;
begin
  if DPI <= 0 then DPI := Info.NativeDPI;
  if DPI <= 0 then DPI := 150;
  if DPI > 2400 then DPI := 2400;
  MaxSide := Max(Info.WidthPt, Info.HeightPt);
  if MaxSide * DPI / 72 > MaxPagePixels then DPI := MaxPagePixels * 72 / Max(1, MaxSide);
  Result := DPI;
end;

(* draws Img mapped by M (unit square -> device) into Dest *)
procedure DrawMapped(Dest, Img: TRaster; const M: TPdfMatrix);
var
  Inv: TPdfMatrix;
  X0, Y0, X1, Y1, X, Y, IX, IY, K: Integer;
  Pt: array[0..3, 0..1] of Double;
  U, V, FX, FY, ScaleX, ScaleY: Double;
  Nearest: Boolean;
  P: PPixel;
  Px: TPixel;
  MinX, MaxX, MinY, MaxY: Double;
begin
  if not MatInvert(M, Inv) then Exit;
  MatApply(M, 0, 0, Pt[0, 0], Pt[0, 1]);
  MatApply(M, 1, 0, Pt[1, 0], Pt[1, 1]);
  MatApply(M, 0, 1, Pt[2, 0], Pt[2, 1]);
  MatApply(M, 1, 1, Pt[3, 0], Pt[3, 1]);
  MinX := Pt[0, 0]; MaxX := MinX; MinY := Pt[0, 1]; MaxY := MinY;
  for K := 1 to 3 do
  begin
    MinX := Min(MinX, Pt[K, 0]); MaxX := Max(MaxX, Pt[K, 0]);
    MinY := Min(MinY, Pt[K, 1]); MaxY := Max(MaxY, Pt[K, 1]);
  end;
  X0 := Max(0, Floor(MinX));
  Y0 := Max(0, Floor(MinY));
  X1 := Min(Dest.Width, Ceil(MaxX));
  Y1 := Min(Dest.Height, Ceil(MaxY));
  if (X1 <= X0) or (Y1 <= Y0) then Exit;
  (* device pixels per image pixel *)
  ScaleX := Sqrt(Sqr(M.A) + Sqr(M.B)) / Img.Width;
  ScaleY := Sqrt(Sqr(M.C) + Sqr(M.D)) / Img.Height;
  Nearest := (Abs(ScaleX - 1) < 0.02) and (Abs(ScaleY - 1) < 0.02) or
    (ScaleX > 1.5) and (ScaleY > 1.5) and (Img.Width * Img.Height < 64 * 64);
  for Y := Y0 to Y1 - 1 do
  begin
    P := Dest.PixelPtr(X0, Y);
    for X := X0 to X1 - 1 do
    begin
      MatApply(Inv, X + 0.5, Y + 0.5, U, V);
      if (U >= 0) and (U < 1) and (V > 0) and (V <= 1) then
      begin
        FX := U * Img.Width;
        FY := (1 - V) * Img.Height;
        if Nearest then
        begin
          IX := Min(Img.Width - 1, Trunc(FX));
          IY := Min(Img.Height - 1, Trunc(FY));
          Px := Img.PixelPtr(IX, IY)^;
        end
        else
          Px := Img.SampleBilinear(FX - 0.5, FY - 0.5);
        if Px.A = 255 then P^ := Px
        else if Px.A > 0 then BlendPixel(P^, Px, bmNormal, 255);
      end;
      Inc(P);
    end;
  end;
end;

function TPdfReader.RenderPageImages(Index: Integer; DPI: Double; const Background: TPixel): TRaster;
var
  Info: TPdfPageInfo;
  W, H, I: Integer;
  Dev, M: TPdfMatrix;
  Img: TRaster;
  Pi: TPdfPlacedImage;
begin
  Info := PageInfo(Index);
  DPI := ChooseDPI(Info, DPI);
  Dev := PageToDevice(Index, DPI, W, H);
  Result := TRaster.Create(W, H, Background);
  try
    for I := 0 to High(FPages[Index].Images) do
    begin
      Pi := FPages[Index].Images[I];
      try
        Img := DecodeImageStream(FFile, Pi.Obj, Pi.Res, Pi.Fill, 0);
      except
        on E: EImgFormat do
        begin
          FFile.Warn(Format('page %d, image %d: %s', [Index + 1, I + 1, E.Message]));
          Continue;
        end;
      end;
      try
        M := PdfMatMul(Pi.CTM, Dev);
        DrawMapped(Result, Img, M);
      finally
        Img.Free;
      end;
    end;
  except
    Result.Free;
    raise;
  end;
end;

function TPdfReader.PageImagesDocument(Index: Integer; DPI: Double): TImgDocument;
var
  Info: TPdfPageInfo;
  W, H, I, K, X0, Y0, X1, Y1: Integer;
  Dev, M, Inv: TPdfMatrix;
  Img, Canvas: TRaster;
  Pi: TPdfPlacedImage;
  Pt: array[0..3, 0..1] of Double;
  MinX, MaxX, MinY, MaxY: Double;
  O: TImgObject;
  Axis: Boolean;
begin
  Info := PageInfo(Index);
  if Info.ImageCount = 0 then
  begin
    Result := nil;
    Exit;
  end;
  DPI := ChooseDPI(Info, DPI);
  Dev := PageToDevice(Index, DPI, W, H);
  Result := TImgDocument.Create(W, H, clWhitePx);
  try
    Result.DPI := Max(1, Round(DPI));
    Result[0].Name := 'Page';
    for I := 0 to High(FPages[Index].Images) do
    begin
      Pi := FPages[Index].Images[I];
      try
        Img := DecodeImageStream(FFile, Pi.Obj, Pi.Res, Pi.Fill, 0);
      except
        on E: EImgFormat do
        begin
          FFile.Warn(Format('page %d, image %d: %s', [Index + 1, I + 1, E.Message]));
          Continue;
        end;
      end;
      try
        M := PdfMatMul(Pi.CTM, Dev);
        MatApply(M, 0, 0, Pt[0, 0], Pt[0, 1]);
        MatApply(M, 1, 0, Pt[1, 0], Pt[1, 1]);
        MatApply(M, 0, 1, Pt[2, 0], Pt[2, 1]);
        MatApply(M, 1, 1, Pt[3, 0], Pt[3, 1]);
        MinX := Pt[0, 0]; MaxX := MinX; MinY := Pt[0, 1]; MaxY := MinY;
        for K := 1 to 3 do
        begin
          MinX := Min(MinX, Pt[K, 0]); MaxX := Max(MaxX, Pt[K, 0]);
          MinY := Min(MinY, Pt[K, 1]); MaxY := Max(MaxY, Pt[K, 1]);
        end;
        X0 := Round(MinX); Y0 := Round(MinY); X1 := Round(MaxX); Y1 := Round(MaxY);
        if (X1 - X0 < 1) or (Y1 - Y0 < 1) or (X1 - X0 > MaxPagePixels) or (Y1 - Y0 > MaxPagePixels) then
          Continue;
        (* axis-aligned and unflipped at native scale: keep the pixels as they are *)
        Axis := (Abs(M.B) < 1E-6) and (Abs(M.C) < 1E-6) and (M.A > 0) and (M.D < 0) and
          (Abs(M.A - Img.Width) < 1) and (Abs(-M.D - Img.Height) < 1);
        O := TImgObject.Create(Format('Image %d', [I + 1]), 1, 1);
        if Axis then
        begin
          O.Raster.Assign(Img);
        end
        else
        begin
          Canvas := TRaster.Create(X1 - X0, Y1 - Y0, clTransparentPx);
          try
            M.E := M.E - X0;
            M.F := M.F - Y0;
            if MatInvert(M, Inv) then DrawMapped(Canvas, Img, M);
            O.Raster.Assign(Canvas);
          finally
            Canvas.Free;
          end;
        end;
        O.Left := X0;
        O.Top := Y0;
        Result.AddObject(O);
      finally
        Img.Free;
      end;
    end;
    Result.Modified := False;
  except
    Result.Free;
    raise;
  end;
end;

(* ====================================================================== *)
(* import helpers / registry                                              *)
(* ====================================================================== *)

function DefaultPdfImportOptions: TPdfImportOptions;
begin
  Result.Mode := pmAuto;
  Result.DPI := 0;
  Result.EachImage := False;
  (* ---- pdf14 ---- *)
  Result.Engine := peAuto;
  Result.TextLayers := False;
  Result.KeepPageText := False;
  Result.Annotations := True;
  (* ---- end pdf14 ---- *)
  Result.OverprintPreview := False;   (* pdf15 *)
end;

(* ---- pdf14: a page through the system renderer or the built-in one;
   Runs gets the page's text lines when Opts.TextLayers (built-in only) *)
const
  MaxBuiltinPixels = 120 * 1000 * 1000;

function RenderWholePage(R: TPdfReader; Index: Integer; const Opts: TPdfImportOptions;
  DPI: Double; out Runs: TPdfTextRunArray): TRaster;
var
  RO: TPdfRenderOptions;
  Info: TPdfPageInfo;
  UU, Px: Double;
  UseSystem: Boolean;
begin
  Result := nil;
  Runs := nil;
  (* text layers need the built-in renderer's text *)
  UseSystem := Assigned(PdfPageRenderer) and (Opts.Engine <> peBuiltin) and not Opts.TextLayers and
    not Opts.OverprintPreview;   (* pdf15 *)
  if UseSystem then
  begin
    try
      Result := PdfPageRenderer(R.Data, Index, DPI);
    except
      on E: Exception do
      begin
        R.PdfFile.Warn('system PDF renderer: ' + E.Message);
        Result := nil;
      end;
    end;
    if Result <> nil then Exit;
  end;
  Info := R.PageInfo(Index);
  UU := R.PdfFile.DictNum(R.PageDict(Index), 'UserUnit', 1);
  if (UU <= 0) or (UU > 1000) then UU := 1;
  Px := (Info.WidthPt * UU * DPI / 72) * (Info.HeightPt * UU * DPI / 72);
  if Px > MaxBuiltinPixels then DPI := DPI * Sqrt(MaxBuiltinPixels / Px);
  RO := DefaultPdfRenderOptions;
  RO.DPI := DPI;
  RO.Annotations := Opts.Annotations;
  RO.CollectText := Opts.TextLayers;
  RO.HideText := Opts.TextLayers and not Opts.KeepPageText;
  RO.OverprintPreview := Opts.OverprintPreview;   (* pdf15 *)
  Result := PdfRenderPage(R, Index, RO, Runs);
end;

(* the text runs of a page as text objects of Doc (above the page) *)
procedure AddPageText(Doc: TImgDocument; const Runs: TPdfTextRunArray; OX, OY: Integer);
begin
  if Length(Runs) > 0 then PdfAddTextLayers(Doc, PdfMergeTextRuns(Runs), OX, OY);
end;
(* ---- end pdf14 ---- *)

(* ---- pdf14: the raster of a page and, for rendered pages with
   Opts.TextLayers, its text ---- *)
function PdfPageToRasterEx(R: TPdfReader; Index: Integer; const Opts: TPdfImportOptions;
  out DPIUsed: Double; out Runs: TPdfTextRunArray): TRaster;
var
  Info: TPdfPageInfo;
  UseRender: Boolean;
begin
  Runs := nil;
  Info := R.PageInfo(Index);
  UseRender := (Opts.Mode = pmRender) or ((Opts.Mode = pmAuto) and not Info.IsImagePage);
  if UseRender then
  begin
    DPIUsed := Opts.DPI;
    if DPIUsed <= 0 then
    begin
      DPIUsed := Info.NativeDPI;
      if DPIUsed <= 0 then DPIUsed := 150;
    end;
    DPIUsed := ChooseDPI(Info, DPIUsed);
    Result := RenderWholePage(R, Index, Opts, DPIUsed, Runs);
    if Result = nil then PdfFail(Format('page %d could not be rendered', [Index + 1]));
    Exit;
  end;
  if Info.ImageCount = 0 then
  begin
    if Info.HasText or Info.HasVector then
      PdfFail(Format('page %d has no images (only text or drawings), and full page rendering ' +
        'is not available here', [Index + 1]))
    else
      PdfFail(Format('page %d is empty', [Index + 1]));
  end;
  DPIUsed := ChooseDPI(Info, Opts.DPI);
  Result := R.RenderPageImages(Index, DPIUsed, clWhitePx);
end;

function PdfPageToRaster(R: TPdfReader; Index: Integer; const Opts: TPdfImportOptions;
  out DPIUsed: Double): TRaster;
var
  Runs: TPdfTextRunArray;
  O: TPdfImportOptions;
begin
  O := Opts;
  O.TextLayers := False;
  Result := PdfPageToRasterEx(R, Index, O, DPIUsed, Runs);
end;
(* ---- end pdf14 ---- *)

function PdfPageToDocument(R: TPdfReader; Index: Integer; const Opts: TPdfImportOptions): TImgDocument;
var
  Ras: TRaster;
  D: Double;
  Info: TPdfPageInfo;
  Runs: TPdfTextRunArray;
begin
  Info := R.PageInfo(Index);
  if Opts.EachImage and (Opts.Mode <> pmRender) and (Info.ImageCount > 0) then
  begin
    Result := R.PageImagesDocument(Index, Opts.DPI);
    if Result <> nil then Exit;
  end;
  Ras := PdfPageToRasterEx(R, Index, Opts, D, Runs);
  try
    Result := TImgDocument.Create(Ras.Width, Ras.Height, clTransparentPx);
    Result[0].Raster.Assign(Ras);
    Result[0].Name := Format('Page %d', [Index + 1]);
    Result.DPI := Max(1, Round(D));
    (* ---- pdf14 ---- *)
    try
      AddPageText(Result, Runs, 0, 0);
      Result.ActiveIndex := 0;
    except
      Result.Free;
      raise;
    end;
    (* ---- end pdf14 ---- *)
    Result.Modified := False;
  finally
    Ras.Free;
  end;
end;

function PdfPagesToDocument(R: TPdfReader; const Pages: array of Integer;
  const Opts: TPdfImportOptions): TImgDocument;
var
  I, MW, MH: Integer;
  Rasters: array of TRaster;
  DPIs: array of Double;
  D: Double;
  O: TImgObject;
  Texts: array of TPdfTextRunArray;
begin
  if Length(Pages) = 0 then PdfFail('no pages selected');
  SetLength(Rasters, Length(Pages));
  SetLength(DPIs, Length(Pages));
  SetLength(Texts, Length(Pages));
  try
    MW := 1;
    MH := 1;
    for I := 0 to High(Pages) do
    begin
      Rasters[I] := PdfPageToRasterEx(R, Pages[I], Opts, D, Texts[I]);
      DPIs[I] := D;
      MW := Max(MW, Rasters[I].Width);
      MH := Max(MH, Rasters[I].Height);
    end;
    Result := TImgDocument.Create(MW, MH, clTransparentPx);
    try
      Result.DPI := Max(1, Round(DPIs[0]));
      Result[0].Raster.Assign(Rasters[0]);
      Result[0].Name := Format('Page %d', [Pages[0] + 1]);
      AddPageText(Result, Texts[0], 0, 0);   (* pdf14 *)
      for I := 1 to High(Pages) do
      begin
        O := TImgObject.Create(Format('Page %d', [Pages[I] + 1]), 1, 1);
        O.Raster.Assign(Rasters[I]);
        Result.AddObject(O);
        AddPageText(Result, Texts[I], 0, 0);   (* pdf14 *)
      end;
      Result.ActiveIndex := 0;
      Result.Modified := False;
    except
      Result.Free;
      raise;
    end;
  finally
    for I := 0 to High(Rasters) do Rasters[I].Free;
  end;
end;

function IsPdfHeader(const Header: TBytes): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to Length(Header) - 5 do
    if (Header[I] = Ord('%')) and (Header[I + 1] = Ord('P')) and (Header[I + 2] = Ord('D')) and
      (Header[I + 3] = Ord('F')) and (Header[I + 4] = Ord('-')) then
    begin
      Result := True;
      Exit;
    end;
end;

function ReadAllBytes(S: TStream): TBytes;
var
  N: Int64;
begin
  Result := nil;
  N := S.Size - S.Position;
  if N <= 0 then PdfFail('empty file');
  if N > MaxInt - 16 then PdfFail('file too large');
  SetLength(Result, N);
  S.ReadBuffer(Result[0], N);
end;

(* registry loader: the first page (rendered when it has no images and a
   renderer is available) *)
function LoadPdfDoc(S: TStream): TImgDocument;
var
  R: TPdfReader;
begin
  R := TPdfReader.Create(ReadAllBytes(S));
  try
    Result := PdfPageToDocument(R, 0, DefaultPdfImportOptions);
  finally
    R.Free;
  end;
end;

procedure SavePdfDoc(Doc: TImgDocument; S: TStream);
begin
  SavePdf(Doc, S, DefaultPdfExportOptions);
end;

initialization
  RegisterImageFormat('.pdf', 'PDF document', LoadPdfDoc, SavePdfDoc, IsPdfHeader);
end.
