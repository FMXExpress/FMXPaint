unit ImgOtKern;

(*
  FMXPaint - kerning and glyph positioning from a font's own tables,
  platform neutral, for live text (ImgTextLayer: TTxRasterizer.FontKerning
  and FontPositions).

    - OpenType GPOS, the lookups of the 'kern' feature, applied to a run
      of glyphs as HarfBuzz applies them (text4):
        * the script of the text (OtScriptOf / OtScriptTags: the script's
          tags in HarfBuzz's order, e.g. dev3, dev2, deva; then DFLT,
          dflt, latn), its language system when a language tag is given,
          else the default one (or the one tagged 'dflt'), and the
          required feature;
        * every lookup in lookup-list order over the whole run, each
          glyph tried with the lookup's subtables in order (the first that
          applies wins), glyphs skipped by the lookup flag (ignore base
          glyphs / ligatures / marks, mark attachment class, mark
          filtering set) through GDEF (without GDEF glyph classes, the
          characters' combining marks are the marks, as HarfBuzz
          synthesises them);
        * single adjustment (type 1, formats 1 and 2), pair adjustment
          (type 2, formats 1 and 2) with both glyphs' value records
          (XPlacement, YPlacement, XAdvance, YAdvance; the device and
          variation tables are parsed past and not applied, as HarfBuzz
          does at no particular ppem), a pair with a second value record
          consumes its second glyph; contextual (type 7) and chained
          contextual (type 8) positioning, formats 1 (glyphs), 2
          (classes) and 3 (coverages), whose nested lookups are applied
          at their sequence positions (nesting up to 8 deep); extension
          lookups (type 9). Cursive and mark attachment lookups (types 3
          to 6) are not applied (no 'kern' feature of the fonts checked
          uses them).
    - the legacy 'kern' table (the Microsoft version 0 and Apple version
      1 headers, horizontal format 0 subtables), used when the script's
      GPOS language system has no 'kern' feature (as HarfBuzz does),
      pairs across marks.
    - characters to glyphs through 'cmap' (formats 4 and 12, the Unicode
      subtables; symbol fonts through U+F000 + the code), units per em
      from 'head'.

  The tables come either one by one (the platform's font data, e.g. GDI
  GetFontData on Windows) or from a whole TrueType / OpenType file or
  collection (SfntTable).

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math;

