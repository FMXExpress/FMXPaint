unit ImgPdfRender;

(*
  FMXPaint - pdf14: a PDF page renderer in pure Pascal (ISO 32000-1), so
  text and vector pages import on every platform.

  - Content streams: the graphics state stack (q / Q, cm), path
    construction (m l c v y h re), painting (f, F, f*, S, s, B, B*, b, b*, n) with
    the non-zero and even-odd rules, clipping (W and W* ), line width, cap,
    join, miter limit and dash pattern (lines thinner than a device pixel
    are drawn one pixel wide), colour operators in every colour space
    ImgPdf resolves (Gray, RGB, CMYK, CalGray, CalRGB, Lab, ICCBased by
    its component count or alternate, Indexed, Separation and DeviceN
    through their tint transforms, Pattern), marked content with optional
    content (OCGs switched off in the default configuration are hidden),
    BX / EX;
  - ExtGState: LW LC LJ ML D Font, CA / ca, BM (all the separable and
    non-separable blend modes, ImgCore.BlendPixel), SMask (luminosity and
    alpha soft masks from a transparency group, /BC backdrop, /TR
    transfer function);
  - form XObjects (/Matrix, /BBox clipping, /Resources; transparency
    groups: isolated groups get their own buffer, non-isolated ones are
    drawn over a copy of the backdrop and faded back, which is exact for
    the group alpha; knockout is not done), image XObjects and inline
    images at their CTM (ImgPdf's decoders: all colour spaces, masks, soft
    masks; box-filtered when shrunk, bilinear when enlarged up to 4x,
    pixel replication beyond, as Poppler does), stencil masks in the fill
    colour;
  - shadings: sh and shading patterns, types 1 to 7 (ImgPdfShade), tiling
    patterns (coloured and uncoloured, rendered once per cell at device
    resolution, cells overlapping their neighbours drawn with them), the
    pattern matrix relative to the content stream's base space;
  - text: BT / ET, Tc Tw Tz TL Ts Tr Td TD Tm T* Tj TJ ' ", Tf with all the
    font kinds of ImgPdfFont (embedded Type 1, CFF, TrueType, OpenType,
    Type 3 glyph procedures with d0 / d1, CID fonts with horizontal and
    vertical writing, substitutes for fonts that are not embedded), every
    render mode including the clipping ones (the glyph outlines of a text
    object become one clip at ET); the text with its position, font, size
    and colour can be collected (TPdfTextRun) for editable text layers;
  - annotations' normal appearance streams (/AP /N, /AS states, /Rect
    with the appearance matrix of 12.5.5; hidden and NoView ones are
    skipped), optional;
  - the page's crop box, /Rotate and /UserUnit (TPdfReader.PageToDevice).
  Anti-aliasing: ImgSvgRaster's exact-area scan converter (16
  sub-scanlines); compositing in 8-bit straight alpha over white paper.
  Rendering is single-threaded.

  Not done: knockout groups, overprint, transfer functions of the
  graphics state, halftones, JBIG2 / CCITT images (ImgPdf), text in
  OCMD visibility expressions other than /AnyOn.

  Compiles with Free Pascal ({$MODE DELPHI}) and Delphi 11+.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, Contnrs, ImgCore, ImgGif, ImgPdfParser, ImgPdf, ImgPdfFunc,
  ImgSvgRaster, ImgPdfFont, ImgPdfShade;

