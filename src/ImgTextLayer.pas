unit ImgTextLayer;

(*
  FMXPaint - live text objects.

  A text object (TImgTextObject) is a layer whose pixels are drawn from a
  text model (TTxModel):
    - the text (UTF-16; paragraphs end with #13, as in Photoshop; text4:
      U+2029 and line feeds become #13, U+2028 (TxLineBreak; Photoshop's
      U+0003) starts a new line in the same paragraph),
    - character runs: font family (and the PostScript name a PSD gave),
      bold, italic, size, colour, tracking (1/1000 em), leading (auto or
      a value), baseline shift, underline, strikethrough, caps, horizontal
      and vertical scale (text3: drawn: the advances and kerning are
      scaled horizontally, the glyphs are drawn at their size and
      resampled about the baseline, the line's ascent and descent follow
      the vertical scale; tracking and leading are not scaled),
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
  text3: the rasterizer may hand out the font's OpenType tables
  (FontTable); kerning then comes from the font's GPOS 'kern' feature or
  kern table, parsed by ImgOtKern (FontKerning). text4: runs of one font,
  direction and script are positioned as HarfBuzz positions them
  (FontPositions: single, pair, contextual and chained adjustments, the
  advances and the placements, which DrawFlow applies); the default
  FontTable reads the tables from the font's file (FontFile, through
  TextFontFileHook, e.g. ImgFontFiles.TxFindFontFile).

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
  SysUtils, Classes, Math, ImgCore, ImgTextWarp, ImgOtKern, ImgTxGrapheme,
  ImgTextShape; (* text15 *)

