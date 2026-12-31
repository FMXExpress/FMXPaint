unit ImgPdfFont;

(*
  FMXPaint - pdf14: PDF fonts for the page renderer (ISO 32000-1, 9.5 ..
  9.10), pure Pascal.

  - simple fonts (Type1, MMType1, TrueType, Type3): /FirstChar /Widths,
    /MissingWidth, /Encoding (a base encoding name, /Differences, the
    font's built-in encoding, Standard / WinAnsi / MacRoman / MacExpert /
    Symbol / ZapfDingbats);
  - composite fonts (Type0): the CMap (Identity-H / -V, embedded CMap
    streams with codespace ranges, cidrange / cidchar and usecmap,
    the predefined CJK CMaps (pdf15: bundled, ImgPdfCMaps; other
    predefined CMap files from PdfCMapDirs when present), the descendant
    CIDFontType0 / CIDFontType2 with /W, /DW, /W2, /DW2 (vertical
    writing) and /CIDToGIDMap; pdf15: installed substitutes for vertical
    text use their GSUB 'vrt2' / 'vert' forms, and CIDs of the four CJK
    collections find their characters through the bundled CMaps;
    pdf16: embedded fonts with Identity-V keep their CIDs' glyphs (no
    'vert' substitution, as Poppler, PDFium and Ghostscript); substitutes
    for Identity CIDFontType2 fonts take /ToUnicode /Identity-H codes as
    text, and CIDs of Arial / Times New Roman / Courier New as their
    glyph ids (pdf.js's table); TrueType Differences
    names g<n> are glyph ids;
  - font programs: /FontFile (Type 1, ImgType1Font), /FontFile2
    (TrueType: 'glyf' outlines through ImgGlyphOutline, the cmap
    subtables (3,1) (3,0) (1,0) in formats 0 / 4 / 6 / 12, 'post' glyph
    names), /FontFile3 (Type1C / CIDFontType0C / OpenType, ImgCff);
    glyphs are chosen as 9.6.6.4 describes for TrueType, by name for
    Type 1 and CFF;
  - fonts that are not embedded are replaced by an installed font
    (ImgFontFiles): the standard 14 by their metric-compatible
    equivalents (Liberation Sans / Serif / Mono, Times New Roman, Arial,
    Courier New, Nimbus), others by their own name and then by the
    descriptor's flags (serif, fixed pitch, symbolic, bold, italic);
    glyphs are found by Unicode (glyph names through the Adobe Glyph
    List), and a substitute much wider than the PDF's widths is narrowed
    (as Poppler does);
  - /ToUnicode CMaps: bfchar and bfrange (with destination arrays and
    UTF-16BE destinations, surrogate pairs and several characters), the
    parsing adapted from FMXExpress pdftotext (src/pdftotext.PDFParser.pas,
    ParseToUnicodeCMap / HexUTF16ToStr, MIT licence, Copyright (c) 2026
    FMXExpress), rewritten without generics: the TDictionary became a
    sorted code array; without a ToUnicode CMap the text comes from the
    glyph names.
  Glyph outlines come out as TCurvePath in glyph space, with the matrix
  to text space (FontMatrix); Type 3 glyphs are content streams the
  renderer runs.

  Compiles with Free Pascal ({$MODE DELPHI}) and Delphi 11+.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, Contnrs, ImgGif, ImgPdfParser, ImgSvgRaster, ImgPdfGlyphs,
  ImgCff, ImgType1Font, ImgGlyphOutline, ImgOtKern, ImgFontFiles,
  ImgOtGsub, ImgPdfCMaps;   (* pdf15 *)

type
  TPdfFontKind = (pfType1, pfTrueType, pfType3, pfType0);
  TPdfCardArray = array of Cardinal;
  TPdfIntArray = array of Integer;
  TPdfDblArray = array of Double;
  TPdfUStrArray = array of UnicodeString;

  (* character code -> Unicode text, sorted by code *)
  TPdfToUnicode = class
  private
    FCodes: TPdfCardArray;
    FText: TPdfUStrArray;
    FCount: Integer;
    procedure Add(Code: Cardinal; const S: UnicodeString);
    procedure Finish;
  public
    (* parses a ToUnicode CMap (bfchar / bfrange) *)
    procedure Parse(const CMap: TBytes);
    function Lookup(Code: Cardinal; out S: UnicodeString): Boolean;
    property Count: Integer read FCount;
  end;

  TPdfCodeRange = record
    Lo, Hi: Cardinal;
    NBytes: Integer;
  end;
  TPdfCidRange = record
    Lo, Hi: Cardinal;
    NBytes: Integer;
    CID: Integer;
  end;
  TPdfCodeRangeArray = array of TPdfCodeRange;
  TPdfCidRangeArray = array of TPdfCidRange;

  (* a CMap: character codes of 1..4 bytes -> CIDs *)
  TPdfCMap = class
  private
    FSpaces: TPdfCodeRangeArray;
    FRanges: TPdfCidRangeArray;
    FNRanges: Integer;
    FIdentity: Boolean;
    FVertical: Boolean;
    FName: string;
    (* pdf15: the ranges sorted by (bytes, low code), with the running
       maximum of (bytes, high code), for large CMaps *)
    FSortIdx: TPdfIntArray;
    FSortKey, FSortMax: array of Int64;
    FSortedN: Integer;
    procedure AddRange(Lo, Hi: Cardinal; NBytes, CID: Integer);
    procedure ParseData(const D: TBytes; Depth: Integer);
    function LoadBundled(const AName: string; Depth: Integer): Boolean;   (* pdf15 *)
    procedure SortRanges;
  public
    FOrdering: string;   (* pdf15: a bundled CMap's character collection *)
    function LoadPredefined(const AName: string; Depth: Integer = 0): Boolean;
    procedure LoadStream(F: TPdfFile; S: TPdfObj; Depth: Integer = 0);
    (* parses CMap text *)
    procedure LoadData(const D: TBytes);
    (* reads the next code at P; N = its length in bytes *)
    procedure NextCode(const S: TBytes; var P: Integer; out Code: Cardinal; out N: Integer);
    function CodeToCID(Code: Cardinal; N: Integer): Integer;
    property Vertical: Boolean read FVertical;
    property Identity: Boolean read FIdentity;
    property Name: string read FName;
  end;

  (* an sfnt font (TrueType or OpenType) *)
  TPdfSfnt = class
  private
    FData: TBytes;
    FCmap, FHmtx, FHhea, FPost, FHead: TBytes;
    FGlyf: TGlyfOutlines;
    FCff: TCffFont;
    FUpem, FNumHM, FNumGlyphs: Integer;
    FPostNames: TStringList;
    FPostDone: Boolean;
    FIndex: Integer;   (* pdf15 *)
    function FindSub(Pid, Eid: Integer): Integer;
    function SubLookup(Sub: Integer; Code: Cardinal): Integer;
    procedure LoadPost;
  public
    destructor Destroy; override;
    function Load(const Data: TBytes; Index: Integer): Boolean;
    function HasCmap(Pid, Eid: Integer): Boolean;
    function CmapGlyph(Pid, Eid: Integer; Code: Cardinal): Integer;   (* 0 = none *)
    function UnicodeGlyph(U: Cardinal): Integer;
    function GlyphOfPostName(const N: string): Integer;
    function Advance(G: Integer): Integer;
    (* glyph G in font units (y up), drawn for about PixelsPerEm pixels *)
    function GlyphPath(G: Integer; PixelsPerEm: Double; Path: TCurvePath): Boolean;
    property UnitsPerEm: Integer read FUpem;
    property NumGlyphs: Integer read FNumGlyphs;
    function IsCff: Boolean;
    property Cff: TCffFont read FCff;
    (* pdf15: a table of the font ('' when absent) *)
    function Table(const Tag: string): TBytes;
  end;

  TPdfGlyphSource = (gsNone, gsType1, gsCff, gsSfnt, gsType3);

  TPdfFont = class
  private
    FFile: TPdfFile;
    FDict: TPdfObj;
    FKind: TPdfFontKind;
    FBaseFont: string;
    FFlags: Integer;
    FWidths: TPdfDblArray;     (* simple: code - FirstChar *)
    FFirstChar: Integer;
    FMissingWidth: Double;
    FHaveWidths: Boolean;
    FNames: TGlyphNameArray;   (* simple: code -> glyph name ('' = none) *)
    FHaveNames: Boolean;       (* an /Encoding or a built-in encoding gave names *)
    FPdfEncoding: Boolean;     (* the PDF gave /Encoding (name or /Differences) *)
    FHasDifferences: Boolean;
    FBaseEncName: string;
    FCMap: TPdfCMap;
    FToUni: TPdfToUnicode;
    (* CID *)
    FCidW: TPdfIntArray;       (* pairs: first CID, last CID *)
    FCidWVal: TPdfDblArray;
    FNCidW: Integer;
    FDW: Double;
    FDW2Y, FDW2V: Double;      (* vertical: position vector y and w1y *)
    (* pdf15: /W2: CID pairs and (w1y, vx, vy) triples *)
    FCidW2: TPdfIntArray;
    FCidW2Val: TPdfDblArray;
    FNCidW2: Integer;
    FVertGids: TPdfIntArray;   (* substituted fonts: GSUB vert / vrt2, -1 = not looked up *)
    FGsubTried: Boolean;
    FGsub: TOtGsub;
    FCidToGid: TPdfIntArray;
    FCidToGidIdentity: Boolean;
    FCidKind: Integer;         (* 0 = CIDFontType0, 2 = CIDFontType2 *)
    FOrdering: string;         (* CIDSystemInfo: Japan1, GB1, CNS1, Korea1, ... *)
    FCidUni: TPdfToUnicode;    (* CID -> text from the ordering's UCS2 CMap *)
    FUniCodes: Boolean;        (* pdf16: /ToUnicode /Identity-H: the codes are UCS-2 *)
    FCidUniTried: Boolean;
    (* programs *)
    FSource: TPdfGlyphSource;
    FT1: TType1Font;
    FCffF: TCffFont;
    FSfnt: TPdfSfnt;
    FSubstituted: Boolean;
    FSubstName: string;
    FSubstScale: Double;
    FSymbolic: Boolean;
    FMatrix: TAffine;          (* glyph space -> text space *)
    (* substituted fonts: other installed fonts for the characters the
       substitute does not have (loaded on the first miss) *)
    FFallbacks: TObjectList;
    FFallbacksTried: Boolean;
    (* Type 3 *)
    FCharProcs: TPdfObj;
    FResources: TPdfObj;
    (* glyph cache: gid -> path (Type 1 / CFF only; TrueType depends on size) *)
    FCache: TObjectList;
    FLastError: string;
    procedure LoadSimple;
    procedure LoadType0;
    procedure LoadEncoding(EncObj: TPdfObj);
    procedure LoadProgram(Desc: TPdfObj; IsCidFont: Boolean);
    procedure Substitute(Desc: TPdfObj);
    function GlyphOfCode(Code: Cardinal; N: Integer): Integer;
    function UnicodeOfCode(Code: Cardinal; N: Integer): UnicodeString;
    function GetVertical: Boolean;
    function CidUni: TPdfToUnicode;
    function StdOrderFont: Boolean;   (* pdf16 *)
    procedure LoadFallbacks;
    function FallbackPath(Code: Cardinal; N: Integer; PixelsPerEm: Double; Path: TCurvePath): Boolean;
    procedure AddW2(First, Last: Integer; W1Y, VX, VY: Double);   (* pdf15 *)
    function VerticalGlyph(G: Integer): Integer;                  (* pdf15 *)
  public
    constructor Create(F: TPdfFile; Dict: TPdfObj);
    destructor Destroy; override;
    (* the next code of a shown string *)
    procedure NextCode(const S: TBytes; var P: Integer; out Code: Cardinal; out N: Integer);
    (* the advance of a code in text space units (1 = font size; Type 3
       through its font matrix) *)
    function CodeWidth(Code: Cardinal; N: Integer): Double;
    (* vertical writing: the advance (negative y) and the position vector *)
    procedure CodeVertical(Code: Cardinal; N: Integer; out W1Y, VX, VY: Double);
    (* the glyph of a code (glyph space; GlyphMatrix maps to text space);
       False when there is nothing to draw *)
    function CodePath(Code: Cardinal; N: Integer; PixelsPerEm: Double; Path: TCurvePath): Boolean;
    (* Type 3: the glyph procedure of a code *)
    function CodeProc(Code: Cardinal): TPdfObj;
    (* the text of a code (ToUnicode, else the glyph name) *)
    function CodeText(Code: Cardinal; N: Integer): UnicodeString;
    property Kind: TPdfFontKind read FKind;
    property BaseFont: string read FBaseFont;
    property GlyphMatrix: TAffine read FMatrix;
    property Vertical: Boolean read GetVertical;
    property Substituted: Boolean read FSubstituted;
    property SubstName: string read FSubstName;
    property Source: TPdfGlyphSource read FSource;
    property Resources: TPdfObj read FResources;
    property Flags: Integer read FFlags;
    property LastError: string read FLastError;
    (* a family name for text layers: the base font without its subset tag
       and style *)
    function FamilyName: string;
    function IsBold: Boolean;
    function IsItalic: Boolean;
  end;

var
  (* directories with predefined CMap files (searched recursively by
     name); the platform's usual ones by default *)
  PdfCMapDirs: TStringList = nil;
  (* a font by family from the system when no font file of that family is
     found (the app installs GDI's GetFontData on Windows, which also
     reaches the fonts Wine serves): the whole font file and the face
     in a collection; False when the system has no face of exactly that
     family *)
  PdfFontDataHook: function(const Family: string; Bold, Italic: Boolean; out Data: TBytes;
    out Index: Integer): Boolean = nil;

(* strips an "ABCDEF+" subset tag *)
function PdfStripSubset(const Name: string): string;
(* a font file's bytes, read once per path (cached) *)
function PdfFontFileBytes(const Path: string): TBytes;
procedure PdfFontCacheClear;

implementation

const
  FlagFixed = 1;
  FlagSerif = 2;
  FlagSymbolic = 4;
  FlagScript = 8;
  FlagNonSymbolic = 32;
  FlagItalic = 64;
  FlagForceBold = 1 shl 18;

var
  GFileCache: TStringList = nil;   (* path -> TBytesHolder *)

type
  TBytesHolder = class
    Data: TBytes;
  end;

function PdfFontFileBytes(const Path: string): TBytes;
var
  I: Integer;
  H: TBytesHolder;
  FS: TFileStream;
begin
  Result := nil;
  if GFileCache = nil then
  begin
    GFileCache := TStringList.Create;
    GFileCache.Sorted := True;
    GFileCache.OwnsObjects := True;
  end;
  if GFileCache.Find(Path, I) then
  begin
    Result := TBytesHolder(GFileCache.Objects[I]).Data;
    Exit;
  end;
  H := TBytesHolder.Create;
  try
    FS := TFileStream.Create(Path, fmOpenRead or fmShareDenyNone);
    try
      SetLength(H.Data, FS.Size);
      if FS.Size > 0 then FS.ReadBuffer(H.Data[0], FS.Size);
    finally
      FS.Free;
    end;
  except
    H.Data := nil;
  end;
  GFileCache.AddObject(Path, H);
  Result := H.Data;
end;

procedure PdfFontCacheClear;
begin
  if GFileCache <> nil then GFileCache.Clear;
end;

function PdfStripSubset(const Name: string): string;
var
  I: Integer;
begin
  Result := Name;
  if (Length(Name) > 7) and (Name[7] = '+') then
  begin
    for I := 1 to 6 do
      if not ((Name[I] >= 'A') and (Name[I] <= 'Z')) then Exit;
    Result := Copy(Name, 8, MaxInt);
  end;
end;

(* ====================================================================== *)
(* ToUnicode CMaps (adapted from FMXExpress pdftotext, MIT)              *)
(* ====================================================================== *)

procedure TPdfToUnicode.Add(Code: Cardinal; const S: UnicodeString);
begin
  if FCount >= Length(FCodes) then
  begin
    SetLength(FCodes, FCount * 2 + 64);
    SetLength(FText, FCount * 2 + 64);
  end;
  FCodes[FCount] := Code;
  FText[FCount] := S;
  Inc(FCount);
end;

(* sorts by code; for a code given twice the later entry wins (as the
   dictionary's AddOrSetValue did) *)
procedure TPdfToUnicode.Finish;
var
  Idx: TPdfIntArray;
  I, J, K, Gap, T: Integer;
  NC: TPdfCardArray;
  NT: TPdfUStrArray;
begin
  SetLength(Idx, FCount);
  for I := 0 to FCount - 1 do Idx[I] := I;
  Gap := FCount div 2;
  while Gap > 0 do
  begin
    for I := Gap to FCount - 1 do
    begin
      T := Idx[I];
      J := I;
      while (J >= Gap) and ((FCodes[Idx[J - Gap]] > FCodes[T]) or
        ((FCodes[Idx[J - Gap]] = FCodes[T]) and (Idx[J - Gap] > T))) do
      begin
        Idx[J] := Idx[J - Gap];
        Dec(J, Gap);
      end;
      Idx[J] := T;
    end;
    Gap := Gap div 2;
  end;
  SetLength(NC, FCount);
  SetLength(NT, FCount);
  K := 0;
  for I := 0 to FCount - 1 do
  begin
    if (K > 0) and (NC[K - 1] = FCodes[Idx[I]]) then
      NT[K - 1] := FText[Idx[I]]   (* the later one *)
    else
    begin
      NC[K] := FCodes[Idx[I]];
      NT[K] := FText[Idx[I]];
      Inc(K);
    end;
  end;
  SetLength(NC, K);
  SetLength(NT, K);
  FCodes := NC;
  FText := NT;
  FCount := K;
end;

function HexDigitVal(C: Char): Integer;
begin
  case C of
    '0'..'9': Result := Ord(C) - Ord('0');
    'A'..'F': Result := Ord(C) - Ord('A') + 10;
    'a'..'f': Result := Ord(C) - Ord('a') + 10;
  else
    Result := -1;
  end;
end;

function HexToCard(const Hex: string): Cardinal;
var
  I, V: Integer;
begin
  Result := 0;
  for I := 1 to Length(Hex) do
  begin
    V := HexDigitVal(Hex[I]);
    if V >= 0 then Result := (Result shl 4) or Cardinal(V);
  end;
end;

(* a UTF-16BE hex destination: every 4 hex digits are one UTF-16 code
   unit (pdftotext's HexUTF16ToStr) *)
function HexUTF16ToStr(const Hex: string): UnicodeString;
var
  I, Len: Integer;
begin
  Result := '';
  Len := Length(Hex);
  I := 1;
  while I + 3 <= Len do
  begin
    Result := Result + WideChar(HexToCard(Copy(Hex, I, 4)));
    Inc(I, 4);
  end;
  (* a trailing single byte (uncommon, but be lenient) *)
  if I + 1 <= Len then
    Result := Result + WideChar(HexToCard(Copy(Hex, I, 2)));
end;

procedure TPdfToUnicode.Parse(const CMap: TBytes);
var
  CMapStr: string;
  Len: Integer;

  function IsWS(C: Char): Boolean;
  begin
    Result := (C = #9) or (C = #10) or (C = #12) or (C = #13) or (C = #32) or (C = #0);
  end;

  (* the next <hex> token at or after P (P moves past '>'); stops at [ or ] *)
  function NextHex(var P: Integer; Bound: Integer; out Hex: string): Boolean;
  begin
    Hex := '';
    Result := False;
    while (P <= Bound) and (CMapStr[P] <> '<') and (CMapStr[P] <> '[') and (CMapStr[P] <> ']') do
      Inc(P);
    if (P > Bound) or (CMapStr[P] <> '<') then Exit;
    Inc(P); (* skip '<' *)
    while (P <= Bound) and (CMapStr[P] <> '>') do
    begin
      if not IsWS(CMapStr[P]) then Hex := Hex + CMapStr[P];
      Inc(P);
    end;
    Inc(P); (* skip '>' *)
    Result := True;
  end;

  function PosFrom(const Sub: string; From: Integer): Integer;
  var
    I, J: Integer;
    Ok: Boolean;
  begin
    Result := 0;
    for I := From to Len - Length(Sub) + 1 do
    begin
      Ok := True;
      for J := 1 to Length(Sub) do
        if CMapStr[I + J - 1] <> Sub[J] then
        begin
          Ok := False;
          Break;
        end;
      if Ok then
      begin
        Result := I;
        Exit;
      end;
    end;
  end;

  (* the destination for code Lo + K of a range: the last UTF-16 unit
     counts up (9.10.3) *)
  function RangeDest(const Dst: UnicodeString; K: Cardinal): UnicodeString;
  var
    L: Integer;
    V: Cardinal;
  begin
    Result := Dst;
    L := Length(Result);
    if L = 0 then Exit;
    V := Ord(Result[L]) + K;
    if (L >= 2) and (Ord(Result[L - 1]) >= $D800) and (Ord(Result[L - 1]) <= $DBFF) then
    begin
      (* a surrogate pair: count up the code point *)
      V := (Cardinal(Ord(Result[L - 1]) - $D800) shl 10) + Cardinal(Ord(Result[L]) - $DC00) + Cardinal($10000) + K;
      Result[L - 1] := WideChar($D800 + ((V - $10000) shr 10));
      Result[L] := WideChar($DC00 + ((V - $10000) and $3FF));
    end
    else
      Result[L] := WideChar(V and $FFFF);
  end;

var
  P, BlockStart, BlockEnd, I: Integer;
  SrcHex, DstHex, LoHex, HiHex: string;
  Lo, Hi, C: Cardinal;
  Dst: UnicodeString;
begin
  FCount := 0;
  SetLength(CMapStr, Length(CMap));
  for I := 0 to High(CMap) do CMapStr[I + 1] := Chr(CMap[I]);
  Len := Length(CMapStr);

  (* --- bfchar blocks --- *)
  P := 1;
  repeat
    BlockStart := PosFrom('beginbfchar', P);
    if BlockStart = 0 then Break;
    BlockStart := BlockStart + Length('beginbfchar');
    BlockEnd := PosFrom('endbfchar', BlockStart);
    if BlockEnd = 0 then BlockEnd := Len + 1;
    P := BlockStart;
    while P < BlockEnd do
    begin
      if not NextHex(P, BlockEnd - 1, SrcHex) then Break;
      if not NextHex(P, BlockEnd - 1, DstHex) then Break;
      if (SrcHex <> '') and (Length(SrcHex) <= 8) then
        Add(HexToCard(SrcHex), HexUTF16ToStr(DstHex));
    end;
    P := BlockEnd + Length('endbfchar');
  until P > Len;

  (* --- bfrange blocks --- *)
  P := 1;
  repeat
    BlockStart := PosFrom('beginbfrange', P);
    if BlockStart = 0 then Break;
    BlockStart := BlockStart + Length('beginbfrange');
    BlockEnd := PosFrom('endbfrange', BlockStart);
    if BlockEnd = 0 then BlockEnd := Len + 1;
    P := BlockStart;
    while P < BlockEnd do
    begin
      (* lo, hi *)
      if not NextHex(P, BlockEnd - 1, LoHex) then Break;
      if not NextHex(P, BlockEnd - 1, HiHex) then Break;
      if (LoHex = '') or (HiHex = '') or (Length(LoHex) > 8) or (Length(HiHex) > 8) then Break;
      Lo := HexToCard(LoHex);
      Hi := HexToCard(HiHex);
      if Hi < Lo then Continue;
      if Hi - Lo > 65535 then Hi := Lo + 65535;
      (* the next non-white character decides: array or single destination *)
      while (P < BlockEnd) and IsWS(CMapStr[P]) do Inc(P);
      if (P < BlockEnd) and (CMapStr[P] = '[') then
      begin
        Inc(P); (* skip '[' *)
        C := Lo;
        while (P < BlockEnd) and (CMapStr[P] <> ']') do
        begin
          while (P < BlockEnd) and IsWS(CMapStr[P]) do Inc(P);
          if (P < BlockEnd) and (CMapStr[P] = ']') then Break;
          if not NextHex(P, BlockEnd - 1, DstHex) then Break;
          if C <= Hi then Add(C, HexUTF16ToStr(DstHex));
          Inc(C);
        end;
        if (P < BlockEnd) and (CMapStr[P] = ']') then Inc(P);
      end
      else
      begin
        if not NextHex(P, BlockEnd - 1, DstHex) then Break;
        Dst := HexUTF16ToStr(DstHex);
        C := Lo;
        while True do
        begin
          Add(C, RangeDest(Dst, C - Lo));
          if C >= Hi then Break;
          Inc(C);
        end;
      end;
    end;
    P := BlockEnd + Length('endbfrange');
  until P > Len;
  Finish;
end;

function TPdfToUnicode.Lookup(Code: Cardinal; out S: UnicodeString): Boolean;
var
  Lo, Hi, Mid: Integer;
begin
  Result := False;
  S := '';
  Lo := 0;
  Hi := FCount - 1;
  while Lo <= Hi do
  begin
    Mid := (Lo + Hi) div 2;
    if FCodes[Mid] = Code then
    begin
      S := FText[Mid];
      Result := True;
      Exit;
    end;
    if FCodes[Mid] < Code then Lo := Mid + 1 else Hi := Mid - 1;
  end;
end;

(* ====================================================================== *)
(* CMaps                                                                  *)
(* ====================================================================== *)

procedure TPdfCMap.AddRange(Lo, Hi: Cardinal; NBytes, CID: Integer);
begin
  if FNRanges >= Length(FRanges) then SetLength(FRanges, FNRanges * 2 + 32);
  FRanges[FNRanges].Lo := Lo;
  FRanges[FNRanges].Hi := Hi;
  FRanges[FNRanges].NBytes := NBytes;
  FRanges[FNRanges].CID := CID;
  Inc(FNRanges);
end;

function BytesToCard(const B: TBytes): Cardinal;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to Min(3, High(B)) do Result := (Result shl 8) or B[I];
end;

procedure TPdfCMap.ParseData(const D: TBytes; Depth: Integer);
var
  L: TPdfLexer;
  Mode: Integer;   (* 1 codespace, 2 cidrange, 3 cidchar *)
  Vals: array[0..2] of TBytes;
  Nums: array[0..2] of Double;
  Kinds: array[0..2] of TPdfToken;
  NV, NB, K: Integer;
  LastName: string;
begin
  LexInit(L, D, 0, Length(D));
  LexNext(L);
  Mode := 0;
  NV := 0;
  LastName := '';
  while L.Tok <> ptEOF do
  begin
    case L.Tok of
      ptKeyword:
        begin
          if L.TokStr = 'begincodespacerange' then Mode := 1
          else if L.TokStr = 'begincidrange' then Mode := 2
          else if L.TokStr = 'begincidchar' then Mode := 3
          else if (L.TokStr = 'endcodespacerange') or (L.TokStr = 'endcidrange') or
            (L.TokStr = 'endcidchar') then Mode := 0
          else if (L.TokStr = 'usecmap') and (LastName <> '') then
          begin
            if Depth < 4 then LoadPredefined(LastName, Depth + 1);
          end
          else if (L.TokStr = 'def') and (LastName = 'WMode') then
          else if (L.TokStr = 'beginbfrange') or (L.TokStr = 'beginbfchar') or
            (L.TokStr = 'beginnotdefrange') or (L.TokStr = 'beginnotdefchar') then Mode := 0;
          NV := 0;
          LastName := '';
        end;
      ptName:
        begin
          LastName := L.TokStr;
          NV := 0;
        end;
      ptNumber:
        begin
          if (LastName = 'WMode') and (Depth = 0) then FVertical := L.TokNum = 1;
          if Mode in [2, 3] then
          begin
            Kinds[NV] := ptNumber;
            Nums[NV] := L.TokNum;
            Inc(NV);
          end;
        end;
      ptString:
        if Mode <> 0 then
        begin
          Kinds[NV] := ptString;
          Vals[NV] := Copy(L.TokBytes);
          Inc(NV);
        end;
    else
      NV := 0;
    end;
    if (Mode = 1) and (NV = 2) then
    begin
      NB := Length(Vals[0]);
      if (NB >= 1) and (NB <= 4) then
      begin
        K := Length(FSpaces);
        SetLength(FSpaces, K + 1);
        FSpaces[K].Lo := BytesToCard(Vals[0]);
        FSpaces[K].Hi := BytesToCard(Vals[1]);
        FSpaces[K].NBytes := NB;
      end;
      NV := 0;
    end
    else if (Mode = 2) and (NV = 3) then
    begin
      if (Kinds[0] = ptString) and (Kinds[1] = ptString) and (Kinds[2] = ptNumber) then
        AddRange(BytesToCard(Vals[0]), BytesToCard(Vals[1]), Length(Vals[0]), Round(Nums[2]));
      NV := 0;
    end
    else if (Mode = 3) and (NV = 2) then
    begin
      if (Kinds[0] = ptString) and (Kinds[1] = ptNumber) then
        AddRange(BytesToCard(Vals[0]), BytesToCard(Vals[0]), Length(Vals[0]), Round(Nums[1]));
      NV := 0;
    end;
    if NV >= 3 then NV := 0;
    LexNext(L);
  end;
end;

function FindFileRec(const Dir, Name: string; Depth: Integer): string;
var
  SR: TSearchRec;
begin
  Result := '';
  if Depth > 4 then Exit;
  if FileExists(IncludeTrailingPathDelimiter(Dir) + Name) then
  begin
    Result := IncludeTrailingPathDelimiter(Dir) + Name;
    Exit;
  end;
  if FindFirst(IncludeTrailingPathDelimiter(Dir) + '*', faDirectory, SR) = 0 then
  try
    repeat
      if ((SR.Attr and faDirectory) <> 0) and (SR.Name <> '.') and (SR.Name <> '..') then
      begin
        Result := FindFileRec(IncludeTrailingPathDelimiter(Dir) + SR.Name, Name, Depth + 1);
        if Result <> '' then Exit;
      end;
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;
end;

(* pdf15: a CMap of ImgPdfCMaps (its usecmap first, then its own ranges) *)
function TPdfCMap.LoadBundled(const AName: string; Depth: Integer): Boolean;
var
  Use, Ord: string;
  WM, I, K: Integer;
  Sp: TPdfBCSpaceArray;
  Rg: TPdfBCRangeArray;
  Found: Boolean;
begin
  Result := PdfBundledCMap(AName, Use, Ord, WM, Sp, Rg);
  if not Result then Exit;
  if (Use <> '') and (Depth < 4) then LoadPredefined(Use, Depth + 1);
  if (Depth = 0) and (WM = 1) then FVertical := True;
  if FOrdering = '' then FOrdering := Ord;
  for I := 0 to High(Sp) do
  begin
    Found := False;
    for K := 0 to High(FSpaces) do
      if (FSpaces[K].NBytes = Sp[I].NBytes) and (FSpaces[K].Lo = Sp[I].Lo) and (FSpaces[K].Hi = Sp[I].Hi) then
        Found := True;
    if not Found then
    begin
      K := Length(FSpaces);
      SetLength(FSpaces, K + 1);
      FSpaces[K].NBytes := Sp[I].NBytes;
      FSpaces[K].Lo := Sp[I].Lo;
      FSpaces[K].Hi := Sp[I].Hi;
    end;
  end;
  for I := 0 to High(Rg) do AddRange(Rg[I].Lo, Rg[I].Hi, Rg[I].NBytes, Rg[I].CID);
end;

function TPdfCMap.LoadPredefined(const AName: string; Depth: Integer): Boolean;
var
  I: Integer;
  Path: string;
  D: TBytes;
begin
  Result := False;
  if Depth = 0 then FName := AName;
  if (AName = 'Identity-H') or (AName = 'Identity-V') then
  begin
    FIdentity := (FNRanges = 0);
    if AName = 'Identity-V' then FVertical := True;
    if Length(FSpaces) = 0 then
    begin
      SetLength(FSpaces, 1);
      FSpaces[0].Lo := 0;
      FSpaces[0].Hi := $FFFF;
      FSpaces[0].NBytes := 2;
    end;
    AddRange(0, $FFFF, 2, 0);
    Result := True;
    Exit;
  end;
  if (Length(AName) > 2) and (Copy(AName, Length(AName) - 1, 2) = '-V') then FVertical := True;
  (* pdf15: the bundled predefined CJK CMaps *)
  if LoadBundled(AName, Depth) then
  begin
    Result := True;
    Exit;
  end;
  if PdfCMapDirs = nil then Exit;
  for I := 0 to PdfCMapDirs.Count - 1 do
  begin
    Path := FindFileRec(PdfCMapDirs[I], AName, 0);
    if Path <> '' then
    begin
      D := PdfFontFileBytes(Path);
      if Length(D) > 0 then
      begin
        ParseData(D, Depth);
        Result := True;
      end;
      Exit;
    end;
  end;
end;

procedure TPdfCMap.LoadData(const D: TBytes);
begin
  ParseData(D, 0);
end;

procedure TPdfCMap.LoadStream(F: TPdfFile; S: TPdfObj; Depth: Integer);
var
  Sd: TPdfStreamData;
  Use: TPdfObj;
begin
  if (S = nil) or (S.Kind <> pkStream) then Exit;
  if F.DictInt(S, 'WMode', 0) = 1 then FVertical := True;
  FName := F.DictName(S, 'CMapName');
  Use := F.DictGet(S, 'UseCMap');
  if (Use <> nil) and (Depth < 4) then
  begin
    if Use.Kind = pkName then LoadPredefined(Use.Str, Depth + 1)
    else if Use.Kind = pkStream then LoadStream(F, Use, Depth + 1);
  end;
  try
    Sd := F.DecodeStream(S);
    ParseData(Sd.Data, Depth);
  except
    on E: EImgFormat do F.Warn('CMap: ' + E.Message);
  end;
end;

procedure TPdfCMap.NextCode(const S: TBytes; var P: Integer; out Code: Cardinal; out N: Integer);
var
  K, I: Integer;
  C: Cardinal;
begin
  Code := 0;
  N := 1;
  if P >= Length(S) then Exit;
  if Length(FSpaces) = 0 then
  begin
    (* no codespace: two bytes for Identity-like maps, else one *)
    if FIdentity and (P + 1 < Length(S)) then
    begin
      Code := (S[P] shl 8) or S[P + 1];
      N := 2;
      Inc(P, 2);
    end
    else
    begin
      Code := S[P];
      Inc(P);
    end;
    Exit;
  end;
  C := 0;
  for K := 1 to 4 do
  begin
    if P + K - 1 >= Length(S) then Break;
    C := (C shl 8) or S[P + K - 1];
    for I := 0 to High(FSpaces) do
      if (FSpaces[I].NBytes = K) and (C >= FSpaces[I].Lo) and (C <= FSpaces[I].Hi) then
      begin
        (* byte-wise range check for multi-byte spaces *)
        Code := C;
        N := K;
        Inc(P, K);
        Exit;
      end;
  end;
  (* no match: take the length of the shortest codespace *)
  K := 4;
  for I := 0 to High(FSpaces) do K := Min(K, FSpaces[I].NBytes);
  C := 0;
  for I := 0 to K - 1 do
    if P + I < Length(S) then C := (C shl 8) or S[P + I];
  Code := C;
  N := K;
  Inc(P, K);
end;

procedure TPdfCMap.SortRanges;
var
  I, J, Gap, T: Integer;
  M: Int64;

  function KeyOf(K: Integer): Int64;
  begin
    Result := (Int64(FRanges[K].NBytes) shl 32) or FRanges[K].Lo;
  end;

begin
  SetLength(FSortIdx, FNRanges);
  SetLength(FSortKey, FNRanges);
  SetLength(FSortMax, FNRanges);
  for I := 0 to FNRanges - 1 do FSortIdx[I] := I;
  Gap := FNRanges div 2;
  while Gap > 0 do
  begin
    for I := Gap to FNRanges - 1 do
    begin
      T := FSortIdx[I];
      J := I;
      while (J >= Gap) and (KeyOf(FSortIdx[J - Gap]) > KeyOf(T)) do
      begin
        FSortIdx[J] := FSortIdx[J - Gap];
        Dec(J, Gap);
      end;
      FSortIdx[J] := T;
    end;
    Gap := Gap div 2;
  end;
  M := -1;
  for I := 0 to FNRanges - 1 do
  begin
    FSortKey[I] := KeyOf(FSortIdx[I]);
    if (Int64(FRanges[FSortIdx[I]].NBytes) shl 32) or FRanges[FSortIdx[I]].Hi > M then
      M := (Int64(FRanges[FSortIdx[I]].NBytes) shl 32) or FRanges[FSortIdx[I]].Hi;
    FSortMax[I] := M;
  end;
  FSortedN := FNRanges;
end;

function TPdfCMap.CodeToCID(Code: Cardinal; N: Integer): Integer;
var
  I, Lo, Hi, Mid, Best: Integer;
  K: Int64;
begin
  Result := 0;
  (* pdf15: large CMaps by binary search; the latest range that holds the
     code wins, as below *)
  if FNRanges > 64 then
  begin
    if FSortedN <> FNRanges then SortRanges;
    K := (Int64(N) shl 32) or Code;
    Lo := 0;
    Hi := FNRanges - 1;
    I := -1;
    while Lo <= Hi do
    begin
      Mid := (Lo + Hi) div 2;
      if FSortKey[Mid] <= K then
      begin
        I := Mid;
        Lo := Mid + 1;
      end
      else
        Hi := Mid - 1;
    end;
    Best := -1;
    while (I >= 0) and (FSortMax[I] >= K) do
    begin
      if (FRanges[FSortIdx[I]].NBytes = N) and (Code <= FRanges[FSortIdx[I]].Hi) and
        (Code >= FRanges[FSortIdx[I]].Lo) and (FSortIdx[I] > Best) then Best := FSortIdx[I];
      Dec(I);
    end;
    if Best >= 0 then Result := FRanges[Best].CID + Integer(Code - FRanges[Best].Lo)
    else if FIdentity then Result := Integer(Code);
    Exit;
  end;
  (* later ranges override earlier ones (usecmap first, then own) *)
  for I := FNRanges - 1 downto 0 do
    if (FRanges[I].NBytes = N) and (Code >= FRanges[I].Lo) and (Code <= FRanges[I].Hi) then
    begin
      Result := FRanges[I].CID + Integer(Code - FRanges[I].Lo);
      Exit;
    end;
  if FIdentity then Result := Integer(Code);
end;

(* ====================================================================== *)
(* sfnt fonts                                                             *)
(* ====================================================================== *)

destructor TPdfSfnt.Destroy;
begin
  FGlyf.Free;
  FCff.Free;
  FPostNames.Free;
  inherited;
end;

function TPdfSfnt.Load(const Data: TBytes; Index: Integer): Boolean;
var
  Glyf, Loca, Maxp, CffT: TBytes;
begin
  Result := False;
  FData := Data;
  FIndex := Index;   (* pdf15 *)
  if SfntFontCount(Data) = 0 then Exit;
  SfntTable(Data, 'cmap', Index, FCmap);
  SfntTable(Data, 'hmtx', Index, FHmtx);
  SfntTable(Data, 'hhea', Index, FHhea);
  SfntTable(Data, 'post', Index, FPost);
  SfntTable(Data, 'head', Index, FHead);
  SfntTable(Data, 'maxp', Index, Maxp);
  FUpem := OtU16(FHead, 18);
  if (FUpem < 16) or (FUpem > 16384) then FUpem := 1000;
  FNumHM := OtU16(FHhea, 34);
  FNumGlyphs := OtU16(Maxp, 4);
  if SfntTable(Data, 'glyf', Index, Glyf) and SfntTable(Data, 'loca', Index, Loca) then
  begin
    FGlyf := TGlyfOutlines.Create;
    if not FGlyf.Load(Glyf, Loca, FHead, Maxp) then FreeAndNil(FGlyf);
  end;
  if (FGlyf = nil) and SfntTable(Data, 'CFF ', Index, CffT) then
  begin
    FCff := TCffFont.Create;
    if not FCff.Load(CffT) then FreeAndNil(FCff)
    else if FNumGlyphs = 0 then FNumGlyphs := FCff.NumGlyphs;
  end;
  Result := (FGlyf <> nil) or (FCff <> nil);
end;

function TPdfSfnt.Table(const Tag: string): TBytes;
begin
  if not SfntTable(FData, Tag, FIndex, Result) then Result := nil;
end;

function TPdfSfnt.FindSub(Pid, Eid: Integer): Integer;
var
  N, I: Integer;
begin
  Result := -1;
  N := OtU16(FCmap, 2);
  for I := 0 to N - 1 do
    if (OtU16(FCmap, 4 + 8 * I) = Pid) and ((Eid < 0) or (OtU16(FCmap, 6 + 8 * I) = Eid)) then
    begin
      Result := Integer(OtU32(FCmap, 8 + 8 * I));
      if (Result <= 0) or (Result >= Length(FCmap)) then Result := -1 else Exit;
    end;
end;

function TPdfSfnt.SubLookup(Sub: Integer; Code: Cardinal): Integer;
var
  Fmt, SegX2, I, EndC, StartC, Delta, RO, P, First, Cnt, NG: Integer;
  Lo, Hi, Mid: Integer;
  S, E, G: Cardinal;
begin
  Result := 0;
  if Sub < 0 then Exit;
  Fmt := OtU16(FCmap, Sub);
  case Fmt of
    0:
      if Code < 256 then Result := FCmap[Min(High(FCmap), Sub + 6 + Integer(Code))];
    4:
      begin
        if Code > $FFFF then Exit;
        SegX2 := OtU16(FCmap, Sub + 6);
        (* binary search over the end codes *)
        Lo := 0;
        Hi := SegX2 div 2 - 1;
        while Lo < Hi do
        begin
          Mid := (Lo + Hi) div 2;
          if Cardinal(OtU16(FCmap, Sub + 14 + 2 * Mid)) < Code then Lo := Mid + 1 else Hi := Mid;
        end;
        I := Lo;
        EndC := OtU16(FCmap, Sub + 14 + 2 * I);
        StartC := OtU16(FCmap, Sub + 16 + SegX2 + 2 * I);
        if (Integer(Code) > EndC) or (Integer(Code) < StartC) then Exit;
        Delta := OtS16(FCmap, Sub + 16 + 2 * SegX2 + 2 * I);
        P := Sub + 16 + 3 * SegX2 + 2 * I;
        RO := OtU16(FCmap, P);
        if RO = 0 then
          Result := (Integer(Code) + Delta) and $FFFF
        else
        begin
          G := OtU16(FCmap, P + RO + 2 * (Integer(Code) - StartC));
          if G <> 0 then Result := (Integer(G) + Delta) and $FFFF;
        end;
      end;
    6:
      begin
        First := OtU16(FCmap, Sub + 6);
        Cnt := OtU16(FCmap, Sub + 8);
        if (Integer(Code) >= First) and (Integer(Code) < First + Cnt) then
          Result := OtU16(FCmap, Sub + 10 + 2 * (Integer(Code) - First));
      end;
    12:
      begin
        NG := Integer(OtU32(FCmap, Sub + 12));
        Lo := 0;
        Hi := NG - 1;
        while Lo <= Hi do
        begin
          Mid := (Lo + Hi) div 2;
          S := OtU32(FCmap, Sub + 16 + 12 * Mid);
          E := OtU32(FCmap, Sub + 20 + 12 * Mid);
          if Code < S then Hi := Mid - 1
          else if Code > E then Lo := Mid + 1
          else
          begin
            Result := Integer(OtU32(FCmap, Sub + 24 + 12 * Mid) + (Code - S));
            Exit;
          end;
        end;
      end;
  end;
  if (Result < 0) or ((FNumGlyphs > 0) and (Result >= FNumGlyphs)) then Result := 0;
end;

function TPdfSfnt.IsCff: Boolean;
begin
  Result := FCff <> nil;
end;

function TPdfSfnt.HasCmap(Pid, Eid: Integer): Boolean;
begin
  Result := FindSub(Pid, Eid) >= 0;
end;

function TPdfSfnt.CmapGlyph(Pid, Eid: Integer; Code: Cardinal): Integer;
begin
  Result := SubLookup(FindSub(Pid, Eid), Code);
end;

function TPdfSfnt.UnicodeGlyph(U: Cardinal): Integer;
begin
  Result := 0;
  if U > $FFFF then Result := SubLookup(FindSub(3, 10), U);
  if Result = 0 then Result := SubLookup(FindSub(3, 1), U);
  if Result = 0 then Result := SubLookup(FindSub(0, -1), U);
  if (Result = 0) and (U <= $FFFF) then Result := SubLookup(FindSub(3, 10), U);
end;

(* the 258 glyphs of the Macintosh standard order (post table format 1 / 2) *)
const
  MacStd: string = '.notdef .null nonmarkingreturn space exclam quotedbl numbersign dollar percent ' +
    'ampersand quotesingle parenleft parenright asterisk plus comma hyphen period slash zero one two ' +
    'three four five six seven eight nine colon semicolon less equal greater question at A B C D E F G ' +
    'H I J K L M N O P Q R S T U V W X Y Z bracketleft backslash bracketright asciicircum underscore ' +
    'grave a b c d e f g h i j k l m n o p q r s t u v w x y z braceleft bar braceright asciitilde ' +
    'Adieresis Aring Ccedilla Eacute Ntilde Odieresis Udieresis aacute agrave acircumflex adieresis ' +
    'atilde aring ccedilla eacute egrave ecircumflex edieresis iacute igrave icircumflex idieresis ' +
    'ntilde oacute ograve ocircumflex odieresis otilde uacute ugrave ucircumflex udieresis dagger ' +
    'degree cent sterling section bullet paragraph germandbls registered copyright trademark acute ' +
    'dieresis notequal AE Oslash infinity plusminus lessequal greaterequal yen mu partialdiff ' +
    'summation product pi integral ordfeminine ordmasculine Omega ae oslash questiondown exclamdown ' +
    'logicalnot radical florin approxequal Delta guillemotleft guillemotright ellipsis nonbreakingspace ' +
    'Agrave Atilde Otilde OE oe endash emdash quotedblleft quotedblright quoteleft quoteright divide ' +
    'lozenge ydieresis Ydieresis fraction currency guilsinglleft guilsinglright fi fl daggerdbl ' +
    'periodcentered quotesinglbase quotedblbase perthousand Acircumflex Ecircumflex Aacute Edieresis ' +
    'Egrave Iacute Icircumflex Idieresis Igrave Oacute Ocircumflex apple Ograve Uacute Ucircumflex ' +
    'Ugrave dotlessi circumflex tilde macron breve dotaccent ring cedilla hungarumlaut ogonek caron ' +
    'Lslash lslash Scaron scaron Zcaron zcaron brokenbar Eth eth Yacute yacute Thorn thorn minus ' +
    'multiply onesuperior twosuperior threesuperior onehalf onequarter threequarters franc Gbreve ' +
    'gbreve Idotaccent Scedilla scedilla Cacute cacute Ccaron ccaron dcroat';

procedure TPdfSfnt.LoadPost;
var
  N, I, Idx, P, L, K, MaxIdx: Integer;
  Extra: TStringList;
  S: string;
var
  Std: TStringList;
begin
  FPostDone := True;
  if Length(FPost) < 34 then Exit;
  if OtU32(FPost, 0) <> $00020000 then Exit;
  N := OtU16(FPost, 32);
  if (N <= 0) or (34 + 2 * N > Length(FPost)) then Exit;
  Std := TStringList.Create;
  Extra := TStringList.Create;
  FPostNames := TStringList.Create;
  try
    Std.Delimiter := ' ';
    Std.StrictDelimiter := True;
    Std.DelimitedText := MacStd;
    (* the Pascal strings after the index *)
    MaxIdx := 0;
    for I := 0 to N - 1 do MaxIdx := Max(MaxIdx, OtU16(FPost, 34 + 2 * I));
    P := 34 + 2 * N;
    while (P < Length(FPost)) and (Extra.Count <= MaxIdx - 258) do
    begin
      L := FPost[P];
      Inc(P);
      SetLength(S, Min(L, Length(FPost) - P));
      for K := 1 to Length(S) do S[K] := Chr(FPost[P + K - 1]);
      Extra.Add(S);
      P := P + L;
    end;
    for I := 0 to N - 1 do
    begin
      Idx := OtU16(FPost, 34 + 2 * I);
      if Idx < 258 then
      begin
        if Idx < Std.Count then S := Std[Idx] else S := '';
      end
      else if Idx - 258 < Extra.Count then S := Extra[Idx - 258]
      else S := '';
      if S <> '' then FPostNames.AddObject(S, TObject(NativeInt(I)));
    end;
    FPostNames.CaseSensitive := True;
    FPostNames.Sorted := True;
  finally
    Std.Free;
    Extra.Free;
  end;
end;

function TPdfSfnt.GlyphOfPostName(const N: string): Integer;
var
  I: Integer;
begin
  Result := 0;
  if not FPostDone then LoadPost;
  if (FPostNames <> nil) and FPostNames.Find(N, I) then Result := Integer(NativeInt(FPostNames.Objects[I]));
end;

function TPdfSfnt.Advance(G: Integer): Integer;
begin
  Result := 0;
  if FNumHM <= 0 then
  begin
    if (FCff <> nil) then ;
    Exit;
  end;
  if G >= FNumHM then G := FNumHM - 1;
  if G < 0 then Exit;
  Result := OtU16(FHmtx, 4 * G);
end;

function TPdfSfnt.GlyphPath(G: Integer; PixelsPerEm: Double; Path: TCurvePath): Boolean;
var
  GP: TGlyphPath;
  S, CX, CY: Double;
  I: Integer;
  Open: Boolean;
  W: Double;
begin
  Result := False;
  if FCff <> nil then
  begin
    Result := FCff.GlyphPath(G, Path, W);
    Exit;
  end;
  if FGlyf = nil then Exit;
  (* the outline is flattened at about a quarter of a device pixel *)
  if PixelsPerEm < 4 then PixelsPerEm := 4;
  if PixelsPerEm > 4000 then PixelsPerEm := 4000;
  S := PixelsPerEm / FUpem;
  GP := TGlyphPath.Create;
  try
    GP.KeepFlat := True;
    FGlyf.AddGlyph(G, 0, 0, S, GP);
    Open := False;
    CX := 0;
    CY := 0;
    for I := 0 to GP.Count - 1 do
    begin
      if not Open or (GP.Edges[I].X0 <> CX) or (GP.Edges[I].Y0 <> CY) then
      begin
        if Open then Path.Close;
        Path.MoveTo(GP.Edges[I].X0 / S, -GP.Edges[I].Y0 / S);
        Open := True;
      end;
      Path.LineTo(GP.Edges[I].X1 / S, -GP.Edges[I].Y1 / S);
      CX := GP.Edges[I].X1;
      CY := GP.Edges[I].Y1;
    end;
    if Open then Path.Close;
    Result := GP.Count > 0;
  finally
    GP.Free;
  end;
end;

(* ====================================================================== *)
(* TPdfFont                                                               *)
(* ====================================================================== *)

function LoadCidUnicode(const Name: string): TPdfToUnicode;
var
  I: Integer;
  Path: string;
  D: TBytes;
begin
  Result := nil;
  if PdfCMapDirs = nil then Exit;
  for I := 0 to PdfCMapDirs.Count - 1 do
  begin
    Path := FindFileRec(PdfCMapDirs[I], Name, 0);
    if Path <> '' then
    begin
      D := PdfFontFileBytes(Path);
      if Length(D) = 0 then Exit;
      Result := TPdfToUnicode.Create;
      try
        Result.Parse(D);
      except
        on E: EImgFormat do FreeAndNil(Result);
      end;
      Exit;
    end;
  end;
end;

(* pdf15: CID -> text from the bundled UniXX-UTF16-H CMaps *)
function BundledCidUnicode(const Ordering: string): TPdfToUnicode;
var
  A: TPdfBCCardArray;
  I: Integer;
  U: Cardinal;
begin
  Result := nil;
  A := PdfBundledCidToUnicode(Ordering);
  if Length(A) = 0 then Exit;
  Result := TPdfToUnicode.Create;
  for I := 0 to High(A) do
  begin
    U := A[I];
    if U = 0 then Continue;
    if U >= $10000 then
      Result.Add(Cardinal(I), WideChar($D800 + ((U - $10000) shr 10)) + WideChar($DC00 + ((U - $10000) and $3FF)))
    else
      Result.Add(Cardinal(I), WideChar(U));
  end;
  Result.Finish;
end;

(* CID fonts without ToUnicode and without a Unicode CMap: the text of a
   CID from its character collection (Adobe-Japan1-UCS2 ...), loaded when
   first needed *)
function TPdfFont.CidUni: TPdfToUnicode;
begin
  if not FCidUniTried then
  begin
    FCidUniTried := True;
    if (FKind = pfType0) and (FOrdering <> '') then
      FCidUni := LoadCidUnicode('Adobe-' + FOrdering + '-UCS2');
    (* pdf15: else from the bundled CMaps *)
    if (FCidUni = nil) and (FKind = pfType0) then
    begin
      if FOrdering <> '' then FCidUni := BundledCidUnicode(FOrdering)
      else if FCMap <> nil then FCidUni := BundledCidUnicode(FCMap.FOrdering);
    end;
  end;
  Result := FCidUni;
end;

constructor TPdfFont.Create(F: TPdfFile; Dict: TPdfObj);
var
  Sub: string;
begin
  inherited Create;
  FFile := F;
  FDict := Dict;
  FCache := TObjectList.Create(True);
  FMatrix := Affine(0.001, 0, 0, 0.001, 0, 0);
  FSubstScale := 1;
  FDW := 1000;
  FDW2Y := 880;
  FDW2V := -1000;
  Sub := F.DictName(Dict, 'Subtype');
  FBaseFont := F.DictName(Dict, 'BaseFont');
  if Sub = 'Type0' then FKind := pfType0
  else if Sub = 'TrueType' then FKind := pfTrueType
  else if Sub = 'Type3' then FKind := pfType3
  else FKind := pfType1;
  try
    if FKind = pfType0 then LoadType0 else LoadSimple;
  except
    on E: EImgFormat do
    begin
      FLastError := E.Message;
      F.Warn('font ' + FBaseFont + ': ' + E.Message);
    end;
  end;
  (* ToUnicode *)
  try
    if F.DictGet(Dict, 'ToUnicode') <> nil then
      if F.DictGet(Dict, 'ToUnicode').Kind = pkStream then
      begin
        FToUni := TPdfToUnicode.Create;
        FToUni.Parse(F.DecodeStream(F.DictGet(Dict, 'ToUnicode')).Data);
      end
      else if F.DictGet(Dict, 'ToUnicode').Kind = pkName then   (* pdf16 *)
        FUniCodes := Pos('Identity', F.DictName(Dict, 'ToUnicode')) = 1;
  except
    on E: EImgFormat do FreeAndNil(FToUni);
  end;
end;

destructor TPdfFont.Destroy;
begin
  FCache.Free;
  FT1.Free;
  FCffF.Free;
  FSfnt.Free;
  FCMap.Free;
  FToUni.Free;
  FCidUni.Free;
  FGsub.Free;   (* pdf15 *)
  FFallbacks.Free;
  inherited;
end;

function TPdfFont.GetVertical: Boolean;
begin
  Result := (FCMap <> nil) and FCMap.Vertical;
end;

procedure TPdfFont.LoadEncoding(EncObj: TPdfObj);
var
  BaseName: string;
  Diff, O: TPdfObj;
  I, Code: Integer;
  Base: TGlyphNameArray;
  procedure UseBase(const N: string);
  begin
    if N = 'WinAnsiEncoding' then PdfEncodingNames(peWinAnsi, FNames)
    else if N = 'MacRomanEncoding' then PdfEncodingNames(peMacRoman, FNames)
    else if N = 'MacExpertEncoding' then PdfEncodingNames(peMacExpert, FNames)
    else if N = 'StandardEncoding' then PdfEncodingNames(peStandard, FNames)
    else Exit;
    FBaseEncName := N;
    FHaveNames := True;
  end;
begin
  EncObj := FFile.Resolve(EncObj);
  if EncObj = nil then Exit;
  FPdfEncoding := True;
  if EncObj.Kind = pkName then
  begin
    UseBase(EncObj.Str);
    Exit;
  end;
  if EncObj.Kind <> pkDict then Exit;
  BaseName := FFile.DictName(EncObj, 'BaseEncoding');
  if BaseName <> '' then UseBase(BaseName);
  Diff := FFile.DictGet(EncObj, 'Differences');
  if (Diff <> nil) and (Diff.Kind = pkArray) then
  begin
    FHasDifferences := True;
    if not FHaveNames then
    begin
      (* the base is the font's own encoding, filled in later; keep the
         differences over empty names *)
      for I := 0 to 255 do Base[I] := '';
      for I := 0 to 255 do FNames[I] := Base[I];
    end;
    Code := 0;
    for I := 0 to Diff.Count - 1 do
    begin
      O := FFile.Resolve(Diff.Item(I));
      if O = nil then Continue;
      if O.Kind = pkNumber then Code := O.AsInt
      else if O.Kind = pkName then
      begin
        if (Code >= 0) and (Code <= 255) then FNames[Code] := '/' + O.Str;
        Inc(Code);
      end;
    end;
    FHaveNames := True;
  end;
end;

function DescFlags(F: TPdfFile; Desc: TPdfObj): Integer;
begin
  Result := F.DictInt(Desc, 'Flags', 0);
end;

procedure TPdfFont.LoadSimple;
var
  Desc, W, Mat: TPdfObj;
  I, N: Integer;
  BuiltIn: TGlyphNameArray;
  HaveBuiltIn: Boolean;
  Std: string;
begin
  FFirstChar := FFile.DictInt(FDict, 'FirstChar', 0);
  W := FFile.DictGet(FDict, 'Widths');
  Desc := FFile.DictGet(FDict, 'FontDescriptor');
  FFlags := DescFlags(FFile, Desc);
  FMissingWidth := FFile.DictNum(Desc, 'MissingWidth', 0);
  if (W <> nil) and (W.Kind = pkArray) then
  begin
    N := W.Count;
    SetLength(FWidths, N);
    for I := 0 to N - 1 do FWidths[I] := FFile.Resolve(W.Item(I)).AsNum;
    FHaveWidths := N > 0;
  end;
  for I := 0 to 255 do FNames[I] := '';
  LoadEncoding(FFile.DictGet(FDict, 'Encoding'));
  if FKind = pfType3 then
  begin
    FSource := gsType3;
    Mat := FFile.DictGet(FDict, 'FontMatrix');
    if (Mat <> nil) and (Mat.Kind = pkArray) and (Mat.Count >= 6) then
      FMatrix := Affine(FFile.Resolve(Mat.Item(0)).AsNum, FFile.Resolve(Mat.Item(1)).AsNum,
        FFile.Resolve(Mat.Item(2)).AsNum, FFile.Resolve(Mat.Item(3)).AsNum,
        FFile.Resolve(Mat.Item(4)).AsNum, FFile.Resolve(Mat.Item(5)).AsNum);
    FCharProcs := FFile.DictGet(FDict, 'CharProcs');
    FResources := FFile.DictGet(FDict, 'Resources');
    (* names without a slash marker *)
    for I := 0 to 255 do
      if (FNames[I] <> '') and (FNames[I][1] = '/') then FNames[I] := Copy(FNames[I], 2, MaxInt);
    Exit;
  end;
  LoadProgram(Desc, False);
  (* the font's built-in encoding fills what the PDF did not give *)
  HaveBuiltIn := False;
  for I := 0 to 255 do BuiltIn[I] := '';
  if (FSource = gsType1) and FT1.HasEncoding then
  begin
    for I := 0 to 255 do BuiltIn[I] := FT1.EncodingName(I);
    HaveBuiltIn := True;
  end
  else if (FSource = gsCff) and FCffF.HasEncoding then
  begin
    for I := 0 to 255 do
      if FCffF.GlyphOfCode(I) > 0 then BuiltIn[I] := FCffF.GlyphName(FCffF.GlyphOfCode(I));
    HaveBuiltIn := True;
  end;
  Std := PdfStripSubset(FBaseFont);
  if not HaveBuiltIn and (FSource <> gsSfnt) then
  begin
    (* the standard 14 and other non-embedded fonts *)
    if (Pos('Symbol', Std) = 1) then
    begin
      PdfEncodingNames(peSymbol, BuiltIn);
      HaveBuiltIn := True;
    end
    else if Pos('ZapfDingbats', Std) = 1 then
    begin
      PdfEncodingNames(peZapf, BuiltIn);
      HaveBuiltIn := True;
    end
    else
    begin
      PdfEncodingNames(peStandard, BuiltIn);
      HaveBuiltIn := True;
    end;
  end;
  if not FPdfEncoding then
  begin
    if HaveBuiltIn then
    begin
      FNames := BuiltIn;
      FHaveNames := True;
    end;
  end
  else if FHasDifferences and (FBaseEncName = '') then
  begin
    (* /Differences over the built-in encoding *)
    for I := 0 to 255 do
      if (FNames[I] = '') and HaveBuiltIn then FNames[I] := BuiltIn[I];
  end;
  for I := 0 to 255 do
    if (FNames[I] <> '') and (FNames[I][1] = '/') then FNames[I] := Copy(FNames[I], 2, MaxInt);
end;

procedure TPdfFont.LoadType0;
var
  Enc, Desc, DescArr, CidDict, W, O, O2, Map: TPdfObj;
  I, J, First, Last, K: Integer;
  V: Double;
  Sd: TPdfStreamData;
begin
  FCMap := TPdfCMap.Create;
  Enc := FFile.DictGet(FDict, 'Encoding');
  if (Enc <> nil) and (Enc.Kind = pkName) then
  begin
    if not FCMap.LoadPredefined(Enc.Str) then
      FFile.Warn('CMap ' + Enc.Str + ' is not available');
  end
  else if (Enc <> nil) and (Enc.Kind = pkStream) then
    FCMap.LoadStream(FFile, Enc)
  else
    FCMap.LoadPredefined('Identity-H');
  DescArr := FFile.DictGet(FDict, 'DescendantFonts');
  CidDict := nil;
  if (DescArr <> nil) and (DescArr.Kind = pkArray) then CidDict := FFile.Resolve(DescArr.Item(0))
  else if (DescArr <> nil) and (DescArr.Kind = pkDict) then CidDict := DescArr;
  if CidDict = nil then Exit;
  if FFile.DictName(CidDict, 'Subtype') = 'CIDFontType2' then FCidKind := 2 else FCidKind := 0;
  O := FFile.DictGet(CidDict, 'CIDSystemInfo');
  if O <> nil then
  begin
    O2 := FFile.DictGet(O, 'Ordering');
    if (O2 <> nil) and (O2.Kind = pkString) then FOrdering := PdfBytesToStr(O2.Bytes);
  end;
  (* pdf15: else the collection of a bundled CMap *)
  if ((FOrdering = '') or (FOrdering = 'Identity')) and (FCMap.FOrdering <> '') then FOrdering := FCMap.FOrdering;
  if FBaseFont = '' then FBaseFont := FFile.DictName(CidDict, 'BaseFont');
  FDW := FFile.DictNum(CidDict, 'DW', 1000);
  O := FFile.DictGet(CidDict, 'DW2');
  if (O <> nil) and (O.Kind = pkArray) and (O.Count >= 2) then
  begin
    FDW2Y := FFile.Resolve(O.Item(0)).AsNum;
    FDW2V := FFile.Resolve(O.Item(1)).AsNum;
  end;
  W := FFile.DictGet(CidDict, 'W');
  if (W <> nil) and (W.Kind = pkArray) then
  begin
    I := 0;
    while I < W.Count do
    begin
      O := FFile.Resolve(W.Item(I));
      O2 := FFile.Resolve(W.Item(I + 1));
      if (O = nil) or (O2 = nil) then Break;
      First := O.AsInt;
      if O2.Kind = pkArray then
      begin
        for J := 0 to O2.Count - 1 do
        begin
          if FNCidW >= Length(FCidW) div 2 then
          begin
            SetLength(FCidW, FNCidW * 4 + 64);
            SetLength(FCidWVal, FNCidW * 2 + 32);
          end;
          FCidW[2 * FNCidW] := First + J;
          FCidW[2 * FNCidW + 1] := First + J;
          FCidWVal[FNCidW] := FFile.Resolve(O2.Item(J)).AsNum;
          Inc(FNCidW);
        end;
        Inc(I, 2);
      end
      else
      begin
        Last := O2.AsInt;
        V := FFile.Resolve(W.Item(I + 2)).AsNum;
        if FNCidW >= Length(FCidW) div 2 then
        begin
          SetLength(FCidW, FNCidW * 4 + 64);
          SetLength(FCidWVal, FNCidW * 2 + 32);
        end;
        FCidW[2 * FNCidW] := First;
        FCidW[2 * FNCidW + 1] := Last;
        FCidWVal[FNCidW] := V;
        Inc(FNCidW);
        Inc(I, 3);
      end;
    end;
  end;
  (* pdf15: /W2, the vertical metrics per CID: c [w1y vx vy ...] or
     cfirst clast w1y vx vy *)
  W := FFile.DictGet(CidDict, 'W2');
  if (W <> nil) and (W.Kind = pkArray) then
  begin
    I := 0;
    while I + 1 < W.Count do
    begin
      O := FFile.Resolve(W.Item(I));
      O2 := FFile.Resolve(W.Item(I + 1));
      if (O = nil) or (O2 = nil) then Break;
      First := O.AsInt;
      if O2.Kind = pkArray then
      begin
        J := 0;
        while J + 2 < O2.Count do
        begin
          AddW2(First + J div 3, First + J div 3, FFile.Resolve(O2.Item(J)).AsNum,
            FFile.Resolve(O2.Item(J + 1)).AsNum, FFile.Resolve(O2.Item(J + 2)).AsNum);
          Inc(J, 3);
        end;
        Inc(I, 2);
      end
      else
      begin
        if I + 4 >= W.Count then Break;
        AddW2(First, O2.AsInt, FFile.Resolve(W.Item(I + 2)).AsNum, FFile.Resolve(W.Item(I + 3)).AsNum,
          FFile.Resolve(W.Item(I + 4)).AsNum);
        Inc(I, 5);
      end;
    end;
  end;
  FCidToGidIdentity := True;
  Map := FFile.DictGet(CidDict, 'CIDToGIDMap');
  if (Map <> nil) and (Map.Kind = pkStream) then
  begin
    try
      Sd := FFile.DecodeStream(Map);
      SetLength(FCidToGid, Length(Sd.Data) div 2);
      for K := 0 to High(FCidToGid) do FCidToGid[K] := (Sd.Data[2 * K] shl 8) or Sd.Data[2 * K + 1];
      FCidToGidIdentity := False;
    except
      on E: EImgFormat do FCidToGidIdentity := True;
    end;
  end;
  Desc := FFile.DictGet(CidDict, 'FontDescriptor');
  FFlags := DescFlags(FFile, Desc);
  LoadProgram(Desc, True);
end;

procedure TPdfFont.LoadProgram(Desc: TPdfObj; IsCidFont: Boolean);
var
  FF: TPdfObj;
  Sd: TPdfStreamData;
  Sub: string;
  M: TAffine;
begin
  FSymbolic := (FFlags and FlagSymbolic) <> 0;
  FF := FFile.DictGet(Desc, 'FontFile');
  if (FF <> nil) and (FF.Kind = pkStream) then
  begin
    Sd := FFile.DecodeStream(FF);
    FT1 := TType1Font.Create;
    if FT1.Load(Sd.Data, FFile.DictInt(FF, 'Length1', 0), FFile.DictInt(FF, 'Length2', 0)) then
    begin
      FSource := gsType1;
      FT1.FontMatrix(FMatrix);
      Exit;
    end;
    (* some files put CFF data under /FontFile *)
    FreeAndNil(FT1);
    FCffF := TCffFont.Create;
    if FCffF.Load(Sd.Data) then
    begin
      FSource := gsCff;
      FCffF.FontMatrix(FMatrix);
      Exit;
    end;
    FreeAndNil(FCffF);
  end;
  FF := FFile.DictGet(Desc, 'FontFile2');
  if (FF <> nil) and (FF.Kind = pkStream) then
  begin
    Sd := FFile.DecodeStream(FF);
    FSfnt := TPdfSfnt.Create;
    if FSfnt.Load(Sd.Data, 0) then
    begin
      FSource := gsSfnt;
      FMatrix := Affine(1 / FSfnt.UnitsPerEm, 0, 0, 1 / FSfnt.UnitsPerEm, 0, 0);
      if FSfnt.IsCff then
      begin
        FSfnt.Cff.FontMatrix(M);
        FMatrix := M;
      end;
      Exit;
    end;
    FreeAndNil(FSfnt);
  end;
  FF := FFile.DictGet(Desc, 'FontFile3');
  if (FF <> nil) and (FF.Kind = pkStream) then
  begin
    Sub := FFile.DictName(FF, 'Subtype');
    Sd := FFile.DecodeStream(FF);
    if Sub = 'OpenType' then
    begin
      FSfnt := TPdfSfnt.Create;
      if FSfnt.Load(Sd.Data, 0) then
      begin
        FSource := gsSfnt;
        if FSfnt.IsCff then
        begin
          FSfnt.Cff.FontMatrix(M);
          FMatrix := M;
        end
        else
          FMatrix := Affine(1 / FSfnt.UnitsPerEm, 0, 0, 1 / FSfnt.UnitsPerEm, 0, 0);
        Exit;
      end;
      FreeAndNil(FSfnt);
    end;
    FCffF := TCffFont.Create;
    if FCffF.Load(Sd.Data) then
    begin
      FSource := gsCff;
      FCffF.FontMatrix(FMatrix);
      Exit;
    end;
    FreeAndNil(FCffF);
    (* a Type 1 font in FontFile3 (rare) *)
    FT1 := TType1Font.Create;
    if FT1.Load(Sd.Data, 0, 0) then
    begin
      FSource := gsType1;
      FT1.FontMatrix(FMatrix);
      Exit;
    end;
    FreeAndNil(FT1);
  end;
  if (FSource = gsNone) and ((FF <> nil) or (FFile.DictGet(Desc, 'FontFile') <> nil) or
    (FFile.DictGet(Desc, 'FontFile2') <> nil)) then
    FFile.Warn('font ' + FBaseFont + ': the embedded program could not be read');
  Substitute(Desc);
end;

(* ---- substitution ---- *)

function NameHas(const Name, Part: string): Boolean;
begin
  Result := Pos(LowerCase(Part), LowerCase(Name)) > 0;
end;

(* False for a font with no outlines (bitmap-only TrueType such as Wine's
   courier.ttf) *)
function SfntHasOutlines(Sf: TPdfSfnt): Boolean;
const
  Probe: array[0..5] of Cardinal = ($41, $61, $30, $3B1, $F041, $F061);
var
  I, G, Seen: Integer;
  P: TCurvePath;
  W: Double;
  Ok: Boolean;
begin
  Seen := 0;
  for I := 0 to High(Probe) do
  begin
    G := Sf.UnicodeGlyph(Probe[I]);
    if G <= 0 then G := Sf.CmapGlyph(3, 0, Probe[I]);
    if G <= 0 then Continue;
    Inc(Seen);
    P := TCurvePath.Create;
    try
      if Sf.IsCff then Ok := Sf.Cff.GlyphPath(G, P, W) else Ok := Sf.GlyphPath(G, 64, P);
      if Ok and (P.NOps > 0) then
      begin
        Result := True;
        Exit;
      end;
    finally
      P.Free;
    end;
  end;
  Result := Seen = 0;
end;

function LoadSfntFamily(const Family: string; Bold, Italic: Boolean): TPdfSfnt;
var
  Path: string;
  Idx: Integer;
  D: TBytes;
begin
  Result := nil;
  D := nil;
  if TxFindFontFile(Family, Bold, Italic, Path, Idx) then D := PdfFontFileBytes(Path)
  else if Assigned(PdfFontDataHook) then
    try
      if not PdfFontDataHook(Family, Bold, Italic, D, Idx) then D := nil;
    except
      on Exception do D := nil;
    end;
  if Length(D) = 0 then Exit;
  Result := TPdfSfnt.Create;
  if not (Result.Load(D, Idx) and SfntHasOutlines(Result)) then FreeAndNil(Result);
end;

procedure TPdfFont.LoadFallbacks;
const
  Names: array[0..13] of string = ('Arial', 'Liberation Sans', 'DejaVu Sans', 'Segoe UI', 'Noto Sans',
    'Tahoma', 'Arial Unicode MS', 'Segoe UI Symbol', 'DejaVu Serif', 'Cambria Math', 'Droid Sans Fallback',
    'Noto Sans CJK JP', 'Microsoft YaHei', 'MS Gothic');
var
  I, Idx: Integer;
  Sf: TPdfSfnt;
  Path: string;
begin
  FFallbacksTried := True;
  FFallbacks := TObjectList.Create(True);
  for I := 0 to High(Names) do
  begin
    Sf := LoadSfntFamily(Names[I], False, False);
    if Sf <> nil then FFallbacks.Add(Sf);
    if FFallbacks.Count >= 8 then Exit;
  end;
  if (FFallbacks.Count = 0) and TxAnyFontFile(False, False, Path, Idx) then
  begin
    Sf := TPdfSfnt.Create;
    if Sf.Load(PdfFontFileBytes(Path), Idx) then FFallbacks.Add(Sf) else Sf.Free;
  end;
end;

function TPdfFont.FallbackPath(Code: Cardinal; N: Integer; PixelsPerEm: Double; Path: TCurvePath): Boolean;
var
  T: UnicodeString;
  U: Cardinal;
  I, G, K: Integer;
  Sf: TPdfSfnt;
  Tmp: TCurvePath;
  W, Sc: Double;
  M: TAffine;
  Ok: Boolean;
begin
  Result := False;
  T := CodeText(Code, N);
  if T = '' then Exit;
  U := Ord(T[1]);
  if (Length(T) >= 2) and (U >= $D800) and (U <= $DBFF) then
    U := ((U - $D800) shl 10) + (Cardinal(Ord(T[2])) - $DC00) + $10000;
  if (U <= 32) or (Abs(FMatrix.A) < 1E-12) then Exit;
  if not FFallbacksTried then LoadFallbacks;
  for I := 0 to FFallbacks.Count - 1 do
  begin
    Sf := TPdfSfnt(FFallbacks[I]);
    G := Sf.UnicodeGlyph(U);
    if G <= 0 then Continue;
    Tmp := TCurvePath.Create;
    try
      if Sf.IsCff then
      begin
        Ok := Sf.Cff.GlyphPath(G, Tmp, W);
        Sf.Cff.FontMatrix(M);
        Sc := M.A;
      end
      else
      begin
        Ok := Sf.GlyphPath(G, PixelsPerEm, Tmp);
        Sc := 1 / Max(1, Sf.UnitsPerEm);
      end;
      if Ok and (Tmp.NOps > 0) then
      begin
        (* into this font's glyph space *)
        Sc := Sc / FMatrix.A;
        K := 0;
        for G := 0 to Tmp.NOps - 1 do
          case Tmp.Ops[G] of
            0: begin Path.MoveTo(Tmp.Coords[K] * Sc, Tmp.Coords[K + 1] * Sc); Inc(K, 2); end;
            1: begin Path.LineTo(Tmp.Coords[K] * Sc, Tmp.Coords[K + 1] * Sc); Inc(K, 2); end;
            2:
              begin
                Path.CubicTo(Tmp.Coords[K] * Sc, Tmp.Coords[K + 1] * Sc, Tmp.Coords[K + 2] * Sc,
                  Tmp.Coords[K + 3] * Sc, Tmp.Coords[K + 4] * Sc, Tmp.Coords[K + 5] * Sc);
                Inc(K, 6);
              end;
            3: Path.Close;
          end;
        Result := True;
        Exit;
      end;
    finally
      Tmp.Free;
    end;
  end;
end;

procedure TPdfFont.Substitute(Desc: TPdfObj);
var
  Base, Fam, Path: string;
  Bold, Italic, Serif, Fixed: Boolean;
  Idx, I, K: Integer;
  Cands: TStringList;
  Data: TBytes;
  P: Integer;
  function TryFam(const F: string): Boolean;
  begin
    Result := TxFindFontFile(F, Bold, Italic, Path, Idx);
  end;
  function UseData(const D: TBytes; Index: Integer; const Name: string): Boolean;
  begin
    Result := False;
    if Length(D) = 0 then Exit;
    FSfnt := TPdfSfnt.Create;
    if FSfnt.Load(D, Index) and SfntHasOutlines(FSfnt) then
    begin
      FSource := gsSfnt;
      FSubstituted := True;
      FSubstName := Name;
      if FSfnt.IsCff then FSfnt.Cff.FontMatrix(FMatrix)
      else FMatrix := Affine(1 / FSfnt.UnitsPerEm, 0, 0, 1 / FSfnt.UnitsPerEm, 0, 0);
      Result := True;
    end
    else
      FreeAndNil(FSfnt);
  end;
begin
  Base := PdfStripSubset(FBaseFont);
  if Base = '' then Base := PdfStripSubset(FFile.DictName(Desc, 'FontName'));
  Bold := NameHas(Base, 'bold') or NameHas(Base, 'black') or NameHas(Base, 'heavy') or
    NameHas(Base, 'semibold') or NameHas(Base, 'demi') or ((FFlags and FlagForceBold) <> 0) or
    (FFile.DictNum(Desc, 'FontWeight', 400) >= 600);
  Italic := NameHas(Base, 'italic') or NameHas(Base, 'oblique') or ((FFlags and FlagItalic) <> 0) or
    (FFile.DictNum(Desc, 'ItalicAngle', 0) <> 0);
  Fixed := ((FFlags and FlagFixed) <> 0) or NameHas(Base, 'courier') or NameHas(Base, 'mono');
  Serif := ((FFlags and FlagSerif) <> 0) or NameHas(Base, 'times') or NameHas(Base, 'roman') or
    NameHas(Base, 'mincho') or NameHas(Base, 'ming') or NameHas(Base, 'song') or NameHas(Base, 'batang') or
    NameHas(Base, 'serif') and not NameHas(Base, 'sans');
  Cands := TStringList.Create;
  try
    (* the font's own name first: its PostScript name (Arial-BoldMT), the
       family before a hyphen or comma, without MT / PS / PSMT *)
    Cands.Add(Base);
    Fam := Base;
    P := Pos('-', Fam);
    if P = 0 then P := Pos(',', Fam);
    if P > 0 then Fam := Copy(Fam, 1, P - 1);
    for K := 1 to 2 do
      if (Length(Fam) > 2) and ((Copy(Fam, Length(Fam) - 1, 2) = 'MT') or (Copy(Fam, Length(Fam) - 1, 2) = 'PS')) then
        Fam := Copy(Fam, 1, Length(Fam) - 2);
    Cands.Add(Fam);
    (* CamelCase -> spaced (TimesNewRoman -> Times New Roman) *)
    Path := '';
    for I := 1 to Length(Fam) do
    begin
      if (I > 1) and (Fam[I] >= 'A') and (Fam[I] <= 'Z') and (Fam[I - 1] >= 'a') and (Fam[I - 1] <= 'z') then
        Path := Path + ' ';
      Path := Path + Fam[I];
    end;
    Cands.Add(Path);
    (* the PostScript base fonts: their URW clones (as Poppler and
       Ghostscript draw them), where installed *)
    if Fam = 'Helvetica' then Cands.Add('Nimbus Sans')
    else if Fam = 'Times' then Cands.Add('Nimbus Roman')
    else if Fam = 'Courier' then Cands.Add('Nimbus Mono PS');
    if NameHas(Base, 'symbol') then
    begin
      (* the Symbol font's names map to Unicode (alpha -> U+03B1): fonts
         with Unicode Greek and math, not a font named Symbol, whose
         clones differ (Wine's has placeholder boxes) *)
      for I := Cands.Count - 1 downto 0 do
        if NameHas(Cands[I], 'symbol') then Cands.Delete(I);
      Cands.Add('Standard Symbols PS');
      Cands.Add('OpenSymbol');
    end
    else if NameHas(Base, 'dingbat') then
    begin
      Cands.Add('D050000L');
      Cands.Add('Dingbats');
      Cands.Add('Segoe UI Symbol');
      Cands.Add('DejaVu Sans');
    end
    else if NameHas(Base, 'narrow') then
    begin
      Cands.Add('Liberation Sans Narrow');
      Cands.Add('Arial Narrow');
      Cands.Add('Nimbus Sans Narrow');
    end;
    if Pos('-', Base) > 0 then Cands.Add(StringReplace(Base, '-', ' ', [rfReplaceAll]));
    (* CID fonts: a font of the character collection's script *)
    if FOrdering = 'Japan1' then
    begin
      if Serif then begin Cands.Add('IPAMincho'); Cands.Add('MS Mincho'); Cands.Add('Noto Serif CJK JP'); end;
      Cands.Add('IPAGothic'); Cands.Add('MS Gothic'); Cands.Add('Noto Sans CJK JP'); Cands.Add('Yu Gothic');
      Cands.Add('Meiryo'); Cands.Add('Hiragino Sans'); Cands.Add('IPAexGothic'); Cands.Add('Droid Sans Fallback');
    end
    else if FOrdering = 'GB1' then
    begin
      if Serif then begin Cands.Add('SimSun'); Cands.Add('Noto Serif CJK SC'); Cands.Add('AR PL UMing CN'); end;
      Cands.Add('Microsoft YaHei'); Cands.Add('SimHei'); Cands.Add('Noto Sans CJK SC'); Cands.Add('SimSun');
      Cands.Add('WenQuanYi Zen Hei'); Cands.Add('PingFang SC'); Cands.Add('Droid Sans Fallback');
    end
    else if FOrdering = 'CNS1' then
    begin
      if Serif then begin Cands.Add('MingLiU'); Cands.Add('PMingLiU'); Cands.Add('Noto Serif CJK TC'); end;
      Cands.Add('Microsoft JhengHei'); Cands.Add('Noto Sans CJK TC'); Cands.Add('MingLiU');
      Cands.Add('AR PL UMing TW'); Cands.Add('WenQuanYi Zen Hei'); Cands.Add('PingFang TC'); Cands.Add('Droid Sans Fallback');
    end
    else if FOrdering = 'Korea1' then
    begin
      if Serif then begin Cands.Add('Batang'); Cands.Add('Noto Serif CJK KR'); Cands.Add('UnBatang'); end;
      Cands.Add('Malgun Gothic'); Cands.Add('Gulim'); Cands.Add('Noto Sans CJK KR'); Cands.Add('UnDotum');
      Cands.Add('Baekmuk Gulim'); Cands.Add('Apple SD Gothic Neo'); Cands.Add('Droid Sans Fallback');
    end;
    if NameHas(Base, 'calibri') then Cands.Add('Carlito');
    if NameHas(Base, 'cambria') then Cands.Add('Caladea');
    if Fixed then
    begin
      Cands.Add('Liberation Mono');
      Cands.Add('Courier New');
      Cands.Add('Nimbus Mono PS');
      Cands.Add('DejaVu Sans Mono');
      Cands.Add('Consolas');
      Cands.Add('Lucida Console');
      Cands.Add('Courier');
    end
    else if Serif then
    begin
      Cands.Add('Liberation Serif');
      Cands.Add('Times New Roman');
      Cands.Add('Nimbus Roman');
      Cands.Add('DejaVu Serif');
      Cands.Add('Georgia');
      Cands.Add('Cambria');
    end;
    (* the sans fallbacks, the last ones on every Windows (Wine has
       Tahoma) *)
    Cands.Add('Liberation Sans');
    Cands.Add('Arial');
    Cands.Add('Nimbus Sans');
    Cands.Add('DejaVu Sans');
    Cands.Add('Helvetica');
    Cands.Add('Segoe UI');
    Cands.Add('Tahoma');
    Cands.Add('Verdana');
    Cands.Add('Microsoft Sans Serif');
    Cands.Add('Noto Sans');
    Cands.Add('Roboto');
    Cands.Add('Droid Sans Fallback');
    Cands.Add('Arial Unicode MS');
    (* font files first, then the system's fonts by family *)
    for I := 0 to Cands.Count - 1 do
    begin
      if Cands[I] = '' then Continue;
      if TryFam(Cands[I]) then
        if UseData(PdfFontFileBytes(Path), Idx, Cands[I]) then Exit;
    end;
    if Assigned(PdfFontDataHook) then
      for I := 0 to Cands.Count - 1 do
      begin
        if (Cands[I] = '') or (Cands.IndexOf(Cands[I]) < I) then Continue;
        try
          if PdfFontDataHook(Cands[I], Bold, Italic, Data, Idx) and UseData(Data, Idx, Cands[I]) then Exit;
        except
          on Exception do ;
        end;
      end;
    (* any installed text font *)
    if TxAnyFontFile(Bold, Italic, Path, Idx) then
      if UseData(PdfFontFileBytes(Path), Idx, '') then
      begin
        FFile.Warn('font ' + FBaseFont + ': drawn with ' + ExtractFileName(Path) + ' (no similar font installed)');
        Exit;
      end;
  finally
    Cands.Free;
  end;
  FFile.Warn('font ' + FBaseFont + ': no font installed to draw it with; its text is shown as boxes');
end;

(* ---- codes ---- *)

procedure TPdfFont.NextCode(const S: TBytes; var P: Integer; out Code: Cardinal; out N: Integer);
begin
  if FCMap <> nil then
    FCMap.NextCode(S, P, Code, N)
  else
  begin
    Code := S[P];
    N := 1;
    Inc(P);
  end;
end;

function TPdfFont.CodeWidth(Code: Cardinal; N: Integer): Double;
var
  I, CID, G: Integer;
  W: Double;
  Tmp: TCurvePath;
  Ok: Boolean;
begin
  if FKind = pfType0 then
  begin
    CID := FCMap.CodeToCID(Code, N);
    Result := FDW;
    for I := 0 to FNCidW - 1 do
      if (CID >= FCidW[2 * I]) and (CID <= FCidW[2 * I + 1]) then
      begin
        Result := FCidWVal[I];
        Break;
      end;
    Result := Result / 1000;
    Exit;
  end;
  if FHaveWidths and (Integer(Code) >= FFirstChar) and (Integer(Code) - FFirstChar < Length(FWidths)) then
    W := FWidths[Integer(Code) - FFirstChar]
  else if FHaveWidths or (FKind = pfType3) then
    W := FMissingWidth
  else
  begin
    (* no /Widths (the standard 14): the program's own advance *)
    W := FMissingWidth;
    G := GlyphOfCode(Code, N);
    if G >= 0 then
    begin
      Ok := False;
      if (FSource = gsSfnt) and not FSfnt.IsCff and (FSfnt.Advance(G) > 0) then
      begin
        W := FSfnt.Advance(G) * 1000 / FSfnt.UnitsPerEm;
        Ok := True;
      end;
      if not Ok and (FSource in [gsType1, gsCff, gsSfnt]) then
      begin
        Tmp := TCurvePath.Create;
        try
          if (FSource = gsType1) and FT1.GlyphPath(G, Tmp, W) then W := W * FMatrix.A * 1000
          else if (FSource = gsCff) and FCffF.GlyphPath(G, Tmp, W) then W := W * FMatrix.A * 1000
          else if (FSource = gsSfnt) and FSfnt.IsCff and FSfnt.Cff.GlyphPath(G, Tmp, W) then
            W := W * FMatrix.A * 1000;
        finally
          Tmp.Free;
        end;
      end;
    end;
  end;
  if FKind = pfType3 then
    Result := W * FMatrix.A   (* glyph space units through the font matrix *)
  else
    Result := W / 1000;
end;

function TPdfFont.VerticalGlyph(G: Integer): Integer;
const
  Scripts: array[0..4] of string = ('hani', 'kana', 'hang', '', 'latn');
  Feats: array[0..1] of string = ('vrt2', 'vert');
var
  Gs, Cl, Mk, Lc: TOtIntArray;
  I, F, S: Integer;
begin
  Result := G;
  if FSfnt = nil then Exit;
  if not FGsubTried then
  begin
    FGsubTried := True;
    FGsub := TOtGsub.Create;
    if not FGsub.Load(FSfnt.Table('GSUB'), FSfnt.Table('GDEF')) then FreeAndNil(FGsub);
    if FGsub <> nil then
    begin
      SetLength(FVertGids, Max(1, FSfnt.NumGlyphs));
      for I := 0 to High(FVertGids) do FVertGids[I] := -1;
    end;
  end;
  if (FGsub = nil) or (G < 0) or (G > High(FVertGids)) then Exit;
  if FVertGids[G] >= 0 then
  begin
    Result := FVertGids[G];
    Exit;
  end;
  FVertGids[G] := G;
  SetLength(Gs, 1);
  SetLength(Cl, 1);
  SetLength(Mk, 1);
  for F := 0 to 1 do
    for S := 0 to High(Scripts) do
      if Length(FGsub.LookupsFor(Scripts[S], '', Feats[F])) > 0 then
      begin
        Gs[0] := G;
        Cl[0] := 0;
        Mk[0] := 0;
        if FGsub.Apply(Scripts[S], '', Feats[F], Gs, Cl, Mk, Lc) and (Length(Gs) = 1) and (Gs[0] > 0) then
          FVertGids[G] := Gs[0];
        Result := FVertGids[G];
        Exit;
      end;
end;

procedure TPdfFont.AddW2(First, Last: Integer; W1Y, VX, VY: Double);
begin
  if FNCidW2 >= Length(FCidW2) div 2 then
  begin
    SetLength(FCidW2, FNCidW2 * 4 + 64);
    SetLength(FCidW2Val, FNCidW2 * 6 + 96);
  end;
  FCidW2[2 * FNCidW2] := First;
  FCidW2[2 * FNCidW2 + 1] := Last;
  FCidW2Val[3 * FNCidW2] := W1Y;
  FCidW2Val[3 * FNCidW2 + 1] := VX;
  FCidW2Val[3 * FNCidW2 + 2] := VY;
  Inc(FNCidW2);
end;

(* 9.7.4.3: the vertical displacement w1y and the position vector (vx,
   vy) of a CID, from /W2 (pdf15) or /DW2 with vx half the width *)
procedure TPdfFont.CodeVertical(Code: Cardinal; N: Integer; out W1Y, VX, VY: Double);
var
  I, CID: Integer;
begin
  if (FKind = pfType0) and (FNCidW2 > 0) then
  begin
    CID := FCMap.CodeToCID(Code, N);
    for I := FNCidW2 - 1 downto 0 do
      if (CID >= FCidW2[2 * I]) and (CID <= FCidW2[2 * I + 1]) then
      begin
        W1Y := FCidW2Val[3 * I] / 1000;
        VX := FCidW2Val[3 * I + 1] / 1000;
        VY := FCidW2Val[3 * I + 2] / 1000;
        Exit;
      end;
  end;
  W1Y := FDW2V / 1000;
  VX := CodeWidth(Code, N) / 2;
  VY := FDW2Y / 1000;
end;

(* pdf16: glyph id -> Unicode of the TrueType core fonts (Arial, Times New
   Roman, Courier New share the order) for Identity CIDFontType2 fonts that
   are not embedded. Adapted from pdf.js (src/core/standard_fonts.js,
   getGlyphMapForStandardFonts), Copyright 2015 Mozilla Foundation,
   Apache License 2.0. *)
const
  StdGidCount = 496;
  StdGidIds: array[0..StdGidCount - 1] of Word = (
    2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27,
    28, 29, 30, 31, 32, 33, 34, 35, 36, 37, 38, 39, 40, 41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51,
    52, 53, 54, 55, 56, 57, 58, 59, 60, 61, 62, 63, 64, 65, 66, 67, 68, 69, 70, 71, 72, 73, 74, 75,
    76, 77, 78, 79, 80, 81, 82, 83, 84, 85, 86, 87, 88, 89, 90, 91, 92, 93, 94, 95, 96, 97, 98, 99,
    100, 101, 102, 103, 104, 105, 106, 107, 108, 109, 110, 111, 112, 113, 114, 115, 116, 117, 118,
    119, 120, 121, 122, 123, 124, 125, 126, 127, 128, 129, 130, 131, 132, 133, 134, 135, 136, 137,
    138, 139, 140, 141, 142, 143, 144, 145, 146, 147, 148, 149, 150, 151, 152, 153, 154, 156, 157,
    158, 159, 160, 161, 162, 163, 164, 165, 166, 167, 168, 169, 170, 171, 179, 180, 181, 182, 200,
    203, 207, 210, 223, 224, 225, 226, 227, 228, 229, 233, 234, 252, 253, 254, 258, 260, 261, 265,
    266, 267, 268, 269, 275, 276, 278, 283, 284, 285, 286, 292, 295, 296, 298, 305, 306, 307, 308,
    309, 310, 311, 312, 313, 337, 493, 494, 570, 571, 572, 573, 574, 575, 576, 577, 578, 579, 580,
    581, 582, 583, 584, 585, 586, 587, 588, 589, 590, 591, 592, 593, 594, 595, 596, 597, 598, 599,
    600, 601, 602, 603, 604, 605, 606, 607, 608, 609, 610, 611, 612, 613, 614, 615, 616, 617, 618,
    619, 620, 621, 622, 623, 624, 625, 626, 627, 628, 629, 630, 631, 632, 633, 672, 673, 674, 675,
    676, 677, 678, 679, 680, 681, 682, 683, 684, 685, 686, 687, 688, 689, 690, 691, 692, 693, 694,
    695, 696, 697, 698, 705, 706, 710, 711, 759, 761, 763, 775, 777, 778, 779, 780, 782, 783, 786,
    788, 790, 791, 792, 795, 797, 798, 799, 800, 801, 802, 803, 804, 805, 2424, 2425, 2426, 2427,
    2428, 2429, 2430, 2433, 2678, 2679, 2830, 2838, 2840, 2842, 2843, 2844, 2846, 2856, 2857, 2858,
    2862, 2863, 2864, 2865, 2866, 2906, 2908, 2909, 2910, 2912, 2913, 2914, 2916, 2917, 2918, 2920,
    2921, 2922, 2924, 2925, 2926, 2928, 2929, 2930, 2932, 2933, 2934, 2936, 2937, 2938, 2940, 2941,
    2942, 2944, 2946, 2948, 2950, 2951, 2952, 2954, 2955, 2956, 2958, 2959, 2960, 2962, 2963, 2964,
    2966, 2967, 2968, 2970, 2971, 2972, 2974, 2975, 2976, 2978, 2979, 2980, 2982, 2983, 2984, 2986,
    2987, 2988, 2990, 2991, 2995, 2999, 3002, 3003, 3004, 3006, 3007, 3008, 3011, 3014, 3015, 3017,
    3018, 3019, 3075, 3076, 3079, 3080, 3083, 3084, 3087, 3088, 3091, 3092, 3095, 3096, 3099, 3100,
    3103, 3104, 3107, 3108, 3116, 3119, 3120, 3123, 3124, 3127, 3128, 3131, 3132, 3135, 3136, 3139,
    3140, 3143, 3144, 3147, 3148, 3153, 3154, 3157, 3158, 3161, 3162, 3165, 3166, 3169, 3170, 3173,
    3174, 3181, 3182, 3282, 3316, 3379, 3393, 3416);
  StdGidUni: array[0..StdGidCount - 1] of Word = (
    10, 32, 33, 34, 35, 36, 37, 38, 39, 40, 41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51, 52, 53, 54,
    55, 56, 57, 58, 894, 60, 61, 62, 63, 64, 65, 66, 67, 68, 69, 70, 71, 72, 73, 74, 75, 76, 77,
    78, 79, 80, 81, 82, 83, 84, 85, 86, 87, 88, 89, 90, 91, 92, 93, 94, 95, 96, 97, 98, 99, 100,
    101, 102, 103, 104, 105, 106, 107, 108, 109, 110, 111, 112, 113, 114, 115, 116, 117, 118, 119,
    120, 121, 122, 123, 124, 125, 126, 196, 197, 199, 201, 209, 214, 220, 225, 224, 226, 228, 227,
    229, 231, 233, 232, 234, 235, 237, 236, 238, 239, 241, 243, 242, 244, 246, 245, 250, 249, 251,
    252, 8224, 176, 162, 163, 167, 8226, 182, 223, 174, 169, 8482, 180, 168, 8800, 198, 216, 8734,
    177, 8804, 8805, 165, 181, 8706, 8721, 8719, 8747, 170, 186, 8486, 230, 248, 191, 161, 172,
    8730, 402, 8776, 8710, 171, 187, 8230, 8220, 8221, 8216, 8217, 193, 205, 211, 218, 711, 321,
    322, 352, 353, 381, 382, 221, 253, 263, 268, 269, 258, 260, 261, 280, 281, 282, 283, 313, 323,
    324, 328, 344, 345, 346, 347, 367, 377, 378, 380, 963, 964, 966, 8215, 8252, 8319, 8359, 8592,
    8593, 9552, 1039, 1040, 1040, 1041, 1042, 1043, 1044, 1045, 1046, 1047, 1048, 1049, 1050, 1051,
    1052, 1053, 1054, 1055, 1056, 1057, 1058, 1059, 1060, 1061, 1062, 1063, 1064, 1065, 1066, 1067,
    1068, 1069, 1070, 1071, 1072, 1073, 1074, 1075, 1076, 1077, 1078, 1079, 1080, 1081, 1082, 1083,
    1084, 1085, 1086, 1087, 1088, 1089, 1090, 1091, 1092, 1093, 1094, 1095, 1096, 1097, 1098, 1099,
    1100, 1101, 1102, 1103, 1488, 1489, 1490, 1491, 1492, 1493, 1494, 1495, 1496, 1497, 1498, 1499,
    1500, 1501, 1502, 1503, 1504, 1505, 1506, 1507, 1508, 1509, 1510, 1511, 1512, 1513, 1514, 1524,
    8362, 64288, 64298, 1617, 1776, 1778, 1652, 1764, 1780, 1781, 1782, 771, 64726, 8363, 8532,
    768, 769, 768, 803, 64336, 64337, 64342, 64343, 64344, 64345, 64362, 64363, 64364, 7821, 7822,
    7823, 7824, 7825, 7826, 7827, 7682, 8045, 8046, 1552, 686, 751, 753, 754, 755, 757, 767, 848,
    849, 853, 854, 855, 861, 862, 7460, 7462, 7463, 7464, 7466, 7467, 7468, 7470, 7471, 7472, 7474,
    7475, 7476, 7478, 7479, 7480, 7482, 7483, 7484, 7486, 7487, 7488, 7490, 7491, 7492, 7494, 7495,
    7496, 7498, 7500, 7502, 7504, 7505, 7506, 7508, 7509, 7510, 7512, 7513, 7514, 7516, 7517, 7518,
    7520, 7521, 7522, 7524, 7525, 7526, 7528, 7529, 7530, 1537, 1538, 1539, 1549, 1551, 1552, 1554,
    1555, 1556, 1623, 1624, 1775, 1791, 64290, 64291, 64292, 64294, 64295, 64296, 1900, 8223, 8244,
    7532, 7533, 7534, 7590, 7591, 7594, 7595, 7598, 7599, 7602, 7603, 7606, 7607, 7610, 7611, 7614,
    7615, 7618, 7619, 8337, 8338, 1884, 1885, 1885, 1886, 1886, 1887, 1887, 1888, 1888, 1889, 1889,
    1890, 1890, 1891, 1891, 1892, 1892, 580, 581, 584, 585, 588, 589, 891, 892, 1274, 1275, 1278,
    1279, 7622, 7623, 11799, 578, 42785, 1159, 8377);

(* the Unicode of glyph G of the core fonts' order, 0 when not known *)
function StdGidUnicode(G: Integer): Integer;
var
  Lo, Hi, Mid: Integer;
begin
  Result := 0;
  Lo := 0;
  Hi := StdGidCount - 1;
  while Lo <= Hi do
  begin
    Mid := (Lo + Hi) div 2;
    if StdGidIds[Mid] = G then
    begin
      Result := StdGidUni[Mid];
      Exit;
    end;
    if StdGidIds[Mid] < G then Lo := Mid + 1 else Hi := Mid - 1;
  end;
end;

(* pdf16: a CIDFontType2 with Identity CIDs naming one of the TrueType
   core fonts, whose glyph order StdGidIds gives *)
function TPdfFont.StdOrderFont: Boolean;
var
  N: string;
begin
  N := LowerCase(FBaseFont);
  if (Length(N) > 7) and (N[7] = '+') then Delete(N, 1, 7);
  Result := (FOrdering = 'Identity') or (FOrdering = '');
  Result := Result and ((Pos('arial', N) = 1) or (Pos('timesnewroman', N) = 1) or
    (Pos('times new roman', N) = 1) or (Pos('couriernew', N) = 1) or (Pos('courier new', N) = 1)) and
    (Pos('black', N) = 0) and (Pos('unicode', N) = 0);
end;

function TPdfFont.GlyphOfCode(Code: Cardinal; N: Integer): Integer;
var
  Nm: string;
  U: Cardinal;
  CID, G: Integer;
  S: UnicodeString;
  Names: TGlyphNameArray;
  K: Integer;
begin
  Result := -1;
  if FKind = pfType0 then
  begin
    CID := FCMap.CodeToCID(Code, N);
    case FSource of
      gsSfnt:
        if FSubstituted then
        begin
          (* not embedded: through the text *)
          Result := 0;
          if (FToUni <> nil) and FToUni.Lookup(Code, S) and (Length(S) >= 1) then
          begin
            U := Ord(S[1]);
            if (Length(S) >= 2) and (U >= $D800) and (U <= $DBFF) then
              U := ((U - $D800) shl 10) + (Cardinal(Ord(S[2])) - $DC00) + $10000;
            Result := FSfnt.UnicodeGlyph(U);
          end
          else if Pos('Uni', FCMap.Name) = 1 then
            Result := FSfnt.UnicodeGlyph(Code)
          else if (CidUni <> nil) and FCidUni.Lookup(Cardinal(CID), S) and (Length(S) >= 1) then
          begin
            U := Ord(S[1]);
            if (Length(S) >= 2) and (U >= $D800) and (U <= $DBFF) then
              U := ((U - $D800) shl 10) + (Cardinal(Ord(S[2])) - $DC00) + $10000;
            Result := FSfnt.UnicodeGlyph(U);
          end
          else if FUniCodes then
            (* pdf16: /ToUnicode /Identity-H: the codes are the text *)
            Result := FSfnt.UnicodeGlyph(Code)
          else if (CID > 0) and StdOrderFont then
          begin
            (* pdf16: Identity CIDs of a TrueType core font that is not
               embedded are its glyph ids (the order of pdf.js's table) *)
            U := StdGidUnicode(CID);
            if U > 0 then Result := FSfnt.UnicodeGlyph(U);
          end;
          (* pdf15: vertical writing with an installed font: its vertical
             forms (GSUB vrt2 / vert, as Poppler) *)
          if FCMap.Vertical and (Result > 0) then Result := VerticalGlyph(Result);
        end
        else if FSfnt.IsCff then
        begin
          if FSfnt.Cff.IsCID then Result := FSfnt.Cff.GlyphOfCID(CID) else Result := CID;
        end
        else if FCidToGidIdentity then
          Result := CID
        else if (CID >= 0) and (CID < Length(FCidToGid)) then
          Result := FCidToGid[CID]
        else
          Result := 0;
      gsCff:
        if FCffF.IsCID then Result := FCffF.GlyphOfCID(CID) else Result := CID;
      gsType1:
        Result := CID;
    end;
    Exit;
  end;
  if Code > 255 then Exit;
  Nm := FNames[Code];
  case FSource of
    gsType1:
      begin
        if Nm <> '' then Result := FT1.GlyphIndex(Nm);
        if (Result < 0) and FT1.HasEncoding then Result := FT1.GlyphIndex(FT1.EncodingName(Code));
      end;
    gsCff:
      begin
        if Nm <> '' then Result := FCffF.GlyphOfName(Nm);
        if Result < 0 then
        begin
          Result := FCffF.GlyphOfCode(Code);
          if Result = 0 then Result := -1;
        end;
        if (Result < 0) and (Nm <> '') and (Nm[1] = 'g') then
          Result := StrToIntDef(Copy(Nm, 2, MaxInt), -1);
      end;
    gsSfnt:
      begin
        G := 0;
        if FSubstituted then
        begin
          if FSymbolic or (Nm = '') then
          begin
            if FSfnt.HasCmap(3, 0) then
            begin
              G := FSfnt.CmapGlyph(3, 0, $F000 + Code);
              if G = 0 then G := FSfnt.CmapGlyph(3, 0, Code);
            end;
          end;
          if (G = 0) and (Nm <> '') then G := FSfnt.UnicodeGlyph(GlyphNameToUnicode(Nm));
          if (G = 0) and (Nm = '') then
          begin
            PdfEncodingNames(peStandard, Names);
            if Names[Code] <> '' then G := FSfnt.UnicodeGlyph(GlyphNameToUnicode(Names[Code]));
          end;
          if (G = 0) and FSfnt.IsCff and (Nm <> '') then G := Max(0, FSfnt.Cff.GlyphOfName(Nm));
          (* a symbol font with only a (3, 0) cmap (Windows' Symbol): the
             glyph's code in the Symbol encoding, at U+F000 + code *)
          if (G = 0) and FSfnt.HasCmap(3, 0) then
          begin
            if Nm <> '' then
            begin
              PdfEncodingNames(peSymbol, Names);
              for K := 32 to 255 do
                if Names[K] = Nm then
                begin
                  G := FSfnt.CmapGlyph(3, 0, $F000 + Cardinal(K));
                  Break;
                end;
            end;
            if G = 0 then G := FSfnt.CmapGlyph(3, 0, $F000 + Code);
          end;
        end
        else if FSfnt.IsCff then
        begin
          if Nm <> '' then G := Max(0, FSfnt.Cff.GlyphOfName(Nm));
          if G = 0 then G := FSfnt.UnicodeGlyph(GlyphNameToUnicode(Nm));
          if G = 0 then G := FSfnt.Cff.GlyphOfCode(Code);
        end
        else
        begin
          (* pdf16: Differences names g<n> (no such post name) are
             glyph ids, as Poppler and PDFium *)
          if (Length(Nm) >= 2) and (Nm[1] = 'g') and (StrToIntDef(Copy(Nm, 2, 6), -1) > 0) and
            (Copy(Nm, 2, 1) <> '0') and (FSfnt.GlyphOfPostName(Nm) = 0) and
            (StrToIntDef(Copy(Nm, 2, 6), -1) < FSfnt.NumGlyphs) then
            G := StrToIntDef(Copy(Nm, 2, 6), 0);
          (* 9.6.6.4 *)
          if (G = 0) and (FPdfEncoding and not FSymbolic) and FSfnt.HasCmap(3, 1) and (Nm <> '') then
          begin
            U := GlyphNameToUnicode(Nm);
            if U <> 0 then G := FSfnt.CmapGlyph(3, 1, U);
          end;
          if (G = 0) and FSfnt.HasCmap(3, 0) then
            for K := 0 to 3 do
            begin
              case K of
                0: G := FSfnt.CmapGlyph(3, 0, Code);
                1: G := FSfnt.CmapGlyph(3, 0, $F000 + Code);
                2: G := FSfnt.CmapGlyph(3, 0, $F100 + Code);
                3: G := FSfnt.CmapGlyph(3, 0, $F200 + Code);
              end;
              if G <> 0 then Break;
            end;
          if (G = 0) and FSfnt.HasCmap(1, 0) then G := FSfnt.CmapGlyph(1, 0, Code);
          if (G = 0) and FSfnt.HasCmap(3, 1) then
          begin
            if Nm <> '' then U := GlyphNameToUnicode(Nm) else U := Code;
            if U <> 0 then G := FSfnt.CmapGlyph(3, 1, U);
          end;
          if (G = 0) and (Nm <> '') then G := FSfnt.GlyphOfPostName(Nm);
          if (G = 0) and not FSfnt.HasCmap(3, 0) and not FSfnt.HasCmap(3, 1) and not FSfnt.HasCmap(1, 0) then
            G := Code;
        end;
        Result := G;
      end;
  end;
end;

function TPdfFont.CodePath(Code: Cardinal; N: Integer; PixelsPerEm: Double; Path: TCurvePath): Boolean;
var
  G, I, K: Integer;
  W, PW, SW: Double;
  Cached: TCurvePath;
begin
  Result := False;
  if FSource in [gsNone, gsType3] then Exit;
  G := GlyphOfCode(Code, N);
  (* a substitute without the character: another installed font *)
  if FSubstituted and (FSource = gsSfnt) and (G <= 0) then
  begin
    Result := FallbackPath(Code, N, PixelsPerEm, Path);
    if Result then Exit;
  end;
  if G < 0 then Exit;
  if (FSource = gsSfnt) and not FSfnt.IsCff then
  begin
    Result := FSfnt.GlyphPath(G, PixelsPerEm, Path);
  end
  else
  begin
    (* cubic outlines: cached per glyph *)
    if G > 65535 then Exit;
    if G >= FCache.Count then FCache.Count := G + 1;
    Cached := TCurvePath(FCache[G]);
    if Cached = nil then
    begin
      Cached := TCurvePath.Create;
      case FSource of
        gsType1: FT1.GlyphPath(G, Cached, W);
        gsCff: FCffF.GlyphPath(G, Cached, W);
        gsSfnt: FSfnt.Cff.GlyphPath(G, Cached, W);
      end;
      FCache[G] := Cached;
    end;
    K := 0;
    for I := 0 to Cached.NOps - 1 do
      case Cached.Ops[I] of
        0: begin Path.MoveTo(Cached.Coords[K], Cached.Coords[K + 1]); Inc(K, 2); end;
        1: begin Path.LineTo(Cached.Coords[K], Cached.Coords[K + 1]); Inc(K, 2); end;
        2:
          begin
            Path.CubicTo(Cached.Coords[K], Cached.Coords[K + 1], Cached.Coords[K + 2], Cached.Coords[K + 3],
              Cached.Coords[K + 4], Cached.Coords[K + 5]);
            Inc(K, 6);
          end;
        3: Path.Close;
      end;
    Result := Cached.NOps > 0;
  end;
  (* a substitute much wider than the PDF's width is narrowed *)
  if Result and FSubstituted and (FKind <> pfType0) and FHaveWidths and not FSymbolic and
    (FSource = gsSfnt) and not FSfnt.IsCff then
  begin
    PW := CodeWidth(Code, N) * 1000;
    SW := FSfnt.Advance(G) * 1000 / FSfnt.UnitsPerEm;
    if (SW > 0) and (PW > 0.01) and (PW < 0.9 * SW) then
    begin
      K := 0;
      for I := 0 to Path.NOps - 1 do
        case Path.Ops[I] of
          0, 1: begin Path.Coords[K] := Path.Coords[K] * PW / SW; Inc(K, 2); end;
          2:
            begin
              Path.Coords[K] := Path.Coords[K] * PW / SW;
              Path.Coords[K + 2] := Path.Coords[K + 2] * PW / SW;
              Path.Coords[K + 4] := Path.Coords[K + 4] * PW / SW;
              Inc(K, 6);
            end;
        end;
    end;
  end;
end;

function TPdfFont.CodeProc(Code: Cardinal): TPdfObj;
begin
  Result := nil;
  if (FKind <> pfType3) or (Code > 255) or (FNames[Code] = '') then Exit;
  Result := FFile.DictGet(FCharProcs, FNames[Code]);
  if (Result <> nil) and (Result.Kind <> pkStream) then Result := nil;
end;

function UniFromCode(U: Cardinal): UnicodeString;
begin
  if U = 0 then Result := ''
  else if U < $10000 then Result := WideChar(U)
  else Result := WideChar($D800 + ((U - $10000) shr 10)) + WideChar($DC00 + ((U - $10000) and $3FF));
end;

function TPdfFont.UnicodeOfCode(Code: Cardinal; N: Integer): UnicodeString;
var
  Nm: string;
begin
  Result := '';
  if FKind = pfType0 then
  begin
    if (FCMap <> nil) and (Pos('Uni', FCMap.Name) = 1) then Result := UniFromCode(Code)
    else if (FCMap <> nil) and (CidUni <> nil) then FCidUni.Lookup(Cardinal(FCMap.CodeToCID(Code, N)), Result);
    Exit;
  end;
  if Code > 255 then Exit;
  Nm := FNames[Code];
  if Nm = '' then
  begin
    if (Code >= 32) and (Code < 127) then Result := WideChar(Code);
    Exit;
  end;
  Result := UniFromCode(GlyphNameToUnicode(Nm));
end;

function TPdfFont.CodeText(Code: Cardinal; N: Integer): UnicodeString;
begin
  if (FToUni <> nil) and FToUni.Lookup(Code, Result) then Exit;
  Result := UnicodeOfCode(Code, N);
end;

function TPdfFont.FamilyName: string;
var
  P: Integer;
begin
  if FSubstituted and (FSubstName <> '') and (Pos(' ', FSubstName) > 0) then
  begin
    Result := FSubstName;
    Exit;
  end;
  Result := PdfStripSubset(FBaseFont);
  P := Pos('-', Result);
  if P = 0 then P := Pos(',', Result);
  if P > 0 then Result := Copy(Result, 1, P - 1);
  if (Length(Result) > 4) and (Copy(Result, Length(Result) - 3, 4) = 'PSMT') then
    Result := Copy(Result, 1, Length(Result) - 4)
  else if (Length(Result) > 2) and (Copy(Result, Length(Result) - 1, 2) = 'MT') then
    Result := Copy(Result, 1, Length(Result) - 2);
  if Result = 'Helvetica' then Result := 'Arial'
  else if Result = 'Times' then Result := 'Times New Roman'
  else if Result = 'Courier' then Result := 'Courier New'
  else if Result = 'TimesNewRoman' then Result := 'Times New Roman'
  else if Result = 'CourierNew' then Result := 'Courier New';
end;

function TPdfFont.IsBold: Boolean;
begin
  Result := NameHas(FBaseFont, 'bold') or NameHas(FBaseFont, 'black') or NameHas(FBaseFont, 'heavy') or
    ((FFlags and FlagForceBold) <> 0);
end;

function TPdfFont.IsItalic: Boolean;
begin
  Result := NameHas(FBaseFont, 'italic') or NameHas(FBaseFont, 'oblique') or ((FFlags and FlagItalic) <> 0);
end;

procedure DefaultCMapDirs;
begin
  PdfCMapDirs := TStringList.Create;
{$IFDEF MSWINDOWS}
{$ELSE}
  PdfCMapDirs.Add('/usr/share/poppler/cMap');
  PdfCMapDirs.Add('/usr/share/fonts/cmap');
  PdfCMapDirs.Add('/usr/share/ghostscript/Resource/CMap');
{$ENDIF}
end;

initialization
  DefaultCMapDirs;
finalization
  FreeAndNil(PdfCMapDirs);
  FreeAndNil(GFileCache);
end.
