unit ImgOtKern;

(*
  FMXPaint - kerning from a font's own tables, platform neutral, for live
  text (ImgTextLayer: TTxRasterizer.FontKerning).

    - OpenType GPOS: the lookups of the 'kern' feature for the script of
      the pair (the first character's, or the second's when the first is
      common; the script's default language system; a font without the
      script: DFLT, dflt, then latn, as HarfBuzz chooses), pair
      adjustment lookups (type 2)
      in format 1 (glyph pairs) and format 2 (class pairs), also inside
      extension lookups (type 9). The first subtable that covers the
      pair applies, as in HarfBuzz; the value is the first glyph's
      XAdvance (placements and device tables are not used: they do not
      change where the next glyph goes).
    - the legacy 'kern' table (the Microsoft version 0 and Apple version
      1 headers, horizontal format 0 subtables), used when GPOS has no
      'kern' lookups for the script (also as HarfBuzz does).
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

  TOtKern = class
  private
    FCmap, FGpos, FKern: TBytes;
    FUpem: Integer;
    FCmapSub: Integer;      (* offset of the chosen cmap subtable, -1 = none *)
    FCmapSymbol: Boolean;
    FScripts: TStringList;  (* script tag -> lookup list (TOtLookups) *)
    FGposKern: Boolean;
    function LookupsFor(const Script: string): TOtIntArray;
    function CollectKernLookups(const ScriptTag: string; out L: TOtIntArray): Boolean;
    function ApplyPairSub(Sub, LType, G1, G2: Integer; out Adv: Integer): Boolean;
    function KernTableValue(G1, G2: Integer): Integer;
    procedure ChooseCmap;
  public
    constructor Create;
    destructor Destroy; override;
    (* the tables (any may be empty); False when there is nothing to kern
       with (no cmap, or neither a GPOS 'kern' feature nor a kern table) *)
    function LoadTables(const Cmap, Head, Gpos, Kern: TBytes): Boolean;
    (* the same from a .ttf / .otf / .ttc file's bytes *)
    function LoadFont(const Font: TBytes; FontIndex: Integer = 0): Boolean;
    function GlyphOf(C: Cardinal): Integer;
    (* the kerning of the glyph pair in font units (Script: an OpenType
       script tag, '' = DFLT) *)
    function GlyphKern(G1, G2: Integer; const Script: string = ''): Integer;
    (* the kerning of the character pair in font units *)
    function CharKern(C1, C2: Cardinal): Integer;
    property UnitsPerEm: Integer read FUpem;
    (* True when the font has a GPOS 'kern' feature (the kern table is
       then not used) *)
    property HasGposKern: Boolean read FGposKern;
  end;

(* the table Tag ('GPOS') of the font (FontIndex for collections) *)
function SfntTable(const Font: TBytes; const Tag: string; FontIndex: Integer; out Data: TBytes): Boolean;
(* the OpenType script tag of a character ('latn', 'cyrl', 'grek', 'hebr',
   'arab', ...; 'DFLT' for common characters) *)
function OtScriptOf(C: Cardinal): string;

implementation

type
  TOtLookups = class
    L: TOtIntArray;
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

function OtScriptOf(C: Cardinal): string;
begin
  if ((C >= $41) and (C <= $5A)) or ((C >= $61) and (C <= $7A)) or ((C >= $C0) and (C <= $24F)) or
    ((C >= $1E00) and (C <= $1EFF)) or ((C >= $FB00) and (C <= $FB06)) then Result := 'latn'
  else if (C >= $370) and (C <= $3FF) then Result := 'grek'
  else if (C >= $1F00) and (C <= $1FFF) then Result := 'grek'
  else if (C >= $400) and (C <= $52F) then Result := 'cyrl'
  else if ((C >= $590) and (C <= $5FF)) or ((C >= $FB1D) and (C <= $FB4F)) then Result := 'hebr'
  else if ((C >= $600) and (C <= $6FF)) or ((C >= $750) and (C <= $77F)) or ((C >= $FB50) and (C <= $FDFF)) or
    ((C >= $FE70) and (C <= $FEFF)) then Result := 'arab'
  else if (C >= $E00) and (C <= $E7F) then Result := 'thai'
  else if (C >= $900) and (C <= $97F) then Result := 'dev2'
  else Result := 'DFLT';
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
end;

destructor TOtKern.Destroy;
begin
  FScripts.Free;
  inherited;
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

(* the coverage index of G in the coverage table at P, -1 = not covered *)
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

function BitCount(V: Integer): Integer;
begin
  Result := 0;
  while V <> 0 do
  begin
    Inc(Result, V and 1);
    V := V shr 1;
  end;
end;

(* the XAdvance in a value record of format VF at P (0 when absent) *)
function XAdvance(const D: TBytes; P, VF: Integer): Integer;
begin
  if (VF and 4) = 0 then Result := 0
  else Result := S16(D, P + 2 * BitCount(VF and 3));
end;

function TOtKern.ApplyPairSub(Sub, LType, G1, G2: Integer; out Adv: Integer): Boolean;
var
  Fmt, Cov, VF1, VF2, Sz1, Sz2, CI, PS, N, Lo, Hi, Mid, V, C1, C2, NC1, NC2: Integer;
begin
  Result := False;
  Adv := 0;
  if LType = 9 then
  begin
    if U16(FGpos, Sub) <> 1 then Exit;
    LType := U16(FGpos, Sub + 2);
    Sub := Sub + Integer(U32(FGpos, Sub + 4));
  end;
  if LType <> 2 then Exit;
  Fmt := U16(FGpos, Sub);
  Cov := Sub + U16(FGpos, Sub + 2);
  VF1 := U16(FGpos, Sub + 4);
  VF2 := U16(FGpos, Sub + 6);
  Sz1 := 2 * BitCount(VF1);
  Sz2 := 2 * BitCount(VF2);
  CI := CoverageIndex(FGpos, Cov, G1);
  if CI < 0 then Exit;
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
      if G2 < V then Hi := Mid - 1
      else if G2 > V then Lo := Mid + 1
      else
      begin
        Adv := XAdvance(FGpos, PS + 2 + Mid * (2 + Sz1 + Sz2) + 2, VF1);
        Result := True;
        Exit;
      end;
    end;
  end
  else if Fmt = 2 then
  begin
    C1 := ClassOf(FGpos, Sub + U16(FGpos, Sub + 8), G1);
    C2 := ClassOf(FGpos, Sub + U16(FGpos, Sub + 10), G2);
    NC1 := U16(FGpos, Sub + 12);
    NC2 := U16(FGpos, Sub + 14);
    if (C1 >= NC1) or (C2 >= NC2) then Exit;
    Adv := XAdvance(FGpos, Sub + 16 + (C1 * NC2 + C2) * (Sz1 + Sz2), VF1);
    Result := True;
  end;
end;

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

(* the lookups of the 'kern' features of a language system at P *)
procedure LangSysKern(const D: TBytes; LS, FL: Integer; var L: TOtIntArray; var Found: Boolean);
var
  I, J, N, FI, F, Req: Integer;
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
    if Tag4(D, FL + 2 + 6 * FI) <> 'kern' then Continue;
    Found := True;
    F := FL + U16(D, FL + 2 + 6 * FI + 4);
    for J := 0 to U16(D, F + 2) - 1 do AddUnique(L, U16(D, F + 4 + 2 * J));
  end;
end;

function TOtKern.CollectKernLookups(const ScriptTag: string; out L: TOtIntArray): Boolean;
var
  SL, FL, N, I, J, Sc, LS: Integer;
  Found: Boolean;
begin
  Result := False;
  SetLength(L, 0);
  SL := U16(FGpos, 4);
  FL := U16(FGpos, 6);
  N := U16(FGpos, SL);
  for I := 0 to N - 1 do
  begin
    if ScriptTag = '*' then
    begin
      Sc := SL + U16(FGpos, SL + 2 + 6 * I + 4);
      LS := U16(FGpos, Sc);
      if LS <> 0 then LangSysKern(FGpos, Sc + LS, FL, L, Result);
      for J := 0 to U16(FGpos, Sc + 2) - 1 do
        LangSysKern(FGpos, Sc + U16(FGpos, Sc + 4 + 6 * J + 4), FL, L, Result);
      Continue;
    end;
    if Tag4(FGpos, SL + 2 + 6 * I) <> ScriptTag then Continue;
    (* the script is there: its lookups, even none *)
    Result := True;
    Sc := SL + U16(FGpos, SL + 2 + 6 * I + 4);
    LS := U16(FGpos, Sc);
    if LS <> 0 then LangSysKern(FGpos, Sc + LS, FL, L, Found)
    else
      (* no default language system: the one tagged 'dflt' *)
      for J := 0 to U16(FGpos, Sc + 2) - 1 do
        if Tag4(FGpos, Sc + 4 + 6 * J) = 'dflt' then
        begin
          LangSysKern(FGpos, Sc + U16(FGpos, Sc + 4 + 6 * J + 4), FL, L, Found);
          Break;
        end;
    Exit;
  end;
end;

function TOtKern.LookupsFor(const Script: string): TOtIntArray;
var
  K: Integer;
  B: TOtLookups;
  S: string;
begin
  S := Script;
  if S = '' then S := 'DFLT';
  K := FScripts.IndexOf(S);
  if K >= 0 then
  begin
    Result := TOtLookups(FScripts.Objects[K]).L;
    Exit;
  end;
  (* the script, else DFLT, dflt, latn (as HarfBuzz chooses) *)
  B := TOtLookups.Create;
  if not CollectKernLookups(S, B.L) then
    if (S <> 'dev2') or not CollectKernLookups('deva', B.L) then
      if not CollectKernLookups('DFLT', B.L) then
        if not CollectKernLookups('dflt', B.L) then
          CollectKernLookups('latn', B.L);
  FScripts.AddObject(S, B);
  Result := B.L;
end;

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

function TOtKern.GlyphKern(G1, G2: Integer; const Script: string): Integer;
var
  L: TOtIntArray;
  I, J, LL, LP, LT, NS, Adv: Integer;
begin
  Result := 0;
  if (G1 <= 0) or (G2 <= 0) then Exit;
  if FGposKern then L := LookupsFor(Script) else SetLength(L, 0);
  if Length(L) > 0 then
  begin
    LL := U16(FGpos, 8);
    for I := 0 to High(L) do
    begin
      if L[I] >= U16(FGpos, LL) then Continue;
      LP := LL + U16(FGpos, LL + 2 + 2 * L[I]);
      LT := U16(FGpos, LP);
      if (LT <> 2) and (LT <> 9) then Continue;
      NS := U16(FGpos, LP + 4);
      for J := 0 to NS - 1 do
        if ApplyPairSub(LP + U16(FGpos, LP + 6 + 2 * J), LT, G1, G2, Adv) then
        begin
          Inc(Result, Adv);
          Break;
        end;
    end;
  end
  else Result := KernTableValue(G1, G2);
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
var
  L: TOtIntArray;
begin
  FCmap := Cmap;
  FGpos := Gpos;
  FKern := Kern;
  FScripts.Clear;
  FUpem := U16(Head, 18);
  if (FUpem < 16) or (FUpem > 16384) then FUpem := 1000;
  ChooseCmap;
  FGposKern := (Length(FGpos) >= 10) and (U16(FGpos, 0) = 1) and CollectKernLookups('*', L) and (Length(L) > 0);
  Result := (FCmapSub >= 0) and (FGposKern or (Length(FKern) >= 4));
end;

function TOtKern.LoadFont(const Font: TBytes; FontIndex: Integer): Boolean;
var
  C, H, G, K: TBytes;
begin
  SfntTable(Font, 'cmap', FontIndex, C);
  SfntTable(Font, 'head', FontIndex, H);
  SfntTable(Font, 'GPOS', FontIndex, G);
  SfntTable(Font, 'kern', FontIndex, K);
  Result := LoadTables(C, H, G, K);
end;

end.