const
  (* text4: a line break inside a paragraph (Shift+Enter; Photoshop's
     U+0003); paragraphs end with #13 *)
  TxLineBreak = #$2028;

type
  TTxAntiAlias = (taNone, taSharp, taCrisp, taStrong, taSmooth);
  (* textplus: kerning of a run: the font's pairs (Metrics), Optical (drawn
     with the font's pairs too: an approximation) or none ('0') *)
  TTxKernMode = (tkMetrics, tkOptical, tkNone);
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
    HScale, VScale: Single;(* text3: horizontal / vertical glyph scale (1 = 100 %) *)
    KernMode: TTxKernMode; (* textplus *)
    Kern: Integer;         (* textplus: manual kerning after each character, 1/1000 em *)
    (* text15: the font's standard ligatures ('liga', 'clig'; Photoshop's
       Ligatures, on by default) and discretionary ones ('dlig';
       Photoshop's DLigatures / Alternate Ligatures) *)
    Ligatures, DLigatures: Boolean;
    (* text16: the text's language, an OpenType language tag ('SRB ',
       ImgTextShape.TxsOtLangTag; Photoshop's Language), '' = the font's
       default: picks the font's language system ('locl' forms) *)
    Lang: string;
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
    sfBaseline, sfUnderline, sfStrike, sfCaps, sfHScale, sfVScale, sfKernMode, sfKern,
    sfLigatures, (* text15: Ligatures and DLigatures *)
    sfLang);     (* text16 *)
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
    (* textplus: the warp's bend and distortions (-100 .. 100, as Photoshop
       stores them) and its orientation *)
    WarpBend, WarpHDist, WarpVDist: Double;
    WarpVertical: Boolean;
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
    (* textplus: sets the warp (twNone removes it) *)
    procedure SetWarp(Style: TTxWarpStyle; Bend, HDist, VDist: Double; Vertical: Boolean);
    function WarpStyleId: TTxWarpStyle;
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
    Gid: Integer;          (* rtl14: the font's glyph to draw instead of Ch (0 = Ch) *)
  end;
  TTxDrawGlyphs = array of TTxDrawGlyph;

  (* ---- text4: GPOS positioning ---- *)
  TTxStrArray = array of UnicodeString;
  (* a glyph's change from the font's positioning, pixels at the size: the
     advance, and where it is drawn (DY up) *)
  TTxGlyphAdj = record
    DAdv, DX, DY: Single;
  end;
  TTxGlyphAdjArray = array of TTxGlyphAdj;
  (* the font file of a font, for TTxRasterizer.FontFile (Index: the font
     in a collection) *)
  TTxFontFileHook = function(const Family: string; Bold, Italic: Boolean; out Path: string;
    out Index: Integer): Boolean;
  (* ---- end text4 ---- *)

  TTxRasterizer = class
  private
    FOtFonts: TStringList; (* text3: font key -> TOtKern (nil = no tables) *)
    FFontFiles: TStringList; (* text4: font file path -> its bytes (TTxFileBytes) *)
    FOtExtra: TStringList; (* rtl14: font key -> TTxFontExtra (GSUB, outlines) *)
    function OtFont(const F: TTxFont): TObject;
    function OtExtra(const F: TTxFont): TObject;
  public
    destructor Destroy; override;
    function HasFont(const Family: string): Boolean; virtual;
    procedure Metrics(const F: TTxFont; out Ascent, Descent: Single); virtual; abstract;
    function Advance(const F: TTxFont; const Ch: UnicodeString): Single; virtual; abstract;
    (* raises Cov[x, y].A to the glyphs' coverage (0..255) *)
    procedure DrawGlyphs(const F: TTxFont; const G: TTxDrawGlyphs; Cov: TRaster); virtual; abstract;
    (* textplus: the font's kerning between Left and Right (in visual order,
       Left drawn first), pixels at F.Size; 0 = none (the default) *)
    function Kerning(const F: TTxFont; const Left, Right: UnicodeString): Single; virtual;
    (* textplus: True when DrawGlyphs / Advance shape a whole cluster (a
       word of an Indic or South-East Asian script) passed as one glyph *)
    function ShapesClusters: Boolean; virtual;
    (* text3: the raw OpenType table Tag ('GPOS', 'kern', 'cmap', 'head') of
       the font, for the kerning below; False (the default) = not
       available *)
    function FontTable(const F: TTxFont; const Tag: string; out Data: TBytes): Boolean; virtual;
    (* text3: the kerning of the pair (logical order: First, then Second)
       from the font's GPOS 'kern' feature or kern table (ImgOtKern),
       pixels at F.Size; False when the font's tables are not available *)
    function FontKerning(const F: TTxFont; const First, Second: UnicodeString; out Value: Single): Boolean;
    (* text4: the font's positioning of a run of glyphs in logical order
       (one character, or a surrogate pair, each; one script and
       direction) from its GPOS 'kern' feature (single, pair, contextual
       and chained contextual adjustments, both glyphs' value records) or
       kern table; text12: and the other GPOS features (cursive and mark
       attachment, dist, abvm, blwm; a glyph's own combining marks are
       drawn with it by the rasterizer); Lang: an OpenType language tag
       ('' = the script's default); False when the font's tables are not
       available *)
    function FontPositions(const F: TTxFont; const Chars: TTxStrArray; const Lang: string;
      out Adj: TTxGlyphAdjArray): Boolean;
    (* text13: 1 when the font has a glyph for the code point C, 0 when it
       has not, -1 when its tables are not available *)
    function FontHasChar(const F: TTxFont; C: Cardinal): Integer;
    (* text13: True when the font's GPOS positions the marks of the run (a
       base, then its combining marks): it attaches every one, or it has
       mark attachment for the script (a mark it does not attach then
       stays at its pen position, as in HarfBuzz) *)
    function FontAttachesMarks(const F: TTxFont; const Chars: TTxStrArray): Boolean;
    (* ---- rtl14 ---- *)
    (* the font's glyph for C (0 = none or no tables) *)
    function FontGlyphOf(const F: TTxFont; C: Cardinal): Integer;
    (* the lowest character the font maps to glyph G (0 = none) *)
    function FontCharOfGlyph(const F: TTxFont; G: Integer): Cardinal;
    (* the advance of glyph G, pixels at F.Size (hmtx) *)
    function FontGlyphAdvance(const F: TTxFont; G: Integer): Single;
    (* the font's GSUB lookups of the features Feats applied to the glyph
       run Gids (ImgOtGsub: Src, the source character of each glyph;
       Marks, 1 for a mark; LigComps out, the component a mark follows
       in a ligature made here); False when the font has no GSUB *)
    function FontSubstitute(const F: TTxFont; const Script, Feats: string; var Gids, Src, Marks: TOtIntArray;
      out LigComps: TOtIntArray): Boolean;
    (* True when DrawGlyphIds can draw the font's glyphs (TrueType
       outlines available) *)
    function CanDrawGlyphIds(const F: TTxFont): Boolean;
    (* draws the glyphs G by their glyph index (G[i].Gid) into Cov (raises
       the alpha); the default draws the font's TrueType outlines *)
    procedure DrawGlyphIds(const F: TTxFont; const G: TTxDrawGlyphs; Cov: TRaster); virtual;
    (* draws glyphs by character (DrawGlyphs) and by glyph index
       (DrawGlyphIds) *)
    procedure DrawGlyphRun(const F: TTxFont; const G: TTxDrawGlyphs; Cov: TRaster);
    (* FontPositions with glyph indices (Gids[i] > 0 instead of the
       character's glyph), marks, the ligature components marks follow
       and the GPOS features ('' = all of them) *)
    function FontPositionsG(const F: TTxFont; const Chars: TTxStrArray; const Gids, Marks, LigComps: TOtIntArray;
      const Feats, Lang: string; out Adj: TTxGlyphAdjArray): Boolean;
    (* FontAttachesMarks for a glyph run (a base, then marks) *)
    function FontAttachesMarksG(const F: TTxFont; const Script: string; const Gids, LigComps: TOtIntArray): Boolean;
    (* ---- end rtl14 ---- *)
    (* ---- text15 ---- *)
    (* True when the font's tables shape Script (ImgTextShape: GSUB with
       the script's features, GPOS, and outlines to draw the glyphs) *)
    function FontShapesScript(const F: TTxFont; const Script: string): Boolean;
    (* the run Codes (logical order, one script) shaped by the font
       (ImgTextShape.TxsShape; Before / After: the characters around it);
       Upem: the font's units per em. False without the tables *)
    function FontShapeRun(const F: TTxFont; const Codes: TOtCardArray; Before, After: Cardinal;
      const Script: string; Flags: Integer; out G: TTxsGlyphArray; out Upem: Integer;
      const Lang: string = ''): Boolean;
    (* the font's ligatures and contextual alternates over a run of glyphs
       (Gids, logical order): Gids becomes the glyphs, Src the first input
       glyph of each; False when nothing changed or the font has no GSUB *)
    function FontLigatures(const F: TTxFont; const Script: string; Flags: Integer; var Gids, Src: TOtIntArray;
      const Lang: string = ''): Boolean; (* text16: Lang, with its 'locl' forms *)
    (* text16: True when the font has forms ('locl') for the language Lang
       in Script *)
    function FontHasLangForms(const F: TTxFont; const Script, Lang: string): Boolean;
    (* ---- end text15 ---- *)
    (* text4: the file that holds the font (and its index in a
       collection), for the default FontTable; the default asks
       TextFontFileHook (none installed: False) *)
    function FontFile(const F: TTxFont; out Path: string; out Index: Integer): Boolean; virtual;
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
    Space, Brk: Boolean;   (* white space / paragraph end (text4: or line break) *)
    Level: Byte;           (* textplus: bidi level (odd = right to left) *)
    SX, SY: Single;        (* text3: the run's horizontal / vertical scale *)
    OffX, OffY: Single;    (* text4: the font's placement (GPOS), pixels, OffY up *)
    (* rtl14: the font's glyph drawn (GSUB; 0 = Ch's), a mark drawn as a
       glyph of its own (1), the ligature component it follows *)
    Gid: Integer;
    MarkG: Byte;
    LigComp: Integer;
    (* text15: shaped with its run by the font's tables (ImgTextShape):
       the advance and placement are final *)
    Shaped: Boolean;
  end;
  TTxGlyphArray = array of TTxGlyph;

  TTxLine = record
    FirstGlyph, GlyphCount: Integer;
    Start, Stop: Integer;  (* character range, Stop includes the #13 *)
    Para: Integer;
    X0, Width: Single;     (* Width without hanging spaces *)
    Baseline, Ascent, Descent: Single;
    ParaLevel: Byte;       (* textplus: the paragraph's bidi level *)
  end;
  TTxLineArray = array of TTxLine;

  TTxFlow = class
  public
    Glyphs: TTxGlyphArray;
    Lines: TTxLineArray;
    TextLen: Integer;
    Scale: Single;
    (* rtl14: GrBound[i] = a grapheme cluster boundary before unit i
       (0 .. TextLen); the caret stops there *)
    GrBound: TTxBoolArray;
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
    (* textplus: the caret one position to the right (Dir 1) or left (-1)
       on the screen, which in right-to-left text is the logical
       opposite; it continues on the next / previous line *)
    function VisualMove(Index, Dir: Integer): Integer;
    (* textplus: the glyph that holds character Index, -1 = none *)
    function GlyphOfIndex(Index: Integer): Integer;
    (* ---- rtl14 ---- *)
    (* True when the caret may stand before unit Index (a grapheme
       cluster boundary) *)
    function CaretStop(Index: Integer): Boolean;
    (* the next / previous caret stop (beyond TextLen: TextLen + 1) *)
    function NextStop(Index: Integer): Integer;
    function PrevStop(Index: Integer): Integer;
    (* ---- end rtl14 ---- *)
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
  (* text13: False = combining marks drawn with their base by the
     rasterizer (as before round 13), for comparisons *)
  TxSeparateMarks: Boolean = True;
  (* rtl14: False = marks of right-to-left and complex scripts, marks
     outside the BMP and runs without kerning drawn with their base as
     before round 14 (text13's left-to-right marks only), and no GSUB, for
     comparisons *)
  TxShapeMarks14: Boolean = True;
  (* rtl14: False = no GSUB substitution of marks clusters (comparisons) *)
  TxShapeGsub: Boolean = True;
  (* text15: False = no shaping of Arabic, Indic, Thai, Lao, Khmer and
     Myanmar runs by the font's tables, and no ligatures (comparisons) *)
  TxShapeComplex15: Boolean = True;
  (* used when a family is not installed *)
  TextFallbackFamily: string = 'Arial';
  (* families a render could not find since the last ClearMissingFonts
     (one per line) *)
  TextMissingFonts: string = '';
  (* ImgPsdText: keeps the PSD data in step after a redraw *)
  TextRenderedHook: TTxRenderedHook = nil;
  (* text4: finds a font's file for TTxRasterizer.FontFile (the app installs
     one where the platform's font data cannot be read directly; nil =
     none) *)
  TextFontFileHook: TTxFontFileHook = nil;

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
(* textplus: the model's warp with its box from the layout Flow (text
   space times Flow.Scale); Style twNone when the text is not warped *)
function TxModelWarp(M: TTxModel; Flow: TTxFlow): TTxWarp;
(* textplus: text space <-> document space through the warp too (Flow: a
   layout at scale 1 of the model, nil = laid out here) *)
procedure TxToDocWarped(M: TTxModel; Flow: TTxFlow; X, Y: Double; out DX, DY: Double);
procedure TxFromDocWarped(M: TTxModel; Flow: TTxFlow; DX, DY: Double; out X, Y: Double);
(* textplus: X' = G X for the document map G = (g11 g12 g13; g21 g22 g23):
   the model's transform becomes G o transform *)
procedure TxComposeTransform(M: TTxModel; G11, G12, G13, G21, G22, G23: Double);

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
  TxKernNames: array[TTxKernMode] of string = ('metrics', 'optical', 'none');
  FxpChunkText = 'TEXT';

function TxJustifyFromName(const S: string; Def: TTxJustify): TTxJustify;
function TxAntiAliasFromName(const S: string; Def: TTxAntiAlias): TTxAntiAlias;
function TxCapsFromName(const S: string; Def: TTxCaps): TTxCaps;
function TxKernFromName(const S: string; Def: TTxKernMode): TTxKernMode;

implementation

uses
  ImgFile, ImgTextBidi, ImgUniCompose, ImgOtGsub, ImgGlyphOutline;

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

function TxKernFromName(const S: string; Def: TTxKernMode): TTxKernMode;
var
  K: TTxKernMode;
begin
  for K := Low(TTxKernMode) to High(TTxKernMode) do
    if SameText(TxKernNames[K], S) then
    begin
      Result := K;
      Exit;
    end;
  if S = '0' then Result := tkNone
  else Result := Def;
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
  Result.KernMode := tkMetrics;
  Result.Kern := 0;
  Result.Ligatures := True; (* text15 *)
  Result.DLigatures := False;
  Result.Lang := ''; (* text16 *)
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
  if A.KernMode <> B.KernMode then Include(Result, sfKernMode);
  if A.Kern <> B.Kern then Include(Result, sfKern);
  (* text15 *)
  if (A.Ligatures <> B.Ligatures) or (A.DLigatures <> B.DLigatures) then Include(Result, sfLigatures);
  if A.Lang <> B.Lang then Include(Result, sfLang); (* text16 *)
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
  if sfKernMode in Fields then Dest.KernMode := Src.KernMode;
  if sfKern in Fields then Dest.Kern := Src.Kern;
  (* text15 *)
  if sfLigatures in Fields then
  begin
    Dest.Ligatures := Src.Ligatures;
    Dest.DLigatures := Src.DLigatures;
  end;
  if sfLang in Fields then Dest.Lang := Src.Lang; (* text16 *)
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
  WarpBend := Src.WarpBend;
  WarpHDist := Src.WarpHDist;
  WarpVDist := Src.WarpVDist;
  WarpVertical := Src.WarpVertical;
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
    if A.Warped and ((A.WarpStyleId <> B.WarpStyleId) or not DEq(A.WarpBend, B.WarpBend) or
      not DEq(A.WarpHDist, B.WarpHDist) or not DEq(A.WarpVDist, B.WarpVDist) or
      (A.WarpVertical <> B.WarpVertical)) then Exit;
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
  (* line feeds are paragraph ends; text4: so is U+2029 (paragraph
     separator); U+0003 (Photoshop's forced line break) is kept as U+2028
     (line separator: a new line in the same paragraph) *)
  I := 1;
  while I <= Length(Text) do
  begin
    if Text[I] = #$2029 then Text[I] := #13
    else if Text[I] = #3 then Text[I] := TxLineBreak;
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
    (* text4 *)
    if Ins[I] = #$2029 then Ins[I] := #13
    else if Ins[I] = #3 then Ins[I] := TxLineBreak;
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

procedure TTxModel.SetWarp(Style: TTxWarpStyle; Bend, HDist, VDist: Double; Vertical: Boolean);
begin
  WarpStyle := TxWarpPsdNames[Style];
  Warped := Style <> twNone;
  if Warped then
  begin
    WarpBend := EnsureRange(Bend, -100, 100);
    WarpHDist := EnsureRange(HDist, -100, 100);
    WarpVDist := EnsureRange(VDist, -100, 100);
    WarpVertical := Vertical;
  end
  else
  begin
    WarpBend := 0;
    WarpHDist := 0;
    WarpVDist := 0;
    WarpVertical := False;
  end;
end;

function TTxModel.WarpStyleId: TTxWarpStyle;
begin
  if not Warped then Result := twNone
  else Result := TxWarpStyleFromName(WarpStyle);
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
    L.Add('warp=' + B01(Warped) + ';' + EscU(TxUni(WarpStyle)) + ';' + FStr(WarpBend) + ';' +
      FStr(WarpHDist) + ';' + FStr(WarpVDist) + ';' + B01(WarpVertical));
    L.Add('text=' + EscU(Text));
    for I := 0 to High(Runs) do
    begin
      S := Runs[I].Style;
      L.Add('run=' + IntToStr(Runs[I].Len) + ';' + EscU(TxUni(S.Family)) + ';' + EscU(TxUni(S.PsName)) + ';' +
        B01(S.Bold) + ';' + B01(S.Italic) + ';' + FStr(S.Size) + ';' + ColorHex(S.Color) + ';' +
        IntToStr(S.Tracking) + ';' + B01(S.AutoLeading) + ';' + FStr(S.Leading) + ';' +
        FStr(S.BaselineShift) + ';' + B01(S.Underline) + ';' + B01(S.Strike) + ';' +
        IntToStr(Ord(S.Caps)) + ';' + FStr(S.HScale) + ';' + FStr(S.VScale) + ';' +
        IntToStr(Ord(S.KernMode)) + ';' + IntToStr(S.Kern) + ';' +
        B01(S.Ligatures) + ';' + B01(S.DLigatures) + ';' + EscU(TxUni(S.Lang))); (* text15, text16 *)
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
        if F.Count > 5 then
        begin
          WarpBend := FVal(F[2], 0);
          WarpHDist := FVal(F[3], 0);
          WarpVDist := FVal(F[4], 0);
          WarpVertical := F[5] = '1';
        end;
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
        if F.Count > 17 then
        begin
          St.KernMode := TTxKernMode(EnsureRange(StrToIntDef(F[16], 0), 0, Ord(High(TTxKernMode))));
          St.Kern := StrToIntDef(F[17], 0);
        end;
        (* text15 *)
        if F.Count > 19 then
        begin
          St.Ligatures := F[18] = '1';
          St.DLigatures := F[19] = '1';
        end;
        if F.Count > 20 then St.Lang := TxsOtLangTag(TxStr(UnescU(F[20]))); (* text16 *)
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

(* ---- text3: kerning from the font's tables ---- *)

type
  (* text4: a font file's bytes *)
  TTxFileBytes = class
    B: TBytes;
  end;

destructor TTxRasterizer.Destroy;
begin
  FOtExtra.Free; (* rtl14 *)
  FOtFonts.Free;
  FFontFiles.Free;
  inherited;
end;

function TTxRasterizer.FontFile(const F: TTxFont; out Path: string; out Index: Integer): Boolean;
begin
  Path := '';
  Index := 0;
  Result := Assigned(TextFontFileHook) and TextFontFileHook(F.Family, F.Bold, F.Italic, Path, Index) and
    (Path <> '');
end;

(* text4: the default reads the table from the font's file (FontFile) *)
function TTxRasterizer.FontTable(const F: TTxFont; const Tag: string; out Data: TBytes): Boolean;
var
  Path: string;
  Index, K: Integer;
  FB: TTxFileBytes;
  S: TFileStream;
begin
  SetLength(Data, 0);
  Result := False;
  if not FontFile(F, Path, Index) then Exit;
  if FFontFiles = nil then
  begin
    FFontFiles := TStringList.Create;
    FFontFiles.Sorted := True;
    FFontFiles.CaseSensitive := True;
    FFontFiles.OwnsObjects := True;
  end;
  K := FFontFiles.IndexOf(Path);
  if K < 0 then
  begin
    FB := TTxFileBytes.Create;
    try
      S := TFileStream.Create(Path, fmOpenRead or fmShareDenyNone);
      try
        SetLength(FB.B, S.Size);
        if S.Size > 0 then S.ReadBuffer(FB.B[0], S.Size);
      finally
        S.Free;
      end;
    except
      SetLength(FB.B, 0);
    end;
    K := FFontFiles.AddObject(Path, FB);
  end;
  FB := TTxFileBytes(FFontFiles.Objects[K]);
  Result := SfntTable(FB.B, Tag, Index, Data);
end;

function FirstCode(const S: UnicodeString): Cardinal;
begin
  Result := 0;
  if S = '' then Exit;
  Result := Ord(S[1]);
  if (Result >= $D800) and (Result <= $DBFF) and (Length(S) > 1) and (Ord(S[2]) >= $DC00) and (Ord(S[2]) <= $DFFF) then
    Result := $10000 + ((Result - $D800) shl 10) + (Cardinal(Ord(S[2])) - $DC00);
end;

(* text13: the UTF-16 form of a code point *)
function TxCodeStr(C: Cardinal): UnicodeString;
begin
  if C >= $10000 then
    Result := WideChar($D800 + ((C - $10000) shr 10)) + WideChar($DC00 + ((C - $10000) and $3FF))
  else Result := WideChar(C);
end;

function LastCode(const S: UnicodeString): Cardinal;
var
  N: Integer;
begin
  Result := 0;
  N := Length(S);
  if N = 0 then Exit;
  Result := Ord(S[N]);
  if (Result >= $DC00) and (Result <= $DFFF) and (N > 1) and (Ord(S[N - 1]) >= $D800) and (Ord(S[N - 1]) <= $DBFF) then
    Result := $10000 + ((Cardinal(Ord(S[N - 1])) - $D800) shl 10) + (Result - $DC00);
end;

(* the parsed tables of a font (a TOtKern), nil when not available *)
function TTxRasterizer.OtFont(const F: TTxFont): TObject;
var
  Key: string;
  K: Integer;
  Ot: TOtKern;
  C, H, G, Kt, D, HH, HM: TBytes;
begin
  if FOtFonts = nil then
  begin
    FOtFonts := TStringList.Create;
    FOtFonts.Sorted := True;
    FOtFonts.OwnsObjects := True;
  end;
  Key := LowerCase(F.Family) + '|' + IntToStr(Ord(F.Bold)) + IntToStr(Ord(F.Italic));
  K := FOtFonts.IndexOf(Key);
  if K < 0 then
  begin
    Ot := TOtKern.Create;
    FontTable(F, 'cmap', C);
    FontTable(F, 'head', H);
    FontTable(F, 'GPOS', G);
    FontTable(F, 'kern', Kt);
    FontTable(F, 'GDEF', D);
    (* ---- text12: the advances, for cursive and mark attachment ---- *)
    FontTable(F, 'hhea', HH);
    FontTable(F, 'hmtx', HM);
    if not Ot.LoadTables(C, H, G, Kt, D, HH, HM) then FreeAndNil(Ot)
    else Ot.Features := OtAllGposFeatures;
    (* ---- end text12 ---- *)
    K := FOtFonts.AddObject(Key, Ot);
  end;
  Result := FOtFonts.Objects[K];
end;

function TTxRasterizer.FontKerning(const F: TTxFont; const First, Second: UnicodeString; out Value: Single): Boolean;
var
  Ot: TOtKern;
begin
  Value := 0;
  Result := False;
  if (First = '') or (Second = '') or (F.Size <= 0) then Exit;
  Ot := TOtKern(OtFont(F));
  if Ot = nil then Exit;
  Value := Ot.CharKern(LastCode(First), FirstCode(Second)) * F.Size / Ot.UnitsPerEm;
  Result := True;
end;

function TTxRasterizer.FontPositions(const F: TTxFont; const Chars: TTxStrArray; const Lang: string;
  out Adj: TTxGlyphAdjArray): Boolean;
var
  Ot: TOtKern;
  Codes: TOtCardArray;
  P: TOtPosArray;
  I: Integer;
  Sc: Single;
begin
  SetLength(Adj, Length(Chars));
  for I := 0 to High(Adj) do
  begin
    Adj[I].DAdv := 0;
    Adj[I].DX := 0;
    Adj[I].DY := 0;
  end;
  Result := False;
  if F.Size <= 0 then Exit;
  Ot := TOtKern(OtFont(F));
  if Ot = nil then Exit;
  Result := True;
  if Length(Chars) < 1 then Exit;
  SetLength(Codes, Length(Chars));
  for I := 0 to High(Chars) do Codes[I] := FirstCode(Chars[I]);
  if not Ot.PositionChars(Codes, Lang, P) then Exit;
  Sc := F.Size / Ot.UnitsPerEm;
  for I := 0 to High(Adj) do
    if I <= High(P) then
    begin
      Adj[I].DAdv := P[I].XAdv * Sc;
      Adj[I].DX := P[I].XPlace * Sc;
      Adj[I].DY := P[I].YPlace * Sc;
    end;
end;

(* ---- text13 ---- *)
function TTxRasterizer.FontHasChar(const F: TTxFont; C: Cardinal): Integer;
var
  Ot: TOtKern;
begin
  Result := -1;
  Ot := TOtKern(OtFont(F));
  if Ot = nil then Exit;
  Result := Ord(Ot.GlyphOf(C) > 0);
end;

function TTxRasterizer.FontAttachesMarks(const F: TTxFont; const Chars: TTxStrArray): Boolean;
var
  Ot: TOtKern;
  Codes: TOtCardArray;
  P: TOtPosArray;
  I: Integer;
begin
  Result := False;
  if Length(Chars) < 2 then Exit;
  Ot := TOtKern(OtFont(F));
  if Ot = nil then Exit;
  SetLength(Codes, Length(Chars));
  for I := 0 to High(Chars) do Codes[I] := FirstCode(Chars[I]);
  if not Ot.PositionChars(Codes, '', P) then Exit;
  Result := True;
  for I := 1 to High(Chars) do
    if not Ot.Attached(I) then Result := False;
  if not Result then Result := Ot.HasMarkLookups(OtScriptOf(Codes[0]));
end;
(* ---- end text13 ---- *)

(* ---- rtl14: GSUB, glyphs by index, positioning of glyph runs ---- *)

type
  TTxFontExtra = class
    Gsub: TOtGsub;
    Outl: TGlyfOutlines;
    destructor Destroy; override;
  end;

destructor TTxFontExtra.Destroy;
begin
  Gsub.Free;
  Outl.Free;
  inherited;
end;

function TTxRasterizer.OtExtra(const F: TTxFont): TObject;
var
  Key: string;
  K: Integer;
  E: TTxFontExtra;
  Gs, Gd, Gl, Lo, Hd, Mx: TBytes;
begin
  if FOtExtra = nil then
  begin
    FOtExtra := TStringList.Create;
    FOtExtra.Sorted := True;
    FOtExtra.OwnsObjects := True;
  end;
  Key := LowerCase(F.Family) + '|' + IntToStr(Ord(F.Bold)) + IntToStr(Ord(F.Italic));
  K := FOtExtra.IndexOf(Key);
  if K < 0 then
  begin
    E := TTxFontExtra.Create;
    if OtFont(F) <> nil then
    begin
      FontTable(F, 'GSUB', Gs);
      FontTable(F, 'GDEF', Gd);
      E.Gsub := TOtGsub.Create;
      if not E.Gsub.Load(Gs, Gd) then FreeAndNil(E.Gsub);
      FontTable(F, 'glyf', Gl);
      FontTable(F, 'loca', Lo);
      FontTable(F, 'head', Hd);
      FontTable(F, 'maxp', Mx);
      E.Outl := TGlyfOutlines.Create;
      if not E.Outl.Load(Gl, Lo, Hd, Mx) then
      begin
        (* text15: CFF outlines *)
        FontTable(F, 'CFF ', Gl);
        if not E.Outl.LoadCff(Gl, Hd) then FreeAndNil(E.Outl);
      end;
    end;
    K := FOtExtra.AddObject(Key, E);
  end;
  Result := FOtExtra.Objects[K];
end;

function TTxRasterizer.FontGlyphOf(const F: TTxFont; C: Cardinal): Integer;
var
  Ot: TOtKern;
begin
  Result := 0;
  Ot := TOtKern(OtFont(F));
  if Ot <> nil then Result := Ot.GlyphOf(C);
end;

function TTxRasterizer.FontCharOfGlyph(const F: TTxFont; G: Integer): Cardinal;
var
  Ot: TOtKern;
begin
  Result := 0;
  Ot := TOtKern(OtFont(F));
  if Ot <> nil then Result := Ot.CharOfGlyph(G);
end;

function TTxRasterizer.FontGlyphAdvance(const F: TTxFont; G: Integer): Single;
var
  Ot: TOtKern;
begin
  Result := 0;
  Ot := TOtKern(OtFont(F));
  if Ot <> nil then Result := Ot.GlyphAdvance(G) * F.Size / Ot.UnitsPerEm;
end;

function TTxRasterizer.FontSubstitute(const F: TTxFont; const Script, Feats: string; var Gids, Src, Marks: TOtIntArray;
  out LigComps: TOtIntArray): Boolean;
var
  E: TTxFontExtra;
  I: Integer;
begin
  SetLength(LigComps, Length(Gids));
  for I := 0 to High(LigComps) do LigComps[I] := 0;
  Result := False;
  E := TTxFontExtra(OtExtra(F));
  if E.Gsub = nil then Exit;
  Result := True;
  E.Gsub.Apply(Script, '', Feats, Gids, Src, Marks, LigComps);
end;

function TTxRasterizer.CanDrawGlyphIds(const F: TTxFont): Boolean;
begin
  Result := TTxFontExtra(OtExtra(F)).Outl <> nil;
end;

procedure TTxRasterizer.DrawGlyphIds(const F: TTxFont; const G: TTxDrawGlyphs; Cov: TRaster);
var
  E: TTxFontExtra;
  P: TGlyphPath;
  I: Integer;
begin
  E := TTxFontExtra(OtExtra(F));
  if (E.Outl = nil) or (Length(G) = 0) or (F.Size <= 0) then Exit;
  P := TGlyphPath.Create;
  try
    for I := 0 to High(G) do
      if G[I].Gid > 0 then E.Outl.AddGlyph(G[I].Gid, G[I].X, G[I].Y, F.Size / E.Outl.UnitsPerEm, P);
    P.Fill(Cov);
  finally
    P.Free;
  end;
end;

procedure TTxRasterizer.DrawGlyphRun(const F: TTxFont; const G: TTxDrawGlyphs; Cov: TRaster);
var
  ByCh, ById: TTxDrawGlyphs;
  I, NC, NI: Integer;
begin
  NI := 0;
  for I := 0 to High(G) do
    if G[I].Gid > 0 then Inc(NI);
  if NI = 0 then
  begin
    DrawGlyphs(F, G, Cov);
    Exit;
  end;
  SetLength(ByCh, Length(G) - NI);
  SetLength(ById, NI);
  NC := 0;
  NI := 0;
  for I := 0 to High(G) do
    if G[I].Gid > 0 then
    begin
      ById[NI] := G[I];
      Inc(NI);
    end
    else
    begin
      ByCh[NC] := G[I];
      Inc(NC);
    end;
  if NC > 0 then DrawGlyphs(F, ByCh, Cov);
  DrawGlyphIds(F, ById, Cov);
end;

function TTxRasterizer.FontPositionsG(const F: TTxFont; const Chars: TTxStrArray; const Gids, Marks,
  LigComps: TOtIntArray; const Feats, Lang: string; out Adj: TTxGlyphAdjArray): Boolean;
var
  Ot: TOtKern;
  G, Mk: TOtIntArray;
  P: TOtPosArray;
  I: Integer;
  Sc: Single;
  Scr, S, OldF: string;
  C: Cardinal;
begin
  SetLength(Adj, Length(Chars));
  for I := 0 to High(Adj) do
  begin
    Adj[I].DAdv := 0;
    Adj[I].DX := 0;
    Adj[I].DY := 0;
  end;
  Result := False;
  if F.Size <= 0 then Exit;
  Ot := TOtKern(OtFont(F));
  if Ot = nil then Exit;
  Result := True;
  if Length(Chars) < 1 then Exit;
  SetLength(G, Length(Chars));
  SetLength(Mk, Length(Chars));
  Scr := 'DFLT';
  for I := 0 to High(Chars) do
  begin
    C := FirstCode(Chars[I]);
    if (I <= High(Gids)) and (Gids[I] > 0) then G[I] := Gids[I] else G[I] := Ot.GlyphOf(C);
    if (I <= High(Marks)) and (Marks[I] <> 0) then Mk[I] := 1 else Mk[I] := Ord(OtIsMark(C));
    if Scr = 'DFLT' then
    begin
      S := OtScriptOf(C);
      if S <> 'DFLT' then Scr := S;
    end;
  end;
  OldF := Ot.Features;
  if Feats <> '' then Ot.Features := Feats;
  try
    if not Ot.PositionLig(G, Mk, LigComps, Scr, Lang, P) then Exit;
  finally
    Ot.Features := OldF;
  end;
  Sc := F.Size / Ot.UnitsPerEm;
  for I := 0 to High(Adj) do
    if I <= High(P) then
    begin
      Adj[I].DAdv := P[I].XAdv * Sc;
      Adj[I].DX := P[I].XPlace * Sc;
      Adj[I].DY := P[I].YPlace * Sc;
    end;
end;

function TTxRasterizer.FontAttachesMarksG(const F: TTxFont; const Script: string; const Gids, LigComps: TOtIntArray): Boolean;
var
  Ot: TOtKern;
  Mk: TOtIntArray;
  P: TOtPosArray;
  I: Integer;
begin
  Result := False;
  if Length(Gids) < 2 then Exit;
  Ot := TOtKern(OtFont(F));
  if Ot = nil then Exit;
  SetLength(Mk, Length(Gids));
  Mk[0] := 0;
  for I := 1 to High(Mk) do Mk[I] := 1;
  if not Ot.PositionLig(Gids, Mk, LigComps, Script, '', P) then Exit;
  Result := True;
  for I := 1 to High(Gids) do
    if not Ot.Attached(I) then Result := False;
  if not Result then Result := Ot.HasMarkLookups(Script);
end;
(* ---- end rtl14 ---- *)

(* ---- text15 ---- *)
function TTxRasterizer.FontShapesScript(const F: TTxFont; const Script: string): Boolean;
var
  E: TTxFontExtra;
begin
  Result := False;
  if (F.Size <= 0) or (OtFont(F) = nil) then Exit;
  E := TTxFontExtra(OtExtra(F));
  Result := (E.Gsub <> nil) and (E.Outl <> nil) and TxsFontShapes(E.Gsub, Script);
end;

function TTxRasterizer.FontShapeRun(const F: TTxFont; const Codes: TOtCardArray; Before, After: Cardinal;
  const Script: string; Flags: Integer; out G: TTxsGlyphArray; out Upem: Integer; const Lang: string): Boolean;
var
  Ot: TOtKern;
  E: TTxFontExtra;
begin
  SetLength(G, 0);
  Upem := 1000;
  Result := False;
  Ot := TOtKern(OtFont(F));
  if Ot = nil then Exit;
  E := TTxFontExtra(OtExtra(F));
  if E.Gsub = nil then Exit;
  Upem := Ot.UnitsPerEm;
  Result := TxsShape(E.Gsub, Ot, Codes, Before, After, Script, Lang, Flags, G) and (Length(G) > 0);
end;

function TTxRasterizer.FontHasLangForms(const F: TTxFont; const Script, Lang: string): Boolean;
var
  E: TTxFontExtra;
begin
  Result := False;
  if (OtFont(F) = nil) or (TxsOtLangTag(Lang) = '') then Exit;
  E := TTxFontExtra(OtExtra(F));
  if E.Gsub = nil then Exit;
  Result := Length(E.Gsub.LookupsFor(Script, TxsOtLangTag(Lang), 'locl')) > 0;
end;

function TTxRasterizer.FontLigatures(const F: TTxFont; const Script: string; Flags: Integer;
  var Gids, Src: TOtIntArray; const Lang: string): Boolean;
var
  E: TTxFontExtra;
  Run: TOtRun;
  I: Integer;
  Feats: string;
begin
  Result := False;
  if (OtFont(F) = nil) or (Length(Gids) = 0) then Exit;
  E := TTxFontExtra(OtExtra(F));
  if E.Gsub = nil then Exit;
  Feats := 'rlig calt rclt';
  if (Flags and TxsLiga) <> 0 then Feats := Feats + ' liga clig';
  if (Flags and TxsDLig) <> 0 then Feats := Feats + ' dlig';
  Run.G := Copy(Gids, 0, Length(Gids));
  SetLength(Run.Cl, Length(Gids));
  for I := 0 to High(Run.Cl) do Run.Cl[I] := I;
  (* text16: the language's forms first, as HarfBuzz ('locl' then the
     ligatures) *)
  if TxsOtLangTag(Lang) <> '' then
  begin
    if E.Gsub.ApplyStage(Script, TxsOtLangTag(Lang), 'locl', [], False, Run) then Result := True;
    if E.Gsub.ApplyStage(Script, TxsOtLangTag(Lang), Feats, [], False, Run) then Result := True;
  end
  else
    Result := E.Gsub.ApplyStage(Script, '', Feats, [], False, Run);
  if Result then
  begin
    Gids := Run.G;
    Src := Run.Cl;
  end;
end;
(* ---- end text15 ---- *)

function TTxRasterizer.Kerning(const F: TTxFont; const Left, Right: UnicodeString): Single;
begin
  (* the pair comes in visual order; right-to-left letters are kerned in
     logical order (the right one first) *)
  if (BidiClassOf(LastCode(Right)) in [bcR, bcAL]) and (BidiClassOf(FirstCode(Left)) in [bcR, bcAL]) then
  begin
    if not FontKerning(F, Right, Left, Result) then Result := 0;
  end
  else if not FontKerning(F, Left, Right, Result) then Result := 0;
end;
(* ---- end text3 ---- *)

function TTxRasterizer.ShapesClusters: Boolean;
begin
  Result := False;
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
    if (G[I].Ch = '') or (G[I].Ch = ' ') or (G[I].Ch = #13) or (G[I].Ch = TxLineBreak) or (G[I].Ch = #9) then Continue;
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

(* text3: a stored scale (1 = 100 %), kept in a sane range *)
function TxScaleOf(V: Single): Single;
begin
  if (V <= 0) or IsNan(V) then Result := 1
  else Result := Max(0.01, Min(10, V));
end;

(* text3: the bidi formatting characters (no ink, no advance) *)
function IsBidiControl(const T: UnicodeString; I: Integer): Boolean;
var
  C: Integer;
begin
  C := Ord(T[I]);
  Result := (C = $200E) or (C = $200F) or (C = $061C) or ((C >= $202A) and (C <= $202E)) or
    ((C >= $2066) and (C <= $2069));
end;

(* ---- rtl14 ---- *)
(* one code point (a surrogate pair too) *)
function TxSingleCode(const S: UnicodeString): Boolean;
begin
  Result := (Length(S) = 1) or ((Length(S) = 2) and (Ord(S[1]) >= $D800) and (Ord(S[1]) <= $DBFF) and
    (Ord(S[2]) >= $DC00) and (Ord(S[2]) <= $DFFF));
end;

(* the Indic and South-East Asian scripts HarfBuzz reorders (their marks
   stay with the base for the platform) *)
function TxReorderingScript(C: Cardinal): Boolean;
var
  S: string;
begin
  S := OtScriptOf(C);
  Result := (S = 'deva') or (S = 'beng') or (S = 'guru') or (S = 'gujr') or (S = 'orya') or (S = 'taml') or
    (S = 'telu') or (S = 'knda') or (S = 'mlym') or (S = 'sinh') or (S = 'mymr') or (S = 'khmr') or (S = 'tibt');
end;
(* ---- end rtl14 ---- *)

(* text4: a glyph the font's kerning may move: one character (or a
   surrogate pair) of a run with kerning, not a break, tab or bidi control *)
function KernableGlyph(M: TTxModel; const G: TTxGlyphArray; J: Integer): Boolean;
var
  C: Integer;
begin
  Result := False;
  if G[J].Brk or (G[J].Ch = '') or (G[J].Ch = #9) then Exit;
  if G[J].Shaped then Exit; (* text15: positioned with its run *)
  (* rtl14: runs without kerning too (their marks are positioned) *)
  if (M.Runs[G[J].Run].Style.KernMode = tkNone) and not TxShapeMarks14 then Exit;
  (* text15: a ligature's glyph *)
  if (G[J].Gid > 0) and (G[J].Count > 1) and (G[J].MarkG = 0) then
  begin
    Result := True;
    Exit;
  end;
  if Length(G[J].Ch) > 2 then Exit;
  if Length(G[J].Ch) = 2 then
  begin
    C := Ord(G[J].Ch[1]);
    if (C < $D800) or (C > $DBFF) then Exit;
  end;
  Result := True;
end;

function SameKernFont(const A, B: TTxGlyph): Boolean;
begin
  Result := (A.Font.Family = B.Font.Family) and (A.Font.Bold = B.Font.Bold) and (A.Font.Italic = B.Font.Italic) and
    (A.Font.Size = B.Font.Size) and (A.SX = B.SX) and (Odd(A.Level) = Odd(B.Level));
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
  (* textplus: bidi, shaping, clusters, kerning *)
  Shaped: UnicodeString;
  CharLevel, LineLv: TBidiLevelArray;
  ParaLv: TBidiLevelArray;
  PLv, PSt, PSp, Q, QK, NV: Integer;
  Order: TBidiIntArray;
  ParaText: UnicodeString;
  PLevels: TBidiLevelArray;
  AnyRtl, Clusters: Boolean;
  Cp: Cardinal;
  KernV: Single;
  ContentLast: Integer;
  (* text4 *)
  SegScript, Sc2: string;
  SegChars: TTxStrArray;
  SegAdj: TTxGlyphAdjArray;
  (* text13 *)
  NMk, NLeft: Integer;
  MkLeft: TTxStrArray;
  (* rtl14 *)
  MkGid, MkComp: TOtIntArray;
  BaseGid: Integer;
  SegGids, SegMarks, SegComps: TOtIntArray;
  SegFeats: string;
  SegNone, SegHasMark: Boolean;

  (* text13: the combining marks after the base Disp (text position I, K
     units): NMk units taken into the cluster; Disp becomes the
     composite where the font has it, and the NLeft marks left over
     (Left, in canonical order) are drawn separately when the font's GPOS
     attaches every one of them (else NMk = 0: drawn as before).
     rtl14: marks of every plane and of right-to-left and complex
     scripts, in HarfBuzz's order (its modified combining classes and the
     Hebrew and Arabic mark reorderings), Arabic letters composed in
     their joining form, the font's GSUB ('ccmp', 'locl', 'rlig': BGid /
     LGid the glyphs to draw where no character has them, LComp the
     ligature component a mark follows), lam + marks + alef as the
     lam-alef ligature (the alef and its marks taken too) *)
  procedure MarkCluster(I, K: Integer; const St: TTxStyle; Sz: Single; Rtl: Boolean; var Disp: UnicodeString;
    out NMk, NLeft: Integer; var Left: TTxStrArray; var LGid, LComp: TOtIntArray; out BGid: Integer);
  var
    AF: TTxFont;
    Mk, Mk2: TOtCardArray;
    Cc: TOtIntArray;
    Q, Z, LastCc, U, AlefQ, NG2, J2: Integer;
    Cur, Comp, Nom, C2, Form: Cardinal;
    Run: TTxStrArray;
    New, LamAlef, ArabBase, ByOutline, CanOut: Boolean;
    Gs, Src, Mf, LC: TOtIntArray;
    Codes: TOtCardArray;
    Scr: string;

    function TakeMark(C: Cardinal): Boolean;
    begin
      if New then
        Result := (TxMarkKind(C) = 1) and (C <> $034F) and not ((C >= $FE00) and (C <= $FE0F)) and
          not ((C >= $180B) and (C <= $180F)) and not ((C >= $E0100) and (C <= $E01EF))
      else
        Result := (C < $D800) and IsCombiningMark(C) and (UcCombiningClass(C) > 0);
    end;

    (* the marks from Q on (same run) *)
    procedure Collect(var L: TOtCardArray);
    var
      C: Cardinal;
    begin
      SetLength(L, 0);
      while Q <= N do
      begin
        C := TxCodeAt(M.Text, Q, U);
        if not TakeMark(C) or (M.RunIndexAt(Q - 1) <> M.RunIndexAt(I - 1)) then Break;
        SetLength(L, Length(L) + 1);
        L[High(L)] := C;
        Inc(Q, U);
      end;
    end;

    (* a mark the cluster would go on with (one this does not take) *)
    function MoreMarks: Boolean;
    var
      C: Cardinal;
    begin
      Result := False;
      if Q > N then Exit;
      C := TxCodeAt(M.Text, Q, U);
      Result := IsCombiningMark(Ord(M.Text[Q])) or (New and (TxMarkKind(C) <> 0));
    end;

    (* canonical order (stable, by class, within runs of non-starters),
       then HarfBuzz's Hebrew and Arabic reorderings *)
    procedure Order(var L: TOtCardArray; var K2: TOtIntArray);
    var
      Z, T, A0, Lo, J, CC: Integer;
      Tm: Cardinal;
      Tmp: TOtCardArray;
    begin
      SetLength(K2, Length(L));
      for Z := 0 to High(L) do
        if New then K2[Z] := TxModCombiningClass(L[Z]) else K2[Z] := UcCombiningClass(L[Z]);
      for Z := 1 to High(L) do
      begin
        T := Z;
        while (T > 0) and (K2[T] > 0) and (K2[T - 1] > K2[T]) do
        begin
          Tm := L[T]; L[T] := L[T - 1]; L[T - 1] := Tm;
          A0 := K2[T]; K2[T] := K2[T - 1]; K2[T - 1] := A0;
          Dec(T);
        end;
      end;
      if not New then Exit;
      (* Hebrew: patah / qamats, sheva / hiriq, meteg / below *)
      for Z := 2 to High(L) do
        if (K2[Z - 2] in [20, 21]) and (K2[Z - 1] in [22, 23]) and ((K2[Z] = 25) or (K2[Z] = 220)) then
        begin
          Tm := L[Z]; L[Z] := L[Z - 1]; L[Z - 1] := Tm;
          A0 := K2[Z]; K2[Z] := K2[Z - 1]; K2[Z - 1] := A0;
          Break;
        end;
      (* Arabic: the modifier combining marks first among the 220s / 230s *)
      Lo := 0;
      CC := 220;
      while CC <= 230 do
      begin
        while (Lo <= High(L)) and (K2[Lo] < CC) do Inc(Lo);
        if Lo > High(L) then Break;
        if K2[Lo] = CC then
        begin
          J := Lo;
          while (J <= High(L)) and (K2[J] = CC) and TxArabicMcm(L[J]) do Inc(J);
          if J > Lo then
          begin
            Tmp := Copy(L, Lo, J - Lo);
            for T := Lo - 1 downto 0 do
            begin
              L[T + J - Lo] := L[T];
              K2[T + J - Lo] := K2[T];
            end;
            for T := 0 to High(Tmp) do
            begin
              L[T] := Tmp[T];
              if CC = 220 then K2[T] := 22 else K2[T] := 26;
            end;
            Lo := J;
          end;
        end;
        Inc(CC, 10);
      end;
    end;

    procedure Fail;
    begin
      NMk := 0;
      NLeft := 0;
      BGid := 0;
    end;

    (* rtl14: the cluster's GSUB features (Arabic: 'rlig' after 'ccmp') *)
    procedure Subst;
    begin
      if Scr = 'arab' then
      begin
        R.FontSubstitute(AF, Scr, 'ccmp locl', Gs, Src, Mf, LC);
        R.FontSubstitute(AF, Scr, 'rlig', Gs, Src, Mf, LC);
      end
      else R.FontSubstitute(AF, Scr, 'ccmp locl rlig', Gs, Src, Mf, LC);
    end;

    function BaseThenMarks: Boolean;
    var
      Z: Integer;
    begin
      Result := (Length(Gs) >= 1) and (Mf[0] = 0);
      for Z := 1 to High(Gs) do
        if Mf[Z] = 0 then Result := False;
    end;

    (* the lam-alef presentation form of lam (initial / medial) + Alef *)
    function LamAlefForm(Alef: Cardinal; Medial: Boolean): Cardinal;
    begin
      case Alef of
        $0622: Result := $FEF5;
        $0623: Result := $FEF7;
        $0625: Result := $FEF9;
        $0627: Result := $FEFB;
      else
        Result := 0;
      end;
      if Medial and (Result <> 0) then Inc(Result);
    end;

  begin
    NMk := 0;
    NLeft := 0;
    BGid := 0;
    New := TxShapeMarks14;
    Q := I + K;
    Collect(Mk);
    if Length(Mk) = 0 then Exit;
    if MoreMarks then Exit;
    (* rtl14: lam, its marks, then alef: the lam-alef ligature *)
    LamAlef := False;
    AlefQ := 0;
    SetLength(Mk2, 0);
    if New and (K = 1) and (Ord(M.Text[I]) = $0644) and (Q <= N) and
      ((Ord(M.Text[Q]) = $0622) or (Ord(M.Text[Q]) = $0623) or (Ord(M.Text[Q]) = $0625) or (Ord(M.Text[Q]) = $0627)) and
      (M.RunIndexAt(Q - 1) = M.RunIndexAt(I - 1)) and ((Ord(Disp[1]) = $FEDF) or (Ord(Disp[1]) = $FEE0)) then
    begin
      LamAlef := True;
      AlefQ := Q;
      Inc(Q);
      Collect(Mk2);
      if MoreMarks then Exit;
    end;
    AF.Family := ResolveFamily(R, St.Family);
    AF.Bold := St.Bold;
    AF.Italic := St.Italic;
    AF.Size := Sz;
    Cur := FirstCode(Disp);
    if R.FontHasChar(AF, Cur) <> 1 then Exit;
    Nom := FirstCode(Copy(M.Text, I, K));
    ArabBase := New and (K = 1) and (Nom <> Cur) and IsArabicLetter(Nom);
    Order(Mk, Cc);
    (* composed while not blocked by a mark of the same class left over (a
       starter left over blocks all) *)
    SetLength(Left, Length(Mk) + Length(Mk2));
    SetLength(Codes, Length(Mk) + Length(Mk2) + 2);
    LastCc := -1;
    for Z := 0 to High(Mk) do
    begin
      if (Cc[Z] <> LastCc) and (LastCc < 256) then
      begin
        if ArabBase then
        begin
          (* rtl14: the letter composed, in the base's joining form *)
          Comp := UcCompose(Nom, Mk[Z]);
          Form := 0;
          if (Comp <> 0) and IsArabicLetter(Comp) then
            Form := Cardinal(Ord(ArabicShape(WideChar(Comp))[1])) + (Cur - Cardinal(Ord(ArabicShape(WideChar(Nom))[1])));
          if (Form <> 0) and (R.FontHasChar(AF, Form) = 1) then
          begin
            Nom := Comp;
            Cur := Form;
            Continue;
          end;
        end
        else
        begin
          Comp := UcCompose(Cur, Mk[Z]);
          if (Comp <> 0) and (R.FontHasChar(AF, Comp) = 1) then
          begin
            Cur := Comp;
            Continue;
          end;
        end;
      end;
      if R.FontHasChar(AF, Mk[Z]) <> 1 then
      begin
        NLeft := 0;
        Exit;
      end;
      Left[NLeft] := TxCodeStr(Mk[Z]);
      Codes[NLeft + 1] := Mk[Z];
      Inc(NLeft);
      if Cc[Z] = 0 then LastCc := 256 else LastCc := Cc[Z];
    end;
    if not New then
    begin
      if NLeft > 0 then
      begin
        SetLength(Run, NLeft + 1);
        Run[0] := TxCodeStr(Cur);
        for Z := 0 to NLeft - 1 do Run[Z + 1] := Left[Z];
        if not R.FontAttachesMarks(AF, Run) then
        begin
          NLeft := 0;
          Exit;
        end;
      end;
      Disp := TxCodeStr(Cur);
      NMk := Length(Mk);
      Exit;
    end;
    (* ---- rtl14: the glyph run, substituted ---- *)
    if (NLeft = 0) and not LamAlef then
    begin
      Disp := TxCodeStr(Cur);
      NMk := Q - (I + K);
      Exit;
    end;
    Codes[0] := Cur;
    NG2 := 1 + NLeft;
    if LamAlef then
    begin
      Order(Mk2, Cc);
      Codes[NG2] := Ord(Shaped[AlefQ]);
      Inc(NG2);
      for Z := 0 to High(Mk2) do
      begin
        if R.FontHasChar(AF, Mk2[Z]) <> 1 then
        begin
          Fail;
          Exit;
        end;
        Codes[NG2] := Mk2[Z];
        Inc(NG2);
      end;
    end;
    SetLength(Gs, NG2);
    SetLength(Src, NG2);
    SetLength(Mf, NG2);
    for Z := 0 to NG2 - 1 do
    begin
      Gs[Z] := R.FontGlyphOf(AF, Codes[Z]);
      if Gs[Z] <= 0 then
      begin
        Fail;
        Exit;
      end;
      Src[Z] := Z;
      Mf[Z] := Ord((Z > 0) and not (LamAlef and (Z = 1 + NLeft)));
    end;
    Scr := OtScriptOf(Cur);
    SetLength(LC, NG2);
    for Z := 0 to NG2 - 1 do LC[Z] := 0;
    if TxShapeGsub then Subst;
    (* the font's 'rlig' left lam and alef apart (it ligates other glyphs
       than the presentation forms): the lam-alef presentation form, the
       marks on the component they follow *)
    if LamAlef and not BaseThenMarks then
    begin
      Form := LamAlefForm(Ord(M.Text[AlefQ]), Ord(Disp[1]) = $FEE0);
      if (Form = 0) or (R.FontHasChar(AF, Form) <> 1) then
      begin
        Fail;
        Exit;
      end;
      Codes[1 + NLeft] := Form;
      SetLength(Gs, NG2 - 1);
      SetLength(Src, NG2 - 1);
      SetLength(Mf, NG2 - 1);
      SetLength(LC, NG2 - 1);
      Gs[0] := R.FontGlyphOf(AF, Form);
      Src[0] := 1 + NLeft;
      Mf[0] := 0;
      J2 := 1;
      for Z := 1 to NG2 - 1 do
        if Z <> 1 + NLeft then
        begin
          Gs[J2] := R.FontGlyphOf(AF, Codes[Z]);
          Src[J2] := Z;
          Mf[J2] := 1;
          Inc(J2);
        end;
      for Z := 0 to High(LC) do LC[Z] := 0;
      if TxShapeGsub then Subst;
      for Z := 1 to High(Gs) do
        if (Src[Z] >= 0) and (Src[Z] <= NLeft) then LC[Z] := 1 else LC[Z] := 2;
      Cur := Form;
    end;
    (* a base, then marks only *)
    if not BaseThenMarks then
    begin
      Fail;
      Exit;
    end;
    CanOut := R.CanDrawGlyphIds(AF);
    if Gs[0] = R.FontGlyphOf(AF, Cur) then Disp := TxCodeStr(Cur)
    else
    begin
      C2 := R.FontCharOfGlyph(AF, Gs[0]);
      if C2 <> 0 then Disp := TxCodeStr(C2)
      else if CanOut then
      begin
        BGid := Gs[0];
        Disp := TxCodeStr(Cur);
      end
      else
      begin
        Fail;
        Exit;
      end;
    end;
    (* the marks of right-to-left and complex scripts are drawn from the
       outlines (a platform drawing a mark alone may add a dotted circle) *)
    ByOutline := CanOut and (Rtl or IsComplexScript(Cur) or (Scr = 'thai') or (Scr = 'lao '));
    NLeft := High(Gs);
    SetLength(Left, NLeft);
    SetLength(LGid, NLeft);
    SetLength(LComp, NLeft);
    for Z := 1 to High(Gs) do
    begin
      J2 := Src[Z];
      if (J2 < 0) or (J2 >= NG2) then J2 := 0;
      Left[Z - 1] := TxCodeStr(Codes[J2]);
      LGid[Z - 1] := 0;
      LComp[Z - 1] := LC[Z];
      if ByOutline then LGid[Z - 1] := Gs[Z]
      else if Gs[Z] <> R.FontGlyphOf(AF, Codes[J2]) then
      begin
        C2 := R.FontCharOfGlyph(AF, Gs[Z]);
        if C2 <> 0 then Left[Z - 1] := TxCodeStr(C2)
        else if CanOut then LGid[Z - 1] := Gs[Z]
        else
        begin
          Fail;
          Exit;
        end;
      end;
    end;
    if (NLeft > 0) and not R.FontAttachesMarksG(AF, Scr, Gs, LC) then
    begin
      Fail;
      Exit;
    end;
    NMk := Q - (I + K);
  end;

  (* ---- text15: a run of an Arabic, Indic, Thai, Lao, Khmer or Myanmar
     script shaped by the font's tables (ImgTextShape) from text position
     I: one style, direction and script (and the marks, joiners and
     dotted circles among it), up to a space or break; the glyphs in
     logical order, the first of each cluster holding its characters.
     The units taken, 0 = not shaped here ---- *)
  function ShapeSegment(I: Integer; const St: TTxStyle): Integer;
  var
    C, Cp, Bf, Aft: Cardinal;
    U, J, K, Q, Sh, Upem, Fl, GStart, GEnd, G0, NG0, Last: Integer;
    Scr, S2: string;
    AF: TTxFont;
    Codes: TOtCardArray;
    UnitOf: TOtIntArray;
    Gl: TTxsGlyphArray;
    Sz, Sc, Trk, SX, SY: Single;
    Lv: Byte;
  begin
    Result := 0;
    if not TxShapeComplex15 or not TxSeparateMarks or not TxShapeMarks14 then Exit;
    C := TxCodeAt(M.Text, I, U);
    Scr := OtScriptOf(C);
    Sh := TxsShaperOf(Scr);
    if not (Sh in [TxsArabic, TxsIndic, TxsKhmer, TxsMyanmar, TxsThai, TxsUse]) then Exit; (* text16: USE *)
    Sz := St.Size * Scale;
    AF.Family := ResolveFamily(R, St.Family);
    AF.Bold := St.Bold;
    AF.Italic := St.Italic;
    AF.Size := Sz;
    if not R.FontShapesScript(AF, Scr) then Exit;
    Lv := CharLevel[I - 1];
    SetLength(Codes, 0);
    SetLength(UnitOf, 0);
    J := I;
    while J <= N do
    begin
      Cp := TxCodeAt(M.Text, J, U);
      if (M.RunIndexAt(J - 1) <> M.RunIndexAt(I - 1)) or (CharLevel[J - 1] <> Lv) then Break;
      if (Cp = 13) or (Cp = 9) or (Cp = 32) or (Cp = $2028) or (Cp = $3000) or IsBidiControl(M.Text, J) then Break;
      S2 := OtScriptOf(Cp);
      if (S2 <> Scr) and not ((S2 = 'DFLT') and ((TxMarkKind(Cp) <> 0) or (Cp = $200C) or (Cp = $200D) or
        (Cp = $25CC) or (Cp = $0640) or ((Cp >= $FE00) and (Cp <= $FE0F)))) then Break;
      SetLength(Codes, Length(Codes) + 1);
      SetLength(UnitOf, Length(UnitOf) + 1);
      Codes[High(Codes)] := Cp;
      UnitOf[High(UnitOf)] := J - I;
      Inc(J, U);
    end;
    if Length(Codes) = 0 then Exit;
    Bf := 0;
    if (I > 1) and (M.Text[I - 1] <> #13) then Bf := LastCode(Copy(M.Text, Max(1, I - 2), I - Max(1, I - 2)));
    Aft := 0;
    if (J <= N) and (M.Text[J] <> #13) then Aft := TxCodeAt(M.Text, J, U);
    Fl := 0;
    if St.Ligatures then Fl := Fl or TxsLiga;
    if St.DLigatures then Fl := Fl or TxsDLig;
    if St.KernMode <> tkNone then Fl := Fl or TxsKern;
    if not R.FontShapeRun(AF, Codes, Bf, Aft, Scr, Fl, Gl, Upem, St.Lang) then Exit;
    Sc := Sz / Upem;
    SX := TxScaleOf(St.HScale);
    SY := TxScaleOf(St.VScale);
    Trk := (St.Tracking + St.Kern) / 1000 * St.Size * Scale;
    if NG + Length(Gl) + 1 > Length(Glyphs) then SetLength(Glyphs, NG + Length(Gl) + N + 1);
    NG0 := NG;
    G0 := NG;
    GEnd := 0;
    for K := 0 to High(Gl) do
    begin
      if (K = 0) or (Gl[K].Cluster <> Gl[K - 1].Cluster) then
      begin
        (* a new cluster: its characters up to the next one's *)
        if (Gl[K].Cluster < 0) or (Gl[K].Cluster > High(UnitOf)) then
        begin
          NG := NG0;
          Exit;
        end;
        GStart := UnitOf[Gl[K].Cluster];
        Q := K + 1;
        while (Q <= High(Gl)) and (Gl[Q].Cluster = Gl[K].Cluster) do Inc(Q);
        if Q <= High(Gl) then
        begin
          if (Gl[Q].Cluster < 0) or (Gl[Q].Cluster > High(UnitOf)) then
          begin
            NG := NG0;
            Exit;
          end;
          GEnd := UnitOf[Gl[Q].Cluster];
        end
        else GEnd := J - I;
        if (GEnd <= GStart) or ((K = 0) and (GStart <> 0)) then
        begin
          NG := NG0;
          Exit;
        end;
        G0 := NG;
        Glyphs[NG].Index := I - 1 + GStart;
        Glyphs[NG].Count := GEnd - GStart;
        Glyphs[NG].Ch := Copy(M.Text, I + GStart, GEnd - GStart);
      end
      else
      begin
        Glyphs[NG].Index := Glyphs[G0].Index;
        Glyphs[NG].Count := 0;
        Glyphs[NG].Ch := TxCodeStr(Codes[Gl[K].Cluster]);
        if Gl[K].Gid <= 0 then Glyphs[NG].Ch := '';
      end;
      Glyphs[NG].Font := AF;
      Glyphs[NG].Run := M.RunIndexAt(I - 1);
      Glyphs[NG].Shift := St.BaselineShift * Scale;
      Glyphs[NG].Brk := False;
      Glyphs[NG].Space := False;
      Glyphs[NG].Level := Lv;
      Glyphs[NG].SX := SX;
      Glyphs[NG].SY := SY;
      Glyphs[NG].X := 0;
      Glyphs[NG].Adv := Gl[K].XAdv * Sc * SX;
      Glyphs[NG].OffX := Gl[K].XOff * Sc * SX;
      Glyphs[NG].OffY := Gl[K].YOff * Sc * SY;
      Glyphs[NG].Gid := Max(0, Gl[K].Gid);
      Glyphs[NG].MarkG := Ord(Gl[K].Mark and (Gl[K].XAdv = 0));
      Glyphs[NG].LigComp := 0;
      Glyphs[NG].Shaped := True;
      Inc(NG);
      (* the cluster's tracking on its last spacing glyph *)
      if (K = High(Gl)) or (Gl[K + 1].Cluster <> Gl[K].Cluster) then
      begin
        Last := G0;
        for Q := G0 to NG - 1 do
          if Glyphs[Q].Adv <> 0 then Last := Q;
        Glyphs[Last].Adv := Glyphs[Last].Adv + Trk;
      end;
    end;
    Result := J - I;
  end;
  (* text15: a plain glyph ligatures and contextual alternates may take:
     one character (or a space, for the contexts), no marks, not
     substituted, left to right, of a script without a shaper of its own *)
  function LigaGlyph(J: Integer): Boolean;
  begin
    Result := False;
    if Glyphs[J].Shaped or Glyphs[J].Brk or (Glyphs[J].Ch = '') or (Glyphs[J].Ch = #9) or
      (Glyphs[J].Gid <> 0) or (Glyphs[J].MarkG <> 0) or not TxSingleCode(Glyphs[J].Ch) or Odd(Glyphs[J].Level) then Exit;
    if (J + 1 < NG) and (Glyphs[J + 1].MarkG <> 0) then Exit;
    Result := TxsShaperOf(OtScriptOf(FirstCode(Glyphs[J].Ch))) = TxsDefault;
  end;

  (* the font's ligatures over the glyphs [J, Q): the glyph run shortened;
     the index after the run *)
  function Ligate(J, Q: Integer): Integer;
  var
    Gs, Src: TOtIntArray;
    K, Z, Cover, Cnt, D: Integer;
    Scr, S2: string;
    St2: TTxStyle;
    Fl: Integer;
    CanOut: Boolean;
    C2: Cardinal;
    Tmp: TTxGlyphArray;
    Trk: Single;
  begin
    Result := Q;
    SetLength(Gs, Q - J);
    Scr := 'latn';
    for K := J to Q - 1 do
    begin
      Gs[K - J] := R.FontGlyphOf(Glyphs[K].Font, FirstCode(Glyphs[K].Ch));
      if Gs[K - J] <= 0 then Exit;
      S2 := OtScriptOf(FirstCode(Glyphs[K].Ch));
      if (Scr = 'latn') and (S2 <> 'DFLT') then Scr := S2;
    end;
    St2 := M.Runs[Glyphs[J].Run].Style;
    Fl := 0;
    if St2.Ligatures then Fl := Fl or TxsLiga;
    if St2.DLigatures then Fl := Fl or TxsDLig;
    if not R.FontLigatures(Glyphs[J].Font, Scr, Fl, Gs, Src, St2.Lang) then Exit;
    (* each glyph from a run of the inputs, in order *)
    if (Length(Gs) = 0) or (Length(Gs) > Q - J) or (Length(Src) <> Length(Gs)) or (Src[0] <> 0) then Exit;
    for K := 1 to High(Src) do
      if Src[K] <= Src[K - 1] then Exit;
    CanOut := R.CanDrawGlyphIds(Glyphs[J].Font);
    Trk := (St2.Tracking + St2.Kern) / 1000 * St2.Size * Scale;
    SetLength(Tmp, Length(Gs));
    for K := 0 to High(Gs) do
    begin
      if K < High(Gs) then Cover := Src[K + 1] - Src[K] else Cover := Q - J - Src[K];
      Tmp[K] := Glyphs[J + Src[K]];
      Cnt := 0;
      for Z := Src[K] to Src[K] + Cover - 1 do
      begin
        Inc(Cnt, Glyphs[J + Z].Count);
        (* spaces are in the run for the contexts, never in a ligature *)
        if (Cover > 1) and Glyphs[J + Z].Space then Exit;
      end;
      Tmp[K].Count := Cnt;
      if (Cover > 1) or (Gs[K] <> R.FontGlyphOf(Tmp[K].Font, FirstCode(Tmp[K].Ch))) then
      begin
        C2 := R.FontCharOfGlyph(Tmp[K].Font, Gs[K]);
        if CanOut then Tmp[K].Gid := Gs[K]
        else if C2 <> 0 then Tmp[K].Ch := TxCodeStr(C2)
        else Exit;
        Tmp[K].Adv := R.FontGlyphAdvance(Tmp[K].Font, Gs[K]) * Tmp[K].SX + Cover * Trk;
      end;
    end;
    (* the run's other glyphs drawn by outline too: the platform's text
       drawing need not place a glyph where the outlines do (Wine's
       Direct2D draws a little to the right) *)
    if CanOut then
      for K := 0 to High(Gs) do
        if (Tmp[K].Gid = 0) and not Tmp[K].Space then Tmp[K].Gid := Gs[K];
    D := (Q - J) - Length(Gs);
    for K := 0 to High(Tmp) do Glyphs[J + K] := Tmp[K];
    if D > 0 then
    begin
      for K := Q to NG - 1 do Glyphs[K - D] := Glyphs[K];
      Dec(NG, D);
    end;
    Result := Q - D;
  end;
  (* ---- end text15 ---- *)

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
  TxGraphemeBounds(M.Text, Flow.GrBound); (* rtl14 *)
  Cache.Family := #0;
  (* 0. textplus: bidi levels and Arabic shaping, per paragraph *)
  SetLength(CharLevel, N);
  SetLength(ParaLv, M.ParaCount);
  Shaped := M.Text;
  AnyRtl := BidiNeeded(M.Text);
  Clusters := R.ShapesClusters;
  for P := 0 to M.ParaCount - 1 do
  begin
    M.ParaRange(P, PSt, PSp);
    ParaLv[P] := 0;
    if not AnyRtl then
    begin
      for Q := PSt to PSp - 1 do CharLevel[Q] := 0;
      Continue;
    end;
    PLv := PSp;
    if (PLv > PSt) and (M.Text[PLv] = #13) then Dec(PLv);
    ParaText := Copy(M.Text, PSt + 1, PLv - PSt);
    BidiResolve(ParaText, -1, PLevels, PLv);
    ParaLv[P] := PLv;
    for Q := PSt to PSp - 1 do
      if Q - PSt < Length(PLevels) then CharLevel[Q] := PLevels[Q - PSt]
      else CharLevel[Q] := PLv;
    ParaText := ArabicShape(ParaText);
    for Q := 1 to Length(ParaText) do Shaped[PSt + Q] := ParaText[Q];
  end;
  (* 1. glyphs *)
  SetLength(Glyphs, N);
  NG := 0;
  I := 1;
  while I <= N do
  begin
    St := M.StyleAt(I - 1);
    (* ---- text15 ---- *)
    K := ShapeSegment(I, St);
    if K > 0 then
    begin
      Inc(I, K);
      Continue;
    end;
    (* ---- end text15 ---- *)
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
    (* textplus: the shaped form, lam-alef ligatures, mirrored brackets,
       combining marks and shaped clusters *)
    if (K = 1) and (Shaped[I] <> M.Text[I]) and (Shaped[I] <> #0) then Disp := Shaped[I];
    while (I + K <= N) and (Shaped[I + K] = #0) do
    begin
      Ch := Ch + M.Text[I + K];
      Inc(K);
    end;
    if (K = 1) and Odd(CharLevel[I - 1]) then
    begin
      Cp := BidiMirror(Ord(Disp[1]));
      if Cp <> Cardinal(Ord(Disp[1])) then Disp := WideChar(Cp);
    end;
    if Clusters and (Ch <> #13) and (Ch <> TxLineBreak) and IsComplexScript(Ord(M.Text[I])) then
      while (I + K <= N) and (M.Text[I + K] <> #13) and (M.RunIndexAt(I + K - 1) = M.RunIndexAt(I - 1)) and
        (IsComplexScript(Ord(M.Text[I + K])) or IsCombiningMark(Ord(M.Text[I + K]))) do
      begin
        Ch := Ch + M.Text[I + K];
        Disp := Disp + M.Text[I + K];
        Inc(K);
      end;
    (* ---- text13: a base and its combining marks: composed where the
       font has the precomposed character (HarfBuzz's normalisation), the
       marks left over drawn as glyphs of their own where the font's GPOS
       attaches them (positioned with the run, FontPositions) *)
    NMk := 0;
    NLeft := 0;
    BaseGid := 0;
    if TxSeparateMarks and (Ch <> #13) and (Ch <> TxLineBreak) then
    begin
      if not TxShapeMarks14 then
      begin
        if (Length(Disp) = K) and not Odd(CharLevel[I - 1]) and not IsComplexScript(FirstCode(Disp)) and
          (St.KernMode <> tkNone) then
          MarkCluster(I, K, St, Sz, False, Disp, NMk, NLeft, MkLeft, MkGid, MkComp, BaseGid);
      end
      (* ---- rtl14: any direction, script (but those a platform shapes as
         clusters, and the Indic ones HarfBuzz reorders), kerning ---- *)
      else if TxSingleCode(Disp) and not (Clusters and IsComplexScript(FirstCode(Disp))) and
        not TxReorderingScript(FirstCode(Disp)) then
        MarkCluster(I, K, St, Sz, Odd(CharLevel[I - 1]), Disp, NMk, NLeft, MkLeft, MkGid, MkComp, BaseGid);
    end;
    if NMk > 0 then
    begin
      Ch := Copy(M.Text, I, K + NMk);
      Inc(K, NMk);
    end;
    (* ---- end text13 ---- *)
    if (Ch <> #13) and (Ch <> TxLineBreak) then
      while I + K <= N do
      begin
        if IsCombiningMark(Ord(M.Text[I + K])) then
        begin
          Ch := Ch + M.Text[I + K];
          Disp := Disp + M.Text[I + K];
          Inc(K);
        end
        (* rtl14: a mark outside the BMP (a surrogate pair) too *)
        else if TxShapeMarks14 and (Ord(M.Text[I + K]) >= $D800) and (Ord(M.Text[I + K]) <= $DBFF) and
          (TxMarkKind(TxCodeAt(M.Text, I + K, QK)) = 1) and (QK = 2) then
        begin
          Ch := Ch + Copy(M.Text, I + K, 2);
          Disp := Disp + Copy(M.Text, I + K, 2);
          Inc(K, 2);
        end
        else Break;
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
    Glyphs[NG].Brk := (Ch = #13) or (Ch = TxLineBreak); (* text4: a line break too *)
    Glyphs[NG].Space := (Ch = ' ') or (Ch = #9) or (Ch = #$3000) or (Ch = #$A0);
    Glyphs[NG].Level := CharLevel[I - 1];
    (* text3: horizontal / vertical scale *)
    Glyphs[NG].SX := TxScaleOf(St.HScale);
    Glyphs[NG].SY := TxScaleOf(St.VScale);
    if Glyphs[NG].Brk then Glyphs[NG].Adv := 0
    else if Ch = #9 then Glyphs[NG].Adv := R.Advance(F, ' ') * 4 * Glyphs[NG].SX
    else if IsBidiControl(M.Text, I) then
    begin
      (* text3: the invisible bidi controls *)
      Glyphs[NG].Adv := 0;
      Glyphs[NG].Ch := '';
    end
    else Glyphs[NG].Adv := R.Advance(F, Disp) * Glyphs[NG].SX + (St.Tracking + St.Kern) / 1000 * St.Size * Scale;
    Glyphs[NG].X := 0;
    Glyphs[NG].OffX := 0;
    Glyphs[NG].OffY := 0;
    (* ---- rtl14: a substituted base: its own advance ---- *)
    Glyphs[NG].Gid := BaseGid;
    Glyphs[NG].MarkG := 0;
    Glyphs[NG].LigComp := 0;
    Glyphs[NG].Shaped := False; (* text15 *)
    if (BaseGid > 0) and not Glyphs[NG].Brk then
      Glyphs[NG].Adv := R.FontGlyphAdvance(F, BaseGid) * Glyphs[NG].SX + (St.Tracking + St.Kern) / 1000 * St.Size * Scale;
    (* ---- end rtl14 ---- *)
    Inc(NG);
    (* ---- text13: the marks as glyphs of their own (no advance, no
       text of their own: the base glyph holds the cluster) ---- *)
    for QK := 0 to NLeft - 1 do
    begin
      Glyphs[NG] := Glyphs[NG - 1 - QK];
      Glyphs[NG].Count := 0;
      Glyphs[NG].Ch := MkLeft[QK];
      Glyphs[NG].Adv := 0;
      Glyphs[NG].Space := False;
      Glyphs[NG].Brk := False;
      (* rtl14 *)
      Glyphs[NG].MarkG := 1;
      Glyphs[NG].Gid := 0;
      Glyphs[NG].LigComp := 0;
      if QK <= High(MkGid) then Glyphs[NG].Gid := MkGid[QK];
      if QK <= High(MkComp) then Glyphs[NG].LigComp := MkComp[QK];
      Inc(NG);
    end;
    (* ---- end text13 ---- *)
    Inc(I, K);
  end;
  SetLength(Glyphs, NG);
  (* 1a. text15: ligatures and contextual alternates *)
  if TxShapeComplex15 then
  begin
    J := 0;
    while J < NG do
    begin
      if not LigaGlyph(J) then
      begin
        Inc(J);
        Continue;
      end;
      Q := J + 1;
      while (Q < NG) and LigaGlyph(Q) and SameKernFont(Glyphs[J], Glyphs[Q]) and (Glyphs[Q].Run = Glyphs[J].Run) do
        Inc(Q);
      (* text16: one glyph too, for its language's forms *)
      if (Q - J >= 2) or R.FontHasLangForms(Glyphs[J].Font, OtScriptOf(FirstCode(Glyphs[J].Ch)),
        M.Runs[Glyphs[J].Run].Style.Lang) then J := Ligate(J, Q) else J := Q;
    end;
    SetLength(Glyphs, NG);
  end;
  (* 1b. textplus: the font's kerning between neighbours of one font and
     direction. text4: runs of glyphs of one font, scale, direction and
     script are positioned by the font's tables as HarfBuzz positions
     them (FontPositions: advances and placements); where the tables
     are not available, the rasterizer's pair kerning (the pair is in
     visual order and changes the advance of the glyph on the left) *)
  J := 0;
  while J < NG do
  begin
    if not KernableGlyph(M, Glyphs, J) then
    begin
      Inc(J);
      Continue;
    end;
    (* the segment J .. Q - 1 *)
    SegScript := OtScriptOf(FirstCode(Glyphs[J].Ch));
    SegNone := M.Runs[Glyphs[J].Run].Style.KernMode = tkNone; (* rtl14 *)
    Q := J + 1;
    while (Q < NG) and KernableGlyph(M, Glyphs, Q) and SameKernFont(Glyphs[J], Glyphs[Q]) and
      ((M.Runs[Glyphs[Q].Run].Style.KernMode = tkNone) = SegNone) do
    begin
      Sc2 := OtScriptOf(FirstCode(Glyphs[Q].Ch));
      if (Sc2 <> 'DFLT') and (SegScript <> 'DFLT') and (Sc2 <> SegScript) then Break;
      if SegScript = 'DFLT' then SegScript := Sc2;
      Inc(Q);
    end;
    SetLength(SegChars, Q - J);
    for QK := J to Q - 1 do SegChars[QK - J] := Glyphs[QK].Ch;
    (* ---- rtl14: the glyphs substituted, the marks, the ligature
       components; without kerning only the marks are positioned ---- *)
    SetLength(SegGids, Q - J);
    SetLength(SegMarks, Q - J);
    SetLength(SegComps, Q - J);
    SegHasMark := False;
    for QK := J to Q - 1 do
    begin
      SegGids[QK - J] := Glyphs[QK].Gid;
      SegMarks[QK - J] := Ord((Glyphs[QK].MarkG <> 0) or ((FirstCode(Glyphs[QK].Ch) > $FFFF) and
        (TxMarkKind(FirstCode(Glyphs[QK].Ch)) = 1)));
      SegComps[QK - J] := Glyphs[QK].LigComp;
      if Glyphs[QK].MarkG <> 0 then SegHasMark := True;
    end;
    if SegNone then SegFeats := 'mark mkmk' else SegFeats := '';
    if SegNone and not SegHasMark then
    (* ---- end rtl14 ---- *)
    else if R.FontPositionsG(Glyphs[J].Font, SegChars, SegGids, SegMarks, SegComps, SegFeats, '', SegAdj) then
    begin
      for QK := J to Q - 1 do
      begin
        Glyphs[QK].Adv := Glyphs[QK].Adv + SegAdj[QK - J].DAdv * Glyphs[QK].SX;
        Glyphs[QK].OffX := SegAdj[QK - J].DX * Glyphs[QK].SX;
        Glyphs[QK].OffY := SegAdj[QK - J].DY * Glyphs[QK].SY;
      end;
    end
    else if (Q - J > 1) and not SegNone then
      for QK := J to Q - 2 do
        if Odd(Glyphs[QK].Level) then
        begin
          KernV := R.Kerning(Glyphs[QK].Font, Glyphs[QK + 1].Ch, Glyphs[QK].Ch) * Glyphs[QK].SX;
          Glyphs[QK + 1].Adv := Glyphs[QK + 1].Adv + KernV;
        end
        else
        begin
          KernV := R.Kerning(Glyphs[QK].Font, Glyphs[QK].Ch, Glyphs[QK + 1].Ch) * Glyphs[QK].SX;
          Glyphs[QK].Adv := Glyphs[QK].Adv + KernV;
        end;
    J := Q;
  end;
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
      (* text3: the vertical scale stretches the glyphs from the baseline *)
      A := A * Glyphs[J].SY;
      D := D * Glyphs[J].SY;
      St := M.Runs[Glyphs[J].Run].Style;
      if St.AutoLeading then Lead := Para.AutoLeadFactor * St.Size * Scale
      else Lead := St.Leading * Scale;
      if A + Glyphs[J].Shift > Asc then Asc := A + Glyphs[J].Shift;
      if D - Glyphs[J].Shift > Desc then Desc := D - Glyphs[J].Shift;
      if Lead > MaxLead then MaxLead := Lead;
    end;
    Flow.Lines[I].Ascent := Asc;
    Flow.Lines[I].Descent := Desc;
    Flow.Lines[I].ParaLevel := ParaLv[Min(Flow.Lines[I].Para, High(ParaLv))];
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
      Glyphs[J].Line := I;
      if Glyphs[J].Space and (J <= K) then
      begin
        Glyphs[J].Adv := Glyphs[J].Adv + Extra;
      end;
    end;
    (* textplus: the content (up to K) in visual order (L1, L2); hanging
       spaces and the break follow it in the paragraph's direction *)
    ContentLast := K;
    NV := ContentLast - Flow.Lines[I].FirstGlyph + 1;
    if NV < 0 then NV := 0;
    SetLength(LineLv, NV);
    for J := 0 to NV - 1 do
    begin
      LineLv[J] := Glyphs[Flow.Lines[I].FirstGlyph + J].Level;
      if Glyphs[Flow.Lines[I].FirstGlyph + J].Ch = #9 then LineLv[J] := Flow.Lines[I].ParaLevel;
    end;
    (* trailing white space of the content keeps the paragraph level (L1) *)
    J := NV - 1;
    while (J >= 0) and Glyphs[Flow.Lines[I].FirstGlyph + J].Space do
    begin
      LineLv[J] := Flow.Lines[I].ParaLevel;
      Glyphs[Flow.Lines[I].FirstGlyph + J].Level := LineLv[J];
      Dec(J);
    end;
    BidiVisualOrder(LineLv, Order);
    for Q := 0 to NV - 1 do
    begin
      QK := Flow.Lines[I].FirstGlyph + Order[Q];
      Glyphs[QK].X := X;
      X := X + Glyphs[QK].Adv;
    end;
    if Odd(Flow.Lines[I].ParaLevel) then X := Flow.Lines[I].X0;
    for J := ContentLast + 1 to Flow.Lines[I].FirstGlyph + Flow.Lines[I].GlyphCount - 1 do
    begin
      Glyphs[J].Level := Flow.Lines[I].ParaLevel;
      if Odd(Flow.Lines[I].ParaLevel) then
      begin
        X := X - Glyphs[J].Adv;
        Glyphs[J].X := X;
      end
      else
      begin
        Glyphs[J].X := X;
        X := X + Glyphs[J].Adv;
      end;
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

(* ---- rtl14 ---- *)
function TTxFlow.CaretStop(Index: Integer): Boolean;
begin
  Result := (Index <= 0) or (Index >= TextLen) or (Length(GrBound) <> TextLen + 1) or GrBound[Index];
end;

function TTxFlow.NextStop(Index: Integer): Integer;
begin
  if Index >= TextLen then
  begin
    Result := Index + 1;
    Exit;
  end;
  if Index < 0 then Index := -1;
  Result := Index + 1;
  while not CaretStop(Result) do Inc(Result);
end;

function TTxFlow.PrevStop(Index: Integer): Integer;
begin
  if Index > TextLen then Index := TextLen + 1;
  Result := Index - 1;
  if Result <= 0 then
  begin
    Result := 0;
    Exit;
  end;
  while not CaretStop(Result) do Dec(Result);
end;
(* ---- end rtl14 ---- *)

function TTxFlow.GlyphOfIndex(Index: Integer): Integer;
var
  J: Integer;
begin
  for J := 0 to High(Glyphs) do
    if (Index >= Glyphs[J].Index) and (Index < Glyphs[J].Index + Glyphs[J].Count) then
    begin
      Result := J;
      Exit;
    end;
  Result := -1;
end;

(* textplus: the caret is at the leading edge of the glyph after it: the
   left edge in left-to-right text, the right edge in right-to-left text;
   at the end of a line, at the trailing edge of the glyph before it *)
function TTxFlow.CaretPos(Index: Integer; out X, Top, Bottom: Single): Integer;
var
  L, J, JPrev: Integer;
  K, NIn, NBefore: Integer; (* rtl14 *)
  Fr: Single;
begin
  X := 0;
  Top := 0;
  Bottom := 0;
  Result := 0;
  if Length(Lines) = 0 then Exit;
  L := LineOfIndex(Index);
  Result := L;
  X := Lines[L].X0;
  if Odd(Lines[L].ParaLevel) then X := Lines[L].X0 + Lines[L].Width;
  Top := Lines[L].Baseline - Lines[L].Ascent;
  Bottom := Lines[L].Baseline + Lines[L].Descent;
  (* ---- rtl14: inside a glyph of several clusters (a ligature, a shaped
     cluster): the share of its clusters before the caret ---- *)
  for J := Lines[L].FirstGlyph to Lines[L].FirstGlyph + Lines[L].GlyphCount - 1 do
    if (Glyphs[J].Index < Index) and (Index < Glyphs[J].Index + Glyphs[J].Count) and not Glyphs[J].Brk then
    begin
      NIn := 0;
      NBefore := 0;
      for K := Glyphs[J].Index + 1 to Glyphs[J].Index + Glyphs[J].Count - 1 do
        if CaretStop(K) then
        begin
          Inc(NIn);
          if K <= Index then Inc(NBefore);
        end;
      Fr := NBefore / (NIn + 1);
      if Odd(Glyphs[J].Level) then X := Glyphs[J].X + Glyphs[J].Adv * (1 - Fr)
      else X := Glyphs[J].X + Glyphs[J].Adv * Fr;
      Exit;
    end;
  (* ---- end rtl14 ---- *)
  JPrev := -1;
  for J := Lines[L].FirstGlyph to Lines[L].FirstGlyph + Lines[L].GlyphCount - 1 do
  begin
    if Glyphs[J].Index >= Index then
    begin
      if Glyphs[J].Brk and (JPrev >= 0) then Break; (* the line's end: after the glyph before *)
      if Odd(Glyphs[J].Level) then X := Glyphs[J].X + Glyphs[J].Adv else X := Glyphs[J].X;
      Exit;
    end;
    JPrev := J;
  end;
  if JPrev >= 0 then
  begin
    if Odd(Glyphs[JPrev].Level) then X := Glyphs[JPrev].X
    else X := Glyphs[JPrev].X + Glyphs[JPrev].Adv;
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
  I, L, J, Idx, LEnd: Integer;
  Best, D, Mid, CX, T, B: Single;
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
  (* textplus: the caret position of the line nearest to X (works for
     mixed directions) *)
  LEnd := LineEndIndex(L);
  Result := Lines[L].Start;
  Best := 1E30;
  Idx := Lines[L].Start;
  while Idx <= LEnd do
  begin
    CaretPos(Idx, CX, T, B);
    D := Abs(CX - X);
    if D < Best - 1e-4 then
    begin
      Best := D;
      Result := Idx;
    end;
    (* rtl14: the next caret stop (grapheme clusters) *)
    J := Idx;
    Idx := NextStop(Idx);
    if (J < LEnd) and (Idx > LEnd) then Idx := LEnd;
  end;
end;

function TTxFlow.VisualMove(Index, Dir: Integer): Integer;
var
  L, Idx, J, LEnd, Best: Integer;
  CX, X, T, B, BestX: Single;
  Found: Boolean;
begin
  Result := Index;
  if Length(Lines) = 0 then Exit;
  L := LineOfIndex(Index);
  (* plain left-to-right line: the logical neighbour *)
  Found := Odd(Lines[L].ParaLevel);
  for J := Lines[L].FirstGlyph to Lines[L].FirstGlyph + Lines[L].GlyphCount - 1 do
    if Odd(Glyphs[J].Level) then Found := True;
  if not Found then
  begin
    (* rtl14: by grapheme clusters *)
    if Dir > 0 then Result := NextStop(Index) else Result := PrevStop(Index);
    if Result < 0 then Result := 0;
    if Result > TextLen then Result := TextLen;
    Exit;
  end;
  CaretPos(Index, X, T, B);
  LEnd := LineEndIndex(L);
  Best := -1;
  BestX := 0;
  Idx := Lines[L].Start;
  while Idx <= LEnd do
  begin
    if Idx <> Index then
    begin
      CaretPos(Idx, CX, T, B);
      if ((Dir > 0) and (CX > X + 1e-3)) or ((Dir < 0) and (CX < X - 1e-3)) then
        if (Best < 0) or (Abs(CX - X) < Abs(BestX - X) - 1e-4) then
        begin
          Best := Idx;
          BestX := CX;
        end;
    end;
    (* rtl14: the next caret stop *)
    J := Idx;
    Idx := NextStop(Idx);
    if (J < LEnd) and (Idx > LEnd) then Idx := LEnd;
  end;
  if Best >= 0 then
  begin
    Result := Best;
    Exit;
  end;
  (* off the end of the line: the next / previous line, at its visual
     start / end *)
  if (Dir > 0) = not Odd(Lines[L].ParaLevel) then
  begin
    if L < High(Lines) then Result := Lines[L + 1].Start else Result := LEnd;
  end
  else
  begin
    if L > 0 then Result := LineEndIndex(L - 1) else Result := Lines[L].Start;
  end;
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

function TxModelWarp(M: TTxModel; Flow: TTxFlow): TTxWarp;
var
  L, T, R, B: Single;
  Sc: Double;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.Style := M.WarpStyleId;
  if Result.Style = twNone then Exit;
  Result.Bend := M.WarpBend / 100;
  Result.HDist := M.WarpHDist / 100;
  Result.VDist := M.WarpVDist / 100;
  Result.Vertical := M.WarpVertical;
  if Flow <> nil then Sc := Flow.Scale else Sc := 1;
  if M.IsBox then
  begin
    Result.L := M.BoxL * Sc;
    Result.T := M.BoxT * Sc;
    Result.R := M.BoxR * Sc;
    Result.B := M.BoxB * Sc;
  end
  else if (Flow <> nil) and Flow.Bounds(L, T, R, B) then
  begin
    Result.L := L;
    Result.T := T;
    Result.R := R;
    Result.B := B;
  end
  else Result.Style := twNone;
end;

procedure TxToDocWarped(M: TTxModel; Flow: TTxFlow; X, Y: Double; out DX, DY: Double);
var
  F: TTxFlow;
  W: TTxWarp;
  WX, WY: Double;
begin
  if not M.Warped then
  begin
    TxToDoc(M, X, Y, DX, DY);
    Exit;
  end;
  F := Flow;
  if F = nil then F := LayoutText(M, ActiveRasterizer, 1);
  try
    W := TxModelWarp(M, F);
    TxWarpPoint(W, X, Y, WX, WY);
    TxToDoc(M, WX, WY, DX, DY);
  finally
    if Flow = nil then F.Free;
  end;
end;

procedure TxFromDocWarped(M: TTxModel; Flow: TTxFlow; DX, DY: Double; out X, Y: Double);
var
  F: TTxFlow;
  W: TTxWarp;
  WX, WY: Double;
begin
  TxFromDoc(M, DX, DY, X, Y);
  if not M.Warped then Exit;
  F := Flow;
  if F = nil then F := LayoutText(M, ActiveRasterizer, 1);
  try
    W := TxModelWarp(M, F);
    WX := X;
    WY := Y;
    TxUnwarpPoint(W, WX, WY, X, Y);
  finally
    if Flow = nil then F.Free;
  end;
end;

procedure TxComposeTransform(M: TTxModel; G11, G12, G13, G21, G22, G23: Double);
var
  NXX, NXY, NYX, NYY, NTX, NTY: Double;
begin
  NXX := G11 * M.XX + G12 * M.XY;
  NXY := G21 * M.XX + G22 * M.XY;
  NYX := G11 * M.YX + G12 * M.YY;
  NYY := G21 * M.YX + G22 * M.YY;
  NTX := G11 * M.TX + G12 * M.TY + G13;
  NTY := G21 * M.TX + G22 * M.TY + G23;
  M.XX := NXX;
  M.XY := NXY;
  M.YX := NYX;
  M.YY := NYY;
  M.TX := NTX;
  M.TY := NTY;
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

(* text3: draws the glyphs G (positions in Cov's pixels) scaled by SX, SY
   about (AX, ABase) (the left of the segment on its baseline): they are
   drawn at their own size into a coverage raster of the unscaled space,
   which is then resampled into Cov (supersampled where it shrinks) *)
procedure DrawScaledGlyphs(R: TTxRasterizer; const F: TTxFont; const G: TTxDrawGlyphs; Cov: TRaster;
  AX, ABase, SX, SY, Asc, Desc: Single);
var
  T: TRaster;
  TG: TTxDrawGlyphs;
  I, X, Y, NX, NY, IX, IY, X0, Y0, X1, Y1, KX, KY, IX0, IY0: Integer;
  Pad, MaxX, TX, TY, FX, FY, Sum, V: Single;
  P: PPixel;
  F2: TTxFont;
  Up: Single;

  function TA(XI, YI: Integer): Single;
  begin
    if (XI < 0) or (YI < 0) or (XI >= T.Width) or (YI >= T.Height) then Result := 0
    else Result := T.PixelPtr(XI, YI)^.A;
  end;

begin
  if Length(G) = 0 then Exit;
  (* ---- text12: where the text is stretched, the glyphs are drawn at the
     larger size and resampled down (outlines scaled, as Photoshop draws
     them, not a small bitmap magnified) ---- *)
  Up := Max(SX, SY);
  if Up > 1 then
  begin
    F2 := F;
    F2.Size := F.Size * Up;
    SX := SX / Up;
    SY := SY / Up;
    Asc := Asc * Up;
    Desc := Desc * Up;
  end
  else
  begin
    F2 := F;
    Up := 1;
  end;
  (* ---- end text12 ---- *)
  Pad := F2.Size * 0.6 + 2;
  SetLength(TG, Length(G));
  MaxX := 0;
  for I := 0 to High(G) do
  begin
    TG[I].Ch := G[I].Ch;
    TG[I].Gid := G[I].Gid; (* rtl14 *)
    TG[I].X := (G[I].X - AX) / SX + Pad;
    (* text4: the glyph's own baseline (a placement moves it) *)
    TG[I].Y := Pad + Asc + (G[I].Y - ABase) / SY;
    MaxX := Max(MaxX, TG[I].X + F2.Size * 1.2 * Max(1, Length(G[I].Ch)));
  end;
  T := TRaster.Create(Max(1, Ceil(MaxX + Pad)), Max(1, Ceil(Asc + Desc + 2 * Pad)));
  try
    T.Clear(MakePixel(0, 0, 0, 0));
    R.DrawGlyphRun(F2, TG, T); (* rtl14: glyphs by index too *)
    (* the scaled box of T in Cov *)
    X0 := Max(0, Floor(AX - Pad * SX));
    X1 := Min(Cov.Width, Ceil(AX + (T.Width - Pad) * SX) + 1);
    Y0 := Max(0, Floor(ABase - (Pad + Asc) * SY));
    Y1 := Min(Cov.Height, Ceil(ABase + (T.Height - Pad - Asc) * SY) + 1);
    NX := Max(1, Ceil(1 / SX));
    NY := Max(1, Ceil(1 / SY));
    for Y := Y0 to Y1 - 1 do
      for X := X0 to X1 - 1 do
      begin
        Sum := 0;
        for KY := 0 to NY - 1 do
          for KX := 0 to NX - 1 do
          begin
            TX := (X + (KX + 0.5) / NX - AX) / SX + Pad - 0.5;
            TY := (Y + (KY + 0.5) / NY - ABase) / SY + Pad + Asc - 0.5;
            IX0 := Floor(TX);
            IY0 := Floor(TY);
            FX := TX - IX0;
            FY := TY - IY0;
            IX := IX0;
            IY := IY0;
            Sum := Sum + (1 - FX) * (1 - FY) * TA(IX, IY) + FX * (1 - FY) * TA(IX + 1, IY) +
              (1 - FX) * FY * TA(IX, IY + 1) + FX * FY * TA(IX + 1, IY + 1);
          end;
        V := Sum / (NX * NY);
        if V < 0.5 then Continue;
        P := Cov.PixelPtr(X, Y);
        if Round(V) > P^.A then P^.A := Min(255, Round(V));
      end;
  finally
    T.Free;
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
  SX, SY: Single;
  OffX0, OffX1, OffUp, OffDn: Single;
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
      (* text3: scaled glyphs *)
      SX := Flow.Glyphs[J0].SX;
      SY := Flow.Glyphs[J0].SY;
      if (SX <= 0) or (SY <= 0) then
      begin
        SX := 1;
        SY := 1;
      end;
      Pad := (F.Size * 0.35 + 2) * Max(1, Max(SX, SY));
      (* textplus: right-to-left glyphs run the other way *)
      X0 := Flow.Glyphs[J0].X;
      X1 := Flow.Glyphs[J0].X + Flow.Glyphs[J0].Adv;
      (* text4: and the placements *)
      OffX0 := 0;
      OffX1 := 0;
      OffUp := 0;
      OffDn := 0;
      for K := J0 to J - 1 do
      begin
        X0 := Min(X0, Flow.Glyphs[K].X);
        X1 := Max(X1, Flow.Glyphs[K].X + Flow.Glyphs[K].Adv);
        OffX0 := Min(OffX0, Flow.Glyphs[K].OffX);
        OffX1 := Max(OffX1, Flow.Glyphs[K].OffX);
        OffUp := Max(OffUp, Flow.Glyphs[K].OffY);
        OffDn := Max(OffDn, -Flow.Glyphs[K].OffY);
      end;
      Base := Flow.Lines[L].Baseline - Flow.Glyphs[J0].Shift;
      BX0 := Floor(X0 + OX - Pad + OffX0);
      BX1 := Ceil(X1 + OX + Pad + OffX1);
      BY0 := Floor(Base + OY - Asc * SY - Pad - OffUp);
      BY1 := Ceil(Base + OY + Desc * SY + Pad + OffDn);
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
          G[High(G)].Gid := Flow.Glyphs[K].Gid; (* rtl14 *)
          G[High(G)].X := Flow.Glyphs[K].X + Flow.Glyphs[K].OffX + OX - BX0;
          G[High(G)].Y := Base - Flow.Glyphs[K].OffY + OY - BY0;
        end;
        if Length(G) > 0 then
        begin
          if (Abs(SX - 1) < 1e-4) and (Abs(SY - 1) < 1e-4) then R.DrawGlyphRun(F, G, Cov)
          else DrawScaledGlyphs(R, F, G, Cov, X0 + OX - BX0, Base + OY - BY0, SX, SY, Asc, Desc);
        end;
        Th := Max(1, F.Size * 0.06 * SY);
        if St.Underline then
        begin
          UY := Base + OY - BY0 + F.Size * 0.1 * SY;
          CovBox(Cov, X0 + OX - BX0, UY, X1 + OX - BX0, UY + Th);
        end;
        if St.Strike then
        begin
          UY := Base + OY - BY0 - F.Size * 0.3 * SY;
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
      if (Flow.Glyphs[J].Font.Size * 0.35 + 2) * Max(1, Max(Flow.Glyphs[J].SX, Flow.Glyphs[J].SY)) > Pad then
        Pad := (Flow.Glyphs[J].Font.Size * 0.35 + 2) * Max(1, Max(Flow.Glyphs[J].SX, Flow.Glyphs[J].SY));
      X0 := Min(X0, Flow.Glyphs[J].X + Min(0, Flow.Glyphs[J].OffX));
      X1 := Max(X1, Flow.Glyphs[J].X + Flow.Glyphs[J].Adv + Max(0, Flow.Glyphs[J].OffX));
      (* text4: placements up and down *)
      Pad := Max(Pad, (Flow.Glyphs[J].Font.Size * 0.35 + 2) + Abs(Flow.Glyphs[J].OffY));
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

(* ---- text13: warped text ----------------------------------------------

   The flat text (Src, its pixel (0, 0) at text-space SL, ST) is carried
   through the warp forwards: a lattice of the text area (2 px cells, the
   warp evaluated at its nodes, then the transform A B C D TX TY), each
   cell two triangles, every output pixel inside a triangle sampled from
   the triangle's own linear map. Where the warp folds over (the strong
   distortions do near the ends) both layers are drawn, as Photoshop
   fills the warped outlines; strongly squeezed parts are sampled over
   the output pixel's footprint (NS x NS points). Dst's pixel (0, 0) is
   the document pixel (DL, DT). *)
procedure DrawWarped(Src: TRaster; SL, ST: Integer; const Warp: TTxWarp; A, B, C, D, TX, TY: Double;
  Dst: TRaster; DL, DT: Integer);
const
  Step = 2.0;
var
  Mesh: TTxWarpMesh;
  NX, NY, I, J, T: Integer;
  GX, GY, SX, SY: array of Double;
  X0s, Y0s, Wd, Ht, QX, QY, WX, WY: Double;
  N0, N1, N2: Integer;

  function SrcPx(XI, YI: Integer): TPixel;
  var
    P: TPixel;
  begin
    if (XI < 0) or (YI < 0) or (XI >= Src.Width) or (YI >= Src.Height) then P := MakePixel(0, 0, 0, 0)
    else P := Src.PixelPtr(XI, YI)^;
    SrcPx := P;
  end;

  procedure Tri(K0, K1, K2: Integer);
  var
    E1X, E1Y, E2X, E2Y, Det, AX, BX, AY, BY, J1X, J1Y, J2X, J2Y, Ext, PX, PY, Ua, Ub, FX, FY, OX, OY,
      WX0, WY0, W00, W10, W01, W11, SumA, SR, SG, SB: Double;
    XA, XB, YA, YB, X, Y, NS, Si, Sj, DX, DY: Integer;
    P00, P10, P01, P11, Q: TPixel;
    Pd: PPixel;
  begin
    E1X := GX[K1] - GX[K0];
    E1Y := GY[K1] - GY[K0];
    E2X := GX[K2] - GX[K0];
    E2Y := GY[K2] - GY[K0];
    Det := E1X * E2Y - E1Y * E2X;
    if Abs(Det) < 1e-9 then Exit;
    AX := E2Y / Det;
    BX := -E1Y / Det;
    AY := -E2X / Det;
    BY := E1X / Det;
    (* the source's change per output pixel across and down *)
    J1X := (SX[K1] - SX[K0]) * AX + (SX[K2] - SX[K0]) * BX;
    J1Y := (SY[K1] - SY[K0]) * AX + (SY[K2] - SY[K0]) * BX;
    J2X := (SX[K1] - SX[K0]) * AY + (SX[K2] - SX[K0]) * BY;
    J2Y := (SY[K1] - SY[K0]) * AY + (SY[K2] - SY[K0]) * BY;
    Ext := Max(Hypot(J1X, J1Y), Hypot(J2X, J2Y));
    NS := 1;
    if Ext > 2 then NS := Min(6, Ceil(Ext));
    XA := Max(0, Floor(Min(GX[K0], Min(GX[K1], GX[K2])) - 0.5));
    XB := Min(Dst.Width - 1, Ceil(Max(GX[K0], Max(GX[K1], GX[K2])) - 0.5));
    YA := Max(0, Floor(Min(GY[K0], Min(GY[K1], GY[K2])) - 0.5));
    YB := Min(Dst.Height - 1, Ceil(Max(GY[K0], Max(GY[K1], GY[K2])) - 0.5));
    for Y := YA to YB do
      for X := XA to XB do
      begin
        PX := X + 0.5 - GX[K0];
        PY := Y + 0.5 - GY[K0];
        Ua := AX * PX + AY * PY;
        Ub := BX * PX + BY * PY;
        if (Ua < -1e-7) or (Ub < -1e-7) or (Ua + Ub > 1 + 1e-7) then Continue;
        FX := SX[K0] + (SX[K1] - SX[K0]) * Ua + (SX[K2] - SX[K0]) * Ub;
        FY := SY[K0] + (SY[K1] - SY[K0]) * Ua + (SY[K2] - SY[K0]) * Ub;
        SumA := 0;
        SR := 0;
        SG := 0;
        SB := 0;
        for Sj := 0 to NS - 1 do
          for Si := 0 to NS - 1 do
          begin
            OX := (Si + 0.5) / NS - 0.5;
            OY := (Sj + 0.5) / NS - 0.5;
            WX0 := FX + J1X * OX + J2X * OY;
            WY0 := FY + J1Y * OX + J2Y * OY;
            DX := Floor(WX0);
            DY := Floor(WY0);
            if (DX < -1) or (DY < -1) or (DX >= Src.Width) or (DY >= Src.Height) then Continue;
            WX0 := WX0 - DX;
            WY0 := WY0 - DY;
            P00 := SrcPx(DX, DY);
            P10 := SrcPx(DX + 1, DY);
            P01 := SrcPx(DX, DY + 1);
            P11 := SrcPx(DX + 1, DY + 1);
            W00 := (1 - WX0) * (1 - WY0) * P00.A;
            W10 := WX0 * (1 - WY0) * P10.A;
            W01 := (1 - WX0) * WY0 * P01.A;
            W11 := WX0 * WY0 * P11.A;
            SumA := SumA + W00 + W10 + W01 + W11;
            SR := SR + W00 * P00.R + W10 * P10.R + W01 * P01.R + W11 * P11.R;
            SG := SG + W00 * P00.G + W10 * P10.G + W01 * P01.G + W11 * P11.G;
            SB := SB + W00 * P00.B + W10 * P10.B + W01 * P01.B + W11 * P11.B;
          end;
        if SumA / (NS * NS) < 0.5 then Continue;
        Q.R := Round(SR / SumA);
        Q.G := Round(SG / SumA);
        Q.B := Round(SB / SumA);
        Q.A := Min(255, Round(SumA / (NS * NS)));
        (* folded layers and shared edges: the stronger coverage *)
        Pd := Dst.PixelPtr(X, Y);
        if Q.A > Pd^.A then Pd^ := Q;
      end;
  end;

begin
  TxWarpMeshOf(Warp, Mesh);
  X0s := SL - 1;
  Y0s := ST - 1;
  Wd := Src.Width + 2;
  Ht := Src.Height + 2;
  NX := Max(1, Ceil(Wd / Step));
  NY := Max(1, Ceil(Ht / Step));
  SetLength(GX, (NX + 1) * (NY + 1));
  SetLength(GY, Length(GX));
  SetLength(SX, Length(GX));
  SetLength(SY, Length(GX));
  for J := 0 to NY do
    for I := 0 to NX do
    begin
      T := J * (NX + 1) + I;
      QX := X0s + Wd * I / NX;
      QY := Y0s + Ht * J / NY;
      TxWarpPointMesh(Warp, Mesh, QX, QY, WX, WY);
      GX[T] := A * WX + C * WY + TX - DL;
      GY[T] := B * WX + D * WY + TY - DT;
      SX[T] := QX - SL - 0.5;
      SY[T] := QY - ST - 0.5;
    end;
  for J := 0 to NY - 1 do
    for I := 0 to NX - 1 do
    begin
      N0 := J * (NX + 1) + I;
      N1 := N0 + 1;
      N2 := N0 + NX + 1;
      Tri(N0, N1, N2);
      Tri(N2 + 1, N2, N1);
    end;
end;
(* ---- end text13 ---- *)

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
  Warp: TTxWarp;
  Warped: Boolean;
  UX, UY: Double;
  RowOk: Boolean;
  Exit2: Boolean; (* text13 *)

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
    (* textplus: warped text is drawn through the warp (render space) *)
    Warp := TxModelWarp(M, Flow);
    Warped := TxWarpActive(Warp);
    if Warped then Direct := False;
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
        if Warped then TxWarpBounds(Warp, IL, IT, IL + I.Width, IT + I.Height, WX, WY, UX, UY);
        for K := 0 to 3 do
        begin
          if Warped then
          begin
            if (K and 1) = 0 then Cx := WX - 2 else Cx := UX + 2;
            if (K and 2) = 0 then Cy := WY - 2 else Cy := UY + 2;
          end
          else
          begin
            if (K and 1) = 0 then Cx := IL else Cx := IL + I.Width;
            if (K and 2) = 0 then Cy := IT else Cy := IT + I.Height;
          end;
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
        (* ---- text13: warped text through a lattice of the warp ---- *)
        if Warped then
        begin
          DrawWarped(I, IL, IT, Warp, A, B, C, D, M.TX, M.TY, Result, X0, Y0);
          Exit2 := True;
        end
        else Exit2 := False;
        if not Exit2 then
        (* ---- end text13 ---- *)
        for Y := 0 to Result.Height - 1 do
        begin
          RowOk := False;
          for X := 0 to Result.Width - 1 do
          begin
            Px := X0 + X + 0.5 - M.TX;
            Py := Y0 + Y + 0.5 - M.TY;
            (* q = Rinv p *)
            Qx := IA * Px + IC * Py;
            Qy := IB * Px + ID * Py;
            if Warped then
            begin
              (* the unwarped point, starting from the last one found *)
              if not RowOk then
              begin
                UX := Qx;
                UY := Qy;
              end;
              RowOk := TxUnwarpPoint(Warp, Qx, Qy, UX, UY);
              if not RowOk then Continue;
              Qx := UX;
              Qy := UY;
            end;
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
  Result.CmykData := Old.CmykData; (* cmykdata: the inks, checked against the pixels *)
  Old.CmykData := nil;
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