type
  TOtIntArray = array of Integer;
  TOtCardArray = array of Cardinal;

  (* text4: a glyph's adjustment in font units (HarfBuzz's x_offset,
     y_offset, x_advance, y_advance); y up *)
  TOtPos = record
    XPlace, YPlace, XAdv, YAdv: Integer;
  end;
  TOtPosArray = array of TOtPos;

  (* a lookup's header *)
  TOtLookup = record
    Ofs, LType, Flag, MarkSet, NSub: Integer;
  end;

  TOtKern = class
  private
    FCmap, FGpos, FKern, FGdef: TBytes;
    FUpem: Integer;
    FCmapSub: Integer;      (* offset of the chosen cmap subtable, -1 = none *)
    FCmapSymbol: Boolean;
    FScripts: TStringList;  (* script tag | language -> lookup list (TOtLookups) *)
    FGposKern: Boolean;
    FGlyphClassDef, FMarkAttachDef, FMarkSets: Integer; (* GDEF offsets, 0 = none *)
    (* text12: glyph advances (hmtx), the GPOS features applied, the run's
       direction and attachments *)
    FHmtx: TBytes;
    FNumHM: Integer;
    FFeatures: string;
    FGposOk: Boolean;
    FRtl: Boolean;
    FChain, FAttType: TOtIntArray;
    (* the run being positioned *)
    FG: TOtIntArray;
    FMarks: TOtIntArray;    (* 1 = the character is a combining mark *)
    FP: TOtPosArray;
    FN: Integer;
    (* text13: the glyphs attached (cursive or mark) by the last Position *)
    FLastAtt: TOtIntArray;
    (* rtl14: the ligature component each mark follows (1-based, 0 = the
       last one) for the run being positioned, and the glyphs' characters *)
    FLigComp: TOtIntArray;
    FRevCmap: TOtCardArray;
    FRevDone: Boolean;
    function CollectKernLookups(const ScriptTag, LangTag, Feats: string; out L, KL: TOtIntArray;
      out HasKern: Boolean): Boolean;
    function KernTableValue(G1, G2: Integer): Integer;
    procedure ChooseCmap;
    function GlyphClass(I: Integer): Integer;
    function Skip(I: Integer; const Lk: TOtLookup): Boolean;
    function NextIdx(I: Integer; const Lk: TOtLookup): Integer;
    function PrevIdx(I: Integer; const Lk: TOtLookup): Integer;
    function GetLookup(Index: Integer; out Lk: TOtLookup): Boolean;
    function ApplyLookupAt(const Lk: TOtLookup; I, Depth: Integer; out Next: Integer): Boolean;
    function ApplySub(const Lk: TOtLookup; LType, Sub, I, Depth: Integer; out Next: Integer): Boolean;
    function ApplyValue(P, VF, I: Integer): Integer;
    function MatchItem(Mode, Sub, ArrP, K, ClassDef, Gl: Integer): Boolean;
    function MatchContext(const Lk: TOtLookup; Mode, Sub, I: Integer; InP, InCount, InSkip, InClass: Integer;
      BtP, BtCount, BtClass, LaP, LaCount, LaClass: Integer; var Pos: TOtIntArray): Boolean;
    procedure ApplyRecords(Pos: TOtIntArray; Count, RecP, NRec, Depth: Integer);
    function ApplyContext(const Lk: TOtLookup; LType, Sub, I, Depth: Integer; out Next: Integer): Boolean;
    (* text12: cursive and mark attachment *)
    procedure GetAnchor(P: Integer; out X, Y: Integer);
    function CrossOffset(G: Integer): Integer; (* text17 *)
    function ApplyMarkArray(MarkArr, MarkIdx, AnchP, Rows, Row, ClassCount, Base, I: Integer): Boolean;
    function ApplyCursive(const Lk: TOtLookup; Sub, I: Integer): Boolean;
    function ApplyMark(const Lk: TOtLookup; LType, Sub, I: Integer): Boolean;
    procedure ReverseCursive(I, NewParent: Integer);
    procedure Propagate(I, Nest: Integer);
    procedure SetFeatures(const Value: string);
    function WantFeature(const Tag: string): Boolean;
  public
    constructor Create;
    destructor Destroy; override;
    (* the tables (any may be empty); False when there is nothing to kern
       with (no cmap, or neither a GPOS 'kern' feature nor a kern table) *)
    function LoadTables(const Cmap, Head, Gpos, Kern: TBytes): Boolean; overload;
    (* text4: with GDEF (glyph classes for the lookup flags) *)
    function LoadTables(const Cmap, Head, Gpos, Kern, Gdef: TBytes): Boolean; overload;
    (* text12: with the glyph advances (hhea, hmtx), which cursive
       attachment and the placement of marks need *)
    function LoadTables(const Cmap, Head, Gpos, Kern, Gdef, Hhea, Hmtx: TBytes): Boolean; overload;
    (* text12: the advance of a glyph (hmtx), font units; 0 without hmtx *)
    function GlyphAdvance(G: Integer): Integer;
    (* the same from a .ttf / .otf / .ttc file's bytes *)
    function LoadFont(const Font: TBytes; FontIndex: Integer = 0): Boolean;
    function GlyphOf(C: Cardinal): Integer;
    (* the 'kern' lookups for a script tag (Script: an OpenType script tag
       or a script from OtScriptOf, '' = DFLT; Lang: a language system tag,
       '' = the default one) *)
    function LookupsFor(const Script: string; const Lang: string = ''): TOtIntArray;
    (* text4: positions a run of glyphs in logical order (Glyphs; Marks:
       1 for a combining-mark character, may be empty), all of one script
       and direction: the GPOS 'kern' lookups, else the kern table;
       Pos[i] is the change to glyph i (font units). False when the font
       has nothing to kern this script with (Pos is then all zero). *)
    function Position(const Glyphs, Marks: TOtIntArray; const Script, Lang: string; out Pos: TOtPosArray): Boolean;
    (* the same for characters: the glyphs through cmap, the script from
       the characters (the first one that has a script) *)
    function PositionChars(const Codes: TOtCardArray; const Lang: string; out Pos: TOtPosArray): Boolean;
    (* the kerning of the glyph pair in font units: the change of the two
       glyphs' advances (Script: an OpenType script tag, '' = DFLT) *)
    function GlyphKern(G1, G2: Integer; const Script: string = ''): Integer;
    (* the kerning of the character pair in font units *)
    function CharKern(C1, C2: Cardinal): Integer;
    (* text13: True when glyph I of the last Position was attached to
       another one (mark to base / ligature / mark, or cursive) *)
    function Attached(I: Integer): Boolean;
    (* text13: True when the script's language system has GPOS mark
       attachment ('mark' / 'mkmk' lookups) *)
    function HasMarkLookups(const Script: string): Boolean;
    (* ---- rtl14 ---- *)
    (* Position with the ligature component (1-based) each mark glyph
       follows, for mark-to-ligature attachment (0 = the last component,
       as before); LigComps may be empty *)
    function PositionLig(const Glyphs, Marks, LigComps: TOtIntArray; const Script, Lang: string;
      out Pos: TOtPosArray): Boolean;
    (* the lowest character cmap maps to glyph G (0 = none) *)
    function CharOfGlyph(G: Integer): Cardinal;
    (* the 'cmap' table loaded *)
    property CmapData: TBytes read FCmap;
    (* the GDEF table loaded *)
    property GdefData: TBytes read FGdef;
    (* ---- end rtl14 ---- *)
    property UnitsPerEm: Integer read FUpem;
    (* True when the font has a GPOS 'kern' feature (the kern table is
       then not used) *)
    property HasGposKern: Boolean read FGposKern;
    (* text12: the GPOS features applied by Position, tags separated by
       spaces; 'kern' by default (as before), OtAllGposFeatures for all of
       HarfBuzz's horizontal positioning features *)
    property Features: string read FFeatures write SetFeatures;
  end;

(* the table Tag ('GPOS') of the font (FontIndex for collections) *)
function SfntTable(const Font: TBytes; const Tag: string; FontIndex: Integer; out Data: TBytes): Boolean;
(* the number of fonts in a font file (1 for a single font, 0 = not a font) *)
function SfntFontCount(const Font: TBytes): Integer;
(* the script of a character as an OpenType script tag of the old style
   ('latn', 'cyrl', 'grek', 'hebr', 'arab', 'deva', 'beng', 'hani', ...;
   'DFLT' for common and inherited characters: digits, punctuation,
   marks) *)
function OtScriptOf(C: Cardinal): string;
(* text4: the tags HarfBuzz looks for, in order, for a script from
   OtScriptOf (e.g. 'deva' -> dev3, dev2, deva), one per line *)
function OtScriptTags(const Script: string): string;
(* text4: True for a non-spacing mark (general category Mn, the marks
   HarfBuzz synthesises when a font has no GDEF classes) in the common
   ranges *)
function OtIsMark(C: Cardinal): Boolean;

(* ---- rtl14: the table readers, for ImgOtGsub and ImgGlyphOutline ---- *)
function OtU16(const D: TBytes; P: Integer): Integer;
function OtS16(const D: TBytes; P: Integer): Integer;
function OtU32(const D: TBytes; P: Integer): Cardinal;
function OtTag(const D: TBytes; P: Integer): string;
(* the coverage index of glyph G in the coverage table at P (-1 = not covered) *)
function OtCoverage(const D: TBytes; P, G: Integer): Integer;
(* the class of glyph G in the class definition table at P *)
function OtClassDef(const D: TBytes; P, G: Integer): Integer;
(* ---- end rtl14 ---- *)

const
  (* text12: the GPOS features HarfBuzz applies to horizontal text *)
  OtAllGposFeatures = 'kern mark mkmk curs dist abvm blwm';

implementation

type
  TOtLookups = class
    L: TOtIntArray;
    Found: Boolean;
    HasKern: Boolean; (* text12: the language system has a 'kern' feature *)
  end;

function U16(const D: TBytes; P: Integer): Integer;
begin
  if (P < 0) or (P + 1 >= Length(D)) then Result := 0
  else Result := (D[P] shl 8) or D[P + 1];
end;

function S16(const D: TBytes; P: Integer): Integer;
begin
  Result := U16(D, P);
  if Result >= 32768 then Result := Result - 65536;
end;

function U32(const D: TBytes; P: Integer): Cardinal;
begin
  if (P < 0) or (P + 3 >= Length(D)) then Result := 0
  else Result := (Cardinal(D[P]) shl 24) or (Cardinal(D[P + 1]) shl 16) or (Cardinal(D[P + 2]) shl 8) or D[P + 3];
end;

function Tag4(const D: TBytes; P: Integer): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to 3 do
    if P + I < Length(D) then Result := Result + Chr(D[P + I]);
end;

function SfntTable(const Font: TBytes; const Tag: string; FontIndex: Integer; out Data: TBytes): Boolean;
var
  Base, N, I, Ofs, Len: Integer;
begin
  Result := False;
  SetLength(Data, 0);
  if Length(Font) < 12 then Exit;
  Base := 0;
  if Tag4(Font, 0) = 'ttcf' then
  begin
    if FontIndex >= Integer(U32(Font, 8)) then Exit;
    Base := Integer(U32(Font, 12 + 4 * FontIndex));
  end;
  N := U16(Font, Base + 4);
  for I := 0 to N - 1 do
    if Tag4(Font, Base + 12 + 16 * I) = Tag then
    begin
      Ofs := Integer(U32(Font, Base + 12 + 16 * I + 8));
      Len := Integer(U32(Font, Base + 12 + 16 * I + 12));
      if (Ofs < 0) or (Len <= 0) or (Ofs + Len > Length(Font)) then Exit;
      SetLength(Data, Len);
      Move(Font[Ofs], Data[0], Len);
      Result := True;
      Exit;
    end;
end;

function SfntFontCount(const Font: TBytes): Integer;
var
  V: Cardinal;
begin
  Result := 0;
  if Length(Font) < 12 then Exit;
  if Tag4(Font, 0) = 'ttcf' then
  begin
    Result := Integer(U32(Font, 8));
    if (Result < 0) or (Result > 10000) then Result := 0;
    Exit;
  end;
  V := U32(Font, 0);
  if (V = $00010000) or (Tag4(Font, 0) = 'OTTO') or (Tag4(Font, 0) = 'true') then Result := 1;
end;

function InR(C, A, B: Cardinal): Boolean;
begin
  Result := (C >= A) and (C <= B);
end;

function OtIsMark(C: Cardinal): Boolean;
begin
  Result := InR(C, $300, $36F) or InR(C, $483, $489) or InR(C, $591, $5BD) or (C = $5BF) or
    InR(C, $5C1, $5C2) or InR(C, $5C4, $5C5) or (C = $5C7) or InR(C, $610, $61A) or InR(C, $64B, $65F) or
    (C = $670) or InR(C, $6D6, $6DC) or InR(C, $6DF, $6E4) or InR(C, $6E7, $6E8) or InR(C, $6EA, $6ED) or
    (C = $711) or InR(C, $730, $74A) or InR(C, $7A6, $7B0) or InR(C, $8D3, $8FF) or
    InR(C, $1AB0, $1AFF) or InR(C, $1DC0, $1DFF) or InR(C, $20D0, $20FF) or InR(C, $FE20, $FE2F) or
    (C = $E31) or InR(C, $E34, $E3A) or InR(C, $E47, $E4E) or
    (* Indic: candrabindu, nukta and virama of the main blocks *)
    (InR(C, $900, $DFF) and ((C and $7F) in [$01, $3C, $4D]));
end;

function OtScriptOf(C: Cardinal): string;
begin
  if InR(C, $41, $5A) or InR(C, $61, $7A) or (C = $AA) or (C = $BA) or (InR(C, $C0, $24F) and (C <> $D7) and (C <> $F7)) or
    InR(C, $250, $2AF) or InR(C, $1D00, $1D7F) or InR(C, $1E00, $1EFF) or InR(C, $2C60, $2C7F) or
    InR(C, $A720, $A7FF) or InR(C, $AB30, $AB6F) or InR(C, $FB00, $FB06) or InR(C, $FF21, $FF3A) or
    InR(C, $FF41, $FF5A) then Result := 'latn'
  else if InR(C, $370, $3FF) and (C <> $374) and (C <> $37E) and (C <> $385) and (C <> $387) then Result := 'grek'
  else if InR(C, $1F00, $1FFF) then Result := 'grek'
  else if InR(C, $400, $52F) and not InR(C, $483, $489) then Result := 'cyrl'
  else if InR(C, $1C80, $1C8F) or InR(C, $A640, $A69F) then Result := 'cyrl'
  else if InR(C, $531, $58F) or InR(C, $FB13, $FB17) then Result := 'armn'
  else if (InR(C, $5D0, $5FF) or InR(C, $FB1D, $FB4F)) and not OtIsMark(C) then Result := 'hebr'
  else if (InR(C, $600, $6FF) or InR(C, $750, $77F) or InR(C, $8A0, $8FF) or InR(C, $FB50, $FDFF) or
    InR(C, $FE70, $FEFF)) and not OtIsMark(C) and (C <> $60C) and (C <> $61B) and (C <> $61F) and (C <> $640) then Result := 'arab'
  else if InR(C, $700, $74F) and not OtIsMark(C) then Result := 'syrc'
  else if InR(C, $780, $7BF) then Result := 'thaa'
  else if InR(C, $900, $97F) and (C <> $964) and (C <> $965) then Result := 'deva'
  else if InR(C, $980, $9FF) then Result := 'beng'
  else if InR(C, $A00, $A7F) then Result := 'guru'
  else if InR(C, $A80, $AFF) then Result := 'gujr'
  else if InR(C, $B00, $B7F) then Result := 'orya'
  else if InR(C, $B80, $BFF) then Result := 'taml'
  else if InR(C, $C00, $C7F) then Result := 'telu'
  else if InR(C, $C80, $CFF) then Result := 'knda'
  else if InR(C, $D00, $D7F) then Result := 'mlym'
  else if InR(C, $D80, $DFF) then Result := 'sinh'
  else if InR(C, $E00, $E7F) and (C <> $E3F) then Result := 'thai'
  else if InR(C, $E80, $EFF) then Result := 'lao '
  else if InR(C, $F00, $FFF) then Result := 'tibt'
  else if InR(C, $1000, $109F) then Result := 'mymr'
  else if InR(C, $10A0, $10FF) or InR(C, $2D00, $2D2F) or InR(C, $1C90, $1CBF) then Result := 'geor'
  else if InR(C, $1100, $11FF) or InR(C, $3130, $318F) or InR(C, $AC00, $D7AF) then Result := 'hang'
  else if InR(C, $1200, $139F) or InR(C, $2D80, $2DDF) then Result := 'ethi'
  else if InR(C, $13A0, $13FF) or InR(C, $AB70, $ABBF) then Result := 'cher'
  else if InR(C, $1780, $17FF) then Result := 'khmr'
  else if InR(C, $3041, $3096) or InR(C, $309D, $309F) or InR(C, $30A1, $30FA) or InR(C, $30FD, $30FF) or
    InR(C, $31F0, $31FF) or InR(C, $FF66, $FF9D) then Result := 'kana'
  else if InR(C, $2E80, $2FDF) or (C = $3005) or (C = $3007) or InR(C, $3021, $3029) or InR(C, $3038, $303B) or
    InR(C, $3400, $4DBF) or InR(C, $4E00, $9FFF) or InR(C, $F900, $FAFF) or InR(C, $20000, $3FFFF) then
    Result := 'hani'
  (* text16: the scripts of the Universal Shaping Engine, Mongolian *)
  else if InR(C, $1800, $18AF) or InR(C, $11660, $1167F) then Result := 'mong'
  else if InR(C, $1700, $171F) then Result := 'tglg'
  else if InR(C, $1720, $173F) then Result := 'hano'
  else if InR(C, $1740, $175F) then Result := 'buhd'
  else if InR(C, $1760, $177F) then Result := 'tagb'
  else if InR(C, $1900, $194F) then Result := 'limb'
  else if InR(C, $1950, $197F) then Result := 'tale'
  else if InR(C, $1980, $19DF) then Result := 'talu'
  else if InR(C, $1A00, $1A1F) then Result := 'bugi'
  else if InR(C, $1A20, $1AAF) then Result := 'lana'
  else if InR(C, $1B00, $1B7F) then Result := 'bali'
  else if InR(C, $1B80, $1BBF) or InR(C, $1CC0, $1CCF) then Result := 'sund'
  else if InR(C, $1BC0, $1BFF) then Result := 'batk'
  else if InR(C, $1C00, $1C4F) then Result := 'lepc'
  else if InR(C, $A800, $A82F) then Result := 'sylo'
  else if InR(C, $A880, $A8DF) then Result := 'saur'
  else if InR(C, $A900, $A92F) then Result := 'kali'
  else if InR(C, $A930, $A95F) then Result := 'rjng'
  else if InR(C, $A980, $A9DF) then Result := 'java'
  else if InR(C, $AA00, $AA5F) then Result := 'cham'
  else if InR(C, $AA80, $AADF) then Result := 'tavt'
  else if InR(C, $AAE0, $AAFF) or InR(C, $ABC0, $ABFF) then Result := 'mtei'
  else if InR(C, $10A00, $10A5F) then Result := 'khar'
  else if InR(C, $11000, $1107F) then Result := 'brah'
  else if InR(C, $11080, $110CF) then Result := 'kthi'
  else if InR(C, $11100, $1114F) then Result := 'cakm'
  else if InR(C, $11150, $1117F) then Result := 'mahj'
  else if InR(C, $11180, $111DF) then Result := 'shrd'
  else if InR(C, $11200, $1124F) then Result := 'khoj'
  else if InR(C, $112B0, $112FF) then Result := 'sind'
  else if InR(C, $11300, $1137F) then Result := 'gran'
  else if InR(C, $11400, $1147F) then Result := 'newa'
  else if InR(C, $11480, $114DF) then Result := 'tirh'
  else if InR(C, $11580, $115FF) then Result := 'sidd'
  else if InR(C, $11600, $1165F) then Result := 'modi'
  else if InR(C, $11680, $116CF) then Result := 'takr'
  else if InR(C, $11700, $1174F) then Result := 'ahom'
  else if InR(C, $11800, $1184F) then Result := 'dogr'
  else if InR(C, $11900, $1195F) then Result := 'diak'
  else if InR(C, $119A0, $119FF) then Result := 'nand'
  else if InR(C, $11A00, $11A4F) then Result := 'zanb'
  else if InR(C, $11A50, $11AAF) then Result := 'soyo'
  else if InR(C, $11C00, $11C6F) then Result := 'bhks'
  else if InR(C, $11C70, $11CBF) then Result := 'marc'
  else if InR(C, $11D00, $11D5F) then Result := 'gonm'
  else if InR(C, $11D60, $11DAF) then Result := 'gong'
  else if InR(C, $11EE0, $11EFF) then Result := 'maka'
  else if InR(C, $11F00, $11F5F) then Result := 'kawi'
  (* ---- end text16 ---- *)
  else Result := 'DFLT';
end;

function OtScriptTags(const Script: string): string;
var
  NewTag: string;
begin
  NewTag := '';
  if Script = 'deva' then NewTag := 'dev2'
  else if Script = 'beng' then NewTag := 'bng2'
  else if Script = 'guru' then NewTag := 'gur2'
  else if Script = 'gujr' then NewTag := 'gjr2'
  else if Script = 'orya' then NewTag := 'ory2'
  else if Script = 'taml' then NewTag := 'tml2'
  else if Script = 'telu' then NewTag := 'tel2'
  else if Script = 'knda' then NewTag := 'knd2'
  else if Script = 'mlym' then NewTag := 'mlm2'
  else if Script = 'mymr' then NewTag := 'mym2';
  Result := '';
  if NewTag <> '' then
  begin
    (* HarfBuzz: the '3' tag (none for Myanmar), the '2' tag, the old one *)
    if NewTag <> 'mym2' then Result := Copy(NewTag, 1, 3) + '3' + #10;
    Result := Result + NewTag + #10;
  end
  else if Script = 'dev2' then Result := 'dev3'#10;
  if (Script <> '') and (Script <> 'DFLT') then Result := Result + Script + #10;
  Result := Result + 'DFLT'#10'dflt'#10'latn';
end;

procedure TOtKern.ChooseCmap;
var
  N, I, Pl, En, Ofs, Fmt, Best, Rank: Integer;
begin
  FCmapSub := -1;
  FCmapSymbol := False;
  Best := 0;
  N := U16(FCmap, 2);
  for I := 0 to N - 1 do
  begin
    Pl := U16(FCmap, 4 + 8 * I);
    En := U16(FCmap, 4 + 8 * I + 2);
    Ofs := Integer(U32(FCmap, 4 + 8 * I + 4));
    Fmt := U16(FCmap, Ofs);
    Rank := 0;
    if (Fmt = 12) and (((Pl = 3) and (En = 10)) or (Pl = 0)) then Rank := 4
    else if (Fmt = 4) and (((Pl = 3) and (En = 1)) or (Pl = 0)) then Rank := 3
    else if (Fmt = 4) and (Pl = 3) and (En = 0) then Rank := 1;
    if Rank > Best then
    begin
      Best := Rank;
      FCmapSub := Ofs;
      FCmapSymbol := Rank = 1;
    end;
  end;
end;

function Cmap4(const D: TBytes; T: Integer; C: Cardinal): Integer;
var
  Seg, Lo, Hi, Mid, EndC, StartC, Delta, RO, P: Integer;
begin
  Result := 0;
  if C > $FFFF then Exit;
  Seg := U16(D, T + 6) div 2;
  Lo := 0;
  Hi := Seg - 1;
  while Lo < Hi do
  begin
    Mid := (Lo + Hi) div 2;
    if U16(D, T + 14 + 2 * Mid) < Integer(C) then Lo := Mid + 1 else Hi := Mid;
  end;
  EndC := U16(D, T + 14 + 2 * Lo);
  StartC := U16(D, T + 16 + 2 * Seg + 2 * Lo);
  if (Integer(C) > EndC) or (Integer(C) < StartC) then Exit;
  Delta := U16(D, T + 16 + 4 * Seg + 2 * Lo);
  RO := U16(D, T + 16 + 6 * Seg + 2 * Lo);
  if RO = 0 then Result := (Integer(C) + Delta) and $FFFF
  else
  begin
    P := T + 16 + 6 * Seg + 2 * Lo + RO + 2 * (Integer(C) - StartC);
    Result := U16(D, P);
    if Result <> 0 then Result := (Result + Delta) and $FFFF;
  end;
end;

function Cmap12(const D: TBytes; T: Integer; C: Cardinal): Integer;
var
  N, Lo, Hi, Mid: Integer;
  S, E: Cardinal;
begin
  Result := 0;
  N := Integer(U32(D, T + 12));
  Lo := 0;
  Hi := N - 1;
  while Lo <= Hi do
  begin
    Mid := (Lo + Hi) div 2;
    S := U32(D, T + 16 + 12 * Mid);
    E := U32(D, T + 16 + 12 * Mid + 4);
    if C < S then Hi := Mid - 1
    else if C > E then Lo := Mid + 1
    else
    begin
      Result := Integer(U32(D, T + 16 + 12 * Mid + 8) + (C - S));
      Exit;
    end;
  end;
end;

function TOtKern.GlyphOf(C: Cardinal): Integer;
begin
  Result := 0;
  if FCmapSub < 0 then Exit;
  case U16(FCmap, FCmapSub) of
    4:
      begin
        Result := Cmap4(FCmap, FCmapSub, C);
        if (Result = 0) and FCmapSymbol and (C < $100) then Result := Cmap4(FCmap, FCmapSub, $F000 + C);
      end;
    12: Result := Cmap12(FCmap, FCmapSub, C);
  end;
end;

function CoverageIndex(const D: TBytes; P, G: Integer): Integer;
var
  N, Lo, Hi, Mid, V, S, E: Integer;
begin
  Result := -1;
  N := U16(D, P + 2);
  case U16(D, P) of
    1:
      begin
        Lo := 0;
        Hi := N - 1;
        while Lo <= Hi do
        begin
          Mid := (Lo + Hi) div 2;
          V := U16(D, P + 4 + 2 * Mid);
          if G < V then Hi := Mid - 1
          else if G > V then Lo := Mid + 1
          else
          begin
            Result := Mid;
            Exit;
          end;
        end;
      end;
    2:
      begin
        Lo := 0;
        Hi := N - 1;
        while Lo <= Hi do
        begin
          Mid := (Lo + Hi) div 2;
          S := U16(D, P + 4 + 6 * Mid);
          E := U16(D, P + 4 + 6 * Mid + 2);
          if G < S then Hi := Mid - 1
          else if G > E then Lo := Mid + 1
          else
          begin
            Result := U16(D, P + 4 + 6 * Mid + 4) + G - S;
            Exit;
          end;
        end;
      end;
  end;
end;

function ClassOf(const D: TBytes; P, G: Integer): Integer;
var
  N, Lo, Hi, Mid, S, E: Integer;
begin
  Result := 0;
  case U16(D, P) of
    1:
      begin
        S := U16(D, P + 2);
        N := U16(D, P + 4);
        if (G >= S) and (G < S + N) then Result := U16(D, P + 6 + 2 * (G - S));
      end;
    2:
      begin
        N := U16(D, P + 2);
        Lo := 0;
        Hi := N - 1;
        while Lo <= Hi do
        begin
          Mid := (Lo + Hi) div 2;
          S := U16(D, P + 4 + 6 * Mid);
          E := U16(D, P + 4 + 6 * Mid + 2);
          if G < S then Hi := Mid - 1
          else if G > E then Lo := Mid + 1
          else
          begin
            Result := U16(D, P + 4 + 6 * Mid + 4);
            Exit;
          end;
        end;
      end;
  end;
end;

(* ---- rtl14 ---- *)
function OtU16(const D: TBytes; P: Integer): Integer;
begin
  Result := U16(D, P);
end;

function OtS16(const D: TBytes; P: Integer): Integer;
begin
  Result := S16(D, P);
end;

function OtU32(const D: TBytes; P: Integer): Cardinal;
begin
  Result := U32(D, P);
end;

function OtTag(const D: TBytes; P: Integer): string;
begin
  Result := Tag4(D, P);
end;

function OtCoverage(const D: TBytes; P, G: Integer): Integer;
begin
  Result := CoverageIndex(D, P, G);
end;

function OtClassDef(const D: TBytes; P, G: Integer): Integer;
begin
  Result := ClassOf(D, P, G);
end;
(* ---- end rtl14 ---- *)

function TOtKern.KernTableValue(G1, G2: Integer): Integer;
var
  N, I, P, Len, Cov, Fmt, NP, Lo, Hi, Mid: Integer;
  Key, V: Cardinal;
  Apple, Horiz, Cross, Ovr, Hit: Boolean;
  Val: Integer;
begin
  Result := 0;
  if Length(FKern) < 4 then Exit;
  Apple := U16(FKern, 0) = 1;
  if Apple then
  begin
    N := Integer(U32(FKern, 4));
    P := 8;
  end
  else
  begin
    N := U16(FKern, 2);
    P := 4;
  end;
  Key := (Cardinal(G1) shl 16) or Cardinal(G2);
  for I := 0 to N - 1 do
  begin
    if P >= Length(FKern) then Break;
    if Apple then
    begin
      Len := Integer(U32(FKern, P));
      Cov := U16(FKern, P + 4);
      Fmt := Cov and $FF;
      Horiz := (Cov and $8000) = 0;
      Cross := (Cov and $4000) <> 0;
      Ovr := False;
      Hit := Fmt = 0;
      if Hit then P := P + 8;
    end
    else
    begin
      Len := U16(FKern, P + 2);
      Cov := U16(FKern, P + 4);
      Fmt := Cov shr 8;
      Horiz := (Cov and 1) <> 0;
      Cross := (Cov and 4) <> 0;
      Ovr := (Cov and 8) <> 0;
      Hit := Fmt = 0;
      if Hit then P := P + 6;
    end;
    if Hit and Horiz and not Cross then
    begin
      NP := U16(FKern, P);
      Lo := 0;
      Hi := NP - 1;
      while Lo <= Hi do
      begin
        Mid := (Lo + Hi) div 2;
        V := U32(FKern, P + 8 + 6 * Mid);
        if Key < V then Hi := Mid - 1
        else if Key > V then Lo := Mid + 1
        else
        begin
          Val := S16(FKern, P + 8 + 6 * Mid + 4);
          if Ovr then Result := Val else Result := Result + Val;
          Break;
        end;
      end;
    end;
    if Apple then
    begin
      if Hit then P := P - 8;
    end
    else if Hit then P := P - 6;
    if Len <= 0 then Break;
    P := P + Len;
  end;
end;

function BitCount(V: Integer): Integer;
begin
  Result := 0;
  while V <> 0 do
  begin
    Inc(Result, V and 1);
    V := V shr 1;
  end;
end;

(* the size of a value record of format VF *)
function ValueSize(VF: Integer): Integer;
begin
  Result := 2 * BitCount(VF and $FF);
end;

{ TOtKern }

constructor TOtKern.Create;
begin
  inherited Create;
  FScripts := TStringList.Create;
  FScripts.Sorted := True;
  FScripts.CaseSensitive := True;
  FScripts.OwnsObjects := True;
  FCmapSub := -1;
  FUpem := 1000;
  FFeatures := 'kern';
end;

destructor TOtKern.Destroy;
begin
  FScripts.Free;
  inherited;
end;

(* ---- GDEF and the lookup flags ---- *)

function TOtKern.GlyphClass(I: Integer): Integer;
begin
  if FGlyphClassDef > 0 then Result := ClassOf(FGdef, FGlyphClassDef, FG[I])
  else if (I < Length(FMarks)) and ((FMarks[I] and 1) <> 0) then Result := 3
  else Result := 1;
end;

function TOtKern.Skip(I: Integer; const Lk: TOtLookup): Boolean;
var
  C, Ofs: Integer;
begin
  Result := False;
  if (Lk.Flag and $1E) = 0 then
    if (Lk.Flag and $FF00) = 0 then Exit;
  C := GlyphClass(I);
  if ((Lk.Flag and 2) <> 0) and (C = 1) then Result := True
  else if ((Lk.Flag and 4) <> 0) and (C = 2) then Result := True
  else if C = 3 then
  begin
    if (Lk.Flag and 8) <> 0 then Result := True
    else if (Lk.Flag and $10) <> 0 then
    begin
      Result := True;
      if (FMarkSets > 0) and (Lk.MarkSet < U16(FGdef, FMarkSets + 2)) then
      begin
        Ofs := Integer(U32(FGdef, FMarkSets + 4 + 4 * Lk.MarkSet));
        if Ofs > 0 then Result := CoverageIndex(FGdef, FMarkSets + Ofs, FG[I]) < 0;
      end;
    end
    else if (Lk.Flag and $FF00) <> 0 then
      Result := (FMarkAttachDef = 0) or (ClassOf(FGdef, FMarkAttachDef, FG[I]) <> (Lk.Flag shr 8));
  end;
end;

function TOtKern.NextIdx(I: Integer; const Lk: TOtLookup): Integer;
begin
  Result := I + 1;
  (* text16: hidden default ignorables (Marks bit 2: ZWJ, ZWNJ, ...) are
     skipped as HarfBuzz skips them in GPOS *)
  while (Result < FN) and (Skip(Result, Lk) or ((Result < Length(FMarks)) and ((FMarks[Result] and 2) <> 0))) do Inc(Result);
  if Result >= FN then Result := -1;
end;

function TOtKern.PrevIdx(I: Integer; const Lk: TOtLookup): Integer;
begin
  Result := I - 1;
  while (Result >= 0) and (Skip(Result, Lk) or ((Result < Length(FMarks)) and ((FMarks[Result] and 2) <> 0))) do Dec(Result);
end;

function TOtKern.GetLookup(Index: Integer; out Lk: TOtLookup): Boolean;
var
  LL: Integer;
begin
  Result := False;
  LL := U16(FGpos, 8);
  if (Index < 0) or (Index >= U16(FGpos, LL)) then Exit;
  Lk.Ofs := LL + U16(FGpos, LL + 2 + 2 * Index);
  Lk.LType := U16(FGpos, Lk.Ofs);
  Lk.Flag := U16(FGpos, Lk.Ofs + 2);
  Lk.NSub := U16(FGpos, Lk.Ofs + 4);
  Lk.MarkSet := 0;
  if (Lk.Flag and $10) <> 0 then Lk.MarkSet := U16(FGpos, Lk.Ofs + 6 + 2 * Lk.NSub);
  Result := True;
end;

(* ---- value records ---- *)

(* adds the value record at P (format VF) to glyph I; returns its size *)
function TOtKern.ApplyValue(P, VF, I: Integer): Integer;
var
  Q: Integer;
begin
  Q := P;
  if (VF and 1) <> 0 then
  begin
    Inc(FP[I].XPlace, S16(FGpos, Q));
    Inc(Q, 2);
  end;
  if (VF and 2) <> 0 then
  begin
    Inc(FP[I].YPlace, S16(FGpos, Q));
    Inc(Q, 2);
  end;
  if (VF and 4) <> 0 then
  begin
    Inc(FP[I].XAdv, S16(FGpos, Q));
    Inc(Q, 2);
  end;
  if (VF and 8) <> 0 then Inc(FP[I].YAdv, S16(FGpos, Q));
  (* the device / variation index tables (offsets): not applied *)
  Result := ValueSize(VF);
end;

(* ---- contextual matching ---- *)

(* item K of an array at ArrP against glyph Gl: Mode 0 glyph ids, 1 classes
   of ClassDef, 2 coverage offsets from Sub *)
function TOtKern.MatchItem(Mode, Sub, ArrP, K, ClassDef, Gl: Integer): Boolean;
begin
  case Mode of
    0: Result := U16(FGpos, ArrP + 2 * K) = Gl;
    1: Result := ClassOf(FGpos, ClassDef, Gl) = U16(FGpos, ArrP + 2 * K);
  else
    Result := CoverageIndex(FGpos, Sub + U16(FGpos, ArrP + 2 * K), Gl) >= 0;
  end;
end;

(* matches the input sequence from glyph I (InCount glyphs; the array at
   InP starts with the glyph InSkip: 1 when the first is matched by the
   subtable's coverage), the backtrack before it and the lookahead after
   it; Pos gets the input glyphs' positions *)
function TOtKern.MatchContext(const Lk: TOtLookup; Mode, Sub, I: Integer; InP, InCount, InSkip, InClass: Integer;
  BtP, BtCount, BtClass, LaP, LaCount, LaClass: Integer; var Pos: TOtIntArray): Boolean;
var
  K, J: Integer;
begin
  Result := False;
  if InCount < 1 then Exit;
  SetLength(Pos, InCount);
  Pos[0] := I;
  if (InSkip = 0) and not MatchItem(Mode, Sub, InP, 0, InClass, FG[I]) then Exit;
  for K := 1 to InCount - 1 do
  begin
    J := NextIdx(Pos[K - 1], Lk);
    if J < 0 then Exit;
    if not MatchItem(Mode, Sub, InP, K - InSkip, InClass, FG[J]) then Exit;
    Pos[K] := J;
  end;
  J := I;
  for K := 0 to BtCount - 1 do
  begin
    J := PrevIdx(J, Lk);
    if J < 0 then Exit;
    if not MatchItem(Mode, Sub, BtP, K, BtClass, FG[J]) then Exit;
  end;
  J := Pos[InCount - 1];
  for K := 0 to LaCount - 1 do
  begin
    J := NextIdx(J, Lk);
    if J < 0 then Exit;
    if not MatchItem(Mode, Sub, LaP, K, LaClass, FG[J]) then Exit;
  end;
  Result := True;
end;

procedure TOtKern.ApplyRecords(Pos: TOtIntArray; Count, RecP, NRec, Depth: Integer);
var
  R, SeqI, Li, Nx: Integer;
  Lk: TOtLookup;
begin
  if Depth > 8 then Exit;
  for R := 0 to NRec - 1 do
  begin
    SeqI := U16(FGpos, RecP + 4 * R);
    Li := U16(FGpos, RecP + 4 * R + 2);
    if SeqI >= Count then Continue;
    if GetLookup(Li, Lk) then ApplyLookupAt(Lk, Pos[SeqI], Depth + 1, Nx);
  end;
end;

function TOtKern.ApplyContext(const Lk: TOtLookup; LType, Sub, I, Depth: Integer; out Next: Integer): Boolean;
var
  Fmt, CI, SetP, NR, R, RP, InCount, NRec, BtCount, LaCount, BtP, InP, LaP, P: Integer;
  ClassDef, BtDef, InDef, LaDef, Mode: Integer;
  Pos: TOtIntArray;
begin
  Result := False;
  Next := I + 1;
  SetLength(Pos, 0);
  Fmt := U16(FGpos, Sub);
  if LType = 7 then
  begin
    if Fmt = 3 then
    begin
      InCount := U16(FGpos, Sub + 2);
      NRec := U16(FGpos, Sub + 4);
      if MatchContext(Lk, 2, Sub, I, Sub + 6, InCount, 0, 0, 0, 0, 0, 0, 0, 0, Pos) then
      begin
        ApplyRecords(Pos, InCount, Sub + 6 + 2 * InCount, NRec, Depth);
        Result := True;
      end;
    end
    else if (Fmt = 1) or (Fmt = 2) then
    begin
      CI := CoverageIndex(FGpos, Sub + U16(FGpos, Sub + 2), FG[I]);
      if CI < 0 then Exit;
      if Fmt = 1 then
      begin
        Mode := 0;
        ClassDef := 0;
        if CI >= U16(FGpos, Sub + 4) then Exit;
        P := U16(FGpos, Sub + 6 + 2 * CI);
      end
      else
      begin
        Mode := 1;
        ClassDef := Sub + U16(FGpos, Sub + 4);
        CI := ClassOf(FGpos, ClassDef, FG[I]);
        if CI >= U16(FGpos, Sub + 6) then Exit;
        P := U16(FGpos, Sub + 8 + 2 * CI);
      end;
      if P = 0 then Exit;
      SetP := Sub + P;
      NR := U16(FGpos, SetP);
      for R := 0 to NR - 1 do
      begin
        RP := SetP + U16(FGpos, SetP + 2 + 2 * R);
        InCount := U16(FGpos, RP);
        NRec := U16(FGpos, RP + 2);
        if MatchContext(Lk, Mode, Sub, I, RP + 4, InCount, 1, ClassDef, 0, 0, 0, 0, 0, 0, Pos) then
        begin
          ApplyRecords(Pos, InCount, RP + 4 + 2 * (InCount - 1), NRec, Depth);
          Result := True;
          Break;
        end;
      end;
    end;
  end
  else
  begin
    if Fmt = 3 then
    begin
      BtCount := U16(FGpos, Sub + 2);
      BtP := Sub + 4;
      InCount := U16(FGpos, BtP + 2 * BtCount);
      InP := BtP + 2 * BtCount + 2;
      LaCount := U16(FGpos, InP + 2 * InCount);
      LaP := InP + 2 * InCount + 2;
      NRec := U16(FGpos, LaP + 2 * LaCount);
      if MatchContext(Lk, 2, Sub, I, InP, InCount, 0, 0, BtP, BtCount, 0, LaP, LaCount, 0, Pos) then
      begin
        ApplyRecords(Pos, InCount, LaP + 2 * LaCount + 2, NRec, Depth);
        Result := True;
      end;
    end
    else if (Fmt = 1) or (Fmt = 2) then
    begin
      CI := CoverageIndex(FGpos, Sub + U16(FGpos, Sub + 2), FG[I]);
      if CI < 0 then Exit;
      BtDef := 0;
      InDef := 0;
      LaDef := 0;
      if Fmt = 1 then
      begin
        Mode := 0;
        if CI >= U16(FGpos, Sub + 4) then Exit;
        P := U16(FGpos, Sub + 6 + 2 * CI);
      end
      else
      begin
        Mode := 1;
        BtDef := Sub + U16(FGpos, Sub + 4);
        InDef := Sub + U16(FGpos, Sub + 6);
        LaDef := Sub + U16(FGpos, Sub + 8);
        CI := ClassOf(FGpos, InDef, FG[I]);
        if CI >= U16(FGpos, Sub + 10) then Exit;
        P := U16(FGpos, Sub + 12 + 2 * CI);
      end;
      if P = 0 then Exit;
      SetP := Sub + P;
      NR := U16(FGpos, SetP);
      for R := 0 to NR - 1 do
      begin
        RP := SetP + U16(FGpos, SetP + 2 + 2 * R);
        BtCount := U16(FGpos, RP);
        BtP := RP + 2;
        InCount := U16(FGpos, BtP + 2 * BtCount);
        InP := BtP + 2 * BtCount + 2;
        LaCount := U16(FGpos, InP + 2 * (InCount - 1));
        LaP := InP + 2 * (InCount - 1) + 2;
        NRec := U16(FGpos, LaP + 2 * LaCount);
        if MatchContext(Lk, Mode, Sub, I, InP, InCount, 1, InDef, BtP, BtCount, BtDef, LaP, LaCount, LaDef, Pos) then
        begin
          ApplyRecords(Pos, InCount, LaP + 2 * LaCount + 2, NRec, Depth);
          Result := True;
          Break;
        end;
      end;
    end;
  end;
  if Result then Next := Pos[High(Pos)] + 1;
end;

(* ---- text12: cursive and mark attachment, as HarfBuzz applies them ---- *)

(* an anchor's x and y (formats 1 to 3: the contour point of format 2 and
   the device tables of format 3 do not apply at no particular ppem) *)
procedure TOtKern.GetAnchor(P: Integer; out X, Y: Integer);
begin
  X := S16(FGpos, P + 2);
  Y := S16(FGpos, P + 4);
end;

(* text17: the cross-direction (y) offset of glyph G, with those of the
   glyphs its cursive chain attaches it to (HarfBuzz's
   resolve_cross_offset) *)
function TOtKern.CrossOffset(G: Integer): Integer;
var
  N, P: Integer;
begin
  Result := FP[G].YPlace;
  N := 0;
  while (N + 1 < FN) and (FAttType[G] = 2) and (FChain[G] <> 0) do
  begin
    P := G + FChain[G];
    if (P < 0) or (P >= FN) then Break;
    G := P;
    Inc(Result, FP[G].YPlace);
    Inc(N);
  end;
end;

(* places mark I on glyph Base: the mark record MarkIdx of the mark array
   at MarkArr and the anchor Row of the anchor rows at AnchP (a base array
   / mark2 array, or a ligature attach: a count, then the rows of
   ClassCount offsets from AnchP); False when there is no anchor for the
   mark's class (the next subtable may have one) *)
function TOtKern.ApplyMarkArray(MarkArr, MarkIdx, AnchP, Rows, Row, ClassCount, Base, I: Integer): Boolean;
var
  Rec, Klass, MO, Ofs, MX, MY, BX, BY: Integer;
begin
  Result := False;
  if (MarkIdx >= U16(FGpos, MarkArr)) or (Row < 0) or (Row >= Rows) then Exit;
  Rec := MarkArr + 2 + 4 * MarkIdx;
  Klass := U16(FGpos, Rec);
  MO := U16(FGpos, Rec + 2);
  if (Klass >= ClassCount) or (MO = 0) then Exit;
  Ofs := U16(FGpos, AnchP + 2 + 2 * (Row * ClassCount + Klass));
  if Ofs = 0 then Exit;
  GetAnchor(MarkArr + MO, MX, MY);
  GetAnchor(AnchP + Ofs, BX, BY);
  FP[I].XPlace := BX - MX;
  (* text17: the cross-direction offset of the glyph attached to, taken
     now (HarfBuzz 15.0 and later, its issue 5514: a mark keeps the height its
     base had when it attached, the base's later moves across the line do
     not carry it; only the main direction propagates) *)
  FP[I].YPlace := BY - MY + CrossOffset(Base);
  FAttType[I] := 1;
  FChain[I] := Base - I;
  Result := True;
end;

(* mark to base (4), mark to ligature (5: the ligature's last component,
   there being no ligature substitution here), mark to mark (6) *)
function TOtKern.ApplyMark(const Lk: TOtLookup; LType, Sub, I: Integer): Boolean;
var
  MarkCov, Cov2, ClassCount, MarkArr, Arr2, MI, J, BI, LA, Comps: Integer;
  Lk2: TOtLookup;
begin
  Result := False;
  if U16(FGpos, Sub) <> 1 then Exit;
  MarkCov := Sub + U16(FGpos, Sub + 2);
  Cov2 := Sub + U16(FGpos, Sub + 4);
  ClassCount := U16(FGpos, Sub + 6);
  MarkArr := Sub + U16(FGpos, Sub + 8);
  Arr2 := Sub + U16(FGpos, Sub + 10);
  MI := CoverageIndex(FGpos, MarkCov, FG[I]);
  if MI < 0 then Exit;
  if LType = 6 then
  begin
    (* the mark before, skipped as the lookup skips marks (not bases) *)
    Lk2 := Lk;
    Lk2.Flag := Lk.Flag and not $E;
    J := PrevIdx(I, Lk2);
    if (J < 0) or (GlyphClass(J) <> 3) then Exit;
  end
  else
  begin
    (* the glyph before that is not a mark *)
    J := I - 1;
    while (J >= 0) and (GlyphClass(J) = 3) do Dec(J);
    if J < 0 then Exit;
  end;
  BI := CoverageIndex(FGpos, Cov2, FG[J]);
  if BI < 0 then Exit;
  if LType = 5 then
  begin
    if BI >= U16(FGpos, Arr2) then Exit;
    LA := Arr2 + U16(FGpos, Arr2 + 2 + 2 * BI);
    Comps := U16(FGpos, LA);
    if Comps = 0 then Exit;
    (* rtl14: the component the mark follows, when known *)
    if (I <= High(FLigComp)) and (FLigComp[I] >= 1) and (FLigComp[I] <= Comps) then
      Result := ApplyMarkArray(MarkArr, MI, LA, Comps, FLigComp[I] - 1, ClassCount, J, I)
    else
    Result := ApplyMarkArray(MarkArr, MI, LA, Comps, Comps - 1, ClassCount, J, I);
  end
  else Result := ApplyMarkArray(MarkArr, MI, Arr2, U16(FGpos, Arr2), BI, ClassCount, J, I);
end;

(* walks the cursive chain of I and reverses its links, so that the tree
   attaches to the new parent *)
procedure TOtKern.ReverseCursive(I, NewParent: Integer);
var
  Chain, Typ, J: Integer;
begin
  Chain := FChain[I];
  Typ := FAttType[I];
  if (Chain = 0) or (Typ <> 2) then Exit;
  FChain[I] := 0;
  J := I + Chain;
  if (J < 0) or (J >= FN) or (J = NewParent) then Exit;
  ReverseCursive(J, NewParent);
  FP[J].YPlace := -FP[I].YPlace;
  FChain[J] := -Chain;
  FAttType[J] := Typ;
end;

(* cursive attachment (type 3): glyph I's entry joins the exit of the
   glyph before it *)
function TOtKern.ApplyCursive(const Lk: TOtLookup; Sub, I: Integer): Boolean;
var
  Cov, N, CJ, CP, EntryO, ExitO, P, EX, EY, NX, NY, D, Child, Parent, YO, T: Integer;
begin
  Result := False;
  if U16(FGpos, Sub) <> 1 then Exit;
  Cov := Sub + U16(FGpos, Sub + 2);
  N := U16(FGpos, Sub + 4);
  CJ := CoverageIndex(FGpos, Cov, FG[I]);
  if (CJ < 0) or (CJ >= N) then Exit;
  EntryO := U16(FGpos, Sub + 6 + 4 * CJ);
  if EntryO = 0 then Exit;
  P := PrevIdx(I, Lk);
  if P < 0 then Exit;
  CP := CoverageIndex(FGpos, Cov, FG[P]);
  if (CP < 0) or (CP >= N) then Exit;
  ExitO := U16(FGpos, Sub + 6 + 4 * CP + 2);
  if ExitO = 0 then Exit;
  GetAnchor(Sub + ExitO, EX, EY);
  GetAnchor(Sub + EntryO, NX, NY);
  (* the main direction *)
  if not FRtl then
  begin
    FP[P].XAdv := EX + FP[P].XPlace;
    D := NX + FP[I].XPlace;
    Dec(FP[I].XAdv, D);
    Dec(FP[I].XPlace, D);
  end
  else
  begin
    D := EX + FP[P].XPlace;
    Dec(FP[P].XAdv, D);
    Dec(FP[P].XPlace, D);
    FP[I].XAdv := NX + FP[I].XPlace;
  end;
  (* the cross direction: the child aligns to its parent; right to left
     lookups attach the earlier glyph to the later one *)
  Child := P;
  Parent := I;
  YO := NY - EY;
  if (Lk.Flag and 1) = 0 then
  begin
    T := Child;
    Child := Parent;
    Parent := T;
    YO := -YO;
  end;
  ReverseCursive(Child, Parent);
  FAttType[Child] := 2;
  FChain[Child] := Parent - Child;
  FP[Child].YPlace := YO;
  if FChain[Parent] = -FChain[Child] then
  begin
    FChain[Parent] := 0;
    FP[Parent].YPlace := 0;
  end;
  Result := True;
end;

(* adds the offsets of the glyph I is attached to (and, for marks, the
   advances between them) *)
procedure TOtKern.Propagate(I, Nest: Integer);
var
  Chain, Typ, J, K: Integer;
begin
  Chain := FChain[I];
  if Chain = 0 then Exit;
  Typ := FAttType[I];
  FChain[I] := 0;
  J := I + Chain;
  if (J < 0) or (J >= FN) or (Nest <= 0) then Exit;
  Propagate(J, Nest - 1);
  if Typ = 2 then Inc(FP[I].YPlace, FP[J].YPlace)
  else
  begin
    (* text17: only the main direction (the cross direction was taken
       when the mark attached, CrossOffset) *)
    Inc(FP[I].XPlace, FP[J].XPlace);
    if not FRtl then
      for K := J to I - 1 do
      begin
        Dec(FP[I].XPlace, FP[K].XAdv);
        Dec(FP[I].YPlace, FP[K].YAdv);
      end
    else
      for K := J + 1 to I do
      begin
        Inc(FP[I].XPlace, FP[K].XAdv);
        Inc(FP[I].YPlace, FP[K].YAdv);
      end;
  end;
end;

(* HarfBuzz's zeroing of mark advances for a script: 0 none (Indic,
   Khmer, Hangul), 1 before GPOS (Myanmar), 2 after GPOS (the others,
   Hebrew included: checked against HarfBuzz) *)
function ZeroMarksMode(const Script: string): Integer;
begin
  if (Script = 'deva') or (Script = 'beng') or (Script = 'guru') or (Script = 'gujr') or (Script = 'orya') or
    (Script = 'taml') or (Script = 'telu') or (Script = 'knda') or (Script = 'mlym') or (Script = 'khmr') or
    (Script = 'hang') then Result := 0
  else if Script = 'mymr' then Result := 1
  (* text16: the scripts of the Universal Shaping Engine: zeroed early *)
  else if Pos(' ' + Script + ' ', ' sinh tibt tglg hano buhd tagb limb tale talu bugi lana bali sund batk lepc sylo saur ' +
    'kali rjng java cham tavt mtei khar brah kthi cakm mahj shrd khoj sind gran newa tirh sidd modi takr ahom dogr diak ' +
    'nand zanb soyo bhks marc gonm gong maka kawi ') > 0 then Result := 1
  else Result := 2;
end;

function IsRtlScript(const Script: string): Boolean;
begin
  Result := (Script = 'arab') or (Script = 'hebr') or (Script = 'syrc') or (Script = 'thaa') or (Script = 'nko ');
end;

(* ---- the subtables ---- *)

function TOtKern.ApplySub(const Lk: TOtLookup; LType, Sub, I, Depth: Integer; out Next: Integer): Boolean;
var
  Fmt, CI, VF1, VF2, Sz1, Sz2, J, PS, N, Lo, Hi, Mid, V, C1, C2, NC1, NC2, Rec: Integer;
begin
  Result := False;
  Next := I + 1;
  if LType = 9 then
  begin
    if U16(FGpos, Sub) <> 1 then Exit;
    LType := U16(FGpos, Sub + 2);
    if LType = 9 then Exit;
    Sub := Sub + Integer(U32(FGpos, Sub + 4));
  end;
  Fmt := U16(FGpos, Sub);
  case LType of
    1:
      begin
        CI := CoverageIndex(FGpos, Sub + U16(FGpos, Sub + 2), FG[I]);
        if CI < 0 then Exit;
        VF1 := U16(FGpos, Sub + 4);
        if Fmt = 1 then ApplyValue(Sub + 6, VF1, I)
        else if Fmt = 2 then
        begin
          if CI >= U16(FGpos, Sub + 6) then Exit;
          ApplyValue(Sub + 8 + CI * ValueSize(VF1), VF1, I);
        end
        else Exit;
        Result := True;
      end;
    2:
      begin
        CI := CoverageIndex(FGpos, Sub + U16(FGpos, Sub + 2), FG[I]);
        if CI < 0 then Exit;
        J := NextIdx(I, Lk);
        if J < 0 then Exit;
        VF1 := U16(FGpos, Sub + 4);
        VF2 := U16(FGpos, Sub + 6);
        Sz1 := ValueSize(VF1);
        Sz2 := ValueSize(VF2);
        Rec := -1;
        if Fmt = 1 then
        begin
          if CI >= U16(FGpos, Sub + 8) then Exit;
          PS := Sub + U16(FGpos, Sub + 10 + 2 * CI);
          N := U16(FGpos, PS);
          Lo := 0;
          Hi := N - 1;
          while Lo <= Hi do
          begin
            Mid := (Lo + Hi) div 2;
            V := U16(FGpos, PS + 2 + Mid * (2 + Sz1 + Sz2));
            if FG[J] < V then Hi := Mid - 1
            else if FG[J] > V then Lo := Mid + 1
            else
            begin
              Rec := PS + 2 + Mid * (2 + Sz1 + Sz2) + 2;
              Break;
            end;
          end;
        end
        else if Fmt = 2 then
        begin
          C1 := ClassOf(FGpos, Sub + U16(FGpos, Sub + 8), FG[I]);
          C2 := ClassOf(FGpos, Sub + U16(FGpos, Sub + 10), FG[J]);
          NC1 := U16(FGpos, Sub + 12);
          NC2 := U16(FGpos, Sub + 14);
          if (C1 < NC1) and (C2 < NC2) then Rec := Sub + 16 + (C1 * NC2 + C2) * (Sz1 + Sz2);
        end;
        if Rec < 0 then Exit;
        ApplyValue(Rec, VF1, I);
        ApplyValue(Rec + Sz1, VF2, J);
        (* a second value record consumes the second glyph *)
        if VF2 <> 0 then Next := J + 1 else Next := J;
        Result := True;
      end;
    3: Result := ApplyCursive(Lk, Sub, I);
    4, 5, 6: Result := ApplyMark(Lk, LType, Sub, I);
    7, 8: Result := ApplyContext(Lk, LType, Sub, I, Depth, Next);
  end;
end;

function TOtKern.ApplyLookupAt(const Lk: TOtLookup; I, Depth: Integer; out Next: Integer): Boolean;
var
  S: Integer;
begin
  Result := False;
  Next := I + 1;
  if (I < 0) or (I >= FN) then Exit;
  for S := 0 to Lk.NSub - 1 do
    if ApplySub(Lk, Lk.LType, Lk.Ofs + U16(FGpos, Lk.Ofs + 6 + 2 * S), I, Depth, Next) then
    begin
      Result := True;
      Exit;
    end;
  Next := I + 1;
end;

(* ---- feature and script selection ---- *)

procedure AddUnique(var L: TOtIntArray; V: Integer);
var
  I, J: Integer;
begin
  for I := 0 to High(L) do
    if L[I] = V then Exit;
  SetLength(L, Length(L) + 1);
  J := High(L);
  while (J > 0) and (L[J - 1] > V) do
  begin
    L[J] := L[J - 1];
    Dec(J);
  end;
  L[J] := V;
end;

(* the lookups of the features Feats (' kern mark ', text12) of a
   language system at LS; KL gets those of 'kern' *)
procedure LangSysKern(const D: TBytes; LS, FL: Integer; const Feats: string; var L, KL: TOtIntArray;
  var Found: Boolean; var KernFound: Boolean);
var
  I, J, N, FI, F, Req: Integer;
  T: string;
begin
  Req := U16(D, LS + 2);
  N := U16(D, LS + 4);
  for I := -1 to N - 1 do
  begin
    if I < 0 then
    begin
      if Req = $FFFF then Continue;
      FI := Req;
    end
    else FI := U16(D, LS + 6 + 2 * I);
    if FI >= U16(D, FL) then Continue;
    T := Tag4(D, FL + 2 + 6 * FI);
    if T = 'kern' then KernFound := True;
    if Pos(' ' + T + ' ', Feats) < 1 then Continue;
    Found := True;
    F := FL + U16(D, FL + 2 + 6 * FI + 4);
    for J := 0 to U16(D, F + 2) - 1 do
    begin
      AddUnique(L, U16(D, F + 4 + 2 * J));
      if T = 'kern' then AddUnique(KL, U16(D, F + 4 + 2 * J));
    end;
  end;
end;

(* the lookups of the features Feats of a script tag ('*' = all
   scripts); False when the font has no such script; HasKern: the
   language system chosen has a 'kern' feature *)
function TOtKern.CollectKernLookups(const ScriptTag, LangTag, Feats: string; out L, KL: TOtIntArray;
  out HasKern: Boolean): Boolean;
var
  SL, FL, N, I, J, Sc, LS, NL: Integer;
  Found, Done: Boolean;
begin
  Result := False;
  HasKern := False;
  SetLength(L, 0);
  SetLength(KL, 0);
  Found := False;
  SL := U16(FGpos, 4);
  FL := U16(FGpos, 6);
  N := U16(FGpos, SL);
  for I := 0 to N - 1 do
  begin
    Sc := SL + U16(FGpos, SL + 2 + 6 * I + 4);
    LS := U16(FGpos, Sc);
    NL := U16(FGpos, Sc + 2);
    if ScriptTag = '*' then
    begin
      if LS <> 0 then LangSysKern(FGpos, Sc + LS, FL, Feats, L, KL, Result, HasKern);
      for J := 0 to NL - 1 do
        LangSysKern(FGpos, Sc + U16(FGpos, Sc + 4 + 6 * J + 4), FL, Feats, L, KL, Result, HasKern);
      Continue;
    end;
    if Tag4(FGpos, SL + 2 + 6 * I) <> ScriptTag then Continue;
    (* the script is there: its lookups, even none *)
    Result := True;
    Done := False;
    if (LangTag <> '') and (LangTag <> 'dflt') then
      for J := 0 to NL - 1 do
        if Tag4(FGpos, Sc + 4 + 6 * J) = LangTag then
        begin
          LangSysKern(FGpos, Sc + U16(FGpos, Sc + 4 + 6 * J + 4), FL, Feats, L, KL, Found, HasKern);
          Done := True;
          Break;
        end;
    if Done then Exit;
    if LS <> 0 then LangSysKern(FGpos, Sc + LS, FL, Feats, L, KL, Found, HasKern)
    else
      (* no default language system: the one tagged 'dflt' *)
      for J := 0 to NL - 1 do
        if Tag4(FGpos, Sc + 4 + 6 * J) = 'dflt' then
        begin
          LangSysKern(FGpos, Sc + U16(FGpos, Sc + 4 + 6 * J + 4), FL, Feats, L, KL, Found, HasKern);
          Break;
        end;
    Exit;
  end;
end;

function TOtKern.LookupsFor(const Script, Lang: string): TOtIntArray;
var
  K: Integer;
  B: TOtLookups;
  S, Key, Lg: string;
  Tags: TStringList;
  KL: TOtIntArray;
begin
  S := Script;
  if S = '' then S := 'DFLT';
  Lg := Lang;
  while (Lg <> '') and (Length(Lg) < 4) do Lg := Lg + ' ';
  Key := S + '|' + Lg + '|' + FFeatures;
  K := FScripts.IndexOf(Key);
  if K >= 0 then
  begin
    Result := TOtLookups(FScripts.Objects[K]).L;
    Exit;
  end;
  B := TOtLookups.Create;
  if FGposOk then
  begin
    (* the script's tags, then DFLT, dflt, latn (as HarfBuzz chooses) *)
    Tags := TStringList.Create;
    try
      Tags.Text := OtScriptTags(S);
      for K := 0 to Tags.Count - 1 do
        if (Length(Tags[K]) = 4) and CollectKernLookups(Tags[K], Lg, ' ' + FFeatures + ' ', B.L, KL, B.HasKern) then Break;
    finally
      Tags.Free;
    end;
  end;
  FScripts.AddObject(Key, B);
  Result := B.L;
end;

function TOtKern.WantFeature(const Tag: string): Boolean;
begin
  Result := Pos(' ' + Tag + ' ', ' ' + FFeatures + ' ') > 0;
end;

procedure TOtKern.SetFeatures(const Value: string);
begin
  FFeatures := Value;
end;

function TOtKern.GlyphAdvance(G: Integer): Integer;
begin
  Result := 0;
  if (FNumHM <= 0) or (G < 0) then Exit;
  if G >= FNumHM then G := FNumHM - 1;
  Result := U16(FHmtx, 4 * G);
end;

(* ---- positioning ---- *)

function TOtKern.Position(const Glyphs, Marks: TOtIntArray; const Script, Lang: string; out Pos: TOtPosArray): Boolean;
var
  L, Base: TOtIntArray;
  I, J, Nx, V, Zero, KI: Integer;
  HasKern: Boolean;
  Lk, MarkLk: TOtLookup;
  Attached: Boolean;
  S, Lg: string;
begin
  FN := Length(Glyphs);
  FG := Glyphs;
  FMarks := Marks;
  FRtl := IsRtlScript(Script);
  Zero := ZeroMarksMode(Script);
  SetLength(FLastAtt, 0); (* text13 *)
  SetLength(FP, FN);
  SetLength(FChain, FN);
  SetLength(FAttType, FN);
  SetLength(Base, FN);
  (* text12: the font's advances (marks zeroed as HarfBuzz zeroes them;
     the changes below are against these) *)
  for I := 0 to FN - 1 do
  begin
    Base[I] := GlyphAdvance(FG[I]);
    if (Zero > 0) and (GlyphClass(I) = 3) then Base[I] := 0;
    FP[I].XPlace := 0;
    FP[I].YPlace := 0;
    FP[I].XAdv := Base[I];
    FP[I].YAdv := 0;
    FChain[I] := 0;
    FAttType[I] := 0;
  end;
  Result := False;
  if FN = 0 then
  begin
    Pos := FP;
    Result := FGposOk or (Length(FKern) >= 4);
    Exit;
  end;
  HasKern := False;
  if FGposOk then
  begin
    L := LookupsFor(Script, Lang);
    S := Script;
    if S = '' then S := 'DFLT';
    Lg := Lang;
    while (Lg <> '') and (Length(Lg) < 4) do Lg := Lg + ' ';
    KI := FScripts.IndexOf(S + '|' + Lg + '|' + FFeatures);
    if KI >= 0 then HasKern := TOtLookups(FScripts.Objects[KI]).HasKern;
  end
  else SetLength(L, 0);
  if Length(L) > 0 then
  begin
    Result := True;
    for J := 0 to High(L) do
    begin
      if not GetLookup(L[J], Lk) then Continue;
      I := 0;
      while I < FN do
        if not Skip(I, Lk) and ApplyLookupAt(Lk, I, 0, Nx) then I := Nx
        else Inc(I);
    end;
  end;
  if not HasKern and WantFeature('kern') and (Length(FKern) >= 4) then
  begin
    (* the kern table, when the script's GPOS language system has no 'kern'
     feature (as HarfBuzz chooses): pairs of glyphs across marks *)
    Result := True;
    FillChar(MarkLk, SizeOf(MarkLk), 0);
    MarkLk.Flag := 8;
    I := 0;
    while I < FN do
    begin
      if Skip(I, MarkLk) then
      begin
        Inc(I);
        Continue;
      end;
      J := NextIdx(I, MarkLk);
      if J < 0 then Break;
      if (FG[I] > 0) and (FG[J] > 0) then
      begin
        V := KernTableValue(FG[I], FG[J]);
        Inc(FP[I].XAdv, V);
      end;
      I := J;
    end;
  end;
  (* text12: marks zeroed after positioning, then the attachments *)
  Attached := False;
  for I := 0 to FN - 1 do
  begin
    if (Zero = 2) and (GlyphClass(I) = 3) then
    begin
      FP[I].XAdv := 0;
      FP[I].YAdv := 0;
    end;
    if FChain[I] <> 0 then Attached := True;
  end;
  (* text13: which glyphs were attached *)
  SetLength(FLastAtt, FN);
  for I := 0 to FN - 1 do FLastAtt[I] := Ord(FChain[I] <> 0);
  if Attached then
    for I := 0 to FN - 1 do Propagate(I, 64);
  for I := 0 to FN - 1 do Dec(FP[I].XAdv, Base[I]);
  Pos := FP;
  SetLength(FG, 0);
  SetLength(FMarks, 0);
  FP := nil;
end;

function TOtKern.Attached(I: Integer): Boolean;
begin
  Result := (I >= 0) and (I <= High(FLastAtt)) and (FLastAtt[I] <> 0);
end;

(* ---- rtl14 ---- *)
function TOtKern.PositionLig(const Glyphs, Marks, LigComps: TOtIntArray; const Script, Lang: string;
  out Pos: TOtPosArray): Boolean;
begin
  FLigComp := LigComps;
  try
    Result := Position(Glyphs, Marks, Script, Lang, Pos);
  finally
    SetLength(FLigComp, 0);
  end;
end;

procedure RevSet(var R: TOtCardArray; G: Integer; C: Cardinal);
var
  K, Old: Integer;
begin
  if (G <= 0) or (G > 65535) then Exit;
  if G > High(R) then
  begin
    Old := Length(R);
    SetLength(R, G + 1);
    for K := Old to High(R) do R[K] := 0;
  end;
  if (R[G] = 0) or (C < R[G]) then R[G] := C;
end;

function TOtKern.CharOfGlyph(G: Integer): Cardinal;
var
  T, Seg, S, StartC, EndC, Delta, RO, C, Gl, N, K: Integer;
  SC, EC, GS, CC: Cardinal;
begin
  if not FRevDone then
  begin
    FRevDone := True;
    SetLength(FRevCmap, 0);
    T := FCmapSub;
    if T >= 0 then
      case U16(FCmap, T) of
        4:
          begin
            Seg := U16(FCmap, T + 6) div 2;
            for S := 0 to Seg - 1 do
            begin
              EndC := U16(FCmap, T + 14 + 2 * S);
              StartC := U16(FCmap, T + 16 + 2 * Seg + 2 * S);
              Delta := U16(FCmap, T + 16 + 4 * Seg + 2 * S);
              RO := U16(FCmap, T + 16 + 6 * Seg + 2 * S);
              if (EndC = $FFFF) and (StartC = $FFFF) then Continue;
              for C := StartC to EndC do
              begin
                if RO = 0 then Gl := (C + Delta) and $FFFF
                else
                begin
                  Gl := U16(FCmap, T + 16 + 6 * Seg + 2 * S + RO + 2 * (C - StartC));
                  if Gl <> 0 then Gl := (Gl + Delta) and $FFFF;
                end;
                if FCmapSymbol and (C >= $F000) and (C <= $F0FF) then RevSet(FRevCmap, Gl, Cardinal(C - $F000))
                else RevSet(FRevCmap, Gl, Cardinal(C));
              end;
            end;
          end;
        12:
          begin
            N := Integer(U32(FCmap, T + 12));
            for K := 0 to N - 1 do
            begin
              SC := U32(FCmap, T + 16 + 12 * K);
              EC := U32(FCmap, T + 16 + 12 * K + 4);
              GS := U32(FCmap, T + 16 + 12 * K + 8);
              if (EC < SC) or (EC - SC > $10FFFF) then Continue;
              CC := SC;
              while CC <= EC do
              begin
                RevSet(FRevCmap, Integer(GS + (CC - SC)), CC);
                Inc(CC);
              end;
            end;
          end;
      end;
  end;
  if (G > 0) and (G <= High(FRevCmap)) then Result := FRevCmap[G] else Result := 0;
end;
(* ---- end rtl14 ---- *)

function TOtKern.HasMarkLookups(const Script: string): Boolean;
var
  Feats: string;
begin
  Feats := FFeatures;
  FFeatures := 'mark mkmk';
  try
    Result := FGposOk and (Length(LookupsFor(Script, '')) > 0);
  finally
    FFeatures := Feats;
  end;
end;

function TOtKern.PositionChars(const Codes: TOtCardArray; const Lang: string; out Pos: TOtPosArray): Boolean;
var
  G, Mk: TOtIntArray;
  I: Integer;
  Sc, S: string;
begin
  SetLength(G, Length(Codes));
  SetLength(Mk, Length(Codes));
  Sc := 'DFLT';
  for I := 0 to High(Codes) do
  begin
    G[I] := GlyphOf(Codes[I]);
    Mk[I] := Ord(OtIsMark(Codes[I]));
    if Sc = 'DFLT' then
    begin
      S := OtScriptOf(Codes[I]);
      if S <> 'DFLT' then Sc := S;
    end;
  end;
  Result := Position(G, Mk, Sc, Lang, Pos);
end;

function TOtKern.GlyphKern(G1, G2: Integer; const Script: string): Integer;
var
  G, Mk: TOtIntArray;
  P: TOtPosArray;
  Feats: string;
begin
  Result := 0;
  if (G1 <= 0) or (G2 <= 0) then Exit;
  SetLength(G, 2);
  G[0] := G1;
  G[1] := G2;
  SetLength(Mk, 0);
  (* text12: the pair's kerning alone *)
  Feats := FFeatures;
  FFeatures := 'kern';
  try
    if Position(G, Mk, Script, '', P) then Result := P[0].XAdv + P[1].XAdv;
  finally
    FFeatures := Feats;
  end;
end;

function TOtKern.CharKern(C1, C2: Cardinal): Integer;
var
  Sc: string;
begin
  (* common characters (digits, punctuation) take the other one's script *)
  Sc := OtScriptOf(C1);
  if Sc = 'DFLT' then Sc := OtScriptOf(C2);
  Result := GlyphKern(GlyphOf(C1), GlyphOf(C2), Sc);
end;

function TOtKern.LoadTables(const Cmap, Head, Gpos, Kern: TBytes): Boolean;
begin
  Result := LoadTables(Cmap, Head, Gpos, Kern, nil, nil, nil);
end;

function TOtKern.LoadTables(const Cmap, Head, Gpos, Kern, Gdef: TBytes): Boolean;
begin
  Result := LoadTables(Cmap, Head, Gpos, Kern, Gdef, nil, nil);
end;

function TOtKern.LoadTables(const Cmap, Head, Gpos, Kern, Gdef, Hhea, Hmtx: TBytes): Boolean;
var
  L, KL: TOtIntArray;
  AnyGpos, HK: Boolean;
begin
  FCmap := Cmap;
  FGpos := Gpos;
  FKern := Kern;
  FGdef := Gdef;
  FHmtx := Hmtx;
  FNumHM := U16(Hhea, 34);
  if 4 * FNumHM > Length(FHmtx) then FNumHM := Length(FHmtx) div 4;
  FScripts.Clear;
  FRevDone := False; (* rtl14 *)
  FUpem := U16(Head, 18);
  if (FUpem < 16) or (FUpem > 16384) then FUpem := 1000;
  ChooseCmap;
  FGlyphClassDef := 0;
  FMarkAttachDef := 0;
  FMarkSets := 0;
  if (Length(FGdef) >= 12) and (U16(FGdef, 0) = 1) then
  begin
    FGlyphClassDef := U16(FGdef, 4);
    FMarkAttachDef := U16(FGdef, 10);
    if (U16(FGdef, 2) >= 2) and (Length(FGdef) >= 14) then FMarkSets := U16(FGdef, 12);
  end;
  FGposOk := (Length(FGpos) >= 10) and (U16(FGpos, 0) = 1);
  FGposKern := FGposOk and CollectKernLookups('*', '', ' kern ', L, KL, HK) and (Length(L) > 0);
  (* text12: positioning other than kerning (marks, cursive) *)
  AnyGpos := FGposOk and CollectKernLookups('*', '', ' ' + OtAllGposFeatures + ' ', L, KL, HK) and (Length(L) > 0);
  Result := (FCmapSub >= 0) and (FGposKern or AnyGpos or (Length(FKern) >= 4));
end;

function TOtKern.LoadFont(const Font: TBytes; FontIndex: Integer): Boolean;
var
  C, H, G, K, D, HH, HM: TBytes;
begin
  SfntTable(Font, 'cmap', FontIndex, C);
  SfntTable(Font, 'head', FontIndex, H);
  SfntTable(Font, 'GPOS', FontIndex, G);
  SfntTable(Font, 'kern', FontIndex, K);
  SfntTable(Font, 'GDEF', FontIndex, D);
  SfntTable(Font, 'hhea', FontIndex, HH);
  SfntTable(Font, 'hmtx', FontIndex, HM);
  Result := LoadTables(C, H, G, K, D, HH, HM);
end;

end.
