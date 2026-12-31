unit ImgPdfCMaps;

(*
  FMXPaint - pdf15: the predefined CJK CMaps bundled with the PDF reader
  (ISO 32000-1 table 118: GB-EUC-H ... UniKS-UTF16-V, and the CMaps they
  use), packed from Adobe's cmap-resources (BSD-3-Clause; the licence is
  in ImgPdfCMapData.inc) by tests/TestPdf15_cmappack.py: 59 CMaps, 181 KB
  deflated. Unpacked when first used.

  Packed format (all numbers unsigned LEB128 varints, S = zigzag):
    count, then per CMap:
      name, usecmap name, Ordering: a length byte and the characters;
      WMode byte; codespace count, then (bytes, lo, hi);
      derived byte: 1 = the 2-byte part of the named CMap less removed
        code ranges (count, then (gap, length) from the previous end)
        - used for UniXX-UCS2-H from UniXX-UTF16-H;
      range count, then (bytes, S(lo - previous end), hi - lo,
        S(CID - expected CID)); the previous end resets with the byte
        length; later ranges override earlier ones.
  The CID to Unicode tables of the four collections (for fonts that are
  not embedded) are the inverse of UniXX-UTF16-H.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}

interface

uses
  SysUtils, Classes;

type
  TPdfBCSpace = record
    NBytes: Integer;
    Lo, Hi: Cardinal;
  end;
  TPdfBCRange = record
    NBytes: Integer;
    Lo, Hi: Cardinal;
    CID: Integer;
  end;
  TPdfBCSpaceArray = array of TPdfBCSpace;
  TPdfBCRangeArray = array of TPdfBCRange;
  TPdfBCCardArray = array of Cardinal;

