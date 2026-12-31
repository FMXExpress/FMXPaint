unit ImgOtGsub;

(*
  FMXPaint - glyph substitution from a font's OpenType GSUB table, for
  live text (rtl14): a base and its combining marks are substituted with
  the lookups of the features asked for (ImgTextLayer applies 'ccmp' and
  'locl', and 'rlig' for Arabic, as HarfBuzz does before positioning), so
  that e.g. Q + caron takes the font's capital caron, i and j lose their
  dots before marks above, a shin, its dagesh and shin dot become one
  ligature, shadda + fatha one mark, and lam + marks + alef the lam-alef
  ligature.

    - the script of the text (ImgOtKern.OtScriptTags: the script's tags in
      HarfBuzz's order, then DFLT, dflt, latn), its language system when a
      language tag is given, else the default one (or the one tagged
      'dflt'), and the required feature;
    - every lookup of the features in lookup-list order over the whole
      run, each glyph tried with the lookup's subtables in order (the
      first that applies wins); glyphs skipped by the lookup flag (ignore
      base glyphs / ligatures / marks, mark attachment class, mark
      filtering set) through GDEF; without GDEF glyph classes the
      characters' combining marks are the marks and a ligature formed here
      is a ligature, as HarfBuzz synthesises them;
    - single (type 1, formats 1 and 2), multiple (2), alternate (3: the
      first alternate, as HarfBuzz takes for a feature value of 1),
      ligature (4: the components matched skipping what the lookup flag
      skips; the marks between components stay after the ligature and
      remember the component they follow, for mark-to-ligature
      positioning), contextual (5) and chained contextual (6)
      substitution, formats 1 (glyphs), 2 (classes) and 3 (coverages),
      whose nested lookups are applied at their sequence positions
      (nesting up to 8 deep; the positions after a nested lookup that
      changes the run's length are moved by the change), extension (7)
      and reverse chaining contextual single substitution (8, applied from
      the end of the run).

  The table layout follows the OpenType specification (Microsoft,
  "GSUB - Glyph Substitution Table"); the order of application and the
  synthesised glyph classes follow HarfBuzz's documented behaviour
  (HarfBuzz is MIT licensed; no code is taken from it).

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, ImgOtKern;

type
  TOtSubLookup = record
    Ofs, LType, Flag, MarkSet, NSub: Integer;
  end;

  (* ---- text15: a glyph run with HarfBuzz's per-glyph data, for
     shaping in stages (ImgTextShape): the glyph, its source cluster, the
     mark flag, the feature mask, the syllable, the shaper's own data
     (Aux: kept through substitutions; a ligature takes its first
     glyph's), whether a ligature formed it (Lig: 1) or a substitution
     changed it (Subst: 1), the ligature component a mark follows ---- *)
  TOtRun = record
    G, Cl, Mk, Mask, Syl, Aux, Lig, Subst, Comp: TOtIntArray;
  end;
  (* ---- end text15 ---- *)

  TOtGsub = class
  private
    FGsub, FGdef: TBytes;
    FOk: Boolean;
    FGlyphClassDef, FMarkAttachDef, FMarkSets: Integer;
    FCache: TStringList;
    (* the run *)
    FG, FCl, FMk, FLigF, FComp: TOtIntArray;
    FN: Integer;
    FChanged: Boolean;
    (* ---- text15 ---- *)
    FMask, FSyl, FAux, FSubF: TOtIntArray;
    FCurMask: Integer;   (* the lookup's mask (input glyphs must have it) *)
    FPerSyl: Boolean;    (* lookups do not reach out of a syllable *)
    procedure StartRun(N: Integer);
    procedure RunLookups(const L, LM: TOtIntArray);
    (* ---- end text15 ---- *)
    function GlyphClass(I: Integer): Integer;
    function Skip(I: Integer; const Lk: TOtSubLookup): Boolean;
    function NextIdx(I: Integer; const Lk: TOtSubLookup): Integer;
    function PrevIdx(I: Integer; const Lk: TOtSubLookup): Integer;
    function GetLookup(Index: Integer; out Lk: TOtSubLookup): Boolean;
    function ApplyLookupAt(const Lk: TOtSubLookup; I, Depth: Integer; out Next: Integer): Boolean;
    function ApplySub(const Lk: TOtSubLookup; LType, Sub, I, Depth: Integer; out Next: Integer): Boolean;
    function MatchItem(Mode, Sub, ArrP, K, ClassDef, Gl: Integer): Boolean;
    function MatchContext(const Lk: TOtSubLookup; Mode, Sub, I: Integer; InP, InCount, InSkip, InClass: Integer;
      BtP, BtCount, BtClass, LaP, LaCount, LaClass: Integer; var Pos: TOtIntArray): Boolean;
    procedure ApplyRecords(var Pos: TOtIntArray; Count, RecP, NRec, Depth: Integer);
    function ApplyContext(const Lk: TOtSubLookup; LType, Sub, I, Depth: Integer; out Next: Integer): Boolean;
    function ApplyLigature(const Lk: TOtSubLookup; Sub, I: Integer; out Next: Integer): Boolean;
    function ApplyReverse(Sub, I: Integer): Boolean;
    procedure SetGlyph(I, G: Integer);
    procedure ReplaceBy(I: Integer; const Gs: TOtIntArray);
    procedure Delete1(I: Integer);
    function CollectLookups(const ScriptTag, LangTag, Feats: string; out L: TOtIntArray): Boolean;
  public
    constructor Create;
    destructor Destroy; override;
    (* the GSUB and GDEF tables (GDEF may be empty); False without GSUB *)
    function Load(const Gsub, Gdef: TBytes): Boolean;
    (* the lookups of the features Feats (tags separated by spaces) for a
       script (OtScriptOf's tags, '' = DFLT) and language ('' = default),
       in lookup-list order *)
    function LookupsFor(const Script, Lang, Feats: string): TOtIntArray;
    (* substitutes the run Glyphs (logical order) with the lookups of the
       features Feats. Clusters: each glyph's source character (index; a
       glyph made from several takes the first's), Marks: 1 for a mark
       (used without GDEF glyph classes, kept through substitutions),
       LigComps (out): for a mark that a ligature formed here passed over,
       the 1-based component it follows (0 otherwise). True when any
       glyph changed. *)
    function Apply(const Script, Lang, Feats: string; var Glyphs, Clusters, Marks: TOtIntArray;
      out LigComps: TOtIntArray): Boolean;
    (* True when glyph G is a mark by the GDEF glyph classes (-1 = the
       font has no glyph classes) *)
    function GdefIsMark(G: Integer): Integer;
    (* ---- text15 ---- *)
    (* applies the features Feats (tags separated by spaces) as one stage
       (their lookups merged in lookup-list order): Masks[k] is the mask
       bit of the k-th feature (a lookup applies at a glyph whose
       Run.Mask has a bit of it, and to input glyphs that have one; -1 =
       every glyph); PerSyl: no lookup reaches out of a syllable
       (Run.Syl). Run.Mask, Syl, Aux may be empty (all -1 / 0). True when
       any glyph changed *)
    function ApplyStage(const Script, Lang, Feats: string; const Masks: array of Integer; PerSyl: Boolean;
      var Run: TOtRun): Boolean;
    (* True when the feature Feat substitutes the glyph sequence Glyphs
       on its own (HarfBuzz's would_substitute) *)
    function WouldSubstitute(const Script, Lang, Feat: string; const Glyphs: array of Integer): Boolean;
    (* True when the script's language system has lookups for Feat *)
    function HasFeature(const Script, Lang, Feat: string): Boolean;
    (* the script tag the lookups of Script come from ('dev2', 'deva',
       'DFLT', ...; '' = none) *)
    function ScriptTagUsed(const Script, Lang: string): string;
    (* ---- end text15 ---- *)
    property Loaded: Boolean read FOk;
  end;

implementation

type
  TOtSubLookups = class
    L: TOtIntArray;
  end;

function U16(const D: TBytes; P: Integer): Integer;
begin
  Result := OtU16(D, P);
end;

{ TOtGsub }

constructor TOtGsub.Create;
begin
  inherited Create;
  FCache := TStringList.Create;
  FCache.Sorted := True;
  FCache.CaseSensitive := True;
  FCache.OwnsObjects := True;
end;

destructor TOtGsub.Destroy;
begin
  FCache.Free;
  inherited;
end;

function TOtGsub.Load(const Gsub, Gdef: TBytes): Boolean;
begin
  FGsub := Gsub;
  FGdef := Gdef;
  FCache.Clear;
  FGlyphClassDef := 0;
  FMarkAttachDef := 0;
  FMarkSets := 0;
  if (Length(FGdef) >= 12) and (U16(FGdef, 0) = 1) then
  begin
    FGlyphClassDef := U16(FGdef, 4);
    FMarkAttachDef := U16(FGdef, 10);
    if (U16(FGdef, 2) >= 2) and (Length(FGdef) >= 14) then FMarkSets := U16(FGdef, 12);
  end;
  FOk := (Length(FGsub) >= 10) and (U16(FGsub, 0) = 1);
  Result := FOk;
end;

function TOtGsub.GdefIsMark(G: Integer): Integer;
begin
  if FGlyphClassDef = 0 then Result := -1
  else Result := Ord(OtClassDef(FGdef, FGlyphClassDef, G) = 3);
end;

(* ---- glyph classes and the lookup flags ---- *)

function TOtGsub.GlyphClass(I: Integer): Integer;
begin
  if FGlyphClassDef > 0 then Result := OtClassDef(FGdef, FGlyphClassDef, FG[I])
  else if FLigF[I] <> 0 then Result := 2
  else if FMk[I] <> 0 then Result := 3
  else Result := 1;
end;

function TOtGsub.Skip(I: Integer; const Lk: TOtSubLookup): Boolean;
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
        Ofs := Integer(OtU32(FGdef, FMarkSets + 4 + 4 * Lk.MarkSet));
        if Ofs > 0 then Result := OtCoverage(FGdef, FMarkSets + Ofs, FG[I]) < 0;
      end;
    end
    else if (Lk.Flag and $FF00) <> 0 then
      Result := (FMarkAttachDef = 0) or (OtClassDef(FGdef, FMarkAttachDef, FG[I]) <> (Lk.Flag shr 8));
  end;
end;

function TOtGsub.NextIdx(I: Integer; const Lk: TOtSubLookup): Integer;
begin
  Result := I + 1;
  while (Result < FN) and Skip(Result, Lk) do Inc(Result);
  if Result >= FN then Result := -1;
  (* text15: not out of the syllable *)
  if FPerSyl and (Result >= 0) and (I >= 0) and (I < FN) and (FSyl[Result] <> FSyl[I]) then Result := -1;
end;

function TOtGsub.PrevIdx(I: Integer; const Lk: TOtSubLookup): Integer;
begin
  Result := I - 1;
  while (Result >= 0) and Skip(Result, Lk) do Dec(Result);
  (* text15 *)
  if FPerSyl and (Result >= 0) and (I >= 0) and (I < FN) and (FSyl[Result] <> FSyl[I]) then Result := -1;
end;

function TOtGsub.GetLookup(Index: Integer; out Lk: TOtSubLookup): Boolean;
var
  LL: Integer;
begin
  Result := False;
  LL := U16(FGsub, 8);
  if (Index < 0) or (Index >= U16(FGsub, LL)) then Exit;
  Lk.Ofs := LL + U16(FGsub, LL + 2 + 2 * Index);
  Lk.LType := U16(FGsub, Lk.Ofs);
  Lk.Flag := U16(FGsub, Lk.Ofs + 2);
  Lk.NSub := U16(FGsub, Lk.Ofs + 4);
  Lk.MarkSet := 0;
  if (Lk.Flag and $10) <> 0 then Lk.MarkSet := U16(FGsub, Lk.Ofs + 6 + 2 * Lk.NSub);
  Result := True;
end;

(* ---- changing the run ---- *)

procedure TOtGsub.SetGlyph(I, G: Integer);
begin
  if FG[I] <> G then FChanged := True;
  FG[I] := G;
  FSubF[I] := 1; (* text15 *)
end;

(* glyph I becomes the glyphs Gs (none: it is deleted) *)
procedure TOtGsub.ReplaceBy(I: Integer; const Gs: TOtIntArray);
var
  N, K, D: Integer;
begin
  N := Length(Gs);
  if N = 0 then
  begin
    Delete1(I);
    Exit;
  end;
  FChanged := True;
  D := N - 1;
  if D > 0 then
  begin
    SetLength(FG, FN + D);
    SetLength(FCl, FN + D);
    SetLength(FMk, FN + D);
    SetLength(FLigF, FN + D);
    SetLength(FComp, FN + D);
    (* text15 *)
    SetLength(FMask, FN + D);
    SetLength(FSyl, FN + D);
    SetLength(FAux, FN + D);
    SetLength(FSubF, FN + D);
    for K := FN - 1 downto I + 1 do
    begin
      FG[K + D] := FG[K];
      FCl[K + D] := FCl[K];
      FMk[K + D] := FMk[K];
      FLigF[K + D] := FLigF[K];
      FComp[K + D] := FComp[K];
      (* text15 *)
      FMask[K + D] := FMask[K];
      FSyl[K + D] := FSyl[K];
      FAux[K + D] := FAux[K];
      FSubF[K + D] := FSubF[K];
    end;
    for K := I + 1 to I + D do
    begin
      FCl[K] := FCl[I];
      FMk[K] := FMk[I];
      FLigF[K] := 0;
      FComp[K] := FComp[I];
      (* text15 *)
      FMask[K] := FMask[I];
      FSyl[K] := FSyl[I];
      FAux[K] := FAux[I];
    end;
    Inc(FN, D);
  end;
  for K := 0 to N - 1 do
  begin
    FG[I + K] := Gs[K];
    FSubF[I + K] := 1; (* text15 *)
    if K > 0 then FSubF[I + K] := 5; (* text16: a later component of a multiple substitution *)
  end;
end;

procedure TOtGsub.Delete1(I: Integer);
var
  K: Integer;
begin
  FChanged := True;
  for K := I to FN - 2 do
  begin
    FG[K] := FG[K + 1];
    FCl[K] := FCl[K + 1];
    FMk[K] := FMk[K + 1];
    FLigF[K] := FLigF[K + 1];
    FComp[K] := FComp[K + 1];
    (* text15 *)
    FMask[K] := FMask[K + 1];
    FSyl[K] := FSyl[K + 1];
    FAux[K] := FAux[K + 1];
    FSubF[K] := FSubF[K + 1];
  end;
  Dec(FN);
  SetLength(FG, FN);
  SetLength(FCl, FN);
  SetLength(FMk, FN);
  SetLength(FLigF, FN);
  SetLength(FComp, FN);
  (* text15 *)
  SetLength(FMask, FN);
  SetLength(FSyl, FN);
  SetLength(FAux, FN);
  SetLength(FSubF, FN);
end;

(* ---- contextual matching ---- *)

function TOtGsub.MatchItem(Mode, Sub, ArrP, K, ClassDef, Gl: Integer): Boolean;
begin
  case Mode of
    0: Result := U16(FGsub, ArrP + 2 * K) = Gl;
    1: Result := OtClassDef(FGsub, ClassDef, Gl) = U16(FGsub, ArrP + 2 * K);
  else
    Result := OtCoverage(FGsub, Sub + U16(FGsub, ArrP + 2 * K), Gl) >= 0;
  end;
end;

function TOtGsub.MatchContext(const Lk: TOtSubLookup; Mode, Sub, I: Integer; InP, InCount, InSkip, InClass: Integer;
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
    if (FMask[J] and FCurMask) = 0 then Exit; (* text15 *)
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

(* the nested lookups of a matched context; a lookup that changes the
   run's length moves the positions after it *)
procedure TOtGsub.ApplyRecords(var Pos: TOtIntArray; Count, RecP, NRec, Depth: Integer);
var
  R, SeqI, Li, Nx, At, OldN, D, K: Integer;
  Lk: TOtSubLookup;
begin
  if Depth > 8 then Exit;
  for R := 0 to NRec - 1 do
  begin
    SeqI := U16(FGsub, RecP + 4 * R);
    Li := U16(FGsub, RecP + 4 * R + 2);
    if SeqI >= Count then Continue;
    At := Pos[SeqI];
    if (At < 0) or (At >= FN) then Continue;
    if not GetLookup(Li, Lk) then Continue;
    OldN := FN;
    ApplyLookupAt(Lk, At, Depth + 1, Nx);
    D := FN - OldN;
    if D <> 0 then
      for K := 0 to Count - 1 do
        if Pos[K] > At then
        begin
          Pos[K] := Pos[K] + D;
          if Pos[K] <= At then Pos[K] := At;
        end;
  end;
end;

function TOtGsub.ApplyContext(const Lk: TOtSubLookup; LType, Sub, I, Depth: Integer; out Next: Integer): Boolean;
var
  Fmt, CI, SetP, NR, R, RP, InCount, NRec, BtCount, LaCount, BtP, InP, LaP, P: Integer;
  ClassDef, BtDef, InDef, LaDef, Mode: Integer;
  Pos: TOtIntArray;
begin
  Result := False;
  Next := I + 1;
  SetLength(Pos, 0);
  Fmt := U16(FGsub, Sub);
  if LType = 5 then
  begin
    if Fmt = 3 then
    begin
      InCount := U16(FGsub, Sub + 2);
      NRec := U16(FGsub, Sub + 4);
      if MatchContext(Lk, 2, Sub, I, Sub + 6, InCount, 0, 0, 0, 0, 0, 0, 0, 0, Pos) then
      begin
        ApplyRecords(Pos, InCount, Sub + 6 + 2 * InCount, NRec, Depth);
        Result := True;
      end;
    end
    else if (Fmt = 1) or (Fmt = 2) then
    begin
      CI := OtCoverage(FGsub, Sub + U16(FGsub, Sub + 2), FG[I]);
      if CI < 0 then Exit;
      if Fmt = 1 then
      begin
        Mode := 0;
        ClassDef := 0;
        if CI >= U16(FGsub, Sub + 4) then Exit;
        P := U16(FGsub, Sub + 6 + 2 * CI);
      end
      else
      begin
        Mode := 1;
        ClassDef := Sub + U16(FGsub, Sub + 4);
        CI := OtClassDef(FGsub, ClassDef, FG[I]);
        if CI >= U16(FGsub, Sub + 6) then Exit;
        P := U16(FGsub, Sub + 8 + 2 * CI);
      end;
      if P = 0 then Exit;
      SetP := Sub + P;
      NR := U16(FGsub, SetP);
      for R := 0 to NR - 1 do
      begin
        RP := SetP + U16(FGsub, SetP + 2 + 2 * R);
        InCount := U16(FGsub, RP);
        NRec := U16(FGsub, RP + 2);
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
      BtCount := U16(FGsub, Sub + 2);
      BtP := Sub + 4;
      InCount := U16(FGsub, BtP + 2 * BtCount);
      InP := BtP + 2 * BtCount + 2;
      LaCount := U16(FGsub, InP + 2 * InCount);
      LaP := InP + 2 * InCount + 2;
      NRec := U16(FGsub, LaP + 2 * LaCount);
      if MatchContext(Lk, 2, Sub, I, InP, InCount, 0, 0, BtP, BtCount, 0, LaP, LaCount, 0, Pos) then
      begin
        ApplyRecords(Pos, InCount, LaP + 2 * LaCount + 2, NRec, Depth);
        Result := True;
      end;
    end
    else if (Fmt = 1) or (Fmt = 2) then
    begin
      CI := OtCoverage(FGsub, Sub + U16(FGsub, Sub + 2), FG[I]);
      if CI < 0 then Exit;
      BtDef := 0;
      InDef := 0;
      LaDef := 0;
      if Fmt = 1 then
      begin
        Mode := 0;
        if CI >= U16(FGsub, Sub + 4) then Exit;
        P := U16(FGsub, Sub + 6 + 2 * CI);
      end
      else
      begin
        Mode := 1;
        BtDef := Sub + U16(FGsub, Sub + 4);
        InDef := Sub + U16(FGsub, Sub + 6);
        LaDef := Sub + U16(FGsub, Sub + 8);
        CI := OtClassDef(FGsub, InDef, FG[I]);
        if CI >= U16(FGsub, Sub + 10) then Exit;
        P := U16(FGsub, Sub + 12 + 2 * CI);
      end;
      if P = 0 then Exit;
      SetP := Sub + P;
      NR := U16(FGsub, SetP);
      for R := 0 to NR - 1 do
      begin
        RP := SetP + U16(FGsub, SetP + 2 + 2 * R);
        BtCount := U16(FGsub, RP);
        BtP := RP + 2;
        InCount := U16(FGsub, BtP + 2 * BtCount);
        InP := BtP + 2 * BtCount + 2;
        LaCount := U16(FGsub, InP + 2 * (InCount - 1));
        LaP := InP + 2 * (InCount - 1) + 2;
        NRec := U16(FGsub, LaP + 2 * LaCount);
        if MatchContext(Lk, Mode, Sub, I, InP, InCount, 1, InDef, BtP, BtCount, BtDef, LaP, LaCount, LaDef, Pos) then
        begin
          ApplyRecords(Pos, InCount, LaP + 2 * LaCount + 2, NRec, Depth);
          Result := True;
          Break;
        end;
      end;
    end;
  end;
  if Result then
  begin
    Next := Pos[High(Pos)] + 1;
    if Next <= I then Next := I + 1;
  end;
end;

(* ligature substitution: the first ligature of the glyph's set whose
   components follow it *)
function TOtGsub.ApplyLigature(const Lk: TOtSubLookup; Sub, I: Integer; out Next: Integer): Boolean;
var
  CI, SetP, NL, L, LP, LigG, NC, K, J, C, M: Integer;
  Pos: TOtIntArray;
  AllMk: Boolean;
begin
  Result := False;
  Next := I + 1;
  CI := OtCoverage(FGsub, Sub + U16(FGsub, Sub + 2), FG[I]);
  if (CI < 0) or (CI >= U16(FGsub, Sub + 4)) then Exit;
  SetP := Sub + U16(FGsub, Sub + 6 + 2 * CI);
  NL := U16(FGsub, SetP);
  for L := 0 to NL - 1 do
  begin
    LP := SetP + U16(FGsub, SetP + 2 + 2 * L);
    LigG := U16(FGsub, LP);
    NC := U16(FGsub, LP + 2);
    if NC < 1 then Continue;
    SetLength(Pos, NC);
    Pos[0] := I;
    J := I;
    for K := 1 to NC - 1 do
    begin
      J := NextIdx(J, Lk);
      if (J >= 0) and ((FMask[J] and FCurMask) = 0) then J := -1; (* text15 *)
      if (J < 0) or (FG[J] <> U16(FGsub, LP + 4 + 2 * (K - 1))) then
      begin
        J := -1;
        Break;
      end;
      Pos[K] := J;
    end;
    if J < 0 then Continue;
    (* the marks passed over: after the ligature, each with the component
       it follows *)
    C := 1;
    for M := I + 1 to Pos[NC - 1] do
    begin
      if (C < NC) and (M = Pos[C]) then
      begin
        Inc(C);
        Continue;
      end;
      FComp[M] := C;
    end;
    (* a ligature of marks only (shadda + fatha) is a mark, as HarfBuzz
       has it; the font's GDEF class first *)
    AllMk := True;
    for K := 0 to NC - 1 do
      if FMk[Pos[K]] = 0 then AllMk := False;
    if GdefIsMark(LigG) >= 0 then AllMk := GdefIsMark(LigG) = 1;
    for K := NC - 1 downto 1 do Delete1(Pos[K]);
    SetGlyph(I, LigG);
    FSubF[I] := 3; (* text15: substituted and ligated *)
    FLigF[I] := Ord(not AllMk);
    FMk[I] := Ord(AllMk);
    FChanged := True;
    Next := I + 1;
    Result := True;
    Exit;
  end;
end;

function TOtGsub.ApplyReverse(Sub, I: Integer): Boolean;
var
  CI, BtCount, BtP, LaCount, LaP, GC, K, J: Integer;
  Lk: TOtSubLookup;
begin
  Result := False;
  if U16(FGsub, Sub) <> 1 then Exit;
  CI := OtCoverage(FGsub, Sub + U16(FGsub, Sub + 2), FG[I]);
  if CI < 0 then Exit;
  BtCount := U16(FGsub, Sub + 4);
  BtP := Sub + 6;
  LaCount := U16(FGsub, BtP + 2 * BtCount);
  LaP := BtP + 2 * BtCount + 2;
  GC := U16(FGsub, LaP + 2 * LaCount);
  if CI >= GC then Exit;
  FillChar(Lk, SizeOf(Lk), 0);
  J := I;
  for K := 0 to BtCount - 1 do
  begin
    J := J - 1;
    if (J < 0) or (OtCoverage(FGsub, Sub + U16(FGsub, BtP + 2 * K), FG[J]) < 0) then Exit;
  end;
  J := I;
  for K := 0 to LaCount - 1 do
  begin
    J := J + 1;
    if (J >= FN) or (OtCoverage(FGsub, Sub + U16(FGsub, LaP + 2 * K), FG[J]) < 0) then Exit;
  end;
  SetGlyph(I, U16(FGsub, LaP + 2 * LaCount + 2 + 2 * CI));
  Result := True;
end;

function TOtGsub.ApplySub(const Lk: TOtSubLookup; LType, Sub, I, Depth: Integer; out Next: Integer): Boolean;
var
  Fmt, CI, N, K, SP: Integer;
  Gs: TOtIntArray;
begin
  Result := False;
  Next := I + 1;
  if LType = 7 then
  begin
    if U16(FGsub, Sub) <> 1 then Exit;
    LType := U16(FGsub, Sub + 2);
    if LType = 7 then Exit;
    Sub := Sub + Integer(OtU32(FGsub, Sub + 4));
  end;
  Fmt := U16(FGsub, Sub);
  case LType of
    1:
      begin
        CI := OtCoverage(FGsub, Sub + U16(FGsub, Sub + 2), FG[I]);
        if CI < 0 then Exit;
        if Fmt = 1 then SetGlyph(I, (FG[I] + OtS16(FGsub, Sub + 4)) and $FFFF)
        else if Fmt = 2 then
        begin
          if CI >= U16(FGsub, Sub + 4) then Exit;
          SetGlyph(I, U16(FGsub, Sub + 6 + 2 * CI));
        end
        else Exit;
        Result := True;
      end;
    2, 3:
      begin
        if Fmt <> 1 then Exit;
        CI := OtCoverage(FGsub, Sub + U16(FGsub, Sub + 2), FG[I]);
        if (CI < 0) or (CI >= U16(FGsub, Sub + 4)) then Exit;
        SP := Sub + U16(FGsub, Sub + 6 + 2 * CI);
        N := U16(FGsub, SP);
        if LType = 3 then
        begin
          (* an alternate set: the first alternate *)
          if N < 1 then Exit;
          SetGlyph(I, U16(FGsub, SP + 2));
        end
        else
        begin
          SetLength(Gs, N);
          for K := 0 to N - 1 do Gs[K] := U16(FGsub, SP + 2 + 2 * K);
          ReplaceBy(I, Gs);
          Next := I + N;
        end;
        Result := True;
      end;
    4: if Fmt = 1 then Result := ApplyLigature(Lk, Sub, I, Next);
    5, 6: Result := ApplyContext(Lk, LType, Sub, I, Depth, Next);
    8: Result := ApplyReverse(Sub, I);
  end;
end;

function TOtGsub.ApplyLookupAt(const Lk: TOtSubLookup; I, Depth: Integer; out Next: Integer): Boolean;
var
  S: Integer;
begin
  Result := False;
  Next := I + 1;
  if (I < 0) or (I >= FN) then Exit;
  for S := 0 to Lk.NSub - 1 do
    if ApplySub(Lk, Lk.LType, Lk.Ofs + U16(FGsub, Lk.Ofs + 6 + 2 * S), I, Depth, Next) then
    begin
      Result := True;
      Exit;
    end;
  Next := I + 1;
end;

(* ---- features and scripts ---- *)

procedure AddUniqueSorted(var L: TOtIntArray; V: Integer);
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

procedure LangSysLookups(const D: TBytes; LS, FL: Integer; const Feats: string; var L: TOtIntArray);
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
    T := OtTag(D, FL + 2 + 6 * FI);
    if Pos(' ' + T + ' ', Feats) < 1 then Continue;
    F := FL + U16(D, FL + 2 + 6 * FI + 4);
    for J := 0 to U16(D, F + 2) - 1 do AddUniqueSorted(L, U16(D, F + 4 + 2 * J));
  end;
end;

function TOtGsub.CollectLookups(const ScriptTag, LangTag, Feats: string; out L: TOtIntArray): Boolean;
var
  SL, FL, N, I, J, Sc, LS, NL: Integer;
  Done: Boolean;
begin
  Result := False;
  SetLength(L, 0);
  SL := U16(FGsub, 4);
  FL := U16(FGsub, 6);
  N := U16(FGsub, SL);
  for I := 0 to N - 1 do
  begin
    if OtTag(FGsub, SL + 2 + 6 * I) <> ScriptTag then Continue;
    Sc := SL + U16(FGsub, SL + 2 + 6 * I + 4);
    LS := U16(FGsub, Sc);
    NL := U16(FGsub, Sc + 2);
    Result := True;
    Done := False;
    if (LangTag <> '') and (LangTag <> 'dflt') then
      for J := 0 to NL - 1 do
        if OtTag(FGsub, Sc + 4 + 6 * J) = LangTag then
        begin
          LangSysLookups(FGsub, Sc + U16(FGsub, Sc + 4 + 6 * J + 4), FL, Feats, L);
          Done := True;
          Break;
        end;
    if Done then Exit;
    if LS <> 0 then LangSysLookups(FGsub, Sc + LS, FL, Feats, L)
    else
      for J := 0 to NL - 1 do
        if OtTag(FGsub, Sc + 4 + 6 * J) = 'dflt' then
        begin
          LangSysLookups(FGsub, Sc + U16(FGsub, Sc + 4 + 6 * J + 4), FL, Feats, L);
          Break;
        end;
    Exit;
  end;
end;

function TOtGsub.LookupsFor(const Script, Lang, Feats: string): TOtIntArray;
var
  K: Integer;
  B: TOtSubLookups;
  S, Key, Lg: string;
  Tags: TStringList;
begin
  Result := nil;
  if not FOk then Exit;
  S := Script;
  if S = '' then S := 'DFLT';
  Lg := Lang;
  while (Lg <> '') and (Length(Lg) < 4) do Lg := Lg + ' ';
  Key := S + '|' + Lg + '|' + Feats;
  K := FCache.IndexOf(Key);
  if K >= 0 then
  begin
    Result := TOtSubLookups(FCache.Objects[K]).L;
    Exit;
  end;
  B := TOtSubLookups.Create;
  Tags := TStringList.Create;
  try
    Tags.Text := OtScriptTags(S);
    for K := 0 to Tags.Count - 1 do
      if (Length(Tags[K]) = 4) and CollectLookups(Tags[K], Lg, ' ' + Feats + ' ', B.L) then Break;
  finally
    Tags.Free;
  end;
  FCache.AddObject(Key, B);
  Result := B.L;
end;

(* ---- applying ---- *)

function TOtGsub.Apply(const Script, Lang, Feats: string; var Glyphs, Clusters, Marks: TOtIntArray;
  out LigComps: TOtIntArray): Boolean;
var
  L, LM: TOtIntArray;
  I: Integer;
begin
  StartRun(Length(Glyphs));
  for I := 0 to FN - 1 do
  begin
    FG[I] := Glyphs[I];
    if I <= High(Clusters) then FCl[I] := Clusters[I] else FCl[I] := I;
    if I <= High(Marks) then FMk[I] := Marks[I] else FMk[I] := 0;
  end;
  FPerSyl := False;
  L := LookupsFor(Script, Lang, Feats);
  SetLength(LM, Length(L));
  for I := 0 to High(LM) do LM[I] := -1;
  RunLookups(L, LM);
  Result := FChanged;
  Glyphs := FG;
  Clusters := FCl;
  Marks := FMk;
  LigComps := FComp;
  FG := nil;
  FCl := nil;
  FMk := nil;
  FLigF := nil;
  FComp := nil;
end;

(* ---- text15: stages, masks, syllables ---- *)

procedure TOtGsub.StartRun(N: Integer);
var
  I: Integer;
begin
  FN := N;
  SetLength(FG, FN);
  SetLength(FCl, FN);
  SetLength(FMk, FN);
  SetLength(FLigF, FN);
  SetLength(FComp, FN);
  SetLength(FMask, FN);
  SetLength(FSyl, FN);
  SetLength(FAux, FN);
  SetLength(FSubF, FN);
  for I := 0 to FN - 1 do
  begin
    FG[I] := 0;
    FCl[I] := I;
    FMk[I] := 0;
    FLigF[I] := 0;
    FComp[I] := 0;
    FMask[I] := -1;
    FSyl[I] := 0;
    FAux[I] := 0;
    FSubF[I] := 0;
  end;
  FChanged := False;
  FCurMask := -1;
end;

(* the lookups L (lookup-list order) with their masks LM over the run *)
procedure TOtGsub.RunLookups(const L, LM: TOtIntArray);
var
  I, J, S, Nx, Sub, T: Integer;
  Lk: TOtSubLookup;
begin
  for J := 0 to High(L) do
  begin
    if not GetLookup(L[J], Lk) then Continue;
    FCurMask := LM[J];
    (* the type of an extension lookup is its subtables' *)
    T := Lk.LType;
    if (T = 7) and (Lk.NSub > 0) then
    begin
      Sub := Lk.Ofs + U16(FGsub, Lk.Ofs + 6);
      T := U16(FGsub, Sub + 2);
    end;
    if T = 8 then
    begin
      I := FN - 1;
      while I >= 0 do
      begin
        if ((FMask[I] and FCurMask) <> 0) and not Skip(I, Lk) then
          for S := 0 to Lk.NSub - 1 do
            if ApplySub(Lk, Lk.LType, Lk.Ofs + U16(FGsub, Lk.Ofs + 6 + 2 * S), I, 0, Nx) then Break;
        Dec(I);
      end;
    end
    else
    begin
      I := 0;
      while I < FN do
        if ((FMask[I] and FCurMask) <> 0) and not Skip(I, Lk) and ApplyLookupAt(Lk, I, 0, Nx) then I := Nx
        else Inc(I);
    end;
  end;
  FCurMask := -1;
end;

function TOtGsub.ApplyStage(const Script, Lang, Feats: string; const Masks: array of Integer; PerSyl: Boolean;
  var Run: TOtRun): Boolean;
var
  L, LM, FL: TOtIntArray;
  Tags: TStringList;
  I, K, J, M, P: Integer;
begin
  Result := False;
  if not FOk then Exit;
  (* the lookups of each feature, merged in lookup-list order with the
     features' masks *)
  SetLength(L, 0);
  SetLength(LM, 0);
  Tags := TStringList.Create;
  try
    Tags.Delimiter := ' ';
    Tags.StrictDelimiter := True;
    Tags.DelimitedText := Feats;
    for K := 0 to Tags.Count - 1 do
    begin
      if Tags[K] = '' then Continue;
      if K <= High(Masks) then M := Masks[K] else M := -1;
      FL := LookupsFor(Script, Lang, Tags[K]);
      for I := 0 to High(FL) do
      begin
        P := -1;
        for J := 0 to High(L) do
          if L[J] = FL[I] then
          begin
            P := J;
            Break;
          end;
        if P >= 0 then LM[P] := LM[P] or M
        else
        begin
          SetLength(L, Length(L) + 1);
          SetLength(LM, Length(LM) + 1);
          J := High(L);
          while (J > 0) and (L[J - 1] > FL[I]) do
          begin
            L[J] := L[J - 1];
            LM[J] := LM[J - 1];
            Dec(J);
          end;
          L[J] := FL[I];
          LM[J] := M;
        end;
      end;
    end;
  finally
    Tags.Free;
  end;
  if Length(L) = 0 then Exit;
  StartRun(Length(Run.G));
  for I := 0 to FN - 1 do
  begin
    FG[I] := Run.G[I];
    if I <= High(Run.Cl) then FCl[I] := Run.Cl[I];
    if I <= High(Run.Mk) then FMk[I] := Run.Mk[I];
    if I <= High(Run.Mask) then FMask[I] := Run.Mask[I];
    if I <= High(Run.Syl) then FSyl[I] := Run.Syl[I];
    if I <= High(Run.Aux) then FAux[I] := Run.Aux[I];
    if I <= High(Run.Lig) then FLigF[I] := Run.Lig[I];
    if I <= High(Run.Subst) then FSubF[I] := Run.Subst[I];
    if I <= High(Run.Comp) then FComp[I] := Run.Comp[I];
  end;
  FPerSyl := PerSyl;
  RunLookups(L, LM);
  FPerSyl := False;
  Result := FChanged;
  Run.G := FG;
  Run.Cl := FCl;
  Run.Mk := FMk;
  Run.Mask := FMask;
  Run.Syl := FSyl;
  Run.Aux := FAux;
  Run.Lig := FLigF;
  Run.Subst := FSubF;
  Run.Comp := FComp;
  FG := nil;
  FCl := nil;
  FMk := nil;
  FLigF := nil;
  FComp := nil;
  FMask := nil;
  FSyl := nil;
  FAux := nil;
  FSubF := nil;
end;

function TOtGsub.WouldSubstitute(const Script, Lang, Feat: string; const Glyphs: array of Integer): Boolean;
var
  Run: TOtRun;
  I: Integer;
begin
  Result := False;
  if not FOk or (Length(Glyphs) = 0) then Exit;
  SetLength(Run.G, Length(Glyphs));
  for I := 0 to High(Glyphs) do Run.G[I] := Glyphs[I];
  SetLength(Run.Mk, Length(Glyphs));
  for I := 0 to High(Glyphs) do Run.Mk[I] := 0;
  Result := ApplyStage(Script, Lang, Feat, [-1], False, Run);
  (* a sequence: a ligature of it, or a change past its first glyph *)
  if Result and (Length(Glyphs) > 1) and (Length(Run.G) >= Length(Glyphs)) then
  begin
    Result := False;
    for I := 1 to High(Glyphs) do
      if Run.G[I] <> Glyphs[I] then Result := True;
  end;
end;

function TOtGsub.HasFeature(const Script, Lang, Feat: string): Boolean;
begin
  Result := Length(LookupsFor(Script, Lang, Feat)) > 0;
end;

function TOtGsub.ScriptTagUsed(const Script, Lang: string): string;
var
  K, SL, N, I: Integer;
  Tags: TStringList;
  S: string;
begin
  Result := '';
  if not FOk then Exit;
  S := Script;
  if S = '' then S := 'DFLT';
  SL := U16(FGsub, 4);
  N := U16(FGsub, SL);
  Tags := TStringList.Create;
  try
    Tags.Text := OtScriptTags(S);
    for K := 0 to Tags.Count - 1 do
      if Length(Tags[K]) = 4 then
        for I := 0 to N - 1 do
          if OtTag(FGsub, SL + 2 + 6 * I) = Tags[K] then
          begin
            Result := Tags[K];
            Exit;
          end;
  finally
    Tags.Free;
  end;
end;
(* ---- end text15 ---- *)

end.
