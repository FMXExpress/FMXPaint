unit ImgTextBidi;

(*
  FMXPaint - right-to-left text for live text objects (ImgTextLayer):

    - the Unicode Bidirectional Algorithm (UAX #9, the whole of it as of
      Unicode 18): paragraphs (P1, also at separators inside the text),
      the paragraph level (P2, P3, skipping isolates), the explicit
      embeddings, overrides and isolates (X1 - X10: LRE, RLE, LRO, RLO,
      PDF, LRI, RLI, FSI, PDI, the depth limit of 125 and the overflow
      counters), isolating run sequences, the weak types (W1 - W7), the
      paired brackets (N0, with the canonical equivalents of the angle
      brackets), the neutral types (N1, N2), the implicit levels (I1,
      I2), the line rules L1 (separators, and white space and isolate
      formatters before them and at the end of the line) and L2 (the
      visual order). It passes every case of Unicode's BidiTest.txt and
      BidiCharacterTest.txt (TestTextPlus, FMX_BIDI_TEST and
      FMX_BIDI_CHAR_TEST). The character classes, mirrored glyphs and
      paired brackets come from tables generated from the Unicode
      Character Database (ImgTextBidiData.inc).
    - mirrored glyphs in right-to-left runs (L4, Bidi_Mirroring_Glyph);
    - Arabic shaping: each letter takes its isolated, initial, medial or
      final presentation form (U+FB50 - U+FEFF) from its neighbours'
      joining types, and lam + alef make the lam-alef ligatures. Fonts
      that lack the presentation forms draw them as missing glyphs; the
      platform shaper is not used for Arabic.
    - clusters: combining marks stay with their base character, and
      characters of the scripts that need a shaping engine (Indic,
      Thai, Lao, Tibetan, Myanmar, Khmer, Sinhala) are grouped into
      words that the rasterizer shapes as a whole when it can
      (TTxRasterizer.ShapesClusters); otherwise they are drawn one by one.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math;

type
  TBidiClass = (bcL, bcR, bcAL, bcEN, bcES, bcET, bcAN, bcCS, bcNSM, bcBN, bcB, bcS, bcWS, bcON,
    bcLRE, bcLRO, bcRLE, bcRLO, bcPDF, bcLRI, bcRLI, bcFSI, bcPDI);
  TBidiClassArray = array of TBidiClass;
  TBidiLevelArray = array of Byte;
  TBidiIntArray = array of Integer;

const
  (* the deepest explicit level (BD2) *)
  BidiMaxDepth = 125;

(* the bidi class of a code point *)
function BidiClassOf(C: Cardinal): TBidiClass;
(* the classes of the UTF-16 units of S (both halves of a surrogate pair
   get the pair's class) *)
procedure BidiClasses(const S: UnicodeString; out Cls: TBidiClassArray);
(* P2 / P3: 1 when the first strong character (outside isolates) of the
   first paragraph is R or AL, 0 when it is L, Default when there is none *)
function BidiParagraphLevel(const S: UnicodeString; Default: Integer = 0): Integer;
(* the resolved embedding level of every UTF-16 unit of S. S may hold
   several paragraphs (P1: they end after each paragraph separator, class
   B); ParaLevel 0 / 1 for all of them, or -1 to find each one's (P2,
   P3). ResolvedParaLevel is the first paragraph's. The units the
   algorithm removes (X9: BN and the embedding / override controls) take
   the level of the unit before them. Rules L1 / L2 are applied per line
   by BidiLineLevels / BidiVisualOrder. *)
procedure BidiResolve(const S: UnicodeString; ParaLevel: Integer; out Levels: TBidiLevelArray;
  out ResolvedParaLevel: Integer); overload;
(* the same, with the paragraph level of every unit *)
procedure BidiResolve(const S: UnicodeString; ParaLevel: Integer; out Levels: TBidiLevelArray;
  out ParaLevels: TBidiLevelArray); overload;
(* L1 for the line [Start, Stop) of the paragraph: segment and paragraph
   separators, and the white space, isolate formatters and removed
   characters before them and at the end of the line take the paragraph
   level. Levels is changed in place for that range. *)
procedure BidiLineLevels(const S: UnicodeString; var Levels: TBidiLevelArray; Start, Stop,
  ParaLevel: Integer); overload;
(* the same with a paragraph level per unit (from BidiResolve) *)
procedure BidiLineLevels(const S: UnicodeString; var Levels: TBidiLevelArray; Start, Stop: Integer;
  const ParaLevels: TBidiLevelArray); overload;
(* L2: the visual order of the items with Levels (Order[visual] = logical) *)
procedure BidiVisualOrder(const Levels: TBidiLevelArray; out Order: TBidiIntArray);
(* L4: the mirrored character (Bidi_Mirroring_Glyph), or C itself *)
function BidiMirror(C: Cardinal): Cardinal;
(* True when S needs any bidi processing (has R, AL or AN characters or
   right-to-left embeddings, overrides or isolates) *)
function BidiNeeded(const S: UnicodeString): Boolean;
(* True for the classes rule X9 removes (BN, LRE, RLE, LRO, RLO, PDF) *)
function BidiRemovedByX9(C: TBidiClass): Boolean;
(* the Unicode version of the tables *)
function BidiDataVersion: string;

(* Arabic shaping of the paragraph S: Shaped has S's length; each unit is
   the presentation form to draw, #0 for the alef that a lam-alef
   ligature at the position before it swallowed. Characters that are
   not Arabic letters are copied. *)
function ArabicShape(const S: UnicodeString): UnicodeString;
function IsArabicLetter(C: Cardinal): Boolean;

(* combining marks (drawn with the character before them), joiners and
   variation selectors *)
function IsCombiningMark(C: Cardinal): Boolean;
(* the scripts grouped into clusters for a platform shaper *)
function IsComplexScript(C: Cardinal): Boolean;


implementation

type
  TBidiRange = record
    Lo, Hi: Cardinal;
    Cls: TBidiClass;
  end;
  TBidiPair = record
    C, P: Cardinal;
  end;
  TBidiBracket = record
    C, P: Cardinal;
    Open: Boolean;
  end;
  TBidiCpArray = array of Cardinal;

{$I ImgTextBidiData.inc}

function BidiDataVersion: string;
begin
  Result := BidiUnicodeVersion;
end;

function BidiClassOf(C: Cardinal): TBidiClass;
var
  Lo, Hi, Mid: Integer;
begin
  Lo := 0;
  Hi := High(BidiRanges);
  while Lo <= Hi do
  begin
    Mid := (Lo + Hi) div 2;
    if C < BidiRanges[Mid].Lo then Hi := Mid - 1
    else if C > BidiRanges[Mid].Hi then Lo := Mid + 1
    else
    begin
      Result := BidiRanges[Mid].Cls;
      Exit;
    end;
  end;
  Result := bcL;
end;

function BidiRemovedByX9(C: TBidiClass): Boolean;
begin
  Result := C in [bcBN, bcLRE, bcRLE, bcLRO, bcRLO, bcPDF];
end;

function CodeAt(const S: UnicodeString; I: Integer): Cardinal;
var
  C, D: Cardinal;
begin
  C := Ord(S[I]);
  if (C >= $D800) and (C <= $DBFF) and (I < Length(S)) then
  begin
    D := Ord(S[I + 1]);
    if (D >= $DC00) and (D <= $DFFF) then
    begin
      Result := $10000 + ((C - $D800) shl 10) + (D - $DC00);
      Exit;
    end;
  end;
  Result := C;
end;

procedure BidiClasses(const S: UnicodeString; out Cls: TBidiClassArray);
var
  I, N: Integer;
  C: Cardinal;
begin
  N := Length(S);
  SetLength(Cls, N);
  I := 1;
  while I <= N do
  begin
    C := CodeAt(S, I);
    Cls[I - 1] := BidiClassOf(C);
    if C > $FFFF then
    begin
      Cls[I] := Cls[I - 1];
      Inc(I, 2);
    end
    else Inc(I);
  end;
end;

(* the code points of S, their classes and the unit each starts at *)
procedure ToCodes(const S: UnicodeString; out Cp: TBidiCpArray; out Cls: TBidiClassArray;
  out UnitOf: TBidiIntArray);
var
  I, N, M: Integer;
  C: Cardinal;
begin
  N := Length(S);
  SetLength(Cp, N);
  SetLength(Cls, N);
  SetLength(UnitOf, N);
  M := 0;
  I := 1;
  while I <= N do
  begin
    C := CodeAt(S, I);
    Cp[M] := C;
    Cls[M] := BidiClassOf(C);
    UnitOf[M] := I - 1;
    Inc(M);
    if C > $FFFF then Inc(I, 2) else Inc(I);
  end;
  SetLength(Cp, M);
  SetLength(Cls, M);
  SetLength(UnitOf, M);
end;

function IsIsolateInit(C: TBidiClass): Boolean;
begin
  Result := C in [bcLRI, bcRLI, bcFSI];
end;

(* BD9: the matching PDI of every isolate initiator of [P0, P1) (-1 =
   none) and the initiator of every matched PDI *)
procedure MatchIsolates(const Cls: TBidiClassArray; P0, P1: Integer; var MatchPdi, MatchInit: TBidiIntArray);
var
  Stack: TBidiIntArray;
  Sp, I: Integer;
begin
  SetLength(Stack, P1 - P0 + 1);
  Sp := 0;
  for I := P0 to P1 - 1 do
  begin
    MatchPdi[I] := -1;
    MatchInit[I] := -1;
    if IsIsolateInit(Cls[I]) then
    begin
      Stack[Sp] := I;
      Inc(Sp);
    end
    else if (Cls[I] = bcPDI) and (Sp > 0) then
    begin
      Dec(Sp);
      MatchPdi[Stack[Sp]] := I;
      MatchInit[I] := Stack[Sp];
    end;
  end;
end;

(* P2, P3 over [A, B): 0 / 1, or -1 when there is no strong character
   outside isolates *)
function FirstStrong(const Cls: TBidiClassArray; const MatchPdi: TBidiIntArray; A, B: Integer): Integer;
var
  I: Integer;
begin
  Result := -1;
  I := A;
  while I < B do
  begin
    case Cls[I] of
      bcL:
        begin
          Result := 0;
          Exit;
        end;
      bcR, bcAL:
        begin
          Result := 1;
          Exit;
        end;
      bcB: Exit;
      bcLRI, bcRLI, bcFSI:
        begin
          if MatchPdi[I] < 0 then Exit;
          I := MatchPdi[I];
        end;
    end;
    Inc(I);
  end;
end;

function BidiParagraphLevel(const S: UnicodeString; Default: Integer): Integer;
var
  Cp: TBidiCpArray;
  Cls: TBidiClassArray;
  UnitOf, MP, MI: TBidiIntArray;
  N: Integer;
begin
  ToCodes(S, Cp, Cls, UnitOf);
  N := Length(Cls);
  SetLength(MP, N);
  SetLength(MI, N);
  MatchIsolates(Cls, 0, N, MP, MI);
  Result := FirstStrong(Cls, MP, 0, N);
  if Result < 0 then Result := Default;
end;

function BidiNeeded(const S: UnicodeString): Boolean;
var
  Cls: TBidiClassArray;
  I: Integer;
begin
  BidiClasses(S, Cls);
  Result := False;
  for I := 0 to High(Cls) do
    if Cls[I] in [bcR, bcAL, bcAN, bcRLE, bcRLO, bcRLI] then
    begin
      Result := True;
      Exit;
    end;
end;

(* N0: the paired bracket of C (canonical equivalents folded), 0 = none *)
function BracketOf(C: Cardinal; out Open: Boolean; out Pair: Cardinal): Boolean;
var
  Lo, Hi, Mid: Integer;
begin
  Lo := 0;
  Hi := High(BidiBrackets);
  Result := False;
  Open := False;
  Pair := 0;
  while Lo <= Hi do
  begin
    Mid := (Lo + Hi) div 2;
    if C < BidiBrackets[Mid].C then Hi := Mid - 1
    else if C > BidiBrackets[Mid].C then Lo := Mid + 1
    else
    begin
      Open := BidiBrackets[Mid].Open;
      Pair := BidiBrackets[Mid].P;
      Result := True;
      Exit;
    end;
  end;
end;

function FoldBracket(C: Cardinal): Cardinal;
begin
  (* U+2329 / U+232A are canonically equivalent to U+3008 / U+3009 *)
  if C = $2329 then Result := $3008
  else if C = $232A then Result := $3009
  else Result := C;
end;

(* L, or R for R / EN / AN; bcON for the rest *)
function StrongDirOf(C: TBidiClass): TBidiClass;
begin
  case C of
    bcL: Result := bcL;
    bcR, bcAL, bcEN, bcAN: Result := bcR;
  else
    Result := bcON;
  end;
end;

function IsNI(C: TBidiClass): Boolean;
begin
  Result := C in [bcB, bcS, bcWS, bcON, bcLRI, bcRLI, bcFSI, bcPDI];
end;

function DirOfLevel(L: Integer): TBidiClass;
begin
  if Odd(L) then Result := bcR else Result := bcL;
end;

(* W1 - W7, N0 - N2, I1 - I2 on one isolating run sequence: the code
   point indexes Idx (in order), level Lvl, sos and eos *)
procedure ResolveSequence(const Cp: TBidiCpArray; const Orig: TBidiClassArray; var T: TBidiClassArray;
  var Lev: TBidiLevelArray; const Idx: TBidiIntArray; M, Lvl: Integer; Sos, Eos: TBidiClass);
const
  MaxPairs = 63;
type
  TOpener = record
    Br: Cardinal;
    Pos: Integer;
  end;
var
  Ty: TBidiClassArray;
  I, J, K, NP, Sp: Integer;
  Prev, LastStrong, Lead, Trail, E, D, Ctx: TBidiClass;
  Stack: array[0..MaxPairs - 1] of TOpener;
  PO, PC: TBidiIntArray;
  Open, FoundE, FoundO, Full: Boolean;
  Pair: Cardinal;
begin
  SetLength(Ty, M);
  for I := 0 to M - 1 do Ty[I] := T[Idx[I]];
  (* W1 *)
  Prev := Sos;
  for I := 0 to M - 1 do
  begin
    if Ty[I] = bcNSM then
    begin
      if Prev in [bcLRI, bcRLI, bcFSI, bcPDI] then Ty[I] := bcON
      else Ty[I] := Prev;
    end;
    Prev := Ty[I];
  end;
  (* W2 *)
  LastStrong := Sos;
  for I := 0 to M - 1 do
  begin
    if Ty[I] in [bcL, bcR, bcAL] then LastStrong := Ty[I]
    else if (Ty[I] = bcEN) and (LastStrong = bcAL) then Ty[I] := bcAN;
  end;
  (* W3 *)
  for I := 0 to M - 1 do
    if Ty[I] = bcAL then Ty[I] := bcR;
  (* W4 *)
  for I := 1 to M - 2 do
  begin
    if (Ty[I] = bcES) and (Ty[I - 1] = bcEN) and (Ty[I + 1] = bcEN) then Ty[I] := bcEN
    else if (Ty[I] = bcCS) and (Ty[I - 1] = bcEN) and (Ty[I + 1] = bcEN) then Ty[I] := bcEN
    else if (Ty[I] = bcCS) and (Ty[I - 1] = bcAN) and (Ty[I + 1] = bcAN) then Ty[I] := bcAN;
  end;
  (* W5 *)
  I := 0;
  while I < M do
  begin
    if Ty[I] = bcET then
    begin
      J := I;
      while (J < M) and (Ty[J] = bcET) do Inc(J);
      if ((I > 0) and (Ty[I - 1] = bcEN)) or ((J < M) and (Ty[J] = bcEN)) then
        for K := I to J - 1 do Ty[K] := bcEN;
      I := J;
    end
    else Inc(I);
  end;
  (* W6 *)
  for I := 0 to M - 1 do
    if Ty[I] in [bcES, bcET, bcCS] then Ty[I] := bcON;
  (* W7 *)
  LastStrong := Sos;
  for I := 0 to M - 1 do
  begin
    if Ty[I] in [bcL, bcR] then LastStrong := Ty[I]
    else if (Ty[I] = bcEN) and (LastStrong = bcL) then Ty[I] := bcL;
  end;
  E := DirOfLevel(Lvl);
  (* N0: BD16, the bracket pairs *)
  SetLength(PO, M);
  SetLength(PC, M);
  NP := 0;
  Sp := 0;
  Full := False;
  for I := 0 to M - 1 do
  begin
    if Full then Break;
    if Ty[I] <> bcON then Continue;
    if not BracketOf(Cp[Idx[I]], Open, Pair) then Continue;
    if Open then
    begin
      if Sp = MaxPairs then
      begin
        Full := True;
        Continue;
      end;
      Stack[Sp].Br := FoldBracket(Pair);
      Stack[Sp].Pos := I;
      Inc(Sp);
    end
    else
      for J := Sp - 1 downto 0 do
        if Stack[J].Br = FoldBracket(Cp[Idx[I]]) then
        begin
          PO[NP] := Stack[J].Pos;
          PC[NP] := I;
          Inc(NP);
          Sp := J;
          Break;
        end;
  end;
  (* sort the pairs by their opening bracket (insertion sort) *)
  for I := 1 to NP - 1 do
  begin
    J := I;
    while (J > 0) and (PO[J - 1] > PO[J]) do
    begin
      K := PO[J]; PO[J] := PO[J - 1]; PO[J - 1] := K;
      K := PC[J]; PC[J] := PC[J - 1]; PC[J - 1] := K;
      Dec(J);
    end;
  end;
  for I := 0 to NP - 1 do
  begin
    FoundE := False;
    FoundO := False;
    for K := PO[I] + 1 to PC[I] - 1 do
    begin
      D := StrongDirOf(Ty[K]);
      if D = bcON then Continue;
      if D = E then
      begin
        FoundE := True;
        Break;
      end;
      FoundO := True;
    end;
    if FoundE then D := E
    else if FoundO then
    begin
      Ctx := Sos;
      for K := PO[I] - 1 downto 0 do
      begin
        D := StrongDirOf(Ty[K]);
        if D <> bcON then
        begin
          Ctx := D;
          Break;
        end;
      end;
      if Ctx <> E then D := Ctx else D := E;
    end
    else Continue;
    Ty[PO[I]] := D;
    Ty[PC[I]] := D;
    (* the marks that followed a bracket take its type *)
    K := PO[I] + 1;
    while (K < M) and (Orig[Idx[K]] = bcNSM) do
    begin
      Ty[K] := D;
      Inc(K);
    end;
    K := PC[I] + 1;
    while (K < M) and (Orig[Idx[K]] = bcNSM) do
    begin
      Ty[K] := D;
      Inc(K);
    end;
  end;
  (* N1, N2 *)
  I := 0;
  while I < M do
  begin
    if IsNI(Ty[I]) then
    begin
      J := I;
      while (J < M) and IsNI(Ty[J]) do Inc(J);
      if I > 0 then Lead := StrongDirOf(Ty[I - 1]) else Lead := Sos;
      if J < M then Trail := StrongDirOf(Ty[J]) else Trail := Eos;
      for K := I to J - 1 do
        if Lead = Trail then Ty[K] := Lead else Ty[K] := E;
      I := J;
    end
    else Inc(I);
  end;
  (* I1, I2 *)
  for I := 0 to M - 1 do
  begin
    J := Lvl;
    if not Odd(Lvl) then
    begin
      if Ty[I] = bcR then J := Lvl + 1
      else if Ty[I] in [bcAN, bcEN] then J := Lvl + 2;
    end
    else if Ty[I] in [bcL, bcEN, bcAN] then J := Lvl + 1;
    Lev[Idx[I]] := J;
    T[Idx[I]] := Ty[I];
  end;
end;

(* one paragraph [P0, P1) of the code points: X1 - I2; MP / MI are
   the isolate matches (MatchIsolates) *)
procedure ResolveParagraph(const Cp: TBidiCpArray; const Orig: TBidiClassArray; var Lev: TBidiLevelArray;
  const MP, MI: TBidiIntArray; P0, P1, ParaLevel: Integer);
type
  TEntry = record
    Level: Integer;
    Ovr: TBidiClass;  (* bcON = neutral, bcL, bcR *)
    Isolate: Boolean;
  end;
var
  T: TBidiClassArray;
  Kept, RunStart, RunEnd, RunOfChar, Idx: TBidiIntArray;
  Stack: array[0..BidiMaxDepth + 2] of TEntry;
  Sp, I, J, K, NewL, OvIso, OvEmb, ValidIso, NK, NR, R, M, PrevL, SuccL, Lvl: Integer;
  C: TBidiClass;
  Rtl: Boolean;
  Sos, Eos: TBidiClass;
  Emb: TBidiLevelArray;
begin
  if P1 <= P0 then Exit;
  SetLength(T, Length(Orig));
  for I := P0 to P1 - 1 do T[I] := Orig[I];
  (* X1 *)
  Sp := 0;
  Stack[0].Level := ParaLevel;
  Stack[0].Ovr := bcON;
  Stack[0].Isolate := False;
  OvIso := 0;
  OvEmb := 0;
  ValidIso := 0;
  (* X2 - X8 *)
  for I := P0 to P1 - 1 do
  begin
    C := Orig[I];
    case C of
      bcRLE, bcLRE, bcRLO, bcLRO:
        begin
          if C in [bcRLE, bcRLO] then NewL := (Stack[Sp].Level + 1) or 1
          else NewL := (Stack[Sp].Level + 2) and not 1;
          if (NewL <= BidiMaxDepth) and (OvIso = 0) and (OvEmb = 0) then
          begin
            Inc(Sp);
            Stack[Sp].Level := NewL;
            if C = bcRLO then Stack[Sp].Ovr := bcR
            else if C = bcLRO then Stack[Sp].Ovr := bcL
            else Stack[Sp].Ovr := bcON;
            Stack[Sp].Isolate := False;
          end
          else if OvIso = 0 then Inc(OvEmb);
          Lev[I] := Stack[Sp].Level;
        end;
      bcRLI, bcLRI, bcFSI:
        begin
          Lev[I] := Stack[Sp].Level;
          if Stack[Sp].Ovr <> bcON then T[I] := Stack[Sp].Ovr;
          if C = bcFSI then
          begin
            if MP[I] >= 0 then J := MP[I] else J := P1;
            Rtl := FirstStrong(Orig, MP, I + 1, J) = 1;
          end
          else Rtl := C = bcRLI;
          if Rtl then NewL := (Stack[Sp].Level + 1) or 1
          else NewL := (Stack[Sp].Level + 2) and not 1;
          if (NewL <= BidiMaxDepth) and (OvIso = 0) and (OvEmb = 0) then
          begin
            Inc(ValidIso);
            Inc(Sp);
            Stack[Sp].Level := NewL;
            Stack[Sp].Ovr := bcON;
            Stack[Sp].Isolate := True;
          end
          else Inc(OvIso);
        end;
      bcPDI:
        begin
          if OvIso > 0 then Dec(OvIso)
          else if ValidIso > 0 then
          begin
            OvEmb := 0;
            while not Stack[Sp].Isolate do Dec(Sp);
            Dec(Sp);
            Dec(ValidIso);
          end;
          Lev[I] := Stack[Sp].Level;
          if Stack[Sp].Ovr <> bcON then T[I] := Stack[Sp].Ovr;
        end;
      bcPDF:
        begin
          if OvIso > 0 then
          else if OvEmb > 0 then Dec(OvEmb)
          else if (not Stack[Sp].Isolate) and (Sp >= 1) then Dec(Sp);
          Lev[I] := Stack[Sp].Level;
        end;
      bcB: Lev[I] := ParaLevel;
      bcBN: Lev[I] := Stack[Sp].Level;
    else
      begin
        Lev[I] := Stack[Sp].Level;
        if Stack[Sp].Ovr <> bcON then T[I] := Stack[Sp].Ovr;
      end;
    end;
  end;
  (* the embedding levels (the resolved ones replace them sequence by
     sequence) *)
  SetLength(Emb, Length(Lev));
  for I := P0 to P1 - 1 do Emb[I] := Lev[I];
  (* X9: the kept characters; X10: their level runs *)
  SetLength(Kept, P1 - P0);
  SetLength(RunStart, P1 - P0);
  SetLength(RunEnd, P1 - P0);
  SetLength(RunOfChar, Length(Orig));
  NK := 0;
  NR := 0;
  for I := P0 to P1 - 1 do
  begin
    if BidiRemovedByX9(Orig[I]) then Continue;
    Kept[NK] := I;
    if (NK = 0) or (Lev[Kept[NK - 1]] <> Lev[I]) then
    begin
      if NR > 0 then RunEnd[NR - 1] := NK - 1;
      RunStart[NR] := NK;
      Inc(NR);
    end;
    RunOfChar[I] := NR - 1;
    Inc(NK);
  end;
  if NR > 0 then RunEnd[NR - 1] := NK - 1;
  (* the isolating run sequences: a run that starts with a matched PDI
     continues the sequence of its initiator *)
  SetLength(Idx, NK);
  for R := 0 to NR - 1 do
  begin
    I := Kept[RunStart[R]];
    if (Orig[I] = bcPDI) and (MI[I] >= 0) then Continue;
    M := 0;
    K := R;
    while True do
    begin
      for J := RunStart[K] to RunEnd[K] do
      begin
        Idx[M] := Kept[J];
        Inc(M);
      end;
      I := Kept[RunEnd[K]];
      if IsIsolateInit(Orig[I]) and (MP[I] >= 0) then K := RunOfChar[MP[I]]
      else Break;
    end;
    Lvl := Emb[Idx[0]];
    (* sos / eos *)
    J := Idx[0] - 1;
    while (J >= P0) and BidiRemovedByX9(Orig[J]) do Dec(J);
    if J >= P0 then PrevL := Emb[J] else PrevL := ParaLevel;
    Sos := DirOfLevel(Max(PrevL, Lvl));
    I := Idx[M - 1];
    if IsIsolateInit(Orig[I]) then SuccL := ParaLevel
    else
    begin
      J := I + 1;
      while (J < P1) and BidiRemovedByX9(Orig[J]) do Inc(J);
      if J < P1 then SuccL := Emb[J] else SuccL := ParaLevel;
    end;
    Eos := DirOfLevel(Max(SuccL, Lvl));
    ResolveSequence(Cp, Orig, T, Lev, Idx, M, Lvl, Sos, Eos);
  end;
  (* the removed characters: the level of the one before *)
  for I := P0 to P1 - 1 do
    if BidiRemovedByX9(Orig[I]) then
    begin
      if I > P0 then Lev[I] := Lev[I - 1] else Lev[I] := ParaLevel;
    end;
end;

procedure ResolveAll(const S: UnicodeString; ParaLevel: Integer; out Levels, ParaLevels: TBidiLevelArray;
  out FirstPara: Integer);
var
  Cp: TBidiCpArray;
  Cls: TBidiClassArray;
  UnitOf, MP, MI: TBidiIntArray;
  Lev, PLv: TBidiLevelArray;
  N, I, P0, P1, PL, U: Integer;
begin
  ToCodes(S, Cp, Cls, UnitOf);
  N := Length(Cp);
  SetLength(Lev, N);
  SetLength(PLv, N);
  SetLength(MP, N);
  SetLength(MI, N);
  FirstPara := -1;
  P0 := 0;
  while P0 < N do
  begin
    (* P1: the paragraph ends after its separator *)
    P1 := P0;
    while (P1 < N) and (Cls[P1] <> bcB) do Inc(P1);
    if P1 < N then Inc(P1);
    MatchIsolates(Cls, P0, P1, MP, MI);
    if ParaLevel < 0 then
    begin
      PL := FirstStrong(Cls, MP, P0, P1);
      if PL < 0 then PL := 0;
    end
    else PL := ParaLevel;
    if FirstPara < 0 then FirstPara := PL;
    ResolveParagraph(Cp, Cls, Lev, MP, MI, P0, P1, PL);
    for I := P0 to P1 - 1 do PLv[I] := PL;
    P0 := P1;
  end;
  if FirstPara < 0 then
  begin
    if ParaLevel < 0 then FirstPara := 0 else FirstPara := ParaLevel;
  end;
  SetLength(Levels, Length(S));
  SetLength(ParaLevels, Length(S));
  for I := 0 to N - 1 do
  begin
    U := UnitOf[I];
    Levels[U] := Lev[I];
    ParaLevels[U] := PLv[I];
    if (I = N - 1) then P1 := Length(S) else P1 := UnitOf[I + 1];
    for P0 := U + 1 to P1 - 1 do
    begin
      Levels[P0] := Lev[I];
      ParaLevels[P0] := PLv[I];
    end;
  end;
end;

procedure BidiResolve(const S: UnicodeString; ParaLevel: Integer; out Levels: TBidiLevelArray;
  out ResolvedParaLevel: Integer);
var
  PLv: TBidiLevelArray;
begin
  ResolveAll(S, ParaLevel, Levels, PLv, ResolvedParaLevel);
end;

procedure BidiResolve(const S: UnicodeString; ParaLevel: Integer; out Levels: TBidiLevelArray;
  out ParaLevels: TBidiLevelArray);
var
  First: Integer;
begin
  ResolveAll(S, ParaLevel, Levels, ParaLevels, First);
end;

function L1Space(C: TBidiClass): Boolean;
begin
  Result := (C in [bcWS, bcLRI, bcRLI, bcFSI, bcPDI]) or BidiRemovedByX9(C);
end;

procedure BidiLineLevels(const S: UnicodeString; var Levels: TBidiLevelArray; Start, Stop: Integer;
  const ParaLevels: TBidiLevelArray);
var
  Cls: TBidiClassArray;
  I: Integer;
  Trailing: Boolean;
begin
  if Stop > Length(Levels) then Stop := Length(Levels);
  if Start < 0 then Start := 0;
  if Stop <= Start then Exit;
  BidiClasses(S, Cls);
  Trailing := True;
  for I := Stop - 1 downto Start do
  begin
    if Cls[I] in [bcS, bcB] then
    begin
      Levels[I] := ParaLevels[I];
      Trailing := True;
    end
    else if Trailing and L1Space(Cls[I]) then Levels[I] := ParaLevels[I]
    else Trailing := False;
  end;
end;

procedure BidiLineLevels(const S: UnicodeString; var Levels: TBidiLevelArray; Start, Stop,
  ParaLevel: Integer);
var
  PLv: TBidiLevelArray;
  I: Integer;
begin
  SetLength(PLv, Length(Levels));
  for I := 0 to High(PLv) do PLv[I] := ParaLevel;
  BidiLineLevels(S, Levels, Start, Stop, PLv);
end;

procedure BidiVisualOrder(const Levels: TBidiLevelArray; out Order: TBidiIntArray);
var
  N, I, J, K, Hi, LoOdd, L, Tmp: Integer;
begin
  N := Length(Levels);
  SetLength(Order, N);
  for I := 0 to N - 1 do Order[I] := I;
  if N = 0 then Exit;
  Hi := 0;
  LoOdd := 255;
  for I := 0 to N - 1 do
  begin
    if Levels[I] > Hi then Hi := Levels[I];
    if Odd(Levels[I]) and (Levels[I] < LoOdd) then LoOdd := Levels[I];
  end;
  for L := Hi downto LoOdd do
  begin
    I := 0;
    while I < N do
    begin
      if Levels[Order[I]] >= L then
      begin
        J := I;
        while (J < N) and (Levels[Order[J]] >= L) do Inc(J);
        (* reverse [I, J) *)
        K := J - 1;
        while I < K do
        begin
          Tmp := Order[I];
          Order[I] := Order[K];
          Order[K] := Tmp;
          Inc(I);
          Dec(K);
        end;
        I := J;
      end
      else Inc(I);
    end;
  end;
end;

function BidiMirror(C: Cardinal): Cardinal;
var
  Lo, Hi, Mid: Integer;
begin
  Lo := 0;
  Hi := High(BidiMirrors);
  while Lo <= Hi do
  begin
    Mid := (Lo + Hi) div 2;
    if C < BidiMirrors[Mid].C then Hi := Mid - 1
    else if C > BidiMirrors[Mid].C then Lo := Mid + 1
    else
    begin
      Result := BidiMirrors[Mid].P;
      Exit;
    end;
  end;
  Result := C;
end;

(* ---------------- Arabic shaping ---------------- *)

type
  TJoin = (jNone, jRight, jDual, jCausing, jTransparent);

  TArabicForm = record
    Code: Word;
    Base: Word;   (* the isolated form; final = Base + 1, initial = Base + 2, medial = Base + 3 *)
    Dual: Boolean;
  end;

const
  ArabicForms: array[0..47] of TArabicForm = (
    (Code: $0621; Base: $FE80; Dual: False),
    (Code: $0622; Base: $FE81; Dual: False),
    (Code: $0623; Base: $FE83; Dual: False),
    (Code: $0624; Base: $FE85; Dual: False),
    (Code: $0625; Base: $FE87; Dual: False),
    (Code: $0626; Base: $FE89; Dual: True),
    (Code: $0627; Base: $FE8D; Dual: False),
    (Code: $0628; Base: $FE8F; Dual: True),
    (Code: $0629; Base: $FE93; Dual: False),
    (Code: $062A; Base: $FE95; Dual: True),
    (Code: $062B; Base: $FE99; Dual: True),
    (Code: $062C; Base: $FE9D; Dual: True),
    (Code: $062D; Base: $FEA1; Dual: True),
    (Code: $062E; Base: $FEA5; Dual: True),
    (Code: $062F; Base: $FEA9; Dual: False),
    (Code: $0630; Base: $FEAB; Dual: False),
    (Code: $0631; Base: $FEAD; Dual: False),
    (Code: $0632; Base: $FEAF; Dual: False),
    (Code: $0633; Base: $FEB1; Dual: True),
    (Code: $0634; Base: $FEB5; Dual: True),
    (Code: $0635; Base: $FEB9; Dual: True),
    (Code: $0636; Base: $FEBD; Dual: True),
    (Code: $0637; Base: $FEC1; Dual: True),
    (Code: $0638; Base: $FEC5; Dual: True),
    (Code: $0639; Base: $FEC9; Dual: True),
    (Code: $063A; Base: $FECD; Dual: True),
    (Code: $0641; Base: $FED1; Dual: True),
    (Code: $0642; Base: $FED5; Dual: True),
    (Code: $0643; Base: $FED9; Dual: True),
    (Code: $0644; Base: $FEDD; Dual: True),
    (Code: $0645; Base: $FEE1; Dual: True),
    (Code: $0646; Base: $FEE5; Dual: True),
    (Code: $0647; Base: $FEE9; Dual: True),
    (Code: $0648; Base: $FEED; Dual: False),
    (Code: $0649; Base: $FEEF; Dual: False),
    (Code: $064A; Base: $FEF1; Dual: True),
    (Code: $0671; Base: $FB50; Dual: False),
    (Code: $067E; Base: $FB56; Dual: True),
    (Code: $0686; Base: $FB7A; Dual: True),
    (Code: $0698; Base: $FB8A; Dual: False),
    (Code: $06A4; Base: $FB6A; Dual: True),
    (Code: $06A9; Base: $FB8E; Dual: True),
    (Code: $06AF; Base: $FB92; Dual: True),
    (Code: $06BA; Base: $FB9E; Dual: False),
    (Code: $06BE; Base: $FBAA; Dual: True),
    (Code: $06C1; Base: $FBA6; Dual: True),
    (Code: $06CC; Base: $FBFC; Dual: True),
    (Code: $06D2; Base: $FBAE; Dual: False)
  );

function FormIndex(C: Cardinal): Integer;
var
  Lo, Hi, Mid: Integer;
begin
  Lo := 0;
  Hi := High(ArabicForms);
  while Lo <= Hi do
  begin
    Mid := (Lo + Hi) div 2;
    if C < ArabicForms[Mid].Code then Hi := Mid - 1
    else if C > ArabicForms[Mid].Code then Lo := Mid + 1
    else
    begin
      Result := Mid;
      Exit;
    end;
  end;
  Result := -1;
end;

function IsArabicLetter(C: Cardinal): Boolean;
begin
  Result := FormIndex(C) >= 0;
end;

function IsCombiningMark(C: Cardinal): Boolean;
begin
  Result := ((C >= $0300) and (C <= $036F)) or ((C >= $0483) and (C <= $0489)) or
    ((C >= $0591) and (C <= $05BD)) or (C = $05BF) or (C = $05C1) or (C = $05C2) or
    (C = $05C4) or (C = $05C5) or (C = $05C7) or ((C >= $0610) and (C <= $061A)) or
    ((C >= $064B) and (C <= $065F)) or (C = $0670) or ((C >= $06D6) and (C <= $06DC)) or
    ((C >= $06DF) and (C <= $06E4)) or (C = $06E7) or (C = $06E8) or
    ((C >= $06EA) and (C <= $06ED)) or ((C >= $1AB0) and (C <= $1AFF)) or
    ((C >= $1DC0) and (C <= $1DFF)) or ((C >= $20D0) and (C <= $20FF)) or
    ((C >= $FE00) and (C <= $FE0F)) or ((C >= $FE20) and (C <= $FE2F)) or
    (C = $200C) or (C = $200D);
end;

function IsComplexScript(C: Cardinal): Boolean;
begin
  Result := ((C >= $0900) and (C <= $0DFF)) or ((C >= $0E00) and (C <= $0FFF)) or
    ((C >= $1000) and (C <= $109F)) or ((C >= $1780) and (C <= $17FF)) or
    ((C >= $A8E0) and (C <= $A8FF)) or ((C >= $AA60) and (C <= $AA7F));
end;

function JoinOf(C: Cardinal): TJoin;
var
  K: Integer;
begin
  if C = $0640 then
  begin
    Result := jCausing; (* tatweel *)
    Exit;
  end;
  if C = $200D then
  begin
    Result := jCausing;
    Exit;
  end;
  if ((C >= $064B) and (C <= $065F)) or (C = $0670) or ((C >= $0610) and (C <= $061A)) or
    ((C >= $06D6) and (C <= $06DC)) or ((C >= $06DF) and (C <= $06E4)) or (C = $06E7) or
    (C = $06E8) or ((C >= $06EA) and (C <= $06ED)) then
  begin
    Result := jTransparent;
    Exit;
  end;
  K := FormIndex(C);
  if K < 0 then Result := jNone
  else if ArabicForms[K].Dual then Result := jDual
  else if C = $0621 then Result := jNone
  else Result := jRight;
end;

function ArabicShape(const S: UnicodeString): UnicodeString;
var
  N, I, J, K: Integer;
  Jn: array of TJoin;
  JoinPrev, JoinNext: Boolean;
  C, Nx: Cardinal;
  F: Integer;
  Lig: Cardinal;
begin
  Result := S;
  N := Length(S);
  if N = 0 then Exit;
  SetLength(Jn, N);
  for I := 0 to N - 1 do Jn[I] := JoinOf(Ord(S[I + 1]));
  I := 0;
  while I < N do
  begin
    C := Ord(S[I + 1]);
    F := FormIndex(C);
    if F < 0 then
    begin
      Inc(I);
      Continue;
    end;
    (* the previous non-transparent character joins to the left (its
       next) when it is dual-joining or join-causing *)
    J := I - 1;
    while (J >= 0) and (Jn[J] = jTransparent) do Dec(J);
    JoinPrev := (J >= 0) and (Jn[J] in [jDual, jCausing]) and (Jn[I] <> jNone);
    K := I + 1;
    while (K < N) and (Jn[K] = jTransparent) do Inc(K);
    JoinNext := (Jn[I] in [jDual]) and (K < N) and (Jn[K] in [jDual, jRight, jCausing]);
    (* lam + alef *)
    if (C = $0644) and (K < N) then
    begin
      Nx := Ord(S[K + 1]);
      Lig := 0;
      case Nx of
        $0622: Lig := $FEF5;
        $0623: Lig := $FEF7;
        $0625: Lig := $FEF9;
        $0627: Lig := $FEFB;
      end;
      if (Lig <> 0) and (K = I + 1) then
      begin
        if JoinPrev then Lig := Lig + 1;
        Result[I + 1] := WideChar(Lig);
        Result[K + 1] := #0;
        I := K + 1;
        Continue;
      end;
    end;
    if JoinPrev and JoinNext then Result[I + 1] := WideChar(ArabicForms[F].Base + 3)
    else if JoinNext then Result[I + 1] := WideChar(ArabicForms[F].Base + 2)
    else if JoinPrev then Result[I + 1] := WideChar(ArabicForms[F].Base + 1)
    else Result[I + 1] := WideChar(ArabicForms[F].Base);
    Inc(I);
  end;
end;

end.
