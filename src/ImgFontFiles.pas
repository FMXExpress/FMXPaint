unit ImgFontFiles;

(*
  FMXPaint - text4: finds the file of an installed font by its family and
  style, platform neutral, for the font tables of live text where the
  platform's font data cannot be read directly (TextFontFileHook in
  ImgTextLayer: Android's /system/fonts, Linux without fontconfig, and
  as the fallback elsewhere).

  The font directories (TxFontDirs; the platform's usual ones by default)
  are searched once, recursively, for .ttf / .otf / .ttc / .otc files;
  of each face only the table directory and the 'name', 'OS/2' and 'head'
  tables are read: the family (the typographic family, name ID 16, and
  the legacy one, ID 1), the full name (4) and PostScript name (6), the
  weight (OS/2 usWeightClass) and italic (OS/2 fsSelection, else head
  macStyle). A request matches a face whose family, full name or
  PostScript name is the requested family (any case); among them the
  closest weight (700 for bold, 400 otherwise) and the right slant win,
  as a platform font matcher chooses.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math;

type
  TTxFontFace = class
    Path: string;
    Index: Integer;          (* the face in a collection *)
    Family, TypoFamily, SubFamily, FullName, PsName: string;
    Weight: Integer;         (* 100 .. 900 *)
    Italic: Boolean;
  end;

var
  (* the directories searched (set before the first search, or call
     TxFontIndexClear after changing them) *)
  TxFontDirs: TStringList = nil;

(* the platform's font directories *)
procedure TxDefaultFontDirs(L: TStrings);
(* the faces of a font file (caller frees the objects); False when it is
   not a font *)
function TxReadFontFaces(const Path: string; L: TList): Boolean;
(* the file and collection index of the face of Family that suits Bold /
   Italic best; False when no installed face has the family (the
   signature of ImgTextLayer's TextFontFileHook) *)
function TxFindFontFile(const Family: string; Bold, Italic: Boolean; out Path: string;
  out Index: Integer): Boolean;
(* forgets the index (the directories are searched again) *)
procedure TxFontIndexClear;
(* the number of faces found in the directories *)
function TxFontFaceCount: Integer;
(* ---- pdf14: an installed text face of any family (not a symbol or
   picture font), regular upright preferred, for when no named family is
   there; False when no face is installed at all ---- *)
function TxAnyFontFile(Bold, Italic: Boolean; out Path: string; out Index: Integer): Boolean;
(* ---- end pdf14 ---- *)

implementation

var
  GFaces: TList = nil;       (* TTxFontFace *)
  GNames: TStringList = nil; (* lower-case name -> TList of faces (sorted) *)

function RdU16(const D: TBytes; P: Integer): Integer;
begin
  if (P < 0) or (P + 1 >= Length(D)) then Result := 0
  else Result := (D[P] shl 8) or D[P + 1];
end;

function RdU32(const D: TBytes; P: Integer): Cardinal;
begin
  if (P < 0) or (P + 3 >= Length(D)) then Result := 0
  else Result := (Cardinal(D[P]) shl 24) or (Cardinal(D[P + 1]) shl 16) or (Cardinal(D[P + 2]) shl 8) or D[P + 3];
end;

function RdTag(const D: TBytes; P: Integer): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to 3 do
    if P + I < Length(D) then Result := Result + Chr(D[P + I]);
end;

procedure TxDefaultFontDirs(L: TStrings);
var
  H: string;
begin
  L.Clear;
{$IFDEF MSWINDOWS}
  H := GetEnvironmentVariable('WINDIR');
  if H = '' then H := 'C:\Windows';
  L.Add(IncludeTrailingPathDelimiter(H) + 'Fonts');
  H := GetEnvironmentVariable('LOCALAPPDATA');
  if H <> '' then L.Add(IncludeTrailingPathDelimiter(H) + 'Microsoft\Windows\Fonts');
{$ELSE}
  H := GetEnvironmentVariable('HOME');
{$IFDEF ANDROID}
  L.Add('/system/fonts');
  L.Add('/product/fonts');
  L.Add('/system/font');
  L.Add('/data/fonts');
{$ELSE}
{$IF DEFINED(MACOS) OR DEFINED(DARWIN)}
  L.Add('/System/Library/Fonts');
  L.Add('/Library/Fonts');
  if H <> '' then L.Add(H + '/Library/Fonts');
{$ELSE}
  if GetEnvironmentVariable('XDG_DATA_HOME') <> '' then L.Add(GetEnvironmentVariable('XDG_DATA_HOME') + '/fonts')
  else if H <> '' then L.Add(H + '/.local/share/fonts');
  if H <> '' then L.Add(H + '/.fonts');
  L.Add('/usr/local/share/fonts');
  L.Add('/usr/share/fonts');
{$IFEND}
{$ENDIF}
{$ENDIF}
end;

(* reads Len bytes at Ofs of the stream; empty on failure *)
function ReadAt(S: TStream; Ofs, Len: Int64): TBytes;
begin
  SetLength(Result, 0);
  if (Ofs < 0) or (Len <= 0) or (Len > 16 * 1024 * 1024) or (Ofs + Len > S.Size) then Exit;
  SetLength(Result, Len);
  S.Position := Ofs;
  if S.Read(Result[0], Len) <> Len then SetLength(Result, 0);
end;

(* a name record's text: UTF-16BE (platform 0 / 3) or 8-bit (platform 1) *)
function NameText(const D: TBytes; P, Len, Platform: Integer): string;
var
  I: Integer;
  U: UnicodeString;
begin
  Result := '';
  if (P < 0) or (P + Len > Length(D)) then Exit;
  if Platform = 1 then
  begin
    for I := 0 to Len - 1 do
      if D[P + I] < 128 then Result := Result + Chr(D[P + I]) else Result := Result + '?';
    Exit;
  end;
  U := '';
  I := 0;
  while I + 1 < Len do
  begin
    U := U + WideChar((D[P + I] shl 8) or D[P + I + 1]);
    Inc(I, 2);
  end;
  Result := string(U);
end;

(* the best record for name ID: Windows US English, other Windows /
   Unicode, then Macintosh *)
function NameOf(const D: TBytes; Id: Integer): string;
var
  N, I, R, Sto, Pl, En, Lg, Nid, Rank, Best: Integer;
begin
  Result := '';
  if Length(D) < 6 then Exit;
  N := RdU16(D, 2);
  Sto := RdU16(D, 4);
  Best := 0;
  for I := 0 to N - 1 do
  begin
    R := 6 + 12 * I;
    Pl := RdU16(D, R);
    En := RdU16(D, R + 2);
    Lg := RdU16(D, R + 4);
    Nid := RdU16(D, R + 6);
    if Nid <> Id then Continue;
    Rank := 0;
    if (Pl = 3) and ((En = 1) or (En = 10)) and (Lg = $409) then Rank := 4
    else if (Pl = 3) and ((En = 1) or (En = 10) or (En = 0)) then Rank := 3
    else if Pl = 0 then Rank := 2
    else if (Pl = 1) and (En = 0) and (Lg = 0) then Rank := 1;
    if Rank > Best then
    begin
      Best := Rank;
      Result := NameText(D, Sto + RdU16(D, R + 10), RdU16(D, R + 8), Pl);
    end;
  end;
  Result := Trim(Result);
end;

function ReadFace(S: TStream; Base: Int64; const Path: string; Index: Integer): TTxFontFace;
var
  Hdr, Dir, NameT, Os2, Head: TBytes;
  N, I, Sel, Mac: Integer;
  Tag: string;
  Ofs, Len: Int64;
begin
  Result := nil;
  Hdr := ReadAt(S, Base, 12);
  if Length(Hdr) < 12 then Exit;
  if not ((RdU32(Hdr, 0) = $00010000) or (RdTag(Hdr, 0) = 'OTTO') or (RdTag(Hdr, 0) = 'true')) then Exit;
  N := RdU16(Hdr, 4);
  if (N <= 0) or (N > 512) then Exit;
  Dir := ReadAt(S, Base + 12, 16 * N);
  if Length(Dir) < 16 * N then Exit;
  SetLength(NameT, 0);
  SetLength(Os2, 0);
  SetLength(Head, 0);
  for I := 0 to N - 1 do
  begin
    Tag := RdTag(Dir, 16 * I);
    Ofs := RdU32(Dir, 16 * I + 8);
    Len := RdU32(Dir, 16 * I + 12);
    if Tag = 'name' then NameT := ReadAt(S, Ofs, Len)
    else if Tag = 'OS/2' then Os2 := ReadAt(S, Ofs, Min(Len, 64))
    else if Tag = 'head' then Head := ReadAt(S, Ofs, Min(Len, 54));
  end;
  if Length(NameT) = 0 then Exit;
  Result := TTxFontFace.Create;
  Result.Path := Path;
  Result.Index := Index;
  Result.Family := NameOf(NameT, 1);
  Result.SubFamily := NameOf(NameT, 2);
  Result.FullName := NameOf(NameT, 4);
  Result.PsName := NameOf(NameT, 6);
  Result.TypoFamily := NameOf(NameT, 16);
  Result.Weight := 400;
  Result.Italic := False;
  if Length(Os2) >= 64 then
  begin
    Result.Weight := RdU16(Os2, 4);
    Sel := RdU16(Os2, 62);
    Result.Italic := (Sel and 1) <> 0;
    if (Sel and $20) <> 0 then Result.Weight := Max(Result.Weight, 700);
  end
  else if Length(Head) >= 46 then
  begin
    Mac := RdU16(Head, 44);
    if (Mac and 1) <> 0 then Result.Weight := 700;
    Result.Italic := (Mac and 2) <> 0;
  end;
  if (Result.Weight < 1) or (Result.Weight > 1000) then Result.Weight := 400;
  if (Result.Weight < 10) then Result.Weight := Result.Weight * 100;
end;

function TxReadFontFaces(const Path: string; L: TList): Boolean;
var
  S: TFileStream;
  Hdr, Offs: TBytes;
  N, I: Integer;
  F: TTxFontFace;
begin
  Result := False;
  try
    S := TFileStream.Create(Path, fmOpenRead or fmShareDenyNone);
  except
    Exit;
  end;
  try
    try
      Hdr := ReadAt(S, 0, 12);
      if Length(Hdr) < 12 then Exit;
      if RdTag(Hdr, 0) = 'ttcf' then
      begin
        N := Integer(RdU32(Hdr, 8));
        if (N <= 0) or (N > 1000) then Exit;
        Offs := ReadAt(S, 12, 4 * N);
        if Length(Offs) < 4 * N then Exit;
        for I := 0 to N - 1 do
        begin
          F := ReadFace(S, RdU32(Offs, 4 * I), Path, I);
          if F <> nil then
          begin
            L.Add(F);
            Result := True;
          end;
        end;
      end
      else
      begin
        F := ReadFace(S, 0, Path, 0);
        if F <> nil then
        begin
          L.Add(F);
          Result := True;
        end;
      end;
    except
      Result := False;
    end;
  finally
    S.Free;
  end;
end;

function IsFontFile(const Name: string): Boolean;
var
  E: string;
begin
  E := LowerCase(ExtractFileExt(Name));
  Result := (E = '.ttf') or (E = '.otf') or (E = '.ttc') or (E = '.otc');
end;

procedure ScanDir(const Dir: string; Depth: Integer; Files: TStringList);
var
  SR: TSearchRec;
  D: string;
begin
  if (Depth > 8) or not DirectoryExists(Dir) then Exit;
  D := IncludeTrailingPathDelimiter(Dir);
  if FindFirst(D + '*', faAnyFile, SR) = 0 then
  try
    repeat
      if (SR.Name = '.') or (SR.Name = '..') then Continue;
      if (SR.Attr and faDirectory) <> 0 then ScanDir(D + SR.Name, Depth + 1, Files)
      else if IsFontFile(SR.Name) then Files.Add(D + SR.Name);
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;
end;

procedure AddName(const Name: string; F: TTxFontFace);
var
  K: Integer;
  L: TList;
  Key: string;
begin
  Key := LowerCase(Trim(Name));
  if Key = '' then Exit;
  K := GNames.IndexOf(Key);
  if K < 0 then
  begin
    L := TList.Create;
    K := GNames.AddObject(Key, L);
  end;
  L := TList(GNames.Objects[K]);
  if L.IndexOf(F) < 0 then L.Add(F);
end;

procedure BuildIndex;
var
  Files: TStringList;
  I: Integer;
  F: TTxFontFace;
begin
  if GFaces <> nil then Exit;
  GFaces := TList.Create;
  GNames := TStringList.Create;
  GNames.Sorted := True;
  GNames.Duplicates := dupIgnore;
  GNames.OwnsObjects := True;
  if TxFontDirs = nil then
  begin
    TxFontDirs := TStringList.Create;
    TxDefaultFontDirs(TxFontDirs);
  end;
  Files := TStringList.Create;
  try
    Files.Sorted := True;
    Files.Duplicates := dupIgnore;
    for I := 0 to TxFontDirs.Count - 1 do ScanDir(TxFontDirs[I], 0, Files);
    for I := 0 to Files.Count - 1 do TxReadFontFaces(Files[I], GFaces);
  finally
    Files.Free;
  end;
  for I := 0 to GFaces.Count - 1 do
  begin
    F := TTxFontFace(GFaces[I]);
    AddName(F.Family, F);
    AddName(F.TypoFamily, F);
    AddName(F.FullName, F);
    AddName(F.PsName, F);
  end;
end;

procedure TxFontIndexClear;
var
  I: Integer;
begin
  if GFaces <> nil then
    for I := 0 to GFaces.Count - 1 do TObject(GFaces[I]).Free;
  FreeAndNil(GFaces);
  FreeAndNil(GNames);
end;

function TxFontFaceCount: Integer;
begin
  BuildIndex;
  Result := GFaces.Count;
end;

(* ---- pdf14 ---- *)
function TxAnyFontFile(Bold, Italic: Boolean; out Path: string; out Index: Integer): Boolean;
var
  I, Score, Best: Integer;
  F: TTxFontFace;
  N: string;
begin
  Path := '';
  Index := 0;
  Result := False;
  BuildIndex;
  Best := MaxInt;
  for I := 0 to GFaces.Count - 1 do
  begin
    F := TTxFontFace(GFaces[I]);
    N := LowerCase(F.Family + ' ' + F.FullName);
    if (Pos('symbol', N) > 0) or (Pos('dings', N) > 0) or (Pos('marlett', N) > 0) or
      (Pos('wingding', N) > 0) or (Pos('emoji', N) > 0) or (Pos('icons', N) > 0) then Continue;
    Score := Abs(F.Weight - IfThen(Bold, 700, 400));
    if F.Italic <> Italic then Inc(Score, 1000);
    (* the usual text families first *)
    if (Pos('sans', N) = 0) and (Pos('arial', N) = 0) and (Pos('tahoma', N) = 0) and
      (Pos('segoe', N) = 0) then Inc(Score, 100);
    if (Score < Best) or ((Score = Best) and (F.Path < Path)) then
    begin
      Best := Score;
      Path := F.Path;
      Index := F.Index;
      Result := True;
    end;
  end;
end;
(* ---- end pdf14 ---- *)

function TxFindFontFile(const Family: string; Bold, Italic: Boolean; out Path: string;
  out Index: Integer): Boolean;
var
  K, I, Score, Best, Target: Integer;
  L: TList;
  F, BestF: TTxFontFace;
begin
  Path := '';
  Index := 0;
  Result := False;
  BuildIndex;
  K := GNames.IndexOf(LowerCase(Trim(Family)));
  if K < 0 then Exit;
  L := TList(GNames.Objects[K]);
  if Bold then Target := 700 else Target := 400;
  BestF := nil;
  Best := MaxInt;
  for I := 0 to L.Count - 1 do
  begin
    F := TTxFontFace(L[I]);
    Score := Abs(F.Weight - Target);
    (* a lighter face for regular, a heavier one for bold, as CSS chooses *)
    if (not Bold) and (F.Weight > Target) then Inc(Score, 50);
    if Bold and (F.Weight < Target) then Inc(Score, 50);
    if F.Italic <> Italic then Inc(Score, 10000);
    (* the face named exactly (a full or PostScript name) beats its family *)
    if SameText(F.FullName, Family) or SameText(F.PsName, Family) then Dec(Score, 5);
    if (Score < Best) or ((Score = Best) and (BestF <> nil) and (F.Path < BestF.Path)) then
    begin
      Best := Score;
      BestF := F;
    end;
  end;
  if BestF = nil then Exit;
  Path := BestF.Path;
  Index := BestF.Index;
  Result := True;
end;

initialization

finalization
  TxFontIndexClear;
  FreeAndNil(TxFontDirs);
end.
