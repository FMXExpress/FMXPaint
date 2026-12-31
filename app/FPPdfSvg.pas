unit FPPdfSvg;

(*
  FMXPaint - PDF and SVG in the application.

  - Installs the engine hooks: JPEG decoding through FMX for PDF and SVG
    images, FMX text for SVG <text>, and on Windows 10+ full page rendering
    of PDF files through the Windows.Data.Pdf WinRT API (declared here and
    loaded at run time, so older systems simply do without it).
    pdf14: elsewhere, and on request on Windows, pages are rendered by the
    built-in renderer (ImgPdfRender).
  - Import dialogs: PDF (page picker with thumbnails, render or extract
    images, resolution, renderer, text as editable text layers, pages as
    objects or separate images) and SVG
    (output size / resolution).
  - Export dialogs: PDF (compression, paper, placement, margins, pages)
    and SVG (objects as images or flattened).
  The command parameters are plain records (TPdfOpenParams, TSvgOpenParams,
  TPdfExportOptions, TSvgExportOptions), separate from the dialogs.
*)

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.StdCtrls, FMX.Edit,
  FMX.ListBox, FMX.Layouts, FMX.SpinBox, FMX.Objects, FMX.Dialogs,
  ImgCore, ImgGif, ImgFile, ImgPng, ImgPdfParser, ImgPdf, ImgSvg, ImgAnim,
  FPBridge, FPDialogs;

