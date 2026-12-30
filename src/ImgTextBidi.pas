unit ImgTextBidi;

(*
  FMXPaint - right-to-left text for live text objects (ImgTextLayer):

    - the Unicode Bidirectional Algorithm (UAX #9) for one paragraph:
      the paragraph level (P2, P3), the weak types (W1 - W7), the neutral
      types (N1, N2), the implicit levels (I1, I2), the line rules L1
      (trailing white space and tabs at the paragraph level) and L2 (the
      visual order). Not done: the explicit embeddings, overrides and
      isolates (LRE, RLE, LRO, RLO, PDF, LRI, RLI, FSI, PDI count as
      boundary neutrals and are ignored) and bracket pairs (N0): text
      with them can be ordered differently from the reference. The
      character classes come from a table generated from the Unicode
      Character Database (ImgTextBidiData.inc).
    - mirrored brackets in right-to-left runs (L4, for the common pairs);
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
  TBidiClass = (bcL, bcR, bcAL, bcEN, bcES, bcET, bcAN, bcCS, bcNSM, bcBN, bcB, bcS, bcWS, bcON);
  TBidiClassArray = array of TBidiClass;
  TBidiLevelArray = array of Byte;
  TBidiIntArray = array of Integer;

(* the bidi class of a code point (see the header for what is covered) *)
function BidiClassOf(C: Cardinal): TBidiClass;
(* the classes of the UTF-16 units of S (both halves of a surrogate pair
   get the pair's class) *)
procedure BidiClasses(const S: UnicodeString; out Cls: TBidiClassArray);
(* P2 / P3: 1 when the first strong character is R or AL, 0 when it is L,
   Default when there is none *)
function BidiParagraphLevel(const S: UnicodeString; Default: Integer = 0): Integer;
(* the resolved embedding level of every UTF-16 unit of the paragraph S
   (no paragraph separators inside). ParaLevel 0 / 1, or -1 to find it
   (P2, P3). Rules L1 / L2 are applied per line by BidiLineLevels /
   BidiVisualOrder. *)
procedure BidiResolve(const S: UnicodeString; ParaLevel: Integer; out Levels: TBidiLevelArray;
  out ResolvedParaLevel: Integer);
(* L1 for the line [Start, Stop) of the paragraph: segment separators,
   white space before them and at the end of the line take the
   paragraph level. Levels is changed in place for that range. *)
procedure BidiLineLevels(const S: UnicodeString; var Levels: TBidiLevelArray; Start, Stop,
  ParaLevel: Integer);
(* L2: the visual order of the items with Levels (Order[visual] = logical) *)
procedure BidiVisualOrder(const Levels: TBidiLevelArray; out Order: TBidiIntArray);
(* L4: the mirrored character, or C itself *)
function BidiMirror(C: Cardinal): Cardinal;
(* True when S needs any bidi processing (has R, AL or AN characters) *)
function BidiNeeded(const S: UnicodeString): Boolean;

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

{$I ImgTextBidiData.inc}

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

function BidiParagraphLevel(const S: UnicodeString; Default: Integer): Integer;
var
  Cls: TBidiClassArray;
  I: Integer;
begin
  BidiClasses(S, Cls);
  for I := 0 to High(Cls) do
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
      bcB: Break;
    end;
  Result := Default;
end;

function BidiNeeded(const S: UnicodeString): Boolean;
var
  Cls: TBidiClassArray;
  I: Integer;
begin
  BidiClasses(S, Cls);
  Result := False;
  for I := 0 to High(Cls) do
    if Cls[I] in [bcR, bcAL, bcAN] then
    begin
      Result := True;
      Exit;
    end;
end;

function IsNI(C: TBidiClass): Boolean;
begin
  Result := C in [bcB, bcS, bcWS, bcON];
end;

(* strong direction for N1: L, or R (R, AL, EN, AN) *)
function StrongDir(C: TBidiClass): TBidiClass;
begin
  if C = bcL then Result := bcL
  else Result := bcR;
end;

procedure BidiResolve(const S: UnicodeString; ParaLevel: Integer; out Levels: TBidiLevelArray;
  out ResolvedParaLevel: Integer);
var
  Orig, T: TBidiClassArray;
  Idx: TBidiIntArray;     (* the units that are not BN (X9) *)
  N, M, I, J, K, RunStart, RunEnd, Lvl, PrevLvl, NextLvl: Integer;
  Sos, Eos, LastStrong, Prev, Lead, Trail, E: TBidiClass;
begin
  N := Length(S);
  SetLength(Levels, N);
  BidiClasses(S, Orig);
  if ParaLevel < 0 then ParaLevel := BidiParagraphLevel(S, 0);
  ResolvedParaLevel := ParaLevel;
  for I := 0 to N - 1 do Levels[I] := ParaLevel;
  if N = 0 then Exit;
  (* X9: drop BN; no explicit embeddings (see the header), so the level
     run is the whole paragraph and so is the isolating run sequence *)
  SetLength(Idx, N);
  SetLength(T, N);
  M := 0;
  for I := 0 to N - 1 do
    if Orig[I] <> bcBN then
    begin
      Idx[M] := I;
      T[M] := Orig[I];
      Inc(M);
    end;
  SetLength(Idx, M);
  SetLength(T, M);
  if M = 0 then Exit;
  Lvl := ParaLevel;
  PrevLvl := ParaLevel;
  NextLvl := ParaLevel;
  RunStart := 0;
  RunEnd := M - 1;
  if Odd(Max(Lvl, PrevLvl)) then Sos := bcR else Sos := bcL;
  if Odd(Max(Lvl, NextLvl)) then Eos := bcR else Eos := bcL;
  (* W1 *)
  Prev := Sos;
  for I := RunStart to RunEnd do
  begin
    if T[I] = bcNSM then T[I] := Prev;
    Prev := T[I];
  end;
  (* W2 *)
  LastStrong := Sos;
  for I := RunStart to RunEnd do
  begin
    if T[I] in [bcL, bcR, bcAL] then LastStrong := T[I]
    else if (T[I] = bcEN) and (LastStrong = bcAL) then T[I] := bcAN;
  end;
  (* W3 *)
  for I := RunStart to RunEnd do
    if T[I] = bcAL then T[I] := bcR;
  (* W4 *)
  for I := RunStart + 1 to RunEnd - 1 do
  begin
    if (T[I] = bcES) and (T[I - 1] = bcEN) and (T[I + 1] = bcEN) then T[I] := bcEN
    else if (T[I] = bcCS) and (T[I - 1] = bcEN) and (T[I + 1] = bcEN) then T[I] := bcEN
    else if (T[I] = bcCS) and (T[I - 1] = bcAN) and (T[I + 1] = bcAN) then T[I] := bcAN;
  end;
  (* W5 *)
  I := RunStart;
  while I <= RunEnd do
  begin
    if T[I] = bcET then
    begin
      J := I;
      while (J <= RunEnd) and (T[J] = bcET) do Inc(J);
      (* [I, J) is a sequence of ET *)
      if ((I > RunStart) and (T[I - 1] = bcEN)) or ((J <= RunEnd) and (T[J] = bcEN)) then
        for K := I to J - 1 do T[K] := bcEN;
      I := J;
    end
    else Inc(I);
  end;
  (* W6 *)
  for I := RunStart to RunEnd do
    if T[I] in [bcES, bcET, bcCS] then T[I] := bcON;
  (* W7 *)
  LastStrong := Sos;
  for I := RunStart to RunEnd do
  begin
    if T[I] in [bcL, bcR] then LastStrong := T[I]
    else if (T[I] = bcEN) and (LastStrong = bcL) then T[I] := bcL;
  end;
  (* N1, N2 *)
  if Odd(Lvl) then E := bcR else E := bcL;
  I := RunStart;
  while I <= RunEnd do
  begin
    if IsNI(T[I]) then
    begin
      J := I;
      while (J <= RunEnd) and IsNI(T[J]) do Inc(J);
      if I > RunStart then Lead := StrongDir(T[I - 1]) else Lead := Sos;
      if J <= RunEnd then Trail := StrongDir(T[J]) else Trail := Eos;
      for K := I to J - 1 do
        if Lead = Trail then T[K] := Lead else T[K] := E;
      I := J;
    end
    else Inc(I);
  end;
  (* I1, I2 *)
  for I := RunStart to RunEnd do
  begin
    J := Lvl;
    if not Odd(Lvl) then
    begin
      if T[I] = bcR then J := Lvl + 1
      else if T[I] in [bcAN, bcEN] then J := Lvl + 2;
    end
    else if T[I] in [bcL, bcEN, bcAN] then J := Lvl + 1;
    Levels[Idx[I]] := J;
  end;
  (* the removed BN take the level of the unit before them *)
  for I := 0 to N - 1 do
    if Orig[I] = bcBN then
    begin
      if I > 0 then Levels[I] := Levels[I - 1] else Levels[I] := ParaLevel;
    end;
  (* a surrogate pair: one level *)
  for I := 1 to N - 1 do
    if (Ord(S[I + 1]) >= $DC00) and (Ord(S[I + 1]) <= $DFFF) and (Ord(S[I]) >= $D800) and
      (Ord(S[I]) <= $DBFF) then
      Levels[I] := Levels[I - 1];
end;

procedure BidiLineLevels(const S: UnicodeString; var Levels: TBidiLevelArray; Start, Stop,
  ParaLevel: Integer);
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
      Levels[I] := ParaLevel;
      Trailing := True;
    end
    else if Trailing and (Cls[I] in [bcWS, bcBN]) then Levels[I] := ParaLevel
    else Trailing := False;
  end;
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
begin
  case C of
    $28: Result := $29;
    $29: Result := $28;
    $3C: Result := $3E;
    $3E: Result := $3C;
    $5B: Result := $5D;
    $5D: Result := $5B;
    $7B: Result := $7D;
    $7D: Result := $7B;
    $AB: Result := $BB;
    $BB: Result := $AB;
    $2039: Result := $203A;
    $203A: Result := $2039;
    $2045: Result := $2046;
    $2046: Result := $2045;
    $2264: Result := $2265;
    $2265: Result := $2264;
    $3008: Result := $3009;
    $3009: Result := $3008;
    $300A: Result := $300B;
    $300B: Result := $300A;
    $300C: Result := $300D;
    $300D: Result := $300C;
  else
    Result := C;
  end;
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
