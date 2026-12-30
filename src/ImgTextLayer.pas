unit ImgTextLayer;

(*
  FMXPaint - live text objects.

  A text object (TImgTextObject) is a layer whose pixels are drawn from a
  text model (TTxModel):
    - the text (UTF-16; paragraphs end with #13, as in Photoshop),
    - character runs: font family (and the PostScript name a PSD gave),
      bold, italic, size, colour, tracking (1/1000 em), leading (auto or
      a value), baseline shift, underline, strikethrough, caps, horizontal
      and vertical scale,
    - one paragraph setting per paragraph: alignment (left, right, centre,
      justified with the last line left / right / centred / justified),
      first-line / start / end indents, space before / after, auto-leading
      factor,
    - point text (one line per paragraph, from the origin) or paragraph
      text in a box (lines wrap at the box width),
    - an affine transform from text space to the document (Photoshop's
      xx, xy, yx, yy, tx, ty), the anti-aliasing mode and warp (warped text
      cannot be redrawn here: its pixels stay as they are).

  Layout (line breaking, alignment, run placement, caret positions and hit
  testing) is done here. Glyphs are measured and drawn by a rasterizer the
  application installs (TextRasterizer: FMX text on the screen); the
  built-in TTxBoxRasterizer draws boxes and is what the engine tests use.

  Pixels are always 8-bit; a 16-bit document's companion data is widened
  from them.

  The object knows when its pixels were last drawn from the model
  (RenderSig, a hash of the pixels). Painting on it, filters or a free
  transform change the pixels: the object is then "stale" and behaves
  like a pixel layer for saving until the text is edited again, which
  redraws it. Moving it is fine: the text follows the object's position.

  .fxp: the chunk 'TEXT' (registered here): u32 count, then per object
  u32 object index, u32 render signature, i32 render left, i32 render top,
  u8 flags (1 = from a PSD, 2 = drawn here), u32 length, the model as
  ASCII text (TTxModel.ToText). Readers that do not know the chunk load
  the object's pixels.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore;

type
  TTxAntiAlias = (taNone, taSharp, taCrisp, taStrong, taSmooth);
  (* Photoshop's Justification values 0..6 *)
  TTxJustify = (tjLeft, tjRight, tjCenter, tjJustifyLeft, tjJustifyRight,
    tjJustifyCenter, tjJustifyAll);
  TTxCaps = (tcNormal, tcSmallCaps, tcAllCaps);

  TTxStyle = record
    Family: string;        (* 'Arial' *)
    PsName: string;        (* PostScript name from a PSD ('Arial-BoldMT'); '' = derive *)
    Bold, Italic: Boolean;
    Size: Single;          (* text-space pixels *)
    Color: TPixel;
    Tracking: Integer;     (* 1/1000 em *)
    AutoLeading: Boolean;
    Leading: Single;       (* text-space pixels, used when not AutoLeading *)
    BaselineShift: Single; (* positive = up *)
    Underline, Strike: Boolean;
    Caps: TTxCaps;
    HScale, VScale: Single;(* kept for PSD files; drawn at 1 *)
  end;

  TTxRun = record
    Len: Integer;          (* UTF-16 code units *)
    Style: TTxStyle;
  end;
  TTxRunArray = array of TTxRun;

  TTxPara = record
    Align: TTxJustify;
    FirstIndent, StartIndent, EndIndent: Single;
    SpaceBefore, SpaceAfter: Single;
    AutoLeadFactor: Single; (* auto leading = factor * size (1.2) *)
  end;
  TTxParaArray = array of TTxPara;

  TTxStyleField = (sfFamily, sfBold, sfItalic, sfSize, sfColor, sfTracking, sfLeading,
    sfBaseline, sfUnderline, sfStrike, sfCaps, sfHScale, sfVScale);
  TTxStyleFields = set of TTxStyleField;
  TTxParaField = (pfAlign, pfFirstIndent, pfStartIndent, pfEndIndent, pfSpaceBefore,
    pfSpaceAfter, pfAutoLead);
  TTxParaFields = set of TTxParaField;

  { TTxModel }

  TTxModel = class
  public
    Text: UnicodeString;
    Runs: TTxRunArray;
    Paras: TTxParaArray;
    IsBox: Boolean;
    BoxL, BoxT, BoxR, BoxB: Double;   (* text space; paragraph text *)
    XX, XY, YX, YY, TX, TY: Double;   (* x' = XX x + YX y + TX, y' = XY x + YY y + TY *)
    AntiAlias: TTxAntiAlias;
    Warped: Boolean;
    WarpStyle: string;
    constructor Create;
    procedure Assign(Src: TTxModel);
    function Clone: TTxModel;
    function SameAs(M: TTxModel): Boolean;
    (* run lengths match the text, equal neighbours merged, one paragraph
       setting per paragraph *)
    procedure Normalize;
    function Len: Integer;
    function StyleAt(I: Integer): TTxStyle;
    (* the style text typed at caret I gets (the character before it) *)
    function TypingStyleAt(I: Integer): TTxStyle;
    function RunIndexAt(I: Integer): Integer;
    function ParaCount: Integer;
    function ParaIndexAt(I: Integer): Integer;
    (* paragraph P covers [Start, Stop); Stop includes its #13 *)
    procedure ParaRange(P: Integer; out Start, Stop: Integer);
    (* replaces Text[Start .. Start+Count-1] (0-based); the new text takes
       the typing style at Start, or Style. Line feeds become #13. *)
    procedure ReplaceRange(Start, Count: Integer; const S: UnicodeString); overload;
    procedure ReplaceRange(Start, Count: Integer; const S: UnicodeString;
      const Style: TTxStyle); overload;
    (* sets Fields of Style on the characters [Start, Start+Count); an
       empty range (Count = 0) of an empty text sets the typing style *)
    procedure SetStyle(Start, Count: Integer; const Style: TTxStyle; Fields: TTxStyleFields);
    (* sets Fields on every paragraph touching [Start, Start+Count) *)
    procedure SetPara(Start, Count: Integer; const Para: TTxPara; Fields: TTxParaFields);
    procedure SetUniformStyle(const Style: TTxStyle);
    (* serialisation: ASCII text, non-ASCII as \uXXXX *)
    function ToText: string;
    function FromText(const S: string): Boolean;
    function IdentityTransform: Boolean;
    function Scale: Double;
  end;

  { rasterizer }

  TTxFont = record
    Family: string;
    Bold, Italic: Boolean;
    Size: Single;          (* pixels *)
  end;

  TTxDrawGlyph = record
    Ch: UnicodeString;     (* one character (or a surrogate pair) *)
    X, Y: Single;          (* origin on the baseline, in the coverage raster's pixels *)
  end;
  TTxDrawGlyphs = array of TTxDrawGlyph;

  TTxRasterizer = class
  public
    function HasFont(const Family: string): Boolean; virtual;
    procedure Metrics(const F: TTxFont; out Ascent, Descent: Single); virtual; abstract;
    function Advance(const F: TTxFont; const Ch: UnicodeString): Single; virtual; abstract;
    (* raises Cov[x, y].A to the glyphs' coverage (0..255) *)
    procedure DrawGlyphs(const F: TTxFont; const G: TTxDrawGlyphs; Cov: TRaster); virtual; abstract;
  end;

  (* the test rasterizer: every glyph is a box of its advance (narrow ones
     for i l . , ' and space, wide ones for M W m w), ascent 0.75, descent
     0.25, cap height 0.7 of the size; area coverage at the edges *)
  TTxBoxRasterizer = class(TTxRasterizer)
  public
    function HasFont(const Family: string): Boolean; override;
    procedure Metrics(const F: TTxFont; out Ascent, Descent: Single); override;
    function Advance(const F: TTxFont; const Ch: UnicodeString): Single; override;
    procedure DrawGlyphs(const F: TTxFont; const G: TTxDrawGlyphs; Cov: TRaster); override;
  end;

  { layout }

  TTxGlyph = record
    Index, Count: Integer; (* UTF-16 range in the text *)
    Ch: UnicodeString;     (* what is drawn (caps applied) *)
    X, Adv: Single;
    Line: Integer;
    Run: Integer;
    Font: TTxFont;
    Shift: Single;         (* baseline shift, pixels, positive up *)
    Space, Brk: Boolean;   (* white space / paragraph end *)
  end;
  TTxGlyphArray = array of TTxGlyph;

  TTxLine = record
    FirstGlyph, GlyphCount: Integer;
    Start, Stop: Integer;  (* character range, Stop includes the #13 *)
    Para: Integer;
    X0, Width: Single;     (* Width without hanging spaces *)
    Baseline, Ascent, Descent: Single;
  end;
  TTxLineArray = array of TTxLine;

  TTxFlow = class
  public
    Glyphs: TTxGlyphArray;
    Lines: TTxLineArray;
    TextLen: Integer;
    Scale: Single;
    function LineOfIndex(Index: Integer): Integer;
    (* caret before character Index (0..TextLen): x and the line's top and
       bottom; returns the line *)
    function CaretPos(Index: Integer; out X, Top, Bottom: Single): Integer;
    (* nearest caret index to (X, Y) *)
    function HitTest(X, Y: Single): Integer;
    (* the caret one line up / down from Index at x position X *)
    function LineMove(Index, Dir: Integer; X: Single): Integer;
    function LineStartIndex(L: Integer): Integer;
    function LineEndIndex(L: Integer): Integer;
    (* union of the line boxes; False when there are no lines *)
    function Bounds(out L, T, R, B: Single): Boolean;
  end;

  { the layer }

  TImgTextObject = class(TImgObject)
  public
    Model: TTxModel;
    RenderSig: Cardinal;          (* pixel hash when last drawn from the model / read *)
    RenderLeft, RenderTop: Integer; (* Left / Top at that time *)
    FromPsd: Boolean;             (* has a TySh block in PsdKeep *)
    Rendered: Boolean;            (* the pixels were drawn here (not Photoshop's) *)
    constructor CreateText(const AName: string; AModel: TTxModel);
    destructor Destroy; override;
    function Clone: TImgObject; override;
    (* the model's translation follows the object's moves *)
    procedure SyncPosition;
    (* the pixels are no longer the ones drawn from the model *)
    function IsStale: Boolean;
    (* redraws the pixels from the model (Rasterizer nil = TextRasterizer) *)
    procedure Render(Rasterizer: TTxRasterizer = nil);
    (* the current pixels count as drawn from the model *)
    procedure Seal;
  end;

  TTxRenderedHook = procedure(Obj: TImgTextObject);

var
  (* installed by the app; nil = the box rasterizer *)
  TextRasterizer: TTxRasterizer = nil;
  (* used when a family is not installed *)
  TextFallbackFamily: string = 'Arial';
  (* families a render could not find since the last ClearMissingFonts
     (one per line) *)
  TextMissingFonts: string = '';
  (* ImgPsdText: keeps the PSD data in step after a redraw *)
  TextRenderedHook: TTxRenderedHook = nil;

function DefaultTxStyle: TTxStyle;
function DefaultTxPara: TTxPara;
function TxStyleEqual(const A, B: TTxStyle): Boolean;
function TxParaEqual(const A, B: TTxPara): Boolean;
(* fields in which A and B differ *)
function TxStyleDiff(const A, B: TTxStyle): TTxStyleFields;
function TxParaDiff(const A, B: TTxPara): TTxParaFields;
procedure TxStyleCopyFields(var Dest: TTxStyle; const Src: TTxStyle; Fields: TTxStyleFields);
procedure TxParaCopyFields(var Dest: TTxPara; const Src: TTxPara; Fields: TTxParaFields);
function ActiveRasterizer: TTxRasterizer;

(* a new point-text model: Text at the baseline origin (X, Y) *)
function NewPointTextModel(const AText: UnicodeString; const Style: TTxStyle;
  X, Y: Double): TTxModel;
(* a new paragraph-text model in the box (X, Y, W, H) (document) *)
function NewBoxTextModel(const AText: UnicodeString; const Style: TTxStyle;
  X, Y, W, H: Double): TTxModel;

(* layout in text space times Scale *)
function LayoutText(M: TTxModel; R: TTxRasterizer; Scale: Single = 1): TTxFlow;
(* the pixels of the model in document space; ALeft / ATop the raster's
   position. Never nil (an empty text gives 1 x 1 transparent pixel). *)
function RenderTextModel(M: TTxModel; R: TTxRasterizer; out ALeft, ATop: Integer): TRaster;

(* text space <-> document space *)
procedure TxToDoc(M: TTxModel; X, Y: Double; out DX, DY: Double);
procedure TxFromDoc(M: TTxModel; DX, DY: Double; out X, Y: Double);

function IsTextObject(Obj: TImgObject): Boolean;
function TextObjectAt(Doc: TImgDocument; Index: Integer): TImgTextObject;
(* the text object under the document point (topmost visible), -1 = none *)
function TextObjectIndexAt(Doc: TImgDocument; X, Y: Double): Integer;
(* turns Doc[Index] into a text object with the model (owned); its pixels
   stay (they count as drawn from the model) *)
function MakeTextObject(Doc: TImgDocument; Index: Integer; AModel: TTxModel): TImgTextObject;
(* turns a text object into a plain pixel object; False if it is not one *)
function ConvertTextToPixels(Doc: TImgDocument; Index: Integer): Boolean;
(* string <-> UnicodeString without a widestring manager (FPC strings hold
   UTF-8; Delphi strings are UTF-16 already) *)
function TxStr(const U: UnicodeString): string;
function TxUni(const S: string): UnicodeString;
function RasterSignature(R: TRaster): Cardinal;
procedure ClearMissingFonts;

const
  TxJustifyNames: array[TTxJustify] of string = ('left', 'right', 'center',
    'justify-left', 'justify-right', 'justify-center', 'justify-all');
  TxAntiAliasNames: array[TTxAntiAlias] of string = ('none', 'sharp', 'crisp', 'strong', 'smooth');
  TxCapsNames: array[TTxCaps] of string = ('normal', 'small-caps', 'all-caps');
  FxpChunkText = 'TEXT';

function TxJustifyFromName(const S: string; Def: TTxJustify): TTxJustify;
function TxAntiAliasFromName(const S: string; Def: TTxAntiAlias): TTxAntiAlias;
function TxCapsFromName(const S: string; Def: TTxCaps): TTxCaps;

implementation

uses
  ImgFile;

function TxStr(const U: UnicodeString): string;
begin
{$IFDEF FPC}
  Result := string(UTF8Encode(U));
{$ELSE}
  Result := U;
{$ENDIF}
end;

function TxUni(const S: string): UnicodeString;
begin
{$IFDEF FPC}
  Result := UTF8Decode(S);
{$ELSE}
  Result := S;
{$ENDIF}
end;


var
  GBoxRasterizer: TTxBoxRasterizer = nil;

function ActiveRasterizer: TTxRasterizer;
begin
  if TextRasterizer <> nil then Result := TextRasterizer
  else
  begin
    if GBoxRasterizer = nil then GBoxRasterizer := TTxBoxRasterizer.Create;
    Result := GBoxRasterizer;
  end;
end;

procedure ClearMissingFonts;
begin
  TextMissingFonts := '';
end;

procedure NoteMissing(const Family: string);
var
  L: TStringList;
begin
  L := TStringList.Create;
  try
    L.Text := TextMissingFonts;
    if L.IndexOf(Family) < 0 then
    begin
      L.Add(Family);
      TextMissingFonts := L.Text;
    end;
  finally
    L.Free;
  end;
end;

function TxJustifyFromName(const S: string; Def: TTxJustify): TTxJustify;
var
  J: TTxJustify;
begin
  for J := Low(TTxJustify) to High(TTxJustify) do
    if SameText(TxJustifyNames[J], S) then
    begin
      Result := J;
      Exit;
    end;
  if SameText(S, 'centre') then Result := tjCenter
  else if SameText(S, 'justify') then Result := tjJustifyLeft
  else Result := Def;
end;

function TxAntiAliasFromName(const S: string; Def: TTxAntiAlias): TTxAntiAlias;
var
  A: TTxAntiAlias;
begin
  for A := Low(TTxAntiAlias) to High(TTxAntiAlias) do
    if SameText(TxAntiAliasNames[A], S) then
    begin
      Result := A;
      Exit;
    end;
  Result := Def;
end;

function TxCapsFromName(const S: string; Def: TTxCaps): TTxCaps;
var
  C: TTxCaps;
begin
  for C := Low(TTxCaps) to High(TTxCaps) do
    if SameText(TxCapsNames[C], S) then
    begin
      Result := C;
      Exit;
    end;
  Result := Def;
end;

(* ====================================================================== *)
(* styles                                                                  *)
(* ====================================================================== *)

function DefaultTxStyle: TTxStyle;
begin
  Result.Family := 'Arial';
  Result.PsName := '';
  Result.Bold := False;
  Result.Italic := False;
  Result.Size := 24;
  Result.Color := MakePixel(0, 0, 0, 255);
  Result.Tracking := 0;
  Result.AutoLeading := True;
  Result.Leading := 0;
  Result.BaselineShift := 0;
  Result.Underline := False;
  Result.Strike := False;
  Result.Caps := tcNormal;
  Result.HScale := 1;
  Result.VScale := 1;
end;

function DefaultTxPara: TTxPara;
begin
  Result.Align := tjLeft;
  Result.FirstIndent := 0;
  Result.StartIndent := 0;
  Result.EndIndent := 0;
  Result.SpaceBefore := 0;
  Result.SpaceAfter := 0;
  Result.AutoLeadFactor := 1.2;
end;

function SameColor(const A, B: TPixel): Boolean;
begin
  Result := (A.R = B.R) and (A.G = B.G) and (A.B = B.B) and (A.A = B.A);
end;

function FEq(A, B: Single): Boolean;
begin
  Result := Abs(A - B) <= 1e-4 * Max(1, Abs(A));
end;

function TxStyleDiff(const A, B: TTxStyle): TTxStyleFields;
begin
  Result := [];
  if (A.Family <> B.Family) or (A.PsName <> B.PsName) then Include(Result, sfFamily);
  if A.Bold <> B.Bold then Include(Result, sfBold);
  if A.Italic <> B.Italic then Include(Result, sfItalic);
  if not FEq(A.Size, B.Size) then Include(Result, sfSize);
  if not SameColor(A.Color, B.Color) then Include(Result, sfColor);
  if A.Tracking <> B.Tracking then Include(Result, sfTracking);
  if (A.AutoLeading <> B.AutoLeading) or (not A.AutoLeading and not FEq(A.Leading, B.Leading)) then
    Include(Result, sfLeading);
  if not FEq(A.BaselineShift, B.BaselineShift) then Include(Result, sfBaseline);
  if A.Underline <> B.Underline then Include(Result, sfUnderline);
  if A.Strike <> B.Strike then Include(Result, sfStrike);
  if A.Caps <> B.Caps then Include(Result, sfCaps);
  if not FEq(A.HScale, B.HScale) then Include(Result, sfHScale);
  if not FEq(A.VScale, B.VScale) then Include(Result, sfVScale);
end;

function TxStyleEqual(const A, B: TTxStyle): Boolean;
begin
  Result := TxStyleDiff(A, B) = [];
end;

function TxParaDiff(const A, B: TTxPara): TTxParaFields;
begin
  Result := [];
  if A.Align <> B.Align then Include(Result, pfAlign);
  if not FEq(A.FirstIndent, B.FirstIndent) then Include(Result, pfFirstIndent);
  if not FEq(A.StartIndent, B.StartIndent) then Include(Result, pfStartIndent);
  if not FEq(A.EndIndent, B.EndIndent) then Include(Result, pfEndIndent);
  if not FEq(A.SpaceBefore, B.SpaceBefore) then Include(Result, pfSpaceBefore);
  if not FEq(A.SpaceAfter, B.SpaceAfter) then Include(Result, pfSpaceAfter);
  if not FEq(A.AutoLeadFactor, B.AutoLeadFactor) then Include(Result, pfAutoLead);
end;

function TxParaEqual(const A, B: TTxPara): Boolean;
begin
  Result := TxParaDiff(A, B) = [];
end;

procedure TxStyleCopyFields(var Dest: TTxStyle; const Src: TTxStyle; Fields: TTxStyleFields);
begin
  if sfFamily in Fields then
  begin
    Dest.Family := Src.Family;
    Dest.PsName := Src.PsName;
  end;
  if sfBold in Fields then Dest.Bold := Src.Bold;
  if sfItalic in Fields then Dest.Italic := Src.Italic;
  if (sfBold in Fields) or (sfItalic in Fields) then
    if not (sfFamily in Fields) then Dest.PsName := ''; (* the PostScript name named the old style *)
  if sfSize in Fields then Dest.Size := Src.Size;
  if sfColor in Fields then Dest.Color := Src.Color;
  if sfTracking in Fields then Dest.Tracking := Src.Tracking;
  if sfLeading in Fields then
  begin
    Dest.AutoLeading := Src.AutoLeading;
    Dest.Leading := Src.Leading;
  end;
  if sfBaseline in Fields then Dest.BaselineShift := Src.BaselineShift;
  if sfUnderline in Fields then Dest.Underline := Src.Underline;
  if sfStrike in Fields then Dest.Strike := Src.Strike;
  if sfCaps in Fields then Dest.Caps := Src.Caps;
  if sfHScale in Fields then Dest.HScale := Src.HScale;
  if sfVScale in Fields then Dest.VScale := Src.VScale;
end;

procedure TxParaCopyFields(var Dest: TTxPara; const Src: TTxPara; Fields: TTxParaFields);
begin
  if pfAlign in Fields then Dest.Align := Src.Align;
  if pfFirstIndent in Fields then Dest.FirstIndent := Src.FirstIndent;
  if pfStartIndent in Fields then Dest.StartIndent := Src.StartIndent;
  if pfEndIndent in Fields then Dest.EndIndent := Src.EndIndent;
  if pfSpaceBefore in Fields then Dest.SpaceBefore := Src.SpaceBefore;
  if pfSpaceAfter in Fields then Dest.SpaceAfter := Src.SpaceAfter;
  if pfAutoLead in Fields then Dest.AutoLeadFactor := Src.AutoLeadFactor;
end;

(* ====================================================================== *)
(* TTxModel                                                                *)
(* ====================================================================== *)

constructor TTxModel.Create;
begin
  inherited Create;
  SetLength(Runs, 1);
  Runs[0].Len := 0;
  Runs[0].Style := DefaultTxStyle;
  SetLength(Paras, 1);
  Paras[0] := DefaultTxPara;
  XX := 1;
  YY := 1;
  AntiAlias := taSmooth;
end;

procedure TTxModel.Assign(Src: TTxModel);
begin
  Text := Src.Text;
  Runs := Copy(Src.Runs, 0, Length(Src.Runs));
  Paras := Copy(Src.Paras, 0, Length(Src.Paras));
  IsBox := Src.IsBox;
  BoxL := Src.BoxL;
  BoxT := Src.BoxT;
  BoxR := Src.BoxR;
  BoxB := Src.BoxB;
  XX := Src.XX;
  XY := Src.XY;
  YX := Src.YX;
  YY := Src.YY;
  TX := Src.TX;
  TY := Src.TY;
  AntiAlias := Src.AntiAlias;
  Warped := Src.Warped;
  WarpStyle := Src.WarpStyle;
end;

function TTxModel.Clone: TTxModel;
begin
  Result := TTxModel.Create;
  Result.Assign(Self);
end;

function DEq(A, B: Double): Boolean;
begin
  Result := Abs(A - B) <= 1e-6 * Max(1, Abs(A));
end;

function TTxModel.SameAs(M: TTxModel): Boolean;
var
  A, B: TTxModel;
  I: Integer;
begin
  Result := False;
  A := Clone;
  B := M.Clone;
  try
    A.Normalize;
    B.Normalize;
    if A.Text <> B.Text then Exit;
    if (Length(A.Runs) <> Length(B.Runs)) or (Length(A.Paras) <> Length(B.Paras)) then Exit;
    for I := 0 to High(A.Runs) do
      if (A.Runs[I].Len <> B.Runs[I].Len) or not TxStyleEqual(A.Runs[I].Style, B.Runs[I].Style) then Exit;
    for I := 0 to High(A.Paras) do
      if not TxParaEqual(A.Paras[I], B.Paras[I]) then Exit;
    if A.IsBox <> B.IsBox then Exit;
    if A.IsBox and not (DEq(A.BoxL, B.BoxL) and DEq(A.BoxT, B.BoxT) and DEq(A.BoxR, B.BoxR) and
      DEq(A.BoxB, B.BoxB)) then Exit;
    if not (DEq(A.XX, B.XX) and DEq(A.XY, B.XY) and DEq(A.YX, B.YX) and DEq(A.YY, B.YY) and
      DEq(A.TX, B.TX) and DEq(A.TY, B.TY)) then Exit;
    if (A.AntiAlias <> B.AntiAlias) or (A.Warped <> B.Warped) then Exit;
    Result := True;
  finally
    A.Free;
    B.Free;
  end;
end;

function TTxModel.Len: Integer;
begin
  Result := Length(Text);
end;

procedure TTxModel.Normalize;
var
  I, J, Sum, N, PC: Integer;
  Last: TTxStyle;
  Out: TTxRunArray;
begin
  (* line feeds are paragraph ends *)
  I := 1;
  while I <= Length(Text) do
  begin
    if Text[I] = #10 then
    begin
      if (I > 1) and (Text[I - 1] = #13) then
      begin
        Delete(Text, I, 1);
        Continue;
      end;
      Text[I] := #13;
    end;
    Inc(I);
  end;
  N := Length(Text);
  if Length(Runs) = 0 then
  begin
    SetLength(Runs, 1);
    Runs[0].Style := DefaultTxStyle;
    Runs[0].Len := 0;
  end;
  Sum := 0;
  for I := 0 to High(Runs) do
  begin
    if Runs[I].Len < 0 then Runs[I].Len := 0;
    Inc(Sum, Runs[I].Len);
  end;
  if Sum < N then Inc(Runs[High(Runs)].Len, N - Sum)
  else if Sum > N then
  begin
    I := High(Runs);
    while (Sum > N) and (I >= 0) do
    begin
      J := Min(Runs[I].Len, Sum - N);
      Dec(Runs[I].Len, J);
      Dec(Sum, J);
      Dec(I);
    end;
  end;
  (* drop empty runs (keep the last style when the text is empty) and merge *)
  SetLength(Out, 0);
  Last := Runs[High(Runs)].Style;
  for I := 0 to High(Runs) do
  begin
    if Runs[I].Len = 0 then Continue;
    if (Length(Out) > 0) and TxStyleEqual(Out[High(Out)].Style, Runs[I].Style) then
      Inc(Out[High(Out)].Len, Runs[I].Len)
    else
    begin
      SetLength(Out, Length(Out) + 1);
      Out[High(Out)] := Runs[I];
    end;
  end;
  if Length(Out) = 0 then
  begin
    SetLength(Out, 1);
    Out[0].Len := 0;
    Out[0].Style := Last;
  end;
  Runs := Out;
  PC := ParaCount;
  if Length(Paras) = 0 then
  begin
    SetLength(Paras, 1);
    Paras[0] := DefaultTxPara;
  end;
  if Length(Paras) <> PC then
  begin
    J := Length(Paras);
    SetLength(Paras, PC);
    for I := J to PC - 1 do Paras[I] := Paras[J - 1];
  end;
  if IsBox then
  begin
    if BoxR < BoxL + 1 then BoxR := BoxL + 1;
    if BoxB < BoxT + 1 then BoxB := BoxT + 1;
  end;
end;

function TTxModel.RunIndexAt(I: Integer): Integer;
var
  K, P: Integer;
begin
  P := 0;
  for K := 0 to High(Runs) do
  begin
    if I < P + Runs[K].Len then
    begin
      Result := K;
      Exit;
    end;
    Inc(P, Runs[K].Len);
  end;
  Result := High(Runs);
end;

function TTxModel.StyleAt(I: Integer): TTxStyle;
begin
  if Length(Runs) = 0 then Result := DefaultTxStyle
  else Result := Runs[RunIndexAt(I)].Style;
end;

function TTxModel.TypingStyleAt(I: Integer): TTxStyle;
begin
  if (I > 0) and (I <= Length(Text)) and (Text[I] <> #13) then Result := StyleAt(I - 1)
  else if I < Length(Text) then Result := StyleAt(I)
  else if I > 0 then Result := StyleAt(I - 1)
  else Result := StyleAt(0);
end;

function TTxModel.ParaCount: Integer;
var
  I: Integer;
begin
  Result := 1;
  for I := 1 to Length(Text) do
    if Text[I] = #13 then Inc(Result);
end;

function TTxModel.ParaIndexAt(I: Integer): Integer;
var
  K: Integer;
begin
  Result := 0;
  for K := 1 to Min(I, Length(Text)) do
    if Text[K] = #13 then Inc(Result);
end;

procedure TTxModel.ParaRange(P: Integer; out Start, Stop: Integer);
var
  K, N: Integer;
begin
  N := 0;
  Start := 0;
  K := 1;
  while (N < P) and (K <= Length(Text)) do
  begin
    if Text[K] = #13 then
    begin
      Inc(N);
      Start := K;
    end;
    Inc(K);
  end;
  Stop := Start;
  while (Stop < Length(Text)) and (Text[Stop + 1] <> #13) do Inc(Stop);
  if Stop < Length(Text) then Inc(Stop); (* the #13 *)
end;

procedure SplitRunsAt(M: TTxModel; Pos: Integer);
var
  K, P, J: Integer;
  R: TTxRun;
begin
  P := 0;
  for K := 0 to High(M.Runs) do
  begin
    if (Pos > P) and (Pos < P + M.Runs[K].Len) then
    begin
      R := M.Runs[K];
      SetLength(M.Runs, Length(M.Runs) + 1);
      for J := High(M.Runs) downto K + 2 do M.Runs[J] := M.Runs[J - 1];
      M.Runs[K + 1] := R;
      M.Runs[K].Len := Pos - P;
      M.Runs[K + 1].Len := R.Len - (Pos - P);
      Exit;
    end;
    Inc(P, M.Runs[K].Len);
  end;
end;

procedure TTxModel.ReplaceRange(Start, Count: Integer; const S: UnicodeString);
begin
  ReplaceRange(Start, Count, S, TypingStyleAt(Start));
end;

procedure TTxModel.ReplaceRange(Start, Count: Integer; const S: UnicodeString;
  const Style: TTxStyle);
var
  K, P, Cut, InsAt, OldParas, NewParaIdx, I: Integer;
  Ins: UnicodeString;
  NR: TTxRunArray;
  Run: TTxRun;
  PStart: Integer;
  NewParas: TTxParaArray;
  Removed, Added: Integer;
begin
  Normalize;
  if Start < 0 then Start := 0;
  if Start > Length(Text) then Start := Length(Text);
  if (Count < 0) or (Start + Count > Length(Text)) then Count := Length(Text) - Start;
  Ins := S;
  (* normalise line ends of the inserted text *)
  I := 1;
  while I <= Length(Ins) do
  begin
    if Ins[I] = #10 then
    begin
      if (I > 1) and (Ins[I - 1] = #13) then
      begin
        Delete(Ins, I, 1);
        Continue;
      end;
      Ins[I] := #13;
    end;
    Inc(I);
  end;
  (* paragraphs: the ones the edit touches merge into the first; new #13s
     start copies of it *)
  OldParas := ParaCount;
  PStart := ParaIndexAt(Start);
  Removed := 0;
  for I := Start + 1 to Start + Count do
    if Text[I] = #13 then Inc(Removed);
  Added := 0;
  for I := 1 to Length(Ins) do
    if Ins[I] = #13 then Inc(Added);
  SetLength(NewParas, OldParas - Removed + Added);
  for I := 0 to PStart do NewParas[I] := Paras[Min(I, High(Paras))];
  for I := 1 to Added do NewParas[PStart + I] := Paras[Min(PStart, High(Paras))];
  for I := PStart + Removed + 1 to OldParas - 1 do
  begin
    NewParaIdx := I - Removed + Added;
    NewParas[NewParaIdx] := Paras[Min(I, High(Paras))];
  end;
  (* runs *)
  SplitRunsAt(Self, Start);
  SplitRunsAt(Self, Start + Count);
  SetLength(NR, 0);
  P := 0;
  InsAt := -1;
  for K := 0 to High(Runs) do
  begin
    Run := Runs[K];
    if (P >= Start) and (P + Run.Len <= Start + Count) and (Run.Len > 0) then
    begin
      (* deleted *)
      if InsAt < 0 then InsAt := Length(NR);
      Inc(P, Run.Len);
      Continue;
    end;
    if (InsAt < 0) and (P >= Start) then InsAt := Length(NR);
    SetLength(NR, Length(NR) + 1);
    NR[High(NR)] := Run;
    Inc(P, Run.Len);
  end;
  if InsAt < 0 then InsAt := Length(NR);
  if Length(Ins) > 0 then
  begin
    SetLength(NR, Length(NR) + 1);
    for Cut := High(NR) downto InsAt + 1 do NR[Cut] := NR[Cut - 1];
    NR[InsAt].Len := Length(Ins);
    NR[InsAt].Style := Style;
  end;
  if Length(NR) = 0 then
  begin
    SetLength(NR, 1);
    NR[0].Len := 0;
    NR[0].Style := Style;
  end;
  Runs := NR;
  Text := Copy(Text, 1, Start) + Ins + Copy(Text, Start + Count + 1, MaxInt);
  Paras := NewParas;
  Normalize;
end;

procedure TTxModel.SetStyle(Start, Count: Integer; const Style: TTxStyle; Fields: TTxStyleFields);
var
  K, P: Integer;
begin
  Normalize;
  if Fields = [] then Exit;
  if Length(Text) = 0 then
  begin
    TxStyleCopyFields(Runs[0].Style, Style, Fields);
    Exit;
  end;
  if Start < 0 then Start := 0;
  if (Count < 0) or (Start + Count > Length(Text)) then Count := Length(Text) - Start;
  if Count <= 0 then Exit;
  SplitRunsAt(Self, Start);
  SplitRunsAt(Self, Start + Count);
  P := 0;
  for K := 0 to High(Runs) do
  begin
    if (P >= Start) and (P + Runs[K].Len <= Start + Count) then
      TxStyleCopyFields(Runs[K].Style, Style, Fields);
    Inc(P, Runs[K].Len);
  end;
  Normalize;
end;

procedure TTxModel.SetUniformStyle(const Style: TTxStyle);
begin
  SetLength(Runs, 1);
  Runs[0].Len := Length(Text);
  Runs[0].Style := Style;
end;

procedure TTxModel.SetPara(Start, Count: Integer; const Para: TTxPara; Fields: TTxParaFields);
var
  A, B, I: Integer;
begin
  Normalize;
  if Start < 0 then Start := 0;
  if Start > Length(Text) then Start := Length(Text);
  if (Count < 0) or (Start + Count > Length(Text)) then Count := Length(Text) - Start;
  A := ParaIndexAt(Start);
  if Count > 0 then B := ParaIndexAt(Start + Count - 1) else B := A;
  for I := A to Min(B, High(Paras)) do TxParaCopyFields(Paras[I], Para, Fields);
end;

function TTxModel.IdentityTransform: Boolean;
begin
  Result := DEq(XX, 1) and DEq(YY, 1) and (Abs(XY) < 1e-9) and (Abs(YX) < 1e-9);
end;

function TTxModel.Scale: Double;
begin
  Result := Sqrt(Abs(XX * YY - XY * YX));
  if Result < 1e-9 then Result := 1;
end;

(* ---- serialisation ---- *)

function FStr(V: Double): string;
var
  I: Integer;
begin
  Result := FloatToStrF(V, ffGeneral, 15, 0);
  for I := 1 to Length(Result) do
    if Result[I] = ',' then Result[I] := '.';
end;

function FVal(const S: string; Def: Double): Double;
var
  Code: Integer;
begin
  Val(Trim(S), Result, Code);
  if Code <> 0 then Result := Def;
end;

function EscU(const S: UnicodeString): string;
var
  I, C: Integer;
begin
  Result := '';
  for I := 1 to Length(S) do
  begin
    C := Ord(S[I]);
    if C = Ord('\') then Result := Result + '\\'
    else if C = Ord(';') then Result := Result + '\s'
    else if C = Ord('|') then Result := Result + '\p'
    else if C = 13 then Result := Result + '\n'
    else if (C < 32) or (C > 126) then Result := Result + '\u' + IntToHex(C, 4)
    else Result := Result + Char(C);
  end;
end;

function UnescU(const S: string): UnicodeString;
var
  I, C: Integer;
begin
  Result := '';
  I := 1;
  while I <= Length(S) do
  begin
    if (S[I] = '\') and (I < Length(S)) then
    begin
      case S[I + 1] of
        '\': Result := Result + '\';
        's': Result := Result + ';';
        'p': Result := Result + '|';
        'n': Result := Result + #13;
        'u':
          begin
            C := StrToIntDef('$' + Copy(S, I + 2, 4), 63);
            Result := Result + WideChar(C);
            Inc(I, 4);
          end;
      else
        Result := Result + WideChar(Ord(S[I + 1]));
      end;
      Inc(I, 2);
    end
    else
    begin
      Result := Result + WideChar(Ord(S[I]));
      Inc(I);
    end;
  end;
end;

function ColorHex(const C: TPixel): string;
begin
  Result := IntToHex(C.R, 2) + IntToHex(C.G, 2) + IntToHex(C.B, 2) + IntToHex(C.A, 2);
end;

function HexColor(const S: string): TPixel;
var
  V: Cardinal;
begin
  V := Cardinal(StrToInt64Def('$' + S, $000000FF));
  Result := MakePixel((V shr 24) and $FF, (V shr 16) and $FF, (V shr 8) and $FF, V and $FF);
end;

function B01(V: Boolean): string;
begin
  if V then Result := '1' else Result := '0';
end;

function TTxModel.ToText: string;
var
  I: Integer;
  S: TTxStyle;
  P: TTxPara;
  L: TStringList;
begin
  L := TStringList.Create;
  try
    L.Add('FXText 1');
    if IsBox then L.Add('kind=box') else L.Add('kind=point');
    L.Add('box=' + FStr(BoxL) + ';' + FStr(BoxT) + ';' + FStr(BoxR) + ';' + FStr(BoxB));
    L.Add('xf=' + FStr(XX) + ';' + FStr(XY) + ';' + FStr(YX) + ';' + FStr(YY) + ';' +
      FStr(TX) + ';' + FStr(TY));
    L.Add('aa=' + TxAntiAliasNames[AntiAlias]);
    L.Add('warp=' + B01(Warped) + ';' + EscU(TxUni(WarpStyle)));
    L.Add('text=' + EscU(Text));
    for I := 0 to High(Runs) do
    begin
      S := Runs[I].Style;
      L.Add('run=' + IntToStr(Runs[I].Len) + ';' + EscU(TxUni(S.Family)) + ';' + EscU(TxUni(S.PsName)) + ';' +
        B01(S.Bold) + ';' + B01(S.Italic) + ';' + FStr(S.Size) + ';' + ColorHex(S.Color) + ';' +
        IntToStr(S.Tracking) + ';' + B01(S.AutoLeading) + ';' + FStr(S.Leading) + ';' +
        FStr(S.BaselineShift) + ';' + B01(S.Underline) + ';' + B01(S.Strike) + ';' +
        IntToStr(Ord(S.Caps)) + ';' + FStr(S.HScale) + ';' + FStr(S.VScale));
    end;
    for I := 0 to High(Paras) do
    begin
      P := Paras[I];
      L.Add('para=' + IntToStr(Ord(P.Align)) + ';' + FStr(P.FirstIndent) + ';' + FStr(P.StartIndent) +
        ';' + FStr(P.EndIndent) + ';' + FStr(P.SpaceBefore) + ';' + FStr(P.SpaceAfter) + ';' +
        FStr(P.AutoLeadFactor));
    end;
    Result := '';
    for I := 0 to L.Count - 1 do Result := Result + L[I] + #10;
  finally
    L.Free;
  end;
end;

procedure SplitSemi(const S: string; L: TStringList);
var
  I, St: Integer;
begin
  L.Clear;
  St := 1;
  for I := 1 to Length(S) + 1 do
    if (I > Length(S)) or (S[I] = ';') then
    begin
      L.Add(Copy(S, St, I - St));
      St := I + 1;
    end;
end;

function TTxModel.FromText(const S: string): Boolean;
var
  Lines, F: TStringList;
  I, K: Integer;
  Key, Val: string;
  St: TTxStyle;
  P: TTxPara;
begin
  Result := False;
  Lines := TStringList.Create;
  F := TStringList.Create;
  try
    Lines.Text := S;
    if (Lines.Count = 0) or (Trim(Lines[0]) <> 'FXText 1') then Exit;
    SetLength(Runs, 0);
    SetLength(Paras, 0);
    Text := '';
    for I := 1 to Lines.Count - 1 do
    begin
      K := Pos('=', Lines[I]);
      if K = 0 then Continue;
      Key := Copy(Lines[I], 1, K - 1);
      Val := Copy(Lines[I], K + 1, MaxInt);
      if Key = 'kind' then IsBox := Val = 'box'
      else if Key = 'box' then
      begin
        SplitSemi(Val, F);
        if F.Count >= 4 then
        begin
          BoxL := FVal(F[0], 0);
          BoxT := FVal(F[1], 0);
          BoxR := FVal(F[2], 0);
          BoxB := FVal(F[3], 0);
        end;
      end
      else if Key = 'xf' then
      begin
        SplitSemi(Val, F);
        if F.Count >= 6 then
        begin
          XX := FVal(F[0], 1);
          XY := FVal(F[1], 0);
          YX := FVal(F[2], 0);
          YY := FVal(F[3], 1);
          TX := FVal(F[4], 0);
          TY := FVal(F[5], 0);
        end;
      end
      else if Key = 'aa' then AntiAlias := TxAntiAliasFromName(Val, taSmooth)
      else if Key = 'warp' then
      begin
        SplitSemi(Val, F);
        Warped := (F.Count > 0) and (F[0] = '1');
        if F.Count > 1 then WarpStyle := TxStr(UnescU(F[1]));
      end
      else if Key = 'text' then Text := UnescU(Val)
      else if Key = 'run' then
      begin
        SplitSemi(Val, F);
        if F.Count < 16 then Continue;
        St := DefaultTxStyle;
        St.Family := TxStr(UnescU(F[1]));
        St.PsName := TxStr(UnescU(F[2]));
        St.Bold := F[3] = '1';
        St.Italic := F[4] = '1';
        St.Size := FVal(F[5], 24);
        St.Color := HexColor(F[6]);
        St.Tracking := StrToIntDef(F[7], 0);
        St.AutoLeading := F[8] = '1';
        St.Leading := FVal(F[9], 0);
        St.BaselineShift := FVal(F[10], 0);
        St.Underline := F[11] = '1';
        St.Strike := F[12] = '1';
        St.Caps := TTxCaps(EnsureRange(StrToIntDef(F[13], 0), 0, Ord(High(TTxCaps))));
        St.HScale := FVal(F[14], 1);
        St.VScale := FVal(F[15], 1);
        SetLength(Runs, Length(Runs) + 1);
        Runs[High(Runs)].Len := StrToIntDef(F[0], 0);
        Runs[High(Runs)].Style := St;
      end
      else if Key = 'para' then
      begin
        SplitSemi(Val, F);
        if F.Count < 7 then Continue;
        P := DefaultTxPara;
        P.Align := TTxJustify(EnsureRange(StrToIntDef(F[0], 0), 0, Ord(High(TTxJustify))));
        P.FirstIndent := FVal(F[1], 0);
        P.StartIndent := FVal(F[2], 0);
        P.EndIndent := FVal(F[3], 0);
        P.SpaceBefore := FVal(F[4], 0);
        P.SpaceAfter := FVal(F[5], 0);
        P.AutoLeadFactor := FVal(F[6], 1.2);
        SetLength(Paras, Length(Paras) + 1);
        Paras[High(Paras)] := P;
      end;
    end;
    Normalize;
    Result := True;
  finally
    Lines.Free;
    F.Free;
  end;
end;

function NewPointTextModel(const AText: UnicodeString; const Style: TTxStyle;
  X, Y: Double): TTxModel;
begin
  Result := TTxModel.Create;
  Result.Text := AText;
  Result.SetUniformStyle(Style);
  Result.TX := X;
  Result.TY := Y;
  Result.Normalize;
end;

function NewBoxTextModel(const AText: UnicodeString; const Style: TTxStyle;
  X, Y, W, H: Double): TTxModel;
begin
  Result := TTxModel.Create;
  Result.Text := AText;
  Result.SetUniformStyle(Style);
  Result.IsBox := True;
  Result.BoxL := 0;
  Result.BoxT := 0;
  Result.BoxR := Max(1, W);
  Result.BoxB := Max(1, H);
  Result.TX := X;
  Result.TY := Y;
  Result.Normalize;
end;

(* ====================================================================== *)
(* rasterizers                                                             *)
(* ====================================================================== *)

function TTxRasterizer.HasFont(const Family: string): Boolean;
begin
  Result := True;
end;

function TTxBoxRasterizer.HasFont(const Family: string): Boolean;
begin
  Result := not SameText(Family, 'Missing Font') and (Family <> '');
end;

procedure TTxBoxRasterizer.Metrics(const F: TTxFont; out Ascent, Descent: Single);
begin
  Ascent := 0.75 * F.Size;
  Descent := 0.25 * F.Size;
end;

function TTxBoxRasterizer.Advance(const F: TTxFont; const Ch: UnicodeString): Single;
var
  C: WideChar;
begin
  if Ch = '' then
  begin
    Result := 0;
    Exit;
  end;
  C := Ch[1];
  if (C = ' ') or (C = 'i') or (C = 'l') or (C = '.') or (C = ',') or (C = '''') or (C = 'I') then
    Result := 0.3 * F.Size
  else if (C = 'M') or (C = 'W') or (C = 'm') or (C = 'w') then
    Result := 0.9 * F.Size
  else
    Result := 0.6 * F.Size;
  if F.Bold then Result := Result + 0.05 * F.Size;
end;

(* adds the area coverage of the box [X0,X1) x [Y0,Y1) to Cov *)
procedure CovBox(Cov: TRaster; X0, Y0, X1, Y1: Single);
var
  X, Y, IX0, IX1, IY0, IY1: Integer;
  CX, CY, V: Single;
  P: PPixel;
  A: Integer;
begin
  if (X1 <= X0) or (Y1 <= Y0) then Exit;
  IX0 := Max(0, Floor(X0));
  IX1 := Min(Cov.Width - 1, Ceil(X1) - 1);
  IY0 := Max(0, Floor(Y0));
  IY1 := Min(Cov.Height - 1, Ceil(Y1) - 1);
  for Y := IY0 to IY1 do
  begin
    CY := Min(Y + 1, Y1) - Max(Y, Y0);
    if CY <= 0 then Continue;
    for X := IX0 to IX1 do
    begin
      CX := Min(X + 1, X1) - Max(X, X0);
      if CX <= 0 then Continue;
      V := CX * CY;
      P := Cov.PixelPtr(X, Y);
      A := P^.A + Round(V * 255);
      if A > 255 then A := 255;
      P^.A := A;
    end;
  end;
end;

procedure TTxBoxRasterizer.DrawGlyphs(const F: TTxFont; const G: TTxDrawGlyphs; Cov: TRaster);
var
  I: Integer;
  W, Inset: Single;
begin
  for I := 0 to High(G) do
  begin
    if (G[I].Ch = '') or (G[I].Ch = ' ') or (G[I].Ch = #13) or (G[I].Ch = #9) then Continue;
    W := Advance(F, G[I].Ch);
    Inset := 0.05 * F.Size;
    if F.Italic then
      CovBox(Cov, G[I].X + Inset + 0.1 * F.Size, G[I].Y - 0.7 * F.Size, G[I].X + W - Inset, G[I].Y)
    else
      CovBox(Cov, G[I].X + Inset, G[I].Y - 0.7 * F.Size, G[I].X + W - Inset, G[I].Y);
  end;
end;

(* ====================================================================== *)
(* layout                                                                  *)
(* ====================================================================== *)

(* upper case for the common scripts (Latin, Greek, Cyrillic), without
   depending on the RTL's widestring manager; other characters unchanged *)
function UpperCode(C: Integer): Integer;
begin
  Result := C;
  if (C >= Ord('a')) and (C <= Ord('z')) then Result := C - 32
  else if C < $B5 then Exit
  else if C = $B5 then Result := $39C
  else if ((C >= $E0) and (C <= $FE)) and (C <> $F7) then Result := C - 32
  else if C = $FF then Result := $178
  else if (C >= $100) and (C <= $137) and Odd(C) then Result := C - 1
  else if (C >= $139) and (C <= $148) and not Odd(C) then Result := C - 1
  else if (C >= $14A) and (C <= $177) and Odd(C) then Result := C - 1
  else if (C >= $179) and (C <= $17E) and not Odd(C) then Result := C - 1
  else if (C >= $3B1) and (C <= $3C9) and (C <> $3C2) then Result := C - 32
  else if C = $3C2 then Result := $3A3
  else if (C >= $3AC) and (C <= $3AF) then
  begin
    case C of
      $3AC: Result := $386;
      $3AD: Result := $388;
      $3AE: Result := $389;
      $3AF: Result := $38A;
    end;
  end
  else if (C >= $430) and (C <= $44F) then Result := C - 32
  else if (C >= $450) and (C <= $45F) then Result := C - 80
  else if (C >= $460) and (C <= $4FF) and Odd(C) and not ((C >= $482) and (C <= $489)) then Result := C - 1;
end;

function UpperCh(const S: UnicodeString): UnicodeString;
var
  I: Integer;
begin
  Result := S;
  for I := 1 to Length(Result) do
    Result[I] := WideChar(UpperCode(Ord(Result[I])));
end;

function IsLowerCh(const S: UnicodeString): Boolean;
begin
  Result := (S <> '') and (UpperCh(S) <> S);
end;

function ResolveFamily(R: TTxRasterizer; const Family: string): string;
begin
  if (Family <> '') and R.HasFont(Family) then Result := Family
  else
  begin
    if Family <> '' then NoteMissing(Family);
    Result := TextFallbackFamily;
  end;
end;

type
  TTxMetricCache = record
    Family: string;
    Bold, Italic: Boolean;
    Size: Single;
    Asc, Desc: Single;
  end;

function LayoutText(M: TTxModel; R: TTxRasterizer; Scale: Single): TTxFlow;
var
  Flow: TTxFlow;
  N, I, K, P, PStart, PStop, LineStart, LastBreak, LineCount, G0: Integer;
  Glyphs: TTxGlyphArray;
  NG: Integer;
  St: TTxStyle;
  F: TTxFont;
  Ch, Disp: UnicodeString;
  Sz, X, Avail, W, Y, Lead, MaxLead, Asc, Desc, A, D, Extra, Gap: Single;
  Para: TTxPara;
  First, AnyLine: Boolean;
  Cache: TTxMetricCache;
  NSpaces, J, Fam: Integer;
  BoxW: Single;

  procedure GetMetrics(const AF: TTxFont; out AA, AD: Single);
  begin
    if (AF.Family = Cache.Family) and (AF.Bold = Cache.Bold) and (AF.Italic = Cache.Italic) and
      (AF.Size = Cache.Size) then
    begin
      AA := Cache.Asc;
      AD := Cache.Desc;
      Exit;
    end;
    R.Metrics(AF, AA, AD);
    Cache.Family := AF.Family;
    Cache.Bold := AF.Bold;
    Cache.Italic := AF.Italic;
    Cache.Size := AF.Size;
    Cache.Asc := AA;
    Cache.Desc := AD;
  end;

  procedure AddLine(GFirst, GCount, CStart, CStop, PIdx: Integer);
  begin
    SetLength(Flow.Lines, LineCount + 1);
    Flow.Lines[LineCount].FirstGlyph := GFirst;
    Flow.Lines[LineCount].GlyphCount := GCount;
    Flow.Lines[LineCount].Start := CStart;
    Flow.Lines[LineCount].Stop := CStop;
    Flow.Lines[LineCount].Para := PIdx;
    Inc(LineCount);
  end;

begin
  Flow := TTxFlow.Create;
  Flow.Scale := Scale;
  Result := Flow;
  M.Normalize;
  N := Length(M.Text);
  Flow.TextLen := N;
  Cache.Family := #0;
  (* 1. glyphs *)
  SetLength(Glyphs, N);
  NG := 0;
  I := 1;
  while I <= N do
  begin
    St := M.StyleAt(I - 1);
    Ch := M.Text[I];
    K := 1;
    if (Ord(M.Text[I]) >= $D800) and (Ord(M.Text[I]) <= $DBFF) and (I < N) and
      (Ord(M.Text[I + 1]) >= $DC00) and (Ord(M.Text[I + 1]) <= $DFFF) then
    begin
      Ch := Copy(M.Text, I, 2);
      K := 2;
    end;
    Sz := St.Size * Scale;
    Disp := Ch;
    if St.Caps = tcAllCaps then Disp := UpperCh(Ch)
    else if St.Caps = tcSmallCaps then
    begin
      if IsLowerCh(Ch) then Sz := Sz * 0.7;
      Disp := UpperCh(Ch);
    end;
    F.Family := ResolveFamily(R, St.Family);
    F.Bold := St.Bold;
    F.Italic := St.Italic;
    F.Size := Sz;
    Glyphs[NG].Index := I - 1;
    Glyphs[NG].Count := K;
    Glyphs[NG].Ch := Disp;
    Glyphs[NG].Font := F;
    Glyphs[NG].Run := M.RunIndexAt(I - 1);
    Glyphs[NG].Shift := St.BaselineShift * Scale;
    Glyphs[NG].Brk := Ch = #13;
    Glyphs[NG].Space := (Ch = ' ') or (Ch = #9) or (Ch = #$3000) or (Ch = #$A0);
    if Glyphs[NG].Brk then Glyphs[NG].Adv := 0
    else if Ch = #9 then Glyphs[NG].Adv := R.Advance(F, ' ') * 4
    else Glyphs[NG].Adv := R.Advance(F, Disp) + St.Tracking / 1000 * St.Size * Scale;
    Glyphs[NG].X := 0;
    Inc(NG);
    Inc(I, K);
  end;
  SetLength(Glyphs, NG);
  (* 2. lines *)
  LineCount := 0;
  if M.IsBox then BoxW := (M.BoxR - M.BoxL) * Scale else BoxW := 0;
  G0 := 0;
  for P := 0 to M.ParaCount - 1 do
  begin
    M.ParaRange(P, PStart, PStop);
    Para := M.Paras[Min(P, High(M.Paras))];
    (* glyphs of the paragraph: G0 .. *)
    K := G0;
    while (K < NG) and (Glyphs[K].Index < PStop) do Inc(K);
    (* K = first glyph of the next paragraph *)
    First := True;
    LineStart := G0;
    if G0 >= K then
    begin
      (* empty last paragraph *)
      AddLine(G0, 0, PStart, PStop, P);
    end
    else
      while LineStart < K do
      begin
        if M.IsBox then
        begin
          Avail := BoxW - (Para.StartIndent + Para.EndIndent) * Scale;
          if First then Avail := Avail - Para.FirstIndent * Scale;
        end
        else Avail := 1E30;
        X := 0;
        LastBreak := -1;
        J := LineStart;
        while J < K do
        begin
          if Glyphs[J].Brk then
          begin
            Inc(J);
            Break;
          end;
          if (not Glyphs[J].Space) and (X + Glyphs[J].Adv > Avail) and (J > LineStart) then
          begin
            if LastBreak > LineStart then J := LastBreak;
            Break;
          end;
          X := X + Glyphs[J].Adv;
          Inc(J);
          if Glyphs[J - 1].Space and ((J >= K) or not Glyphs[J].Space) then LastBreak := J;
        end;
        if J <= LineStart then J := LineStart + 1;
        if J < K then
          AddLine(LineStart, J - LineStart, Glyphs[LineStart].Index, Glyphs[J].Index, P)
        else
          AddLine(LineStart, J - LineStart, Glyphs[LineStart].Index, PStop, P);
        LineStart := J;
        First := False;
      end;
    G0 := K;
  end;
  if LineCount = 0 then AddLine(0, 0, 0, 0, 0);
  (* 3. vertical metrics and positions *)
  Y := 0;
  AnyLine := False;

  for I := 0 to LineCount - 1 do
  begin
    Para := M.Paras[Min(Flow.Lines[I].Para, High(M.Paras))];
    Asc := 0;
    Desc := 0;
    MaxLead := 0;
    if Flow.Lines[I].GlyphCount = 0 then
    begin
      (* an empty line: the style typed there *)
      St := M.TypingStyleAt(Flow.Lines[I].Start);
      F.Family := ResolveFamily(R, St.Family);
      F.Bold := St.Bold;
      F.Italic := St.Italic;
      F.Size := St.Size * Scale;
      GetMetrics(F, Asc, Desc);
      if St.AutoLeading then MaxLead := Para.AutoLeadFactor * St.Size * Scale
      else MaxLead := St.Leading * Scale;
    end;
    for J := Flow.Lines[I].FirstGlyph to Flow.Lines[I].FirstGlyph + Flow.Lines[I].GlyphCount - 1 do
    begin
      GetMetrics(Glyphs[J].Font, A, D);
      St := M.Runs[Glyphs[J].Run].Style;
      if St.AutoLeading then Lead := Para.AutoLeadFactor * St.Size * Scale
      else Lead := St.Leading * Scale;
      if A + Glyphs[J].Shift > Asc then Asc := A + Glyphs[J].Shift;
      if D - Glyphs[J].Shift > Desc then Desc := D - Glyphs[J].Shift;
      if Lead > MaxLead then MaxLead := Lead;
    end;
    Flow.Lines[I].Ascent := Asc;
    Flow.Lines[I].Descent := Desc;
    Gap := 0;
    if (I > 0) and (Flow.Lines[I].Para <> Flow.Lines[I - 1].Para) then
      Gap := (M.Paras[Min(Flow.Lines[I - 1].Para, High(M.Paras))].SpaceAfter + Para.SpaceBefore) * Scale;
    if not AnyLine then
    begin
      if M.IsBox then Y := M.BoxT * Scale + Asc + Para.SpaceBefore * Scale
      else Y := 0;
      AnyLine := True;
    end
    else
      Y := Y + MaxLead + Gap;
    Flow.Lines[I].Baseline := Y;
  end;
  (* 4. horizontal positions *)
  for I := 0 to LineCount - 1 do
  begin
    Para := M.Paras[Min(Flow.Lines[I].Para, High(M.Paras))];
    First := (I = 0) or (Flow.Lines[I - 1].Para <> Flow.Lines[I].Para);
    (* content width without hanging spaces / break *)
    W := 0;
    NSpaces := 0;
    K := Flow.Lines[I].FirstGlyph + Flow.Lines[I].GlyphCount - 1;
    while (K >= Flow.Lines[I].FirstGlyph) and (Glyphs[K].Space or Glyphs[K].Brk) do Dec(K);
    for J := Flow.Lines[I].FirstGlyph to K do
    begin
      W := W + Glyphs[J].Adv;
      if Glyphs[J].Space then Inc(NSpaces);
    end;
    Flow.Lines[I].Width := W;
    Extra := 0;
    if M.IsBox then
    begin
      Avail := BoxW - (Para.StartIndent + Para.EndIndent) * Scale;
      if First then Avail := Avail - Para.FirstIndent * Scale;
      X := M.BoxL * Scale + Para.StartIndent * Scale;
      if First then X := X + Para.FirstIndent * Scale;
      (* the last line of a paragraph ends with a break or the text *)
      Fam := Ord(Para.Align);
      if (Para.Align >= tjJustifyLeft) and ((I = LineCount - 1) or (Flow.Lines[I + 1].Para <> Flow.Lines[I].Para)) then
      begin
        case Para.Align of
          tjJustifyLeft: Fam := Ord(tjLeft);
          tjJustifyRight: Fam := Ord(tjRight);
          tjJustifyCenter: Fam := Ord(tjCenter);
        else
          Fam := Ord(tjJustifyAll);
        end;
      end;
      case TTxJustify(Fam) of
        tjRight: X := X + (Avail - W);
        tjCenter: X := X + (Avail - W) / 2;
        tjLeft: ;
      else
        if (NSpaces > 0) and (Avail > W) then Extra := (Avail - W) / NSpaces;
      end;
    end
    else
    begin
      X := Para.StartIndent * Scale;
      if First then X := X + Para.FirstIndent * Scale;
      case Para.Align of
        tjRight, tjJustifyRight: X := -W - Para.EndIndent * Scale;
        tjCenter, tjJustifyCenter: X := X - W / 2;
      end;
    end;
    Flow.Lines[I].X0 := X;
    for J := Flow.Lines[I].FirstGlyph to Flow.Lines[I].FirstGlyph + Flow.Lines[I].GlyphCount - 1 do
    begin
      Glyphs[J].X := X;
      Glyphs[J].Line := I;
      if Glyphs[J].Space and (J <= K) then
      begin
        Glyphs[J].Adv := Glyphs[J].Adv + Extra;
      end;
      X := X + Glyphs[J].Adv;
    end;
    if Extra > 0 then Flow.Lines[I].Width := W + Extra * NSpaces;
  end;
  Flow.Glyphs := Glyphs;
end;

{ TTxFlow }

function TTxFlow.LineOfIndex(Index: Integer): Integer;
var
  I: Integer;
begin
  Result := High(Lines);
  for I := 0 to High(Lines) do
    if (Index >= Lines[I].Start) and (Index < Lines[I].Stop) then
    begin
      Result := I;
      Exit;
    end;
  (* Index = TextLen, or the empty last paragraph *)
  for I := High(Lines) downto 0 do
    if Index >= Lines[I].Start then
    begin
      Result := I;
      Exit;
    end;
  if Result < 0 then Result := 0;
end;

function TTxFlow.CaretPos(Index: Integer; out X, Top, Bottom: Single): Integer;
var
  L, J: Integer;
begin
  X := 0;
  Top := 0;
  Bottom := 0;
  Result := 0;
  if Length(Lines) = 0 then Exit;
  L := LineOfIndex(Index);
  Result := L;
  X := Lines[L].X0;
  Top := Lines[L].Baseline - Lines[L].Ascent;
  Bottom := Lines[L].Baseline + Lines[L].Descent;
  for J := Lines[L].FirstGlyph to Lines[L].FirstGlyph + Lines[L].GlyphCount - 1 do
  begin
    if Glyphs[J].Index >= Index then
    begin
      X := Glyphs[J].X;
      Exit;
    end;
    X := Glyphs[J].X + Glyphs[J].Adv;
  end;
end;

function TTxFlow.LineStartIndex(L: Integer): Integer;
begin
  if (L < 0) or (L > High(Lines)) then Result := 0 else Result := Lines[L].Start;
end;

function TTxFlow.LineEndIndex(L: Integer): Integer;
var
  J: Integer;
begin
  Result := 0;
  if (L < 0) or (L > High(Lines)) then Exit;
  J := Lines[L].FirstGlyph + Lines[L].GlyphCount - 1;
  if (J >= Lines[L].FirstGlyph) and Glyphs[J].Brk then Result := Glyphs[J].Index
  else if L < High(Lines) then
  begin
    (* a wrapped line: before its hanging space *)
    if (J >= Lines[L].FirstGlyph) and Glyphs[J].Space then Result := Glyphs[J].Index
    else Result := Lines[L].Stop;
  end
  else Result := TextLen;
end;

function TTxFlow.HitTest(X, Y: Single): Integer;
var
  I, L, J: Integer;
  Best, D, Mid: Single;
begin
  Result := 0;
  if Length(Lines) = 0 then Exit;
  L := 0;
  Best := 1E30;
  for I := 0 to High(Lines) do
  begin
    if (Y >= Lines[I].Baseline - Lines[I].Ascent) and (Y <= Lines[I].Baseline + Lines[I].Descent) then
    begin
      L := I;
      Break;
    end;
    Mid := Lines[I].Baseline + (Lines[I].Descent - Lines[I].Ascent) / 2;
    D := Abs(Y - Mid);
    if D < Best then
    begin
      Best := D;
      L := I;
    end;
  end;
  for J := Lines[L].FirstGlyph to Lines[L].FirstGlyph + Lines[L].GlyphCount - 1 do
  begin
    if Glyphs[J].Brk then
    begin
      Result := Glyphs[J].Index;
      Exit;
    end;
    if X < Glyphs[J].X + Glyphs[J].Adv / 2 then
    begin
      Result := Glyphs[J].Index;
      Exit;
    end;
  end;
  Result := LineEndIndex(L);
end;

function TTxFlow.LineMove(Index, Dir: Integer; X: Single): Integer;
var
  L: Integer;
begin
  L := LineOfIndex(Index) + Dir;
  if L < 0 then
  begin
    Result := 0;
    Exit;
  end;
  if L > High(Lines) then
  begin
    Result := TextLen;
    Exit;
  end;
  Result := HitTest(X, Lines[L].Baseline);
end;

function TTxFlow.Bounds(out L, T, R, B: Single): Boolean;
var
  I: Integer;
begin
  Result := Length(Lines) > 0;
  L := 0;
  T := 0;
  R := 0;
  B := 0;
  for I := 0 to High(Lines) do
  begin
    if I = 0 then
    begin
      L := Lines[I].X0;
      R := Lines[I].X0 + Lines[I].Width;
      T := Lines[I].Baseline - Lines[I].Ascent;
      B := Lines[I].Baseline + Lines[I].Descent;
    end
    else
    begin
      L := Min(L, Lines[I].X0);
      R := Max(R, Lines[I].X0 + Lines[I].Width);
      T := Min(T, Lines[I].Baseline - Lines[I].Ascent);
      B := Max(B, Lines[I].Baseline + Lines[I].Descent);
    end;
  end;
end;

(* ====================================================================== *)
(* rendering                                                               *)
(* ====================================================================== *)

procedure TxToDoc(M: TTxModel; X, Y: Double; out DX, DY: Double);
begin
  DX := M.XX * X + M.YX * Y + M.TX;
  DY := M.XY * X + M.YY * Y + M.TY;
end;

procedure TxFromDoc(M: TTxModel; DX, DY: Double; out X, Y: Double);
var
  Det, A, B: Double;
begin
  Det := M.XX * M.YY - M.XY * M.YX;
  if Abs(Det) < 1e-12 then
  begin
    X := DX - M.TX;
    Y := DY - M.TY;
    Exit;
  end;
  A := DX - M.TX;
  B := DY - M.TY;
  X := (M.YY * A - M.YX * B) / Det;
  Y := (-M.XY * A + M.XX * B) / Det;
end;

(* paints Color with coverage Cov (at BX, BY in Dest) over Dest *)
procedure CompositeCoverage(Dest, Cov: TRaster; BX, BY: Integer; const Color: TPixel; Mono: Boolean);
var
  X, Y, DX, DY, A, SA, DA, OA: Integer;
  P: PPixel;
  C: Byte;
begin
  for Y := 0 to Cov.Height - 1 do
  begin
    DY := BY + Y;
    if (DY < 0) or (DY >= Dest.Height) then Continue;
    for X := 0 to Cov.Width - 1 do
    begin
      DX := BX + X;
      if (DX < 0) or (DX >= Dest.Width) then Continue;
      C := Cov.PixelPtr(X, Y)^.A;
      if Mono then
      begin
        if C >= 128 then C := 255 else C := 0;
      end;
      if C = 0 then Continue;
      SA := (C * Color.A + 127) div 255;
      if SA = 0 then Continue;
      P := Dest.PixelPtr(DX, DY);
      DA := P^.A;
      if (DA = 0) or (SA = 255) then
      begin
        P^.R := Color.R;
        P^.G := Color.G;
        P^.B := Color.B;
        P^.A := SA;
        Continue;
      end;
      (* straight-alpha "over" *)
      A := DA * (255 - SA);  (* x255 *)
      OA := SA * 255 + A;     (* x255 *)
      P^.R := (Color.R * SA * 255 + P^.R * A + OA div 2) div OA;
      P^.G := (Color.G * SA * 255 + P^.G * A + OA div 2) div OA;
      P^.B := (Color.B * SA * 255 + P^.B * A + OA div 2) div OA;
      P^.A := (OA + 127) div 255;
    end;
  end;
end;

(* draws the glyphs of Flow into Dest, render space + (OX, OY) = Dest pixels *)
procedure DrawFlow(M: TTxModel; R: TTxRasterizer; Flow: TTxFlow; Dest: TRaster; OX, OY: Single);
var
  L, J, J0, J1, K: Integer;
  G: TTxDrawGlyphs;
  Cov: TRaster;
  BX0, BY0, BX1, BY1: Integer;
  Asc, Desc, Pad, X0, X1, Base, Th, UY: Single;
  St: TTxStyle;
  F: TTxFont;
  Mono: Boolean;
begin
  Mono := M.AntiAlias = taNone;
  for L := 0 to High(Flow.Lines) do
  begin
    J := Flow.Lines[L].FirstGlyph;
    J1 := J + Flow.Lines[L].GlyphCount;
    while J < J1 do
    begin
      (* a segment: same run and font *)
      J0 := J;
      while (J < J1) and (Flow.Glyphs[J].Run = Flow.Glyphs[J0].Run) and
        (Flow.Glyphs[J].Font.Size = Flow.Glyphs[J0].Font.Size) do Inc(J);
      F := Flow.Glyphs[J0].Font;
      St := M.Runs[Flow.Glyphs[J0].Run].Style;
      R.Metrics(F, Asc, Desc);
      Pad := F.Size * 0.35 + 2;
      X0 := Flow.Glyphs[J0].X;
      X1 := Flow.Glyphs[J - 1].X + Flow.Glyphs[J - 1].Adv;
      Base := Flow.Lines[L].Baseline - Flow.Glyphs[J0].Shift;
      BX0 := Floor(X0 + OX - Pad);
      BX1 := Ceil(X1 + OX + Pad);
      BY0 := Floor(Base + OY - Asc - Pad);
      BY1 := Ceil(Base + OY + Desc + Pad);
      if BX0 < 0 then BX0 := 0;
      if BY0 < 0 then BY0 := 0;
      if BX1 > Dest.Width then BX1 := Dest.Width;
      if BY1 > Dest.Height then BY1 := Dest.Height;
      if (BX1 <= BX0) or (BY1 <= BY0) then Continue;
      Cov := TRaster.Create(BX1 - BX0, BY1 - BY0);
      try
        Cov.Clear(MakePixel(0, 0, 0, 0));
        SetLength(G, 0);
        for K := J0 to J - 1 do
        begin
          if Flow.Glyphs[K].Brk then Continue;
          SetLength(G, Length(G) + 1);
          G[High(G)].Ch := Flow.Glyphs[K].Ch;
          G[High(G)].X := Flow.Glyphs[K].X + OX - BX0;
          G[High(G)].Y := Base + OY - BY0;
        end;
        if Length(G) > 0 then R.DrawGlyphs(F, G, Cov);
        Th := Max(1, F.Size * 0.06);
        if St.Underline then
        begin
          UY := Base + OY - BY0 + F.Size * 0.1;
          CovBox(Cov, X0 + OX - BX0, UY, X1 + OX - BX0, UY + Th);
        end;
        if St.Strike then
        begin
          UY := Base + OY - BY0 - F.Size * 0.3;
          CovBox(Cov, X0 + OX - BX0, UY - Th / 2, X1 + OX - BX0, UY + Th / 2);
        end;
        CompositeCoverage(Dest, Cov, BX0, BY0, St.Color, Mono);
      finally
        Cov.Free;
      end;
    end;
  end;
end;

(* the ink box of the flow in render space, with room for overhangs *)
procedure FlowInkBox(M: TTxModel; R: TTxRasterizer; Flow: TTxFlow; out L, T, Rt, B: Single);
var
  I, J: Integer;
  Pad, X0, X1: Single;
  Any: Boolean;
begin
  Any := False;
  L := 0;
  T := 0;
  Rt := 0;
  B := 0;
  for I := 0 to High(Flow.Lines) do
  begin
    if Flow.Lines[I].GlyphCount = 0 then Continue;
    Pad := 0;
    X0 := 1E30;
    X1 := -1E30;
    for J := Flow.Lines[I].FirstGlyph to Flow.Lines[I].FirstGlyph + Flow.Lines[I].GlyphCount - 1 do
    begin
      if Flow.Glyphs[J].Font.Size * 0.35 + 2 > Pad then Pad := Flow.Glyphs[J].Font.Size * 0.35 + 2;
      X0 := Min(X0, Flow.Glyphs[J].X);
      X1 := Max(X1, Flow.Glyphs[J].X + Flow.Glyphs[J].Adv);
    end;
    if not Any then
    begin
      L := X0 - Pad;
      Rt := X1 + Pad;
      T := Flow.Lines[I].Baseline - Flow.Lines[I].Ascent - Pad;
      B := Flow.Lines[I].Baseline + Flow.Lines[I].Descent + Pad;
      Any := True;
    end
    else
    begin
      L := Min(L, X0 - Pad);
      Rt := Max(Rt, X1 + Pad);
      T := Min(T, Flow.Lines[I].Baseline - Flow.Lines[I].Ascent - Pad);
      B := Max(B, Flow.Lines[I].Baseline + Flow.Lines[I].Descent + Pad);
    end;
  end;
end;

(* trims fully transparent borders; returns the offsets removed *)
procedure TrimRaster(var R: TRaster; out DX, DY: Integer);
var
  X, Y, X0, Y0, X1, Y1: Integer;
  T: TRaster;
begin
  DX := 0;
  DY := 0;
  X0 := R.Width;
  Y0 := R.Height;
  X1 := -1;
  Y1 := -1;
  for Y := 0 to R.Height - 1 do
    for X := 0 to R.Width - 1 do
      if R.PixelPtr(X, Y)^.A <> 0 then
      begin
        if X < X0 then X0 := X;
        if X > X1 then X1 := X;
        if Y < Y0 then Y0 := Y;
        if Y > Y1 then Y1 := Y;
      end;
  if X1 < 0 then
  begin
    R.Free;
    R := TRaster.Create(1, 1);
    R.Clear(MakePixel(0, 0, 0, 0));
    Exit;
  end;
  if (X0 = 0) and (Y0 = 0) and (X1 = R.Width - 1) and (Y1 = R.Height - 1) then Exit;
  T := TRaster.Create(X1 - X0 + 1, Y1 - Y0 + 1);
  T.CopyRect(R, IntRect(X0, Y0, X1 + 1, Y1 + 1), 0, 0);
  R.Free;
  R := T;
  DX := X0;
  DY := Y0;
end;

function RenderTextModel(M: TTxModel; R: TTxRasterizer; out ALeft, ATop: Integer): TRaster;
var
  S: Double;
  A, B, C, D, Det, IA, IB, IC, ID: Double;
  Flow: TTxFlow;
  L, T, Rt, Bt: Single;
  W, H, IL, IT, X, Y, DX, DY, X0, Y0, X1, Y1, K: Integer;
  I: TRaster;
  Cx, Cy, Qx, Qy, FX, FY, Px, Py: Double;
  Q: TPixel;
  Direct: Boolean;
  Sx, Sy: array[0..3] of Double;
  P00, P10, P01, P11: TPixel;
  WX, WY, W00, W10, W01, W11, SumA, SR, SG, SB: Double;

  function Px4(XI, YI: Integer): TPixel;
  begin
    if (XI < 0) or (YI < 0) or (XI >= I.Width) or (YI >= I.Height) then
      Result := MakePixel(0, 0, 0, 0)
    else Result := I.PixelPtr(XI, YI)^;
  end;

begin
  if R = nil then R := ActiveRasterizer;
  S := M.Scale;
  A := M.XX / S;
  B := M.XY / S;
  C := M.YX / S;
  D := M.YY / S;
  Direct := (Abs(A - 1) < 1e-4) and (Abs(D - 1) < 1e-4) and (Abs(B) < 1e-4) and (Abs(C) < 1e-4);
  Flow := LayoutText(M, R, S);
  try
    FlowInkBox(M, R, Flow, L, T, Rt, Bt);
    if (Rt <= L) or (Bt <= T) then
    begin
      Result := TRaster.Create(1, 1);
      Result.Clear(MakePixel(0, 0, 0, 0));
      ALeft := Round(M.TX);
      ATop := Round(M.TY);
      Exit;
    end;
    if Direct then
    begin
      ALeft := Floor(M.TX + L);
      ATop := Floor(M.TY + T);
      W := Ceil(M.TX + Rt) - ALeft;
      H := Ceil(M.TY + Bt) - ATop;
      Result := TRaster.Create(Max(1, W), Max(1, H));
      Result.Clear(MakePixel(0, 0, 0, 0));
      DrawFlow(M, R, Flow, Result, M.TX - ALeft, M.TY - ATop);
    end
    else
    begin
      IL := Floor(L);
      IT := Floor(T);
      I := TRaster.Create(Max(1, Ceil(Rt) - IL), Max(1, Ceil(Bt) - IT));
      try
        I.Clear(MakePixel(0, 0, 0, 0));
        DrawFlow(M, R, Flow, I, -IL, -IT);
        (* corners in the document *)
        for K := 0 to 3 do
        begin
          if (K and 1) = 0 then Cx := IL else Cx := IL + I.Width;
          if (K and 2) = 0 then Cy := IT else Cy := IT + I.Height;
          Sx[K] := A * Cx + C * Cy + M.TX;
          Sy[K] := B * Cx + D * Cy + M.TY;
        end;
        X0 := Floor(Min(Min(Sx[0], Sx[1]), Min(Sx[2], Sx[3])));
        Y0 := Floor(Min(Min(Sy[0], Sy[1]), Min(Sy[2], Sy[3])));
        X1 := Ceil(Max(Max(Sx[0], Sx[1]), Max(Sx[2], Sx[3])));
        Y1 := Ceil(Max(Max(Sy[0], Sy[1]), Max(Sy[2], Sy[3])));
        ALeft := X0;
        ATop := Y0;
        Result := TRaster.Create(Max(1, X1 - X0), Max(1, Y1 - Y0));
        Result.Clear(MakePixel(0, 0, 0, 0));
        Det := A * D - B * C;
        if Abs(Det) < 1e-12 then Det := 1;
        IA := D / Det;
        IB := -B / Det;
        IC := -C / Det;
        ID := A / Det;
        for Y := 0 to Result.Height - 1 do
          for X := 0 to Result.Width - 1 do
          begin
            Px := X0 + X + 0.5 - M.TX;
            Py := Y0 + Y + 0.5 - M.TY;
            (* q = Rinv p *)
            Qx := IA * Px + IC * Py;
            Qy := IB * Px + ID * Py;
            FX := Qx - IL - 0.5;
            FY := Qy - IT - 0.5;
            DX := Floor(FX);
            DY := Floor(FY);
            if (DX < -1) or (DY < -1) or (DX >= I.Width) or (DY >= I.Height) then Continue;
            WX := FX - DX;
            WY := FY - DY;
            P00 := Px4(DX, DY);
            P10 := Px4(DX + 1, DY);
            P01 := Px4(DX, DY + 1);
            P11 := Px4(DX + 1, DY + 1);
            W00 := (1 - WX) * (1 - WY) * P00.A;
            W10 := WX * (1 - WY) * P10.A;
            W01 := (1 - WX) * WY * P01.A;
            W11 := WX * WY * P11.A;
            SumA := W00 + W10 + W01 + W11;
            if SumA < 0.5 then Continue;
            SR := (W00 * P00.R + W10 * P10.R + W01 * P01.R + W11 * P11.R) / SumA;
            SG := (W00 * P00.G + W10 * P10.G + W01 * P01.G + W11 * P11.G) / SumA;
            SB := (W00 * P00.B + W10 * P10.B + W01 * P01.B + W11 * P11.B) / SumA;
            Q.R := Round(SR);
            Q.G := Round(SG);
            Q.B := Round(SB);
            Q.A := Min(255, Round(SumA));
            Result.PixelPtr(X, Y)^ := Q;
          end;
      finally
        I.Free;
      end;
    end;
    TrimRaster(Result, DX, DY);
    if (Result.Width = 1) and (Result.Height = 1) and (Result.PixelPtr(0, 0)^.A = 0) then
    begin
      ALeft := Round(M.TX);
      ATop := Round(M.TY);
    end
    else
    begin
      Inc(ALeft, DX);
      Inc(ATop, DY);
    end;
  finally
    Flow.Free;
  end;
end;

(* ====================================================================== *)
(* TImgTextObject                                                          *)
(* ====================================================================== *)

function RasterSignature(R: TRaster): Cardinal;
var
  H: Cardinal;
  I, N: Integer;
  P: PByte;
begin
  H := 2166136261;
  N := R.Width * R.Height * 4;
  if N > 0 then
  begin
    P := PByte(R.PixelPtr(0, 0));
    for I := 0 to N - 1 do
    begin
      H := (H xor P^) * 16777619;
      Inc(P);
    end;
  end;
  H := (H xor Cardinal(R.Width)) * 16777619;
  H := (H xor Cardinal(R.Height)) * 16777619;
  Result := H;
end;

constructor TImgTextObject.CreateText(const AName: string; AModel: TTxModel);
begin
  inherited Create(AName, 0, 0);
  if AModel = nil then AModel := TTxModel.Create;
  Model := AModel;
  PsdKind := 1; (* the objects panel's text badge (ImgPsdLayers.PsdKindText) *)
end;

destructor TImgTextObject.Destroy;
begin
  Model.Free;
  inherited;
end;

function TImgTextObject.Clone: TImgObject;
var
  O: TImgTextObject;
begin
  O := TImgTextObject.CreateText(Name, Model.Clone);
  O.Raster.Assign(Raster);
  O.Left := Left;
  O.Top := Top;
  O.Opacity := Opacity;
  O.Visible := Visible;
  O.Locked := Locked;
  O.BlendMode := BlendMode;
  if Hi <> nil then O.Hi := Hi.CloneHi;
  O.CopyLayerProps(Self);
  O.RenderSig := RenderSig;
  O.RenderLeft := RenderLeft;
  O.RenderTop := RenderTop;
  O.FromPsd := FromPsd;
  O.Rendered := Rendered;
  Result := O;
end;

procedure TImgTextObject.SyncPosition;
begin
  if (Left <> RenderLeft) or (Top <> RenderTop) then
  begin
    Model.TX := Model.TX + (Left - RenderLeft);
    Model.TY := Model.TY + (Top - RenderTop);
    RenderLeft := Left;
    RenderTop := Top;
  end;
end;

function TImgTextObject.IsStale: Boolean;
begin
  Result := RasterSignature(Raster) <> RenderSig;
end;

procedure TImgTextObject.Seal;
begin
  RenderSig := RasterSignature(Raster);
  RenderLeft := Left;
  RenderTop := Top;
end;

procedure TImgTextObject.Render(Rasterizer: TTxRasterizer);
var
  R: TRaster;
  L, T: Integer;
begin
  SyncPosition;
  if Rasterizer = nil then Rasterizer := ActiveRasterizer;
  R := RenderTextModel(Model, Rasterizer, L, T);
  Raster.Free;
  Raster := R;
  Left := L;
  Top := T;
  if Hi <> nil then
  begin
    Hi.Free;
    Hi := HiRasterClass.Create(Raster.Width, Raster.Height);
    Hi.FromRaster(Raster);
  end;
  Rendered := True;
  PsdKind := 1;
  Seal;
  if Assigned(TextRenderedHook) then TextRenderedHook(Self);
end;

function IsTextObject(Obj: TImgObject): Boolean;
begin
  Result := Obj is TImgTextObject;
end;

function TextObjectAt(Doc: TImgDocument; Index: Integer): TImgTextObject;
begin
  Result := nil;
  if (Doc = nil) or (Index < 0) or (Index >= Doc.Count) then Exit;
  if Doc[Index] is TImgTextObject then Result := TImgTextObject(Doc[Index]);
end;

function TextObjectIndexAt(Doc: TImgDocument; X, Y: Double): Integer;
var
  I: Integer;
  O: TImgObject;
  TX, TY: Double;
  F: TTxFlow;
  L, T, R, B: Single;
begin
  Result := -1;
  if Doc = nil then Exit;
  for I := Doc.Count - 1 downto 0 do
  begin
    O := Doc[I];
    if not (O is TImgTextObject) or not O.Visible then Continue;
    if (X >= O.Left - 2) and (Y >= O.Top - 2) and (X < O.Left + O.Raster.Width + 2) and
      (Y < O.Top + O.Raster.Height + 2) then
    begin
      Result := I;
      Exit;
    end;
    (* the box of paragraph text / the line boxes *)
    TImgTextObject(O).SyncPosition;
    TxFromDoc(TImgTextObject(O).Model, X, Y, TX, TY);
    if TImgTextObject(O).Model.IsBox then
    begin
      with TImgTextObject(O).Model do
        if (TX >= BoxL) and (TX <= BoxR) and (TY >= BoxT) and (TY <= BoxB) then
        begin
          Result := I;
          Exit;
        end;
    end
    else
    begin
      F := LayoutText(TImgTextObject(O).Model, ActiveRasterizer, 1);
      try
        if F.Bounds(L, T, R, B) and (TX >= L - 4) and (TX <= R + 4) and (TY >= T) and (TY <= B) then
        begin
          Result := I;
          Exit;
        end;
      finally
        F.Free;
      end;
    end;
  end;
end;

function MakeTextObject(Doc: TImgDocument; Index: Integer; AModel: TTxModel): TImgTextObject;
var
  Old: TImgObject;
begin
  Result := nil;
  if (Doc = nil) or (Index < 0) or (Index >= Doc.Count) then
  begin
    AModel.Free;
    Exit;
  end;
  Old := Doc[Index];
  if Old is TImgTextObject then
  begin
    TImgTextObject(Old).Model.Free;
    TImgTextObject(Old).Model := AModel;
    Result := TImgTextObject(Old);
    Result.Seal;
    Exit;
  end;
  Result := TImgTextObject.CreateText(Old.Name, AModel);
  Result.Raster.Free;
  Result.Raster := Old.Raster;
  Old.Raster := TRaster.Create(0, 0);
  Result.Hi := Old.Hi;
  Old.Hi := nil;
  Result.Left := Old.Left;
  Result.Top := Old.Top;
  Result.Opacity := Old.Opacity;
  Result.Visible := Old.Visible;
  Result.Locked := Old.Locked;
  Result.BlendMode := Old.BlendMode;
  Result.Depth := Old.Depth;
  Result.Clipped := Old.Clipped;
  Result.LayerMask := Old.LayerMask;
  Old.LayerMask := nil;
  (* the layer's effects, vector mask and working-space data stay with it *)
  Result.LayerFx := Old.LayerFx;
  Old.LayerFx := nil;
  Result.VecShape := Old.VecShape;
  Old.VecShape := nil;
  Result.WsAdjust := Old.WsAdjust;
  Result.PsdKind := Old.PsdKind;
  if Result.PsdKind = 0 then Result.PsdKind := 1;
  Result.PsdKeep := Old.PsdKeep;
  Result.TextGammaBlend := Old.TextGammaBlend;
  Result.Seal;
  Doc.ReplaceObject(Index, Result);
end;

function ConvertTextToPixels(Doc: TImgDocument; Index: Integer): Boolean;
var
  T: TImgTextObject;
  O: TImgObject;
begin
  Result := False;
  T := TextObjectAt(Doc, Index);
  if T = nil then Exit;
  O := TImgObject.Create(T.Name, 0, 0);
  O.Raster.Free;
  O.Raster := T.Raster;
  T.Raster := TRaster.Create(0, 0);
  O.Hi := T.Hi;
  T.Hi := nil;
  O.Left := T.Left;
  O.Top := T.Top;
  O.Opacity := T.Opacity;
  O.Visible := T.Visible;
  O.Locked := T.Locked;
  O.BlendMode := T.BlendMode;
  O.Depth := T.Depth;
  O.Clipped := T.Clipped;
  O.LayerMask := T.LayerMask;
  T.LayerMask := nil;
  O.TextGammaBlend := T.TextGammaBlend;
  (* the PSD text data no longer describes these pixels *)
  O.PsdKind := 0;
  O.PsdKeep := nil;
  Doc.ReplaceObject(Index, O);
  Result := True;
end;

(* ====================================================================== *)
(* .fxp chunk                                                              *)
(* ====================================================================== *)

procedure PutU32(S: TStream; V: Cardinal);
var
  B: array[0..3] of Byte;
begin
  B[0] := V and $FF;
  B[1] := (V shr 8) and $FF;
  B[2] := (V shr 16) and $FF;
  B[3] := (V shr 24) and $FF;
  S.WriteBuffer(B[0], 4);
end;

function GetU32(const D: TBytes; P: Integer): Cardinal;
begin
  Result := Cardinal(D[P]) or (Cardinal(D[P + 1]) shl 8) or (Cardinal(D[P + 2]) shl 16) or
    (Cardinal(D[P + 3]) shl 24);
end;

procedure SaveTextChunk(Doc: TImgDocument; Data: TStream);
var
  I, N, K: Integer;
  T: TImgTextObject;
  S: string;
  B: TBytes;
  Flags: Byte;
begin
  N := 0;
  for I := 0 to Doc.Count - 1 do
    if Doc[I] is TImgTextObject then Inc(N);
  if N = 0 then Exit;
  PutU32(Data, N);
  for I := 0 to Doc.Count - 1 do
  begin
    if not (Doc[I] is TImgTextObject) then Continue;
    T := TImgTextObject(Doc[I]);
    T.SyncPosition;
    PutU32(Data, I);
    PutU32(Data, T.RenderSig);
    PutU32(Data, Cardinal(T.RenderLeft));
    PutU32(Data, Cardinal(T.RenderTop));
    Flags := 0;
    if T.FromPsd then Flags := Flags or 1;
    if T.Rendered then Flags := Flags or 2;
    Data.WriteBuffer(Flags, 1);
    S := T.Model.ToText;
    SetLength(B, Length(S));
    for K := 1 to Length(S) do B[K - 1] := Byte(Ord(S[K]) and $FF);
    PutU32(Data, Length(B));
    if Length(B) > 0 then Data.WriteBuffer(B[0], Length(B));
  end;
end;

procedure LoadTextChunk(Doc: TImgDocument; const Data: TBytes; Ofs, Len: Integer);
var
  P, E, I, N, Idx, L, K: Integer;
  Sig: Cardinal;
  RL, RT: Integer;
  Flags: Byte;
  S: string;
  M: TTxModel;
  T: TImgTextObject;
begin
  P := Ofs;
  E := Ofs + Len;
  if P + 4 > E then Exit;
  N := Integer(GetU32(Data, P));
  Inc(P, 4);
  for I := 1 to N do
  begin
    if P + 21 > E then Exit;
    Idx := Integer(GetU32(Data, P));
    Sig := GetU32(Data, P + 4);
    RL := Integer(GetU32(Data, P + 8));
    RT := Integer(GetU32(Data, P + 12));
    Flags := Data[P + 16];
    L := Integer(GetU32(Data, P + 17));
    Inc(P, 21);
    if (L < 0) or (P + L > E) then Exit;
    SetLength(S, L);
    for K := 1 to L do S[K] := Char(Data[P + K - 1]);
    Inc(P, L);
    if (Idx < 0) or (Idx >= Doc.Count) or Doc[Idx].IsGroup or Doc[Idx].IsAdjustment then Continue;
    M := TTxModel.Create;
    if not M.FromText(S) then
    begin
      M.Free;
      Continue;
    end;
    T := MakeTextObject(Doc, Idx, M);
    if T = nil then Continue;
    T.RenderSig := Sig;
    T.RenderLeft := RL;
    T.RenderTop := RT;
    T.FromPsd := (Flags and 1) <> 0;
    T.Rendered := (Flags and 2) <> 0;
  end;
end;

initialization
  RegisterFxpChunk(FxpChunkText, SaveTextChunk, LoadTextChunk);
finalization
  FreeAndNil(GBoxRasterizer);
end.