type
  (* a piece of text as it was drawn: one line of one font, size and
     colour, in device pixels (y down) *)
  TPdfTextRun = record
    Text: UnicodeString;
    Family: string;
    Bold, Italic: Boolean;
    SizePx: Double;          (* the em size on the device *)
    X, Y: Double;            (* baseline start *)
    Angle: Double;           (* of the baseline, degrees counterclockwise *)
    HScale: Double;          (* horizontal scale (Tz, and a skewed matrix) *)
    Width: Double;           (* advance length on the device *)
    Color: TPixel;
    Invisible: Boolean;      (* render mode 3 (OCR layers) *)
  end;
  TPdfTextRunArray = array of TPdfTextRun;

  TPdfRenderOptions = record
    DPI: Double;
    Background: TPixel;      (* the paper (white) *)
    Annotations: Boolean;    (* draw the annotations' appearance streams *)
    CollectText: Boolean;    (* fill TPdfRenderer.TextRuns *)
    HideText: Boolean;       (* text is not painted (it still clips) *)
    MaxMs: Integer;          (* give up drawing after this many ms (0 = no limit) *)
  end;

function DefaultPdfRenderOptions: TPdfRenderOptions;

(* page Index (0-based) of R at Opts.DPI; Text receives the page's text
   when Opts.CollectText (may be nil otherwise) *)
function PdfRenderPage(R: TPdfReader; Index: Integer; const Opts: TPdfRenderOptions;
  out Text: TPdfTextRunArray): TRaster; overload;
function PdfRenderPage(R: TPdfReader; Index: Integer; DPI: Double): TRaster; overload;
(* the signature of ImgPdf's PdfPageRenderer hook (parses the file again) *)
function PdfBuiltinPageRenderer(const Data: TBytes; PageIndex: Integer; DPI: Double): TRaster;

(* merges text runs into lines (same baseline, font, size, colour, close
   together), as text layers want them *)
function PdfMergeTextRuns(const Runs: TPdfTextRunArray): TPdfTextRunArray;

implementation

const
  MaxDepth = 12;

type
  TPdfClip = class
  public
    Refs: Integer;
    X0, Y0, W, H: Integer;   (* coverage inside this box, 0 outside *)
    Data: TBytes;
    function At(X, Y: Integer): Integer; inline;
  end;

  TPdfSMask = class
  public
    Refs: Integer;
    W, H: Integer;           (* page size *)
    Data: TBytes;
    function At(X, Y: Integer): Integer; inline;
  end;

  TPdfColorState = record
    CS: TColorSpace;
    Comps: array[0..31] of Double;
    NComps: Integer;
    Pixel: TPixel;
    Pattern: TPdfObj;        (* pattern dictionary / stream, nil = none *)
    IsPattern: Boolean;
    UnderCS: TColorSpace;    (* uncoloured patterns: the underlying space *)
    HasUnder: Boolean;
  end;

  TPdfGState = record
    CTM: TAffine;
    Clip: TPdfClip;
    Fill, Stroke: TPdfColorState;
    LineWidth: Double;
    Cap: TLineCap;
    Join: TLineJoin;
    Miter: Double;
    Dash: TDoubleArray;
    DashPhase: Double;
    FillAlpha, StrokeAlpha: Double;
    Blend: TBlendMode;
    SMask: TPdfSMask;
    (* text state *)
    CharSpace, WordSpace, HScale, Leading, FontSize, Rise: Double;
    Font: TPdfFont;
    Render: Integer;
  end;
  TPdfGStateArray = array of TPdfGState;

  TPdfTarget = record
    Ras: TRaster;
    OX, OY: Integer;         (* page position of Ras's (0, 0) *)
  end;

  TOperand = record
    IsNum: Boolean;
    Num: Double;
    Obj: TPdfObj;            (* owned *)
  end;

  TPdfSampler = class
  public
    function Sample(X, Y: Integer; out P: TPixel): Boolean; virtual; abstract;
  end;

  TImageSampler = class(TPdfSampler)
  public
    Img: TRaster;
    Inv: TAffine;            (* device -> image pixels *)
    Nearest: Boolean;
    function Sample(X, Y: Integer; out P: TPixel): Boolean; override;
  end;

  TShadeSampler = class(TPdfSampler)
  public
    Sh: TPdfShading;
    Inv: TAffine;            (* device -> shading space *)
    UseBackground: Boolean;
    function Sample(X, Y: Integer; out P: TPixel): Boolean; override;
  end;

  TBufSampler = class(TPdfSampler)
  public
    Buf: TRaster;
    OX, OY: Integer;
    function Sample(X, Y: Integer; out P: TPixel): Boolean; override;
  end;

  TTileSampler = class(TPdfSampler)
  public
    Tile: TRaster;
    Inv: TAffine;            (* device -> tile pixels *)
    Colorize: Boolean;       (* uncoloured pattern: Tile's alpha in Color *)
    Color: TPixel;
    function Sample(X, Y: Integer; out P: TPixel): Boolean; override;
  end;

  TPdfRenderer = class
  private
    FReader: TPdfReader;
    FFile: TPdfFile;
    FOpts: TPdfRenderOptions;
    FW, FH: Integer;
    FTarget: TPdfTarget;
    FGS: TPdfGState;
    FStack: TPdfGStateArray;
    FSP: Integer;
    FPath: TCurvePath;
    FPendingClip: Integer;   (* 0 none, 1 non-zero, 2 even-odd *)
    FFonts: TList;           (* pairs: dict, TPdfFont *)
    FFontObjs: TObjectList;
    FImages: TList;          (* pairs: stream, TRaster *)
    FImageObjs: TObjectList;
    FImagePixels: Int64;
    FAllClips: TObjectList;
    FAllMasks: TObjectList;
    FDepth: Integer;
    FBaseCTM: TAffine;       (* the pattern space of the current stream *)
    (* text *)
    FTm, FTlm: TAffine;
    FTextClip: TPolyPath;
    FTextClipUsed: Boolean;
    FRuns: TPdfTextRunArray;
    FNRuns: Integer;
    (* optional content *)
    FOffOCGs: TList;
    FHiddenDepth: Integer;   (* > 0: inside hidden marked content *)
    FMCDepth: Integer;
    FMCHidden: array of Integer;
    FType3Uncolored: Integer;
    FStart: TDateTime;
    FTimedOut: Boolean;
    FOps: Integer;
    procedure Warn(const S: string);
    function Res(R: TPdfObj; const Cat, Name: string): TPdfObj;
    (* clips and masks *)
    function NewClip: TPdfClip;
    procedure ReleaseClip(C: TPdfClip);
    procedure RetainState(var G: TPdfGState);
    procedure ReleaseState(var G: TPdfGState);
    procedure ClipWithMask(const M: TAlphaMask);
    procedure ClipWithPoly(P: TPolyPath; EvenOdd: Boolean);
    procedure ClipRect(X0, Y0, X1, Y1: Double; const M: TAffine);
    (* painting *)
    procedure PaintMask(const M: TAlphaMask; Sampler: TPdfSampler; const Solid: TPixel;
      Alpha: Double; BM: TBlendMode);
    procedure PaintColor(const M: TAlphaMask; const C: TPdfColorState; Alpha: Double);
    procedure FillPoly(P: TPolyPath; EvenOdd: Boolean; const C: TPdfColorState; Alpha: Double);
    procedure FillPath(EvenOdd: Boolean);
    procedure StrokePath;
    function StrokeToDevice(Src: TCurvePath; const ToUser: TAffine): TPolyPath;
    procedure ClipMaskRect(out M: TAlphaMask);
    (* colour *)
    procedure SetColorSpace(var C: TPdfColorState; CSObj: TPdfObj; R: TPdfObj);
    procedure SetColorOps(var C: TPdfColorState; const Ops: array of TOperand; N: Integer; R: TPdfObj);
    procedure UpdatePixel(var C: TPdfColorState);
    procedure SetDeviceColor(var C: TPdfColorState; Kind: TCsKind; const Ops: array of TOperand; N: Integer);
    (* patterns and shadings *)
    function MakePatternSampler(const C: TPdfColorState; out Smp: TPdfSampler): Boolean;
    function MakeShadingSampler(ShObj, Res0: TPdfObj; const ToDevice: TAffine; UseBg: Boolean;
      const Bounds: TAlphaMask; out Smp: TPdfSampler): Boolean;
    procedure DoShading(ShObj: TPdfObj; R: TPdfObj);
    (* XObjects and images *)
    procedure DoXObject(XObj, R: TPdfObj);
    procedure DoForm(XObj, R: TPdfObj; const FormMatrix: TAffine; IsAnnot: Boolean);
    procedure DoImage(Img, R: TPdfObj);
    function DecodeCached(Img, R: TPdfObj): TRaster;
    procedure RunGroup(XObj, R: TPdfObj; const M: TAffine; Isolated: Boolean;
      Alpha: Double; BM: TBlendMode; Mask: TPdfSMask);
    function BuildSoftMask(SM: TPdfObj; R: TPdfObj): TPdfSMask;
    procedure ApplyExtGState(GSObj, R: TPdfObj);
    (* text *)
    function GetFont(FontObj: TPdfObj): TPdfFont;
    procedure ShowText(const S: TBytes; R: TPdfObj);
    procedure ShowArray(Arr: TPdfObj; R: TPdfObj);
    procedure AddRun(const T: UnicodeString; const StartTRM: TAffine; AdvanceText: Double);
    procedure Type3Glyph(Font: TPdfFont; Code: Cardinal; const TRM: TAffine; R: TPdfObj);
    (* the interpreter *)
    procedure Run(const Data: TBytes; R: TPdfObj);
    procedure DoAnnotations(Page: TPdfObj);
    function OCHidden(Props: TPdfObj): Boolean;
    procedure LoadOCConfig;
    function TimeUp: Boolean;
  public
    constructor Create(AReader: TPdfReader);
    destructor Destroy; override;
    function RenderPage(Index: Integer; const Opts: TPdfRenderOptions): TRaster;
    property Runs: TPdfTextRunArray read FRuns;
    property NRuns: Integer read FNRuns;
  end;

function DefaultPdfRenderOptions: TPdfRenderOptions;
begin
  Result.DPI := 150;
  Result.Background := clWhitePx;
  Result.Annotations := True;
  Result.CollectText := False;
  Result.HideText := False;
  Result.MaxMs := 0;
end;

function ToAff(const M: TPdfMatrix): TAffine;
begin
  Result := Affine(M.A, M.B, M.C, M.D, M.E, M.F);
end;

function ArrToAff(F: TPdfFile; O: TPdfObj; out M: TAffine): Boolean;
begin
  O := F.Resolve(O);
  Result := (O <> nil) and (O.Kind = pkArray) and (O.Count >= 6);
  if Result then
    M := Affine(F.Resolve(O.Item(0)).AsNum, F.Resolve(O.Item(1)).AsNum, F.Resolve(O.Item(2)).AsNum,
      F.Resolve(O.Item(3)).AsNum, F.Resolve(O.Item(4)).AsNum, F.Resolve(O.Item(5)).AsNum)
  else
    M := AffIdentity;
end;

function IfAff(Cond: Boolean; const M: TAffine): TAffine;
begin
  if Cond then Result := M else Result := AffIdentity;
end;

{ TPdfClip / TPdfSMask }

function TPdfClip.At(X, Y: Integer): Integer;
begin
  X := X - X0;
  Y := Y - Y0;
  if (X < 0) or (Y < 0) or (X >= W) or (Y >= H) then Result := 0
  else Result := Data[Y * W + X];
end;

function TPdfSMask.At(X, Y: Integer): Integer;
begin
  if (X < 0) or (Y < 0) or (X >= W) or (Y >= H) then Result := 0
  else Result := Data[Y * W + X];
end;

{ samplers }

function TImageSampler.Sample(X, Y: Integer; out P: TPixel): Boolean;
var
  FX, FY: Double;
  IX, IY: Integer;
begin
  AffApply(Inv, X + 0.5, Y + 0.5, FX, FY);
  if Nearest then
  begin
    IX := Floor(FX);
    IY := Floor(FY);
    if IX < 0 then IX := 0;
    if IY < 0 then IY := 0;
    if IX >= Img.Width then IX := Img.Width - 1;
    if IY >= Img.Height then IY := Img.Height - 1;
    P := Img.PixelPtr(IX, IY)^;
  end
  else
    P := Img.SampleBilinear(FX - 0.5, FY - 0.5);
  Result := True;
end;

function TShadeSampler.Sample(X, Y: Integer; out P: TPixel): Boolean;
var
  U, V: Double;
begin
  AffApply(Inv, X + 0.5, Y + 0.5, U, V);
  Result := Sh.ColorAt(U, V, P);
  if not Result and UseBackground and Sh.HasBackground then
  begin
    P := Sh.Background;
    Result := True;
  end;
end;

function TBufSampler.Sample(X, Y: Integer; out P: TPixel): Boolean;
begin
  X := X - OX;
  Y := Y - OY;
  if (X < 0) or (Y < 0) or (X >= Buf.Width) or (Y >= Buf.Height) then
  begin
    Result := False;
    Exit;
  end;
  P := Buf.PixelPtr(X, Y)^;
  Result := P.A > 0;
end;

function TTileSampler.Sample(X, Y: Integer; out P: TPixel): Boolean;
var
  FX, FY: Double;
  IX, IY, A: Integer;
begin
  AffApply(Inv, X + 0.5, Y + 0.5, FX, FY);
  IX := Floor(FX) mod Tile.Width;
  IY := Floor(FY) mod Tile.Height;
  if IX < 0 then IX := IX + Tile.Width;
  if IY < 0 then IY := IY + Tile.Height;
  P := Tile.PixelPtr(IX, IY)^;
  if Colorize then
  begin
    A := P.A;
    P := Color;
    P.A := (Color.A * A + 127) div 255;
  end;
  Result := P.A > 0;
end;

{ TPdfRenderer }

constructor TPdfRenderer.Create(AReader: TPdfReader);
begin
  inherited Create;
  FReader := AReader;
  FFile := AReader.PdfFile;
  FPath := TCurvePath.Create;
  FFonts := TList.Create;
  FFontObjs := TObjectList.Create(True);
  FImages := TList.Create;
  FImageObjs := TObjectList.Create(True);
  FAllClips := TObjectList.Create(True);
  FAllMasks := TObjectList.Create(True);
  FOffOCGs := TList.Create;
end;

destructor TPdfRenderer.Destroy;
begin
  FPath.Free;
  FFonts.Free;
  FFontObjs.Free;
  FImages.Free;
  FImageObjs.Free;
  FAllClips.Free;
  FAllMasks.Free;
  FOffOCGs.Free;
  FTextClip.Free;
  inherited;
end;

procedure TPdfRenderer.Warn(const S: string);
begin
  FFile.Warn(S);
end;

function TPdfRenderer.TimeUp: Boolean;
begin
  Result := FTimedOut;
  if Result or (FOpts.MaxMs <= 0) then Exit;
  Inc(FOps);
  if (FOps and 255) = 0 then
    if (Now - FStart) * 86400000 > FOpts.MaxMs then
    begin
      FTimedOut := True;
      Warn('rendering stopped: time limit reached');
    end;
  Result := FTimedOut;
end;

function TPdfRenderer.Res(R: TPdfObj; const Cat, Name: string): TPdfObj;
begin
  Result := FFile.DictGet(FFile.DictGet(R, Cat), Name);
end;

(* ---- clip and mask bookkeeping (objects are shared between states by
   reference count; all are owned by FAllClips / FAllMasks) ---- *)

function TPdfRenderer.NewClip: TPdfClip;
begin
  Result := TPdfClip.Create;
  FAllClips.Add(Result);
  Result.Refs := 1;
end;

procedure TPdfRenderer.ReleaseClip(C: TPdfClip);
begin
  if C = nil then Exit;
  Dec(C.Refs);
  if C.Refs <= 0 then
  begin
    C.Data := nil;   (* memory back now; the object goes with the list *)
  end;
end;

procedure TPdfRenderer.RetainState(var G: TPdfGState);
begin
  if G.Clip <> nil then Inc(G.Clip.Refs);
  if G.SMask <> nil then Inc(G.SMask.Refs);
end;

procedure TPdfRenderer.ReleaseState(var G: TPdfGState);
begin
  ReleaseClip(G.Clip);
  if G.SMask <> nil then
  begin
    Dec(G.SMask.Refs);
    if G.SMask.Refs <= 0 then G.SMask.Data := nil;
  end;
end;

procedure TPdfRenderer.ClipWithMask(const M: TAlphaMask);
var
  C, Old: TPdfClip;
  X, Y, V: Integer;
  X0, Y0, X1, Y1: Integer;
begin
  Old := FGS.Clip;
  C := NewClip;
  X0 := M.X0; Y0 := M.Y0; X1 := M.X0 + M.W; Y1 := M.Y0 + M.H;
  if Old <> nil then
  begin
    X0 := Max(X0, Old.X0); Y0 := Max(Y0, Old.Y0);
    X1 := Min(X1, Old.X0 + Old.W); Y1 := Min(Y1, Old.Y0 + Old.H);
  end;
  if (X1 <= X0) or (Y1 <= Y0) then
  begin
    C.X0 := 0; C.Y0 := 0; C.W := 0; C.H := 0;
  end
  else
  begin
    C.X0 := X0; C.Y0 := Y0; C.W := X1 - X0; C.H := Y1 - Y0;
    SetLength(C.Data, C.W * C.H);
    for Y := Y0 to Y1 - 1 do
      for X := X0 to X1 - 1 do
      begin
        V := M.Data[(Y - M.Y0) * M.W + X - M.X0];
        if Old <> nil then V := (V * Old.At(X, Y) + 127) div 255;
        C.Data[(Y - Y0) * C.W + X - X0] := V;
      end;
  end;
  ReleaseClip(Old);
  FGS.Clip := C;
end;

procedure TPdfRenderer.ClipWithPoly(P: TPolyPath; EvenOdd: Boolean);
var
  M: TAlphaMask;
begin
  RasterizePoly(P, FW, FH, EvenOdd, M);
  ClipWithMask(M);
end;

procedure TPdfRenderer.ClipRect(X0, Y0, X1, Y1: Double; const M: TAffine);
var
  CP: TCurvePath;
  PP: TPolyPath;
begin
  CP := TCurvePath.Create;
  try
    CP.MoveTo(X0, Y0);
    CP.LineTo(X1, Y0);
    CP.LineTo(X1, Y1);
    CP.LineTo(X0, Y1);
    CP.Close;
    PP := CP.Flatten(M, 0.25);
    try
      ClipWithPoly(PP, False);
    finally
      PP.Free;
    end;
  finally
    CP.Free;
  end;
end;

(* a coverage mask of the whole clip area (the page without a clip) *)
procedure TPdfRenderer.ClipMaskRect(out M: TAlphaMask);
begin
  if FGS.Clip <> nil then
  begin
    M.X0 := FGS.Clip.X0; M.Y0 := FGS.Clip.Y0; M.W := FGS.Clip.W; M.H := FGS.Clip.H;
  end
  else
  begin
    M.X0 := 0; M.Y0 := 0; M.W := FW; M.H := FH;
  end;
  M.Data := nil;
  SetLength(M.Data, M.W * M.H);
  if M.W * M.H > 0 then FillChar(M.Data[0], M.W * M.H, 255);
end;

(* ---- painting ---- *)

procedure TPdfRenderer.PaintMask(const M: TAlphaMask; Sampler: TPdfSampler; const Solid: TPixel;
  Alpha: Double; BM: TBlendMode);
var
  X, Y, X0, Y0, X1, Y1, C, AI: Integer;
  P: PPixel;
  Px: TPixel;
  Clip: TPdfClip;
  SM: TPdfSMask;
  Src: PByte;
begin
  if (M.W <= 0) or (M.H <= 0) or (FHiddenDepth > 0) then Exit;
  AI := Round(Alpha * 255);
  if AI <= 0 then Exit;
  if AI > 255 then AI := 255;
  Clip := FGS.Clip;
  SM := FGS.SMask;
  X0 := Max(M.X0, FTarget.OX);
  Y0 := Max(M.Y0, FTarget.OY);
  X1 := Min(M.X0 + M.W, FTarget.OX + FTarget.Ras.Width);
  Y1 := Min(M.Y0 + M.H, FTarget.OY + FTarget.Ras.Height);
  if Clip <> nil then
  begin
    X0 := Max(X0, Clip.X0); Y0 := Max(Y0, Clip.Y0);
    X1 := Min(X1, Clip.X0 + Clip.W); Y1 := Min(Y1, Clip.Y0 + Clip.H);
  end;
  for Y := Y0 to Y1 - 1 do
  begin
    P := FTarget.Ras.PixelPtr(X0 - FTarget.OX, Y - FTarget.OY);
    Src := @M.Data[(Y - M.Y0) * M.W + X0 - M.X0];
    for X := X0 to X1 - 1 do
    begin
      C := Src^;
      Inc(Src);
      if C > 0 then
      begin
        if Clip <> nil then C := (C * Clip.Data[(Y - Clip.Y0) * Clip.W + X - Clip.X0] + 127) div 255;
        if (C > 0) and (SM <> nil) then C := (C * SM.At(X, Y) + 127) div 255;
        if AI < 255 then C := (C * AI + 127) div 255;
        if C > 0 then
        begin
          if Sampler = nil then
            BlendPixel(P^, Solid, BM, C)
          else if Sampler.Sample(X, Y, Px) then
            BlendPixel(P^, Px, BM, C);
        end;
      end;
      Inc(P);
    end;
  end;
end;

procedure TPdfRenderer.PaintColor(const M: TAlphaMask; const C: TPdfColorState; Alpha: Double);
var
  Smp: TPdfSampler;
begin
  if C.IsPattern then
  begin
    if MakePatternSampler(C, Smp) then
      try
        PaintMask(M, Smp, clBlackPx, Alpha, FGS.Blend);
      finally
        Smp.Free;
      end;
    Exit;
  end;
  if C.CS.NoInk then Exit;
  PaintMask(M, nil, C.Pixel, Alpha, FGS.Blend);
end;

procedure TPdfRenderer.FillPoly(P: TPolyPath; EvenOdd: Boolean; const C: TPdfColorState; Alpha: Double);
var
  M: TAlphaMask;
begin
  RasterizePoly(P, FW, FH, EvenOdd, M);
  PaintColor(M, C, Alpha);
end;

procedure TPdfRenderer.FillPath(EvenOdd: Boolean);
var
  PP: TPolyPath;
begin
  if FPath.IsEmpty then Exit;
  PP := FPath.Flatten(FGS.CTM, 0.2);
  try
    FillPoly(PP, EvenOdd, FGS.Fill, FGS.FillAlpha);
  finally
    PP.Free;
  end;
end;

(* the stroke of Src (in a space ToUser maps to user space) as device
   polygons *)
function TPdfRenderer.StrokeToDevice(Src: TCurvePath; const ToUser: TAffine): TPolyPath;
var
  UserPP, Dashed, St: TPolyPath;
  S: TStrokeStyle;
  Sc, Tol: Double;
  I: Integer;
  DevDash: TDoubleArray;
begin
  Sc := AffScale(FGS.CTM);
  if Sc < 1E-9 then Sc := 1E-9;
  S.Join := FGS.Join;
  S.Cap := FGS.Cap;
  S.MiterLimit := FGS.Miter;
  S.Dashes := nil;
  S.DashOffset := 0;
  if FGS.LineWidth * Sc < 1 then
  begin
    (* a hairline: one device pixel wide, on the pixel centres (as
       Poppler's stroke adjustment draws them) *)
    UserPP := Src.Flatten(AffMul(ToUser, FGS.CTM), 0.2);
    try
      for I := 0 to UserPP.NPts - 1 do
      begin
        UserPP.Pts[I].X := Floor(UserPP.Pts[I].X) + 0.5;
        UserPP.Pts[I].Y := Floor(UserPP.Pts[I].Y) + 0.5;
      end;
      if Length(FGS.Dash) > 0 then
      begin
        SetLength(DevDash, Length(FGS.Dash));
        for I := 0 to High(FGS.Dash) do DevDash[I] := FGS.Dash[I] * Sc;
        Dashed := DashPolyPath(UserPP, DevDash, FGS.DashPhase * Sc);
        UserPP.Free;
        UserPP := Dashed;
      end;
      S.Width := 1;
      if S.Cap = lcButt then S.Cap := lcSquare;
      S.Join := ljBevel;
      Result := StrokePolyPath(UserPP, S, 0.2);
    finally
      UserPP.Free;
    end;
    Exit;
  end;
  Tol := 0.2 / Sc;
  UserPP := Src.Flatten(ToUser, Tol);
  try
    S.Width := FGS.LineWidth;
    if Length(FGS.Dash) > 0 then
    begin
      Dashed := DashPolyPath(UserPP, FGS.Dash, FGS.DashPhase);
      UserPP.Free;
      UserPP := Dashed;
    end;
    St := StrokePolyPath(UserPP, S, Tol);
    St.Transform(FGS.CTM);
    Result := St;
  finally
    UserPP.Free;
  end;
end;

procedure TPdfRenderer.StrokePath;
var
  PP: TPolyPath;
begin
  if FPath.IsEmpty then Exit;
  PP := StrokeToDevice(FPath, AffIdentity);
  try
    FillPoly(PP, False, FGS.Stroke, FGS.StrokeAlpha);
  finally
    PP.Free;
  end;
end;

(* ---- colour ---- *)

procedure TPdfRenderer.UpdatePixel(var C: TPdfColorState);
begin
  if C.IsPattern then Exit;
  C.Pixel := ColorSpaceToPixel(C.CS, C.Comps);
end;

procedure TPdfRenderer.SetColorSpace(var C: TPdfColorState; CSObj: TPdfObj; R: TPdfObj);
var
  O, Named: TPdfObj;
  I: Integer;
  Nm: string;
begin
  C.IsPattern := False;
  C.Pattern := nil;
  C.HasUnder := False;
  O := FFile.Resolve(CSObj);
  (* a named resource that is a pattern space *)
  if (O <> nil) and (O.Kind = pkName) then
  begin
    Nm := O.Str;
    if Nm = 'Pattern' then
    begin
      C.IsPattern := True;
      C.NComps := 0;
      Exit;
    end;
    if (Nm <> 'DeviceGray') and (Nm <> 'DeviceRGB') and (Nm <> 'DeviceCMYK') and (Nm <> 'G') and
      (Nm <> 'RGB') and (Nm <> 'CMYK') then
    begin
      Named := Res(R, 'ColorSpace', Nm);
      if Named <> nil then O := Named;
    end;
  end;
  O := FFile.Resolve(O);
  if (O <> nil) and (O.Kind = pkArray) and (O.Count >= 1) and FFile.Resolve(O.Item(0)).IsName('Pattern') then
  begin
    C.IsPattern := True;
    C.NComps := 0;
    if O.Count >= 2 then
      C.HasUnder := ResolveColorSpace(FFile, O.Item(1), R, 0, C.UnderCS);
    Exit;
  end;
  if (O <> nil) and (O.Kind = pkName) and (O.Str = 'Pattern') then
  begin
    C.IsPattern := True;
    Exit;
  end;
  if not ResolveColorSpace(FFile, O, R, 0, C.CS) then
  begin
    C.CS.Kind := ckGray;
    C.CS.N := 1;
  end;
  C.NComps := C.CS.N;
  (* initial colour: black / zero; Separation and DeviceN tints 1 *)
  for I := 0 to 31 do C.Comps[I] := 0;
  if C.CS.Kind = ckCMYK then C.Comps[3] := 1;
  if C.CS.Kind = ckTint then for I := 0 to C.CS.N - 1 do C.Comps[I] := 1;
  if C.CS.Kind = ckLab then
  begin
    C.Comps[0] := 0;
  end;
  UpdatePixel(C);
end;

procedure TPdfRenderer.SetDeviceColor(var C: TPdfColorState; Kind: TCsKind; const Ops: array of TOperand; N: Integer);
var
  I, K: Integer;
begin
  C.IsPattern := False;
  C.Pattern := nil;
  FillChar(C.CS.WP, SizeOf(C.CS.WP), 0);
  C.CS.Kind := Kind;
  C.CS.Tint := nil;
  C.CS.NoInk := False;
  C.CS.Lookup := nil;
  C.CS.N := 1;
  case Kind of
    ckRGB: C.CS.N := 3;
    ckCMYK: C.CS.N := 4;
  end;
  C.NComps := C.CS.N;
  K := C.CS.N;
  for I := 0 to K - 1 do
    if (N - K + I >= 0) and Ops[N - K + I].IsNum then C.Comps[I] := Ops[N - K + I].Num
    else C.Comps[I] := 0;
  UpdatePixel(C);
end;

procedure TPdfRenderer.SetColorOps(var C: TPdfColorState; const Ops: array of TOperand; N: Integer; R: TPdfObj);
var
  I, K, NNum: Integer;
begin
  (* scn: numbers, then an optional pattern name *)
  if C.IsPattern then
  begin
    if (N > 0) and (Ops[N - 1].Obj <> nil) and (Ops[N - 1].Obj.Kind = pkName) then
      C.Pattern := Res(R, 'Pattern', Ops[N - 1].Obj.Str)
    else
      C.Pattern := nil;
    (* the colour of an uncoloured pattern *)
    if C.HasUnder then
    begin
      NNum := 0;
      for I := 0 to N - 2 do if Ops[I].IsNum then Inc(NNum);
      for I := 0 to 31 do C.Comps[I] := 0;
      K := 0;
      for I := 0 to N - 2 do
        if Ops[I].IsNum and (K < 32) then
        begin
          C.Comps[K] := Ops[I].Num;
          Inc(K);
        end;
      C.Pixel := ColorSpaceToPixel(C.UnderCS, C.Comps);
    end
    else
      C.Pixel := clBlackPx;
    Exit;
  end;
  K := 0;
  for I := 0 to N - 1 do
    if Ops[I].IsNum and (K < 32) then
    begin
      C.Comps[K] := Ops[I].Num;
      Inc(K);
    end;
  UpdatePixel(C);
end;

(* ---- patterns and shadings ---- *)

function TPdfRenderer.MakeShadingSampler(ShObj, Res0: TPdfObj; const ToDevice: TAffine; UseBg: Boolean;
  const Bounds: TAlphaMask; out Smp: TPdfSampler): Boolean;
var
  Sh: TPdfShading;
  SS: TShadeSampler;
  BS: TBufSampler;
  Buf: TRaster;
  Inv, M: TAffine;
begin
  Result := False;
  Smp := nil;
  Sh := TPdfShading.Create;
  if not Sh.Load(FFile, ShObj, Res0) then
  begin
    Sh.Free;
    Exit;
  end;
  if Sh.IsMesh then
  begin
    try
      if (Bounds.W <= 0) or (Bounds.H <= 0) then Exit;
      Buf := TRaster.Create(Bounds.W, Bounds.H, clTransparentPx);
      M := ToDevice;
      M.E := M.E - Bounds.X0;
      M.F := M.F - Bounds.Y0;
      Sh.RenderMesh(Buf, M);
      BS := TBufSampler.Create;
      BS.Buf := Buf;
      BS.OX := Bounds.X0;
      BS.OY := Bounds.Y0;
      Smp := BS;
      Result := True;
    finally
      Sh.Free;
    end;
    Exit;
  end;
  if not AffInvert(ToDevice, Inv) then
  begin
    Sh.Free;
    Exit;
  end;
  SS := TShadeSampler.Create;
  SS.Sh := Sh;
  SS.Inv := Inv;
  SS.UseBackground := UseBg;
  Smp := SS;
  Result := True;
end;

procedure FreeSampler(Smp: TPdfSampler);
begin
  if Smp is TShadeSampler then TShadeSampler(Smp).Sh.Free;
  if Smp is TBufSampler then TBufSampler(Smp).Buf.Free;
  if Smp is TTileSampler then TTileSampler(Smp).Tile.Free;
  Smp.Free;
end;

procedure TPdfRenderer.DoShading(ShObj: TPdfObj; R: TPdfObj);
var
  M: TAlphaMask;
  Smp: TPdfSampler;
  Sh: TPdfShading;
  HasBox: Boolean;
  B: array[0..3] of Double;
  I: Integer;
  SavedClip: TPdfClip;
begin
  ShObj := FFile.Resolve(ShObj);
  if ShObj = nil then Exit;
  (* the shading's own /BBox clips in the current user space *)
  Sh := TPdfShading.Create;
  try
    HasBox := Sh.Load(FFile, ShObj, R) and Sh.HasBBox;
    if HasBox then for I := 0 to 3 do B[I] := Sh.BBox(I);
  finally
    Sh.Free;
  end;
  SavedClip := FGS.Clip;
  if SavedClip <> nil then Inc(SavedClip.Refs);
  try
    if HasBox then ClipRect(B[0], B[1], B[2], B[3], FGS.CTM);
    ClipMaskRect(M);
    if MakeShadingSampler(ShObj, R, FGS.CTM, False, M, Smp) then
      try
        PaintMask(M, Smp, clBlackPx, FGS.FillAlpha, FGS.Blend);
      finally
        FreeSampler(Smp);
      end;
  finally
    ReleaseClip(FGS.Clip);
    FGS.Clip := SavedClip;
  end;
end;

function TPdfRenderer.MakePatternSampler(const C: TPdfColorState; out Smp: TPdfSampler): Boolean;
var
  Pat, R2: TPdfObj;
  PType, PaintType, TW, TH, I, J, SaveSP: Integer;
  PM, ToDev, TileM, Inv: TAffine;
  BB: array[0..3] of Double;
  XStep, YStep, SX, SY: Double;
  Bounds: TAlphaMask;
  Tile: TRaster;
  TS: TTileSampler;
  SavedTarget: TPdfTarget;
  SavedGS: TPdfGState;
  SavedBase: TAffine;
  SavedW, SavedH: Integer;
  SavedPath: TCurvePath;
  Sd: TPdfStreamData;
  O: TPdfObj;
begin
  Result := False;
  Smp := nil;
  Pat := C.Pattern;
  if Pat = nil then Exit;
  PType := FFile.DictInt(Pat, 'PatternType', 1);
  ArrToAff(FFile, FFile.DictGet(Pat, 'Matrix'), PM);
  ToDev := AffMul(PM, FBaseCTM);
  if PType = 2 then
  begin
    ClipMaskRect(Bounds);
    Result := MakeShadingSampler(FFile.DictGet(Pat, 'Shading'), nil, ToDev, True, Bounds, Smp);
    Exit;
  end;
  (* tiling *)
  if (Pat.Kind <> pkStream) or (FDepth >= MaxDepth) then Exit;
  PaintType := FFile.DictInt(Pat, 'PaintType', 1);
  O := FFile.DictGet(Pat, 'BBox');
  if (O = nil) or (O.Kind <> pkArray) or (O.Count < 4) then Exit;
  for I := 0 to 3 do BB[I] := FFile.Resolve(O.Item(I)).AsNum;
  XStep := FFile.DictNum(Pat, 'XStep', BB[2] - BB[0]);
  YStep := FFile.DictNum(Pat, 'YStep', BB[3] - BB[1]);
  if (Abs(XStep) < 1E-6) or (Abs(YStep) < 1E-6) then Exit;
  (* the tile's pixel size from the matrix's scale on the device *)
  SX := Sqrt(Sqr(ToDev.A) + Sqr(ToDev.B));
  SY := Sqrt(Sqr(ToDev.C) + Sqr(ToDev.D));
  TW := Max(1, Round(Abs(XStep) * SX));
  TH := Max(1, Round(Abs(YStep) * SY));
  if TW > 2048 then TW := 2048;
  if TH > 2048 then TH := 2048;
  if Int64(TW) * TH > 2048 * 2048 then Exit;
  (* tile space: pattern space scaled to the tile's pixels, origin at the
     cell's corner (BBox lower left), y down *)
  TileM := Affine(TW / XStep, 0, 0, -TH / YStep, -BB[0] * TW / XStep, BB[1] * TH / YStep + TH);
  Tile := TRaster.Create(TW, TH, clTransparentPx);
  SavedTarget := FTarget;
  SavedGS := FGS;
  SavedBase := FBaseCTM;
  SavedW := FW;
  SavedH := FH;
  SavedPath := FPath;
  SaveSP := FSP;
  RetainState(SavedGS);
  FPath := TCurvePath.Create;
  Inc(FDepth);
  try
    Sd := FFile.DecodeStream(Pat);
    R2 := FFile.DictGet(Pat, 'Resources');
    FTarget.Ras := Tile;
    FTarget.OX := 0;
    FTarget.OY := 0;
    FW := TW;
    FH := TH;
    if PaintType = 2 then Inc(FType3Uncolored);
    (* the cell and its neighbours, for content reaching across *)
    for J := -1 to 1 do
      for I := -1 to 1 do
      begin
        FGS.CTM := AffMul(Affine(1, 0, 0, 1, I * XStep, J * YStep), TileM);
        FBaseCTM := FGS.CTM;
        ReleaseState(FGS);
        FGS.Clip := nil;
        FGS.SMask := nil;
        FGS.FillAlpha := 1;
        FGS.StrokeAlpha := 1;
        FGS.Blend := bmNormal;
        if PaintType = 2 then
        begin
          FGS.Fill.IsPattern := False;
          FGS.Fill.CS.Kind := ckGray; FGS.Fill.CS.N := 1; FGS.Fill.CS.Tint := nil; FGS.Fill.CS.NoInk := False;
          FGS.Fill.Comps[0] := 0;
          FGS.Fill.Pixel := clBlackPx;
          FGS.Stroke := FGS.Fill;
        end;
        ClipRect(BB[0], BB[1], BB[2], BB[3], FGS.CTM);
        FPath.Clear;
        Run(Sd.Data, R2);
        while FSP > SaveSP do
        begin
          Dec(FSP);
          ReleaseState(FGS);
          FGS := FStack[FSP];
        end;
        ReleaseState(FGS);
        FGS.Clip := nil;
        FGS.SMask := nil;
      end;
  finally
    if PaintType = 2 then Dec(FType3Uncolored);
    Dec(FDepth);
    FPath.Free;
    FPath := SavedPath;
    FTarget := SavedTarget;
    ReleaseState(FGS);
    FGS := SavedGS;
    FBaseCTM := SavedBase;
    FW := SavedW;
    FH := SavedH;
  end;
  (* device -> pattern space -> tile pixels *)
  if not AffInvert(ToDev, Inv) then
  begin
    Tile.Free;
    Exit;
  end;
  Inv := AffMul(Inv, TileM);
  TS := TTileSampler.Create;
  TS.Tile := Tile;
  TS.Inv := Inv;
  TS.Colorize := PaintType = 2;
  TS.Color := C.Pixel;
  Smp := TS;
  Result := True;
end;

(* ---- images ---- *)

type
  TStencilSampler = class(TImageSampler)
  public
    Color: TPixel;
    function Sample(X, Y: Integer; out P: TPixel): Boolean; override;
  end;

function TStencilSampler.Sample(X, Y: Integer; out P: TPixel): Boolean;
var
  Q: TPixel;
begin
  inherited Sample(X, Y, Q);
  P := Color;
  P.A := (Color.A * Q.A + 127) div 255;
  Result := P.A > 0;
end;

(* area-average resampling to NW x NH (premultiplied, separable) *)
type
  TAreaTap = record
    First, Count: Integer;
    W: array of Single;
  end;
  TAreaTapArray = array of TAreaTap;

procedure AreaTaps(SrcN, DstN: Integer; out T: TAreaTapArray);
var
  I, J, J0, J1: Integer;
  S, A, B, L, R, Sum: Double;
begin
  SetLength(T, DstN);
  S := SrcN / DstN;
  for I := 0 to DstN - 1 do
  begin
    A := I * S;
    B := A + S;
    J0 := Floor(A);
    J1 := Min(SrcN - 1, Ceil(B) - 1);
    if J1 < J0 then J1 := J0;
    T[I].First := J0;
    T[I].Count := J1 - J0 + 1;
    SetLength(T[I].W, T[I].Count);
    Sum := 0;
    for J := J0 to J1 do
    begin
      L := Max(A, J);
      R := Min(B, J + 1);
      T[I].W[J - J0] := Max(0, R - L);
      Sum := Sum + T[I].W[J - J0];
    end;
    if Sum > 0 then
      for J := 0 to T[I].Count - 1 do T[I].W[J] := T[I].W[J] / Sum;
  end;
end;

function ResampleArea(Src: TRaster; NW, NH: Integer): TRaster;
var
  TX, TY: TAreaTapArray;
  Tmp: array of Single;   (* NW x Src.Height x 4, premultiplied *)
  X, Y, K, Base: Integer;
  P: PPixel;
  Wt, R, G, B, A: Double;
  Q: PPixel;
  Row: Integer;
begin
  AreaTaps(Src.Width, NW, TX);
  AreaTaps(Src.Height, NH, TY);
  SetLength(Tmp, NW * Src.Height * 4);
  for Y := 0 to Src.Height - 1 do
  begin
    Row := Y * NW * 4;
    for X := 0 to NW - 1 do
    begin
      R := 0; G := 0; B := 0; A := 0;
      P := Src.PixelPtr(TX[X].First, Y);
      for K := 0 to TX[X].Count - 1 do
      begin
        Wt := TX[X].W[K] * P^.A;
        R := R + Wt * P^.R;
        G := G + Wt * P^.G;
        B := B + Wt * P^.B;
        A := A + Wt;
        Inc(P);
      end;
      Base := Row + X * 4;
      Tmp[Base] := R; Tmp[Base + 1] := G; Tmp[Base + 2] := B; Tmp[Base + 3] := A;
    end;
  end;
  Result := TRaster.Create(NW, NH);
  for Y := 0 to NH - 1 do
  begin
    Q := Result.PixelPtr(0, Y);
    for X := 0 to NW - 1 do
    begin
      R := 0; G := 0; B := 0; A := 0;
      for K := 0 to TY[Y].Count - 1 do
      begin
        Wt := TY[Y].W[K];
        Base := ((TY[Y].First + K) * NW + X) * 4;
        R := R + Wt * Tmp[Base];
        G := G + Wt * Tmp[Base + 1];
        B := B + Wt * Tmp[Base + 2];
        A := A + Wt * Tmp[Base + 3];
      end;
      if A > 0.5 then
      begin
        Q^.R := ClampF255(R / A);
        Q^.G := ClampF255(G / A);
        Q^.B := ClampF255(B / A);
        Q^.A := ClampF255(A);
      end
      else
        Q^ := clTransparentPx;
      Inc(Q);
    end;
  end;
end;

function TPdfRenderer.DecodeCached(Img, R: TPdfObj): TRaster;
var
  I: Integer;
begin
  for I := 0 to FImages.Count div 2 - 1 do
    if FImages[2 * I] = Pointer(Img) then
    begin
      Result := TRaster(FImages[2 * I + 1]);
      Exit;
    end;
  Result := DecodeImageStream(FFile, Img, R, clBlackPx, 0);
  if (Img.HasOwnData) or (FImagePixels + Int64(Result.Width) * Result.Height > 48 * 1000 * 1000) then Exit;
  FImagePixels := FImagePixels + Int64(Result.Width) * Result.Height;
  FImages.Add(Img);
  FImages.Add(Result);
  FImageObjs.Add(Result);
end;

procedure TPdfRenderer.DoImage(Img, R: TPdfObj);
var
  Ras, Used, Reduced: TRaster;
  Cached, Stencil, Interp, Upright: Boolean;
  Inv: TAffine;
  LU, LV, RX, RY: Double;
  Smp: TImageSampler;
  CP: TCurvePath;
  PP: TPolyPath;
  M: TAlphaMask;
  O: TPdfObj;
begin
  if FHiddenDepth > 0 then Exit;
  Stencil := False;
  O := FFile.DictGet(Img, 'ImageMask');
  if O = nil then O := FFile.DictGet(Img, 'IM');
  if (O <> nil) and (O.Kind = pkBool) and (O.Num <> 0) then Stencil := True;
  O := FFile.DictGet(Img, 'Interpolate');
  if O = nil then O := FFile.DictGet(Img, 'I');
  Interp := (O <> nil) and (O.Kind = pkBool) and (O.Num <> 0);
  try
    Ras := DecodeCached(Img, R);
  except
    on E: EImgFormat do
    begin
      Warn('image skipped: ' + E.Message);
      Exit;
    end;
  end;
  Cached := FImageObjs.IndexOf(Ras) >= 0;
  Reduced := nil;
  try
    if not AffInvert(FGS.CTM, Inv) then Exit;
    (* device -> image pixels *)
    Inv := AffMul(Inv, Affine(Ras.Width, 0, 0, -Ras.Height, 0, Ras.Height));
    LU := Sqrt(Sqr(FGS.CTM.A) + Sqr(FGS.CTM.B));
    LV := Sqrt(Sqr(FGS.CTM.C) + Sqr(FGS.CTM.D));
    if (LU < 1E-6) or (LV < 1E-6) then Exit;
    RX := Ras.Width / LU;    (* image pixels per device pixel *)
    RY := Ras.Height / LV;
    Used := Ras;
    Upright := (Abs(FGS.CTM.B) < 1E-6 * LU) and (Abs(FGS.CTM.C) < 1E-6 * LV);
    (* shrunk: area-averaged to the device size first (exactly the
       device pixels for an upright image, drawn without interpolation) *)
    if ((RX > 1.05) or (RY > 1.05)) and (Int64(Ras.Width) * Ras.Height > 4) then
    begin
      if Upright then
        Reduced := ResampleArea(Ras, Max(1, Min(Ras.Width, Round(LU))), Max(1, Min(Ras.Height, Round(LV))))
      else
        Reduced := ResampleArea(Ras, Max(1, Min(Ras.Width, Ceil(Ras.Width / Max(1, RX)))),
          Max(1, Min(Ras.Height, Ceil(Ras.Height / Max(1, RY)))));
      Used := Reduced;
      Inv := AffMul(Inv, Affine(Reduced.Width / Ras.Width, 0, 0, Reduced.Height / Ras.Height, 0, 0));
    end;
    if Stencil then
    begin
      Smp := TStencilSampler.Create;
      TStencilSampler(Smp).Color := FGS.Fill.Pixel;
    end
    else
      Smp := TImageSampler.Create;
    try
      Smp.Img := Used;
      Smp.Inv := Inv;
      Smp.Nearest := (Upright and (Reduced <> nil)) or (not Interp and ((1 / RX >= 4) or (1 / RY >= 4)));
      CP := TCurvePath.Create;
      try
        CP.MoveTo(0, 0);
        CP.LineTo(1, 0);
        CP.LineTo(1, 1);
        CP.LineTo(0, 1);
        CP.Close;
        PP := CP.Flatten(FGS.CTM, 0.2);
        try
          RasterizePoly(PP, FW, FH, False, M);
        finally
          PP.Free;
        end;
      finally
        CP.Free;
      end;
      PaintMask(M, Smp, clBlackPx, FGS.FillAlpha, FGS.Blend);
    finally
      Smp.Free;
    end;
  finally
    Reduced.Free;
    if not Cached then Ras.Free;
  end;
end;

(* ---- XObjects, groups, soft masks ---- *)

function TPdfRenderer.OCHidden(Props: TPdfObj): Boolean;
var
  Typ: string;
  OCGs, O: TPdfObj;
  P: string;
  I, NOn, NOff: Integer;
  function IsOff(G: TPdfObj): Boolean;
  begin
    IsOff := FOffOCGs.IndexOf(FFile.Resolve(G)) >= 0;
  end;
begin
  Result := False;
  Props := FFile.Resolve(Props);
  if (Props = nil) or (Props.Kind <> pkDict) then Exit;
  Typ := FFile.DictName(Props, 'Type');
  if Typ = 'OCG' then
    Result := IsOff(Props)
  else if Typ = 'OCMD' then
  begin
    OCGs := FFile.DictGet(Props, 'OCGs');
    P := FFile.DictName(Props, 'P');
    NOn := 0;
    NOff := 0;
    if OCGs = nil then Exit;
    if OCGs.Kind = pkDict then
    begin
      if IsOff(OCGs) then Inc(NOff) else Inc(NOn);
    end
    else if OCGs.Kind = pkArray then
      for I := 0 to OCGs.Count - 1 do
      begin
        O := FFile.Resolve(OCGs.Item(I));
        if O = nil then Continue;
        if IsOff(O) then Inc(NOff) else Inc(NOn);
      end;
    if (P = '') or (P = 'AnyOn') then Result := (NOn = 0) and (NOff > 0)
    else if P = 'AllOn' then Result := NOff > 0
    else if P = 'AnyOff' then Result := NOff = 0
    else if P = 'AllOff' then Result := NOn > 0;
  end;
end;

procedure TPdfRenderer.DoXObject(XObj, R: TPdfObj);
var
  Sub: string;
  M: TAffine;
begin
  XObj := FFile.Resolve(XObj);
  if (XObj = nil) or (XObj.Kind <> pkStream) then Exit;
  if (FFile.DictGet(XObj, 'OC') <> nil) and OCHidden(FFile.DictGet(XObj, 'OC')) then Exit;
  Sub := FFile.DictName(XObj, 'Subtype');
  if Sub = 'Image' then
    DoImage(XObj, R)
  else if (Sub = 'Form') or (FFile.DictGet(XObj, 'BBox') <> nil) then
  begin
    ArrToAff(FFile, FFile.DictGet(XObj, 'Matrix'), M);
    DoForm(XObj, R, M, False);
  end;
end;

procedure TPdfRenderer.DoForm(XObj, R: TPdfObj; const FormMatrix: TAffine; IsAnnot: Boolean);
var
  Grp, BB, R2: TPdfObj;
  IsTr, Isolated, NeedBuf: Boolean;
  B: array[0..3] of Double;
  I: Integer;
  Sd: TPdfStreamData;
  SavedBase: TAffine;
  M: TAffine;
begin
  if FDepth >= MaxDepth then Exit;
  Grp := FFile.DictGet(XObj, 'Group');
  IsTr := (Grp <> nil) and (FFile.DictName(Grp, 'S') = 'Transparency');
  Isolated := IsTr and (FFile.DictGet(Grp, 'I') <> nil) and (FFile.DictGet(Grp, 'I').AsInt <> 0);
  NeedBuf := IsTr and ((FGS.FillAlpha < 0.999) or (FGS.Blend <> bmNormal) or (FGS.SMask <> nil) or Isolated);
  M := AffMul(FormMatrix, FGS.CTM);
  R2 := FFile.DictGet(XObj, 'Resources');
  if R2 = nil then R2 := R;
  if NeedBuf then
  begin
    RunGroup(XObj, R2, M, Isolated or (FGS.Blend <> bmNormal), FGS.FillAlpha, FGS.Blend, FGS.SMask);
    Exit;
  end;
  (* q, cm, clip to the box, the content, Q *)
  if FSP >= Length(FStack) then SetLength(FStack, FSP * 2 + 16);
  FStack[FSP] := FGS;
  RetainState(FStack[FSP]);
  Inc(FSP);
  SavedBase := FBaseCTM;
  Inc(FDepth);
  try
    FGS.CTM := M;
    FBaseCTM := M;
    BB := FFile.DictGet(XObj, 'BBox');
    if (BB <> nil) and (BB.Kind = pkArray) and (BB.Count >= 4) then
    begin
      for I := 0 to 3 do B[I] := FFile.Resolve(BB.Item(I)).AsNum;
      ClipRect(B[0], B[1], B[2], B[3], FGS.CTM);
    end;
    try
      Sd := FFile.DecodeStream(XObj);
      if Sd.ImageFilter = '' then Run(Sd.Data, R2);
    except
      on E: EImgFormat do Warn('form XObject skipped: ' + E.Message);
    end;
  finally
    Dec(FDepth);
    FBaseCTM := SavedBase;
    (* back to the saved state (Run pops what the form left) *)
    Dec(FSP);
    ReleaseState(FGS);
    FGS := FStack[FSP];
  end;
  if IsAnnot then ;
end;

procedure TPdfRenderer.RunGroup(XObj, R: TPdfObj; const M: TAffine; Isolated: Boolean;
  Alpha: Double; BM: TBlendMode; Mask: TPdfSMask);
var
  BB: TPdfObj;
  B: array[0..3] of Double;
  I, X, Y, X0, Y0, X1, Y1, C, AI, SaveSP: Integer;
  PX, PY, MinX, MinY, MaxX, MaxY: Double;
  Buf: TRaster;
  SavedTarget: TPdfTarget;
  SavedGS: TPdfGState;
  SavedBase: TAffine;
  SavedPath: TCurvePath;
  Sd: TPdfStreamData;
  P, Q: PPixel;
  OuterClip: TPdfClip;
  DA, SA, OA: Integer;
begin
  BB := FFile.DictGet(XObj, 'BBox');
  X0 := 0; Y0 := 0; X1 := FW; Y1 := FH;
  if (BB <> nil) and (BB.Kind = pkArray) and (BB.Count >= 4) then
  begin
    for I := 0 to 3 do B[I] := FFile.Resolve(BB.Item(I)).AsNum;
    AffApply(M, B[0], B[1], PX, PY);
    MinX := PX; MaxX := PX; MinY := PY; MaxY := PY;
    AffApply(M, B[2], B[1], PX, PY);
    MinX := Min(MinX, PX); MaxX := Max(MaxX, PX); MinY := Min(MinY, PY); MaxY := Max(MaxY, PY);
    AffApply(M, B[0], B[3], PX, PY);
    MinX := Min(MinX, PX); MaxX := Max(MaxX, PX); MinY := Min(MinY, PY); MaxY := Max(MaxY, PY);
    AffApply(M, B[2], B[3], PX, PY);
    MinX := Min(MinX, PX); MaxX := Max(MaxX, PX); MinY := Min(MinY, PY); MaxY := Max(MaxY, PY);
    if MaxX - MinX > 1E7 then MaxX := MinX + 1E7;
    if MaxY - MinY > 1E7 then MaxY := MinY + 1E7;
    X0 := Max(X0, Floor(MinX)); Y0 := Max(Y0, Floor(MinY));
    X1 := Min(X1, Ceil(MaxX)); Y1 := Min(Y1, Ceil(MaxY));
  end;
  OuterClip := FGS.Clip;
  if OuterClip <> nil then
  begin
    X0 := Max(X0, OuterClip.X0); Y0 := Max(Y0, OuterClip.Y0);
    X1 := Min(X1, OuterClip.X0 + OuterClip.W); Y1 := Min(Y1, OuterClip.Y0 + OuterClip.H);
  end;
  X0 := Max(X0, FTarget.OX); Y0 := Max(Y0, FTarget.OY);
  X1 := Min(X1, FTarget.OX + FTarget.Ras.Width); Y1 := Min(Y1, FTarget.OY + FTarget.Ras.Height);
  if (X1 <= X0) or (Y1 <= Y0) or (FDepth >= MaxDepth) then Exit;
  if Isolated then
    Buf := TRaster.Create(X1 - X0, Y1 - Y0, clTransparentPx)
  else
  begin
    Buf := TRaster.Create(X1 - X0, Y1 - Y0);
    Buf.CopyRect(FTarget.Ras, IntRect(X0 - FTarget.OX, Y0 - FTarget.OY, X1 - FTarget.OX, Y1 - FTarget.OY), 0, 0);
  end;
  SavedTarget := FTarget;
  SavedGS := FGS;
  RetainState(SavedGS);
  SavedBase := FBaseCTM;
  SavedPath := FPath;
  SaveSP := FSP;
  FPath := TCurvePath.Create;
  Inc(FDepth);
  try
    FTarget.Ras := Buf;
    FTarget.OX := X0;
    FTarget.OY := Y0;
    ReleaseState(FGS);
    FGS.Clip := nil;
    FGS.SMask := nil;
    FGS.FillAlpha := 1;
    FGS.StrokeAlpha := 1;
    FGS.Blend := bmNormal;
    FGS.CTM := M;
    FBaseCTM := M;
    if (BB <> nil) and (BB.Kind = pkArray) and (BB.Count >= 4) then
      ClipRect(B[0], B[1], B[2], B[3], FGS.CTM);
    try
      Sd := FFile.DecodeStream(XObj);
      if Sd.ImageFilter = '' then Run(Sd.Data, R);
    except
      on E: EImgFormat do Warn('transparency group skipped: ' + E.Message);
    end;
  finally
    Dec(FDepth);
    while FSP > SaveSP do
    begin
      Dec(FSP);
      ReleaseState(FGS);
      FGS := FStack[FSP];
    end;
    FPath.Free;
    FPath := SavedPath;
    ReleaseState(FGS);
    FGS := SavedGS;
    FBaseCTM := SavedBase;
    FTarget := SavedTarget;
  end;
  (* composite the group *)
  try
    AI := Round(Alpha * 255);
    if (AI <= 0) or (FHiddenDepth > 0) then Exit;
    for Y := Y0 to Y1 - 1 do
    begin
      P := FTarget.Ras.PixelPtr(X0 - FTarget.OX, Y - FTarget.OY);
      Q := Buf.PixelPtr(0, Y - Y0);
      for X := X0 to X1 - 1 do
      begin
        C := AI;
        if OuterClip <> nil then C := (C * OuterClip.At(X, Y) + 127) div 255;
        if (C > 0) and (Mask <> nil) then C := (C * Mask.At(X, Y) + 127) div 255;
        if C > 0 then
        begin
          if Isolated then
            BlendPixel(P^, Q^, BM, C)
          else
          begin
            (* non-isolated: fade from the backdrop to the result
               (premultiplied) *)
            DA := P^.A;
            SA := Q^.A;
            OA := DA + ((SA - DA) * C) div 255;
            if OA <= 0 then
              P^ := clTransparentPx
            else
            begin
              P^.R := Clamp255((P^.R * DA * (255 - C) + Q^.R * SA * C) div (255 * OA));
              P^.G := Clamp255((P^.G * DA * (255 - C) + Q^.G * SA * C) div (255 * OA));
              P^.B := Clamp255((P^.B * DA * (255 - C) + Q^.B * SA * C) div (255 * OA));
              P^.A := OA;
            end;
          end;
        end;
        Inc(P);
        Inc(Q);
      end;
    end;
  finally
    Buf.Free;
  end;
end;

function TPdfRenderer.BuildSoftMask(SM: TPdfObj; R: TPdfObj): TPdfSMask;
var
  G, Grp, BC, CSObj, TRObj: TPdfObj;
  IsLum: Boolean;
  Buf: TRaster;
  BCPix: TPixel;
  CS: TColorSpace;
  V: array[0..31] of Double;
  I, N, X, Y, L: Integer;
  Fn: TPdfFunction;
  Lut: array[0..255] of Byte;
  Inp, Outp: TPdfFnValues;
  M: TAffine;
  P: PPixel;
  SavedTarget: TPdfTarget;
  SavedGS: TPdfGState;
  SavedBase: TAffine;
  SavedPath: TCurvePath;
  SaveSP, SaveHidden: Integer;
  BB: TPdfObj;
  B: array[0..3] of Double;
  Sd: TPdfStreamData;
  R2: TPdfObj;
begin
  Result := nil;
  G := FFile.DictGet(SM, 'G');
  if (G = nil) or (G.Kind <> pkStream) or (FDepth >= MaxDepth) then Exit;
  IsLum := FFile.DictName(SM, 'S') <> 'Alpha';
  BCPix := clBlackPx;
  if IsLum then
  begin
    BC := FFile.DictGet(SM, 'BC');
    Grp := FFile.DictGet(G, 'Group');
    CSObj := FFile.DictGet(Grp, 'CS');
    if (BC <> nil) and (BC.Kind = pkArray) and (CSObj <> nil) and
      ResolveColorSpace(FFile, CSObj, FFile.DictGet(G, 'Resources'), 0, CS) then
    begin
      N := Min(32, BC.Count);
      for I := 0 to 31 do V[I] := 0;
      for I := 0 to N - 1 do V[I] := FFile.Resolve(BC.Item(I)).AsNum;
      BCPix := ColorSpaceToPixel(CS, V);
    end;
    Buf := TRaster.Create(FW, FH, BCPix);
  end
  else
    Buf := TRaster.Create(FW, FH, clTransparentPx);
  ArrToAff(FFile, FFile.DictGet(G, 'Matrix'), M);
  M := AffMul(M, FGS.CTM);
  SavedTarget := FTarget;
  SavedGS := FGS;
  RetainState(SavedGS);
  SavedBase := FBaseCTM;
  SavedPath := FPath;
  SaveSP := FSP;
  SaveHidden := FHiddenDepth;
  FHiddenDepth := 0;
  FPath := TCurvePath.Create;
  Inc(FDepth);
  try
    FTarget.Ras := Buf;
    FTarget.OX := 0;
    FTarget.OY := 0;
    ReleaseState(FGS);
    FGS.Clip := nil;
    FGS.SMask := nil;
    FGS.FillAlpha := 1;
    FGS.StrokeAlpha := 1;
    FGS.Blend := bmNormal;
    FGS.CTM := M;
    FBaseCTM := M;
    BB := FFile.DictGet(G, 'BBox');
    if (BB <> nil) and (BB.Kind = pkArray) and (BB.Count >= 4) then
    begin
      for I := 0 to 3 do B[I] := FFile.Resolve(BB.Item(I)).AsNum;
      ClipRect(B[0], B[1], B[2], B[3], FGS.CTM);
    end;
    R2 := FFile.DictGet(G, 'Resources');
    if R2 = nil then R2 := R;
    try
      Sd := FFile.DecodeStream(G);
      if Sd.ImageFilter = '' then Run(Sd.Data, R2);
    except
      on E: EImgFormat do Warn('soft mask skipped: ' + E.Message);
    end;
  finally
    Dec(FDepth);
    while FSP > SaveSP do
    begin
      Dec(FSP);
      ReleaseState(FGS);
      FGS := FStack[FSP];
    end;
    FPath.Free;
    FPath := SavedPath;
    ReleaseState(FGS);
    FGS := SavedGS;
    FBaseCTM := SavedBase;
    FTarget := SavedTarget;
    FHiddenDepth := SaveHidden;
  end;
  (* the transfer function *)
  for I := 0 to 255 do Lut[I] := I;
  TRObj := FFile.DictGet(SM, 'TR');
  if (TRObj <> nil) and not TRObj.IsName('Identity') then
  begin
    Fn := PdfLoadFunction(FFile, TRObj);
    if Fn <> nil then
      try
        for I := 0 to 255 do
        begin
          Inp[0] := I / 255;
          Fn.Eval(Inp, Outp);
          Lut[I] := ClampF255(Outp[0] * 255);
        end;
      finally
        Fn.Free;
      end;
  end;
  Result := TPdfSMask.Create;
  FAllMasks.Add(Result);
  Result.Refs := 1;
  Result.W := FW;
  Result.H := FH;
  SetLength(Result.Data, FW * FH);
  try
    for Y := 0 to FH - 1 do
    begin
      P := Buf.PixelPtr(0, Y);
      for X := 0 to FW - 1 do
      begin
        if IsLum then
        begin
          (* the group over its backdrop, then its luminosity *)
          L := (P^.R * 30 + P^.G * 59 + P^.B * 11 + 50) div 100;
          if P^.A < 255 then
            L := (L * P^.A + Luminance(BCPix) * (255 - P^.A)) div 255;
        end
        else
          L := P^.A;
        Result.Data[Y * FW + X] := Lut[EnsureRange(L, 0, 255)];
        Inc(P);
      end;
    end;
  finally
    Buf.Free;
  end;
end;

function BlendFromName(const N: string; out BM: TBlendMode): Boolean;
begin
  Result := True;
  if (N = 'Normal') or (N = 'Compatible') then BM := bmNormal
  else if N = 'Multiply' then BM := bmMultiply
  else if N = 'Screen' then BM := bmScreen
  else if N = 'Overlay' then BM := bmOverlay
  else if N = 'Darken' then BM := bmDarken
  else if N = 'Lighten' then BM := bmLighten
  else if N = 'ColorDodge' then BM := bmColorDodge
  else if N = 'ColorBurn' then BM := bmColorBurn
  else if N = 'HardLight' then BM := bmHardLight
  else if N = 'SoftLight' then BM := bmSoftLight
  else if N = 'Difference' then BM := bmDifference
  else if N = 'Exclusion' then BM := bmExclusion
  else if N = 'Hue' then BM := bmHue
  else if N = 'Saturation' then BM := bmSaturation
  else if N = 'Color' then BM := bmColor
  else if N = 'Luminosity' then BM := bmLuminosity
  else Result := False;
end;

procedure TPdfRenderer.ApplyExtGState(GSObj, R: TPdfObj);
var
  O, A: TPdfObj;
  I: Integer;
  BM: TBlendMode;
  NewMask: TPdfSMask;
begin
  GSObj := FFile.Resolve(GSObj);
  if (GSObj = nil) or (GSObj.Kind <> pkDict) then Exit;
  O := FFile.DictGet(GSObj, 'LW');
  if (O <> nil) and (O.Kind = pkNumber) then FGS.LineWidth := O.Num;
  O := FFile.DictGet(GSObj, 'LC');
  if (O <> nil) and (O.Kind = pkNumber) then FGS.Cap := TLineCap(EnsureRange(O.AsInt, 0, 2));
  O := FFile.DictGet(GSObj, 'LJ');
  if (O <> nil) and (O.Kind = pkNumber) then FGS.Join := TLineJoin(EnsureRange(O.AsInt, 0, 2));
  O := FFile.DictGet(GSObj, 'ML');
  if (O <> nil) and (O.Kind = pkNumber) then FGS.Miter := O.Num;
  O := FFile.DictGet(GSObj, 'D');
  if (O <> nil) and (O.Kind = pkArray) and (O.Count >= 2) then
  begin
    A := FFile.Resolve(O.Item(0));
    SetLength(FGS.Dash, 0);
    if (A <> nil) and (A.Kind = pkArray) then
    begin
      SetLength(FGS.Dash, A.Count);
      for I := 0 to A.Count - 1 do FGS.Dash[I] := FFile.Resolve(A.Item(I)).AsNum;
    end;
    FGS.DashPhase := FFile.Resolve(O.Item(1)).AsNum;
  end;
  O := FFile.DictGet(GSObj, 'Font');
  if (O <> nil) and (O.Kind = pkArray) and (O.Count >= 2) then
  begin
    FGS.Font := GetFont(O.Item(0));
    FGS.FontSize := FFile.Resolve(O.Item(1)).AsNum;
  end;
  O := FFile.DictGet(GSObj, 'CA');
  if (O <> nil) and (O.Kind = pkNumber) then FGS.StrokeAlpha := EnsureRange(O.Num, 0, 1);
  O := FFile.DictGet(GSObj, 'ca');
  if (O <> nil) and (O.Kind = pkNumber) then FGS.FillAlpha := EnsureRange(O.Num, 0, 1);
  O := FFile.DictGet(GSObj, 'BM');
  if O <> nil then
  begin
    if O.Kind = pkName then
    begin
      if BlendFromName(O.Str, BM) then FGS.Blend := BM;
    end
    else if O.Kind = pkArray then
      for I := 0 to O.Count - 1 do
        if (FFile.Resolve(O.Item(I)) <> nil) and (FFile.Resolve(O.Item(I)).Kind = pkName) and
          BlendFromName(FFile.Resolve(O.Item(I)).Str, BM) then
        begin
          FGS.Blend := BM;
          Break;
        end;
  end;
  O := FFile.DictGet(GSObj, 'SMask');
  if O <> nil then
  begin
    if O.Kind = pkName then
    begin
      if FGS.SMask <> nil then
      begin
        Dec(FGS.SMask.Refs);
        if FGS.SMask.Refs <= 0 then FGS.SMask.Data := nil;
      end;
      FGS.SMask := nil;
    end
    else if O.Kind = pkDict then
    begin
      NewMask := BuildSoftMask(O, R);
      if NewMask <> nil then
      begin
        if FGS.SMask <> nil then
        begin
          Dec(FGS.SMask.Refs);
          if FGS.SMask.Refs <= 0 then FGS.SMask.Data := nil;
        end;
        FGS.SMask := NewMask;
      end;
    end;
  end;
end;

(* ---- text ---- *)

function TPdfRenderer.GetFont(FontObj: TPdfObj): TPdfFont;
var
  I: Integer;
  D: TPdfObj;
begin
  Result := nil;
  D := FFile.Resolve(FontObj);
  if (D = nil) or (D.Kind <> pkDict) then Exit;
  for I := 0 to FFonts.Count div 2 - 1 do
    if FFonts[2 * I] = Pointer(D) then
    begin
      Result := TPdfFont(FFonts[2 * I + 1]);
      Exit;
    end;
  try
    Result := TPdfFont.Create(FFile, D);
  except
    on E: EImgFormat do
    begin
      Warn('font skipped: ' + E.Message);
      Result := nil;
    end;
  end;
  if Result = nil then Exit;
  if Result.LastError <> '' then Warn('font ' + Result.BaseFont + ': ' + Result.LastError);
  FFonts.Add(D);
  FFonts.Add(Result);
  FFontObjs.Add(Result);
end;

procedure TPdfRenderer.AddRun(const T: UnicodeString; const StartTRM: TAffine; AdvanceText: Double);
var
  Run: TPdfTextRun;
  DX, DY, VX, VY, Len: Double;
begin
  if (T = '') or (FHiddenDepth > 0) or (FGS.Font = nil) then Exit;
  Run.Text := T;
  Run.Family := FGS.Font.FamilyName;
  Run.Bold := FGS.Font.IsBold;
  Run.Italic := FGS.Font.IsItalic;
  (* baseline direction and the em's vertical size on the device *)
  DX := StartTRM.A;
  DY := StartTRM.B;
  VX := StartTRM.C;
  VY := StartTRM.D;
  Len := Sqrt(DX * DX + DY * DY);
  Run.SizePx := Sqrt(VX * VX + VY * VY);
  if Run.SizePx < 1E-6 then Exit;
  Run.X := StartTRM.E;
  Run.Y := StartTRM.F;
  Run.Angle := RadToDeg(ArcTan2(-DY, DX));
  Run.HScale := Len / Run.SizePx;
  Run.Width := AdvanceText * Len;
  if FGS.Render = 1 then Run.Color := FGS.Stroke.Pixel else Run.Color := FGS.Fill.Pixel;
  Run.Color.A := 255;
  Run.Invisible := (FGS.Render = 3) or (FGS.Render = 7);
  if FNRuns >= Length(FRuns) then SetLength(FRuns, FNRuns * 2 + 64);
  FRuns[FNRuns] := Run;
  Inc(FNRuns);
end;

procedure TPdfRenderer.Type3Glyph(Font: TPdfFont; Code: Cardinal; const TRM: TAffine; R: TPdfObj);
var
  Proc, R2: TPdfObj;
  Sd: TPdfStreamData;
  SavedTm, SavedTlm: TAffine;
  SavedPath: TCurvePath;
  SavedUncol, SavedSP: Integer;
  SavedTextClip: TPolyPath;
  SavedClipUsed: Boolean;
begin
  if FDepth >= MaxDepth then Exit;
  Proc := Font.CodeProc(Code);
  if (Proc = nil) or (Proc.Kind <> pkStream) then Exit;
  R2 := Font.Resources;
  if R2 = nil then R2 := R;
  SavedTm := FTm;
  SavedTlm := FTlm;
  SavedPath := FPath;
  SavedUncol := FType3Uncolored;
  SavedTextClip := FTextClip;
  SavedClipUsed := FTextClipUsed;
  FTextClip := nil;
  FTextClipUsed := False;
  FPath := TCurvePath.Create;
  if FSP >= Length(FStack) then SetLength(FStack, FSP * 2 + 16);
  FStack[FSP] := FGS;
  RetainState(FStack[FSP]);
  Inc(FSP);
  SavedSP := FSP;
  Inc(FDepth);
  try
    FGS.CTM := AffMul(Font.GlyphMatrix, TRM);
    try
      Sd := FFile.DecodeStream(Proc);
      if Sd.ImageFilter = '' then Run(Sd.Data, R2);
    except
      on E: EImgFormat do Warn('Type 3 glyph skipped: ' + E.Message);
    end;
  finally
    Dec(FDepth);
    while FSP >= SavedSP do
    begin
      Dec(FSP);
      ReleaseState(FGS);
      FGS := FStack[FSP];
    end;
    FPath.Free;
    FPath := SavedPath;
    FTextClip.Free;
    FTextClip := SavedTextClip;
    FTextClipUsed := SavedClipUsed;
    FTm := SavedTm;
    FTlm := SavedTlm;
    FType3Uncolored := SavedUncol;
  end;
end;

procedure TPdfRenderer.ShowText(const S: TBytes; R: TPdfObj);
var
  Font: TPdfFont;
  P, N, Mode: Integer;
  Code: Cardinal;
  TP, TRM, GM, TB, StartTRM: TAffine;
  W0, W1Y, VX, VY, TX, TY, PPEm, Adv, BoxW: Double;
  GPath: TCurvePath;
  FillPP, StrokePP, Tmp: TPolyPath;
  Txt: UnicodeString;
  DoFill, DoStroke, DoClip, IsT3, Vert: Boolean;
  First: Boolean;
begin
  Font := FGS.Font;
  if Font = nil then
  begin
    Warn('text without a font');
    Exit;
  end;
  Mode := FGS.Render;
  DoFill := (Mode in [0, 2, 4, 6]) and not FOpts.HideText;
  DoStroke := (Mode in [1, 2, 5, 6]) and not FOpts.HideText;
  DoClip := Mode >= 4;
  if DoClip then FTextClipUsed := True;
  IsT3 := Font.Kind = pfType3;
  Vert := Font.Vertical;
  TP := Affine(FGS.FontSize * FGS.HScale, 0, 0, FGS.FontSize, 0, FGS.Rise);
  GPath := TCurvePath.Create;
  FillPP := TPolyPath.Create;
  StrokePP := nil;
  if DoStroke then StrokePP := TPolyPath.Create;
  Txt := '';
  Adv := 0;
  First := True;
  StartTRM := AffIdentity;
  try
    P := 0;
    while P < Length(S) do
    begin
      Font.NextCode(S, P, Code, N);
      if N <= 0 then Break;
      TRM := AffMul(TP, AffMul(FTm, FGS.CTM));
      if Vert then
      begin
        Font.CodeVertical(Code, N, W1Y, VX, VY);
        (* the glyph origin is the position vector away from the pen *)
        TRM := AffMul(Affine(1, 0, 0, 1, -VX, -VY), TRM);
      end;
      if First then
      begin
        StartTRM := AffMul(TP, AffMul(FTm, FGS.CTM));
        First := False;
      end;
      if FOpts.CollectText then Txt := Txt + Font.CodeText(Code, N);
      if (Mode <> 3) and (FHiddenDepth = 0) then
      begin
        if IsT3 then
        begin
          if (Mode <> 7) and not FOpts.HideText then Type3Glyph(Font, Code, TRM, R);
        end
        else
        begin
          GPath.Clear;
          (* upright text: the baseline on a pixel boundary, as Poppler
             and Windows place glyphs (crisper, steadier lines) *)
          if (Abs(TRM.B) < 1E-9) and (Abs(TRM.C) < 1E-9) and not Vert then
            TB := Affine(TRM.A, 0, 0, TRM.D, TRM.E, Round(TRM.F))
          else
            TB := TRM;
          GM := AffMul(Font.GlyphMatrix, TB);
          PPEm := Sqrt(Abs(TRM.A * TRM.D - TRM.B * TRM.C));
          (* no font at all to draw with (none embedded, none installed):
             a hollow box per character, so the text is never lost *)
          if (Font.Source = gsNone) and (DoFill or DoClip) and (Trim(Font.CodeText(Code, N)) <> '') then
          begin
            BoxW := Font.CodeWidth(Code, N);
            if BoxW <= 0.05 then BoxW := 0.5;
            GPath.MoveTo(0.08 * BoxW, 0); GPath.LineTo(0.92 * BoxW, 0); GPath.LineTo(0.92 * BoxW, 0.68);
            GPath.LineTo(0.08 * BoxW, 0.68); GPath.Close;
            GPath.MoveTo(0.08 * BoxW + 0.06, 0.06); GPath.LineTo(0.08 * BoxW + 0.06, 0.62);
            GPath.LineTo(0.92 * BoxW - 0.06, 0.62); GPath.LineTo(0.92 * BoxW - 0.06, 0.06); GPath.Close;
            Tmp := GPath.Flatten(TB, 0.15);
            try
              FillPP.Append(Tmp);
            finally
              Tmp.Free;
            end;
            GPath.Clear;
          end
          else if Font.CodePath(Code, N, PPEm, GPath) then
          begin
            if DoFill or DoClip then
            begin
              Tmp := GPath.Flatten(GM, 0.15);
              try
                FillPP.Append(Tmp);
              finally
                Tmp.Free;
              end;
            end;
            if DoStroke then
            begin
              (* the outline in user space, stroked with the CTM *)
              Tmp := StrokeToDevice(GPath, AffMul(Font.GlyphMatrix,
                AffMul(TP, AffMul(IfAff(Vert, Affine(1, 0, 0, 1, -VX, -VY)), FTm))));
              try
                StrokePP.Append(Tmp);
              finally
                Tmp.Free;
              end;
            end;
          end;
        end;
      end;
      (* advance *)
      if Vert then
      begin
        TX := 0;
        TY := W1Y * FGS.FontSize + FGS.CharSpace;
        if (N = 1) and (Code = 32) then TY := TY + FGS.WordSpace;
        Adv := Adv + Abs(TY) / Max(1E-9, FGS.FontSize);
      end
      else
      begin
        W0 := Font.CodeWidth(Code, N);
        TX := (W0 * FGS.FontSize + FGS.CharSpace) * FGS.HScale;
        if (N = 1) and (Code = 32) then TX := TX + FGS.WordSpace * FGS.HScale;
        TY := 0;
        Adv := Adv + TX / Max(1E-9, FGS.FontSize * FGS.HScale) * FGS.HScale;
      end;
      FTm := AffMul(Affine(1, 0, 0, 1, TX, TY), FTm);
      if TimeUp then Break;
    end;
    if FillPP.NPts > 0 then
    begin
      if DoFill then FillPoly(FillPP, False, FGS.Fill, FGS.FillAlpha);
      if DoClip then
      begin
        if FTextClip = nil then FTextClip := TPolyPath.Create;
        FTextClip.Append(FillPP);
      end;
    end;
    if (StrokePP <> nil) and (StrokePP.NPts > 0) then
      FillPoly(StrokePP, False, FGS.Stroke, FGS.StrokeAlpha);
    if FOpts.CollectText and not First then
      AddRun(Txt, StartTRM, Adv);
  finally
    GPath.Free;
    FillPP.Free;
    StrokePP.Free;
  end;
end;

procedure TPdfRenderer.ShowArray(Arr: TPdfObj; R: TPdfObj);
var
  I: Integer;
  O: TPdfObj;
  D: Double;
  SavedCollect: Boolean;
  Txt: UnicodeString;
  First: Integer;
  StartTRM: TAffine;
  StartX, StartY, EndX, EndY, Len, Adv: Double;
  TP: TAffine;
begin
  if (Arr = nil) or (Arr.Kind <> pkArray) then Exit;
  (* one text run for the whole array: show the pieces without collecting,
     then add the text once *)
  SavedCollect := FOpts.CollectText;
  First := FNRuns;
  TP := Affine(FGS.FontSize * FGS.HScale, 0, 0, FGS.FontSize, 0, FGS.Rise);
  StartTRM := AffMul(TP, AffMul(FTm, FGS.CTM));
  AffApply(AffMul(FTm, FGS.CTM), 0, 0, StartX, StartY);
  Txt := '';
  for I := 0 to Arr.Count - 1 do
  begin
    O := FFile.Resolve(Arr.Item(I));
    if O = nil then Continue;
    if O.Kind = pkString then
      ShowText(O.Bytes, R)
    else if O.Kind = pkNumber then
    begin
      D := -O.Num / 1000 * FGS.FontSize;
      if (FGS.Font <> nil) and FGS.Font.Vertical then
        FTm := AffMul(Affine(1, 0, 0, 1, 0, D), FTm)
      else
      begin
        FTm := AffMul(Affine(1, 0, 0, 1, D * FGS.HScale, 0), FTm);
        (* a wide gap is a space in the collected text *)
        if SavedCollect and (-O.Num > 180) and (FNRuns > First) then
          FRuns[FNRuns - 1].Text := FRuns[FNRuns - 1].Text + ' ';
      end;
    end;
  end;
  if SavedCollect and (FNRuns > First + 1) then
  begin
    (* the pieces become one run *)
    for I := First to FNRuns - 1 do Txt := Txt + FRuns[I].Text;
    AffApply(AffMul(FTm, FGS.CTM), 0, 0, EndX, EndY);
    Len := Sqrt(Sqr(StartTRM.A) + Sqr(StartTRM.B));
    Adv := Sqrt(Sqr(EndX - StartX) + Sqr(EndY - StartY));
    FRuns[First].Text := Txt;
    if Len > 0 then FRuns[First].Width := Adv;
    FNRuns := First + 1;
  end;
end;

(* ---- the content stream interpreter ---- *)

const
  MaxOperands = 64;

type
  TOperandArray = array[0..MaxOperands - 1] of TOperand;

function DictAlt(F: TPdfFile; D: TPdfObj; const K1, K2: string): TPdfObj;
begin
  Result := F.DictGet(D, K1);
  if Result = nil then Result := F.DictGet(D, K2);
end;

procedure TPdfRenderer.Run(const Data: TBytes; R: TPdfObj);
var
  L: TPdfLexer;
  Ops: TOperandArray;
  N, I, BaseSP, P, EndP, W, H, Bpc, NC: Integer;
  Op, Nm: string;
  O, Inl, V: TPdfObj;
  X1, Y1, X2, Y2, X3, Y3: Double;
  CS: TColorSpace;
  IsMask: Boolean;
  function Num(K: Integer): Double;
  begin
    (* operand K of N (0-based from the first) *)
    if (K >= 0) and (K < N) and Ops[K].IsNum then Num := Ops[K].Num else Num := 0;
  end;
  function LastName: string;
  begin
    if (N > 0) and (Ops[N - 1].Obj <> nil) and (Ops[N - 1].Obj.Kind = pkName) then
      LastName := Ops[N - 1].Obj.Str
    else
      LastName := '';
  end;
  procedure ClearOps;
  var
    J: Integer;
  begin
    for J := 0 to N - 1 do
    begin
      Ops[J].Obj.Free;
      Ops[J].Obj := nil;
    end;
    N := 0;
  end;
  procedure EndPath;
  var
    Q: TPolyPath;
  begin
    if FPendingClip <> 0 then
    begin
      Q := FPath.Flatten(FGS.CTM, 0.2);
      try
        ClipWithPoly(Q, FPendingClip = 2);
      finally
        Q.Free;
      end;
      FPendingClip := 0;
    end;
    FPath.Clear;
  end;
  procedure PushState;
  begin
    if FSP >= Length(FStack) then SetLength(FStack, FSP * 2 + 16);
    if FSP >= 4096 then Exit;
    FStack[FSP] := FGS;
    RetainState(FStack[FSP]);
    Inc(FSP);
  end;
  procedure PopState;
  begin
    if FSP <= BaseSP then Exit;
    Dec(FSP);
    ReleaseState(FGS);
    FGS := FStack[FSP];
  end;
begin
  BaseSP := FSP;
  N := 0;
  LexInit(L, Data, 0, Length(Data));
  LexNext(L);
  try
    while L.Tok <> ptEOF do
    begin
      if TimeUp then Break;
      if L.Tok = ptNumber then
      begin
        if N < MaxOperands then
        begin
          Ops[N].IsNum := True;
          Ops[N].Num := L.TokNum;
          Ops[N].Obj := nil;
          Inc(N);
        end;
        LexNext(L);
        Continue;
      end;
      if L.Tok <> ptKeyword then
      begin
        try
          O := ParseObj(L, 1);
        except
          on E: EImgFormat do
          begin
            LexNext(L);
            Continue;
          end;
        end;
        if (O <> nil) and (O.Kind = pkKeyword) then
        begin
          O.Free;
          Continue;
        end;
        if N < MaxOperands then
        begin
          Ops[N].IsNum := False;
          Ops[N].Num := 0;
          Ops[N].Obj := O;
          Inc(N);
        end
        else
          O.Free;
        Continue;
      end;
      Op := L.TokStr;
      LexNext(L);
      try
        if Length(Op) = 0 then
        else
        case Op[1] of
          'q': if Op = 'q' then PushState;
          'Q': if Op = 'Q' then PopState;
          'c':
            if Op = 'cm' then
            begin
              if N >= 6 then
                FGS.CTM := AffMul(Affine(Num(N - 6), Num(N - 5), Num(N - 4), Num(N - 3), Num(N - 2), Num(N - 1)), FGS.CTM);
            end
            else if Op = 'c' then
            begin
              if N >= 6 then
                FPath.CubicTo(Num(N - 6), Num(N - 5), Num(N - 4), Num(N - 3), Num(N - 2), Num(N - 1));
            end
            else if Op = 'cs' then
            begin
              if N >= 1 then SetColorSpace(FGS.Fill, Ops[N - 1].Obj, R);
            end;
          'm':
            if (Op = 'm') and (N >= 2) then FPath.MoveTo(Num(N - 2), Num(N - 1));
          'l':
            if (Op = 'l') and (N >= 2) then FPath.LineTo(Num(N - 2), Num(N - 1));
          'v':
            if (Op = 'v') and (N >= 4) then
            begin
              X1 := FPath.CurX;
              Y1 := FPath.CurY;
              FPath.CubicTo(X1, Y1, Num(N - 4), Num(N - 3), Num(N - 2), Num(N - 1));
            end;
          'y':
            if (Op = 'y') and (N >= 4) then
            begin
              X3 := Num(N - 2);
              Y3 := Num(N - 1);
              FPath.CubicTo(Num(N - 4), Num(N - 3), X3, Y3, X3, Y3);
            end;
          'h':
            if Op = 'h' then FPath.Close;
          'r':
            if (Op = 're') and (N >= 4) then
            begin
              X1 := Num(N - 4); Y1 := Num(N - 3); X2 := Num(N - 2); Y2 := Num(N - 1);
              FPath.MoveTo(X1, Y1);
              FPath.LineTo(X1 + X2, Y1);
              FPath.LineTo(X1 + X2, Y1 + Y2);
              FPath.LineTo(X1, Y1 + Y2);
              FPath.Close;
            end
            else if (Op = 'rg') and (FType3Uncolored = 0) then SetDeviceColor(FGS.Fill, ckRGB, Ops, N)
            else if Op = 'ri' then ;
          'R':
            if (Op = 'RG') and (FType3Uncolored = 0) then SetDeviceColor(FGS.Stroke, ckRGB, Ops, N);
          'f', 'F':
            if (Op = 'f') or (Op = 'F') then
            begin
              FillPath(False);
              EndPath;
            end
            else if Op = 'f*' then
            begin
              FillPath(True);
              EndPath;
            end;
          'S':
            if Op = 'S' then
            begin
              StrokePath;
              EndPath;
            end
            else if Op = 'SC' then
            begin
              if FType3Uncolored = 0 then SetColorOps(FGS.Stroke, Ops, N, R);
            end
            else if Op = 'SCN' then
            begin
              if FType3Uncolored = 0 then SetColorOps(FGS.Stroke, Ops, N, R);
            end;
          's':
            if Op = 's' then
            begin
              FPath.Close;
              StrokePath;
              EndPath;
            end
            else if (Op = 'sc') or (Op = 'scn') then
            begin
              if FType3Uncolored = 0 then SetColorOps(FGS.Fill, Ops, N, R);
            end
            else if Op = 'sh' then
            begin
              if (FHiddenDepth = 0) and (LastName <> '') then DoShading(Res(R, 'Shading', LastName), R);
            end;
          'B':
            if (Op = 'B') or (Op = 'B*') then
            begin
              FillPath(Op = 'B*');
              StrokePath;
              EndPath;
            end
            else if Op = 'BT' then
            begin
              FTm := AffIdentity;
              FTlm := AffIdentity;
              FTextClipUsed := False;
              FTextClip.Free;
              FTextClip := nil;
            end
            else if Op = 'BMC' then
            begin
              SetLength(FMCHidden, FMCDepth + 1);
              FMCHidden[FMCDepth] := 0;
              Inc(FMCDepth);
            end
            else if Op = 'BDC' then
            begin
              SetLength(FMCHidden, FMCDepth + 1);
              FMCHidden[FMCDepth] := 0;
              if (N >= 2) and (Ops[N - 2].Obj <> nil) and Ops[N - 2].Obj.IsName('OC') then
              begin
                O := Ops[N - 1].Obj;
                if (O <> nil) and (O.Kind = pkName) then O := Res(R, 'Properties', O.Str);
                if OCHidden(O) then
                begin
                  FMCHidden[FMCDepth] := 1;
                  Inc(FHiddenDepth);
                end;
              end;
              Inc(FMCDepth);
            end
            else if Op = 'BI' then
            begin
              (* inline image: key / value pairs up to ID *)
              Inl := TPdfObj.Create(pkStream);
              try
                while (L.Tok <> ptEOF) and not ((L.Tok = ptKeyword) and (L.TokStr = 'ID')) do
                begin
                  if L.Tok = ptName then
                  begin
                    Nm := L.TokStr;
                    LexNext(L);
                    V := ParseObj(L, 1);
                    Inl.DictAdd(Nm, V);
                  end
                  else
                    LexNext(L);
                end;
                if L.Tok = ptEOF then Break;
                P := L.Pos;
                if (P < Length(Data)) and IsPdfWhite(Data[P]) then Inc(P);
                EndP := -1;
                if DictAlt(FFile, Inl, 'Filter', 'F') = nil then
                begin
                  W := DictAlt(FFile, Inl, 'Width', 'W').AsInt;
                  H := DictAlt(FFile, Inl, 'Height', 'H').AsInt;
                  Bpc := DictAlt(FFile, Inl, 'BitsPerComponent', 'BPC').AsInt;
                  O := DictAlt(FFile, Inl, 'ImageMask', 'IM');
                  IsMask := (O <> nil) and (O.Kind = pkBool) and (O.Num <> 0);
                  if IsMask then
                  begin
                    Bpc := 1;
                    NC := 1;
                  end
                  else if ResolveColorSpace(FFile, DictAlt(FFile, Inl, 'ColorSpace', 'CS'), R, 0, CS) then
                    NC := CS.N
                  else
                    NC := 1;
                  if (W > 0) and (H > 0) and (Bpc > 0) and (Int64(W) * H * NC * Bpc < Int64(MaxInt)) then
                    EndP := P + ((W * NC * Bpc + 7) div 8) * H;
                  if EndP > Length(Data) then EndP := -1;
                end;
                if EndP < 0 then
                begin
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
                Inl.StreamLen := Length(Inl.OwnData);
                DoImage(Inl, R);
              finally
                Inl.Free;
              end;
              LexInit(L, Data, EndP, Length(Data));
              LexNext(L);
              while (L.Tok <> ptEOF) and not ((L.Tok = ptKeyword) and (L.TokStr = 'EI')) do
              begin
                LexNext(L);
                if L.Pos - EndP > 16 then Break;
              end;
              if (L.Tok = ptKeyword) and (L.TokStr = 'EI') then LexNext(L);
            end
            else if Op = 'BX' then ;
          'b':
            if (Op = 'b') or (Op = 'b*') then
            begin
              FPath.Close;
              FillPath(Op = 'b*');
              StrokePath;
              EndPath;
            end;
          'n':
            if Op = 'n' then EndPath;
          'W':
            if Op = 'W' then FPendingClip := 1
            else if Op = 'W*' then FPendingClip := 2;
          'w':
            if (Op = 'w') and (N >= 1) then FGS.LineWidth := Abs(Num(N - 1));
          'J':
            if (Op = 'J') and (N >= 1) then FGS.Cap := TLineCap(EnsureRange(Round(Num(N - 1)), 0, 2));
          'j':
            if (Op = 'j') and (N >= 1) then FGS.Join := TLineJoin(EnsureRange(Round(Num(N - 1)), 0, 2));
          'M':
            if (Op = 'M') and (N >= 1) then FGS.Miter := Num(N - 1)
            else if Op = 'MP' then ;
          'd':
            if (Op = 'd') and (N >= 2) then
            begin
              O := Ops[N - 2].Obj;
              SetLength(FGS.Dash, 0);
              if (O <> nil) and (O.Kind = pkArray) then
              begin
                X1 := 0;
                SetLength(FGS.Dash, O.Count);
                for I := 0 to O.Count - 1 do
                begin
                  FGS.Dash[I] := Abs(FFile.Resolve(O.Item(I)).AsNum);
                  X1 := X1 + FGS.Dash[I];
                end;
                if X1 <= 0 then SetLength(FGS.Dash, 0);
              end;
              FGS.DashPhase := Num(N - 1);
            end
            else if Op = 'd0' then
            else if Op = 'd1' then Inc(FType3Uncolored)
            else if Op = 'dx' then ;
          'g':
            if (Op = 'g') and (FType3Uncolored = 0) then SetDeviceColor(FGS.Fill, ckGray, Ops, N)
            else if Op = 'gs' then
            begin
              if LastName <> '' then ApplyExtGState(Res(R, 'ExtGState', LastName), R);
            end;
          'G':
            if (Op = 'G') and (FType3Uncolored = 0) then SetDeviceColor(FGS.Stroke, ckGray, Ops, N);
          'k':
            if (Op = 'k') and (FType3Uncolored = 0) then SetDeviceColor(FGS.Fill, ckCMYK, Ops, N);
          'K':
            if (Op = 'K') and (FType3Uncolored = 0) then SetDeviceColor(FGS.Stroke, ckCMYK, Ops, N);
          'C':
            if (Op = 'CS') and (N >= 1) then SetColorSpace(FGS.Stroke, Ops[N - 1].Obj, R);
          'D':
            if Op = 'Do' then
            begin
              if (FHiddenDepth = 0) and (LastName <> '') then DoXObject(Res(R, 'XObject', LastName), R);
            end
            else if Op = 'DP' then ;
          'E':
            if Op = 'ET' then
            begin
              if FTextClipUsed then
              begin
                if FTextClip = nil then FTextClip := TPolyPath.Create;
                ClipWithPoly(FTextClip, False);
              end;
              FTextClip.Free;
              FTextClip := nil;
              FTextClipUsed := False;
            end
            else if Op = 'EMC' then
            begin
              if FMCDepth > 0 then
              begin
                Dec(FMCDepth);
                if FMCHidden[FMCDepth] <> 0 then Dec(FHiddenDepth);
              end;
            end
            else if Op = 'EX' then ;
          'T':
            if Length(Op) = 2 then
              case Op[2] of
                'c': if N >= 1 then FGS.CharSpace := Num(N - 1);
                'w': if N >= 1 then FGS.WordSpace := Num(N - 1);
                'z': if N >= 1 then FGS.HScale := Num(N - 1) / 100;
                'L': if N >= 1 then FGS.Leading := Num(N - 1);
                'r': if N >= 1 then FGS.Render := EnsureRange(Round(Num(N - 1)), 0, 7);
                's': if N >= 1 then FGS.Rise := Num(N - 1);
                'f':
                  if N >= 2 then
                  begin
                    FGS.FontSize := Num(N - 1);
                    if (Ops[N - 2].Obj <> nil) and (Ops[N - 2].Obj.Kind = pkName) then
                      FGS.Font := GetFont(Res(R, 'Font', Ops[N - 2].Obj.Str));
                  end;
                'd', 'D':
                  if N >= 2 then
                  begin
                    if Op[2] = 'D' then FGS.Leading := -Num(N - 1);
                    FTlm := AffMul(Affine(1, 0, 0, 1, Num(N - 2), Num(N - 1)), FTlm);
                    FTm := FTlm;
                  end;
                'm':
                  if N >= 6 then
                  begin
                    FTlm := Affine(Num(N - 6), Num(N - 5), Num(N - 4), Num(N - 3), Num(N - 2), Num(N - 1));
                    FTm := FTlm;
                  end;
                '*':
                  begin
                    FTlm := AffMul(Affine(1, 0, 0, 1, 0, -FGS.Leading), FTlm);
                    FTm := FTlm;
                  end;
                'j':
                  if (N >= 1) and (Ops[N - 1].Obj <> nil) and (Ops[N - 1].Obj.Kind = pkString) then
                    ShowText(Ops[N - 1].Obj.Bytes, R);
                'J':
                  if N >= 1 then ShowArray(Ops[N - 1].Obj, R);
              end;
          '''', '"':
            begin
              if Op = '"' then
              begin
                if N >= 3 then
                begin
                  FGS.WordSpace := Num(N - 3);
                  FGS.CharSpace := Num(N - 2);
                end;
              end;
              FTlm := AffMul(Affine(1, 0, 0, 1, 0, -FGS.Leading), FTlm);
              FTm := FTlm;
              if (N >= 1) and (Ops[N - 1].Obj <> nil) and (Ops[N - 1].Obj.Kind = pkString) then
                ShowText(Ops[N - 1].Obj.Bytes, R);
            end;
          'i':
            if Op = 'i' then ;
        end;
      except
        on E: EImgFormat do Warn('operator ' + Op + ': ' + E.Message);
        on E: EMathError do Warn('operator ' + Op + ': ' + E.Message);
        on E: EConvertError do Warn('operator ' + Op + ': ' + E.Message);
      end;
      ClearOps;
    end;
  finally
    ClearOps;
    while FSP > BaseSP do PopState;
  end;
end;

(* ---- annotations ---- *)

procedure TPdfRenderer.DoAnnotations(Page: TPdfObj);
var
  Annots, A, AP, NApp, AS_, BB, RectO: TPdfObj;
  I, K, Flags: Integer;
  B, Rc: array[0..3] of Double;
  M, Fit: TAffine;
  X, Y, MinX, MinY, MaxX, MaxY, SX, SY: Double;
  Sub: string;
  procedure Ext(PX, PY: Double);
  var
    TX, TY: Double;
  begin
    AffApply(M, PX, PY, TX, TY);
    if TX < MinX then MinX := TX;
    if TX > MaxX then MaxX := TX;
    if TY < MinY then MinY := TY;
    if TY > MaxY then MaxY := TY;
  end;
begin
  Annots := FFile.DictGet(Page, 'Annots');
  if (Annots = nil) or (Annots.Kind <> pkArray) then Exit;
  for I := 0 to Annots.Count - 1 do
  begin
    if TimeUp then Exit;
    A := FFile.Resolve(Annots.Item(I));
    if (A = nil) or (A.Kind <> pkDict) then Continue;
    Flags := FFile.DictInt(A, 'F', 0);
    if (Flags and (2 or 32)) <> 0 then Continue;   (* Hidden, NoView *)
    Sub := FFile.DictName(A, 'Subtype');
    if Sub = 'Popup' then Continue;
    if (FFile.DictGet(A, 'OC') <> nil) and OCHidden(FFile.DictGet(A, 'OC')) then Continue;
    AP := FFile.DictGet(A, 'AP');
    NApp := FFile.DictGet(AP, 'N');
    if NApp = nil then Continue;
    if NApp.Kind = pkDict then
    begin
      AS_ := FFile.DictGet(A, 'AS');
      if (AS_ = nil) or (AS_.Kind <> pkName) then Continue;
      NApp := FFile.DictGet(NApp, AS_.Str);
    end;
    if (NApp = nil) or (NApp.Kind <> pkStream) then Continue;
    RectO := FFile.DictGet(A, 'Rect');
    BB := FFile.DictGet(NApp, 'BBox');
    if (RectO = nil) or (RectO.Kind <> pkArray) or (RectO.Count < 4) or (BB = nil) or
      (BB.Kind <> pkArray) or (BB.Count < 4) then Continue;
    for K := 0 to 3 do
    begin
      Rc[K] := FFile.Resolve(RectO.Item(K)).AsNum;
      B[K] := FFile.Resolve(BB.Item(K)).AsNum;
    end;
    if Rc[0] > Rc[2] then begin X := Rc[0]; Rc[0] := Rc[2]; Rc[2] := X; end;
    if Rc[1] > Rc[3] then begin Y := Rc[1]; Rc[1] := Rc[3]; Rc[3] := Y; end;
    ArrToAff(FFile, FFile.DictGet(NApp, 'Matrix'), M);
    MinX := 1E300; MinY := 1E300; MaxX := -1E300; MaxY := -1E300;
    Ext(B[0], B[1]); Ext(B[2], B[1]); Ext(B[0], B[3]); Ext(B[2], B[3]);
    if (MaxX - MinX < 1E-9) or (MaxY - MinY < 1E-9) then Continue;
    SX := (Rc[2] - Rc[0]) / (MaxX - MinX);
    SY := (Rc[3] - Rc[1]) / (MaxY - MinY);
    Fit := Affine(SX, 0, 0, SY, Rc[0] - MinX * SX, Rc[1] - MinY * SY);
    DoForm(NApp, FFile.DictGet(Page, 'Resources'), AffMul(M, Fit), True);
  end;
end;

(* ---- the page ---- *)

procedure TPdfRenderer.LoadOCConfig;
var
  OCP, D, Arr, All, O: TPdfObj;
  I: Integer;
  OnList: TList;
begin
  FOffOCGs.Clear;
  OCP := FFile.DictGet(FFile.Root, 'OCProperties');
  if OCP = nil then Exit;
  D := FFile.DictGet(OCP, 'D');
  if D = nil then Exit;
  OnList := TList.Create;
  try
    Arr := FFile.DictGet(D, 'ON');
    if (Arr <> nil) and (Arr.Kind = pkArray) then
      for I := 0 to Arr.Count - 1 do OnList.Add(FFile.Resolve(Arr.Item(I)));
    if FFile.DictName(D, 'BaseState') = 'OFF' then
    begin
      All := FFile.DictGet(OCP, 'OCGs');
      if (All <> nil) and (All.Kind = pkArray) then
        for I := 0 to All.Count - 1 do
        begin
          O := FFile.Resolve(All.Item(I));
          if (O <> nil) and (OnList.IndexOf(O) < 0) then FOffOCGs.Add(O);
        end;
    end;
    Arr := FFile.DictGet(D, 'OFF');
    if (Arr <> nil) and (Arr.Kind = pkArray) then
      for I := 0 to Arr.Count - 1 do
      begin
        O := FFile.Resolve(Arr.Item(I));
        if (O <> nil) and (FOffOCGs.IndexOf(O) < 0) then FOffOCGs.Add(O);
      end;
  finally
    OnList.Free;
  end;
end;

procedure FlattenOnto(R: TRaster; const Bg: TPixel);
var
  X, Y: Integer;
  P: PPixel;
  Q: TPixel;
begin
  for Y := 0 to R.Height - 1 do
  begin
    P := R.PixelPtr(0, Y);
    for X := 0 to R.Width - 1 do
    begin
      if P^.A < 255 then
      begin
        Q := Bg;
        BlendPixel(Q, P^, bmNormal, 255);
        P^ := Q;
      end;
      Inc(P);
    end;
  end;
end;

function TPdfRenderer.RenderPage(Index: Integer; const Opts: TPdfRenderOptions): TRaster;
var
  Page, R: TPdfObj;
  M: TPdfMatrix;
  W, H: Integer;
  UU, DPI: Double;
  Content: TBytes;
begin
  FOpts := Opts;
  FStart := Now;
  FTimedOut := False;
  FNRuns := 0;
  FRuns := nil;
  Page := FReader.PageDict(Index);
  R := FReader.PageResources(Index);
  UU := FFile.DictNum(Page, 'UserUnit', 1);
  if (UU <= 0) or (UU > 1000) then UU := 1;
  DPI := Opts.DPI;
  if DPI <= 0 then DPI := 150;
  M := FReader.PageMatrix(Index, DPI * UU, W, H);
  if Int64(W) * H > 400 * 1000 * 1000 then
    raise EImgFormat.Create('PDF: the page is too large at this resolution');
  (* drawn on a transparent page group, then over the paper (blend modes
     see no backdrop where nothing was painted) *)
  Result := TRaster.Create(W, H, clTransparentPx);
  try
    FW := W;
    FH := H;
    FTarget.Ras := Result;
    FTarget.OX := 0;
    FTarget.OY := 0;
    FillChar(FGS, SizeOf(FGS), 0);
    FGS.CTM := ToAff(M);
    FBaseCTM := FGS.CTM;
    FGS.LineWidth := 1;
    FGS.Miter := 10;
    FGS.Cap := lcButt;
    FGS.Join := ljMiter;
    FGS.FillAlpha := 1;
    FGS.StrokeAlpha := 1;
    FGS.Blend := bmNormal;
    FGS.HScale := 1;
    FGS.Fill.CS.Kind := ckGray;
    FGS.Fill.CS.N := 1;
    FGS.Fill.NComps := 1;
    FGS.Fill.Pixel := clBlackPx;
    FGS.Stroke := FGS.Fill;
    FSP := 0;
    FHiddenDepth := 0;
    FMCDepth := 0;
    FType3Uncolored := 0;
    FPath.Clear;
    FPendingClip := 0;
    LoadOCConfig;
    try
      Content := ContentsData(FFile, Page);
    except
      on E: EImgFormat do
      begin
        Warn('page contents unreadable: ' + E.Message);
        Content := nil;
      end;
    end;
    Run(Content, R);
    if Opts.Annotations and not FTimedOut then
    begin
      FHiddenDepth := 0;
      DoAnnotations(Page);
    end;
    ReleaseState(FGS);
    FillChar(FGS, SizeOf(FGS), 0);
    if Opts.Background.A > 0 then FlattenOnto(Result, Opts.Background);
  except
    Result.Free;
    raise;
  end;
end;

(* ---- public ---- *)

function PdfRenderPage(R: TPdfReader; Index: Integer; const Opts: TPdfRenderOptions;
  out Text: TPdfTextRunArray): TRaster;
var
  Rn: TPdfRenderer;
  WasCmyk: Boolean;
begin
  Text := nil;
  if (Index < 0) or (Index >= R.PageCount) then
    raise EImgFormat.Create('PDF: no such page');
  WasCmyk := PdfCmykInRender;
  PdfCmykInRender := True;
  Rn := TPdfRenderer.Create(R);
  try
    Result := Rn.RenderPage(Index, Opts);
    if Opts.CollectText then Text := Copy(Rn.Runs, 0, Rn.NRuns);
  finally
    Rn.Free;
    PdfCmykInRender := WasCmyk;
  end;
end;

function PdfRenderPage(R: TPdfReader; Index: Integer; DPI: Double): TRaster;
var
  O: TPdfRenderOptions;
  T: TPdfTextRunArray;
begin
  O := DefaultPdfRenderOptions;
  O.DPI := DPI;
  Result := PdfRenderPage(R, Index, O, T);
end;

function PdfBuiltinPageRenderer(const Data: TBytes; PageIndex: Integer; DPI: Double): TRaster;
var
  R: TPdfReader;
begin
  R := TPdfReader.Create(Data);
  try
    Result := PdfRenderPage(R, PageIndex, DPI);
  finally
    R.Free;
  end;
end;

function PdfMergeTextRuns(const Runs: TPdfTextRunArray): TPdfTextRunArray;
var
  I, N: Integer;
  Cur: TPdfTextRun;
  DX, DY, CA, SA, EX, EY, Along, Perp, Sz: Double;
  Txt: UnicodeString;
  function SameStyle(const A, B: TPdfTextRun): Boolean;
  begin
    SameStyle := (A.Family = B.Family) and (A.Bold = B.Bold) and (A.Italic = B.Italic) and
      (Abs(A.SizePx - B.SizePx) <= 0.02 * Max(A.SizePx, B.SizePx)) and
      (Abs(A.Angle - B.Angle) < 0.5) and (A.Color.R = B.Color.R) and (A.Color.G = B.Color.G) and
      (A.Color.B = B.Color.B) and (A.Invisible = B.Invisible) and (Abs(A.HScale - B.HScale) < 0.05);
  end;
begin
  Result := nil;
  N := 0;
  if Length(Runs) = 0 then Exit;
  SetLength(Result, Length(Runs));
  Cur := Runs[0];
  for I := 1 to High(Runs) do
  begin
    CA := Cos(DegToRad(Cur.Angle));
    SA := -Sin(DegToRad(Cur.Angle));
    EX := Cur.X + CA * Cur.Width;
    EY := Cur.Y + SA * Cur.Width;
    DX := Runs[I].X - EX;
    DY := Runs[I].Y - EY;
    Along := DX * CA + DY * SA;
    Perp := -DX * SA + DY * CA;
    Sz := Cur.SizePx;
    if SameStyle(Cur, Runs[I]) and (Abs(Perp) < 0.2 * Sz) and (Along > -0.5 * Sz) and (Along < 1.5 * Sz) then
    begin
      Txt := Runs[I].Text;
      if (Along > 0.15 * Sz) and (Length(Cur.Text) > 0) and (Cur.Text[Length(Cur.Text)] <> ' ') and
        (Length(Txt) > 0) and (Txt[1] <> ' ') then
        Cur.Text := Cur.Text + ' ';
      Cur.Text := Cur.Text + Txt;
      Cur.Width := (Runs[I].X + CA * Runs[I].Width - Cur.X) * CA + (Runs[I].Y + SA * Runs[I].Width - Cur.Y) * SA;
    end
    else
    begin
      Result[N] := Cur;
      Inc(N);
      Cur := Runs[I];
    end;
  end;
  Result[N] := Cur;
  Inc(N);
  SetLength(Result, N);
end;

(* DeviceCMYK -> sRGB: a quadratic fit to US Web Coated (SWOP), adapted
   from pdf.js (src/core/colorspace.js, DeviceCmykCS; Apache License 2.0,
   Copyright 2012 Mozilla Foundation) *)
procedure SwopCmyk(Src: PByte; Dst: PPixel; Count: Integer);
var
  C, M, Y, K, R, G, B: Double;
begin
  while Count > 0 do
  begin
    C := Src[0] / 255;
    M := Src[1] / 255;
    Y := Src[2] / 255;
    K := Src[3] / 255;
    R := 255 + C * (-4.387332384609988 * C + 54.48615194189176 * M + 18.82290502165302 * Y +
      212.25662451639585 * K - 285.2331026137004) + M * (1.7149763477362134 * M -
      5.6096736904047315 * Y - 17.873870861415444 * K - 5.497006427196366) +
      Y * (-2.5217340131683033 * Y - 21.248923337353073 * K + 17.5119270841813) +
      K * (-21.86122147463605 * K - 189.48180835922747);
    G := 255 + C * (8.841041422036149 * C + 60.118027045597366 * M + 6.871425592049007 * Y +
      31.159100130055922 * K - 79.2970844816548) + M * (-15.310361306967817 * M +
      17.575251261109482 * Y + 131.35250912493976 * K - 190.9453302588951) +
      Y * (4.444339102852739 * Y + 9.8632861493405 * K - 24.86741582555878) +
      K * (-20.737325471181034 * K - 187.80453709719578);
    B := 255 + C * (0.8842522430003296 * C + 8.078677503112928 * M + 30.89978309703729 * Y -
      0.23883238689178934 * K - 14.183576799673286) + M * (10.49593273432072 * M +
      63.02378494754052 * Y + 50.606957656360734 * K - 112.23884253719248) +
      Y * (0.03296041114873217 * Y + 115.60384449646641 * K - 193.58209356861505) +
      K * (-22.33816807309886 * K - 180.12613974708367);
    Dst^ := MakePixel(ClampF255(R), ClampF255(G), ClampF255(B));
    Inc(Src, 4);
    Inc(Dst);
    Dec(Count);
  end;
end;

initialization
  if not Assigned(PdfCmykConvert) then PdfCmykConvert := SwopCmyk;
end.