(* a bundled CMap by name (without its usecmap's ranges); False when it is
   not bundled *)
function PdfBundledCMap(const Name: string; out UseCMap, Ordering: string; out WMode: Integer;
  out Spaces: TPdfBCSpaceArray; out Ranges: TPdfBCRangeArray): Boolean;
(* CID -> Unicode code point (0 = none) for Japan1, GB1, CNS1, Korea1 *)
function PdfBundledCidToUnicode(const Ordering: string): TPdfBCCardArray;
function PdfBundledCMapNames: TStringList;   (* owned by the unit *)

implementation

uses
  ImgZlib;

{$I ImgPdfCMapData.inc}

type
  TBCEntry = record
    Name, Use, Ordering, Base: string;
    WMode: Integer;
    Spaces: TPdfBCSpaceArray;
    Ranges: TPdfBCRangeArray;
    Removed: TPdfBCRangeArray;   (* derived: code ranges taken out of Base *)
  end;
  TBCEntryArray = array of TBCEntry;

var
  GLoaded: Boolean = False;
  GEntries: TBCEntryArray;
  GNames: TStringList = nil;
  GCidUni: array[0..3] of TPdfBCCardArray;
  GCidUniDone: array[0..3] of Boolean;

function B64Val(C: Char): Integer;
begin
  case C of
    'A'..'Z': Result := Ord(C) - Ord('A');
    'a'..'z': Result := Ord(C) - Ord('a') + 26;
    '0'..'9': Result := Ord(C) - Ord('0') + 52;
    '+': Result := 62;
    '/': Result := 63;
  else
    Result := -1;
  end;
end;

function Unpack: TBytes;
var
  Z: TBytes;
  I, J, N, V, Acc, Bits: Integer;
  S: string;
begin
  SetLength(Z, PdfCMapPackedLen + 4);
  N := 0;
  Acc := 0;
  Bits := 0;
  for I := 0 to High(PdfCMapPacked) do
  begin
    S := PdfCMapPacked[I];
    for J := 1 to Length(S) do
    begin
      V := B64Val(S[J]);
      if V < 0 then Continue;
      Acc := ((Acc shl 6) or V) and $FFFFFF;
      Inc(Bits, 6);
      if Bits >= 8 then
      begin
        Dec(Bits, 8);
        if N < Length(Z) then Z[N] := (Acc shr Bits) and $FF;
        Inc(N);
      end;
    end;
  end;
  if N > PdfCMapPackedLen then N := PdfCMapPackedLen;
  SetLength(Z, N);
  Result := ZDecompress(Z);
end;

type
  TBCReader = record
    D: TBytes;
    P: Integer;
  end;

function RdByte(var R: TBCReader): Integer;
begin
  if R.P < Length(R.D) then
  begin
    Result := R.D[R.P];
    Inc(R.P);
  end
  else
    Result := 0;
end;

function RdU(var R: TBCReader): Int64;
var
  B, Sh: Integer;
begin
  Result := 0;
  Sh := 0;
  repeat
    B := RdByte(R);
    if Sh < 63 then Result := Result or (Int64(B and $7F) shl Sh);
    Inc(Sh, 7);
  until (B and $80) = 0;
end;

function RdS(var R: TBCReader): Int64;
var
  U: Int64;
begin
  U := RdU(R);
  if (U and 1) = 0 then Result := U shr 1 else Result := -(U shr 1) - 1;
end;

function RdStr(var R: TBCReader): string;
var
  N, I: Integer;
begin
  N := RdByte(R);
  SetLength(Result, N);
  for I := 1 to N do Result[I] := Char(RdByte(R));
end;

procedure Load;
var
  R: TBCReader;
  N, I, K, M: Integer;
  PE: Cardinal;
  PC, PN, NB: Integer;
  E: TBCEntry;
begin
  if GLoaded then Exit;
  GLoaded := True;
  GNames := TStringList.Create;
  try
    R.D := Unpack;
  except
    R.D := nil;
  end;
  R.P := 0;
  if Length(R.D) = 0 then Exit;
  N := Integer(RdU(R));
  SetLength(GEntries, N);
  for I := 0 to N - 1 do
  begin
    E.Name := RdStr(R);
    E.Use := RdStr(R);
    E.Ordering := RdStr(R);
    E.WMode := RdByte(R);
    M := Integer(RdU(R));
    SetLength(E.Spaces, M);
    for K := 0 to M - 1 do
    begin
      E.Spaces[K].NBytes := RdByte(R);
      E.Spaces[K].Lo := Cardinal(RdU(R));
      E.Spaces[K].Hi := Cardinal(RdU(R));
    end;
    E.Base := '';
    E.Removed := nil;
    if RdByte(R) = 1 then
    begin
      E.Base := RdStr(R);
      M := Integer(RdU(R));
      SetLength(E.Removed, M);
      PE := 0;
      for K := 0 to M - 1 do
      begin
        E.Removed[K].NBytes := 2;
        E.Removed[K].Lo := Cardinal(PE + RdU(R));
        E.Removed[K].Hi := Cardinal(E.Removed[K].Lo + RdU(R));
        E.Removed[K].CID := 0;
        PE := E.Removed[K].Hi + 1;
      end;
    end;
    M := Integer(RdU(R));
    SetLength(E.Ranges, M);
    PE := 0;
    PC := 0;
    PN := 0;
    for K := 0 to M - 1 do
    begin
      NB := RdByte(R);
      if NB <> PN then
      begin
        PE := 0;
        PN := NB;
      end;
      E.Ranges[K].NBytes := NB;
      E.Ranges[K].Lo := Cardinal(Int64(PE) + RdS(R));
      E.Ranges[K].Hi := Cardinal(E.Ranges[K].Lo + RdU(R));
      E.Ranges[K].CID := Integer(PC + RdS(R));
      PE := E.Ranges[K].Hi + 1;
      PC := E.Ranges[K].CID + Integer(E.Ranges[K].Hi - E.Ranges[K].Lo) + 1;
    end;
    GEntries[I] := E;
    GNames.Add(E.Name);
  end;
end;

function FindEntry(const Name: string): Integer;
var
  I: Integer;
begin
  Load;
  Result := -1;
  for I := 0 to High(GEntries) do
    if GEntries[I].Name = Name then
    begin
      Result := I;
      Exit;
    end;
end;

(* the 2-byte ranges of Base less the removed code ranges (both sorted) *)
function DerivedRanges(const Base: TPdfBCRangeArray; const Removed: TPdfBCRangeArray): TPdfBCRangeArray;
var
  I, K, N: Integer;
  Lo, Hi: Cardinal;
  CID: Integer;

  procedure Emit(L, H: Cardinal; C: Integer);
  begin
    if N >= Length(Result) then SetLength(Result, N * 2 + 64);
    Result[N].NBytes := 2;
    Result[N].Lo := L;
    Result[N].Hi := H;
    Result[N].CID := C;
    Inc(N);
  end;

begin
  Result := nil;
  N := 0;
  K := 0;
  for I := 0 to High(Base) do
  begin
    if Base[I].NBytes <> 2 then Continue;
    Lo := Base[I].Lo;
    Hi := Base[I].Hi;
    CID := Base[I].CID;
    while (K < Length(Removed)) and (Removed[K].Hi < Lo) do Inc(K);
    while Lo <= Hi do
    begin
      while (K < Length(Removed)) and (Removed[K].Hi < Lo) do Inc(K);
      if (K >= Length(Removed)) or (Removed[K].Lo > Hi) then
      begin
        Emit(Lo, Hi, CID);
        Break;
      end;
      if Removed[K].Lo > Lo then
      begin
        Emit(Lo, Removed[K].Lo - 1, CID);
        Inc(CID, Integer(Removed[K].Lo - Lo));
        Lo := Removed[K].Lo;
      end;
      (* skip the removed part *)
      if Removed[K].Hi >= Hi then Break;
      Inc(CID, Integer(Removed[K].Hi + 1 - Lo));
      Lo := Removed[K].Hi + 1;
    end;
  end;
  SetLength(Result, N);
end;

function PdfBundledCMap(const Name: string; out UseCMap, Ordering: string; out WMode: Integer;
  out Spaces: TPdfBCSpaceArray; out Ranges: TPdfBCRangeArray): Boolean;
var
  I, B, K: Integer;
  Base: TPdfBCRangeArray;
begin
  UseCMap := '';
  Ordering := '';
  WMode := 0;
  Spaces := nil;
  Ranges := nil;
  I := FindEntry(Name);
  Result := I >= 0;
  if not Result then Exit;
  UseCMap := GEntries[I].Use;
  Ordering := GEntries[I].Ordering;
  WMode := GEntries[I].WMode;
  Spaces := Copy(GEntries[I].Spaces, 0, Length(GEntries[I].Spaces));
  if GEntries[I].Base <> '' then
  begin
    B := FindEntry(GEntries[I].Base);
    if B >= 0 then Base := DerivedRanges(GEntries[B].Ranges, GEntries[I].Removed)
    else Base := nil;
    SetLength(Ranges, Length(Base) + Length(GEntries[I].Ranges));
    for K := 0 to High(Base) do Ranges[K] := Base[K];
    for K := 0 to High(GEntries[I].Ranges) do Ranges[Length(Base) + K] := GEntries[I].Ranges[K];
  end
  else
    Ranges := Copy(GEntries[I].Ranges, 0, Length(GEntries[I].Ranges));
end;

function PdfBundledCidToUnicode(const Ordering: string): TPdfBCCardArray;
var
  O, I, K, MaxCid: Integer;
  Src: string;
  U: Cardinal;
  E, Pass: Integer;

  (* UTF-16BE code -> code point *)
  function CodePoint(NB: Integer; C: Cardinal): Cardinal;
  begin
    if NB = 4 then
      Result := ((((C shr 16) and $3FF) shl 10) or (C and $3FF)) + $10000
    else
      Result := C;
  end;

begin
  Result := nil;
  if Ordering = 'Japan1' then O := 0
  else if Ordering = 'GB1' then O := 1
  else if Ordering = 'CNS1' then O := 2
  else if Ordering = 'Korea1' then O := 3
  else Exit;
  if not GCidUniDone[O] then
  begin
    GCidUniDone[O] := True;
    case O of
      0: Src := 'UniJIS-UTF16-H';
      1: Src := 'UniGB-UTF16-H';
      2: Src := 'UniCNS-UTF16-H';
    else
      Src := 'UniKS-UTF16-H';
    end;
    (* the horizontal CMap, then the vertical one's own ranges for the
       CIDs of vertical forms (to the character they are a form of) *)
    MaxCid := 0;
    for Pass := 0 to 1 do
    begin
      if Pass = 0 then E := FindEntry(Src) else E := FindEntry(Copy(Src, 1, Length(Src) - 1) + 'V');
      if E < 0 then Continue;
      for I := 0 to High(GEntries[E].Ranges) do
        with GEntries[E].Ranges[I] do
          if CID + Integer(Hi - Lo) > MaxCid then MaxCid := CID + Integer(Hi - Lo);
    end;
    if MaxCid > 70000 then MaxCid := 70000;
    SetLength(GCidUni[O], MaxCid + 1);
    for I := 0 to MaxCid do GCidUni[O][I] := 0;
    for Pass := 0 to 1 do
    begin
      if Pass = 0 then E := FindEntry(Src) else E := FindEntry(Copy(Src, 1, Length(Src) - 1) + 'V');
      if E < 0 then Continue;
      (* the lowest code wins: BMP before supplementary *)
      for I := High(GEntries[E].Ranges) downto 0 do
        with GEntries[E].Ranges[I] do
          for K := 0 to Integer(Hi - Lo) do
            if (CID + K >= 0) and (CID + K <= MaxCid) then
            begin
              U := CodePoint(NBytes, Lo + Cardinal(K));
              if (GCidUni[O][CID + K] = 0) or ((Pass = 0) and (U < GCidUni[O][CID + K])) then
                GCidUni[O][CID + K] := U;
            end;
    end;
  end;
  Result := GCidUni[O];
end;

function PdfBundledCMapNames: TStringList;
begin
  Load;
  Result := GNames;
end;

initialization

finalization
  GNames.Free;
end.