type
  TPdfPageList = array of Integer;

  TPdfOpenParams = record
    Pages: TPdfPageList;        (* 0-based page numbers *)
    Import: TPdfImportOptions;
    Separate: Boolean;          (* one image per page instead of one object per page *)
  end;

  TSvgOpenParams = record
    Width, Height: Integer;     (* output size in pixels *)
    DPI: Integer;               (* 96 = the SVG's own size *)
    WhiteBackground: Boolean;
  end;

  TDocumentArray = array of TImgDocument;
  TTitleArray = array of string;

var
  (* last export choices (kept for the session) *)
  LastPdfExport: TPdfExportOptions;
  LastSvgExport: TSvgExportOptions;

function IsPdfSvgExt(const Ext: string): Boolean;

(* File > Open of a .pdf / .svg / .svgz: asks for the import options and
   returns the documents to add with their tab titles; False when the user
   cancelled. The documents have no file name: saving asks where to, so
   the source file is never overwritten by a raster copy. *)
function ImportPdfSvgFile(const FileName: string; out Docs: TDocumentArray;
  out Titles: TTitleArray): Boolean;

(* asks for the export options of Ext (.pdf, .svg, .svgz); False on Cancel.
   The choice is kept for SavePdfSvgFile and later saves. *)
function AskPdfSvgExportOptions(Doc: TImgDocument; const Ext: string): Boolean;
procedure SavePdfSvgFile(Doc: TImgDocument; const FileName: string);

function DlgPdfOpen(R: TPdfReader; const Title: string; var P: TPdfOpenParams): Boolean;
function DlgSvgOpen(const Title: string; IntrinsicW, IntrinsicH: Double; var P: TSvgOpenParams): Boolean;
function DlgPdfExport(Doc: TImgDocument; var O: TPdfExportOptions): Boolean;
function DlgSvgExport(Doc: TImgDocument; var O: TSvgExportOptions): Boolean;

(* True when Windows can render PDF pages (Windows.Data.Pdf) *)
function PdfPageRenderingAvailable: Boolean;

implementation

uses
{$IFDEF MSWINDOWS}
  Winapi.Windows, Winapi.ActiveX,
{$ENDIF}
  System.IOUtils,
  ImgPdfRender, ImgPdfFont, (* pdf14: the built-in page renderer *)
  ImgJpegCmyk; (* Pascal JPEG decoder, colour-managed CMYK *)

function IsPdfSvgExt(const Ext: string): Boolean;
var
  E: string;
begin
  E := LowerCase(Ext);
  Result := (E = '.pdf') or (E = '.svg') or (E = '.svgz');
end;

(* ====================================================================== *)
(* hooks                                                                  *)
(* ====================================================================== *)

function FmxDecodeImage(const Data: TBytes): TRaster;
var
  MS: TMemoryStream;
begin
  Result := nil;
  if Length(Data) = 0 then Exit;
  MS := TMemoryStream.Create;
  try
    MS.WriteBuffer(Data[0], Length(Data));
    MS.Position := 0;
    try
      Result := DecodeRasterFromStream(MS);
    except
      Result := nil;
    end;
  finally
    MS.Free;
  end;
end;

(* --- JPEG in PDF / SVG: the Pascal decoder (exact, CMYK colour-managed),
   FMX for what it cannot read (e.g. arithmetic coding) --- *)
function PascalDecodeJpeg(const Data: TBytes): TRaster;
begin
  Result := JpegDecodeManaged(Data);
  if Result = nil then Result := FmxDecodeImage(Data);
end;
(* --- end JPEG --- *)

(* SVG text: FMX draws the line; the raster is cropped to the text origin *)
function FmxSvgText(const Text, Family: string; SizePx: Double; Bold, Italic: Boolean;
  out Baseline: Double): TRaster;
var
  P: TTextParams;
  Full: TRaster;
  Pad, W, H, Y: Integer;
  Fam: string;
begin
  Result := nil;
  Baseline := 0;
  if (SizePx < 0.5) or (SizePx > 2000) then Exit;
  Fam := Trim(Family);
  if Pos(',', Fam) > 0 then Fam := Trim(Copy(Fam, 1, Pos(',', Fam) - 1));
  if (Fam = '') or SameText(Fam, 'sans-serif') then Fam := 'Arial'
  else if SameText(Fam, 'serif') then Fam := 'Times New Roman'
  else if SameText(Fam, 'monospace') then Fam := 'Courier New';
  P.Text := Text;
  P.FontFamily := Fam;
  P.FontSize := SizePx;
  P.Bold := Bold;
  P.Italic := Italic;
  P.Color := MakePixel(0, 0, 0);
  Full := RenderTextToRaster(P);
  try
    (* RenderTextToRaster pads by Max(2, size / 6) on every side *)
    Pad := Max(2, Round(SizePx / 6));
    W := Full.Width - 2 * Pad;
    H := Full.Height;
    if W < 1 then Exit;
    Result := TRaster.Create(W, H);
    for Y := 0 to H - 1 do
      Move(Full.PixelPtr(Pad, Y)^, Result.PixelPtr(0, Y)^, W * SizeOf(TPixel));
    (* typical ascent: about 0.8 of the line height above the baseline *)
    Baseline := Pad + (H - 2 * Pad) * 0.8;
  finally
    Full.Free;
  end;
end;

{$IFDEF MSWINDOWS}
(* ---------------------------------------------------------------------- *)
(* Windows.Data.Pdf (WinRT), declared from the Windows SDK metadata       *)
(* ---------------------------------------------------------------------- *)

type
  HSTRING = type Pointer;

  TRtSize = record
    Width, Height: Single;
  end;

  TRtColor = record
    A, R, G, B: Byte;
  end;

  IRtInspectable = interface(IUnknown)
    ['{AF86E2E0-B12D-4C6A-9C5A-D7AA65101E90}']
    function GetIids(out IidCount: Cardinal; out Iids: Pointer): HResult; stdcall;
    function GetRuntimeClassName(out ClassName: HSTRING): HResult; stdcall;
    function GetTrustLevel(out Level: Integer): HResult; stdcall;
  end;

  IRtAsyncInfo = interface(IRtInspectable)
    ['{00000036-0000-0000-C000-000000000046}']
    function get_Id(out Id: Cardinal): HResult; stdcall;
    function get_Status(out Status: Integer): HResult; stdcall;
    function get_ErrorCode(out Code: HResult): HResult; stdcall;
    function Cancel: HResult; stdcall;
    function Close: HResult; stdcall;
  end;

  IRtAsyncAction = interface(IRtInspectable)
    ['{5A648006-843A-4DA9-865B-9D26E5DFAD7B}']
    function put_Completed(Handler: Pointer): HResult; stdcall;
    function get_Completed(out Handler: Pointer): HResult; stdcall;
    function GetResults: HResult; stdcall;
  end;

  IRtPdfPageRenderOptions = interface(IRtInspectable)
    ['{3C98056F-B7CF-4C29-9A04-52D90267F425}']
    function get_SourceRect(out Value: Pointer): HResult; stdcall;  (* not used *)
    function put_SourceRect(Value: Pointer): HResult; stdcall;      (* not used *)
    function get_DestinationWidth(out Value: Cardinal): HResult; stdcall;
    function put_DestinationWidth(Value: Cardinal): HResult; stdcall;
    function get_DestinationHeight(out Value: Cardinal): HResult; stdcall;
    function put_DestinationHeight(Value: Cardinal): HResult; stdcall;
    function get_BackgroundColor(out Value: TRtColor): HResult; stdcall;
    function put_BackgroundColor(Value: TRtColor): HResult; stdcall;
  end;

  IRtPdfPage = interface(IRtInspectable)
    ['{9DB4B0C8-5320-4CFC-AD76-493FDAD0E594}']
    function RenderToStreamAsync(const Output: IUnknown; out Op: IRtAsyncAction): HResult; stdcall;
    function RenderWithOptionsToStreamAsync(const Output: IUnknown; const Options: IRtPdfPageRenderOptions;
      out Op: IRtAsyncAction): HResult; stdcall;
    function PreparePageAsync(out Op: IRtAsyncAction): HResult; stdcall;
    function get_Index(out Value: Cardinal): HResult; stdcall;
    function get_Size(out Value: TRtSize): HResult; stdcall;
  end;

  IRtPdfDocument = interface(IRtInspectable)
    ['{AC7EBEDD-80FA-4089-846E-81B77FF5A86C}']
    function GetPage(Index: Cardinal; out Page: IRtPdfPage): HResult; stdcall;
    function get_PageCount(out Value: Cardinal): HResult; stdcall;
    function get_IsPasswordProtected(out Value: ByteBool): HResult; stdcall;
  end;

  (* IAsyncOperation<PdfDocument>: reached through the returned pointer only *)
  IRtAsyncOpPdfDocument = interface(IRtInspectable)
    function put_Completed(Handler: Pointer): HResult; stdcall;
    function get_Completed(out Handler: Pointer): HResult; stdcall;
    function GetResults(out Doc: IRtPdfDocument): HResult; stdcall;
  end;

  IRtPdfDocumentStatics = interface(IRtInspectable)
    ['{433A0B5F-C007-4788-90F2-08143D922599}']
    function LoadFromFileAsync(F: Pointer; out Op: IRtAsyncOpPdfDocument): HResult; stdcall;
    function LoadFromFileWithPasswordAsync(F: Pointer; Pw: HSTRING; out Op: IRtAsyncOpPdfDocument): HResult; stdcall;
    function LoadFromStreamAsync(const Stream: IUnknown; out Op: IRtAsyncOpPdfDocument): HResult; stdcall;
  end;

  TRoGetActivationFactory = function(ClassId: HSTRING; const Iid: TGUID; out Factory): HResult; stdcall;
  TRoActivateInstance = function(ClassId: HSTRING; out Instance: IRtInspectable): HResult; stdcall;
  TWindowsCreateString = function(Src: PWideChar; Len: Cardinal; out S: HSTRING): HResult; stdcall;
  TWindowsDeleteString = function(S: HSTRING): HResult; stdcall;
  TCreateRAStreamOverStream = function(const Stream: IStream; Options: Integer; const Iid: TGUID;
    out Res): HResult; stdcall;

const
  IID_IRandomAccessStream: TGUID = '{905A0FE1-BC53-11DF-8C49-001E4FC686DA}';
  RtAsyncStarted = 0;
  RtAsyncCompleted = 1;

var
  RtLoaded: Integer = 0;   (* 0 not tried, 1 available, -1 not available *)
  RoGetActivationFactory: TRoGetActivationFactory;
  RoActivateInstance: TRoActivateInstance;
  WindowsCreateString: TWindowsCreateString;
  WindowsDeleteString: TWindowsDeleteString;
  CreateRAStreamOverStream: TCreateRAStreamOverStream;
  (* the document of the last rendered file, kept for further pages *)
  CachedDoc: IRtPdfDocument;
  CachedKey: string;

function RtLoad: Boolean;
var
  Combase, Shcore: HMODULE;
begin
  if RtLoaded = 0 then
  begin
    RtLoaded := -1;
    Combase := LoadLibrary('combase.dll');
    Shcore := LoadLibrary('shcore.dll');
    if (Combase <> 0) and (Shcore <> 0) then
    begin
      @RoGetActivationFactory := GetProcAddress(Combase, 'RoGetActivationFactory');
      @RoActivateInstance := GetProcAddress(Combase, 'RoActivateInstance');
      @WindowsCreateString := GetProcAddress(Combase, 'WindowsCreateString');
      @WindowsDeleteString := GetProcAddress(Combase, 'WindowsDeleteString');
      @CreateRAStreamOverStream := GetProcAddress(Shcore, 'CreateRandomAccessStreamOverStream');
      if Assigned(RoGetActivationFactory) and Assigned(RoActivateInstance) and
        Assigned(WindowsCreateString) and Assigned(WindowsDeleteString) and
        Assigned(CreateRAStreamOverStream) then RtLoaded := 1;
    end;
  end;
  Result := RtLoaded = 1;
end;

function RtStatics(out Statics: IRtPdfDocumentStatics): Boolean;
const
  Cls: string = 'Windows.Data.Pdf.PdfDocument';
var
  H: HSTRING;
begin
  Result := False;
  Statics := nil;
  if not RtLoad then Exit;
  if Failed(WindowsCreateString(PWideChar(Cls), Length(Cls), H)) then Exit;
  try
    Result := Succeeded(RoGetActivationFactory(H, IRtPdfDocumentStatics, Statics)) and (Statics <> nil);
  finally
    WindowsDeleteString(H);
  end;
end;

function RtNewRenderOptions(out O: IRtPdfPageRenderOptions): Boolean;
const
  Cls: string = 'Windows.Data.Pdf.PdfPageRenderOptions';
var
  H: HSTRING;
  Inst: IRtInspectable;
begin
  Result := False;
  O := nil;
  if Failed(WindowsCreateString(PWideChar(Cls), Length(Cls), H)) then Exit;
  try
    if Succeeded(RoActivateInstance(H, Inst)) and (Inst <> nil) then
      Result := Succeeded(Inst.QueryInterface(IRtPdfPageRenderOptions, O)) and (O <> nil);
  finally
    WindowsDeleteString(H);
  end;
end;

(* waits for an async operation; True when it completed *)
function RtWait(const Op: IUnknown; TimeoutMs: Cardinal): Boolean;
var
  Info: IRtAsyncInfo;
  Status: Integer;
  T0: UInt64;
begin
  Result := False;
  if (Op = nil) or Failed(Op.QueryInterface(IRtAsyncInfo, Info)) then Exit;
  T0 := TThread.GetTickCount64;
  repeat
    if Failed(Info.get_Status(Status)) then Exit;
    if Status <> RtAsyncStarted then Break;
    Sleep(2);
  until TThread.GetTickCount64 - T0 > TimeoutMs;
  Result := Status = RtAsyncCompleted;
  if Status = RtAsyncStarted then Info.Cancel;
end;

function RtStreamOver(const S: IStream; out RAS: IUnknown): Boolean;
begin
  RAS := nil;
  Result := Succeeded(CreateRAStreamOverStream(S, 0, IID_IRandomAccessStream, RAS)) and (RAS <> nil);
end;

function DataKey(const Data: TBytes): string;
var
  I: Integer;
  H: Cardinal;
begin
  H := 2166136261;
  for I := 0 to Min(High(Data), 65535) do H := (H xor Data[I]) * 16777619;
  for I := Max(0, Length(Data) - 65536) to High(Data) do H := (H xor Data[I]) * 16777619;
  Result := IntToStr(Length(Data)) + ':' + IntToHex(H, 8);
end;

function RtOpenDocument(const Data: TBytes): IRtPdfDocument;
var
  Statics: IRtPdfDocumentStatics;
  Src: TBytesStream;
  Adapter: IStream;
  RAS: IUnknown;
  Op: IRtAsyncOpPdfDocument;
  Key: string;
begin
  Result := nil;
  Key := DataKey(Data);
  if (CachedDoc <> nil) and (CachedKey = Key) then Exit(CachedDoc);
  if not RtStatics(Statics) then Exit;
  Src := TBytesStream.Create(Copy(Data, 0, Length(Data)));
  Adapter := TStreamAdapter.Create(Src, soOwned);
  if not RtStreamOver(Adapter, RAS) then Exit;
  if Failed(Statics.LoadFromStreamAsync(RAS, Op)) or (Op = nil) then Exit;
  if not RtWait(Op, 60000) then Exit;
  if Failed(Op.GetResults(Result)) then Result := nil;
  if Result <> nil then
  begin
    CachedDoc := Result;
    CachedKey := Key;
  end;
end;

function WinRtRenderPdfPage(const Data: TBytes; PageIndex: Integer; DPI: Double): TRaster;
var
  Doc: IRtPdfDocument;
  Page: IRtPdfPage;
  Opts: IRtPdfPageRenderOptions;
  Sz: TRtSize;
  Count: Cardinal;
  Mem: IStream;
  RAS: IUnknown;
  Act: IRtAsyncAction;
  St: TStatStg;
  Png: TBytes;
  Got: FixedUInt;
  NewPos: UInt64;
  W, H, D: Integer;
  White: TRtColor;
begin
  Result := nil;
  try
    Doc := RtOpenDocument(Data);
    if Doc = nil then Exit;
    if Failed(Doc.get_PageCount(Count)) or (PageIndex < 0) or (Cardinal(PageIndex) >= Count) then Exit;
    if Failed(Doc.GetPage(PageIndex, Page)) or (Page = nil) then Exit;
    if Failed(Page.get_Size(Sz)) then Exit;
    (* the page size is in device-independent pixels (1/96 inch) *)
    W := Max(1, Round(Sz.Width * DPI / 96));
    H := Max(1, Round(Sz.Height * DPI / 96));
    if (W > 30000) or (H > 30000) or (Int64(W) * H > 400000000) then Exit;
    if Failed(CreateStreamOnHGlobal(0, True, Mem)) then Exit;
    if not RtStreamOver(Mem, RAS) then Exit;
    if RtNewRenderOptions(Opts) then
    begin
      Opts.put_DestinationWidth(W);
      Opts.put_DestinationHeight(H);
      White.A := 255; White.R := 255; White.G := 255; White.B := 255;
      Opts.put_BackgroundColor(White);
      if Failed(Page.RenderWithOptionsToStreamAsync(RAS, Opts, Act)) then Exit;
    end
    else if Failed(Page.RenderToStreamAsync(RAS, Act)) then Exit;
    if not RtWait(Act, 120000) then Exit;
    if Failed(Act.GetResults) then Exit;
    RAS := nil;
    if Failed(Mem.Stat(St, STATFLAG_NONAME)) or (St.cbSize < 8) then Exit;
    SetLength(Png, St.cbSize);
    Mem.Seek(0, STREAM_SEEK_SET, NewPos);
    if Failed(Mem.Read(@Png[0], Length(Png), @Got)) or (Integer(Got) <> Length(Png)) then Exit;
    if IsPNGSignature(Png) then
      Result := DecodePNG(Png, 0, Length(Png), D)
    else
      Result := FmxDecodeImage(Png);  (* BMP or another encoder *)
  except
    FreeAndNil(Result);
  end;
end;

function PdfPageRenderingAvailable: Boolean;
var
  Statics: IRtPdfDocumentStatics;
begin
  Result := RtStatics(Statics);
end;

(* ---- pdf14: a font's file through GDI, for the built-in PDF renderer
   when no file of the family is in the font folders (Wine serves its
   own and the host's fonts this way). Only a face GDI has under exactly
   that family name; a collection (.ttc) is returned whole with the
   index of the face. ---- *)
function GdiFontData(const Family: string; Bold, Italic: Boolean; out Data: TBytes;
  out Index: Integer): Boolean;
const
  TagTtcf = $66637474;   (* 'ttcf' as GetFontData wants it *)
var
  DC: HDC;
  F, Old: HFONT;
  LF: TLogFont;
  N, NT, Ofs, K: Cardinal;
  Face: array[0..LF_FACESIZE] of Char;
  Head: TBytes;
  function U32(const B: TBytes; P: Cardinal): Cardinal;
  begin
    U32 := (Cardinal(B[P]) shl 24) or (Cardinal(B[P + 1]) shl 16) or (Cardinal(B[P + 2]) shl 8) or B[P + 3];
  end;
begin
  Result := False;
  Data := nil;
  Index := 0;
  if (Family = '') or (Length(Family) >= LF_FACESIZE) then Exit;
  FillChar(LF, SizeOf(LF), 0);
  LF.lfHeight := -64;
  if Bold then LF.lfWeight := FW_BOLD else LF.lfWeight := FW_NORMAL;
  LF.lfItalic := Ord(Italic);
  LF.lfCharSet := DEFAULT_CHARSET;
  LF.lfOutPrecision := OUT_TT_ONLY_PRECIS;
  StrPLCopy(LF.lfFaceName, Family, LF_FACESIZE - 1);
  F := CreateFontIndirect(LF);
  if F = 0 then Exit;
  DC := CreateCompatibleDC(0);
  try
    Old := SelectObject(DC, F);
    try
      FillChar(Face, SizeOf(Face), 0);
      if GetTextFace(DC, LF_FACESIZE, @Face[0]) = 0 then Exit;
      if not SameText(string(PChar(@Face[0])), Family) then Exit;
      N := GetFontData(DC, TagTtcf, 0, nil, 0);
      if (N <> GDI_ERROR) and (N > 12) and (N < 256 * 1024 * 1024) then
      begin
        (* a collection: the whole file, and the face whose table
           directory is the one GDI selected *)
        SetLength(Data, N);
        if GetFontData(DC, TagTtcf, 0, @Data[0], N) <> N then Exit;
        SetLength(Head, 12);
        if GetFontData(DC, 0, 0, @Head[0], 12) <> 12 then Exit;
        NT := (Cardinal(Head[4]) shl 8) or Head[5];
        SetLength(Head, 12 + 16 * NT);
        if GetFontData(DC, 0, 0, @Head[0], Length(Head)) <> Cardinal(Length(Head)) then Exit;
        for K := 0 to U32(Data, 8) - 1 do
        begin
          if 16 + 4 * K > N then Break;
          Ofs := U32(Data, 12 + 4 * K);
          if (Ofs + Cardinal(Length(Head)) <= N) and CompareMem(@Data[Ofs], @Head[0], Length(Head)) then
          begin
            Index := K;
            Result := True;
            Exit;
          end;
        end;
        Data := nil;
        Exit;
      end;
      N := GetFontData(DC, 0, 0, nil, 0);
      if (N = GDI_ERROR) or (N < 12) or (N > 256 * 1024 * 1024) then Exit;
      SetLength(Data, N);
      Result := GetFontData(DC, 0, 0, @Data[0], N) = N;
      if not Result then Data := nil;
    finally
      SelectObject(DC, Old);
    end;
  finally
    DeleteDC(DC);
    DeleteObject(F);
  end;
end;
(* ---- end pdf14 ---- *)
{$ELSE}
function PdfPageRenderingAvailable: Boolean;
begin
  Result := False;
end;
{$ENDIF}

(* ====================================================================== *)
(* PDF import dialog                                                      *)
(* ====================================================================== *)

type
  TPdfOpenDlg = class(TFPDialog)
  public
    FReader: TPdfReader;
    FList: TListBox;
    FMode, FLayout: TComboBox;
    FDPI: TSpinBox;
    FNative, FEach: TCheckBox;
    FInfo: TLabel;
    FCanRender: Boolean;
    (* ---- pdf14 ---- *)
    FHasSystem: Boolean;      (* Windows.Data.Pdf can render *)
    FEngine: TComboBox;       (* nil without the system renderer *)
    FTextLayers, FKeepText: TCheckBox;
    FOverprint: TCheckBox;    (* pdf15 *)
    (* ---- end pdf14 ---- *)
    procedure Build(const Title: string; const P: TPdfOpenParams);
    procedure ListChange(Sender: TObject);
    procedure AllClick(Sender: TObject);
    procedure NoneClick(Sender: TObject);
    procedure OptChange(Sender: TObject);
    function Params: TPdfOpenParams;
  end;

const
  MaxThumbPages = 200;
  MaxBuiltinThumbPages = 60;   (* pdf14: thumbnails drawn by the built-in renderer *)

function PageThumb(R: TPdfReader; Index: Integer; CanRender: Boolean): TRaster;
var
  Info: TPdfPageInfo;
  DPI: Double;
  Full: TRaster;
begin
  Result := nil;
  try
    Info := R.PageInfo(Index);
    DPI := 72 * 96 / Max(1, Max(Info.WidthPt, Info.HeightPt));
    Full := nil;
    if CanRender and not Info.IsImagePage and Assigned(PdfPageRenderer) then
      Full := PdfPageRenderer(R.Data, Index, DPI);
    (* ---- pdf14: the built-in renderer ---- *)
    if (Full = nil) and not Info.IsImagePage and (Index < MaxBuiltinThumbPages) then
    try
      Full := PdfRenderPage(R, Index, DPI);
    except
      on E: Exception do Full := nil;
    end;
    (* ---- end pdf14 ---- *)
    if Full = nil then Full := R.RenderPageImages(Index, DPI, clWhitePx);
    try
      if Full <> nil then Result := MakeThumbnail(Full, 96, 96);
    finally
      Full.Free;
    end;
  except
    Result := nil;
  end;
end;

procedure TPdfOpenDlg.Build(const Title: string; const P: TPdfOpenParams);
var
  I, K: Integer;
  It: TListBoxItem;
  Info: TPdfPageInfo;
  Th: TRaster;
  Img: TImage;
  S: string;
begin
  (* ---- pdf14: the built-in renderer is always there ---- *)
  FHasSystem := Assigned(PdfPageRenderer) and PdfPageRenderingAvailable;
  FCanRender := True;
  (* ---- end pdf14 ---- *)
  AddLabel('Pages of ' + Title, 10, 8, 300);
  FList := TListBox.Create(Self);
  FList.Parent := Self;
  FList.SetBounds(10, 32, 300, 460);
  FList.ShowCheckboxes := True;
  FList.ItemHeight := 104;
  for I := 0 to FReader.PageCount - 1 do
  begin
    It := TListBoxItem.Create(FList);
    It.Parent := FList;
    S := Format('Page %d', [I + 1]);
    try
      Info := FReader.PageInfo(I);
      S := S + Format('  (%.1f x %.1f in)', [Info.WidthPt / 72, Info.HeightPt / 72]);
    except
      on E: Exception do S := S + '  (damaged)';
    end;
    It.Text := S;
    It.IsChecked := False;
    for K := 0 to High(P.Pages) do
      if P.Pages[K] = I then It.IsChecked := True;
    if I < MaxThumbPages then
    begin
      Th := PageThumb(FReader, I, FHasSystem);   (* pdf14 *)
      if Th <> nil then
      try
        Img := TImage.Create(It);
        Img.Parent := It;
        Img.Align := TAlignLayout.Right;
        Img.Width := 100;
        Img.Margins.Rect := RectF(4, 4, 8, 4);
        Img.HitTest := False;
        Img.WrapMode := TImageWrapMode.Fit;
        RasterToBitmap(Th, Img.Bitmap);
      finally
        Th.Free;
      end;
    end;
  end;
  AddButton('All', 10, 498, 70).OnClick := AllClick;
  AddButton('None', 86, 498, 70).OnClick := NoneClick;

  AddLabel('Method', 325, 32, 200);
  if FCanRender then
    FMode := AddCombo(325, 54, 285, ['Automatic: scans as images, others rendered',
      'Render the whole page', 'Extract the images only'], Ord(P.Import.Mode))
  else
  begin
    FMode := AddCombo(325, 54, 285, ['Extract the images'], 0);
    FMode.Enabled := False;
  end;
  FMode.OnChange := OptChange;
  FNative := AddCheck('Native resolution of the images', 325, 90, P.Import.DPI <= 0, 285);
  FNative.OnChange := OptChange;
  AddLabel('Resolution (dpi)', 325, 120, 120);
  if P.Import.DPI > 0 then FDPI := AddSpin(450, 118, 100, 10, 1200, P.Import.DPI)
  else FDPI := AddSpin(450, 118, 100, 10, 1200, 150);
  FEach := AddCheck('Each image as its own object', 325, 152, P.Import.EachImage, 285);
  (* ---- pdf14 ---- *)
  AddLabel('Renderer', 325, 184, 90);
  if FHasSystem then
  begin
    FEngine := AddCombo(420, 182, 190, ['Windows', 'Built-in'], Ord(P.Import.Engine = peBuiltin));
    FEngine.OnChange := OptChange;
  end
  else
    AddLabel('Built-in', 420, 184, 190);
  FTextLayers := AddCheck('Text as editable text layers', 325, 214, P.Import.TextLayers, 285);
  FTextLayers.OnChange := OptChange;
  FKeepText := AddCheck('Keep the text in the page image too', 345, 240, P.Import.KeepPageText, 265);
  (* pdf15 *)
  FOverprint := AddCheck('Simulate overprinting', 325, 264, P.Import.OverprintPreview, 285);
  FOverprint.OnChange := OptChange;
  AddLabel('Several pages', 325, 296, 200);
  FLayout := AddCombo(325, 318, 285, ['Objects in one image', 'Separate images'], Ord(P.Separate));
  FInfo := AddLabel('', 325, 356, 285);
  FInfo.Height := 128;
  (* ---- end pdf14 ---- *)
  FInfo.WordWrap := True;
  FInfo.VertTextAlign := TTextAlign.Leading;
  AddOkCancel('Open');
  if FList.Count > 0 then FList.ItemIndex := 0;
  FList.OnChange := ListChange;   (* assigned last: adding items can select one *)
  OptChange(nil);
  ListChange(nil);
end;

procedure TPdfOpenDlg.ListChange(Sender: TObject);
var
  Info: TPdfPageInfo;
  S: string;
begin
  if (FInfo = nil) or (FList.ItemIndex < 0) then Exit;
  try
    Info := FReader.PageInfo(FList.ItemIndex);
    S := Format('Page %d: %.0f x %.0f pt', [FList.ItemIndex + 1, Info.WidthPt, Info.HeightPt]);
    if Info.Rotate <> 0 then S := S + Format(', rotated %d'#$B0, [Info.Rotate]);
    S := S + #10 + Format('%d image(s)', [Info.ImageCount]);
    if Info.NativeDPI > 0 then S := S + Format(', %.0f dpi', [Info.NativeDPI]);
    if Info.IsImagePage then S := S + #10'Scanned page (images only)'
    else
    begin
      if Info.HasText then S := S + #10'Contains text';
      if Info.HasVector then S := S + #10'Contains drawings';
      if not FCanRender and (Info.HasText or Info.HasVector) then
        S := S + #10'Only the images of this page can be imported: rendering whole pages needs Windows 10 or later.';
      (* ---- pdf14 ---- *)
      if FTextLayers.IsChecked and FHasSystem and (FEngine.ItemIndex = 0) then
        S := S + #10'Text layers use the built-in renderer.'
      else if (FOverprint <> nil) and FOverprint.IsChecked and FHasSystem and (FEngine.ItemIndex = 0) then   (* pdf15 *)
        S := S + #10'Overprint simulation uses the built-in renderer.';
      (* ---- end pdf14 ---- *)
    end;
    if Info.Unsupported <> '' then S := S + #10'Skipped: ' + Info.Unsupported;
  except
    on E: Exception do S := 'This page cannot be read: ' + E.Message;
  end;
  FInfo.Text := S;
end;

procedure TPdfOpenDlg.AllClick(Sender: TObject);
var
  I: Integer;
begin
  for I := 0 to FList.Count - 1 do FList.ListItems[I].IsChecked := True;
end;

procedure TPdfOpenDlg.NoneClick(Sender: TObject);
var
  I: Integer;
begin
  for I := 0 to FList.Count - 1 do FList.ListItems[I].IsChecked := False;
end;

procedure TPdfOpenDlg.OptChange(Sender: TObject);
var
  Render: Boolean;
begin
  Render := FCanRender and (FMode.ItemIndex = 1);
  FNative.Enabled := not Render;
  if Render then FNative.IsChecked := False;
  FDPI.Enabled := not FNative.IsChecked;
  FEach.Enabled := not Render;
  (* ---- pdf14 ---- *)
  if FTextLayers <> nil then
  begin
    FTextLayers.Enabled := FMode.ItemIndex <> 2;
    FKeepText.Enabled := FTextLayers.Enabled and FTextLayers.IsChecked;
    if FOverprint <> nil then FOverprint.Enabled := FMode.ItemIndex <> 2;   (* pdf15 *)
  end;
  (* ---- end pdf14 ---- *)
end;

function TPdfOpenDlg.Params: TPdfOpenParams;
var
  I, N: Integer;
begin
  SetLength(Result.Pages, FList.Count);
  N := 0;
  for I := 0 to FList.Count - 1 do
    if FList.ListItems[I].IsChecked then
    begin
      Result.Pages[N] := I;
      Inc(N);
    end;
  (* nothing ticked: the selected page *)
  if (N = 0) and (FList.ItemIndex >= 0) then
  begin
    Result.Pages[0] := FList.ItemIndex;
    N := 1;
  end;
  SetLength(Result.Pages, N);
  Result.Import := DefaultPdfImportOptions;
  if FCanRender then Result.Import.Mode := TPdfImportMode(Max(0, FMode.ItemIndex))
  else Result.Import.Mode := pmImages;
  if FNative.IsChecked and FNative.Enabled then Result.Import.DPI := 0
  else Result.Import.DPI := FDPI.Value;
  Result.Import.EachImage := FEach.IsChecked and FEach.Enabled;
  (* ---- pdf14 ---- *)
  if FHasSystem and (FEngine.ItemIndex = 0) then Result.Import.Engine := peSystem
  else Result.Import.Engine := peBuiltin;
  Result.Import.TextLayers := FTextLayers.IsChecked and FTextLayers.Enabled;
  Result.Import.KeepPageText := FKeepText.IsChecked;
  Result.Import.OverprintPreview := FOverprint.IsChecked and FOverprint.Enabled;   (* pdf15 *)
  (* ---- end pdf14 ---- *)
  Result.Separate := FLayout.ItemIndex = 1;
end;

function DlgPdfOpen(R: TPdfReader; const Title: string; var P: TPdfOpenParams): Boolean;
var
  D: TPdfOpenDlg;
begin
  D := TPdfOpenDlg.CreateDlg('Open PDF', 620, 540);   (* pdf14: taller *)
  try
    D.FReader := R;
    D.Build(Title, P);
    Result := D.Execute;
    if Result then P := D.Params;
  finally
    D.Free;
  end;
end;

(* ====================================================================== *)
(* SVG import dialog                                                      *)
(* ====================================================================== *)

type
  TSvgOpenDlg = class(TFPDialog)
  public
    FW0, FH0: Double;
    FDPI, FW, FH: TSpinBox;
    FWhite: TCheckBox;
    FBusy: Boolean;
    procedure DpiChange(Sender: TObject);
    procedure WChange(Sender: TObject);
    procedure HChange(Sender: TObject);
  end;

procedure TSvgOpenDlg.DpiChange(Sender: TObject);
begin
  if FBusy then Exit;
  FBusy := True;
  try
    FW.Value := Max(1, Round(FW0 * FDPI.Value / 96));
    FH.Value := Max(1, Round(FH0 * FDPI.Value / 96));
  finally
    FBusy := False;
  end;
end;

procedure TSvgOpenDlg.WChange(Sender: TObject);
begin
  if FBusy then Exit;
  FBusy := True;
  try
    FH.Value := Max(1, Round(FW.Value * FH0 / FW0));
    FDPI.Value := Max(1, Round(96 * FW.Value / FW0));
  finally
    FBusy := False;
  end;
end;

procedure TSvgOpenDlg.HChange(Sender: TObject);
begin
  if FBusy then Exit;
  FBusy := True;
  try
    FW.Value := Max(1, Round(FH.Value * FW0 / FH0));
    FDPI.Value := Max(1, Round(96 * FH.Value / FH0));
  finally
    FBusy := False;
  end;
end;

function DlgSvgOpen(const Title: string; IntrinsicW, IntrinsicH: Double; var P: TSvgOpenParams): Boolean;
var
  D: TSvgOpenDlg;
begin
  D := TSvgOpenDlg.CreateDlg('Open SVG', 360, 230);
  try
    D.FW0 := Max(0.01, IntrinsicW);
    D.FH0 := Max(0.01, IntrinsicH);
    D.AddLabel(Format('%s: %.0f x %.0f px at 96 dpi', [Title, IntrinsicW, IntrinsicH]), 10, 10, 340);
    D.AddLabel('Resolution (dpi)', 10, 44, 130);
    D.FDPI := D.AddSpin(150, 42, 100, 1, 9600, P.DPI);
    D.AddLabel('Width (px)', 10, 76, 130);
    D.FW := D.AddSpin(150, 74, 100, 1, 16000, P.Width);
    D.AddLabel('Height (px)', 10, 108, 130);
    D.FH := D.AddSpin(150, 106, 100, 1, 16000, P.Height);
    D.FWhite := D.AddCheck('White background', 10, 142, P.WhiteBackground, 200);
    D.FDPI.OnChange := D.DpiChange;
    D.FW.OnChange := D.WChange;
    D.FH.OnChange := D.HChange;
    D.AddOkCancel('Open');
    Result := D.Execute;
    if Result then
    begin
      P.Width := Round(D.FW.Value);
      P.Height := Round(D.FH.Value);
      P.DPI := Round(D.FDPI.Value);
      P.WhiteBackground := D.FWhite.IsChecked;
    end;
  finally
    D.Free;
  end;
end;

(* ====================================================================== *)
(* export dialogs                                                         *)
(* ====================================================================== *)

type
  TPdfExportDlg = class(TFPDialog)
  public
    FComp, FPaper, FOrient, FPlace, FPages: TComboBox;
    FQual, FCW, FCH, FMargin: TSpinBox;
    FTitle, FAuthor: TEdit;
    procedure Changed(Sender: TObject);
  end;

procedure TPdfExportDlg.Changed(Sender: TObject);
var
  Paper: Boolean;
begin
  FQual.Enabled := FComp.ItemIndex = 1;
  Paper := FPaper.ItemIndex > 0;
  FOrient.Enabled := Paper;
  FPlace.Enabled := Paper;
  FMargin.Enabled := Paper;
  FCW.Enabled := FPaper.ItemIndex = Ord(ppCustom);
  FCH.Enabled := FCW.Enabled;
end;

function DlgPdfExport(Doc: TImgDocument; var O: TPdfExportOptions): Boolean;
var
  D: TPdfExportDlg;
  Frames: Integer;
begin
  D := TPdfExportDlg.CreateDlg('PDF Options', 420, 420);
  try
    D.AddLabel('Compression', 10, 12, 130);
    D.FComp := D.AddCombo(150, 10, 260, ['Lossless (Flate)', 'JPEG'], Ord(O.Compression));
    D.AddLabel('JPEG quality', 10, 44, 130);
    D.FQual := D.AddSpin(150, 42, 80, 1, 100, O.JpegQuality);
    D.AddLabel('Paper', 10, 76, 130);
    D.FPaper := D.AddCombo(150, 74, 260, ['Image size (at its dpi)', 'A4', 'Letter', 'Legal', 'A3', 'A5',
      'Custom'], Ord(O.Paper));
    D.AddLabel('Custom size (mm)', 10, 108, 130);
    D.FCW := D.AddSpin(150, 106, 80, 10, 5000, O.CustomWmm);
    D.FCH := D.AddSpin(240, 106, 80, 10, 5000, O.CustomHmm);
    D.AddLabel('Orientation', 10, 140, 130);
    D.FOrient := D.AddCombo(150, 138, 260, ['Automatic', 'Portrait', 'Landscape'], Ord(O.Orientation));
    D.AddLabel('Placement', 10, 172, 130);
    D.FPlace := D.AddCombo(150, 170, 260, ['Fit to the page', 'Centre at actual size'], Ord(O.Placement));
    D.AddLabel('Margins (mm)', 10, 204, 130);
    D.FMargin := D.AddSpin(150, 202, 80, 0, 200, O.MarginMM);
    D.AddLabel('Pages', 10, 236, 130);
    Frames := AnimFrameCount(Doc);
    D.FPages := D.AddCombo(150, 234, 260, ['One page (flattened image)', 'One page per visible object',
      Format('One page per animation frame (%d)', [Frames])], Ord(O.Pages));
    D.AddLabel('Title', 10, 270, 130);
    D.FTitle := D.AddEdit(150, 268, 260, O.Title);
    D.AddLabel('Author', 10, 302, 130);
    D.FAuthor := D.AddEdit(150, 300, 260, O.Author);
    D.FComp.OnChange := D.Changed;
    D.FPaper.OnChange := D.Changed;
    D.Changed(nil);
    D.AddOkCancel('Save');
    Result := D.Execute;
    if Result then
    begin
      O.Compression := TPdfCompression(Max(0, D.FComp.ItemIndex));
      O.JpegQuality := Round(D.FQual.Value);
      O.Paper := TPdfPaper(Max(0, D.FPaper.ItemIndex));
      O.CustomWmm := D.FCW.Value;
      O.CustomHmm := D.FCH.Value;
      O.Orientation := TPdfOrientation(Max(0, D.FOrient.ItemIndex));
      O.Placement := TPdfPlacement(Max(0, D.FPlace.ItemIndex));
      O.MarginMM := D.FMargin.Value;
      O.Pages := TPdfPageSource(Max(0, D.FPages.ItemIndex));
      O.Title := D.FTitle.Text;
      O.Author := D.FAuthor.Text;
    end;
  finally
    D.Free;
  end;
end;

type
  TSvgExportDlg = class(TFPDialog)
  end;

function DlgSvgExport(Doc: TImgDocument; var O: TSvgExportOptions): Boolean;
var
  D: TSvgExportDlg;
  C: TComboBox;
begin
  D := TSvgExportDlg.CreateDlg('SVG Options', 470, 130);
  try
    D.AddLabel('Content', 10, 12, 80);
    C := D.AddCombo(90, 10, 370, ['Each object as an image (keeps opacity and blend modes)',
      'One flattened image'], Ord(O.Flatten));
    D.AddLabel('The pixels are embedded as PNG images.', 10, 46, 450);
    D.AddOkCancel('Save');
    Result := D.Execute;
    if Result then O.Flatten := C.ItemIndex = 1;
  finally
    D.Free;
  end;
end;

(* ====================================================================== *)
(* commands                                                               *)
(* ====================================================================== *)

function ReadAll(const FileName: string): TBytes;
var
  FS: TFileStream;
begin
  FS := TFileStream.Create(FileName, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Result, FS.Size);
    if FS.Size > 0 then FS.ReadBuffer(Result[0], FS.Size);
  finally
    FS.Free;
  end;
end;

var
  LastPdfOpen: TPdfOpenParams;
  LastSvgDPI: Integer = 96;
  LastSvgWhite: Boolean = False;

(* ---- pdf14 ---- *)
procedure ReportPdfFontWarnings(R: TPdfReader);
var
  I, N: Integer;
  S: string;
begin
  S := '';
  N := 0;
  for I := 0 to R.PdfFile.Warnings.Count - 1 do
    if Copy(R.PdfFile.Warnings[I], 1, 5) = 'font ' then
    begin
      Inc(N);
      if N <= 8 then S := S + R.PdfFile.Warnings[I] + #10;
    end;
  if N > 8 then S := S + Format('(%d more)', [N - 8]) + #10;
  if S <> '' then ShowMessage('Some fonts of the PDF are not installed:' + #10#10 + S);
end;
(* ---- end pdf14 ---- *)

function ImportPdf(const FileName: string; out Docs: TDocumentArray; out Titles: TTitleArray): Boolean;
var
  Data: TBytes;
  R: TPdfReader;
  P: TPdfOpenParams;
  I: Integer;
  D: TImgDocument;
  Base: string;
begin
  Result := False;
  Docs := nil;
  Titles := nil;
  Data := ReadAll(FileName);
  R := TPdfReader.Create(Data);
  try
    if R.PageCount = 0 then raise EImgFormat.Create('The PDF has no pages');
    P := LastPdfOpen;
    SetLength(P.Pages, 1);
    P.Pages[0] := 0;
    if not DlgPdfOpen(R, ExtractFileName(FileName), P) then Exit;
    if Length(P.Pages) = 0 then Exit;
    LastPdfOpen := P;
    Base := ExtractFileName(FileName);
    if P.Separate or (Length(P.Pages) = 1) then
    begin
      SetLength(Docs, Length(P.Pages));
      for I := 0 to High(P.Pages) do Docs[I] := nil;
      try
        for I := 0 to High(P.Pages) do
          Docs[I] := PdfPageToDocument(R, P.Pages[I], P.Import);
      except
        for I := 0 to High(Docs) do FreeAndNil(Docs[I]);
        raise;
      end;
      SetLength(Titles, Length(Docs));
      for I := 0 to High(Docs) do
        if Length(Docs) > 1 then Titles[I] := Format('%s - page %d', [Base, P.Pages[I] + 1])
        else Titles[I] := Base;
    end
    else
    begin
      D := PdfPagesToDocument(R, P.Pages, P.Import);
      SetLength(Docs, 1);
      Docs[0] := D;
      SetLength(Titles, 1);
      Titles[0] := Base;
    end;
    (* ---- pdf14: fonts the renderer had to replace or could not draw ---- *)
    ReportPdfFontWarnings(R);
    (* ---- end pdf14 ---- *)
    Result := True;
  finally
    R.Free;
  end;
end;

function ImportSvg(const FileName: string; out Docs: TDocumentArray; out Titles: TTitleArray): Boolean;
var
  Data: TBytes;
  W0, H0: Double;
  P: TSvgOpenParams;
  Ras: TRaster;
  Doc: TImgDocument;
begin
  Result := False;
  Docs := nil;
  Titles := nil;
  Data := ReadAll(FileName);
  if not SvgIntrinsicSize(Data, W0, H0) then raise EImgFormat.Create('This is not an SVG document');
  P.DPI := LastSvgDPI;
  P.Width := Max(1, Round(W0 * P.DPI / 96));
  P.Height := Max(1, Round(H0 * P.DPI / 96));
  P.WhiteBackground := LastSvgWhite;
  if not DlgSvgOpen(ExtractFileName(FileName), W0, H0, P) then Exit;
  LastSvgDPI := P.DPI;
  LastSvgWhite := P.WhiteBackground;
  Ras := RenderSvg(Data, P.Width, P.Height, ExtractFilePath(FileName));
  try
    if P.WhiteBackground then Doc := TImgDocument.Create(P.Width, P.Height, clWhitePx)
    else Doc := TImgDocument.Create(P.Width, P.Height, clTransparentPx);
    if P.WhiteBackground then
      Doc[0].Raster.Draw(Ras, 0, 0)
    else
      Doc[0].Raster.Assign(Ras);
    Doc.DPI := Max(1, P.DPI);
  finally
    Ras.Free;
  end;
  SetLength(Docs, 1);
  Docs[0] := Doc;
  SetLength(Titles, 1);
  Titles[0] := ExtractFileName(FileName);
  Result := True;
end;

function ImportPdfSvgFile(const FileName: string; out Docs: TDocumentArray;
  out Titles: TTitleArray): Boolean;
var
  I: Integer;
begin
  if LowerCase(ExtractFileExt(FileName)) = '.pdf' then
    Result := ImportPdf(FileName, Docs, Titles)
  else
    Result := ImportSvg(FileName, Docs, Titles);
  for I := 0 to High(Docs) do
  begin
    Docs[I].FileName := '';
    Docs[I].Modified := False;
  end;
end;

function AskPdfSvgExportOptions(Doc: TImgDocument; const Ext: string): Boolean;
var
  P: TPdfExportOptions;
  S: TSvgExportOptions;
begin
  if LowerCase(Ext) = '.pdf' then
  begin
    P := LastPdfExport;
    if P.Title = '' then P.Title := ChangeFileExt(ExtractFileName(Doc.FileName), '');
    Result := DlgPdfExport(Doc, P);
    if Result then LastPdfExport := P;
  end
  else
  begin
    S := LastSvgExport;
    Result := DlgSvgExport(Doc, S);
    if Result then LastSvgExport := S;
  end;
end;

procedure SavePdfSvgFile(Doc: TImgDocument; const FileName: string);
var
  Ext: string;
  FS: TFileStream;
begin
  Ext := LowerCase(ExtractFileExt(FileName));
  if Ext = '.pdf' then
    SavePdfFile(Doc, FileName, LastPdfExport)
  else
  begin
    FS := TFileStream.Create(FileName, fmCreate);
    try
      if Ext = '.svgz' then SaveSvgz(Doc, FS, LastSvgExport)
      else SaveSvg(Doc, FS, LastSvgExport);
    finally
      FS.Free;
    end;
  end;
end;

initialization
  LastPdfExport := DefaultPdfExportOptions;
  LastSvgExport := DefaultSvgExportOptions;
  LastPdfOpen.Import := DefaultPdfImportOptions;
  LastPdfOpen.Separate := False;
  PdfJpegDecoder := PascalDecodeJpeg;
  PdfJpegCmykDecoder := JpegDecodePdfCmyk;
  SvgJpegDecoder := PascalDecodeJpeg;
  SvgTextRenderer := FmxSvgText;
{$IFDEF MSWINDOWS}
  PdfPageRenderer := WinRtRenderPdfPage;
  PdfFontDataHook := GdiFontData;   (* pdf14 *)
finalization
  CachedDoc := nil;
{$ENDIF}
end.
