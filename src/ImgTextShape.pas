unit ImgTextShape;

(*
  FMXPaint - text15: complex-script shaping of live text from the font's
  own OpenType tables (GSUB through ImgOtGsub, GPOS through ImgOtKern), as
  the OpenType shaping specifications describe it and HarfBuzz does it
  (HarfBuzz is MIT licensed and used only as a reference for behaviour:
  no code is taken from it; its outputs are compared in TestText15):

    - normalisation: marks in HarfBuzz's modified combining class order
      (ImgUniCompose), a base composed with a mark where the font has the
      composite; the split vowel signs of the Indic and Khmer scripts and
      the nukta letters decomposed (Microsoft, "Creating and supporting
      OpenType fonts for Indic scripts");
    - Arabic (and Syriac, N'Ko, Mongolian, ...): the joining type of every
      character (ArabicShaping.txt), transparent marks skipped, the text
      around the run as context, and the font's features in their own
      stages: ccmp locl | isol | fina | medi | init | rlig | calt rclt |
      liga clig mset (Microsoft, "Developing OpenType fonts for Arabic
      script");
    - the Indic scripts (Devanagari, Bengali, Gurmukhi, Gujarati, Oriya,
      Tamil, Telugu, Kannada, Malayalam; the 'dev2'-style tags): syllables
      (consonant, vowel, standalone, symbol and broken clusters, a dotted
      circle inserted into broken ones), the base consonant (the last one
      without a below- or post-base form in the font, after a reph), reph
      (Ra + halant where the font forms it), positions and the initial
      reordering (pre-base matras first, post-base consonants owning the
      marks before them), the masks (rphf, half, blwf, abvf, pstf, pref,
      init; ZWNJ stops half forms), the basic features each in its own
      stage and per syllable (nukt akhn rphf rkrf pref blwf abvf half
      pstf vatu cjct), the final reordering (the pre-base matra after the
      last halant before the base, the reph to its script's position,
      pre-base-reordering consonants, init on a word-initial pre-base
      matra) and the presentation features (init pres abvs blws psts
      haln, and calt clig liga rclt);
    - Khmer: syllables, coeng + ro and pre-base vowels moved before the
      base, the split vowels, pref blwf abvf pstf cfar then pres abvs
      blws psts;
    - Myanmar: kinzi, the pre-base vowel and medial ra moved before the
      base, positions sorted, rphf pref blwf pstf (each its own stage),
      then pres abvs blws psts;
    - Thai and Lao: sara am / am decomposed into nikhahit + sara aa (the
      nikhahit before the above-base marks before it);
    - other scripts: ccmp locl rlig calt clig liga rclt (and dlig);
    - then the GPOS features (kern mark mkmk curs dist abvm blwm), marks
      zeroed as HarfBuzz zeroes them for the script.

  The clusters come out as source ranges that never overlap (a syllable,
  a base and its marks, a ligature's characters).

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgOtKern, ImgOtGsub, ImgUniCompose;

type
  TTxsGlyph = record
    Gid: Integer;
    Cluster: Integer;        (* the first code point (index in Codes) of its cluster *)
    Mark: Boolean;           (* a mark (GDEF, else the character's class) *)
    LigComp: Integer;        (* the ligature component a mark follows (1-based, 0 = none) *)
    XAdv, XOff, YOff: Integer; (* font units; YOff up *)
  end;
  TTxsGlyphArray = array of TTxsGlyph;

const
  (* TxsShape flags *)
  TxsLiga = 1;   (* liga, clig *)
  TxsDLig = 2;   (* dlig *)
  TxsKern = 4;   (* the GPOS 'kern' feature (marks are positioned anyway) *)

  (* shapers *)
  TxsNone = 0;
  TxsArabic = 1;
  TxsIndic = 2;
  TxsKhmer = 3;
  TxsMyanmar = 4;
  TxsThai = 5;
  TxsDefault = 6;

(* the shaper of a script (OtScriptOf's tags) *)
function TxsShaperOf(const Script: string): Integer;
(* the joining type of C: 0 U (none), 1 R, 2 D, 3 C (causing), 4 L, 5 T *)
function TxsJoiningType(C: Cardinal): Integer;
(* the Indic syllabic category (the TxsIc constants) and positional category (0 none,
   1 left, 2 right, 3 top, 4 bottom) of C; False outside the tables *)
function TxsIndicInfo(C: Cardinal; out Cat, Pos: Integer): Boolean;
(* True when the font's GSUB shapes the script (Arabic: one of isol,
   fina, medi, init; the Indic, Khmer and Myanmar scripts: any lookups;
   others: True) *)
function TxsFontShapes(Gsub: TOtGsub; const Script: string): Boolean;
(* shapes Codes (logical order, one script) with the font's tables: the
   glyphs in logical order. Before / After: the characters around the run
   (0 = none), for joining and word starts. Lang: an OpenType language tag
   ('' = default). False when the font's tables are missing *)
function TxsShape(Gsub: TOtGsub; Ot: TOtKern; const Codes: TOtCardArray; Before, After: Cardinal;
  const Script, Lang: string; Flags: Integer; out Glyphs: TTxsGlyphArray): Boolean;

const
  (* Indic syllabic categories (HarfBuzz's) *)
  TxsIcX = 0;
  TxsIcC = 1;
  TxsIcV = 2;
  TxsIcN = 3;
  TxsIcH = 4;
  TxsIcZWNJ = 5;
  TxsIcZWJ = 6;
  TxsIcM = 7;
  TxsIcSM = 8;
  TxsIcA = 9;
  TxsIcPlaceholder = 10;
  TxsIcDotted = 11;
  TxsIcRS = 12;
  TxsIcRepha = 13;
  TxsIcRa = 14;
  TxsIcCM = 15;
  TxsIcSymbol = 16;
  TxsIcCS = 17;
  (* Khmer and Myanmar *)
  TxsIcVPre = 18;
  TxsIcVAbv = 19;
  TxsIcVBlw = 20;
  TxsIcVPst = 21;
  TxsIcRobatic = 22;
  TxsIcAsat = 23;
  TxsIcMedRa = 24;
  TxsIcVS = 25;

implementation

{$I ImgTextShapeData.inc}

const
  (* positions, in HarfBuzz's order *)
  PStart = 0;
  PRaToBecomeReph = 1;
  PPreM = 2;
  PPreC = 3;
  PBaseC = 4;
  PAfterMain = 5;
  PAboveC = 6;
  PBeforeSub = 7;
  PBelowC = 8;
  PAfterSub = 9;
  PBeforePost = 10;
  PPostC = 11;
  PAfterPost = 12;
  PFinalC = 13;
  PSMVD = 14;
  PEnd = 15;

  (* the mask bits *)
  MGlobal = 1 shl 30;
  MRphf = 1;
  MPref = 2;
  MBlwf = 4;
  MAbvf = 8;
  MHalf = 16;
  MPstf = 32;
  MInit = 64;
  MCfar = 128;
  MIsol = 1;
  MFina = 2;
  MMedi = 4;
  MInitA = 8;

  (* reph modes *)
  RephImplicit = 0;
  RephExplicit = 1;
  RephLog = 2;

type
  TIndicConfig = record
    Virama: Cardinal;
    RephPos: Integer;
    RephMode: Integer;
    BlwfPostOnly: Boolean;
  end;

{ data }

function TxsJoiningType(C: Cardinal): Integer;
var
  Lo, Hi, Mid: Integer;
begin
  Result := 0;
  Lo := 0;
  Hi := TxsJoinCount - 1;
  while Lo <= Hi do
  begin
    Mid := (Lo + Hi) div 2;
    if C < TxsJoin[Mid * 3] then Hi := Mid - 1
    else if C > TxsJoin[Mid * 3 + 1] then Lo := Mid + 1
    else
    begin
      Result := TxsJoin[Mid * 3 + 2];
      Exit;
    end;
  end;
end;

function RawIndic(C: Cardinal; out B: Integer): Boolean;
begin
  Result := True;
  if (C >= $0900) and (C <= $0DFF) then B := TxsIndic0[C - $0900]
  else if (C >= $1000) and (C <= $109F) then B := TxsIndic1[C - $1000]
  else if (C >= $1780) and (C <= $17FF) then B := TxsIndic2[C - $1780]
  else
  begin
    B := 0;
    Result := False;
  end;
end;

function IsRaChar(C: Cardinal): Boolean;
begin
  case C of
    $0930, $09B0, $09F0, $0A30, $0AB0, $0B30, $0BB0, $0C30, $0CB0, $0D30: Result := True;
  else
    Result := False;
  end;
end;

function TxsIndicInfo(C: Cardinal; out Cat, Pos: Integer): Boolean;
var
  B: Integer;
begin
  Cat := TxsIcX;
  Pos := 0;
  Result := True;
  case C of
    $200C: Cat := TxsIcZWNJ;
    $200D: Cat := TxsIcZWJ;
    $25CC: Cat := TxsIcDotted;
    $00A0, $00D7, $2010..$2015, $2022, $25FB..$25FE: Cat := TxsIcPlaceholder;
  else
    begin
      Result := RawIndic(C, B);
      if not Result then Exit;
      Cat := B and 31;
      Pos := B shr 5;
      if IsRaChar(C) then Cat := TxsIcRa;
      if (C = $0953) or (C = $0954) then Cat := TxsIcSM;
      if (C = $0CF1) or (C = $0CF2) then Cat := TxsIcCS;
    end;
  end;
end;

function ScriptOfCode(C: Cardinal): string;
begin
  Result := OtScriptOf(C);
end;

function TxsShaperOf(const Script: string): Integer;
begin
  if (Script = 'arab') or (Script = 'syrc') or (Script = 'nko ') or (Script = 'mong') or (Script = 'phag') or
    (Script = 'mand') or (Script = 'mani') then Result := TxsArabic
  else if (Script = 'deva') or (Script = 'beng') or (Script = 'guru') or (Script = 'gujr') or (Script = 'orya') or
    (Script = 'taml') or (Script = 'telu') or (Script = 'knda') or (Script = 'mlym') then Result := TxsIndic
  else if Script = 'khmr' then Result := TxsKhmer
  else if Script = 'mymr' then Result := TxsMyanmar
  else if (Script = 'thai') or (Script = 'lao ') then Result := TxsThai
  else if Script = '' then Result := TxsNone
  else Result := TxsDefault;
end;

function TxsFontShapes(Gsub: TOtGsub; const Script: string): Boolean;
begin
  Result := False;
  if (Gsub = nil) or not Gsub.Loaded then Exit;
  case TxsShaperOf(Script) of
    TxsArabic:
      Result := Gsub.HasFeature(Script, '', 'isol') or Gsub.HasFeature(Script, '', 'fina') or
        Gsub.HasFeature(Script, '', 'medi') or Gsub.HasFeature(Script, '', 'init');
    TxsIndic, TxsKhmer, TxsMyanmar: Result := Gsub.ScriptTagUsed(Script, '') <> '';
  else
    Result := True;
  end;
end;

function IndicConfig(const Script: string): TIndicConfig;
begin
  Result.RephMode := RephImplicit;
  Result.BlwfPostOnly := False;
  if Script = 'deva' then
  begin
    Result.Virama := $094D;
    Result.RephPos := PBeforePost;
  end
  else if Script = 'beng' then
  begin
    Result.Virama := $09CD;
    Result.RephPos := PAfterSub;
  end
  else if Script = 'guru' then
  begin
    Result.Virama := $0A4D;
    Result.RephPos := PBeforeSub;
  end
  else if Script = 'gujr' then
  begin
    Result.Virama := $0ACD;
    Result.RephPos := PBeforePost;
  end
  else if Script = 'orya' then
  begin
    Result.Virama := $0B4D;
    Result.RephPos := PAfterMain;
  end
  else if Script = 'taml' then
  begin
    Result.Virama := $0BCD;
    Result.RephPos := PAfterPost;
  end
  else if Script = 'telu' then
  begin
    Result.Virama := $0C4D;
    Result.RephPos := PAfterPost;
    Result.RephMode := RephExplicit;
    Result.BlwfPostOnly := True;
  end
  else if Script = 'knda' then
  begin
    Result.Virama := $0CCD;
    Result.RephPos := PAfterPost;
    Result.BlwfPostOnly := True;
  end
  else
  begin
    Result.Virama := $0D4D;
    Result.RephPos := PAfterMain;
    Result.RephMode := RephLog;
  end;
end;

(* the position of a matra on Side (1 left, 2 right, 3 top, 4 bottom) *)
function MatraPos(U: Cardinal; Side: Integer): Integer;
var
  Blk: Cardinal;
begin
  Blk := U and $FF80;
  case Side of
    1: Result := PPreM;
    2:
      case Blk of
        $0900: Result := PAfterSub;
        $0C00: if U <= $0C42 then Result := PBeforeSub else Result := PAfterSub;
        $0C80: if (U < $0CC3) or (U > $0CD6) then Result := PBeforeSub else Result := PAfterSub;
        $0D80: Result := PAfterSub;
      else
        Result := PAfterPost;
      end;
    3:
      case Blk of
        $0A00: Result := PAfterPost;
        $0B00: Result := PAfterMain;
        $0C00, $0C80: Result := PBeforeSub;
      else
        Result := PAfterSub;
      end;
    4:
      case Blk of
        $0A00, $0A80, $0B80, $0D00: Result := PAfterPost;
        $0C00, $0C80: Result := PBeforeSub;
      else
        Result := PAfterSub;
      end;
  else
    Result := PEnd;
  end;
end;

{ the run }

type
  TShaper = class
  public
    Gsub: TOtGsub;
    Ot: TOtKern;
    Script, Lang: string;
    Flags: Integer;
    Before, After: Cardinal;
    Orig: TOtCardArray;   (* the codes given *)
    Codes: TOtCardArray;  (* after normalisation *)
    Src: TOtIntArray;     (* each code's source index *)
    Run: TOtRun;
    SylStart: TOtIntArray;(* per syllable: the first source index *)
    function Cat(I: Integer): Integer;
    function Pos(I: Integer): Integer;
    procedure SetCat(I, V: Integer);
    procedure SetPos(I, V: Integer);
    function Ligated(I: Integer): Boolean;
    function IsOneOf(I: Integer; const Cats: array of Integer): Boolean;
    function IsConsonant(I: Integer): Boolean;
    function IsHalant(I: Integer): Boolean;
    function IsJoiner(I: Integer): Boolean;
    procedure Normalize;
    procedure MapGlyphs;
    procedure Stage(const Feats: string; const Masks: array of Integer; PerSyl: Boolean);
    procedure Move(FromI, ToI: Integer);
    procedure Swap(I, J: Integer);
    procedure ReverseRange(A, B: Integer);
    procedure InsertAt(I, G, C, Aux, Syl, Mask: Integer);
    procedure SortRange(A, B: Integer);
    procedure CommonTail(PerSyl: Boolean; const Extra: string);
    (* scripts *)
    procedure ShapeArabic;
    procedure ShapeDefault;
    procedure ShapeThai;
    procedure IndicSyllables;
    procedure IndicInitial(A, B: Integer; const Cfg: TIndicConfig);
    procedure IndicFinal(A, B: Integer; const Cfg: TIndicConfig);
    procedure ShapeIndic;
    procedure ShapeKhmer;
    procedure ShapeMyanmar;
    procedure SyllableBounds(Syl: Integer; out A, B: Integer);
    function Position(out Glyphs: TTxsGlyphArray): Boolean;
  end;

function TShaper.Cat(I: Integer): Integer;
begin
  if (I < 0) or (I > High(Run.G)) then Result := -1 else Result := Run.Aux[I] and $FF;
end;

function TShaper.Pos(I: Integer): Integer;
begin
  Result := (Run.Aux[I] shr 8) and $FF;
end;

procedure TShaper.SetCat(I, V: Integer);
begin
  Run.Aux[I] := (Run.Aux[I] and not $FF) or V;
end;

procedure TShaper.SetPos(I, V: Integer);
begin
  Run.Aux[I] := (Run.Aux[I] and not $FF00) or (V shl 8);
end;

function TShaper.Ligated(I: Integer): Boolean;
begin
  Result := (Run.Subst[I] and 2) <> 0;
end;

function TShaper.IsOneOf(I: Integer; const Cats: array of Integer): Boolean;
var
  K, C: Integer;
begin
  Result := False;
  if (I < 0) or (I > High(Run.G)) or Ligated(I) then Exit;
  C := Cat(I);
  for K := 0 to High(Cats) do
    if Cats[K] = C then
    begin
      Result := True;
      Exit;
    end;
end;

function TShaper.IsConsonant(I: Integer): Boolean;
begin
  Result := IsOneOf(I, [TxsIcC, TxsIcCS, TxsIcRa, TxsIcCM, TxsIcV, TxsIcPlaceholder, TxsIcDotted]);
end;

function TShaper.IsHalant(I: Integer): Boolean;
begin
  Result := IsOneOf(I, [TxsIcH]);
end;

function TShaper.IsJoiner(I: Integer): Boolean;
begin
  Result := IsOneOf(I, [TxsIcZWJ, TxsIcZWNJ]);
end;

(* ---- normalisation ---- *)

procedure Push(var Cs: TOtCardArray; var Sr: TOtIntArray; var N: Integer; C: Cardinal; S: Integer);
begin
  if N >= Length(Cs) then
  begin
    SetLength(Cs, N * 2 + 8);
    SetLength(Sr, N * 2 + 8);
  end;
  Cs[N] := C;
  Sr[N] := S;
  Inc(N);
end;

(* the decompositions the shapers want: Indic split vowel signs and
   nukta letters, Khmer split vowels, Thai / Lao am *)
function Decompose(C: Cardinal; out A, B: Cardinal): Boolean;
begin
  Result := True;
  B := 0;
  case C of
    $0958..$095F:
      begin
        case C of
          $0958: A := $0915;
          $0959: A := $0916;
          $095A: A := $0917;
          $095B: A := $091C;
          $095C: A := $0921;
          $095D: A := $0922;
          $095E: A := $092B;
        else
          A := $092F;
        end;
        B := $093C;
      end;
    $09CB: begin A := $09C7; B := $09BE; end;
    $09CC: begin A := $09C7; B := $09D7; end;
    $09DC: begin A := $09A1; B := $09BC; end;
    $09DD: begin A := $09A2; B := $09BC; end;
    $09DF: begin A := $09AF; B := $09BC; end;
    $0A33: begin A := $0A32; B := $0A3C; end;
    $0A36: begin A := $0A38; B := $0A3C; end;
    $0A59: begin A := $0A16; B := $0A3C; end;
    $0A5A: begin A := $0A17; B := $0A3C; end;
    $0A5B: begin A := $0A1C; B := $0A3C; end;
    $0A5E: begin A := $0A2B; B := $0A3C; end;
    $0B48: begin A := $0B47; B := $0B56; end;
    $0B4B: begin A := $0B47; B := $0B3E; end;
    $0B4C: begin A := $0B47; B := $0B57; end;
    $0B5C: begin A := $0B21; B := $0B3C; end;
    $0B5D: begin A := $0B22; B := $0B3C; end;
    $0BCA: begin A := $0BC6; B := $0BBE; end;
    $0BCB: begin A := $0BC7; B := $0BBE; end;
    $0BCC: begin A := $0BC6; B := $0BD7; end;
    $0C48: begin A := $0C46; B := $0C56; end;
    $0CC0: begin A := $0CBF; B := $0CD5; end;
    $0CC7: begin A := $0CC6; B := $0CD5; end;
    $0CC8: begin A := $0CC6; B := $0CD6; end;
    $0CCA: begin A := $0CC6; B := $0CC2; end;
    $0CCB: begin A := $0CCA; B := $0CD5; end;
    $0D4A: begin A := $0D46; B := $0D3E; end;
    $0D4B: begin A := $0D47; B := $0D3E; end;
    $0D4C: begin A := $0D46; B := $0D57; end;
    $17BE, $17BF, $17C0, $17C4, $17C5: begin A := $17C1; B := C; end;
  else
    Result := False;
  end;
end;

function IsThaiAbove(C: Cardinal): Boolean;
begin
  Result := (C = $0E31) or ((C >= $0E34) and (C <= $0E37)) or ((C >= $0E47) and (C <= $0E4E)) or
    (C = $0EB1) or ((C >= $0EB4) and (C <= $0EB7)) or (C = $0EBB) or ((C >= $0EC8) and (C <= $0ECD));
end;

procedure TShaper.Normalize;
var
  Cs: TOtCardArray;
  Sr, Cc: TOtIntArray;
  N, I, J, T, K, Sh, LastCc: Integer;
  A, B, Tm, Comp: Cardinal;
  Changed: Boolean;
begin
  N := 0;
  SetLength(Cs, 0);
  SetLength(Sr, 0);
  Sh := TxsShaperOf(Script);
  for I := 0 to High(Codes) do
  begin
    (* Bengali ya + nukta: the font's yya, as HarfBuzz composes it *)
    if (Sh = TxsIndic) and (Codes[I] = $09BC) and (N > 0) and (Cs[N - 1] = $09AF) and (Ot.GlyphOf($09DF) > 0) then
      Cs[N - 1] := $09DF
    else if (Sh = TxsIndic) and (Codes[I] = $09DF) and (Ot.GlyphOf($09DF) > 0) then Push(Cs, Sr, N, $09DF, I)
    (* a nukta letter the font does not have *)
    else if (Sh = TxsIndic) and ((Codes[I] = $0929) or (Codes[I] = $0931) or (Codes[I] = $0934)) and
      (Ot.GlyphOf(Codes[I]) = 0) then
    begin
      Push(Cs, Sr, N, Codes[I] - 1, I);
      Push(Cs, Sr, N, $093C, I);
    end
    else if (Sh in [TxsIndic, TxsKhmer]) and Decompose(Codes[I], A, B) then
    begin
      (* one level deeper (Kannada o + length mark) *)
      if (A <> $17C1) and Decompose(A, Tm, Comp) then
      begin
        Push(Cs, Sr, N, Tm, I);
        Push(Cs, Sr, N, Comp, I);
      end
      else Push(Cs, Sr, N, A, I);
      Push(Cs, Sr, N, B, I);
    end
    else if (Sh = TxsThai) and ((Codes[I] = $0E33) or (Codes[I] = $0EB3)) then
    begin
      (* nikhahit before the above-base marks before it, then sara aa *)
      if Codes[I] = $0E33 then
      begin
        A := $0E4D;
        B := $0E32;
      end
      else
      begin
        A := $0ECD;
        B := $0EB2;
      end;
      J := N;
      while (J > 0) and IsThaiAbove(Cs[J - 1]) do Dec(J);
      Push(Cs, Sr, N, 0, I);
      for K := N - 1 downto J + 1 do
      begin
        Cs[K] := Cs[K - 1];
        Sr[K] := Sr[K - 1];
      end;
      Cs[J] := A;
      Sr[J] := I;
      Push(Cs, Sr, N, B, I);
    end
    else Push(Cs, Sr, N, Codes[I], I);
  end;
  SetLength(Cs, N);
  SetLength(Sr, N);
  (* marks in modified combining class order, within runs of marks *)
  SetLength(Cc, N);
  for I := 0 to N - 1 do Cc[I] := TxModCombiningClass(Cs[I]);
  for I := 1 to N - 1 do
  begin
    J := I;
    while (J > 0) and (Cc[J] > 0) and (Cc[J - 1] > Cc[J]) do
    begin
      Tm := Cs[J]; Cs[J] := Cs[J - 1]; Cs[J - 1] := Tm;
      T := Sr[J]; Sr[J] := Sr[J - 1]; Sr[J - 1] := T;
      T := Cc[J]; Cc[J] := Cc[J - 1]; Cc[J - 1] := T;
      Dec(J);
    end;
  end;
  (* Arabic: the modifier combining marks (hamza above / below, ...) first
     among the marks of their class 220 / 230 *)
  if Sh = TxsArabic then
  begin
    I := 0;
    while I < N do
    begin
      if Cc[I] = 0 then
      begin
        Inc(I);
        Continue;
      end;
      J := I;
      while (J < N) and (Cc[J] <> 0) do Inc(J);
      (* the mark run I .. J - 1 *)
      Changed := True;
      while Changed do
      begin
        Changed := False;
        for K := I + 1 to J - 1 do
          if TxArabicMcm(Cs[K]) and not TxArabicMcm(Cs[K - 1]) and (((Cc[K] = 220) and (Cc[K - 1] < 220)) or
            ((Cc[K] = 230) and (Cc[K - 1] < 230))) then
          begin
            Tm := Cs[K]; Cs[K] := Cs[K - 1]; Cs[K - 1] := Tm;
            T := Sr[K]; Sr[K] := Sr[K - 1]; Sr[K - 1] := T;
            T := Cc[K]; Cc[K] := Cc[K - 1]; Cc[K - 1] := T;
            Changed := True;
          end;
      end;
      I := J;
    end;
  end;
  (* composition where the font has the composite (not for the Indic
     scripts, whose split vowels stay apart) *)
  if not (Sh in [TxsIndic, TxsKhmer, TxsMyanmar]) then
  begin
    I := 0;
    while I < N do
    begin
      if Cc[I] <> 0 then
      begin
        Inc(I);
        Continue;
      end;
      J := I + 1;
      LastCc := -1;
      while (J < N) and (Cc[J] <> 0) do
      begin
        Comp := 0;
        if Cc[J] > LastCc then Comp := UcCompose(Cs[I], Cs[J]);
        if (Comp <> 0) and (Ot.GlyphOf(Comp) > 0) then
        begin
          Cs[I] := Comp;
          for K := J to N - 2 do
          begin
            Cs[K] := Cs[K + 1];
            Sr[K] := Sr[K + 1];
            Cc[K] := Cc[K + 1];
          end;
          Dec(N);
          Continue;
        end;
        LastCc := Cc[J];
        Inc(J);
      end;
      I := J;
    end;
    SetLength(Cs, N);
    SetLength(Sr, N);
  end;
  Codes := Cs;
  Src := Sr;
end;

procedure TShaper.MapGlyphs;
var
  I, N, Ct, Ps: Integer;
begin
  N := Length(Codes);
  SetLength(Run.G, N);
  SetLength(Run.Cl, N);
  SetLength(Run.Mk, N);
  SetLength(Run.Mask, N);
  SetLength(Run.Syl, N);
  SetLength(Run.Aux, N);
  SetLength(Run.Lig, N);
  SetLength(Run.Subst, N);
  SetLength(Run.Comp, N);
  for I := 0 to N - 1 do
  begin
    Run.G[I] := Ot.GlyphOf(Codes[I]);
    Run.Cl[I] := Src[I];
    Run.Mk[I] := Ord(OtIsMark(Codes[I]));
    Run.Mask[I] := MGlobal;
    Run.Syl[I] := 0;
    Run.Lig[I] := 0;
    Run.Subst[I] := 0;
    Run.Comp[I] := 0;
    TxsIndicInfo(Codes[I], Ct, Ps);
    Run.Aux[I] := Ct or (Ps shl 16);
    (* the Indic positions of the characters (consonants: the base until
       the font says otherwise) *)
    if Ct in [TxsIcC, TxsIcCS, TxsIcRa, TxsIcCM, TxsIcV, TxsIcPlaceholder, TxsIcDotted] then SetPos(I, PBaseC)
    else if Ct = TxsIcM then SetPos(I, MatraPos(Codes[I], Ps))
    else if Ct in [TxsIcSM, TxsIcA, TxsIcSymbol] then SetPos(I, PSMVD)
    else
      case Ps of
        1: SetPos(I, PPreC);
        2: SetPos(I, PPostC);
        3: SetPos(I, PAboveC);
        4: SetPos(I, PBelowC);
      else
        SetPos(I, PEnd);
      end;
    if Codes[I] = $0B01 then SetPos(I, PBeforeSub);
  end;
end;

procedure TShaper.Stage(const Feats: string; const Masks: array of Integer; PerSyl: Boolean);
begin
  Gsub.ApplyStage(Script, Lang, Feats, Masks, PerSyl, Run);
end;

(* moves glyph FromI to ToI, the glyphs between shifting *)
procedure TShaper.Move(FromI, ToI: Integer);

  procedure Mv(var A: TOtIntArray);
  var
    T, K: Integer;
  begin
    T := A[FromI];
    if FromI < ToI then
      for K := FromI to ToI - 1 do A[K] := A[K + 1]
    else
      for K := FromI downto ToI + 1 do A[K] := A[K - 1];
    A[ToI] := T;
  end;

begin
  if FromI = ToI then Exit;
  Mv(Run.G);
  Mv(Run.Cl);
  Mv(Run.Mk);
  Mv(Run.Mask);
  Mv(Run.Syl);
  Mv(Run.Aux);
  Mv(Run.Lig);
  Mv(Run.Subst);
  Mv(Run.Comp);
end;

procedure TShaper.Swap(I, J: Integer);

  procedure Sw(var A: TOtIntArray);
  var
    T: Integer;
  begin
    T := A[I];
    A[I] := A[J];
    A[J] := T;
  end;

begin
  if I = J then Exit;
  Sw(Run.G);
  Sw(Run.Cl);
  Sw(Run.Mk);
  Sw(Run.Mask);
  Sw(Run.Syl);
  Sw(Run.Aux);
  Sw(Run.Lig);
  Sw(Run.Subst);
  Sw(Run.Comp);
end;

(* [A, B) reversed *)
procedure TShaper.ReverseRange(A, B: Integer);
begin
  Dec(B);
  while A < B do
  begin
    Swap(A, B);
    Inc(A);
    Dec(B);
  end;
end;

procedure TShaper.InsertAt(I, G, C, Aux, Syl, Mask: Integer);

  procedure Ins(var A: TOtIntArray; V: Integer);
  var
    K: Integer;
  begin
    SetLength(A, Length(A) + 1);
    for K := High(A) downto I + 1 do A[K] := A[K - 1];
    A[I] := V;
  end;

begin
  Ins(Run.G, G);
  Ins(Run.Cl, C);
  Ins(Run.Mk, 0);
  Ins(Run.Mask, Mask);
  Ins(Run.Syl, Syl);
  Ins(Run.Aux, Aux);
  Ins(Run.Lig, 0);
  Ins(Run.Subst, 0);
  Ins(Run.Comp, 0);
end;

(* a stable sort of [A, B) by position *)
procedure TShaper.SortRange(A, B: Integer);
var
  I, J: Integer;
begin
  for I := A + 1 to B - 1 do
  begin
    J := I;
    while (J > A) and (Pos(J - 1) > Pos(J)) do
    begin
      Move(J, J - 1);
      Dec(J);
    end;
  end;
end;

procedure TShaper.SyllableBounds(Syl: Integer; out A, B: Integer);
var
  I: Integer;
begin
  A := -1;
  B := -1;
  for I := 0 to High(Run.G) do
    if Run.Syl[I] = Syl then
    begin
      if A < 0 then A := I;
      B := I + 1;
    end;
end;

function LigaFeats(Flags: Integer): string;
begin
  Result := '';
  if (Flags and TxsLiga) <> 0 then Result := ' liga clig';
  if (Flags and TxsDLig) <> 0 then Result := Result + ' dlig';
end;

(* HarfBuzz's last stage: the horizontal features (and the shaper's) *)
procedure TShaper.CommonTail(PerSyl: Boolean; const Extra: string);
var
  F: string;
begin
  F := Trim(Extra + ' calt rclt' + LigaFeats(Flags));
  Stage(F, [], PerSyl);
end;

(* ---- Arabic ---- *)

procedure TShaper.ShapeArabic;
var
  N, I, Prev, T, TP: Integer;
  JP, JN: array of Boolean;

  function JoinsForward(Ty: Integer): Boolean;
  begin
    Result := (Ty = 2) or (Ty = 4) or (Ty = 3);
  end;

  function JoinsBack(Ty: Integer): Boolean;
  begin
    Result := (Ty = 2) or (Ty = 1) or (Ty = 3);
  end;

begin
  N := Length(Run.G);
  SetLength(JP, N);
  SetLength(JN, N);
  for I := 0 to N - 1 do
  begin
    JP[I] := False;
    JN[I] := False;
  end;
  (* each non-transparent character with the one before it (or the
     context before the run) *)
  Prev := -1;
  TP := TxsJoiningType(Before);
  if TP = 5 then TP := 0;
  for I := 0 to N - 1 do
  begin
    T := TxsJoiningType(Codes[I]);
    if T = 5 then Continue;
    if JoinsBack(T) and JoinsForward(TP) then
    begin
      JP[I] := True;
      if Prev >= 0 then JN[Prev] := True;
    end;
    Prev := I;
    TP := T;
  end;
  T := TxsJoiningType(After);
  if (Prev >= 0) and (T <> 5) and JoinsBack(T) and JoinsForward(TP) then JN[Prev] := True;
  for I := 0 to N - 1 do
  begin
    T := TxsJoiningType(Codes[I]);
    Run.Mask[I] := MGlobal;
    if (T = 0) or (T = 3) or (T = 5) then Continue;
    if JP[I] and JN[I] then Run.Mask[I] := MGlobal or MMedi
    else if JP[I] then Run.Mask[I] := MGlobal or MFina
    else if JN[I] then Run.Mask[I] := MGlobal or MInitA
    else Run.Mask[I] := MGlobal or MIsol;
  end;
  Stage('ccmp locl', [], False);
  Stage('isol', [MIsol], False);
  Stage('fina', [MFina], False);
  Stage('medi', [MMedi], False);
  Stage('init', [MInitA], False);
  Stage('rlig', [], False);
  Stage('calt rclt', [], False);
  Stage(Trim('mset' + LigaFeats(Flags)), [], False);
end;

(* ---- the default shaper ---- *)

procedure TShaper.ShapeDefault;
begin
  Stage('rvrn', [], False);
  Stage(Trim('ccmp locl rlig calt rclt' + LigaFeats(Flags)), [], False);
end;

procedure TShaper.ShapeThai;
begin
  Stage(Trim('ccmp locl rlig calt rclt' + LigaFeats(Flags)), [], False);
end;

(* ---- Indic ---- *)

const
  SylConsonant = 0;
  SylVowel = 1;
  SylStandalone = 2;
  SylSymbol = 3;
  SylBroken = 4;
  SylOther = 5;

type
  TSylMatcher = record
    Cats: TOtIntArray;
    N: Integer;
  end;

function MC(const M: TSylMatcher; I: Integer): Integer;
begin
  if (I < 0) or (I >= M.N) then Result := -1 else Result := M.Cats[I];
end;

function IsZ(C: Integer): Boolean;
begin
  Result := (C = TxsIcZWJ) or (C = TxsIcZWNJ);
end;

(* n = ((ZWNJ? RS)? (N N?)?) *)
function MatchN(const M: TSylMatcher; I: Integer): Integer;
begin
  if (MC(M, I) = TxsIcZWNJ) and (MC(M, I + 1) = TxsIcRS) then Inc(I, 2)
  else if MC(M, I) = TxsIcRS then Inc(I);
  if MC(M, I) = TxsIcN then
  begin
    Inc(I);
    if MC(M, I) = TxsIcN then Inc(I);
  end;
  Result := I;
end;

(* cn = c ZWJ? n; -1 = no match *)
function MatchCn(const M: TSylMatcher; I: Integer): Integer;
begin
  Result := -1;
  if not ((MC(M, I) = TxsIcC) or (MC(M, I) = TxsIcRa)) then Exit;
  Inc(I);
  if MC(M, I) = TxsIcZWJ then Inc(I);
  Result := MatchN(M, I);
end;

(* halant_group = z? H (ZWJ N?)? *)
function MatchHalantGroup(const M: TSylMatcher; I: Integer): Integer;
begin
  Result := -1;
  if IsZ(MC(M, I)) then Inc(I);
  if MC(M, I) <> TxsIcH then Exit;
  Inc(I);
  if MC(M, I) = TxsIcZWJ then
  begin
    Inc(I);
    if MC(M, I) = TxsIcN then Inc(I);
  end;
  Result := I;
end;

function MatchComplexTail(const M: TSylMatcher; I: Integer): Integer;
var
  K, J, A, B: Integer;
begin
  (* (halant_group cn)* *)
  repeat
    K := MatchHalantGroup(M, I);
    if K < 0 then Break;
    J := MatchCn(M, K);
    if J < 0 then Break;
    I := J;
  until False;
  (* medial_group = CM? *)
  if MC(M, I) = TxsIcCM then Inc(I);
  (* halant_or_matra_group = final_halant_group | matra_group* *)
  A := MatchHalantGroup(M, I);
  if (MC(M, I) = TxsIcH) and (MC(M, I + 1) = TxsIcZWNJ) then A := Max(A, I + 2);
  B := I;
  repeat
    K := B;
    while IsZ(MC(M, K)) do Inc(K);
    if MC(M, K) <> TxsIcM then Break;
    Inc(K);
    if MC(M, K) = TxsIcN then Inc(K);
    if MC(M, K) = TxsIcH then Inc(K);
    B := K;
  until False;
  I := Max(I, Max(A, B));
  (* syllable_tail = (z? SM SM? ZWNJ?)? A* *)
  K := I;
  if IsZ(MC(M, K)) then Inc(K);
  if MC(M, K) = TxsIcSM then
  begin
    Inc(K);
    if MC(M, K) = TxsIcSM then Inc(K);
    if MC(M, K) = TxsIcZWNJ then Inc(K);
    I := K;
  end;
  while MC(M, I) = TxsIcA do Inc(I);
  Result := I;
end;

(* the syllable at I: its end and kind *)
procedure MatchSyllable(const M: TSylMatcher; I: Integer; out Stop, Kind: Integer);
var
  J, K, Best, BK: Integer;

  procedure Take(E, Kd: Integer);
  begin
    if E > Best then
    begin
      Best := E;
      BK := Kd;
    end;
  end;

begin
  Best := I;
  BK := SylOther;
  (* consonant_syllable = (Repha | CS)? cn complex_syllable_tail *)
  J := I;
  if (MC(M, J) = TxsIcRepha) or (MC(M, J) = TxsIcCS) then Inc(J);
  K := MatchCn(M, J);
  if K >= 0 then Take(MatchComplexTail(M, K), SylConsonant);
  (* vowel_syllable = reph? V n (ZWJ | complex_syllable_tail) *)
  J := I;
  if (MC(M, J) = TxsIcRa) and (MC(M, J + 1) = TxsIcH) then Inc(J, 2)
  else if MC(M, J) = TxsIcRepha then Inc(J);
  if MC(M, J) = TxsIcV then
  begin
    K := MatchN(M, J + 1);
    if MC(M, K) = TxsIcZWJ then Take(K + 1, SylVowel);
    Take(MatchComplexTail(M, K), SylVowel);
  end;
  (* standalone_cluster = ((Repha | CS)? PLACEHOLDER | reph? DOTTEDCIRCLE) n
     complex_syllable_tail *)
  J := I;
  if (MC(M, J) = TxsIcRepha) or (MC(M, J) = TxsIcCS) then Inc(J);
  if MC(M, J) = TxsIcPlaceholder then Take(MatchComplexTail(M, MatchN(M, J + 1)), SylStandalone);
  J := I;
  if (MC(M, J) = TxsIcRa) and (MC(M, J + 1) = TxsIcH) then Inc(J, 2)
  else if MC(M, J) = TxsIcRepha then Inc(J);
  if MC(M, J) = TxsIcDotted then Take(MatchComplexTail(M, MatchN(M, J + 1)), SylStandalone);
  (* symbol_cluster = Symbol N? syllable_tail *)
  if MC(M, I) = TxsIcSymbol then
  begin
    J := I + 1;
    if MC(M, J) = TxsIcN then Inc(J);
    K := J;
    if IsZ(MC(M, K)) then Inc(K);
    if MC(M, K) = TxsIcSM then
    begin
      Inc(K);
      if MC(M, K) = TxsIcSM then Inc(K);
      J := K;
    end;
    while MC(M, J) = TxsIcA do Inc(J);
    Take(J, SylSymbol);
  end;
  (* broken_cluster = reph? n complex_syllable_tail *)
  J := I;
  if (MC(M, J) = TxsIcRa) and (MC(M, J + 1) = TxsIcH) then Inc(J, 2)
  else if MC(M, J) = TxsIcRepha then Inc(J);
  K := MatchComplexTail(M, MatchN(M, J));
  if K > I then Take(K, SylBroken);
  if Best <= I then
  begin
    Best := I + 1;
    BK := SylOther;
  end;
  Stop := Best;
  Kind := BK;
end;

procedure TShaper.IndicSyllables;
var
  M: TSylMatcher;
  I, Stop, Kind, S, K, Dc: Integer;
  Kinds: TOtIntArray;
begin
  M.N := Length(Run.G);
  SetLength(M.Cats, M.N);
  for I := 0 to M.N - 1 do M.Cats[I] := Cat(I);
  SetLength(Kinds, 0);
  I := 0;
  S := 0;
  while I < M.N do
  begin
    MatchSyllable(M, I, Stop, Kind);
    for K := I to Stop - 1 do Run.Syl[K] := S;
    SetLength(Kinds, S + 1);
    Kinds[S] := Kind;
    Inc(S);
    I := Stop;
  end;
  (* a dotted circle into broken clusters, after a repha *)
  Dc := Ot.GlyphOf($25CC);
  if Dc > 0 then
  begin
    I := 0;
    while I < Length(Run.G) do
    begin
      if (Kinds[Run.Syl[I]] = SylBroken) and ((I = 0) or (Run.Syl[I - 1] <> Run.Syl[I])) then
      begin
        K := I;
        while (K < Length(Run.G)) and (Run.Syl[K] = Run.Syl[I]) and (Cat(K) = TxsIcRepha) do Inc(K);
        InsertAt(K, Dc, Run.Cl[Min(K, High(Run.G))], TxsIcDotted, Run.Syl[I], MGlobal);
        Kinds[Run.Syl[I]] := SylStandalone;
        I := K + 1;
        Continue;
      end;
      Inc(I);
    end;
  end;
  (* syllables to reorder: Aux bit 24 *)
  for I := 0 to High(Run.G) do
    if Kinds[Run.Syl[I]] in [SylConsonant, SylVowel, SylStandalone] then Run.Aux[I] := Run.Aux[I] or (1 shl 24);
end;

procedure TShaper.IndicInitial(A, B: Integer; const Cfg: TIndicConfig);
var
  Base, Limit, I, J, LastPos, Last, Fl, Ll, Vg, Ct: Integer;
  HasReph, SeenBelow, NonJoiner: Boolean;
  Gs: array[0..1] of Integer;
begin
  (* positions: consonants by the font's below / post-base forms *)
  Vg := Ot.GlyphOf(Cfg.Virama);
  for I := A to B - 1 do
  begin
    Ct := Cat(I);
    if (Ct in [TxsIcC, TxsIcRa]) and (Pos(I) = PBaseC) and (Vg > 0) then
    begin
      Gs[0] := Vg;
      Gs[1] := Run.G[I];
      if Gsub.WouldSubstitute(Script, Lang, 'blwf', Gs) or
        Gsub.WouldSubstitute(Script, Lang, 'blwf', [Run.G[I], Vg]) then SetPos(I, PBelowC)
      else if Gsub.WouldSubstitute(Script, Lang, 'pstf', Gs) or
        Gsub.WouldSubstitute(Script, Lang, 'pstf', [Run.G[I], Vg]) then SetPos(I, PPostC)
      else if Gsub.WouldSubstitute(Script, Lang, 'pref', Gs) or
        Gsub.WouldSubstitute(Script, Lang, 'pref', [Run.G[I], Vg]) then SetPos(I, PPostC);
    end;
  end;
  (* the base consonant, after a reph *)
  Base := B;
  HasReph := False;
  Limit := A;
  if (A + 3 <= B) and (((Cfg.RephMode = RephImplicit) and not IsJoiner(A + 2)) or
    ((Cfg.RephMode = RephExplicit) and (Cat(A + 2) = TxsIcZWJ))) and (Cat(A) = TxsIcRa) and (Cat(A + 1) = TxsIcH) then
  begin
    if Gsub.WouldSubstitute(Script, Lang, 'rphf', [Run.G[A], Run.G[A + 1]]) then
    begin
      Inc(Limit, 2);
      while (Limit < B) and IsJoiner(Limit) do Inc(Limit);
      Base := A;
      HasReph := True;
    end;
  end
  else if (Cfg.RephMode = RephLog) and (Cat(A) = TxsIcRepha) then
  begin
    Inc(Limit);
    while (Limit < B) and IsJoiner(Limit) do Inc(Limit);
    Base := A;
    HasReph := True;
  end;
  I := B;
  SeenBelow := False;
  repeat
    Dec(I);
    if I < A then Break;
    if IsConsonant(I) then
    begin
      if (Pos(I) <> PBelowC) and ((Pos(I) <> PPostC) or SeenBelow) then
      begin
        Base := I;
        Break;
      end;
      if Pos(I) = PBelowC then SeenBelow := True;
      Base := I;
    end
    else if (A < I) and (Cat(I) = TxsIcZWJ) and (Cat(I - 1) = TxsIcH) then Break;
  until I <= Limit;
  if HasReph and (Base = A) and (Limit - Base <= 2) then HasReph := False;
  (* positions *)
  for I := A to Base - 1 do SetPos(I, Min(PPreC, Pos(I)));
  if Base < B then SetPos(Base, PBaseC);
  if HasReph then SetPos(A, PRaToBecomeReph);
  (* the marks move with what they follow *)
  LastPos := PStart;
  for I := A to B - 1 do
  begin
    Ct := Cat(I);
    if Ct in [TxsIcZWJ, TxsIcZWNJ, TxsIcN, TxsIcRS, TxsIcCM, TxsIcH] then
    begin
      SetPos(I, LastPos);
      if (Ct = TxsIcH) and (LastPos = PPreM) then
        for J := I downto A + 1 do
          if Pos(J - 1) <> PPreM then
          begin
            SetPos(I, Pos(J - 1));
            Break;
          end;
    end
    else if Pos(I) <> PSMVD then LastPos := Pos(I);
  end;
  (* post-base consonants own what is before them since the last
     consonant or matra *)
  Last := Base;
  for I := Base + 1 to B - 1 do
    if IsConsonant(I) then
    begin
      for J := Last + 1 to I - 1 do
        if Pos(J) < PSMVD then SetPos(J, Pos(I));
      Last := I;
    end
    else if Cat(I) = TxsIcM then Last := I;
  SortRange(A, B);
  (* the base again; left matras in their order *)
  Base := B;
  Fl := B;
  Ll := B;
  for I := A to B - 1 do
    if Pos(I) = PBaseC then
    begin
      Base := I;
      Break;
    end
    else if Pos(I) = PPreM then
    begin
      if Fl = B then Fl := I;
      Ll := I;
    end;
  if Fl < Ll then
  begin
    (* reversed, then the nuktas etc. after each matra back in order *)
    ReverseRange(Fl, Ll + 1);
    I := Fl;
    for J := Fl to Ll do
      if Cat(J) = TxsIcM then
      begin
        ReverseRange(I, J + 1);
        I := J + 1;
      end;
  end;
  (* masks *)
  for I := A to B - 1 do
    if Pos(I) = PRaToBecomeReph then Run.Mask[I] := Run.Mask[I] or MRphf
    else Break;
  for I := A to Base - 1 do
  begin
    Run.Mask[I] := Run.Mask[I] or MHalf;
    if not Cfg.BlwfPostOnly then Run.Mask[I] := Run.Mask[I] or MBlwf;
  end;
  for I := Base + 1 to B - 1 do Run.Mask[I] := Run.Mask[I] or MBlwf or MAbvf or MPstf;
  (* pre-base-reordering Ra *)
  if (Base + 2 < B) and Gsub.HasFeature(Script, Lang, 'pref') then
    for I := Base + 1 to B - 2 do
      if Gsub.WouldSubstitute(Script, Lang, 'pref', [Run.G[I], Run.G[I + 1]]) then
      begin
        Run.Mask[I] := Run.Mask[I] or MPref;
        Run.Mask[I + 1] := Run.Mask[I + 1] or MPref;
        Break;
      end;
  (* ZWNJ: no half forms before it *)
  for I := A + 1 to B - 1 do
    if IsJoiner(I) then
    begin
      NonJoiner := Cat(I) = TxsIcZWNJ;
      J := I;
      repeat
        Dec(J);
        if NonJoiner then Run.Mask[J] := Run.Mask[J] and not MHalf;
      until (J <= A) or IsConsonant(J);
    end;
end;

function IsWordChar(C: Cardinal): Boolean;
begin
  Result := (C <> 0) and not ((C <= $40) or ((C >= $5B) and (C <= $60)) or ((C >= $7B) and (C <= $BF)) or
    ((C >= $2000) and (C <= $206F)) or (C = $3000) or (C = $0964) or (C = $0965));
end;

procedure TShaper.IndicFinal(A, B: Integer; const Cfg: TIndicConfig);
var
  Base, I, NewPos, OldPos, NewReph: Integer;
  TryPref, Done: Boolean;
begin
  TryPref := Gsub.HasFeature(Script, Lang, 'pref');
  (* the base *)
  Base := A;
  while Base < B do
  begin
    if Pos(Base) >= PBaseC then
    begin
      if TryPref and (Base + 1 < B) then
      begin
        for I := Base + 1 to B - 1 do
          if (Run.Mask[I] and MPref) <> 0 then
          begin
            if not ((Run.Subst[I] and 2) <> 0) then
            begin
              Base := I;
              while (Base < B) and IsHalant(Base) do Inc(Base);
              if Base < B then SetPos(Base, PBaseC);
              TryPref := False;
            end;
            Break;
          end;
        if Base = B then Break;
      end;
      if (A < Base) and (Pos(Base) > PBaseC) then Dec(Base);
      Break;
    end;
    Inc(Base);
  end;
  if (Base = B) and (A < Base) and IsOneOf(Base - 1, [TxsIcZWJ]) then Dec(Base);
  if Base < B then
    while (A < Base) and IsOneOf(Base, [TxsIcN, TxsIcH]) do Dec(Base);
  (* the pre-base matra after the last halant before the base *)
  if (A + 1 < B) and (A < Base) then
  begin
    if Base = B then NewPos := Base - 2 else NewPos := Base - 1;
    if (Script <> 'mlym') and (Script <> 'taml') then
    begin
      Done := False;
      while not Done do
      begin
        Done := True;
        while (NewPos > A) and not IsOneOf(NewPos, [TxsIcM, TxsIcH]) do Dec(NewPos);
        if IsHalant(NewPos) and (Pos(NewPos) <> PPreM) then
        begin
          if (NewPos + 1 < B) and (Cat(NewPos + 1) = TxsIcZWJ) and (NewPos > A) then
          begin
            Dec(NewPos);
            Done := False;
          end;
        end
        else NewPos := A;
      end;
    end;
    if (A < NewPos) and (Pos(NewPos) <> PPreM) then
    begin
      I := NewPos;
      while I > A do
      begin
        if Pos(I - 1) = PPreM then
        begin
          OldPos := I - 1;
          if (OldPos < Base) and (Base <= NewPos) then Dec(Base);
          Move(OldPos, NewPos);
          Dec(NewPos);
        end;
        Dec(I);
      end;
    end;
  end;
  (* the reph *)
  if (A + 1 < B) and (Pos(A) = PRaToBecomeReph) and ((Cat(A) = TxsIcRepha) <> Ligated(A)) then
  begin
    NewReph := -1;
    if Cfg.RephPos <> PAfterPost then
    begin
      (* 2. after the first explicit halant between the reph and the base *)
      I := A + 1;
      while (I < Base) and not IsHalant(I) do Inc(I);
      if (I < Base) and IsHalant(I) then
      begin
        if (I + 1 < Base) and IsJoiner(I + 1) then Inc(I);
        NewReph := I;
      end;
      (* 3. after the main consonant *)
      if (NewReph < 0) and (Cfg.RephPos = PAfterMain) then
      begin
        I := Base;
        while (I + 1 < B) and (Pos(I + 1) <= PAfterMain) do Inc(I);
        if I < B then NewReph := I;
      end;
      (* 4. before the post-base consonants *)
      if (NewReph < 0) and (Cfg.RephPos = PAfterSub) then
      begin
        I := Base;
        while (I + 1 < B) and not (Pos(I + 1) in [PPostC, PAfterPost, PSMVD]) do Inc(I);
        if I < B then NewReph := I;
      end;
    end;
    if NewReph < 0 then
    begin
      (* 5. as step 2 *)
      I := A + 1;
      while (I < Base) and not IsHalant(I) do Inc(I);
      if (I < Base) and IsHalant(I) then
      begin
        if (I + 1 < Base) and IsJoiner(I + 1) then Inc(I);
        NewReph := I;
      end;
    end;
    if NewReph < 0 then
    begin
      (* 6. the end of the syllable, before the syllable modifiers *)
      I := B - 1;
      while (I > A) and (Pos(I) = PSMVD) do Dec(I);
      if IsHalant(I) then
      begin
        OldPos := I;
        for NewPos := Base + 1 to OldPos - 1 do
          if Cat(NewPos) = TxsIcM then Dec(I);
      end;
      NewReph := I;
    end;
    Move(A, NewReph);
    if (A < Base) and (Base <= NewReph) then Dec(Base);
  end;
  (* pre-base-reordering consonants *)
  if TryPref and (Base + 1 < B) then
    for I := Base + 1 to B - 1 do
      if (Run.Mask[I] and MPref) <> 0 then
      begin
        if Run.Subst[I] <> 0 then
        begin
          NewPos := Base;
          if (Script <> 'mlym') and (Script <> 'taml') then
            while (NewPos > A) and not IsOneOf(NewPos - 1, [TxsIcM, TxsIcH]) do Dec(NewPos);
          if (NewPos > A) and IsHalant(NewPos - 1) then
            if (NewPos < B) and IsJoiner(NewPos) then Inc(NewPos);
          Move(I, NewPos);
          if (NewPos <= Base) and (Base < I) then Inc(Base);
        end;
        Break;
      end;
  (* init on a word-initial pre-base matra *)
  if Pos(A) = PPreM then
  begin
    if A = 0 then
    begin
      if not IsWordChar(Before) then Run.Mask[A] := Run.Mask[A] or MInit;
    end
    else if not IsWordChar(Orig[Min(Max(Run.Cl[A - 1], 0), High(Orig))]) then
      Run.Mask[A] := Run.Mask[A] or MInit;
  end;
end;

procedure TShaper.ShapeIndic;
var
  Cfg: TIndicConfig;
  S, A, B, NS: Integer;
  Feats: array[0..10] of string;
  K: Integer;
begin
  Cfg := IndicConfig(Script);
  IndicSyllables;
  Stage('locl ccmp', [], True);
  NS := Run.Syl[High(Run.Syl)] + 1;
  for S := 0 to NS - 1 do
  begin
    SyllableBounds(S, A, B);
    if (A >= 0) and ((Run.Aux[A] and (1 shl 24)) <> 0) then IndicInitial(A, B, Cfg);
  end;
  Feats[0] := 'nukt';
  Feats[1] := 'akhn';
  Feats[2] := 'rphf';
  Feats[3] := 'rkrf';
  Feats[4] := 'pref';
  Feats[5] := 'blwf';
  Feats[6] := 'abvf';
  Feats[7] := 'half';
  Feats[8] := 'pstf';
  Feats[9] := 'vatu';
  Feats[10] := 'cjct';
  for K := 0 to 10 do
    case K of
      2: Stage(Feats[K], [MRphf], True);
      4: Stage(Feats[K], [MPref], True);
      5: Stage(Feats[K], [MBlwf], True);
      6: Stage(Feats[K], [MAbvf], True);
      7: Stage(Feats[K], [MHalf], True);
      8: Stage(Feats[K], [MPstf], True);
    else
      Stage(Feats[K], [], True);
    end;
  for S := 0 to NS - 1 do
  begin
    SyllableBounds(S, A, B);
    if (A >= 0) and ((Run.Aux[A] and (1 shl 24)) <> 0) then IndicFinal(A, B, Cfg);
  end;
  Stage(Trim('init pres abvs blws psts haln calt rclt' + LigaFeats(Flags)), [MInit, -1, -1, -1, -1, -1], True);
end;

(* ---- Khmer ---- *)

function KhmerCat(C: Cardinal; RawCat, RawPos: Integer): Integer;
begin
  Result := RawCat;
  case C of
    $179A: Result := TxsIcRa;
    $17CC, $17C9, $17CA: Result := TxsIcRobatic;
    $17C6, $17CB, $17CD, $17CE, $17CF, $17D0, $17D1: Result := TxsIcVAbv;
    $17C7, $17C8: Result := TxsIcVPst;
    $17D2: Result := TxsIcH;
    $17DD: Result := TxsIcVAbv;
  else
    if RawCat = TxsIcM then
      case RawPos of
        1: Result := TxsIcVPre;
        3: Result := TxsIcVAbv;
        4: Result := TxsIcVBlw;
      else
        Result := TxsIcVPst;
      end;
  end;
end;

procedure TShaper.ShapeKhmer;
var
  I, J, S, A, B, NS, Coengs: Integer;
begin
  for I := 0 to High(Run.G) do
    SetCat(I, KhmerCat(Codes[Min(I, High(Codes))], Cat(I), (Run.Aux[I] shr 16) and 7));
  (* syllables: a base, then coeng + consonant pairs and marks *)
  S := 0;
  I := 0;
  while I < Length(Run.G) do
  begin
    Run.Syl[I] := S;
    J := I + 1;
    if Cat(I) in [TxsIcC, TxsIcRa, TxsIcV, TxsIcPlaceholder, TxsIcDotted] then
      while J < Length(Run.G) do
      begin
        if (Cat(J) = TxsIcH) and (J + 1 < Length(Run.G)) and (Cat(J + 1) in [TxsIcC, TxsIcRa, TxsIcV]) then
        begin
          Run.Syl[J] := S;
          Run.Syl[J + 1] := S;
          Inc(J, 2);
        end
        else if Cat(J) in [TxsIcVPre, TxsIcVAbv, TxsIcVBlw, TxsIcVPst, TxsIcRobatic, TxsIcN, TxsIcSM, TxsIcA,
          TxsIcZWJ, TxsIcZWNJ, TxsIcH, TxsIcM] then
        begin
          Run.Syl[J] := S;
          Inc(J);
        end
        else Break;
      end;
    I := J;
    Inc(S);
  end;
  NS := S;
  for S := 0 to NS - 1 do
  begin
    SyllableBounds(S, A, B);
    if A < 0 then Continue;
    for I := A + 1 to B - 1 do Run.Mask[I] := Run.Mask[I] or MBlwf or MAbvf or MPstf;
    Coengs := 0;
    I := A + 1;
    while I < B do
    begin
      if (Cat(I) = TxsIcH) and (Coengs <= 2) and (I + 1 < B) then
      begin
        Inc(Coengs);
        if Cat(I + 1) = TxsIcRa then
        begin
          Run.Mask[I] := Run.Mask[I] or MPref;
          Run.Mask[I + 1] := Run.Mask[I + 1] or MPref;
          Move(I, A);
          Move(I + 1, A + 1);
          for J := I + 2 to B - 1 do Run.Mask[J] := Run.Mask[J] or MCfar;
          Coengs := 2;
        end;
      end
      else if Cat(I) = TxsIcVPre then Move(I, A);
      Inc(I);
    end;
  end;
  Stage('locl ccmp pref blwf abvf pstf cfar', [-1, -1, MPref, MBlwf, MAbvf, MPstf, MCfar], True);
  Stage(Trim('pres abvs blws psts calt rclt' + LigaFeats(Flags)), [], True);
end;

(* ---- Myanmar ---- *)

function MyanmarCat(C: Cardinal; RawCat, RawPos: Integer): Integer;
begin
  Result := RawCat;
  case C of
    $1004, $101B, $105A: Result := TxsIcRa;
    $103A: Result := TxsIcAsat;
    $1039: Result := TxsIcH;
    $103C: Result := TxsIcMedRa;
    $1031, $1084: Result := TxsIcVPre;
    $FE00..$FE0F: Result := TxsIcVS;
  else
    if RawCat = TxsIcM then
      case RawPos of
        1: Result := TxsIcVPre;
        3: Result := TxsIcVAbv;
        4: Result := TxsIcVBlw;
      else
        Result := TxsIcVPst;
      end
    else if RawCat = TxsIcCM then
    begin
      if RawPos = 4 then Result := TxsIcVBlw else Result := TxsIcCM;
    end;
  end;
end;

procedure TShaper.ShapeMyanmar;
var
  I, J, S, A, B, NS, Base, Lim, P: Integer;
  HasReph: Boolean;
begin
  for I := 0 to High(Run.G) do
    SetCat(I, MyanmarCat(Codes[Min(I, High(Codes))], Cat(I), (Run.Aux[I] shr 16) and 7));
  (* syllables: (kinzi) a base, then stacked consonants and marks *)
  S := 0;
  I := 0;
  while I < Length(Run.G) do
  begin
    J := I;
    if (Cat(J) = TxsIcRa) and (Cat(J + 1) = TxsIcAsat) and (Cat(J + 2) = TxsIcH) and
      (Cat(J + 3) in [TxsIcC, TxsIcRa, TxsIcV]) then Inc(J, 3);
    Inc(J);
    if Cat(J - 1) in [TxsIcC, TxsIcRa, TxsIcV, TxsIcPlaceholder, TxsIcDotted] then
      while J < Length(Run.G) do
      begin
        if (Cat(J) = TxsIcH) and (J + 1 < Length(Run.G)) and (Cat(J + 1) in [TxsIcC, TxsIcRa, TxsIcV]) then Inc(J, 2)
        else if Cat(J) in [TxsIcVPre, TxsIcVAbv, TxsIcVBlw, TxsIcVPst, TxsIcN, TxsIcSM, TxsIcA, TxsIcZWJ,
          TxsIcZWNJ, TxsIcH, TxsIcM, TxsIcAsat, TxsIcMedRa, TxsIcCM, TxsIcVS] then Inc(J)
        else Break;
      end;
    for P := I to J - 1 do Run.Syl[P] := S;
    I := J;
    Inc(S);
  end;
  NS := S;
  for S := 0 to NS - 1 do
  begin
    SyllableBounds(S, A, B);
    if (A < 0) or not (Cat(A) in [TxsIcC, TxsIcRa, TxsIcV, TxsIcPlaceholder, TxsIcDotted]) then Continue;
    Base := B;
    HasReph := False;
    Lim := A;
    if (A + 3 <= B) and (Cat(A) = TxsIcRa) and (Cat(A + 1) = TxsIcAsat) and (Cat(A + 2) = TxsIcH) then
    begin
      Inc(Lim, 3);
      Base := A;
      HasReph := True;
    end;
    if not HasReph then Base := Lim;
    for I := Lim to B - 1 do
      if Cat(I) in [TxsIcC, TxsIcRa, TxsIcV, TxsIcPlaceholder, TxsIcDotted] then
      begin
        Base := I;
        Break;
      end;
    I := A;
    if HasReph then
      while I < A + 3 do
      begin
        SetPos(I, PAfterMain);
        Inc(I);
      end;
    while I < Base do
    begin
      SetPos(I, PPreC);
      Inc(I);
    end;
    if I < B then
    begin
      SetPos(I, PBaseC);
      Inc(I);
    end;
    P := PAfterMain;
    while I < B do
    begin
      if Cat(I) = TxsIcMedRa then SetPos(I, PPreC)
      else if Cat(I) = TxsIcVPre then SetPos(I, PPreM)
      else if Cat(I) = TxsIcVS then SetPos(I, Pos(I - 1))
      else if (P = PAfterMain) and (Cat(I) = TxsIcVBlw) then
      begin
        P := PBelowC;
        SetPos(I, P);
      end
      else if (P = PBelowC) and (Cat(I) = TxsIcA) then SetPos(I, PBeforeSub)
      else if (P = PBelowC) and (Cat(I) = TxsIcVBlw) then SetPos(I, P)
      else if (P = PBelowC) and (Cat(I) <> TxsIcA) then
      begin
        P := PAfterSub;
        SetPos(I, P);
      end
      else SetPos(I, P);
      Inc(I);
    end;
    SortRange(A, B);
  end;
  Stage('locl ccmp', [], True);
  Stage('rphf', [], True);
  Stage('pref', [], True);
  Stage('blwf', [], True);
  Stage('pstf', [], True);
  Stage(Trim('pres abvs blws psts calt rclt' + LigaFeats(Flags)), [], True);
end;

(* ---- positioning and clusters ---- *)

function IsDefaultIgnorable(C: Cardinal): Boolean;
begin
  Result := (C = $00AD) or (C = $034F) or (C = $061C) or ((C >= $115F) and (C <= $1160)) or
    ((C >= $17B4) and (C <= $17B5)) or ((C >= $180B) and (C <= $180F)) or ((C >= $200B) and (C <= $200F)) or
    ((C >= $202A) and (C <= $202E)) or ((C >= $2060) and (C <= $206F)) or ((C >= $FE00) and (C <= $FE0F)) or
    (C = $FEFF) or ((C >= $E0000) and (C <= $E0FFF));
end;

function TShaper.Position(out Glyphs: TTxsGlyphArray): Boolean;
var
  N, I, Zero, Sh: Integer;
  Mk, Cl, Pm: TOtIntArray;
  P: TOtPosArray;
  OldF: string;
  HasGdef: Boolean;
begin
  N := Length(Run.G);
  SetLength(Glyphs, N);
  SetLength(Mk, N);
  HasGdef := Gsub.GdefIsMark(0) >= 0;
  for I := 0 to N - 1 do
  begin
    if HasGdef then Mk[I] := Gsub.GdefIsMark(Run.G[I]) else Mk[I] := Run.Mk[I];
  end;
  OldF := Ot.Features;
  if (Flags and TxsKern) <> 0 then Ot.Features := OtAllGposFeatures
  else Ot.Features := 'mark mkmk curs dist abvm blwm';
  try
    Result := Ot.PositionLig(Run.G, Run.Mk, Run.Comp, Script, Lang, P);
  finally
    Ot.Features := OldF;
  end;
  Sh := TxsShaperOf(Script);
  if Sh in [TxsIndic, TxsKhmer] then Zero := 0 else Zero := 1;
  (* clusters: syllables for the syllabic scripts, else the sources;
     merged so that they never overlap *)
  SetLength(Cl, N);
  for I := 0 to N - 1 do
    if Sh in [TxsIndic, TxsKhmer, TxsMyanmar] then Cl[I] := SylStart[Run.Syl[I]]
    else Cl[I] := Run.Cl[I];
  SetLength(Pm, N);
  for I := 0 to N - 1 do
  begin
    Pm[I] := Cl[I];
    if (I > 0) and (Pm[I - 1] > Pm[I]) then Pm[I] := Pm[I - 1];
  end;
  (* suffix minimum backwards: a group starts where the maximum before is
     below the minimum after *)
  for I := N - 2 downto 0 do
    if Cl[I + 1] < Cl[I] then Cl[I] := Cl[I + 1];
  for I := 0 to N - 1 do
  begin
    Glyphs[I].Gid := Run.G[I];
    Glyphs[I].Mark := Mk[I] <> 0;
    Glyphs[I].LigComp := Run.Comp[I];
    Glyphs[I].XAdv := Ot.GlyphAdvance(Run.G[I]);
    if (Zero > 0) and Glyphs[I].Mark then Glyphs[I].XAdv := 0;
    Glyphs[I].XOff := 0;
    Glyphs[I].YOff := 0;
    if Result and (I <= High(P)) then
    begin
      Glyphs[I].XAdv := Glyphs[I].XAdv + P[I].XAdv;
      Glyphs[I].XOff := P[I].XPlace;
      Glyphs[I].YOff := P[I].YPlace;
    end;
  end;
  (* default ignorables (ZWJ, ZWNJ, variation selectors ...) left over are
     hidden: the space glyph without advance, as HarfBuzz hides them *)
  for I := 0 to N - 1 do
    if (Run.Subst[I] = 0) and (Run.Cl[I] >= 0) and (Run.Cl[I] <= High(Orig)) and IsDefaultIgnorable(Orig[Run.Cl[I]]) and
      (Ot.GlyphOf($20) > 0) then
    begin
      Glyphs[I].Gid := Ot.GlyphOf($20);
      Glyphs[I].XAdv := 0;
      Glyphs[I].XOff := 0;
      Glyphs[I].YOff := 0;
    end;
  (* the group's first source: the minimum of the group *)
  I := 0;
  while I < N do
  begin
    Glyphs[I].Cluster := Cl[I];
    if (I > 0) and (Pm[I - 1] >= Cl[I]) then Glyphs[I].Cluster := Glyphs[I - 1].Cluster;
    Inc(I);
  end;
  Result := True;
end;

function TxsShape(Gsub: TOtGsub; Ot: TOtKern; const Codes: TOtCardArray; Before, After: Cardinal;
  const Script, Lang: string; Flags: Integer; out Glyphs: TTxsGlyphArray): Boolean;
var
  S: TShaper;
  I, NS: Integer;
begin
  SetLength(Glyphs, 0);
  Result := False;
  if (Gsub = nil) or (Ot = nil) or (Length(Codes) = 0) then Exit;
  S := TShaper.Create;
  try
    S.Gsub := Gsub;
    S.Ot := Ot;
    S.Script := Script;
    S.Lang := Lang;
    S.Flags := Flags;
    S.Before := Before;
    S.After := After;
    S.Codes := Copy(Codes, 0, Length(Codes));
    S.Orig := Copy(Codes, 0, Length(Codes));
    S.Normalize;
    S.MapGlyphs;
    case TxsShaperOf(Script) of
      TxsArabic: S.ShapeArabic;
      TxsIndic: S.ShapeIndic;
      TxsKhmer: S.ShapeKhmer;
      TxsMyanmar: S.ShapeMyanmar;
      TxsThai: S.ShapeThai;
    else
      S.ShapeDefault;
    end;
    (* the first source of each syllable *)
    NS := 0;
    for I := 0 to High(S.Run.Syl) do NS := Max(NS, S.Run.Syl[I] + 1);
    SetLength(S.SylStart, NS);
    for I := 0 to NS - 1 do S.SylStart[I] := MaxInt;
    for I := 0 to High(S.Run.Syl) do
      S.SylStart[S.Run.Syl[I]] := Min(S.SylStart[S.Run.Syl[I]], S.Run.Cl[I]);
    Result := S.Position(Glyphs);
  finally
    S.Free;
  end;
end;

end.
